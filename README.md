# windows-disk-cleanup

An Agent Skill (compatible with [`npx skills`](https://github.com/vercel-labs/skills) / [agentskills.io](https://agentskills.io)) for auditing, reclaiming, and safely relocating local storage on Windows 10/11 drives.

## Install

Once pushed to GitHub:

```bash
# Install into your agent(s)
npx skills add https://github.com/AnggaFirmansyah/windows-disk-cleanup

# Global non-interactive install
npx skills add https://github.com/AnggaFirmansyah/windows-disk-cleanup -g -y

# Inspect without installing
npx skills add https://github.com/AnggaFirmansyah/windows-disk-cleanup --list
```

## What It Does

1. **Accurate baseline** — uses `Get-Volume` (`SizeRemaining / Size`) alongside `Get-PSDrive` so low-disk warnings (<10% free) are reported accurately.
2. **Fast, junction-aware scanning** — `scripts/scan-space.ps1` uses `robocopy /L /S /XJ` instead of slow `du`, `dir /s`, or `.NET` walks, resolves NTFS junction targets via `fsutil`, and flags unreadable elevated-only directories instead of treating them as zero.
3. **Prioritized audit matrix** — `references/cleanup-targets.md` covers safe caches, admin-only targets (`Installer` via PatchCleanerPS, `WinSxS` via DISM, `DriverStore` via `pnputil`, `pagefile.sys` peak sizing), and user-decision items with honest permanent vs. temporary verdicts.
4. **Tiered safe execution** — `scripts/reclaim.ps1` supports `-DryRun`, `-ListFile`, graceful process shutdown, active-installer guards, protected OS-path/junction blocklists, and before/after volume deltas.
5. **Verified cross-volume relocation** — `scripts/move-junction.ps1` copies with `robocopy /E /XJ`, checks byte + file-count parity, rolls back if source files are locked, creates an NTFS junction (no admin needed), and verifies read-through with `-Probe`.

## Requirements

- Windows 10 or 11
- PowerShell 5.1+
- Built-in utilities: `robocopy`, `fsutil`, `DISM`, `pnputil`

## Structure

```text
.
├── SKILL.md
├── README.md
├── LICENSE
├── references/
│   └── cleanup-targets.md
└── scripts/
    ├── scan-space.ps1
    ├── reclaim.ps1
    └── move-junction.ps1
```

## License

MIT
