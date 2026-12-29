#!/usr/bin/env python3
"""Tests of the system call filter (image/sandux/make-seccomp): works out what it answers, without loading it."""
import pathlib
import struct
import subprocess
import sys

here = pathlib.Path(__file__).resolve().parent
code = subprocess.run([sys.executable, "-I", here.parent / "image/sandux/make-seccomp"], check=True, capture_output=True).stdout
prog = list(struct.iter_unpack("<HBBI", code))
fails = 0


def answer(arch, nr, a0=0, a2=0):
    data = struct.pack("<IIQQQQ", nr, arch, 0, a0, 0, a2) + bytes(24)
    i = a = 0
    while True:
        op, yes, no, k = prog[i]
        i += 1
        if op == 0x20:
            a = struct.unpack_from("<I", data, k)[0]
        elif op == 0x15:
            i += yes if a == k else no
        elif op == 0x35:
            i += yes if a >= k else no
        elif op == 0x06:
            return "allowed" if k == 0x7FFF0000 else k & 0xFFFF if k >> 16 == 5 else hex(k)
        else:
            sys.exit(f"unknown instruction {op:#x}")


def check(what, got, want):
    global fails
    fails += got != want
    print(f"OK    {what}" if got == want else f"NG    {what}: {got}, not {want}")


X86_64, ARM64, EPERM, ENOSYS, EAFNOSUPPORT = 0xC000003E, 0xC00000B7, 1, 38, 97
for name, arch, socket, read, refused, mounts, namespaces in (
        ("x86_64", X86_64, 41, 0, (321, 298, 323, 248, 249, 250, 103), (165, 166, 155, 308), (56, 272, 161)),
        ("arm64", ARM64, 198, 63, (280, 241, 282, 217, 218, 219, 116), (40, 39, 41, 268), (220, 97, 51))):
    check(f"{name}: ordinary sockets and calls", {answer(arch, socket, f) for f in (1, 2, 10, 16)} | {answer(arch, read)}, {"allowed"})
    check(f"{name}: no vsock", answer(arch, socket, 40), EAFNOSUPPORT)
    check(f"{name}: no vsock with extra bits, which the kernel ignores", answer(arch, socket, 40 | 1 << 32), EAFNOSUPPORT)
    check(f"{name}: no other kinds of socket", {answer(arch, socket, f) for f in range(64) if f not in (1, 2, 10, 16)}, {EAFNOSUPPORT})
    check(f"{name}: no nf_tables", answer(arch, socket, 16, 12), EPERM)
    check(f"{name}: no io_uring", {answer(arch, n) for n in (425, 426, 427)}, {ENOSYS})
    check(f"{name}: no mounting and no entering of namespaces", {answer(arch, n) for n in (*mounts, *range(428, 434), 442, 467)}, {EPERM})
    check(f"{name}: what the browser's sandbox needs (clone, unshare, chroot)", {answer(arch, n) for n in namespaces}, {"allowed"})
    check(f"{name}: no bpf, perf, userfaultfd, keys and dmesg", {answer(arch, n) for n in refused}, {EPERM})
check("x86_64: nothing through the second set of numbers (x32)", {answer(X86_64, 0x40000000 + n, 40) for n in (0, 41, 425)}, {ENOSYS})
check("nothing for other processors", {answer(a, n, 40) for a in (0x40000003, 0x40000028) for n in (1, 102, 281, 359)}, {ENOSYS})
print(f"== NG: {fails}")
sys.exit(1 if fails else 0)
