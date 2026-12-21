param(
  [string]$Root,
  [int]$MinMB = 200,
  [int]$BigFileMB = 700
)
# Fast, junction-aware disk space scanner for Windows.
# Uses robocopy /L /S /XJ (never du, dir /s, or .NET recursion) so junctions are not double-counted.
# Pass one -Root per invocation (-File does not bind comma-separated arrays reliably).
# Pass -BigFileMB 0 to skip the large-file sweep.
#
# Usage:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File scan-space.ps1
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File scan-space.ps1 -Root 'C:\Windows' -MinMB 400 -BigFileMB 0

$ErrorActionPreference = 'SilentlyContinue'
$nullt = Join-Path $env:TEMP ('rc-nulltarget-' + $PID)
New-Item -ItemType Directory -Path $nullt -Force | Out-Null

$Roots = if ($Root) {
  @($Root.TrimEnd('\'))
} else {
  @($env:USERPROFILE, 'C:\ProgramData', 'C:\Program Files', 'C:\Program Files (x86)')
}

$SkipBigWalk = @(
  'C:\Windows\WinSxS', 'C:\Windows\Installer', 'C:\$Recycle.Bin',
  'C:\Windows\assembly', 'C:\System Volume Information', 'C:\Program Files\WindowsApps'
)

function Test-IsReparse([string]$Path) {
  $i = Get-Item -LiteralPath $Path -Force -EA SilentlyContinue
  if (-not $i) { return $false }
  return [bool](([int]$i.Attributes) -band [int][System.IO.FileAttributes]::ReparsePoint)
}

function Get-LinkTarget([string]$Path) {
  $o = & fsutil reparsepoint query "$Path" 2>$null
  $sub = ($o | Select-String 'Substitute Name') -join ''
  if ($sub -match 'Name:\s+(.+)$') {
    return 'LINK -> ' + ($Matches[1].Trim() -replace '^\\\?\?\\', '')
  }
  return 'LINK'
}

function Get-RcMB([string]$Path) {
  $o = & robocopy $Path $nullt /L /S /XJ /R:0 /W:0 /NFL /NDL /NC /NP 2>$null
  # -Last 1 skips header lines; ([a-z]*) handles zero-byte lines that omit a unit letter.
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

function Walk-BigFiles([string]$Dir) {
  if (-not (Test-Path -LiteralPath $Dir)) { return }
  $norm = $Dir.TrimEnd('\')
  if ($SkipBigWalk -contains $norm) { return }
  if (Test-IsReparse $Dir) { return }
  Get-ChildItem -LiteralPath $Dir -Force -File -EA SilentlyContinue |
    Where-Object { $_.Length -ge ($BigFileMB * 1MB) } |
    ForEach-Object { '{0,9:N0} MB  {1}' -f ($_.Length / 1MB), $_.FullName }
  Get-ChildItem -LiteralPath $Dir -Force -Directory -EA SilentlyContinue |
    ForEach-Object { Walk-BigFiles $_.FullName }
}

try {
  '--- VOLUMES ---'
  Get-Volume | Where-Object { $_.DriveLetter -and $_.Size -gt 0 } | Sort-Object DriveLetter | ForEach-Object {
    $used = $_.Size - $_.SizeRemaining
    $pct = ($_.SizeRemaining / $_.Size) * 100
    '{0}: used={1:N2} GB free={2:N2} GB total={3:N2} GB ({4:N1}% free)' -f `
      $_.DriveLetter, ($used / 1GB), ($_.SizeRemaining / 1GB), ($_.Size / 1GB), $pct
  }

  $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  'elevated: ' + $isAdmin

  foreach ($r in $Roots) {
    ''
    "--- $r (children >= $MinMB MB, junctions excluded) ---"
    if (-not (Test-Path -LiteralPath $r)) { 'MISSING'; continue }
    if (Test-IsReparse $r) { (Get-LinkTarget $r) + '  ' + $r; continue }

    $rows = @()
    $unknown = @()
    Get-ChildItem -LiteralPath $r -Force -Directory -EA SilentlyContinue | ForEach-Object {
      if (Test-IsReparse $_.FullName) {
        $rows += [pscustomobject]@{ SortMB = -1; Text = '{0}  {1}' -f (Get-LinkTarget $_.FullName), $_.FullName }
      } else {
        $mb = Get-RcMB $_.FullName
        if ($null -eq $mb) {
          $unknown += $_.FullName
        } elseif ($mb -ge $MinMB) {
          $rows += [pscustomobject]@{ SortMB = $mb; Text = '{0,9:N0} MB  {1}' -f $mb, $_.FullName }
        }
      }
    }
    Get-ChildItem -LiteralPath $r -Force -File -EA SilentlyContinue |
      Where-Object { $_.Length -ge ($MinMB * 1MB) } |
      ForEach-Object {
        $mb = $_.Length / 1MB
        $rows += [pscustomobject]@{ SortMB = $mb; Text = '{0,9:N0} MB  {1}' -f $mb, $_.FullName }
      }

    $rows | Sort-Object SortMB -Descending | ForEach-Object { $_.Text }
    if ($unknown.Count -gt 0) {
      'UNKNOWN (access denied / needs elevation): ' + ($unknown -join '; ')
    }
  }

  if ($BigFileMB -gt 0) {
    ''
    "--- BIG FILES (>= $BigFileMB MB, junctions & protected OS dirs skipped) ---"
    foreach ($r in $Roots) { Walk-BigFiles $r }
  }

  'DONE'
} finally {
  Remove-Item -LiteralPath $nullt -Recurse -Force -EA SilentlyContinue
}
