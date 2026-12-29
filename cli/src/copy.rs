//! sandux cp: copies files between this machine and a box, as tar over exec (which works the same with every engine).
//! What comes out of a box can be anything, since the AI may tamper with whatever runs in it. So unpack it into a new
//! folder first, with nothing dangerous in it, and only then move it into place.

use crate::boxes::Sandux;
use crate::review::file_warning;
use crate::sys::{self, About, Failure, Res, TempDir, clean, clean_name, exchange};
use crate::{fail, info};
use std::collections::HashSet;
use std::fs;
use std::io::{self, BufWriter, Read, Write};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};
use tar::{Archive, Builder, EntryType, Header, HeaderMode};

const MAX_COPY: u64 = 4 << 30;
/// Of the path of a file in a box, or the target of a link
const LONGEST: u64 = 8192;
const USAGE: &str = "usage: sandux cp [--force] FILE... BOX:[PATH]
       sandux cp [--force] BOX:PATH... FOLDER_OR_NAME
  Paths in the box start from /work. Leave out BOX (:PATH) if only one is running";

/// Run in the box: unpacks standard input. Into the folder TO if there is one, or else under the name TO
const RECEIVE: &str = r#"set -euo pipefail
cd /work; name="$1" to="${2:-.}" force="$3"
case "$to" in */) mkdir -p -- "$to" ;; esac
if [ -d "$to" ]; then to="${to%/}/$name"; else mkdir -p -- "$(dirname -- "$to")"; fi
to="$(realpath -ms -- "$to")"
if { [ -e "$to" ] || [ -L "$to" ]; } && [ -z "$force" ]; then echo "$to is already there (--force replaces it)" >&2; exit 1; fi
tmp="$(mktemp -d -- "$(dirname -- "$to")/.sandux-cp.XXXXXX")"
clean_up() { rm -rf -- "$tmp"; }; trap clean_up EXIT
tar -x --no-same-owner --warning=no-unknown-keyword -C "$tmp" -f -
rm -rf -- "$to"; mv -T -- "$tmp/$name" "$to"; printf "%s\n" "$to""#;

/// BOX:PATH or :PATH, as (box, path). ./a:b is a file on this machine
fn in_box(argument: &str) -> Option<(&str, &str)> {
    let (name, path) = argument.split_once(':')?;
    let drive = cfg!(windows) && name.len() == 1; // C:\...
    (!drive && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')).then_some((name, path))
}

impl Sandux {
    pub fn cp(&self, args: Vec<String>) -> Res<()> {
        let (mut force, mut paths) = (false, Vec::new());
        let mut args = args.into_iter();
        while let Some(a) = args.next() {
            match a.as_str() {
                "-f" | "--force" => force = true,
                "-r" | "-a" => {} // folders are always copied whole
                "--" => paths.extend(args.by_ref()),
                _ if a.starts_with('-') => fail!("unknown option for cp: {a}"),
                _ => paths.push(a),
            }
        }
        let Some(to) = paths.pop().filter(|_| !paths.is_empty()) else { fail!("{USAGE}") };
        let sources: Vec<_> = paths.iter().filter_map(|p| in_box(p)).collect();
        if sources.iter().any(|(name, _)| *name != sources[0].0) {
            fail!("copy from one box at a time");
        }
        let into = in_box(&to);
        let wanted = match (&into, sources.len()) {
            (Some((name, _)), 0) => name,
            (None, n) if n == paths.len() => sources[0].0,
            _ => fail!("{USAGE}"),
        };
        let name = self.pick(Some(wanted))?;
        self.need_running(&name)?;
        for path in &paths {
            match into {
                Some((_, to)) => self.copy_in(&name, path, to, force)?,
                None => self.copy_out(&name, in_box(path).expect("checked above").1, &to, force)?,
            }
        }
        Ok(())
    }

    fn copy_in(&self, name: &str, source: &str, to: &str, force: bool) -> Res<()> {
        let mut path = PathBuf::from(source);
        let Ok(about) = fs::metadata(&path) else { fail!("no such file: {source}") };
        // Go by the real folder, so that "." and "folder/" have a name too. Of a link to a file, copy the file
        if about.is_dir() {
            path = sys::real_path(&path).about(source)?;
        }
        let Some(file_name) = path.file_name().map(|n| n.to_string_lossy().into_owned()) else {
            fail!("this would copy the whole machine");
        };
        let mut cmd = self.engine.agent(&["-i"], name, &["bash", "-c", RECEIVE, "-", &file_name, to, if force { "1" } else { "" }]);
        let mut packed = Ok(Vec::new());
        let (ok, errors, there) = exchange(&mut cmd, None, |stdin| packed = pack(&path, &file_name, stdin), read_start)?;
        let secrets = match packed {
            Ok(secrets) if ok => secrets,
            // When the box gave up first, its reason is the one that counts
            other => {
                let reason =
                    if errors.trim().is_empty() { other.err().map(|e| e.to_string()).unwrap_or_default() } else { last_lines(&errors) };
                fail!("could not copy {source} into {name}\n{reason}");
            }
        };
        info!("copied {source} to {} in {name}", clean(there.trim()));
        if !secrets.is_empty() {
            info!("note: the AI in the box can now read these as well:");
            for s in secrets.iter().take(5) {
                info_line(&format!("  /{s}"));
            }
        }
        Ok(())
    }

    fn copy_out(&self, name: &str, source: &str, to: &str, force: bool) -> Res<()> {
        let mut source = if source.starts_with('/') { source.to_owned() } else { format!("/work/{source}") };
        while source.ends_with('/') || source.ends_with("/.") {
            source.truncate(source.len() - 1);
        }
        let file_name = source.rsplit('/').next().unwrap_or_default().to_owned();
        if matches!(file_name.as_str(), "" | "..") {
            fail!("name a file or a folder in the box");
        }
        let given = Path::new(to);
        let (folder, target) = if given.is_dir() {
            (given.to_owned(), file_name.clone())
        } else {
            let Some(target) = given.file_name() else { fail!("no such folder: {to}") };
            let folder = given.parent().filter(|p| !p.as_os_str().is_empty()).unwrap_or(Path::new("."));
            (folder.to_owned(), target.to_string_lossy().into_owned())
        };
        if !folder.is_dir() {
            fail!("no such folder: {}", folder.display());
        }
        let to = sys::real_path(&folder).about(folder.display())?.join(target);
        let there = fs::symlink_metadata(&to).ok();
        // Never put what an AI made in the place of a whole folder, or among the files in it
        if there.as_ref().is_some_and(|m| m.is_dir()) {
            fail!("{} is already there. Move it away, or copy to another name", to.display());
        }
        if there.is_some() && !force {
            fail!("{} is already there (--force replaces it)", to.display());
        }

        let tmp = TempDir::new_in(to.parent().expect("is in a folder"), ".sandux-cp.")?;
        let left_out = match self.take_tree(name, &source, &tmp, MAX_COPY, None) {
            Ok(l) => l,
            Err(Failure::Message(reason)) => fail!("could not copy {source} from {name}\n{}", last_lines(&reason)),
            Err(other) => return Err(other),
        };
        if there.is_some() {
            fs::remove_file(&to).about(to.display())?;
        }
        sys::rename(&tmp.join(&file_name), &to).about(to.display())?;
        info!("copied {source} from {name} to {}", to.display());
        if !left_out.is_empty() {
            info!("left out links that point out of what was copied:");
            left_out.iter().take(5).for_each(|l| info_line(&format!("  {l}")));
        }
        // The same warnings as for a diff
        let files = files_in(&to);
        let warnings: Vec<_> = files.iter().filter_map(|f| file_warning(f).map(|w| format!("  ! {w}: {}", clean_name(f)))).collect();
        if !warnings.is_empty() {
            info!("this was made in the box, so look at these before you use them:");
            warnings.iter().take(5).for_each(|w| info_line(w));
            info_line(&format!("  (up to 5 are shown; {} files in all)", files.len()));
        }
        Ok(())
    }

    /// Takes a file or folder out of a box into the folder `into`, with nothing dangerous in it: only that one thing, and
    /// only files, folders and links that stay inside. Returns the links that were left out
    pub fn take_tree(&self, name: &str, source: &str, into: &Path, max: u64, limit: Option<Duration>) -> Res<Vec<String>> {
        const SEND: &str = r#"cd -- "$(dirname -- "$1")" && exec tar --format=gnu -cf - -- "./$(basename -- "$1")""#;
        let file_name = source.rsplit('/').next().unwrap_or_default();
        let mut cmd = self.engine.agent(&[], name, &["bash", "-c", SEND, "-", source]);
        let (ok, mut errors, unpacked) = exchange(&mut cmd, limit, drop, |from| receive(from, into, file_name, max))?;
        // When we stop listening because of what came, wslc complains about that. The reason is ours then
        if unpacked.is_err() && (errors.contains("ERROR_NO_DATA") || errors.contains("ERROR_BROKEN_PIPE")) {
            errors.clear();
        }
        match unpacked {
            Ok(left_out) if ok => Ok(left_out),
            Err(reason) if errors.trim().is_empty() => fail!("{reason}"),
            _ => fail!("{}", if errors.trim().is_empty() { "the box did not answer" } else { &errors }),
        }
    }
}

fn read_start(from: impl Read) -> String {
    let mut text = Vec::new();
    let _ = from.take(10_000).read_to_end(&mut text);
    String::from_utf8_lossy(&text).into_owned()
}
fn last_lines(text: &str) -> String {
    let lines: Vec<_> = text.trim().lines().collect();
    clean(&lines[lines.len().saturating_sub(3)..].join("\n"))
}
fn info_line(line: &str) {
    let _ = writeln!(io::stderr(), "{line}");
}

// ---------------------------------------------------------------- in
/// Writes a file or folder as a tar, under `name`. Returns what looks like secrets in it
fn pack(path: &Path, name: &str, to: impl Write) -> io::Result<Vec<String>> {
    let mut tar = Builder::new(BufWriter::with_capacity(1 << 16, to));
    let mut secrets = Vec::new();
    add(&mut tar, path, name, true, false, &mut secrets)?;
    tar.into_inner()?.flush()?;
    Ok(secrets)
}

fn add(tar: &mut Builder<impl Write>, path: &Path, name: &str, top: bool, vendored: bool, secrets: &mut Vec<String>) -> io::Result<()> {
    let about = if top { fs::metadata(path)? } else { fs::symlink_metadata(path)? };
    let mut header = Header::new_gnu();
    header.set_metadata_in_mode(&about, HeaderMode::Complete);
    header.set_uid(0);
    header.set_gid(0);
    let inside = format!("./{name}");
    if about.is_dir() {
        header.set_size(0);
        tar.append_data(&mut header, &inside, io::empty())?;
        let mut entries: Vec<_> = fs::read_dir(path)?.collect::<Result<_, _>>()?;
        entries.sort_by_key(fs::DirEntry::file_name);
        for e in entries {
            let entry_name = e.file_name();
            let vendored = vendored || entry_name == "node_modules";
            add(tar, &e.path(), &format!("{name}/{}", entry_name.to_string_lossy()), false, vendored, secrets)?;
        }
    } else if about.is_symlink() {
        header.set_size(0);
        append_link(tar, header, Path::new(&inside), fs::read_link(path)?.as_os_str().as_encoded_bytes())?;
    } else if about.is_file() {
        let mut file = fs::File::open(path)?;
        if cfg!(windows) {
            // Windows does not know which files are programs. Take those for scripts that say what runs them
            let mut start = Vec::new();
            (&mut file).take(2).read_to_end(&mut start)?;
            io::Seek::rewind(&mut file)?;
            header.set_mode(if start == b"#!" { 0o755 } else { 0o644 });
        }
        tar.append_data(&mut header, &inside, Exactly { inner: file, left: about.len() })?;
        if !vendored && let Some(what) = secret(path, name) {
            secrets.push(what);
        }
    } // sockets and the like are of no use elsewhere
    Ok(())
}

/// Adds a link with exactly this target. (The tar crate would tidy it up: a//b becomes a/b)
pub fn append_link(tar: &mut Builder<impl Write>, mut header: Header, path: &Path, target: &[u8]) -> io::Result<()> {
    let gnu = header.as_gnu_mut().expect("made with new_gnu");
    if target.len() < gnu.linkname.len() {
        gnu.linkname[..target.len()].copy_from_slice(target);
    } else {
        let mut long = Header::new_gnu();
        long.as_gnu_mut().expect("made with new_gnu").name[..13].copy_from_slice(b"././@LongLink");
        long.set_mode(0o644);
        long.set_entry_type(EntryType::GNULongLink);
        long.set_size(target.len() as u64 + 1);
        long.set_cksum();
        tar.append(&long, target.chain(&[0][..]))?;
    }
    header.set_entry_type(EntryType::Symlink);
    header.set_mode(0o777);
    tar.append_data(&mut header, path, io::empty())
}

/// Reads as many bytes as the tar says, even when the file gets shorter or longer meanwhile
struct Exactly<R> {
    inner: R,
    left: u64,
}
impl<R: Read> Read for Exactly<R> {
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        let want = buffer.len().min(usize::try_from(self.left).unwrap_or(usize::MAX));
        if want == 0 {
            return Ok(0);
        }
        let mut n = self.inner.read(&mut buffer[..want])?;
        if n == 0 {
            buffer[..want].fill(0);
            n = want;
        }
        self.left -= n as u64;
        Ok(n)
    }
}

fn secret(path: &Path, name: &str) -> Option<String> {
    let file = name.rsplit('/').next()?;
    if name.ends_with(".git/config") {
        let text = fs::read_to_string(path).ok()?;
        let has_password = |line: &str| {
            line.split_once("://").is_some_and(|(_, rest)| {
                rest.split('/').next().and_then(|host| host.rsplit_once('@')).is_some_and(|(user, _)| user.contains(':'))
            })
        };
        return text.lines().any(has_password).then(|| format!("{name} (a password in a URL)"));
    }
    let known =
        matches!(file, ".env" | "id_rsa" | "id_ed25519" | ".npmrc" | ".netrc") || file.starts_with(".env.") || file.ends_with(".pem");
    (known && !file.ends_with(".example") && !file.ends_with(".sample")).then(|| name.to_owned())
}

// ---------------------------------------------------------------- out
/// unpack, for no more than `max` bytes in all
fn receive(from: impl Read, into: &Path, name: &str, max: u64) -> Result<Vec<String>, String> {
    let mut from = from.take(max);
    let result = unpack(&mut from, into, name);
    // A tar is filled up with zeros at its end. If they were left unread, sending them would fail
    if result.is_ok() {
        let _ = io::copy(&mut from, &mut io::sink());
    }
    if from.limit() == 0 { Err(format!("it is larger than {} MB", max >> 20)) } else { result }
}

/// Unpacks a tar from a box, which must hold `name` and what is under it, and nothing else. Links are made last, so that
/// nothing can be written through one. Returns those that were left out
fn unpack(from: impl Read, into: &Path, name: &str) -> Result<Vec<String>, String> {
    const OTHER: &str = "the box sent something else";
    let say = |e: io::Error| format!("the box sent something broken ({e})");
    let place = |path: &[u8]| -> Result<Vec<String>, String> {
        let parts = String::from_utf8(path.to_vec()).map_err(|_| "a file name is not UTF-8".to_owned())?;
        let parts: Vec<_> = parts.split('/').filter(|p| !p.is_empty() && *p != ".").map(str::to_owned).collect();
        if path.starts_with(b"/") || parts.first().is_none_or(|p| p != name) || parts.iter().any(|p| p == "..") {
            return Err(OTHER.to_owned());
        }
        match parts.iter().find(|p| cfg!(windows) && !windows_takes(p)) {
            Some(bad) => Err(format!("Windows cannot have a file of this name: {}", clean_name(bad))),
            None => Ok(parts),
        }
    };
    let on_disk = |parts: &[String]| parts.iter().fold(into.to_owned(), |p, part| p.join(part));
    let mut links = Vec::new();
    let mut link_places = HashSet::new();
    let mut archive = Archive::new(from);
    // Long names come as entries of their own before the entry that they are for. (Taking them here rather than leaving it to
    // the tar crate is to have a limit: it would read one of any size into memory)
    let (mut long_name, mut long_target) = (None, None);
    for entry in archive.entries().map_err(say)?.raw(true) {
        let mut entry = entry.map_err(say)?;
        let kind = entry.header().entry_type();
        if matches!(kind, EntryType::GNULongName | EntryType::GNULongLink) {
            let mut text = Vec::new();
            (&mut entry).take(LONGEST + 1).read_to_end(&mut text).map_err(say)?;
            if text.len() as u64 > LONGEST {
                return Err("a file name is too long".to_owned());
            }
            text.truncate(text.iter().position(|&b| b == 0).unwrap_or(text.len()));
            *if kind == EntryType::GNULongName { &mut long_name } else { &mut long_target } = Some(text);
            continue;
        }
        let name = long_name.take().unwrap_or_else(|| entry.path_bytes().into_owned());
        let target = long_target.take().or_else(|| entry.link_name_bytes().map(|t| t.into_owned())).unwrap_or_default();
        let parts = place(&name)?;
        if (1..=parts.len()).any(|n| link_places.contains(&parts[..n])) {
            return Err(OTHER.to_owned()); // something inside a link, or in its place. No honest tar has that
        }
        let path = on_disk(&parts);
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).map_err(say)?;
        }
        match kind {
            EntryType::Directory => fs::create_dir_all(&path).map_err(say)?,
            EntryType::Regular | EntryType::Continuous => {
                let mut file = fs::File::create(&path).map_err(say)?;
                io::copy(&mut entry, &mut file).map_err(say)?;
                let (mode, time) = (entry.header().mode().unwrap_or(0), entry.header().mtime().unwrap_or(0));
                finish(&file, mode & 0o100 != 0, time).map_err(say)?;
            }
            EntryType::Symlink => {
                let target = String::from_utf8_lossy(&target).into_owned();
                link_places.insert(parts.clone());
                links.push((parts, target));
            }
            // A second name for a file that came before
            EntryType::Link => {
                let first = place(&target)?;
                fs::copy(on_disk(&first), &path).map_err(say)?;
            }
            EntryType::Fifo | EntryType::Char | EntryType::Block => {}
            _ => return Err(OTHER.to_owned()), // tar in the box writes nothing else
        }
    }
    let mut left_out = Vec::new();
    for (parts, target) in links {
        let below = parts[1..].iter().map(|p| format!("/{p}")).collect::<String>();
        let path = on_disk(&parts);
        if !(harmless_link(&below, &target) && !path.exists() && symlink(&target, &path).is_ok()) {
            left_out.push(format!("{} -> {}", clean_name(&parts.join("/")), clean_name(&target)));
        }
    }
    if fs::symlink_metadata(into.join(name)).is_err() {
        return Err(if left_out.is_empty() { OTHER.to_owned() } else { format!("it is a link: {}", left_out[0]) });
    }
    Ok(left_out)
}

/// May others run it? And when was it made? Nothing else is taken over, such as setuid
fn finish(file: &fs::File, program: bool, time: u64) -> io::Result<()> {
    #[cfg(unix)]
    if program {
        use std::os::unix::fs::PermissionsExt;
        let mode = file.metadata()?.permissions().mode();
        file.set_permissions(fs::Permissions::from_mode(mode | ((mode & 0o444) >> 2)))?;
    }
    let _ = program;
    // A date that this system cannot write does not matter
    let _ = SystemTime::UNIX_EPOCH.checked_add(Duration::from_secs(time)).map(|t| file.set_modified(t));
    Ok(())
}

#[cfg(unix)]
fn symlink(target: &str, path: &Path) -> io::Result<()> {
    std::os::unix::fs::symlink(target, path)
}
/// Windows lets only some users make links. The others get a list of those that were left out
#[cfg(windows)]
fn symlink(target: &str, path: &Path) -> io::Result<()> {
    let real = path.parent().unwrap_or(path).join(target);
    let target = target.replace('/', "\\");
    if real.is_dir() { std::os::windows::fs::symlink_dir(target, path) } else { std::os::windows::fs::symlink_file(target, path) }
}

/// Can a file on Windows have this name, and mean a file? (NUL and COM1 are devices, a:b is a hidden part of a, and "a." becomes a)
fn windows_takes(name: &str) -> bool {
    let start = name.split('.').next().unwrap_or_default().trim_end().to_uppercase();
    let numbered = start
        .strip_prefix("COM")
        .or(start.strip_prefix("LPT"))
        .is_some_and(|n| n.chars().count() == 1 && !"0ABCDEFGHIJKLMNOPQRSTUVWXYZ_-".contains(n));
    !(numbered
        || matches!(start.as_str(), "CON" | "PRN" | "AUX" | "NUL" | "CONIN$" | "CONOUT$")
        || name.ends_with(['.', ' '])
        || name.contains(|c: char| c < ' ' || "\\/:<>\"|?*".contains(c)))
}

/// Does a link stay inside the copied folder? Only if it goes up at its start at most, and no further than that folder
/// (going up later on could pass through another link, and end up somewhere else). `path` is from the copied folder,
/// like /a/b/link; empty for that itself
fn harmless_link(path: &str, target: &str) -> bool {
    if target.is_empty() || target.starts_with('/') || (cfg!(windows) && target.contains(['\\', ':'])) {
        return false;
    }
    let mut parts = target.split('/').peekable();
    let mut up = 0;
    while parts.next_if(|p| *p == "..").is_some() {
        up += 1;
    }
    !parts.any(|p| p == "..") && up < path.matches('/').count()
}

/// The files in a folder (or the one file), as paths from there. Without those in node_modules
fn files_in(path: &Path) -> Vec<String> {
    fn walk(path: &Path, name: &str, all: &mut Vec<String>) {
        let is_dir = fs::symlink_metadata(path).is_ok_and(|m| m.is_dir());
        if !is_dir {
            all.push(name.to_owned());
            return;
        }
        let mut entries: Vec<_> = fs::read_dir(path).into_iter().flatten().flatten().collect();
        entries.sort_by_key(fs::DirEntry::file_name);
        for e in entries {
            let file = e.file_name().to_string_lossy().into_owned();
            if file != "node_modules" {
                walk(&e.path(), &if name.is_empty() { file } else { format!("{name}/{file}") }, all);
            }
        }
    }
    let mut all = Vec::new();
    let own_name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let is_dir = fs::symlink_metadata(path).is_ok_and(|m| m.is_dir());
    walk(path, if is_dir { "" } else { &own_name }, &mut all);
    all
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn which_side_is_the_box() {
        assert_eq!(in_box("box:b/c"), Some(("box", "b/c")));
        assert_eq!(in_box("a:b/c").is_some(), !cfg!(windows)); // there it is a drive
        assert_eq!(in_box(":x"), Some(("", "x")));
        assert_eq!(in_box("./a:b"), None);
        assert_eq!(in_box("a/b"), None);
    }

    #[test]
    fn links_that_may_stay() {
        for (path, target) in [
            ("/l", "x"),
            ("/l", "./x"),
            ("/l", "a/b/c"),
            ("/p/l", "../x"),
            ("/p/q/l", "../../x"),
            ("/p/q/l", ".."),
            ("/p/l", "..x"),
            ("/p/l", "a..b/c"),
        ] {
            assert!(harmless_link(path, target), "{path} -> {target}");
        }
    }
    #[test]
    fn links_that_may_not() {
        for (path, target) in [
            ("", "x"),
            ("", "../x"),
            ("/l", ".."),
            ("/l", "../x"),
            ("/p/l", "../../x"),
            ("/l", "/etc/passwd"),
            ("/l", "//"),
            ("/p/q/l", "a/../b"),
            ("/p/q/l", "../d/../x"),
            ("/p/l", ".././/../x"),
            ("/l", ""),
            ("/p/l", "x/.."),
        ] {
            assert!(!harmless_link(path, target), "{path} -> {target}");
        }
    }

    #[test]
    fn names_that_windows_takes() {
        for good in ["a", "a.b", ".env", "日本 語", "console", "com", "COM10", "com0", "nul-x", "lpt", "comb.txt"] {
            assert!(windows_takes(good), "{good}");
        }
        for bad in ["a:b", "a\\b", "nul", "NUL.txt", "Con", "com1.log", "LPT9", "com\u{b9}", "aux .c", "a.", "a ", "a?", "a\tb", "..", "."]
        {
            assert!(!windows_takes(bad), "{bad}");
        }
    }

    /// (name, kind, contents or target)
    fn tar_of(entries: &[(&str, u8, &str)]) -> Vec<u8> {
        let mut bytes = Vec::new();
        for (name, kind, value) in entries {
            let mut h = Header::new_gnu();
            h.as_gnu_mut().unwrap().name[..name.len()].copy_from_slice(name.as_bytes());
            h.set_entry_type(EntryType::new(*kind));
            h.set_mode(0o4755);
            let data: &[u8] = if *kind == b'0' { value.as_bytes() } else { b"" };
            if matches!(kind, b'1' | b'2') {
                h.as_gnu_mut().unwrap().linkname[..value.len()].copy_from_slice(value.as_bytes());
            }
            h.set_size(data.len() as u64);
            h.set_cksum();
            bytes.extend(h.as_bytes());
            bytes.extend(data);
            bytes.resize(bytes.len().next_multiple_of(512), 0);
        }
        bytes.extend([0; 1024]);
        bytes
    }

    /// A file whose name comes as an entry of its own
    fn long_name(length: usize) -> Vec<u8> {
        let mut h = Header::new_gnu();
        h.set_path("././@LongLink").unwrap();
        h.set_entry_type(EntryType::GNULongName);
        let mut name = format!("./d/{}", "x/".repeat(length / 2)).into_bytes();
        h.set_size(name.len() as u64);
        h.set_cksum();
        name.resize(name.len().next_multiple_of(512), 0);
        [&h.as_bytes()[..], &name, &tar_of(&[("./d/x", b'0', "x")])].concat()
    }

    #[test]
    fn long_names_arrive() {
        let dir = TempDir::new().unwrap();
        unpack(&long_name(600)[..], &dir, "d").unwrap();
        assert_eq!(files_in(&dir.join("d")), ["x/".repeat(300).trim_end_matches('/')]);
    }

    #[test]
    fn unpack_takes_what_was_asked_for() {
        let dir = TempDir::new().unwrap();
        let tar = tar_of(&[
            ("./d/", b'5', ""),
            ("./d/f", b'0', "one"),
            ("./d/s/l", b'2', "../f"),
            ("./d/h", b'1', "./d/f"),
            ("./d/bad", b'2', "/etc/passwd"),
            ("./d/pipe", b'6', ""),
        ]);
        assert_eq!(unpack(&tar[..], &dir, "d").unwrap(), ["d/bad -> /etc/passwd"]);
        assert_eq!(files_in(&dir.join("d")), ["f", "h", "s/l"]);
        assert_eq!(fs::read_to_string(dir.join("d/s/l")).unwrap(), "one");
        assert_eq!(fs::read_to_string(dir.join("d/h")).unwrap(), "one");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(fs::metadata(dir.join("d/f")).unwrap().permissions().mode() & 0o7100, 0o100);
        }
    }

    #[test]
    fn unpack_refuses_everything_else() {
        for (what, tar) in [
            ("a file outside", tar_of(&[("./d", b'0', "x"), ("../EVIL", b'0', "x")])),
            ("a file outside, further in", tar_of(&[("./d/../../EVIL", b'0', "x")])),
            ("an absolute path", tar_of(&[("/d", b'0', "x")])),
            ("something in addition", tar_of(&[("./d", b'0', "x"), ("./e", b'0', "x")])),
            ("something else", tar_of(&[("./e", b'0', "x")])),
            ("nothing", tar_of(&[])),
            ("a link instead", tar_of(&[("./d", b'2', "/etc/passwd")])),
            ("a second name for a file outside", tar_of(&[("./d", b'1', "/etc/passwd")])),
            ("a file through a link", tar_of(&[("./d/up", b'2', ".."), ("./d/up/EVIL", b'0', "x")])),
            ("a file in place of a link", tar_of(&[("./d/up", b'2', ".."), ("./d/up", b'0', "x")])),
            ("no tar", b"not a tar".to_vec()),
            ("a kind of entry that tar in the box does not write", tar_of(&[("./d", b'x', ""), ("./d", b'0', "x")])),
            ("a name that is too long", long_name(9000)),
            ("a name that is far too long", long_name(5 << 20)),
        ] {
            let dir = TempDir::new().unwrap();
            assert!(unpack(&tar[..], &dir, "d").is_err(), "{what}");
            assert!(!dir.parent().unwrap().join("EVIL").exists(), "{what}");
        }
        // A link in place of a folder: it is only made when all files are there, and not in the place of one
        let dir = TempDir::new().unwrap();
        let tar = tar_of(&[("./d/up/EVIL", b'0', "x"), ("./d/up", b'2', "s"), ("./d/s", b'0', "x")]);
        assert_eq!(unpack(&tar[..], &dir, "d").unwrap(), ["d/up -> s"]);
        assert!(dir.join("d/up/EVIL").is_file());
    }

    #[test]
    fn receive_has_a_limit_and_reads_to_the_end() {
        let tar = [tar_of(&[("./d", b'0', "x")]), vec![0; 9000]].concat();
        let dir = TempDir::new().unwrap();
        let mut from = &tar[..];
        assert!(receive(&mut from, &dir, "d", 1 << 20).is_ok());
        assert!(from.is_empty());
        assert!(receive(&tar[..], &TempDir::new().unwrap(), "d", 600).unwrap_err().contains("larger"));
        assert!(receive(io::repeat(0), &TempDir::new().unwrap(), "d", 1 << 20).is_err());
    }

    #[test]
    fn pack_and_unpack_give_the_same() {
        let (from, to) = (TempDir::new().unwrap(), TempDir::new().unwrap());
        let long = "x".repeat(120);
        let d = from.join("proj");
        fs::create_dir_all(d.join(&long).join("node_modules")).unwrap();
        fs::create_dir(d.join(".git")).unwrap();
        fs::write(d.join(&long).join("日本 語.txt"), "a\r\nb").unwrap();
        fs::write(d.join(&long).join("node_modules/.env"), "K=1").unwrap();
        fs::write(d.join(".env"), "K=1").unwrap();
        fs::write(d.join(".env.example"), "K=").unwrap();
        fs::write(d.join(".git/config"), "url = https://me:pw@example.com/x\n").unwrap();
        let _ = symlink(".env", &d.join("l")); // (not everybody may, on Windows)
        let mut tar = Vec::new();
        assert_eq!(pack(&d, "proj", &mut tar).unwrap(), ["proj/.env", "proj/.git/config (a password in a URL)"]);
        assert!(unpack(&tar[..], &to, "proj").unwrap().is_empty());
        assert_eq!(files_in(&d), files_in(&to.join("proj")));
        assert_eq!(fs::read(to.join("proj").join(&long).join("日本 語.txt")).unwrap(), b"a\r\nb");
    }

    #[test]
    fn exactly_keeps_the_size() {
        let read = |data: &'static [u8], left| {
            let mut out = Vec::new();
            Exactly { inner: data, left }.read_to_end(&mut out).unwrap();
            out
        };
        assert_eq!(read(b"abcdef", 3), b"abc");
        assert_eq!(read(b"ab", 4), b"ab\0\0");
    }
}
