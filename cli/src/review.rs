//! sandux diff and apply: what a run changed, and what to look out for before taking it in.

use crate::access::known_host;
use crate::boxes::Sandux;
use crate::run::{Run, first_chars};
use crate::sys::{self, About, Failure, Res, TempDir, clean, clean_name, collect, exchange, quietly};
use crate::{fail, info, out};
use std::collections::HashMap;
use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

/// git in a repository of the user's, without hooks
pub fn git(top: &Path) -> Command {
    let mut cmd = Command::new("git");
    cmd.arg("-C").arg(top).args(["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false"]);
    cmd
}

struct Change {
    old_mode: String,
    mode: String,
    status: char,
    path: String,
    /// Lines added and deleted. None if git takes it for a binary
    lines: Option<(String, String)>,
    content: Content,
}
#[derive(Clone, Default)]
struct Content {
    binary: bool,
    /// Has characters that change the order of the text on the screen
    reordered: bool,
    /// Where it points, if it is a link
    target: String,
}
const GONE: &str = "000000";

/// Has the local git work out what applying the diff would do. It really applies it to a copy of the original commit (a
/// temporary index) and compares, so tricks in the patch cannot fool it. Changes neither repository nor folder.
/// Err: the diff cannot be examined, and what git says about it
fn examine(top: &Path, base: &str, patch: &Path) -> Res<Result<Vec<Change>, String>> {
    let tmp = TempDir::new()?;
    let objects = sys::answer(git(top).args(["rev-parse", "--git-path", "objects"]), None)?;
    let Some(objects) = objects.and_then(|o| top.join(o.trim_end()).canonicalize().ok()) else {
        return Ok(Err(format!("{} is not a git repository any more", top.display())));
    };
    fs::create_dir(tmp.join("objects"))?;
    let temporary = || {
        let mut cmd = git(top);
        cmd.env("GIT_ALTERNATE_OBJECT_DIRECTORIES", &objects);
        cmd.env("GIT_OBJECT_DIRECTORY", tmp.join("objects")).env("GIT_INDEX_FILE", tmp.join("index"));
        cmd
    };
    for args in [
        vec!["read-tree".as_ref(), base.as_ref()],
        vec!["apply".as_ref(), "--cached".as_ref(), "--whitespace=nowarn".as_ref(), patch.as_os_str()],
    ] {
        let mut cmd = temporary();
        cmd.args(args);
        let (ok, said) = sys::everything(cmd, None)?;
        if !ok {
            return Ok(Err(said));
        }
    }
    let list = |more: &[&str]| -> Res<Option<Vec<u8>>> {
        let mut data = Vec::new();
        let mut cmd = temporary();
        cmd.args(["diff-index", "--cached", "--no-renames"]).args(more).args(["-z", base]).stdin(Stdio::null());
        Ok(collect(&mut cmd, None, u64::MAX, &mut data)?.then_some(data))
    };
    let (Some(raw), Some(numbers)) = (list(&["--no-abbrev", "--raw"])?, list(&["--no-ext-diff", "--no-textconv", "--numstat"])?) else {
        return Ok(Err("git diff-index failed".into()));
    };
    let mut changes = Vec::new();
    let mut ids = Vec::new();
    let mut numbers = numbers.split(|&b| b == 0);
    let mut raw = raw.split(|&b| b == 0);
    while let (Some(about), Some(path)) = (raw.next().filter(|a| !a.is_empty()), raw.next()) {
        // ":100644 100644 OLD_ID NEW_ID M", and "3 TAB 1 TAB path"
        let about = String::from_utf8_lossy(about).into_owned();
        let parts: Vec<_> = about.trim_start_matches(':').split(' ').collect();
        let count = String::from_utf8_lossy(numbers.next().unwrap_or_default()).into_owned();
        let mut count = count.split('\t').map(str::to_owned);
        let [old_mode, mode, _, id, status] = parts[..] else { return Ok(Err("git diff-index said something unexpected".into())) };
        ids.push(id.to_owned());
        changes.push(Change {
            old_mode: old_mode.into(),
            mode: mode.into(),
            status: status.chars().next().unwrap_or('?'),
            path: String::from_utf8_lossy(path).into_owned(),
            lines: count.next().zip(count.next()).filter(|(added, _)| added != "-"),
            content: Content::default(),
        });
    }
    // Look into all new contents ourselves. What git calls binary depends on .gitattributes, which the diff may change, and
    // on the first 8000 bytes
    let wanted: Vec<&String> =
        changes.iter().zip(&ids).filter(|(c, _)| c.mode.starts_with("100") || c.mode == "120000").map(|(_, id)| id).collect();
    let mut cmd = temporary();
    cmd.args(["cat-file", "--batch"]);
    let request: String = wanted.iter().map(|id| format!("{id}\n")).collect();
    let (ok, said, found) =
        exchange(&mut cmd, None, |mut to| drop(to.write_all(request.as_bytes())), |from| look_into(BufReader::new(from)))?;
    let Some(found) = found.filter(|f| ok && wanted.iter().all(|id| f.contains_key(*id))) else {
        return Ok(Err(if said.is_empty() { "git cat-file failed".into() } else { said }));
    };
    for (change, id) in changes.iter_mut().zip(&ids) {
        if let Some(content) = found.get(id) {
            change.content = content.clone();
        }
    }
    Ok(Ok(changes))
}

/// Reads what git cat-file --batch writes: "ID blob SIZE", the contents, and a line break, for each
fn look_into(mut from: impl BufRead) -> Option<HashMap<String, Content>> {
    let mut found = HashMap::new();
    loop {
        let mut head = String::new();
        if from.read_line(&mut head).ok()? == 0 {
            return Some(found);
        }
        let mut parts = head.split_whitespace();
        let (id, size) = (parts.next()?.to_owned(), parts.nth(1)?.parse::<u64>().ok()?);
        let mut content = Content::default();
        // In pieces, since a file can be large. `last` carries over what may be the first part of a character
        let (mut left, mut buffer, mut last) = (size, vec![0u8; 1 << 16], Vec::new());
        while left > 0 {
            let n = usize::try_from(left).unwrap_or(usize::MAX).min(buffer.len());
            from.read_exact(&mut buffer[..n]).ok()?;
            left -= n as u64;
            last.extend_from_slice(&buffer[..n]);
            content.binary |= buffer[..n].contains(&0);
            content.reordered |= last.windows(3).any(|w| matches!(w, [0xe2, 0x80, 0xaa..=0xae] | [0xe2, 0x81, 0xa6..=0xa9]));
            if content.target.len() < 4096 {
                content.target.push_str(&String::from_utf8_lossy(&buffer[..n.min(4096)]));
            }
            last.drain(..last.len().saturating_sub(2));
        }
        from.read_exact(&mut [0u8]).ok()?;
        found.insert(id, content);
    }
}

/// The list of changes, and what to look out for
fn describe(changes: &[Change]) -> (Vec<String>, Vec<String>) {
    let (mut list, mut warnings) = (Vec::new(), Vec::new());
    for c in changes {
        let path = clean_name(&c.path);
        let mut notes = Vec::new();
        let mut warn = |what: &str| warnings.push(format!("  ! {what}: {path}"));
        match c.status {
            'A' => notes.push("new".to_owned()),
            'D' => notes.push("deleted".to_owned()),
            _ if c.old_mode != c.mode => notes.push(format!("type or mode changed {} -> {}", c.old_mode, c.mode)),
            _ => {}
        }
        match c.mode.as_str() {
            "120000" => {
                notes.push("link".into());
                warnings.push(format!("  ! symbolic link (check where it points): {path} -> {}", clean_name(&c.content.target)));
            }
            "160000" => {
                notes.push("submodule".into());
                warn("a submodule, or another git repository made in the box (its contents are not in the diff)");
            }
            "100755" if c.status != 'A' && c.old_mode == "100755" => warn("the contents of an executable file changed"),
            "100755" => {
                notes.push("executable".into());
                warn("a new or newly executable file");
            }
            _ => {}
        }
        if c.mode != GONE {
            let mut warn = |what: &str| warnings.push(format!("  ! {what}: {path}"));
            if c.lines.is_none() && c.mode != "160000" || (c.content.binary && c.mode != "120000") {
                warn("binary file (its contents cannot be checked)");
            } else if c.content.reordered {
                warn("has characters that change the order of the text, so it may not be what it looks like");
            }
        }
        // Deleting such a file matters too (an .npmrc that turned scripts off, say)
        if let Some(what) = file_warning(&c.path) {
            warnings.push(format!("  ! {what}{}: {path}", if c.status == 'D' { " (deleted)" } else { "" }));
        }
        let notes = if notes.is_empty() { String::new() } else { format!("  [{}]", notes.join(", ")) };
        list.push(match &c.lines {
            None => format!("  bin         {path}{notes}"),
            Some((added, deleted)) => format!("  +{added:<4} -{deleted:<4} {path}{notes}"),
        });
    }
    (list, warnings)
}

impl Sandux {
    pub fn diff(&self, args: &[String]) -> Res<()> {
        self.show_run(&self.pick_run(args.first().map(String::as_str))?)
    }

    /// Everything about a run: what Claude said, other files, blocked hosts, and the diff
    pub fn show_run(&self, run: &Run) -> Res<()> {
        let (answer, answer_file) = (run.read("answer.txt"), run.dir.join("answer.txt"));
        if !answer.is_empty() {
            out!("== What Claude said at the end");
            answer.lines().take(40).for_each(|l| out!("  {}", clean(l)));
            if answer.lines().count() > 40 {
                out!("  ... (the rest is in {})", answer_file.display());
            }
        }
        let extras = run.dir.join("out");
        if extras.is_dir() {
            let mut files = Vec::new();
            list_files(&extras, "", &mut files);
            files.sort();
            out!("== Other files that it left ({}, in {})", files.len(), extras.display());
            files.iter().take(8).for_each(|f| out!("  {}", clean_name(f)));
            if files.len() > 8 {
                out!("  ...");
            }
        }
        let blocked = run.read("blocked.txt");
        let hosts: Vec<_> = blocked.lines().filter_map(|l| l.split('\t').nth(2)).filter(|h| known_host(h).is_none()).collect();
        if !hosts.is_empty() {
            out!("== Hosts that it tried and may not reach (to allow some: sandux run --allow HOST,...)");
            out!("  {}", first_chars(&clean_name(&hosts.join(" ")), 400));
        }
        if self.show_diff(run)? { Ok(()) } else { Err(Failure::Exit(1)) }
    }

    /// A list and warnings to read before applying the diff. False if it cannot be examined (apply then refuses)
    fn show_diff(&self, run: &Run) -> Res<bool> {
        let (top, base, patch) = (PathBuf::from(run.read("repo")), run.read("base"), run.dir.join("changes.patch"));
        let applied = run.read("applied");
        let applied = if applied.is_empty() { applied } else { format!("  (applied {applied})") };
        out!("== {}  repository: {}{applied}", run.id, top.display());
        out!("   task: {}", first_chars(&clean(run.read("task").lines().next().unwrap_or_default()), 70));
        let Ok(about) = fs::metadata(&patch) else {
            out!("The diff was not received (status: {})", crate::boxes::or_unknown(run.read("status")));
            return Ok(false);
        };
        let missing = run.read("missing.txt");
        if !missing.is_empty() {
            out!("-- ! Some things are not in the diff (messages from git in the box)");
            missing.lines().take(20).for_each(|l| out!("  {}", clean(l)));
        }
        let ignored = run.read("ignored.txt");
        if !ignored.is_empty() {
            out!("-- New files that .gitignore keeps out of the diff");
            ignored.lines().take(10).for_each(|l| out!("  {}", clean(l)));
            if ignored.lines().count() > 10 {
                out!("  ... (the rest is in {})", run.dir.join("ignored.txt").display());
            }
        }
        if about.len() == 0 {
            out!("No changes");
            return Ok(true);
        }
        out!("-- Changed files (lines added / deleted)");
        let fine = match examine(&top, &base, &patch)? {
            Ok(changes) => {
                let (list, warnings) = describe(&changes);
                list.iter().for_each(|l| out!("{l}"));
                if !warnings.is_empty() {
                    out!("-- Check before applying");
                    warnings.iter().for_each(|w| out!("{w}"));
                }
                true
            }
            Err(said) => {
                let numbers = sys::answer(git(&top).args(["apply", "--numstat"]).arg(&patch), None)?.unwrap_or_default();
                numbers.lines().for_each(|l| out!("  {}", clean(l)));
                let said: Vec<_> = said.trim_end().lines().collect();
                said[said.len().saturating_sub(5)..].iter().for_each(|l| out!("  {}", clean(l)));
                out!(
                    "  ! This diff does not apply to its original commit ({} in {}), so it could not be examined. It cannot be applied",
                    first_chars(&base, 12),
                    top.display()
                );
                false
            }
        };
        out!("-- Full diff: {}", patch.display());
        if fine {
            out!("   To apply it: sandux apply {}  (npm install, builds and so on are not run)", run.id);
        }
        Ok(fine)
    }

    pub fn apply(&self, args: &[String]) -> Res<()> {
        let run = self.pick_run(args.first().map(String::as_str))?;
        let patch = run.dir.join("changes.patch");
        if fs::metadata(&patch).map_or(0, |m| m.len()) == 0 {
            fail!("no changes in {}", run.id);
        }
        let (top, base) = (PathBuf::from(run.read("repo")), run.read("base"));
        if !self.show_diff(&run)? {
            fail!("the changes could not be checked; nothing was changed");
        }
        out!();
        let head = sys::answer(git(&top).args(["rev-parse", "HEAD"]), None)?.unwrap_or_default();
        if head.trim() != base {
            info!("note: {} has moved on since this run started (the patch may not apply cleanly)", top.display());
        }
        let apply = |more: &[&str]| -> Res<bool> {
            let mut cmd = git(&top);
            cmd.arg("apply").args(more).arg(&patch);
            let (ok, said) = sys::everything(cmd, None)?;
            // git repeats lines of the diff when it does not like them
            let _ = std::io::stderr().write_all(clean(&said).as_bytes());
            Ok(ok)
        };
        if !apply(&["--check"])? {
            fail!("the patch does not apply to {}; nothing was changed", top.display());
        }
        if !sys::confirm(&format!("Apply to {}?", top.display()))? {
            out!("Not applied");
            return Ok(());
        }
        if !apply(&[])? {
            fail!("could not apply the patch (check with git status)");
        }
        let now = jiff::ZonedDateTime::now().strftime("%F %T").to_string();
        fs::write(run.dir.join("applied"), format!("{now}\n")).about(run.dir.display())?;
        out!("Applied (not committed yet; check with git diff)");
        Ok(())
    }
}

/// Are there changes that are not committed?
pub fn has_changes(top: &Path) -> Res<bool> {
    Ok(sys::answer(git(top).args(["status", "--porcelain"]), None)?.is_some_and(|s| !s.is_empty()))
}
pub fn uses_lfs(top: &Path, commit: &str) -> Res<bool> {
    quietly(git(top).args(["grep", "-qI", "filter=lfs", commit, "--", ".gitattributes", "*/.gitattributes"]), None)
}

fn list_files(dir: &Path, name: &str, all: &mut Vec<String>) {
    for e in fs::read_dir(dir).into_iter().flatten().flatten() {
        let path = format!("{name}{}", e.file_name().to_string_lossy());
        if e.file_type().is_ok_and(|t| t.is_dir()) {
            list_files(&e.path(), &format!("{path}/"), all);
        } else {
            all.push(path);
        }
    }
}

// ---------------------------------------------------------------- kinds of file to look out for
const GIT: &str = "tries to change Git's own files";
const SERVER: &str = "runs on a server, such as GitHub Actions";
const AGENTS: &str = "settings or instructions that your own AI agents read";
const TOOLS: &str = "settings that tools read by themselves, for example when you open the folder";
const INSTALL: &str = "runs when you build or install";
const BUILD: &str = "runs when you build, install or test";

/// By the whole path, which starts with a / (the top of the repository)
const PATHS: &[(&str, &str)] = &[
    (GIT, "*/.git/*"),
    (
        SERVER,
        "/.github/* /.gitlab-ci.yml /.circleci/* /.gitea/* /.forgejo/* /.woodpecker/* /azure-pipelines*.yml /jenkinsfile /.travis.yml
         /.drone.yml /.cirrus.yml /.appveyor.yml /appveyor.yml /bitbucket-pipelines.yml /.buildkite/* /.gitlab/* */action.yml */action.yaml",
    ),
    (
        AGENTS,
        "*/.claude/* */.cursor/* */.codex/* */.gemini/* */.agents/* */.claude-plugin/* */.windsurf/* */.clinerules* */.roo/* */.kiro/*
         */.opencode/* */.continue/*",
    ),
    (
        TOOLS,
        "*/.vscode/* */.idea/* */.zed/* */.devcontainer/* */.husky/* */.githooks/* */.vim/* */.mise/* */mise/config*.toml */.config/mise*",
    ),
    (INSTALL, "*/.cargo/* */gradle/wrapper/* */.yarn/* */.mvn/* */node_modules/*"),
];

/// By the name of the file
const NAMES: &[(&str, &str)] = &[
    ("Git settings", ".gitattributes .gitmodules .gitignore .gitconfig"),
    (
        AGENTS,
        "claude.md claude.local.md agents.md agents.override.md gemini.md skill.md .mcp.json opencode.json* .aider* .cursorrules
         .windsurfrules copilot-instructions.md",
    ),
    (
        TOOLS,
        ".envrc .env .env.* mise.toml mise.*.toml .mise.toml .mise.*.toml .tool-versions .pre-commit-config.yaml lefthook.y*ml
         .lefthook.y*ml *.code-workspace .vimrc .exrc .nvim.lua .lldbinit .gdbinit .bashrc .zshrc .profile .nvmrc .bash_profile
         .bash_login .zshenv .zprofile .zlogin .inputrc .nvimrc .dir-locals.el .curlrc .wgetrc .python-version .ruby-version
         .node-version .lintstagedrc* .huskyrc*",
    ),
    (
        BUILD,
        "package.json package-lock.json npm-shrinkwrap.json yarn.lock pnpm-lock.yaml pnpm-workspace.yaml bun.lock* bunfig.toml .npmrc
         .yarnrc* .pnp.* .pnpmfile.* deno.json* makefile gnumakefile *.mk cmakelists.txt *.cmake meson.build configure justfile .justfile
         taskfile.y*ml rakefile gemfile* *.gemspec build.rs cargo.toml cargo.lock rust-toolchain* go.mod go.sum setup.py setup.cfg
         pyproject.toml requirements*.txt pipfile* poetry.lock uv.lock uv.toml tox.ini noxfile.py conftest.py *.pth *.gradle *.gradle.kts
         gradlew* gradle.properties mvnw* pom.xml composer.json composer.lock podfile* *.podspec package.swift project.pbxproj *.xcscheme
         containerfile* dockerfile* *.dockerfile docker-compose*.y*ml compose*.y*ml flake.nix flake.lock shell.nix default.nix workspace*
         module.bazel build build.bazel *.bzl .bazelrc vagrantfile tiltfile brewfile sconstruct sconscript wscript build.xml build.sbt
         *.sln *.slnx *.csproj *.fsproj *.vbproj *.props *.targets build.zig* mix.exs .mocharc* .stylelintrc* .pylintrc pylintrc
         pytest.ini .pytest.ini sitecustomize.py usercustomize.py .bazelversion *.nix *.tf *.tfvars *.config.js *.config.cjs *.config.mjs
         *.config.ts *.config.cts *.config.mts .eslintrc* .babelrc* .prettierrc* gulpfile.* gruntfile.*",
    ),
    ("shell script", "*.sh *.command *.zsh *.bash *.fish *.ps1 *.bat *.cmd *.applescript *.scpt"),
];

/// What to look out for in a file with this path. Case is ignored (as on a Mac's file system, where MAKEFILE works in place
/// of Makefile), and so are letters that such a file system takes for plain ones (a long s, the Kelvin sign, joined letters)
pub fn file_warning(path: &str) -> Option<&'static str> {
    let mut plain = String::with_capacity(path.len() + 1);
    plain.push('/');
    for c in path.chars() {
        match c {
            '\u{17f}' => plain.push('s'),
            '\u{212a}' => plain.push('k'),
            'ß' | 'ẞ' => plain.push_str("ss"),
            'ﬀ' => plain.push_str("ff"),
            'ﬁ' => plain.push_str("fi"),
            'ﬂ' => plain.push_str("fl"),
            'ﬃ' => plain.push_str("ffi"),
            'ﬄ' => plain.push_str("ffl"),
            'ﬅ' | 'ﬆ' => plain.push_str("st"),
            _ => plain.push(c.to_ascii_lowercase()),
        }
    }
    let name = plain.rsplit('/').next().unwrap_or_default();
    let find = |table: &[(&'static str, &str)], text: &str| {
        table.iter().find(|(_, patterns)| patterns.split_whitespace().any(|p| matches(p, text))).map(|(what, _)| *what)
    };
    find(PATHS, &plain).or_else(|| find(NAMES, name))
}

/// Does the text match the pattern, in which * stands for anything?
fn matches(pattern: &str, text: &str) -> bool {
    let mut parts = pattern.split('*');
    let first = parts.next().unwrap_or_default();
    let Some(mut rest) = text.strip_prefix(first) else { return false };
    let mut parts: Vec<_> = parts.collect();
    let Some(last) = parts.pop() else { return rest.is_empty() };
    for part in parts {
        let Some(at) = rest.find(part) else { return false };
        rest = &rest[at + part.len()..];
    }
    rest.ends_with(last)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn patterns() {
        for (pattern, text) in [
            ("a", "a"),
            ("*", ""),
            ("*.sh", "x.sh"),
            ("a*b*c", "a1b2c"),
            ("*/x/*", "/a/x/y"),
            ("lefthook.y*ml", "lefthook.yml"),
            ("a*", "a"),
        ] {
            assert!(matches(pattern, text), "{pattern} {text}");
        }
        for (pattern, text) in [("a", "ab"), ("*.sh", "x.shx"), ("a*bc*c", "abc"), ("*/x/*", "x/y"), ("ab*b", "ab")] {
            assert!(!matches(pattern, text), "{pattern} {text}");
        }
    }

    #[test]
    fn warnings_by_name() {
        for (path, what) in [
            (".github/workflows/日本語.yml", Some(SERVER)),
            ("sub/.github/x", None),
            ("pkg/.vscode/tasks.json", Some(TOOLS)),
            (".v\u{17f}code/tasks.json", Some(TOOLS)),
            ("Make\u{fb01}le", Some(BUILD)),
            ("gnuMAKEfile", Some(BUILD)),
            (".GIT/hooks/x", Some(GIT)),
            ("a/b/evil é.sh", Some("shell script")),
            ("CLAUDE.md", Some(AGENTS)),
            ("src/main.rs", None),
            ("README.md", None),
            ("node_modules/x/index.js", Some(INSTALL)),
            ("x/vite.config.ts", Some(BUILD)),
            (".gitignore", Some("Git settings")),
        ] {
            assert_eq!(file_warning(path), what, "{path}");
        }
    }

    #[test]
    fn contents() {
        let batch = |data: &[u8]| [format!("abc blob {}\n", data.len()).as_bytes(), data, b"\n"].concat();
        let look = |data: &[u8]| look_into(&batch(data)[..]).unwrap()["abc"].clone();
        assert!(look(b"text\0").binary && !look(b"text").binary);
        assert!(look("a\u{202e}b".as_bytes()).reordered && !look("aéb".as_bytes()).reordered);
        // Split over two pieces
        let mut late = vec![b'x'; (1 << 16) - 1];
        late.extend("\u{2066}\0".as_bytes());
        assert!(look(&late).reordered && look(&late).binary);
        assert_eq!(look(b"../x").target, "../x");
        assert!(look_into(&b"abc missing\n"[..]).is_none());
        assert!(look_into(&b"abc blob 10\nshort\n"[..]).is_none());
    }
}
