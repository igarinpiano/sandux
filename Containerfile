# syntax=docker/dockerfile:1
#
# sandux: AIエージェントに渡す、隔離されたLinuxの箱
#
# 中身: Debian 13 slim + Chromium + Playwright CLI
#       + 簡易デスクトップ（TigerVNC + openbox + xterm）を noVNC で見る
#
# Claude Code は入れない。自由に再配布できるソフトではないため、配るイメージ（ghcr.io）に含めず、
# 使う人の手元で Containerfile.claude が npm から入れて仕上げる（bin/sandux の pull と build がする）
#
# Node.js は公式のイメージから持ってくる（Debian のものは古い）。イメージを作り直すたびに、いちばん新しい版になる。
# 長期サポート版に決めたいときは、current を lts に変える
FROM docker.io/library/node:current-trixie-slim AS node

# 土台はダイジェストで固定している。Dependabot が新しいものを PR で知らせる
# （ARG で渡す形にすると Dependabot が読めないので、直に書く）
FROM docker.io/library/debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979
LABEL org.opencontainers.image.source=https://github.com/igarinpiano/sandux
LABEL org.opencontainers.image.description="Isolated Linux desktop for AI coding agents (without Claude Code; use sandux pull)"

# 固定するのは土台だけ。Node.js とほかの道具は、イメージを作り直すたびに新しい版にする
# （.github/workflows/publish.yml が週1回作り直し、試験に通ったものだけを配る）。
# Claude Code は stable（少し遅れて出る、大きな不具合のある版を飛ばしたもの）を使う。
# 版を決めたいときは、ここを 2.1.353 のように書き換える
ARG CLAUDE_CODE_VERSION=stable
ARG PLAYWRIGHT_CLI_VERSION=latest
ARG MISE_VERSION=latest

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
      libatomic1 \
      chromium fonts-dejavu-core fonts-noto-cjk fonts-noto-color-emoji \
      tigervnc-standalone-server tigervnc-tools novnc python3-websockify \
      openbox xterm x11-xserver-utils \
 && rm -rf /var/lib/apt/lists/* \
 && ! command -v sudo

# Node.js と npm（libatomic1 は node が使う）
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm
COPY --from=node /usr/local/LICENSE /usr/local/share/doc/nodejs/LICENSE
# Debian の novnc が、古い nodejs を連れてくる（外すと apt の依存が壊れる）。/usr/bin/node も新しいものを指すようにする
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
 && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx \
 && dpkg-divert --divert /usr/bin/node.debian --rename --add /usr/bin/node \
 && ln -s /usr/local/bin/node /usr/bin/node \
 && node --version && npm --version && test "$(node --version)" = "$(/usr/bin/node --version)"

# Playwright CLI / mise。root で /usr/local に入れるので、AI は書き換えられない。
# 乗っ取られた版や壊れた版は、公開から数日で見つかって消されることが多い。公開から3日たったものに限る
# （依存しているものも含む）。入った版は /etc/sandux/versions に残す。
# Claude Code は、入れる版の番号だけをここで決めて残す（本体は取ってこない）。試験に通した版と、
# 使う人が入れる版をそろえるため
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
      && echo "Chromium: $(chromium --version)"; } > /etc/sandux/versions \
 && cat /etc/sandux/versions /etc/sandux/claude-code.version && ! grep -q ': $' /etc/sandux/versions

# AIが使う一般ユーザー（sudo なし）と、noVNC を動かす専用のユーザー（AI から触れないように分ける）
RUN useradd --create-home --uid 1000 --shell /bin/bash agent \
 && useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin sandux-web \
 && mkdir -p /work /etc/sandux/run /var/log/sandux \
 && chown agent:agent /work

# Claude Code に、ブラウザの使い方（Playwright CLI に付いてくるスキル）を最初から覚えさせておく。
# 所有者は、下でまとめて agent にする
RUN mkdir /tmp/h && HOME=/tmp/h playwright-cli install --skills --global \
 && test -s /tmp/h/.claude/skills/playwright-cli/SKILL.md \
 && mkdir /home/agent/.claude && mv /tmp/h/.claude/skills /home/agent/.claude/ && rm -rf /tmp/h

COPY image/etc/ /etc/sandux/
COPY image/sandux/ /usr/local/lib/sandux/
COPY image/agent-home/ /home/agent/
# noVNC の画面に、コピーと貼り付けのキーを足す
COPY image/novnc/ /usr/share/novnc/app/
RUN sed -i 's#^</head>#    <script type="module" src="app/sandux-clipboard.js"></script>\n</head>#' /usr/share/novnc/vnc.html \
 && sed -i '/^<head>/r /usr/share/novnc/app/recover.html' /usr/share/novnc/vnc.html \
 && grep -q sandux-clipboard.js /usr/share/novnc/vnc.html && grep -q sandux-reloads /usr/share/novnc/vnc.html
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
    BROWSER=/usr/local/lib/sandux/open-url \
    DISPLAY=:1

WORKDIR /work
EXPOSE 6080
ENTRYPOINT ["/usr/local/lib/sandux/entrypoint"]
