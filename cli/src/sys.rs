//! What everything else builds on: messages, Ctrl-C, other programs, and small things around files.

use std::fs;
use std::io::{self, BufRead, BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, ExitStatus, Stdio};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering::SeqCst};
use std::thread;
use std::time::{Duration, Instant};

/// Why a command ends early. `main` turns it into a message and an exit code.
#[derive(Debug)]
pub enum Failure {
    Message(String),
    /// Everything there is to say has been said
    Exit(i32),
    /// Ctrl-C, kill, or the terminal was closed
    Interrupted,
}
pub type Res<T> = Result<T, Failure>;

#[macro_export]
macro_rules! fail {
    ($($arg:tt)*) => { return Err($crate::sys::Failure::Message(format!($($arg)*))) };
}

// If whatever reads our output ends first (| head, or a closed terminal), carry on and clean up. The usual println!
// would panic, and leave a box running with an API key in it
#[macro_export]
macro_rules! out {
    ($($arg:tt)*) => {{ use std::io::Write as _; let _ = writeln!(std::io::stdout(), $($arg)*); }};
}
#[macro_export]
macro_rules! info {
    ($($arg:tt)*) => {{ use std::io::Write as _; let _ = writeln!(std::io::stderr(), "sandux: {}", format!($($arg)*)); }};
}

impl From<io::Error> for Failure {
    fn from(e: io::Error) -> Self {
        Failure::Message(e.to_string())
    }
}

/// Adds what was being done to an error about a file
pub trait About<T> {
    fn about(self, what: impl std::fmt::Display) -> Res<T>;
}
impl<T, E: std::fmt::Display> About<T> for Result<T, E> {
    fn about(self, what: impl std::fmt::Display) -> Res<T> {
        self.map_err(|e| Failure::Message(format!("{what}: {e}")))
    }
}

// ---------------------------------------------------------------- Ctrl-C
static SIGNALS: AtomicUsize = AtomicUsize::new(0);
static NOTED: AtomicUsize = AtomicUsize::new(0);
static DEAF: AtomicBool = AtomicBool::new(false);

/// From here on these are only counted. The work itself looks at interrupted() wherever it waits, and cleans up on its way out
#[cfg(unix)]
pub fn watch_signals() {
    extern "C" fn count(_: libc::c_int) {
        SIGNALS.fetch_add(1, SeqCst);
    }
    for signal in [libc::SIGINT, libc::SIGTERM, libc::SIGHUP] {
        // SAFETY: the handler only adds to an atomic number, which is allowed at any moment, and `before` is plain data that
        // sigaction fills in
        unsafe {
            let mut before: libc::sigaction = std::mem::zeroed();
            // Leave alone what whoever started this has turned off, as nohup does
            if libc::sigaction(signal, std::ptr::null(), &raw mut before) == 0 && before.sa_sigaction != libc::SIG_IGN {
                libc::signal(signal, count as extern "C" fn(libc::c_int) as libc::sighandler_t);
            }
        }
    }
}
#[cfg(windows)]
pub fn watch_signals() {
    let _ = ctrlc::set_handler(|| {
        SIGNALS.fetch_add(1, SeqCst);
    });
}

/// Is there a Ctrl-C (or kill, or a closed terminal) that nobody has dealt with yet?
pub fn interrupted() -> bool {
    !DEAF.load(SeqCst) && SIGNALS.load(SeqCst) > NOTED.load(SeqCst)
}

/// Deals with it here. Only another one counts from now on
pub fn note_interrupt() {
    NOTED.store(SIGNALS.load(SeqCst), SeqCst);
}

/// Lets nothing interrupt what follows, such as the removal of a box, until this is dropped
pub struct Undisturbed(bool);
impl Undisturbed {
    pub fn new() -> Self {
        Undisturbed(DEAF.swap(true, SeqCst))
    }
}
impl Drop for Undisturbed {
    fn drop(&mut self) {
        DEAF.store(self.0, SeqCst);
    }
}

pub fn sleep(time: Duration) -> Res<()> {
    let end = Instant::now() + time;
    loop {
        if interrupted() {
            return Err(Failure::Interrupted);
        }
        let left = end.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Ok(());
        }
        thread::sleep(left.min(Duration::from_millis(50)));
    }
}
pub const fn millis(n: u64) -> Duration {
    Duration::from_millis(n)
}
pub const fn secs(n: u64) -> Duration {
    Duration::from_secs(n)
}

// ---------------------------------------------------------------- other programs
/// Starts a program. During Undisturbed it is kept from the Ctrl-C in the terminal as well
fn spawn(cmd: &mut Command) -> io::Result<Child> {
    if DEAF.load(SeqCst) {
        own_group(cmd);
    }
    cmd.spawn()
}

/// Keeps a program from the Ctrl-C in this terminal
#[cfg(unix)]
pub fn own_group(cmd: &mut Command) {
    std::os::unix::process::CommandExt::process_group(cmd, 0);
}
#[cfg(windows)]
pub fn own_group(cmd: &mut Command) {
    std::os::windows::process::CommandExt::creation_flags(cmd, windows::CREATE_NEW_PROCESS_GROUP);
}

/// Starts a program that goes on by itself, also when this terminal is closed
pub fn spawn_apart(cmd: &mut Command) -> io::Result<()> {
    own_group(cmd);
    #[cfg(windows)]
    {
        // With a console of its own that nobody sees. (With none at all, each program that it starts would open a window)
        let flags = windows::CREATE_NEW_PROCESS_GROUP | windows::CREATE_NO_WINDOW;
        std::os::windows::process::CommandExt::creation_flags(cmd, flags);
        windows::keep_output_to_ourselves();
    }
    cmd.spawn().map(drop)
}

/// What Windows offers but Rust's own library does not
#[cfg(windows)]
mod windows {
    use std::ffi::c_void;
    pub const CREATE_NEW_PROCESS_GROUP: u32 = 0x200;
    pub const CREATE_NO_WINDOW: u32 = 0x0800_0000;

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn GetStdHandle(which: u32) -> *mut c_void;
        fn SetHandleInformation(handle: *mut c_void, mask: u32, flags: u32) -> i32;
        fn GetCurrentProcess() -> *mut c_void;
        fn CloseHandle(handle: *mut c_void) -> i32;
    }
    #[link(name = "advapi32")]
    unsafe extern "system" {
        fn OpenProcessToken(process: *mut c_void, access: u32, token: *mut *mut c_void) -> i32;
        fn GetTokenInformation(token: *mut c_void, class: i32, to: *mut c_void, size: u32, needed: *mut u32) -> i32;
    }

    /// A program started from here gets our input and output as well, even when it is told to use others. If one that goes on in
    /// the background held them, whatever reads our output ($x = sandux start) would wait for it to end
    pub fn keep_output_to_ourselves() {
        for which in [-10_i32, -11, -12] {
            // SAFETY: both take any value; for one that is no handle they do nothing
            unsafe { SetHandleInformation(GetStdHandle(which.cast_unsigned()), 1, 0) };
        }
    }

    pub fn is_admin() -> bool {
        const TOKEN_QUERY: u32 = 8;
        const TOKEN_ELEVATION: i32 = 20;
        let (mut token, mut elevated, mut size) = (std::ptr::null_mut(), 0_u32, 0_u32);
        // SAFETY: the pointers are to variables of ours that are as large as the calls are told, and the token is closed once
        unsafe {
            if OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &raw mut token) == 0 {
                return false;
            }
            let ok = GetTokenInformation(token, TOKEN_ELEVATION, (&raw mut elevated).cast(), 4, &raw mut size);
            CloseHandle(token);
            ok != 0 && elevated != 0
        }
    }
}

/// Does this run as administrator? (Only of interest on Windows)
pub fn is_admin() -> bool {
    #[cfg(windows)]
    return windows::is_admin();
    #[cfg(not(windows))]
    false
}

/// Waits for a program. None: the time was up, and it was stopped. A process in the box can put off answering for as
/// long as it likes, so everything that depends on one has a limit
pub fn wait(child: &mut Child, limit: Option<Duration>) -> Res<Option<ExitStatus>> {
    let end = limit.map(|l| Instant::now() + l);
    let mut nap = millis(1);
    loop {
        if let Some(status) = child.try_wait()? {
            // A Ctrl-C reaches both of us. Do not take that for a failure of the program's own
            if !status.success() {
                thread::sleep(millis(10));
                if interrupted() {
                    return Err(Failure::Interrupted);
                }
            }
            return Ok(Some(status));
        }
        let late = end.is_some_and(|e| Instant::now() >= e);
        if late || interrupted() {
            let _ = child.kill();
            let _ = child.wait();
            return if late { Ok(None) } else { Err(Failure::Interrupted) };
        }
        thread::sleep(nap);
        nap = (nap * 2).min(millis(20));
    }
}

/// Runs it without showing anything. Did it succeed?
pub fn quietly(cmd: &mut Command, limit: Option<Duration>) -> Res<bool> {
    let Ok(mut child) = spawn(cmd.stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null())) else {
        return Ok(false);
    };
    Ok(wait(&mut child, limit)?.is_some_and(|s| s.success()))
}

/// Runs it with this program's own input and output. Did it succeed?
pub fn openly(cmd: &mut Command) -> Res<bool> {
    Ok(match spawn(cmd) {
        Ok(mut child) => wait(&mut child, None)?.is_some_and(|s| s.success()),
        Err(e) => {
            info!("{}: {e}", cmd.get_program().display());
            false
        }
    })
}

/// The most that is kept in memory of what a program writes
const MOST: usize = 64 << 20;

/// Runs it, and returns what it writes to standard output, if it succeeds
pub fn answer(cmd: &mut Command, limit: Option<Duration>) -> Res<Option<String>> {
    let mut text = Vec::new();
    let ok = collect(cmd.stdin(Stdio::null()).stderr(Stdio::null()), limit, MOST as u64, &mut text)?;
    Ok(ok.then(|| String::from_utf8_lossy(&text).into_owned()))
}

/// Runs it, and copies its standard output to `to`, but no more than `max` bytes. True only if it succeeded and all of
/// it arrived (what came before is kept)
pub fn collect(cmd: &mut Command, limit: Option<Duration>, max: u64, to: &mut (impl Write + Send)) -> Res<bool> {
    let Ok(mut child) = spawn(cmd.stdout(Stdio::piped())) else { return Ok(false) };
    let mut from = child.stdout.take().expect("piped");
    thread::scope(|scope| {
        let copier = scope.spawn(move || -> io::Result<bool> {
            let copied = io::copy(&mut (&mut from).take(max), to)?;
            // Is there more? (Dropping the pipe afterwards stops the writer)
            Ok(copied < max || from.read(&mut [0])? == 0)
        });
        let status = wait(&mut child, limit);
        let whole = copier.join().expect("no panic").unwrap_or(false);
        Ok(whole && status?.is_some_and(|s| s.success()))
    })
}

/// Runs it, and returns everything it writes, errors included, and whether it succeeded. (Of a lot, only the end)
pub fn everything(cmd: Command, limit: Option<Duration>) -> Res<(bool, String)> {
    let mut text = Vec::new();
    let ok = listen(cmd, limit, |piece| {
        text.extend_from_slice(piece);
        if text.len() > MOST {
            text.drain(..MOST / 2);
        }
    })?;
    Ok((ok, String::from_utf8_lossy(&text).into_owned()))
}

/// Runs it, and hands on what it writes, errors included, line by line. (A very long line comes in parts)
pub fn listen(mut cmd: Command, limit: Option<Duration>, mut hear: impl FnMut(&[u8]) + Send) -> Res<bool> {
    let (from, to) = io::pipe()?;
    let mut from = BufReader::new(from);
    let Ok(mut child) = spawn(cmd.stdin(Stdio::null()).stdout(to.try_clone()?).stderr(to)) else {
        hear(format!("{}: not found\n", cmd.get_program().display()).as_bytes());
        return Ok(false);
    };
    drop(cmd); // it holds the other end of the pipe
    thread::scope(|scope| {
        scope.spawn(move || {
            let mut line = Vec::new();
            while (&mut from).take(1 << 16).read_until(b'\n', &mut line).is_ok_and(|n| n > 0) {
                hear(&line);
                line.clear();
            }
        });
        Ok(wait(&mut child, limit)?.is_some_and(|s| s.success()))
    })
}

/// Runs it, while `give` writes to its standard input and `take` reads its standard output. Returns whether it succeeded,
/// what it wrote to standard error, and the result of `take`
pub fn exchange<T: Send>(
    cmd: &mut Command,
    limit: Option<Duration>,
    give: impl FnOnce(ChildStdin) + Send,
    take: impl FnOnce(ChildStdout) -> T + Send,
) -> Res<(bool, String, T)> {
    let program = cmd.get_program().display().to_string();
    let mut child = spawn(cmd.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped())).about(program)?;
    let (to, from, errors) = (child.stdin.take(), child.stdout.take(), child.stderr.take());
    thread::scope(|scope| {
        scope.spawn(|| give(to.expect("piped")));
        let taker = scope.spawn(|| take(from.expect("piped")));
        let listener = scope.spawn(|| {
            let mut text = Vec::new();
            let _ = errors.expect("piped").take(1 << 20).read_to_end(&mut text);
            text
        });
        let status = wait(&mut child, limit);
        let taken = taker.join().expect("no panic");
        let errors = String::from_utf8_lossy(&listener.join().expect("no panic")).into_owned();
        Ok((status?.is_some_and(|s| s.success()), errors, taken))
    })
}

/// The path of a program, if there is one of that name
pub fn find_program(name: &str) -> Option<PathBuf> {
    let paths = std::env::var_os("PATH")?;
    let suffix = std::env::consts::EXE_SUFFIX;
    let file = if name.ends_with(suffix) { name.to_owned() } else { format!("{name}{suffix}") };
    std::env::split_paths(&paths).map(|dir| dir.join(&file)).find(|p| is_executable(p))
}
fn is_executable(path: &Path) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::metadata(path).is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
    }
    #[cfg(not(unix))]
    path.is_file()
}

// ---------------------------------------------------------------- files
/// The contents of a small file without the line break at the end. Empty if it cannot be read
pub fn read(path: impl AsRef<Path>) -> String {
    let text = fs::read(path).map(|b| String::from_utf8_lossy(&b).into_owned()).unwrap_or_default();
    text.trim_end_matches(['\n', '\r']).to_owned()
}

/// Writes a file that only the user can read (passwords)
pub fn write_private(path: &Path, text: &str) -> Res<()> {
    let mut options = fs::OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    options.open(path).and_then(|mut f| f.write_all(text.as_bytes())).about(path.display())
}

/// Makes a folder that only the user can open
pub fn make_private_dir(path: &Path) -> Res<()> {
    fs::create_dir_all(path).about(path.display())?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(path, fs::Permissions::from_mode(0o700)).about(path.display())?;
    }
    Ok(())
}

/// Gives a finished file or folder its final name. On Windows a virus scanner that looks at new files gets in the way for a moment
pub fn rename(from: &Path, to: &Path) -> io::Result<()> {
    for _ in 0..20 {
        match fs::rename(from, to) {
            Err(e) if cfg!(windows) && e.kind() == io::ErrorKind::PermissionDenied => thread::sleep(millis(100)),
            other => return other,
        }
    }
    fs::rename(from, to)
}

/// The real path of something. (Windows puts \\?\ before it, which neither people nor all programs understand)
pub fn real_path(path: &Path) -> io::Result<PathBuf> {
    let real = path.canonicalize()?;
    if cfg!(windows)
        && let Some(plain) = real.to_str().and_then(|p| p.strip_prefix(r"\\?\"))
        && plain.as_bytes().get(1) == Some(&b':')
        && plain.len() < 250
    {
        return Ok(plain.into());
    }
    Ok(real)
}

/// A new folder with a random name, deleted when this is dropped
pub struct TempDir(PathBuf);
impl TempDir {
    pub fn new_in(parent: &Path, prefix: &str) -> Res<Self> {
        for _ in 0..20 {
            let path = parent.join(format!("{prefix}{}", random(10)));
            // (A folder that is there already is an error here, so nobody can have put one in its place)
            match fs::create_dir(&path) {
                Ok(()) => {
                    let new = TempDir(path);
                    make_private_dir(&new)?;
                    return Ok(new);
                }
                Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
                Err(e) => return Err(e).about(format!("could not make a folder in {}", parent.display())),
            }
        }
        fail!("could not make a folder in {}", parent.display())
    }
    pub fn new() -> Res<Self> {
        Self::new_in(&std::env::temp_dir(), "sandux.")
    }
}
impl std::ops::Deref for TempDir {
    type Target = Path;
    fn deref(&self) -> &Path {
        &self.0
    }
}
impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

/// Random letters and digits
pub fn random(length: usize) -> String {
    const LETTERS: &[u8; 62] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";
    let mut text = String::with_capacity(length);
    while text.len() < length {
        let mut bytes = [0u8; 64];
        getrandom::fill(&mut bytes).expect("the system gives random numbers");
        // Leave out the highest values, so that every letter is as likely
        text.extend(bytes.iter().filter(|&&b| b < 248).take(length - text.len()).map(|&b| LETTERS[b as usize % 62] as char));
    }
    text
}

/// Older than that many minutes?
pub fn older_than(path: &Path, minutes: u64) -> bool {
    fs::symlink_metadata(path).and_then(|m| m.modified()).is_ok_and(|t| t.elapsed().is_ok_and(|e| e > secs(minutes * 60)))
}

/// Asks a yes-or-no question. Anything but y or yes is a no
pub fn confirm(question: &str) -> Res<bool> {
    let _ = write!(io::stdout(), "{question} [y/N] ").and_then(|()| io::stdout().flush());
    // In a thread, so that Ctrl-C works meanwhile
    let reader = thread::spawn(|| {
        let mut line = String::new();
        let _ = io::stdin().read_line(&mut line);
        line
    });
    while !reader.is_finished() {
        sleep(millis(20))?;
    }
    Ok(is_yes(&reader.join().expect("no panic")))
}
/// (The PowerShell that is part of Windows can put a mark for UTF-8, which nobody sees, before what it passes on)
fn is_yes(line: &str) -> bool {
    matches!(line.trim_start_matches('\u{feff}').trim(), "y" | "Y" | "yes")
}

// ---------------------------------------------------------------- text from a box
/// Text from a box goes through this before it reaches the terminal. Removes control characters (escape sequences that
/// drive the terminal) and shows a ? for Unicode characters that do the same, reorder text or cannot be seen: the AI
/// chooses file names and logs freely
pub fn clean(text: &str) -> String {
    text.chars()
        .filter_map(|c| match c {
            '\t' | '\n' => Some(c),
            '\0'..='\x1f' | '\x7f' => None,
            '\u{80}'..='\u{9f}'
            | '\u{ad}'
            | '\u{61c}'
            | '\u{115f}'
            | '\u{1160}'
            | '\u{180e}'
            | '\u{200b}'..='\u{200f}'
            | '\u{2028}'..='\u{202e}'
            | '\u{2060}'..='\u{206f}'
            | '\u{3164}'
            | '\u{feff}'
            | '\u{ffa0}'
            | '\u{e0000}'..='\u{e0fff}' => Some('?'),
            _ => Some(c),
        })
        .collect()
}

/// The same for a name or a path, which must stay on one line
pub fn clean_name(name: &str) -> String {
    clean(&name.replace(['\n', '\t'], "?"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clean_leaves_nothing_that_drives_the_terminal() {
        assert_eq!(clean("日本語 é\tx\ny"), "日本語 é\tx\ny");
        assert_eq!(clean("a\x1b[2J\x07\u{9b}2Jb\r"), "a[2J?2Jb");
        assert_eq!(clean("x\u{202e}txt.\u{2066}\u{200b}\u{feff}\u{e0041}"), "x?txt.????");
        // Bytes that are not text (a bare C1 byte, or one hidden inside another) never come out as they were
        assert!(!clean(&String::from_utf8_lossy(b"\xc2\xc2\x9b\x9b1A")).contains('\u{9b}'));
        assert_eq!(clean_name("a\nb"), "a?b");
    }

    #[test]
    fn only_a_yes_is_a_yes() {
        for yes in ["y\n", "Y\r\n", "yes", "\u{feff}y\r\n"] {
            assert!(is_yes(yes), "{yes:?}");
        }
        for no in ["", "\n", "n\n", "yy\n", "\u{feff}\r\n", "y n"] {
            assert!(!is_yes(no), "{no:?}");
        }
    }

    #[test]
    fn random_is_long_enough_and_not_the_same() {
        assert_eq!(random(100).len(), 100);
        assert_ne!(random(12), random(12));
    }

    #[cfg(unix)]
    #[test]
    fn programs_are_limited_in_time_and_size() {
        let mut out = Vec::new();
        assert!(collect(Command::new("echo").arg("hi"), None, 100, &mut out).unwrap());
        assert_eq!(out, b"hi\n");
        out.clear();
        let start = Instant::now();
        assert!(!collect(Command::new("yes").stdin(Stdio::null()), Some(secs(20)), 1000, &mut out).unwrap());
        assert_eq!(out.len(), 1000);
        assert!(!quietly(Command::new("sleep").arg("20"), Some(millis(200))).unwrap());
        assert!(start.elapsed() < secs(10));
        assert_eq!(answer(&mut Command::new("no-such-program"), None).unwrap(), None);
        let sh = |script: &str| {
            let mut cmd = Command::new("sh");
            cmd.args(["-c", script]);
            cmd
        };
        assert_eq!(everything(sh("echo a; echo b >&2; exit 3"), None).unwrap(), (false, "a\nb\n".into()));
        let (ok, text) = everything(sh(r#"yes "$(printf %1000s)" | head -c 100000000; echo; echo end"#), None).unwrap();
        assert!(ok && text.len() <= MOST && text.ends_with(" \nend\n"));
        let mut lines = Vec::new();
        assert!(listen(sh("echo é; printf x"), None, |l| lines.push(l.to_vec())).unwrap());
        assert_eq!(lines, ["é\n".as_bytes(), b"x"]);
    }
}
