# 使い方

コマンドの一覧は `sandux help` でも見られます。

## 箱を開く

```sh
sandux                       # 使い捨ての箱。止めると消える
sandux start --name lab      # 名前付きの箱。止めても残り、次は続きから
sandux --mode research       # 調査モード（どのサイトも見られる）
sandux --allow example.com   # 開発モードの許可リストに足す（先頭に . を付けるとサブドメインも）
sandux view                  # 画面の URL とパスワードをもう一度出して、開く
sandux shell                 # 箱の端末（tmux）に入る
sandux logs                  # 起動ログ
sandux stop                  # 止める
sandux reset lab             # 名前付きの箱を消して、初期化する
sandux list                  # 一覧
```

- 名前付きの箱のモードは、最初に起動したときのまま変わりません。違う `--mode` を付けて再開しようとすると断ります
- 箱に渡したキー（`ANTHROPIC_API_KEY` など）も、作ったときのままです。手元で替えたら `sandux reset 名前` で作り直してください（違うキーのまま再開すると知らせます）
- `tmp-` で始まる名前は使い捨ての箱用なので、使えません
- 上限の既定は CPU 4、メモリ 6G です（`--cpus` / `--memory`）。Docker ではプロセス数も 2048 に制限します
- 端末は画面の左半分、ブラウザは右半分に開きます。タイトルバーのダブルクリックで、全画面と元の大きさを切り替えられます
- 最小化した窓は、画面の下のタスクバーから戻せます。ブラウザを閉じたときは、左下の「Browser」で開き直せます（ログインなどの状態は残ります）。端末は、閉じても `exit` しても自動で開き直します。箱を止めるのは `sandux stop` です
- 画面は `127.0.0.1` だけで開き、起動ごとに作るパスワードが要ります（`~/.local/state/sandux/<箱>/vnc-password`）
- AI の作業に割り込むときは、先に箱の端末で `Esc` を押して Claude Code を止めてください
- 箱の中に `sudo` はありません。道具を足したいときは、[`Containerfile`](../Containerfile) に書いて `sandux build` で作り直します

## コピーと貼り付け

画面の中では、文字をドラッグして選んで `Cmd+C`、貼り付けは `Cmd+V` です（Mac 以外は `Ctrl+Shift+C` / `Ctrl+Shift+V`）。箱の端末でも Chromium でも使えます。端末では、マウスを離すと選んだ色が消えますが、選べています。**選んだだけではコピーされない**ので、続けて `Cmd+C` を押してください。

クリップボードの自動の同期はしません。箱に渡るのは `Cmd+V` を押したとき、書き換わるのは `Cmd+C` を押したときだけです。箱からコピーした文字には、AI が仕込んだものが混ざることもあります。手元のターミナルに貼る前に、中身を確かめてください。

## Claude Code のログイン

`CLAUDE_CODE_OAUTH_TOKEN`（`claude setup-token` で作る）か `ANTHROPIC_API_KEY` を設定してから箱を起動すると、その値だけを箱に渡し、ログインなしで使えます。箱の中の AI からも読めるので、**専用のものを、短い期限と低い予算で**使い、終わったら取り消してください。イメージには入りません。

渡していないときは、箱の端末に出る URL を `c` → `Cmd+C` でコピーして**手元のブラウザ**で開き、出てきたコードを `Cmd+V` で貼ります。箱のブラウザでログインすると、その状態を箱の中の AI も使えてしまうので、箱の中では開かないようにしています。

## GitHub を使う（`gh`）

GitHub の公式コマンド `gh` が入っています。ログインはしていないので、使うときは自分で渡します。

**箱の中の AI も、同じ権限で GitHub を操作できるようになります。** 全リポジトリに届くログインではなく、[対象のリポジトリと権限を絞ったトークン](https://github.com/settings/personal-access-tokens/new)を短い期限で作り、箱の端末で次のように渡して、終わったら取り消してください。

```sh
gh auth login --with-token      # トークンを Cmd+V で貼り、Enter、Ctrl+D
gh auth setup-git               # git push などでも、同じトークンを使う
```

GitHub のログイン画面は、箱のブラウザでは開かないようにしています（ログインした状態を、箱の中の AI が使えてしまうため）。

## Claude Code に箱を任せる

箱の端末で、次のどちらかで起動すると、いちいち確認されずに作業が進みます。

```sh
claude --permission-mode auto            # 危なそうな操作は、別の AI が見て止める（使えるモデルなどに条件がある）
claude --dangerously-skip-permissions    # ほとんど確認しない。箱の中だけで使う
```

- 初めての確認画面では「No, exit」が選ばれています。`↓` を押してから `Enter` で進みます
- ブラウザの使い方（Playwright CLI のスキル）は、箱に最初から入っています。「ブラウザで開いて、動きを確かめて」のように頼めます。このスキルを使っている間、`playwright-cli` のコマンドは確認なしで動きます
- 画面全体をマウスで操作する機能（computer use）は、Claude Code の CLI では macOS 専用なので、箱の中では使えません
- 確認なしで動かすと、箱の中のもの（コード、Claude のログイン情報、箱のブラウザのログイン）は、悪意のあるページやコードを通じて持ち出されるおそれがあります。調査モード（`--mode research`）は送り先を制限しないので、特に気をつけてください。Claude Code の公式の説明: [許可のモード](https://code.claude.com/docs/en/permission-modes)、[コンテナで使うときの注意](https://code.claude.com/docs/en/devcontainer)

## 作業を任せる（`run` / `diff` / `apply`）

```sh
cd ~/src/myproject                       # git リポジトリの中で
export CLAUDE_CODE_OAUTH_TOKEN=...       # または ANTHROPIC_API_KEY
sandux run "README の誤字を直して、テストを足して"
sandux diff                              # 受け取った差分の一覧と注意点
sandux apply                             # 確かめてから取り込む（コミットはしない）
```

1. **コミット済みの内容だけ**を新しい使い捨ての箱にコピーします（`git archive HEAD`）。`.git` や、`.env` などの未追跡・未コミットのファイルは入りません（`.env` をコミットしていれば入ります）
2. 箱の中で Claude Code が作業します（画面の tmux の「run」ウィンドウ。`sandux view` で見られます）
3. 終わるか、時間の上限（既定 60 分、`--timeout`）か費用の上限（既定 $5、`--budget`）に届いたら止め、**最初との差分だけ**を受け取って箱を消します。新しいファイル・削除・実行権限・シンボリックリンク・バイナリも差分に入ります。`Ctrl-C` や端末の切断で止めたときも、そこまでの差分を受け取ってから箱を消します（もう一度 `Ctrl-C` で受け取らずに消す）
4. `sandux diff` で、取り込む前に気をつけるものを知らせます：シンボリックリンク（指す先も）、実行ファイル、バイナリ、サブモジュール、`.github/` などサーバーで動くもの、`package.json` や `Makefile`、ロックファイルなどビルドで動くもの、`.envrc`・`mise.toml`・`.vscode/` などフォルダを開くと読まれる設定、`.claude/`・`CLAUDE.md`・`.mcp.json` など手元の AI エージェントが読むもの、シェルスクリプト、文字の並びを変えて見た目をごまかせる文字の入ったファイル。`.npmrc` などを消したときも知らせます。一覧は、元のコミットの写しに差分を実際に当てて作ります
5. `sandux apply` は `git apply` で取り込むだけです。`npm install`、ビルド、テストは自動では実行しません。元のコミットに当てて中身を確かめられない差分（作業フォルダの外や `.git`、未追跡のファイルを触るものなど）は取り込みません

注意点が出ないことは、安全の保証ではありません。ふつうのソースコードに紛れた変更は、差分を読んで確かめてください。

- `--budget` は、箱の中の Claude Code が自分で守る上限です。箱に渡したキーは AI も読めるので、確実に止めたいときは、Anthropic の管理画面でそのキー自体に上限を付けてください
- `.gitignore` に当たる新しいファイル（`node_modules/` など）は差分に入りません。あったときは `sandux diff` に名前だけ出ます
- 改行の変換（`.gitattributes` の `text` や `eol`）は箱の中では行わず、コミットされたままの内容を渡します。Git LFS のファイルは、中身ではなくポインターになります
- Claude Code の許可の扱いは、既定で `auto` です（`--permission-mode` で変えられます）
- 受け取ったものは `~/.local/state/sandux/runs/<日時>/` に残ります（`changes.patch`、`log.txt`、生のログ `stream.jsonl`）。一覧は `sandux runs`。箱の中身は信用できないので、受け取る量に上限があります（差分 256MB、ログはそれぞれ最後の 32MB）。生のログには、端末を操る文字が残っていることがあります
- `--command 'CMD'` で、Claude Code の代わりにシェルのコマンドを実行できます（試験用）
- `--keep` を付けると、終わっても箱を消さずに残します

## 新しくする

```sh
sandux update                    # Sandux と箱のイメージを新しくする
sandux pull 20261224-39aa096     # イメージだけ、前の版に戻す
```

- `sandux update` は、入れたときと同じところから新しくします。`curl` で入れたなら GitHub から取ってきて、クローンから入れたならそのクローンを `git pull` して入れ直します（クローンに手元の変更があって進められないときは、何も変えずに止まります）
- 名前付きの箱は前のイメージのままです。必要なものを取り出してから、`sandux reset 名前` で作り直してください
- イメージの版の一覧は、[パッケージのページ](https://github.com/igarinpiano/sandux/pkgs/container/sandux)で見られます

## イメージを手元で作る

```sh
sandux build            # 取ってくる代わりに、手元で作る（数分。Mac では空きが 20GB ほど要る）
sandux build --pull     # 土台も道具も、新しく取り直して作る
```

`--pull` を付けないと、前に作ったときの Chromium などが再利用されます。土台の Debian だけはダイジェストで固定しています。npm から入れる道具は、公開から3日たった版に限ります（乗っ取られた版は、数日で見つかって消されることが多いため）。入っている版は、箱の中の `/etc/sandux/versions` で分かります。

## 箱を動かすものを選ぶ

| | Mac | Linux |
| --- | --- | --- |
| 使うもの | Apple container | Docker か Podman |

自動で選びます。決めたいときは `SANDUX_BACKEND=apple`、`docker`、`podman` のどれかを設定してください。

## サーバー（VPS）で動かす

長い作業を任せるなら、蓋を閉じると止まるノートパソコンより、サーバーが向いています。

- 画面は VPS の `127.0.0.1` だけで公開されます（インターネットには出しません）。手元から SSH の転送で開きます。

  ```sh
  ssh user@vps 'SANDUX_NO_OPEN=1 .local/bin/sandux start'   # 画面のポート（例 6080）とパスワードが出る
  ssh -N -L 6080:127.0.0.1:6080 user@vps                         # 開いたままにする
  open 'http://127.0.0.1:6080/vnc.html?autoconnect=1&resize=scale'
  ```

- 端末だけでよければ `ssh -t user@vps '.local/bin/sandux shell'` で tmux に入れます。SSH を切っても作業は続きます。
- VPS 自身のアドレス（公開 IP を含む）は起動時に集めて、箱から届かないようにします。クラウドのメタデータ（169.254.169.254 や Azure の 168.63.129.16）も塞ぎます。
- 箱は VPS の上で動くので、VPS のファイルや SSH 鍵は渡しません（渡すのは Claude のキーかトークンだけ）。

## 何がどこに置かれるか

| 置くもの | 場所 | `sandux uninstall` で |
| --- | --- | --- |
| 本体 | `~/.local/share/sandux/` | 消える |
| 呼び出し口（本体へのリンク） | `~/.local/bin/sandux` | 消える |
| 箱の記録、パスワード、`run` で受け取った差分 | `~/.local/state/sandux/` | 消える |
| 箱とイメージ | Apple container / Docker / Podman の中 | Sandux のものだけ消える |
| 箱を動かすもの（Apple container など） | 自分で入れる | 残る。消し方を表示する |

消したあとに残るのは、自分で通した PATH の設定と、イメージを作ったときの一時的な控え（Docker のビルドキャッシュなど。ほかの用途のものと区別できないので触りません）です。
