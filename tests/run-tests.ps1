# Runs without any test framework, on Windows PowerShell 5.1 and PowerShell 7.
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/run-tests.ps1
# Every file is created in a temporary sandbox and removed at the end.
$ErrorActionPreference = 'Stop'
$onWindows = $env:OS -eq 'Windows_NT'
$root = Split-Path -Parent $PSScriptRoot
if (-not $onWindows) { . (Join-Path $PSScriptRoot 'simulate-windows.ps1') }
. (Join-Path $root 'scripts/guards.ps1')
$reclaim = Join-Path $root 'scripts/reclaim.ps1'
$move = Join-Path $root 'scripts/move-junction.ps1'

$script:passed = 0; $script:failures = @(); $script:skipped = 0
function Test([string]$Name, [scriptblock]$Body) {
  try { & $Body; $script:passed++; "ok    $Name" }
  catch { $script:failures += $Name; "FAIL  $Name -> $($_.Exception.Message)" }
}
function Skip([string]$Name, [string]$Why) { $script:skipped++; "skip  $Name ($Why)" }
function Equal($Actual, $Expected) { if ($Actual -ne $Expected) { throw "expected '$Expected', got '$Actual'" } }
function Invoke-Reclaim([hashtable]$Params) {
  $global:LASTEXITCODE = 0
  $text = (& $reclaim @Params -Json) -join "`n"
  $script:exitCode = $LASTEXITCODE
  return $text | ConvertFrom-Json
}

$box = Join-Path $env:LOCALAPPDATA ('wdc-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $box | Out-Null
function New-Folder([string]$Name) {
  $p = "$box\$Name"
  New-Item -ItemType Directory -Path "$p\sub" -Force | Out-Null
  Set-Content -LiteralPath "$p\a.txt" -Value ('x' * 60000)
  Set-Content -LiteralPath "$p\sub\b.txt" -Value ('y' * 60000)
  return $p
}

try {
  '--- path rules ---'
  $mustRefuse = @(
    'C:\', 'D:\', 'C:\Windows', 'c:\windows\', 'C:/Windows', 'C:\Windows\Temp\..', 'C:\Users\me\..\..\Windows',
    'C:\Windows.', '\\?\C:\Windows', 'C:\Windows\System32\drivers', 'C:\Windows\Installer\x', 'C:\Windows\WinSxS',
    'C:\Program Files', 'C:\Program Files (x86)\App', 'C:\ProgramData', 'C:\Users', 'C:\Users\me', 'C:\Users\me\AppData\Local',
    'C:\Users\me\Documents', 'C:\Users\me\Desktop\work', 'C:\Users\me\OneDrive - ITS\tugas', 'C:\$Recycle.Bin',
    'C:\Users\me\AppData\Roaming\npm', 'C:\Users\me\AppData\Local\Google\Chrome\User Data\Default'
  )
  foreach ($p in $mustRefuse) {
    Test "refuses $p" { $c = ConvertTo-CleanPath $p; if (-not $c) { throw 'not recognised' }; if (-not (Get-ProtectedReason $c)) { throw 'allowed' } }
  }
  foreach ($p in @('', 'Temp', '..\Temp', '\\server\share', 'C:\Temp\*', 'C:\PROGRA~1', 'C:\a:stream', '%NOT_A_VARIABLE%\x')) {
    Test "rejects as invalid: '$p'" { if (ConvertTo-CleanPath $p) { throw 'accepted' } }
  }
  $mustAllow = @(
    'C:\Windows\Temp', 'C:\Windows\SoftwareDistribution\Download', 'C:\Users\me\AppData\Local\Temp',
    'C:\Users\me\AppData\Local\CrashDumps', 'C:\Users\me\AppData\Local\npm-cache', 'C:\Users\me\.gradle\caches',
    'C:\Users\me\AppData\Local\Google\Chrome\User Data\Default\Cache', 'D:\build-cache', 'C:\WindowsOldStuff'
  )
  foreach ($p in $mustAllow) {
    Test "allows $p" { $r = Get-ProtectedReason (ConvertTo-CleanPath $p); if ($r) { throw $r } }
  }

  '--- reclaim: input ---'
  Test 'missing list file is an input error' {
    $r = Invoke-Reclaim @{ ListFile = "$box\nope.txt" }
    Equal $r.status 'invalid_input'; Equal $r.error.code 'LIST_NOT_FOUND'; Equal $script:exitCode 1
  }
  Test 'empty list is an input error' {
    Set-Content -LiteralPath "$box\empty.txt" -Value '# only a comment'
    $r = Invoke-Reclaim @{ ListFile = "$box\empty.txt" }
    Equal $r.error.code 'NO_TARGETS'; Equal $script:exitCode 1
  }

  '--- reclaim: preview and apply ---'
  Test 'nothing is deleted without -Apply' {
    $p = New-Folder 'preview'
    $r = Invoke-Reclaim @{ Targets = $p }
    Equal $r.mode 'preview'; Equal $r.targets[0].code 'PREVIEW'; Equal (Test-Path -LiteralPath "$p\a.txt") $true
    if ($r.targets[0].had_mb -le 0) { throw 'size was not measured' }
  }
  Test '-DryRun wins over -Apply' {
    $p = New-Folder 'dryrun'
    $r = Invoke-Reclaim @{ Targets = $p; Apply = $true; DryRun = $true }
    Equal $r.mode 'preview'; Equal (Test-Path -LiteralPath "$p\a.txt") $true
  }
  Test '-Apply empties the folder, keeps it, and reports the size' {
    $p = New-Folder 'apply'
    $r = Invoke-Reclaim @{ Targets = $p; Apply = $true }
    Equal $r.status 'ok'; Equal $r.targets[0].code 'CLEANED'; Equal $r.targets[0].left_mb 0; Equal $script:exitCode 0
    Equal (Test-Path -LiteralPath $p) $true; Equal @(Get-ChildItem -LiteralPath $p -Force).Count 0
  }
  Test 'one bad path does not stop the good one' {
    $p = New-Folder 'mixed'
    Set-Content -LiteralPath "$box\mixed.txt" -Value @('C:\Windows\Temp\..', "$box\missing", $p, $p)
    $r = Invoke-Reclaim @{ ListFile = "$box\mixed.txt"; Apply = $true }
    Equal $r.status 'partial'; Equal $script:exitCode 2
    Equal (($r.targets | ForEach-Object { $_.code }) -join ',') 'PROTECTED_PATH,NOT_FOUND,CLEANED'
  }
  Test 'output has exactly the fields in the schema' {
    $schema = Get-Content -Raw -LiteralPath (Join-Path $root 'schemas/reclaim.tool.json') | ConvertFrom-Json
    $p = New-Folder 'schema'
    $r = Invoke-Reclaim @{ Targets = $p }
    $o = $schema.output_schema
    Equal (($r.PSObject.Properties.Name | Sort-Object) -join ',') (($o.required | Sort-Object) -join ',')
    Equal (($r.targets[0].PSObject.Properties.Name | Sort-Object) -join ',') (($o.properties.targets.items.required | Sort-Object) -join ',')
    if ($o.properties.targets.items.properties.code.enum -notcontains $r.targets[0].code) { throw 'unknown code' }
  }

  '--- reclaim: links and locked files ---'
  $linkType = if ($onWindows) { 'Junction' } else { 'SymbolicLink' }
  Test 'a link inside a target is removed, its content is kept' {
    $keep = New-Folder 'keep1'; $p = New-Folder 'withlink'
    New-Item -ItemType $linkType -Path "$p\link" -Target (Get-Item -LiteralPath $keep).FullName | Out-Null
    $r = Invoke-Reclaim @{ Targets = $p; Apply = $true }
    Equal $r.targets[0].code 'CLEANED'; Equal (Test-Path -LiteralPath "$keep\sub\b.txt") $true
  }
  Test 'a folder below a link is refused' {
    $keep = New-Folder 'keep2'
    New-Item -ItemType $linkType -Path "$box\door" -Target (Get-Item -LiteralPath $keep).FullName | Out-Null
    $r = Invoke-Reclaim @{ Targets = "$box\door\sub"; Apply = $true }
    Equal $r.targets[0].code 'LINK_PATH'; Equal (Test-Path -LiteralPath "$keep\sub\b.txt") $true
  }
  if ($onWindows) {
    Test 'a locked file is reported, not hidden' {
      $p = New-Folder 'locked'
      $h = [IO.File]::Open("$p\a.txt", 'Open', 'Read', 'None')
      try { $r = Invoke-Reclaim @{ Targets = $p; Apply = $true } } finally { $h.Dispose() }
      Equal $r.targets[0].code 'FILES_LOCKED'; Equal $r.targets[0].retryable $true; Equal $script:exitCode 2
    }
  } else { Skip 'a locked file is reported, not hidden' 'needs Windows file locks' }

  '--- move-junction ---'
  if ($onWindows) {
    Test 'moves a folder and leaves a working junction' {
      $p = New-Folder 'move'
      & $move -Src $p -Dst "$box\moved" -Probe 'a.txt' | Out-Null
      Equal $LASTEXITCODE 0; Equal (Test-IsLink $p) $true; Equal (Test-Path -LiteralPath "$p\sub\b.txt") $true
    }
    Test 'a locked source loses no files' {
      $p = New-Folder 'movelocked'
      $h = [IO.File]::Open("$p\a.txt", 'Open', 'Read', 'Read')
      try { & $move -Src $p -Dst "$box\movedlocked" | Out-Null; $code = $LASTEXITCODE } finally { $h.Dispose() }
      Equal $code 2; Equal (Test-Path -LiteralPath "$p\a.txt") $true; Equal (Test-Path -LiteralPath "$p\sub\b.txt") $true
    }
  } else {
    Test 'a source that cannot be renamed loses no files' {
      $p = New-Folder 'movelocked'
      function global:Rename-Item { throw 'in use' }
      try { & $move -Src $p -Dst "$box\movedlocked" | Out-Null; $code = $LASTEXITCODE } finally { Remove-Item function:global:Rename-Item }
      Equal $code 2; Equal (Test-Path -LiteralPath "$p\a.txt") $true; Equal (Test-Path -LiteralPath "$p\sub\b.txt") $true
    }
    Skip 'moves a folder and leaves a working junction' 'needs NTFS junctions'
  }
  Test 'refuses to move a system folder' {
    & $move -Src 'C:\Windows\Temp\..' -Dst "$box\win" | Out-Null
    Equal $LASTEXITCODE 1; Equal (Test-Path -LiteralPath "$box\win") $false
  }
} finally {
  if (Test-Path -LiteralPath $box) {
    [void](Remove-FolderContent (Get-Item -LiteralPath $box -Force))
    Remove-Item -LiteralPath $box -Force -ErrorAction SilentlyContinue
  }
  if (-not $onWindows) { Remove-Item -LiteralPath $global:SimRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

''
"$($script:passed) passed, $($script:failures.Count) failed, $($script:skipped) skipped"
if ($script:failures.Count -gt 0) { exit 1 }
exit 0
