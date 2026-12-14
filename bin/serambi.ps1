<#
.SYNOPSIS
  Serambi launcher for native Windows.

.DESCRIPTION
  The Windows counterpart of bin/serambi: start, stop, status, pair a phone,
  or check the prerequisites. No Administrator rights, no service install.

.EXAMPLE
  .\bin\serambi.ps1 --status
  .\bin\serambi.ps1 --pair
  .\bin\serambi.ps1 --stop
#>
param(
  [Parameter(ValueFromRemainingArguments = $true)]
  [string[]]$Rest
)

$ErrorActionPreference = 'Stop'
$Self = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$DataDir = if ($env:SERAMBI_HOME) { $env:SERAMBI_HOME } else { "$env:USERPROFILE\.serambi" }

# Config lives with the data dir (the repo copy is legacy).
$Cfg = Join-Path $DataDir 'config.env'
if (-not (Test-Path $Cfg)) {
  $Legacy = Join-Path $Self 'config.env'
  if (Test-Path $Legacy) { $Cfg = $Legacy }
}
if (Test-Path $Cfg) {
  Get-Content $Cfg | ForEach-Object {
    if ($_ -match '^\s*([A-Z_]+)\s*=\s*(.+?)\s*$') {
      Set-Variable -Name $matches[1] -Value $matches[2] -Scope Script
    }
  }
}
if (-not $SERAMBI_PORT) { $SERAMBI_PORT = 8791 }
if (-not $SERAMBI_HOME) { $SERAMBI_HOME = $DataDir }
$Port = [int]$SERAMBI_PORT
$Base = "http://127.0.0.1:$Port"
$TaskName = 'Serambi panel'

function Say($m) { Write-Host $m }

function Get-PanelProcess {
  if (-not (Get-Command Get-NetTCPConnection -ErrorAction SilentlyContinue)) {
    return Get-Process -Name python, pythonw -ErrorAction SilentlyContinue | Select-Object -First 1
  }
  try {
    $c = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction Stop |
      Select-Object -First 1
    if ($c) { return Get-Process -Id $c.OwningProcess -ErrorAction SilentlyContinue }
  } catch { }
  return $null
}

function Test-Alive {
  try {
    $r = Invoke-WebRequest -Uri "$Base/api/health" -TimeoutSec 2 -UseBasicParsing
    return ($r.StatusCode -eq 200)
  } catch { return $false }
}

function Show-Addresses {
  $ips = @()
  if (Get-Command tailscale -ErrorAction SilentlyContinue) {
    try {
      $ts = & tailscale status --json 2>$null | ConvertFrom-Json
      if ($ts.Self.DNSName) {
        $name = $ts.Self.DNSName.TrimEnd('.')
        Say "  tailnet: http://$name/"
        $ips += "http://$name/"
      }
    } catch { }
  }
  try {
    Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
      Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
      Select-Object -First 2 | ForEach-Object {
        Say ("  on this network: http://" + $_.IPAddress + ":" + $Port + "/")
      }
  } catch { }
}

function Start-Panel {
  if (Test-Alive) { Say "already running on $Base"; return }
  $Launcher = Join-Path $SERAMBI_HOME 'start-panel.cmd'
  if (Test-Path $Launcher) {
    Start-Process -FilePath $Launcher -WindowStyle Hidden
  } else {
    if (-not $SERAMBI_VENV_PY) { Say "No launcher and no SERAMBI_VENV_PY in $Cfg"; exit 1 }
    Start-Process -FilePath $SERAMBI_VENV_PY -ArgumentList (Join-Path $Self 'server_gw.py') -WindowStyle Hidden
  }
  for ($i = 0; $i -lt 40; $i++) {
    Start-Sleep -Milliseconds 500
    if (Test-Alive) { Say "started on $Base"; Show-Addresses; return }
  }
  Say "did not come up within 20s - check $SERAMBI_HOME\panel.err.log"
}

function Stop-Panel {
  $p = Get-PanelProcess
  if ($p) { Stop-Process -Id $p.Id -Force; Say "stopped (pid $($p.Id))" }
  else { Say "nothing listening on $Port" }
}

function Show-Status {
  $p = Get-PanelProcess
  $alive = Test-Alive
  Say ("running : " + $(if ($alive) { "yes ($Base)" } else { "no" }))
  if ($p) { Say ("pid     : " + $p.Id) }
  Say ("data    : " + $SERAMBI_HOME)
  $t = schtasks /Query /TN $TaskName 2>$null
  Say ("login   : " + $(if ($LASTEXITCODE -eq 0) { "task '$TaskName' registered" } else { "no login task" }))
  if ($alive) { Show-Addresses }
}

function Pair-Device {
  if (-not (Test-Alive)) { Say "start it first: .\bin\serambi.ps1 --start"; exit 1 }
  try {
    $r = Invoke-RestMethod -Uri "$Base/api/pair" -Method Post -TimeoutSec 10
  } catch {
    Say "could not mint a code: $($_.Exception.Message)"
    exit 1
  }
  Say ""
  Say ("Pairing code:  " + $r.code + "     (single use, expires in " + [int]($r.expires_in / 60) + " minutes)")
  Say "On the device: the address below, then that code"
  Show-Addresses
  Say ""
}

function Show-Doctor {
  $ok = $true
  Say "Serambi doctor (Windows)"
  if ($SERAMBI_VENV_PY -and (Test-Path $SERAMBI_VENV_PY)) { Say "  ok   interpreter: $SERAMBI_VENV_PY" }
  else { Say "  FAIL no interpreter in $Cfg"; $ok = $false }

  $hermesRoot = if ($env:HERMES_HOME) { $env:HERMES_HOME } else { Join-Path $env:LOCALAPPDATA 'hermes' }
  $agentDir = Join-Path $hermesRoot 'hermes-agent'
  if (Test-Path $agentDir) { Say "  ok   hermes: $agentDir" } else { Say "  FAIL hermes not found at $agentDir"; $ok = $false }

  $db = Join-Path $hermesRoot 'state.db'
  if (Test-Path $db) { Say "  ok   state.db: $db" } else { Say "  FAIL no state.db at $db"; $ok = $false }

  if (Test-Alive) { Say "  ok   panel answers on $Base" } else { Say "  ·    panel not running" }
  if ($ok) { Say ""; Say "prerequisites look fine." } else { Say ""; Say "something above needs fixing." }
}

$cmd = if ($Rest -and $Rest.Count -gt 0) { $Rest[0] } else { '--start' }
switch ($cmd) {
  '--start'  { Start-Panel }
  '--stop'   { Stop-Panel }
  '--status' { Show-Status }
  '--pair'   { Pair-Device }
  '--doctor' { Show-Doctor }
  '--open'   { Start-Process $Base }
  default {
    Say "Serambi"
    Say "  --start   start the panel"
    Say "  --stop    stop it"
    Say "  --status  what is running, on which port"
    Say "  --pair    mint a single-use pairing code for a phone or tablet"
    Say "  --doctor  check the prerequisites"
    Say "  --open    open it in the default browser"
  }
}
