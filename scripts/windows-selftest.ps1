<#
.SYNOPSIS
  Verify Serambi's Windows support on this machine and print a PASS/FAIL report.

.DESCRIPTION
  Runs entirely in a temporary directory and cleans up after itself. It does not
  install a login task unless you pass -TestTask, and it never touches an existing
  Serambi install.

  Written to be paste-and-run on a fresh Windows box, and to produce output that
  can be pasted into a GitHub issue.

.PARAMETER Port
  Port for the throwaway panel. Default 8799.

.PARAMETER TestTask
  Also create and delete a Scheduled Task, to prove the installer's task
  registration works for this user.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scripts\windows-selftest.ps1
#>
[CmdletBinding()]
param(
  [int]$Port = 8799,
  [switch]$TestTask
)

$ErrorActionPreference = 'Continue'
$AppDir = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$Work = Join-Path $env:TEMP ("serambi-selftest-" + [guid]::NewGuid().ToString('N').Substring(0,8))
$Log = Join-Path $Work 'selftest.log'
$results = @()
$proc = $null

function Record([string]$state, [string]$check, [string]$detail) {
  $line = "{0,-5} {1,-34} {2}" -f $state, $check, $detail
  Write-Host $line
  $script:results += $line
}
function Head([string]$t) { Write-Host ""; Write-Host "== $t" }

New-Item -ItemType Directory -Force -Path $Work | Out-Null

Head "environment"
try {
  $os = Get-CimInstance Win32_OperatingSystem
  Record PASS "os" ("{0} build {1} {2}" -f $os.Caption, $os.BuildNumber, $os.OSArchitecture)
} catch { Record FAIL "os" $_.Exception.Message }
Record PASS "powershell" ($PSVersionTable.PSVersion.ToString())
Record PASS "localappdata" "$env:LOCALAPPDATA"
Record PASS "userprofile" "$env:USERPROFILE"

Head "hermes"
$hermesRoot = if ($env:HERMES_HOME) { $env:HERMES_HOME } else { Join-Path $env:LOCALAPPDATA 'hermes' }
$agentDir = Join-Path $hermesRoot 'hermes-agent'
$stateDb = Join-Path $hermesRoot 'state.db'
if (Test-Path $agentDir) { Record PASS "hermes-agent" $agentDir } else { Record SKIP "hermes-agent" "not installed at $agentDir" }
if (Test-Path $stateDb) { Record PASS "state.db" $stateDb } else { Record SKIP "state.db" "missing at $stateDb" }

Head "python"
$candidates = @()
$pyLauncher = Get-Command py -ErrorAction SilentlyContinue
if ($pyLauncher) {
  try { $candidates += (& py -3 -c "import sys;print(sys.executable)" 2>$null) } catch { }
}
foreach ($n in 'python', 'python3') {
  $c = Get-Command $n -ErrorAction SilentlyContinue
  if ($c) { $candidates += $c.Source }
}
$candidates = $candidates | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique

# Windows ships an "App execution alias": a python.exe under WindowsApps that is
# not Python at all, just a shim that tells you to install it from the Store.
# Treating that as an interpreter makes every later check fail at exec instead of
# naming the real problem.
function Test-RealPython([string]$exe) {
  if (-not $exe) { return $false }
  if ($exe -like '*\WindowsApps\*') { return $false }
  try {
    $probe = & $exe -c "print('PYOK')" 2>$null
    return ($probe -match 'PYOK')
  } catch { return $false }
}

$real = @($candidates | Where-Object { Test-RealPython $_ })
$shimPaths = @($candidates | Where-Object { $_ -like '*\WindowsApps\*' })
if ($shimPaths.Count -gt 0) {
  Record SKIP "python" ("ignored the Microsoft Store shim: " + ($shimPaths -join ', '))
}
if ($real.Count -eq 0) {
  Record FAIL "python" "no real python on PATH — install Hermes (it ships one) or Python 3.12+"
} else {
  foreach ($c in $real) {
    try {
      $v = & $c -c "import sys;print('%d.%d.%d' % sys.version_info[:3])" 2>$null
      $ws = & $c -c "import websockets;print(websockets.__version__)" 2>$null
      if ($ws) { Record PASS "python" "$c ($v, websockets $ws)" }
      else { Record FAIL "python" "$c ($v) cannot import websockets" }
    } catch { Record FAIL "python" "$c - $($_.Exception.Message)" }
  }
  $Python = $null
  foreach ($c in $real) {
    $ok = (& $c -c "import websockets;print('ok')" 2>$null)
    if ($ok -match 'ok') { $Python = $c; break }
  }
  if (-not $Python) {
    Record FAIL "websockets" "a python exists but cannot import websockets — install Hermes for a ready environment"
  }
}

Head "panel (viewer mode, temporary data dir)"
$panelUp = $false
if (-not $Python) {
  Record FAIL "panel" "not attempted: no usable python (see above)"
} else {
  $env:SERAMBI_HOME = $Work
  $env:SERAMBI_HOST = '127.0.0.1'
  $env:SERAMBI_PORT = "$Port"
  $env:SERAMBI_IDLE_EXIT_S = '0'
  $env:SERAMBI_NO_GATEWAY = '1'
  $out = Join-Path $Work 'panel.out.log'
  $err = Join-Path $Work 'panel.err.log'
  try {
    $proc = Start-Process -FilePath $Python -ArgumentList ('"' + (Join-Path $AppDir 'server_gw.py') + '"') `
      -PassThru -WindowStyle Hidden -RedirectStandardOutput $out -RedirectStandardError $err
    Record PASS "spawn" "pid $($proc.Id)"
  } catch { Record FAIL "spawn" $_.Exception.Message }

  for ($i = 0; $i -lt 40; $i++) {
    Start-Sleep -Milliseconds 500
    try {
      $h = Invoke-WebRequest -Uri "http://127.0.0.1:$Port/api/health" -TimeoutSec 2 -UseBasicParsing
      if ($h.StatusCode -eq 200) { $panelUp = $true; break }
    } catch { }
  }
  if ($panelUp) { Record PASS "health" "200 from http://127.0.0.1:$Port/api/health" }
  else {
    Record FAIL "health" "no answer in 20s"
    if (Test-Path $err) { Get-Content $err -Tail 12 | ForEach-Object { Write-Host ("    | " + $_) } }
  }

  if ($panelUp) {
    try {
      $page = Invoke-WebRequest -Uri "http://127.0.0.1:$Port/" -TimeoutSec 5 -UseBasicParsing
      if ($page.Content -match 'Serambi') { Record PASS "ui" "served, contains 'Serambi'" }
      else { Record FAIL "ui" "served but the marker is missing" }
    } catch { Record FAIL "ui" $_.Exception.Message }

    try {
      $pair = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/api/pair" -Method Post -TimeoutSec 10
      if ($pair.code) { Record PASS "pair endpoint" ("code " + $pair.code + ", expires in " + [int]($pair.expires_in / 60) + " min") }
      else { Record FAIL "pair endpoint" "no code returned" }
    } catch { Record FAIL "pair endpoint" $_.Exception.Message }

    try {
      $agentList = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/api/agents?agent=default" -TimeoutSec 10
      Record PASS "agents endpoint" ("default found: " + [bool]$agentList.agents)
    } catch { Record FAIL "agents endpoint" $_.Exception.Message }
  }

  if ($proc -and -not $proc.HasExited) { Stop-Process -Id $proc.Id -Force; Record PASS "shutdown" "stopped pid $($proc.Id)" }
}

Head "installer (writes only into the temp dir)"
$cfg = Join-Path $Work 'config.env'
if (Test-Path $cfg) {
  $label = (Get-Content $cfg | Where-Object { $_ -match '^SERAMBI_LABEL=' })
  if ($label) { Record PASS "config label" $label } else { Record SKIP "config label" "no SERAMBI_LABEL line" }
} else {
  Record SKIP "config label" "selftest does not run install.ps1 (it needs Hermes); see docs/platforms.md"
}

Head "installer (only if Hermes is installed)"
if (Test-Path $agentDir) {
  $inst = Join-Path $Work 'install'
  try {
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $AppDir 'scripts\install.ps1') `
      -Port $Port -DataDir $inst -NoTask -DryRun 2>&1
    $out | ForEach-Object { Write-Host ("    | " + $_) }
    if ($out -match 'serambi-selftest|config.env') { Record PASS "installer dry-run" "completed" }
    else { Record SKIP "installer dry-run" "no recognisable output" }
    $launcher = Join-Path $inst 'start-panel.cmd'
    if (Test-Path $launcher) { Record PASS "launcher written" $launcher } else { Record SKIP "launcher written" "dry-run wrote nothing (expected)" }
  } catch { Record FAIL "installer dry-run" $_.Exception.Message }
} else {
  Record SKIP "installer dry-run" "needs Hermes; install it first for the full test"
}

Head "scheduled task"
if ($TestTask) {
  $tn = 'Serambi selftest ' + ([guid]::NewGuid().ToString('N').Substring(0, 6))
  try {
    & schtasks /Create /TN $tn /SC ONLOGON /RL LIMITED /TR 'cmd /c exit' /F | Out-Null
    if ($LASTEXITCODE -eq 0) { Record PASS "task create" $tn } else { Record FAIL "task create" "schtasks returned $LASTEXITCODE" }
    & schtasks /Delete /TN $tn /F | Out-Null
    if ($LASTEXITCODE -eq 0) { Record PASS "task delete" $tn } else { Record FAIL "task delete" "schtasks returned $LASTEXITCODE" }
  } catch { Record FAIL "task" $_.Exception.Message }
} else {
  Record SKIP "scheduled task" "not tested (re-run with -TestTask)"
}

# ---------------------------------------------------------------- summary
$fails = @($results | Where-Object { $_ -like 'FAIL*' }).Count
$passes = @($results | Where-Object { $_ -like 'PASS*' }).Count
$skips = @($results | Where-Object { $_ -like 'SKIP*' }).Count

Head "summary"
Write-Host ("  {0} passed, {1} failed, {2} skipped" -f $passes, $fails, $skips)
Write-Host ""
Write-Host "Paste this whole report into a GitHub issue if anything failed:"
Write-Host "  https://github.com/zulmusa/serambi/issues"
Write-Host ""

# best-effort cleanup
Get-ChildItem -Path $Work -Filter 'panel.*.log' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
$keep = Join-Path $env:TEMP 'serambi-selftest-report.txt'
($results + "" + ("{0} passed, {1} failed, {2} skipped" -f $passes, $fails, $skips)) | Set-Content -Path $keep -Encoding utf8
Write-Host "report saved to: $keep"
Remove-Item -Recurse -Force $Work -ErrorAction SilentlyContinue
exit ([int]($fails -gt 0))
