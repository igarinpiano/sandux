//! This machine's own addresses, which boxes must not reach.

use crate::sys::{self, answer, secs};
use std::collections::BTreeSet;
use std::net::IpAddr;
use std::path::PathBuf;
use std::process::Command;

/// This machine's own addresses and the ranges of their networks (as "address/length "), to be blocked from the box
/// (loopback and link-local are always blocked). Whole ranges, because devices on a home network have global addresses
/// in IPv6. In WSL, the addresses of Windows are added, which Linux does not see
pub fn to_block() -> String {
    let mut all: BTreeSet<String> = own().into_iter().map(|(a, length)| range(a, length)).collect();
    if in_wsl()
        && let Some(ipconfig) = windows_program("ipconfig.exe")
    {
        let text = answer(&mut Command::new(ipconfig), Some(secs(10))).ok().flatten().unwrap_or_default();
        all.extend(addresses_in(&text).into_iter().map(|a| range(a, 32)));
    }
    all.into_iter().map(|a| a + " ").collect()
}

/// This machine's own addresses (without those of Windows, in WSL)
pub fn own_addresses() -> BTreeSet<String> {
    own().into_iter().map(|(a, _)| a.to_string()).collect()
}

fn own() -> Vec<(IpAddr, u8)> {
    let found = if_addrs::get_if_addrs().unwrap_or_default();
    found
        .into_iter()
        .map(|i| match i.addr {
            if_addrs::IfAddr::V4(a) => (IpAddr::V4(a.ip), a.prefixlen),
            if_addrs::IfAddr::V6(a) => (IpAddr::V6(a.ip), a.prefixlen),
        })
        .filter(|(a, _)| matters(a))
        .collect()
}

fn matters(address: &IpAddr) -> bool {
    match address {
        IpAddr::V4(a) => !a.is_loopback() && !a.is_unspecified(),
        IpAddr::V6(a) => !a.is_loopback() && !a.is_unspecified() && !a.is_unicast_link_local(),
    }
}

/// For IPv6 it is always the /48: home and office lines get a /48 to /64, and when that is split into several /64s (guest
/// Wi-Fi, a second router and so on), this machine's own /64 is not enough. IPv4 ranges wider than /16 would block the
/// internet itself, so there only the address is blocked
fn range(address: IpAddr, length: u8) -> String {
    match address {
        IpAddr::V6(_) => format!("{address}/48"),
        IpAddr::V4(_) => format!("{address}/{}", if (16..=32).contains(&length) { length } else { 32 }),
    }
}

/// Whatever looks like an address in what ipconfig.exe writes (the text around them depends on the language of Windows).
/// Leaves out what are really masks
fn addresses_in(text: &str) -> Vec<IpAddr> {
    text.split(|c: char| !c.is_ascii_hexdigit() && c != ':' && c != '.')
        .filter_map(|word| word.parse::<IpAddr>().ok())
        .filter(|a| matters(a) && !matches!(a, IpAddr::V4(v4) if matches!(v4.octets()[0], 0 | 255)))
        .collect()
}

/// Linux on Windows
pub fn in_wsl() -> bool {
    std::env::var_os("WSL_DISTRO_NAME").is_some_and(|n| !n.is_empty())
        || sys::read("/proc/sys/kernel/osrelease").to_lowercase().contains("microsoft")
}

/// A program of Windows, seen from WSL (its folder is not always on the PATH there)
pub fn windows_program(name: &str) -> Option<PathBuf> {
    sys::find_program(name).or_else(|| Some(PathBuf::from("/mnt/c/Windows/System32").join(name)).filter(|p| p.exists()))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ip(a: &str) -> IpAddr {
        a.parse().unwrap()
    }

    #[test]
    fn ranges() {
        assert_eq!(range(ip("192.168.1.5"), 24), "192.168.1.5/24");
        assert_eq!(range(ip("100.1.2.3"), 8), "100.1.2.3/32");
        assert_eq!(range(ip("2001:db8:1:2::3"), 64), "2001:db8:1:2::3/48");
    }

    #[test]
    fn windows_addresses() {
        let text = "Windows IP \u{fffd}\u{fffd}\r\n\r\n   IPv6 Address. . . . : 2001:db8:1:2:3:4:5:6\r\n   Link-local : fe80::1%4\r\n\
                    \x20  IPv4 \u{fffd}A : 203.0.113.77\r\n   Subnet Mask . . : 255.255.255.0\r\n   Gateway . . . : 203.0.113.1\r\n";
        assert_eq!(addresses_in(text), [ip("2001:db8:1:2:3:4:5:6"), ip("203.0.113.77"), ip("203.0.113.1")]);
    }

    #[test]
    fn loopback_and_link_local_do_not_matter() {
        for a in ["127.0.0.1", "::1", "fe80::1", "0.0.0.0"] {
            assert!(!matters(&ip(a)), "{a}");
        }
        assert!(own_addresses().iter().all(|a| a != "127.0.0.1"));
    }
}
