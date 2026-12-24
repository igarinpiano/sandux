# Sandux

AIエージェントに「自分専用のパソコンを1台」渡す感覚で使う、隔離された Linux の箱です。
中で Claude Code がコマンドを実行し、Chromium を操作します。自分は画面（noVNC）を開いて、
見守り・停止・割り込みができます。

Sandux の名前は、Sandbox と Linux を合わせたものから来ています。

> **いまの状態**: 設計書の「次の実装ステップ」のうち 1（イメージと起動スクリプト）、2（通信の遮断と実測）、
> 3 の一部（作業フォルダのコピーと差分の受け取り、取り込む前の検査、時間と費用の上限）です。
> メモリ以外の上限（ディスク・通信量・ログ容量）と、Rust 製 CLI への置き換えはまだです。

## 中身

| 部品 | 選んだもの |
| --- | --- |
| ベース | `debian:trixie-slim`（ダイジェストで固定） |
| AI | Claude Code（npm の `stable`。箱の中での自動更新は止め、イメージの作り直しで新しくする） |
| ブラウザ | Debian の `chromium`。Playwright CLI（`playwright-cli`）から操作。サンドボックスは有効のまま |
| 画面 | TigerVNC（仮想画面）＋ openbox ＋ xterm（中で tmux）→ noVNC |
| 道具 | bash, git, curl, ripgrep, jq, tmux, mise（言語はプロジェクトごとに mise で） |
| 日本語 | Noto CJK フォント |
| 権限 | 一般ユーザー `agent`、`sudo` なし |

## 入れる・消す

```sh
git clone https://github.com/igarinpiano/sandux && cd sandux
./install.sh                     # 入れる
sandux update                    # sandux と箱のイメージを新しくする
sandux uninstall --dry-run       # 消えるものを見るだけ（何も消さない）
sandux uninstall                 # 全部消す（消すものを見せて、確認してから）
```

リポジトリを公開したあとは、クローンなしで `curl -fsSL https://raw.githubusercontent.com/igarinpiano/sandux/main/install.sh | bash`
でも入れられます。

管理者の権限は使いません。シェルの設定も書き換えません（`~/.local/bin` に PATH が通っていなければ、通し方を表示します）。
入れずに、クローンの中の `bin/sandux` をそのまま使うこともできます。

`sandux update` は、入れたときと同じところから新しくします。クローンから入れたなら、そのクローンを `git pull` して入れ直し、
公開後に `curl` で入れたなら GitHub から取ってきます。どちらも、続けて `sandux pull` でイメージも新しくします。
名前付きの箱は前のイメージのままなので、必要なものを取り出してから `sandux reset 名前` で作り直してください。

| 置くもの | 場所 | `sandux uninstall` で |
|---|---|---|
| 本体 | `~/.local/share/sandux/` | 消える |
| 呼び出し口（本体へのリンク） | `~/.local/bin/sandux` | 消える |
| 箱の記録、パスワード、`run` で受け取った差分 | `~/.local/state/sandux/` | 消える |
| 箱とイメージ | Apple container / Docker / Podman の中 | sandux のものだけ消える |
| 箱を動かすもの（Apple container など） | 自分で入れる | 残る。消し方を表示する |

消したあとに残るのは、自分で通した PATH の設定、ghcr.io へのログイン、イメージを作ったときの一時的な控え
（Docker のビルドキャッシュなど。ほかの用途のものと区別できないので触りません）です。

## 使い方

```sh
sandux pull                  # 自動ビルドのイメージを取ってくる（初回はログインが要る。下の「イメージ」）
sandux build                 # 取ってくる代わりに、手元で作る（数分）
sandux                       # 箱を起動（使い捨て・開発モード）。画面が開く
sandux --mode research       # 調査モード（Web 自由）で起動
sandux start --name lab      # 名前付き。止めても残り、次回は続きから
sandux view                  # 画面の URL とパスワードを出して開く
sandux shell                 # 箱の端末（tmux）に入る
sandux stop                  # 止める（使い捨ての箱は消える）
sandux reset lab             # 名前付きの箱を消して初期化
sandux list                  # 一覧
sandux test-net              # 通信の遮断を実測する
sandux run "やること"          # 作業を任せる（下の「作業を任せる」）
```

- 名前付きの箱のモードは、最初に起動したときのまま変わりません。違う `--mode` を付けて再開しようとすると断ります。
  `tmp-` で始まる名前は使い捨ての箱用なので使えません。
- sandux を更新したら `sandux pull`（か `build`）でイメージも新しくしてください。前の版で作った名前付きの箱には
  修正が入らないので、必要なものを取り出してから `reset` で作り直します（起動時にも知らせます）。
- `ANTHROPIC_API_KEY` か `CLAUDE_CODE_OAUTH_TOKEN`（`claude setup-token` で作る）が設定されていれば、
  その値だけを箱に渡します。箱の中の AI から読めるので、**専用のものを短期間・低予算で**使い、
  作業後に失効させてください。イメージには入れません。
- 画面は `127.0.0.1` だけで公開し、VNC のパスワード（起動ごとに生成）が必要です。
  パスワードは `~/.local/state/sandux/<箱>/vnc-password` に置きます。
- **コピーと貼り付け**: 画面の中では、文字をドラッグして選んで `Cmd+C`、貼り付けは `Cmd+V` です（Mac 以外は
  `Ctrl+Shift+C` / `Ctrl+Shift+V`）。箱の端末でも Chromium でも使えます。端末では、マウスを離すと選んだ色が消えますが、
  選べているので、そのまま `Cmd+C` を押してください（選んだだけではコピーされません。画面の上にもそう出ます）。自動の同期はしません。Mac のクリップボードが
  箱に渡るのは `Cmd+V` を押したとき、書き換わるのは `Cmd+C` を押したときだけです。箱からコピーした文字には AI が仕込んだ
  ものが混ざることもあるので、Mac のターミナルに貼る前に中身を確かめてください。
- **Claude Code へのログイン**: 上のトークンを渡していれば要りません。渡していないときは、箱の端末に出る URL を `c` →
  `Cmd+C` でコピーして **Mac のブラウザ**で開き、出てきたコードを `Cmd+V` で貼ります。箱のブラウザでログインすると、
  その状態を箱の中の AI も使えてしまうので、箱のブラウザでは開かないようにしています。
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

## イメージ（pull / build）

GitHub Actions が、`main` が変わったときと毎週月曜にイメージを作り、x86_64 と arm64 の両方で動作確認と遮断の実測に
通ったものだけを `ghcr.io/igarinpiano/sandux` に置きます（非公開）。落ちたときは、前のイメージがそのまま残ります。

置いてあるイメージに Claude Code は入っていません（自由に再配布できるソフトではないため）。`pull` が、取ってきた
イメージの上に、手元で npm から入れて仕上げます。入れるのは、自動ビルドの試験に通した版です。
仕上がったイメージ（`sandux:latest`）には Claude Code が入っているので、ほかの人に配らないでください。

```sh
# 機械ごとに最初の一度だけ。パスワードには、GitHub で作ったトークン（classic、read:packages だけ）を入れる
docker login ghcr.io -u igarinpiano                            # Linux（Podman なら podman login）
container registry login --username igarinpiano ghcr.io        # Mac（キーチェーンに保存される）

sandux pull                      # 最新を取ってくる
sandux pull 20261223-0a1b2c3     # 前の版に戻す（名前は Actions の publish の結果に出る）
```

- 自動ビルドのたびに、Chromium などの Debian のパッケージ、Claude Code（`stable`）、Playwright CLI、mise が新しくなります。
  npm から入れるものは、公開から3日たった版に限ります。入っている版は、箱の中の `/etc/sandux/versions` で分かります
- 固定しているのは土台の Debian イメージだけです。上げるときは `Containerfile` の `BASE_IMAGE` を書き換えます
- 手元で新しく作り直すときは `sandux build --pull`（付けないと、前に作ったときの Chromium などが再利用されます）
- トークンが要らなくなったら、GitHub で取り消し、`docker logout ghcr.io` / `container registry logout ghcr.io` で消します

## 作業を任せる（run / diff / apply）

```sh
cd ~/src/myproject                       # git リポジトリの中で
export CLAUDE_CODE_OAUTH_TOKEN=...       # claude setup-token で作ったもの（または ANTHROPIC_API_KEY）
sandux run "README の誤字を直して、テストを足して"
sandux diff                          # 受け取った差分の一覧と注意点
sandux apply                         # 確かめてから作業フォルダに取り込む（コミットはしない）
```

1. **コミット済みの内容だけ**を新しい使い捨ての箱にコピーします（`git archive HEAD`）。`.git` や、
   `.env` などの未追跡・未コミットのファイルは入りません（`.env` をコミットしていれば入ります）
2. 箱の中で Claude Code が作業します（画面の tmux の「run」ウィンドウ。`sandux view` で見られます）
3. 終わるか、時間の上限（既定 60 分、`--timeout`）か費用の上限（既定 $5、`--budget`）に届いたら止め、
   **最初との差分だけ**を受け取って箱を消します。新しいファイル・削除・実行権限・シンボリックリンク・バイナリも差分に入ります。
   `Ctrl-C` や端末の切断で止めたときも、そこまでの差分を受け取ってから箱を消します（もう一度 `Ctrl-C` で受け取らずに消す）
4. `sandux diff` で、取り込む前に気をつけるものを知らせます：シンボリックリンク（指す先も）、実行ファイル、
   バイナリ、サブモジュール、`.github/` などサーバーで動くもの、`package.json` や `Makefile`、ロックファイルなどビルドで動くもの、
   `.envrc`・`mise.toml`・`.vscode/` などフォルダを開くと読まれる設定、`.claude/`・`CLAUDE.md`・`.mcp.json` など
   手元の AI エージェントが読むもの、シェルスクリプト。一覧は、元のコミットの写しに差分を実際に当てて作ります
5. `sandux apply` は `git apply` で取り込むだけです。`npm install`、ビルド、テストは自動では実行しません。
   元のコミットに当てて中身を確かめられない差分（作業フォルダの外や `.git`、未追跡のファイルを触るものなど）は取り込みません

注意点が出ないことは、安全の保証ではありません。ふつうのソースコードに紛れた変更は、差分を読んで確かめてください。

- Claude Code の許可の扱いは、既定で `auto` です（`--permission-mode` で変えられます）
- 受け取ったものは `~/.local/state/sandux/runs/<日時>/` に残ります（`changes.patch`、`log.txt`、生のログ `stream.jsonl`）。一覧は `sandux runs`。
  箱の中身は信用できないので、受け取る量に上限があります（差分 256MB、ログはそれぞれ最後の 32MB）。
  生のログには、端末を操る文字が残っていることがあります
- `--command 'CMD'` で、Claude Code の代わりにシェルのコマンドを実行できます（試験用）
- `--keep` を付けると、終わっても箱を消さずに残します

## Linux / VPS で使う

Linux では Docker（または Podman）を使います。コマンドは Mac と同じです。

```sh
sudo apt install docker.io        # または podman（root なしでも動く）
sandux build
SANDUX_BACKEND=podman sandux  # Podman を使うとき（指定しなければ Docker）
```

### VPS で動かすとき

一晩放置するなら、蓋を閉じると止まる MacBook より VPS が向いています。

- 画面は VPS の `127.0.0.1` だけで公開されます（インターネットには出しません）。Mac から SSH の転送で開きます。

  ```sh
  ssh user@vps 'cd sandux && SANDUX_NO_OPEN=1 sandux start'   # 画面のポート（例 6080）とパスワードが出る
  ssh -N -L 6080:127.0.0.1:6080 user@vps                         # 開いたままにする
  open 'http://127.0.0.1:6080/vnc.html?autoconnect=1&resize=scale'
  ```

- 端末だけでよければ `ssh -t user@vps 'cd sandux && sandux shell'` で tmux に入れます。SSH を切っても作業は続きます。
- VPS 自身のアドレス（公開 IP を含む）は起動時に集めて、箱から届かないようにします。クラウドのメタデータ
  （169.254.169.254 や Azure の 168.63.129.16）も塞ぎます。
- 箱は VPS の上で動くので、VPS のファイルや SSH 鍵は渡しません（Mac と同じく、渡すのは Claude のキーかトークンだけ）。

### 動作を確かめた環境

| | 状態 |
| --- | --- |
| Linux x86_64 + Docker | CI（GitHub Actions, Ubuntu 24.04）でビルド・動作確認・遮断の実測 |
| Linux x86_64 + Podman（root なし） | CI で同じ確認 |
| Linux arm64 + Docker | CI（本物の arm64、Ubuntu 24.04）で同じ確認 |
| Mac（Apple container） | M4 MacBook Air（macOS 27.2.1）でビルドと遮断の実測。IPv6 のある回線で、Mac の IPv4 / IPv6 アドレスと家庭内LANに届かないことを確認（2026年12月22日）。画面（noVNC）、Chromium、名前付きの箱の再開、`run` / `apply`、vsock を開けないことも確認（2026年12月23日。IPv6 のある回線でも確認）。ビルドには空きが20GBほど要る |
| Windows | まだ。WSL2 の Ubuntu の中から Docker で `sandux` を動かせば、Linux とほぼ同じになる想定。PowerShell から直接は使えない（起動スクリプトが bash のため） |

## 2つのモードと通信ルール

| | 調査（`research`） | 開発（`dev`、既定） |
| --- | --- | --- |
| Web 閲覧 | 自由 | 許可リストの行き先だけ |
| 渡してよいもの | 漏れても困らないものだけ | 非公開のコードも可 |
| 外への通信 | プライベート以外は自由 | 許可リスト付きプロキシ（tinyproxy）経由だけ。AI は DNS も直接引けない |
| 家庭内LAN・Mac 本体 | 遮断 | 遮断 |
| IPv6 | 外へ出さない（`--ipv6` で許可） | 同じ |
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
4. 画面のページ（noVNC）は、AI とは別のユーザーで動かす。Mac のブラウザが開くページなので、AI が差し替えられると、
   ブラウザが許可リストの抜け道になってしまうため。6080 番から返事ができるのもこのユーザーだけにしている
5. vsock（VM とホストの間の通信路）はファイアウォールでは塞げないので、seccomp で止める

塞ぐ宛先: RFC1918、CGNAT（100.64/10）、リンクローカル（169.254/16、クラウドのメタデータを含む）、
ループバック、IPv6 のユニークローカル・リンクローカル・マルチキャストなど。加えて、起動時に Mac / ホスト自身の
IP アドレスと、それと同じネットワークの範囲を集めて塞ぎます。箱が動いている間は、裏で10秒ごとに Mac のネットワークを見て、
別の Wi-Fi などに移ったら自動で合わせ直します（移ってから塞ぐまで、長くて10秒ほどかかります）。

IPv6 では、どちらのモードでも外へ出しません。家庭内LANの機器も IPv6 ではグローバルアドレスを持ち、インターネットの宛先と
見分けにくいためです。ふつうのサイトは IPv4 で見られます。IPv4 のない環境では `--ipv6` を付けると外に出られます（そのときも、
Mac のアドレスを含む /48 は塞ぎます。家庭の回線ならほぼ全体で、来客用 Wi-Fi などの別の区画も入ります）。例外は `/etc/resolv.conf` のネームサーバーへの DNS（53番）だけで、
開発モードではそれもプロキシだけに許します。

## 実測（`sandux test-net`）

Mac（ホスト）側に待ち受けを立てて、次の3つを順に試します。

1. **対照実験**: ファイアウォールなしで、その待ち受けやインターネットに本当に届くか（届かない宛先は試せていない、という意味）
2. **調査モードの箱**: 待ち受け（ゲートウェイと Mac の各 IP）に届かず、インターネットには IP 直指定で届くか
3. **開発モードの箱**: 待ち受けにもインターネットにも直接は届かず、許可リストの行き先だけプロキシを通るか

「接続を拒否された」は相手まで届いた証拠なので、NG として数えます。IPv6 のない回線では IPv6 を実際には試せないので、
塞ぐルールが入っていることだけを確かめます。別の Wi-Fi に移ったときに使う、塞ぐアドレスの入れ替えも試します。

家庭内 LAN の機器も試すには `--lan 192.168.1.1:80` のように足します（ルーターの管理画面など）。
Mac の `localhost` だけで待ち受けているサービスは、そもそも箱から見えないため対照実験ができません。

### 確かめたこと・まだのこと

- 確かめた: Linux（Docker / Podman）は GitHub Actions でビルド・動作確認・遮断の実測。Mac（Apple container）は
  M4 MacBook Air でビルドと遮断の実測（IPv6 を含む）。上の表を参照
- Mac での画面（noVNC）、Chromium、名前付きの箱の再開、`run` / `apply` も M4 MacBook Air で確認（2026年12月23日）。
  IPv6 のある回線で、箱からの IPv6 の通信が断られることと、塞ぐアドレスを入れ替えられることも確認
- Mac での `sandux pull` も M4 MacBook Air で確認（2026年12月23日）
- 画面のコピーと貼り付け（Cmd+C / Cmd+V）は、M4 MacBook Air の Safari で、本物の箱につないで確認（2026年12月24日）。
  変えたときに気づけるよう、GitHub の Mac でも、本物の Safari と Chrome に実際のキーを送って確認
  （`tests/mac/`。箱の代わりに偽の画面サーバーを使う）
- 別のネットワークに移ったときの自動の合わせ直しと、IPv6 で外へ出ないことは、Linux（Docker）の CI で確認（`tests/lan.sh`）
- **まだ**: Mac で、実際に別の Wi-Fi に移ったときの合わせ直し。  M4 Mac での RAM / CPU の測り直し。`container build` でのベースの取り直し

## 安全の境界

隔離で守れるのは **Mac 側だけ**です。箱の中に置いたコードやキーは、AI が悪意のあるページに誘導されると
外へ送られるおそれがあります。盗まれて困るものは中に入れないでください。Claude Code に読ませたコードは、
作業のために Anthropic の API へ送られます。

- この機械の `/etc/hosts` と、`HTTPS_PROXY` などのプロキシの環境変数は箱に渡さない（Podman は既定で渡すので、止めている）
- SSH 鍵・Git の認証・Mac の環境変数は渡さない（渡すのは `ANTHROPIC_API_KEY` か `CLAUDE_CODE_OAUTH_TOKEN` だけ）
- 箱のブラウザでは個人アカウントにログインしない
- イメージは作った時点で止まる。`sandux pull`（か `build --pull`）で定期的に新しくし、名前付きの箱も作り直す
- 調査モードでは、ルーターのインターネット側のアドレスや、クラウドで VM に外から割り当てられた公開 IP（VM 自身には
  見えない）は、ふつうのインターネットの宛先と区別できず、塞げない
- `sandux shell` は、自分の端末を箱の中の tmux につなぐ。箱が端末に送る文字は止められないので、心配なら画面（noVNC）を使う
- `sudo` がないので AI は `apt install` できない。必要なものは `Containerfile` に足して作り直す

## ファイル

```
Containerfile              イメージ（Claude Code 以外）
Containerfile.claude       その上に Claude Code を入れて仕上げる（手元だけで使う）
bin/sandux                 起動用スクリプト（のちに Rust 製 CLI に置き換える予定）
install.sh                 入れる・新しくする（消すのは sandux uninstall）
image/sandux/entrypoint    箱の最初のプロセス（ファイアウォール → プロキシ → 権限を捨てる）
image/sandux/firewall      nftables のルール
image/sandux/session       デスクトップ（Xvnc / openbox / xterm+tmux / noVNC）
image/sandux/nettest       箱の中から遮断を確かめる（sandux-nettest）
image/sandux/prepare       渡されたコピーを広げ、差分の起点を作る
image/sandux/agent-run     sandux run の作業を箱の中で1回動かす
image/sandux/export        箱の中の変更を差分として書き出す
image/sandux/make-seccomp  vsock を止める seccomp フィルターを作る（イメージを作るときに使う）
image/sandux/open-url      箱の中から URL を開くときに通す（Claude のログインは箱で開かない）
image/novnc/               画面（noVNC）に足すコピーと貼り付けのキー
image/etc/                 許可リストと tinyproxy の設定
.github/workflows/         PR の確認（ci.yml）と、イメージの自動ビルド（publish.yml）
tests/smoke.sh             イメージの動作確認（CI）
tests/install.sh           入れる・新しくする・消すの確認（使い捨てのホームで試す）
tests/diff.sh              diff / apply の確認（箱なしで動く）
tests/clipboard.sh         画面のコピーと貼り付けの確認（本物のブラウザで動かす）
tests/mac/run.sh           同じことを Mac の Safari と Chrome で試す（GitHub の Mac 用。Mac のクリップボードを書き換える）
tests/lan.sh               グローバルアドレスを持つ家庭内LANの機器に届かないことの確認（root が要る）
```
