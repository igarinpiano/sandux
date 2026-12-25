//! What runs the boxes: Apple container, Docker or Podman.

use crate::sys::{self, Failure, Res, answer, quietly, secs, sleep};
use crate::{fail, net};
use std::path::PathBuf;
use std::process::{Command, Stdio};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Kind {
    Apple,
    Docker,
    Podman,
}

#[derive(Clone, Copy)]
pub struct Engine {
    pub kind: Kind,
}

/// Capabilities needed at startup. The entrypoint drops them all once the firewall is in place
pub const CAPS: [&str; 7] = ["NET_ADMIN", "SETUID", "SETGID", "SETPCAP", "CHOWN", "DAC_OVERRIDE", "FOWNER"];
pub const PREFIX: &str = "sandux-";

impl Engine {
    /// None if there is nothing to run boxes with
    pub fn find() -> Res<Option<Self>> {
        let kind = match std::env::var("SANDUX_BACKEND").unwrap_or_default().as_str() {
            "" => {
                let there = |name| sys::find_program(name).is_some();
                if cfg!(target_os = "macos") && there("container") {
                    Kind::Apple
                } else if there("docker") {
                    Kind::Docker
                } else if there("podman") {
                    Kind::Podman
                } else {
                    return Ok(None);
                }
            }
            "apple" => Kind::Apple,
            "docker" => Kind::Docker,
            "podman" => Kind::Podman,
            other => fail!("unknown SANDUX_BACKEND '{other}'"),
        };
        Ok(Some(Engine { kind }))
    }
    pub fn need() -> Res<Self> {
        match Self::find()? {
            Some(engine) => Ok(engine),
            None if cfg!(target_os = "macos") => fail!(
                "nothing to run boxes with was found. On a Mac with Apple silicon and macOS 26 or later, install Apple container
(https://github.com/apple/container/releases/latest). On any other Mac, install Docker Desktop, OrbStack or Colima"
            ),
            None => fail!("nothing to run boxes with was found. Install Docker or Podman"),
        }
    }

    pub fn name(&self) -> &'static str {
        match self.kind {
            Kind::Apple => "apple",
            Kind::Docker => "docker",
            Kind::Podman => "podman",
        }
    }
    pub fn program(&self) -> &'static str {
        if self.kind == Kind::Apple { "container" } else { self.name() }
    }
    pub fn is_apple(&self) -> bool {
        self.kind == Kind::Apple
    }
    pub fn command<I: AsRef<std::ffi::OsStr>>(&self, args: impl IntoIterator<Item = I>) -> Command {
        let mut cmd = Command::new(self.program());
        cmd.args(args);
        cmd
    }

    // ------------------------------------------------------------ boxes
    pub fn exists(&self, name: &str) -> Res<bool> {
        match self.kind {
            Kind::Apple => Ok(self.names(&["list", "--all", "--quiet"])?.iter().any(|n| n == name)),
            _ => quietly(&mut self.command(["container", "inspect", name]), None),
        }
    }
    pub fn is_running(&self, name: &str) -> Res<bool> {
        match self.kind {
            Kind::Apple => Ok(self.names(&["list", "--quiet"])?.iter().any(|n| n == name)),
            _ => Ok(answer(&mut self.command(["inspect", "-f", "{{.State.Running}}", name]), None)?.is_some_and(|a| a.trim() == "true")),
        }
    }
    /// Has the box really stopped? One failed query (while Docker restarts, say) does not count
    pub fn is_gone(&self, name: &str) -> Res<bool> {
        for _ in 0..3 {
            if self.is_running(name)? {
                return Ok(false);
            }
            sleep(secs(1))?;
        }
        self.is_up()
    }
    /// Tells "there is no box" from "cannot tell, because Docker or the like is not running"
    pub fn is_up(&self) -> Res<bool> {
        quietly(&mut if self.is_apple() { self.command(["list", "--quiet"]) } else { self.command(["ps", "-q"]) }, None)
    }
    /// The names of all boxes of sandux, stopped ones too
    pub fn all_boxes(&self) -> Res<Vec<String>> {
        self.names(if self.is_apple() { &["list", "--all", "--quiet"] } else { &["ps", "-a", "--format", "{{.Names}}"] })
    }
    pub fn running_boxes(&self) -> Res<Vec<String>> {
        self.names(if self.is_apple() { &["list", "--quiet"] } else { &["ps", "--format", "{{.Names}}"] })
    }
    fn names(&self, args: &[&str]) -> Res<Vec<String>> {
        let (mut cmd, mut text) = (self.command(args), Vec::new());
        // Docker says why when it cannot answer
        cmd.stdin(Stdio::null()).stderr(if self.is_apple() { Stdio::null() } else { Stdio::inherit() });
        if !sys::collect(&mut cmd, None, u64::MAX, &mut text)? {
            text.clear();
        }
        Ok(String::from_utf8_lossy(&text).lines().map(str::trim).filter(|n| n.starts_with(PREFIX)).map(str::to_owned).collect())
    }
    pub fn stop(&self, name: &str) -> Res<bool> {
        quietly(&mut self.command(["stop", name]), None)
    }
    pub fn remove(&self, name: &str) -> Res<()> {
        if self.is_apple() {
            self.stop(name)?;
            quietly(&mut self.command(["delete", name]), None)?;
        } else {
            quietly(&mut self.command(["rm", "-f", name]), None)?;
        }
        Ok(())
    }

    // ------------------------------------------------------------ commands in a box
    /// Runs a command in the box as the agent user, under the same restrictions as the box's own processes (the end of
    /// image/sandux/entrypoint). exec itself applies none of them, and the AI can get at what runs as agent, so go in as
    /// root and let go of everything before the command starts
    pub fn agent(&self, options: &[&str], name: &str, command: &[&str]) -> Command {
        let mut cmd = self.command(["exec"]);
        cmd.args(options).args(["--user", "root", name]);
        cmd.args(["/usr/bin/env", "-u", "SANDUX_VNC_PASSWORD", "-u", "SANDUX_HOST_ADDRS"]);
        cmd.args(["HOME=/home/agent", "USER=agent", "LOGNAME=agent"]);
        cmd.args(["/usr/bin/setpriv", "--reuid=agent", "--regid=agent", "--init-groups"]);
        cmd.args(["--inh-caps=-all", "--ambient-caps=-all", "--bounding-set=-all", "--no-new-privs"]);
        cmd.args(["--seccomp-filter", "/etc/sandux/no-vsock.bpf", "--"]).args(command);
        cmd
    }
    /// Runs one of the box's own scripts as root. Only for scripts that touch nothing the AI can write to
    pub fn root(&self, name: &str, command: &[&str]) -> Command {
        let mut cmd = self.command(["exec", "--user", "root", name]);
        cmd.args(command);
        cmd
    }

    // ------------------------------------------------------------ the engine itself
    /// Is Apple container ready to run boxes? Checked first, so as not to fail after a large download
    pub fn need_ready(&self) -> Res<()> {
        if !self.is_apple() {
            return Ok(());
        }
        if !self.is_up()? {
            fail!("Apple container is not running. Run this, then try again:\n    container system start");
        }
        // The kernel (the core of Linux) is missing if you answered n the first time you ran container system start.
        // When this cannot be checked (say, the location has changed), carry on rather than stop
        let status = answer(&mut self.command(["system", "status", "--format", "json"]), None)?.unwrap_or_default();
        let root = json_string(&status, "appRoot")
            .map(PathBuf::from)
            .or_else(|| Some(std::env::home_dir()?.join("Library/Application Support/com.apple.container")));
        let Some(kernels) = root.map(|r| r.join("kernels")) else { return Ok(()) };
        if kernels.is_dir() && !kernels.join("default.kernel-arm64").exists() {
            fail!(
                "Apple container has no Linux kernel to run boxes with. Run this, then try again
(about 700 MB from GitHub, only this once):
    container system kernel set --recommended"
            );
        }
        Ok(())
    }

    /// CPUs and memory (bytes) that boxes can have in all. Docker Desktop, Colima and the like run boxes in a virtual
    /// machine of their own, which has less than this machine, and refuse to give a box more CPUs than that
    pub fn size(&self) -> Res<(Option<u64>, Option<u64>)> {
        let format = match self.kind {
            Kind::Apple => return Ok((None, None)),
            Kind::Docker => "{{.NCPU}} {{.MemTotal}}",
            Kind::Podman => "{{.Host.CPUs}} {{.Host.MemTotal}}",
        };
        let text = answer(&mut self.command(["info", "--format", format]), None)?.unwrap_or_default();
        let mut numbers = text.split_whitespace().map(|n| n.parse().ok().filter(|&n| n > 0));
        Ok((numbers.next().flatten(), numbers.next().flatten()))
    }

    /// Do boxes run in a virtual machine of Docker's or Podman's, rather than on this machine itself?
    /// Then the box's gateway is that virtual machine, and this machine goes by another name
    pub fn in_vm(&self) -> Res<bool> {
        Ok(match self.kind {
            Kind::Apple => false,
            Kind::Podman => cfg!(target_os = "macos"),
            Kind::Docker => {
                let format = "{{(index .IPAM.Config 0).Gateway}}";
                let gateway = answer(&mut self.command(["network", "inspect", "bridge", "--format", format]), None)?.unwrap_or_default();
                let gateway = gateway.trim();
                !gateway.is_empty() && !net::own_addresses().iter().any(|a| a == gateway)
            }
        })
    }

    /// For commands of which only the errors matter to the user. Fails with a message
    pub fn show_errors(&self, args: &[&str], problem: &str) -> Res<()> {
        let mut cmd = self.command(args);
        if sys::openly(cmd.stdin(Stdio::null()).stdout(Stdio::null()))? { Ok(()) } else { Err(Failure::Message(problem.to_owned())) }
    }
    /// For commands whose output the user should see. Fails with a message
    pub fn show(&self, args: &[&str], problem: &str) -> Res<()> {
        if sys::openly(self.command(args).stdin(Stdio::null()))? { Ok(()) } else { Err(Failure::Message(problem.to_owned())) }
    }
}

/// The value of a text in JSON, wherever it is. Enough for the one place where it is needed
fn json_string(json: &str, key: &str) -> Option<String> {
    let rest = &json[json.find(&format!("\"{key}\""))? + key.len() + 2..];
    let rest = rest.trim_start().strip_prefix(':')?.trim_start().strip_prefix('"')?;
    Some(rest[..rest.find('"')?].replace("\\/", "/"))
}

#[cfg(test)]
mod tests {
    #[test]
    fn json_string_finds_the_value() {
        let json = r#"{"status":"running", "appRoot" : "\/Users\/me\/Library\/x y", "n":1}"#;
        assert_eq!(super::json_string(json, "appRoot").unwrap(), "/Users/me/Library/x y");
        assert_eq!(super::json_string(json, "other"), None);
        assert_eq!(super::json_string(json, "n"), None);
    }
}
