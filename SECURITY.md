# 脆弱性の報告

**公開の Issue や PR には書かないでください。**

このリポジトリの [Security タブの「Report a vulnerability」](https://github.com/igarinpiano/sandux/security/advisories/new) から、
非公開で知らせてください。個人で開発しているので、返事に数日かかることがあります。

## 知らせてほしいもの

- 箱の中から、手元のパソコンのファイルや、箱に渡していない情報を読める
- 箱の中から、手元のパソコンや LAN の機器、クラウドのメタデータに届く
- 開発モードで、許可リストにない行き先と通信できる
- `sandux diff` の注意をすり抜けて、取り込むと何かが動く変更を入れられる
- 箱の中から、手元のパソコンの端末やブラウザを操れる
- API キーやトークンが、意図しない場所に残る

版（`sandux version`）、環境（Mac / Linux、Apple container / Docker / Podman）、再現のしかたを書いてもらえると助かります。
報告に、本物のキーやトークンを入れないでください。

## 対象になる版

最新の `main` と、そこから作ったイメージ（`ghcr.io/igarinpiano/sandux:latest`）だけです。

## すでに分かっている限界

[安全のしくみ](docs/security.md) の「何を守るか、守れないか」に書いています。たとえば、箱の中に入れたキーを、AI が許可済みの行き先へ
送ることは防げません。

*To report a vulnerability, please use GitHub's private "Report a vulnerability" form linked above. English is welcome.*
