# Lets the tests run on Linux or macOS. It maps C: to a temp folder and replaces the
# Windows-only commands. It checks the logic only. The real check is the Windows run in CI.
$global:SimRoot = Join-Path ([IO.Path]::GetTempPath()) ('wdc-sim-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $global:SimRoot | Out-Null
New-PSDrive -Name C -PSProvider FileSystem -Root $global:SimRoot -Scope Global | Out-Null
$env:TEMP = [IO.Path]::GetTempPath()
$env:LOCALAPPDATA = 'C:\Users\tester\AppData\Local'
New-Item -ItemType Directory -Path $env:LOCALAPPDATA -Force | Out-Null

function global:robocopy {
  $src, $dst = $args[0], $args[1]
  if ($args -contains '/L') {
    $files = @(Get-ChildItem -LiteralPath $src -Recurse -File -Force)
    $bytes = [long]($files | Measure-Object Length -Sum).Sum
    '    Files : *.*'
    "    Files :   $($files.Count)   $($files.Count)"
    "    Bytes :   $bytes   $bytes"
  } else {
    New-Item -ItemType Directory -Force -Path $dst | Out-Null
    Get-ChildItem -LiteralPath $src -Force | Copy-Item -Destination $dst -Recurse -Force
  }
  $global:LASTEXITCODE = 0
}
function global:Get-Volume { [pscustomobject]@{ DriveLetter = 'C'; Size = 100GB; SizeRemaining = 40GB } }
