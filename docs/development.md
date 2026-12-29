# 開発

## 始め方

[Rust](https://rustup.rs)（1.89 以降）が要ります。入れずに、ビルドしたものをそのまま使えます。

```sh
git clone https://github.com/igarinpiano/sandux && cd sandux/cli
cargo build --release                       # image/ などを変えたときも、もう一度
target/release/sandux build                 # イメージを手元で作る
target/release/sandux                       # 箱を起動する
```

`install.sh` と試験は、**macOS 標準の古い bash（3.2）でも動く**ように書いています。連想配列や `${x,,}` は使えません。変数のすぐ後ろに英数字以外の文字を続けるときは、`$x、` ではなく `${x}、` と書いてください（macOS の bash は、全角文字まで変数名だと思い込みます。CI で確かめています）。

コードのコメントと、画面や端末に出る文は英語、README と `docs/` は日本語で書いています（英語版の README は [`README.en.md`](../README.en.md)）。

## 確かめる

```sh
(cd cli && cargo test && cargo clippy --all-targets)
export SANDUX_BIN="$PWD/cli/target/release/sandux"      # 試すもの（フルパス）
shellcheck -S warning -s bash install.sh tests/*.sh
tests/diff.sh           # diff / apply（箱なしで動く）
tests/install.sh        # 入れる・新しくする（使い捨てのホームで試す）
SANDUX_BACKEND=docker tests/smoke.sh        # 箱の動作（イメージを作ってから）
SANDUX_BACKEND=docker tests/clipboard.sh    # 画面のコピーと貼り付け（node と Playwright が要る）
"$SANDUX_BIN" test-net                      # 通信の遮断
```

`tests/install.sh --uninstall`、`tests/lan.sh`、`tests/mac/run.sh` は、箱やイメージを消したり、ネットワークの設定やクリップボードを書き換えたりします。先頭の説明を読んでから使ってください。

PR を出すと、CI が Docker（x86_64 / arm64）、Podman で同じことを確かめます。`cli/` や `install.sh` を変えたときは、Windows（`wslc`）、WSL の Ubuntu、Mac（箱なしの試験と、Intel Mac の Docker）でも確かめます。

Windows では、`cli` で `cargo test`（環境変数 `RUST_MIN_STACK=67108864` を付ける）と `cargo build --release` をしてから、PowerShell 7 で `tests\windows.ps1` を動かします。

CI の Windows は、2つに分かれています。

- `windows`: 機能の試験すべて。`wslc` の設定（`idleTimeout`）で、仮想マシンが終わらないようにしてあります
- `windows-stop`: いろいろ操作した箱を止め、`wslc` の仮想マシンが終わり、続きから使えること。設定は、使う人と同じままです

`windows-stop` は、sandux を変えていなくても落ちることがあります。Windows が仮想マシンを終わらせられず、そのあと `wslc` が何も答えなくなるためです（`the virtual machine of wslc ends` が NG になり、`wslc does not answer` と出ます）。[microsoft/WSL#42254](https://github.com/microsoft/WSL/issues/42254) と症状は同じですが、同じ不具合とは確かめていません。2026年12月には、およそ3〜4回に1回起きました。落ちたら記録を読んで、これだけが理由かを確かめてください。落ちなくなったら、Windows の側で直ったのかもしれません

## 実行ファイル（`cli/`）

`sandux` 本体です。Rust で書いています。

- `cli/package.sh` で、配る形（`cli/target/package/` の `tar.gz`。Windows では `zip`）になります。Linux 用はどのディストリビューションでも動くように musl で静的に、Mac 用は Apple シリコンと Intel を1つにまとめて作ります。Windows 用は x86_64 だけです（Arm の Windows は、それも動かせます）。中には、使っている部品のライセンスも入ります
- 箱の材料（`Containerfile`、`image/`、`seccomp/`）は実行ファイルの中に入れてあり、使うときに `~/.local/state/sandux/files-…/`（Windows では `%LOCALAPPDATA%\sandux\files-…\`）へ広げます。配るのは実行ファイル1つで済みます
- 箱から来るもの（`cp`、差分、ログ）は、AI が好きに書き換えられます。大きさと時間に上限を付け、端末に出す前に `clean` を通し、`tar` は外のコマンドに任せず自分で広げます
- `curl` や手元の `tar` は使いません（`sandux update` だけは `install.sh` か `install.ps1` を動かすので、`curl` と、bash か PowerShell が要ります。どれも OS に付いてくるものです）。`git` は `run` / `diff` / `apply` で使います

| ファイル | 中身 |
| --- | --- |
| `main.rs` / `usage.txt` | コマンドの振り分け、使い方 |
| `sys.rs` | 表示、Ctrl-C、ほかのプログラムの実行（時間と量の上限）、`clean` |
| `engine.rs` | Apple container / Docker / Podman / `wslc` の違い |
| `boxes.rs` | 箱の起動・再開・停止・削除、イメージ、ネットワークが変わったときの更新 |
| `net.rs` | 塞ぐアドレス（この機械のもの。WSL では Windows のものも） |
| `access.rs` | `allow` / `blocked` / `test-net` |
| `share.rs` / `share.html` | `share`（外から画面を見る人のための受付と、中継するもの） |
| `copy.rs` | `cp`、箱から来た tar を広げる |
| `run.rs` / `review.rs` | `run` と記録 / `diff` と `apply`、警告 |
| `install.rs` | `version` / `update` / `uninstall` |
| `../package.sh` / `../licenses.py` | 配る形にする / 部品のライセンスを集める（1つでも欠けると止まる） |

### 公開（GitHub Releases）

main に入ると、[`release.yml`](../.github/workflows/release.yml) が Linux（x86_64 / arm64）、Mac、Windows の実行ファイルを作り、試験に通ってから [Releases](https://github.com/igarinpiano/sandux/releases) に置きます。1つでも落ちると下書きのまま残り、最新版は前のものから変わりません。名前はイメージと同じ `日付-コミット` です。残った下書きは手で消してください。

### Homebrew と winget

どちらにも、Releases に置いた実行ファイルをそのまま渡します。[`packaging/make.sh`](../packaging/make.sh) が、ファイルのチェックサムから、Homebrew の formula（`sandux.rb`）と winget のマニフェスト（`Igarin.Sandux*.yaml`）を作ります。`release.yml` は、リリースのたびにそれも一緒に置きます。

- Homebrew の置き場所は [`igarinpiano/homebrew-tap`](https://github.com/igarinpiano/homebrew-tap) です。リリースのあと、`release.yml` が向こうの処理（`update.yml`）を始め、最新の `sandux.rb` が入るまで見届けます。始めるための鍵は、このリポジトリの Secrets の `HOMEBREW_TAP_TOKEN` です（`homebrew-tap` だけを対象に、「Actions」の読み書きだけを許した fine-grained のトークン）。期限が切れると、リリースはそのまま公開され、`homebrew` のジョブが失敗します。新しいトークンに入れ替えて、`homebrew-tap` の Actions の画面から `update` を動かしてください。中身を変えるときは、そちらではなく `packaging/make.sh` を直してください
- 版の番号は、あとのリリースほど大きくなる必要があるので、リリースした日時（日本時間）にしています（`2026.12.29.1512`）。`sandux version` が出すのは、これまでどおりコミットです
- `sandux update` は、Homebrew で入れたものなら `brew upgrade` を動かします。winget で入れたものは、動いている間は入れ替えられないので、打つコマンドを出します。`sandux uninstall` は箱とイメージと記録だけを消し、本体の消し方を出します
- `tests/brew.sh` と `tests/winget.ps1` が、その試験の間だけの置き場所から、本物の Homebrew と winget で入れて、新しくして、消します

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

Docker / Podman では、Chromium のサンドボックス（ユーザー名前空間）が既定の seccomp で止められるため、[`seccomp/chromium.json`](../seccomp/chromium.json) を使います。Docker の既定のプロファイルに、`clone` / `unshare` / `chroot` の許可だけを足したものです。Apple container は箱ごとに軽量な仮想マシンなので使いません。`wslc` ではプロファイルを選べないので、別の形にしています（[安全のしくみ](security.md#windowswslcでの違い)）。

## ファイル

```
Containerfile              イメージ（Claude Code 以外）
Containerfile.claude       その上に Claude Code を入れて仕上げる（手元だけで使う）
cli/                       sandux 本体（Rust）
install.sh                 入れる・新しくする（消すのは sandux uninstall）
install.ps1                同じことを Windows の PowerShell で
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
image/sandux/browser-files.js  箱のブラウザで、人もファイルを開いたりダウンロードしたりできるようにする（Playwright に読ませる）
image/sandux/open-browser  タスクバーの「Browser」。ブラウザを前に出すか、閉じていれば開く
image/novnc/               画面（noVNC）に足すコピーと貼り付けのキー
image/etc/                 許可リストと、Chromium・窓の配置（openbox）・タスクバー（tint2）の設定
.github/                   PR の確認（ci.yml）、イメージの自動ビルド（publish.yml）、実行ファイルの公開（release.yml）、依存の更新（dependabot.yml）
tests/smoke.sh             イメージの動作確認（CI）
tests/desktop.py           画面の操作の確認（smoke.sh から動かす）
tests/basic.sh             どの環境でも動く、基本の動作確認（新しい環境を手で確かめるときにも）
tests/windows.ps1          Windows での、基本の動作確認（basic.sh の代わり）
tests/install.ps1          Windows での、入れる・新しくする・消すの確認（自分の PATH を一時的に書き換えて、戻す）
tests/wsl.sh               GitHub の Windows 機の WSL で、ほかの試験を動かす
packaging/make.sh          Homebrew の formula と、winget のマニフェストを作る
tests/brew.sh              Homebrew で入れる・新しくする・消すの確認
tests/winget.ps1           winget で入れる・新しくする・消すの確認（管理者が要る）
tests/install.sh           入れる・新しくする・消すの確認（使い捨てのホームで試す）
tests/diff.sh              diff / apply の確認（箱なしで動く）
tests/page.py              箱なしの試験で、箱の画面のページの代わりをする
tests/share.py             share の受付の確認（箱も中継も偽物。細工した要求も送る）
tests/share-browser.sh     本物の箱を、本物のブラウザで share を通して開く
tests/cp.sh                cp の確認（細工したものを箱が返す場面も。箱なしで動く）
tests/browser.sh           箱のブラウザで、人がファイルを選ぶ・ダウンロードする（smoke.sh から呼ぶ）
tests/faults.sh            Docker が一瞬答えない、同じ名前で同時に起動する、などの確認（箱なしで動く）
tests/runner-dns.sh        GitHub の一部の機械の DNS に合わせる（CI の Podman 用）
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
| 土台の Debian、試験で使う Playwright、実行ファイルが使う部品（crate）、GitHub Actions | 固定していて、[Dependabot](../.github/dependabot.yml) が毎週 PR で知らせる。CI に通ったものをマージする |

Dependabot は、`FROM` に直に書いた版だけを読みます。`ARG` で渡す形にすると見つけられません。

## これから

- ディスク・通信量・ログ容量の上限
