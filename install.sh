#!/bin/bash
# sandux を入れる。新しくするときは sandux update（か、もう一度実行）。消すときは sandux uninstall
#
#   クローンから:            ./install.sh
#   リポジトリの公開後は:    curl -fsSL https://raw.githubusercontent.com/igarinpiano/sandux/main/install.sh | bash
#
# 置くもの（管理者の権限は使わない。シェルの設定も書き換えない）:
#   ~/.local/share/sandux/     本体
#   ~/.local/bin/sandux        呼び出し口（本体へのリンク）
#
# のちに Rust 製の実行ファイルに置き換えるときも、この URL と ~/.local/bin/sandux は変えない。
# 取ってくるもの（fetch）と、本体の中身が変わるだけにする。
#
# macOS 標準の bash 3.2 で動くように書いている。
set -euo pipefail

REPO="igarinpiano/sandux"
APP="${XDG_DATA_HOME:-$HOME/.local/share}/sandux"
BIN="$HOME/.local/bin"
work=""

die() { echo "sandux: $*" >&2; exit 1; }
cleanup() { [ -z "$work" ] || rm -rf "$work"; }

# 本体に要るものだけを $work/app に置き、版（コミット）を VERSION に、どこから入れたかを SOURCE に書く
# （sandux update が、同じところから新しくする）
fetch() {
  local here="" src version="" origin=web f
  # curl | bash のときは、ファイルとして実行されていないので空になる
  [ -z "${BASH_SOURCE[0]:-}" ] || here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  if [ -n "$here" ] && [ -f "$here/bin/sandux" ] && [ -f "$here/Containerfile" ]; then
    src="$here"; origin="$here"
    # safe.directory: 別のユーザーが持っているクローン（共有フォルダなど）でも、版を読めるように
    if version="$(git -c safe.directory='*' -C "$src" rev-parse --short=7 HEAD 2>/dev/null)"; then
      [ -z "$(git -c safe.directory='*' -C "$src" status --porcelain 2>/dev/null)" ] || version="$version-modified"
    fi
  else
    local ref="${SANDUX_REF:-main}"
    case "$ref" in *[!A-Za-z0-9._/-]*|*..*) die "SANDUX_REF が正しくありません: $ref" ;; esac
    echo "sandux: $ref を取ってきます"
    curl -fsSL --proto '=https' -o "$work/src.tgz" "https://github.com/$REPO/archive/$ref.tar.gz" ||
      die "取ってこられませんでした。リポジトリが公開される前は、クローンの中で ./install.sh を実行してください"
    mkdir "$work/src"
    tar -xzf "$work/src.tgz" -C "$work/src" --strip-components=1
    src="$work/src"
    # GitHub が作る tar の先頭には、コミットの番号が入っている
    version="$(gzip -dc "$work/src.tgz" 2>/dev/null | head -c 2048 | LC_ALL=C tr -c '0-9a-z=' '\n' |
      sed -n 's/^comment=\([0-9a-f]\{7\}\).*/\1/p' | head -n 1 || true)"
  fi
  mkdir "$work/app"
  for f in bin image seccomp Containerfile Containerfile.claude .dockerignore README.md; do
    cp -R "$src/$f" "$work/app/"
  done
  [ ! -f "$src/LICENSE" ] || cp "$src/LICENSE" "$work/app/"
  echo "${version:-unknown}" > "$work/app/VERSION"
  echo "$origin" > "$work/app/SOURCE"
  chmod -R u+rwX,go-w "$work/app"
}

next_steps() {
  echo
  case ":$PATH:" in
    *":$BIN:"*) ;;
    *)
      local rc="$HOME/.bashrc"
      case "${SHELL:-}" in */zsh) rc="$HOME/.zshrc" ;; esac
      echo "・$BIN に PATH が通っていません。次を実行して、ターミナルを開き直してください:"
      echo "    echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> $rc" ;;
  esac
  if [ "$(uname -s)" = Darwin ]; then
    if ! command -v container >/dev/null 2>&1; then
      echo "・箱を動かす Apple container が入っていません。次のページの「installer-signed.pkg」を入れてください"
      echo "  （管理者のパスワードが要ります）。入れたら、container system start を実行します:"
      echo "    https://github.com/apple/container/releases/latest"
    fi
  elif ! command -v docker >/dev/null 2>&1 && ! command -v podman >/dev/null 2>&1; then
    echo "・箱を動かす Docker か Podman が入っていません。どちらかを入れてください"
  fi
  echo "・箱のイメージを用意する:  sandux pull   （手元で作るなら sandux build）"
  echo "・箱を開く:                sandux"
  echo "・新しくする:              sandux update"
  echo "・全部消す:                sandux uninstall"
}

main() {
  # sudo で動かすと、ホームの中に root のファイルができて、あとで更新も削除もできなくなる
  [ -z "${SUDO_USER:-}" ] || die "sudo を付けずに実行してください（管理者の権限は要りません）"
  # 同じ名前の、ほかのものを上書きしない
  if [ -e "$BIN/sandux" ] || [ -L "$BIN/sandux" ]; then
    [ "$(readlink "$BIN/sandux" 2>/dev/null || true)" = "$APP/bin/sandux" ] ||
      die "$BIN/sandux に別のものがあります。確かめて、どけてからやり直してください"
  fi
  if [ -e "$APP" ] && [ ! -f "$APP/VERSION" ]; then
    die "$APP に別のものがあります。確かめて、どけてからやり直してください"
  fi

  mkdir -p "$(dirname "$APP")" "$BIN"
  work="$(mktemp -d "$(dirname "$APP")/.sandux-install.XXXXXX")"
  trap cleanup EXIT
  trap 'exit 130' INT TERM HUP
  fetch
  local new old=""
  new="$("$work/app/bin/sandux" version)" || die "取ってきたものが壊れています。前の版はそのまま残っています"
  # そろってから、まとめて入れ替える（途中で止まっても、前の版が使える）
  if [ -d "$APP" ]; then
    old="$(cat "$APP/VERSION")"
    mv "$APP" "$work/old"
  fi
  mv "$work/app" "$APP" || { [ ! -d "$work/old" ] || mv "$work/old" "$APP"; die "$APP に置けませんでした"; }
  ln -sf "$APP/bin/sandux" "$BIN/sandux"

  if [ -z "$old" ]; then echo "$new を入れました（$BIN/sandux）"
  else
    if [ "$new" = "sandux $old" ]; then echo "$new は、もう最新です"
    else echo "$new に新しくしました（前は ${old}）"; fi
    # sandux update は、このあと自分でイメージも新しくする
    [ -z "${SANDUX_UPDATING:-}" ] || return 0
  fi
  next_steps
}

main "$@"   # 最後の行。途中までしか届かなかったときに、中途半端に動かないように
