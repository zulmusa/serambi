<#
.SYNOPSIS
  Install Serambi's panel on native Windows and register it to start at login.

.DESCRIPTION
  Finds the Python that can drive Hermes' gateway, writes the panel's config
  next to its data, and registers a per-user Scheduled Task pointing at a small
  .cmd launcher (Scheduled Tasks cannot carry environment variables, so the
  launcher owns them).

  Nothing here needs Administrator: it is a per-user task in the user's own
  profile, exactly like the macOS launch agent it mirrors.

.PARAMETER Port
  Panel port. Default 8791.

.PARAMETER DataDir
  Where config, token and logs live. Default %USERPROFILE%\.serambi.

.PARAMETER NoTask
  Write the config and launcher but do not register the scheduled task.

.PARAMETER PyExe
  Use this interpreter instead of searching for one.

.PARAMETER DryRun
  Print what would happen and change nothing on the system.

.EXAMPLE
  .\scripts\install.ps1
  .\scripts\install.ps1 -Port 8791 -DataDir "$env:USERPROFILE\.serambi"
#>
[CmdletBinding()]
param(
  [int]$Port = 8791,
  [string]$DataDir = "$env:USERPROFILE\.serambi",
  [string]$PyExe = "",
  [switch]$NoTask,
  [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$AppDir = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$Server = Join-Path $AppDir 'server_gw.py'
$TaskName = 'Serambi panel'

function Say($m) { Write-Host $m }
function Fail($m) { Write-Host $m -ForegroundColor Red; exit 1 }

# ---------------------------------------------------------------- 1. Hermes
Say "[1/4] Finding Hermes Agent..."
if (-not $env:LOCALAPPDATA) { Fail "  LOCALAPPDATA is not set - is this really Windows?" }
$HermesDir = if ($env:HERMES_HOME) { $env:HERMES_HOME } else { Join-Path $env:LOCALAPPDATA 'hermes' }
$HermesAgent = Join-Path $HermesDir 'hermes-agent'
if (-not (Test-Path $HermesAgent)) {
  Fail @"
  Hermes Agent not found at $HermesAgent

  Serambi is a panel FOR Hermes Agent - it drives Hermes' gateway, so Hermes
  must be installed first (native Windows is supported by Hermes):
     https://github.com/NousResearch/hermes-agent

  If Hermes lives somewhere else, set HERMES_HOME and re-run.
"@
}
Say "  Hermes: $HermesDir"

# A usable interpreter imports the bridge AND websockets. Testing both is the
# difference between "found a python" and "found a python that can work".
function Test-Python([string]$exe) {
  if (-not $exe -or -not (Test-Path $exe)) { return $false }
  # Windows' App execution alias: python.exe under WindowsApps is a shim that
  # tells you to install Python from the Store. It is not an interpreter, and
  # choosing it makes the panel die with a Store popup instead of a real error.
  if ($exe -like '*\WindowsApps\*') { return $false }
  $probe = @"
import sys
sys.path.insert(0, r'$HermesAgent')
import websockets, hermes_cli.gateway_client
print('ok')
"@
  try {
    $out = & $exe -c $probe 2>$null
    return ($out -match 'ok')
  } catch { return $false }
}

Say "[2/4] Finding a python that can drive the gateway..."
$candidates = @()
$py = Get-Command py -ErrorAction SilentlyContinue
if ($py) {
  try { $candidates += (& py -3 -c "import sys;print(sys.executable)" 2>$null) } catch { }
}
foreach ($n in 'python', 'python3') {
  $c = Get-Command $n -ErrorAction SilentlyContinue
  if ($c) { $candidates += $c.Source }
}
# Hermes' own environment, if it ships one
Get-ChildItem -Path $HermesDir -Filter 'python.exe' -Recurse -Depth 3 -ErrorAction SilentlyContinue |
  Select-Object -First 5 | ForEach-Object { $candidates += $_.FullName }

$Python = $null
foreach ($c in ($candidates | Where-Object { $_ } | Select-Object -Unique)) {
  if (Test-Python $c) { $Python = $c; break }
}
if (-not $Python) {
  Fail @"
  No usable python found.

  Two things to know on Windows:

  1. A bare `python` on PATH is usually the Microsoft Store *shim*, not Python.
     It prints "Python was not found; run without arguments to install from the
     Microsoft Store" and nothing else. Serambi ignores it on purpose.
  2. Hermes Agent ships its own python, which is what Serambi wants. Install
     Hermes first, then re-run this script:
        https://github.com/NousResearch/hermes-agent

  Or point Serambi at an interpreter that can import websockets and
  hermes_cli.gateway_client:
     .\scripts\install.ps1 -PyExe "C:\Python312\python.exe"
"@
}
Say "  python: $Python"

# An explicit interpreter wins over discovery.
if ($PyExe) {
  if (-not (Test-Python $PyExe)) { Fail "  $PyExe cannot import hermes_cli.gateway_client and websockets." }
  $Python = $PyExe
}

# ---------------------------------------------------------------- 3. config
Say "[3/4] Writing config..."
New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
$Token = Join-Path $DataDir '.access-token'
if (-not (Test-Path $Token)) {
  $bytes = New-Object byte[] 24
  [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
  $val = ([BitConverter]::ToString($bytes) -replace '-', '').ToLower()
  if (-not $DryRun) {
    Set-Content -Path $Token -Value $val -NoNewline -Encoding ascii
  }
  Say "  ok token written to $Token"
} else {
  Say "  - token already present, kept"
}

$Cfg = Join-Path $DataDir 'config.env'
$cfgBody = @"
# Serambi config - written by scripts/install.ps1, safe to edit.
SERAMBI_HOME=$DataDir
SERAMBI_PORT=$Port
SERAMBI_HOST=127.0.0.1
SERAMBI_IDLE_EXIT_S=0
SERAMBI_VENV_PY=$Python
"@
if (-not $DryRun) { Set-Content -Path $Cfg -Value $cfgBody -Encoding ascii }
Say "  ok $Cfg"

# Scheduled Tasks cannot carry environment variables, so they get a launcher.
$pythonw = Join-Path (Split-Path -Parent $Python) 'pythonw.exe'
if (-not (Test-Path $pythonw)) { $pythonw = $Python }
$Launcher = Join-Path $DataDir 'start-panel.cmd'
$cmdBody = @"
@echo off
rem Starts the Serambi panel. Registered as a login task by scripts/install.ps1.
set SERAMBI_HOME=$DataDir
set SERAMBI_HOST=127.0.0.1
set SERAMBI_PORT=$Port
set SERAMBI_IDLE_EXIT_S=0
"$pythonw" "$Server"
"@
if (-not $DryRun) { Set-Content -Path $Launcher -Value $cmdBody -Encoding ascii }
Say "  ok $Launcher"

# ---------------------------------------------------------------- 4. login task
Say "[4/4] Login task"
if ($NoTask) {
  Say "  - skipped (-NoTask). Start it with: $Launcher"
} else {
  $tr = '"' + $Launcher + '"'
  if ($DryRun) {
    Say "  [dry-run] schtasks /Create /TN `"$TaskName`" /SC ONLOGON /RL LIMITED /TR $tr /F"
  } else {
    # Remove first so re-running updates the target instead of failing.
    & schtasks /Delete /TN $TaskName /F 2>$null | Out-Null
    & schtasks /Create /TN $TaskName /SC ONLOGON /RL LIMITED /TR $tr /F | Out-Null
    Say "  ok scheduled task '$TaskName' (runs at logon, as you, no admin needed)"
    & schtasks /Run /TN $TaskName | Out-Null
    Say "  ok started"
  }
}

Say ""
Say "Done."
Say ""
Say "  open it      : start http://127.0.0.1:$Port/"
Say "  pair a phone : .\bin\serambi.ps1 --pair"
Say "  status       : .\bin\serambi.ps1 --status"
Say "  stop         : .\bin\serambi.ps1 --stop"
Say ""
Say "Remote access on Windows: install Tailscale for Windows, then"
Say "  tailscale serve --bg --http=80 http://127.0.0.1:$Port"
