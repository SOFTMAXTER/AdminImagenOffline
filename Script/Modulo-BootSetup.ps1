# =================================================================
#  Modulo-BootSetup
#  CONTENIDO: Setup Legacy/Win10, bypass, fondos y Show-BootSetup-GUI.
#  DEPENDENCIAS: Write-Log, Enable-Privileges, Unlock-Single-File,
#                Restore-FileOwner; WinForms/System.Drawing solo al abrir la GUI.
#
# ==============================================================================
# Copyright (C) 2026 SOFTMAXTER
#
# DUAL LICENSING NOTICE:
# This software is dual-licensed. By default, AdminImagenOffline is 
# distributed under the GNU General Public License v3.0 (GPLv3).
# 
# 1. OPEN SOURCE (GPLv3):
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
# GNU General Public License for more details: <https://www.gnu.org/licenses/>.
#
# 2. COMMERCIAL LICENSE:
# If you wish to integrate this software into a proprietary/commercial product, 
# distribute it without revealing your source code, or require commercial 
# support, you must obtain a commercial license from the original author.
#
# Please contact softmaxter@hotmail.com for commercial licensing inquiries.
# ==============================================================================

# =================================================================
# Setup Legacy. El argumento /legacy se escribe en [LaunchApps].
# El respaldo vive en el mismo indice: sobrevive a Commit y desaparece
# junto con la modificacion si el usuario elige Discard.
# =================================================================
function Get-AIOBootSetupHash {
    param([AllowEmptyCollection()][byte[]]$Bytes)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($Bytes))).Replace('-', '') }
    finally { $sha.Dispose() }
}

function Get-AIOBootEditableAttributeMask {
    # SetFileAttributes no restaura SparseFile, ReparsePoint, Compressed ni Encrypted.
    return 0x3127 # ReadOnly, Hidden, System, Archive, Temporary, Offline, NotContentIndexed
}

function Get-AIOBootFileAttributes {
    param([Parameter(Mandatory=$true)][string]$Path)
    return [int][IO.File]::GetAttributes($Path)
}

function Set-AIOBootFileAttributesRaw {
    param([Parameter(Mandatory=$true)][string]$Path, [int]$Attributes)
    [IO.File]::SetAttributes($Path, [IO.FileAttributes]$Attributes)
}

function Set-AIOBootEditableAttributes {
    param([Parameter(Mandatory=$true)][string]$Path, [int]$Attributes)
    $mask = Get-AIOBootEditableAttributeMask
    $requested = $Attributes -band $mask
    if (((Get-AIOBootFileAttributes $Path) -band $mask) -eq $requested) { return }
    $value = if ($requested -eq 0) { [int][IO.FileAttributes]::Normal } else { $requested }
    Set-AIOBootFileAttributesRaw -Path $Path -Attributes $value
    $observed = Get-AIOBootFileAttributes $Path
    if (($observed -band $mask) -ne $requested) {
        throw (Get-AIOString 'errors.e008' -FormatArgs @($Path, ([IO.FileAttributes]$requested), ('{0:X}' -f $requested), ([IO.FileAttributes]$observed), ('{0:X}' -f $observed)))
    }
}

function Test-AIOBootSddlEquivalent {
    [CmdletBinding()]
    param(
        [AllowNull()][string]$Current,
        [AllowNull()][string]$Expected
    )

    if ([string]::Equals($Current, $Expected, [System.StringComparison]::Ordinal)) { return $true }
    if ([string]::IsNullOrWhiteSpace($Current) -or [string]::IsNullOrWhiteSpace($Expected)) { return $false }

    $pattern = '^(?<og>(?:O:.*?(?=G:|D:|S:|$))?(?:G:.*?(?=D:|S:|$))?)(?:(?<dsec>D:)(?<dflags>[A-Z_]*)(?<daces>.*?)(?=S:(?:[A-Z_]*(?:\(|$))|$))?(?:(?<ssec>S:)(?<sflags>[A-Z_]*)(?<saces>.*))?$'
    $m1 = [regex]::Match($Current, $pattern)
    $m2 = [regex]::Match($Expected, $pattern)
    if (-not $m1.Success -or -not $m2.Success) { return $false }

    $norm = {
        param($m)
        $sb = New-Object System.Text.StringBuilder
        [void]$sb.Append($m.Groups['og'].Value)
        if ($m.Groups['dsec'].Success) {
            $df = $m.Groups['dflags'].Value
            if ($df -cne 'NO_ACCESS_CONTROL') { $df = $df -replace 'AI|AR', '' }
            [void]$sb.Append('D:').Append($df).Append($m.Groups['daces'].Value)
        }
        if ($m.Groups['ssec'].Success) {
            $sf = $m.Groups['sflags'].Value
            if ($sf -cne 'NO_ACCESS_CONTROL') { $sf = $sf -replace 'AI|AR', '' }
            [void]$sb.Append('S:').Append($sf).Append($m.Groups['saces'].Value)
        }
        return $sb.ToString()
    }

    return ((& $norm $m1) -ceq (& $norm $m2))
}

function Assert-AIOBootFileState {
    param([string]$Path, $Expected, $Current, [string]$Context = '')
    if ([string]::IsNullOrWhiteSpace($Context)) { $Context = Get-AIOString 'bootsetup.ctx_verify_failed' }
    $differences = @()
    $mask = Get-AIOBootEditableAttributeMask
    if ($Current.Exists -ne $Expected.Exists) { $differences += Get-AIOString 'bootsetup.diff_existence' }
    if ($Expected.Exists -and $Current.Exists) {
        if ($Current.Hash -cne $Expected.Hash) { $differences += Get-AIOString 'bootsetup.diff_sha256' }
        if (($Current.Attributes -band $mask) -ne ($Expected.Attributes -band $mask)) {
            $differences += Get-AIOString 'bootsetup.diff_attrs_fmt' ('{0:X}' -f ($Expected.Attributes -band $mask)) ('{0:X}' -f ($Current.Attributes -band $mask))
        }
        if ($Expected.Sddl -and -not (Test-AIOBootSddlEquivalent -Current $Current.Sddl -Expected $Expected.Sddl)) { $differences += Get-AIOString 'bootsetup.diff_sddl' }
    }
    if ($differences.Count -gt 0) {
        # Registrar solo metadatos, nunca los bytes Base64 de los fondos.
        try {
            $detail = [ordered]@{
                Path = $Path; Differences = $differences
                ExpectedAttributes = $Expected.Attributes; CurrentAttributes = $Current.Attributes
                ExpectedSddl = $Expected.Sddl; CurrentSddl = $Current.Sddl
                ExpectedHash = $Expected.Hash; CurrentHash = $Current.Hash
            } | ConvertTo-Json -Compress
            Write-Log -LogLevel ERROR -Message "BootFileVerify: $detail"
        } catch { }
        throw (Get-AIOString 'errors.e648' -FormatArgs @(${Context}, $Path, ($differences -join '; ')))
    }
}

function Restore-AIOBootFileMetadata {
    param([string]$Path, $State)
    $failures = @()
    # Atributos primero, mientras aun puede existir el permiso temporal de escritura.
    # Una falla de atributos nunca debe impedir intentar restaurar la seguridad.
    try { Set-AIOBootEditableAttributes -Path $Path -Attributes $State.Attributes }
    catch { $failures += Get-AIOString 'bootsetup.err_attrs_fmt' $_.Exception.Message }
    if ($State.Sddl) {
        try {
            $sections = [Security.AccessControl.AccessControlSections]::Access -bor
                [Security.AccessControl.AccessControlSections]::Owner -bor
                [Security.AccessControl.AccessControlSections]::Group
            $current = Get-Acl -LiteralPath $Path -ErrorAction Stop
            # No reescribir una ACL intacta: evita cambios de herencia innecesarios.
            if (-not (Test-AIOBootSddlEquivalent -Current ($current.GetSecurityDescriptorSddlForm($sections)) -Expected $State.Sddl)) {
                Enable-Privileges | Out-Null
                $acl = New-Object System.Security.AccessControl.FileSecurity
                # Restaurar solo las secciones respaldadas; no tocar la auditoria SACL.
                $acl.SetSecurityDescriptorSddlForm($State.Sddl, $sections)
                Set-Acl -LiteralPath $Path -AclObject $acl -ErrorAction Stop
            }
        } catch { $failures += Get-AIOString 'bootsetup.err_security_fmt' $_.Exception.Message }
    }
    if ($failures.Count -gt 0) { throw (Get-AIOString 'errors.e526' -FormatArgs @($Path, ($failures -join '; '))) }
}

function Initialize-AIOBootFileReparseNative {
    [CmdletBinding()]
    param()

    if (-not ('AdminImagenOffline.AIOBootReparseNative' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace AdminImagenOffline {
    public static class AIOBootReparseNative {
        public static string ErrOpenReparsePrefix = "No se pudo abrir para consultar el reparse tag: ";
        public static string ErrQueryReparsePrefix = "No se pudo consultar el reparse tag: ";

        [StructLayout(LayoutKind.Sequential)]
        public struct AttributeTagInformation {
            public uint FileAttributes;
            public uint ReparseTag;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true, ExactSpelling = true)]
        private static extern SafeFileHandle CreateFileW(string fileName, uint desiredAccess,
            uint shareMode, IntPtr securityAttributes, uint creationDisposition,
            uint flagsAndAttributes, IntPtr templateFile);

        [DllImport("kernel32.dll", SetLastError = true, ExactSpelling = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetFileInformationByHandleEx(SafeFileHandle handle,
            int informationClass, out AttributeTagInformation information, uint bufferSize);

        public static AttributeTagInformation ReadInfo(string path) {
            string fullPath = Path.GetFullPath(path);
            if (!fullPath.StartsWith(@"\\?\", StringComparison.Ordinal)) {
                fullPath = fullPath.StartsWith(@"\\", StringComparison.Ordinal)
                    ? @"\\?\UNC\" + fullPath.Substring(2) : @"\\?\" + fullPath;
            }
            // Access=0: consultar metadatos. Compartir lectura/escritura/borrado.
            // OPEN_REPARSE_POINT evita resolver el enlace del archivo final.
            using (SafeFileHandle handle = CreateFileW(fullPath, 0, 7, IntPtr.Zero,
                3, 0x00200000 | 0x02000000, IntPtr.Zero)) {
                if (handle.IsInvalid) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), ErrOpenReparsePrefix + path);
                }
                AttributeTagInformation information;
                if (!GetFileInformationByHandleEx(handle, 9, out information,
                    (uint)Marshal.SizeOf(typeof(AttributeTagInformation)))) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), ErrQueryReparsePrefix + path);
                }
                if ((information.FileAttributes & 0x400) == 0) information.ReparseTag = 0;
                return information;
            }
        }
    }
}
'@ -ErrorAction Stop
    }
    [AdminImagenOffline.AIOBootReparseNative]::ErrOpenReparsePrefix = Get-AIOString 'bootsetup.err_open_reparse_prefix'
    [AdminImagenOffline.AIOBootReparseNative]::ErrQueryReparsePrefix = Get-AIOString 'bootsetup.err_query_reparse_prefix'
}

function Get-AIOBootFileReparseInfo {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$Path)

    Initialize-AIOBootFileReparseNative
    $info = [AdminImagenOffline.AIOBootReparseNative]::ReadInfo($Path)
    $tag = [uint32]$info.ReparseTag
    $tagHex = '0x{0:X8}' -f $tag
    $kind = switch ($tagHex) {
        '0x00000000' { 'None' }
        '0x80000008' { 'WIM' }
        '0x80000017' { 'WOF' }
        '0xA0000003' { 'MountPoint' }
        '0xA000000C' { 'SymbolicLink' }
        default { 'Other' }
    }
    return [pscustomobject]@{
        AttributesValue = [int]$info.FileAttributes
        Tag = $tag
        TagHex = $tagHex
        Kind = $kind
    }
}


function Get-AIOBootSetupFileState {
    param([Parameter(Mandatory=$true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        return [pscustomobject]@{ Exists = $false; Base64 = ''; Hash = ''; Attributes = 0; Sddl = '' }
    }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw (Get-AIOString 'errors.e568' -FormatArgs @($Path)) }
    # Validar el tipo de reparse antes de seguir el archivo. WIM/WOF son filtros
    # de almacenamiento; symlinks/junctions y tags desconocidos no se escriben.
    $attributes = Get-AIOBootFileAttributes $Path
    if (($attributes -band [int][IO.FileAttributes]::ReparsePoint) -ne 0) {
        $storage = Get-AIOBootFileReparseInfo -Path $Path
        if ($storage.TagHex -notin @('0x00000000', '0x80000008', '0x80000017') -or
            ($storage.AttributesValue -band [int][IO.FileAttributes]::Directory) -ne 0) {
            throw (Get-AIOString 'errors.e543' -FormatArgs @($Path, ($storage.TagHex)))
        }
    }
    $bytes = [IO.File]::ReadAllBytes($Path)
    $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    $sections = [Security.AccessControl.AccessControlSections]::Access -bor
                [Security.AccessControl.AccessControlSections]::Owner -bor
                [Security.AccessControl.AccessControlSections]::Group
    return [pscustomobject]@{
        Exists = $true
        Base64 = [Convert]::ToBase64String($bytes)
        Hash = Get-AIOBootSetupHash -Bytes $bytes
        Attributes = Get-AIOBootFileAttributes $Path
        Sddl = $acl.GetSecurityDescriptorSddlForm($sections)
    }
}

function Set-AIOBootSetupFileState {
    param([Parameter(Mandatory=$true)][string]$Path, [Parameter(Mandatory=$true)]$State)
    $before = Get-AIOBootSetupFileState -Path $Path
    $bytes = if ($State.Exists) { [Convert]::FromBase64String($State.Base64) } else { $null }
    $succeeded = $false
    try {
        try {
            if ($before.Exists) {
                Set-AIOBootEditableAttributes -Path $Path -Attributes ($before.Attributes -band (-bnot [int][IO.FileAttributes]::ReadOnly))
            }
            if ($State.Exists) { [IO.File]::WriteAllBytes($Path, [byte[]]$bytes) }
            elseif ($before.Exists) { Remove-Item -LiteralPath $Path -Force -ErrorAction Stop }
        } catch [System.UnauthorizedAccessException] {
            if (-not $before.Exists) { throw }
            Unlock-Single-File -FilePath $Path | Out-Null
            Set-AIOBootEditableAttributes -Path $Path -Attributes ($before.Attributes -band (-bnot [int][IO.FileAttributes]::ReadOnly))
            if ($State.Exists) { [IO.File]::WriteAllBytes($Path, [byte[]]$bytes) }
            else { Remove-Item -LiteralPath $Path -Force -ErrorAction Stop }
        }
        $succeeded = $true
    } finally {
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            $metadata = if ($State.Exists) { $State } else { $before }
            if ($metadata.Exists) {
                if ($succeeded) {
                    Restore-AIOBootFileMetadata -Path $Path -State $metadata
                } else {
                    try { Restore-AIOBootFileMetadata -Path $Path -State $metadata }
                    catch { Write-Log -LogLevel WARN -Message "BootSetup: Error al restaurar metadatos de '$Path' durante cleanup: $($_.Exception.Message)" }
                }
            }
        }
    }
    $after = Get-AIOBootSetupFileState -Path $Path
    Assert-AIOBootFileState -Path $Path -Expected $State -Current $after
    # Conservar la copia de seguridad del desbloqueador hasta verificar tambien
    # los permisos y atributos; nunca retirarla en un finally previo a verificar.
    if ($null -ne $Script:FileSDDL_Backups) {
        [void]$Script:FileSDDL_Backups.Remove([IO.Path]::GetFullPath($Path).ToLowerInvariant())
    }
}

function Assert-AIOBootSetupAvailable {
    param([Parameter(Mandatory=$true)][string]$MountPath)
    # Un WinPE de herramientas o un install.wim no deben recibir este cambio.
    foreach ($relative in @('setup.exe', 'sources\setup.exe', 'Windows\System32\winpeshl.exe')) {
        $file = Join-Path $MountPath $relative
        if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or
            (Get-Item -LiteralPath $file -Force -ErrorAction Stop).Length -eq 0) {
            throw (Get-AIOString 'errors.e226' -FormatArgs @($relative))
        }
    }
    $version = [Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $MountPath 'setup.exe'))
    if ($version.FileMajorPart -ne 10 -or $version.FileBuildPart -lt 10240) {
        throw (Get-AIOString 'errors.e225')
    }
}

function Test-AIOBootStandardShell {
    param([Parameter(Mandatory=$true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $true }
    # Solo reemplazar un INI estandar de un unico lanzador; admite /legacy.
    # Conservar scripts/DaRT y otros arranques personalizados sin alterarlos.
    $lines = @([IO.File]::ReadAllLines($Path) | ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and -not $_.StartsWith(';') -and -not $_.StartsWith('#') })
    if ($lines.Count -ne 2) { return $false }
    $launcher = '(?:%SYSTEMDRIVE%|X:)\\(?:sources\\)?setup\.exe'
    if ($lines[0] -ieq '[LaunchApp]') { return $lines[1] -match ('(?i)^AppPath\s*=\s*"?' + $launcher + '"?\s*$') }
    if ($lines[0] -ieq '[LaunchApps]') { return $lines[1] -match ('(?i)^"?' + $launcher + '"?(?:\s*,\s*/legacy)?\s*$') }
    return $false
}

function Get-AIOBootLegacySetupStatus {
    param([Parameter(Mandatory=$true)][string]$MountPath)
    try {
        $ini = Join-Path $MountPath 'Windows\System32\winpeshl.ini' -ErrorAction Stop
        if (-not (Test-Path -LiteralPath $ini -ErrorAction Stop)) {
            return [pscustomobject]@{ State = 'NotConfigured'; Label = (Get-AIOString 'bootsetup.badge_not_configured'); Color = 'DarkGray' }
        }
        # Leer el contenido del montaje cada vez que se dibuja el menu.
        # No depender del respaldo JSON ni de variables de la sesion anterior.
        $lines = @([IO.File]::ReadAllLines($ini) | ForEach-Object { $_.Trim() } |
            Where-Object { $_ -and -not $_.StartsWith(';') -and -not $_.StartsWith('#') })
        $launcher = '(?:"(?:%SYSTEMDRIVE%|X:)\\setup\.exe"|(?:%SYSTEMDRIVE%|X:)\\setup\.exe)'
        if ($lines.Count -eq 2 -and $lines[0] -ieq '[LaunchApps]' -and
            $lines[1] -match ('(?i)^' + $launcher + '\s*,\s*/legacy\s*$')) {
            return [pscustomobject]@{ State = 'Legacy'; Label = (Get-AIOString 'bootsetup.badge_legacy_active'); Color = 'Green' }
        }
        if (Test-AIOBootStandardShell -Path $ini) {
            return [pscustomobject]@{ State = 'NotConfigured'; Label = (Get-AIOString 'bootsetup.badge_not_configured'); Color = 'DarkGray' }
        }
        return [pscustomobject]@{ State = 'Custom'; Label = (Get-AIOString 'bootsetup.badge_other_config'); Color = 'Yellow' }
    } catch {
        # Un error de lectura no equivale a que el archivo no exista.
        return [pscustomobject]@{ State = 'Unreadable'; Label = (Get-AIOString 'bootsetup.badge_unreadable'); Color = 'Red' }
    }
}


function Get-AIOBootSetupBackup {
    param([Parameter(Mandatory=$true)][string]$Path)
    $backup = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($backup.Schema -ne 3) {
        throw (Get-AIOString 'errors.e554')
    }
    if ($backup.Owner -cne 'AdminImagenOffline.SetupLegacy' -or
        $null -eq $backup.Original -or $backup.Original.Exists -isnot [bool]) {
        throw (Get-AIOString 'errors.e555')
    }
    if ($backup.Original.Exists) {
        $bytes = [Convert]::FromBase64String($backup.Original.Base64)
        if ((Get-AIOBootSetupHash -Bytes $bytes) -cne $backup.Original.Hash -or
            [string]::IsNullOrWhiteSpace($backup.Original.Sddl) -or
            $null -eq $backup.Original.Attributes) {
            throw (Get-AIOString 'errors.e209')
        }
    } elseif ($backup.Original.Base64 -ne '' -or $backup.Original.Hash -ne '' -or $backup.Original.Sddl -ne '') {
        throw (Get-AIOString 'errors.e201')
    }
    return $backup
}

function Assert-AIOBootSetupConfiguration {
    param([Parameter(Mandatory=$true)][string]$MountPath, [Parameter(Mandatory=$true)]$Expected)
    $ini = Join-Path $MountPath 'Windows\System32\winpeshl.ini'
    $backupPath = Join-Path $MountPath 'Windows\System32\AdminImagenOffline.SetupLegacy.json'
    $current = Get-AIOBootSetupFileState -Path $ini
    Assert-AIOBootFileState -Path $ini -Expected $Expected.Ini -Current $current -Context (Get-AIOString 'bootsetup.ctx_winpeshl_changed') 
    if ($Expected.Mode -in @('Legacy')) {
        Assert-AIOBootSetupAvailable -MountPath $MountPath
        $backup = Get-AIOBootSetupBackup -Path $backupPath
        if ((Get-FileHash -LiteralPath $backupPath -Algorithm SHA256 -ErrorAction Stop).Hash -ne $Expected.BackupHash) {
            throw (Get-AIOString 'errors.e198')
        }
    } elseif (Test-Path -LiteralPath $backupPath) {
        throw (Get-AIOString 'errors.e355')
    }
}

function Set-AIOBootSetupMode {
    param(
        [Parameter(Mandatory=$true)][string]$MountPath,
        [Parameter(Mandatory=$true)][ValidateSet('Legacy', 'Original')][string]$Mode
    )
    $ini = Join-Path $MountPath 'Windows\System32\winpeshl.ini'
    $backupPath = Join-Path $MountPath 'Windows\System32\AdminImagenOffline.SetupLegacy.json'
    # Detectar un respaldo obsoleto sin interpretarlo, migrarlo ni borrarlo.
    if (Test-Path -LiteralPath (Join-Path $MountPath 'Windows\System32\AdminImagenOffline.SetupClassic.json')) {
        throw (Get-AIOString 'errors.e552')
    }
    $legacyBytes = [Text.Encoding]::ASCII.GetBytes("[LaunchApps]`r`n%SYSTEMDRIVE%\setup.exe, /legacy`r`n")
    $legacyHash = Get-AIOBootSetupHash -Bytes $legacyBytes
    $current = Get-AIOBootSetupFileState -Path $ini
    $backup = $null
    if (Test-Path -LiteralPath $backupPath) { $backup = Get-AIOBootSetupBackup -Path $backupPath }
    if ($Mode -eq 'Legacy') {
        Assert-AIOBootSetupAvailable -MountPath $MountPath
        $createdBackup = $false
        if ($null -ne $backup) {
            if (-not $current.Exists -or $current.Hash -ne $legacyHash) {
                throw (Get-AIOString 'errors.e228')
            }
        } else {
            if (-not (Test-AIOBootStandardShell -Path $ini)) {
                throw (Get-AIOString 'errors.e639')
            }
            $backup = [pscustomobject]@{ Schema = 3; Owner = 'AdminImagenOffline.SetupLegacy'; Original = $current }
            $jsonBytes = [Text.Encoding]::UTF8.GetBytes(($backup | ConvertTo-Json -Depth 4))
            $stream = [IO.File]::Open($backupPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
            $createdBackup = $true
            try { $stream.Write($jsonBytes, 0, $jsonBytes.Length) } finally { $stream.Dispose() }
        }
        try {
            $null = Get-AIOBootSetupBackup -Path $backupPath
            if ($current.Hash -ne $legacyHash) {
                $legacy = [pscustomobject]@{
                    Exists = $true; Base64 = [Convert]::ToBase64String($legacyBytes); Hash = $legacyHash
                    Attributes = $current.Attributes; Sddl = $current.Sddl
                }
                Set-AIOBootSetupFileState -Path $ini -State $legacy
            }
        } catch {
            $failure = $_.Exception.Message
            try {
                Set-AIOBootSetupFileState -Path $ini -State $current
                if ($createdBackup) { Remove-Item -LiteralPath $backupPath -Force -ErrorAction Stop }
            } catch {
                throw (Get-AIOString 'errors.e242' -FormatArgs @($failure, ($_.Exception.Message)))
            }
            throw (Get-AIOString 'errors.e412' -FormatArgs @($failure))
        }
    } else {
        if ($null -eq $backup) { throw (Get-AIOString 'errors.e408') }
        # Acepta el estado original para reintentar una limpieza interrumpida.
        $isOriginal = $current.Exists -eq $backup.Original.Exists -and
            (-not $current.Exists -or $current.Hash -eq $backup.Original.Hash)
        if (-not $isOriginal -and (-not $current.Exists -or $current.Hash -ne $legacyHash)) {
            throw (Get-AIOString 'errors.e640')
        }
        $backupState = Get-AIOBootSetupFileState -Path $backupPath
        Set-AIOBootSetupFileState -Path $ini -State $backup.Original
        Assert-AIOBootFileState -Path $ini -Expected $backup.Original -Current (Get-AIOBootSetupFileState $ini)
        Remove-AIOBootOperationBackup -Path $backupPath -Expected $backupState
    }
    $expected = [pscustomobject]@{
        Mode = $Mode; Ini = Get-AIOBootSetupFileState -Path $ini
        BackupHash = if ($Mode -eq 'Legacy') { (Get-FileHash -LiteralPath $backupPath -Algorithm SHA256 -ErrorAction Stop).Hash } else { '' }
    }
    Assert-AIOBootSetupConfiguration -MountPath $MountPath -Expected $expected
    $launchDescription = if ($Mode -eq 'Legacy') { 'Lanzador: %SYSTEMDRIVE%\setup.exe, /legacy.' } else { 'Inicio original recuperado.' }
    Write-Log -LogLevel INFO -Message "BootWimManager: Configuracion Setup verificada en el montaje. Modo: $Mode. $launchDescription"
    Write-AIOWrappedHost (Get-AIOString 'bootsetup.ok_prepared') -ForegroundColor Green
    return $expected
}

# =================================================================
# Fondos Windows Setup de Windows 10/11. Los archivos externos del medio
# se preparan en memoria y solo se escriben al guardar. No se edita el indice PE.
# =================================================================
function Get-AIOBootBackgroundPaths {
    param([switch]$Media)
    if ($Media) { return @('background.bmp', 'background_cli.bmp', 'background_cli.png', 'winpe.jpg', 'spwizimg.dll') }
    return @('Windows\System32\winpe.jpg', 'Windows\System32\setup.bmp',
        'sources\background.bmp', 'sources\background_cli.bmp', 'sources\background_cli.png',
        'sources\spwizimg.dll', 'Windows\System32\spwizimg.dll')
}

function Get-AIOBootBackgroundBackup {
    param([Parameter(Mandatory=$true)][string]$Path, [switch]$Media)
    $backup = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    $allowed = @(Get-AIOBootBackgroundPaths -Media:$Media)
    $owner = if ($Media) { 'AdminImagenOffline.SetupMediaBackground' } else { 'AdminImagenOffline.SetupBackground' }
    $seen = @{}
    if ($backup.Schema -ne 3) {
        $ex = [System.InvalidOperationException]::new((Get-AIOString 'errors.e557'))
        $ex.Data['AIOIncompatibleBackup'] = $true
        throw $ex
    }
    if ($backup.Owner -cne $owner -or
        @($backup.Files).Count -eq 0 -or @($backup.Files).Count -gt $allowed.Count) {
        throw (Get-AIOString 'errors.e558')
    }
    foreach ($entry in @($backup.Files)) {
        if ($entry.RelativePath -cnotin $allowed -or $seen.ContainsKey([string]$entry.RelativePath)) {
            throw (Get-AIOString 'errors.e199')
        }
        $seen[$entry.RelativePath] = $true
        if ($entry.Original.Exists -isnot [bool] -or -not $entry.Original.Exists -or
            (-not $Media -and [string]::IsNullOrWhiteSpace($entry.Original.Sddl)) -or $null -eq $entry.Original.Attributes -or
            -not $entry.PSObject.Properties['SkipReason'] -or
            $entry.AppliedHash -notmatch '^[A-Fa-f0-9]{64}$' -or $entry.PreviousHash -notmatch '^[A-Fa-f0-9]{64}$') {
            throw (Get-AIOString 'errors.e200')
        }
        $skipReason = Get-AIOBootBackgroundSkipReason $entry
        if ($skipReason -and ($skipReason -cne 'MissingBackground517' -or
            $entry.RelativePath -notmatch '(?i)(?:^|\\)spwizimg\.dll$' -or $entry.AppliedHash -cne $entry.PreviousHash)) {
            throw (Get-AIOString 'errors.e197')
        }
        $bytes = [Convert]::FromBase64String($entry.Original.Base64)
        if ((Get-AIOBootSetupHash -Bytes $bytes) -cne $entry.Original.Hash) {
            throw (Get-AIOString 'errors.e202' -FormatArgs @(($entry.RelativePath)))
        }
    }
    return $backup
}

function Get-AIOBootBackgroundStatus {
    param([Parameter(Mandatory=$true)][string]$MountPath, [switch]$Media)
    try {
        $relative = if ($Media) { 'AdminImagenOffline.SetupMediaBackground.json' } else { 'Windows\System32\AdminImagenOffline.SetupBackground.json' }
        $path = Join-Path $MountPath $relative -ErrorAction Stop
        if (-not (Test-Path -LiteralPath $path -ErrorAction Stop)) {
            return [pscustomobject]@{ Label = (Get-AIOString 'bootsetup.badge_no_record'); Color = 'DarkGray' }
        }
        $backup = Get-AIOBootBackgroundBackup -Path $path -Media:$Media
        foreach ($entry in @($backup.Files)) {
            $file = Join-Path $MountPath $entry.RelativePath
            if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or
                (Get-FileHash -LiteralPath $file -Algorithm SHA256 -ErrorAction Stop).Hash -ne $entry.AppliedHash) {
                return [pscustomobject]@{ Label = (Get-AIOString 'bootsetup.badge_modified_incomplete'); Color = 'Yellow' }
            }
        }
        $recorded = @($backup.Files | ForEach-Object { $_.RelativePath })
        $present = @(Get-AIOBootBackgroundPaths -Media:$Media | Where-Object {
            Test-Path -LiteralPath (Join-Path $MountPath $_) -PathType Leaf
        })
        if ($present.Count -ne $recorded.Count -or @($present | Where-Object { $_ -notin $recorded }).Count -gt 0) {
            return [pscustomobject]@{ Label = (Get-AIOString 'bootsetup.badge_modified_incomplete'); Color = 'Yellow' }
        }
        if (@($backup.Files | Where-Object { Get-AIOBootBackgroundSkipReason $_ }).Count -gt 0) {
            return [pscustomobject]@{ Label = (Get-AIOString 'bootsetup.badge_partial_wizard'); Color = 'Yellow' }
        }
        return [pscustomobject]@{ Label = (Get-AIOString 'bootsetup.badge_customized'); Color = 'Green' }
    } catch {
        $isIncompatible = ($null -ne $_.Exception.Data -and [bool]$_.Exception.Data['AIOIncompatibleBackup'])
        if (-not $isIncompatible) {
            $incompatTemplate = [string](Get-AIOString 'errors.e557')
            $incompatPrefix = ($incompatTemplate -split ':', 2)[0]
            $msg = [string]$_.Exception.Message
            if ($msg -ceq $incompatTemplate -or
                (-not [string]::IsNullOrWhiteSpace($incompatPrefix) -and $msg -like "$incompatPrefix`:*") -or
                $msg -like 'Respaldo de fondo incompatible:*' -or
                $msg -like 'Incompatible background backup:*') {
                $isIncompatible = $true
            }
        }
        if ($isIncompatible) {
            return [pscustomobject]@{ Label = (Get-AIOString 'bootsetup.badge_incompat_backup'); Color = 'Yellow' }
        }
        return [pscustomobject]@{ Label = (Get-AIOString 'bootsetup.badge_unverifiable'); Color = 'Red' }
    }
}

# Cargar solo datos de recursos: nunca ejecutar codigo de la DLL del medio.
function Initialize-AIOSetupResourceNative {
    if (-not ('AIOSetupBackgroundResourcesR5' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
public sealed class AIOSetupBackgroundProbeR5 {
    public Dictionary<ushort,byte[]> Images = new Dictionary<ushort,byte[]>();
    public string Inventory = AIOSetupBackgroundResourcesR5.NoneLabel;
    public int MissingError;
}
public static class AIOSetupBackgroundResourcesR5 {
    public static string NoneLabel = "ninguno";
    public static string ErrUnsupportedTypePrefix = "Tipo de fondo no admitido: ";
    public static string ErrPngIncomplete = "IMAGE 517: PNG incompleto.";
    public static string ErrPngInvalid = "IMAGE 517 no contiene un PNG reconocido.";
    public static string ErrPngIhdr = "IMAGE 517: encabezado PNG IHDR no valido.";
    public static string ErrPngDims = "IMAGE 517: dimensiones PNG no admitidas.";
    public static string ErrOpenSpwizimg = "No se pudo abrir spwizimg.dll como datos";
    public static string ErrNamePrefix = "nombre:";
    public static string ErrEnumEmptyFmt = "La enumeracion {0} termino sin recursos ni motivo de ausencia.";
    public static string ErrEnumLangsFmt = "{0} 517 existe, pero no se pudieron enumerar sus idiomas.";
    public static string ErrResSizeFmt = "Tamano de {0} 517 no admitido.";
    public static string ErrDibIncomplete = "DIB incompleto.";
    public static string ErrDibUnsupported = "Formato DIB del fondo no admitido.";
    public static string ErrDibTruncated = "DIB truncado.";
    public static string ErrNoReplaceBackgrounds = "No hay fondos para reemplazar.";
    private delegate bool EnumName(IntPtr module, IntPtr type, IntPtr name, IntPtr param);
    private delegate bool EnumLang(IntPtr module, IntPtr type, IntPtr name, ushort language, IntPtr param);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true, ExactSpelling=true)]
    private static extern IntPtr LoadLibraryExW(string path, IntPtr file, uint flags);
    [DllImport("kernel32.dll", SetLastError=true, ExactSpelling=true)] private static extern bool FreeLibrary(IntPtr module);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true, ExactSpelling=true)]
    private static extern bool EnumResourceLanguagesExW(IntPtr module, IntPtr type, IntPtr name, EnumLang callback, IntPtr param, uint flags, ushort language);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true, ExactSpelling=true)]
    private static extern bool EnumResourceNamesExW(IntPtr module, IntPtr type, EnumName callback, IntPtr param, uint flags, ushort language);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true, ExactSpelling=true)]
    private static extern IntPtr FindResourceExW(IntPtr module, IntPtr type, IntPtr name, ushort language);
    [DllImport("kernel32.dll", SetLastError=true, ExactSpelling=true)] private static extern uint SizeofResource(IntPtr module, IntPtr resource);
    [DllImport("kernel32.dll", SetLastError=true, ExactSpelling=true)] private static extern IntPtr LoadResource(IntPtr module, IntPtr resource);
    [DllImport("kernel32.dll", SetLastError=true, ExactSpelling=true)] private static extern IntPtr LockResource(IntPtr resource);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true, ExactSpelling=true)]
    private static extern IntPtr BeginUpdateResourceW(string file, bool deleteExisting);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true, ExactSpelling=true)]
    private static extern bool UpdateResourceW(IntPtr update, IntPtr type, IntPtr name, ushort language, byte[] data, uint size);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true, ExactSpelling=true)]
    private static extern bool EndUpdateResourceW(IntPtr update, bool discard);
    private static Exception Error(string action) { return Error(action, Marshal.GetLastWin32Error()); }
    private static Exception Error(string action, int code) {
        return new Win32Exception(code, action + " (Win32 " + code + "): " + new Win32Exception(code).Message);
    }
    private static IntPtr ResourceType(string kind) {
        if (kind == "BITMAP") return new IntPtr(2);
        if (kind == "IMAGE") return Marshal.StringToHGlobalUni("IMAGE");
        throw new ArgumentException(ErrUnsupportedTypePrefix + kind);
    }
    private static uint UInt32BE(byte[] bytes, int at) {
        return ((uint)bytes[at] << 24) | ((uint)bytes[at+1] << 16) | ((uint)bytes[at+2] << 8) | bytes[at+3];
    }
    public static void ValidatePayload(string kind, byte[] bytes) {
        if (kind == "BITMAP") { ToBitmap(bytes); return; }
        if (kind != "IMAGE") throw new ArgumentException(ErrUnsupportedTypePrefix + kind);
        byte[] signature = new byte[] {137,80,78,71,13,10,26,10};
        if (bytes == null || bytes.Length < 33) throw new InvalidDataException(ErrPngIncomplete);
        for (int i=0; i<signature.Length; i++)
            if (bytes[i] != signature[i]) throw new InvalidDataException(ErrPngInvalid);
        if (UInt32BE(bytes,8) != 13 || bytes[12] != 73 || bytes[13] != 72 || bytes[14] != 68 || bytes[15] != 82)
            throw new InvalidDataException(ErrPngIhdr);
        uint width = UInt32BE(bytes,16), height = UInt32BE(bytes,20);
        if (width == 0 || height == 0 || (ulong)width * height > 64000000)
            throw new InvalidDataException(ErrPngDims);
        // System.Drawing decodifica y verifica la imagen completa antes de escribir.
    }
    public static AIOSetupBackgroundProbeR5 Probe(string path, string kind) {
        IntPtr type = ResourceType(kind), module = IntPtr.Zero;
        try {
            module = LoadLibraryExW(Path.GetFullPath(path), IntPtr.Zero, 0x60); // DATAFILE_EXCLUSIVE | IMAGE_RESOURCE
            if (module == IntPtr.Zero) throw Error(ErrOpenSpwizimg);
            var report = new AIOSetupBackgroundProbeR5();
            var names = new List<string>();
            bool hasBackground = false;
            EnumName nameCallback = delegate(IntPtr m, IntPtr t, IntPtr n, IntPtr p) {
                long id = n.ToInt64();
                if (id >= 0 && id <= 65535) {
                    names.Add("#" + id);
                    if (id == 517) hasBackground = true;
                } else {
                    names.Add(ErrNamePrefix + Marshal.PtrToStringUni(n));
                }
                return true;
            };
            // RESOURCE_ENUM_LN | RESOURCE_ENUM_VALIDATE: solo esta DLL, sin MUI del anfitrion.
            bool namesOk = EnumResourceNamesExW(module, type, nameCallback, IntPtr.Zero, 0x9, 0);
            int namesError = Marshal.GetLastWin32Error();
            GC.KeepAlive(nameCallback);
            if (!namesOk) {
                // Solo ausencia explicita de seccion/tipo; cualquier otro fallo es fatal.
                if (names.Count == 0 && (namesError == 1812 || namesError == 1813)) {
                    report.MissingError = namesError;
                    return report;
                }
                throw Error("EnumResourceNamesEx " + kind, namesError);
            }
            if (names.Count == 0) throw new InvalidDataException(String.Format(ErrEnumEmptyFmt, kind));
            names.Sort(StringComparer.Ordinal);
            report.Inventory = String.Join(", ", names.ToArray());
            if (!hasBackground) {
                report.MissingError = 1814; // inventario completo: el ID numerico 517 no existe
                return report;
            }
            var languages = new List<ushort>();
            EnumLang callback = delegate(IntPtr m, IntPtr t, IntPtr n, ushort l, IntPtr p) { languages.Add(l); return true; };
            bool ok = EnumResourceLanguagesExW(module, type, new IntPtr(517), callback, IntPtr.Zero, 0x9, 0);
            int languageError = Marshal.GetLastWin32Error();
            GC.KeepAlive(callback);
            if (!ok) throw Error("EnumResourceLanguagesEx " + kind + " 517", languageError);
            if (languages.Count == 0) throw new InvalidDataException(String.Format(ErrEnumLangsFmt, kind));
            foreach (ushort language in languages) {
                IntPtr resource = FindResourceExW(module, type, new IntPtr(517), language);
                if (resource == IntPtr.Zero) throw Error("FindResourceEx " + kind + " 517");
                uint length = SizeofResource(module, resource);
                if (length < (kind == "BITMAP" ? 40u : 33u) || length > 256000000) throw new InvalidDataException(String.Format(ErrResSizeFmt, kind));
                IntPtr loaded = LoadResource(module, resource);
                if (loaded == IntPtr.Zero) throw Error("LoadResource " + kind + " 517");
                IntPtr data = LockResource(loaded);
                if (data == IntPtr.Zero) throw Error("LockResource " + kind + " 517");
                byte[] bytes = new byte[(int)length]; Marshal.Copy(data, bytes, 0, bytes.Length);
                ValidatePayload(kind, bytes); // los recursos presentes pero danados nunca se omiten
                report.Images.Add(language, bytes);
            }
            return report;
        } finally {
            if (module != IntPtr.Zero) FreeLibrary(module);
            if (kind == "IMAGE") Marshal.FreeHGlobal(type);
        }
    }
    public static Dictionary<ushort,byte[]> Read(string path, string kind) { return Probe(path, kind).Images; }
    public static byte[] ToBitmap(byte[] dib) {
        if (dib == null || dib.Length < 40) throw new InvalidDataException(ErrDibIncomplete);
        uint header = BitConverter.ToUInt32(dib,0), compression = BitConverter.ToUInt32(dib,16);
        int width = BitConverter.ToInt32(dib,4), height = BitConverter.ToInt32(dib,8);
        ushort bits = BitConverter.ToUInt16(dib,14);
        if ((header != 40 && header != 108 && header != 124) || width <= 0 || height == 0 ||
            (long)width * Math.Abs((long)height) > 64000000 || BitConverter.ToUInt16(dib,12) != 1 ||
            (bits != 1 && bits != 4 && bits != 8 && bits != 16 && bits != 24 && bits != 32) ||
            (compression != 0 && compression != 1 && compression != 2 && compression != 3) ||
            (compression == 1 && bits != 8) || (compression == 2 && bits != 4)) throw new InvalidDataException(ErrDibUnsupported);
        uint colors = BitConverter.ToUInt32(dib,32);
        if (colors == 0 && bits <= 8) colors = (uint)(1 << bits);
        long offset = header + colors * 4L + ((header == 40 && compression == 3) ? 12 : 0);
        long stride = (((long)width * bits + 31) / 32) * 4;
        long pixels = (compression == 1 || compression == 2) ? BitConverter.ToUInt32(dib,20) : stride * Math.Abs((long)height);
        if (offset < header || pixels <= 0 || offset + pixels > dib.Length) throw new InvalidDataException(ErrDibTruncated);
        byte[] bmp = new byte[dib.Length+14]; bmp[0]=66; bmp[1]=77;
        Buffer.BlockCopy(BitConverter.GetBytes(bmp.Length),0,bmp,2,4);
        Buffer.BlockCopy(BitConverter.GetBytes((int)(offset+14)),0,bmp,10,4);
        Buffer.BlockCopy(dib,0,bmp,14,dib.Length); return bmp;
    }
    public static void Replace(string path, Dictionary<ushort,byte[]> images, string kind) {
        if (images == null || images.Count == 0) throw new InvalidDataException(ErrNoReplaceBackgrounds);
        foreach (var image in images) ValidatePayload(kind, image.Value);
        IntPtr type = ResourceType(kind), update = IntPtr.Zero;
        try {
            update = BeginUpdateResourceW(path, false); // conservar todos los demas recursos
            if (update == IntPtr.Zero) throw Error("BeginUpdateResource");
            foreach (var image in images) {
                if (!UpdateResourceW(update, type, new IntPtr(517), image.Key, image.Value, (uint)image.Value.Length))
                    throw Error("UpdateResource " + kind + " 517");
            }
            IntPtr closing = update; update = IntPtr.Zero;
            if (!EndUpdateResourceW(closing, false)) throw Error("EndUpdateResource");
        } finally {
            if (update != IntPtr.Zero) EndUpdateResourceW(update, true);
            if (kind == "IMAGE") Marshal.FreeHGlobal(type);
        }
    }
}
'@ -ErrorAction Stop
    }
    [AIOSetupBackgroundResourcesR5]::NoneLabel = Get-AIOString 'bootsetup.none_label'
    [AIOSetupBackgroundResourcesR5]::ErrUnsupportedTypePrefix = Get-AIOString 'bootsetup.err_bg_type_prefix'
    [AIOSetupBackgroundResourcesR5]::ErrPngIncomplete = Get-AIOString 'bootsetup.err_png_incomplete'
    [AIOSetupBackgroundResourcesR5]::ErrPngInvalid = Get-AIOString 'bootsetup.err_png_invalid'
    [AIOSetupBackgroundResourcesR5]::ErrPngIhdr = Get-AIOString 'bootsetup.err_png_ihdr'
    [AIOSetupBackgroundResourcesR5]::ErrPngDims = Get-AIOString 'bootsetup.err_png_dims'
    [AIOSetupBackgroundResourcesR5]::ErrOpenSpwizimg = Get-AIOString 'bootsetup.err_open_spwizimg'
    [AIOSetupBackgroundResourcesR5]::ErrNamePrefix = Get-AIOString 'bootsetup.res_name_prefix'
    [AIOSetupBackgroundResourcesR5]::ErrEnumEmptyFmt = Get-AIOString 'bootsetup.err_enum_empty_fmt'
    [AIOSetupBackgroundResourcesR5]::ErrEnumLangsFmt = Get-AIOString 'bootsetup.err_enum_langs_fmt'
    [AIOSetupBackgroundResourcesR5]::ErrResSizeFmt = Get-AIOString 'bootsetup.err_res_size_fmt'
    [AIOSetupBackgroundResourcesR5]::ErrDibIncomplete = Get-AIOString 'bootsetup.err_dib_incomplete'
    [AIOSetupBackgroundResourcesR5]::ErrDibUnsupported = Get-AIOString 'bootsetup.err_dib_unsupported'
    [AIOSetupBackgroundResourcesR5]::ErrDibTruncated = Get-AIOString 'bootsetup.err_dib_truncated'
    [AIOSetupBackgroundResourcesR5]::ErrNoReplaceBackgrounds = Get-AIOString 'bootsetup.err_no_replace_bg'
}

function ConvertTo-AIOBootWizardBackgroundState {
    param([Parameter(Mandatory=$true)][string]$ImagePath, [Parameter(Mandatory=$true)]$Entry)
    Initialize-AIOSetupResourceNative
    $temp = Join-Path ([IO.Path]::GetTempPath()) ('AIO-Setup-' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($temp)
    $dll = Join-Path $temp 'spwizimg.dll'
    try {
        [IO.File]::WriteAllBytes($dll, [Convert]::FromBase64String($Entry.State.Base64))
        $origin = if ($Entry.PSObject.Properties['SourcePath']) { $Entry.SourcePath } else { $Entry.RelativePath }
        Write-Log -LogLevel INFO -Message "BootBackground: Inspeccionando recursos de $origin."
        $version = [Diagnostics.FileVersionInfo]::GetVersionInfo($dll).FileVersion
        $probes = @()
        foreach ($kind in @('BITMAP', 'IMAGE')) {
            $probe = [AIOSetupBackgroundResourcesR5]::Probe($dll, $kind)
            Write-Log -LogLevel INFO -Message "BootBackground: DLL $origin; version=$version; SHA256=$($Entry.State.Hash); $kind disponibles: $($probe.Inventory); ausencia=$($probe.MissingError)."
            $probes += [pscustomobject]@{ Kind = $kind; Result = $probe }
        }
        if (@($probes | Where-Object { $_.Result.MissingError -eq 0 }).Count -eq 0) {
            Write-Log -LogLevel WARN -Message "BootBackground: $origin no contiene BITMAP/517 ni IMAGE/517 reconocidos. DLL conservada sin escribir; personalizacion parcial del asistente."
            Write-AIOWrappedWarning (Get-AIOString 'bootsetup.warn_keep_origin' $origin)
            return [pscustomobject]@{ RelativePath = $Entry.RelativePath; State = $Entry.State; SkipReason = 'MissingBackground517' }
        }
        $plans = @()
        foreach ($item in $probes) {
            if ($item.Result.MissingError -ne 0) { continue }
            $kind = $item.Kind
            $resources = $item.Result.Images
            $replacements = New-Object 'System.Collections.Generic.Dictionary[UInt16,Byte[]]'
            foreach ($language in $resources.Keys) {
                # BITMAP contiene DIB; IMAGE contiene un archivo PNG completo.
                [byte[]]$inputBytes = if ($kind -eq 'BITMAP') {
                    [AIOSetupBackgroundResourcesR5]::ToBitmap($resources[$language])
                } else { $resources[$language] }
                $extension = if ($kind -eq 'BITMAP') { 'bmp' } else { 'png' }
                $virtualFile = [pscustomobject]@{
                    RelativePath = "$($Entry.RelativePath):$kind/517/$language.$extension"
                    State = [pscustomobject]@{ Base64 = [Convert]::ToBase64String($inputBytes); Attributes = 0; Sddl = '' }
                }
                $converted = @(ConvertTo-AIOBootBackgroundStates -ImagePath $ImagePath -Files @($virtualFile))
                $bytes = [Convert]::FromBase64String($converted[0].State.Base64)
                if ($kind -eq 'BITMAP') {
                    if ($bytes.Length -lt 54 -or $bytes[0] -ne 66 -or $bytes[1] -ne 77) { throw (Get-AIOString 'errors.e310') }
                    $payload = New-Object byte[] ($bytes.Length - 14)
                    [Array]::Copy($bytes, 14, $payload, 0, $payload.Length)
                } else {
                    # No quitar 14 bytes: el recurso IMAGE conserva la firma y todos los chunks PNG.
                    $payload = $bytes
                }
                [AIOSetupBackgroundResourcesR5]::ValidatePayload($kind, $payload)
                $replacements.Add($language, $payload)
            }
            $plans += [pscustomobject]@{ Kind = $kind; Images = $replacements; Inventory = $item.Result.Inventory }
        }
        # Terminar ambas conversiones antes de modificar la copia temporal.
        foreach ($plan in $plans) { [AIOSetupBackgroundResourcesR5]::Replace($dll, $plan.Images, $plan.Kind) }
        foreach ($item in $probes) {
            $after = [AIOSetupBackgroundResourcesR5]::Probe($dll, $item.Kind)
            if ($after.Inventory -cne $item.Result.Inventory -or $after.MissingError -ne $item.Result.MissingError) {
                throw (Get-AIOString 'errors.e019' -FormatArgs @(($item.Kind)))
            }
            if ($item.Result.MissingError -ne 0) { continue }
            $plan = $plans | Where-Object { $_.Kind -ceq $item.Kind } | Select-Object -First 1
            $verified = $after.Images
            if ($verified.Count -ne $plan.Images.Count) { throw (Get-AIOString 'errors.e018') }
            foreach ($language in $plan.Images.Keys) {
                if (-not $verified.ContainsKey($language) -or
                    (Get-AIOBootSetupHash $verified[$language]) -ne (Get-AIOBootSetupHash $plan.Images[$language])) {
                    throw (Get-AIOString 'errors.e529' -FormatArgs @(($plan.Kind), $language))
                }
                Write-Log -LogLevel INFO -Message "BootBackground: $origin; recurso $($plan.Kind)/517/$language verificado tras la sustitucion."
            }
        }
        $bytes = [IO.File]::ReadAllBytes($dll)
        return [pscustomobject]@{
            RelativePath = $Entry.RelativePath
            State = [pscustomobject]@{
                Exists = $true; Base64 = [Convert]::ToBase64String($bytes); Hash = Get-AIOBootSetupHash $bytes
                Attributes = $Entry.State.Attributes; Sddl = $Entry.State.Sddl
            }
        }
    } catch {
        $origin = if ($Entry.PSObject.Properties['SourcePath']) { $Entry.SourcePath } else { $Entry.RelativePath }
        throw (Get-AIOString 'errors.e506' -FormatArgs @($origin, ($_.Exception.GetBaseException().Message)))
    } finally {
        if ($temp -and (Test-Path -LiteralPath $temp)) {
            try {
                Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
                if (Test-Path -LiteralPath $temp) {
                    Write-Log -LogLevel WARN -Message "BootBackground: No se pudo eliminar completamente la carpeta temporal '$temp'."
                }
            } catch {
                Write-Log -LogLevel WARN -Message "BootBackground: Error al limpiar carpeta temporal '$temp': $($_.Exception.Message)"
            }
        }
    }
}

# Las conversiones sin omision no necesitan indicar un motivo.
function Get-AIOBootBackgroundSkipReason {
    param([Parameter(Mandatory=$true)]$Entry)
    if ($Entry.PSObject.Properties['SkipReason']) { return [string]$Entry.SkipReason }
    return ''
}

function Assert-AIOBootBackgroundHasChanges {
    param([Parameter(Mandatory=$true)][object[]]$Files)
    if (@($Files | Where-Object { -not (Get-AIOBootBackgroundSkipReason $_) }).Count -eq 0) {
        throw (Get-AIOString 'errors.e431')
    }
}

function ConvertTo-AIOBootBackgroundStates {
    param([Parameter(Mandatory=$true)][string]$ImagePath, [Parameter(Mandatory=$true)][object[]]$Files)
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop
    $source = $null
    $results = @()
    try {
        $source = [Drawing.Image]::FromFile($ImagePath)
        $formats = @([Drawing.Imaging.ImageFormat]::Jpeg.Guid, [Drawing.Imaging.ImageFormat]::Png.Guid,
            [Drawing.Imaging.ImageFormat]::Bmp.Guid)
        if ($source.RawFormat.Guid -notin $formats -or
            ([long]$source.Width * $source.Height) -gt 64000000) {
            throw (Get-AIOString 'errors.e586')
        }
        foreach ($entry in $Files) {
            if ($entry.RelativePath -match '(?i)(?:^|\\)spwizimg\.dll$') {
                $results += ConvertTo-AIOBootWizardBackgroundState -ImagePath $ImagePath -Entry $entry
                continue
            }
            $originalStream = $null; $original = $null; $bitmap = $null
            $graphics = $null; $output = $null; $verified = $null
            try {
                $originalStream = [IO.MemoryStream]::new([Convert]::FromBase64String($entry.State.Base64))
                $original = [Drawing.Image]::FromStream($originalStream)
                $width = $original.Width; $height = $original.Height
                # Algunos medios almacenan un BMP/PNG bajo el nombre winpe.jpg.
                # Mantener el formato real del archivo, no inferirlo por extension.
                $format = $original.RawFormat
                if ($format.Guid -notin $formats -or ([long]$width * $height) -gt 64000000) {
                    throw (Get-AIOString 'errors.e273' -FormatArgs @(($entry.RelativePath)))
                }
                # Un recurso de color solido puede medir pocos pixeles. No destruir
                # el detalle de la imagen elegida al reducirla a ese tamano.
                if ($width -lt 640 -or $height -lt 480) {
                    $width = 1024; $height = 768
                }
                Write-Log -LogLevel INFO -Message "BootBackground: $($entry.RelativePath): $($original.Width)x$($original.Height) -> $($width)x$($height), formato $format."
                $bitmap = [Drawing.Bitmap]::new($width, $height, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
                $graphics = [Drawing.Graphics]::FromImage($bitmap)
                $graphics.Clear([Drawing.Color]::Black)
                $graphics.CompositingQuality = [Drawing.Drawing2D.CompositingQuality]::HighQuality
                $graphics.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $graphics.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
                # Ajustar completa, centrada, sin deformar ni recortar logos.
                $scale = [Math]::Min($width / [double]$source.Width, $height / [double]$source.Height)
                $drawWidth = [Math]::Max(1, [int][Math]::Round($source.Width * $scale))
                $drawHeight = [Math]::Max(1, [int][Math]::Round($source.Height * $scale))
                $rect = [Drawing.Rectangle]::new([int](($width - $drawWidth) / 2),
                    [int](($height - $drawHeight) / 2), $drawWidth, $drawHeight)
                $graphics.DrawImage($source, $rect)
                $graphics.Dispose(); $graphics = $null
                $output = [IO.MemoryStream]::new()
                $bitmap.Save($output, $format)
                $bytes = $output.ToArray()
                $output.Position = 0
                $verified = [Drawing.Image]::FromStream($output)
                if ($verified.Width -ne $width -or $verified.Height -ne $height -or $verified.RawFormat.Guid -ne $format.Guid) {
                    throw (Get-AIOString 'errors.e311' -FormatArgs @(($entry.RelativePath)))
                }
                $results += [pscustomobject]@{
                    RelativePath = $entry.RelativePath
                    State = [pscustomobject]@{
                        Exists = $true; Base64 = [Convert]::ToBase64String($bytes)
                        Hash = Get-AIOBootSetupHash -Bytes $bytes
                        Attributes = $entry.State.Attributes; Sddl = $entry.State.Sddl
                    }
                }
            } finally {
                foreach ($resource in @($verified, $output, $graphics, $bitmap, $original, $originalStream)) {
                    if ($null -ne $resource) { $resource.Dispose() }
                }
            }
        }
    } finally { if ($null -ne $source) { $source.Dispose() } }
    return $results
}

function Assert-AIOBootBackgroundConfiguration {
    param([Parameter(Mandatory=$true)][string]$MountPath, [Parameter(Mandatory=$true)]$Expected)
    foreach ($entry in @($Expected.Files)) {
        $current = Get-AIOBootSetupFileState -Path (Join-Path $MountPath $entry.RelativePath)
        Assert-AIOBootFileState -Path (Join-Path $MountPath $entry.RelativePath) -Expected $entry.State -Current $current -Context (Get-AIOString 'bootsetup.ctx_bg_changed') 
    }
    $path = Join-Path $MountPath 'Windows\System32\AdminImagenOffline.SetupBackground.json'
    if ($Expected.Mode -eq 'Custom') {
        $null = Get-AIOBootBackgroundBackup -Path $path
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash -ne $Expected.BackupHash) {
            throw (Get-AIOString 'errors.e203')
        }
    } elseif (Test-Path -LiteralPath $path) { throw (Get-AIOString 'errors.e354') }
}

function Set-AIOBootBackground {
    param(
        [Parameter(Mandatory=$true)][string]$MountPath,
        [Parameter(Mandatory=$true)][ValidateSet('Custom', 'Original')][string]$Mode,
        [string]$ImagePath
    )
    # Defensa adicional al filtro del menu. No requiere activar Setup clasico.
    foreach ($relative in @('sources\setup.exe', 'Windows\System32\winpeshl.exe')) {
        if (-not (Test-Path -LiteralPath (Join-Path $MountPath $relative) -PathType Leaf)) {
            throw (Get-AIOString 'errors.e584')
        }
    }
    $backupPath = Join-Path $MountPath 'Windows\System32\AdminImagenOffline.SetupBackground.json'
    $backupBefore = Get-AIOBootSetupFileState -Path $backupPath
    $backup = $null
    if ($backupBefore.Exists) { $backup = Get-AIOBootBackgroundBackup -Path $backupPath }
    if ($Mode -eq 'Original' -and $null -eq $backup) { throw (Get-AIOString 'errors.e409') }
    $paths = @(Get-AIOBootBackgroundPaths | Where-Object {
        Test-Path -LiteralPath (Join-Path $MountPath $_) -PathType Leaf
    })
    if ($null -ne $backup) {
        $recorded = @($backup.Files | ForEach-Object { $_.RelativePath })
        if ($Mode -eq 'Custom' -and ($paths.Count -ne $recorded.Count -or
            @($paths | Where-Object { $_ -notin $recorded }).Count -gt 0)) {
            throw (Get-AIOString 'errors.e017')
        }
        if ($Mode -eq 'Original') { $paths = $recorded }
    }
    if ($paths.Count -eq 0) { throw (Get-AIOString 'errors.e420') }
    $before = @()
    foreach ($relative in $paths) {
        $state = Get-AIOBootSetupFileState -Path (Join-Path $MountPath $relative)
        if ($null -ne $backup) {
            $record = $backup.Files | Where-Object { $_.RelativePath -ceq $relative } | Select-Object -First 1
            if ($null -eq $record) { throw (Get-AIOString 'errors.e138') }
            $validHashes = if ($Mode -eq 'Original') {
                @($record.AppliedHash, $record.PreviousHash, $record.Original.Hash)
            } else { @($record.AppliedHash) }
            if (-not $state.Exists -or $state.Hash -notin $validHashes) {
                throw (Get-AIOString 'errors.e126' -FormatArgs @($relative))
            }
        }
        $before += [pscustomobject]@{ RelativePath = $relative; State = $state; SourcePath = Join-Path $MountPath $relative }
    }
    if ($Mode -eq 'Custom') {
        if ([string]::IsNullOrWhiteSpace($ImagePath) -or -not (Test-Path -LiteralPath $ImagePath -PathType Leaf)) {
            throw (Get-AIOString 'errors.e442')
        }
        # Completar toda la conversion antes de escribir el primer archivo.
        $desired = @(ConvertTo-AIOBootBackgroundStates -ImagePath $ImagePath -Files $before)
        Assert-AIOBootBackgroundHasChanges -Files $desired
        $records = @()
        foreach ($entry in $desired) {
            $prior = $before | Where-Object { $_.RelativePath -ceq $entry.RelativePath } | Select-Object -First 1
            $priorRecord = if ($null -ne $backup) { $backup.Files | Where-Object { $_.RelativePath -ceq $entry.RelativePath } | Select-Object -First 1 }
            $originalState = if ($null -ne $priorRecord) { $priorRecord.Original } else { $prior.State }
            $records += [pscustomobject]@{
                RelativePath = $entry.RelativePath; Original = $originalState
                AppliedHash = $entry.State.Hash; PreviousHash = $prior.State.Hash
                SkipReason = Get-AIOBootBackgroundSkipReason $entry
            }
        }
        $newBackup = [pscustomobject]@{ Schema = 3; Owner = 'AdminImagenOffline.SetupBackground'; Files = $records }
        $json = [Text.Encoding]::UTF8.GetBytes(($newBackup | ConvertTo-Json -Depth 6))
    } else {
        $desired = @($backup.Files | ForEach-Object { [pscustomobject]@{ RelativePath = $_.RelativePath; State = $_.Original } })
    }
    $attempted = @()
    $backupTouched = $false
    try {
        if ($Mode -eq 'Custom') {
            if ($backupBefore.Exists) {
                $backupTouched = $true
                $newBackupState = [pscustomobject]@{
                    Exists = $true; Base64 = [Convert]::ToBase64String($json); Hash = Get-AIOBootSetupHash -Bytes $json
                    Attributes = $backupBefore.Attributes; Sddl = $backupBefore.Sddl
                }
                Set-AIOBootSetupFileState -Path $backupPath -State $newBackupState
            } else {
                $stream = [IO.File]::Open($backupPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
                $backupTouched = $true
                try { $stream.Write($json, 0, $json.Length) } finally { $stream.Dispose() }
            }
            $null = Get-AIOBootBackgroundBackup -Path $backupPath
        }
        foreach ($entry in $desired) {
            # La DLL sin recurso se verifica, pero no se escribe ni se alteran sus metadatos.
            if (Get-AIOBootBackgroundSkipReason $entry) { continue }
            # Incluir el archivo actual por si la escritura falla a la mitad.
            $attempted += $entry.RelativePath
            Set-AIOBootSetupFileState -Path (Join-Path $MountPath $entry.RelativePath) -State $entry.State
        }
        if ($Mode -eq 'Original') {
            # Validar todos los recursos antes de retirar el respaldo compartido.
            foreach ($entry in $desired) {
                $path = Join-Path $MountPath $entry.RelativePath
                Assert-AIOBootFileState -Path $path -Expected $entry.State -Current (Get-AIOBootSetupFileState $path)
            }
            $backupTouched = $true
            Remove-AIOBootOperationBackup -Path $backupPath -Expected $backupBefore
        }
        $expected = [pscustomobject]@{
            Mode = $Mode; Files = $desired
            BackupHash = if ($Mode -eq 'Custom') { (Get-FileHash -LiteralPath $backupPath -Algorithm SHA256 -ErrorAction Stop).Hash } else { '' }
        }
        Assert-AIOBootBackgroundConfiguration -MountPath $MountPath -Expected $expected
    } catch {
        $failure = $_.Exception.Message
        $rollbackErrors = @()
        [Array]::Reverse($attempted)
        foreach ($relative in $attempted) {
            try {
                $prior = $before | Where-Object { $_.RelativePath -ceq $relative } | Select-Object -First 1
                Set-AIOBootSetupFileState -Path (Join-Path $MountPath $relative) -State $prior.State
            } catch { $rollbackErrors += $_.Exception.Message }
        }
        # Retener el respaldo original si cualquier archivo no pudo recuperarse.
        if ($backupTouched -and ($rollbackErrors.Count -eq 0 -or $Mode -eq 'Original')) {
            try { Set-AIOBootSetupFileState -Path $backupPath -State $backupBefore }
            catch { $rollbackErrors += $_.Exception.Message }
        }
        if ($rollbackErrors.Count -gt 0) {
            throw (Get-AIOString 'errors.e237' -FormatArgs @($failure, ($rollbackErrors -join '; ')))
        }
        throw (Get-AIOString 'errors.e415' -FormatArgs @($failure))
    }
    $skipped = @($desired | Where-Object { Get-AIOBootBackgroundSkipReason $_ })
    $prepared = @($desired | Where-Object { -not (Get-AIOBootBackgroundSkipReason $_) })
    Write-Log -LogLevel INFO -Message "BootWimManager: Recursos de fondo $Mode verificados; preparados=$($prepared.Count), DLL sin modificar=$($skipped.Count). Preparados: $($prepared.RelativePath -join ', '). Validacion visual pendiente de arranque."
    if ($skipped.Count -gt 0) {
        Write-AIOWrappedWarning (Get-AIOString 'bootsetup.warn_partial_bg')
    }
    Write-AIOWrappedHost (Get-AIOString 'bootsetup.ok_compat_prepared') -ForegroundColor Green
    return $expected
}


# El medio externo se identifica solo a partir del boot.wim seleccionado.
function Get-AIOBootMediaSources {
    param([Parameter(Mandatory=$true)][string]$BootPath)
    try {
        $file = Get-Item -LiteralPath $BootPath -ErrorAction Stop
        if ($file.PSIsContainer -or $file.Name -ine 'boot.wim' -or $file.Directory.Name -ine 'sources') { return $null }
        $sources = $file.Directory.FullName
        $root = $file.Directory.Parent.FullName
        if (-not (Test-Path -LiteralPath (Join-Path $root 'setup.exe') -PathType Leaf) -or
            -not (Test-Path -LiteralPath (Join-Path $sources 'setup.exe') -PathType Leaf)) { return $null }
        return $sources
    } catch { return $null }
}

function Get-AIOBootMediaFileState {
    param([Parameter(Mandatory=$true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        return [pscustomobject]@{ Exists = $false; Base64 = ''; Hash = ''; Attributes = 0; Sddl = '' }
    }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw (Get-AIOString 'errors.e567' -FormatArgs @($Path)) }
    if (([IO.File]::GetAttributes($Path) -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw (Get-AIOString 'errors.e413' -FormatArgs @($Path))
    }
    $bytes = [IO.File]::ReadAllBytes($Path)
    # Escritura in situ sin cambiar propietarios/ACL; funciona tambien en FAT32/exFAT.
    return [pscustomobject]@{
        Exists = $true; Base64 = [Convert]::ToBase64String($bytes); Hash = Get-AIOBootSetupHash $bytes
        Attributes = [int][IO.File]::GetAttributes($Path); Sddl = ''
    }
}

function Set-AIOBootMediaFileState {
    param([Parameter(Mandatory=$true)][string]$Path, [Parameter(Mandatory=$true)]$State, [switch]$CreateNew)
    $mask = Get-AIOBootEditableAttributeMask
    $before = Get-AIOBootMediaFileState $Path
    $bytes = if ($State.Exists) { [Convert]::FromBase64String($State.Base64) } else { $null }
    $created = $false
    $succeeded = $false
    try {
        if ($CreateNew) {
            try {
                $stream = [IO.File]::Open($Path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
                $created = $true
            } catch {
                $_.Exception.Data['AIOMediaFileUntouched'] = $true
                throw
            }
            try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
        } else {
            if ($before.Exists) {
                $writableAttrs = ([int]$before.Attributes -band $mask) -band (-bnot [int][IO.FileAttributes]::ReadOnly)
                if ($writableAttrs -eq 0) { $writableAttrs = [int][IO.FileAttributes]::Normal }
                [IO.File]::SetAttributes($Path, [IO.FileAttributes]$writableAttrs)
            }
            if ($State.Exists) { [IO.File]::WriteAllBytes($Path, [byte[]]$bytes) }
            elseif ($before.Exists) { Remove-Item -LiteralPath $Path -Force -ErrorAction Stop }
        }
        $succeeded = $true
    } finally {
        if ((-not $CreateNew -or $created) -and (Test-Path -LiteralPath $Path -PathType Leaf)) {
            $metadata = if ($State.Exists) { $State } else { $before }
            if ($metadata.Exists) {
                $targetAttrs = [int]$metadata.Attributes -band $mask
                if ($targetAttrs -eq 0) { $targetAttrs = [int][IO.FileAttributes]::Normal }
                if ($succeeded) {
                    [IO.File]::SetAttributes($Path, [IO.FileAttributes]$targetAttrs)
                } else {
                    try { [IO.File]::SetAttributes($Path, [IO.FileAttributes]$targetAttrs) }
                    catch { Write-Log -LogLevel WARN -Message "BootSetup: Error al restaurar atributos de '$Path' durante cleanup: $($_.Exception.Message)" }
                }
            }
        }
    }
    $after = Get-AIOBootMediaFileState $Path
    if ($after.Exists -ne $State.Exists -or ($State.Exists -and
        ($after.Hash -ne $State.Hash -or (($after.Attributes -band $mask) -ne ($State.Attributes -band $mask))))) {
        throw (Get-AIOString 'errors.e528' -FormatArgs @($Path))
    }
}

function New-AIOBootMediaBackgroundPlan {
    param([AllowNull()][string]$SourcesPath, [ValidateSet('Custom','Original')][string]$Mode, [string]$ImagePath)
    if ([string]::IsNullOrWhiteSpace($SourcesPath)) { return $null }
    $backupName = 'AdminImagenOffline.SetupMediaBackground.json'
    $backupPath = Join-Path $SourcesPath $backupName
    $backupBefore = Get-AIOBootMediaFileState $backupPath
    $backup = if ($backupBefore.Exists) { Get-AIOBootBackgroundBackup -Path $backupPath -Media } else { $null }
    if ($Mode -eq 'Original' -and $null -eq $backup) { return $null }
    $paths = @(Get-AIOBootBackgroundPaths -Media | Where-Object { Test-Path -LiteralPath (Join-Path $SourcesPath $_) -PathType Leaf })
    if ($null -ne $backup) {
        $recorded = @($backup.Files | ForEach-Object { $_.RelativePath })
        if ($Mode -eq 'Custom' -and ($paths.Count -ne $recorded.Count -or
            @($paths | Where-Object { $_ -notin $recorded }).Count -gt 0)) {
            throw (Get-AIOString 'errors.e016')
        }
        if ($Mode -eq 'Original') { $paths = $recorded }
    }
    if ($paths.Count -eq 0) { return $null }
    $before = @()
    foreach ($relative in $paths) {
        $state = Get-AIOBootMediaFileState (Join-Path $SourcesPath $relative)
        if ($null -ne $backup) {
            $record = $backup.Files | Where-Object { $_.RelativePath -ceq $relative } | Select-Object -First 1
            if ($null -eq $record) { throw (Get-AIOString 'errors.e137') }
            $valid = if ($Mode -eq 'Original') { @($record.AppliedHash, $record.PreviousHash, $record.Original.Hash) } else { @($record.AppliedHash) }
            if (-not $state.Exists -or $state.Hash -notin $valid) {
                throw (Get-AIOString 'errors.e125' -FormatArgs @($relative))
            }
        }
        $before += [pscustomobject]@{ RelativePath = $relative; State = $state; SourcePath = Join-Path $SourcesPath $relative }
    }
    if ($Mode -eq 'Custom') {
        $desired = @(ConvertTo-AIOBootBackgroundStates -ImagePath $ImagePath -Files $before)
        Assert-AIOBootBackgroundHasChanges -Files $desired
        $records = @($desired | ForEach-Object {
            $entry = $_
            $prior = $before | Where-Object { $_.RelativePath -ceq $entry.RelativePath } | Select-Object -First 1
            $priorRecord = if ($null -ne $backup) { $backup.Files | Where-Object { $_.RelativePath -ceq $entry.RelativePath } | Select-Object -First 1 }
            $original = if ($null -ne $priorRecord) { $priorRecord.Original } else { $prior.State }
            [pscustomobject]@{ RelativePath = $entry.RelativePath; Original = $original; AppliedHash = $entry.State.Hash; PreviousHash = $prior.State.Hash; SkipReason = Get-AIOBootBackgroundSkipReason $entry }
        })
        $manifest = [pscustomobject]@{ Schema = 3; Owner = 'AdminImagenOffline.SetupMediaBackground'; Files = $records }
        $bytes = [Text.Encoding]::UTF8.GetBytes(($manifest | ConvertTo-Json -Depth 6))
        $backupDesired = [pscustomobject]@{
            Exists = $true; Base64 = [Convert]::ToBase64String($bytes); Hash = Get-AIOBootSetupHash $bytes
            Attributes = if ($backupBefore.Exists) { $backupBefore.Attributes } else { [int][IO.FileAttributes]::Normal }; Sddl = ''
        }
    } else {
        $desired = @($backup.Files | ForEach-Object { [pscustomobject]@{ RelativePath = $_.RelativePath; State = $_.Original } })
        # Conservar el respaldo hasta que DISM confirme el Commit.
        $backupDesired = $backupBefore
    }
    return [pscustomobject]@{
        SourcesPath = $SourcesPath; Mode = $Mode; Files = $desired; Before = $before
        BackupName = $backupName; BackupBefore = $backupBefore; BackupDesired = $backupDesired
        Inventory = @(Get-AIOBootBackgroundPaths -Media | Where-Object { Test-Path -LiteralPath (Join-Path $SourcesPath $_) -PathType Leaf })
        Touched = @(); Written = @{}; NeedsRollback = $false
    }
}

function Assert-AIOBootMediaBackgroundPlan {
    param([Parameter(Mandatory=$true)]$Plan)
    $mask = Get-AIOBootEditableAttributeMask
    $inventory = @(Get-AIOBootBackgroundPaths -Media | Where-Object { Test-Path -LiteralPath (Join-Path $Plan.SourcesPath $_) -PathType Leaf })
    if (Compare-Object $inventory $Plan.Inventory) { throw (Get-AIOString 'errors.e020') }
    $entries = @($Plan.Before) + @([pscustomobject]@{ RelativePath = $Plan.BackupName; State = $Plan.BackupBefore })
    foreach ($entry in $entries) {
        $current = Get-AIOBootMediaFileState (Join-Path $Plan.SourcesPath $entry.RelativePath)
        if ($current.Exists -ne $entry.State.Exists -or ($current.Exists -and
            ($current.Hash -ne $entry.State.Hash -or (($current.Attributes -band $mask) -ne ($entry.State.Attributes -band $mask))))) {
            throw (Get-AIOString 'errors.e101' -FormatArgs @(($entry.RelativePath)))
        }
    }
}

function Undo-AIOBootMediaBackgroundPlan {
    param([Parameter(Mandatory=$true)]$Plan)
    $errors = @()
    $names = @($Plan.Touched)
    [Array]::Reverse($names)
    foreach ($relative in $names) {
        # El respaldo se revierte al final y solo si todos los fondos se recuperaron.
        if ($relative -eq $Plan.BackupName -and $errors.Count -gt 0) { continue }
        try {
            $path = Join-Path $Plan.SourcesPath $relative
            $current = Get-AIOBootMediaFileState $path
            $prior = if ($relative -eq $Plan.BackupName) { $Plan.BackupBefore } else {
                ($Plan.Before | Where-Object { $_.RelativePath -ceq $relative } | Select-Object -First 1).State
            }
            $written = $Plan.Written[$relative]
            if ($null -eq $written -or ($current.Exists -ne $written.Exists -or $current.Hash -ne $written.Hash)) {
                # Una reversion previa puede haber recuperado este archivo.
                if ($current.Exists -ne $prior.Exists -or $current.Hash -ne $prior.Hash) {
                    throw (Get-AIOString 'errors.e102' -FormatArgs @($relative))
                }
            }
            Set-AIOBootMediaFileState -Path $path -State $prior
        } catch { $errors += $_.Exception.Message }
    }
    if ($errors.Count -gt 0) { throw (Get-AIOString 'errors.e509' -FormatArgs @(($errors -join '; '))) }
    $Plan.NeedsRollback = $false
    $Plan.Touched = @(); $Plan.Written = @{}
}

function Invoke-AIOBootMediaBackgroundPlan {
    param([Parameter(Mandatory=$true)]$Plan)
    if ($Plan.NeedsRollback) { throw (Get-AIOString 'errors.e548') }
    Assert-AIOBootMediaBackgroundPlan $Plan
    $writes = @()
    if ($Plan.Mode -eq 'Custom') { $writes += [pscustomobject]@{ RelativePath = $Plan.BackupName; State = $Plan.BackupDesired } }
    $writes += @($Plan.Files | Where-Object { -not (Get-AIOBootBackgroundSkipReason $_) })
    $Plan.NeedsRollback = $true
    try {
        foreach ($entry in $writes) {
            $path = Join-Path $Plan.SourcesPath $entry.RelativePath
            $Plan.Touched += $entry.RelativePath
            $entrySucceeded = $false
            try {
                $create = $entry.RelativePath -eq $Plan.BackupName -and -not $Plan.BackupBefore.Exists
                Set-AIOBootMediaFileState -Path $path -State $entry.State -CreateNew:$create
                $entrySucceeded = $true
            } catch {
                if ($_.Exception.Data['AIOMediaFileUntouched']) {
                    $Plan.Touched = @($Plan.Touched | Where-Object { $_ -cne $entry.RelativePath })
                }
                throw
            } finally {
                if ($entry.RelativePath -cin $Plan.Touched) {
                    if ($entrySucceeded) {
                        $Plan.Written[$entry.RelativePath] = Get-AIOBootMediaFileState $path
                    } else {
                        try { $Plan.Written[$entry.RelativePath] = Get-AIOBootMediaFileState $path }
                        catch { Write-Log -LogLevel WARN -Message "BootSetup: Error al consultar estado de '$path' durante cleanup: $($_.Exception.Message)" }
                    }
                }
            }
        }
        $null = Get-AIOBootBackgroundBackup -Path (Join-Path $Plan.SourcesPath $Plan.BackupName) -Media
    } catch {
        $failure = $_.Exception.Message
        Undo-AIOBootMediaBackgroundPlan $Plan
        throw (Get-AIOString 'errors.e458' -FormatArgs @($failure))
    }
}

function Complete-AIOBootMediaBackgroundPlan {
    param([Parameter(Mandatory=$true)]$Plan)
    # DISM ya guardo la imagen; no deshacer el medio externo desde este punto.
    $Plan.NeedsRollback = $false
    foreach ($entry in $Plan.Files) {
        $current = Get-AIOBootMediaFileState (Join-Path $Plan.SourcesPath $entry.RelativePath)
        Assert-AIOBootFileState -Path (Join-Path $Plan.SourcesPath $entry.RelativePath) -Expected $entry.State -Current $current -Context (Get-AIOString 'bootsetup.ctx_media_bg_changed')
    }
    $backupPath = Join-Path $Plan.SourcesPath $Plan.BackupName
    if ((Get-AIOBootMediaFileState $backupPath).Hash -ne $Plan.BackupDesired.Hash) {
        throw (Get-AIOString 'errors.e205')
    }
    if ($Plan.Mode -eq 'Original') {
        Remove-AIOBootOperationBackup -Path $backupPath -Expected $Plan.BackupDesired -Media
        $Plan.BackupDesired = New-AIOBootAbsentFileState
        $Plan.Touched = @(); $Plan.Written = @{}
    }
}


# =================================================================
# Setup clasico estilo Windows 10: renombrado reversible de setupprep.exe.
# Los planes externos se preparan en memoria y se aplican antes del Commit.
# =================================================================
function Get-AIOBootOptionFileState {
    param([string]$Path, [switch]$Media)
    if ($Media) { return Get-AIOBootMediaFileState -Path $Path }
    return Get-AIOBootSetupFileState -Path $Path
}

function Set-AIOBootOptionFileState {
    param([string]$Path, $State, [switch]$Media)
    if ($Media) { Set-AIOBootMediaFileState -Path $Path -State $State }
    else { Set-AIOBootSetupFileState -Path $Path -State $State }
}

function New-AIOBootAbsentFileState {
    return [pscustomobject]@{ Exists = $false; Base64 = ''; Hash = ''; Attributes = 0; Sddl = '' }
}

# Solo retirar el archivo exacto de esta operacion despues de validar sus datos.
# Un fallo deja visible la limpieza pendiente y permite reintentar la restauracion.
function Remove-AIOBootOperationBackup {
    param([Parameter(Mandatory=$true)][string]$Path, [Parameter(Mandatory=$true)]$Expected, [switch]$Media)
    $current = Get-AIOBootOptionFileState -Path $Path -Media:$Media
    Assert-AIOBootFileState -Path $Path -Expected $Expected -Current $current -Context (Get-AIOString 'bootsetup.ctx_backup_changed')
    $absent = New-AIOBootAbsentFileState
    Set-AIOBootOptionFileState -Path $Path -State $absent -Media:$Media
    Assert-AIOBootFileState -Path $Path -Expected $absent -Current (Get-AIOBootOptionFileState -Path $Path -Media:$Media) -Context (Get-AIOString 'bootsetup.ctx_backup_delete_failed')
}

function New-AIOBootWin10Plan {
    param([string]$SourcesPath, [ValidateSet('Classic','Original')][string]$Mode, [switch]$Media)
    if ([string]::IsNullOrWhiteSpace($SourcesPath)) { return $null }
    if (-not (Test-Path -LiteralPath $SourcesPath -PathType Container)) { throw (Get-AIOString 'errors.e401' -FormatArgs @($SourcesPath)) }
    $names = @('setupprep.exe', 'setupprep.exe.aio.bak', 'AdminImagenOffline.SetupWin10.json')
    $before = @{}
    foreach ($name in $names) { $before[$name] = Get-AIOBootOptionFileState -Path (Join-Path $SourcesPath $name) -Media:$Media }
    $original = $before[$names[0]]; $renamed = $before[$names[1]]; $manifest = $before[$names[2]]
    if ($manifest.Exists) {
        $record = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($manifest.Base64)) | ConvertFrom-Json -ErrorAction Stop
        if ($record.Schema -ne 3 -or $record.Owner -cne 'AdminImagenOffline.SetupWin10' -or
            $record.Original.Hash -notmatch '^[A-Fa-f0-9]{64}$' -or $null -eq $record.Original.Attributes -or
            (-not $Media -and [string]::IsNullOrWhiteSpace($record.Original.Sddl))) { throw (Get-AIOString 'errors.e553') }
        if ($original.Exists -eq $renamed.Exists) { throw (Get-AIOString 'errors.e569') }
        $binary = if ($original.Exists) { $original } else { $renamed }
        Assert-AIOBootFileState -Path $SourcesPath -Expected $record.Original -Current $binary -Context (Get-AIOString 'bootsetup.ctx_setupprep_changed')
    } else {
        if ($Mode -eq 'Original') { return $null }
        if (-not $original.Exists) { throw (Get-AIOString 'errors.e453' -FormatArgs @($SourcesPath)) }
        if ($renamed.Exists) { throw (Get-AIOString 'errors.e623') }
        $binary = $original
    }
    $desired = @{}
    $absent = New-AIOBootAbsentFileState
    $desired[$names[0]] = if ($Mode -eq 'Classic') { $absent } else { $binary }
    $desired[$names[1]] = if ($Mode -eq 'Classic') { $binary } else { $absent }
    if ($manifest.Exists) { $desired[$names[2]] = $manifest }
    else {
        $record = [pscustomobject]@{ Schema = 3; Owner = 'AdminImagenOffline.SetupWin10'; Original = [pscustomobject]@{
            Exists = $true; Hash = $binary.Hash; Attributes = $binary.Attributes; Sddl = $binary.Sddl
        } }
        $bytes = [Text.Encoding]::UTF8.GetBytes(($record | ConvertTo-Json -Depth 5))
        $desired[$names[2]] = [pscustomobject]@{
            Exists = $true; Hash = Get-AIOBootSetupHash $bytes; Base64 = [Convert]::ToBase64String($bytes)
            Attributes = [int][IO.FileAttributes]::Normal; Sddl = ''
        }
    }
    return [pscustomobject]@{
        SourcesPath = $SourcesPath; Mode = $Mode; Media = [bool]$Media; Names = $names
        Before = $before; Desired = $desired; NeedsRollback = $false; ManifestCreated = $false
    }
}

function Assert-AIOBootWin10Plan {
    param($Plan, [switch]$Applied)
    $states = if ($Applied) { $Plan.Desired } else { $Plan.Before }
    foreach ($name in $Plan.Names) {
        $path = Join-Path $Plan.SourcesPath $name
        $current = Get-AIOBootOptionFileState -Path $path -Media:$Plan.Media
        Assert-AIOBootFileState -Path $path -Expected $states[$name] -Current $current -Context (Get-AIOString 'bootsetup.ctx_win10_state_changed')
    }
}

function Move-AIOBootSetupPrep {
    param([string]$Source, [string]$Destination, $State, [switch]$Media)
    if (Test-Path -LiteralPath $Destination) { throw (Get-AIOString 'errors.e622' -FormatArgs @($Destination)) }
    $moved = $false
    $succeeded = $false
    try {
        try { [IO.File]::Move($Source, $Destination); $moved = $true }
        catch [UnauthorizedAccessException] {
            if ($Media) { throw }
            Unlock-Single-File -FilePath $Source | Out-Null
            Set-AIOBootEditableAttributes -Path $Source -Attributes ($State.Attributes -band (-bnot [int][IO.FileAttributes]::ReadOnly))
            [IO.File]::Move($Source, $Destination); $moved = $true
        }
        $succeeded = $true
    } finally {
        $path = if ($moved) { $Destination } else { $Source }
        if (-not $Media -and (Test-Path -LiteralPath $path)) {
            if ($succeeded) {
                Restore-AIOBootFileMetadata -Path $path -State $State
            } else {
                try { Restore-AIOBootFileMetadata -Path $path -State $State }
                catch { Write-Log -LogLevel WARN -Message "BootSetup: Error al restaurar metadatos de '$path' durante cleanup: $($_.Exception.Message)" }
            }
        }
    }
    $current = Get-AIOBootOptionFileState -Path $Destination -Media:$Media
    Assert-AIOBootFileState -Path $Destination -Expected $State -Current $current
    if ($null -ne $Script:FileSDDL_Backups) { [void]$Script:FileSDDL_Backups.Remove([IO.Path]::GetFullPath($Source).ToLowerInvariant()) }
}

function Undo-AIOBootWin10Plan {
    param($Plan)
    if (-not $Plan.NeedsRollback) { return }
    $sourceName = $Plan.Names[0]; $backupName = $Plan.Names[1]; $manifestName = $Plan.Names[2]
    $current = @{}
    foreach ($name in $Plan.Names) { $current[$name] = Get-AIOBootOptionFileState -Path (Join-Path $Plan.SourcesPath $name) -Media:$Plan.Media }
    # Nunca borrar o reemplazar una segunda copia o un archivo ajeno.
    if ($current[$sourceName].Exists -eq $current[$backupName].Exists) { throw (Get-AIOString 'errors.e525') }
    $present = if ($current[$sourceName].Exists) { $sourceName } else { $backupName }
    $prior = if ($Plan.Before[$sourceName].Exists) { $sourceName } else { $backupName }
    if ($current[$present].Hash -cne $Plan.Before[$prior].Hash) { throw (Get-AIOString 'errors.e630') }
    if ($present -ne $prior) {
        Move-AIOBootSetupPrep -Source (Join-Path $Plan.SourcesPath $present) -Destination (Join-Path $Plan.SourcesPath $prior) -State $Plan.Before[$prior] -Media:$Plan.Media
    } elseif (-not $Plan.Media) { Restore-AIOBootFileMetadata -Path (Join-Path $Plan.SourcesPath $prior) -State $Plan.Before[$prior] }
    $manifestPath = Join-Path $Plan.SourcesPath $manifestName
    $currentManifest = $current[$manifestName]
    if ($Plan.ManifestCreated) {
        if ($currentManifest.Hash -cne $Plan.Desired[$manifestName].Hash) { throw (Get-AIOString 'errors.e189') }
        Set-AIOBootOptionFileState -Path $manifestPath -State $Plan.Before[$manifestName] -Media:$Plan.Media
    } else {
        Assert-AIOBootFileState -Path $manifestPath -Expected $Plan.Before[$manifestName] -Current $currentManifest
    }
    Assert-AIOBootWin10Plan -Plan $Plan
    $Plan.NeedsRollback = $false
    $Plan.ManifestCreated = $false
}

function Invoke-AIOBootWin10Plan {
    param($Plan)
    if ($Plan.NeedsRollback) { throw (Get-AIOString 'errors.e560') }
    Assert-AIOBootWin10Plan -Plan $Plan
    $Plan.NeedsRollback = $true
    try {
        $manifestName = $Plan.Names[2]
        if (-not $Plan.Before[$manifestName].Exists) {
            $path = Join-Path $Plan.SourcesPath $manifestName
            $bytes = [Convert]::FromBase64String($Plan.Desired[$manifestName].Base64)
            $stream = [IO.File]::Open($path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
            try {
                try {
                    $stream.Write($bytes, 0, $bytes.Length)
                    $stream.Flush($true)
                } finally {
                    $stream.Dispose()
                }
                Set-AIOBootEditableAttributes -Path $path -Attributes $Plan.Desired[$manifestName].Attributes
                $Plan.ManifestCreated = $true
            } catch {
                if (-not $Plan.ManifestCreated -and (Test-Path -LiteralPath $path -PathType Leaf)) {
                    try { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue } catch { }
                }
                throw
            }
        }
        $from = if ($Plan.Before[$Plan.Names[0]].Exists) { $Plan.Names[0] } else { $Plan.Names[1] }
        $to = if ($Plan.Mode -eq 'Classic') { $Plan.Names[1] } else { $Plan.Names[0] }
        if ($from -ne $to) {
            Move-AIOBootSetupPrep -Source (Join-Path $Plan.SourcesPath $from) -Destination (Join-Path $Plan.SourcesPath $to) -State $Plan.Before[$from] -Media:$Plan.Media
        }
        Assert-AIOBootWin10Plan -Plan $Plan -Applied
    } catch {
        $failure = $_.Exception.Message
        try { Undo-AIOBootWin10Plan -Plan $Plan }
        catch { throw (Get-AIOString 'errors.e241' -FormatArgs @($failure, ($_.Exception.Message))) }
        throw (Get-AIOString 'errors.e416' -FormatArgs @($failure))
    }
}

function Complete-AIOBootWin10Plan {
    param($Plan)
    $Plan.NeedsRollback = $false
    Assert-AIOBootWin10Plan -Plan $Plan -Applied
    if ($Plan.Mode -eq 'Original') {
        Remove-AIOBootOperationBackup -Path (Join-Path $Plan.SourcesPath $Plan.Names[2]) -Expected $Plan.Desired[$Plan.Names[2]] -Media:$Plan.Media
        $Plan.Desired[$Plan.Names[2]] = New-AIOBootAbsentFileState
        $Plan.ManifestCreated = $false
        Assert-AIOBootWin10Plan -Plan $Plan -Applied
    }
}

function Get-AIOBootWin10Status {
    param([string]$SourcesPath, [switch]$Media)
    if (-not $SourcesPath) { return (Get-AIOString 'bootsetup.win10_no_media') }
    try {
        $plan = New-AIOBootWin10Plan -SourcesPath $SourcesPath -Mode Original -Media:$Media
        if ($null -eq $plan) { return (Get-AIOString 'bootsetup.win10_no_change') }
        if ($plan.Before['setupprep.exe.aio.bak'].Exists) { return (Get-AIOString 'bootsetup.win10_classic_active') }
        return (Get-AIOString 'bootsetup.win10_restored_pending')
    } catch { return (Get-AIOString 'bootsetup.status_unverifiable_fmt' $_.Exception.Message) }
}

# =================================================================
# Bypass Win11: solo tres valores LabConfig en el SYSTEM del indice Setup.
# Se edita una COPIA temporal del hive. Nunca HKLM\SYSTEM del equipo anfitrion.
# =================================================================
function Get-AIOBootBypassNames { return @('BypassTPMCheck','BypassSecureBootCheck','BypassRAMCheck') }

function Get-AIOBootLabSnapshot {
    param($Root)
    $key = $Root.OpenSubKey('Setup\LabConfig', $false)
    try {
        $values = @(foreach ($name in (Get-AIOBootBypassNames)) {
            $exists = $null -ne $key -and $name -in $key.GetValueNames()
            $kind = ''; $data = $null
            if ($exists) {
                $kind = [string]$key.GetValueKind($name)
                $data = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            }
            [pscustomobject]@{ Name = $name; Exists = $exists; Kind = $kind; Data = $data }
        })
        return [pscustomobject]@{ KeyExists = ($null -ne $key); Values = $values }
    } finally { if ($null -ne $key) { $key.Dispose() } }
}

function Test-AIOBootLabValuesEqual {
    param($Left, $Right)
    # No comparar KeyExists: otros valores/subclaves ajenos pueden mantener LabConfig.
    return (ConvertTo-Json -InputObject @($Left.Values) -Depth 6 -Compress) -ceq (ConvertTo-Json -InputObject @($Right.Values) -Depth 6 -Compress)
}

function Assert-AIOBootLabSnapshot {
    param($Snapshot)
    $names = @(Get-AIOBootBypassNames)
    if ($Snapshot.KeyExists -isnot [bool] -or @($Snapshot.Values).Count -ne $names.Count) { throw (Get-AIOString 'errors.e551') }
    for ($i = 0; $i -lt $names.Count; $i++) {
        $entry = $Snapshot.Values[$i]
        if ($entry.Name -cne $names[$i] -or $entry.Exists -isnot [bool]) { throw (Get-AIOString 'errors.e192') }
        if ($entry.Exists -and $entry.Kind -notin @('DWord','QWord','String','ExpandString','MultiString','Binary','None')) { throw (Get-AIOString 'errors.e600') }
    }
}

function Set-AIOBootLabSnapshot {
    param($Root, $Snapshot)
    Assert-AIOBootLabSnapshot $Snapshot
    $key = $Root.CreateSubKey('Setup\LabConfig')
    try {
        foreach ($entry in $Snapshot.Values) {
            if (-not $entry.Exists) { $key.DeleteValue($entry.Name, $false); continue }
            $data = switch ($entry.Kind) {
                'DWord' { [int]$entry.Data }
                'QWord' { [long]$entry.Data }
                'Binary' { ,([byte[]]$entry.Data) }
                'None' { ,([byte[]]$entry.Data) }
                'MultiString' { ,([string[]]$entry.Data) }
                default { [string]$entry.Data }
            }
            $key.SetValue($entry.Name, $data, [Microsoft.Win32.RegistryValueKind]$entry.Kind)
        }
        $empty = $key.ValueCount -eq 0 -and $key.SubKeyCount -eq 0
        $key.Flush()
    } finally { $key.Dispose() }
    if (-not $Snapshot.KeyExists -and $empty) { $Root.DeleteSubKey('Setup\LabConfig', $false) }
    $Root.Flush()
}

function Invoke-AIOBootBypassHive {
    param([byte[]]$Bytes, $Desired = $null, $Expected = $null)
    $temp = Join-Path ([IO.Path]::GetTempPath()) ('AIO-LabConfig-' + [guid]::NewGuid().ToString('N'))
    $null = [IO.Directory]::CreateDirectory($temp)
    $path = Join-Path $temp 'SYSTEM'
    $keyName = 'AIO_LabConfig_' + [guid]::NewGuid().ToString('N')
    $loaded = $false; $root = $null; $base = $null
    try {
        [IO.File]::WriteAllBytes($path, $Bytes)
        $reg = Join-Path $env:SystemRoot 'System32\reg.exe'
        $output = & $reg load "HKLM\$keyName" $path 2>&1
        if ($LASTEXITCODE -ne 0) { throw (Get-AIOString 'errors.e477' -FormatArgs @($output)) }
        $loaded = $true
        $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Default)
        $root = $base.OpenSubKey($keyName, $true)
        if ($null -eq $root) { throw (Get-AIOString 'errors.e411') }
        $snapshot = Get-AIOBootLabSnapshot -Root $root
        if ($null -ne $Expected -and -not (Test-AIOBootLabValuesEqual $snapshot $Expected)) { throw (Get-AIOString 'errors.e368') }
        if ($null -ne $Desired) {
            Set-AIOBootLabSnapshot -Root $root -Snapshot $Desired
            $snapshot = Get-AIOBootLabSnapshot -Root $root
            if (-not (Test-AIOBootLabValuesEqual $snapshot $Desired)) { throw (Get-AIOString 'errors.e527') }
        }
        $root.Dispose(); $root = $null
        $base.Dispose(); $base = $null
        $output = & $reg unload "HKLM\$keyName" 2>&1
        if ($LASTEXITCODE -ne 0) { throw (Get-AIOString 'errors.e483' -FormatArgs @(${keyName}, $output)) }
        $loaded = $false
        return [pscustomobject]@{ Snapshot = $snapshot; Bytes = [IO.File]::ReadAllBytes($path) }
    } finally {
        if ($null -ne $root) { $root.Dispose() }
        if ($null -ne $base) { $base.Dispose() }
        if ($loaded) {
            $null = & $reg unload "HKLM\$keyName" 2>&1
            $loaded = $LASTEXITCODE -ne 0
        }
        if (-not $loaded) {
            try {
                Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
                if (Test-Path -LiteralPath $temp) {
                    Write-Log -LogLevel WARN -Message "LabConfig: No se pudo eliminar completamente la carpeta temporal '$temp'."
                }
            } catch {
                Write-Log -LogLevel WARN -Message "LabConfig: Error al limpiar carpeta temporal '$temp': $($_.Exception.Message)"
            }
        }
        else { Write-Log -LogLevel ERROR -Message "LabConfig: hive temporal retenido HKLM\$keyName ($path). La imagen no se reemplaza." }
    }
}

function Get-AIOBootLabSnapshotHash {
    param($Snapshot)
    return Get-AIOBootSetupHash -Bytes ([Text.Encoding]::UTF8.GetBytes(($Snapshot | ConvertTo-Json -Depth 8 -Compress)))
}

function Get-AIOBootBypassBackup {
    param([string]$Path)
    $record = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ($record.Schema -ne 3 -or $record.Owner -cne 'AdminImagenOffline.SetupBypass') { throw (Get-AIOString 'errors.e556') }
    Assert-AIOBootLabSnapshot $record.Original
    if ($record.OriginalHash -cne (Get-AIOBootLabSnapshotHash $record.Original)) { throw (Get-AIOString 'errors.e193') }
    return $record
}

function Get-AIOBootBypassDesired {
    return [pscustomobject]@{ KeyExists = $true; Values = @(foreach ($name in (Get-AIOBootBypassNames)) {
        [pscustomobject]@{ Name = $name; Exists = $true; Kind = 'DWord'; Data = 1 }
    }) }
}

function Set-AIOBootBypass {
    param([string]$MountPath, [ValidateSet('Enabled','Original')][string]$Mode)
    Assert-AIOBootSetupAvailable -MountPath $MountPath
    $hivePath = Join-Path $MountPath 'Windows\System32\config\SYSTEM'
    $backupPath = Join-Path $MountPath 'Windows\System32\AdminImagenOffline.SetupBypass.json'
    $before = Get-AIOBootSetupFileState -Path $hivePath
    if (-not $before.Exists) { throw (Get-AIOString 'errors.e437') }
    $backupBefore = Get-AIOBootSetupFileState -Path $backupPath
    $read = Invoke-AIOBootBypassHive -Bytes ([Convert]::FromBase64String($before.Base64))
    $original = $read.Snapshot
    $enabled = Get-AIOBootBypassDesired
    if ($backupBefore.Exists) {
        $record = Get-AIOBootBypassBackup -Path $backupPath
        $original = $record.Original
        if (-not (Test-AIOBootLabValuesEqual $read.Snapshot $enabled) -and
            -not (Test-AIOBootLabValuesEqual $read.Snapshot $original)) { throw (Get-AIOString 'errors.e376') }
    } elseif ($Mode -eq 'Original') { throw (Get-AIOString 'errors.e402') }
    $desired = if ($Mode -eq 'Enabled') { $enabled } else { $original }
    $edited = Invoke-AIOBootBypassHive -Bytes ([Convert]::FromBase64String($before.Base64)) -Expected $read.Snapshot -Desired $desired
    $next = [pscustomobject]@{ Exists = $true; Base64 = [Convert]::ToBase64String($edited.Bytes)
        Hash = Get-AIOBootSetupHash $edited.Bytes; Attributes = $before.Attributes; Sddl = $before.Sddl }
    $backupCreated = $false; $hiveTouched = $false
    try {
        Assert-AIOBootFileState -Path $hivePath -Expected $before -Current (Get-AIOBootSetupFileState $hivePath)
        if ($Mode -eq 'Enabled' -and -not $backupBefore.Exists) {
            $record = [pscustomobject]@{ Schema = 3; Owner = 'AdminImagenOffline.SetupBypass'; Original = $original; OriginalHash = Get-AIOBootLabSnapshotHash $original }
            $bytes = [Text.Encoding]::UTF8.GetBytes(($record | ConvertTo-Json -Depth 8))
            $stream = [IO.File]::Open($backupPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
            $backupCreated = $true
            try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
        }
        $hiveTouched = $true
        Set-AIOBootSetupFileState -Path $hivePath -State $next
        $expected = [pscustomobject]@{ Mode = $Mode; Values = $desired
            Backup = Get-AIOBootSetupFileState -Path $backupPath }
        # Reabrir el SYSTEM escrito y validar antes de borrar los datos de recuperacion.
        Assert-AIOBootBypassConfiguration -MountPath $MountPath -Expected $expected
        if ($Mode -eq 'Original') {
            Remove-AIOBootOperationBackup -Path $backupPath -Expected $backupBefore
            $expected.Backup = New-AIOBootAbsentFileState
        }
    } catch {
        $failure = $_.Exception.Message
        try {
            if ($hiveTouched) { Set-AIOBootSetupFileState -Path $hivePath -State $before }
            if ($backupCreated -or ($Mode -eq 'Original' -and $hiveTouched)) { Set-AIOBootSetupFileState -Path $backupPath -State $backupBefore }
        } catch { throw (Get-AIOString 'errors.e236' -FormatArgs @($failure, ($_.Exception.Message))) }
        throw (Get-AIOString 'errors.e414' -FormatArgs @($failure))
    }
    Write-Log -LogLevel INFO -Message "BootSetup: LabConfig $Mode preparado y verificado en el SYSTEM offline."
    return $expected
}

function Assert-AIOBootBypassConfiguration {
    param([string]$MountPath, $Expected)
    $bytes = [IO.File]::ReadAllBytes((Join-Path $MountPath 'Windows\System32\config\SYSTEM'))
    $read = Invoke-AIOBootBypassHive -Bytes $bytes
    if (-not (Test-AIOBootLabValuesEqual $read.Snapshot $Expected.Values)) { throw (Get-AIOString 'errors.e369') }
    $path = Join-Path $MountPath 'Windows\System32\AdminImagenOffline.SetupBypass.json'
    Assert-AIOBootFileState -Path $path -Expected $Expected.Backup -Current (Get-AIOBootSetupFileState -Path $path)
}

function Get-AIOBootBypassStatus {
    param([string]$MountPath)
    try {
        $read = Invoke-AIOBootBypassHive -Bytes ([IO.File]::ReadAllBytes((Join-Path $MountPath 'Windows\System32\config\SYSTEM')))
        $count = @($read.Snapshot.Values | Where-Object { $_.Exists -and $_.Kind -eq 'DWord' -and $_.Data -eq 1 }).Count
        return (Get-AIOString 'bootsetup.bypass_status_fmt' $count)
    } catch { return (Get-AIOString 'bootsetup.status_unverifiable_fmt' $_.Exception.Message) }
}

# =================================================================
# Sesion compartida con Environments. Se muta el mismo objeto para conservar
# expectativas, errores y plan externo entre aperturas y eventos WinForms.
# =================================================================
function New-AIOBootSetupSession {
    param(
        [Parameter(Mandatory=$true)][string]$MountPath,
        [Parameter(Mandatory=$true)][string]$BootPath,
        [switch]$IsSetupIndex
    )
    return [pscustomobject]@{
        MountPath = $MountPath; BootPath = $BootPath; IsSetupIndex = [bool]$IsSetupIndex
        MediaSources = if ($IsSetupIndex) { Get-AIOBootMediaSources -BootPath $BootPath } else { $null }
        SetupExpected = $null; BackgroundExpected = $null; MediaBackgroundPlan = $null
        SetupEditFailed = $false; BackgroundEditFailed = $false
        SetupError = ''; BackgroundError = ''; SelectedImagePath = ''
        Win10Expected = $null; MediaWin10Plan = $null; Win10EditFailed = $false; Win10Error = ''
        BypassExpected = $null; BypassEditFailed = $false; BypassError = ''
    }
}

function Assert-AIOBootSetupSessionEditable {
    param([Parameter(Mandatory=$true)]$Session)
    if (-not $Session.IsSetupIndex -or -not (Test-Path -LiteralPath $Session.MountPath -PathType Container)) {
        throw (Get-AIOString 'errors.e587')
    }
}

function Set-AIOBootSetupSessionMode {
    param([Parameter(Mandatory=$true)]$Session, [ValidateSet('Legacy','Original')][string]$Mode)
    try {
        Assert-AIOBootSetupSessionEditable -Session $Session
        $Session.SetupExpected = Set-AIOBootSetupMode -MountPath $Session.MountPath -Mode $Mode
        $Session.SetupEditFailed = $false
        $Session.SetupError = ''
    } catch {
        $Session.SetupEditFailed = $true
        $Session.SetupError = $_.Exception.Message
        throw
    }
}

function Set-AIOBootSetupSessionBackground {
    param(
        [Parameter(Mandatory=$true)]$Session,
        [ValidateSet('Custom','Original')][string]$Mode,
        [string]$ImagePath
    )
    try {
        Assert-AIOBootSetupSessionEditable -Session $Session
        Undo-AIOBootSetupExternalChanges -Session $Session
        # Validar el externo antes de tocar el montaje. Publicar el nuevo plan
        # solo despues del exito interno; un fallo bloquea el Commit.
        $nextMediaPlan = New-AIOBootMediaBackgroundPlan -SourcesPath $Session.MediaSources -Mode $Mode -ImagePath $ImagePath
        if ($Mode -eq 'Original' -and $null -ne $nextMediaPlan -and
            -not (Test-Path -LiteralPath (Join-Path $Session.MountPath 'Windows\System32\AdminImagenOffline.SetupBackground.json'))) {
            $nextExpected = $null
        } else {
            $nextExpected = Set-AIOBootBackground -MountPath $Session.MountPath -Mode $Mode -ImagePath $ImagePath
        }
        $Session.BackgroundExpected = $nextExpected
        $Session.MediaBackgroundPlan = $nextMediaPlan
        $Session.BackgroundEditFailed = $false
        $Session.BackgroundError = ''
        if ($Mode -eq 'Original') { $Session.SelectedImagePath = '' }
        else { $Session.SelectedImagePath = $ImagePath }
    } catch {
        $Session.BackgroundEditFailed = $true
        $Session.BackgroundError = $_.Exception.Message
        throw
    }
}

function Set-AIOBootSetupSessionWin10 {
    param($Session, [ValidateSet('Classic','Original')][string]$Mode)
    try {
        Assert-AIOBootSetupSessionEditable -Session $Session
        Assert-AIOBootSetupAvailable -MountPath $Session.MountPath
        if ($Mode -eq 'Classic' -and -not $Session.MediaSources) {
            throw (Get-AIOString 'errors.e582')
        }
        Undo-AIOBootSetupExternalChanges -Session $Session
        $media = New-AIOBootWin10Plan -SourcesPath $Session.MediaSources -Mode $Mode -Media
        $internal = New-AIOBootWin10Plan -SourcesPath (Join-Path $Session.MountPath 'sources') -Mode $Mode
        if ($null -eq $internal -and $null -eq $media) { throw (Get-AIOString 'errors.e406') }
        $expected = $null
        if ($null -ne $internal) {
            Invoke-AIOBootWin10Plan -Plan $internal
            Complete-AIOBootWin10Plan -Plan $internal
            $expected = $internal
        }
        $Session.Win10Expected = $expected
        $Session.MediaWin10Plan = $media
        $Session.Win10EditFailed = $false
        $Session.Win10Error = ''
        Write-Log -LogLevel INFO -Message "BootSetup: Renombrado estilo Windows 10 $Mode preparado; externo pendiente de Commit."
    } catch {
        $Session.Win10EditFailed = $true
        $Session.Win10Error = $_.Exception.Message
        throw
    }
}

function Set-AIOBootSetupSessionBypass {
    param($Session, [ValidateSet('Enabled','Original')][string]$Mode)
    try {
        Assert-AIOBootSetupSessionEditable -Session $Session
        $Session.BypassExpected = Set-AIOBootBypass -MountPath $Session.MountPath -Mode $Mode
        $Session.BypassEditFailed = $false
        $Session.BypassError = ''
    } catch {
        $Session.BypassEditFailed = $true
        $Session.BypassError = $_.Exception.Message
        throw
    }
}

function Invoke-AIOBootSetupPreCommit {
    param([Parameter(Mandatory=$true)]$Session)
    if ($Session.SetupEditFailed -or $Session.BackgroundEditFailed -or $Session.Win10EditFailed -or $Session.BypassEditFailed) {
        throw (Get-AIOString 'errors.e283')
    }
    if ($null -ne $Session.SetupExpected) { Assert-AIOBootSetupConfiguration -MountPath $Session.MountPath -Expected $Session.SetupExpected }
    if ($null -ne $Session.BackgroundExpected) { Assert-AIOBootBackgroundConfiguration -MountPath $Session.MountPath -Expected $Session.BackgroundExpected }
    if ($null -ne $Session.Win10Expected) { Assert-AIOBootWin10Plan -Plan $Session.Win10Expected -Applied }
    if ($null -ne $Session.BypassExpected) { Assert-AIOBootBypassConfiguration -MountPath $Session.MountPath -Expected $Session.BypassExpected }
    # Validar TODOS los planes antes de la primera escritura externa.
    if ($null -ne $Session.MediaWin10Plan) { Assert-AIOBootWin10Plan -Plan $Session.MediaWin10Plan }
    if ($null -ne $Session.MediaBackgroundPlan) { Assert-AIOBootMediaBackgroundPlan -Plan $Session.MediaBackgroundPlan }
    try {
        if ($null -ne $Session.MediaWin10Plan) { Invoke-AIOBootWin10Plan -Plan $Session.MediaWin10Plan }
        if ($null -ne $Session.MediaBackgroundPlan) { Invoke-AIOBootMediaBackgroundPlan -Plan $Session.MediaBackgroundPlan }
    } catch {
        $failure = $_.Exception.Message
        try { Undo-AIOBootSetupExternalChanges -Session $Session }
        catch { throw (Get-AIOString 'errors.e461' -FormatArgs @($failure, ($_.Exception.Message))) }
        throw $failure
    }
}

function Complete-AIOBootSetupCommit {
    param([Parameter(Mandatory=$true)]$Session)
    # DISM ya confirmo: ninguna falla de limpieza puede revertir un externo.
    foreach ($plan in @($Session.MediaWin10Plan, $Session.MediaBackgroundPlan)) {
        if ($null -ne $plan) { $plan.NeedsRollback = $false }
    }
    $failures = @()
    if ($null -ne $Session.MediaWin10Plan) {
        try { Complete-AIOBootWin10Plan -Plan $Session.MediaWin10Plan } catch { $failures += $_.Exception.Message }
    }
    if ($null -ne $Session.MediaBackgroundPlan) {
        try { Complete-AIOBootMediaBackgroundPlan -Plan $Session.MediaBackgroundPlan } catch { $failures += $_.Exception.Message }
    }
    if ($failures.Count -gt 0) { throw ($failures -join '; ') }
    # Ya no quedan planes pendientes ni copias de recuperacion de esta sesion.
    foreach ($name in @('SetupExpected','BackgroundExpected','Win10Expected','BypassExpected','MediaWin10Plan','MediaBackgroundPlan')) {
        $Session.$name = $null
    }
    $Session.SelectedImagePath = ''
}

function Undo-AIOBootSetupExternalChanges {
    param([Parameter(Mandatory=$true)]$Session)
    $failures = @()
    if ($null -ne $Session.MediaBackgroundPlan -and $Session.MediaBackgroundPlan.NeedsRollback) {
        try { Undo-AIOBootMediaBackgroundPlan -Plan $Session.MediaBackgroundPlan }
        catch {
            $Session.BackgroundEditFailed = $true
            $Session.BackgroundError = $_.Exception.Message
            $failures += $_.Exception.Message
        }
    }
    if ($null -ne $Session.MediaWin10Plan -and $Session.MediaWin10Plan.NeedsRollback) {
        try { Undo-AIOBootWin10Plan -Plan $Session.MediaWin10Plan }
        catch {
            $Session.Win10EditFailed = $true
            $Session.Win10Error = $_.Exception.Message
            $failures += $_.Exception.Message
        }
    }
    if ($failures.Count -gt 0) { throw ($failures -join '; ') }
}

function Get-AIOBootSetupSessionSummary {
    param([Parameter(Mandatory=$true)]$Session)
    $lines = @()
    if ($null -ne $Session.SetupExpected) {
        if ($Session.SetupExpected.Mode -in @('Legacy')) { $lines += Get-AIOString 'bootsetup.sum_setup_legacy' }
        else { $lines += Get-AIOString 'bootsetup.sum_setup_original' }
    }
    if ($null -ne $Session.BackgroundExpected) {
        if ($Session.BackgroundExpected.Mode -eq 'Custom') { $lines += Get-AIOString 'bootsetup.sum_bg_custom' }
        else { $lines += Get-AIOString 'bootsetup.sum_bg_original' }
        $skipped = @($Session.BackgroundExpected.Files | Where-Object { Get-AIOBootBackgroundSkipReason $_ }).Count
        if ($skipped -gt 0) { $lines += Get-AIOString 'bootsetup.sum_bg_partial_internal' $skipped }
    }
    if ($null -ne $Session.MediaBackgroundPlan) {
        $skipped = @($Session.MediaBackgroundPlan.Files | Where-Object { Get-AIOBootBackgroundSkipReason $_ }).Count
        $prepared = @($Session.MediaBackgroundPlan.Files).Count - $skipped
        $lines += Get-AIOString 'bootsetup.sum_media_bg_prepared' $prepared
        if ($skipped -gt 0) { $lines += Get-AIOString 'bootsetup.sum_bg_partial_external' $skipped }
        if ($Session.MediaBackgroundPlan.NeedsRollback) { $lines += Get-AIOString 'bootsetup.sum_media_rollback' }
    }
    if ($null -ne $Session.Win10Expected -or $null -ne $Session.MediaWin10Plan) {
        $plan = if ($null -ne $Session.Win10Expected) { $Session.Win10Expected } else { $Session.MediaWin10Plan }
        if ($plan.Mode -eq 'Classic') { $lines += Get-AIOString 'bootsetup.sum_win10_classic' }
        else { $lines += Get-AIOString 'bootsetup.sum_win10_original' }
    }
    if ($null -ne $Session.BypassExpected) {
        if ($Session.BypassExpected.Mode -eq 'Enabled') { $lines += Get-AIOString 'bootsetup.sum_bypass_enabled' }
        else { $lines += Get-AIOString 'bootsetup.sum_bypass_original' }
    }
    if ($Session.Win10EditFailed) { $lines += Get-AIOString 'bootsetup.sum_err_win10' $Session.Win10Error }
    if ($Session.BypassEditFailed) { $lines += Get-AIOString 'bootsetup.sum_err_bypass' $Session.BypassError }
    if ($Session.SetupEditFailed) { $lines += Get-AIOString 'bootsetup.sum_err_setup' $Session.SetupError }
    if ($Session.BackgroundEditFailed) { $lines += Get-AIOString 'bootsetup.sum_err_bg' $Session.BackgroundError }
    if ($lines.Count -eq 0) { $lines += Get-AIOString 'bootsetup.sum_no_changes' }
    return ($lines -join "`r`n")
}

# =================================================================
# Interfaz WinForms. Cerrar solo vuelve al menu; nunca guarda ni descarta.
# =================================================================
function Show-BootSetup-GUI {
    param([Parameter(Mandatory=$true)]$Session)
    Assert-AIOBootSetupSessionEditable -Session $Session
    if ($Script:IMAGE_MOUNTED -ne 1 -or $Script:MOUNT_DIR -ne $Session.MountPath -or $Script:WIM_FILE_PATH -ne $Session.BootPath) {
        throw (Get-AIOString 'errors.e359')
    }
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop
    $view = [pscustomobject]@{ Busy = $false }
    $form = New-Object Windows.Forms.Form
    $form.Text = Get-AIOString 'bootsetup.form_title'
    $form.AutoScaleDimensions = New-Object Drawing.SizeF(96,96)
    $form.AutoScaleMode = 'Dpi'
    $form.ClientSize = New-Object Drawing.Size(1080,720)
    $form.MinimumSize = $form.Size
    $form.StartPosition = 'CenterScreen'
    $form.BackColor = [Drawing.Color]::FromArgb(30,30,30)
    $form.ForeColor = [Drawing.Color]::WhiteSmoke
    $uiFont = New-Object Drawing.Font('Segoe UI',9)
    $titleFont = New-Object Drawing.Font('Segoe UI',14,[Drawing.FontStyle]::Bold)
    $form.Font = $uiFont
    $tips = New-Object Windows.Forms.ToolTip
    $tips.AutoPopDelay = 14000
    $tips.InitialDelay = 350
    $tips.ReshowDelay = 100
    $tips.ShowAlways = $true

    function New-SetupLabel {
        param($Parent,[string]$Text,[int]$X,[int]$Y,[int]$Width,[int]$Height)
        $control = New-Object Windows.Forms.Label
        $control.Text = $Text
        $control.Location = New-Object Drawing.Point($X,$Y)
        $control.Size = New-Object Drawing.Size($Width,$Height)
        $Parent.Controls.Add($control)
        return $control
    }
    function New-SetupButton {
        param($Parent,[string]$Text,[int]$X,[int]$Y,[int]$Width,[string]$Tip,[switch]$Primary)
        $control = New-Object Windows.Forms.Button
        $control.Text = $Text
        $control.Location = New-Object Drawing.Point($X,$Y)
        $control.Size = New-Object Drawing.Size($Width,34)
        $control.FlatStyle = 'Flat'
        $control.FlatAppearance.BorderSize = 0
        $control.BackColor = if ($Primary) { [Drawing.Color]::RoyalBlue } else { [Drawing.Color]::FromArgb(65,65,68) }
        $control.ForeColor = [Drawing.Color]::White
        $tips.SetToolTip($control,$Tip)
        $Parent.Controls.Add($control)
        return $control
    }
    function New-SetupGroup {
        param($Parent,[string]$Text,[int]$X,[int]$Y,[int]$Width,[int]$Height)
        $control = New-Object Windows.Forms.GroupBox
        $control.Text = $Text
        $control.Location = New-Object Drawing.Point($X,$Y)
        $control.Size = New-Object Drawing.Size($Width,$Height)
        $control.ForeColor = $form.ForeColor
        $Parent.Controls.Add($control)
        return $control
    }

    $title = New-SetupLabel $form (Get-AIOString 'bootsetup.ui_title') 18 12 1040 30
    $title.Font = $titleFont
    $target = New-SetupLabel $form (Get-AIOString 'bootsetup.ui_target_fmt' $Session.BootPath $Session.MountPath) 18 45 1040 32
    $target.Anchor = 'Top,Left,Right'
    $target.AutoEllipsis = $true
    $target.ForeColor = [Drawing.Color]::Silver
    $tips.SetToolTip($target,$target.Text)

    $tabs = New-Object Windows.Forms.TabControl
    $tabs.Location = New-Object Drawing.Point(18,84)
    $tabs.Size = New-Object Drawing.Size(520,490)
    $tabs.Anchor = 'Top,Bottom,Left'
    $form.Controls.Add($tabs)
    $pageSetup = New-Object Windows.Forms.TabPage
    $pageSetup.Text = Get-AIOString 'bootsetup.tab_setup'
    $pageBackground = New-Object Windows.Forms.TabPage
    $pageBackground.Text = Get-AIOString 'bootsetup.tab_bg'
    foreach ($page in @($pageSetup,$pageBackground)) {
        $page.BackColor = $form.BackColor
        $page.ForeColor = $form.ForeColor
        $page.AutoScroll = $true
        $tabs.TabPages.Add($page)
    }
    $tips.SetToolTip($tabs,(Get-AIOString 'tips.bootsetup.tabs'))
    if (Get-Command Set-AIOTabControlStyle -ErrorAction SilentlyContinue) { Set-AIOTabControlStyle -TabControl $tabs }

    $legacyGroup = New-SetupGroup $pageSetup (Get-AIOString 'bootsetup.grp_legacy') 10 10 488 130
    $legacyStatus = New-SetupLabel $legacyGroup '' 12 23 464 20
    $null = New-SetupLabel $legacyGroup (Get-AIOString 'bootsetup.desc_legacy') 12 46 464 34
    $btnLegacy = New-SetupButton $legacyGroup (Get-AIOString 'bootsetup.btn_legacy') 12 87 222 (Get-AIOString 'bootsetup.tip_legacy') -Primary
    $btnOriginal = New-SetupButton $legacyGroup (Get-AIOString 'bootsetup.btn_original') 247 87 228 (Get-AIOString 'bootsetup.tip_original')

    $win10Group = New-SetupGroup $pageSetup (Get-AIOString 'bootsetup.grp_win10') 10 150 488 152
    $win10Status = New-SetupLabel $win10Group '' 12 22 464 32
    $win10Status.AutoEllipsis = $true
    $null = New-SetupLabel $win10Group (Get-AIOString 'bootsetup.desc_win10') 12 60 464 36
    $btnWin10 = New-SetupButton $win10Group (Get-AIOString 'bootsetup.btn_win10') 12 106 222 (Get-AIOString 'bootsetup.tip_win10') -Primary
    $btnRestoreWin10 = New-SetupButton $win10Group (Get-AIOString 'bootsetup.btn_restore_win10') 247 106 228 (Get-AIOString 'bootsetup.tip_restore_win10')

    $bypassGroup = New-SetupGroup $pageSetup (Get-AIOString 'bootsetup.grp_bypass') 10 312 488 134
    $bypassStatus = New-SetupLabel $bypassGroup '' 12 22 464 20
    $bypassStatus.AutoEllipsis = $true
    $null = New-SetupLabel $bypassGroup (Get-AIOString 'bootsetup.desc_bypass') 12 47 464 32
    $btnBypass = New-SetupButton $bypassGroup (Get-AIOString 'bootsetup.btn_bypass') 12 89 222 (Get-AIOString 'bootsetup.tip_bypass') -Primary
    $btnRestoreBypass = New-SetupButton $bypassGroup (Get-AIOString 'bootsetup.btn_restore_bypass') 247 89 228 (Get-AIOString 'bootsetup.tip_restore_bypass')

    $backgroundStatus = New-SetupLabel $pageBackground '' 14 18 480 24
    $mediaStatus = New-SetupLabel $pageBackground '' 14 50 480 56
    $mediaStatus.AutoEllipsis = $true
    $null = New-SetupLabel $pageBackground (Get-AIOString 'bootsetup.desc_bg_spec') 14 116 480 38
    $imagePath = New-Object Windows.Forms.TextBox
    $imagePath.Location = New-Object Drawing.Point(14,165)
    $imagePath.Size = New-Object Drawing.Size(480,25)
    $imagePath.ReadOnly = $true
    $imagePath.BackColor = [Drawing.Color]::FromArgb(45,45,48)
    $imagePath.ForeColor = $form.ForeColor
    $pageBackground.Controls.Add($imagePath)
    $tips.SetToolTip($imagePath,(Get-AIOString 'tips.bootsetup.imagePath'))
    $btnBrowse = New-SetupButton $pageBackground (Get-AIOString 'bootsetup.btn_browse_img') 14 204 200 (Get-AIOString 'bootsetup.tip_browse_img')
    $btnBackground = New-SetupButton $pageBackground (Get-AIOString 'bootsetup.btn_prepare_bg') 14 254 230 (Get-AIOString 'bootsetup.tip_prepare_bg') -Primary
    $btnRestoreBackground = New-SetupButton $pageBackground (Get-AIOString 'bootsetup.btn_restore_bg') 258 254 236 (Get-AIOString 'bootsetup.tip_restore_bg')
    $null = New-SetupLabel $pageBackground (Get-AIOString 'bootsetup.desc_bg_fit') 14 308 480 53
    $null = New-SetupLabel $pageBackground (Get-AIOString 'bootsetup.desc_bg_silhouette') 14 383 480 42

    $previewGroup = New-SetupGroup $form (Get-AIOString 'bootsetup.grp_preview') 553 84 509 490
    $previewGroup.Anchor = 'Top,Bottom,Left,Right'
    $preview = New-Object Windows.Forms.PictureBox
    $preview.Location = New-Object Drawing.Point(14,32)
    $preview.Size = New-Object Drawing.Size(480,360)
    $preview.Anchor = 'Top,Bottom,Left,Right'
    $preview.BackColor = [Drawing.Color]::Black
    $preview.BorderStyle = 'FixedSingle'
    $preview.SizeMode = 'Zoom'
    $previewGroup.Controls.Add($preview)
    $tips.SetToolTip($preview,(Get-AIOString 'tips.bootsetup.preview'))
    $chkWizard = New-Object Windows.Forms.CheckBox
    $chkWizard.Text = Get-AIOString 'bootsetup.chk_wizard'
    $chkWizard.Location = New-Object Drawing.Point(14,407)
    $chkWizard.Size = New-Object Drawing.Size(480,25)
    $chkWizard.Anchor = 'Bottom,Left,Right'
    $chkWizard.Checked = $true
    $previewGroup.Controls.Add($chkWizard)
    $tips.SetToolTip($chkWizard,(Get-AIOString 'tips.bootsetup.chkWizard'))
    $previewCaption = New-SetupLabel $previewGroup '' 14 441 480 36
    $previewCaption.Anchor = 'Bottom,Left,Right'
    $previewCaption.ForeColor = [Drawing.Color]::Silver

    $summary = New-Object Windows.Forms.TextBox
    $summary.Location = New-Object Drawing.Point(18,586)
    $summary.Size = New-Object Drawing.Size(1044,82)
    $summary.Anchor = 'Bottom,Left,Right'
    $summary.Multiline = $true; $summary.ReadOnly = $true; $summary.ScrollBars = 'Vertical'
    $summary.BackColor = [Drawing.Color]::FromArgb(40,40,43)
    $summary.ForeColor = [Drawing.Color]::LightBlue
    $form.Controls.Add($summary)
    $tips.SetToolTip($summary,(Get-AIOString 'tips.bootsetup.summary'))
    $saveHint = New-SetupLabel $form (Get-AIOString 'bootsetup.save_hint') 18 685 655 22
    $saveHint.Anchor = 'Bottom,Left,Right'
    $btnRefresh = New-SetupButton $form (Get-AIOString 'bootsetup.btn_refresh') 702 677 158 (Get-AIOString 'bootsetup.tip_refresh')
    $btnRefresh.Anchor = 'Bottom,Right'
    $btnClose = New-SetupButton $form (Get-AIOString 'bootsetup.btn_close_menu') 875 677 187 (Get-AIOString 'bootsetup.tip_close_menu') -Primary
    $btnClose.Anchor = 'Bottom,Right'; $btnClose.DialogResult = 'Cancel'; $form.CancelButton = $btnClose

    function Update-SetupView {
        $state = Get-AIOBootLegacySetupStatus -MountPath $Session.MountPath
        $legacyStatus.Text = $state.Label
        $legacyStatus.ForeColor = if ($state.Color -eq 'Green') { [Drawing.Color]::LightGreen } else { [Drawing.Color]::Silver }
        $btnOriginal.Enabled = Test-Path -LiteralPath (Join-Path $Session.MountPath 'Windows\System32\AdminImagenOffline.SetupLegacy.json')
        $tips.SetToolTip($legacyStatus,(Get-AIOString 'tips.bootsetup.legacyStatus'))
        $internal = Get-AIOBootWin10Status -SourcesPath (Join-Path $Session.MountPath 'sources')
        $external = Get-AIOBootWin10Status -SourcesPath $Session.MediaSources -Media
        $win10Status.Text = Get-AIOString 'bootsetup.win10_status_fmt' $internal $external
        $tips.SetToolTip($win10Status,$win10Status.Text)
        $btnWin10.Enabled = -not [string]::IsNullOrWhiteSpace($Session.MediaSources)
        $hasWin10 = Test-Path -LiteralPath (Join-Path $Session.MountPath 'sources\AdminImagenOffline.SetupWin10.json')
        if ($Session.MediaSources) { $hasWin10 = $hasWin10 -or (Test-Path -LiteralPath (Join-Path $Session.MediaSources 'AdminImagenOffline.SetupWin10.json')) }
        $btnRestoreWin10.Enabled = $hasWin10
        $bypassStatus.Text = Get-AIOBootBypassStatus -MountPath $Session.MountPath
        $tips.SetToolTip($bypassStatus,$bypassStatus.Text)
        $btnRestoreBypass.Enabled = Test-Path -LiteralPath (Join-Path $Session.MountPath 'Windows\System32\AdminImagenOffline.SetupBypass.json')
        $state = Get-AIOBootBackgroundStatus -MountPath $Session.MountPath
        $backgroundStatus.Text = Get-AIOString 'bootsetup.bg_internal_fmt' $state.Label
        $hasBackground = Test-Path -LiteralPath (Join-Path $Session.MountPath 'Windows\System32\AdminImagenOffline.SetupBackground.json')
        if ($Session.MediaSources) {
            $state = Get-AIOBootBackgroundStatus -MountPath $Session.MediaSources -Media
            $mediaStatus.Text = Get-AIOString 'bootsetup.bg_external_fmt' $state.Label $Session.MediaSources
            $hasBackground = $hasBackground -or (Test-Path -LiteralPath (Join-Path $Session.MediaSources 'AdminImagenOffline.SetupMediaBackground.json'))
        } else { $mediaStatus.Text = Get-AIOString 'bootsetup.bg_isolated' }
        $tips.SetToolTip($mediaStatus,$mediaStatus.Text)
        $tips.SetToolTip($backgroundStatus,(Get-AIOString 'tips.bootsetup.backgroundStatus'))
        $btnRestoreBackground.Enabled = $hasBackground
        $btnBackground.Enabled = -not [string]::IsNullOrWhiteSpace($Session.SelectedImagePath)
        $imagePath.Text = $Session.SelectedImagePath
        $summary.Text = Get-AIOBootSetupSessionSummary -Session $Session
        $hasError = $Session.SetupEditFailed -or $Session.BackgroundEditFailed -or $Session.Win10EditFailed -or $Session.BypassEditFailed
        $summary.ForeColor = if ($hasError) { [Drawing.Color]::Salmon } else { [Drawing.Color]::LightBlue }
    }

    function Set-SetupPreview {
        param([string]$Path)
        $source = $null; $bitmap = $null; $graphics = $null
        try {
            $bitmap = [Drawing.Bitmap]::new(1024,768)
            $graphics = [Drawing.Graphics]::FromImage($bitmap)
            $graphics.Clear([Drawing.Color]::FromArgb(32,35,74))
            $caption = Get-AIOString 'bootsetup.preview_default'
            if ($Path) {
                $source = [Drawing.Image]::FromFile($Path)
                $formats = @([Drawing.Imaging.ImageFormat]::Jpeg.Guid,[Drawing.Imaging.ImageFormat]::Png.Guid,[Drawing.Imaging.ImageFormat]::Bmp.Guid)
                if ($source.RawFormat.Guid -notin $formats -or ([long]$source.Width * $source.Height) -gt 64000000) { throw (Get-AIOString 'errors.e577') }
                $graphics.Clear([Drawing.Color]::Black)
                $graphics.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $scale = [Math]::Min(1024.0/$source.Width,768.0/$source.Height)
                $width = [int][Math]::Round($source.Width*$scale); $height = [int][Math]::Round($source.Height*$scale)
                $graphics.DrawImage($source,[Drawing.Rectangle]::new([int]((1024-$width)/2),[int]((768-$height)/2),$width,$height))
                $caption = Get-AIOString 'bootsetup.preview_loaded' $source.Width $source.Height
            }
            $old = $preview.Image; $preview.Image = $bitmap; $bitmap = $null
            if ($null -ne $old) { $old.Dispose() }
            $previewCaption.Text = $caption
            $preview.Invalidate()
        } finally {
            if ($null -ne $graphics) { $graphics.Dispose() }
            if ($null -ne $bitmap) { $bitmap.Dispose() }
            if ($null -ne $source) { $source.Dispose() }
        }
    }

    $preview.Add_Paint({
        param($sender,$eventArgs)
        if (-not $chkWizard.Checked) { return }
        $g = $eventArgs.Graphics; $saved = $g.Save(); $resources = @()
        try {
            $scale = [Math]::Min($sender.ClientSize.Width/1024.0,$sender.ClientSize.Height/768.0)
            if ($scale -le 0) { return }
            $g.TranslateTransform([single](($sender.ClientSize.Width-1024*$scale)/2),[single](($sender.ClientSize.Height-768*$scale)/2))
            $g.ScaleTransform([single]$scale,[single]$scale)
            $body = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(200,245,247,252))
            $header = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(230,37,53,89))
            $ink = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(28,38,58))
            $white = [Drawing.SolidBrush]::new([Drawing.Color]::White)
            $blue = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(0,120,215))
            $border = [Drawing.Pen]::new([Drawing.Color]::FromArgb(220,230,238,250),2)
            $font = [Drawing.Font]::new('Segoe UI',22,[Drawing.FontStyle]::Regular,[Drawing.GraphicsUnit]::Pixel)
            $large = [Drawing.Font]::new('Segoe UI',36,[Drawing.FontStyle]::Regular,[Drawing.GraphicsUnit]::Pixel)
            $resources = @($body,$header,$ink,$white,$blue,$border,$font,$large)
            $g.FillRectangle($body,154,115,716,522)
            $g.FillRectangle($header,154,115,716,48)
            $g.DrawRectangle($border,154,115,716,522)
            $g.DrawString((Get-AIOString 'bootsetup.preview_win_title'),$font,$white,174,124)
            $g.DrawString('x',$font,$white,835,124)
            foreach ($point in @(@(354,225),@(395,225),@(354,266),@(395,266))) { $g.FillRectangle($blue,[int]$point[0],[int]$point[1],35,35) }
            $g.DrawString('Windows',$large,$ink,446,241)
            $g.FillRectangle($blue,365,380,294,64)
            $g.DrawString((Get-AIOString 'bootsetup.preview_install_now'),$font,$white,432,397)
            $g.DrawString((Get-AIOString 'bootsetup.preview_repair_pc'),$font,$ink,187,578)
            $g.DrawString((Get-AIOString 'bootsetup.preview_silhouette_hint'),$font,$ink,637,578)
        } finally {
            foreach ($resource in $resources) { $resource.Dispose() }
            $g.Restore($saved)
        }
    })
    $chkWizard.Add_CheckedChanged({ $preview.Invalidate() })

    function Invoke-SetupUIAction {
        param([scriptblock]$Action,[string]$Description)
        if ($view.Busy) { return }
        $view.Busy = $true; $form.UseWaitCursor = $true
        foreach ($control in @($tabs,$btnRefresh,$btnClose)) { $control.Enabled = $false }
        $summary.Text = "$Description..."; $form.Refresh()
        try { $ErrorActionPreference = 'Stop'; & $Action }
        catch {
            Write-Log -LogLevel ERROR -Message "BootSetupGUI: ${Description}: $($_.Exception.Message)"
            [void][Windows.Forms.MessageBox]::Show($form,($_.Exception.Message + (Get-AIOString 'bootsetup.err_footer')),(Get-AIOString 'bootsetup.err_title'),'OK','Error')
        } finally {
            try { Update-SetupView }
            finally {
                $view.Busy = $false; $form.UseWaitCursor = $false
                foreach ($control in @($tabs,$btnRefresh,$btnClose)) { $control.Enabled = $true }
            }
        }
    }
    $btnLegacy.Add_Click({ Invoke-SetupUIAction -Description (Get-AIOString 'bootsetup.act_legacy') -Action { Set-AIOBootSetupSessionMode -Session $Session -Mode Legacy } })
    $btnOriginal.Add_Click({ Invoke-SetupUIAction -Description (Get-AIOString 'bootsetup.act_restore_start') -Action { Set-AIOBootSetupSessionMode -Session $Session -Mode Original } })
    $btnWin10.Add_Click({ Invoke-SetupUIAction -Description (Get-AIOString 'bootsetup.act_win10') -Action { Set-AIOBootSetupSessionWin10 -Session $Session -Mode Classic } })
    $btnRestoreWin10.Add_Click({ Invoke-SetupUIAction -Description (Get-AIOString 'bootsetup.act_restore_setupprep') -Action { Set-AIOBootSetupSessionWin10 -Session $Session -Mode Original } })
    $btnBypass.Add_Click({ Invoke-SetupUIAction -Description (Get-AIOString 'bootsetup.act_bypass') -Action { Set-AIOBootSetupSessionBypass -Session $Session -Mode Enabled } })
    $btnRestoreBypass.Add_Click({ Invoke-SetupUIAction -Description (Get-AIOString 'bootsetup.act_restore_bypass') -Action { Set-AIOBootSetupSessionBypass -Session $Session -Mode Original } })
    $btnBackground.Add_Click({ Invoke-SetupUIAction -Description (Get-AIOString 'bootsetup.act_prepare_bg') -Action { Set-AIOBootSetupSessionBackground -Session $Session -Mode Custom -ImagePath $Session.SelectedImagePath } })
    $btnRestoreBackground.Add_Click({ Invoke-SetupUIAction -Description (Get-AIOString 'bootsetup.act_restore_bg') -Action { Set-AIOBootSetupSessionBackground -Session $Session -Mode Original; Set-SetupPreview '' } })
    $btnBrowse.Add_Click({
        try {
            $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'OpenFile' -Title (Get-AIOString 'bootsetup.dialog_bg_title') -Filter (Get-AIOString 'bootsetup.filter_images') -CheckFileExists $true -RestoreDirectory $true -Owner $form
            if ($dlgRes.Accepted -and $dlgRes.Path) {
                Set-SetupPreview -Path $dlgRes.Path
                $Session.SelectedImagePath = $dlgRes.Path
                $imagePath.Text = $dlgRes.Path
                $btnBackground.Enabled = $true
            }
        } catch { [void][Windows.Forms.MessageBox]::Show($form,$_.Exception.Message,(Get-AIOString 'bootsetup.err_open_img_title'),'OK','Error') }
    })
    $btnRefresh.Add_Click({ Invoke-SetupUIAction -Description (Get-AIOString 'bootsetup.act_refresh') -Action { } })
    $btnClose.Add_Click({ if (-not $view.Busy) { $form.Close() } })
    $form.Add_FormClosing({ param($sender,$eventArgs); if ($view.Busy) { $eventArgs.Cancel = $true } })
    try {
        Update-SetupView
        try { Set-SetupPreview -Path $Session.SelectedImagePath }
        catch { Set-SetupPreview ''; $previewCaption.Text = Get-AIOString 'bootsetup.prev_img_unavailable' }
        if (Get-Command -Name 'Initialize-AIOFormToolTips' -ErrorAction SilentlyContinue) { Initialize-AIOFormToolTips -Form $form -ToolTip $tips }
        [void]$form.ShowDialog()
    } finally {
        if ($null -ne $preview.Image) { $preview.Image.Dispose(); $preview.Image = $null }
        $tips.Dispose(); $form.Dispose(); $titleFont.Dispose(); $uiFont.Dispose()
    }
}
