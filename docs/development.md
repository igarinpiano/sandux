# 開発

## 始め方

入れずに、クローンの中の `bin/sandux` をそのまま使えます。

```sh
git clone https://github.com/igarinpiano/sandux && cd sandux
bin/sandux build        # イメージを手元で作る
bin/sandux              # 箱を起動する
```

`bin/sandux` と `install.sh` は、**macOS 標準の古い bash（3.2）でも動く**ように書いています。連想配列や `${x,,}` は使えません。変数のすぐ後ろに英数字以外の文字を続けるときは、`$x、` ではなく `${x}、` と書いてください（macOS の bash は、全角文字まで変数名だと思い込みます。CI で確かめています）。

コードのコメントと、画面や端末に出る文は英語、README と `docs/` は日本語で書いています（英語版の README は [`README.en.md`](../README.en.md)）。

## 確かめる

```sh
shellcheck -S warning -s bash install.sh bin/sandux tests/*.sh
tests/diff.sh           # diff / apply（箱なしで動く）
tests/install.sh        # 入れる・新しくする（使い捨てのホームで試す）
SANDUX_BACKEND=docker tests/smoke.sh        # 箱の動作（イメージを作ってから）
SANDUX_BACKEND=docker tests/clipboard.sh    # 画面のコピーと貼り付け（node と Playwright が要る）
sandux test-net                             # 通信の遮断
```

`tests/install.sh --uninstall`、`tests/lan.sh`、`tests/mac/run.sh` は、箱やイメージを消したり、ネットワークの設定やクリップボードを書き換えたりします。先頭の説明を読んでから使ってください。

PR を出すと、CI が Docker（x86_64 / arm64）、Podman、Mac で同じことを確かめます。

## 中身

| 部品 | 選んだもの |
| --- | --- |
| 土台 | `debian:trixie-slim`（ダイジェストで固定） |
| AI | Claude Code（npm の `stable`。箱の中での自動更新は止め、イメージの作り直しで新しくする） |
| ブラウザ | Debian の `chromium`。Playwright CLI（`playwright-cli`）から操作。使い方のスキルを `/home/agent/.claude/skills/` に入れてある。サンドボックスは有効のまま |
| 画面 | TigerVNC（仮想画面）＋ openbox（窓の配置）＋ tint2（タスクバー）＋ xterm（中で tmux）→ noVNC |
| Node.js | 公式のイメージ（`node:current-trixie-slim`）から。作り直すたびに、いちばん新しい版になる |
| 道具 | bash, git, `gh`（GitHub の配布元から）, curl, ripgrep, jq, tmux, mise（ほかの言語や、別の版の Node.js はプロジェクトごとに mise で） |
| 権限 | 一般ユーザー `agent`、`sudo` なし |

Docker / Podman では、Chromium のサンドボックス（ユーザー名前空間）が既定の seccomp で止められるため、[`seccomp/chromium.json`](../seccomp/chromium.json) を使います。Docker の既定のプロファイルに、`clone` / `unshare` / `chroot` の許可だけを足したものです。Apple container は箱ごとに軽量な仮想マシンなので使いません。

## ファイル

```
Containerfile              イメージ（Claude Code 以外）
Containerfile.claude       その上に Claude Code を入れて仕上げる（手元だけで使う）
bin/sandux                 起動用スクリプト（のちに Rust 製 CLI に置き換える予定）
install.sh                 入れる・新しくする（消すのは sandux uninstall）
seccomp/chromium.json      Docker / Podman で使う seccomp プロファイル（Docker の既定を元にしたもの）
image/sandux/entrypoint    箱の最初のプロセス（ファイアウォール → プロキシ → 権限を捨てる）
image/sandux/firewall      nftables のルール
image/sandux/session       デスクトップ（Xvnc / openbox / xterm+tmux / noVNC）
image/sandux/nettest       箱の中から遮断を確かめる（sandux-nettest）
image/sandux/prepare       渡されたコピーを広げ、差分の起点を作る
image/sandux/agent-run     sandux run の作業を箱の中で1回動かす
image/sandux/export        箱の中の変更を差分として書き出す
image/sandux/proxy         許可リスト付きプロキシ（開発モードの出口）
image/sandux/allowlist     許可リストを作る・足す・外す、断られた行き先を集める
image/etc/claude.md        箱の Claude Code への説明（どこにつながるか、行き先の頼み方など）
image/sandux/make-seccomp  vsock などを止める seccomp フィルターを作る（イメージを作るときに使う）
image/sandux/desktop       Claude Code が画面を見て操作するための道具（MCP サーバー）
image/sandux/desktop-control  画面の操作の表示と Stop ボタン（タスクバー）
image/sandux/open-url      箱の中から URL を開くときに通す（Claude と GitHub のログインは箱で開かない）
image/sandux/open-browser  タスクバーの「Browser」。ブラウザを前に出すか、閉じていれば開く
image/novnc/               画面（noVNC）に足すコピーと貼り付けのキー
image/etc/                 許可リストと、Chromium・窓の配置（openbox）・タスクバー（tint2）の設定
.github/                   PR の確認（ci.yml）、イメージの自動ビルド（publish.yml）、依存の更新（dependabot.yml）
tests/smoke.sh             イメージの動作確認（CI）
tests/desktop.py           画面の操作の確認（smoke.sh から動かす）
tests/basic.sh             どの環境でも動く、基本の動作確認（新しい環境を手で確かめるときにも）
tests/wsl.sh               GitHub の Windows 機の WSL で、ほかの試験を動かす
tests/install.sh           入れる・新しくする・消すの確認（使い捨てのホームで試す）
tests/diff.sh              diff / apply の確認（箱なしで動く）
tests/cp.sh                cp の確認（細工したものを箱が返す場面も。箱なしで動く）
tests/faults.sh            Docker が一瞬答えない、同じ名前で同時に起動する、などの確認（箱なしで動く）
tests/proxy.py             許可リスト付きプロキシの確認（箱なしで動く）
tests/seccomp.py           seccomp フィルターの確認（箱なしで動く）
tests/clipboard.sh         画面のコピーと貼り付けの確認（本物のブラウザで動かす）
tests/mac/run.sh           同じことを Mac の Safari と Chrome で試す（GitHub の Mac 用。Mac のクリップボードを書き換える）
tests/lan.sh               グローバルアドレスを持つ家庭内LANの機器に届かないことの確認（root が要る）
```

## イメージの配布

[`publish.yml`](../.github/workflows/publish.yml) が、`main` が変わったときと毎週月曜にイメージを作り、x86_64 と arm64 の両方で動作確認と遮断の実測に通ったものだけを `ghcr.io/igarinpiano/sandux` に置きます。落ちたときは、前のイメージがそのまま残ります。

**Claude Code は、自由に再配布できるソフトではないので、配るイメージに入れてはいけません。** `sandux pull` が、取ってきたイメージの上に、手元で npm から入れて仕上げます（[`Containerfile.claude`](../Containerfile.claude)）。`publish.yml` は、置く前に、入っていないことを確かめています。

## 新しくするしくみ

| 何を | どうやって |
| --- | --- |
| Chromium などの Debian のパッケージ、Node.js、Claude Code、Playwright CLI、mise、GitHub CLI | 固定せず、毎週の自動ビルドがそのたびに新しくする。試験に通らなければ配らない |
| 土台の Debian、試験で使う Playwright、GitHub Actions | 固定していて、[Dependabot](../.github/dependabot.yml) が毎週 PR で知らせる。CI に通ったものをマージする |

Dependabot は、`FROM` に直に書いた版だけを読みます。`ARG` で渡す形にすると見つけられません。

## これから

- Rust 製の実行ファイルへの置き換え（入れ方とコマンドは変えない）
- ディスク・通信量・ログ容量の上限
