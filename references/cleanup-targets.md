# Windows Cleanup Targets

Order is the order to audit, not the order to delete. Measure every candidate with `scripts/scan-space.ps1` or `robocopy /L /S /XJ` before quoting a size.

| Location | Typical size | Safe? | Admin? | Consequence / handling |
|---|---|---|---|---|
| `C:\Windows\Installer` | 5-20 GB | Mostly orphans | yes | MSI/MSP payloads. Hand-deleting breaks repair/uninstall. Use `PatchCleanerPS` (github.com/jackharvest/PatchCleanerPS): run `-AutoDryAll -ExcludeVendors 'Microsoft','Adobe'` first (dry run works unelevated and gives the orphan count), then `-AutoAll` elevated. Live runs call `Checkpoint-Computer` first and abort if it fails, so a new restore point can offset the reclaim (patch out or note up front). Unelevated runs cannot create `C:\Temp` logs, yielding only a summary. |
| `C:\Windows\WinSxS` | 8-15 GB | via DISM only | yes | Run `DISM /Online /Cleanup-Image /StartComponentCleanup /ResetBase` (commonly 2-4 GB). `/ResetBase` forfeits uninstalling previously installed updates. |
| `C:\Windows\System32\DriverStore\FileRepository` | 4-10 GB | Old packages only | yes | Enumerate with `pnputil /enum-drivers` and remove superseded third-party packages with `pnputil /delete-driver oemXX.inf`. Never delete the directory contents wholesale. |
| `pagefile.sys` (+ `swapfile.sys`) | 4-20 GB | Resize | yes | Compare `AllocatedBaseSize` with `PeakUsage` via `Win32_PageFileUsage`. Set a fixed size (e.g., 4-8 GB) via registry `PagingFiles` or host on another volume. Needs reboot. |
| `hiberfil.sys` | ~40-50% of RAM | Delete if unused | yes | Absent once hibernation is off (`powercfg /a`) — verify before promising. Disable with `powercfg -h off` only if hibernate/Fast Startup are unwanted. |
| `%LOCALAPPDATA%\CrashDumps` | 0.1-1 GB | yes | no | `.dmp` crash files; only needed for post-mortem debugging. |
| `%LOCALAPPDATA%\Temp`, `C:\Windows\Temp` | 0-2 GB | yes | no | Locked files are skipped. Never wipe while `msiexec`, `TiWorker`, `TrustedInstaller`, or `setup` are running. |
| `C:\Windows\SoftwareDistribution\Download` | 0-5 GB | yes | yes | Windows Update cache; often already clean on maintained hosts. |
| `C:\ProgramData\Package Cache` | 0.5-3 GB | Carefully | yes | Installer payload caches (Visual Studio, VC++ redistributables). Removing breaks repair/modify of those installers. |
| `%LOCALAPPDATA%\*-updater` | 0.1-0.5 GB each | yes | no | Electron/Squirrel downloaded update payloads. Apps re-download on next update; often the best no-admin win on dev machines. Quit the app first or it re-downloads mid-cleanup. |
| `%LOCALAPPDATA%\NVIDIA\DXCache`, `GLCache` | 1-4 GB | yes | no | GPU shader caches. Clear instantly but **regrow** within weeks; expect brief first-launch stutter. Temporary win only. |
| `%LOCALAPPDATA%\NVIDIA Corporation`, `C:\ProgramData\NVIDIA*` | 1-4 GB | Installer leftovers | sometimes | Driver download/extraction caches, not the active driver itself. |
| Chrome/Edge profile (`%LOCALAPPDATA%\Google\Chrome`, `...\Microsoft\Edge`) | 1-6 GB | Cache only | no | Profiles hold history, extensions, and local storage. Clear cache/site data in-app; never delete the profile folder. |
| `%LOCALAPPDATA%\Packages` (UWP/Store) | 1-3 GB | Per-app | no | Store app state — reset/clear per app, never wholesale. |
| `~/.cache`, `~/.gradle`, `~/.m2`, `~/.nuget`, `~/.cargo`, `~/go/pkg/mod`, `%LOCALAPPDATA%\uv\cache`, `%LOCALAPPDATA%\npm-cache` | 0-10 GB | yes | no | Regenerable; next build/install re-downloads. Check `~/.cache` for multi-GB model weights or runtimes (`huggingface`, etc.) and flag them before wiping. |
| `%APPDATA%\npm`, `%LOCALAPPDATA%\Programs\Python*` | 0.5-4 GB each | No — real installs | no | Global packages and interpreter installs. Prune via `npm ls -g` / proper uninstallers; multiple interpreter versions are an uninstall decision, not cache cleanup. |
| `%LOCALAPPDATA%\Docker`, `...\wsl\*.vhdx` | 2-40 GB | Compact / move | yes | Compact with `wsl --manage <distro> --set-sparse true` or `Optimize-VHD`; prune layers with `docker system prune -a`; relocate the Docker data root rather than deleting active images. |
| `~/.android\avd`, `%LOCALAPPDATA%\Android\Sdk` | 5-20 GB each | Move, don't delete | no | Emulator images and SDKs. Relocate via `ANDROID_USER_HOME` or junction; remove unused AVDs by name via `emulator -delete-avd`. |
| Game clients (`Steam`, `Roblox`, `Riot Client`, etc.) | 0.5-100+ GB | Uninstall | no | User decision via proper uninstaller. |
| Media/chat apps (CapCut, Zoom, Figma, Discord) | 1-4 GB each | Cache vs content | no | Editing and chat apps cache proxies/media. Clear in-app cache first; uninstall only on explicit request. |
| `C:\Windows.old`, `$Recycle.Bin` | 0-20 GB | yes | no/yes | Handle `Windows.old` via Disk Cleanup (`cleanmgr`). On secondary volumes, `Clear-RecycleBin -DriveLetter <X> -Force` can error and leave data — re-measure `$RECYCLE.BIN` afterward. |
| System Restore (`vssadmin list shadowstorage`) | 0-10% of volume | Resize | yes | Inspect before changing; cap with `vssadmin resize shadowstorage /for=C: /on=C: /maxsize=5%`. |

## Secondary-Volume Categories

When auditing a secondary drive (e.g., `D:`), classify top-level folders by role before proposing action:

- **Live junction targets & project roots:** Never delete. Deleting breaks apps whose `C:` paths are junctions pointing here.
- **Package/build caches** (`npm`, `pip`, `gradle`, `playwright`, `go-build`): Safe temporary wins; next build re-downloads.
- **Model weights vs runtimes** (e.g., Hugging Face, Ollama): Keep runtime binaries (`lib`); remove only unused models via the tool's CLI (e.g., `ollama rm`) or warn before wiping multi-GB downloads.
- **Extracted vendor driver installers** (`Drivers`): Safe to delete once installed; re-downloadable payloads, not active drivers.
- **`DeliveryOptimization\Cache`:** Windows Update P2P cache; partly SYSTEM-owned (unelevated cleanup frees only part of it).
- **WSL / Docker `.vhdx`:** Compact or prune; do not hand-delete.
- **Relocated app triplets:** Treat app dir + roaming data + workspace dir as one unit.
- **Duplicate toolchains** (multiple JDKs, Python distros, Build Tools): Consolidation is a user decision, not cache cleanup.
- **Access-denied SYSTEM/ACL folders:** Report as "unknown size, needs elevation", never as zero.
- **Overlapping junctions:** Individual folder totals may sum higher than total volume usage — quote per-folder sizes, not their sum as volume usage.

## Verification & Survey Commands

```powershell
# Elevation check
([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

# Authoritative free space & percent free of total
Get-Volume | Where-Object { $_.DriveLetter } | Select-Object DriveLetter,
  @{n='UsedGB';e={[math]::Round(($_.Size - $_.SizeRemaining)/1GB,2)}},
  @{n='FreeGB';e={[math]::Round($_.SizeRemaining/1GB,2)}},
  @{n='PctFree';e={[math]::Round($_.SizeRemaining/$_.Size*100,1)}}

# Pagefile allocated vs actual peak
Get-CimInstance Win32_PageFileUsage | Select-Object Name, AllocatedBaseSize, PeakUsage

# Hibernation status
powercfg /a

# Junction inspection & physical identity check
$i = Get-Item -LiteralPath $p -Force
[bool](([int]$i.Attributes) -band [int][System.IO.FileAttributes]::ReparsePoint)
fsutil reparsepoint query "$p"
fsutil file queryfileid "$pathA"; fsutil file queryfileid "$pathB"

# Elevated read-only surveys (run in Administrator PowerShell)
vssadmin list shadowstorage
DISM /Online /Cleanup-Image /AnalyzeComponentStore
pnputil /enum-drivers
```
