# syntax=docker/dockerfile:1
#
# sandux: an isolated Linux box to hand to an AI agent
#
# Contents: Debian 13 slim + Chromium + Playwright CLI
#           + a small desktop (TigerVNC + openbox + xterm), seen through noVNC
#
# Claude Code is not in here. It may not be freely redistributed, so it is left out of the published image (ghcr.io),
# and Containerfile.claude adds it from npm on the user's own machine (done by sandux pull and sandux build)
#
# Node.js comes from the official image (Debian's is old). It becomes the newest version whenever the image is rebuilt.
# To stay on long-term support, change current to lts
FROM docker.io/library/node:current-trixie-slim AS node

# The base is pinned by digest. Dependabot opens a pull request when there is a newer one
# (written out here because Dependabot cannot read it when passed through ARG)
FROM docker.io/library/debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979
LABEL org.opencontainers.image.source=https://github.com/igarinpiano/sandux
LABEL org.opencontainers.image.description="Isolated Linux desktop for AI coding agents (without Claude Code; use sandux pull)"

# Only the base is pinned. Node.js and the other tools are updated whenever the image is rebuilt
# (.github/workflows/publish.yml rebuilds it every week, and publishes only what passed the tests).
# For Claude Code, use stable (comes a little later, and skips versions with serious problems).
# To choose a version yourself, write it here, like 2.1.353
ARG CLAUDE_CODE_VERSION=stable
ARG PLAYWRIGHT_CLI_VERSION=latest
ARG MISE_VERSION=latest

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    TZ=Etc/UTC

# sudo is not installed (and the end of this file checks that it is not there)
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl git ripgrep jq less tmux procps tini tzdata \
      nano vim unzip xz-utils \
      nftables iproute2 \
      libatomic1 \
      build-essential pkg-config python3-venv python3-pip python3-dev libssl-dev \
      chromium fonts-dejavu-core fonts-noto-cjk fonts-noto-color-emoji \
      tigervnc-standalone-server tigervnc-tools novnc python3-websockify \
      openbox tint2 wmctrl xterm x11-xserver-utils \
      xdotool xclip python3-pil \
 && rm -rf /var/lib/apt/lists/* \
 && ! command -v sudo

# GitHub CLI, from GitHub's own package archive (Debian's is old). The package comes without its license, so add that
RUN mkdir -p -m 755 /etc/apt/keyrings \
 && curl -fsSL --retry 5 -o /etc/apt/keyrings/githubcli.gpg https://cli.github.com/packages/githubcli-archive-keyring.gpg \
 && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list \
 && apt-get update && apt-get install -y --no-install-recommends gh && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /usr/local/share/doc/gh \
 && curl -fsSL --retry 5 -o /usr/local/share/doc/gh/LICENSE \
      "https://raw.githubusercontent.com/cli/cli/v$(dpkg-query -W -f '${Version}' gh)/LICENSE"

# Node.js and npm (node needs libatomic1)
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm
COPY --from=node /usr/local/LICENSE /usr/local/share/doc/nodejs/LICENSE
# Debian's novnc brings an old nodejs (removing it would break apt's dependencies). Point /usr/bin/node to the new one too
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
 && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx \
 && dpkg-divert --divert /usr/bin/node.debian --rename --add /usr/bin/node \
 && ln -s /usr/local/bin/node /usr/bin/node \
 && node --version && npm --version && test "$(node --version)" = "$(/usr/bin/node --version)"

# Playwright CLI / mise. Installed as root into /usr/local, so the AI cannot change them.
# Hijacked or broken releases are often found and pulled within days, so only take ones published at least 3 days ago
# (dependencies too). The versions that went in are recorded in /etc/sandux/versions.
# For Claude Code, only settle and record the version number here (it is not downloaded), so that users get the same
# version that passed the tests
RUN before="$(date -u -d '3 days ago' +%FT%TZ)" \
 && npm install -g --no-fund --no-audit --before="$before" \
      "@playwright/cli@${PLAYWRIGHT_CLI_VERSION}" \
      "@jdxcode/mise@${MISE_VERSION}" \
 && mkdir -p /etc/sandux /tmp/v && cd /tmp/v \
 && npm install --package-lock-only --no-fund --no-audit --before="$before" \
      "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" \
 && jq -er '.packages["node_modules/@anthropic-ai/claude-code"].version' package-lock.json \
      > /etc/sandux/claude-code.version \
 && cd / && rm -rf /tmp/v && npm cache clean --force && rm -rf /root/.npm \
 && { echo "Node.js: $(node --version)" \
      && echo "Playwright CLI: $(playwright-cli --version)" \
      && echo "mise: $(mise --version 2>/dev/null)" \
      && echo "GitHub CLI: $(gh --version | head -1)" \
      && echo "Chromium: $(chromium --version)"; } > /etc/sandux/versions \
 && cat /etc/sandux/versions /etc/sandux/claude-code.version && ! grep -q ': $' /etc/sandux/versions

# An ordinary user for the AI (no sudo), and separate users that run noVNC and the proxy (out of the AI's reach)
RUN useradd --create-home --uid 1000 --shell /bin/bash agent \
 && useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin sandux-web \
 && useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin sandux-proxy \
 && mkdir -p /work /etc/sandux/run /var/log/sandux \
 && chown agent:agent /work

# Git: let commits work without any settings, and fetch git@github.com:... over HTTPS (there is no ssh, and no key)
RUN git config --system user.name "sandux agent" && git config --system user.email agent@sandux.invalid \
 && git config --system url.https://github.com/.insteadOf git@github.com: \
 && git config --system --add url.https://github.com/.insteadOf ssh://git@github.com/

# Teach Claude Code how to use the browser from the start (the skill that comes with Playwright CLI).
# Everything is handed over to agent further down
RUN mkdir /tmp/h && HOME=/tmp/h playwright-cli install --skills --global \
 && test -s /tmp/h/.claude/skills/playwright-cli/SKILL.md \
 && mkdir /home/agent/.claude && mv /tmp/h/.claude/skills /home/agent/.claude/ && rm -rf /tmp/h

COPY image/etc/ /etc/sandux/
COPY image/sandux/ /usr/local/lib/sandux/
COPY image/agent-home/ /home/agent/
# Add the copy and paste keys to the noVNC page
COPY image/novnc/ /usr/share/novnc/app/
RUN sed -i 's#^</head>#    <script type="module" src="app/sandux-clipboard.js"></script>\n</head>#' /usr/share/novnc/vnc.html \
 && sed -i '/^<head>/r /usr/share/novnc/app/recover.html' /usr/share/novnc/vnc.html \
 && grep -q sandux-clipboard.js /usr/share/novnc/vnc.html && grep -q sandux-reloads /usr/share/novnc/vnc.html
RUN install -m 644 /etc/sandux/vimrc /etc/vim/vimrc.local
# xdg-open does not go by BROWSER (below) when there is a screen, but by these
RUN install -m 644 /etc/sandux/browser.desktop /usr/share/applications/sandux-browser.desktop \
 && install -D -m 644 /etc/sandux/mimeapps.list /etc/xdg/mimeapps.list
# Tell Claude Code where it is (which hosts it can reach, how to ask for more)
RUN install -D -m 644 /etc/sandux/claude.md /etc/claude-code/CLAUDE.md
# Chromium must not hide which site it connects to, or the proxy would refuse it (see image/sandux/proxy)
RUN install -D -m 644 /etc/sandux/chromium-policy.json /etc/chromium/policies/managed/sandux.json
# Open the terminal and the browser side by side. Only one desktop: with the usual four, turning the wheel over the
# background switches to an empty one, and all windows seem to be gone. The margin is the height of the taskbar
RUN sed -i -e '/^<applications>$/r /etc/sandux/openbox-windows.xml' -e 's#<number>4</number>#<number>1</number>#' \
      -e '/<margins>/,/<\/margins>/s#<bottom>0</bottom>#<bottom>24</bottom>#' /etc/xdg/openbox/rc.xml \
 && cp /etc/sandux/openbox-menu.xml /etc/xdg/openbox/menu.xml \
 && grep -q 'class="Chromium\*"' /etc/xdg/openbox/rc.xml && grep -q '<number>1</number>' /etc/xdg/openbox/rc.xml \
 && grep -q '<bottom>24</bottom>' /etc/xdg/openbox/rc.xml
# Remove setuid / setgid from everything (su, passwd and so on), so that nothing can become root even where no_new_privs is not set
RUN chmod 0755 /usr/local/lib/sandux/* \
 && /usr/local/lib/sandux/make-seccomp > /etc/sandux/no-vsock.bpf \
 && chown -R agent:agent /home/agent \
 && ln -s /usr/local/lib/sandux/nettest /usr/local/bin/sandux-nettest \
 && find / -xdev \( -perm -4000 -o -perm -2000 \) -type f -exec chmod ug-s {} + \
 && test -z "$(find / -xdev \( -perm -4000 -o -perm -2000 \) -type f)"

# Turn off Claude Code's own updates (/usr/local belongs to root; it is updated by rebuilding the image)
# Playwright CLI uses Debian's chromium, with the sandbox left on. PROXIED_LOOPBACK: let the browser open localhost in
# dev mode too (Playwright sends even that through the proxy, which refuses it), to look at a web app made in the box.
# INIT_PAGE: lets a person open and download files in it as well
# GitHub CLI: no update notices (it cannot update itself here), and no telemetry
# XDG_..., DESKTOP_SESSION: which desktop this is. A login screen would set these, but there is none
ENV DISABLE_AUTOUPDATER=1 \
    DESKTOP_SESSION=openbox \
    XDG_CURRENT_DESKTOP=openbox \
    XDG_SESSION_DESKTOP=openbox \
    XDG_SESSION_TYPE=x11 \
    GH_NO_UPDATE_NOTIFIER=1 \
    GH_TELEMETRY=0 \
    PLAYWRIGHT_DISABLE_FORCED_CHROMIUM_PROXIED_LOOPBACK=1 \
    PLAYWRIGHT_MCP_BROWSER=chromium \
    PLAYWRIGHT_MCP_EXECUTABLE_PATH=/usr/bin/chromium \
    PLAYWRIGHT_MCP_SANDBOX=true \
    PLAYWRIGHT_MCP_HEADLESS=false \
    PLAYWRIGHT_MCP_INIT_PAGE=/usr/local/lib/sandux/browser-files.js \
    BROWSER=/usr/local/lib/sandux/open-url \
    DISPLAY=:1

WORKDIR /work
EXPOSE 6080
ENTRYPOINT ["/usr/local/lib/sandux/entrypoint"]
