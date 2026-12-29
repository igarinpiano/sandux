//! Starting, showing, stopping and removing boxes.

use crate::engine::{CAPS, Engine, Kind, PREFIX, WSLC_CAPS};
use crate::sys::{self, About, Failure, Res, Undisturbed, clean, millis, quietly, secs, sleep};
use crate::{fail, info, net, out};
use std::collections::BTreeSet;
use std::fs;
use std::io::{Read, Write};
use std::net::{Ipv4Addr, SocketAddr, TcpStream};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{SystemTime, UNIX_EPOCH};

include!(concat!(env!("OUT_DIR"), "/files.rs"));

pub struct Sandux {
    pub engine: Engine,
    /// Passwords, ports and received diffs: ~/.local/state/sandux (on Windows %LOCALAPPDATA%\sandux)
    pub state: PathBuf,
    /// The image that boxes are made from
    pub image: String,
    /// Where the automated build publishes it (sandux pull)
    pub remote: String,
}

/// Everything but Claude Code. sandux pull gets the one built and tested by CI; then Claude Code from npm goes on top. It
/// may not be redistributed, so that part is always done here
pub const BASE_TAG: &str = "sandux-base:latest";

pub fn state_dir() -> Res<PathBuf> {
    match std::env::var_os("XDG_STATE_HOME").filter(|d| !d.is_empty()) {
        Some(dir) => Ok(PathBuf::from(dir).join("sandux")),
        None if cfg!(windows) => Ok(local_app_data()?.join("sandux")),
        None => Ok(home()?.join(".local/state/sandux")),
    }
}
/// Where Windows keeps the data of programs, which other users cannot read
pub fn local_app_data() -> Res<PathBuf> {
    let set = std::env::var_os("LOCALAPPDATA").filter(|d| !d.is_empty()).map(PathBuf::from);
    set.ok_or_else(|| Failure::Message("LOCALAPPDATA is not set".into()))
}
pub fn home() -> Res<PathBuf> {
    std::env::home_dir().filter(|h| !h.as_os_str().is_empty()).ok_or_else(|| Failure::Message("HOME is not set".into()))
}
pub fn env_or(name: &str, default: &str) -> String {
    std::env::var(name).ok().filter(|v| !v.is_empty()).unwrap_or_else(|| default.to_owned())
}
pub fn has_key() -> bool {
    !env_or("ANTHROPIC_API_KEY", "").is_empty() || !env_or("CLAUDE_CODE_OAUTH_TOKEN", "").is_empty()
}

#[derive(Default)]
pub struct Start {
    pub name: Option<String>,
    pub mode: Option<String>,
    pub allow: String,
    pub cpus: Option<String>,
    pub memory: Option<String>,
    pub ipv6: bool,
    /// For test-net, whose boxes have reserved names
    pub internal: bool,
}

/// The value after an option
pub fn value(args: &mut impl Iterator<Item = String>, option: &str) -> Res<String> {
    args.next().ok_or_else(|| Failure::Message(format!("{option} needs a value")))
}

impl Start {
    pub fn parse(args: Vec<String>) -> Res<Self> {
        let mut o = Start::default();
        let mut args = args.into_iter();
        while let Some(a) = args.next() {
            match a.as_str() {
                "--name" => o.name = Some(value(&mut args, &a)?).filter(|n| !n.is_empty()),
                "--mode" => o.mode = Some(value(&mut args, &a)?).filter(|m| !m.is_empty()),
                "--allow" => o.allow = value(&mut args, &a)?,
                "--cpus" => o.cpus = Some(value(&mut args, &a)?),
                "--memory" => o.memory = Some(value(&mut args, &a)?),
                "--ipv6" => o.ipv6 = true,
                _ => fail!("unknown option for start: {a}"),
            }
        }
        Ok(o)
    }
}

impl Sandux {
    pub fn new(engine: Engine) -> Res<Self> {
        Ok(Sandux {
            engine,
            state: state_dir()?,
            image: env_or("SANDUX_IMAGE", "sandux:latest"),
            remote: env_or("SANDUX_REMOTE_IMAGE", "ghcr.io/igarinpiano/sandux"),
        })
    }
    pub fn dir(&self, name: &str) -> PathBuf {
        self.state.join(name)
    }

    /// The files that boxes are made from, unpacked. In a folder named after their contents, so that another version of
    /// sandux does not get in the way
    pub fn files(&self) -> Res<PathBuf> {
        let mut hash = 0xcbf2_9ce4_8422_2325_u64; // FNV-1a. Only to tell versions apart
        for (name, _, data) in FILES {
            for b in name.bytes().chain([0]).chain(data.iter().copied()) {
                hash = (hash ^ u64::from(b)).wrapping_mul(0x0100_0000_01b3);
            }
        }
        let dir = self.state.join(format!("files-{hash:016x}"));
        if dir.is_dir() {
            return Ok(dir);
        }
        sys::make_private_dir(&self.state)?;
        let new = sys::TempDir::new_in(&self.state, ".files.")?;
        for (name, program, data) in FILES {
            let path = new.join(name);
            fs::create_dir_all(path.parent().expect("has a parent")).about(path.display())?;
            fs::write(&path, data).about(path.display())?;
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                fs::set_permissions(&path, fs::Permissions::from_mode(if *program { 0o755 } else { 0o644 })).about(path.display())?;
            }
            let _ = program;
        }
        // Those of older versions are of no use any more
        for old in fs::read_dir(&self.state).into_iter().flatten().flatten() {
            if old.file_name().to_string_lossy().starts_with("files-") {
                let _ = fs::remove_dir_all(old.path());
            }
        }
        if sys::rename(&new, &dir).is_err() && !dir.is_dir() {
            fail!("could not write to {}", dir.display());
        }
        Ok(dir)
    }

    // ------------------------------------------------------------ images
    pub fn build(&self, args: &[String]) -> Res<()> {
        let fresh = args.first().is_some_and(|a| a == "--pull");
        self.engine.need_ready()?;
        info!("building {} with {}", self.image, self.engine.name());
        let files = self.files()?;
        let (file, dir) = (files.join("Containerfile").display().to_string(), files.display().to_string());
        let failed = "the build failed (see the messages above)";
        if self.engine.is_apple() {
            // Not verified how Apple container's build refreshes base images, so with --pull fetch them first
            if fresh {
                for line in sys::read(files.join("Containerfile")).lines() {
                    if let Some(base) = line.strip_prefix("FROM ").and_then(|l| l.split_whitespace().next()) {
                        self.engine.show(&["image", "pull", "--platform", "linux/arm64", base], failed)?;
                    }
                }
            }
            let mut args = vec!["build"];
            args.extend(fresh.then_some("--no-cache"));
            args.extend(["--tag", BASE_TAG, "--file", &file, &dir]);
            self.engine.show(&args, failed)?;
        } else {
            let mut args = vec!["build"];
            // --no-cache: without it, the old Chromium and so on from the last build would be used as they are
            args.extend(if fresh { &["--pull", "--no-cache"][..] } else { &[] });
            args.extend(["-t", BASE_TAG, "-f", &file, &dir]);
            self.engine.show(&args, failed)?;
        }
        self.add_claude(BASE_TAG)
    }

    /// Adds Claude Code to an image, and tags the result as the one to use
    fn add_claude(&self, base: &str) -> Res<()> {
        info!("adding Claude Code from npm");
        let files = self.files()?;
        let (file, dir) = (files.join("Containerfile.claude").display().to_string(), files.display().to_string());
        let base = format!("SANDUX_BASE={base}");
        self.engine.show(&["build", "--tag", &self.image, "--build-arg", &base, "--file", &file, &dir], "could not add Claude Code")
    }

    /// Fetches the image from the automated build (.github/workflows/publish.yml), and finishes it by adding Claude Code
    pub fn pull(&self, args: &[String]) -> Res<()> {
        let tag = args.first().map_or("latest", |t| t);
        if tag.is_empty() || !tag.chars().all(|c| c.is_ascii_alphanumeric() || "_.-".contains(c)) {
            fail!("bad tag: {tag}");
        }
        let image = format!("{}:{tag}", self.remote);
        self.engine.need_ready()?;
        info!("pulling {image}");
        // Unless told otherwise, Apple container may fetch the x86_64 half too, which is not used
        let args: &[&str] =
            if self.engine.is_apple() { &["image", "pull", "--platform", "linux/arm64", &image] } else { &["pull", &image] };
        self.engine
            .show(args, &format!("could not pull {image} (check the network and the tag; a private image needs a login to ghcr.io)"))?;
        // Apple container's build leaves its builder VM running. Stop it afterwards if it was not running before
        let builder = !self.engine.is_apple()
            || sys::answer(&mut self.engine.command(["builder", "status", "--quiet"]), None)?.is_some_and(|b| !b.trim().is_empty());
        let added = self.add_claude(&image);
        if !builder {
            quietly(&mut self.engine.command(["builder", "stop"]), None)?;
        }
        match added {
            Err(Failure::Message(_)) => fail!("could not add Claude Code to {image}; {} was not changed", self.image),
            other => other?,
        }
        info!("ready. New boxes use this image; named boxes keep the old one until: sandux reset NAME");
        Ok(())
    }

    // ------------------------------------------------------------ start
    /// Starts a box, or carries on with a named one, and shows its screen. Returns its name
    pub fn start(&self, o: &Start) -> Res<String> {
        let name = self.launch(o)?;
        self.view_box(&name)?;
        Ok(name)
    }
    pub fn launch(&self, o: &Start) -> Res<String> {
        if !matches!(o.mode.as_deref(), None | Some("dev" | "research")) {
            fail!("--mode must be dev or research");
        }
        check_allow(&o.allow)?;
        self.engine.need_ready()?;
        let mut _lock = None;
        let name = match &o.name {
            Some(name) => {
                let name = name.strip_prefix(PREFIX).unwrap_or(name);
                if !valid_name(name) {
                    fail!("name may use letters, digits, - and _ only");
                }
                // Boxes that start with tmp- are deleted by stop. Refuse, so that they are not mistaken for named (kept) ones
                if !o.internal && (name.starts_with("tmp-") || name.starts_with("nettest-")) {
                    fail!("names starting with tmp- or nettest- are reserved");
                }
                let full = format!("{PREFIX}{name}");
                _lock = Some(self.lock(&full)?);
                if self.engine.exists(&full)? {
                    self.carry_on(&full, name, o)?;
                    drop(_lock);
                    self.follow_network(&full)?;
                    return Ok(full);
                }
                full
            }
            None => format!("{PREFIX}tmp-{}", sys::random(6).to_lowercase()),
        };
        self.make(&name, o)?;
        drop(_lock);
        self.prune();
        self.follow_network(&name)?;
        Ok(name)
    }

    /// A named box carries on where it was. Its mode and allowlist stay as they were when first started, so refuse a
    /// different mode (so that nobody puts private code into a research box thinking that it is dev)
    fn carry_on(&self, name: &str, short: &str, o: &Start) -> Res<()> {
        let dir = self.dir(name);
        let mode = or_unknown(sys::read(dir.join("mode")));
        if let Some(wanted) = &o.mode
            && *wanted != mode
        {
            fail!("{name} was made in {mode} mode, not {wanted}. Use another --name, or: sandux reset {short}");
        }
        if !o.allow.is_empty() || o.cpus.is_some() || o.memory.is_some() || o.ipv6 {
            info!(
                "note: --allow / --cpus / --memory / --ipv6 do not change an existing box (for hosts: sandux allow {short} HOST; for the rest: sandux reset {short})"
            );
        }
        if has_key() && dir.join("key-id").is_file() && key_id() != sys::read(dir.join("key-id")) {
            info!("note: {name} keeps the key that it was made with, not the one that is set now (sandux reset {short} to remake it)");
        }
        if self.engine.is_running(name)? {
            info!("{name} is already running");
            return self.sync_network(name, false);
        }
        info!("resuming {name} (mode {mode})");
        let port = sys::read(dir.join("port"));
        if !sys::openly(self.engine.command(["start", name]).stdin(Stdio::null()).stdout(Stdio::null()))? {
            fail!("could not start {name} (is another program using port {port}?)");
        }
        self.sync_network(name, false)?;
        if !self.wait_ready(name, &port)? {
            fail!("{name} stopped during startup (see the log above)");
        }
        Ok(())
    }

    fn make(&self, name: &str, o: &Start) -> Res<()> {
        if !self.engine.is_apple() && !quietly(&mut self.engine.command(["image", "inspect", &self.image]), None)? {
            fail!("no image {}. Run: sandux pull  (or: sandux build)", self.image);
        }
        let mode = o.mode.as_deref().unwrap_or("dev");
        let (most, memory) = self.engine.size()?;
        let most = most.unwrap_or_else(|| std::thread::available_parallelism().map_or(4, |n| n.get() as u64));
        let mut cpus = o.cpus.clone().unwrap_or_else(|| "4".into());
        if cpus.parse::<u64>().is_ok_and(|n| n > most) {
            cpus = most.to_string();
        }
        if let Some(bytes) = memory.filter(|&b| b < 3_500_000_000) {
            info!(
                "note: {} has only {} MB of memory. Give it 4 GB or more, or the browser and Claude Code may crash",
                self.engine.name(),
                bytes / 1_000_000
            );
        }

        let dir = self.dir(name);
        let _ = fs::remove_dir_all(&dir);
        sys::make_private_dir(&self.state)?;
        sys::make_private_dir(&dir)?;
        let write = |file: &str, text: &str| fs::write(dir.join(file), text).about(dir.join(file).display());
        write("backend", &format!("{}\n", self.engine.name()))?;
        let password = sys::random(8); // VNC passwords are at most 8 characters
        sys::write_private(&dir.join("vnc-password"), &format!("{password}\n"))?;
        sys::write_private(&dir.join("env"), &format!("SANDUX_VNC_PASSWORD={password}\n"))?;
        write("mode", &format!("{mode}\n"))?;
        write("key-id", &format!("{}\n", key_id()))?;
        let networks = net::to_block();
        write("host-nets", &networks)?;

        let mut args: Vec<String> = Vec::new();
        let mut add = |more: &[&str]| args.extend(more.iter().map(|&a| a.to_owned()));
        add(&["--name", name, "--cpus", &cpus, "--memory", o.memory.as_deref().unwrap_or("6G")]);
        add(&["--env", &format!("SANDUX_MODE={mode}"), "--env", &format!("SANDUX_HOST_ADDRS={networks}")]);
        if !o.allow.is_empty() {
            add(&["--env", &format!("SANDUX_ALLOW={}", o.allow)]);
        }
        if o.ipv6 {
            add(&["--env", "SANDUX_IPV6=1"]);
        }
        if let Some(zone) = local_time_zone() {
            add(&["--env", &format!("TZ={zone}")]);
        }
        if mode == "dev" {
            // Make every process in the box use the proxy (including those exec'ed later)
            const PROXY: &str = "http://127.0.0.1:3128";
            for name in ["HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy", "PLAYWRIGHT_MCP_PROXY_SERVER"] {
                add(&["--env", &format!("{name}={PROXY}")]);
            }
            for setting in [
                "NO_PROXY=localhost,127.0.0.1,::1",
                "no_proxy=localhost,127.0.0.1,::1",
                "JAVA_TOOL_OPTIONS=-Dhttp.proxyHost=127.0.0.1 -Dhttp.proxyPort=3128 -Dhttps.proxyHost=127.0.0.1 -Dhttps.proxyPort=3128",
                "NODE_USE_ENV_PROXY=1", // without this, Node.js's fetch and http ignore the settings above
            ] {
                add(&["--env", setting]);
            }
        }
        // Pass only the names of the keys, not their values on the command line (they are read from the environment)
        for key in ["ANTHROPIC_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN"] {
            if !env_or(key, "").is_empty() {
                add(&["--env", key]);
            }
        }
        let disposable = o.name.is_none();
        if disposable {
            add(&["--rm"]);
        }
        let caps = CAPS.iter().flat_map(|c| ["--cap-add", c]).collect::<Vec<_>>();
        if self.engine.kind == Kind::Wslc {
            // It has no other options that restrict a box. The entrypoint and make-seccomp do the rest
            add(&["--cap-drop", "ALL", "--hostname", "sandux"]);
            add(&caps);
            add(&WSLC_CAPS.iter().flat_map(|c| ["--cap-add", c]).collect::<Vec<_>>());
        } else if self.engine.speaks_docker() {
            // seccomp: Docker's default profile plus only the clone / unshare / chroot that Chromium's sandbox needs (so as
            // not to use --no-sandbox)
            let seccomp = format!("seccomp={}", self.files()?.join("seccomp").join("chromium.json").display());
            add(&["--cap-drop", "ALL", "--security-opt", "no-new-privileges", "--pids-limit", "2048", "--hostname", "sandux"]);
            add(&["--security-opt", &seccomp]);
            add(&caps);
            // Podman silently passes some of this machine's settings to the box, so turn that off (Docker does not do it).
            //   /etc/hosts: names and addresses of internal servers would be visible to the AI. An allowed host could also be
            //               rewritten to a private address and become unreachable
            //   HTTPS_PROXY and the like: may hold the user name and password of a company proxy
            if self.engine.kind == Kind::Podman {
                add(&["--no-hosts", "--http-proxy=false"]);
            }
        } else if sys::everything(self.engine.command(["run", "--help"]), None)?.1.contains("--cap-add") {
            // With Apple container each box is a lightweight VM. Whether it supports setting capabilities depends on the version
            add(&caps);
        }

        info!("starting {name} ({}, mode={mode}{})", self.engine.name(), if disposable { ", disposable" } else { "" });
        let mut unfinished = Unfinished { sandux: self, name, armed: true };
        let env_file = dir.join("env").display().to_string();
        for attempt in 1.. {
            let port = self.take_port(&dir)?;
            let publish = format!("127.0.0.1:{port}:6080");
            let mut cmd = self.engine.command(["run", "--detach", "--env-file", &env_file, "--publish", &publish]);
            cmd.args(&args).arg(&self.image);
            let (ok, text) = sys::everything(cmd, None)?;
            if ok {
                if self.wait_ready(name, &port)? {
                    // An image from before sandux knew wslc does not close what WSLC_CAPS opens
                    let mount = ["unshare", "-Urm", "--propagation", "unchanged", "mount", "-t", "tmpfs", "none", "/mnt"];
                    if self.engine.kind == Kind::Wslc && quietly(&mut self.engine.agent(&[], name, &mount), Some(secs(20)))? {
                        fail!("the image {} is too old for wslc: it would leave the box too many rights. Run: sandux pull", self.image);
                    }
                    unfinished.armed = false;
                    return Ok(());
                }
                break;
            }
            let lower = text.to_lowercase();
            // A box of that name appeared in the meantime (another user's, say). It is not ours, so leave it alone
            if lower
                .lines()
                .any(|l| l.find("name").is_some_and(|at| l[at..].contains("already in use")) || l.contains("container already exists"))
            {
                info!("{}", clean(text.trim_end()));
                unfinished.armed = false;
                let _ = fs::remove_dir_all(&dir);
                fail!("{name} was made by something else just now. Use another --name");
            }
            // Right after we picked it, another program (such as another user's sandux) took the same port
            if attempt == 5 || !["already allocated", "already in use", "wsaeaddrinuse"].iter().any(|t| lower.contains(t)) {
                let _ = writeln!(std::io::stderr(), "{}", clean(text.trim_end()));
                break;
            }
            self.engine.remove(name)?;
            let _ = fs::remove_file(dir.join("port"));
        }
        drop(unfinished);
        fail!("{name} did not start (see the messages above)")
    }

    /// Waits for startup; false if the box stopped (it does when the firewall cannot be set up). Docker accepts connections
    /// before the box is ready, so wait until the page really answers and the terminal works
    fn wait_ready(&self, name: &str, port: &str) -> Res<bool> {
        for _ in 0..120 {
            if !self.engine.is_running(name)? {
                let (_, log) = sys::everything(self.engine.command(["logs", name]), Some(secs(10)))?;
                let lines: Vec<_> = log.lines().collect();
                let _ = writeln!(std::io::stderr(), "{}", clean(&lines[lines.len().saturating_sub(20)..].join("\n")));
                return Ok(false);
            }
            let works = ["sh", "-c", "DISPLAY=:1 xset q && tmux list-clients -t main | grep -q ."];
            if page_answers(port) && quietly(&mut self.engine.agent(&[], name, &works), Some(secs(5)))? {
                return Ok(true);
            }
            sleep(millis(500))?;
        }
        info!("warning: the screen of {name} is not answering yet");
        Ok(true)
    }

    /// Picks a free port and writes it to the box's state. Avoids the ports of stopped named boxes (they could not be
    /// resumed). Locked while picking, so that boxes started at the same time do not collide
    fn take_port(&self, dir: &Path) -> Res<String> {
        let lock = self.state.join("port.lock");
        for _ in 0..50 {
            if fs::create_dir(&lock).is_ok() {
                break;
            }
            sleep(millis(100))?;
        }
        let taken: BTreeSet<String> =
            fs::read_dir(&self.state).into_iter().flatten().flatten().map(|d| sys::read(d.path().join("port"))).collect();
        let port = (6080..=6180).find(|&p| !taken.contains(&p.to_string()) && !port_in_use(p)).map(|p| p.to_string());
        let written = port.as_ref().map(|p| fs::write(dir.join("port"), format!("{p}\n")));
        let _ = fs::remove_dir(&lock);
        match (port, written) {
            (Some(port), Some(Ok(()))) => Ok(port),
            (_, Some(Err(e))) => Err(e.into()),
            _ => fail!("no free port between 6080 and 6180 (sandux list)"),
        }
    }

    /// Only one sandux at a time may start a box of the same name. Otherwise two started together would take each other's
    /// box for a failed start of their own, and wipe each other's password and port. Let go of when the file is closed
    fn lock(&self, name: &str) -> Res<fs::File> {
        let dir = self.state.join("locks");
        sys::make_private_dir(&self.state)?;
        fs::create_dir_all(&dir).about(dir.display())?;
        let file = fs::File::create(dir.join(name)).about(dir.join(name).display())?;
        for attempt in 0..240 {
            match file.try_lock() {
                Ok(()) => return Ok(file),
                Err(fs::TryLockError::WouldBlock) => {}
                Err(fs::TryLockError::Error(e)) => return Err(e.into()),
            }
            if attempt == 0 {
                info!("another sandux is starting {name}; waiting for it");
            }
            sleep(millis(500))?;
        }
        fail!("another sandux is still starting {name}. Try again later")
    }

    /// Deletes a box and its state (password and so on), and makes sure that it is gone. False if it is not
    pub fn remove(&self, name: &str) -> Res<bool> {
        let _undisturbed = Undisturbed::new();
        self.engine.remove(name)?;
        for _ in 0..20 {
            if !self.engine.exists(name)? {
                if !self.engine.is_up()? {
                    break;
                }
                let _ = fs::remove_dir_all(self.dir(name));
                return Ok(true);
            }
            sleep(millis(500))?;
        }
        info!("could not remove {name}. It may still be running, and may hold your API key");
        Ok(false)
    }

    /// Cleans up after disposable boxes that ended by themselves (but not one that is just starting)
    fn prune(&self) {
        for entry in fs::read_dir(&self.state).into_iter().flatten().flatten() {
            let (path, name) = (entry.path(), entry.file_name().to_string_lossy().into_owned());
            if name.starts_with(&format!("{PREFIX}tmp-"))
                && sys::read(path.join("backend")) == self.engine.name()
                && sys::older_than(&path, 10)
                && matches!(self.engine.exists(&name), Ok(false))
            {
                let _ = fs::remove_dir_all(&path);
            }
        }
    }

    // ------------------------------------------------------------ the network, when this machine moves
    /// Brings the blocked addresses of a running box in line with the current network. When this machine moves to another
    /// network, the new IPv6 addresses of this machine and its neighbours would be reachable with the old list.
    /// add: keep the ranges blocked so far as well (so that a Wi-Fi dropout removes nothing)
    fn sync_network(&self, name: &str, add: bool) -> Res<()> {
        let file = self.dir(name).join("host-nets");
        if !file.is_file() {
            info!(
                "warning: {name} was made by an older sandux and lacks later security fixes. Save your work, then: sandux reset {}",
                short(name)
            );
            return Ok(());
        }
        let before = sys::read(&file);
        let mut now = net::to_block();
        if add {
            let all: BTreeSet<&str> = now.split_whitespace().chain(before.split_whitespace()).collect();
            now = all.into_iter().map(|a| format!("{a} ")).collect();
        }
        let set = |text: &str| text.split_whitespace().map(str::to_owned).collect::<BTreeSet<_>>();
        if set(&now) == set(&before) {
            return Ok(());
        }
        // Right after a resume, the firewall in the box may not be in place yet
        for _ in 0..20 {
            if quietly(&mut self.engine.root(name, &["/usr/local/lib/sandux/firewall", "hosts", &now]), None)? {
                return fs::write(&file, now).about(file.display());
            }
            sleep(millis(500))?;
        }
        self.engine.stop(name)?;
        fail!("this machine's network has changed and {name} could not be updated to block it; stopped {name}")
    }

    /// While a box runs, a program in the background looks at this machine's network every 10 seconds, and updates the
    /// blocked addresses when it changes (another Wi-Fi, say). Ends when the box stops or goes; a new one replaces the old
    fn follow_network(&self, name: &str) -> Res<()> {
        let dir = self.dir(name);
        if !dir.join("host-nets").is_file() {
            return Ok(());
        }
        let me = sys::random(12);
        fs::write(dir.join("follow"), format!("{me}\n")).about(dir.join("follow").display())?;
        let log = fs::File::create(dir.join("follow.log")).about(dir.join("follow.log").display())?;
        let mut cmd = Command::new(std::env::current_exe()?);
        cmd.args(["__follow", name, &me]).env("SANDUX_BACKEND", self.engine.name());
        cmd.env_remove("ANTHROPIC_API_KEY").env_remove("CLAUDE_CODE_OAUTH_TOKEN"); // it needs neither
        cmd.stdin(Stdio::null()).stdout(log.try_clone()?).stderr(log);
        cmd.current_dir(if cfg!(windows) { env_or("SystemRoot", "/") } else { "/".into() }); // so that it is in nobody's way
        sys::spawn_apart(&mut cmd).about("could not watch the network")
    }
    pub fn follow(&self, args: &[String]) -> Res<()> {
        let [name, me] = args else { return Ok(()) };
        let _undisturbed = Undisturbed::new(); // carry on when the terminal is closed
        loop {
            sleep(secs(10))?;
            if sys::read(self.dir(name).join("follow")) != *me || self.engine.is_gone(name)? {
                return Ok(());
            }
            if self.engine.is_running(name)? {
                self.sync_network(name, true)?;
            }
        }
    }

    // ------------------------------------------------------------ the other commands
    /// The box named in the argument, or else the only running one
    pub fn pick(&self, wanted: Option<&str>) -> Res<String> {
        if let Some(wanted) = wanted.filter(|w| !w.is_empty()) {
            if !valid_name(wanted) {
                fail!("bad box name: {wanted}");
            }
            let name = if wanted.starts_with(PREFIX) { wanted.to_owned() } else { format!("{PREFIX}{wanted}") };
            if !self.engine.exists(&name)? {
                fail!("no such box: {name} (sandux list)");
            }
            return Ok(name);
        }
        let mut running = self.engine.running_boxes()?;
        match running.len() {
            0 => fail!("no box is running"),
            1 => Ok(running.remove(0)),
            _ => fail!("several boxes are running; name one: {}", running.join(" ")),
        }
    }

    pub fn view(&self, args: &[String]) -> Res<()> {
        self.view_box(&self.pick(args.first().map(String::as_str))?)
    }
    fn view_box(&self, name: &str) -> Res<()> {
        let dir = self.dir(name);
        if !dir.join("port").is_file() {
            fail!("no state for {name} (was it started with this sandux?)");
        }
        // t=: a different address every time, so that the browser does not show a page it cached from an older sandux
        let now = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs());
        let url = format!("http://127.0.0.1:{}/vnc.html?autoconnect=1&resize=scale&t={now}", sys::read(dir.join("port")));
        out!("box:      {name}  (mode {})", sys::read(dir.join("mode")));
        out!("screen:   {url}");
        out!("password: {}", sys::read(dir.join("vnc-password")));
        if env_or("SANDUX_NO_OPEN", "").is_empty() {
            open_url(&url)?;
        }
        Ok(())
    }

    pub fn shell(&self, args: &[String]) -> Res<()> {
        let name = self.pick(args.first().map(String::as_str))?;
        let mut child = self.engine.agent(&["-i", "-t"], &name, &["tmux", "attach", "-t", "main"]).spawn().about(self.engine.program())?;
        // Ctrl-C and the like are for the box
        let code = child.wait()?.code().unwrap_or(1);
        if code == 0 { Ok(()) } else { Err(Failure::Exit(code)) }
    }

    pub fn logs(&self, args: &[String]) -> Res<()> {
        let name = self.pick(args.first().map(String::as_str))?;
        let ok = sys::listen(self.engine.command(["logs", &name]), None, |line| {
            let _ = std::io::stdout().write_all(clean(&String::from_utf8_lossy(line)).as_bytes());
        })?;
        if ok { Ok(()) } else { Err(Failure::Exit(1)) }
    }

    pub fn stop(&self, args: &[String]) -> Res<()> {
        let name = self.pick(args.first().map(String::as_str))?;
        if name.starts_with(&format!("{PREFIX}tmp-")) {
            if !self.remove(&name)? {
                return Err(Failure::Exit(1));
            }
            info!("removed {name}");
        } else {
            self.engine.show_errors(&["stop", &name], &format!("could not stop {name}"))?;
            info!("stopped {name} (sandux start --name {} to resume)", short(&name));
        }
        Ok(())
    }

    pub fn reset(&self, args: &[String]) -> Res<()> {
        let name = args.first().map_or("", |n| n);
        if !valid_name(name) {
            fail!("usage: sandux reset NAME");
        }
        let name = format!("{PREFIX}{}", short(name));
        if !self.engine.exists(&name)? && !self.dir(&name).is_dir() {
            fail!("no such box: {name} (sandux list)");
        }
        if !self.remove(&name)? {
            return Err(Failure::Exit(1));
        }
        info!("removed {name} and its state");
        Ok(())
    }

    pub fn list(&self) -> Res<()> {
        let running = self.engine.running_boxes()?;
        for name in self.engine.all_boxes()? {
            let about = |file| or_unknown(sys::read(self.dir(&name).join(file)));
            let state = if running.contains(&name) { "running" } else { "stopped" };
            out!("{name:<24} {state:<8} mode={} port={}", about("mode"), about("port"));
        }
        Ok(())
    }
}

/// Removes a box that did not get as far as working, wherever the start ended. Its state would make the next start with
/// that name count as resuming it, and it may hold an API key
struct Unfinished<'a> {
    sandux: &'a Sandux,
    name: &'a str,
    armed: bool,
}
impl Drop for Unfinished<'_> {
    fn drop(&mut self) {
        if self.armed {
            let _ = self.sandux.remove(self.name);
        }
    }
}

pub fn short(name: &str) -> &str {
    name.strip_prefix(PREFIX).unwrap_or(name)
}
pub fn or_unknown(text: String) -> String {
    if text.is_empty() { "?".into() } else { text }
}
pub fn valid_name(name: &str) -> bool {
    !name.is_empty() && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
}

/// Only host names, as the box takes them: example.com, .example.com or *.example.com, separated by commas
pub fn check_allow(hosts: &str) -> Res<()> {
    for host in hosts.split([',', ' ', '\n']).filter(|h| !h.is_empty()) {
        let name = host.strip_prefix('*').filter(|h| h.starts_with('.')).unwrap_or(host);
        let name = name.strip_prefix('.').unwrap_or(name);
        if !name.split('.').all(|label| !label.is_empty() && label.chars().all(|c| c.is_ascii_alphanumeric() || c == '-')) {
            fail!("bad --allow entry '{host}': write only the name of the host, like example.com (or .example.com for its subdomains too)");
        }
    }
    Ok(())
}

/// This machine's time zone, as a name like Asia/Tokyo. None if that cannot be told (the box then goes by UTC)
fn local_time_zone() -> Option<String> {
    let set = env_or("TZ", "");
    let name = set.trim_start_matches(':');
    let name = name.rsplit_once("/zoneinfo/").map_or(name, |(_, n)| n).to_owned();
    let name = if name.is_empty() { jiff::tz::TimeZone::system().iana_name()?.to_owned() } else { name };
    let fine = |part: &str| !part.is_empty() && part.chars().all(|c| c.is_ascii_alphanumeric() || "_+-".contains(c));
    name.split('/').all(fine).then_some(name)
}

/// Tells whether the key in the environment is the one a box was made with (a checksum, not the key)
fn key_id() -> String {
    let text = format!("{}|{}", env_or("ANTHROPIC_API_KEY", ""), env_or("CLAUDE_CODE_OAUTH_TOKEN", ""));
    cksum(text.as_bytes())
}
/// The same as the POSIX program cksum, which the shell version of sandux used
fn cksum(data: &[u8]) -> String {
    let length = std::iter::successors(Some(data.len()), |n| Some(n >> 8)).take_while(|&n| n > 0).map(|n| n as u8);
    let mut crc = 0u32;
    for byte in data.iter().copied().chain(length) {
        crc ^= u32::from(byte) << 24;
        for _ in 0..8 {
            crc = if crc & 0x8000_0000 != 0 { (crc << 1) ^ 0x04c1_1db7 } else { crc << 1 };
        }
    }
    format!("{} {}", !crc, data.len())
}

fn local(port: u16) -> SocketAddr {
    (Ipv4Addr::LOCALHOST, port).into()
}
pub fn port_in_use(port: u16) -> bool {
    TcpStream::connect_timeout(&local(port), secs(1)).is_ok()
}
/// Does the screen's page come?
fn page_answers(port: &str) -> bool {
    let ask = || -> std::io::Result<bool> {
        let mut s = TcpStream::connect_timeout(&local(port.parse().map_err(std::io::Error::other)?), secs(2))?;
        s.set_read_timeout(Some(secs(2)))?;
        s.set_write_timeout(Some(secs(2)))?;
        s.write_all(b"GET /vnc.html HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n")?;
        let mut start = [0u8; 12];
        s.read_exact(&mut start)?;
        Ok(start.ends_with(b" 200"))
    };
    ask().unwrap_or(false)
}

fn open_url(url: &str) -> Res<()> {
    // Also from WSL, in the browser on Windows. (cmd.exe would trip over the & in the address)
    if (cfg!(windows) || net::in_wsl())
        && let Some(program) = net::windows_program("rundll32.exe")
    {
        quietly(Command::new(program).args(["url.dll,FileProtocolHandler", url]), Some(secs(20)))?;
        return Ok(());
    }
    for name in ["open", "xdg-open"] {
        if let Some(program) = sys::find_program(name) {
            quietly(Command::new(program).arg(url), Some(secs(20)))?;
            break;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cksum_is_that_of_posix() {
        assert_eq!(cksum(b""), "4294967295 0");
        assert_eq!(cksum(b"123456789"), "930766865 9");
        assert_eq!(cksum(&[b'a'; 300]), "1664553091 300");
    }

    #[test]
    fn allow_takes_only_hosts() {
        for good in ["", "example.com", ".example.com,*.example.org", "a.b-c.d, e.f"] {
            assert!(check_allow(good).is_ok(), "{good}");
        }
        for bad in ["*", ".", "a..b", "https://a.b/", "a.b:443", "a.b,*x.y", "../x", "a/b"] {
            assert!(check_allow(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn names() {
        assert!(valid_name("a-B_9"));
        for bad in ["", "a b", "a/b", "..", "é"] {
            assert!(!valid_name(bad), "{bad}");
        }
    }
}
