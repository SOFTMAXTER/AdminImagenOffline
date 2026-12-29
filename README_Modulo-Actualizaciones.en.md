# Updates Module — AdminImagenOffline

> 🌐 [Español](README_Modulo-Actualizaciones.md) | **English** · [← Main README](README.en.md)

Integrates offline updates into extracted Windows 10 and Windows 11 media.

The module classifies CAB and MSU packages by internal identities and payload contents, creates a **Preflight** backup before modifying the media, enforces a verifiable servicing order, and generates structured reports for every run.

## Contents

- [Key features](#key-features)
- [Requirements](#requirements)
- [Module location](#module-location)
- [Repository structure](#repository-structure)
- [Recognized categories](#recognized-categories)
- [Usage](#usage)
- [Wizard options](#wizard-options)
- [CBS ordering and reapplication](#cbs-ordering-and-reapplication)
- [Language preservation](#language-preservation)
- [Backup and restore](#backup-and-restore)
- [Verifications](#verifications)
- [Reports and logs](#reports-and-logs)
- [Final screens](#final-screens)
- [Troubleshooting](#troubleshooting)
- [Warnings](#warnings)

## Key features

- Detects media containing `install.wim` and `boot.wim`.
- Classifies CAB and MSU files using internal metadata and package identities, without relying on a hardcoded KB list.
- Selectively extracts metadata from modern WIM-based MSUs in batches (`wimlib-imagex.exe` in 40-path chunks with timeouts and a single-open `wimgapi.dll` fallback), excluding AI/Copilot workload CABs (`*.msix.rif.cab`, `WindowsWorkload.*.cab`) during inspection (including fallback mode).
- Supports either a flat repository or category subfolders.
- Detects UUP/CompDB auxiliary packages and prevents passing them directly to `/Add-Package`.
- Processes LCU chains with checkpoint MSUs when applicable.
- Services `winre.wim` separately and reinjects it into `install.wim`.
- Can update all indexes in `boot.wim`.
- Can apply Setup Dynamic Update to the media root `sources` and to the Windows Setup index of `boot.wim`.
- Automatically reapplies CBS packages already present without uninstalling them.
- Enforces planned ordering and records actual execution order.
- Tolerates normal CBS consolidation and supersedence.
- Handles `WinPE-Rejuv` on modern builds.
- Synchronizes Setup and boot files without downgrading existing file versions.
- Preserves `lang.ini`, language folders, and `TrustedLocales` MUI resources, and safely purges undeclared real Windows culture folders not listed in `sources\lang.ini` across `sources\`, `boot\`, and `efi\microsoft\boot\`.
- Can export a single edition when only one index is selected.
- Can rebuild and optimize all WIMs.
- Can use `wimlib-imagex.exe` to align the internal creation timestamp.
- Can skip full Pre/Post-Commit checks while always keeping final structural verification active.
- Detects Windows 10 ESU-stage LCUs on non-LTSC client images and offers an experimental offline ESU preparation; if declined, stops integration cleanly with an explanation.
- Verifies `winre.wim` integrity using `wimlib-imagex.exe` before reinjecting it.
- Generates JSON and HTML reports (in the active UI language `es`/`en` with localized status tags), DISM logs, and diagnostic ZIP bundles.
- Supports delegated non-interactive servicing from the GUI via `Invoke-AIOUpdateMediaIntegration` (`-SkipPreflightBackup` using a lightweight in-memory locale/path index with no physical backup for ephemeral staging folders, `-NonInteractive` suppressing console prompts and pauses, `-SilentConsole` suppressing console output and running `dism.exe` windowless while preserving `Registro.log` and `DISM_Consola.log`, and `-ProgressCallback` streaming real-time DISM percentages per phase: WinRE, `install.wim`, `boot.wim`, SetupDU, and optimization), used by `Modulo-MotorUUP.ps1` without changing interactive console behavior in `[ 1 ] Actualizaciones`.

## Requirements

- Windows 10 or Windows 11.
- Windows PowerShell 5.1.
- Running as **Administrator**.
- Windows media extracted to a writable local folder.
- `sources\install.wim`.
- Enough free disk space for backup, mounts, MSU staging, and WIM rebuilds.
- No other mounted image active.

### install.esd

This module requires `install.wim`. If your media contains `install.esd`, convert it before running Updates. The Languages module can perform this conversion as part of its workflow.

### ADK

The module detects Windows ADK and uses the newest available DISM version. If ADK is not found, it can fall back to the host OS DISM when appropriate.

### wimlib

`wimlib-imagex.exe` verifies `winre.wim` prior to reinjection, accelerates selective metadata extraction on modern WIM-based MSUs (in 40-path batches with timeout and single-open `wimgapi.dll` fallback), and adjusts internal `CREATIONTIME`. It must exist at:

```text
YourMainFolder\Tools\wimlib\wimlib-imagex.exe
```

or be available on system `PATH`.

Without `wimlib-imagex.exe`, `winre.wim` cannot be verified or reinjected and internal timestamp adjustment (`CREATIONTIME`) is skipped; the rest of the servicing run proceeds normally (using native `wimgapi.dll` fallback to inspect WIM-based MSUs).

## Module location

Expected layout:

```text
YourMainFolder\
├── Script\
│   └── Modulo-Actualizaciones.ps1
├── Actualizaciones\
├── Reportes\
├── Logs\
├── Tools\
│   └── wimlib\
│       └── wimlib-imagex.exe
└── config.json
```

Entry point called by AdminImagenOffline:

```powershell
WindowsUpdate-Menu
```

This module is designed to run inside AdminImagenOffline.

## Repository structure

Default repository:

```text
YourMainFolder\Actualizaciones
```

Optional recommended layout:

```text
Actualizaciones\
├── SSU\
├── LCU\
├── SafeOS\
├── SecureBoot\
├── SetupDU\
├── ESU\
├── Enablement\
├── OS\
├── DotNet\
├── WinPE\
└── Defender\
```

A flat folder is also supported. Subfolders help convey intent, but final classification uses internal metadata whenever available.

## Recognized categories

### SSU

Standalone Servicing Stack Update, or extracted from an LCU when supported by the package format.

### LCU

Latest Cumulative Update. The module can detect a checkpoint MSU chain and apply packages in the required order.

### SafeOS

Windows Recovery Environment update. Processed inside `winre.wim`.

### SecureBoot

Content associated with Secure Boot servicing and UEFI files supported by the module.

### SetupDU

Setup Dynamic Update. Merged into the media's `sources` directory and, when `boot.wim` is updated, also into the Windows Setup index.

### ESU

Extended Security Updates packages. The module does not install or activate ESU licenses.

If the LCU belongs to the Windows 10 ESU stage and the target image is non-LTSC client (builds 19041 to 19045), the module prompts *Prepare offline ESU integration* (*No* by default). If accepted, it applies an experimental, unofficial offline method: inspects state before writing, applies a fixed per-architecture profile (`x64`, `x86`, or `arm64`), modifies the ESU check component inside `install.wim`, and writes a manifest. *Preflight* can restore the media.

A partial, mismatched, or newer state blocks automatic preparation. Licensing or prep packages are integrated separately and do not constitute ESU activation. Passing an offline check does not guarantee boot behavior or future updates.

If you decline preparation, the module stops before modifying the media. Deploy the image, activate ESU through an authorized channel, and install the LCU online, or use a supported LTSC image.

### Enablement

Enablement packages bridging servicing families, such as 26100 and 26200.

### OS

General OS CAB packages. Ambiguous items are surfaced for review.

### DotNet

.NET Framework cumulative updates identified from internal metadata.

### WinPE

Windows PE-specific packages when compatible.

### Defender

Processed as Defender platform or intelligence definitions rather than generic CBS packages.

### Auxiliary

UUP or CompDB files used as rebuild/classification aids. Never passed directly to DISM `/Add-Package`.

## Usage

Open the Updates module from AdminImagenOffline's main menu.

Internal menu (navigate with **↑/↓**, **Enter** to select, and **Backspace** to go back):

```text
Integrate updates
Restore a Preflight backup
```

### Integration workflow

1. Select the root folder of the extracted media.
2. Confirm or choose the updates repository.
3. Review detected tools, categories, and classification.
4. Select one, several, or all `install.wim` indexes.
5. Configure WinRE, `boot.wim`, SetupDU, cleanup, and optimization options.
6. Review the execution plan.
7. Select **Start integration** and press `ENTER` (`Backspace` cancels with no changes).
8. Wait for final verification.
9. Review the summary and press `ENTER` to return to the menu.

## Wizard options

### Update and reinject winre.wim

Extracts `winre.wim` from the corresponding `install.wim` index, integrates SafeOS and packages selected by the automatic policy, verifies, optimizes, and reinjects the result.

The WinRE LCU policy is automatic and depends on target build and SafeOS availability.

### Update boot.wim

Processes all `boot.wim` indexes, preserves boot structure, and synchronizes boot files.

### Apply Setup Dynamic Update

Updates the media `sources` surface. When `boot.wim` is also serviced, SetupDU is integrated into the Setup index as well.

### Automatic reapplication

Packages reported as `Installed`, `InstallPending`, or `Superseded` may be re-submitted to DISM without uninstalling them first.

CBS decides whether to:

- accept reapplication;
- deem it unnecessary;
- report it as not applicable.

### Full Pre/Post-Commit checks

Option *"Run full Pre/Post-Commit checks"* (enabled by default). Generates complete reports before and after commit across `winre.wim`, `install.wim`, and `boot.wim`. If disabled, the final summary notes it while still running final structural verification.

### StartComponentCleanup

Runs component store cleanup on `install.wim` and on surfaces configured by the workflow.

### ResetBase

Consolidates components and prevents uninstalling superseded updates afterward.

### Rebuild and optimize WIM

Exports indexes with maximum compression and verifies file replacement.

### CREATIONTIME

When `wimlib-imagex.exe` is available, aligns internal creation time with `LASTMODIFICATIONTIME`.

## CBS ordering and reapplication

The module builds a per-context execution plan and logs:

- planned position;
- executed position;
- category;
- package;
- detected CBS dependencies;
- constraints;
- final state (`Applied`, `Reapplied`, etc.).

A typical sequence may look like:

```text
SSU → ESU → LCU checkpoint → LCU final → Enablement → DotNet
```

Exact ordering depends on detected package identities and relationships. The module never uses a static KB list to decide sequence order.

In `install.wim` and `boot.wim`, an *Enablement* package is always scheduled after the LCU chain that provides its required CBS level (explicit ordering policy). The same family identity governs both package selection and staging.

### Supersedence

After an LCU, CBS may retire, consolidate, or mark older packages as superseded. This is not automatically treated as an error; verification compares operations, expected identities, live CBS inventory, and semantic evidence.

## Language preservation

Before modifying media, the Preflight backup captures a language policy derived from `sources\lang.ini`.

Example:

```json
"LocalePolicy": "LangIni",
"TrustedLocales": [
  "en-us",
  "es-mx"
]
```

Languages declared in `sources\lang.ini` define the `TrustedLocales` permitted in `sources\`, `boot\`, and `efi\microsoft\boot\`. During media servicing, any folder corresponding to a real Windows culture not listed in `sources\lang.ini` across those three surfaces is safely purged, while custom or helper folders that are not real culture tags remain untouched.

After SetupDU and `boot.wim` servicing, the module separately checks:

- expected TrustedLocales across `sources\`, `boot\`, and `efi\microsoft\boot\`;
- `sources\lang.ini` contents;
- localized folders (no foreign cultures outside `lang.ini`);
- MUI file counts;
- essential Windows Setup resources.

This validation is structural and never mixed with CBS package inventory.

## Backup and restore

Before the first mount, a backup is created outside the media root so a future ISO build does not accidentally bundle backups, similar to:

```text
C:\AdminImagenOffline_Backup\WIN11\YYYYMMdd_HHmmss\Preflight
```

The Schema 3 manifest records:

- media root;
- `AllFiles` coverage;
- TrustedLocales;
- per-file SHA-256;
- aggregate index hash;
- file count;
- total size.

### Compact output

All files are copied and verified, while the console keeps persistent display focused mainly on `boot.wim`, `install.wim`, and the summary.

### Manual restore

Select **Restore a Preflight backup** in the internal menu.

Available scopes (navigate with **↑/↓** and **Enter**):

```text
Restore all backed-up media
Restore install.wim only
Restore boot.wim only
Restore Setup, sources and boot files
```

To confirm, type exactly (depending on active UI language):

```text
RESTORE
```

### Automatic rollback after failure

If an error occurs after media changes have begun, the module offers to restore from Preflight and verifies the restoration before continuing.

## Verifications

Depending on context, the module checks:

- DISM exit code;
- planned vs. executed operations;
- expected package identities;
- CBS inventory before and after;
- observed CBS family;
- newly added packages;
- retired or consolidated packages;
- persistence after commit;
- `winre.wim` integrity via wimlib prior to reinjection;
- reinjected `winre.wim` hash parity;
- final `install.wim` structure;
- final `boot.wim` structure;
- versions and architecture;
- TrustedLocales, `lang.ini`, and MUI preservation;
- SetupDU application;
- boot file synchronization.

Reports distinguish clearly between:

- final image version;
- observed CBS family.

They should not be assumed to be identical.

## Reports and logs

Standard outputs:

```text
YourMainFolder\
├── Reportes\
│   └── Actualizaciones\
│       ├── Resultado_AIOU_YYYYMMDD_HHMMSS.json
│       └── Resultado_AIOU_YYYYMMDD_HHMMSS.html
└── Logs\
    └── Actualizaciones_YYYYMMDD_HHMMSS.log
```

Diagnostics:

```text
YourMainFolder\Reportes\Diagnosticos\Actualizaciones\
└── Diagnostico_AIOU_YYYYMMDD_HHMMSS.zip
```

The HTML report (`Resultado_AIOU_YYYYMMDD_HHMMSS.html`) is generated in the active UI language (`es`/`en`), with `lang` attribute, headers, table columns, signature states, and localized status badges for every execution and verification outcome.

On error, the diagnostic ZIP captures `Error.txt`, JSON/HTML failure reports, `DISM_MountedImageInfo.txt`, `Preflight_manifest.json` (if a backup exists), and the `Logs` folder with session DISM logs, `DISM_Consola.log`, and `AdminImagenOffline.log`. If compression fails, the uncompressed `Diagnostico_AIOU_*` folder is kept.

Per-operation temporary DISM logs are removed automatically on success and preserved under `Logs\` if a DISM step fails. Likewise, when restoring protected boot/system files (`bootmgr`, `bootmgr.efi`, etc.), verification compares equivalent SDDL descriptors (`D:P` vs. `D:PAI` added by NTFS/`Set-Acl`) to prevent false permission errors and unnecessary rollbacks.

Reports include:

- overall status;
- duration;
- package inventory;
- final images;
- CBS ordering;
- verification checks;
- completed operations;
- backup used;
- error and phase, when applicable.

## Final screens

The module always shows a mandatory summary screen on:

- success;
- error;
- cancellation;
- restore.

The summary screen displays:

- status;
- phase;
- media path;
- backup path;
- restore status;
- diagnostics path;
- reports;
- DISM log;
- error line;
- completed operations.

The module waits for `ENTER` before returning to the main menu.

## Troubleshooting

### Repository contains Auxiliary CABs

UUP/CompDB files classified as `Auxiliary` are not errors. They act as supporting files and are not sent directly to `/Add-Package`.

### An already-present package is reapplied

This is intentional behavior. The module submits it to DISM again without uninstalling and records the result.

### The WIM keeps a different image version than the CBS family

This can be normal in shared servicing baselines, such as a `26200` image reporting CBS family `26100`. Reports show both values separately.

### WinPE-Rejuv reappears

CBS may retain or reset a neutral identity during servicing. The module checks exact identities and consolidates notices. Check the final report before treating this as an error.

### CREATIONTIME option does not appear

Place `wimlib-imagex.exe` in `Tools\wimlib` or add it to `PATH`. It is required to verify `winre.wim` prior to reinjection: without `wimlib-imagex.exe`, `winre.wim` cannot be verified or reinjected and `CREATIONTIME` alignment is skipped (while the rest of integration proceeds).

### install.esd is rejected

Convert the media to `install.wim` before running this module.

### The process takes a long time

The slowest stages are typically:

- large LCUs;
- committing `install.wim`;
- mount verification;
- rebuilding with maximum compression;
- full SHA-256 backup.

Do not close the console while DISM is working.

### The module jumped back to the menu after an error

Current builds always show a final summary and wait for `ENTER`. Verify you are running the latest `Modulo-Actualizaciones.ps1`.

### Stopped due to an ESU-stage LCU

This is a safety guard, not a bug. See the *ESU* entry under [Recognized categories](#recognized-categories) for supported options.

## Warnings

- Keep the Preflight backup until you test the resulting media.
- Do not interrupt DISM during mount, commit, export, or restore.
- `ResetBase` prevents uninstalling consolidated updates.
- ESU packages remain subject to licensing and activation requirements.
