param(
  [string[]]$Targets = @(),
  [string]$ListFile,
  [string[]]$KillProcess = @(),
  [switch]$Apply,
  [switch]$DryRun,
  [switch]$Json,
  [switch]$Force
)
# Previews or cleans a list of folders and reports what really happened.
# Nothing is deleted without -Apply. -DryRun always wins over -Apply.
# Deletes the CONTENTS of each target and keeps the folder itself.
#
# Usage:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File reclaim.ps1 -ListFile targets.txt -Json
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File reclaim.ps1 -ListFile targets.txt -Json -Apply
# targets.txt: one absolute path per line; '#' comments and blank lines are ignored.
# Exit codes: 0 = every target succeeded, 1 = bad input and nothing was touched, 2 = some targets were not cleaned.
# The input and output format is described in schemas/reclaim.tool.json.

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'guards.ps1')
$preview = $DryRun -or -not $Apply
$mode = if ($preview) { 'preview' } else { 'apply' }

function New-Result([string]$Path, [string]$Status, [string]$Code, [string]$Message, [bool]$Retryable, $Had, $Freed, $Left) {
  [pscustomobject][ordered]@{
    path = $Path; status = $Status; code = $Code; message = $Message; retryable = $Retryable
    had_mb = $Had; freed_mb = $Freed; left_mb = $Left
  }
}

function Write-Report([object[]]$Results, [object[]]$Drives, $InputError) {
  $ok = @($Results | Where-Object { $_.status -eq 'ok' }).Count
  $exit = if ($InputError) { 1 } elseif ($ok -lt @($Results).Count) { 2 } else { 0 }
  $sum = 0.0
  foreach ($r in $Results) { if ($null -ne $r.freed_mb) { $sum += $r.freed_mb } }
  if ($Json) {
    [pscustomobject][ordered]@{
      mode = $mode
      status = @('ok', 'invalid_input', 'partial')[$exit]
      error = $InputError
      targets = @($Results)
      total_freed_mb = [math]::Round($sum, 2)
      drives = @($Drives)
    } | ConvertTo-Json -Depth 5
  } else {
    "mode: $mode" + $(if ($preview) { ' (nothing is deleted; add -Apply to clean)' })
    if ($InputError) { 'ERROR {0}: {1}' -f $InputError.code, $InputError.message }
    foreach ($r in $Results) {
      '{0,-8} {1,-17} {2}' -f $r.status, $r.code, $r.path
      '         had={0} MB freed={1} MB left={2} MB  {3}' -f $r.had_mb, $r.freed_mb, $r.left_mb, $r.message
    }
    foreach ($d in $Drives) { '{0}: free {1} GB -> {2} GB (delta {3} MB)' -f $d.drive, $d.free_before_gb, $d.free_after_gb, $d.delta_mb }
  }
  exit $exit
}

function Get-RcMB([string]$Path) {
  $o = & robocopy $Path $nullt /L /S /XJ /R:0 /W:0 /NFL /NDL /NC /NP 2>$null
  $line = ($o | Select-String '^\s+Bytes\s*:' | Select-Object -Last 1)
  if (-not $line) { return $null }
  $m = [regex]::Match($line.ToString(), 'Bytes\s*:\s*([\d\.]+)\s*([a-z]*)')
  if (-not $m.Success) { return $null }
  $v = [double]::Parse($m.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture)
  $mb = switch ($m.Groups[2].Value) { 't' { $v * 1048576 } 'g' { $v * 1024 } 'm' { $v } 'k' { $v / 1024 } default { $v / 1MB } }
  return [math]::Round($mb, 2)
}

function Get-FreeSpace {
  $snap = @{}
  Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -and $_.Size -gt 0 } |
    ForEach-Object { $snap[$_.DriveLetter.ToString()] = $_.SizeRemaining }
  return $snap
}

# --- 1. Read the input. A bad list stops here, before anything is touched. ---
if ($ListFile) {
  if (-not (Test-Path -LiteralPath $ListFile -PathType Leaf)) {
    Write-Report @() @() ([ordered]@{ code = 'LIST_NOT_FOUND'; message = "List file not found: $ListFile" })
  }
  $Targets = @(Get-Content -LiteralPath $ListFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') })
}
if (@($Targets).Count -eq 0) {
  Write-Report @() @() ([ordered]@{ code = 'NO_TARGETS'; message = 'Give at least one folder with -ListFile or -Targets.' })
}

$nullt = Join-Path $env:TEMP ('rc-nulltarget-' + $PID)
New-Item -ItemType Directory -Path $nullt -Force | Out-Null
$results = @()
try {
  $before = Get-FreeSpace

  if (-not $preview) {
    $critical = 'system', 'idle', 'csrss', 'wininit', 'winlogon', 'services', 'lsass', 'svchost', 'smss', 'dwm', 'explorer'
    foreach ($name in $KillProcess) {
      $procName = $name.Trim() -replace '\.exe$', ''
      if (-not $procName -or $critical -contains $procName.ToLowerInvariant()) { continue }
      if (-not (Get-Process -Name $procName -ErrorAction SilentlyContinue)) { continue }
      # No forced kill: an app that stays open keeps its files, and the report shows them as locked.
      Get-Process -Name $procName -ErrorAction SilentlyContinue | ForEach-Object { [void]$_.CloseMainWindow() }
      Start-Sleep -Seconds 6
    }
  }
  $installing = @(Get-Process msiexec, TiWorker, TrustedInstaller, setup -ErrorAction SilentlyContinue).Count -gt 0

  # --- 2. Check every target on its own, so one bad path does not hide the others. ---
  $seen = @{}
  foreach ($raw in $Targets) {
    $path = ConvertTo-CleanPath $raw
    if (-not $path) {
      $results += New-Result $raw 'refused' 'INVALID_PATH' 'Use a full local path such as C:\Folder, without wildcards or short names.' $false $null $null $null
      continue
    }
    if ($seen.ContainsKey($path.ToLowerInvariant())) { continue }
    $seen[$path.ToLowerInvariant()] = $true

    $reason = Get-ProtectedReason $path
    if ($reason) {
      $results += New-Result $path 'refused' 'PROTECTED_PATH' "Refused: $reason." $false $null $null $null
      continue
    }
    if (-not (Test-Path -LiteralPath $path -PathType Container)) {
      $results += New-Result $path 'failed' 'NOT_FOUND' 'This folder does not exist.' $false $null $null $null
      continue
    }
    $link = Get-LinkInPath $path
    if ($link) {
      $results += New-Result $path 'refused' 'LINK_PATH' "$link is a link. Use the real location instead." $false $null $null $null
      continue
    }
    if ($installing -and -not $Force -and $path -match '\\Temp(\\|$)') {
      $results += New-Result $path 'refused' 'INSTALLER_ACTIVE' 'An installer is running. Try again when it is done.' $true $null $null $null
      continue
    }
    $had = Get-RcMB $path
    if ($null -eq $had) {
      $results += New-Result $path 'failed' 'SIZE_UNKNOWN' 'The size could not be read. It may need administrator rights.' $true $null $null $null
      continue
    }

    # --- 3. Preview or clean, then measure again. ---
    if ($preview) {
      $results += New-Result $path 'ok' 'PREVIEW' 'Would be cleaned.' $false $had $null $null
      continue
    }
    $failed = Remove-FolderContent (Get-Item -LiteralPath $path -Force)
    $left = Get-RcMB $path
    $freed = if ($null -eq $left) { $null } else { [math]::Round($had - $left, 2) }
    if ($failed -gt 0) {
      $results += New-Result $path 'failed' 'FILES_LOCKED' "$failed item(s) could not be deleted. Close the app that uses them and try again." $true $had $freed $left
    } else {
      $results += New-Result $path 'ok' 'CLEANED' 'Cleaned.' $false $had $freed $left
    }
  }

  $after = Get-FreeSpace
  $drives = @($before.Keys | Sort-Object | Where-Object { $after.ContainsKey($_) } | ForEach-Object {
    [pscustomobject][ordered]@{
      drive = $_
      free_before_gb = [math]::Round($before[$_] / 1GB, 2)
      free_after_gb = [math]::Round($after[$_] / 1GB, 2)
      delta_mb = [math]::Round(($after[$_] - $before[$_]) / 1MB, 2)
    }
  })
} finally {
  Remove-Item -LiteralPath $nullt -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Report $results $drives $null
