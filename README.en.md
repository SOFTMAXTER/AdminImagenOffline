# AdminImagenOffline V1.5.20 by SOFTMAXTER

<p align="center">🌐 <a href="README.md">Español</a> | <b>English</b></p>

<p align="center">
  <img width="320" height="250" alt="AdminImagenOffline Logo" src="https://github.com/user-attachments/assets/806cdf93-5a4d-41f1-9d0d-372882c4afcc" />
</p>

**AdminImagenOffline** is a comprehensive PowerShell orchestrator script designed to simplify the management and servicing of Windows installation images (`.wim`, `.esd`, `.vhd`, `.vhdx`). The script wraps complex system operations into an easy-to-use suite of interactive console menus and graphical interfaces.

It was created for IT administrators, support technicians, and Windows customization enthusiasts who need to modify, clean, repair, optimize, or convert operating system images efficiently, safely, and offline.

## 🆕 What's New in Version 1.5.20 (Changelog)

* **OEM Branding: OOBE intro video (Windows 11)**: New section to replace the OOBE intro video with a custom MP4 **without touching Microsoft's original file** (installed as `oobe-intro-oem.mp4` plus a hook in `SampleImplementationCollection.js`, never overwriting a third-party hook). Validates that it is a real MP4 container and displays resolution, frames per second (FPS), duration, codec (H.264/AAC recommended), file size, and audio status, with warnings if it exceeds 50 MB, falls outside 24–60 FPS, or uses another codec. Can be reverted to stock with *Restore original*; on Windows 10 or Windows 11 builds without a compatible `CloudExperienceHost` OOBE, the section hides and collapses automatically to keep the window clean.
* **OEM Branding pre-apply summary**: Before applying, a confirmation dialog displays the pending changes (OEM metadata, wallpaper, lock screen, theme, profile picture, corporate policy lock, and OOBE video), their targets, and any warnings or skipped items. Nothing is modified until confirmed, and canceling leaves the image untouched.
* **Unified file picker and per-operation *scratch* directories**: `Invoke-AIOIsolatedFileDialog` replaces module-specific file dialogs across 13 modules, and `New-AIODismScratchDir`/`Remove-AIODismScratchDir` create a unique `AIO_<prefix>_<id>` folder inside the Scratch directory for every DISM operation (Cleanup & Repair, Addons, Appx, Conversion, Drivers, Edition, Features, Languages, Bloatware, Save, and others), while also isolating `TEMP`/`TMP` into `AIO_sfc_<id>` during SFC Offline so concurrent or interrupted runs never collide or leave temp files behind. Updates and Languages retain the temporary DISM log in `Logs\` only when an operation fails.
* **Sysprep Diagnostics (Offline)**: New `Modulo-Sysprep.ps1` module, accessible from *Cleanup & Repair* (option 8), that audits the mounted image (WIM or VHD/VHDX) prior to generalization with **10 checks**: Sysprep binaries, Panther/UnattendGC logs (errors, codes, and blocking AppX packages such as `0x80073cf2`), pending CBS/WinSxS operations, Setup state (`ImageState`, `GeneralizationState`, `SystemSetupInProgress`, *Upgrade* flag, and consistency with `State.ini`), `SkipRearm`, BitLocker risk, Store/AppX auto-updates, disabled critical services, XML validity of `unattend.xml` files, and leftover user profiles. An un-deployable image, an active *Upgrade* flag, or `ImageState` COMPLETE with `SystemSetupInProgress` active is flagged as a Blocker, and Panther log parsing counts only confirmed errors (also warning when state indicates OOBE while Setup flags are cleared, signaling manual editing or incomplete sealing) to avoid false positives. Each finding is classified as OK, Warning, or Blocker and the summary provides an overall verdict (**READY**, **WITH WARNINGS**, or **BLOCKED**) with recommendations. Includes a **GUI** (*Diagnostics*, *Panther Logs*, and *Safe Repairs* tabs, filtering, excerpt copy, re-scan) with **HTML and JSON** report export to `Logs\`.
* **Safe repairs**: Only reversible offline fixes with explicit confirmation are offered (`PreventDeviceEncryption = 1`, Store policies, restoring startup types of critical services, `Setup\Upgrade = 0`, clearing `PendingFileRenameOperations`, and archiving Panther `setuperr.log`/`setupact.log`). Never artificially modifies `ImageState` or deletes `pending.xml`.
* **Unified tooltips**: A centralized tooltip system initializes across all GUI windows (Appx, Addons, Bloatware, Drivers, Unattend, Metadata, Tweaks, Services, OEM Branding, Edition, Deploy, ISO, Boot, Features, Merge Indexes, and Sysprep), also shows help text on disabled controls, and reads **139 translated strings**.
* **Menus with memory**: Console menus remember the last selected option and return the cursor to it. Typed confirmation in *Change Edition* on a VHD/VHDX accepts `CONFIRM` or `CONFIRMAR`, `[Y/N]` wizard prompts with a recommended value in *Languages* accept `Enter` for the default choice matching *Updates*, and *Setup & Backgrounds* (`Modulo-BootSetup`) hints reflect the current menu flow (*Finish editing and proceed to Save*) instead of the legacy `T` + `S`/`N` shortcuts.
* **Translated interface & documentation**: `Lang\es.json` and `Lang\en.json` grow from 3195 to **4580 strings per language** (1385 new; 1839 over 1.5.18): reports and messages for Updates and Languages, ISO, Boot, Conversion, Deploy, Appx, Merge Indexes, OEM Branding, Bloatware, and Services, plus Sysprep strings and tooltips. Windows Features display their friendly name and description from the language catalog, Services translate their default startup type, and error strings from embedded C# components (Boot, Edition, Merge Indexes) and ISO WIM/SWM header validation appear in the active language. In addition, all 4 project guides (`README.md`, `README_Modulo-Actualizaciones.md`, `README_Modulo-Lenguajes.md`, and `Lang\README_TRADUCCION.md`) now ship bilingual English counterparts (`.en.md`) with a top language switcher.
* **SDDL permission restoration**: Equivalent comparison of SDDL descriptors (`D:P` vs. `D:PAI` added by NTFS/`Set-Acl`) in Updates, Languages, Setup (`boot.wim`), and WinRE, preventing false verification failures when restoring protected files like `bootmgr`, `bootmgr.efi`, or `winre.wim`.
* **Appx Injector**: Encrypted extensions (`*.eappx`, `*.emsix`, `*.eappxbundle`, `*.emsixbundle`) are excluded from the file picker filter and folder scan so they do not appear for selection, while keeping the defensive guard if passed manually.
* **Full audit and PS 5.1 / PS 7 compatibility**: Cross-cutting hardening of all 32 scripts (C# compilation in PS 7 for *Metadata* and UEFI signature checks in *Updates*, updater `ApplyUpdate.cmd` fix eliminating unescaped parentheses in `if (...)` blocks and normalizing CRLF so temp cleanup and `AdminImagenOffline.exe` relaunch complete reliably, PS 7-compatible ACL SDDL backup/restore via `FileSystemAclExtensions` and scoped `SetSecurityDescriptorSddlForm`, ISO-8601 date handling in *Preflight*, CBS `LCU → Enablement` ordering, MBR recovery partition in *DeployVHD*, `Int64` calculation for source folders over 2 GB and header subtitle spacing in *ISO Maker*, reparse-point-safe cleanup in *Addons*, safe `finally` cleanup for WinRE/hives/temp files/GDI fonts, and ADMX policy + unsigned `DWORD` comparison fixes in *Tweaks* and *Bloatware*).

## Key Features

* **Hybrid & Intuitive Interface**: Combines fast console orchestration with modern graphical interfaces (Windows Forms) for visual management of services, apps, settings, and deployments.
* **End-to-End Image Management**: Full ability to mount, edit, convert, and package WIM, ESD, and SWM formats. Native support for manipulating virtual disks (VHD/VHDX) with real-time changes.
* **Modular Customization Suite**: Organized into dedicated menus —Content (Bloatware, Appx, Addons), System & Behavior (Features, Services, Tweaks), and OOBE & Branding (Unattend, OEM Branding)— for clearer system management.
* **Addons Injector with DeltaPack Support**: Integrates standalone utilities (`.tpk`/`.bpk`/`.reg`) or full packages built with **DeltaPack Dual-Engine**, honoring the deployment order (WIM → Actions → Deletions → Registry → Actions) declared in its manifest.
* **Tweaks & Automation Engine**: Built-in visual engine to apply performance optimizations, batch-import `.reg` files, and generate `Unattend.xml` answer files for unattended installs (including Windows 11 hardware requirement bypasses).
* **Driver & OSD Control**: Visual manager to inject entire driver folders or uninstall specific third-party OEM drivers. Includes support for editing image metadata (Names and Descriptions) and managing Language Packs (LP) or Features on Demand (FOD).
* **Boot & Deployment Tools**: Automated generation of bootable ISO images, direct modification of recovery environments (WinRE) and installation media (`boot.wim`), and fast system deployment to physical or virtual drives.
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
        ├── Modulo-Dashboard.ps1
        ├── Modulo-DeployVHD.ps1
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

When launching the script for the first time, you will be asked to configure two critical directories (saved in `config.json`, along with the interface language, which defaults to auto-detecting your OS culture and can be changed anytime under **[C] Settings → [3] Interface Language**):

1. **Mount Directory (`MOUNT_DIR`):** Empty folder (e.g., `C:\TEMP`) where the Windows image will be unpacked for editing.
2. **Scratch Directory (`Scratch_DIR`):** Temporary workspace for DISM (e.g., `C:\Scratch`). Short paths are recommended to avoid Windows' 260-character path limit when extracting deep packages.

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
* **Deploy to VHD / Physical Disk:** Applies your Windows image (WIM, ESD, or SWM set by choosing its first part) directly to an external drive or virtual disk, automating partitioning and boot sector setup. Includes a **Compact OS** option to shrink disk footprint on Windows 10/11 client editions (at the cost of higher CPU usage and slightly longer deployment). Can be canceled at any time (cleaning up the target artifacts created) and records total elapsed time. Before wiping, it revalidates the target disk and ensures the source image does not reside on it.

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
  * **DeltaPack Dual-Engine Packages:** Selecting a `manifest_*.json` file recognizes the package as a DeltaPack unit and executes its `deployment.order` (WIM → Actions → Deletions → Registry → Actions) instead of treating it as a loose addon.

### [ 7 ] System & Behavior (OS Settings)

* **Windows Features & .NET 3.5:** Enable native features such as Hyper-V or WSL, or add classic .NET Framework 3.5 support offline.
* **System Services:** Readable interface to disable unnecessary diagnostic or telemetry services, with the ability to restore factory startup defaults.
* **Tweaks & Offline Registry:** Visual engine applying curated privacy and performance tweaks, plus intelligent batch `.reg` file injection.

### [ 8 ] OOBE & Branding

* **OOBE Automation (Unattend.xml):** Generates XML answer files for unattended installations, skipping nag screens, configuring networks, user accounts, non-expiring passwords, and taskbar settings. Includes a button to launch the **WiOS** generator (`Tools\WiOS-Autounattend-Generator.html`) from the external import tab.
* **OEM Branding:** Customizes default wallpapers, lock screen, and manufacturer/support details in System Properties, allows permanently locking applied wallpapers and lock screens via system policies, and properly scales profile pictures for Windows 11. Includes a customizable OOBE intro video (reversible; shown automatically only on compatible Windows 11 images and hidden/collapsed on Windows 10 or unsupported builds) and a pre-apply confirmation summary listing changes and warnings before modifying the image.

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
