# Sandux

[日本語](README.md) | English

**An isolated Linux desktop to hand to your AI coding agent.**

Inside the box, Claude Code runs commands and drives a real browser. You open the box's screen in your own browser to watch, stop it, or step in. The box cannot see the files on your computer, and traffic to devices on your home network is blocked.

It runs on **Windows, macOS and Linux**.

![The box's screen, with a terminal on the left and Chromium on the right](docs/images/screen.png)

> **Good to know first:** the commands speak English, but the detailed docs are in Japanese. This page covers what you need to get started. Issues in English are welcome.

## What it does

- **Let the agent work without approving every step.** It works in a box you can throw away.
- **Take back only the diff.** The box gets a copy of your repository, and you get the changes as a patch. Before you apply it, Sandux points out changes that deserve a closer look.
- **Watch it work.** The box's terminal and Chromium show up in a browser tab.
- **Let it use the desktop.** Claude Code can see the screen and use the mouse and keyboard, with a Stop button for you.
- **Limit where it can connect.** By default the box only reaches a short list of hosts, such as GitHub, npm, PyPI and official documentation sites.

The name is Sandbox + Linux.

## Requirements

| Environment | What you need |
| --- | --- |
| Windows | [WSL](https://learn.microsoft.com/windows/wsl/install) 2.9.3 or later; neither Ubuntu nor Docker is needed |
| Mac (Apple silicon, macOS 26 or later) | [Apple container](https://github.com/apple/container); Docker works too |
| Other Macs (Intel, or macOS 15 and earlier) | Docker Desktop, OrbStack or Colima |
| Linux | x86_64 or arm64, with Docker or Podman (rootless Podman works) |
| Disk space | About 800 MB to download and about 2.7 GB for the image, plus a few GB to work with |
| To use Claude Code | A Claude account or an Anthropic API key |

## Getting started

**1. Install something to run the box.**

- **Windows:** run `wsl --update` in PowerShell. If WSL is not installed, run `wsl --install --no-distribution` instead and restart Windows. (If you prefer to work in Ubuntu on WSL, install Docker in it and follow the steps for Linux there.)
- **Mac (Apple silicon, macOS 26 or later):** download the file ending in `installer-signed.pkg` from the [Apple container releases](https://github.com/apple/container/releases/latest), install it, and run `container system start`. When it asks whether to install the recommended kernel (about 700 MB), press `Enter`; boxes cannot run without it.
- **Other Macs:** install Docker Desktop, OrbStack or Colima, start it, and give it at least 4 GB of memory.
- **Linux:** install Docker or Podman. For Docker, [make it work without `sudo`](https://docs.docker.com/engine/install/linux-postinstall/).
- **GitHub Codespaces:** the default environment already has Docker, so go on to step 2. To open the box's screen, `Ctrl`-click (`Cmd`-click on a Mac) the `screen:` address in the terminal, and keep the forwarded port **Private**.

**2. Install Sandux.** It needs no admin rights.

On a Mac, Linux or Codespaces:

```sh
curl -fsSL https://raw.githubusercontent.com/igarinpiano/sandux/main/install.sh | bash
```

If you use [Homebrew](https://brew.sh), `brew install igarinpiano/tap/sandux` works too.

On Windows, in PowerShell (do not run it as administrator):

```powershell
irm https://raw.githubusercontent.com/igarinpiano/sandux/main/install.ps1 | iex
```

To read it before running it, open [`install.sh`](install.sh) or [`install.ps1`](install.ps1). It installs a single executable from the [releases](https://github.com/igarinpiano/sandux/releases). To build it yourself on a Mac or Linux, clone the repository and run `./install.sh` (this needs Rust).

On a Mac or Linux it does not touch your shell settings: if `~/.local/bin` is not on your `PATH`, it prints a line to run. Run that, then open a new terminal. On Windows it adds its folder to your own `PATH`, and uninstalling takes that out again.

**3. Open a box.** From here on, it is the same everywhere.

```sh
sandux pull      # fetch the box image (first time only)
sandux           # start a box and open its screen in your browser
```

Enter the password shown in your terminal, and the box's screen appears. Type `claude` in the terminal on the left to start Claude Code.

> **Signing in:** if you set `CLAUDE_CODE_OAUTH_TOKEN` (create one with `claude setup-token`) or `ANTHROPIC_API_KEY` before starting `sandux`, you can skip signing in. The AI inside the box can read this value, so use a dedicated, short-lived one and revoke it when you are done.

## Hand over a task, get back a diff

```sh
cd ~/src/myproject                                      # inside a git repository
sandux run "Fix the typos in the README and add tests"
sandux diff                                             # what changed, and what to look out for
sandux apply                                            # check, then apply (it does not commit)
```

Set the token or API key described above first.

The box only gets **a copy of what you have committed**. Untracked files such as `.env`, and your Git history, are not included. The run stops when it reaches its time limit (60 minutes by default) or cost limit ($5 by default), and the box is deleted when it ends.

`sandux diff` points out changes that could run something once you apply them: CI configuration, `package.json` or `Makefile`, symbolic links, settings read by AI agents, and more.

## Everyday commands

| Command | What it does |
| --- | --- |
| `sandux` | Open a disposable box |
| `sandux start --name lab` | Open a named box that you can come back to |
| `sandux --mode research` | Open a box that can visit any public website |
| `sandux view` / `sandux shell` | Reopen the screen / use only the terminal |
| `sandux share --with tailscale` | Open the screen from your phone or another computer (`--with cloudflare` and others work too; see `sandux help`) |
| `sandux stop` / `sandux list` | Stop a box / list boxes |
| `sandux update` | Update Sandux and the box image |
| `sandux uninstall --dry-run` | Show what uninstalling would delete, without deleting anything |
| `sandux uninstall` | Delete all boxes, images, records and Sandux itself |

To copy inside the box's screen, select text and press `Ctrl+Shift+C`; paste with `Ctrl+Shift+V` (on a Mac, `Cmd+C` / `Cmd+V`). In the terminal the highlight disappears when you release the mouse, but the text is still selected.

`sandux help` lists every option, and there is more in the [usage guide](docs/usage.md) (in Japanese).

## What it protects, and what it does not

| Protected | Not protected |
| --- | --- |
| Files, SSH keys and Git credentials on your computer | **Code and keys you put in the box** |
| Services on your computer, and devices on your home or office network | Data sent out to the hosts you allow |
| Cloud metadata services | Changes hidden in ordinary-looking code that you apply |

If a malicious page or document misleads the AI, whatever is in the box could be sent out. **Do not put anything in the box that you cannot afford to have stolen.** The code Claude Code reads is also sent to Anthropic so that it can do its work.

How the isolation works, and where it stops, is described in [the security notes](docs/security.md) (in Japanese). Run `sandux test-net` to check on your own machine that the blocking works.

## Status

This is early-stage software developed by one person. Commands and stored data may change.

Please report bugs and ideas in [Issues](https://github.com/igarinpiano/sandux/issues). **Do not report vulnerabilities in public issues**; use the private form described in [SECURITY.md](SECURITY.md). To work on Sandux itself, see the [development notes](docs/development.md) (in Japanese).

## License

[Apache License 2.0](LICENSE). Copyright 2026 Igarin

See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for other software included. Claude Code is not part of what Sandux distributes: `sandux pull` installs it from npm on your machine, and Anthropic's terms apply to its use.

Sandux is a personal project and is not affiliated with Anthropic, Apple or Docker.
