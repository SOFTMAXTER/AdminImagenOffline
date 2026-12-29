# AdminImagenOffline V1.5.23 by SOFTMAXTER

<p align="center">🌐 <a href="README.md">Español</a> | <b>English</b></p>

<p align="center">
  <img width="320" height="250" alt="AdminImagenOffline Logo" src="https://github.com/user-attachments/assets/806cdf93-5a4d-41f1-9d0d-372882c4afcc" />
</p>

**AdminImagenOffline** is a comprehensive PowerShell orchestrator script designed to simplify the management and servicing of Windows installation images (`.wim`, `.esd`, `.vhd`, `.vhdx`). The script wraps complex system operations into an easy-to-use suite of interactive console menus and graphical interfaces.

It was created for IT administrators, support technicians, and Windows customization enthusiasts who need to modify, clean, repair, optimize, or convert operating system images efficiently, safely, and offline.

## 🆕 What's New in Version 1.5.23 (Changelog)

* **Addons Injector: fix `errors.e563` false positive on `.wim` mounts (`AIOReparseTagNative` / `Test-AIOIsNonWofReparsePoint`)**: `Get-AIODeltaTree` and `Resolve-AIODeltaChild` in `Modulo-Addons.ps1` now also allow `IO_REPARSE_TAG_WIM` (`0x80000008`, files inside `.wim` images mounted via `DISM /Mount-Wim`) alongside `IO_REPARSE_TAG_WOF` (`0x80000017`) strictly on leaf files (`!isDirectory`), keeping fail-closed blocking active on directories, symlinks (`0xA000000C`), junctions (`0xA0000003`), and all other tags, while logging the hexadecimal `reparseTag` to `Registro.log` whenever a path is blocked.
* **Official Image Download & Composition (`Script\Modulo-DescargaISO.ps1` + `Script\Modulo-MotorUUP.ps1`)**: new subsystem with a redesigned dark **`DataGridView`** GUI (accessible from **Boot & Media Tools → option 5**, `Show-DescargaISO-GUI`, without requiring a mounted image; zero white background while loading/disabled, crisp enabled/disabled button contrast, wider layout with zero clipped labels, and auto-refreshing editions when switching rows). Features a dual source mode selector:
  * **Latest (UUP) — `Script\Modulo-MotorUUP.ps1`**: queries the UUP dump API (`listid.php`, `listlangs.php`, `listeditions.php`, and single-edition `get.php` with local caching, anti-429 pacing, and automatic expired/403 CDN link refresh), with a reduced timeout (`20 s`, bounded retry), **automatic offline fallback from local manifests** (`Get-AIOUupLocalBuildsFallback`) when `api.uupdump.net` is unreachable, and a differentiated UUP outage error (`descargaiso.msg_uup_catalog_error`) recommending `Base (MCT ESD)`. Lets you pick languages and editions before downloading, runs resumable multi-file downloads accelerated natively in .NET —multi-connection HTTP Range segmented downloads (up to 8 parallel connections per large file ≥ 8 MB with automatic single-stream fallback) plus parallel multi-file downloads (up to 4 small files concurrently), removing single-connection CDN throttling and keeping the WinForms UI responsive without per-packet `DoEvents` overhead— with local `uup-manifest.json` tracking and integrity verification (`Test-AIOUupCacheIntegrity`), offers the **Download Updates** button (`Invoke-AIOUupDownloadUpdatesOnly`) to save only standalone update packages (`.cab`/`.msu`/`.psf`) and the **Download Lang Packs** button (`Invoke-AIOUupDownloadLanguagePacks` / `Select-AIOUupLanguagePackFiles`) to download standalone `Client-LanguagePack` `.esd` and `LanguageFeatures-*.cab` FODs ready for the Languages module. Filters edition `.esd` files by language (`Select-AIOUupTargetEditionEsds`, preventing `wimlib-imagex` error code 11 when multiple languages coexist in the same cache folder) and deduplicates WIM image names in the export queue; composes multi-edition images using `wimlib-imagex --ref`, and delegates update integration to **`Modulo-Actualizaciones.ps1`** (`Invoke-AIOUpdateMediaIntegration` with `-SkipPreflightBackup`, `-NonInteractive`, `-SilentConsole`, and `-ProgressCallback`: hides console output while keeping `Registro.log` and `DISM_Consola.log` intact —without altering interactive console mode in `[ 1 ] Actualizaciones`— and streams live DISM phases and percentages to the GUI progress bar without flickering the `DataGridView`) with **WinRE** (SSU + SafeOS), **`boot.wim`** (all indexes + boot binary sync with `Preserve` UEFI signing), **SetupDU** (automatic when present), **Windows 10 ESU** offline preparation (automatic for applicable non-LTSC Windows 10 client builds, including Windows 10 22H2+), `StartComponentCleanup` + `ResetBase`, WIM optimization (including `winre.wim`), and `CREATIONTIME` alignment, while omitting full Pre/Post-Commit verification and physical *Preflight* backup since UUP operates in an ephemeral staging folder; also supports optional **.NET Framework 3.5** when a valid SxS source exists, automatically skips extra language folders (e.g., from SetupDU packages) keeping only the build language and system folders, automatically normalizes per-edition metadata (`NAME`, `DESCRIPTION`, `DISPLAYNAME`, `DISPLAYDESCRIPTION`) by reusing `Metadata-Comun.ps1` and `Catalogos\Ediciones.ps1` via `wimlib-imagex info` (including `PPIPro`, silently skipping unknown editions, with optional `-SkipMetadataTemplates`), and outputs a **bootable BIOS/UEFI ISO** (`oscdimg.exe`) or **ready-to-edit folder** (`install.wim` LZX or `install.esd` LZMS *solid*) with guaranteed `finally` cleanup.
  * **Base (MCT ESD) — `Script\Modulo-DescargaISO.ps1`**: fetches official Microsoft Media Creation Tool ESD catalogs (`products.cab` / `products.xml`, *Consumer* and *Business* channels, Windows 11 and Windows 10), filters by version, architecture (`x64`, `arm64`, `x86`), and language, downloads via a native .NET multi-connection HTTP Range segmented engine (up to 8 parallel connections per large file ≥ 8 MB with automatic single-stream fallback, removing single-connection CDN throttling and keeping the WinForms UI responsive without per-packet `DoEvents` overhead), with live progress (MB, %, MB/s), atomic `.part` writes, cache reuse, and SHA-1/SHA-256 verification, inspects editions (`wimlib-imagex info`, index 4+), omits extra language folders under `sources\`, `boot\`, and `efi\microsoft\boot\` not listed in `lang.ini`, automatically normalizes per-edition metadata (`NAME`, `DESCRIPTION`, `DISPLAYNAME`, `DISPLAYDESCRIPTION`) via `Metadata-Comun.ps1` and `Catalogos\Ediciones.ps1` (`wimlib-imagex info`, including `PPIPro` and optional `-SkipMetadataTemplates`), and composes a **bootable BIOS/UEFI ISO** or **ready-to-edit folder** with `install.wim` or `install.esd` and optional **.NET Framework 3.5** integration.
* **`ISO_DOWNLOAD_DIR` Cache Directory (`config.json` → `IsoDownloadDir`)**: new configurable path (defaults to `DescargasISO` next to the app folder; backwards-compatible with existing `config.json` files) exposed as **[C] Settings → [3] ISO/ESD Download Cache Directory** (Interface Language moved to **[4]**), validated against drive roots and overlap with `MOUNT_DIR` / `Scratch_DIR`, and protected inside `Remove-AIODismScratchDir`.
* **Mouse Pointer Customizer & Injector (`Script\Modulo-Cursores.ps1`)**: new option **3** under **[ 8 ] OOBE & Branding** (`Show-Cursores-GUI`, requires a mounted image). Lets you inspect all **17 official Windows cursor roles**, preview cursors live (including animated `.ani` frames and local host paths before copying), import single packs or **multi-pack collections** from **`.inf`**, **`.zip`** (with *Zip Slip* protection), or **folders** (such as `C:\Windows\Cursors`, leveraging host-registered schemes, improved heuristics, and numbered fallback), **batch-inject** all imported packs while activating only your selected scheme, assign individual **`.cur` / `.ani`** files, adjust **pointer size (`CursorBaseSize`)** and **pointer shadow** (`UserPreferencesMask`), register schemes in Control Panel, and apply them to both **Default User** and the logon/lock screen (**`.DEFAULT`**) using `%SystemRoot%\Cursors\...` (`ExpandString`) paths, plus delete custom schemes without touching built-in Windows files.
* **Translated Interface**: `Lang\es.json` and `Lang\en.json` grew from **4599** to **4920** strings per language (**191** tooltips; +321 keys: 179 `descargaiso.*`, 31 `tips.descargaiso.*`, 5 `config.*`, 3 `menu.boot_tools.*`, 82 `cursores.*`, 18 `tips.cursores.*`, and 3 `menu.oobe.*`).

## Key Features

* **Hybrid & Intuitive Interface**: Combines fast console orchestration with modern graphical interfaces (Windows Forms) for visual management of services, apps, settings, and deployments.
* **End-to-End Image Management**: Full ability to mount, edit, convert, and package WIM, ESD, and SWM formats. Native support for manipulating virtual disks (VHD/VHDX) with real-time changes.
* **Modular Customization Suite**: Organized into dedicated menus —Content (Bloatware, Appx, Addons), System & Behavior (Features, Services, Tweaks), and OOBE & Branding (Unattend, OEM Branding, Mouse Pointers)— for clearer system management.
* **Addons Injector with DeltaPack Support**: Integrates standalone utilities (`.tpk`/`.bpk`/`.reg`) or full packages built with **DeltaPack Dual-Engine** (including v1.4.0 *Libraries & Runtimes* packages with `WinSxS`, `SideBySide\Winners`, additive offline `PATH` merging, and WOF/CompactOS/WIM support), honoring the deployment order (WIM → Actions → Deletions → Registry → Actions) declared in its manifest.
* **Tweaks & Automation Engine**: Built-in visual engine to apply performance optimizations, batch-import `.reg` files, and generate `Unattend.xml` answer files for unattended installs (including Windows 11 hardware requirement bypasses).
* **Driver & OSD Control**: Visual manager to inject entire driver folders or uninstall specific third-party OEM drivers. Includes support for editing image metadata (Names and Descriptions) and managing Language Packs (LP) or Features on Demand (FOD).
* **Boot & Deployment Tools**: Download and compose official Windows images from UUP dump (with update integration delegated to `Modulo-Actualizaciones.ps1`: SSU/LCU, WinRE, `boot.wim`, SetupDU, and Windows 10 ESU offline) and Microsoft ESD catalogs, automated generation of bootable ISO images, direct modification of recovery environments (WinRE) and installation media (`boot.wim`), and fast system deployment to physical or virtual drives.
* **OEM Branding Customization**: Easily inject default desktop wallpapers, lock screen images, and corporate manufacturer/support information into system properties.
* **Offline Updates & Languages**: Dedicated engines to integrate cumulative updates (SSU/LCU/ESU/SetupDU) and Language Packs/LFOD directly into `install.wim`, `winre.wim`, and `boot.wim`, with *Preflight* backup, integrity verification, and detailed per-operation reports.

---

## System Requirements

* Windows 10 / 11 Pro / Enterprise Operating System (Host).
* PowerShell 5.1 or higher.
* Administrator privileges (UAC elevation).
* Hyper-V PowerShell module enabled (Required for VHD/VHDX mounting operations).
* **Build Engine Dependency**: Requires `oscdimg.exe`. If not detected in standard install paths, the tool prompts the user to locate it manually via a file dialog.

  * ⚠️ **Note on oscdimg.exe**: The project includes a copy of `oscdimg.exe` in the `Tools/` folder strictly for convenience so you can test the tool right away after downloading. However, it is strongly recommended to remove this file and use the official binary by downloading and installing the Microsoft [Windows Assessment and Deployment Kit (ADK)](https://learn.microsoft.com/en-us/windows-hardware/get-started/adk-install).
* Internet connection (Optional, used only by the built-in updater).

---

## Usage & Directory Structure

1. Download the repository as a `.zip` file and extract it into a short path (e.g., `C:\AdminImagen`).
2. Keep the directory structure intact so the suite operates properly:

   ```text
    YourMainFolder/
    │
    ├── AdminImagenOffline.exe    <-- Main Launcher Executable
    ├── Lang/                      <-- Language packs (es.json, en.json) & translation guide
    ├── Tools/
    │   ├── oscdimg.exe
    │   ├── SetLockScreen.zip
    │   ├── WiOS-Autounattend-Generator.html
    │   └── wimlib/                <-- wimlib-imagex.exe (winre.wim verification/injection, index merging & CREATIONTIME sync)
    └── Script/
        ├── AdminImagenOffline.ps1
        ├── I18n.ps1
        ├── Metadata-Comun.ps1
        ├── Modulo-Actualizaciones.ps1
        ├── Modulo-Addons.ps1
        ├── Modulo-Appx.ps1
        ├── Modulo-Bloatware.ps1
        ├── Modulo-BootSetup.ps1
        ├── Modulo-Conversion.ps1
        ├── Modulo-Cursores.ps1
        ├── Modulo-Dashboard.ps1
        ├── Modulo-DeployVHD.ps1
        ├── Modulo-DescargaISO.ps1
        ├── Modulo-Drivers.ps1
        ├── Modulo-Edicion.ps1
        ├── Modulo-EditIndex.ps1
        ├── Modulo-Environments.ps1
        ├── Modulo-Features.ps1
        ├── Modulo-IntegrarIndices.ps1
        ├── Modulo-IsoMaker.ps1
        ├── Modulo-Lenguajes.ps1
        ├── Modulo-Metadata.ps1
        ├── Modulo-Montaje.ps1
        ├── Modulo-MotorUUP.ps1
        ├── Modulo-OEMBranding.ps1
        ├── Modulo-Save.ps1
        ├── Modulo-ServiciosOffline.ps1
        ├── Modulo-Sysprep.ps1
        ├── Modulo-Tweaks.ps1
        ├── Modulo-UI.ps1
        ├── Modulo-Unattend.ps1
        └── Catalogos/
            ├── Ajustes.ps1
            ├── Bloatware.ps1
            ├── Ediciones.ps1
            └── Servicios.ps1
    ```

   > 📖 Dedicated documentation for advanced modules and translations: [README_Modulo-Actualizaciones.en.md](README_Modulo-Actualizaciones.en.md), [README_Modulo-Lenguajes.en.md](README_Modulo-Lenguajes.en.md), and [Lang/README_TRADUCCION.en.md](Lang/README_TRADUCCION.en.md).

3. Double-click **`AdminImagenOffline.exe`**. The launcher requests Administrator privileges and prepares the runtime environment automatically.

---

## 🚀 Initial Setup

When launching the script for the first time, you will be asked to configure two critical directories (saved in `config.json`, along with the ISO/ESD download cache directory and the interface language, which defaults to auto-detecting your OS culture and can be changed anytime under **[C] Settings → [4] Interface Language**):

1. **Mount Directory (`MOUNT_DIR`):** Empty folder (e.g., `C:\TEMP`) where the Windows image will be unpacked for editing.
2. **Scratch Directory (`Scratch_DIR`):** Temporary workspace for DISM (e.g., `C:\Scratch`). Short paths are recommended to avoid Windows' 260-character path limit when extracting deep packages.
3. **ISO/ESD Download Cache Directory (`ISO_DOWNLOAD_DIR`):** Optional cache for official Microsoft catalogs and downloaded ESD/ISO files (defaults to `DescargasISO` next to the app folder; configurable under **[C] Settings → [3]** and saved as `IsoDownloadDir` in `config.json`).

---

## 📖 Detailed Main Menu & Modules Guide

Below is a breakdown of the main menu categories and how to use the modules included in the suite.

### [ 1 ] Image Management
This is the core of the tool, controlling the image mount lifecycle.

* **Mount / Save / Unmount Image:** Unified submenu covering the full mount lifecycle:

  * **Mount Image:** Select a `.wim`, `.esd` (read-only/export), or virtual disk (`.vhd`/`.vhdx`). Includes **"Extract from an ISO"**, which mounts the ISO, safely cleans a temporary extraction folder, and copies contents at maximum speed using `Robocopy`. With virtual disks (VHD), the script skips EFI/Recovery partitions automatically, locates the Windows partition, assigns a dynamic drive letter, and mounts it. **Important:** changes to a VHD are saved in real time. The extraction folder must differ from a drive root, the app folder, and the ISO; files are copied into a unique subfolder with progress reporting.
  * **Index selector:** When mounting or saving, displays an interactive list showing each WIM index's name and size, preceded by a banner with file details.
  * **Reload WIM:** Unmounts and remounts a WIM to discard changes without leaving the workflow, after verifying the DISM session matches that WIM. Does not apply to VHDs, where changes are immediate.
  * **Save Changes:** Overwrite the current index, append as a new index (*Append*), or export to a brand-new `.wim` file (*Save As*). When saving as a new WIM, default name and description are pulled from the Dashboard metadata.
  * **Commit & Unmount / Discard & Unmount:** If registry handles remain locked, the script forces a `[GC]::Collect()` pass (.NET garbage collection) to release orphaned handles before unmounting, avoiding corruption.
* **Edit Info/Metadata:** Updates the internal image name and description (e.g., from "Windows 10 Pro" to "My Custom OS").
* **Edit Indexes:** Export one or multiple indexes into a single leaner WIM (auto-named, never overwriting source or an existing target) or permanently delete multiple indexes (processed highest-to-lowest, never allowing deletion of the sole remaining index or a mounted WIM, and defaulting to **NO**). Both operations use a multi-select list and are blocked on VHD/VHDX. Also provides **Merge and reorder indexes** from multiple WIM/ESD sources into a new WIM via a GUI with free reordering, editable names, automatic architecture grouping, per-index metadata editing, and full output verification.

### [ 2 ] Convert Formats
Image conversion and ingestion utilities.

* **Convert WIM to ESD / ESD to WIM:** `.esd` files use solid compression and cannot be serviced directly. These options export one or more indexes (single index, a list like `1,3,5`, or all) between WIM and ESD (*recovery* compression to ESD, *max* to WIM) for mounting and editing, verifying names, ordering, and boot index on output.
* **Split WIM/ESD into SWM:** Splits an image into chunks of the chosen size (3800 MB default) and enforces the 4 GB per-file limit on FAT32 targets. ESD files and partial selections pass through an intermediate WIM.
* **Merge SWM into WIM / ESD:** Validates that the SWM set is complete and exports the chosen indexes into a single WIM or ESD.
* **Convert VHD/VHDX to WIM:** Quietly mounts a virtual disk, detects the OS partition, runs *Trim* (Optimize) when supported, and captures the entire volume into a `.wim` file with maximum compression. If the VHD contains `winre.wim` (inside Windows or its recovery partitions), it verifies it with *wimlib*, injects it into `Windows\System32\Recovery` without mounting the captured WIM, and confirms SHA-256 parity against the source.

### [ 3 ] Boot & Media Tools
Built to prepare your custom system for final packaging and deployment:

* **Edit boot.wim:** Prompts which index to edit (detects the Setup index by name) and lets you inject storage drivers so modern systems (Intel RST or VMD) detect drives during Windows Setup, or inject DaRT. On the Setup index it also opens a **Setup & Wallpaper GUI** offering Legacy Setup (`/legacy` in `winpeshl.ini`), Windows 10 Setup style (renames `setupprep.exe` in the index and across the full media), offline TPM/Secure Boot/RAM bypass (`LabConfig`), and a custom Setup background with live preview. Every change keeps a reversible backup and is verified before *Commit*: back in the menu, choose *Finish editing and proceed to Save* to save (*Commit*) or discard everything, including changes outside `boot.wim`.
* **Manage WinRE (Recovery Environment):** Locates `winre.wim` inside Windows (and inside *Recovery* partitions on VHD/VHDX), copies it into an isolated SHA-256-verified session in *Scratch*, mounts it, lets you inject Addons or Drivers, and upon saving runs *Commit*, re-exports with `/Export-Image /Bootable` (maximum recompression, saving hundreds of megabytes of dead weight), verifies the resulting image read-only, and publishes it to `Windows\System32\Recovery` with backup, ACL, owner, and attribute verification plus automatic rollback on error.
* **Create Bootable ISO:** Efficiently builds a bootable ISO ready for tools like Rufus or Ventoy, ensuring full compatibility with UEFI and Legacy BIOS systems.
* **Deploy to VHD / Physical Disk:** Applies your Windows image (WIM, ESD, or SWM set by choosing its first part) directly to an external drive or virtual disk, automating partitioning and boot sector setup. Includes a **Compact OS** option to shrink disk footprint on Windows 10/11 client editions (at the cost of higher CPU usage and slightly longer deployment). Can be canceled at any time (cleaning up the target artifacts created) and records total elapsed time. Before wiping, it revalidates the target disk and ensures the source image does not reside on it. When replacing an existing VHD/VHDX, it checks upfront that the file is not mounted or locked by another process and waits for handle release after dismounting before publishing the final image.
* **Download / Compose Official Image (ESD / UUP):** Opens the redesigned dark `DataGridView` window (`Modulo-DescargaISO.ps1`, `Show-DescargaISO-GUI`, without requiring a mounted image) with a dual source mode selector:
  * **Latest (UUP):** powered by `Modulo-MotorUUP.ps1`, lists recent Windows 11 and 10 builds from UUP dump (with a `20 s` timeout, automatic offline fallback from local `uup-manifest.json` files when `api.uupdump.net` is unreachable, and a differentiated error recommending `Base (MCT ESD)`), loads languages and editions before downloading, performs resumable downloads accelerated natively in .NET (multi-connection HTTP Range and parallel small-file downloads) with automatic CDN link refresh and manifest integrity verification, includes **Download Updates** (`Invoke-AIOUupDownloadUpdatesOnly`) to save only update packages and **Download Lang Packs** (`Invoke-AIOUupDownloadLanguagePacks`) to save `Client-LanguagePack` `.esd` and `LanguageFeatures-*.cab` FODs ready for `Modulo-Lenguajes`, filters edition `.esd` files by language and deduplicates WIM names (`Select-AIOUupTargetEditionEsds`), composes multi-edition images with `wimlib-imagex --ref`, delegates update integration to `Modulo-Actualizaciones.ps1` (`Invoke-AIOUpdateMediaIntegration` with silent console `-SilentConsole` and live DISM progress `-ProgressCallback`, **WinRE** SSU + SafeOS, **`boot.wim`** across all indexes + boot binary sync with `Preserve` UEFI signing, automatic **SetupDU**, automatic **Windows 10 ESU** offline preparation for applicable non-LTSC client builds, `StartComponentCleanup` + `ResetBase`, WIM optimization including `winre.wim`, and `CREATIONTIME` alignment, omitting full Pre/Post-Commit verification and *Preflight* backup since UUP uses an ephemeral staging folder) plus optional **.NET Framework 3.5** when a valid SxS source exists, skips extra language folders, normalizes per-edition metadata (`Metadata-Comun.ps1` / `Catalogos\Ediciones.ps1`), and outputs a **bootable BIOS/UEFI ISO** (`oscdimg.exe`) or **ready-to-edit folder** (`install.wim` or `install.esd`).
  * **Base (MCT ESD):** browses official Microsoft Media Creation Tool catalogs (Windows 11 and Windows 10, *Consumer* and *Business* channels), filters by version, architecture (`x64`, `arm64`, `x86`), and language, downloads natively in .NET via multi-connection HTTP Range segmentation with live progress, safe cancellation, and cryptographic verification (SHA-1 / SHA-256), reuses the local cache (`ISO_DOWNLOAD_DIR`), selects one or more internal editions (index 4+ via `wimlib-imagex`), skips extra language folders under `sources\`, `boot\`, and `efi\microsoft\boot\`, automatically normalizes per-edition metadata (`Metadata-Comun.ps1` / `Catalogos\Ediciones.ps1`), and composes the final ISO or folder with `install.wim` (LZX) or `install.esd` (LZMS *solid*) and optional **.NET Framework 3.5** integration, with guaranteed staging cleanup on completion or cancellation.

### [ 4 ] Updates & Languages (Servicing)
Unified menu for the two offline servicing engines:

* **Integrate Updates:** Servicing engine for extracted media (`install.wim`, `winre.wim`, `boot.wim`) that classifies CAB/MSU packages by internal identity and payload (without relying on hardcoded KB lists), enforces SSU → ESU → LCU (checkpoint and final) → Enablement → .NET ordering, applies Setup Dynamic Update, and reinjects the updated `winre.wim`. Creates a *Preflight* backup before modifying the media and generates JSON/HTML reports per run. Includes optional Pre/Post-Commit checks and stops cleanly with a clear warning if a Windows 10 ESU-stage LCU is detected on a non-LTSC client image (never bypasses license checks). Full guide in [README_Modulo-Actualizaciones.en.md](README_Modulo-Actualizaciones.en.md).
* **Integrate Languages / Create Multilingual Media:** Integrates Language Packs, Language Features on Demand, and MUI resources into extracted media, with automatic ADK/WinPE Add-on detection and pre-modification validation of language, architecture, and build family. Like the Updates module, works transactionally with *Preflight* backup and SHA-256 verification. Blocks editions that restrict extra languages and mixed Client/Server selections, and ensures East Asian fonts (`ja`, `ko`, `zh`) in `boot.wim`. Full guide in [README_Modulo-Lenguajes.en.md](README_Modulo-Lenguajes.en.md).

### [ 5 ] Drivers (Inject / Remove)
Complete *offline* driver management.

* **Inject Drivers:** Select a folder containing `.inf` files. DISM injects the drivers into the image driver store with a progress bar and an option to allow unsigned drivers (`/ForceUnsigned`). Ideal for integrating storage, network, or display drivers ahead of installation.
* **Uninstall Drivers:** Graphical interface listing all third-party (OEM) drivers installed in the mounted image, letting you remove them selectively with reinforced warnings when touching critical hardware classes.

### [ 6 ] Image Content (Apps & Packages)
Manages everything executed or preinstalled inside the image:

* **Remove Bloatware (Apps):** Categorized interface to purge unwanted preinstalled apps while safeguarding critical OS components. *Deep clean the Start menu* (minimal layout without pinned shortcuts for new users) is optional and unchecked by default.
* **Modern App Injector & Updater (Appx/MSIX):** Heuristic offline provisioning engine for unencrypted packages (`.appx`, `.msix`, `.appxbundle`, `.msixbundle`; Store-encrypted packages are excluded from the picker and folder scans). Reads actual package/bundle identity and version, detects already-installed entries, and marks each item as **INSTALL**, **UPDATE**, **REPAIR**, or **SKIP**. Parses declared manifest dependencies, matches compatible architectures/versions, validates licenses by family, installs frameworks ahead of apps, and can clear `Deprovisioned` markers to repair previously removed packages. Includes optional updating of existing apps, safe cancellation after the current package, and DISM log preservation on error.
* **Addons Injector (.wim, .tpk, .bpk, .reg):**
  * **Usage:** Integrates standalone utility packages (7-Zip, Visual C++, etc.).
  * **Smart Logic:** File suffixes (e.g., `_x64`, `_x86`) activate the **Architecture Shield** to skip packages that do not match the mounted image architecture. `_main` prioritizes injection at the front of the queue. Extracts archives via binary signature inspection to prevent failures.
  * **DeltaPack Dual-Engine Packages:** Using the dedicated **`+ Add DeltaPack...`** button, selecting one or more `manifest_*.json` files recognizes each package as a DeltaPack unit and executes its `deployment.order` (WIM → Actions → Deletions → Registry → Actions) instead of treating it as a loose addon. Fully compatible with **DeltaPack Dual-Engine v1.4.0** (*Libraries & Runtimes* profile with `WinSxS` and `SideBySide\Winners`, safe additive offline `PATH` merging without expanding `%SystemRoot%`, WOF/CompactOS/WIM leaf-file support with fail-closed blocking of symlinks/junctions, and informational logging for companion `COMPONENTS` files while preserving the `$SHIELDED` guard).

### [ 7 ] System & Behavior (OS Settings)

* **Windows Features & .NET 3.5:** Enable native features such as Hyper-V or WSL, or add classic .NET Framework 3.5 support offline.
* **System Services:** Readable interface to disable unnecessary diagnostic or telemetry services, with the ability to restore factory startup defaults.
* **Tweaks & Offline Registry:** Visual engine applying curated privacy and performance tweaks, plus intelligent batch `.reg` file injection.

### [ 8 ] OOBE & Branding

* **OOBE Automation (Unattend.xml):** Generates XML answer files for unattended installations, skipping nag screens, configuring networks, user accounts, non-expiring passwords, optional *Copy Sysprep profile* (`CopyProfile`) support, and taskbar settings. Includes a button to launch the **WiOS** generator (`Tools\WiOS-Autounattend-Generator.html`) from the external import tab, which also detects and lets you toggle `CopyProfile` on imported XML files.
* **OEM Branding:** Customizes default wallpapers, lock screen, and manufacturer/support details in System Properties, allows permanently locking applied wallpapers and lock screens via system policies, and properly scales profile pictures for Windows 11. Includes a customizable OOBE intro video (reversible; shown automatically only on compatible Windows 11 images and hidden/collapsed on Windows 10 or unsupported builds) and a pre-apply confirmation summary listing changes and warnings before modifying the image.
* **Customize Mouse Pointers (`Modulo-Cursores.ps1`):** Dark visual editor listing all 17 pointer roles with live preview (including `.ani` frame animation and host paths prior to injection). Supports importing `.inf`, `.zip`, or multi-pack folder collections (such as `C:\Windows\Cursors`) and batch-injecting them while activating only the selected scheme, assigning individual `.cur`/`.ani` files, configuring base size (`CursorBaseSize`) and pointer shadow, registering schemes in Windows (`Schemes`), applying them to `Default User` and the logon/lock screen (`.DEFAULT`), and deleting custom schemes.

### [ 9 ] Cleanup & Repair
Maintains image integrity.

* **CheckHealth / ScanHealth:** Checks the component store for corruption, preserves exit codes, diagnostics, and DISM logs, and halts the sequence if health is not confirmed.
* **Repair Image (RestoreHealth):** Attempts component store repair; on failure triggers a fallback workflow prompting for a healthy `install.wim` repair source (`/LimitAccess`). Arguments are passed safely and results verified before continuing.
* **SFC Offline:** Runs System File Checker targeting the mounted drive, showing live progress, translating repair events, and ending with a summary and full log path. Uses conservative classification: missing exit codes or incomplete logs are not reported as success.
* **Component Cleanup (StartComponentCleanup):** Shrinks image size by purging superseded updates, asking whether to include `/ResetBase` (tighter compression, prevents uninstalling prior updates). Verifies results in both manual and full-sequence runs and reports DISM reboot-pending exit code `3010`.
* **Sysprep Diagnostics (Offline):** Audits the mounted image prior to generalization (binaries, Panther logs, pending CBS, Setup state, `SkipRearm`, BitLocker, Store/AppX, critical services, `unattend.xml`, and profiles) delivering READY / WITH WARNINGS / BLOCKED verdicts, a GUI, optional safe repairs, and HTML/JSON reports in `Logs\`.

### [ 10 ] Change Edition
Upgrades the Windows edition (e.g., `Home` to `Professional` or `Enterprise LTSC`).

Opens a window with three modes: **Single switch** (one target edition), **Automatic step-up** (all eligible SKUs sequentially), and **Custom selection** (only checked SKUs). Results can be saved into a new multi-edition WIM or appended to the mounted WIM.

* **Technical Note:** Queries viable target editions (`Get-TargetEditions`). On WIM files this is reversible if changes are discarded, whereas on a **VHD** it is destructive and irreversible in real time. A red safety warning is shown before proceeding on a virtual disk.

---

## Security Notes & Best Practices

* **ANTIVIRUS / WINDOWS DEFENDER:** During heavy commit or packaging phases, security software may temporarily lock image files. Adding your working folders to Defender exclusions helps prevent read/write failures.
* **BACKUP:** Always maintain a clean backup of your original image file (`.wim` / `.vhdx`) before applying structural edits, deep optimizations, or component cleanups.
* **VIRTUAL DISKS (VHD):** Every change made to a virtual disk is immediate and irreversible; unlike static WIM images, changes cannot be discarded on unmount.

---

## ☕ Support the Project

AdminImagenOffline is built to simplify systems engineering and improve IT workflows. If this suite has saved you hours of configuration, packaging, and optimization, consider supporting continued development to keep up with ongoing Windows updates.

* [💳 Donate via PayPal](https://www.paypal.com/donate/?hosted_button_id=U65G2GXDTUGML)

## Disclaimer

This software performs advanced operations that modify base image files, integrate configurations, and alter internal OS structures. The author, **SOFTMAXTER**, assumes no liability for data loss, host system corruption, or collateral damage resulting from improper use of this tool.

**Use this software at your own risk and always validate deployments in isolated test environments before rolling out to production.**

## Author & Contributors

* **Lead Author**: SOFTMAXTER
* **Contributors**: [LatinserverEc](https://github.com/LatinserverEc) (Thank you for continuous feedback and testing, contributions including the **WiOS Autounattend Generator**, and ongoing suggestions).
* **Code analysis & refinement**: Carried out in collaboration with AI to maximize code quality, SDDL security, algorithm performance, and the comprehensive transition to native Windows Forms GUIs.

---

### How to Contribute

If you have ideas or improvements for this project:

1. Fork the main repository.
2. Create a feature branch (`git checkout -b feature/new-feature`).
3. Implement and document your changes while ensuring compatibility across the suite.
4. Push to your branch (`git push origin feature/new-feature`).
5. Open a Pull Request in the repository.

---

## 📝 License & Dual Licensing Model

This project is protected by copyright and distributed under a **Dual Licensing** model:

### 1. Community License (Open Source)

Licensed under the **GNU GPLv3**. You are free to study, use, and modify this suite for personal projects or academic environments. Under its *Copyleft* terms, any derivative tool or software incorporating pieces or entire modules of AdminImagenOffline **must remain fully open source** and be shared under the same license terms.

### 2. Commercial Enterprise License

If you need to integrate the orchestration engine, interfaces, or modules of this suite into a closed-source (proprietary) commercial product, or if your organization requires Service Level Agreements (SLAs) and dedicated technical support, **you must obtain a Commercial License**.
