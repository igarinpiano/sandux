# The basics on Windows, with wslc: a box starts, can be used, and is cut off. (What basic.sh does elsewhere, and what is
# different on Windows.) Needs an image (sandux pull or build). Takes about 4 minutes.
#   pwsh tests\windows.ps1 [-Sandux PATH] [-Part All|Stop|Rest] [-NoNet] [-Browser]
#     -Part      Stop: only up to where a box that was used a lot is stopped, the virtual machine of wslc ends, and the box resumes.
#                Rest: everything but the end of that machine (for a wslc that is set to keep it). Together they are All
#     -NoNet     without sandux test-net at the end
#     -Browser   also checks that the screen opens in Edge (closes all windows of Edge before)
# Prints the results as "OK/NG ..." lines. Exits with 1 if there is any NG
param([string]$Sandux = "$PSScriptRoot\..\cli\target\release\sandux.exe", [ValidateSet('All', 'Stop', 'Rest')][string]$Part = 'All', [switch]$NoNet, [switch]$Browser)
$ErrorActionPreference = 'Continue'; $PSNativeCommandUseErrorActionPreference = $false
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$S = (Resolve-Path $Sandux).Path
$env:SANDUX_NO_OPEN = '1'; $env:SANDUX_BACKEND = 'wslc'
$script:fails = 0; $complete = $false; $script:out = ''
function Show($text) { ($text -replace '(?m)^password:.*', 'password: (hidden)' -split "`r?`n" | Where-Object { $_ } | Select-Object -Last 16 | ForEach-Object { "      $_" }) -join "`n" | Write-Host }
function Check($what, $ok) { if ($ok) { Write-Host "OK    $what" } else { Write-Host "NG    $what"; $script:fails++; Show $script:out } }
# Runs sandux, keeps what it says in $out, and returns whether it succeeded. (A program that it leaves running in the background
# must not hold the pipe open, or this would not come back)
function Run { $script:out = & $S @args 2>&1 | Out-String; $LASTEXITCODE -eq 0 }
# Runs a command in the box like the AI would: under the same restrictions (agent() in cli/src/engine.rs)
$drop = '/usr/bin/setpriv', '--reuid=agent', '--regid=agent', '--init-groups', '--inh-caps=-all', '--ambient-caps=-all', '--bounding-set=-all', '--no-new-privs', '--seccomp-filter', '/etc/sandux/no-vsock.bpf', '--'
function Ex { wslc exec --user root $box /usr/bin/env HOME=/home/agent USER=agent LOGNAME=agent @drop @args 2>&1 | Out-String }
# Runs a program in a window of its own, which closes when it is done. (Start-Process -Wait would also wait for all programs that it
# started, and one of sandux's goes on for as long as the box does)
function Window($file, $arguments) { (Start-Process -PassThru -FilePath $file -ArgumentList $arguments).WaitForExit(180000) }
function Reach($site) { (Ex curl -s -o /dev/null --max-time 20 -w '%{http_connect}' "https://$site/").Trim() }
function Boxes { @(& $S list | ForEach-Object { ($_ -split ' ')[0] } | Sort-Object) -join ' ' }

$name = "win$PID"; $box = "sandux-$name"; $others = Boxes
$t = Join-Path ([IO.Path]::GetTempPath()) "sandux test $PID"; New-Item -ItemType Directory $t | Out-Null
Write-Host "### $([Environment]::OSVersion.VersionString), $(wslc version), PowerShell $($PSVersionTable.PSVersion)"
try {
  # A wslc that never answers: sandux list has to say so, after two minutes. Meanwhile the other tests go on
  if ($Part -ne 'Stop') {
    $stuck = New-Item -ItemType Directory "$t\stuck"
    powershell.exe -NoProfile -Command "Add-Type -TypeDefinition 'class P { static void Main() { System.Threading.Thread.Sleep(900000); } }' -OutputType ConsoleApplication -OutputAssembly '$stuck\wslc.exe'"
    $path = $env:PATH; $env:PATH = "$stuck;$path"
    $list = Start-Process -PassThru -WindowStyle Hidden $S 'list' -RedirectStandardError "$stuck\says"; $null = $list.Handle; $env:PATH = $path
  }

  Write-Host '### A box'
  Check 'it starts' (Run start --name $name); Show $out
  $url = if ($out -match '(?m)^screen: *([^?\r\n]*)') { $Matches[1] }
  Check "its screen answers at $url" ((Invoke-WebRequest -UseBasicParsing -TimeoutSec 10 $url).Content -match 'noVNC')
  $script:out = & $S list | Out-String; Check 'list shows it as running' ($out -match "(?m)^$box .*running")
  Check "the time zone is the one of Windows" ((Ex date +%z).Trim() -eq (Get-Date -Format 'zzz').Replace(':', ''))
  # Every process but the ones that this test starts: no way back to any rights, and the filter in place (Docker's own is the first)
  $script:out = wslc exec --user root $box sh -c 'self=$$; for p in /proc/[0-9]*; do [ "${p#/proc/}" = $self ] || awk "/^Name/ {n = \$2} /^PPid/ {pp = \$2} /^NoNewPrivs/ {a = \$2} /^CapBnd/ {b = \$2} /^Seccomp_filters/ {c = \$2} END {if (n && pp != $self && !(a == 1 && b == \"0000000000000000\" && c >= 2)) print n, a, b, c}" $p/status 2>/dev/null; done' | Out-String
  Check 'nothing in it has any rights left' (-not $out.Trim())
  $script:out = Ex timeout 240 playwright-cli open https://github.com/; Check 'its browser opens a page' ($out -match 'Page Title')
  $script:out = Ex sh -c 'ps -eo args= | grep -m1 "[/]usr/lib/chromium/chromium "'; Check 'with its own sandbox on' ($out -match 'chromium' -and $out -notmatch '--no-sandbox')
  $shell = Start-Process -PassThru -FilePath $S -ArgumentList 'shell', $name
  $n = 0; foreach ($i in 1..15) { Start-Sleep 1; $n = @((Ex tmux list-clients -t main) -split "`n" | Where-Object { $_ -match 'attached' }).Count; if ($n -ge 2) { break } }
  $script:out = Ex tmux list-clients -t main; Check 'shell shows the terminal' ($n -ge 2)
  Ex tmux detach-client -s main | Out-Null; Check 'and ends with it' ($shell.WaitForExit(15000))

  Write-Host '### Files'
  New-Item -ItemType Directory "$t\in" | Out-Null; [IO.File]::WriteAllText("$t\in\a 日本.sh", "#!/bin/sh`necho hi`n"); 'x' | Set-Content "$t\in\b.txt"
  Check 'cp copies a folder into the box' (Run cp "$t\in" "${name}:"); $script:out = Ex sh -c 'ls -lA /work/in; "/work/in/a 日本.sh"'
  Check 'scripts can be run there, and nothing was added' ($out -match '(?m)^hi' -and $out -match '(?m)^-rw-r--r--.* b\.txt' -and $out -notmatch 'total 0' -and ($out -split "`n" | Where-Object { $_ -match '^-' }).Count -eq 2)
  Ex sh -c 'cd /work/in; echo two >> b.txt; ln -s b.txt l; ln -s /etc/passwd bad' | Out-Null
  Check 'and back' (Run cp "${name}:in" "$t\back"); Check 'links that lead out are left out' ($out -match 'bad -> /etc/passwd' -and -not (Test-Path "$t\back\bad"))
  Check 'with what was changed' ((Get-Content "$t\back\b.txt") -contains 'two'); Check 'its path is shown in the usual form' ($out -match [regex]::Escape("$t\back") -and $out -notmatch '\\\\\?\\')
  Ex sh -c 'mkdir /work/odd; echo x > "/work/odd/a:b"' | Out-Null
  Check 'a name that Windows cannot have is refused' (-not (Run cp "${name}:odd" "$t\odd") -and $out -match 'Windows cannot have' -and -not (Test-Path "$t\odd"))

  Write-Host '### The allowlist'
  Check 'a host that is not on the list is refused' ((Reach example.com) -eq '403')
  Check 'blocked lists it' ((Run blocked $name) -and $out -match '(?m)  example\.com\s*$')
  Check 'allow lets it through' ((Run allow $name example.com) -and (Reach example.com) -eq '200')

  Write-Host '### Stop and resume'
  Check 'it stops' (Run stop $name)
  # With nothing left to run, wslc ends its virtual machine after 30 seconds, as it does when a box is resumed on another day.
  # Now and then it does not get to the end of that, and then never answers again (docs/development.md). All below would wait for it
  if ($Part -ne 'Rest') {
    foreach ($i in 1..90) { $on = Get-Process vmmemwslc* -ErrorAction SilentlyContinue; if (-not $on) { break }; Start-Sleep 1 }
    $script:out = "$on"; Check "the virtual machine of wslc ends ($i s)" (-not $on)
    if ($on) { throw 'the tests end here, because wslc is stuck' }
  }
  # From a window of its own, which closes when it is done. The box has to go on without it
  $ended = Window $S 'start', '--name', $name; Start-Sleep 45
  $script:out = & $S list | Out-String; Check 'the box resumes, and goes on when the window is closed' ($ended -and $out -match "(?m)^$box .*running")
  Check 'the files are still there' ((Ex ls /work/in) -match 'b\.txt'); Check 'and the allowlist' ((Reach example.com) -eq '200')
  Check 'reset deletes it' ((Run reset $name) -and (Boxes) -eq $others -and -not (Test-Path "$env:LOCALAPPDATA\sandux\$box"))

  if ($Part -ne 'Stop') {
    Write-Host '### run, diff, apply'
    git init -q "$t\repo"; [IO.File]::WriteAllText("$t\repo\a.txt", "old`n"); git -C "$t\repo" add a.txt
    git -C "$t\repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm init
    # What an AI could try with the rights that wslc needs at the start: all of it has to fail
    $try = 'unshare -Ur true && echo namespaces > ~/out/r.txt; unshare -Urm --propagation unchanged sh -c "mount -t tmpfs x /mnt" 2>> ~/out/r.txt && echo MOUNTED >> ~/out/r.txt; echo new > a.txt; echo x > b.sh'
    Check 'run ends well' (Run run --repo "$t\repo" --timeout 3 --command $try); $id = if ($out -match '(?m)^run: ([0-9-]+) ') { $Matches[1] }
    Check 'it warns about the script' ($out -match 'shell script: b\.sh')
    $script:out = Get-Content -Raw "$env:LOCALAPPDATA\sandux\runs\$id\out\r.txt"; Check 'nothing can be mounted in a box, not even in a user namespace' ($out -match 'namespaces' -and $out -match 'mount' -and $out -notmatch 'MOUNTED')
    # From the PowerShell that is part of Windows, in a terminal set to UTF-8: it puts a mark before the y
    $script:out = powershell -NoProfile -Command "chcp 65001 > `$null; [Console]::InputEncoding = [Text.Encoding]::UTF8; 'y' | & '$S' apply $id" | Out-String
    Check 'apply takes the changes in' ((Get-Content "$t\repo\a.txt") -eq 'new' -and (Get-Content "$t\repo\b.sh") -eq 'x')
    Run runs rm $id | Out-Null; Check 'no box is left' ((Boxes) -eq $others)
    # Ctrl-C, in a window of its own (it reaches everything in the same one)
    Set-Content "$t\ctrl-c.ps1" @'
param($S, $t)
Add-Type -Name Console -Namespace Win -MemberDefinition '[DllImport("kernel32.dll")] public static extern bool GenerateConsoleCtrlEvent(uint e, uint g); [DllImport("kernel32.dll")] public static extern bool SetConsoleCtrlHandler(IntPtr h, bool add);'
$p = Start-Process -NoNewWindow -PassThru -FilePath $S -ArgumentList 'run', '--repo', "`"$t\repo`"", '--timeout', '3', '--command', '"echo half > a.txt; sleep 600"' -RedirectStandardOutput "$t\c-out" -RedirectStandardError "$t\c-err"
$null = $p.Handle
foreach ($i in 1..60) { if ((Get-Content -Raw "$t\c-err") -match 'is working in') { break }; Start-Sleep 1 }
Start-Sleep 5; [Win.Console]::SetConsoleCtrlHandler([IntPtr]::Zero, $true); [Win.Console]::GenerateConsoleCtrlEvent(0, 0)
$ended = $p.WaitForExit(90000); Set-Content "$t\c-code" "$ended $($p.ExitCode)"
'@
    $null = Window pwsh '-NoProfile', '-File', "`"$t\ctrl-c.ps1`"", "`"$S`"", "`"$t`""
    $script:out = (Get-Content -Raw "$t\c-code", "$t\c-err", "$t\c-out") -join "`n"; $id = if ($out -match '(?m)^run: ([0-9-]+) ') { $Matches[1] }
    Check 'Ctrl-C stops the work and takes what is there' ($out -match '^True 0' -and $out -match '\(interrupted' -and (Get-Content -Raw "$env:LOCALAPPDATA\sandux\runs\$id\changes.patch") -match '\+half')
    Run runs rm $id | Out-Null; Check 'and leaves no box' ((Boxes) -eq $others)

    if ($Browser) {
      Write-Host '### The browser of Windows'
      # One that is already running takes the address over, and then no process shows it
      Get-Process msedge -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue; Start-Sleep 2
      Remove-Item Env:SANDUX_NO_OPEN; Run start --name $name | Out-Null; $env:SANDUX_NO_OPEN = '1'
      $url = if ($out -match '(?m)^screen: *(\S+)') { $Matches[1] }; $opened = $null
      foreach ($i in 1..20) {
        $opened = Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match [regex]::Escape($url) -and $_.Name -notmatch 'pwsh|powershell|rundll32' } | Select-Object -First 1
        if ($opened) { break }; Start-Sleep 1
      }
      Check "the screen opened in $($opened.Name), with its whole address" $opened; Run reset $name | Out-Null
    }
    # One watches the network for each box, and looks every 10 seconds whether that is still there
    foreach ($i in 1..30) { $left = @(Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match "__follow $box" }); if (-not $left) { break }; Start-Sleep 1 }
    Check 'no program is left in the background' (-not $left)
    $ended = $list.WaitForExit(130000); $script:out = Get-Content -Raw "$stuck\says"
    Check 'when wslc does not answer, sandux says so' ($ended -and $list.ExitCode -ne 0 -and $out -match 'wslc does not answer')
    if (-not $NoNet) { & $S test-net; Check 'test-net' ($LASTEXITCODE -eq 0) }
  }
  $complete = $true
} catch { $script:out = "$_ $($_.ScriptStackTrace)" } finally {
  if ((Boxes) -match $box) { & $S reset $name 2>&1 | Out-Null }
  Remove-Item -LiteralPath $t -Recurse -Force -ErrorAction SilentlyContinue
}
Check 'the test got to its end' $complete
Write-Host "== NG: $fails"
exit [int]($fails -gt 0)
