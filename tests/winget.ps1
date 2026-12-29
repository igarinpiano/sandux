# Installs, updates and removes sandux with winget, from manifests that are only there for this test. Needs an administrator (to
# allow manifests from this machine), Git Bash and Python.
#   pwsh tests\winget.ps1 FOLDER      the folder with the zip and .sha256 that cli/package.sh made
# Prints the results as "OK/NG ..." lines. Exits with 1 if there is any NG
param([Parameter(Mandatory)][string]$Folder)
$ErrorActionPreference = 'Continue'; $PSNativeCommandUseErrorActionPreference = $false
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$script:fails = 0; $script:out = ''
function Check($what, $ok) { if ($ok) { Write-Host "OK    $what" } else { Write-Host "NG    $what"; $script:fails++; Write-Host ($script:out -replace '(?m)^', '      ') } }
function Winget { $script:out = (winget @args --disable-interactivity 2>&1 | Where-Object { $_ -match '\w' } | Out-String); $LASTEXITCODE -eq 0 }
$here = Split-Path $PSScriptRoot; $files = (Resolve-Path $Folder).Path; $port = 8123
$t = Join-Path ([IO.Path]::GetTempPath()) "sandux winget $PID"; New-Item -ItemType Directory $t | Out-Null
$bash = Join-Path (Split-Path (Split-Path (Get-Command git).Source)) 'bin\bash.exe'
$env:SANDUX_URL = "http://127.0.0.1:$port"
function Make($version) { & $bash "$here/packaging/make.sh".Replace('\', '/') $version test $files.Replace('\', '/') "$t\$version".Replace('\', '/'); "$t\$version\winget" }
function Installed { @(winget list --id Igarin.Sandux --exact --disable-interactivity | Select-String 'Igarin\.Sandux').Line }
Write-Host "### $([Environment]::OSVersion.VersionString), winget $(winget --version)"
winget settings --enable LocalManifestFiles | Out-Null
$server = Start-Process -PassThru -WindowStyle Hidden python -ArgumentList '-m', 'http.server', $port, '--bind', '127.0.0.1', '--directory', "`"$files`""
try {
  $old = Make 2026.1.2.930; $new = Make 2026.1.2.1512
  Check 'winget likes how the manifests are written' (Winget validate --manifest $old)
  Check 'it installs' (Winget install --manifest $old --accept-package-agreements --accept-source-agreements)
  Check 'it says what to do next' ($out -match 'sandux pull')
  # A terminal opened from now on finds it by its name
  $env:PATH = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
  $S = (Get-Command sandux -ErrorAction SilentlyContinue).Source
  $script:out = sandux version 2>&1 | Out-String; Check "it runs by its name ($S)" ($out -match '^sandux [0-9a-f]{7}')
  $script:out = sandux update 2>&1 | Out-String; Check 'sandux update says how' ($LASTEXITCODE -ne 0 -and $out -match 'winget upgrade Igarin\.Sandux')
  Check 'winget updates it' ((Winget upgrade --manifest $new --accept-package-agreements --accept-source-agreements) -and (Installed) -match '2026\.1\.2\.1512')
  $env:LOCALAPPDATA, $real = "$t\data", $env:LOCALAPPDATA
  $script:out = sandux uninstall --yes 2>&1 | Out-String; $env:LOCALAPPDATA = $real
  Check 'sandux uninstall keeps the program, and says how to remove it' ($out -match 'winget uninstall Igarin\.Sandux' -and (sandux version) -match '^sandux ')
  Check 'winget removes it' ((Winget uninstall --id Igarin.Sandux --exact) -and -not (Installed) -and -not (Get-Command sandux -ErrorAction SilentlyContinue))
} finally {
  if (Installed) { winget uninstall --id Igarin.Sandux --exact --disable-interactivity | Out-Null }
  Stop-Process $server; Remove-Item -LiteralPath $t -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "== NG: $fails"
exit [int]($fails -gt 0)
