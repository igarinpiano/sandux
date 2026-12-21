# sandux

AIエージェントに「自分専用のパソコンを1台」渡す感覚で使う、隔離された Linux の箱です。
中で Claude Code がコマンドを実行し、Chromium を操作します。自分は画面（noVNC）を開いて、
見守り・停止・割り込みができます。

名前は Sandbox の砂を少し細かくして泥（mud）にした発想と、Linux を合わせたものです。

> **いまの状態（第1版）**: 設計書の「次の実装ステップ」のうち 1（イメージと起動スクリプト）と
> 2（通信の遮断と実測）です。作業フォルダのコピーと差分の受け取り（`run` / `diff`）、
> 自動停止はまだありません。遮断を自分の Mac で実測するまでは、公開済みのリポジトリだけで試してください。

## 中身

| 部品 | 選んだもの |
| --- | --- |
| ベース | `debian:trixie-slim`（ダイジェストで固定） |
| AI | Claude Code（npm、版を固定、自動更新は止める） |
| ブラウザ | Debian の `chromium`。Playwright CLI（`playwright-cli`）から操作。サンドボックスは有効のまま |
| 画面 | TigerVNC（仮想画面）＋ openbox ＋ xterm（中で tmux）→ noVNC |
| 道具 | bash, git, curl, ripgrep, jq, tmux, mise（言語はプロジェクトごとに mise で） |
| 日本語 | Noto CJK フォント |
| 権限 | 一般ユーザー `agent`、`sudo` なし |

## 使い方

```sh
bin/sandux build                 # イメージを作る（初回は数分）
bin/sandux                       # 箱を起動（使い捨て・開発モード）。画面が開く
bin/sandux --mode research       # 調査モード（Web 自由）で起動
bin/sandux start --name lab      # 名前付き。止めても残り、次回は続きから
bin/sandux view                  # 画面の URL とパスワードを出して開く
bin/sandux shell                 # 箱の端末（tmux）に入る
bin/sandux stop                  # 止める（使い捨ての箱は消える）
bin/sandux reset lab             # 名前付きの箱を消して初期化
bin/sandux list                  # 一覧
bin/sandux test-net              # 通信の遮断を実測する
```

- `ANTHROPIC_API_KEY` が設定されていれば、その値だけを箱に渡します。箱の中の AI から読めるので、
  **専用のキーを短期間・低予算で**使い、作業後に失効させてください。イメージには入れません。
- 画面は `127.0.0.1` だけで公開し、VNC のパスワード（起動ごとに生成）が必要です。
  パスワードは `~/.local/state/sandux/<箱>/vnc-password` に置きます。
- 箱の中では、左の端末の tmux で作業します。割り込むときは先に `Esc` で Claude Code を止めてください。
- 上限の既定は CPU 4、メモリ 6G（`--cpus` / `--memory`）。Docker ではプロセス数も 2048 に制限します。

### バックエンド

| | Mac | Linux / VPS |
| --- | --- | --- |
| 使うもの | Apple の `container`（Apple silicon + macOS 26） | Docker または Podman |
| 選び方 | 自動。`SANDUX_BACKEND=apple\|docker\|podman` で指定も可 | |

イメージ、箱の中の仕組み、ログは共通で、起動部分だけを分けています。

Docker / Podman では、Chromium のサンドボックス（ユーザー名前空間）が既定の seccomp で止められるため、
[`seccomp/chromium.json`](seccomp/chromium.json) を使います。中身は Docker（moby）の既定のプロファイルに、
`clone` / `unshare` / `chroot` の許可だけを足したものです。Apple の `container` は箱ごとに軽量VMなので使いません。

## Linux / VPS で使う

Linux では Docker（または Podman）を使います。コマンドは Mac と同じです。

```sh
sudo apt install docker.io        # または podman（root なしでも動く）
bin/sandux build
SANDUX_BACKEND=podman bin/sandux  # Podman を使うとき（指定しなければ Docker）
```

### VPS で動かすとき

一晩放置するなら、蓋を閉じると止まる MacBook より VPS が向いています。

- 画面は VPS の `127.0.0.1` だけで公開されます（インターネットには出しません）。Mac から SSH の転送で開きます。

  ```sh
  ssh user@vps 'cd sandux && SANDUX_NO_OPEN=1 bin/sandux start'   # 画面のポート（例 6080）とパスワードが出る
  ssh -N -L 6080:127.0.0.1:6080 user@vps                         # 開いたままにする
  open 'http://127.0.0.1:6080/vnc.html?autoconnect=1&resize=scale'
  ```

- 端末だけでよければ `ssh -t user@vps 'cd sandux && bin/sandux shell'` で tmux に入れます。SSH を切っても作業は続きます。
- VPS 自身のアドレス（公開 IP を含む）は起動時に集めて、箱から届かないようにします。クラウドのメタデータ
  （169.254.169.254 や Azure の 168.63.129.16）も塞ぎます。
- 箱は VPS の上で動くので、VPS のファイルや SSH 鍵は渡しません（Mac と同じく、渡すのは `ANTHROPIC_API_KEY` だけ）。

### 動作を確かめた環境

| | 状態 |
| --- | --- |
| Linux x86_64 + Docker | CI（GitHub Actions, Ubuntu 24.04）でビルド・動作確認・遮断の実測 |
| Linux x86_64 + Podman（root なし） | CI で同じ確認 |
| Linux arm64 | CI で QEMU を使ってビルドし、Claude Code・Chromium・playwright-cli・mise・nft が動くことを確認。遮断の実測は QEMU ではできない（nftables が使う netlink を QEMU が通さず、箱は起動を拒否する）ので、本物の arm64 で `test-net` を実行して確かめる |
| Mac（Apple container） | まだ |
| Windows | まだ。WSL2 の Ubuntu の中から Docker で `bin/sandux` を動かせば、Linux とほぼ同じになる想定。PowerShell から直接は使えない（起動スクリプトが bash のため） |

## 2つのモードと通信ルール

| | 調査（`research`） | 開発（`dev`、既定） |
| --- | --- | --- |
| Web 閲覧 | 自由 | 許可リストの行き先だけ |
| 渡してよいもの | 漏れても困らないものだけ | 非公開のコードも可 |
| 外への通信 | プライベート以外は自由 | 許可リスト付きプロキシ（tinyproxy）経由だけ。AI は DNS も直接引けない |
| 家庭内LAN・Mac 本体 | 遮断 | 遮断 |
| 受信 | noVNC の 6080 番だけ | 同じ |

許可リストは [`image/etc/allowlist-dev.txt`](image/etc/allowlist-dev.txt)（**仮の案**）。
起動時に足すには `--allow example.com,.example.org`（先頭の `.` でサブドメインも許可）。
許可した行き先へはデータも送れます。許可リストは安全にするものではなく、被害の範囲を狭めるものです。

### 遮断の仕組み

Apple の `container` の `--internal` ネットワークは、IP アドレスを直接指定すると外へ TCP で出られるという
報告があります（[apple/container#2062](https://github.com/apple/container/issues/2062)）。そこで、それには頼らず、
**箱の中のファイアウォール（nftables）** で塞ぎます。

1. 箱は root で起動し、最初に [`firewall`](image/sandux/firewall) がルールを入れる（入れられなければ起動しない）
2. 開発モードなら許可リスト付きプロキシを起動する
3. [`setpriv`](image/sandux/entrypoint) でケーパビリティをすべて捨て、`no_new_privs` を付けて `agent` に切り替える。
   この後、箱の中に root のプロセスは残らず、AI はルールを読むことも変えることもできない

塞ぐ宛先: RFC1918、CGNAT（100.64/10）、リンクローカル（169.254/16、クラウドのメタデータを含む）、
ループバック、IPv6 のユニークローカル・リンクローカル・マルチキャストなど。加えて、起動時に Mac / ホスト自身の
IP アドレス（IPv4 / IPv6）を集めて塞ぎます。例外は `/etc/resolv.conf` のネームサーバーへの DNS（53番）だけで、
開発モードではそれもプロキシだけに許します。

## 実測（`sandux test-net`）

Mac（ホスト）側に待ち受けを立てて、次の3つを順に試します。

1. **対照実験**: ファイアウォールなしで、その待ち受けやインターネットに本当に届くか（届かない宛先は試せていない、という意味）
2. **調査モードの箱**: 待ち受け（ゲートウェイと Mac の各 IP）に届かず、インターネットには IP 直指定で届くか
3. **開発モードの箱**: 待ち受けにもインターネットにも直接は届かず、許可リストの行き先だけプロキシを通るか

家庭内 LAN の機器も試すには `--lan 192.168.1.1:80` のように足します（ルーターの管理画面など）。
Mac の `localhost` だけで待ち受けているサービスは、そもそも箱から見えないため対照実験ができません。

### 確かめたこと・まだのこと

- 確かめた（Linux + Docker）: 遮断・権限の切り替え・プロキシ・画面の仕組みを、同じスクリプトを載せた
  Ubuntu の試験用イメージで実測（対照実験で届いた待ち受けが、両モードとも届かなくなる。開発モードで
  許可リスト外が拒否される、など）。本物の Debian イメージのビルドと動作は GitHub Actions（`tests/smoke.sh`）で確かめます
- **まだ**: Apple の `container` での起動と実測（`--cap-add` に対応しているか、`--env` の扱い、
  `container build` でのベースの取り直しなど）。M4 Mac での RAM / CPU の測り直し。IPv6 のある回線での実測

## 安全の境界

隔離で守れるのは **Mac 側だけ**です。箱の中に置いたコードやキーは、AI が悪意のあるページに誘導されると
外へ送られるおそれがあります。盗まれて困るものは中に入れないでください。Claude Code に読ませたコードは、
作業のために Anthropic の API へ送られます。

- SSH 鍵・Git の認証・Mac の環境変数は渡さない（渡すのは `ANTHROPIC_API_KEY` だけ）
- 箱のブラウザでは個人アカウントにログインしない
- イメージは作った時点で止まる。`bin/sandux build --pull` で定期的に作り直す
- `sudo` がないので AI は `apt install` できない。必要なものは `Containerfile` に足して作り直す

## ファイル

```
Containerfile              イメージ
bin/sandux                 起動用スクリプト（のちに Rust 製 CLI に置き換える予定）
image/sandux/entrypoint    箱の最初のプロセス（ファイアウォール → プロキシ → 権限を捨てる）
image/sandux/firewall      nftables のルール
image/sandux/session       デスクトップ（Xvnc / openbox / xterm+tmux / noVNC）
image/sandux/nettest       箱の中から遮断を確かめる（sandux-nettest）
image/etc/                 許可リストと tinyproxy の設定
tests/smoke.sh             イメージの動作確認（CI）
```
