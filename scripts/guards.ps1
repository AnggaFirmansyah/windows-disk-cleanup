# Path rules shared by the scripts that change files. Dot-source this file.
# These functions only work on text, so they can be tested on any operating system.

function ConvertTo-CleanPath([string]$Path) {
  # Returns one canonical form ('C:\Folder\Sub'), or $null when the path cannot be trusted.
  if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
  $p = [Environment]::ExpandEnvironmentVariables($Path.Trim().Trim('"')) -replace '/', '\'
  $p = $p -replace '^\\\\\?\\(?=[A-Za-z]:)', ''
  if ($p -notmatch '^[A-Za-z]:(\\|$)') { return $null }          # relative or network path
  $rest = $p.Substring(2)
  if ($rest -match '[\*\?"<>\|:%\x00-\x1f]') { return $null }    # wildcard, stream, unknown variable

  $parts = New-Object System.Collections.Generic.List[string]
  foreach ($raw in $rest.Split('\')) {
    if ($raw -eq '' -or $raw -eq '.') { continue }
    if ($raw -eq '..') {
      if ($parts.Count -gt 0) { $parts.RemoveAt($parts.Count - 1) }
      continue
    }
    $seg = $raw.TrimEnd(' ', '.')                                # Windows ignores these endings
    if ($seg -eq '' -or $seg -match '~\d+(\.|$)') { return $null } # short names (PROGRA~1) hide the real folder
    $parts.Add($seg)
  }
  return $p.Substring(0, 1).ToUpperInvariant() + ':\' + ($parts -join '\')
}

function Get-ProtectedReason([string]$CleanPath) {
  # Returns why a path must not be cleaned, or $null when it is allowed.
  $p = $CleanPath.Substring(2).TrimEnd('\')
  if ($p -eq '') { return 'drive root' }

  $allowedInWindows = '^\\Windows\\(Temp|SoftwareDistribution\\Download|LiveKernelReports|Minidump)(\\|$)'
  if ($p -match '^\\Windows(\\|$)' -and $p -notmatch $allowedInWindows) { return 'Windows system folder' }
  if ($p -match '^\\(Program Files( \(x86\))?|System Volume Information|\$Recycle\.Bin|Recovery|Boot|EFI)(\\|$)') {
    return 'system or installed program folder'
  }
  if ($p -match '^\\(ProgramData|Users)$' -or $p -match '^\\ProgramData\\Microsoft(\\Windows)?$') {
    return 'shared system folder'
  }
  if ($p -match '^\\Users\\[^\\]+(\\AppData(\\(Local|LocalLow|Roaming))?)?$') { return 'whole user profile folder' }
  if ($p -match '^\\Users\\[^\\]+\\(Desktop|Documents|Downloads|Pictures|Videos|Music|OneDrive[^\\]*)(\\|$)') {
    return 'personal files'
  }
  if ($p -match '^\\Users\\[^\\]+\\AppData\\(Local\\(Packages|Programs)|Roaming\\npm)$') { return 'installed apps or app data' }
  if ($p -match '\\AppData\\Local\\(Google\\Chrome|Microsoft\\Edge)(\\|$)' -and
      $p -notmatch '\\User Data\\[^\\]+\\(Cache|Code Cache|GPUCache)(\\|$)') {
    return 'browser profile'
  }
  return $null
}

function Test-IsLink([string]$Path) {
  $i = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
  if (-not $i) { return $false }
  return [bool](([int]$i.Attributes) -band [int][System.IO.FileAttributes]::ReparsePoint)
}

function Get-LinkInPath([string]$CleanPath) {
  # A folder below a junction really lives somewhere else, so every level is checked.
  $current = $CleanPath.Substring(0, 2)
  foreach ($seg in $CleanPath.Substring(3).Split('\')) {
    $current = $current + '\' + $seg
    if (Test-IsLink $current) { return $current }
  }
  return $null
}

function Remove-FolderContent([System.IO.DirectoryInfo]$Directory) {
  # Deletes everything inside a folder and returns how many items could not be removed.
  # Links are removed as links. Their targets are never entered.
  $failed = 0
  try { $items = @($Directory.GetFileSystemInfos()) } catch { return 1 }
  foreach ($item in $items) {
    $isLink = [bool](([int]$item.Attributes) -band [int][System.IO.FileAttributes]::ReparsePoint)
    try {
      if ($item -is [System.IO.DirectoryInfo]) {
        if (-not $isLink) { $failed += Remove-FolderContent $item }
        [System.IO.Directory]::Delete($item.FullName, $false)
      } else {
        if (-not $isLink -and $item.IsReadOnly) { $item.IsReadOnly = $false }
        [System.IO.File]::Delete($item.FullName)
      }
    } catch {
      $failed++
    }
  }
  return $failed
}
