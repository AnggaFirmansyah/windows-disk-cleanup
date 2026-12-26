# windows-disk-cleanup

An Agent Skill (compatible with [`npx skills`](https://github.com/vercel-labs/skills) / [agentskills.io](https://agentskills.io)) for auditing, reclaiming, and safely relocating local storage on Windows 10/11 drives.

## Demo

### Agent Chat Workflow

Ask your coding agent naturally (no need to mention the skill name) — it runs a read-only audit and preview first, reports measured sizes per tier, and waits for approval before deleting anything:

![Prompt triggering windows-disk-cleanup read-only audit](images/chat-demo.png)

![Measured disk baseline with junction detection and access-denied gap reporting](images/chat-demo-baseline.png)

![Ranked tiered cleanup plan with measured sizes, verdicts, and consequences](images/chat-demo-plan.png)

### Under the Hood: CLI Preview, Path Guards, JSON Output & Tests

![windows-disk-cleanup v2.0.0 demo showing safe preview mode, path traversal guards, JSON output, and 54/54 passing tests](images/demo.png)

## Install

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
4. **Tiered safe execution** — `scripts/reclaim.ps1` only previews until you add `-Apply`, refuses system and personal folders, and reports the measured result per folder and per drive.
5. **Verified cross-volume relocation** — `scripts/move-junction.ps1` copies with `robocopy /E /XJ`, checks byte + file-count parity, creates an NTFS junction (no admin needed), and deletes the original only after the junction works.

## Use It as an Agent Tool

`schemas/reclaim.tool.json` describes the input and output. With `-Json`, every folder gets a status and a code the agent can act on. For example, a list with one protected path returns:

```json
{
  "path": "C:\\Windows",
  "status": "refused",
  "code": "PROTECTED_PATH",
  "message": "Refused: Windows system folder.",
  "retryable": false,
  "had_mb": null,
  "freed_mb": null,
  "left_mb": null
}
```

## Tests

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/run-tests.ps1
```

The tests need no extra modules. They create a temporary sandbox, and GitHub Actions runs them on Windows with PowerShell 5.1 and 7. On Linux and macOS, Windows commands are simulated and the tests that need real file locks or junctions are skipped.

`evals/trigger-cases.json` has 16 prompts for checking that an agent loads this skill at the right time.

## Changes in 2.0.0

- **Fixed data loss in `move-junction.ps1`.** In 1.0.0, a locked source file made the script delete the copy after part of the source was already gone.
- **Fixed path checks in `reclaim.ps1`.** Paths such as `C:\Windows\Temp\..`, `C:/Windows`, and `Documents` are now refused.
- **Breaking:** `reclaim.ps1` previews by default. Add `-Apply` to delete.
- `-KillProcess` no longer forces an app to close.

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
├── .github/workflows/test.yml
├── .gitignore
├── evals/trigger-cases.json
├── images/
│   ├── chat-demo.png
│   ├── chat-demo-baseline.png
│   ├── chat-demo-plan.png
│   └── demo.png
├── references/cleanup-targets.md
├── schemas/reclaim.tool.json
├── scripts/
│   ├── guards.ps1
│   ├── move-junction.ps1
│   ├── reclaim.ps1
│   └── scan-space.ps1
└── tests/
    ├── run-tests.ps1
    └── simulate-windows.ps1
```

## License

MIT
