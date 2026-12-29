# Languages Module — AdminImagenOffline

> 🌐 [Español](README_Modulo-Lenguajes.md) | **English** · [← Main README](README.en.md)

Integrates Language Packs, Language Features on Demand, and localized resources into extracted Windows 10 and Windows 11 media.

The module works transactionally: before the first change it creates a **Preflight** backup, verifies all files with SHA-256, and can restore the media if an operation fails.

## Contents

- [Key features](#key-features)
- [Requirements](#requirements)
- [Module location](#module-location)
- [Repository structure](#repository-structure)
- [Usage](#usage)
- [Wizard options](#wizard-options)
- [WinPE compatibility](#winpe-compatibility)
- [East Asian languages](#east-asian-languages)
- [Backup and restore](#backup-and-restore)
- [Verifications](#verifications)
- [Reports and logs](#reports-and-logs)
- [Final screens](#final-screens)
- [Troubleshooting](#troubleshooting)
- [Warnings](#warnings)

## Key features

- Detects `install.wim` or converts `install.esd` to WIM before servicing.
- Allows selecting one, several, or all `install.wim` indexes.
- Identifies CAB or ESD language packages via internal metadata and `.mum` manifests (`<assemblyIdentity>`, `<declareCapability>/<capabilityIdentity>`, and `<satelliteInfo>`), regardless of file naming or folder layout.
- Detects and orders Language Features on Demand by CBS identity.
- Detects Windows ADK, WinPE Add-on, and the newest available DISM binary.
- Validates language, architecture, and build family before modifying the media.
- Installs the Language Pack first, followed by dependent features.
- Can update `winre.wim` when compatible WinPE components exist.
- Can update all `boot.wim` indexes.
- Identifies the Windows Setup index via metadata, WinPE Setup packages, `setup.exe`, `winpeshl.ini`, and a safe fallback to index 2.
- Generates and synchronizes `sources\lang.ini`.
- Copies Windows Setup MUI resources.
- Applies a compatibility mode when no matching-family WinPE Add-on exists.
- Verifies CBS packages, `/Get-Intl`, `lang.ini`, and MUI resources pre- and post-commit.
- Can keep the existing default language or set a new default UI language.
- Can export a single edition when only one index is selected.
- Can rebuild WIMs with maximum compression.
- Blocks editions that restrict extra languages (`SingleLanguage`, `CountrySpecific`) and mixed Client/Server selections.
- Ensures East Asian fonts (`ja-JP`, `ko-KR`, `zh-CN`, `zh-HK`, `zh-TW`) in `boot.wim`.
- Generates JSON and HTML reports (in the active UI language `es`/`en` with phase tracking, accurate status tags, and failure error section), DISM logs, and diagnostic ZIP bundles.

## Requirements

- Windows 10 or Windows 11.
- Windows PowerShell 5.1.
- Running as **Administrator**.
- Windows media extracted to a writable local folder.
- Sufficient free space for:
  - Preflight backup;
  - temporary mounts;
  - WIM rebuilds;
  - ESD and CAB extraction.
- No other WIM image mounted by AdminImagenOffline or DISM.

### ADK and WinPE Add-on

The module can use inbox system DISM, but detects and prefers a newer DISM version from Windows ADK.

For complete WinPE localization, the WinPE Add-on must match:

- media architecture;
- selected language;
- compatible build family.

An incompatible WinPE Add-on is never forced into the image.

### wimlib (recommended optional tool)

If `wimlib-imagex.exe` is present at:

```text
YourMainFolder\Tools\wimlib\wimlib-imagex.exe
```

or on system `PATH`, the module uses it to:

- accelerate CBS inspection of `install.wim` and `boot.wim`;
- act as a fallback reader for boot index (`dwBootIndex`) when the binary MSWIM header cannot be read directly;
- speed up selective `.esd` metadata extraction in a single pass: if the image contains `update.mum`, extracts only that manifest and `langcfg.ini`; otherwise extracts up to 20 `.mum` files, prioritizing language manifests (`languagepack`, `common-foundation`, `languagefeatures`, `winpe`) and shallowest paths.

Every `wimlib-imagex.exe` call enforces explicit timeouts (60 s default; 20 s for `info` and 30 s for `dir`/`extract`). If `wimlib-imagex.exe` is missing, times out, or fails, the module automatically falls back to native DISM (`/Apply-Image`).

## Module location

Expected layout:

```text
YourMainFolder\
├── Script\
│   └── Modulo-Lenguajes.ps1
├── Lenguajes\
├── Reportes\
├── Logs\
├── Tools\
│   └── wimlib\
│       └── wimlib-imagex.exe
└── config.json
```

Entry point used by AdminImagenOffline:

```powershell
LanguagePack-Menu
```

The module is designed to be loaded by AdminImagenOffline. Running it standalone without initializing main script variables and directories is not recommended.

## Repository structure

Default repository:

```text
YourMainFolder\Lenguajes
```

> 💡 **Direct UUP download:** you can also download standalone Language Packs (`Client-LanguagePack` `.esd`) and language FODs (`LanguageFeatures-*.cab`) for a specific build from **Boot & Media Tools → Download / Compose Official Image (ESD / UUP)** using the **Download Lang Packs** button.

Recommended layout:

```text
Lenguajes\
├── LanguagePacks\
│   ├── x64\
│   └── x86\
├── FeaturesOnDemand\
│   ├── x64\
│   └── x86\
└── WinPE\
    ├── amd64\WinPE_OCs\
    └── x86\WinPE_OCs\
```

A flat folder is also supported. The module classifies files by internal metadata, CBS identity, architecture, language, and version, without relying on filenames or parent ADK/repository folders.

### Manifest-based metadata and language detection

During inventory, the module parses `.mum` manifest XML directly (`<assemblyIdentity>`, `<declareCapability>/<capabilityIdentity>`, and `<satelliteInfo>`) to resolve actual identity, architecture, and locale:

- Packages declaring `language="neutral"` in their manifest do not inherit locale tokens from parent folders; neutral FODs resolve their real locale from `<declareCapability>/<capabilityIdentity>` or `<satelliteInfo>`.
- The language tag parser supports 2–3 letter prefixes (such as `OCR-en-us`, `FOD-es-es`, `IME-ja-jp`, `TTS-es-mx`) and validates each *locale* before use.

### Recognized package types

- Client Language Pack.
- Language Features on Demand:
  - Basic;
  - Handwriting;
  - OCR;
  - Speech;
  - TextToSpeech;
  - other identity-recognized language components.
- Localized WinPE optional components.
- Windows Setup resources carried inside language payloads.

## Usage

Open the Languages module from AdminImagenOffline's main menu.

Internal menu (navigate with **↑/↓**, **Enter** to choose, and **Backspace** to return to the main menu):

```text
Integrate languages / create multilingual media
Restore a Preflight backup
```

### Integration workflow

1. Select the root folder of the extracted media.
2. Confirm or choose the languages repository.
3. Review the ADK, DISM, package, and WinPE compatibility summary.
4. Select `install.wim` indexes.
5. Select one or more target languages.
6. Choose the default system language.
7. Configure wizard options (on `[Y/N]` prompts showing a recommended choice, pressing `ENTER` accepts the default).
8. Review the execution plan.
9. Select **Start integration** and press `ENTER` (`Backspace` cancels with no changes).
10. Wait for the final summary and press `ENTER` to return to the menu.

## Wizard options

### Integrate Features on Demand

Adds detected compatible linguistic features. The module installs the Language Pack first and dependent components afterward.

### Update winre.wim

Only enabled as an effective option when WinPE packages matching the media architecture and build family exist.

### Update boot.wim

Supports two modes:

- **FullWinPE**: installs compatible WinPE packages and localized resources.
- **SetupResourcesOnly**: when no compatible WinPE packages are available, injects `lang.ini` and MUI resources into the Windows Setup index.

### StartComponentCleanup

Runs:

```text
/Cleanup-Image /StartComponentCleanup
```

### ResetBase

Appends `/ResetBase`. Once applied, consolidated components cannot be uninstalled individually.

### Rebuild and optimize WIM

Exports indexes using maximum compression with controlled replacement of the original file.

### Export single edition

When only one index is selected, allows outputting a single-edition `install.wim` where the exported index becomes index 1.

## WinPE compatibility

The module distinguishes between:

- WinPE packages found;
- compatible packages;
- packages incompatible by architecture or build family.

Valid example scenario:

```text
Media: family 26100/26200
WinPE Add-on: family 28000
Compatible packages: 0
```

In this situation, 28000 WinPE packages are never forced into a 26100 image. If Setup compatibility is enabled, `SetupResourcesOnly` is applied.

### Scope of SetupResourcesOnly

This mode enables the Windows Setup language chooser using:

- `sources\lang.ini`;
- language folders;
- essential Setup MUI resources.

It does not claim full WinPE UI translation. The final summary displays a warning when complete WinPE packages were absent.

## East Asian languages

For `ja-JP`, `ko-KR`, `zh-CN`, `zh-HK`, and `zh-TW`, font handling depends on the WinPE localization mode:

- **FullWinPE**: requires per-language `lp.cab` plus `WinPE-FontSupport` for Japanese, Korean, and Chinese.
- **SetupResourcesOnly**: captures fonts from `install.wim` (for each selected architecture/build combination, from the last processed index of each after integrating LP/FOD) and copies them into `Windows\Boot\Fonts` and `Windows\Fonts` in both `boot.wim` indexes.

After copying, the module verifies that the expected fonts exist; if any are missing, the operation fails rather than reporting false success.

## Backup and restore

Before the first change, a backup is created in a path like:

```text
C:\AdminImagenOffline_Backup\WIN11\YYYYMMdd_HHmmss\Preflight
```

The Schema 3 `manifest.json` records:

- media root;
- selected languages;
- SHA-256 algorithm;
- file and directory-tree coverage;
- file count;
- file sizes;
- per-file and aggregate index hashes.

Console progress stays compact: all files are copied and verified while keeping persistent output focused on main WIMs and final totals.

### Manual restore

Choose **Restore a Preflight backup** in the internal menu.

Then select the `Preflight` folder directly. The module validates the manifest and hashes before restoring.

### Rollback after failure

If failure occurs after media writes began, the module offers Preflight restoration. The final summary reports one of:

- `Restored and verified`;
- `Not requested by user`;
- `Not required; media was not modified`;
- `Failed: <reason>`.

## Verifications

Success does not rely solely on DISM exit codes.

Depending on mode, the module verifies:

- Language Packs and FOD presence in CBS inventory;
- international settings via `/Get-Intl`;
- presence and contents of `sources\lang.ini`;
- language folder presence;
- essential Windows Setup MUI resources;
- Setup index identity;
- persistence across commit and rebuild;
- final `install.wim` and `boot.wim` structure.

Untouched `boot.wim` indexes are excluded from final verification.

## Reports and logs

Standard outputs:

```text
YourMainFolder\
├── Reportes\
│   ├── Idiomas\
│   │   ├── Idiomas_YYYYMMDD_HHMMSS.json
│   │   └── Idiomas_YYYYMMDD_HHMMSS.html
│   └── Diagnosticos\
│       └── Idiomas\
│           └── Diagnostico_AIOL_YYYYMMDD_HHMMSS.zip
└── Logs\
    └── Idiomas_YYYYMMDD_HHMMSS.log
```

`Idiomas_YYYYMMDD_HHMMSS.log` inside `Logs` is the DISM execution transcript and is copied on completion for both successful and failed runs.

Ephemeral per-operation folders (DISM Scratch and ESD extraction) and temporary DISM logs are removed automatically on success (keeping the temporary DISM log in `Logs\` if an error occurs). When restoring protected files, verification compares equivalent SDDL descriptors (`D:P` vs. `D:PAI` added by NTFS/`Set-Acl`) to prevent false permission mismatches.

The HTML report (`Idiomas_YYYYMMDD_HHMMSS.html`) is rendered in the active UI language (`es`/`en`), with `lang` attribute, headers, columns, and accurate localized status badges per outcome. It tracks each operation phase (e.g., initialization, `install.wim` index N, or `boot.wim` index N) and, on failure, includes a dedicated error section showing error details, phase, and source line.

### Error diagnostics

On failure, the module builds `Diagnostico_AIOL_YYYYMMDD_HHMMSS` and compresses it into a ZIP before cleaning up the temporary session:

```text
Diagnostico_AIOL_YYYYMMDD_HHMMSS.zip
├── Error.txt                    (phase, message, line, code, and call stack)
├── Configuracion.json
├── Operaciones.json
├── Idiomas_YYYYMMDD_HHMMSS.json (failure report)
├── Idiomas_YYYYMMDD_HHMMSS.html (failure report)
├── DISM_MountedImageInfo.txt
├── Preflight_manifest.json      (if a backup exists)
└── Logs\
    ├── 0001_*.log / *.txt / *.json  (session native DISM logs)
    ├── DISM_Consola.log
    └── AdminImagenOffline.log
```

If ZIP creation fails, the uncompressed `Diagnostico_AIOL_*` directory is preserved under `Reportes\Diagnosticos\Idiomas`.

## Final screens

The module always displays a mandatory summary screen on:

- success;
- error;
- cancellation;
- restore.

When available, the final screen shows:

- status;
- phase;
- media path;
- backup path;
- restore outcome;
- diagnostics path;
- reports;
- DISM log;
- error line;
- completed operations.

The module waits for `ENTER` before returning control to the main menu.

## Troubleshooting

### No languages are detected

- Verify the repository contains valid CAB or ESD files.
- Check that package architecture matches the media.
- Inspect the inventory summary and JSON report.

### Language appears in install.wim, but not in Windows Setup

- Confirm `boot.wim` was serviced.
- Check whether `FullWinPE` or `SetupResourcesOnly` ran.
- Inspect `sources\lang.ini`.
- Verify MUI resources inside the Setup index.

### No compatible WinPE packages found

Install a WinPE Add-on matching the media family, or use `SetupResourcesOnly` to enable the Setup language chooser without translating WinPE entirely.

### DISM reports an image is already mounted

Unmount or discard any existing mounted image first. Never delete a mount folder manually without releasing DISM's mount state.

### Insufficient free disk space

Temporary space exceeding `install.wim` size may be needed due to backup, mount, extraction, and rebuild stages.

### The module returned to the menu after an error

Current versions display a final summary first and wait for `ENTER`. Ensure you have the latest `Modulo-Lenguajes.ps1`.

### Edition does not support additional languages

`SingleLanguage` and `CountrySpecific` editions restrict full additional language packs. Choose a compatible multilingual edition.

### Selection mixes Client and Server editions

Service Client and Server images separately so Language Packs and Setup resources belong to a single product family.

## Warnings

- Do not work directly against a read-only mounted ISO.
- Do not interrupt DISM during `Commit`, `Export-Image`, or restore.
- `ResetBase` prevents uninstalling consolidated components.
- Keep the Preflight backup until installation tests succeed.
