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
sandux allow lab example.com # 動いている箱の許可リストに足す（下の「つながる行き先を足す」）
sandux cp ./report.md lab:   # 箱にファイルを入れる・取り出す（下の「ファイルをやり取りする」）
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
- 画面は `127.0.0.1` だけで開き、起動ごとに作るパスワードが要ります（`~/.local/state/sandux/<箱>/vnc-password`。Windows での場所は[下の表](#何がどこに置かれるか)）
- AI の作業に割り込むときは、先に箱の端末で `Esc` を押して Claude Code を止めてください
- 箱の時刻は、手元のパソコンのタイムゾーンに合わせます
- 箱の中に `sudo` はありません。道具を足したいときは、[`Containerfile`](../Containerfile) に書いて `sandux build` で作り直します

## つながる行き先を足す（`allow` / `blocked`）

開発モードの箱は、許可リストにある行き先にしかつながりません。足りないものは、箱を動かしたまま足せます。

```sh
sandux blocked lab                    # 箱がつなごうとして断られた行き先の一覧
sandux allow lab example.com          # 足す（すぐ効く）。.example.com と書くとサブドメインも
sandux allow lab --remove example.com # 外す
sandux allow lab                      # 足したものの一覧
```

- 動いている箱が1つだけなら、箱の名前（`lab`）は省けます
- 名前付きの箱では、止めて再開しても残ります。最初から Sandux に入っている行き先は外せません
- **足した行き先へは、箱の中のデータも送れます。** 箱の Claude は、必要な行き先があれば名前と理由を伝えて頼むように教えられていますが、悪意のあるページに誘導されて頼むこともあります。知らない行き先は、足す前に確かめてください
- `sandux run` では、作業中に断られた行き先が最後に出ます。次は `sandux run --allow example.com ...` で足してください
- 変更できるのは手元の `sandux` だけです。箱の中の AI には変えられません

## ファイルをやり取りする（`cp`）

```sh
sandux cp ~/src/myproject lab:      # 箱の /work/myproject に入れる
sandux cp a.png b.png lab:images/   # 箱の /work/images/ に入れる
sandux cp lab:report.md .           # 箱の /work/report.md を取り出す
sandux cp :report.md .              # 動いている箱が1つだけなら、名前を省ける
```

- 使い捨ての箱でも使えます。箱の名前は `sandux list` で分かります
- フォルダは丸ごとコピーします。`.env` や `.git` も入るので、キーなどが入ったときは知らせます。コミットした内容だけを渡して差分を受け取るなら、`sandux run` が向いています
- 箱にも手元にも、同じ名前のものがあれば止まります。`--force` で置き換えますが、手元の**フォルダ**は置き換えません
- 取り出すときは、外を指すリンクなどを取り除き、気をつけるべきファイル（スクリプトや設定など）を知らせます。中身は AI が作ったものなので、使う前に確かめてください。一度に 4GB までです

箱のブラウザでも、ふつうに使えます。

- ファイルを開く画面では、左の「work」を押すと、`sandux cp` で入れたものが出ます。選んだら「Open」を押します
- 自分でダウンロードしたものは、箱の `~/Downloads` に入ります。取り出すときは `sandux cp :/home/agent/Downloads/名前 .` です（ブラウザの表示では、違う名前に見えることがあります）
- Claude がブラウザを操作している最中に押すと、開く画面が出ないことがあります。少し待って、もう一度押してください
- 拡張機能は、そのままでは入りません（使い捨ての状態で開いているため、ストアのボタンが灰色になります）。入れるときは、箱の端末でブラウザを次のように開き直してください。入れたものやログインは、その箱に残ります。ストアにつながるのは、ふつうは research モードだけです

  ```sh
  playwright-cli close; playwright-cli open --persistent https://chromewebstore.google.com/
  ```

  拡張機能や、箱のブラウザでログインしたサイトは、箱の中の AI も使えます。Claude in Chrome は claude.ai へのログインが要るので、箱には向きません。Claude Code は、拡張機能なしでこのブラウザを操作できます

## 箱に入っているもの

Node.js、Python（`venv` と `pip`）、C / C++ のコンパイラ、Git、`gh`、`vim`、`nano`、Chromium が入っています。ほかの言語は [mise](https://mise.jdx.dev/) で入れます（Claude に頼めば入れてくれます）。

```sh
mise use -g rust go java        # 例。バージョンは go@1.25 のように書く
```

開発モードのままで、Python・Rust・Go・Java（Gradle / Maven）・Ruby・Deno・Bun・.NET を入れて、パッケージを取り、動かすところまで確かめています（Zig は入れるところまで）。PHP など、ほかのものは `sandux allow` で行き先を足す必要があるかもしれません。React や Next.js、TypeScript、Docker などの公式文書も読めます（一覧は[許可リスト](../image/etc/allowlist-dev.txt)）。

`git commit` は設定なしで動きます（名前は `sandux agent`。自分の名前にするなら `git config --global user.name` などで設定してください）。`ssh` はありません。`git@github.com:` の URL は、自動で HTTPS に読み替えます。

## コピーと貼り付け

画面の中では、文字をドラッグして選び、次のキーを押します。箱の端末でも Chromium でも使えます。

| | コピー | 貼り付け |
| --- | --- | --- |
| Windows、Linux | `Ctrl+Shift+C` | `Ctrl+Shift+V` |
| Mac | `Cmd+C` | `Cmd+V` |

端末では、マウスを離すと選んだ色が消えますが、選べています。**選んだだけではコピーされない**ので、続けてコピーのキーを押してください。

クリップボードの自動の同期はしません。箱に渡るのは貼り付けのキーを押したとき、書き換わるのはコピーのキーを押したときだけです。箱からコピーした文字には、AI が仕込んだものが混ざることもあります。手元のターミナルに貼る前に、中身を確かめてください。

## Claude Code のログイン

`CLAUDE_CODE_OAUTH_TOKEN`（`claude setup-token` で作る）か `ANTHROPIC_API_KEY` を設定してから箱を起動すると、その値だけを箱に渡し、ログインなしで使えます。箱の中の AI からも読めるので、**専用のものを、短い期限と低い予算で**使い、終わったら取り消してください。イメージには入りません。

渡していないときは、箱の端末に URL が出たら、`c` を押してから[コピーのキー](#コピーと貼り付け)を押し、**手元のブラウザ**で開きます。出てきたコードは、箱の端末に貼り付けます。箱のブラウザでログインすると、その状態を箱の中の AI も使えてしまうので、箱の中では開かないようにしています。

## GitHub を使う（`gh`）

GitHub の公式コマンド `gh` が入っています。ログインはしていないので、使うときは自分で渡します。

**箱の中の AI も、同じ権限で GitHub を操作できるようになります。** 全リポジトリに届くログインではなく、[対象のリポジトリと権限を絞ったトークン](https://github.com/settings/personal-access-tokens/new)を短い期限で作り、箱の端末で次のように渡して、終わったら取り消してください。

```sh
gh auth login --with-token      # トークンを貼り付けて、Enter、Ctrl+D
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

## Claude Code に画面を操作させる

箱の Claude Code は、画面を見て、マウスとキーボードで窓を操作できます。設定は要りません。箱の端末で `claude` を起動し、「画面を見て」「ブラウザのメニューから〇〇を開いて」のように頼んでください。`sandux run` の作業でも使えます。

- **ウェブページの操作は、これまでどおり Playwright が主役です**（速くて確実なため）。画面の操作は、それではできないこと（ブラウザ自身のメニューやダイアログ、ほかのプログラム、見た目の確認）に使うよう伝えてあります
- **いつでも止められます。** Claude が画面を使っている間は、タスクバーの右に「Claude is using the desktop」と赤い「Stop」が出ます。押すと、Claude Code の作業を止め（端末で `Esc` を押すのと同じ）、画面の操作も禁じます。もう一度使わせるときは、同じところに出る「Allow again」を押してください
- `sandux run` の作業中に Stop を押したときは、画面の操作だけが止まります。作業そのものを止めるには、`sandux run` を動かしている端末で `Ctrl-C` を押します
- Claude Code が動いている端末には、文字を打ち込みません（自分への質問に、うっかり自分で答えないように）
- 画面を見るだけなら確認なしで動きます。クリックや入力は、Claude Code の許可の設定に従います
- 日本語などは貼り付けで入力するので、箱の中のクリップボードが書き換わります（手元のクリップボードには影響しません）
- 画面を1回見るごとに、約1,200トークンかかります
- 画面に出ている文章にだまされて、頼んでいない操作をするおそれがあります。箱のブラウザで、個人のアカウントにログインしないでください

しくみは、箱に入れた小さな MCP サーバー（[`desktop`](../image/sandux/desktop)）です。Claude Code の公式のパソコン操作（computer use）は、CLI では macOS でしか使えないため、代わりに用意しています。使わないときは、箱の端末で `claude mcp remove desktop` を実行してください。

## 作業を任せる（`run` / `diff` / `apply`）

```sh
cd ~/src/myproject                       # git リポジトリの中で
export CLAUDE_CODE_OAUTH_TOKEN=...       # または ANTHROPIC_API_KEY
sandux run "README の誤字を直して、テストを足して"
sandux diff                              # Claude の最後の返事、差分の一覧、注意点
sandux apply                             # 確かめてから取り込む（コミットはしない）
```

1. **コミット済みの内容だけ**を新しい使い捨ての箱にコピーします（`git archive HEAD`）。`.git` や、`.env` などの未追跡・未コミットのファイルは入りません（`.env` をコミットしていれば入ります）
2. 箱の中で Claude Code が作業します（画面の tmux の「run」ウィンドウ。`sandux view` で見られます）
3. 終わるか、時間の上限（既定 60 分、`--timeout`）か費用の上限（既定 $5、`--budget`）に届いたら止め、**最初との差分だけ**を受け取って箱を消します。新しいファイル・削除・実行権限・シンボリックリンク・バイナリも差分に入ります。`Ctrl-C` や端末の切断で止めたときも、そこまでの差分を受け取ってから箱を消します（もう一度 `Ctrl-C` で受け取らずに消す）
4. `sandux diff` で、取り込む前に気をつけるものを知らせます：シンボリックリンク（指す先も）、実行ファイル、バイナリ、サブモジュール、`.github/` などサーバーで動くもの、`package.json` や `Makefile`、ロックファイルなどビルドで動くもの、`.envrc`・`mise.toml`・`.vscode/` などフォルダを開くと読まれる設定、`.claude/`・`CLAUDE.md`・`.mcp.json` など手元の AI エージェントが読むもの、シェルスクリプト、文字の並びを変えて見た目をごまかせる文字の入ったファイル。`.npmrc` などを消したときも知らせます。一覧は、元のコミットの写しに差分を実際に当てて作ります
5. `sandux apply` は `git apply` で取り込むだけです。`npm install`、ビルド、テストは自動では実行しません。元のコミットに当てて中身を確かめられない差分（作業フォルダの外や `.git`、未追跡のファイルを触るものなど）は取り込みません

注意点が出ないことは、安全の保証ではありません。ふつうのソースコードに紛れた変更は、差分を読んで確かめてください。

- 差分に入れるものではないファイル（スクリーンショットやレポートなど）は、箱の `~/out` に置けば、`runs/<日時>/out/` に受け取ります。Claude にもそう伝えてあります
- `sandux diff` と `sandux apply` は、今いるリポジトリのいちばん新しい記録を使います（なければ、全体でいちばん新しいもの）。`sandux runs` で記録の一覧（リポジトリ、取り込み済みかどうか）を見て、`sandux runs rm <日時>` で消せます
- `--budget` は、箱の中の Claude Code が自分で守る上限です。箱に渡したキーは AI も読めるので、確実に止めたいときは、Anthropic の管理画面でそのキー自体に上限を付けてください
- `.gitignore` に当たる新しいファイル（`node_modules/` など）は差分に入りません。あったときは `sandux diff` に名前だけ出ます
- 改行の変換（`.gitattributes` の `text` や `eol`）は箱の中では行わず、コミットされたままの内容を渡します。Git LFS のファイルは、中身ではなくポインターになります
- Claude Code の許可の扱いは、既定で `auto` です（`--permission-mode` で変えられます）
- 受け取ったものは `~/.local/state/sandux/runs/<日時>/` に残ります（`changes.patch`、最後の返事 `answer.txt`、`log.txt`、生のログ `stream.jsonl`）。一覧は `sandux runs`。箱の中身は信用できないので、受け取る量に上限があります（差分 256MB、ログはそれぞれ最後の 32MB）。生のログには、端末を操る文字が残っていることがあります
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

| | 使うもの |
| --- | --- |
| Mac（Apple シリコン、macOS 26 以降） | Apple container。入っていなければ Docker か Podman |
| そのほかの Mac | Docker（Docker Desktop、OrbStack、Colima）か Podman |
| Windows | WSL に付いてくる `wslc`。入っていなければ Docker か Podman |
| Linux、WSL の Ubuntu の中 | Docker か Podman |

自動で選びます。決めたいときは、環境変数 `SANDUX_BACKEND` に `apple`、`wslc`、`docker`、`podman` のどれかを設定してください。

Mac の Docker は、専用の仮想マシンの中で動きます。箱が使える CPU とメモリは、その仮想マシンの大きさまでです。Colima の既定（CPU 2、メモリ 2GB）では足りないので、`colima start --cpu 4 --memory 6` のように増やしてください。

## Windows で動かす

箱は、WSL に付いてくる `wslc`（WSL 2.9.3 から）で動きます。Ubuntu も Docker も要りません。

```powershell
wsl --update                       # WSL が入っているとき
wsl --install --no-distribution    # 入っていないとき（このあと Windows を再起動する）
irm https://raw.githubusercontent.com/igarinpiano/sandux/main/install.ps1 | iex
```

- **管理者として開いた PowerShell では使わないでください。** `wslc` は、管理者が作ったものを別にしまいます。片方で作った箱は、もう片方からは見えません
- 箱全体で使えるメモリは、パソコンのメモリの半分までです。変えるには `%LOCALAPPDATA%\wslc\settings.yaml` に書きます（[書き方](https://learn.microsoft.com/windows/wsl/wsl-container-settings)）
- PowerShell の窓を閉じても、箱は動き続けます。Windows を再起動すると止まりますが、名前付きの箱なら `sandux start --name lab` で続きから使えます
- 箱を止めたあと、`wslc` が答えなくなることがあります。`sandux` は2分待って `wslc does not answer` と表示します。続くときは、Windows を再起動してください。1つの箱でいろいろな操作をしたあとに、試験で起きました。Windows が仮想マシンを終わらせられずに止まっていて、`sandux` の側からは戻せません（[よく似た報告](https://github.com/microsoft/WSL/issues/42254)）
- `sandux run` には Git が要ります（`winget install Git.Git`）
- `sandux cp` で箱から取り出すとき、Windows で使えない名前のファイル（`a:b` など）があると、断ります。Windows の設定でシンボリックリンクを作れないときは、リンクだけを取り除いて、知らせます
- 箱に入れるファイルは、`#!` で始まるものだけが実行できる形になります（Windows には、実行できるかどうかの印がないため）
- 箱からは、Windows 本体と家庭内 LAN に届きません。`sandux test-net` を動かすと、Windows のファイアウォールの確認が出ることがあります。どちらを選んでも結果は変わりません
- `SANDUX_BACKEND=docker` にすると Docker Desktop も選べますが、Windows では確かめていません

### WSL の Ubuntu の中で使う

ふだん Ubuntu の中で作業しているなら、その中でも使えます。Docker を入れて、自分で使えるようにします。

```sh
sudo apt update && sudo apt install -y docker.io docker-buildx
sudo usermod -aG docker "$USER"      # このあと、PowerShell で wsl --shutdown を実行して、開き直す
curl -fsSL https://raw.githubusercontent.com/igarinpiano/sandux/main/install.sh | bash
```

- 画面は Windows のブラウザで開きます
- Ubuntu の窓を全部閉じると、WSL がしばらくして止まり、箱も一緒に止まります。長い作業の間は、窓を1つ開いておいてください
- コードは Ubuntu の中（`~/src` など）に置くほうが、`/mnt/c` より速く、改行の違いにも悩まされません
- 箱からは、Windows 本体と家庭内 LAN にも届きません

## GitHub Codespaces で動かす

ブラウザだけで試せます。標準の環境には Docker が入っているので、そのまま `install.sh` を実行してください（リポジトリに独自の `devcontainer.json` があるときは、Docker を使えるようにしておきます）。

- 画面は、端末に出る `screen:` のアドレスを、`Ctrl`（Mac では `Cmd`）を押しながらクリックして開きます。`127.0.0.1` のアドレスですが、Codespaces が自分専用のアドレス（`https://…-6080.app.github.dev/…`）に転送します
- 転送したポートは **「Private」のまま**使ってください。「Public」にすると、アドレスを知っている人は誰でも、箱のパスワード画面まで来られます
- 箱からは、codespace の中のファイルも `GITHUB_TOKEN` も見えません
- 既定では、30分操作がないと codespace ごと止まり、箱も止まります。長く使うなら `sandux start --name lab` のように名前を付け、[設定](https://github.com/settings/codespaces)で時間を延ばしてください（最長4時間）

箱の画面と操作、通信の遮断（`sandux test-net`）は、実際の Codespaces で確かめています。

## 外から画面を見る（`sandux share`）

箱の画面は、ふだんは箱を動かしているパソコンからしか開けません。`sandux share` を使うと、スマホや別のパソコンからも、どこにいても開けます。

```sh
sandux share --with tailscale                            # 自分の端末だけに見せる
sandux share --with cloudflare --mail me@example.com     # 決めたメールアドレスの人だけに見せる
```

出てきたアドレスを、見たい端末で開くだけです。画面は、sandux が作る**長い合言葉**を入れるまで開きません（アドレスの `#` より後ろに入っているので、そのまま開けば入力は要りません）。`Ctrl-C` を押すか、箱を止めるか、24 時間たつと閉じます。

**合言葉を知っている人は、箱の中を自由に操作できます。** アドレスごと、ほかの人の目に触れる場所に貼らないでください。

### 何を通すかを選ぶ

| 使うもの | 打つもの | 向いているとき |
| --- | --- | --- |
| [Tailscale](https://tailscale.com/)（個人は無料） | `--with tailscale` | **いちばんのおすすめ。** 自分の Tailscale に入れた端末からしか届かない。見る端末にも Tailscale が要る |
| [Cloudflare](https://developers.cloudflare.com/tunnel/get-started/quick-tunnels/)（アカウント不要、無料） | `--with cloudflare --mail 自分のアドレス` | 見る端末に何も入れたくないとき。開くと、メールに届く番号も聞かれる。アドレスは毎回変わる |
| [ngrok](https://ngrok.com/)（登録が要る。無料の枠あり） | `--with ngrok` | すでに使っているとき |
| そのほかの中継コマンド | `--with 'コマンド {port}'` | `{port}` が、つなぐ先のポートに変わる。コマンドの表示はそのまま出るので、そこに書いてあるアドレスを開く |
| 自分のドメイン、リバースプロキシ、NAS など | `--port 7000 --url https://box.example.com` | 自分のサーバーやトンネルから `http://127.0.0.1:7000` につなぐ（下の例） |
| 自分の VPN（WireGuard など） | `--port 7000 --listen 10.8.0.2` | その VPN でのこのパソコンのアドレスで待つ。VPN の中なら `https` でなくてもよい |
| SSH だけ | 要らない | [サーバーで動かす](#サーバーvpsで動かす)ときの転送と同じ |

`--with` に書いたものは、あらかじめ自分で入れて、ログインしておきます。sandux は、見つけたアドレスを表示し、終わるときに一緒に止めます。

### 自分のドメインやリバースプロキシを使う

WebSocket を通せるものなら、何でも使えます。

```
# Caddy（Caddyfile）
box.example.com {
    reverse_proxy 127.0.0.1:7000
}
```

```nginx
# nginx
location / {
    proxy_pass http://127.0.0.1:7000;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_read_timeout 1h;
}
```

Cloudflare に自分のドメインがあるなら、名前付きのトンネルも使えます（`sandux share --with 'cloudflared tunnel run --url http://127.0.0.1:{port} 名前' --url https://box.example.com`）。アドレスが変わらず、[Cloudflare Access](https://developers.cloudflare.com/cloudflare-one/) で、Google アカウントなどでのログインも足せます。

### 気をつけること

- 中継するサービスによっては、流れる画面と入力の中身が、そのサービスから見えます（Cloudflare や ngrok は、いったん暗号を解いて中継します）。Tailscale と SSH では見えません
- 本物で確かめたのは Cloudflare（Linux と Windows）だけです。Tailscale と ngrok は、決まった形の表示を受け取れるところまで確かめています
- 無料の中継には、画面を見るには遅すぎるものがあります。[localhost.run](https://localhost.run/) の無料枠では、通信が絞られて画面が開きませんでした（2026年12月）
- 会社の回線やパソコンでは、外への中継が禁じられていることがあります
- スマホでは、横向きにすると見やすくなります。文字は、左のつまみから出るキーボードのボタンで打てます

## サーバー（VPS）で動かす

長い作業を任せるなら、蓋を閉じると止まるノートパソコンより、サーバーが向いています。

- 画面は VPS の `127.0.0.1` だけで公開されます（インターネットには出しません）。手元から SSH の転送で開きます。

  ```sh
  ssh user@vps 'SANDUX_NO_OPEN=1 .local/bin/sandux start'   # 画面のポート（例 6080）とパスワードが出る
  ssh -N -L 6080:127.0.0.1:6080 user@vps                         # 開いたままにする
  ```

  そのまま、手元のブラウザで `http://127.0.0.1:6080/vnc.html?autoconnect=1&resize=scale` を開きます。

- 端末だけでよければ `ssh -t user@vps '.local/bin/sandux shell'` で tmux に入れます。SSH を切っても作業は続きます。
- VPS 自身のアドレス（公開 IP を含む）は起動時に集めて、箱から届かないようにします。クラウドのメタデータ（169.254.169.254 や Azure の 168.63.129.16）も塞ぎます。
- 箱は VPS の上で動くので、VPS のファイルや SSH 鍵は渡しません（渡すのは Claude のキーかトークンだけ）。

## 何がどこに置かれるか

| 置くもの | Mac、Linux | Windows | `sandux uninstall` で |
| --- | --- | --- | --- |
| 本体 | `~/.local/share/sandux/` | `%LOCALAPPDATA%\Programs\sandux\` | 消える |
| 呼び出し口 | `~/.local/bin/sandux`（本体へのリンク） | 自分の PATH に、本体の `bin` を足す | 消える |
| 箱の記録、パスワード、`run` で受け取った差分 | `~/.local/state/sandux/` | `%LOCALAPPDATA%\sandux\` | 消える |
| 箱とイメージ | Apple container / Docker / Podman の中 | `wslc` の中 | Sandux のものだけ消える |
| 箱を動かすもの（Apple container、WSL など） | 自分で入れる | 自分で入れる | 残る |

Homebrew で入れた場合、本体は Homebrew が置いた場所にあります。新しくするのは、ふつうに `sandux update` で構いません（中で `brew upgrade` を動かします）。`sandux uninstall` は箱とイメージと記録だけを消すので、本体はそのあと `brew uninstall sandux` で消してください。

消したあとに残るのは、自分で通した PATH の設定と、イメージを作ったときの一時的な控え（Docker のビルドキャッシュなど。ほかの用途のものと区別できないので触りません）です。
