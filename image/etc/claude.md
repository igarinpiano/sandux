# About this machine

You are in a sandux box: a disposable Linux machine, cut off from the user's own computer. You work as the user `agent`,
without `sudo`, so there is no `apt install`.

- **Internet**: `/etc/sandux/run/mode` says how far it goes. In `dev` mode only the hosts in `/etc/sandux/run/allowlist` can
  be reached, over HTTPS and through a proxy. Any other host is refused with a 403 ("CONNECT tunnel failed"). That is
  on purpose, so do not look for a way around it. If the work needs such a host, tell the user which one and what for:
  they can allow it with `sandux allow HOST` on their own computer, and it works at once. In `research` mode, any
  public website can be reached.
- **Languages**: Node.js, Python (use a venv) and a C/C++ compiler are here. Get others with `mise use -g`.
- **Git**: there is no `ssh`. `git@github.com:` addresses go over HTTPS by themselves.
- **Files**: the work goes on in `/work`. The user can copy files in and out with `sandux cp`. What they download in the
  browser themselves is in `~/Downloads`.
