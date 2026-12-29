#!/bin/bash
# Writes what Homebrew and winget need to install a release, from the checksums of its files:
#   packaging/make.sh VERSION TAG FOLDER_WITH_SHA256_FILES OUT
#     OUT/sandux.rb                the formula for Homebrew (goes into the tap)
#     OUT/winget/*.yaml            the manifests for winget (go into microsoft/winget-pkgs)
#   VERSION has to grow with every release, unlike the tag, which ends in a commit: 2026.12.29.1512
# SANDUX_URL takes the place of https://github.com/igarinpiano/sandux/releases/download/TAG (for tests)
# Leaves out what there is no checksum for (tests have the files for one system only)
set -euo pipefail
[ $# = 4 ] || { sed -n '2,8p' "$0"; exit 2; }
version="$1" tag="$2" sums="$3" out="$4"
[[ "$version" =~ ^[0-9]+(\.[0-9]+)+$ ]] || { echo "make.sh: bad version: $version" >&2; exit 2; }
url="${SANDUX_URL:-https://github.com/igarinpiano/sandux/releases/download/$tag}"
sum() { [ ! -f "$sums/$1.sha256" ] || cut -c1-64 "$sums/$1.sha256"; }
mkdir -p "$out"

# ---------------------------------------------------------------- Homebrew
systems() {  # systems SYSTEM CPU:FILE... : where the files for a system are, and their checksums
  local system="$1" cpu; shift
  [ -n "$(for cpu; do sum "${cpu#*:}"; done)" ] || return 0
  printf '\n  on_%s do\n' "$system"
  for cpu; do
    [ -n "$(sum "${cpu#*:}")" ] || continue
    printf '    on_%s do\n      url "%s"\n      sha256 "%s"\n    end\n' "${cpu%%:*}" "$url/${cpu#*:}" "$(sum "${cpu#*:}")"
  done
  printf '  end\n'
}
{
  cat <<E2
class Sandux < Formula
  desc "Isolated Linux boxes for AI agents"
  homepage "https://github.com/igarinpiano/sandux"
  version "$version"
  license "Apache-2.0"
E2
  systems macos arm:sandux-macos.tar.gz intel:sandux-macos.tar.gz
  systems linux arm:sandux-linux-aarch64.tar.gz intel:sandux-linux-x86_64.tar.gz
  cat <<'E2'

  def install
    bin.install "sandux"
    prefix.install Dir["LICENSE*"], "NOTICE"
  end

  def caveats
    <<~EOS
      Boxes run with Apple container, Docker or Podman, which you install yourself:
        https://github.com/igarinpiano/sandux#readme
      Then get the box image with: sandux pull

      brew uninstall leaves boxes and images. To delete those too, run this first: sandux uninstall
    EOS
  end

  test do
    assert_match(/^sandux \h{7}/, shell_output("#{bin}/sandux version"))
  end
end
E2
} > "$out/sandux.rb"

# ---------------------------------------------------------------- winget
if [ -n "$(sum sandux-windows-x86_64.zip)" ]; then
  mkdir -p "$out/winget"
  manifest() {  # manifest KIND FILE : the rest comes from standard input
    { echo "# yaml-language-server: \$schema=https://aka.ms/winget-manifest.$1.1.28.0.schema.json"
      echo; echo "PackageIdentifier: Igarin.Sandux"; echo "PackageVersion: $version"; cat
      echo "ManifestType: $1"; echo "ManifestVersion: 1.28.0"; } > "$out/winget/$2"
  }
  manifest version Igarin.Sandux.yaml <<< "DefaultLocale: en-US"
  manifest installer Igarin.Sandux.installer.yaml <<E2
InstallerType: zip
NestedInstallerType: portable
NestedInstallerFiles:
- RelativeFilePath: sandux-windows-x86_64\\sandux.exe
  PortableCommandAlias: sandux
UpgradeBehavior: install
Commands:
- sandux
Installers:
- Architecture: x64
  InstallerUrl: $url/sandux-windows-x86_64.zip
  InstallerSha256: $(sum sandux-windows-x86_64.zip | tr a-f A-F)
E2
  manifest defaultLocale Igarin.Sandux.locale.en-US.yaml <<E2
PackageLocale: en-US
Publisher: Igarin
PublisherUrl: https://github.com/igarinpiano
PublisherSupportUrl: https://github.com/igarinpiano/sandux/issues
PackageName: Sandux
PackageUrl: https://github.com/igarinpiano/sandux
License: Apache-2.0
LicenseUrl: https://github.com/igarinpiano/sandux/blob/main/LICENSE
Copyright: Copyright 2026 Igarin
ShortDescription: Isolated Linux boxes for AI agents
Description: |-
  Gives an AI agent a Linux computer of its own: Claude Code runs commands and drives a real browser in a box that cannot see the
  files on your computer or reach the devices on your network. You watch its screen, stop it, or step in.
  Needs WSL 2.9.3 or later (neither Ubuntu nor Docker). After installing, run: sandux pull
Moniker: sandux
Tags:
- agent
- ai
- claude
- sandbox
ReleaseNotesUrl: https://github.com/igarinpiano/sandux/releases/tag/$tag
InstallationNotes: Run "sandux pull" to get the box image. Boxes need WSL 2.9.3 or later (wsl --update).
E2
fi
