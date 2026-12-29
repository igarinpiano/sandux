# Tests of install.ps1, sandux update and sandux uninstall on Windows. Fakes the downloads. Works with PowerShell 5.1 and later.
#   powershell -ExecutionPolicy Bypass -File tests\install.ps1 PACKAGE.zip     (cli/package.sh makes it, with its .sha256)
#     -Uninstall    really runs sandux uninstall at the end: deletes ALL boxes and images of sandux
# Uses a folder of its own instead of %LOCALAPPDATA%, but the real PATH of the user (and puts it back).
# Prints the results as "OK/NG ..." lines. Exits with 1 if there is any NG
param([Parameter(Mandatory)][string]$Package, [switch]$Uninstall)
$ErrorActionPreference = 'Continue'
$script:fails = 0; $complete = $false; $script:out = ''
function Check($what, $ok) { if ($ok) { Write-Host "OK    $what" } else { Write-Host "NG    $what"; $script:fails++; Write-Host ($script:out -replace '(?m)^', '      ') } }
$here = Split-Path $PSScriptRoot; $install = "$here\install.ps1"
$env:SANDUX_TEST_PACKAGE = (Resolve-Path $Package).Path
$t = Join-Path ([IO.Path]::GetTempPath()) "sandux install $PID"; New-Item -ItemType Directory "$t\Programs" | Out-Null
$real = $env:LOCALAPPDATA; $env:LOCALAPPDATA = $t
$app = "$t\Programs\sandux"; $bin = "$app\bin"; $exe = "$bin\sandux.exe"
$key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
function UserPath { [string]$key.GetValue('Path', '', 'DoNotExpandEnvironmentNames') }
$path = UserPath; $kind = if ($path) { $key.GetValueKind('Path') } else { 'ExpandString' }
$key.SetValue('Path', "%SystemRoot%\test;$path", 'ExpandString'); $before = UserPath

# Takes the place of the real one (functions come first): the package here for the downloads, and notes the addresses
$fake = @'
function Invoke-WebRequest { param([switch]$UseBasicParsing, $Uri, $OutFile)
  Add-Content "$env:LOCALAPPDATA\asked" $Uri
  if ($env:SANDUX_TEST_FAIL -eq 'network') { throw 'no network' }
  if ($Uri -like '*.sha256') { Copy-Item "$env:SANDUX_TEST_PACKAGE.sha256" $OutFile } else { Copy-Item $env:SANDUX_TEST_PACKAGE $OutFile }
  if ($env:SANDUX_TEST_FAIL -eq 'broken' -and $Uri -notlike '*.sha256') { Add-Content $OutFile 'x' }
}

'@
# In a PowerShell of the same kind, like irm ... | iex
$program = (Get-Process -Id $PID).Path
function Install {
  [IO.File]::WriteAllText("$t\run.ps1", $fake + [IO.File]::ReadAllText($install))
  $script:out = & $program -NoProfile -Command "Get-Content -Raw '$t\run.ps1' | iex" 2>&1 | Out-String
  $LASTEXITCODE -eq 0
}
function Version { (& $exe version) -join '' }
Write-Host "### $([Environment]::OSVersion.VersionString), PowerShell $($PSVersionTable.PSVersion)"
try {
  Check 'it installs' (Install)
  $released = Version; Check "it runs ($released)" ($released -match '^sandux [0-9a-f]{7}')
  Check 'it says so' ($out -match [regex]::Escape("Installed $released"))
  Check 'only from GitHub over https' (@(Get-Content "$t\asked" | Where-Object { $_ -notlike 'https://github.com/igarinpiano/sandux/releases/latest/download/sandux-windows-x86_64.zip*' }).Count -eq 0)
  $files = (Get-ChildItem -Recurse -File $app | ForEach-Object { $_.FullName.Substring($app.Length + 1) } | Sort-Object) -join ' '
  Check "only the executable and the licences are installed ($files)" ($files -eq 'bin\sandux.exe LICENSE LICENSES-crates.txt LICENSES-rust.html NOTICE SOURCE VERSION')
  Check 'no working files are left' (@(Get-ChildItem -Force "$t\Programs").Count -eq 1)
  Check 'it is on the PATH, and the rest of that is as it was' ((UserPath) -eq "$($before.TrimEnd(';'));$bin")
  Check 'installing the same again says so' ((Install) -and $out -match 'already up to date')
  Check 'and it is on the PATH only once' (@((UserPath) -split ';' | Where-Object { $_ -eq $bin }).Count -eq 1)
  $env:SANDUX_REF = '20270101-0123abc'; Install | Out-Null; $env:SANDUX_REF = $null
  Check 'an older one, if asked to' ((Get-Content "$t\asked")[-1] -eq 'https://github.com/igarinpiano/sandux/releases/download/20270101-0123abc/sandux-windows-x86_64.zip.sha256')
  $env:SANDUX_REF = '../../evil'; Check 'but nothing odd' (-not (Install) -and $out -match 'bad SANDUX_REF'); $env:SANDUX_REF = $null

  Write-Host '### When something goes wrong'
  Set-Content "$app\VERSION" '0000000'
  foreach ($what in 'network', 'broken') {
    $env:SANDUX_TEST_FAIL = $what; $ok = Install; $env:SANDUX_TEST_FAIL = $null
    Check "$what`: it says so, and the old version stays" (-not $ok -and $out -match 'could not download|is broken' -and (Version) -eq 'sandux 0000000' -and @(Get-ChildItem -Force "$t\Programs").Count -eq 1)
  }

  Write-Host '### sandux update'
  # Stands for the curl that is part of Windows (programs next to sandux.exe come first)
  $cs = 'using System; using System.IO; class P { static int Main(string[] a) { File.Copy(Environment.GetEnvironmentVariable("SANDUX_TEST_SCRIPT"), a[Array.IndexOf(a, "-o") + 1]); return a[a.Length - 1] == "https://raw.githubusercontent.com/igarinpiano/sandux/main/install.ps1" ? 0 : 1; } }'
  [IO.File]::WriteAllText("$t\curl.cs", $cs)
  & "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo "/out:$bin\curl.exe" "$t\curl.cs"
  $env:SANDUX_TEST_SCRIPT = "$t\run.ps1"
  # Another sandux that is running (it asks whether to delete everything, and gets no answer)
  $busy = Start-Process -PassThru -WindowStyle Hidden -FilePath $exe -ArgumentList 'uninstall'; Start-Sleep 5
  Check 'one is running meanwhile' (-not $busy.HasExited)
  $env:SANDUX_BACKEND = 'none'      # so that it does not go on to pull the image
  $script:out = & $exe update 2>&1 | Out-String; $env:SANDUX_BACKEND = $null
  Check 'it updates itself, while it runs' ((Version) -eq $released -and $out -match "Updated to $released \(was 0000000\)")
  Check 'then it goes on with the image' ($out -match "unknown SANDUX_BACKEND 'none'")
  Stop-Process $busy; Start-Sleep 1; Install | Out-Null
  Check 'the old ones are deleted when they have ended' (@(Get-ChildItem "$bin\old-*").Count -eq 0)
  Remove-Item "$bin\curl.exe"

  if ($Uninstall) {
    Write-Host '### sandux uninstall'
    New-Item -ItemType Directory "$t\sandux\runs\x" -Force | Out-Null
    $script:out = & $exe uninstall --dry-run 2>&1 | Out-String; Check '--dry-run lists it all, and deletes nothing' ($out -match [regex]::Escape($app) -and $out -match 'image +sandux:latest' -and (Test-Path $exe))
    Write-Host ($out -replace '(?m)^', '      ')
    $script:out = & $exe uninstall --yes 2>&1 | Out-String; $code = $LASTEXITCODE
    Check 'it deletes sandux and its records' ($code -eq 0 -and -not (Test-Path $app) -and -not (Test-Path "$t\sandux"))
    Check 'the PATH is as it was' ((UserPath) -eq $before.TrimEnd(';'))
    $script:out = wslc image list --format json | Out-String; Check 'the images are gone' ($out -notmatch 'sandux')
    foreach ($i in 1..20) { $left = @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'sandux-*'); if (-not $left) { break }; Start-Sleep 1 }
    $script:out = $left | Out-String; Check 'and nothing is left in the temporary folder' (-not $left)
  }
  $complete = $true
} catch { $script:out = "$_ $($_.ScriptStackTrace)" } finally {
  if ($path) { $key.SetValue('Path', $path, $kind) } else { $key.DeleteValue('Path', $false) }
  $env:LOCALAPPDATA = $real
  Remove-Item -LiteralPath $t -Recurse -Force -ErrorAction SilentlyContinue
}
Check 'the test got to its end' $complete
Write-Host "== NG: $fails"
exit [int]($fails -gt 0)
