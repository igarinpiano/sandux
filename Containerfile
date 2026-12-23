# syntax=docker/dockerfile:1
#
# sandux: AIエージェントに渡す、隔離されたLinuxの箱
#
# 中身: Debian 13 slim + Claude Code + Chromium + Playwright CLI
#       + 簡易デスクトップ（TigerVNC + openbox + xterm）を noVNC で見る
#
# ベースイメージはダイジェストで固定しています。上げるときは中身を確かめてから
# BASE_IMAGE を書き換えてください。
ARG BASE_IMAGE=docker.io/library/debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979
FROM ${BASE_IMAGE}

# npm で入れるものも版を固定する（上げるときは確かめてから）
ARG CLAUDE_CODE_VERSION=2.1.353
ARG PLAYWRIGHT_CLI_VERSION=0.1.27
ARG MISE_VERSION=2026.12.14

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    TZ=Asia/Tokyo

# sudo は入れない（最後に無いことを確かめる）。
# tinyproxy は自動では起動しない。entrypoint が許可リストを設定してから起動する
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl git ripgrep jq less tmux procps tini tzdata \
      nano vim-tiny unzip xz-utils \
      nftables iproute2 tinyproxy \
      nodejs npm \
      chromium fonts-dejavu-core fonts-noto-cjk fonts-noto-color-emoji \
      tigervnc-standalone-server tigervnc-tools novnc python3-websockify \
      openbox xterm x11-xserver-utils \
 && rm -rf /var/lib/apt/lists/* \
 && ! command -v sudo

# Claude Code / Playwright CLI / mise。root で /usr/local に入れるので、AI は書き換えられない
RUN npm install -g --no-fund --no-audit \
      "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" \
      "@playwright/cli@${PLAYWRIGHT_CLI_VERSION}" \
      "@jdxcode/mise@${MISE_VERSION}" \
 && npm cache clean --force \
 && claude --version && playwright-cli --version && mise --version

# AIが使う一般ユーザー（sudo なし）と、noVNC を動かす専用のユーザー（AI から触れないように分ける）
RUN useradd --create-home --uid 1000 --shell /bin/bash agent \
 && useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin sandux-web \
 && mkdir -p /work /etc/sandux/run /var/log/sandux \
 && chown agent:agent /work

COPY image/etc/ /etc/sandux/
COPY image/sandux/ /usr/local/lib/sandux/
COPY image/agent-home/ /home/agent/
# setuid / setgid を全部外す（su や passwd など。no_new_privs が付かない経路でも root に上がれないように）
RUN chmod 0755 /usr/local/lib/sandux/* \
 && /usr/local/lib/sandux/make-seccomp > /etc/sandux/no-vsock.bpf \
 && chown -R agent:agent /home/agent \
 && ln -s /usr/local/lib/sandux/nettest /usr/local/bin/sandux-nettest \
 && find / -xdev \( -perm -4000 -o -perm -2000 \) -type f -exec chmod ug-s {} + \
 && test -z "$(find / -xdev \( -perm -4000 -o -perm -2000 \) -type f)"

# Claude Code の自動更新は止める（/usr/local は root のもの。更新はイメージの再ビルドで）
# Playwright CLI は Debian の chromium を使い、サンドボックスを有効にしたまま動かす
ENV DISABLE_AUTOUPDATER=1 \
    PLAYWRIGHT_MCP_BROWSER=chromium \
    PLAYWRIGHT_MCP_EXECUTABLE_PATH=/usr/bin/chromium \
    PLAYWRIGHT_MCP_SANDBOX=true \
    PLAYWRIGHT_MCP_HEADLESS=false \
    DISPLAY=:1

WORKDIR /work
EXPOSE 6080
ENTRYPOINT ["/usr/local/lib/sandux/entrypoint"]
