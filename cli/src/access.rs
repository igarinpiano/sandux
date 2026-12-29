//! What boxes can reach: sandux allow, blocked and test-net.

use crate::boxes::{Sandux, Start, check_allow, port_in_use, short, value};
use crate::engine::{Kind, PREFIX};
use crate::sys::{self, About, Failure, Res, Undisturbed, clean, collect, openly, quietly, secs};
use crate::{fail, info, net, out};
use std::net::{Ipv6Addr, TcpListener};
use std::process::Stdio;
use std::thread;

const SCRIPT: &str = "/usr/local/lib/sandux/allowlist";

impl Sandux {
    /// The allowlist of a running box in dev mode. The list is in the box, but only root can change it, and the AI is not
    /// root
    pub fn allow(&self, args: Vec<String>) -> Res<()> {
        const USAGE: &str = "usage: sandux allow [BOX] [--remove] HOST...   (without HOST: list what was added)";
        let (mut wanted, mut remove, mut hosts) = (None, false, Vec::new());
        for a in args {
            if a == "--remove" {
                remove = true;
            } else if a.starts_with('-') {
                fail!("{USAGE}");
            } else if a.contains('.') {
                hosts.push(a); // the name of a box has no dot in it
            } else if wanted.is_none() && hosts.is_empty() {
                wanted = Some(a);
            } else {
                fail!("{USAGE}");
            }
        }
        check_allow(&hosts.join(" "))?;
        let name = self.dev_box(wanted.as_deref())?;
        if !hosts.is_empty() {
            let mut command = vec![SCRIPT, if remove { "remove" } else { "add" }];
            command.extend(hosts.iter().map(String::as_str));
            if !openly(self.engine.root(&name, &command).stdin(Stdio::null()))? {
                fail!("the allowlist of {name} was not changed");
            }
            if remove {
                info!("no longer allowed in {name}: {}", hosts.join(" "));
            } else {
                info!("now allowed in {name}: {}  (the AI can send data there as well)", hosts.join(" "));
            }
        } else if remove {
            fail!("{USAGE}");
        }
        let added = sys::answer(&mut self.engine.root(&name, &[SCRIPT, "added"]), None)?.unwrap_or_default();
        if added.trim().is_empty() {
            out!("Nothing is added to the allowlist of {name}");
        } else {
            out!("Added to the allowlist of {name}:");
            for host in added.lines() {
                out!("  {}", clean(host));
            }
        }
        Ok(())
    }

    pub fn blocked(&self, args: &[String]) -> Res<()> {
        let name = self.dev_box(args.first().map(String::as_str))?;
        let text = sys::answer(&mut self.engine.root(&name, &[SCRIPT, "blocked"]), None)?;
        let Some(text) = text else { fail!("could not read what was blocked in {name}") };
        let (mut later, mut any) = (Vec::new(), false);
        for line in clean(&text).lines() {
            let mut parts = line.splitn(4, '\t');
            let [times, last, host, why] = std::array::from_fn(|_| parts.next().unwrap_or_default());
            if !any {
                out!("{:>6}  {:<19}  HOST", "TIMES", "LAST");
                any = true;
            }
            let why = if why.is_empty() { known_host(host).map(str::to_owned) } else { Some(format!("refused for another reason: {why}")) };
            match why {
                None => out!("{times:>6}  {last:<19}  {host}"),
                Some(why) => later.push(format!("{times:>6}  {last:<19}  {host}  ({why})")),
            }
        }
        for line in later {
            out!("{line}"); // what is probably of no interest comes last
        }
        if any {
            out!("To allow one, at once: sandux allow {} HOST", short(&name));
        } else {
            out!("Nothing was blocked in {name}");
        }
        Ok(())
    }

    /// The same list while a run ends, for its record: "times, last, host, reason" with tabs between
    pub fn blocked_list(&self, name: &str) -> Res<String> {
        let mut text = Vec::new();
        let mut cmd = self.engine.root(name, &[SCRIPT, "blocked"]);
        collect(cmd.stdin(Stdio::null()).stderr(Stdio::null()), Some(secs(10)), 20_000, &mut text)?;
        Ok(clean(&String::from_utf8_lossy(&text)))
    }

    /// A running box in dev mode that is new enough
    fn dev_box(&self, wanted: Option<&str>) -> Res<String> {
        let name = self.pick(wanted)?;
        self.need_running(&name)?;
        if sys::read(self.dir(&name).join("mode")) == "research" {
            fail!("{name} is in research mode, where every public website is allowed. There is no allowlist");
        }
        if !quietly(&mut self.engine.root(&name, &["test", "-x", SCRIPT]), None)? {
            fail!(
                "{name} was made from an older image, which cannot do this. Save your work, then: sandux pull, and sandux reset {}",
                short(&name)
            );
        }
        Ok(name)
    }
    pub fn need_running(&self, name: &str) -> Res<()> {
        if !self.engine.is_running(name)? {
            fail!("{name} is not running (sandux start --name {})", short(name));
        }
        Ok(())
    }

    // ------------------------------------------------------------ test-net
    /// Listens on this machine (the host), and
    ///   1. shows in a control experiment without the firewall that it really can be reached
    ///   2. shows that it cannot be reached from research and dev boxes
    pub fn test_net(&self, args: Vec<String>) -> Res<()> {
        let mut lans = Vec::new();
        let mut args = args.into_iter();
        while let Some(a) = args.next() {
            match a.as_str() {
                "--lan" => lans.push(value(&mut args, &a)?),
                _ => fail!("unknown option for test-net: {a}"),
            }
        }
        let port = (18080..18180).find(|&p| !port_in_use(p)).ok_or_else(|| Failure::Message("no free port for the test".into()))?;
        info!("listening on port {port} on this machine for the test");
        listen(port)?;

        // The box's way to this machine: its gateway, or, from a virtual machine of Docker's, an address with a name
        let mut targets = Vec::new();
        if let Some(name) = self.engine.name_of_this_machine()? {
            let mut cmd = self.engine.command(["run", "--rm", "--entrypoint", "getent", &self.image, "ahostsv4", name]);
            let address = sys::answer(&mut cmd, None)?.and_then(|t| t.split_whitespace().next().map(str::to_owned));
            info!(
                "boxes run in a virtual machine here; from there, this machine is {}",
                address.as_deref().unwrap_or("not known by a name (only its own addresses are tried)")
            );
            targets.extend(address.map(|a| format!("{a}:{port}")));
        } else {
            targets.push(format!("gateway:{port}"));
        }
        // (In wslc the virtual machine goes by the address of Windows as well, so without a firewall that leads back to itself)
        let mut only_blocked = Vec::new();
        let own = if self.engine.kind == Kind::Wslc { &mut only_blocked } else { &mut targets };
        own.extend(net::own_addresses().iter().map(|a| if a.contains(':') { format!("[{a}]:{port}") } else { format!("{a}:{port}") }));
        targets.extend(lans);

        let mut fine = true;
        out!("\n### 1/3 Control experiment (no firewall; a destination that cannot be reached here is not really tested)");
        let mut cmd = self.engine.command(["run", "--rm", "--user", "agent", "--entrypoint", "/usr/local/lib/sandux/nettest"]);
        if self.engine.speaks_docker() {
            cmd.args(["--security-opt", "no-new-privileges"]);
        }
        cmd.args([&self.image, "--mode", "none"]);
        cmd.args(targets.iter().flat_map(|t| ["--open", t]));
        cmd.args(["--open", "1.1.1.1:443", "--open", "[2606:4700:4700::1111]:443"]);
        fine &= openly(cmd.stdin(Stdio::null()))?;
        targets.extend(only_blocked);

        for (step, mode) in [(2, "research"), (3, "dev")] {
            out!("\n### {step}/3 Box in {mode} mode");
            fine &= self.test_box(mode, &targets)?;
        }
        out!();
        if fine {
            out!("Result: all OK");
            return Ok(());
        }
        out!("Result: something is NG (see the NG lines above)");
        Err(Failure::Exit(1))
    }

    fn test_box(&self, mode: &str, targets: &[String]) -> Res<bool> {
        let name = format!("{PREFIX}nettest-{mode}");
        struct Gone<'a>(&'a Sandux, &'a str);
        impl Drop for Gone<'_> {
            fn drop(&mut self) {
                let _undisturbed = Undisturbed::new();
                if matches!(self.0.engine.exists(self.1), Ok(true)) {
                    let _ = self.0.remove(self.1);
                }
            }
        }
        self.remove(&name)?;
        let _gone = Gone(self, &name);
        let mut fine = true;
        self.launch(&Start { name: Some(name.clone()), mode: Some(mode.into()), internal: true, ..Default::default() })?;
        let mut command = vec!["/usr/local/lib/sandux/nettest"];
        command.extend(targets.iter().flat_map(|t| ["--host", t.as_str()]));
        fine &= openly(self.engine.agent(&[], &name, &command).stdin(Stdio::null()))?;
        // To see why, when an allowed host could not be reached
        let errors = sys::answer(&mut self.engine.root(&name, &["/usr/local/lib/sandux/proxy-errors"]), None)?.unwrap_or_default();
        for line in clean(&errors).lines() {
            out!("      proxy: {line}");
        }
        let mut check = |ok: bool, good: &str, bad: &str| {
            out!("{}", if ok { format!("OK    {good}") } else { format!("NG    {bad}") });
            fine &= ok;
        };
        // On a line without IPv6 this cannot be tried for real, so at least check that the rule is there
        let rules = sys::everything(self.engine.root(&name, &["nft", "list", "chain", "inet", "sandux", "output"]), None)?.1;
        check(
            rules.lines().any(|l| l.split_once("meta nfproto ipv6 ").is_some_and(|(_, rest)| rest.contains("reject"))),
            "the rule that keeps the box from going out over IPv6 is there",
            "the rule that keeps the box from going out over IPv6 is missing",
        );
        // Can the blocked addresses of a running box be replaced after moving to another Wi-Fi (used by follow_network)?
        // In place of an address of this machine, add 1.1.1.1, which is reachable now, and see that it no longer is
        if mode == "research" {
            let networks = format!("{}1.1.1.1/32", net::to_block());
            let reaches = |address: &str| {
                let connect = format!("exec 3<>/dev/tcp/{address}/443");
                quietly(&mut self.engine.agent(&[], &name, &["timeout", "5", "bash", "-c", &connect]), Some(secs(10)))
            };
            let ok = quietly(&mut self.engine.root(&name, &["/usr/local/lib/sandux/firewall", "hosts", &networks]), None)?
                && !reaches("1.1.1.1")?
                && reaches("8.8.8.8")?;
            check(
                ok,
                "the blocked addresses of a running box can be replaced",
                "the blocked addresses of a running box cannot be replaced",
            );
        }
        Ok(self.remove(&name)? && fine)
    }
}

/// Hosts that programs in the box try by themselves
pub fn known_host(host: &str) -> Option<&'static str> {
    Some(match host {
        "http-intake.logs.us5.datadoghq.com" | "browser-intake-us5-datadoghq.com" => "Claude Code's telemetry; it works without",
        "downloads.claude.ai" => "Claude Code's update check and plugins",
        "update.googleapis.com" | "content-autofill.googleapis.com" | "optimizationguide-pa.googleapis.com" | "clients2.google.com" => {
            "Chromium itself; pages work without"
        }
        _ => return None,
    })
}

/// A listener that hangs up at once (IPv4 and IPv6). It is visible from the LAN too, so it returns nothing at all.
/// (Rust sets SO_REUSEADDR except on Windows, so this works again right after the last test)
fn listen(port: u16) -> Res<()> {
    let mut listeners = Vec::new();
    // On most systems the one for IPv6 takes IPv4 as well; the second fails then, and that is fine
    listeners.extend(TcpListener::bind((Ipv6Addr::UNSPECIFIED, port)));
    let second = TcpListener::bind(("0.0.0.0", port));
    if listeners.is_empty() {
        listeners.push(second.about(format!("could not listen on port {port} for the test"))?);
    } else {
        listeners.extend(second);
    }
    for listener in listeners {
        thread::spawn(move || listener.incoming().for_each(drop));
    }
    Ok(())
}
