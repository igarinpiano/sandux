# Installs sandux on Windows. To update: sandux update (or run this again). To remove: sandux uninstall
#
#   irm https://raw.githubusercontent.com/igarinpiano/sandux/main/install.ps1 | iex
#
# It gets the executable from https://github.com/igarinpiano/sandux/releases ($env:SANDUX_REF = '20270101-0123abc' for that one
# instead of the latest).
#
# What it puts where (no admin rights):
#   %LOCALAPPDATA%\Programs\sandux\     sandux itself
#   your PATH                           the folder bin in there, so that you can type sandux anywhere
#
# Written to work with the PowerShell 5.1 that is part of Windows. All of it is in a block, so that nothing runs if only part of
# this file arrived, and nothing of it is left in your session.
& {
  $ErrorActionPreference = 'Stop'
  $ProgressPreference = 'SilentlyContinue'      # showing it makes downloads many times slower
  $repo = 'igarinpiano/sandux'
  $name = 'sandux-windows-x86_64'
  $app = Join-Path $env:LOCALAPPDATA 'Programs\sandux'
  $bin = Join-Path $app 'bin'

  if ($env:OS -ne 'Windows_NT') { throw 'sandux: this is for Windows. Elsewhere, use install.sh' }
  if (-not [Environment]::Is64BitOperatingSystem) { throw 'sandux: there is no sandux for 32-bit Windows' }
  # Do not overwrite something else with the same name
  if ((Test-Path -LiteralPath $app) -and -not (Test-Path -LiteralPath "$app\VERSION")) {
    throw "sandux: $app is something else. Look at it, move it away, and try again"
  }
  if ($env:SANDUX_REF) {
    if ($env:SANDUX_REF -notmatch '^[A-Za-z0-9_-][A-Za-z0-9._-]*$' -or $env:SANDUX_REF.Contains('..')) {
      throw "sandux: bad SANDUX_REF: $env:SANDUX_REF"
    }
    $from = "https://github.com/$repo/releases/download/$env:SANDUX_REF"
    Write-Host "sandux: downloading $env:SANDUX_REF"
  } else {
    $from = "https://github.com/$repo/releases/latest/download"
    Write-Host 'sandux: downloading the latest release'
  }

  $work = Join-Path $env:LOCALAPPDATA ('Programs\.sandux-install.' + [IO.Path]::GetRandomFileName())
  New-Item -ItemType Directory -Path $work | Out-Null
  try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    try {
      foreach ($file in "$name.zip", "$name.zip.sha256") { Invoke-WebRequest -UseBasicParsing -Uri "$from/$file" -OutFile "$work\$file" }
    } catch { throw "sandux: could not download it. Check the network and try again ($($_.Exception.Message))" }
    $wanted = ((Get-Content -Raw -LiteralPath "$work\$name.zip.sha256") -split '\s+')[0]
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath "$work\$name.zip").Hash -ne $wanted) {
      throw 'sandux: what was downloaded is broken. Nothing was changed; try again'
    }
    Expand-Archive -LiteralPath "$work\$name.zip" -DestinationPath $work
    $new = "$work\$name"
    $version = & "$new\sandux.exe" version
    if ($LASTEXITCODE -or $version -notmatch '^sandux \S+$') {
      throw 'sandux: what was downloaded does not run on this system. Nothing was changed'
    }

    $old = if (Test-Path -LiteralPath "$app\VERSION") { "sandux $((Get-Content -Raw -LiteralPath "$app\VERSION").Trim())" }
    New-Item -ItemType Directory -Force -Path $bin | Out-Null
    # Windows does not let a program that is running be overwritten or deleted (sandux update, or one that watches the network for a
    # box), but it can be renamed. Those left from before go now, if they have ended
    Get-ChildItem -LiteralPath $bin -Filter 'old-*' | Remove-Item -Force -ErrorAction SilentlyContinue
    $aside = "$bin\old-$([IO.Path]::GetRandomFileName()).exe"
    if (Test-Path -LiteralPath "$bin\sandux.exe") { Move-Item -LiteralPath "$bin\sandux.exe" -Destination $aside }
    try { Move-Item -LiteralPath "$new\sandux.exe" -Destination "$bin\sandux.exe" }
    catch {
      if (Test-Path -LiteralPath $aside) { Move-Item -LiteralPath $aside -Destination "$bin\sandux.exe" }
      throw "sandux: could not write to $bin ($($_.Exception.Message))"
    }
    Remove-Item -LiteralPath $aside -Force -ErrorAction SilentlyContinue
    Get-ChildItem -LiteralPath $new | Move-Item -Destination $app -Force
    [IO.File]::WriteAllText("$app\SOURCE", "web`n")
    [IO.File]::WriteAllText("$app\VERSION", $version.Substring(7) + "`n")
  } finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }

  # The PATH as it is written down, with %NAMES% in it left alone
  $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
  $path = [string]$key.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
  $added = $path -split ';' -notcontains $bin
  if ($added) {
    $kind = if ($key.GetValueNames() -contains 'Path') { $key.GetValueKind('Path') } else { 'ExpandString' }
    $key.SetValue('Path', ((@($path -split ';' | Where-Object { $_ }) + $bin) -join ';'), $kind)
    [Environment]::SetEnvironmentVariable('SANDUX_DIR', $null, 'User')      # tells other programs that it changed
  }
  $key.Close()
  if ($env:PATH -split ';' -notcontains $bin) { $env:PATH += ";$bin" }        # for this window

  if (-not $old) { Write-Host "Installed $version ($bin\sandux.exe)" }
  else {
    if ($version -eq $old) { Write-Host "$version is already up to date" } else { Write-Host "Updated to $version (was $($old.Substring(7)))" }
    # sandux update goes on to update the image by itself
    if ($env:SANDUX_UPDATING) { return }
  }
  Write-Host ''
  if ($added) { Write-Host "- Added $bin to your PATH. (Terminals that are open already do not know it yet, except for this one)" }
  if (-not (Get-Command wslc.exe -ErrorAction SilentlyContinue) -and -not (Test-Path -LiteralPath "$env:ProgramFiles\WSL\wslc.exe")) {
    Write-Host '- wslc, which runs the boxes, is not there. It comes with WSL 2.9.3 or later. Run this, and restart Windows if it says so:'
    Write-Host '    wsl --update                         (if WSL is installed)'
    Write-Host '    wsl --install --no-distribution      (if it is not)'
  }
  Write-Host '- Get the box image:    sandux pull   (or make it here: sandux build)'
  Write-Host '- Open a box:           sandux'
  Write-Host '- Update:               sandux update'
  Write-Host '- Delete everything:    sandux uninstall'
}
