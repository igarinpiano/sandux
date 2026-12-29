# Sandux

日本語 | [English](README.en.md)

**AI エージェントに「専用のパソコンを1台」渡すための、隔離された Linux の箱です。**

箱の中で Claude Code がコマンドを実行し、ブラウザを操作します。あなたは画面を開いて、見守り、止め、割り込めます。手元のパソコンのファイルは箱から見えず、家のネットワークの機器への通信も塞いでいます。

**Windows、Mac、Linux** で動きます。

![左に端末、右に Chromium が開いた、箱の画面](docs/images/screen.png)

## できること

- **許可を1つずつ押さずに任せる**: 壊れても困らない箱なので、エージェントに自由に作業させられます
- **差分だけ受け取る**: リポジトリの写しを箱に渡し、変更を差分で受け取ります。取り込む前に、気をつけるべき変更を知らせます
- **画面を見ながら使う**: ブラウザで開くだけで、箱の中の端末と Chromium が見えます。日本語も表示できます
- **パソコンのように操作させる**: Claude Code が画面を見て、マウスとキーボードで窓を操作できます。いつでも Stop ボタンで止められます
- **通信を絞る**: 既定では、決めた行き先（GitHub、npm、PyPI、公式ドキュメントなど）にしかつながりません

名前は、Sandbox と Linux を合わせたものです。

## 必要なもの

| 環境 | 必要なもの |
| --- | --- |
| Windows | [WSL](https://learn.microsoft.com/ja-jp/windows/wsl/install) 2.9.3 以降。Ubuntu や Docker は要りません |
| Mac（Apple シリコン、macOS 26 以降） | [Apple container](https://github.com/apple/container)。Docker でも動きます |
| そのほかの Mac（Intel、または macOS 15 以前） | Docker Desktop、OrbStack、Colima のどれか |
| Linux | x86_64 か arm64、Docker か Podman（Podman は root なしでも動きます） |
| 空き容量 | ダウンロードは約 800MB、イメージは約 2.7GB。作業用に、さらに数 GB の余裕を見てください |
| Claude Code を使うとき | Claude のアカウントか、Anthropic の API キー |

## はじめる

**1. 箱を動かすものを入れます。**

- **Windows**: PowerShell で `wsl --update` を実行します。WSL が入っていなければ、代わりに `wsl --install --no-distribution` を実行し、Windows を再起動します。Ubuntu の中で使うこともできます（[やり方](docs/usage.md#windows-で動かす)）
- **Mac（Apple シリコン、macOS 26 以降）**: [Apple container の配布ページ](https://github.com/apple/container/releases/latest)から `installer-signed.pkg` で終わるファイルを入れ、`container system start` を実行します。箱を動かすカーネル（約 700MB）を入れるか `[Y/n]` で聞かれたら、そのまま `Enter` を押してください
- **そのほかの Mac**: Docker Desktop、OrbStack、Colima のどれかを入れて起動し、メモリを 4GB 以上割り当てます
- **Linux**: Docker か Podman を入れます。Docker は、[`sudo` なしで使えるように](https://docs.docker.com/engine/install/linux-postinstall/)しておきます
- **GitHub Codespaces**: 標準の環境には Docker が入っているので、そのまま 2 へ進めます（[画面の開き方と注意点](docs/usage.md#github-codespaces-で動かす)）

**2. Sandux を入れます。** 管理者の権限は要りません。

Mac、Linux、Codespaces では:

```sh
curl -fsSL https://raw.githubusercontent.com/igarinpiano/sandux/main/install.sh | bash
```

[Homebrew](https://brew.sh/ja/) を使っているなら、代わりに `brew install igarinpiano/tap/sandux` でも入ります。

Windows では、PowerShell で（管理者として開かないでください）:

```powershell
irm https://raw.githubusercontent.com/igarinpiano/sandux/main/install.ps1 | iex
```

実行する前に中身を見たいときは、[`install.sh`](install.sh) か [`install.ps1`](install.ps1) を開いてください。入るのは [Releases](https://github.com/igarinpiano/sandux/releases) にある実行ファイル1つです。Mac と Linux で自分でビルドするなら、クローンして `./install.sh` を実行します（Rust が要ります）。

Mac と Linux では、シェルの設定を書き換えません。「is not on your PATH」と出たら、表示された1行を実行して、ターミナルを開き直してください。Windows では、置いた場所を自分の PATH に足します（アンインストールで元に戻ります）。

**3. 箱を開きます。** ここからは、どの環境でも同じです。

```sh
sandux pull      # 箱のイメージを取ってくる（最初の一度だけ）
sandux           # 箱を起動して、画面をブラウザで開く
```

端末に出るパスワードを入れると、箱の画面が出ます。左の端末で `claude` と打てば、Claude Code が始まります。

> **ログインについて**: `claude setup-token` で作ったトークンを `CLAUDE_CODE_OAUTH_TOKEN`（API キーなら `ANTHROPIC_API_KEY`）に設定してから `sandux` を起動すると、ログインなしで使えます。箱の中の AI からも読めるので、専用のものを短い期限で使い、終わったら取り消してください。

## 作業を任せて、差分だけ受け取る

```sh
cd ~/src/myproject                                      # git リポジトリの中で
sandux run "README の誤字を直して、テストを足して"
sandux diff                                             # 変更の一覧と、気をつけること
sandux apply                                            # 確かめてから取り込む（コミットはしない）
```

先に、上の「ログインについて」のトークンか API キーを設定しておきます。

渡すのは**コミット済みの内容の写しだけ**です。`.env` などの未追跡のファイルや、Git の履歴は入りません。時間（既定 60 分）と費用（既定 $5）の上限に届くと止まり、箱は終わったら消えます。

`sandux diff` は、CI の設定、`package.json` や `Makefile`、シンボリックリンク、AI エージェント向けの設定など、取り込むと何かが動くおそれのある変更を知らせます。

## よく使うコマンド

| コマンド | すること |
| --- | --- |
| `sandux` | 使い捨ての箱を開く |
| `sandux start --name lab` | 続きから使える、名前付きの箱を開く |
| `sandux --mode research` | どのサイトも見られる「調査モード」で開く |
| `sandux view` ／ `sandux shell` | 画面を開き直す ／ 端末だけで入る |
| `sandux share --with tailscale` | スマホや別のパソコンから画面を開けるようにする（[Cloudflare なども選べます](docs/usage.md#外から画面を見るsandux-share)） |
| `sandux stop` ／ `sandux list` | 止める ／ 一覧 |
| `sandux update` | Sandux と箱のイメージを新しくする |
| `sandux uninstall --dry-run` | アンインストールで消えるものを見る（何も消さない） |
| `sandux uninstall` | 箱、イメージ、記録、Sandux 自身を全部消す |

画面の中でのコピーは、文字を選んで `Ctrl+Shift+C`、貼り付けは `Ctrl+Shift+V` です（Mac では `Cmd+C` / `Cmd+V`）。くわしくは [使い方](docs/usage.md) か `sandux help` を見てください。

## 守れるもの、守れないもの

| 守れる | 守れない |
| --- | --- |
| 手元のパソコンのファイル、SSH 鍵、Git の認証 | **箱の中に入れたコードやキー** |
| 手元のパソコンで動いているサービス、家や会社の LAN の機器 | 許可した行き先へのデータの持ち出し |
| クラウドのメタデータ | 取り込んだ差分に、ふつうのコードとして紛れた変更 |

箱の中の AI が悪意のあるページや文書に誘導されると、箱の中のものは外に送られるおそれがあります。**盗まれて困るものは、箱に入れないでください。** また、Claude Code が読んだコードは、作業のために Anthropic に送られます。

しくみと限界は [安全のしくみ](docs/security.md) に書いています。遮断が効いているかは、`sandux test-net` で自分の環境で確かめられます。

## いまの状態

個人が開発している、早い段階のソフトウェアです。使い方や保存の形式は、これから変わることがあります。

不具合や提案は [Issues](https://github.com/igarinpiano/sandux/issues) へ、**脆弱性は公開の Issue に書かず**、[SECURITY.md](SECURITY.md) の方法で知らせてください。開発の始め方は [開発](docs/development.md) にあります。

## ライセンス

[Apache License 2.0](LICENSE) です。Copyright 2026 Igarin

含まれるほかのソフトウェアについては [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) を見てください。Claude Code は配布物に含まれず、`sandux pull` のときに手元で npm から入ります。利用には Anthropic の規約が適用されます。

Sandux は個人のプロジェクトで、Anthropic、Apple、Docker とは関係ありません。
