---
name: windows-disk-cleanup
description: "Audit, reclaim, and safely relocate storage on Windows drives. Use when a Windows drive is full or low on space, when investigating where disk space went, when confirming whether a folder is a real directory or a junction, when planning tiered disk cleanup (no-admin, admin, or user decisions), or when moving large toolchains or apps to another volume behind NTFS junctions."
license: MIT
compatibility: Windows 10/11 with PowerShell 5.1+ (uses built-in robocopy, fsutil, Get-PSDrive, Get-Volume, DISM, pnputil)
metadata:
  author: community
  version: "2.0.0"
---

# Windows Disk Cleanup

Measure disk usage accurately on Windows, reclaim space safely in risk-ordered tiers, and relocate large active folders to a secondary volume behind NTFS junctions without breaking installed apps or toolchains.

## When to Use

- Freeing space on a Windows drive or diagnosing a low-disk warning.
- Explaining where storage went or verifying whether a relocation actually freed space on the source volume.
- Checking whether a directory is real data, an NTFS junction/reparse point, or load-bearing.
- Predicting what breaks, regenerates, or needs elevation/reboot before deleting anything.

## Non-Negotiables

- **Measure before advising.** Never quote a reclaimable size that was not measured in the current session.
- **Give every item a verdict:** permanent win, temporary (regrows), admin-required, or data-loss / uninstall decision. State the exact consequence (re-download, first-launch stutter, broken repair, app restart, or reboot).
- **Report real volume delta.** Measure free space with `Get-PSDrive` and `Get-Volume` before and after cleanup, and report both the volume delta and any leftovers (locked files).
- **Prefer relocating over deleting** for tools still in active use (SDKs, emulators, AVDs, IDE trees, dataset/model caches). Moving behind an NTFS junction is reversible and avoids multi-GB re-downloads.
- **Ask before touching user content** (videos, documents, projects, active app data). Never bundle deletions into a read-only survey.
- **Work tier by tier.** Present the measured plan once, then offer one explicit tier at a time with its expected free-after figure.

## Workflow

### 1. Capture the Baseline

Run `scripts/scan-space.ps1` or query both `Get-PSDrive` and `Get-Volume`:

```powershell
Get-Volume | Where-Object { $_.DriveLetter } | ForEach-Object {
  '{0}: used={1:N2} GB free={2:N2} GB total={3:N2} GB ({4:N1}% free)' -f `
    $_.DriveLetter, (($_.Size - $_.SizeRemaining)/1GB), ($_.SizeRemaining/1GB), ($_.Size/1GB), ($_.SizeRemaining/$_.Size*100)
}
```

- Record **percent free of total** (`SizeRemaining / Size`), not `Free / Used` (which overstates headroom). Windows raises its low-disk warning below 10% free, so crossing that threshold often explains "suddenly full" complaints.
- Check secondary volume headroom before recommending any move.

### 2. Scan Fast with `robocopy /L /S /XJ`

Run the bundled scanner instead of `du`, `dir /s`, or `.NET` directory walks:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/scan-space.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/scan-space.ps1 -Root 'C:\Windows' -MinMB 400 -BigFileMB 0
```

- Invoke `-File` with **one `-Root` per call**. Passing comma-separated arrays through `powershell.exe -File` binds poorly and silently skips roots.
- `/XJ` skips junction points so sizes reflect real bytes on that volume.
- Note any directory reported as `UNKNOWN (access denied / needs elevation)` — never report it as empty or zero.

### 3. Eliminate Phantom Sizes (Junction Check)

Confirm whether any large path is an NTFS junction or reparse point before adding it to totals or planning deletion:

```powershell
$i = Get-Item -LiteralPath $p -Force
[bool](([int]$i.Attributes) -band [int][System.IO.FileAttributes]::ReparsePoint)
fsutil reparsepoint query "$p"
fsutil file queryfileid "$pathA"; fsutil file queryfileid "$pathB"
```

- Use `fsutil reparsepoint query` for link targets (`Get-Item .Target` can return stale or misleading paths inside junctioned trees).
- Two paths sharing the same `fsutil file queryfileid` point to the same physical bytes.
- Never quote the sum of folder sizes as a volume total when junctions overlap.

### 4. Audit Real Targets

Work through `references/cleanup-targets.md`. Measure each candidate with `robocopy /L /S /XJ` (or `scripts/scan-space.ps1`) and drop near-zero entries instead of padding the plan.

### 5. Present a Ranked, Measured Plan

- Provide one table: item, measured size, verdict, admin needed, and one-clause consequence.
- Split actions into three tiers:
  - **Tier 1 — No admin, zero data loss:** updater payloads, crash dumps, safe temp/package caches, shader caches (mark regrowing caches as temporary).
  - **Tier 2 — Admin required:** `C:\Windows\Installer` orphans (PatchCleanerPS), `C:\Windows\WinSxS` (DISM), `DriverStore` superseded packages (`pnputil`), `pagefile.sys` resize, `hiberfil.sys`, System Restore shadow storage, `SoftwareDistribution\Download`.
  - **Tier 3 — User decisions:** uninstalls, unused emulator AVDs, large model weights, duplicate toolchains, cross-volume relocations.
- State the expected free-after number per tier and offer one tier at a time.
- If the current shell is **not elevated** (`([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)` is `False`), hand Tier 2 over as **two separate paste-able blocks**:
  1. Read-only survey block (sizes of invisible folders, `vssadmin list shadowstorage`, `DISM /Online /Cleanup-Image /AnalyzeComponentStore`, `PatchCleanerPS -AutoDryAll`, `Win32_PageFileUsage`), explaining what each proves.
  2. Change block, ordered safest to least safe, with irreversible steps last. Never mix deletions into the survey block.

### 6. Execute and Verify

Write one full path per line in a temp targets file (`#` comments allowed). Preview it, show the user the exact list and sizes, and add `-Apply` only after they agree to that list:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/reclaim.ps1 -ListFile targets.txt -Json
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/reclaim.ps1 -ListFile targets.txt -Json -Apply
```

- **Nothing is deleted without `-Apply`.** The script deletes the *contents* of each target and keeps the folder.
- `-KillProcess chrome` closes an app politely before cleaning. It never forces an app to close. Ask the user first, because they may have unsaved work.
- The input and output format is in `schemas/reclaim.tool.json`. `status` is `ok` (exit 0), `invalid_input` (exit 1, nothing touched), or `partial` (exit 2).
- Report `freed_mb` per folder and `delta_mb` per drive. Never report `had_mb` as space that was freed.

Read the `code` of every target and act on it:

| Code | Meaning | What to do |
|---|---|---|
| `PREVIEW`, `CLEANED` | Worked | Report the numbers |
| `FILES_LOCKED` | An app is using some files | Ask the user to close it, then retry once |
| `INSTALLER_ACTIVE` | An installer is running | Wait, then retry once |
| `SIZE_UNKNOWN` | The folder could not be read | Say it needs elevation. Never report it as zero |
| `NOT_FOUND`, `INVALID_PATH` | Wrong path | Fix the path. Do not guess a similar one |
| `LINK_PATH` | The path goes through a link | Check the real location with the user first |
| `PROTECTED_PATH` | System or personal folder | Stop. Do not look for a way around it |

Retry only when `retryable` is `true`, and only once. If the same code comes back, stop and explain it to the user.

### 7. Relocate Large Active Trees Durably

Use `scripts/move-junction.ps1` instead of hand-typing relocation steps:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/move-junction.ps1 `
  -Src 'C:\Users\<user>\AppData\Local\Programs\MyApp' `
  -Dst 'D:\MyApp\app' `
  -Probe 'MyApp.exe'
```

The script enforces the safe order:
1. Refuse if the source is missing, a root, or already a link; refuse if the destination is non-empty or nested inside the source.
2. Copy with `robocopy /E /XJ /R:1 /W:1` and abort if exit code >= 8.
3. Verify bytes within 0.5 MB **and** exact file count (aborting if source count is 0).
4. Rename the source. If a file is in use, Windows refuses the rename, so the script stops with the source still complete.
5. Create the NTFS junction (`New-Item -ItemType Junction`, no admin required) and verify read-through via `fsutil` and `-Probe`.
6. Delete the renamed source only after the junction works.

**Installed Electron apps:** relocate all three trees as separate junctions — `%LOCALAPPDATA%\Programs\<app>`, `%APPDATA%\<app>`, and `~\<app>`. Keep the program folder as a sibling of its data (e.g. `D:\<App>\app` alongside `D:\<App>\repos`) so uninstalling removes only the app. Registry uninstall entries and shortcuts keep resolving through the links. Delete `%LOCALAPPDATA%\<app>-updater` rather than relocating it (pure downloaded payload).

**Other durable fixes:** point toolchain env vars at the larger volume (`ANDROID_USER_HOME`, Docker data root, model/package caches) and enable Windows Storage Sense.

## Windows Pitfalls

- **`C:\Program Files\WindowsApps` and `C:\System Volume Information` are unreadable unelevated.** Tools skip them silently, leaving multi-GB gaps between readable folder sums and `Get-PSDrive`. Name that gap instead of claiming the readable sum equals drive usage.
- **Pagefile WMI resizing can silently fail.** `Win32_PageFileSetting` may revert to system-managed (`0, 0`) after `Set-CimInstance` with no error. Set `HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management` → `PagingFiles` (e.g., `C:\pagefile.sys 4096 4096`), reboot, and verify `Win32_PageFileUsage` (`AllocatedBaseSize` vs `PeakUsage`). Size from peak usage, not RAM.
- **`robocopy` prints `Files :` twice.** `Files : *.*` is the options header and comes first; always select `-Last 1` for `Dirs`, `Files`, and `Bytes`, and reject a zero source count as a parse/path error.
- **Zero-byte `robocopy` output omits the unit letter.** `Bytes : 0 0 0` has no suffix; match `([a-z]*)` and treat an empty unit as raw bytes. Strip commas from file counts (`42,957`).
- **Live apps sabotage cleanup and relocation.** Quit owning apps before deleting updater caches or relocating directories; otherwise open handles block removal or trigger immediate re-downloads.
- **`du`, `dir /s`, and `.NET` recursion mislead or stall.** `du -sm` hangs on large Windows trees and mishandles junctions; `dir /s` double-counts recursive junctions (`AppData\Local\Application Data`, `ProgramData\Application Data`); `.NET` `EnumerateFiles` burns minutes of CPU where `robocopy /L` finishes quickly.
- **Size-sorted top-N listings hide small leftovers.** When asked *what is in* a directory, print an unfiltered listing; rank by size only when hunting the biggest consumers.
- **Scratch scripts get pruned.** Keep reusable PowerShell helpers inside this skill's `scripts/` directory rather than relying on temp folders persisting across sessions.
- **Never hand-delete `C:\Windows\Installer` or `C:\Windows\WinSxS`.** Use `PatchCleanerPS` (dry run first) for Installer orphans and `DISM /Online /Cleanup-Image /StartComponentCleanup /ResetBase` for WinSxS.
- **`%APPDATA%\npm` holds installed global packages, not cache.** `npm cache clean` targets `%LOCALAPPDATA%\npm-cache`. Deleting `%APPDATA%\npm` breaks global CLIs.
- **Regenerable caches are temporary wins.** Shader caches (`DXCache`/`GLCache`) and browser caches regrow; exclude them from permanent-gain estimates.
- **Do not promise unmeasured classics.** Temp, Recycle Bin, `SoftwareDistribution\Download`, and `hiberfil.sys` are often already clean or absent on maintained systems.
- **Secondary-volume Recycle Bin quirk.** `Clear-RecycleBin -DriveLetter <X> -Force` can fail with "system cannot find the path specified" and leave data behind — re-measure `$RECYCLE.BIN` before claiming space freed.
- **Git-bash path mangling.** `cmd //c` and inline PowerShell from bash mangle quoted Windows paths (`C:\C:\...`). Put logic in `.ps1` files and invoke via `powershell.exe -NoProfile -ExecutionPolicy Bypass -File`.

## Supporting Files

- `references/cleanup-targets.md` — prioritized Windows audit targets, verdicts, elevation requirements, multi-volume categories, and verification commands.
- `scripts/scan-space.ps1` — fast junction-aware scanner using `robocopy /L /S /XJ`, `Get-Volume` percent free, `fsutil` link resolution, and optional big-file sweep.
- `scripts/reclaim.ps1` — previews by default, cleans with `-Apply`, and reports the result per folder and per drive, as text or `-Json`.
- `scripts/move-junction.ps1` — verified cross-volume relocator: copy, byte + file-count check, rename, junction, probe, then removal of the old copy.
- `scripts/guards.ps1` — the path rules shared by both scripts.
- `schemas/reclaim.tool.json` — input and output schema for `reclaim.ps1`.
- `tests/run-tests.ps1` — automated tests. `evals/trigger-cases.json` — prompts that should and should not load this skill.
