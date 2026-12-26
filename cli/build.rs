//! Puts the files that a box is made from (Containerfile, image/ and so on) into the program, so that it is the only file
//! to install.

use std::fmt::Write;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::{env, fs};

fn main() {
    let root = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap()).join("..").canonicalize().unwrap();
    let mut list = String::from("pub static FILES: &[(&str, bool, &[u8])] = &[\n");
    for name in ["Containerfile", "Containerfile.claude", ".dockerignore", "image", "seccomp"] {
        add(&root, Path::new(name), &mut list);
    }
    list.push_str("];\n");
    fs::write(PathBuf::from(env::var("OUT_DIR").unwrap()).join("files.rs"), list).unwrap();
    // The version: what package.sh says, or else the commit it is built from. (install.sh writes it into a file as well, which
    // comes first)
    println!("cargo:rerun-if-env-changed=SANDUX_VERSION");
    if let Ok(version) = env::var("SANDUX_VERSION") {
        println!("cargo:rustc-env=SANDUX_VERSION={version}");
        return;
    }
    println!("cargo:rerun-if-changed={}", root.join(".git/logs/HEAD").display());
    let commit = Command::new("git").arg("-C").arg(&root).args(["rev-parse", "--short=7", "HEAD"]).output();
    let commit = commit.ok().filter(|o| o.status.success()).map(|o| String::from_utf8_lossy(&o.stdout).trim().to_owned());
    println!("cargo:rustc-env=SANDUX_VERSION={}", commit.map_or("unknown".into(), |c| c + "-clone"));
}

fn add(root: &Path, name: &Path, list: &mut String) {
    let path = root.join(name);
    println!("cargo:rerun-if-changed={}", path.display());
    if path.is_dir() {
        let mut names: Vec<_> = fs::read_dir(&path).unwrap().map(|e| e.unwrap().file_name()).collect();
        names.sort();
        for n in names {
            add(root, &name.join(n), list);
        }
    } else {
        writeln!(list, "    ({:?}, {}, include_bytes!({:?})),", name.to_str().unwrap().replace('\\', "/"), is_program(&path), path)
            .unwrap();
    }
}

#[cfg(unix)]
fn is_program(path: &Path) -> bool {
    use std::os::unix::fs::PermissionsExt;
    fs::metadata(path).unwrap().permissions().mode() & 0o111 != 0
}
#[cfg(not(unix))]
fn is_program(_: &Path) -> bool {
    false
}
