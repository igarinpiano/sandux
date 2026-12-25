//! Where install.sh puts things, and how to update and remove them.

use crate::boxes::{BASE_TAG, Sandux, env_or, home, state_dir};
use crate::engine::{Engine, Kind, PREFIX};
use crate::sys::{self, Failure, Res, TempDir, answer, openly, quietly};
use crate::{fail, info, out};
use std::collections::BTreeSet;
use std::fs;
use std::path::PathBuf;
use std::process::{Command, Stdio};

const LABEL: &str = "label=org.opencontainers.image.source=https://github.com/igarinpiano/sandux"; // from the Containerfile
const OLD: &str = "sandux is still the old version";

struct Installed {
    /// Holds bin/sandux, VERSION, and SOURCE (where it came from)
    app: PathBuf,
    /// The entry point: a link to bin/sandux
    link: PathBuf,
}
impl Installed {
    fn find() -> Res<Self> {
        let home = home()?;
        let data = env_or("XDG_DATA_HOME", &home.join(".local/share").display().to_string());
        Ok(Installed { app: PathBuf::from(data).join("sandux"), link: home.join(".local/bin/sandux") })
    }
    fn program(&self) -> PathBuf {
        self.app.join("bin").join("sandux")
    }
    /// Is this the installed one that is running? (And not one just built, say)
    fn is_running(&self) -> bool {
        let real = |p: PathBuf| p.canonicalize().ok();
        std::env::current_exe().ok().and_then(real).is_some_and(|me| real(self.program()) == Some(me))
    }
}

pub fn version() -> Res<()> {
    // install.sh writes down which one it is, next to bin/ (and asks for it before it puts everything in place)
    let me = std::env::current_exe().and_then(|me| me.canonicalize()).unwrap_or_default();
    let written = me.ancestors().nth(2).map(|app| sys::read(app.join("VERSION")));
    out!("sandux {}", written.filter(|v| !v.is_empty()).unwrap_or_else(|| env!("SANDUX_VERSION").to_owned()));
    Ok(())
}

/// Updates sandux itself from where it was installed, then lets the new version update the image
pub fn update(args: &[String]) -> Res<()> {
    if !args.is_empty() {
        fail!("usage: sandux update");
    }
    let installed = Installed::find()?;
    if !installed.is_running() {
        fail!(
            "this sandux was not installed with install.sh. If you built it from a clone, run git pull and build it again, then run sandux pull"
        );
    }
    let source = sys::read(installed.app.join("SOURCE"));
    let _tmp;
    let script = if source.is_empty() || source == "web" {
        let tmp = TempDir::new()?;
        let script = tmp.join("install.sh");
        let mut curl = Command::new("curl");
        curl.args(["-fsSL", "--proto", "=https", "-o"]).arg(&script);
        curl.arg("https://raw.githubusercontent.com/igarinpiano/sandux/main/install.sh");
        if !openly(&mut curl)? {
            fail!("could not download it. {OLD}");
        }
        _tmp = tmp;
        script
    } else {
        let clone = PathBuf::from(&source);
        if !clone.join("install.sh").is_file() {
            fail!("the clone it was installed from is gone: {source} (run ./install.sh in another clone to update from there)");
        }
        // With another branch checked out, going on could install work in progress, or miss the new version on main
        let branch = answer(Command::new("git").arg("-C").arg(&clone).args(["symbolic-ref", "--short", "-q", "HEAD"]), None)?;
        let branch = branch.as_deref().map_or("no branch", str::trim);
        if branch != "main" {
            fail!("the clone is not on main (it is on {branch}).\n  Run this, then try again: git -C '{source}' switch main");
        }
        info!("updating the clone {source}");
        // --ff-only: when local changes are in the way, stop without changing anything
        if !openly(Command::new("git").arg("-C").arg(&clone).args(["pull", "--ff-only"]))? {
            fail!("could not update the clone. {OLD}");
        }
        clone.join("install.sh")
    };
    if !openly(Command::new("/bin/bash").arg(script).env("SANDUX_UPDATING", "1"))? {
        fail!("could not update. {OLD}");
    }
    if openly(Command::new(installed.link).arg("pull"))? { Ok(()) } else { Err(Failure::Exit(1)) }
}

impl Sandux {
    /// Images that sandux made or fetched
    fn images(&self) -> Res<Vec<String>> {
        let args: &[&str] =
            if self.engine.is_apple() { &["image", "list", "--quiet"] } else { &["image", "ls", "--format", "{{.Repository}}:{{.Tag}}"] };
        let all = answer(&mut self.engine.command(args), None)?.unwrap_or_default();
        let ours = |image: &&str| {
            let name = image.strip_prefix("docker.io/library/").unwrap_or(image);
            let name = name.strip_prefix("localhost/").unwrap_or(name);
            name == self.image || name == BASE_TAG || name.strip_prefix(&self.remote).is_some_and(|tag| tag.starts_with(':'))
        };
        Ok(all.lines().filter(ours).map(str::to_owned).collect::<BTreeSet<_>>().into_iter().collect())
    }
    /// Old images of sandux that an update left without a name (told apart by the label)
    fn count_old_images(&self) -> Res<usize> {
        if self.engine.is_apple() {
            return Ok(0);
        }
        let args = ["image", "ls", "--quiet", "--filter", "dangling=true", "--filter", LABEL];
        Ok(answer(&mut self.engine.command(args), None)?.unwrap_or_default().lines().collect::<BTreeSet<_>>().len())
    }
}

pub fn uninstall(args: &[String]) -> Res<()> {
    let (mut dry, mut yes) = (false, false);
    for a in args {
        match a.as_str() {
            "--dry-run" => dry = true,
            "--yes" | "-y" => yes = true,
            _ => fail!("usage: sandux uninstall [--dry-run] [--yes]"),
        }
    }
    let engine = Engine::find()?;
    let sandux = engine.map(Sandux::new).transpose()?;
    let (mut boxes, mut images, mut old) = (Vec::new(), Vec::new(), 0);
    if let Some(s) = &sandux {
        // If it is not running, going on could miss boxes that are still there (perhaps with an API key in them)
        if !s.engine.is_up()? {
            fail!(
                "{} is not running, so there is no telling whether boxes are left. Start it, then try again{}",
                s.engine.program(),
                if s.engine.is_apple() { " (container system start)" } else { "" }
            );
        }
        (boxes, images, old) = (s.engine.all_boxes()?, s.images()?, s.count_old_images()?);
    }
    // Boxes made with another backend cannot be seen from here
    let state = state_dir()?;
    for entry in fs::read_dir(&state).into_iter().flatten().flatten() {
        let other = sys::read(entry.path().join("backend"));
        if entry.file_name().to_string_lossy().starts_with(PREFIX) && !other.is_empty() && engine.is_some_and(|e| e.name() != other) {
            fail!("there are boxes made with {other} too. First run: SANDUX_BACKEND={other} sandux uninstall");
        }
    }
    let runs = fs::read_dir(state.join("runs")).into_iter().flatten().flatten().filter(|e| e.path().is_dir()).count();
    let here = Installed::find()?;
    let is_installed = here.app.join("VERSION").is_file();
    let is_running = here.is_running();

    out!("{}", if dry { "sandux uninstall would delete:" } else { "This will be deleted, for good:" });
    if engine.is_none() {
        out!("  (nothing to run boxes with was found, so boxes and images were not checked)");
    }
    boxes.iter().for_each(|b| out!("  box       {b} (and the files in it)"));
    images.iter().for_each(|i| out!("  image     {i}"));
    if old > 0 {
        out!("  image     {old} old one(s) left by updates");
    }
    if state.is_dir() {
        out!("  records   {} (passwords, {runs} diff(s) received by run)", state.display());
    }
    if is_installed {
        out!("  sandux    {} and {}", here.app.display(), here.link.display());
    }
    if dry {
        out!("(--dry-run: nothing was deleted)");
        return Ok(());
    }
    if !yes && !sys::confirm("Delete?")? {
        out!("Nothing was deleted");
        return Ok(());
    }

    let mut left = false;
    if let Some(s) = &sandux {
        for name in &boxes {
            left |= !s.remove(name)?;
        }
        if left {
            fail!("some boxes could not be deleted, so this stopped here. The rest was not deleted");
        }
        for image in &images {
            let word = if s.engine.is_apple() { "delete" } else { "rm" };
            if !openly(s.engine.command(["image", word, image]).stdin(Stdio::null()).stdout(Stdio::null()))? {
                info!("could not remove the image {image}");
                left = true;
            }
        }
        if old > 0 {
            quietly(&mut s.engine.command(["image", "prune", "-f", "--filter", LABEL]), None)?; // leaves the images of others alone
        }
    }
    let me = std::env::current_exe().ok();
    remove_dir(&state)?;
    if is_installed {
        if fs::read_link(&here.link).is_ok_and(|to| to == here.program()) {
            let _ = fs::remove_file(&here.link);
        }
        remove_dir(&here.app)?;
    }

    out!("{}", if left { "Some images could not be deleted (see above)" } else { "Deleted" });
    if let Some(me) = me.filter(|_| !is_running) {
        out!("- This program was kept: {}", me.display());
    }
    match engine.map(|e| e.kind) {
        Some(Kind::Apple) => {
            out!("- Apple container was kept. If you do not need it: /usr/local/bin/uninstall-container.sh -d");
            out!("  (this also deletes every container and image that you made with it elsewhere)");
            out!("- If you are logged in to ghcr.io: container registry logout ghcr.io");
        }
        Some(_) => out!("- If you are logged in to ghcr.io: {} logout ghcr.io", engine.expect("is some").program()),
        None => {}
    }
    if left { Err(Failure::Exit(1)) } else { Ok(()) }
}

fn remove_dir(path: &std::path::Path) -> Res<()> {
    match fs::remove_dir_all(path) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => fail!("could not delete {}: {e}", path.display()),
        _ => Ok(()),
    }
}
