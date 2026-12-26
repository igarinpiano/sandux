# 含まれるほかのソフトウェア

## このリポジトリに含まれるもの

### `seccomp/chromium.json`

[moby/profiles](https://github.com/moby/profiles) の `seccomp/default.json`（Docker の既定の seccomp プロファイル）を元にしています。

- ライセンス: Apache License 2.0（Sandux と同じ。全文は [`LICENSE`](LICENSE)）
- 変更点: Chromium が自分のサンドボックスを作れるように、`clone` / `unshare` / `chroot` を許可する規則を最後に足しました
- 元の表示:

  ```
  Docker
  Copyright 2012-2017 Docker, Inc.

  This product includes software developed at Docker, Inc. (https://www.docker.com).
  ```

### `cli/musl-COPYRIGHT`

[musl](https://musl.libc.org/)（MIT）のライセンス文です。下の Linux 用の実行ファイルに添えるために置いています。

## 配布している実行ファイル（[GitHub Releases](https://github.com/igarinpiano/sandux/releases)）に含まれるもの

ライセンスの全文は、実行ファイルと同じ `tar.gz` に入っています。

- **Rust の部品（crate）**（MIT、Apache-2.0、Unlicense、BSD-3-Clause、Unicode-3.0）: `LICENSES-crates.txt`。一覧は [`cli/Cargo.lock`](cli/Cargo.lock) にあります
- **Rust の標準ライブラリ**（MIT / Apache-2.0 ほか）: `LICENSES-rust.html`
- **musl**（MIT。Linux 用だけ）: `LICENSES-musl.txt`

## 配布しているイメージ（`ghcr.io/igarinpiano/sandux`）に含まれるもの

- **Debian のパッケージ**（Chromium、TigerVNC、openbox、tint2、wmctrl、xdotool、xclip、xterm、tmux、Noto CJK など）:それぞれのライセンスは、イメージの中の `/usr/share/doc/<パッケージ>/copyright` にあります。ソースコードは[Debian](https://www.debian.org/distrib/packages) から入手できます（過去の版は [snapshot.debian.org](https://snapshot.debian.org/)）
- **noVNC**（MPL-2.0 ほか）: Debian のパッケージに、画面のページ `vnc.html` へスクリプトを2つ足す変更をしています。変更の内容は [`Containerfile`](Containerfile) と [`image/novnc/`](image/novnc) にあります
- **Node.js** と npm（MIT ほか）: 公式のイメージ（`node`）から持ってきています。ライセンスはイメージの中の `/usr/local/share/doc/nodejs/LICENSE` と `/usr/local/lib/node_modules/npm/LICENSE` にあります
- **Playwright CLI**（Apache-2.0、Microsoft）: `/usr/local/lib/node_modules/@playwright/cli`、`/home/agent/.claude/skills/playwright-cli`
- **GitHub CLI**（MIT、GitHub）: `/usr/bin/gh`。ライセンスは `/usr/local/share/doc/gh/LICENSE`、使っている部品のものは `gh licenses` で見られます
- **mise**（MIT、Jeff Dickey ほか）: `/usr/local/lib/node_modules/@jdxcode/mise`

**Claude Code は含まれていません。** `sandux pull` / `sandux build` が、使う人の手元で npm から入れます。仕上がったイメージ（`sandux:latest`）には Claude Code が入っているので、ほかの人に配らないでください。
