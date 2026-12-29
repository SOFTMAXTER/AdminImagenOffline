# =================================================================
#  Modulo-Addons
#
#  CONTENIDO   : Expand-AddonArchive, Install-OfflineAddon, Show-Addons-GUI
#  DEPENDENCIAS DEL NUCLEO (heredadas via dot-source):
#    - Write-Log              : registro de eventos
#    - $Script:IMAGE_MOUNTED  : estado de montaje (0 = sin imagen, 1 = WIM, 2 = VHD)
#    - $Script:MOUNT_DIR      : ruta al punto de montaje activo
#    - $Script:Scratch_DIR    : ruta al directorio temporal
#    - Mount-Hives            : montar colmenas offline del registro
#    - Unmount-Hives          : desmontar colmenas offline del registro
#    - Enable-Privileges      : habilitar privilegios de token
#    - Import-OfflineReg      : inyeccion de payloads de registro
#    - Restore-AllOfflineSDDL : restaurar SDDL diferido de archivos/claves
#  CARGA       : . "$PSScriptRoot\Modulo-Addons.ps1"
#
#  NO modificar las firmas de funcion; el nucleo las invoca por nombre.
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
#  MODULO DE INYECCION DE ADDONS (.TPK, .BPK, .REG,)
# =================================================================
# --- HELPER: Extractor Inteligente por Analisis de Cabecera ---
function Expand-AddonArchive {
    param([string]$FilePath, [string]$DestPath, [int]$WimIndex = 1)
    
    # 1. Validar Firma Binaria
    $stream = $null
    $buffer = New-Object byte[] 4
    try {
        $stream = New-Object System.IO.FileStream($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        $stream.Read($buffer, 0, 4) | Out-Null
    } finally {
        if ($null -ne $stream) { $stream.Dispose() }
    }
    $hexSignature = [BitConverter]::ToString($buffer) -replace '-'

    if (-not (Test-Path -LiteralPath $DestPath)) { [void][System.IO.Directory]::CreateDirectory($DestPath) }

    if ($hexSignature -match "^4D535749") { 
        $actualIndexToExtract = $WimIndex

        # 2. Contar índices usando DISM nativo (Ignora la extensión del archivo)
        $dismExe = if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
            Join-Path $env:SystemRoot 'Sysnative\dism.exe'
        } else {
            Join-Path $env:SystemRoot 'System32\dism.exe'
        }
        if ([string]::IsNullOrWhiteSpace($env:SystemRoot) -or -not (Test-Path -LiteralPath $dismExe -PathType Leaf)) {
            $dismExe = 'dism.exe'
        }
        $dismInfo = & $dismExe /Get-WimInfo "/WimFile:$FilePath" /English | Select-String "Index :"
        $indexCount = @($dismInfo).Count

        # 3. Lógica de Fallback Estricta
        if ($indexCount -eq 1) {
            $actualIndexToExtract = 1
            Write-Log -LogLevel INFO -Message "Paquete de indice unico detectado ($indexCount). Forzando extraccion del Indice 1."
        } elseif ($indexCount -eq 0) {
            # Fallback por si la consola falla al leer
            $actualIndexToExtract = 1
            Write-Log -LogLevel WARN -Message "No se pudieron contar los indices. Forzando Indice 1 por seguridad."
        }

        Write-Log -LogLevel INFO -Message "Firma detectada: WIM (MSWI). Extrayendo payload (Indice $actualIndexToExtract)..."

        # 4. Extraer usando DISM nativo
        $safeDestPath = if ($DestPath -match '^[A-Za-z]:[\\/]*$') { $DestPath.Substring(0, 2) + '\' } else { $DestPath.TrimEnd('\', '/') }
        $addonScratch = $null
        try {
            $addonScratch = New-AIODismScratchDir -Prefix 'addon'
            $proc = Invoke-AIOConsoleSystemTool -Tool dism.exe -Arguments @('/Apply-Image', "/ImageFile:$FilePath", "/Index:$actualIndexToExtract", "/ApplyDir:$safeDestPath", "/ScratchDir:$addonScratch")
            
            if ($proc.ExitCode -ne 0) {
                throw (Get-AIOString 'errors.e030' -FormatArgs @(($proc.ExitCode)))
            }
        } finally {
            Remove-AIODismScratchDir -Path $addonScratch
        }
    }
    else {
        throw (Get-AIOString 'errors.e271' -FormatArgs @($hexSignature))
    }
}

# Resultado estructurado opcional; sin -PassThru se conserva la salida de texto.
function New-AIOAddonResult {
    param([string]$Message, [int]$BlockedSections = 0, [switch]$PassThru)
    $status = if ($BlockedSections -gt 0) { 'CompletedWithOmissions' } else { 'Completed' }
    if ($BlockedSections -gt 0) { $Message += (Get-AIOString 'addons.skipped_sections_suffix' $BlockedSections) }
    if ($PassThru) {
        [pscustomobject]@{ Status=$status; Message=$Message; BlockedSections=$BlockedSections }
    } else { $Message }
}

# --- MOTOR PRINCIPAL: Inyector de Addons ---
function Install-OfflineAddon {
    param([string]$FilePath, [int]$WimIndex = 1, [switch]$PassThru)
    
    $ext = [System.IO.Path]::GetExtension($FilePath).ToLower()
    $baseName = [System.IO.Path]::GetFileNameWithoutExtension($FilePath)
    
    if ($ext -eq '.reg') {
        $regResult = Import-OfflineReg -FilePath $FilePath -PassThru
        $message = Get-AIOString 'addons.reg_processed_fmt' $regResult.KeysWritten $regResult.ValuesWritten
        return (New-AIOAddonResult -Message $message -BlockedSections $regResult.BlockedSections -PassThru:$PassThru)
    }

    if ($ext -match '\.(wim|tpk|bpk)$') {
        $tempExtract = Join-Path $Script:Scratch_DIR "Addon_${baseName}_$([Guid]::NewGuid().ToString('N').Substring(0,8))"

        try {
            # Extraemos el payload usando nuestro extractor blindado
            Expand-AddonArchive -FilePath $FilePath -DestPath $tempExtract -WimIndex $WimIndex

            # --- FASE A: Inyeccion de Archivos (Mapeo de Estructura Blindado) ---
            $hasFiles = $false
            
            # Verificamos si hay ALGO en la raiz extraida (Excluyendo los .reg)
            $payloadFiles = Get-ChildItem -LiteralPath $tempExtract -Force | Where-Object { $_.Extension -ne '.reg' }
            
            if ($payloadFiles) {
                Write-Log -LogLevel ACTION -Message "Inyectando estructura de archivos completa hacia $Script:MOUNT_DIR"
                
                # Activamos privilegios (SeBackup / SeRestore)
                Enable-Privileges

                $safeMountDir = if ($Script:MOUNT_DIR -match '^[A-Za-z]:[\\/]*$') { $Script:MOUNT_DIR.Substring(0, 2) + '\' } else { $Script:MOUNT_DIR.TrimEnd('\', '/') }
                $roboSrc      = if ($tempExtract -match '^[A-Za-z]:[\\/]*$') { $tempExtract.Substring(0, 2) + '\' } else { "`"$($tempExtract.TrimEnd('\', '/'))`"" }
                $roboDest     = if ($safeMountDir -match '^[A-Za-z]:\\$') { $safeMountDir } else { "`"$safeMountDir`"" }

				# Usamos Robocopy en Modo Backup (/B) para ignorar permisos de TrustedInstaller
                # /E = Recursivo | /B = Backup Mode | /IS = Sobrescribir iguales | /IT = Sobrescribir modificados
                # /XJ = No seguir junctions | /XF *.reg = No copiar .reg al sistema | /R:0 /W:0 = Sin reintentos
                $roboArgs = "$roboSrc $roboDest /E /B /IS /IT /XJ /XF *.reg /R:0 /W:0 /NJH /NJS /NDL /NC /NS /NP"
                
                $proc = $null
                $roboExit = -1
                try {
                    $proc = Start-Process robocopy.exe -ArgumentList $roboArgs -Wait -PassThru -WindowStyle Hidden
                    if ($null -ne $proc) { $roboExit = $proc.ExitCode }
                } finally {
                    if ($null -ne $proc) { $proc.Dispose() }
                }
                
                # Evaluamos el bitmask de Robocopy (8 o superior es fallo critico)
                if ($roboExit -ge 8 -or $roboExit -lt 0) {
                    Write-Log -LogLevel ERROR -Message "Robocopy fallo al inyectar la carga util (Codigo: $roboExit)"
                    throw (Get-AIOString 'errors.e561' -FormatArgs @($safeMountDir, $roboExit))
                }
                
                $hasFiles = $true
            }

            # --- FASE B: Inyección de Registro ---
            $blockedSections = 0
            $regFiles = Get-ChildItem -LiteralPath $tempExtract -Filter "*.reg" -Recurse
            foreach ($reg in $regFiles) {
                Write-Log -LogLevel ACTION -Message "Inyectando registro adjunto: $($reg.Name)"
                $regResult = Import-OfflineReg -FilePath $reg.FullName -PassThru
                $blockedSections += $regResult.BlockedSections
            }

            $msg = Get-AIOString 'addons.injected_prefix'
            if ($hasFiles) { $msg += Get-AIOString 'addons.tag_files' }
            if ($regFiles) { $msg += Get-AIOString 'addons.tag_registry' }
            return (New-AIOAddonResult -Message $msg.Trim() -BlockedSections $blockedSections -PassThru:$PassThru)

        } finally {
            # Limpieza absoluta garantizada (sin seguir puntos de reanalisis)
            try {
                if (Test-Path -LiteralPath $tempExtract) { Remove-AIODeltaScratch ([System.IO.DirectoryInfo]::new($tempExtract)) }
            } catch {
                Write-Log -LogLevel WARN -Message "Addons: No se pudo limpiar temporal '$tempExtract': $($_.Exception.Message)"
            }
        }
    }
    throw (Get-AIOString 'errors.e272')
}

# ============================================================================
# --- COMPATIBILIDAD: Paquetes DeltaPack Dual-Engine (manifest_*.json) ------
# ============================================================================

function Get-DeltaPackManifest {
    param([Parameter(Mandatory=$true)][string]$PackagePath)

    $files = @(Get-ChildItem -LiteralPath $PackagePath -Filter 'manifest_*.json' -File -ErrorAction Stop)
    if ($files.Count -gt 1) { throw (Get-AIOString 'errors.e180') }
    $manifestFile = $files | Select-Object -First 1
    if (-not $manifestFile) {
        throw (Get-AIOString 'errors.e432' -FormatArgs @($PackagePath))
    }

    $manifestPath = Resolve-AIODeltaChild $PackagePath $manifestFile.Name
    try {
        $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        throw (Get-AIOString 'errors.e140' -FormatArgs @(($manifestFile.Name), ($_.Exception.Message)))
    }

    if (-not $manifest.generatedBy -or $manifest.generatedBy -notmatch 'DeltaPack') {
        throw (Get-AIOString 'errors.e141' -FormatArgs @(($manifestFile.Name)))
    }
    if (-not $manifest.outputs) {
        throw (Get-AIOString 'errors.e139' -FormatArgs @(($manifestFile.Name)))
    }

    Add-Member -InputObject $manifest -NotePropertyName '_ManifestPath' -NotePropertyValue $manifestFile.FullName -Force
    Add-Member -InputObject $manifest -NotePropertyName '_PackagePath'  -NotePropertyValue (Resolve-Path -LiteralPath $PackagePath).Path -Force
    return $manifest
}

function Initialize-AIOReparseTagNative {
    if ('AIOReparseTagNative' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class AIOReparseTagNative {
    public const uint IO_REPARSE_TAG_WOF = 0x80000017u;
    public const uint IO_REPARSE_TAG_WIM = 0x80000008u;
    private const uint FILE_ATTRIBUTE_DIRECTORY = 0x00000010u;
    private const uint FILE_ATTRIBUTE_REPARSE_POINT = 0x00000400u;
    private static readonly IntPtr INVALID_HANDLE_VALUE = new IntPtr(-1);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct FILETIME {
        public uint dwLowDateTime;
        public uint dwHighDateTime;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WIN32_FIND_DATAW {
        public uint dwFileAttributes;
        public FILETIME ftCreationTime;
        public FILETIME ftLastAccessTime;
        public FILETIME ftLastWriteTime;
        public uint nFileSizeHigh;
        public uint nFileSizeLow;
        public uint dwReserved0;
        public uint dwReserved1;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
        public string cFileName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 14)]
        public string cAlternateFileName;
    }

    [DllImport("kernel32.dll", EntryPoint = "FindFirstFileW", CharSet = CharSet.Unicode, SetLastError = true, ExactSpelling = true)]
    private static extern IntPtr FindFirstFileW(string lpFileName, out WIN32_FIND_DATAW lpFindFileData);

    [DllImport("kernel32.dll", SetLastError = true, ExactSpelling = true)]
    private static extern bool FindClose(IntPtr hFindFile);

    public static bool TryGetFileReparseInfo(string path, out bool isDirectory, out bool isReparsePoint, out uint reparseTag) {
        isDirectory = false;
        isReparsePoint = false;
        reparseTag = 0u;
        if (string.IsNullOrWhiteSpace(path)) return false;

        string queryPath = path.TrimEnd('\\', '/');
        if (string.IsNullOrEmpty(queryPath)) return false;

        if (queryPath.StartsWith(@"\\?\", StringComparison.Ordinal)) {
            if (queryPath.IndexOf('*', 4) >= 0 || queryPath.IndexOf('?', 4) >= 0) return false;
        } else {
            if (queryPath.IndexOf('*') >= 0 || queryPath.IndexOf('?') >= 0) return false;
            if (queryPath.Length >= 240) {
                string normalized = queryPath.Replace('/', '\\');
                if (normalized.Length >= 3 && normalized[1] == ':' && normalized[2] == '\\') {
                    queryPath = @"\\?\" + normalized;
                } else if (normalized.StartsWith(@"\\", StringComparison.Ordinal)) {
                    queryPath = @"\\?\UNC\" + normalized.Substring(2);
                }
            }
        }

        WIN32_FIND_DATAW data;
        IntPtr handle = FindFirstFileW(queryPath, out data);
        if (handle == INVALID_HANDLE_VALUE) return false;
        try {
            isDirectory = (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0u;
            isReparsePoint = (data.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0u;
            reparseTag = isReparsePoint ? data.dwReserved0 : 0u;
            return true;
        } finally {
            FindClose(handle);
        }
    }

    public static bool IsNonWofReparseTag(bool isDirectory, bool isReparsePoint, uint reparseTag) {
        if (!isReparsePoint) return false;
        if (isDirectory) return true;
        return reparseTag != IO_REPARSE_TAG_WOF && reparseTag != IO_REPARSE_TAG_WIM;
    }
}
'@ -ErrorAction Stop
}

function Test-AIOIsNonWofReparsePoint {
    param(
        [Parameter(Mandatory=$true)][string]$Path,
        [System.Nullable[System.IO.FileAttributes]]$Attributes = $null
    )

    $attrIsDir = $false
    if ($null -ne $Attributes) {
        if (-not ($Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { return $false }
        $attrIsDir = [bool]($Attributes -band [System.IO.FileAttributes]::Directory)
    }

    $hasLog = [bool](Get-Command -Name 'Write-Log' -ErrorAction SilentlyContinue)
    try {
        Initialize-AIOReparseTagNative
        [bool]$isDir = $false
        [bool]$isReparse = $false
        [uint32]$reparseTag = 0
        if ([AIOReparseTagNative]::TryGetFileReparseInfo($Path, [ref]$isDir, [ref]$isReparse, [ref]$reparseTag)) {
            $effectiveIsDir = $isDir -or $attrIsDir
            if (-not $isReparse) {
                # Si el llamador ya observo ReparsePoint, fallar cerrado ante desajuste TOCTOU.
                if ($null -ne $Attributes) {
                    if ($hasLog) {
                        Write-Log -LogLevel WARN -Message ("DeltaPack: Ruta bloqueada por desajuste de punto de reanalisis (TOCTOU): '{0}' (Directory={1})." -f $Path, $attrIsDir)
                    }
                    return $true
                }
                return $false
            }
            $blocked = [AIOReparseTagNative]::IsNonWofReparseTag($effectiveIsDir, $isReparse, $reparseTag)
            if ($blocked -and $hasLog) {
                Write-Log -LogLevel WARN -Message ("DeltaPack: Punto de reanalisis bloqueado -> '{0}' (Tag=0x{1:X8} | Directory={2})." -f $Path, $reparseTag, $effectiveIsDir)
            }
            return $blocked
        }
        if ($null -eq $Attributes) {
            # Fallback para raices de unidad (ej. 'C:\') donde FindFirstFileW no consulta la raiz.
            $fallbackAttrs = [System.IO.File]::GetAttributes($Path)
            if (-not ($fallbackAttrs -band [System.IO.FileAttributes]::ReparsePoint)) { return $false }
            $attrIsDir = [bool]($fallbackAttrs -band [System.IO.FileAttributes]::Directory)
        }
    } catch {
        # Fail-closed: si no se puede leer el tag de reanalisis, bloquear por seguridad.
    }
    if ($hasLog) {
        Write-Log -LogLevel WARN -Message ("DeltaPack: Punto de reanalisis bloqueado (fail-closed, tag no legible) -> '{0}' (Directory={1})." -f $Path, $attrIsDir)
    }
    return $true
}

function Resolve-AIODeltaChild {
    param([string]$Root,[string]$Relative)
    if ([string]::IsNullOrWhiteSpace($Relative) -or $Relative -match '^[\\/]|[:*?"<>|\x00-\x1f]') {
        throw (Get-AIOString 'errors.e533' -FormatArgs @($Relative))
    }
    $current = [IO.Path]::GetFullPath($Root)
    $rootAttributes = [IO.File]::GetAttributes($current)
    if (($rootAttributes -band [IO.FileAttributes]::ReparsePoint) -or -not ($rootAttributes -band [IO.FileAttributes]::Directory)) {
        throw (Get-AIOString 'errors.e545' -FormatArgs @($Root))
    }
    $parts = @($Relative.TrimEnd('\','/') -split '[\\/]')
    if ($parts.Count -gt 1 -and $parts[0] -eq '.') { $parts = @($parts | Select-Object -Skip 1) }
    foreach ($name in $parts) {
        if (-not $name -or $name -match '[ .]$|^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³]|CONIN\$|CONOUT\$)(?:\.|$)') {
            throw (Get-AIOString 'errors.e023' -FormatArgs @($Relative))
        }
        $current = [IO.Path]::Combine($current,$name)
        try { $attributes = [IO.File]::GetAttributes($current) }
        catch [System.IO.FileNotFoundException] { continue }
        catch [System.IO.DirectoryNotFoundException] { continue }
        if (($attributes -band [IO.FileAttributes]::ReparsePoint) -and (Test-AIOIsNonWofReparsePoint -Path $current -Attributes $attributes)) {
            throw (Get-AIOString 'errors.e563' -FormatArgs @($current))
        }
    }
    return $current
}

function Get-AIODeltaTree {
    param([string]$Root)
    $stack = New-Object 'System.Collections.Generic.Stack[IO.DirectoryInfo]'
    $stack.Push([IO.DirectoryInfo]::new($Root))
    while ($stack.Count) {
        foreach ($entry in $stack.Pop().GetFileSystemInfos()) {
            if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -and (Test-AIOIsNonWofReparsePoint -Path $entry.FullName -Attributes $entry.Attributes)) {
                throw (Get-AIOString 'errors.e542' -FormatArgs @(($entry.FullName)))
            }
            $entry
            if ($entry -is [IO.DirectoryInfo]) { $stack.Push($entry) }
        }
    }
}

function Grant-AIODeltaScratchAccess {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [System.IO.FileSystemInfo]$Item
    )

    if (-not $Item.Exists) { return }
    if ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return }

    if (Get-Command -Name 'Enable-Privileges' -ErrorAction SilentlyContinue) {
        try { Enable-Privileges } catch {}
    }

    $isDir = ($Item -is [System.IO.DirectoryInfo])
    $useAclExtensions = [bool]('System.IO.FileSystemAclExtensions' -as [type])
    $adminSid = New-Object System.Security.Principal.SecurityIdentifier([System.Security.Principal.WellKnownSidType]::BuiltinAdministratorsSid, $null)
    $currentSid = ([System.Security.Principal.WindowsIdentity]::GetCurrent()).User

    foreach ($ownerSid in @($adminSid, $currentSid)) {
        if ($null -eq $ownerSid) { continue }
        try {
            $ownerSec = if ($isDir) { New-Object System.Security.AccessControl.DirectorySecurity } else { New-Object System.Security.AccessControl.FileSecurity }
            $ownerSec.SetOwner($ownerSid)
            if ($useAclExtensions) {
                if ($isDir) { [System.IO.FileSystemAclExtensions]::SetAccessControl([System.IO.DirectoryInfo]$Item, $ownerSec) }
                else        { [System.IO.FileSystemAclExtensions]::SetAccessControl([System.IO.FileInfo]$Item, $ownerSec) }
            } else {
                $Item.SetAccessControl($ownerSec)
            }
            break
        } catch {}
    }

    try {
        $acl = if ($useAclExtensions) {
            if ($isDir) { [System.IO.FileSystemAclExtensions]::GetAccessControl([System.IO.DirectoryInfo]$Item, [System.Security.AccessControl.AccessControlSections]::Access) }
            else        { [System.IO.FileSystemAclExtensions]::GetAccessControl([System.IO.FileInfo]$Item, [System.Security.AccessControl.AccessControlSections]::Access) }
        } else {
            $Item.GetAccessControl([System.Security.AccessControl.AccessControlSections]::Access)
        }
        foreach ($rule in @($acl.GetAccessRules($true, $false, [System.Security.Principal.SecurityIdentifier]))) {
            if ($rule.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Deny) {
                [void]$acl.RemoveAccessRuleSpecific($rule)
            }
        }
        $targetSids = if ($null -ne $currentSid -and $currentSid -ne $adminSid) { @($adminSid, $currentSid) } else { @($adminSid) }
        foreach ($allowSid in $targetSids) {
            $allowRule = if ($isDir) {
                New-Object System.Security.AccessControl.FileSystemAccessRule(
                    $allowSid,
                    [System.Security.AccessControl.FileSystemRights]::FullControl,
                    [System.Security.AccessControl.InheritanceFlags]::None,
                    [System.Security.AccessControl.PropagationFlags]::None,
                    [System.Security.AccessControl.AccessControlType]::Allow
                )
            } else {
                New-Object System.Security.AccessControl.FileSystemAccessRule(
                    $allowSid,
                    [System.Security.AccessControl.FileSystemRights]::FullControl,
                    [System.Security.AccessControl.AccessControlType]::Allow
                )
            }
            $acl.AddAccessRule($allowRule)
        }
        if ($useAclExtensions) {
            if ($isDir) { [System.IO.FileSystemAclExtensions]::SetAccessControl([System.IO.DirectoryInfo]$Item, $acl) }
            else        { [System.IO.FileSystemAclExtensions]::SetAccessControl([System.IO.FileInfo]$Item, $acl) }
        } else {
            $Item.SetAccessControl($acl)
        }
    } catch {
        # Best-effort: el llamador intentara la eliminacion y reportara si persiste el bloqueo.
    }
}

function Remove-AIODeltaScratch {
    param([IO.DirectoryInfo]$Directory)
    # No seguir enlaces, incluso al retirar una extraccion fallida bajo Windows PowerShell 5.1.
    if ($null -eq $Directory -or -not $Directory.Exists) { return }
    if ($Directory.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        try {
            $Directory.Delete()
        } catch {
            $cleanLinkAttrs = $Directory.Attributes -band (-bnot [IO.FileAttributes]::ReadOnly)
            if ($cleanLinkAttrs -ne $Directory.Attributes) { $Directory.Attributes = $cleanLinkAttrs }
            $Directory.Delete()
        }
        return
    }

    $isRetryableEx = {
        param($ExceptionObject)
        $ex = $ExceptionObject
        while ($null -ne $ex) {
            if ($ex -is [System.UnauthorizedAccessException] -or $ex -is [System.IO.IOException]) { return $true }
            $ex = $ex.InnerException
        }
        return $false
    }

    try {
        $children = @($Directory.GetFileSystemInfos())
    } catch {
        if (& $isRetryableEx $_.Exception) {
            Grant-AIODeltaScratchAccess -Item $Directory
            $children = @($Directory.GetFileSystemInfos())
        } else {
            throw
        }
    }

    foreach ($item in $children) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            try {
                $item.Delete()
            } catch {
                try {
                    $cleanAttrs = $item.Attributes -band (-bnot [IO.FileAttributes]::ReadOnly)
                    if ($cleanAttrs -ne $item.Attributes) { $item.Attributes = $cleanAttrs }
                } catch {}
                $item.Delete()
            }
            continue
        }
        if ($item -is [IO.DirectoryInfo]) {
            Remove-AIODeltaScratch $item
        } else {
            try {
                [IO.File]::SetAttributes($item.FullName, [IO.FileAttributes]::Normal)
                $item.Delete()
            } catch {
                if (& $isRetryableEx $_.Exception) {
                    Grant-AIODeltaScratchAccess -Item $item
                    try { [IO.File]::SetAttributes($item.FullName, [IO.FileAttributes]::Normal) } catch {}
                    Start-Sleep -Milliseconds 200
                    $item.Delete()
                } else {
                    throw
                }
            }
        }
    }

    $dirClearMask = -bnot ([IO.FileAttributes]::ReadOnly -bor [IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::System)
    try {
        $cleanDirAttrs = $Directory.Attributes -band $dirClearMask
        if ($cleanDirAttrs -ne $Directory.Attributes) { $Directory.Attributes = $cleanDirAttrs }
        $Directory.Delete()
    } catch {
        if (& $isRetryableEx $_.Exception) {
            Grant-AIODeltaScratchAccess -Item $Directory
            try {
                $Directory.Refresh()
                $cleanDirAttrs = $Directory.Attributes -band $dirClearMask
                if ($cleanDirAttrs -ne $Directory.Attributes) { $Directory.Attributes = $cleanDirAttrs }
            } catch {}
            Start-Sleep -Milliseconds 200
            $Directory.Delete()
        } else {
            throw
        }
    }
}

function Assert-AIODeltaChecksums {
    param([string]$List,[string]$Root,[string]$RequiredFile)
    $seen = @{}
    foreach ($line in (Get-Content -LiteralPath $List -Encoding UTF8 -ErrorAction Stop)) {
        if ([string]::IsNullOrWhiteSpace($line) -or $line.TrimStart().StartsWith('#')) { continue }
        if ($line -notmatch '^([0-9a-f]{64})[ \t]+[*]?(.+)$') { throw (Get-AIOString 'errors.e217' -FormatArgs @($List)) }
        $expected = $Matches[1]
        $file = Resolve-AIODeltaChild $Root $Matches[2]
        if ($seen.ContainsKey($file)) { throw (Get-AIOString 'errors.e216' -FormatArgs @($file)) }
        $seen[$file] = $true
        if (-not [IO.File]::Exists($file) -or (Get-FileHash -LiteralPath $file -Algorithm SHA256 -ErrorAction Stop).Hash -ne $expected) {
            throw (Get-AIOString 'errors.e511' -FormatArgs @($file))
        }
    }
    if (-not $seen.Count -or ($RequiredFile -and -not $seen.ContainsKey($RequiredFile))) { throw (Get-AIOString 'errors.e373' -FormatArgs @($List)) }
}

function Get-AIODeltaDeletionTarget {
    param($Entry)
    $target = Resolve-AIODeltaChild $Script:MOUNT_DIR $Entry.path
    if ($Entry.kind -notin @('file','directory')) { throw (Get-AIOString 'errors.e599' -FormatArgs @(($Entry.kind))) }
    if (Test-Path -LiteralPath $target -ErrorAction Stop) {
        $item = Get-Item -LiteralPath $target -Force -ErrorAction Stop
        if ($item.PSIsContainer -ne ($Entry.kind -eq 'directory')) { throw (Get-AIOString 'errors.e212' -FormatArgs @($target)) }
        if ($item.PSIsContainer) { Get-AIODeltaTree $target | Out-Null }
    }
    return $target
}

function Invoke-DeltaPackDeletions {
    param([object[]]$Entries)
    foreach ($entry in $Entries) {
        $target = Get-AIODeltaDeletionTarget $entry
        if (Test-Path -LiteralPath $target -ErrorAction Stop) {
            if ($entry.kind -eq 'directory') {
                # Retirar de las hojas hacia la raiz. Una entrada nueva hace fallar el borrado
                # de la carpeta en vez de iniciar un recorrido recursivo no validado.
                $children = @(Get-AIODeltaTree $target)
                for ($i = $children.Count - 1; $i -ge 0; $i--) {
                    $child = $children[$i]
                    $relative = $child.FullName.Substring($Script:MOUNT_DIR.TrimEnd('\','/').Length + 1)
                    $verified = Resolve-AIODeltaChild $Script:MOUNT_DIR $relative
                    if ($child -is [IO.DirectoryInfo]) { [IO.Directory]::Delete($verified, $false) }
                    else { Remove-Item -LiteralPath $verified -Force -ErrorAction Stop }
                }
                $target = Resolve-AIODeltaChild $Script:MOUNT_DIR $entry.path
                [IO.Directory]::Delete($target, $false)
            } else { Remove-Item -LiteralPath $target -Force -ErrorAction Stop }
            Write-Log -LogLevel ACTION -Message "DeltaPack: eliminado $target"
        }
    }
}

function Get-AIOValidatedEnvironmentPathAppend {
    param(
        [Parameter(Mandatory=$false)]$PhaseAfterRegistry
    )

    if ($null -eq $PhaseAfterRegistry) { return }

    $hasProp = $false
    $rawValue = $null
    if ($PhaseAfterRegistry -is [System.Collections.IDictionary]) {
        if ($PhaseAfterRegistry.Contains('environmentPathAppend')) {
            $hasProp = $true
            $rawValue = $PhaseAfterRegistry['environmentPathAppend']
        }
    } else {
        $prop = $PhaseAfterRegistry.PSObject.Properties['environmentPathAppend']
        if ($null -ne $prop) {
            $hasProp = $true
            $rawValue = $prop.Value
        }
    }
    if (-not $hasProp) { return }

    if ($null -eq $rawValue -or ($rawValue -is [string]) -or -not ($rawValue -is [System.Array] -or $rawValue -is [System.Collections.IList])) {
        $typeName = if ($null -eq $rawValue) { 'null' } else { $rawValue.GetType().Name }
        throw (Get-AIOString 'addons.dp_path_append_invalid' "array expected, got $typeName")
    }

    $validated = New-Object 'System.Collections.Generic.List[string]'
    $idx = 0
    foreach ($item in $rawValue) {
        if ($null -eq $item -or -not ($item -is [string])) {
            $itemType = if ($null -eq $item) { 'null' } else { $item.GetType().Name }
            throw (Get-AIOString 'addons.dp_path_append_invalid' "index[$idx] (string expected, got $itemType)")
        }
        if ([string]::IsNullOrWhiteSpace($item)) {
            throw (Get-AIOString 'addons.dp_path_append_invalid' "index[$idx] (empty)")
        }
        if ($item.IndexOf(';') -ge 0) {
            throw (Get-AIOString 'addons.dp_path_append_invalid' "index[$idx] (contains ';')")
        }
        if ($item -match '[\x00-\x1f\x7f\p{Cc}]') {
            throw (Get-AIOString 'addons.dp_path_append_invalid' "index[$idx] (control character)")
        }
        [void]$validated.Add($item.Trim())
        $idx++
    }

    return $validated.ToArray()
}

function Get-DeltaPackActions {
    param(
        [Parameter(Mandatory=$true)][string]$ActionsPath
    )

    $actions = Get-Content -LiteralPath $ActionsPath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if (-not $actions.phases) { throw (Get-AIOString 'errors.e540') }

    $afterWim = $null
    if ($actions.phases.PSObject.Properties['afterWimBeforeRegistry']) {
        $afterWim = $actions.phases.afterWimBeforeRegistry
    }
    if ($null -ne $afterWim -and $afterWim.PSObject.Properties['driverPackages']) {
        $drivers = @($afterWim.driverPackages | Where-Object { $null -ne $_ })
        foreach ($driver in $drivers) { $null = Resolve-AIODeltaChild $Script:MOUNT_DIR $driver.infPath }
    }

    $afterReg = $null
    if ($actions.phases.PSObject.Properties['afterRegistry']) {
        $afterReg = $actions.phases.afterRegistry
    }
    $null = @(Get-AIOValidatedEnvironmentPathAppend -PhaseAfterRegistry $afterReg)

    return $actions
}

function Invoke-AIOOfflineEnvironmentPathAppend {
    param(
        [Parameter(Mandatory=$true)][AllowEmptyCollection()][object[]]$Entries,
        [string]$EnvironmentKeyPath = '',
        [Microsoft.Win32.RegistryKey]$BaseKey = $null,
        [switch]$PassThru
    )

    # Validar entradas antes de tocar cualquier clave de registro.
    $validatedEntries = @(Get-AIOValidatedEnvironmentPathAppend -PhaseAfterRegistry @{ environmentPathAppend = $Entries })
    if ($validatedEntries.Count -eq 0) {
        if ($PassThru) {
            return [pscustomobject]@{ AddedCount = 0; AlreadyPresentCount = 0; Added = @(); Path = $null }
        }
        return
    }

    $isLocalMachine = ($null -eq $BaseKey)
    $hive = if ($isLocalMachine) { [Microsoft.Win32.Registry]::LocalMachine } else { $BaseKey }

    $subKeyPath = $EnvironmentKeyPath
    if ([string]::IsNullOrWhiteSpace($subKeyPath)) {
        $controlSet = Get-OfflineControlSet
        $subKeyPath = "OfflineSystem\$controlSet\Control\Session Manager\Environment"
    } else {
        $subKeyPath = $subKeyPath -replace '^(HKEY_LOCAL_MACHINE|HKLM|Registry::HKEY_LOCAL_MACHINE|Registry::HKLM)[:\\]*', ''
    }

    $envKey = $null
    try {
        if ($isLocalMachine -and $subKeyPath -match '^(?i)OfflineSystem\\') {
            $hiveCheck = $null
            try {
                $hiveCheck = $hive.OpenSubKey('OfflineSystem', $false)
                if ($null -eq $hiveCheck) {
                    throw "OfflineSystem hive is not mounted."
                }
            } finally {
                if ($null -ne $hiveCheck) { $hiveCheck.Dispose() }
            }
        }

        $rwRights = [System.Security.AccessControl.RegistryRights]::ReadKey -bor [System.Security.AccessControl.RegistryRights]::WriteKey
        try {
            $envKey = $hive.OpenSubKey($subKeyPath, $true)
        } catch [System.UnauthorizedAccessException], [System.Security.SecurityException] {
            if (-not $isLocalMachine) { throw }
            Unlock-OfflineKey -KeyPath "HKLM:\$subKeyPath" -RequiredRights $rwRights
            $envKey = $hive.OpenSubKey($subKeyPath, $true)
        }

        if ($null -eq $envKey) {
            try {
                $envKey = $hive.CreateSubKey($subKeyPath, $true)
            } catch [System.UnauthorizedAccessException], [System.Security.SecurityException] {
                if (-not $isLocalMachine) { throw }
                Unlock-OfflineKey -KeyPath "HKLM:\$subKeyPath" -RequiredRights $rwRights
                $envKey = $hive.CreateSubKey($subKeyPath, $true)
            }
        }

        if ($null -eq $envKey) {
            throw "Unable to open or create registry key '$subKeyPath'."
        }

        $rawExisting = $envKey.GetValue('Path', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $existingPath = if ($null -eq $rawExisting) {
            ''
        } elseif ($rawExisting -is [string[]]) {
            ($rawExisting -join ';')
        } else {
            [string]$rawExisting
        }

        $existingSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        $preservedSegments = New-Object 'System.Collections.Generic.List[string]'

        if (-not [string]::IsNullOrWhiteSpace($existingPath)) {
            foreach ($rawSeg in ($existingPath -split ';')) {
                $trimmed = $rawSeg.Trim()
                if ([string]::IsNullOrEmpty($trimmed)) { continue }
                [void]$preservedSegments.Add($trimmed)
                $norm = $trimmed.TrimEnd('\', '/')
                $cmpKey = if ([string]::IsNullOrEmpty($norm)) { $trimmed } else { $norm }
                [void]$existingSet.Add($cmpKey)
            }
        }

        $added = New-Object 'System.Collections.Generic.List[string]'
        $alreadyPresent = 0
        foreach ($segment in $validatedEntries) {
            $norm = $segment.TrimEnd('\', '/')
            $cmpKey = if ([string]::IsNullOrEmpty($norm)) { $segment } else { $norm }
            if ($existingSet.Add($cmpKey)) {
                [void]$added.Add($segment)
            } else {
                $alreadyPresent++
            }
        }

        $finalPath = $existingPath
        if ($added.Count -gt 0) {
            $allSegments = New-Object 'System.Collections.Generic.List[string]'
            foreach ($seg in $preservedSegments) { [void]$allSegments.Add($seg) }
            foreach ($seg in $added) { [void]$allSegments.Add($seg) }
            $finalPath = ($allSegments.ToArray() -join ';')
            $envKey.SetValue('Path', $finalPath, [Microsoft.Win32.RegistryValueKind]::ExpandString)
            Write-Log -LogLevel ACTION -Message (Get-AIOString 'addons.dp_path_append_applied' $added.Count $alreadyPresent ($added.ToArray() -join '; '))
        } else {
            Write-Log -LogLevel INFO -Message (Get-AIOString 'addons.dp_path_append_unchanged' $alreadyPresent)
        }

        if ($PassThru) {
            return [pscustomobject]@{
                AddedCount          = $added.Count
                AlreadyPresentCount = $alreadyPresent
                Added               = @($added.ToArray())
                Path                = $finalPath
            }
        }
    } catch {
        $errMsg = Get-AIOString 'addons.dp_path_append_failed' $_.Exception.Message
        Write-Log -LogLevel ERROR -Message $errMsg
        throw $errMsg
    } finally {
        if ($null -ne $envKey) { $envKey.Dispose() }
    }
}

function Invoke-DeltaPackActions {
    param(
        [Parameter(Mandatory=$true)]$Actions,
        [Parameter(Mandatory=$true)][ValidateSet('afterWimBeforeRegistry','afterRegistry')][string]$Phase
    )

    $phaseData = $actions.phases.$Phase
    if (-not $phaseData) { return }

    if ($Phase -eq 'afterWimBeforeRegistry') {
        $driverList = @($phaseData.driverPackages | Where-Object { $null -ne $_ })
        if ($driverList.Count -gt 0) {
            $safeMountDir = if ($Script:MOUNT_DIR -match '^[A-Za-z]:[\\/]*$') { $Script:MOUNT_DIR.Substring(0, 2) + '\' } else { $Script:MOUNT_DIR.TrimEnd('\', '/') }
            Write-Log -LogLevel INFO -Message "DeltaPackActions: Desmontando colmenas temporalmente antes de DISM /Add-Driver..."
            Unmount-Hives
            $driverError = $null
            try {
                foreach ($drv in $driverList) {
                    $infFull = Resolve-AIODeltaChild $Script:MOUNT_DIR $drv.infPath
                    if (Test-Path -LiteralPath $infFull) {
                        Write-Log -LogLevel ACTION -Message "DeltaPackActions: Registrando driver offline -> $($drv.infPath)"
                        $drvScratch = $null
                        try {
                            $drvScratch = New-AIODismScratchDir -Prefix 'addon_drv'
                            $proc = Invoke-AIOConsoleSystemTool -Tool dism.exe -Arguments @("/Image:$safeMountDir",'/Add-Driver',"/Driver:$infFull",'/ForceUnsigned',"/ScratchDir:$drvScratch")
                            if ($proc.ExitCode -ne 0) {
                                throw (Get-AIOString 'errors.e028' -FormatArgs @(($proc.ExitCode), ($drv.infPath)))
                            }
                        } finally {
                            Remove-AIODismScratchDir -Path $drvScratch
                        }
                    } else {
                        throw (Get-AIOString 'errors.e284' -FormatArgs @(($drv.infPath)))
                    }
                }
            } catch {
                $driverError = $_
            }
            if (-not (Mount-Hives)) {
                $remountErr = Get-AIOString 'addons.err_remount_hives'
                if ($null -ne $driverError) {
                    Write-Log -LogLevel ERROR -Message "DeltaPackActions: Fallo adicional al remontar colmenas tras error en DISM /Add-Driver."
                    throw "$($driverError.Exception.Message) | $remountErr"
                }
                throw $remountErr
            }
            if ($null -ne $driverError) { throw $driverError }
        }
        foreach ($cat in $phaseData.protectedCatalogs) {
            Write-Log -LogLevel WARN -Message "DeltaPackActions: Catalogo/controlador protegido requiere revision manual (no automatizable): $($cat.path)"
        }
    }
    else {
        $pathEntries = @(Get-AIOValidatedEnvironmentPathAppend -PhaseAfterRegistry $phaseData)
        if ($pathEntries.Count -gt 0) {
            Invoke-AIOOfflineEnvironmentPathAppend -Entries $pathEntries
        }
        foreach ($task in $phaseData.scheduledTasks) {
            Write-Log -LogLevel INFO -Message "DeltaPackActions: Tarea programada pendiente de validacion post-arranque: $($task.taskFile)"
        }
        foreach ($rp in $phaseData.reparsePoints) {
            Write-Log -LogLevel INFO -Message "DeltaPackActions: Punto de reanalisis reportado por el paquete: $rp"
        }
    }
}

# --- MOTOR PRINCIPAL: Inyector de Paquetes DeltaPack Dual-Engine (respeta manifest.deployment.order) ---
function Install-DeltaPackPackage {
    param(
        [Parameter(Mandatory=$true)][string]$PackagePath,
        [int]$WimIndex = 1,
        [switch]$PassThru
    )

    $manifest = Get-DeltaPackManifest -PackagePath $PackagePath
    $fullName = $manifest.package.fullName

    # --- Validacion de arquitectura contra la imagen montada (bloqueante) ---
    $imgArch =
        if     (Test-Path -LiteralPath (Join-Path $Script:MOUNT_DIR "Windows\SysArm32")) { "ARM64" }
        elseif (Test-Path -LiteralPath (Join-Path $Script:MOUNT_DIR "Windows\SysWOW64")) { "x64" }
        else                                                                             { "x86" }

    if ($manifest.compatibility.architecture -and $manifest.compatibility.architecture -ne $imgArch) {
        throw (Get-AIOString 'errors.e005' -FormatArgs @($fullName, ($manifest.compatibility.architecture), $imgArch))
    }

    # --- Aviso no bloqueante de linea base de servicing (build de captura vs. imagen) ---
    $regData = Get-ItemProperty -Path "Registry::HKLM\OfflineSoftware\Microsoft\Windows NT\CurrentVersion" -ErrorAction SilentlyContinue
    if ($regData -and $manifest.compatibility.buildNumber -and $regData.CurrentBuildNumber -and
        ([string]$regData.CurrentBuildNumber -ne [string]$manifest.compatibility.buildNumber)) {
        Write-Log -LogLevel WARN -Message "DeltaPack [$fullName]: Build de captura ($($manifest.compatibility.buildNumber)) difiere del build de la imagen montada ($($regData.CurrentBuildNumber)). Continuando (politica declarada: '$($manifest.compatibility.policy)')."
    }

    # --- Deteccion informativa de perfil 'runtime' y archivo auxiliar COMPONENTS ($SHIELDED intacto) ---
    $captureProfileProp = $manifest.PSObject.Properties['captureProfile']
    if ($null -ne $captureProfileProp -and ([string]$captureProfileProp.Value) -ieq 'runtime') {
        Write-Log -LogLevel INFO -Message (Get-AIOString 'addons.dp_runtime_profile_info' $fullName)
    }
    $componentsProp = $manifest.outputs.PSObject.Properties['componentsRegFile']
    if ($null -ne $componentsProp -and -not [string]::IsNullOrWhiteSpace([string]$componentsProp.Value)) {
        Write-Log -LogLevel INFO -Message (Get-AIOString 'addons.dp_components_aux_note' $fullName ([string]$componentsProp.Value).Trim())
    }

    $outputs = @{}
    foreach ($key in @('wimFile','regFile','actionsFile','deletionsFile','checksumsFile','artifactChecksumsFile')) {
        $relative = $manifest.outputs.$key
        if ($null -eq $relative -or $relative -ceq '') { continue }
        $file = Resolve-AIODeltaChild $PackagePath $relative
        if (-not [IO.File]::Exists($file)) { throw (Get-AIOString 'errors.e549' -FormatArgs @($key, $relative)) }
        $outputs[$key] = $file
    }
    if ($outputs.artifactChecksumsFile) { Assert-AIODeltaChecksums $outputs.artifactChecksumsFile $PackagePath $outputs.wimFile }
    if ($outputs.checksumsFile -and -not $outputs.wimFile) { throw (Get-AIOString 'errors.e374') }

    $entries = @()
    if ($outputs.deletionsFile) {
        $deletions = Get-Content -LiteralPath $outputs.deletionsFile -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $deletions.entries) { throw (Get-AIOString 'errors.e372') }
        $entries = @($deletions.entries | Where-Object { $_.operation -eq 'delete' })
        foreach ($entry in $entries) { $null = Get-AIODeltaDeletionTarget $entry }
    }
    if ($null -ne $manifest.deletions.actionableEntryCount -and $entries.Count -ne [int]$manifest.deletions.actionableEntryCount) {
        throw (Get-AIOString 'errors.e174')
    }
    $actions = $null
    $drivers = @()
    if ($outputs.actionsFile) {
        $actions = Get-DeltaPackActions -ActionsPath $outputs.actionsFile
        if ($actions.phases.PSObject.Properties['afterWimBeforeRegistry'] -and $null -ne $actions.phases.afterWimBeforeRegistry -and
            $actions.phases.afterWimBeforeRegistry.PSObject.Properties['driverPackages']) {
            $drivers = @($actions.phases.afterWimBeforeRegistry.driverPackages | Where-Object { $null -ne $_ })
        }
    }
    if (-not ($outputs.wimFile -or $outputs.regFile -or $outputs.actionsFile -or $outputs.deletionsFile)) {
        throw (Get-AIOString 'errors.e183')
    }

    $stage = $null
    $blockedSections = 0
    try {
        if ($outputs.wimFile) {
            $indexes = @(Get-AIOWimIndexes -ImagePath $outputs.wimFile)
            $index = if ($indexes.Count -eq 1) { $indexes[0] } else { $WimIndex }
            if ($index -notin $indexes) { throw (Get-AIOString 'errors.e290' -FormatArgs @($index)) }
            $scratch = (Get-AIOFileIdentity $Script:Scratch_DIR).Path
            $mount = (Get-AIOFileIdentity $Script:MOUNT_DIR).Path
            if (Test-AIOPathWithin $scratch $mount) { throw (Get-AIOString 'errors.e565') }
            $stage = (New-Item -ItemType Directory -Path (Join-Path $Script:Scratch_DIR ('DeltaPack_' + [Guid]::NewGuid().ToString('N'))) -ErrorAction Stop).FullName
            $deltaScratch = $null
            try {
                $deltaScratch = New-AIODismScratchDir -Prefix 'delta'
                $result = Invoke-AIOConsoleSystemTool -Tool dism.exe -Arguments @('/Apply-Image',"/ImageFile:$($outputs.wimFile)","/Index:$index","/ApplyDir:$stage","/ScratchDir:$deltaScratch")
                if ($result.ExitCode -ne 0) { throw (Get-AIOString 'errors.e233' -FormatArgs @(($result.ExitCode))) }
            } finally {
                Remove-AIODismScratchDir -Path $deltaScratch
            }
            if ($outputs.checksumsFile) { Assert-AIODeltaChecksums $outputs.checksumsFile $stage }
            # Verificar tanto el arbol extraido como cada ruta equivalente en el destino antes de copiar.
            Get-AIODeltaTree $stage | ForEach-Object {
                $relative = $_.FullName.Substring($stage.Length + 1)
                $target = Resolve-AIODeltaChild $Script:MOUNT_DIR $relative
                if ((Test-Path -LiteralPath $target) -and ([IO.Directory]::Exists($target) -ne ($_ -is [IO.DirectoryInfo]))) {
                    throw (Get-AIOString 'errors.e598' -FormatArgs @($relative))
                }
            }
        }
        foreach ($driver in $drivers) {
            $inf = Resolve-AIODeltaChild $Script:MOUNT_DIR $driver.infPath
            if (-not [IO.File]::Exists($inf) -and (-not $stage -or -not [IO.File]::Exists((Resolve-AIODeltaChild $stage $driver.infPath)))) {
                throw (Get-AIOString 'errors.e284' -FormatArgs @(($driver.infPath)))
            }
        }
        if ($stage) {
            Enable-Privileges
            $safeMountDir = if ($Script:MOUNT_DIR -match '^[A-Za-z]:[\\/]*$') { $Script:MOUNT_DIR.Substring(0, 2) + '\' } else { $Script:MOUNT_DIR.TrimEnd('\', '/') }
            & robocopy.exe $stage $safeMountDir /E /B /IS /IT /XJ /R:0 /W:0 /NJH /NJS /NDL /NC /NS /NP | Out-Host
            if ($LASTEXITCODE -notin (0..7)) { throw (Get-AIOString 'errors.e232' -FormatArgs @($LASTEXITCODE)) }
        }
        if ($actions) { Invoke-DeltaPackActions -Actions $actions -Phase 'afterWimBeforeRegistry' }
        Invoke-DeltaPackDeletions -Entries $entries
        if ($outputs.regFile) {
            $reg = Import-OfflineReg -FilePath $outputs.regFile -PassThru
            $blockedSections = $reg.BlockedSections
        }
        if ($actions) { Invoke-DeltaPackActions -Actions $actions -Phase 'afterRegistry' }
    } finally {
        if ($stage -and (Test-Path -LiteralPath $stage)) {
            try { Remove-AIODeltaScratch ([IO.DirectoryInfo]::new($stage)) }
            catch {
                Write-Log -LogLevel WARN -Message "DeltaPack: No se pudo limpiar temporal '$stage': $($_.Exception.Message)"
                Write-Warning (Get-AIOString 'addons.warn_temp_extract' $stage $_.Exception.Message)
            }
        }
    }
    $applied = @(
        if ($outputs.wimFile) { 'WIM' }
        if ($outputs.actionsFile) { Get-AIOString 'addons.applied_actions' }
        if ($outputs.deletionsFile) { Get-AIOString 'addons.applied_deletions' $entries.Count }
        if ($outputs.regFile) { Get-AIOString 'addons.applied_registry' }
    ) -join ', '
    return (New-AIOAddonResult -Message "DeltaPack '$fullName' [$applied]" -BlockedSections $blockedSections -PassThru:$PassThru)
}

# --- INTERFAZ GRÁFICA DEL GESTOR DE ADDONS ---
function Show-Addons-GUI {
    # Los ensamblados deben cargarse ANTES de cualquier MessageBox (incluido el guard de
    # imagen no montada); si esta es la primera GUI de la sesion, el tipo aun no existe.
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing

    if ($Script:IMAGE_MOUNTED -eq 0) { 
        [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'drivers.mount_first'), (Get-AIOString 'common.error_title'), 'OK', 'Error')
        return 
    }

    if (-not (Mount-Hives)) { return }

    # Flags a nivel de script (no de scriptblock) para que Add_Click y Add_FormClosing,
    # que corren como delegates independientes, vean y actualicen el mismo estado.
    $script:AddonBusy          = $false
    $script:AddonHivesUnmounted = $false

    try {
        $form = New-Object System.Windows.Forms.Form
        $form.Text = Get-AIOString 'addons.form_title'
        $form.Size = New-Object System.Drawing.Size(950, 660)
        $form.StartPosition = "CenterScreen"
        $form.BackColor = [System.Drawing.Color]::FromArgb(30, 30, 30)
        $form.ForeColor = [System.Drawing.Color]::White
        $form.FormBorderStyle = "FixedDialog"
        $form.MaximizeBox = $false

        # --- TÍTULO Y BOTÓN DE CARGA ---
        $lblTitle = New-Object System.Windows.Forms.Label
        $lblTitle.Text = Get-AIOString 'addons.title'
        $lblTitle.Font = New-Object System.Drawing.Font("Segoe UI", 12, [System.Drawing.FontStyle]::Bold)
        $lblTitle.Location = "20, 15"; $lblTitle.AutoSize = $true
        $form.Controls.Add($lblTitle)

        # Botón de Información / Ayuda
        $btnHelp = New-Object System.Windows.Forms.Button
        $btnHelp.Text = "?"
        $btnHelp.Location = "456, 12"
        $btnHelp.Size = "30, 30"
        $btnHelp.BackColor = [System.Drawing.Color]::DarkOrange
        $btnHelp.FlatStyle = "Flat"
        $btnHelp.Font = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
        $form.Controls.Add($btnHelp)

        $btnAddFiles = New-Object System.Windows.Forms.Button
        $btnAddFiles.Text = Get-AIOString 'addons.btn_add'
        $btnAddFiles.Location = "494, 12"
        $btnAddFiles.Size = "200, 30"
        $btnAddFiles.BackColor = [System.Drawing.Color]::RoyalBlue
        $btnAddFiles.FlatStyle = "Flat"
        $form.Controls.Add($btnAddFiles)

        $btnAddDeltaPack = New-Object System.Windows.Forms.Button
        $btnAddDeltaPack.Text = Get-AIOString 'addons.btn_add_deltapack'
        $btnAddDeltaPack.Location = "702, 12"
        $btnAddDeltaPack.Size = "208, 30"
        $btnAddDeltaPack.BackColor = [System.Drawing.Color]::Teal
        $btnAddDeltaPack.FlatStyle = "Flat"
        $form.Controls.Add($btnAddDeltaPack)

        # Label de advertencia de nomenclatura (Texto Rápido)
        $lblNomenclatura = New-Object System.Windows.Forms.Label
        $lblNomenclatura.Text = Get-AIOString 'addons.nomenclature_hint'
        $lblNomenclatura.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Italic)
        $lblNomenclatura.ForeColor = [System.Drawing.Color]::White
        $lblNomenclatura.Location = "20, 42"
        $lblNomenclatura.AutoSize = $true
        $form.Controls.Add($lblNomenclatura)

        # --- DETECCIÓN INTELIGENTE DE ARQUITECTURA (INSTANTÁNEA) ---
        # Mismo criterio que la deteccion global del script (SysArm32 / SysWOW64).
        $defaultIdx = 1 # Asumimos x86 por defecto
        if     (Test-Path -LiteralPath (Join-Path $Script:MOUNT_DIR "Windows\SysArm32")) { $defaultIdx = 3 } # ARM64
        elseif (Test-Path -LiteralPath (Join-Path $Script:MOUNT_DIR "Windows\SysWOW64")) { $defaultIdx = 2 } # x64

        # --- SELECTOR DE ARQUITECTURA (GRUPO) ---
        $grpArch = New-Object System.Windows.Forms.GroupBox
        $grpArch.Text = Get-AIOString 'addons.grp_arch'
        $grpArch.Location = "20, 65" 
        $grpArch.Size = "890, 55"
        $grpArch.ForeColor = [System.Drawing.Color]::Orange
        $form.Controls.Add($grpArch)

        $radX86 = New-Object System.Windows.Forms.RadioButton
        $radX86.Text = Get-AIOString 'addons.arch_x86'
        $radX86.Location = "20, 22"
        $radX86.AutoSize = $true
        $radX86.ForeColor = [System.Drawing.Color]::White
        if ($defaultIdx -eq 1) { $radX86.Checked = $true }
        $grpArch.Controls.Add($radX86)

        $radX64 = New-Object System.Windows.Forms.RadioButton
        $radX64.Text = Get-AIOString 'addons.arch_x64'
        $radX64.Location = "200, 22"
        $radX64.AutoSize = $true
        $radX64.ForeColor = [System.Drawing.Color]::White
        if ($defaultIdx -eq 2) { $radX64.Checked = $true }
        $grpArch.Controls.Add($radX64)

        $radArm64 = New-Object System.Windows.Forms.RadioButton
        $radArm64.Text = "ARM64"
        $radArm64.Location = "380, 22"
        $radArm64.AutoSize = $true
        $radArm64.ForeColor = [System.Drawing.Color]::White
        if ($defaultIdx -eq 3) { $radArm64.Checked = $true }
        $grpArch.Controls.Add($radArm64)

        # --- LISTVIEW (DESPLAZADO HACIA ABAJO) ---
        $lv = New-Object System.Windows.Forms.ListView
        $lv.Location = "20, 135"
        $lv.Size = "890, 360"
        $lv.View = "Details"
        $lv.FullRowSelect = $true
        $lv.GridLines = $true
        $lv.BackColor = [System.Drawing.Color]::FromArgb(45, 45, 48)
        $lv.ForeColor = [System.Drawing.Color]::White
        
        $lv.Columns.Add((Get-AIOString 'addons.col_status'), 150) | Out-Null
        $lv.Columns.Add((Get-AIOString 'addons.col_file'), 250) | Out-Null
        $lv.Columns.Add((Get-AIOString 'addons.col_type'), 120) | Out-Null
        $lv.Columns.Add((Get-AIOString 'addons.col_path'), 360) | Out-Null
        $form.Controls.Add($lv)

        # --- PALETA DE COLORES DE ESTADO (centralizada para mantenimiento) ---
        $ColorEspera     = [System.Drawing.Color]::Silver       # Neutral: en cola, sin actividad aun
        $ColorProcesando = [System.Drawing.Color]::Cyan         # Activo: se esta procesando AHORA MISMO
        $ColorCompletado = [System.Drawing.Color]::LimeGreen    # Exito
        $ColorError      = [System.Drawing.Color]::Tomato       # Fallo critico
        $ColorOmitido    = [System.Drawing.Color]::Goldenrod    # Omitido por arquitectura (advertencia, no error)

        # --- ESTADO Y BOTONES INFERIORES ---
        $lblStatus = New-Object System.Windows.Forms.Label
        $lblStatus.Text = Get-AIOString 'addons.status_initial'
        $lblStatus.Location = "20, 505"
        $lblStatus.AutoSize = $true
        $lblStatus.ForeColor = [System.Drawing.Color]::Cyan
        $form.Controls.Add($lblStatus)

        $btnRemoveItem = New-Object System.Windows.Forms.Button
        $btnRemoveItem.Text = Get-AIOString 'addons.btn_remove'
        $btnRemoveItem.Location = "20, 530"
        $btnRemoveItem.Size = "150, 30"
        $btnRemoveItem.BackColor = [System.Drawing.Color]::Crimson
        $btnRemoveItem.FlatStyle = "Flat"
        $form.Controls.Add($btnRemoveItem)

        $script:AddonCancelRequested = $false

        $btnCancel = New-Object System.Windows.Forms.Button
        $btnCancel.Text = Get-AIOString 'addons.btn_cancel'
        $btnCancel.Location = "420, 520"
        $btnCancel.Size = "205, 40"
        $btnCancel.BackColor = [System.Drawing.Color]::DarkOrange
        $btnCancel.ForeColor = [System.Drawing.Color]::Black
        $btnCancel.FlatStyle = "Flat"
        $btnCancel.Font = New-Object System.Drawing.Font("Segoe UI", 9.5, [System.Drawing.FontStyle]::Bold)
        $btnCancel.Enabled = $false
        $form.Controls.Add($btnCancel)

        $btnCancel.Add_Click({
            if (-not $script:AddonBusy) { return }
            $script:AddonCancelRequested = $true
            $btnCancel.Enabled = $false
            $lblStatus.ForeColor = [System.Drawing.Color]::Gold
            $lblStatus.Text = Get-AIOString 'addons.status_cancelling'
            Write-Log -LogLevel WARN -Message "AddonInjector: Cancelacion solicitada por el usuario tras finalizar el paquete actual."
            $form.Refresh()
        })

        $btnInstall = New-Object System.Windows.Forms.Button
        $btnInstall.Text = Get-AIOString 'addons.btn_install'
        $btnInstall.Location = "640, 520"
        $btnInstall.Size = "270, 40"
        $btnInstall.BackColor = [System.Drawing.Color]::SeaGreen
        $btnInstall.FlatStyle = "Flat"
        $btnInstall.Font = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
        $form.Controls.Add($btnInstall)

        $progressBar = New-Object System.Windows.Forms.ProgressBar
        $progressBar.Location = New-Object System.Drawing.Point(20, 580)
        $progressBar.Size = New-Object System.Drawing.Size(890, 15)
        $progressBar.Style = "Continuous"
        $progressBar.Visible = $false
        $form.Controls.Add($progressBar)

        # --- EVENTO DEL BOTÓN DE AYUDA ---
        $btnHelp.Add_Click({
            $helpMsg = Get-AIOString 'addons.help_body'

            [System.Windows.Forms.MessageBox]::Show($helpMsg, (Get-AIOString 'addons.help_title'), 'OK', 'Information')
        })

        # --- EVENTOS ---
        $addDeltaPackFolder = {
            param([string]$PackageFolder)
            try {
                $dpManifest = Get-DeltaPackManifest -PackagePath $PackageFolder
            } catch {
                [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'addons.deltapack_invalid' $PackageFolder $_.Exception.Message), (Get-AIOString 'addons.deltapack_invalid_title'), 'OK', 'Error') | Out-Null
                return 'Invalid'
            }

            $normFolder = $dpManifest._PackagePath.TrimEnd('\')
            $yaAgregado = $lv.Items | Where-Object {
                $_.Tag -is [pscustomobject] -and
                $_.Tag.Kind -eq 'DeltaPack' -and
                $_.Tag.Path.TrimEnd('\') -ieq $normFolder
            }
            if ($yaAgregado) { return 'Duplicate' }

            $displayName = if ($dpManifest.outputs.wimFile) { $dpManifest.outputs.wimFile } else { "$($dpManifest.package.fullName).wim" }

            $item = New-Object System.Windows.Forms.ListViewItem((Get-AIOString 'addons.state_pending')); $item.Name = 'PENDING'
            $item.SubItems.Add($displayName) | Out-Null
            $item.SubItems.Add("DELTAPACK") | Out-Null
            $item.SubItems.Add($normFolder) | Out-Null
            $item.ForeColor = $ColorEspera
            $item.Tag = [pscustomobject]@{ Kind = 'DeltaPack'; Path = $normFolder }
            $lv.Items.Add($item) | Out-Null
            return 'Added'
        }

        $btnAddFiles.Add_Click({
            $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'OpenFile' -Filter (Get-AIOString 'addons.filter_addons') -Multiselect -Owner $form
            if ($dlgRes.Accepted) {
                $lv.BeginUpdate()
                try {
                    foreach ($file in $dlgRes.Paths) {
                        # --- Addon suelto (.wim / .tpk / .bpk / .reg) ---
                        $item = New-Object System.Windows.Forms.ListViewItem((Get-AIOString 'addons.state_pending')); $item.Name = 'PENDING'
                        $item.SubItems.Add([System.IO.Path]::GetFileName($file)) | Out-Null
                        $item.SubItems.Add([System.IO.Path]::GetExtension($file).ToUpper()) | Out-Null
                        $item.SubItems.Add($file) | Out-Null
                        $item.ForeColor = $ColorEspera
                        $item.Tag = $file
                        $lv.Items.Add($item) | Out-Null
                    }
                } finally {
                    $lv.EndUpdate()
                }
            }
        })

        $btnAddDeltaPack.Add_Click({
            $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'OpenFile' -Filter (Get-AIOString 'addons.filter_deltapack') -Multiselect -Owner $form
            if (-not $dlgRes.Accepted) { return }

            $addedCount = 0
            $dupCount = 0
            $lv.BeginUpdate()
            try {
                foreach ($file in $dlgRes.Paths) {
                    $packageFolder = [System.IO.Path]::GetDirectoryName($file)
                    $res = & $addDeltaPackFolder $packageFolder
                    if ($res -eq 'Added') { $addedCount++ }
                    elseif ($res -eq 'Duplicate') { $dupCount++ }
                }
            } finally {
                $lv.EndUpdate()
            }

            if ($addedCount -gt 0) {
                $lblStatus.ForeColor = [System.Drawing.Color]::Cyan
                $lblStatus.Text = Get-AIOString 'addons.deltapack_added_status' $addedCount
            } elseif ($dupCount -gt 0) {
                $lblStatus.ForeColor = [System.Drawing.Color]::Cyan
                $lblStatus.Text = Get-AIOString 'addons.deltapack_already_queued_status'
            }
        })

        $btnRemoveItem.Add_Click({
            if ($lv.SelectedItems.Count -eq 0) { return }
            $toRemove = @($lv.SelectedItems)
            $lv.BeginUpdate()
            try {
                foreach ($item in $toRemove) { $lv.Items.Remove($item) }
            } finally {
                $lv.EndUpdate()
            }
        })

        $btnInstall.Add_Click({
            if ($lv.Items.Count -eq 0) { 
                Write-Log -LogLevel WARN -Message "AddonInjector: Intento de ejecucion sin addons en la lista."
                return 
            }
            $confirm = [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'addons.confirm_batch'), (Get-AIOString 'drivers.confirm_title'), 'YesNo', 'Warning')
            if ($confirm -ne 'Yes') { 
                Write-Log -LogLevel INFO -Message "AddonInjector: Operacion cancelada por el usuario en el cuadro de confirmacion."
                return 
            }

            # --- Limpiar caché SDDL residual de ejecuciones previas fallidas ---
            $Script:SDDL_Backups.Clear()

            Write-Log -LogLevel ACTION -Message "AddonInjector: Iniciando motor de inyeccion inteligente de Addons."

            $script:AddonBusy            = $true
            $script:AddonCancelRequested = $false
            $cancelled                   = $false
            $btnInstall.Enabled          = $false
            $btnRemoveItem.Enabled       = $false
            $btnAddFiles.Enabled         = $false
            $btnAddDeltaPack.Enabled     = $false
            $btnCancel.Enabled           = $true
            $lblStatus.ForeColor         = [System.Drawing.Color]::Cyan
            $form.Cursor                 = [System.Windows.Forms.Cursors]::WaitCursor
            $errors = 0; $success = 0; $skipped = 0; $withOmissions = 0; $totalBlockedSections = 0

            try {
                # Capturamos la arquitectura de la UI (1=x86, 2=x64, 3=ARM64 dentro del .wim/.tpk/.bpk)
                $targetArch = if ($radX86.Checked) { "x86" } elseif ($radX64.Checked) { "x64" } else { "ARM64" }
                $selectedIndex = if ($radX86.Checked) { 1 } elseif ($radX64.Checked) { 2 } else { 3 }
                Write-Log -LogLevel INFO -Message "AddonInjector: Destino arquitectonico -> $targetArch | Indice WIM local: $selectedIndex"

                # --- 1. EXTRAER ELEMENTOS PENDIENTES ---
                $pendingItems = @()
                foreach ($item in $lv.Items) {
                    if ($item.Name -eq "PENDING") {
                        $pendingItems += $item
                    }
                }

                if ($pendingItems.Count -eq 0) {
                    [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'addons.none_pending'), (Get-AIOString 'addons.none_pending_title'), 'OK', 'Information') | Out-Null
                    return
                }

                # --- 2. ORDENAMIENTO INTELIGENTE (Prioridad + Alfabeto) ---
                $lblStatus.Text = Get-AIOString 'addons.status_calc_order'
                $form.Refresh()

                $sortedItems = @($pendingItems | Sort-Object {
                    $fileName = $_.SubItems[1].Text.ToLower()
                    $priority = 5 # Prioridad por defecto (otros)
                    
                    # Asignacion de pesos (1 es lo primero que se instala)
                    if ($fileName -match "_main\.(tpk|bpk|wim)$") { $priority = 1 } # Paquetes Principales
                    elseif ($fileName -match "_main\.reg$")               { $priority = 2 } # Registro Principal
                    elseif ($fileName -match "\.(tpk|bpk|wim)$")   { $priority = 3 } # Paquetes de Idioma / Extras
                    elseif ($fileName -match "\.reg$")                     { $priority = 4 } # Registros de Idioma / Extras

                    # Al retornar "Prioridad-Nombre", PowerShell agrupa primero por fase y luego alfabeticamente
                    # Ej: "1-firefox_main.tpk" se procesara antes que "2-firefox_x64_main.reg"
                    "$priority-$fileName"
                })
                Write-Log -LogLevel INFO -Message "AddonInjector: Fase 2 - $($sortedItems.Count) elementos ordenados por algoritmo de prioridad."

                $progressBar.Value   = 0
                $progressBar.Maximum = $sortedItems.Count
                $progressBar.Visible = $true
                $count = 0

                # --- 3. PROCESAMIENTO E INYECCION ---
                foreach ($item in $sortedItems) {
                    [System.Windows.Forms.Application]::DoEvents()
                    if ($script:AddonCancelRequested) {
                        $cancelled = $true
                        Write-Log -LogLevel WARN -Message "AddonInjector: Lote detenido de forma segura antes del siguiente paquete."
                        break
                    }
                    try {

                        $fileName = $item.SubItems[1].Text.ToLower()

                        # --- CONDICION 1: FILTRO DE ARQUITECTURA (x86 / x64 / ARM64, soporta paquetes multi-arch) ---
                        $is64BitFile = $fileName -match "(\b|_|\.|-)(x64|64-?bit|amd64)(\b|_|\.|-)"
                        $is32BitFile = $fileName -match "(\b|_|\.|-)(x86|32-?bit)(\b|_|\.|-)"
                        $isArm64File = $fileName -match "(\b|_|\.|-)(arm64|aarch64)(\b|_|\.|-)"

                        $archMismatch = $false
                        $archReason   = ""
                        switch ($targetArch) {
                            "x86" {
                                if (-not $is32BitFile) {
                                    if ($is64BitFile)     { $archMismatch = $true; $archReason = Get-AIOString 'addons.arch_only_x64' }
                                    elseif ($isArm64File) { $archMismatch = $true; $archReason = Get-AIOString 'addons.arch_only_arm64' }
                                }
                            }
                            "x64" {
                                if (-not $is64BitFile) {
                                    if ($is32BitFile)     { $archMismatch = $true; $archReason = Get-AIOString 'addons.arch_only_x86' }
                                    elseif ($isArm64File) { $archMismatch = $true; $archReason = Get-AIOString 'addons.arch_only_arm64' }
                                }
                            }
                            "ARM64" {
                                if (-not $isArm64File) {
                                    if ($is32BitFile)     { $archMismatch = $true; $archReason = Get-AIOString 'addons.arch_only_x86' }
                                    elseif ($is64BitFile) { $archMismatch = $true; $archReason = Get-AIOString 'addons.arch_only_x64' }
                                }
                            }
                        }

                        if ($archMismatch) {
                            $item.Name = "SKIPPED"; $item.Text = Get-AIOString 'addons.state_skipped_arch'
                            $item.SubItems[2].Text = Get-AIOString 'addons.detail_ignored_arch' $archReason
                            $item.ForeColor = $ColorOmitido
                            $skipped++
                            Write-Log -LogLevel INFO -Message "AddonInjector: Omitiendo [$fileName] ($archReason, imagen destino $targetArch)."
                            continue
                        }

                        # --- CONDICION 2: INYECCION EN ORDEN ---
                        $lblStatus.Text = Get-AIOString 'addons.status_injecting' $item.SubItems[1].Text
                        $item.Name = "PROCESSING"; $item.Text = Get-AIOString 'addons.state_processing'
                        $item.ForeColor = $ColorProcesando

                        # Hacemos auto-scroll en la UI para ver por donde va
                        $item.EnsureVisible()
                        $form.Refresh()

                        Write-Log -LogLevel INFO -Message "AddonInjector: Instalando -> [$fileName]"

                        try {
                            # Motor correspondiente segun el tipo de addon en cola (archivo suelto vs. paquete DeltaPack)
                            if ($item.Tag -is [pscustomobject] -and $item.Tag.Kind -eq 'DeltaPack') {
                                $resultado = Install-DeltaPackPackage -PackagePath $item.Tag.Path -WimIndex $selectedIndex -PassThru
                            } else {
                                $resultado = Install-OfflineAddon -FilePath $item.Tag -WimIndex $selectedIndex -PassThru
                            }

                            $item.SubItems[2].Text = $resultado.Message
                            if ($resultado.Status -eq 'CompletedWithOmissions') {
                                $item.Name = "COMPLETED_OMISSIONS"; $item.Text = Get-AIOString 'addons.state_completed_omissions'
                                $item.ForeColor = $ColorOmitido
                                $withOmissions++
                                $totalBlockedSections += $resultado.BlockedSections
                                Write-Log -LogLevel WARN -Message "AddonInjector: Completado con omisiones. $($resultado.Message)"
                            } else {
                                $item.Name = "COMPLETED"; $item.Text = Get-AIOString 'addons.state_completed'
                                $item.ForeColor = $ColorCompletado
                                $success++
                                Write-Log -LogLevel INFO -Message "AddonInjector: Completado. $($resultado.Message)"
                            }
                        } catch {
                            $item.Name = "ERROR"; $item.Text = Get-AIOString 'addons.state_error'
                            $item.SubItems[2].Text = $_.Exception.Message
                            $item.ForeColor = $ColorError
                            $errors++
                            Write-Log -LogLevel ERROR -Message "AddonInjector: Fallo critico instalando addon [$fileName] - $($_.Exception.Message)"

                            $hivesLost = ($_.Exception.Message -like "*$(Get-AIOString 'addons.err_remount_hives')*")
                            if (-not $hivesLost -and (Get-Command -Name 'Get-AIOOfflineMountedHives' -ErrorAction SilentlyContinue)) {
                                $hivesLost = (@(Get-AIOOfflineMountedHives).Count -eq 0)
                            }
                            if ($hivesLost) {
                                $abortMsg = Get-AIOString 'addons.err_batch_aborted_hives'
                                Write-Log -LogLevel ERROR -Message "AddonInjector: $abortMsg"
                                $script:AddonHivesUnmounted = $true
                                [System.Windows.Forms.MessageBox]::Show($form, $abortMsg, (Get-AIOString 'common.error_title'), 'OK', 'Error') | Out-Null
                                break
                            }
                        }
                    } finally {
                        # Contar el objeto solo despues de terminar su procesamiento.
                        $count++
                        $progressBar.Value = [Math]::Min($count, $progressBar.Maximum)
                        $form.Refresh()
                        [System.Windows.Forms.Application]::DoEvents()
                    }
                }

                Write-Log -LogLevel ACTION -Message "AddonInjector: Ciclo de inyeccion finalizado. Exitos sin omisiones: $success | Con omisiones: $withOmissions | Secciones bloqueadas: $totalBlockedSections | Errores: $errors | Omitidos (Arch): $skipped"

                try {
                    Restore-AllOfflineSDDL
                } catch {
                    Write-Log -LogLevel WARN -Message "AddonInjector: Fallo al restaurar SDDL tras la inyeccion - $($_.Exception.Message)"
                }

                if ($cancelled) {
                    $remaining = [Math]::Max(0, $sortedItems.Count - $count)
                    [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'addons.report_cancelled_body' $success $withOmissions $totalBlockedSections $errors $skipped $remaining), (Get-AIOString 'addons.report_title'), 'OK', 'Warning') | Out-Null
                } else {
                    $reportIcon = if ($errors -gt 0) { 'Error' } elseif ($withOmissions -gt 0) { 'Warning' } else { 'Information' }
                    [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'addons.report_body' $success $withOmissions $totalBlockedSections $errors $skipped), (Get-AIOString 'addons.report_title'), 'OK', $reportIcon) | Out-Null
                }
            } catch {
                Write-Log -LogLevel ERROR -Message "AddonInjector: Error inesperado durante el ciclo de inyeccion - $($_.Exception.Message)"
                [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'addons.err_unexpected' $_.Exception.Message), (Get-AIOString 'common.error_title'), 'OK', 'Error') | Out-Null
            } finally {
                $progressBar.Visible         = $false
                $form.Cursor                 = [System.Windows.Forms.Cursors]::Default
                $btnInstall.Enabled          = $true
                $btnRemoveItem.Enabled       = $true
                $btnAddFiles.Enabled         = $true
                $btnAddDeltaPack.Enabled     = $true
                $btnCancel.Enabled           = $false
                $lblStatus.ForeColor         = if ($cancelled) { [System.Drawing.Color]::Gold } else { [System.Drawing.Color]::Cyan }
                $lblStatus.Text              = if ($cancelled) { Get-AIOString 'addons.status_cancelled' } else { Get-AIOString 'addons.status_done' }
                $script:AddonCancelRequested = $false
                $script:AddonBusy            = $false
            }
        })

        # Cierre seguro (Desmontar Hives de registro)
        $form.Add_FormClosing({ 
            if ($script:AddonBusy) {
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'addons.busy_warn'),
                    (Get-AIOString 'addons.busy_title'), 'OK', 'Warning') | Out-Null
                $_.Cancel = $true
                return
            }

            $confirm = [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'metadata.confirm_exit_body'),
                (Get-AIOString 'metadata.confirm_exit_title'), 
                [System.Windows.Forms.MessageBoxButtons]::YesNo, 
                [System.Windows.Forms.MessageBoxIcon]::Question
            )

            if ($confirm -eq 'No') {
                $_.Cancel = $true
            } else {
                $lblStatus.Text = Get-AIOString 'servicios.status_unloading_hives'
                $form.Refresh()
                Start-Sleep -Milliseconds 500
                if (-not $script:AddonHivesUnmounted) {
                    $script:AddonHivesUnmounted = $true
                    Unmount-Hives
                }
            }
        })
        
        $toolTip = if (Get-Command -Name 'New-AIOToolTip' -ErrorAction SilentlyContinue) { New-AIOToolTip } else { New-Object System.Windows.Forms.ToolTip }
        $toolTip.SetToolTip($btnHelp, (Get-AIOString 'tips.addons.btnHelp'))
        $toolTip.SetToolTip($btnAddFiles, (Get-AIOString 'tips.addons.btnAddFiles'))
        $toolTip.SetToolTip($btnAddDeltaPack, (Get-AIOString 'tips.addons.btnAddDeltaPack'))
        $toolTip.SetToolTip($radX86, (Get-AIOString 'tips.addons.radArch'))
        $toolTip.SetToolTip($radX64, (Get-AIOString 'tips.addons.radArch'))
        $toolTip.SetToolTip($radArm64, (Get-AIOString 'tips.addons.radArch'))
        $toolTip.SetToolTip($lv, (Get-AIOString 'tips.addons.lv'))
        $toolTip.SetToolTip($btnRemoveItem, (Get-AIOString 'tips.addons.btnRemoveItem'))
        $toolTip.SetToolTip($btnCancel, (Get-AIOString 'tips.addons.btnCancel'))
        $toolTip.SetToolTip($btnInstall, (Get-AIOString 'tips.addons.btnInstall'))
        if (Get-Command -Name 'Initialize-AIOFormToolTips' -ErrorAction SilentlyContinue) { Initialize-AIOFormToolTips -Form $form -ToolTip $toolTip }

        $form.ShowDialog() | Out-Null
        if ($null -ne $toolTip) { $toolTip.Dispose() }
        $form.Dispose()
    } catch {
        Write-Log -LogLevel ERROR -Message "AddonInjector: Error inesperado construyendo la GUI - $($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'addons.err_open' $_.Exception.Message), (Get-AIOString 'common.error_title'), 'OK', 'Error') | Out-Null
    } finally {
        if (-not $script:AddonHivesUnmounted) {
            $script:AddonHivesUnmounted = $true
            Unmount-Hives
        }
        [GC]::Collect()
    }
}