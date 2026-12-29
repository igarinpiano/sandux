//! sandux: runs isolated Linux boxes to hand to AI agents. Usage: `sandux help`.

mod access;
mod boxes;
mod copy;
mod engine;
mod install;
mod net;
mod review;
mod run;
mod share;
mod sys;

use boxes::{Sandux, Start};
use engine::Engine;
use std::io::Write;
use std::process::exit;
use sys::{Failure, Res};

const USAGE: &str = include_str!("usage.txt");

fn main() {
    sys::watch_signals();
    let mut args = Vec::new();
    for a in std::env::args_os().skip(1) {
        match a.into_string() {
            Ok(a) => args.push(a),
            Err(a) => {
                info!("not UTF-8: {}", sys::clean(&a.to_string_lossy()));
                exit(1);
            }
        }
    }
    // (The main thread of Windows has little room, too little for a deep folder. It is only taken when needed)
    let work = std::thread::Builder::new().stack_size(64 << 20).spawn(|| command(args)).expect("can start a thread");
    // Everything that needs cleaning up has been, when this returns
    exit(match work.join().expect("no panic") {
        Ok(()) => 0,
        Err(Failure::Message(text)) => {
            info!("{text}");
            1
        }
        Err(Failure::Exit(code)) => code,
        Err(Failure::Interrupted) => 130,
    });
}

fn command(mut args: Vec<String>) -> Res<()> {
    // Options alone are for start
    let word = match args.first().map(String::as_str) {
        None => "start".to_owned(),
        Some("-h" | "--help") => "help".to_owned(),
        Some("--version") => "version".to_owned(),
        Some(a) if a.starts_with('-') => "start".to_owned(),
        Some(_) => args.remove(0),
    };
    match word.as_str() {
        // These work without anything to run boxes
        "help" => {
            let _ = std::io::stdout().write_all(USAGE.as_bytes());
            return Ok(());
        }
        "version" => return install::version(),
        "update" => return install::update(&args),
        "uninstall" => return install::uninstall(&args),
        "pull" | "build" | "start" | "view" | "shell" | "logs" | "allow" | "blocked" | "cp" | "stop" | "reset" | "list" | "ls"
        | "test-net" | "share" | "run" | "runs" | "diff" | "apply" | "__follow" => {}
        _ => {
            let _ = std::io::stderr().write_all(USAGE.as_bytes());
            return Err(Failure::Exit(2));
        }
    }
    let sandux = Sandux::new(Engine::need()?)?;
    match word.as_str() {
        "pull" => sandux.pull(&args),
        "build" => sandux.build(&args),
        "view" => sandux.view(&args),
        "shell" => sandux.shell(&args),
        "logs" => sandux.logs(&args),
        "allow" => sandux.allow(args),
        "blocked" => sandux.blocked(&args),
        "cp" => sandux.cp(args),
        "stop" => sandux.stop(&args),
        "reset" => sandux.reset(&args),
        "list" | "ls" => sandux.list(),
        "test-net" => sandux.test_net(args),
        "share" => sandux.share(args),
        "run" => sandux.run(args),
        "runs" => sandux.runs(&args),
        "diff" => sandux.diff(&args),
        "apply" => sandux.apply(&args),
        "__follow" => sandux.follow(&args),
        _ => sandux.start(&Start::parse(args)?).map(drop),
    }
}
