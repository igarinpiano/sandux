//! sandux share: opens the screen of a box to other devices (a phone, another computer), wherever they are.
//!
//! The screen itself only listens on 127.0.0.1, with a password of 8 characters. That is too little for the internet, so this puts
//! a gate before it: a small server on this machine that lets nobody through without a long code. What carries it to the outside
//! is up to the user: Tailscale, Cloudflare, any other command that makes a tunnel, or a reverse proxy of their own.
//!
//! The gate runs outside the box, so nothing in there can see or change the code. It passes only what the screen needs, in both
//! directions: the box does not get to see where a visitor comes from, nor to set cookies for the public address.

use crate::boxes::{Sandux, value};
use crate::sys::{self, About, Failure, Res, clean_name, interrupted, millis, note_interrupt, own_group, secs};
use crate::{fail, info, out};
use std::io::{self, BufRead, BufReader, Read, Write};
use std::net::{IpAddr, Ipv4Addr, Shutdown, SocketAddr, TcpListener, TcpStream};
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering::SeqCst};
use std::sync::{Arc, Mutex, OnceLock, mpsc};
use std::thread;
use std::time::Instant;

const USAGE: &str = "usage: sandux share [BOX] [--with tailscale|cloudflare|ngrok|'COMMAND {port}'] [--mail ADDRESS]...
                    [--port N] [--listen ADDRESS] [--url URL] [--hours N]";
/// What a visitor may send before the empty line
const MOST: u64 = 32 << 10;
const VISITORS: usize = 200;

struct Options {
    name: Option<String>,
    with: Option<String>,
    mails: Vec<String>,
    port: u16,
    listen: IpAddr,
    url: Option<String>,
    hours: u64,
}
impl Options {
    fn parse(args: Vec<String>) -> Res<Self> {
        let mut o = Options { name: None, with: None, mails: vec![], port: 0, listen: Ipv4Addr::LOCALHOST.into(), url: None, hours: 24 };
        let mut args = args.into_iter();
        while let Some(a) = args.next() {
            match a.as_str() {
                "--with" => o.with = Some(value(&mut args, &a)?),
                "--mail" => o.mails.push(value(&mut args, &a)?),
                "--port" => o.port = value(&mut args, &a)?.parse().about("--port")?,
                "--listen" => o.listen = value(&mut args, &a)?.parse().about("--listen (an IP address of this machine)")?,
                "--url" => {
                    let url = value(&mut args, &a)?;
                    if !(url.starts_with("https://") || url.starts_with("http://")) || url.contains(char::is_whitespace) {
                        fail!("--url is the address that you open, like https://box.example.com");
                    }
                    o.url = Some(url.trim_end_matches('/').to_owned());
                }
                "--hours" => o.hours = value(&mut args, &a)?.parse().about("--hours (a whole number; 0 for no limit)")?,
                _ if a.starts_with('-') || o.name.is_some() => fail!("{USAGE}"),
                _ => o.name = Some(a),
            }
        }
        if !o.mails.is_empty() && o.with.as_deref() != Some("cloudflare") {
            fail!("--mail goes with --with cloudflare, which sends a code to that address before it lets anybody through");
        }
        if o.mails.iter().any(|m| !m.contains('@') || m.starts_with('-')) {
            fail!("--mail is an e-mail address (or '*@example.com' for all of that domain)");
        }
        Ok(o)
    }
}

impl Sandux {
    pub fn share(&self, args: Vec<String>) -> Res<()> {
        let o = Options::parse(args)?;
        let name = self.pick(o.name.as_deref())?;
        self.need_running(&name)?;
        let dir = self.dir(&name);
        let screen: u16 = sys::read(dir.join("port"))
            .parse()
            .map_err(|_| Failure::Message(format!("no state for {name} (was it started with this sandux?)")))?;
        let tunnel = o.with.as_deref().map(|w| Tunnel::new(w, &o.mails)).transpose()?;

        let gate = Arc::new(Gate {
            screen,
            password: sys::read(dir.join("vnc-password")),
            code: new_code(),
            session: sys::random(40),
            address: OnceLock::new(),
            wrong: Mutex::new(0),
            visitors: AtomicUsize::new(0),
        });
        let listener = TcpListener::bind((o.listen, o.port)).about(format!("could not listen on {}:{}", o.listen, o.port))?;
        let here = listener.local_addr()?;
        let doorman = gate.clone();
        thread::spawn(move || {
            for visitor in listener.incoming().flatten() {
                let gate = doorman.clone();
                // (A tunnel keeps few connections open. Many more are no use to anybody)
                if gate.visitors.fetch_add(1, SeqCst) >= VISITORS {
                    gate.visitors.fetch_sub(1, SeqCst);
                    continue;
                }
                thread::spawn(move || {
                    let _ = gate.serve(&visitor);
                    let _ = visitor.shutdown(Shutdown::Both);
                    gate.visitors.fetch_sub(1, SeqCst);
                });
            }
        });

        let mut running = tunnel.map(|t| t.start(here)).transpose()?;
        let address = o.url.clone().or(match &mut running {
            Some(r) => r.address()?,
            None => None,
        });
        if let Some(a) = &address {
            let _ = gate.address.set(a.clone());
        }
        out!("box:      {name}");
        match &address {
            Some(a) => {
                out!("address:  {a}/#code={}", gate.code);
                out!("code:     {}   (it asks for this if you open the address without the part after #)", gate.code);
            }
            None => {
                if running.is_none() {
                    out!("Point your tunnel or reverse proxy at http://{here}, and open its address. It asks for this:");
                } else {
                    out!("Open the address that you see above. It asks for this:");
                }
                out!("code:     {}", gate.code);
            }
        }
        if address.as_ref().is_some_and(|a| a.starts_with("http://")) || (address.is_none() && !o.listen.is_loopback()) {
            info!("note: without https, everybody on the way can read what you type and see (unless it goes through a VPN)");
        }
        info!(
            "whoever has the code can see and use the box. Ctrl-C ends this{}",
            match o.hours {
                0 => ", and so does stopping the box".to_owned(),
                1 => ", and so does stopping the box, or 1 hour".to_owned(),
                n => format!(", and so does stopping the box, or {n} hours"),
            }
        );

        let started = Instant::now();
        let mut looked = Instant::now();
        let why = loop {
            if interrupted() {
                note_interrupt();
                break "";
            }
            if let Some(r) = &mut running
                && r.child.try_wait()?.is_some()
            {
                thread::sleep(millis(200)); // its last words are on their way
                r.listen();
                r.show();
                break "what carried it to the outside has ended";
            }
            if let Some(r) = &mut running {
                r.listen();
            }
            if o.hours > 0 && started.elapsed() > secs(o.hours.saturating_mul(3600)) {
                break "the time is up";
            }
            if looked.elapsed() > secs(15) {
                if self.engine.is_gone(&name)? {
                    break "the box has stopped";
                }
                looked = Instant::now();
            }
            thread::sleep(millis(100));
        };
        drop(running);
        info!("{why}{}{name} can only be opened from this machine again", if why.is_empty() { "" } else { "; " });
        if why.is_empty() || why.starts_with("the time") { Ok(()) } else { Err(Failure::Exit(1)) }
    }
}

// ---------------------------------------------------------------- the code
/// 20 letters that are easy to tell apart (99 bits), in groups so that a person can type them
fn new_code() -> String {
    const LETTERS: &[u8; 31] = b"abcdefghjkmnpqrstuvwxyz23456789";
    let mut code = String::new();
    while code.len() < 23 {
        // sys::random gives letters and digits. Those that are not in the list are left out, so the others stay as likely
        for c in sys::random(40).bytes().filter(|c| LETTERS.contains(c)) {
            if matches!(code.len(), 5 | 11 | 17) {
                code.push('-');
            }
            if code.len() < 23 {
                code.push(char::from(c));
            }
        }
    }
    code
}
/// Compares without telling by the time it takes how much was right. Capitals and what is between the groups do not matter
fn same_code(given: &str, code: &str) -> bool {
    let plain = |t: &str| t.bytes().filter(u8::is_ascii_alphanumeric).map(|b| b.to_ascii_lowercase()).collect::<Vec<_>>();
    same(&plain(given), &plain(code))
}
fn same(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && !a.is_empty() && a.iter().zip(b).fold(0, |all, (x, y)| all | (x ^ y)) == 0
}

// ---------------------------------------------------------------- the gate
struct Gate {
    /// The port of the box's screen on this machine
    screen: u16,
    password: String,
    code: String,
    /// What the cookie of a browser that has entered the code says
    session: String,
    /// The public address, if it is known
    address: OnceLock<String>,
    /// How many wrong codes there have been. Locked for a second after each one, so that they take turns
    wrong: Mutex<u64>,
    visitors: AtomicUsize,
}

struct Head {
    first: String,
    fields: Vec<(String, String)>,
}
impl Head {
    /// Reads up to the empty line. Not a byte more is taken from `from`
    fn read(from: &mut impl BufRead) -> io::Result<Self> {
        let odd = || io::Error::from(io::ErrorKind::InvalidData);
        let mut from = from.take(MOST);
        let mut line = || -> io::Result<String> {
            let mut text = Vec::new();
            from.read_until(b'\n', &mut text)?;
            let text = text.strip_suffix(b"\r\n").ok_or_else(odd)?;
            let fine = |b: &u8| *b == b'\t' || !b.is_ascii_control();
            if text.iter().all(fine) { String::from_utf8(text.to_vec()).map_err(|_| odd()) } else { Err(odd()) }
        };
        let first = line()?;
        let mut fields = Vec::new();
        loop {
            let next = line()?;
            if next.is_empty() {
                return Ok(Head { first, fields });
            }
            let (name, value) = next.split_once(':').ok_or_else(odd)?;
            if name.is_empty() || !name.bytes().all(|b| b.is_ascii_alphanumeric() || b"-_.!#$%&'*+^`|~".contains(&b)) {
                return Err(odd());
            }
            fields.push((name.to_ascii_lowercase(), value.trim().to_owned()));
        }
    }
    fn get(&self, name: &str) -> Option<&str> {
        self.fields.iter().find(|(n, _)| n == name).map(|(_, v)| v.as_str())
    }
    fn cookies(&self) -> impl Iterator<Item = (&str, &str)> {
        let all = self.fields.iter().filter(|(n, _)| n == "cookie");
        all.flat_map(|(_, v)| v.split(';')).filter_map(|c| c.trim().split_once('='))
    }
}

impl Gate {
    /// One request, and then the connection ends (or becomes the screen's)
    fn serve(&self, visitor: &TcpStream) -> io::Result<()> {
        visitor.set_read_timeout(Some(secs(20)))?;
        visitor.set_write_timeout(Some(secs(60)))?;
        let mut from = BufReader::new(visitor);
        let head = match Head::read(&mut from) {
            Ok(h) => h,
            Err(e) if e.kind() == io::ErrorKind::InvalidData => return answer(visitor, "400 Bad Request", &[], "Bad request\n"),
            Err(e) => return Err(e),
        };
        let mut parts = head.first.split(' ');
        let (method, path) = (parts.next().unwrap_or_default(), parts.next().unwrap_or_default());
        let version = parts.next().unwrap_or_default();
        if !version.starts_with("HTTP/1.") || parts.next().is_some() || !path.starts_with('/') {
            return answer(visitor, "400 Bad Request", &[], "Bad request\n");
        }
        // With a reverse proxy that puts it under a path of its own (/box/), what counts is the end
        let page = path.split('?').next().unwrap_or_default();
        if method == "POST" && page.ends_with("/sandux/enter") {
            return self.enter(visitor, &mut from, &head);
        }
        if !matches!(method, "GET" | "HEAD")
            || head.get("transfer-encoding").is_some()
            || !matches!(head.get("content-length"), None | Some("0"))
        {
            return answer(visitor, "405 Method Not Allowed", &[], "Not allowed\n");
        }
        let is_socket = head.get("upgrade").is_some_and(|u| u.eq_ignore_ascii_case("websocket"));
        let entered = head.cookies().any(|(n, v)| COOKIES.contains(&n) && same(v.as_bytes(), self.session.as_bytes()));
        match (entered, is_socket) {
            (false, true) => answer(visitor, "403 Forbidden", &[], "Enter the code first\n"),
            (false, false) if method == "HEAD" => answer(visitor, "200 OK", &[], ""),
            (false, false) => self.door(visitor),
            (true, true) if !self.own_page(&head) => answer(visitor, "403 Forbidden", &[], "Not from this page\n"),
            (true, false) if page.ends_with('/') => answer(visitor, "302 Found", &[("Location", &self.next())], ""),
            _ => self.pass(visitor, from, &head, method, path, is_socket),
        }
    }

    /// Does this come from a page of ours? Any website that is open in the same browser can try to connect as well. A tunnel hands
    /// on the name that it was asked for, in one of these, or else --url tells it
    fn own_page(&self, head: &Head) -> bool {
        let Some(origin) = head.get("origin") else { return false };
        let names = [head.get("host"), head.get("x-forwarded-host"), self.address.get().map(String::as_str)];
        names.into_iter().flatten().any(|own| same_place(own, origin))
    }

    /// The page behind the door. The password goes after the #, which browsers do not send anywhere
    fn next(&self) -> String {
        format!("vnc.html?autoconnect=1&resize=scale#password={}", self.password)
    }

    /// The page that asks for the code
    fn door(&self, visitor: &TcpStream) -> io::Result<()> {
        let nonce = sys::random(20);
        let policy = format!(
            "default-src 'none'; style-src 'nonce-{nonce}'; script-src 'nonce-{nonce}'; connect-src 'self'; form-action 'none'; base-uri 'none'; frame-ancestors 'none'"
        );
        let page = include_str!("share.html").replace("NONCE", &nonce);
        answer(visitor, "200 OK", &[("Content-Type", "text/html; charset=utf-8"), ("Content-Security-Policy", &policy)], &page)
    }

    fn enter(&self, visitor: &TcpStream, from: &mut impl Read, head: &Head) -> io::Result<()> {
        let length = head.get("content-length").and_then(|l| l.parse().ok()).filter(|&l: &u64| l <= 200);
        let Some(length) = length else { return answer(visitor, "400 Bad Request", &[], "Bad request\n") };
        let mut given = Vec::new();
        from.take(length).read_to_end(&mut given)?;
        let given = String::from_utf8_lossy(&given);
        let who = visitor_name(head);
        if !self.own_page(head) {
            info!(
                "a visitor{who} came through something that does not hand on the address that was asked for. Start again with --url and the address that you open"
            );
            return answer(
                visitor,
                "400 Bad Request",
                &[],
                "This address is not known to sandux share. Start it with --url and this address.\n",
            );
        }
        if !same_code(&given, &self.code) {
            let mut wrong = self.wrong.lock().expect("no panic");
            *wrong += 1;
            if *wrong <= 5 || wrong.is_power_of_two() {
                info!("somebody entered a wrong code (number {wrong}){who}");
            }
            thread::sleep(secs(1));
            return answer(visitor, "403 Forbidden", &[], "That is not the code\n");
        }
        info!("{} somebody entered the code{who}", jiff::ZonedDateTime::now().strftime("%H:%M"));
        // Over https, use the kind of cookie that browsers send back to nowhere else and never without https
        let https = head.get("x-forwarded-proto").is_some_and(|p| p.eq_ignore_ascii_case("https"));
        let cookie = if https {
            format!("{}={}; Path=/; HttpOnly; SameSite=Strict; Secure", COOKIES[0], self.session)
        } else {
            format!("{}={}; Path=/; HttpOnly; SameSite=Strict", COOKIES[1], self.session)
        };
        answer(visitor, "200 OK", &[("Set-Cookie", &cookie)], &self.next())
    }

    /// Hands a request on to the box's screen, and its answer back
    fn pass(
        &self,
        visitor: &TcpStream,
        from: BufReader<&TcpStream>,
        head: &Head,
        method: &str,
        path: &str,
        is_socket: bool,
    ) -> io::Result<()> {
        let to = SocketAddr::from((Ipv4Addr::LOCALHOST, self.screen));
        let Ok(screen) = TcpStream::connect_timeout(&to, secs(10)) else {
            return answer(visitor, "502 Bad Gateway", &[], "The box does not answer. Has it stopped?\n");
        };
        screen.set_read_timeout(Some(secs(60)))?;
        screen.set_write_timeout(Some(secs(60)))?;
        let mut request = format!("{method} {path} HTTP/1.1\r\nHost: {to}\r\nOrigin: http://127.0.0.1\r\n");
        for (name, value) in &head.fields {
            if matches!(name.as_str(), "accept" | "user-agent" | "if-modified-since") || (is_socket && name.starts_with("sec-websocket-")) {
                request.push_str(&format!("{name}: {value}\r\n"));
            }
        }
        request.push_str(if is_socket { "Upgrade: websocket\r\nConnection: Upgrade\r\n\r\n" } else { "Connection: close\r\n\r\n" });
        (&screen).write_all(request.as_bytes())?;

        let mut back = BufReader::new(&screen);
        let reply = Head::read(&mut back)?;
        let switched = is_socket && reply.first.split(' ').nth(1) == Some("101");
        let mut text = format!("{}\r\n", reply.first);
        for (name, value) in &reply.fields {
            let wanted = matches!(name.as_str(), "content-type" | "content-length" | "last-modified" | "cache-control")
                || (switched && (name.starts_with("sec-websocket-") || name == "upgrade"));
            if wanted {
                text.push_str(&format!("{name}: {value}\r\n"));
            }
        }
        text.push_str(if switched { "Connection: Upgrade\r\n\r\n" } else { "Connection: close\r\n" });
        if !switched {
            text.push_str(HEADERS);
            text.push_str("\r\n");
        }
        (&*visitor).write_all(text.as_bytes())?;
        if !switched {
            io::copy(&mut back, &mut &*visitor)?;
            return Ok(());
        }
        // From here on it is the screen's own language, both ways, for as long as the page is open
        visitor.set_read_timeout(None)?;
        screen.set_read_timeout(None)?;
        let mut from = from;
        thread::scope(|scope| {
            scope.spawn(|| {
                let _ = io::copy(&mut from, &mut &screen);
                let _ = screen.shutdown(Shutdown::Both);
            });
            let _ = io::copy(&mut back, &mut &*visitor);
            let _ = visitor.shutdown(Shutdown::Both);
        });
        Ok(())
    }
}

/// With https, and without
const COOKIES: [&str; 2] = ["__Host-sandux", "sandux"];
const HEADERS: &str =
    "X-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\nX-Robots-Tag: noindex\r\n";

fn answer(mut to: &TcpStream, status: &str, fields: &[(&str, &str)], text: &str) -> io::Result<()> {
    let mut head =
        format!("HTTP/1.1 {status}\r\nConnection: close\r\nCache-Control: no-store\r\nContent-Length: {}\r\n{HEADERS}", text.len());
    if !fields.iter().any(|(n, _)| *n == "Content-Type") {
        head.push_str("Content-Type: text/plain; charset=utf-8\r\n");
    }
    for (name, value) in fields {
        head.push_str(&format!("{name}: {value}\r\n"));
    }
    to.write_all(format!("{head}\r\n{text}").as_bytes())
}

/// Is this the name of the same place, as browsers and tunnels write it?
fn same_place(a: &str, b: &str) -> bool {
    let plain = |name: &str| {
        let name = name.split_once("://").map_or(name, |(_, rest)| rest);
        let name = name.split('/').next().unwrap_or_default().to_ascii_lowercase();
        name.strip_suffix(":443").or(name.strip_suffix(":80")).unwrap_or(&name).to_owned()
    };
    !plain(a).is_empty() && plain(a) == plain(b)
}

/// Where a visitor says to come from, for the messages. (Only the tunnel knows, and it tells in one of these)
fn visitor_name(head: &Head) -> String {
    let mut known = Vec::new();
    if let Some(user) = head.get("tailscale-user-login") {
        known.push(user.to_owned());
    }
    let address = head.get("cf-connecting-ip").or_else(|| head.get("x-forwarded-for")?.split(',').next());
    known.extend(address.map(|a| a.trim().to_owned()));
    let browser = head.get("user-agent").unwrap_or_default();
    known.extend(
        ["iPhone", "iPad", "Android", "Windows", "Macintosh", "CrOS", "Linux"].iter().find(|s| browser.contains(*s)).map(|s| s.to_string()),
    );
    let known = known.join(", ");
    if known.is_empty() { known } else { format!(" ({})", clean_name(known.get(..100).unwrap_or(&known))) }
}

// ---------------------------------------------------------------- what carries it to the outside
enum Tunnel {
    /// A program whose output tells the address
    Known { program: PathBuf, args: Vec<String>, name: &'static str },
    /// Whatever the user says
    Command(String),
}
struct Running {
    child: Child,
    lines: mpsc::Receiver<String>,
    /// None if the user reads the address from the output
    name: Option<&'static str>,
    said: Vec<String>,
}

impl Tunnel {
    fn new(with: &str, mails: &[String]) -> Res<Self> {
        let find = |name: &'static str, elsewhere: &str, get: &str| -> Res<PathBuf> {
            let other = Some(PathBuf::from(elsewhere)).filter(|p| p.is_file());
            match sys::find_program(name).or(other) {
                Some(p) => Ok(p),
                None => fail!("{name} was not found. Get it from {get}"),
            }
        };
        let args = |list: &[&str]| list.iter().map(|&a| a.to_owned()).collect::<Vec<_>>();
        Ok(match with {
            "tailscale" => {
                let app = if cfg!(windows) {
                    r"C:\Program Files\Tailscale\tailscale.exe"
                } else {
                    "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
                };
                Tunnel::Known {
                    program: find("tailscale", app, "https://tailscale.com/download")?,
                    args: args(&["serve", "{port}"]),
                    name: "tailscale",
                }
            }
            "cloudflare" => {
                let mut args = args(&["tunnel", "--no-autoupdate", "--url", "http://127.0.0.1:{port}"]);
                mails.iter().for_each(|m| args.extend(["--allowed-mail".to_owned(), m.clone()]));
                let app = r"C:\Program Files (x86)\cloudflared\cloudflared.exe";
                let get = "https://developers.cloudflare.com/tunnel/downloads/";
                Tunnel::Known { program: find("cloudflared", app, get)?, args, name: "cloudflare" }
            }
            "ngrok" => {
                let args = args(&["http", "{port}", "--log", "stdout", "--log-format", "logfmt"]);
                Tunnel::Known { program: find("ngrok", "", "https://ngrok.com/download")?, args, name: "ngrok" }
            }
            _ if with.contains("{port}") => Tunnel::Command(with.to_owned()),
            _ => fail!(
                "--with is tailscale, cloudflare, ngrok, or a command with {{port}} in it, like 'cloudflared tunnel run --url http://127.0.0.1:{{port}} my-tunnel'"
            ),
        })
    }

    fn start(self, here: SocketAddr) -> Res<Running> {
        let port = here.port().to_string();
        let (mut cmd, name) = match &self {
            Tunnel::Known { program, args, name } => {
                let mut cmd = Command::new(program);
                cmd.args(args.iter().map(|a| a.replace("{port}", &port)));
                (cmd, Some(*name))
            }
            Tunnel::Command(text) => {
                let text = text.replace("{port}", &port);
                let mut cmd = Command::new(if cfg!(windows) { "cmd" } else { "/bin/sh" });
                #[cfg(unix)]
                cmd.args(["-c", &text]);
                #[cfg(windows)] // (it does not go by the quotes that Rust would put)
                std::os::windows::process::CommandExt::raw_arg(&mut cmd, format!("/D /S /C \"{text}\""));
                (cmd, None)
            }
        };
        let (from, to) = io::pipe()?;
        cmd.env_remove("ANTHROPIC_API_KEY").env_remove("CLAUDE_CODE_OAUTH_TOKEN"); // it needs neither
        cmd.stdin(Stdio::null()).stdout(to.try_clone()?).stderr(to);
        own_group(&mut cmd); // Ctrl-C is for us, and we end it with everything that it started
        let child = cmd.spawn().about(cmd.get_program().display().to_string())?;
        drop(cmd); // it holds the other end of the pipe
        let (tell, lines) = mpsc::channel();
        thread::spawn(move || {
            for line in BufReader::new(from).split(b'\n').map_while(Result::ok) {
                let line = clean_name(without_colours(&String::from_utf8_lossy(&line)).trim_end());
                if name.is_none() {
                    let _ = writeln!(io::stderr(), "  | {line}");
                }
                let _ = tell.send(line);
            }
        });
        Ok(Running { child, lines, name, said: Vec::new() })
    }
}

impl Running {
    /// Waits for the address. None if the user reads it
    fn address(&mut self) -> Res<Option<String>> {
        let Some(name) = self.name else {
            sys::sleep(secs(3))?;
            return Ok(None);
        };
        info!("waiting for {name} to give an address");
        let start = Instant::now();
        let mut shown = false;
        loop {
            if interrupted() {
                return Err(Failure::Interrupted);
            }
            match self.lines.recv_timeout(millis(200)) {
                Ok(line) => {
                    if let Some(address) = address_in(&line, name) {
                        return Ok(Some(address));
                    }
                    // Tailscale may first want something allowed on its website, and says where
                    self.said.push(line);
                    if shown || name == "tailscale" {
                        self.show();
                    }
                }
                Err(mpsc::RecvTimeoutError::Timeout) => {}
                Err(mpsc::RecvTimeoutError::Disconnected) => {
                    self.show();
                    fail!("{name} ended without giving an address (see above)");
                }
            }
            if !shown && start.elapsed() > secs(20) {
                shown = true;
                self.show();
            }
        }
    }
    /// Takes in what it says, to have the end of it when something goes wrong
    fn listen(&mut self) {
        self.said.extend(self.lines.try_iter());
        self.said.drain(..self.said.len().saturating_sub(15));
    }
    /// Shows the last things that it said, once. (All of it has been shown already if the user reads the address from there)
    fn show(&mut self) {
        for line in self.said.drain(..).filter(|l| self.name.is_some() && !l.trim().is_empty()) {
            let _ = writeln!(io::stderr(), "  | {line}");
        }
    }
}
impl Drop for Running {
    fn drop(&mut self) {
        let pid = self.child.id();
        #[cfg(unix)]
        let end = |signal: libc::c_int| {
            // SAFETY: only sends a signal, to the group that this program started for its child
            unsafe { libc::kill(-libc::pid_t::try_from(pid).expect("a process id"), signal) };
        };
        #[cfg(unix)]
        end(libc::SIGTERM);
        #[cfg(windows)]
        let _ = sys::quietly(Command::new("taskkill").args(["/T", "/F", "/PID", &pid.to_string()]), Some(secs(10)));
        for _ in 0..30 {
            if matches!(self.child.try_wait(), Ok(Some(_))) {
                break;
            }
            thread::sleep(millis(100));
        }
        #[cfg(unix)]
        end(libc::SIGKILL);
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

/// Takes out what sets colours and moves the cursor (ESC [ ... letter), which would leave its remains in the text
fn without_colours(line: &str) -> String {
    let mut parts = line.split("\x1b[");
    let mut text = parts.next().unwrap_or_default().to_owned();
    for part in parts {
        let mut rest = part.trim_start_matches(|c: char| c.is_ascii_digit() || ";?".contains(c)).chars();
        rest.next();
        text.push_str(rest.as_str());
    }
    text
}

/// The public address in a line of what a tunnel says, if there is one. (They also mention other addresses, such as their manual)
fn address_in(line: &str, name: &str) -> Option<String> {
    let start = if name == "ngrok" { line.find("url=https://")? + 4 } else { line.find("https://")? };
    let host: String = line[start + 8..].chars().take_while(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | ':')).collect();
    let host = host.trim_end_matches(['.', ':']);
    let own = match name {
        "tailscale" => host.split(':').next()?.ends_with(".ts.net"),
        "cloudflare" => host.ends_with(".trycloudflare.com") && host != "api.trycloudflare.com",
        _ => true,
    };
    (own && host.contains('.')).then(|| format!("https://{host}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn codes() {
        let code = new_code();
        assert_eq!(code.split('-').map(str::len).collect::<Vec<_>>(), [5, 5, 5, 5], "{code}");
        assert_ne!(code, new_code());
        assert!(
            same_code(&code, &code) && same_code(&code.to_uppercase().replace('-', " "), &code) && same_code(&format!(" {code}\n"), &code)
        );
        for bad in ["", "-", &code[1..], &format!("{code}a"), "aaaaa-aaaaa-aaaaa-aaaaa"] {
            assert!(!same_code(bad, &code), "{bad}");
        }
        assert!(!same_code("", ""));
    }

    #[test]
    fn heads() {
        let read = |text: &str| Head::read(&mut text.as_bytes()).ok();
        let head = read("GET / HTTP/1.1\r\nHost: a\r\nCookie: x=1; sandux=abc\r\ncookie: y=2\r\n\r\nrest").unwrap();
        assert_eq!((head.first.as_str(), head.get("host"), head.get("none")), ("GET / HTTP/1.1", Some("a"), None));
        assert_eq!(head.cookies().collect::<Vec<_>>(), [("x", "1"), ("sandux", "abc"), ("y", "2")]);
        for bad in [
            "",
            "GET / HTTP/1.1",
            "GET / HTTP/1.1\n\n",
            "GET /\r\nno colon\r\n\r\n",
            "GET /\r\n a: b\r\n\r\n",
            "GET /\r\na : b\r\n\r\n",
            "GET /\r\na: \u{1b}\r\n\r\n",
        ] {
            assert!(read(bad).is_none(), "{bad:?}");
        }
        assert!(read(&format!("GET / HTTP/1.1\r\na: {}\r\n\r\n", "x".repeat(MOST as usize))).is_none());
    }

    #[test]
    fn places() {
        for (a, b) in
            [("https://a.example", "a.example"), ("https://A.example", "a.example:443"), ("http://a:7000", "a:7000"), ("http://a:80/", "a")]
        {
            assert!(same_place(a, b), "{a} {b}");
        }
        for (a, b) in
            [("https://a.example", "b.example"), ("null", "a"), ("", ""), ("https://a.example.evil", "a.example"), ("http://a:7000", "a")]
        {
            assert!(!same_place(a, b), "{a} {b}");
        }
    }

    #[test]
    fn colours() {
        assert_eq!(without_colours("\x1b[32mINF\x1b[0m at \x1b[1;4mhttps://a.example\x1b[0m"), "INF at https://a.example");
        assert_eq!(without_colours("plain [1m"), "plain [1m");
        assert_eq!(without_colours("\x1b[?25l\x1b["), "");
        assert_eq!(without_colours("\x1b[7あx"), "x");
    }

    #[test]
    fn addresses() {
        let of = |line: &str, name| address_in(line, name).unwrap_or_default();
        assert_eq!(of("https://amelie.pango-lin.ts.net", "tailscale"), "https://amelie.pango-lin.ts.net");
        assert_eq!(of("https://amelie.pango-lin.ts.net:8443/", "tailscale"), "https://amelie.pango-lin.ts.net:8443");
        assert_eq!(of("https://login.tailscale.com/f/serve?node=x", "tailscale"), "");
        assert_eq!(
            of("2026-12-29T00:00:00Z INF |  https://two-words.trycloudflare.com      |", "cloudflare"),
            "https://two-words.trycloudflare.com"
        );
        assert_eq!(of("INF Requesting new quick Tunnel on trycloudflare.com... https://developers.cloudflare.com/x", "cloudflare"), "");
        assert_eq!(of("https://api.trycloudflare.com/tunnel", "cloudflare"), "");
        assert_eq!(of("https://x.trycloudflare.com.evil.example/", "cloudflare"), "");
        assert_eq!(
            of("lvl=info msg=\"started tunnel\" addr=http://localhost:1 url=https://ab12.ngrok-free.app", "ngrok"),
            "https://ab12.ngrok-free.app"
        );
        assert_eq!(of("see https://ngrok.com/docs", "ngrok"), "");
    }
}
