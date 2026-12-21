param(
  [string[]]$Targets = @(),
  [string]$ListFile,
  [string[]]$KillProcess = @(),
  [switch]$DryRun,
  [switch]$Force
)
# Executes a reclaim list safely and prints per-item had/freed/left plus the real drive delta.
# Deletes CONTENTS of each target while keeping the folder itself. Locked files are skipped.
# Refuses drive roots, protected OS directories, and direct junctions/reparse points.
#
# Usage:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File reclaim.ps1 -ListFile targets.txt -DryRun
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File reclaim.ps1 -ListFile targets.txt -KillProcess chrome,Discord
# targets.txt: one absolute path per line; '#' comments and blank lines are ignored.

$ErrorActionPreference = 'SilentlyContinue'
$nullt = Join-Path $env:TEMP ('rc-nulltarget-' + $PID)
New-Item -ItemType Directory -Path $nullt -Force | Out-Null

if ($ListFile) {
  if (-not (Test-Path -LiteralPath $ListFile)) { "ABORT: ListFile not found: $ListFile"; exit 1 }
  $Targets = @(Get-Content -LiteralPath $ListFile |
    Where-Object { $_.Trim() -and -not $_.TrimStart().StartsWith('#') } |
    ForEach-Object { $_.Trim() })
}
if (-not $Targets -or $Targets.Count -eq 0) {
  'No targets given. Pass -ListFile or -Targets.'
  exit 1
}

$ExactBlocked = @('C:\Windows', 'C:\Windows\System32')
$TreeBlocked = @(
  'C:\Windows\Installer',
  'C:\Windows\WinSxS',
  'C:\Windows\System32\DriverStore'
)

function Test-Blocked([string]$Path) {
  $norm = $Path.TrimEnd('\')
  if ($norm -match '^[A-Za-z]:$') { return $true }
  foreach ($b in $ExactBlocked) {
    if ($norm -ieq $b) { return $true }
  }
  foreach ($b in $TreeBlocked) {
    if ($norm -ieq $b -or $norm.StartsWith($b + '\', [StringComparison]::OrdinalIgnoreCase)) {
      return $true
    }
  }
  return $false
}

function Test-IsReparse([string]$Path) {
  $i = Get-Item -LiteralPath $Path -Force -EA SilentlyContinue
  if (-not $i) { return $false }
  return [bool](([int]$i.Attributes) -band [int][System.IO.FileAttributes]::ReparsePoint)
}

function Get-RcMB([string]$Path) {
  $o = & robocopy $Path $nullt /L /S /XJ /R:0 /W:0 /NFL /NDL /NC /NP 2>$null
  $line = ($o | Select-String '^\s+Bytes\s*:' | Select-Object -Last 1)
  if (-not $line) { return $null }
  $m = [regex]::Match($line.ToString(), 'Bytes\s*:\s*([\d\.]+)\s*([a-z]*)')
  if (-not $m.Success) { return $null }
  $v = [double]::Parse(($m.Groups[1].Value -replace ',', ''), [Globalization.CultureInfo]::InvariantCulture)
  switch ($m.Groups[2].Value) {
    't' { $v * 1048576 }
    'g' { $v * 1024 }
    'm' { $v }
    'k' { $v / 1024 }
    default { $v / 1MB }
  }
}

function Get-DriveSnapshot {
  $snap = @{}
  Get-Volume | Where-Object { $_.DriveLetter -and $_.Size -gt 0 } | Sort-Object DriveLetter | ForEach-Object {
    $snap[$_.DriveLetter.ToString()] = $_.SizeRemaining
  }
  return $snap
}

function Show-Drives($Snap) {
  Get-Volume | Where-Object { $_.DriveLetter -and $_.Size -gt 0 } | Sort-Object DriveLetter | ForEach-Object {
    $used = $_.Size - $_.SizeRemaining
    $pct = ($_.SizeRemaining / $_.Size) * 100
    $delta = ''
    if ($Snap -and $Snap.ContainsKey($_.DriveLetter.ToString())) {
      $dMB = ($_.SizeRemaining - $Snap[$_.DriveLetter.ToString()]) / 1MB
      $delta = '  delta={0:+0.0;-0.0;0.0} MB' -f $dMB
    }
    '{0}: used={1:N2} GB free={2:N2} GB ({3:N1}% free){4}' -f `
      $_.DriveLetter, ($used / 1GB), ($_.SizeRemaining / 1GB), $pct, $delta
  }
}

try {
  $beforeSnap = Get-DriveSnapshot
  if ($DryRun) { '=== DRY RUN (no files deleted, no processes stopped) ===' }
  '=== before ==='
  Show-Drives $null
  ''

  if (-not $DryRun) {
    foreach ($name in $KillProcess) {
      $procName = $name.Trim() -replace '\.exe$', ''
      if (-not $procName) { continue }
      $procs = @(Get-Process -Name $procName -EA SilentlyContinue)
      if ($procs.Count -eq 0) { "$procName not running"; continue }
      "$procName running x$($procs.Count) - closing gracefully"
      & taskkill /IM "$procName.exe" 2>$null | Out-Null
      Start-Sleep -Seconds 6
      $still = @(Get-Process -Name $procName -EA SilentlyContinue)
      if ($still.Count -gt 0) {
        "  $procName still has $($still.Count) process(es) - forcing"
        & taskkill /IM "$procName.exe" /F 2>$null | Out-Null
        Start-Sleep -Seconds 3
      }
      "$procName remaining: $(@(Get-Process -Name $procName -EA SilentlyContinue).Count)"
    }
  }

  # Never wipe a Temp tree while an installer or servicing worker is active.
  $installing = @(Get-Process msiexec, TiWorker, TrustedInstaller, setup -EA SilentlyContinue)
  $skipTemp = ($installing.Count -gt 0 -and -not $Force)
  if ($installing.Count -gt 0) {
    'installer/servicing active: ' + (($installing | Select-Object -ExpandProperty ProcessName -Unique) -join ', ')
    if ($skipTemp) { 'Temp targets will be SKIPPED (pass -Force to override)' }
  } else {
    'no installer/servicing process running - Temp targets are safe to touch'
  }
  ''

  $totalFreedMB = 0.0
  foreach ($raw in $Targets) {
    $t = $raw.TrimEnd('\')
    if (Test-Blocked $t) { '{0,-60} REFUSED (protected OS path / drive root)' -f $t; continue }
    if (-not (Test-Path -LiteralPath $t)) { '{0,-60} MISSING' -f $t; continue }
    if (Test-IsReparse $t) { '{0,-60} REFUSED (junction/reparse point)' -f $t; continue }
    if ($skipTemp -and $t -match '\\Temp$') { '{0,-60} SKIPPED (installer active)' -f $t; continue }

    $had = Get-RcMB $t
    if ($null -eq $had) { '{0,-60} UNKNOWN (access denied / unreadable)' -f $t; continue }
    if ($DryRun) {
      '{0,-60} would clean {1,9:N2} MB' -f $t, $had
      $totalFreedMB += $had
      continue
    }

    Get-ChildItem -LiteralPath $t -Force -EA SilentlyContinue |
      Remove-Item -Recurse -Force -EA SilentlyContinue
    $left = Get-RcMB $t
    if ($null -eq $left) { $left = 0.0 }
    $freed = $had - $left
    $totalFreedMB += $freed
    '{0,-60} had={1,9:N2} MB freed={2,9:N2} MB left={3,8:N2} MB' -f $t, $had, $freed, $left
  }

  ''
  if ($DryRun) {
    '--- dry-run sum: {0:N2} GB (logical bytes; locked files cannot be predicted) ---' -f ($totalFreedMB / 1024)
  } else {
    '--- per-item sum: {0:N2} GB (logical bytes) ---' -f ($totalFreedMB / 1024)
    '--- report the volume delta below: sparse/compressed files free less than logical size ---'
  }
  ''
  '=== after ==='
  Show-Drives $beforeSnap
  'DONE'
} finally {
  Remove-Item -LiteralPath $nullt -Recurse -Force -EA SilentlyContinue
}
