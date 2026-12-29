//! Where install.sh and install.ps1 put things, and how to update and remove them.

use crate::boxes::{BASE_TAG, Sandux, env_or, home, local_app_data, short, state_dir};
use crate::engine::{Engine, Kind, PREFIX, json_string};
use crate::sys::{self, Failure, Res, TempDir, answer, openly, quietly};
use crate::{fail, info, out};
use std::collections::BTreeSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

const LABEL: &str = "label=org.opencontainers.image.source=https://github.com/igarinpiano/sandux"; // from the Containerfile
const OLD: &str = "sandux is still the old version";
const SCRIPT: &str = if cfg!(windows) { "install.ps1" } else { "install.sh" };

/// The PowerShell that is part of Windows
fn powershell(script: &str) -> Command {
    let mut cmd = Command::new("powershell.exe");
    // A newer PowerShell leaves the places of its own modules here, which this one cannot use
    cmd.env_remove("PSModulePath").args(["-NoProfile", "-NonInteractive", "-Command", script]);
    cmd
}

struct Installed {
    /// Holds bin/sandux, VERSION, and SOURCE (where it came from)
    app: PathBuf,
    /// The entry point: a link to bin/sandux. On Windows that itself, whose folder is on the PATH
    link: PathBuf,
}
impl Installed {
    fn find() -> Res<Self> {
        if cfg!(windows) {
            let app = local_app_data()?.join("Programs").join("sandux");
            return Ok(Installed { link: app.join("bin").join("sandux.exe"), app });
        }
        let home = home()?;
        let data = env_or("XDG_DATA_HOME", &home.join(".local/share").display().to_string());
        Ok(Installed { app: PathBuf::from(data).join("sandux"), link: home.join(".local/bin/sandux") })
    }
    fn program(&self) -> PathBuf {
        self.app.join("bin").join(if cfg!(windows) { "sandux.exe" } else { "sandux" })
    }
    /// Is this the installed one that is running? (And not one just built, say)
    fn is_running(&self) -> bool {
        let real = |p: PathBuf| p.canonicalize().ok();
        std::env::current_exe().ok().and_then(real).is_some_and(|me| real(self.program()) == Some(me))
    }
}

/// What else can have installed this sandux. It updates and removes it too, then
#[derive(Debug, PartialEq)]
enum Keeper {
    /// With the folder that its programs are in
    Homebrew(PathBuf),
    Winget,
}
impl Keeper {
    fn find() -> Option<Self> {
        Self::of(&std::env::current_exe().ok()?.canonicalize().ok()?)
    }
    /// The one that puts programs in such a place: PREFIX/Cellar/sandux/VERSION/bin/sandux, or ...\WinGet\Packages\...
    fn of(program: &Path) -> Option<Self> {
        let cellar = program.ancestors().nth(4)?;
        if cellar.file_name()? == "Cellar" {
            return Some(Keeper::Homebrew(cellar.parent()?.join("bin")));
        }
        let folders: Vec<_> = program.iter().map(|f| f.to_string_lossy().to_lowercase()).collect();
        folders.windows(2).any(|f| f == ["winget", "packages"]).then_some(Keeper::Winget)
    }
    fn how_to_remove(&self) -> &'static str {
        match self {
            Keeper::Homebrew(_) => "brew uninstall sandux",
            Keeper::Winget => "winget uninstall Igarin.Sandux",
        }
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
    match Keeper::find() {
        Some(Keeper::Homebrew(bin)) => {
            if !openly(Command::new(bin.join("brew")).args(["upgrade", "sandux"]))? {
                fail!("Homebrew could not update it (see above)");
            }
            return if openly(Command::new(bin.join("sandux")).arg("pull"))? { Ok(()) } else { Err(Failure::Exit(1)) };
        }
        Some(Keeper::Winget) => fail!(
            "winget installed this sandux, and cannot replace it while it runs. Stop your boxes, then run these:
    winget upgrade Igarin.Sandux
    sandux pull"
        ),
        None => {}
    }
    let installed = Installed::find()?;
    if !installed.is_running() {
        fail!(
            "this sandux was not installed with {SCRIPT}. If you built it from a clone, run git pull and build it again, then run sandux pull"
        );
    }
    let source = sys::read(installed.app.join("SOURCE"));
    let _tmp;
    let script = if source.is_empty() || source == "web" {
        let tmp = TempDir::new()?;
        let script = tmp.join(SCRIPT);
        let mut curl = Command::new("curl"); // (Windows has it too)
        curl.args(["-fsSL", "--proto", "=https", "-o"]).arg(&script);
        curl.arg(format!("https://raw.githubusercontent.com/igarinpiano/sandux/main/{SCRIPT}"));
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
    let mut install = if cfg!(windows) {
        powershell("& ([scriptblock]::Create([IO.File]::ReadAllText($env:SANDUX_SCRIPT)))")
    } else {
        let mut bash = Command::new("/bin/bash");
        bash.arg(&script);
        bash
    };
    if !openly(install.env("SANDUX_SCRIPT", &script).env("SANDUX_UPDATING", "1"))? {
        fail!("could not update. {OLD}");
    }
    if openly(Command::new(installed.link).arg("pull"))? { Ok(()) } else { Err(Failure::Exit(1)) }
}

impl Sandux {
    /// Images that sandux made or fetched
    fn images(&self) -> Res<Vec<String>> {
        let args: &[&str] = match self.engine.kind {
            Kind::Apple => &["image", "list", "--quiet"],
            Kind::Wslc => &["image", "list", "--format", "json"],
            _ => &["image", "ls", "--format", "{{.Repository}}:{{.Tag}}"],
        };
        let mut all = answer(&mut self.engine.command(args), None)?.unwrap_or_default();
        if self.engine.kind == Kind::Wslc {
            let name = |line| Some(format!("{}:{}\n", json_string(line, "Repository")?, json_string(line, "Tag")?));
            all = all.lines().filter_map(name).collect();
        }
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
                "{} does not answer, so there is no telling whether boxes are left. {}",
                s.engine.program(),
                match s.engine.kind {
                    Kind::Apple => "Start it, then try again:\n    container system start",
                    // (There is nothing to start. It starts by itself, if it works)
                    Kind::Wslc => "Restart Windows, then try again",
                    _ => "Start it, then try again",
                }
            );
        }
        (boxes, images, old) = (s.engine.all_boxes()?, s.images()?, s.count_old_images()?);
    }
    // Boxes made with another backend cannot be seen from here
    let state = state_dir()?;
    for entry in fs::read_dir(&state).into_iter().flatten().flatten() {
        let other = sys::read(entry.path().join("backend"));
        if entry.file_name().to_string_lossy().starts_with(PREFIX) && !other.is_empty() && engine.is_some_and(|e| e.name() != other) {
            if other.starts_with("wslc") && engine.is_some_and(|e| e.kind == Kind::Wslc) {
                let name = entry.file_name();
                fail!(
                    "{} was made in a PowerShell that runs {} administrator, and cannot be seen from this one.
In one of that kind, run this first: sandux reset {}",
                    name.display(),
                    if other == "wslc" { "without being" } else { "as" },
                    short(&name.to_string_lossy())
                );
            }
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
        let entry = if cfg!(windows) { "its place on your PATH".into() } else { here.link.display().to_string() };
        out!("  sandux    {} and {entry}", here.app.display());
    }
    if let Some(keeper) = Keeper::find() {
        out!("  (not sandux itself. To remove that afterwards: {})", keeper.how_to_remove());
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
        if cfg!(windows) {
            leave_windows(&here)?;
        } else if fs::read_link(&here.link).is_ok_and(|to| to == here.program()) {
            let _ = fs::remove_file(&here.link);
        }
        remove_dir(&here.app)?;
    }

    out!("{}", if left { "Some images could not be deleted (see above)" } else { "Deleted" });
    if let Some(me) = me.filter(|_| !is_running) {
        let how = Keeper::find().map(|k| format!(". To remove it: {}", k.how_to_remove())).unwrap_or_default();
        out!("- This program was kept: {}{how}", me.display());
    }
    match engine.map(|e| e.kind) {
        Some(Kind::Apple) => {
            out!("- Apple container was kept. If you do not need it: /usr/local/bin/uninstall-container.sh -d");
            out!("  (this also deletes every container and image that you made with it elsewhere)");
            out!("- If you are logged in to ghcr.io: container registry logout ghcr.io");
        }
        Some(Kind::Wslc) => {
            out!("- WSL was kept, and so was the disk of its containers (in %LOCALAPPDATA%\\wslc), which you may use elsewhere");
            out!("- If you are logged in to ghcr.io: wslc logout ghcr.io");
        }
        Some(_) => out!("- If you are logged in to ghcr.io: {} logout ghcr.io", engine.expect("is some").program()),
        None => {}
    }
    if left { Err(Failure::Exit(1)) } else { Ok(()) }
}

/// Windows deletes no program while it runs, and this one does (one that watched the network may too, for a few more seconds).
/// But it can be moved: out of the way, to be deleted right after. Also takes sandux off the PATH
fn leave_windows(here: &Installed) -> Res<()> {
    const SCRIPT: &str = r"$dir = $env:SANDUX_DIR
$key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
$old = [string]$key.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
$new = @($old -split ';' | Where-Object { $_ -ne $dir }) -join ';'
if ($new -ne $old) {
  $key.SetValue('Path', $new, $key.GetValueKind('Path'))
  [Environment]::SetEnvironmentVariable('SANDUX_DIR', $null, 'User')   # tells other programs that it changed
}";
    let bin = here.app.join("bin");
    if !quietly(powershell(SCRIPT).env("SANDUX_DIR", &bin), Some(sys::secs(60)))? {
        info!("could not take {} off your PATH", bin.display());
    }
    let away = std::env::temp_dir().join(format!("sandux-{}", sys::random(10)));
    fs::create_dir(&away)?;
    for file in fs::read_dir(&bin).into_iter().flatten().flatten() {
        let _ = fs::rename(file.path(), away.join(file.file_name()));
    }
    let wait = "for ($i = 0; $i -lt 60 -and (Test-Path -LiteralPath $env:SANDUX_DIR); $i++) {
  Start-Sleep 1; Remove-Item -LiteralPath $env:SANDUX_DIR -Recurse -Force -ErrorAction SilentlyContinue }";
    let mut later = powershell(wait);
    later.env("SANDUX_DIR", &away).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
    sys::spawn_apart(later.current_dir(env_or("SystemRoot", "/")))?;
    Ok(())
}

fn remove_dir(path: &Path) -> Res<()> {
    match fs::remove_dir_all(path) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => fail!("could not delete {}: {e}", path.display()),
        _ => Ok(()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn who_keeps_it() {
        let of = |p: &str| Keeper::of(Path::new(p));
        let homebrew = |bin: &str| Some(Keeper::Homebrew(bin.into()));
        assert_eq!(of("/opt/homebrew/Cellar/sandux/2026.12.29.1512/bin/sandux"), homebrew("/opt/homebrew/bin"));
        assert_eq!(of("/home/linuxbrew/.linuxbrew/Cellar/sandux/1.2/bin/sandux"), homebrew("/home/linuxbrew/.linuxbrew/bin"));
        for p in ["/home/me/.local/share/sandux/bin/sandux", "/home/me/Cellar/sandux", "/sandux", "sandux"] {
            assert_eq!(of(p), None, "{p}");
        }
        #[cfg(windows)]
        {
            let packages = r"C:\Users\me\AppData\Local\Microsoft\WinGet\Packages\Igarin.Sandux__DefaultSource";
            assert_eq!(of(&format!(r"\\?\{packages}\sandux-windows-x86_64\sandux.exe")), Some(Keeper::Winget));
            assert_eq!(of(r"C:\Users\me\AppData\Local\Programs\sandux\bin\sandux.exe"), None);
        }
    }
}
