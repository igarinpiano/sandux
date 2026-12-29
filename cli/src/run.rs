//! sandux run: the working folder goes in as a copy, and only the diff comes back.
//!   1. Pass the last commit (committed content only; no .git, no untracked files such as .env) to a new box
//!   2. Set a git baseline in the box, and run Claude Code (or --command) in the tmux window "run"
//!   3. When it ends or the time is up, take the diff from the baseline (new files, deletions, modes and links too)
//!   4. Delete the box. To take the changes in: look with sandux diff, then sandux apply
//!
//! Everything that comes from the box (diff, logs, exit code) can be rewritten by the AI at will. Limit its size and time,
//! and never print it to the terminal as it is.

use crate::boxes::{Sandux, Start, check_allow, has_key, or_unknown, value};
use crate::copy::append_link;
use crate::review::{git, has_changes, uses_lfs};
use crate::sys::{self, About, Failure, Res, TempDir, answer, clean, collect, exchange, note_interrupt, quietly, secs, sleep};
use crate::{fail, info, out};
use std::fs;
use std::io::{self, BufRead, BufReader, BufWriter, Read, Write};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::{Duration, Instant};
use tar::{Builder, Header};

const MAX_PATCH: u64 = 256 << 20;
const MAX_LOG: u64 = 32 << 20;

/// The record of a run
pub struct Run {
    pub id: String,
    pub dir: PathBuf,
}
impl Run {
    /// One of the small files of the record. Empty if it is not there
    pub fn read(&self, file: &str) -> String {
        sys::read(self.dir.join(file))
    }
    fn write(&self, file: &str, text: &str) -> Res<()> {
        let path = self.dir.join(file);
        fs::write(&path, format!("{}\n", text.trim_end_matches('\n'))).about(path.display())
    }
    fn write_unless_empty(&self, file: &str, text: &str) -> Res<()> {
        if text.trim().is_empty() { Ok(()) } else { self.write(file, text) }
    }
}

/// The start of a text. Counts characters, not bytes
pub fn first_chars(text: &str, count: usize) -> &str {
    text.char_indices().nth(count).map_or(text, |(end, _)| &text[..end])
}

struct Options {
    mode: String,
    allow: String,
    ipv6: bool,
    minutes: u64,
    budget: String,
    permission_mode: String,
    command: String,
    repo: String,
    keep: bool,
    task: String,
}

impl Options {
    fn parse(args: Vec<String>) -> Res<Self> {
        let mut o = Options {
            mode: "dev".into(),
            allow: String::new(),
            ipv6: false,
            minutes: 60,
            budget: "5".into(),
            permission_mode: "auto".into(),
            command: String::new(),
            repo: ".".into(),
            keep: false,
            task: String::new(),
        };
        let mut args = args.into_iter();
        while let Some(a) = args.next() {
            match a.as_str() {
                "--mode" => o.mode = value(&mut args, &a)?,
                "--allow" => o.allow = value(&mut args, &a)?,
                "--timeout" => {
                    let minutes = value(&mut args, &a)?;
                    if minutes.is_empty() || !minutes.bytes().all(|b| b.is_ascii_digit()) {
                        fail!("--timeout is minutes (a whole number)");
                    }
                    o.minutes = minutes.parse().unwrap_or(u64::MAX).min(u64::MAX / 60);
                }
                "--budget" => o.budget = value(&mut args, &a)?,
                "--permission-mode" => o.permission_mode = value(&mut args, &a)?,
                "--command" => o.command = value(&mut args, &a)?,
                "--repo" => o.repo = value(&mut args, &a)?,
                "--ipv6" => o.ipv6 = true,
                "--keep" => o.keep = true,
                "--" => {
                    o.task = args.by_ref().collect::<Vec<_>>().join(" ");
                }
                _ if a.starts_with('-') => fail!("unknown option for run: {a}"),
                _ => o.task = std::iter::once(a).chain(args.by_ref()).collect::<Vec<_>>().join(" "),
            }
        }
        if o.task.is_empty() && o.command.is_empty() {
            fail!("usage: sandux run \"TASK\"  (or --command CMD)");
        }
        if o.minutes == 0 {
            fail!("--timeout must be 1 or more");
        }
        let (whole, rest) = o.budget.split_once('.').unwrap_or((&o.budget, "0"));
        if [whole, rest].iter().any(|n| n.is_empty() || !n.bytes().all(|b| b.is_ascii_digit())) {
            fail!("--budget is US dollars (a number; 0 for no limit)");
        }
        check_allow(&o.allow)?;
        if o.command.is_empty() && !has_key() {
            fail!("set ANTHROPIC_API_KEY or CLAUDE_CODE_OAUTH_TOKEN (claude setup-token) for Claude Code in the box");
        }
        Ok(o)
    }
}

/// Leaves no box holding a key, and no copy of the code, wherever a run is stopped
struct Unfinished<'a> {
    sandux: &'a Sandux,
    run: &'a Run,
    name: Option<String>,
    keep: bool,
}
impl Unfinished<'_> {
    fn end_box(&mut self) {
        let Some(name) = self.name.take() else { return };
        if self.keep {
            info!("keeping {name} (sandux stop {name} when done)");
        } else {
            let _ = self.sandux.remove(&name);
        }
    }
}
impl Drop for Unfinished<'_> {
    fn drop(&mut self) {
        let _undisturbed = sys::Undisturbed::new();
        let _ = fs::remove_file(self.run.dir.join("base.tar"));
        if self.run.read("status") == "starting" {
            let _ = self.run.write("status", "not-started");
        }
        if let Some(name) = &self.name
            && !self.keep
        {
            info!("removing {name}");
        }
        self.end_box();
    }
}

const FOLDER: &str = "/home/agent/.sandux-run";

impl Sandux {
    pub fn run(&self, args: Vec<String>) -> Res<()> {
        let o = Options::parse(args)?;
        if sys::find_program("git").is_none() {
            fail!("git was not found{}", if cfg!(windows) { ". Install it, then open a new terminal: winget install Git.Git" } else { "" });
        }
        let given = Path::new(&o.repo);
        let Some(top) = answer(git(given).args(["rev-parse", "--show-toplevel"]), None)? else {
            fail!("{} is not inside a git repository", o.repo);
        };
        let top = PathBuf::from(top.trim_end_matches(['\n', '\r']));
        let Some(base) = answer(git(&top).args(["rev-parse", "--verify", "-q", "HEAD"]), None)? else {
            fail!("the repository has no commits");
        };
        let base = base.trim();
        if has_changes(&top)? {
            info!("note: uncommitted changes are NOT copied into the box (only the last commit is)");
        }
        if uses_lfs(&top, base)? {
            info!("note: this repository uses Git LFS. In the box, those files are only pointers, not their contents");
        }

        let run = self.new_run()?;
        run.write("repo", &top.display().to_string())?;
        run.write("base", base)?;
        run.write("mode", &o.mode)?;
        run.write("status", "starting")?;
        run.write("task", if o.task.is_empty() { &o.command } else { &o.task })?;
        // From here on, clean up wherever we stop
        let mut unfinished = Unfinished { sandux: self, run: &run, name: None, keep: o.keep };
        let tar = run.dir.join("base.tar");
        if let Err(Failure::Message(reason)) = commit_tar(&top, base, &tar) {
            fail!("could not copy the last commit of {}: {reason}", top.display());
        }

        // Start a (disposable) box
        let name = self.start(&Start { mode: Some(o.mode.clone()), allow: o.allow.clone(), ipv6: o.ipv6, ..Default::default() })?;
        unfinished.name = Some(name.clone());
        run.write("box", &name)?;

        // Pass the copy and set the git baseline
        let format = if base.len() == 64 { "sha256" } else { "sha1" };
        let file = fs::File::open(&tar).about(tar.display())?;
        let mut cmd = self.engine.agent(&["-i"], &name, &["/usr/local/lib/sandux/prepare", format]);
        let mut in_box = Vec::new();
        if !collect(cmd.stdin(file), None, 1000, &mut in_box)? {
            fail!("could not prepare /work in the box (if the image is old: sandux build)");
        }
        let in_box = clean(String::from_utf8_lossy(&in_box).trim());
        let _ = fs::remove_file(&tar);

        // Put the task in place, and run it in a new tmux window "run" on the screen
        if o.command.is_empty() {
            self.put(&name, "task", &o.task)?;
        } else {
            self.put(&name, "command", &o.command)?;
        }
        let budget = if o.budget.bytes().all(|b| b == b'0' || b == b'.') { "" } else { &o.budget };
        self.put(&name, "env", &format!("SANDUX_PERMISSION_MODE={}\nSANDUX_BUDGET_USD={}", quoted(&o.permission_mode), quoted(budget)))?;
        let window = ["tmux", "new-window", "-t", "main", "-n", "run", "/usr/local/lib/sandux/agent-run"];
        if !sys::openly(self.engine.agent(&[], &name, &window).stdin(Stdio::null()))? {
            fail!("could not start the work in {name}");
        }

        info!("run {} is working in {name} (limit {} min, Ctrl-C to stop it and take what is there).", run.id, o.minutes);
        info!("Watch it with: sandux view {name}");
        run.write("status", "running")?;
        let status = match self.wait_for_work(&name, o.minutes) {
            Err(Failure::Interrupted) => {
                note_interrupt(); // a second one ends everything
                "interrupted"
            }
            other => other?,
        };
        match status {
            "timeout" => info!("time limit reached ({} min); stopping the work and taking what is there", o.minutes),
            "interrupted" => info!("interrupted; stopping the work and taking what is there (Ctrl-C again to discard it)"),
            _ => {}
        }
        if matches!(status, "timeout" | "interrupted") {
            quietly(&mut self.engine.agent(&[], &name, &["tmux", "kill-window", "-t", "main:run"]), Some(secs(10)))?;
            sleep(secs(1))?;
        }
        run.write("status", status)?;

        let mut code = String::new();
        let got = if status == "box-stopped" {
            info!("the box stopped before the work finished; nothing to take");
            false
        } else {
            code = self.take_text(&name, 16, &["cat", &format!("{FOLDER}/exit")])?;
            code.retain(|c| c.is_ascii_digit());
            code.truncate(3);
            self.take_results(&name, &run, &o, status, &in_box)?
        };
        unfinished.end_box();
        drop(unfinished);
        out!();
        out!("run: {}  ({status}, exit {})", run.id, or_unknown(code));
        if got { self.show_run(&run) } else { Err(Failure::Exit(1)) }
    }

    fn new_run(&self) -> Res<Run> {
        let runs = self.state.join("runs");
        sys::make_private_dir(&self.state)?;
        sys::make_private_dir(&runs)?;
        let now = jiff::ZonedDateTime::now().strftime("%Y%m%d-%H%M%S").to_string();
        for n in 1..100 {
            let id = if n == 1 { now.clone() } else { format!("{now}-{n}") };
            let dir = runs.join(&id);
            match fs::create_dir(&dir) {
                Ok(()) => return Ok(Run { id, dir }),
                // A run that started in the same second
                Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {}
                Err(e) => return Err(e).about(dir.display()),
            }
        }
        fail!("could not create {}", runs.join(now).display())
    }

    /// Writes a small file for image/sandux/agent-run
    fn put(&self, name: &str, file: &str, text: &str) -> Res<()> {
        let mut cmd = self.engine.agent(&["-i"], name, &["sh", "-c", &format!("cat > {FOLDER}/{file}")]);
        let text = format!("{text}\n");
        let (ok, errors, ()) = exchange(&mut cmd, None, |mut to| drop(to.write_all(text.as_bytes())), drop)?;
        if ok { Ok(()) } else { fail!("could not pass the task to {name}\n{}", clean(errors.trim())) }
    }

    fn wait_for_work(&self, name: &str, minutes: u64) -> Res<&'static str> {
        let (mut worked, mut last) = (Duration::ZERO, Instant::now());
        loop {
            if quietly(&mut self.engine.agent(&[], name, &["test", "-f", &format!("{FOLDER}/exit")]), Some(secs(30)))? {
                return Ok("done");
            }
            if self.engine.is_gone(name)? {
                return Ok("box-stopped");
            }
            if worked >= secs(minutes * 60) {
                return Ok("timeout");
            }
            sleep(secs(5))?;
            // Count the time that really passed. A big jump means that the machine was asleep, and does not count
            worked += last.elapsed().min(secs(60));
            last = Instant::now();
        }
    }

    /// Takes the diff, the logs and the rest. False if there is no diff
    fn take_results(&self, name: &str, run: &Run, o: &Options, status: &str, in_box: &str) -> Res<bool> {
        let most = MAX_LOG.to_string();
        let log = self.take_from(name, 60, MAX_LOG, &["tail", "-c", &most, &format!("{FOLDER}/log")])?.0;
        run.write("log.txt", &clean(&String::from_utf8_lossy(&log)))?;
        let stream = self.take_from(name, 60, MAX_LOG, &["tail", "-c", &most, &format!("{FOLDER}/stream.jsonl")])?.0;
        if !stream.is_empty() {
            fs::write(run.dir.join("stream.jsonl"), stream).about(run.dir.display())?;
        }
        let head = |file: &str, count: u64| self.take_text(name, count, &["head", "-c", &count.to_string(), &format!("{FOLDER}/{file}")]);
        run.write_unless_empty("answer.txt", &head("answer", 65_000)?)?;
        self.take_extras(name, run)?;
        if o.mode == "dev" {
            run.write_unless_empty("blocked.txt", &self.blocked_list(name)?)?;
        }

        // Use the diff only if all of it arrived (half of one could still be applied, in part)
        let part = run.dir.join("changes.part");
        if self.take_file(name, &["/usr/local/lib/sandux/export", in_box], &part)? {
            sys::rename(&part, &run.dir.join("changes.patch")).about(part.display())?;
            // What could not go into the diff (unreadable files, empty git repositories made in the box and so on)
            run.write_unless_empty("missing.txt", &head("export.err", 8000)?)?;
            run.write_unless_empty("ignored.txt", &head("ignored", 8000)?)?;
            return Ok(true);
        }
        let _ = fs::remove_file(&part);
        run.write("status", &format!("{status}, no-changes-received"))?;
        info!("could not take the changes from the box (broken, slower than 5 min, or over {} MB)", MAX_PATCH >> 20);
        let work = run.dir.join("work.tar");
        if !o.keep {
            if self.take_file(name, &["tar", "-c", "-C", "/work", "--exclude=./.git", "--exclude=node_modules", "."], &work)? {
                info!("saved a plain copy of /work instead: {} (made by the AI; look before you use it)", work.display());
            } else {
                let _ = fs::remove_file(&work);
            }
        }
        Ok(false)
    }

    /// What a command in the box writes, with limits on time and size. And did all of it arrive?
    fn take_from(&self, name: &str, seconds: u64, max: u64, command: &[&str]) -> Res<(Vec<u8>, bool)> {
        let mut data = Vec::new();
        let mut cmd = self.engine.agent(&[], name, command);
        let whole = collect(cmd.stdin(Stdio::null()).stderr(Stdio::null()), Some(secs(seconds)), max, &mut data)?;
        Ok((data, whole))
    }
    fn take_text(&self, name: &str, max: u64, command: &[&str]) -> Res<String> {
        Ok(clean(&String::from_utf8_lossy(&self.take_from(name, 10, max, command)?.0)))
    }
    fn take_file(&self, name: &str, command: &[&str], to: &Path) -> Res<bool> {
        let mut file = fs::File::create(to).about(to.display())?;
        let mut cmd = self.engine.agent(&[], name, command);
        collect(cmd.stdin(Stdio::null()).stderr(Stdio::null()), Some(secs(300)), MAX_PATCH, &mut file)
    }

    /// Files that the run left in ~/out, apart from the diff (into out/ of the record)
    fn take_extras(&self, name: &str, run: &Run) -> Res<()> {
        let any = r#"[ -d ~/out ] && [ ! -L ~/out ] && [ -n "$(ls -A ~/out)" ]"#;
        if !quietly(&mut self.engine.agent(&[], name, &["bash", "-c", any]), Some(secs(10)))? {
            return Ok(());
        }
        let tmp = TempDir::new_in(&run.dir, "out.")?;
        match self.take_tree(name, "/home/agent/out", &tmp, MAX_PATCH, Some(secs(300))) {
            Ok(_) => sys::rename(&tmp.join("out"), &run.dir.join("out")).about(run.dir.display()),
            Err(Failure::Message(_)) => {
                info!("could not take the files that it left in ~/out (at most {} MB)", MAX_PATCH >> 20);
                Ok(())
            }
            Err(other) => Err(other),
        }
    }

    // ------------------------------------------------------------ the records
    fn all_runs(&self) -> Vec<Run> {
        let entries = fs::read_dir(self.state.join("runs")).into_iter().flatten().flatten();
        let mut all: Vec<_> = entries
            .filter(|e| e.path().is_dir())
            .map(|e| Run { id: e.file_name().to_string_lossy().into_owned(), dir: e.path() })
            .collect();
        all.sort_by(|a, b| a.id.cmp(&b.id));
        all
    }

    /// The run named in the argument, or else the latest one of the repository you are in, or else the latest of all
    pub fn pick_run(&self, wanted: Option<&str>) -> Res<Run> {
        let mut all = self.all_runs();
        if let Some(wanted) = wanted.filter(|w| !w.is_empty()) {
            return match all.into_iter().find(|r| r.id == wanted) {
                Some(run) => Ok(run),
                None => fail!("no such run: {}", clean(wanted)),
            };
        }
        let here = answer(git(Path::new(".")).args(["rev-parse", "--show-toplevel"]), None)?.unwrap_or_default();
        let here = here.trim_end_matches(['\n', '\r']);
        let at = all.iter().rposition(|r| !here.is_empty() && r.read("repo") == here);
        match at.or(all.len().checked_sub(1)) {
            Some(at) => Ok(all.swap_remove(at)),
            None => fail!("no runs yet"),
        }
    }

    pub fn runs(&self, args: &[String]) -> Res<()> {
        match args.first().map(String::as_str) {
            None => {}
            Some("rm") => return self.remove_runs(&args[1..]),
            Some(_) => fail!("usage: sandux runs   or   sandux runs rm RUN..."),
        }
        let all = self.all_runs();
        if all.is_empty() {
            out!("no runs yet");
            return Ok(());
        }
        out!("{:<17} {:<12} {:<20} TASK", "RUN", "STATUS", "REPOSITORY");
        for run in all {
            let status = if run.dir.join("applied").exists() { "applied".into() } else { or_unknown(run.read("status")) };
            let repo = or_unknown(run.read("repo"));
            let repo = Path::new(&repo).file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
            let task = clean(run.read("task").lines().next().unwrap_or_default());
            out!("{:<17} {:<12} {:<20} {}", run.id, status, first_chars(&repo, 20), first_chars(&task, 60));
        }
        Ok(())
    }

    fn remove_runs(&self, ids: &[String]) -> Res<()> {
        if ids.is_empty() {
            fail!("usage: sandux runs rm RUN...  (see sandux runs)");
        }
        let runs = ids.iter().map(|id| self.pick_run(Some(id))).collect::<Res<Vec<_>>>()?; // check them all before deleting any
        for run in runs {
            let name = run.read("box");
            if matches!(run.read("status").as_str(), "starting" | "running") && !name.is_empty() && self.engine.is_running(&name)? {
                fail!("{} is still running", run.id);
            }
            fs::remove_dir_all(&run.dir).about(run.dir.display())?;
            info!("deleted the record of {}", run.id);
        }
        Ok(())
    }
}

/// For a file that a shell reads
fn quoted(text: &str) -> String {
    format!("'{}'", text.replace('\'', r"'\''"))
}

/// Makes a tar of a commit, with every file exactly as git keeps it. (git archive would leave out files marked
/// export-ignore in .gitattributes, rewrite export-subst, and convert line endings and Git LFS files. Then the box would
/// differ from the original, and its diff could not be applied. image/sandux/prepare does the same in the box)
fn commit_tar(top: &Path, commit: &str, to: &Path) -> Res<()> {
    let file = fs::File::create(to).about(to.display())?;
    let time = answer(git(top).args(["log", "-1", "--format=%ct", commit]), None)?;
    let time = time.and_then(|t| t.trim().parse().ok()).unwrap_or(0);
    let mut list = Vec::new();
    if !collect(git(top).args(["ls-tree", "-r", "-z", "--full-tree", commit]).stdin(Stdio::null()), None, u64::MAX, &mut list)? {
        fail!("git ls-tree failed");
    }
    let entries = list.split(|&b| b == 0).filter(|e| !e.is_empty()).map(Entry::read).collect::<Option<Vec<_>>>();
    let Some(entries) = entries else { fail!("git ls-tree said something unexpected") };
    let request: String = entries.iter().filter(|e| e.mode != SUBMODULE).map(|e| format!("{}\n", e.id)).collect();
    let (ok, errors, written) = exchange(
        git(top).args(["cat-file", "--batch"]),
        None,
        |mut to| drop(to.write_all(request.as_bytes())),
        |from| write_tar(&entries, time, BufReader::new(from), BufWriter::with_capacity(1 << 16, file)),
    )?;
    if !ok {
        fail!("{}", if errors.trim().is_empty() { "git cat-file failed" } else { errors.trim() });
    }
    written.about("git cat-file")
}

const SUBMODULE: &str = "160000";
const LINK: &str = "120000";
struct Entry {
    mode: String,
    id: String,
    path: PathBuf,
}
impl Entry {
    /// "100644 blob ID TAB PATH"
    fn read(line: &[u8]) -> Option<Self> {
        let tab = line.iter().position(|&b| b == b'\t')?;
        let about = std::str::from_utf8(&line[..tab]).ok()?;
        let mut parts = about.split(' ');
        let (mode, id) = (parts.next()?.to_owned(), parts.nth(1)?.to_owned());
        #[cfg(unix)]
        let path = PathBuf::from(<std::ffi::OsStr as std::os::unix::ffi::OsStrExt>::from_bytes(&line[tab + 1..]));
        #[cfg(not(unix))]
        let path = PathBuf::from(std::str::from_utf8(&line[tab + 1..]).ok()?);
        Some(Entry { mode, id, path })
    }
}

/// `from`: "ID blob SIZE", the contents and a line break, for each entry that is not a submodule
fn write_tar(entries: &[Entry], time: u64, mut from: impl BufRead, to: impl Write) -> io::Result<()> {
    let odd = || io::Error::other("said something unexpected");
    let mut tar = Builder::new(to);
    for e in entries {
        let mut header = Header::new_gnu();
        header.set_mtime(time);
        header.set_size(0);
        header.set_mode(if e.mode == "100755" || e.mode == SUBMODULE { 0o755 } else { 0o644 });
        if e.mode == SUBMODULE {
            header.set_entry_type(tar::EntryType::Directory); // empty, as git leaves it too
            tar.append_data(&mut header, &e.path, io::empty())?;
            continue;
        }
        let mut line = String::new();
        from.read_line(&mut line)?;
        let mut parts = line.split_whitespace();
        let (id, kind, size) = (parts.next(), parts.next(), parts.next().and_then(|s| s.parse::<u64>().ok()));
        let Some(size) = size.filter(|_| id == Some(&e.id) && kind == Some("blob")) else { return Err(odd()) };
        let mut contents = (&mut from).take(size);
        if e.mode == LINK {
            let mut target = Vec::new();
            contents.read_to_end(&mut target)?;
            append_link(&mut tar, header, &e.path, &target)?;
        } else {
            header.set_size(size);
            tar.append_data(&mut header, &e.path, &mut contents)?;
        }
        let mut end = [0u8];
        from.read_exact(&mut end)?;
        if end != *b"\n" {
            return Err(odd());
        }
    }
    tar.into_inner()?.flush()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn text() {
        assert_eq!(first_chars("日本語です", 3), "日本語");
        assert_eq!(first_chars("ab", 3), "ab");
        assert_eq!(quoted("a'b $c"), r"'a'\''b $c'");
    }

    #[test]
    fn options() {
        let parse = |args: &[&str]| Options::parse(args.iter().map(|&a| a.to_owned()).collect());
        let o = parse(&["--command", "x", "--timeout", "08", "--budget", "0.50", "--keep"]).unwrap();
        assert_eq!((o.minutes, o.keep, o.command.as_str()), (8, true, "x"));
        assert_eq!(parse(&["--command", "x", "--", "-do", "it"]).unwrap().task, "-do it");
        for bad in [
            &["--timeout", "0"][..],
            &["--timeout", "1h"],
            &["--budget", "5x"],
            &["--budget", "."],
            &["--allow", "a/b"],
            &["--mode"],
            &["--what"],
        ] {
            assert!(parse(&[&["--command", "x"], bad].concat()).is_err(), "{bad:?}");
        }
        assert!(parse(&[]).is_err());
    }

    /// The tar of a commit gives back exactly what git keeps, whatever .gitattributes says
    #[cfg(unix)]
    #[test]
    fn tar_of_a_commit() {
        let dir = TempDir::new().unwrap();
        let (repo, copy) = (dir.join("repo"), dir.join("copy"));
        let sh = |script: &str| {
            let ok = std::process::Command::new("bash")
                .args(["-ec", script, "-"])
                .args([&repo, &copy])
                .env("GIT_CONFIG_GLOBAL", "/dev/null")
                .env("GIT_CONFIG_NOSYSTEM", "1")
                .status()
                .unwrap()
                .success();
            assert!(ok, "{script}");
        };
        let long = "n".repeat(130);
        sh(&format!(
            r#"git init -q "$1"; cd "$1"; mkdir -p tests a/{long}
               printf 'tests export-ignore\n*.sub export-subst\n*.txt text eol=crlf\n*.lfs filter=lfs\n' > .gitattributes
               echo t > tests/t; echo '$Format:%H$' > v.sub; printf 'a\nb\n' > e.txt; printf 'one\0two' > b.lfs
               echo run > x; chmod +x x; : > empty; echo é > "日本 語"; echo l > a/{long}/{long}
               ln -s a//b/./c l1; ln -s {long}/{long} l2; ln -s nowhere "$(printf 'n\nl')"
               git -c filter.lfs.clean=cat add -A; git -c user.name=t -c user.email=t@t commit -qm x"#
        ));
        let commit = answer(git(&repo).args(["rev-parse", "HEAD"]), None).unwrap().unwrap();
        commit_tar(&repo, commit.trim(), &dir.join("base.tar")).unwrap();
        // As image/sandux/prepare does it: the tree must be the same
        sh(r#"mkdir "$2"; cd "$2"; tar -xf ../base.tar; git init -q; mkdir -p .git/info
              echo '* -text -eol -ident -filter -working-tree-encoding' > .git/info/attributes; git add -A -f
              [ "$(git write-tree)" = "$(git -C "$1" rev-parse 'HEAD^{tree}')" ]"#);
    }

    /// Links are passed on as they are, wherever they point. (Read here rather than unpacked: tar may refuse to make them)
    #[test]
    fn links_in_the_tar() {
        let long = format!("../{}", "x/".repeat(80));
        let targets = ["/etc/passwd", "a//b/./c", &long, "é\nx"];
        let entries: Vec<_> =
            (0..targets.len()).map(|i| Entry { mode: LINK.into(), id: format!("id{i}"), path: format!("d/l{i}").into() }).collect();
        let from: String = targets.iter().enumerate().map(|(i, t)| format!("id{i} blob {}\n{t}\n", t.len())).collect();
        let mut tar = Vec::new();
        write_tar(&entries, 1, from.as_bytes(), &mut tar).unwrap();
        let mut archive = tar::Archive::new(&tar[..]);
        let read = archive.entries().unwrap().map(|e| {
            let e = e.unwrap();
            assert!(e.header().entry_type().is_symlink());
            (String::from_utf8(e.path_bytes().into()).unwrap(), String::from_utf8(e.link_name_bytes().unwrap().into()).unwrap())
        });
        assert_eq!(
            read.collect::<Vec<_>>(),
            targets.iter().enumerate().map(|(i, t)| (format!("d/l{i}"), (*t).to_owned())).collect::<Vec<_>>()
        );
        // Contents that do not belong to the entry
        assert!(write_tar(&entries[1..], 1, from.as_bytes(), &mut Vec::new()).is_err());
    }
}
