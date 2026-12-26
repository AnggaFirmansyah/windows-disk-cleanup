param(
  [Parameter(Mandatory = $true)][string]$Src,
  [Parameter(Mandatory = $true)][string]$Dst,
  [string]$Probe
)
# Relocate a directory to another volume and leave an NTFS junction at the original path.
# Safe order: validate -> copy -> verify bytes AND file count -> rename source -> junction -> probe -> delete the renamed source.
# Junctions require no elevation. Quit the owning app first so open handles do not block removal.
#
# Usage:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File move-junction.ps1 `
#     -Src 'C:\Users\me\AppData\Local\Programs\MyApp' `
#     -Dst 'D:\MyApp\app' `
#     -Probe 'MyApp.exe'

$ErrorActionPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'guards.ps1')
$srcClean = ConvertTo-CleanPath $Src
$dstClean = ConvertTo-CleanPath $Dst
if (-not $srcClean -or -not $dstClean) { 'ABORT: use full local paths such as C:\Folder'; exit 1 }
$Src = $srcClean.TrimEnd('\')
$Dst = $dstClean.TrimEnd('\')
$nullt = Join-Path $env:TEMP ('rc-nulltarget-' + $PID)
New-Item -ItemType Directory -Path $nullt -Force | Out-Null

function Get-LinkTarget([string]$Path) {
  $o = & fsutil reparsepoint query "$Path" 2>$null
  $sub = ($o | Select-String 'Substitute Name') -join ''
  if ($sub -match 'Name:\s+(.+)$') { return ($Matches[1].Trim() -replace '^\\\?\?\\', '') }
  $j = Get-Item -LiteralPath $Path -Force -EA SilentlyContinue
  return ($j.Target -join ',')
}

function Get-RcStat([string]$Path) {
  $o = & robocopy $Path $nullt /L /S /XJ /R:0 /W:0 /NFL /NDL /NC /NP 2>$null
  # -Last 1 skips the "Files : *.*" options header line, preventing a bogus 0 == 0 parity pass.
  $bl = ($o | Select-String '^\s+Bytes\s*:' | Select-Object -Last 1)
  $fl = ($o | Select-String '^\s+Files\s*:' | Select-Object -Last 1)
  if (-not $bl -or -not $fl) { return $null }
  $b = [regex]::Match($bl.ToString(), 'Bytes\s*:\s*([\d\.]+)\s*([a-z]*)')
  $f = [regex]::Match($fl.ToString(), 'Files\s*:\s*([\d,]+)')
  if (-not $b.Success -or -not $f.Success) { return $null }
  $v = [double]::Parse(($b.Groups[1].Value -replace ',', ''), [Globalization.CultureInfo]::InvariantCulture)
  $mb = switch ($b.Groups[2].Value) {
    't' { $v * 1048576 }
    'g' { $v * 1024 }
    'm' { $v }
    'k' { $v / 1024 }
    default { $v / 1MB }
  }
  [pscustomobject]@{
    MB    = $mb
    Files = [int]($f.Groups[1].Value -replace ',', '')
  }
}

try {
  "=== $Src -> $Dst ==="
  if ($Src -match '^[A-Za-z]:$' -or $Dst -match '^[A-Za-z]:$') {
    'ABORT: refusing to relocate a drive root'; exit 1
  }
  if ($Src -match '^[A-Za-z]:\\(Windows|Users(\\[^\\]+)?|ProgramData|Program Files( \(x86\))?)$' -or $Src -match '^[A-Za-z]:\\Windows\\') {
    'ABORT: refusing to relocate a system or whole profile folder'; exit 1
  }
  if ($Dst.StartsWith($Src + '\', [StringComparison]::OrdinalIgnoreCase) -or $Dst -ieq $Src) {
    'ABORT: destination cannot be the same as or inside the source'; exit 1
  }
  if (-not (Test-Path -LiteralPath $Src)) {
    'ABORT: source does not exist'; exit 1
  }

  $srcItem = Get-Item -LiteralPath $Src -Force -EA SilentlyContinue
  if (([int]$srcItem.Attributes -band [int][System.IO.FileAttributes]::ReparsePoint) -ne 0) {
    'ABORT: source is already a link -> ' + (Get-LinkTarget $Src); exit 1
  }

  if ((Test-Path -LiteralPath $Dst) -and (Get-ChildItem -LiteralPath $Dst -Force -EA SilentlyContinue | Measure-Object).Count -gt 0) {
    'ABORT: destination exists and is not empty (robocopy would merge into it)'; exit 1
  }

  $before = Get-RcStat $Src
  if (-not $before -or $before.Files -eq 0) {
    'ABORT: could not measure source or source has 0 files (wrong path?)'; exit 1
  }
  'source     : {0:N2} MB in {1} files' -f $before.MB, $before.Files

  & robocopy $Src $Dst /E /XJ /R:1 /W:1 /NFL /NDL /NC /NP | Out-Null
  $rc = $LASTEXITCODE
  "robocopy exit: $rc  (0-7 = success, 8+ = failure)"
  if ($rc -ge 8) {
    'ABORT: robocopy failed - source left untouched, inspect destination'; exit 1
  }

  $after = Get-RcStat $Dst
  if (-not $after) {
    'ABORT: cannot measure destination - source left untouched'; exit 1
  }
  'destination: {0:N2} MB in {1} files' -f $after.MB, $after.Files

  if ([math]::Abs($after.MB - $before.MB) -ge 0.5 -or $after.Files -ne $before.Files) {
    'VERIFY FAILED - source left untouched, destination kept for inspection'; exit 1
  }
  'verified: bytes and file count match'

  # Rename first. Windows refuses to rename a folder with files in use, so a locked file is
  # found here, while the source is still complete. The original is deleted only at the end.
  $backup = $Src + '.moving-' + $PID
  try {
    Rename-Item -LiteralPath $Src -NewName (Split-Path -Leaf $backup) -ErrorAction Stop
  } catch {
    'SOURCE LOCKED: an app is using this folder. Nothing was deleted from the source.'
    'The verified copy stays at ' + $Dst + '. Remove it before you run this again.'
    exit 2
  }

  New-Item -ItemType Junction -Path $Src -Target $Dst | Out-Null
  $j = Get-Item -LiteralPath $Src -Force -EA SilentlyContinue
  $linked = $j -and (([int]$j.Attributes) -band [int][System.IO.FileAttributes]::ReparsePoint)
  if (-not $linked) {
    if (-not (Test-Path -LiteralPath $Src)) { Rename-Item -LiteralPath $backup -NewName (Split-Path -Leaf $Src) }
    if (Test-Path -LiteralPath $backup) {
      'ERROR: junction creation failed. The original is at ' + $backup
    } else {
      'ERROR: junction creation failed. The original folder was put back.'
    }
    exit 3
  }
  'junction   : ' + $j.LinkType + ' -> ' + (Get-LinkTarget $Src)

  if ($Probe) {
    $probeOk = Test-Path -LiteralPath (Join-Path $Src $Probe)
    "probe      : $Probe = $probeOk"
    if (-not $probeOk) {
      'WARNING: probe does not resolve through the junction. The original is kept at ' + $backup; exit 3
    }
  } elseif (-not (Test-Path -LiteralPath $Src)) {
    'WARNING: junction path does not resolve. The original is kept at ' + $backup; exit 3
  }
  if ((Remove-FolderContent (Get-Item -LiteralPath $backup -Force)) -gt 0) {
    'WARNING: moved, but some old files could not be deleted. Remove them later: ' + $backup; exit 4
  }
  Remove-Item -LiteralPath $backup -Force
  'exit ok'
} finally {
  Remove-Item -LiteralPath $nullt -Recurse -Force -EA SilentlyContinue
}
