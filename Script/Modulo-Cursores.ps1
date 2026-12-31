# ==============================================================================
#  Modulo-Cursores
#
#  CONTENIDO   : Show-Cursores-GUI, New-CursoresForm, Get-AIOCursorRoles,
#                Get-AIOWindowsDefaultAeroRoleMap, Get-AIOCursorSafeFolderName,
#                Get-AIOCursorSafeFileName, Test-AIOCursorBinaryFile,
#                ConvertFrom-AIOCursorSchemeString, ConvertTo-AIOCursorSchemeString,
#                Resolve-AIOCursorPathToMount, ConvertFrom-AIOCursorInfFile,
#                Import-AIOCursorPackFromSource, Get-AIOCursorPreviewBitmap,
#                Get-AIOOfflineCursorState, Invoke-AIOApplyOfflineCursors,
#                Remove-AIOOfflineCursorScheme
#  INTEGRACION : Disenado para cargarse mediante dot-source desde
#                AdminImagenOffline. No usa exit ni modifica funciones del nucleo.
#
#  DEPENDENCIAS HEREDADAS (opcionales, con respaldo interno):
#    - Write-Log                     : registro principal de eventos.
#    - Get-AIOString                 : resolucion i18n (cursores.* / tips.cursores.*).
#    - $Script:IMAGE_MOUNTED         : estado de montaje (0 = sin imagen).
#    - $Script:MOUNT_DIR             : ruta al punto de montaje activo.
#    - Mount-Hives / Unmount-Hives   : montaje/desmontaje de colmenas offline.
#    - Set-AIOOfflineRegistryValues  : escritura segura de registro offline.
#    - Invoke-AIOIsolatedFileDialog  : selector unificado WinForms de archivos/carpetas.
#    - New-AIOToolTip                : motor centralizado de tooltips WinForms.
#    - Initialize-AIOFormToolTips    : enlace de tooltips en controles.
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

# ------------------------------------------------------------------------------
# Helpers internos de infraestructura (log, i18n, registro, nativo)
# ------------------------------------------------------------------------------

function Write-AIOCursorLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('INFO', 'ACTION', 'WARN', 'ERROR')]
        [string]$LogLevel,

        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    try {
        $coreLogger = Get-Command -Name 'Write-Log' -CommandType Function -ErrorAction SilentlyContinue
        if ($null -ne $coreLogger) {
            Write-Log -LogLevel $LogLevel -Message "Cursores: $Message"
            return
        }
    } catch {}
}

function Get-AIOCursorText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Key,
        [object[]]$FormatArgs = @(),
        [string]$Fallback = ''
    )

    try {
        $i18nCmd = Get-Command -Name 'Get-AIOString' -ErrorAction SilentlyContinue
        if ($null -ne $i18nCmd) {
            $resolved = if ($FormatArgs -and $FormatArgs.Count -gt 0) {
                Get-AIOString $Key -FormatArgs $FormatArgs
            } else {
                Get-AIOString $Key
            }
            if (-not [string]::IsNullOrEmpty($resolved) -and $resolved -ne $Key) {
                return [string]$resolved
            }
        }
    } catch {}

    $template = if (-not [string]::IsNullOrEmpty($Fallback)) { $Fallback } else { $Key }
    if ($FormatArgs -and $FormatArgs.Count -gt 0) {
        try {
            return [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, $template, [object[]]$FormatArgs)
        } catch {
            return $template
        }
    }
    return $template
}

function Initialize-AIOCursorPreviewNative {
    [CmdletBinding()]
    param()

    if ('AIOCursorPreviewNative' -as [type]) { return $true }

    $code = @'
using System;
using System.Runtime.InteropServices;

public static class AIOCursorPreviewNative
{
    private const uint IMAGE_CURSOR = 2;
    private const uint LR_LOADFROMFILE = 0x0010;
    private const uint DI_NORMAL = 0x0003;

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr LoadImageW(IntPtr hInst, string lpszName, uint uType, int cxDesired, int cyDesired, uint fuLoad);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool DrawIconEx(IntPtr hdc, int xLeft, int yTop, IntPtr hIcon, int cxWidth, int cyWidth, uint istepIfAniCur, IntPtr hbrFlickerFreeDraw, uint diFlags);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool DestroyCursor(IntPtr hCursor);

    public static bool RenderCursor(string path, IntPtr hdc, int x, int y, int width, int height, int stepIndex, out bool hasNextFrame)
    {
        hasNextFrame = false;
        if (string.IsNullOrEmpty(path) || hdc == IntPtr.Zero || width <= 0 || height <= 0)
        {
            return false;
        }

        IntPtr hCursor = IntPtr.Zero;
        try
        {
            hCursor = LoadImageW(IntPtr.Zero, path, IMAGE_CURSOR, width, height, LR_LOADFROMFILE);
            if (hCursor == IntPtr.Zero)
            {
                hCursor = LoadImageW(IntPtr.Zero, path, IMAGE_CURSOR, 0, 0, LR_LOADFROMFILE);
            }
            if (hCursor == IntPtr.Zero)
            {
                return false;
            }

            uint step = stepIndex < 0 ? 0u : (uint)stepIndex;
            bool ok = DrawIconEx(hdc, x, y, hCursor, width, height, step, IntPtr.Zero, DI_NORMAL);
            if (!ok && step > 0u)
            {
                ok = DrawIconEx(hdc, x, y, hCursor, width, height, 0u, IntPtr.Zero, DI_NORMAL);
                hasNextFrame = false;
                return ok;
            }

            if (ok && path.EndsWith(".ani", StringComparison.OrdinalIgnoreCase))
            {
                IntPtr probe = DrawIconEx(hdc, x, y, hCursor, 1, 1, step + 1u, IntPtr.Zero, 0u) ? new IntPtr(1) : IntPtr.Zero;
                hasNextFrame = (probe != IntPtr.Zero);
            }
            return ok;
        }
        finally
        {
            if (hCursor != IntPtr.Zero)
            {
                DestroyCursor(hCursor);
            }
        }
    }
}
'@
    try {
        Add-Type -TypeDefinition $code -Language CSharp -ErrorAction Stop
        return $true
    } catch {
        Write-AIOCursorLog -LogLevel WARN -Message "Failed to compile AIOCursorPreviewNative: $($_.Exception.Message)"
        return $false
    }
}

function Get-AIOCursorPreviewBitmap {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$Size = 64,
        [int]$StepIndex = 0
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return [pscustomobject]@{ Bitmap = $null; HasNextFrame = $false; Rendered = $false }
    }

    if (-not (Initialize-AIOCursorPreviewNative)) {
        return [pscustomobject]@{ Bitmap = $null; HasNextFrame = $false; Rendered = $false }
    }

    $bmpSize = [Math]::Max(16, [Math]::Min(256, $Size))
    $bmp = $null
    $g = $null
    $hdc = [IntPtr]::Zero
    $rendered = $false
    $hasNext = $false

    try {
        $bmp = New-Object System.Drawing.Bitmap($bmpSize, $bmpSize, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.Clear([System.Drawing.Color]::Transparent)
        $hdc = $g.GetHdc()
        $rendered = [AIOCursorPreviewNative]::RenderCursor($Path, $hdc, 0, 0, $bmpSize, $bmpSize, $StepIndex, [ref]$hasNext)
    } catch {
        Write-AIOCursorLog -LogLevel WARN -Message "Preview render failed for '${Path}': $($_.Exception.Message)"
        $rendered = $false
    } finally {
        if ($null -ne $g -and $hdc -ne [IntPtr]::Zero) {
            try { $g.ReleaseHdc($hdc) } catch {}
        }
        if ($null -ne $g) {
            try { $g.Dispose() } catch {}
        }
    }

    if (-not $rendered -and $null -ne $bmp) {
        try { $bmp.Dispose() } catch {}
        $bmp = $null
    }

    return [pscustomobject]@{
        Bitmap       = $bmp
        HasNextFrame = [bool]$hasNext
        Rendered     = [bool]$rendered
    }
}

# ------------------------------------------------------------------------------
# Catalogo de roles de puntero y helpers puros de validacion/parsing
# ------------------------------------------------------------------------------

function Get-AIOCursorRoles {
    [CmdletBinding()]
    param()

    return @(
        [pscustomobject]@{ Index = 0;  RegName = 'Arrow';       I18nKey = 'cursores.role_Arrow';       DefaultAeroFile = 'aero_arrow.cur';   HeuristicPattern = '(?i)(normal|(?<!up[_\-\s]?)arrow|pointer|default|left_ptr(?!_watch)|(^|[_\-\s])select$)' }
        [pscustomobject]@{ Index = 1;  RegName = 'Help';        I18nKey = 'cursores.role_Help';        DefaultAeroFile = 'aero_helpsel.cur'; HeuristicPattern = '(?i)(help|question|helpsel)' }
        [pscustomobject]@{ Index = 2;  RegName = 'AppStarting'; I18nKey = 'cursores.role_AppStarting'; DefaultAeroFile = 'aero_working.ani'; HeuristicPattern = '(?i)(working|appstart|background|progress|wait_bg|left_ptr_watch|(^|[_\-\s])work($|[_\-\s\d]))' }
        [pscustomobject]@{ Index = 3;  RegName = 'Wait';        I18nKey = 'cursores.role_Wait';        DefaultAeroFile = 'aero_busy.ani';    HeuristicPattern = '(?i)(busy|wait(?!_bg)|loading|spinner|hourglass|(?<!left_ptr_)watch)' }
        [pscustomobject]@{ Index = 4;  RegName = 'Crosshair';   I18nKey = 'cursores.role_Crosshair';   DefaultAeroFile = '';                 HeuristicPattern = '(?i)(cross|precision|(^|[_\-\s])p_select)' }
        [pscustomobject]@{ Index = 5;  RegName = 'IBeam';       I18nKey = 'cursores.role_IBeam';       DefaultAeroFile = '';                 HeuristicPattern = '(?i)(ibeam|beam|text|txt|(^|[_\-\s])t_select)' }
        [pscustomobject]@{ Index = 6;  RegName = 'NWPen';       I18nKey = 'cursores.role_NWPen';       DefaultAeroFile = 'aero_pen.cur';     HeuristicPattern = '(?i)(handwrit|nwpen|pen|pencil|write|draft)' }
        [pscustomobject]@{ Index = 7;  RegName = 'No';          I18nKey = 'cursores.role_No';          DefaultAeroFile = 'aero_unavail.cur'; HeuristicPattern = '(?i)(unavail|unavaili|forbidden|denied|blocked|not[_\-\s]?allowed|(^|[_\-\s])no([_\-\s\.]|$))' }
        [pscustomobject]@{ Index = 8;  RegName = 'SizeNS';      I18nKey = 'cursores.role_SizeNS';      DefaultAeroFile = 'aero_ns.cur';      HeuristicPattern = '(?i)(sizens|vertical|verical|vert|size_?ver|resize[_\-\s]?v($|[_\-\s])|v_res|row[_\-\s]?resize|size4|(^|[_\-\s])(ns|sv)([_\-\s\.]|$))' }
        [pscustomobject]@{ Index = 9;  RegName = 'SizeWE';      I18nKey = 'cursores.role_SizeWE';      DefaultAeroFile = 'aero_ew.cur';      HeuristicPattern = '(?i)(sizewe|horizontal|horz|size_?hor|resize[_\-\s]?h($|[_\-\s])|h_res|col[_\-\s]?resize|size3|(^|[_\-\s])(we|ew|sh)([_\-\s\.]|$))' }
        [pscustomobject]@{ Index = 10; RegName = 'SizeNWSE';    I18nKey = 'cursores.role_SizeNWSE';    DefaultAeroFile = 'aero_nwse.cur';    HeuristicPattern = '(?i)(sizenwse|diagonal[_\-\s]?resize[_\-\s]?1|diagonal[_\-\s]?1|diag[_\-\s]?resize[_\-\s]?1|d_res1|dgn1|diagonal[_\-\s]?left|size_?fdiag|backslash|size2|nwse|(^|[_\-\s])(sdl|h1)([_\-\s\.]|$))' }
        [pscustomobject]@{ Index = 11; RegName = 'SizeNESW';    I18nKey = 'cursores.role_SizeNESW';    DefaultAeroFile = 'aero_nesw.cur';    HeuristicPattern = '(?i)(sizenesw|diagonal[_\-\s]?resize[_\-\s]?2|diagonal[_\-\s]?2|diag[_\-\s]?resize[_\-\s]?2|d_res2|dgn2|diagonal[_\-\s]?right|size_?bdiag|frontslash|slash|size1|nesw|(^|[_\-\s])(sdr|h2)([_\-\s\.]|$))' }
        [pscustomobject]@{ Index = 12; RegName = 'SizeAll';     I18nKey = 'cursores.role_SizeAll';     DefaultAeroFile = 'aero_move.cur';    HeuristicPattern = '(?i)(size[_\-\s]?all|sall|move|drag|pan)' }
        [pscustomobject]@{ Index = 13; RegName = 'UpArrow';     I18nKey = 'cursores.role_UpArrow';     DefaultAeroFile = 'aero_up.cur';      HeuristicPattern = '(?i)(up[_\-\s]?arrow|alternat|alter|alt[_\-\s]?sel|alt_s|(^|[_\-\s])(alt|up)([_\-\s\.]|$))' }
        [pscustomobject]@{ Index = 14; RegName = 'Hand';        I18nKey = 'cursores.role_Hand';        DefaultAeroFile = 'aero_link.cur';    HeuristicPattern = '(?i)(link|pointing[_\-\s]?hand|(^|[_\-\s])hand([_\-\s\.]|$))' }
        [pscustomobject]@{ Index = 15; RegName = 'Pin';         I18nKey = 'cursores.role_Pin';         DefaultAeroFile = 'aero_pin.cur';     HeuristicPattern = '(?i)(location|pin)' }
        [pscustomobject]@{ Index = 16; RegName = 'Person';      I18nKey = 'cursores.role_Person';      DefaultAeroFile = 'aero_person.cur';  HeuristicPattern = '(?i)(person|user)' }
    )
}

function Get-AIOWindowsDefaultAeroRoleMap {
    [CmdletBinding()]
    param()

    $map = [ordered]@{}
    foreach ($role in (Get-AIOCursorRoles)) {
        if (-not [string]::IsNullOrWhiteSpace($role.DefaultAeroFile)) {
            $map[$role.RegName] = ('%SystemRoot%\Cursors\' + $role.DefaultAeroFile)
        } else {
            $map[$role.RegName] = ''
        }
    }
    return $map
}

function Get-AIOCursorSafeFolderName {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Name = '')

    if ([string]::IsNullOrWhiteSpace($Name)) { return 'CustomCursors' }
    $clean = ($Name.Trim() -replace '[^a-zA-Z0-9 _\-]', '_')
    $clean = ($clean -replace '[ ]+', ' ')
    $clean = ($clean -replace '[_]+', '_')
    $clean = $clean.Trim(' ', '.', '_')
    if ([string]::IsNullOrWhiteSpace($clean)) { return 'CustomCursors' }
    if ($clean.Length -gt 64) { $clean = $clean.Substring(0, 64).Trim(' ', '.', '_') }
    if ([string]::IsNullOrWhiteSpace($clean)) { return 'CustomCursors' }
    $reserved = @('CON', 'PRN', 'AUX', 'NUL', 'COM1', 'COM2', 'COM3', 'COM4', 'COM5', 'COM6', 'COM7', 'COM8', 'COM9', 'LPT1', 'LPT2', 'LPT3', 'LPT4', 'LPT5', 'LPT6', 'LPT7', 'LPT8', 'LPT9')
    if ($reserved -contains $clean.ToUpperInvariant()) {
        $clean = "${clean}_Cursors"
    }
    return $clean
}

function Get-AIOCursorSafeFileName {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$FileName = '')

    if ([string]::IsNullOrWhiteSpace($FileName)) { return '' }
    $trimmed = $FileName.Trim()
    if ($trimmed.IndexOf([char]0) -ge 0) { return '' }
    if ($trimmed -match '[\\/]' -or $trimmed -eq '.' -or $trimmed -eq '..') { return '' }
    $leaf = [System.IO.Path]::GetFileName($trimmed)
    if ([string]::IsNullOrWhiteSpace($leaf)) { return '' }
    $invalidChars = [System.IO.Path]::GetInvalidFileNameChars()
    if ($leaf.IndexOfAny($invalidChars) -ge 0) { return '' }
    $ext = [System.IO.Path]::GetExtension($leaf).ToLowerInvariant()
    if ($ext -ne '.cur' -and $ext -ne '.ani') { return '' }
    return $leaf
}

function Test-AIOCursorBinaryFile {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return [pscustomobject]@{ IsValid = $false; Kind = ''; SizeBytes = 0L; Error = (Get-AIOCursorText -Key 'cursores.err_file_missing' -FormatArgs @($Path) -Fallback "File not found: $Path") }
    }

    $ext = [System.IO.Path]::GetExtension($Path).ToLowerInvariant()
    if ($ext -ne '.cur' -and $ext -ne '.ani') {
        return [pscustomobject]@{ IsValid = $false; Kind = ''; SizeBytes = 0L; Error = (Get-AIOCursorText -Key 'cursores.err_invalid_ext' -FormatArgs @($Path) -Fallback "Unsupported extension (expected .cur or .ani): $Path") }
    }

    $fi = $null
    try { $fi = Get-Item -LiteralPath $Path -ErrorAction Stop } catch {
        return [pscustomobject]@{ IsValid = $false; Kind = ''; SizeBytes = 0L; Error = $_.Exception.Message }
    }

    [long]$len = $fi.Length
    if ($len -lt 12 -or $len -gt 26214400) {
        return [pscustomobject]@{ IsValid = $false; Kind = ''; SizeBytes = $len; Error = (Get-AIOCursorText -Key 'cursores.err_invalid_size' -FormatArgs @($Path, $len) -Fallback "Invalid cursor file size ($len bytes): $Path") }
    }

    $header = New-Object byte[] 12
    $fs = $null
    $read = 0
    try {
        $fs = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $read = $fs.Read($header, 0, 12)
    } catch {
        return [pscustomobject]@{ IsValid = $false; Kind = ''; SizeBytes = $len; Error = $_.Exception.Message }
    } finally {
        if ($null -ne $fs) { try { $fs.Dispose() } catch {} }
    }

    if ($read -lt 12) {
        return [pscustomobject]@{ IsValid = $false; Kind = ''; SizeBytes = $len; Error = (Get-AIOCursorText -Key 'cursores.err_invalid_header' -FormatArgs @($Path) -Fallback "Truncated cursor header: $Path") }
    }

    if ($ext -eq '.cur') {
        $count = ([int]$header[4]) -bor ([int]$header[5] -shl 8)
        $isCur = ($header[0] -eq 0x00 -and $header[1] -eq 0x00 -and $header[2] -eq 0x02 -and $header[3] -eq 0x00 -and $count -ge 1)
        if ($isCur) {
            return [pscustomobject]@{ IsValid = $true; Kind = 'CUR'; SizeBytes = $len; Error = '' }
        }
        return [pscustomobject]@{ IsValid = $false; Kind = ''; SizeBytes = $len; Error = (Get-AIOCursorText -Key 'cursores.err_invalid_header' -FormatArgs @($Path) -Fallback "Invalid .cur binary header: $Path") }
    }

    $riff = [System.Text.Encoding]::ASCII.GetString($header, 0, 4)
    $acon = [System.Text.Encoding]::ASCII.GetString($header, 8, 4)
    if ($riff -eq 'RIFF' -and $acon -eq 'ACON') {
        return [pscustomobject]@{ IsValid = $true; Kind = 'ANI'; SizeBytes = $len; Error = '' }
    }
    return [pscustomobject]@{ IsValid = $false; Kind = ''; SizeBytes = $len; Error = (Get-AIOCursorText -Key 'cursores.err_invalid_header' -FormatArgs @($Path) -Fallback "Invalid .ani binary header: $Path") }
}

function ConvertFrom-AIOCursorSchemeString {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$SchemeValue = '')

    $roles = Get-AIOCursorRoles
    $map = [ordered]@{}
    foreach ($r in $roles) {
        $map[$r.RegName] = ''
    }

    if ([string]::IsNullOrWhiteSpace($SchemeValue)) {
        return $map
    }

    $parts = @($SchemeValue -split ',')
    if ($parts.Count -gt 0 -and $parts[$parts.Count - 1].Trim().StartsWith('@')) {
        if ($parts.Count -eq 1) {
            $parts = @()
        } else {
            $parts = @($parts[0..($parts.Count - 2)])
        }
    }

    for ($i = 0; $i -lt $roles.Count -and $i -lt $parts.Count; $i++) {
        $val = ([string]$parts[$i]).Trim().Trim('"')
        $map[$roles[$i].RegName] = $val
    }
    return $map
}

function ConvertTo-AIOCursorSchemeString {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][System.Collections.IDictionary]$RoleMap)

    $roles = Get-AIOCursorRoles
    $out = New-Object 'System.Collections.Generic.List[string]'
    foreach ($r in $roles) {
        $v = if ($RoleMap.Contains($r.RegName) -and $null -ne $RoleMap[$r.RegName]) {
            ([string]$RoleMap[$r.RegName]).Trim()
        } else {
            ''
        }
        [void]$out.Add($v)
    }
    return ($out.ToArray() -join ',')
}

function Resolve-AIOCursorPathToMount {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$CursorPath = '',
        [AllowEmptyString()][string]$MountDir = '',
        [switch]$PreferHost
    )

    if ([string]::IsNullOrWhiteSpace($CursorPath)) { return '' }
    $clean = $CursorPath.Trim().Trim('"')
    if ([string]::IsNullOrWhiteSpace($clean)) { return '' }

    $isSystemRelative = $false
    $relWin = ''
    if ($clean -match '(?i)^%(?:SystemRoot|WINDIR)%[\\/](.+)$') {
        $isSystemRelative = $true
        $relWin = $matches[1]
    } elseif ($clean -match '(?i)^[A-Za-z]:[\\/]Windows[\\/](.+)$') {
        $relWin = $matches[1]
    }

    if (-not [string]::IsNullOrWhiteSpace($relWin)) {
        if (-not $isSystemRelative -and $PreferHost -and (Test-Path -LiteralPath $clean -PathType Leaf)) {
            try { return [System.IO.Path]::GetFullPath($clean) } catch { return $clean }
        }
        if (-not [string]::IsNullOrWhiteSpace($MountDir)) {
            $normRel = $relWin.Replace('/', '\').TrimStart('\')
            $segments = @($normRel -split '\\')
            if ($segments -contains '..') { return '' }
            $mountWin = Join-Path -Path $MountDir -ChildPath 'Windows'
            $candidate = Join-Path -Path $mountWin -ChildPath $normRel
            try {
                $fullRoot = [System.IO.Path]::GetFullPath($mountWin).TrimEnd('\', '/') + '\'
                $fullCand = [System.IO.Path]::GetFullPath($candidate)
                if ($fullCand.StartsWith($fullRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
                    if ($isSystemRelative -or (Test-Path -LiteralPath $fullCand -PathType Leaf)) {
                        return $fullCand
                    }
                    if (Test-Path -LiteralPath $clean -PathType Leaf) {
                        return [System.IO.Path]::GetFullPath($clean)
                    }
                    return $fullCand
                }
            } catch {}
            return ''
        }
        $expanded = [Environment]::ExpandEnvironmentVariables($clean)
        if (Test-Path -LiteralPath $expanded -PathType Leaf) { return $expanded }
        return $clean
    }

    if (Test-Path -LiteralPath $clean -PathType Leaf) {
        try { return [System.IO.Path]::GetFullPath($clean) } catch { return $clean }
    }
    return ''
}

function Read-AIOCursorTextFileAuto {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)

    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        return [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3)
    }
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        return [System.Text.Encoding]::Unicode.GetString($bytes, 2, $bytes.Length - 2)
    }
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) {
        return [System.Text.Encoding]::BigEndianUnicode.GetString($bytes, 2, $bytes.Length - 2)
    }
    try {
        $strictUtf8 = New-Object System.Text.UTF8Encoding($false, $true)
        return $strictUtf8.GetString($bytes)
    } catch {
        return [System.Text.Encoding]::Default.GetString($bytes)
    }
}

function Remove-AIOCursorInfComment {
    param([string]$Line)
    if ([string]::IsNullOrEmpty($Line)) { return '' }
    $inQuotes = $false
    for ($i = 0; $i -lt $Line.Length; $i++) {
        $c = $Line[$i]
        if ($c -eq '"') {
            $inQuotes = -not $inQuotes
        } elseif ($c -eq ';' -and -not $inQuotes) {
            return $Line.Substring(0, $i).Trim()
        }
    }
    return $Line.Trim()
}

function Expand-AIOCursorInfVars {
    param(
        [AllowEmptyString()][string]$Value,
        [System.Collections.IDictionary]$Vars
    )

    if ([string]::IsNullOrEmpty($Value)) { return '' }
    $result = $Value
    for ($pass = 0; $pass -lt 4; $pass++) {
        $prev = $result
        $result = [regex]::Replace($result, '%([^%]+)%', {
            param($m)
            $varName = $m.Groups[1].Value
            if ($varName -eq '10') { return '%SystemRoot%' }
            if ($varName -eq '11') { return '%SystemRoot%\System32' }
            if ($varName -ieq 'SystemRoot' -or $varName -ieq 'WINDIR') { return '%SystemRoot%' }
            foreach ($k in $Vars.Keys) {
                if ([string]::Equals([string]$k, $varName, [System.StringComparison]::OrdinalIgnoreCase)) {
                    return [string]$Vars[$k]
                }
            }
            return $m.Value
        })
        if ($result -eq $prev) { break }
    }
    return $result
}

function Resolve-AIOCursorInfFilePath {
    param(
        [AllowEmptyString()][string]$RawPath,
        [Parameter(Mandatory = $true)][string]$BaseDir,
        [System.Collections.IDictionary]$Strings
    )

    if ([string]::IsNullOrWhiteSpace($RawPath)) { return '' }
    $expanded = (Expand-AIOCursorInfVars -Value $RawPath.Trim().Trim('"') -Vars $Strings).Trim()
    if ([string]::IsNullOrWhiteSpace($expanded)) { return '' }

    $isSysRootRef = $false
    $relSys = ''
    if ($expanded -match '(?i)^%SystemRoot%[\\/](.+)$') {
        $isSysRootRef = $true
        $relSys = $matches[1].Replace('/', '\').TrimStart('\')
        if (($relSys -split '\\') -contains '..') { return '' }
    }

    $leaf = [System.IO.Path]::GetFileName($(if ($isSysRootRef) { $relSys } else { $expanded }))
    $relFromDir = if ($isSysRootRef) {
        $relSys
    } else {
        ($expanded -replace '(?i)^[A-Za-z]:[\\/]', '').Replace('/', '\').TrimStart('\')
    }

    $baseFull = [System.IO.Path]::GetFullPath($BaseDir).TrimEnd('\', '/') + '\'
    $candidates = New-Object 'System.Collections.Generic.List[string]'
    if (-not [string]::IsNullOrWhiteSpace($relFromDir) -and -not (($relFromDir -split '\\') -contains '..')) {
        [void]$candidates.Add((Join-Path -Path $BaseDir -ChildPath $relFromDir))
        if ($relFromDir -match '(?i)^Cursors[\\/](.+)$') {
            [void]$candidates.Add((Join-Path -Path $BaseDir -ChildPath $matches[1]))
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($leaf)) {
        [void]$candidates.Add((Join-Path -Path $BaseDir -ChildPath $leaf))
    }

    foreach ($cand in $candidates) {
        try {
            $fullCand = [System.IO.Path]::GetFullPath($cand)
            if ($fullCand.StartsWith($baseFull, [System.StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $fullCand -PathType Leaf)) {
                return $fullCand
            }
        } catch {}
    }

    if (-not [string]::IsNullOrWhiteSpace($leaf)) {
        $found = Get-ChildItem -LiteralPath $BaseDir -Recurse -File -ErrorAction SilentlyContinue | Where-Object {
            [string]::Equals($_.Name, $leaf, [System.StringComparison]::OrdinalIgnoreCase)
        } | Select-Object -First 1
        if ($null -ne $found) {
            try {
                $fullFound = [System.IO.Path]::GetFullPath($found.FullName)
                if ($fullFound.StartsWith($baseFull, [System.StringComparison]::OrdinalIgnoreCase)) {
                    return $fullFound
                }
            } catch {}
        }
    }

    if ($isSysRootRef) {
        return ('%SystemRoot%\' + $relSys)
    }

    return ''
}

function ConvertFrom-AIOCursorInfFile {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$InfPath)

    $emptyRoles = [ordered]@{}
    foreach ($r in (Get-AIOCursorRoles)) { $emptyRoles[$r.RegName] = '' }

    if ([string]::IsNullOrWhiteSpace($InfPath) -or -not (Test-Path -LiteralPath $InfPath -PathType Leaf)) {
        return [pscustomobject]@{
            Success      = $false
            SchemeName   = ''
            SourceType   = 'INF'
            Roles        = $emptyRoles
            ValidCount   = 0
            InvalidFiles = @()
            Error        = (Get-AIOCursorText -Key 'cursores.err_file_missing' -FormatArgs @($InfPath) -Fallback "INF file not found: $InfPath")
        }
    }

    $infFull = [System.IO.Path]::GetFullPath($InfPath)
    $infDir = Split-Path -Path $infFull -Parent
    $rawText = ''
    try {
        $rawText = Read-AIOCursorTextFileAuto -Path $infFull
    } catch {
        return [pscustomobject]@{
            Success      = $false
            SchemeName   = ''
            SourceType   = 'INF'
            Roles        = $emptyRoles
            ValidCount   = 0
            InvalidFiles = @()
            Error        = $_.Exception.Message
        }
    }

    $sections = [ordered]@{}
    $currentSection = ''
    foreach ($rawLine in ($rawText -split '\r?\n')) {
        $clean = Remove-AIOCursorInfComment -Line $rawLine
        if ([string]::IsNullOrWhiteSpace($clean)) { continue }
        if ($clean -match '^\[([^\]]+)\]$') {
            $currentSection = $matches[1].Trim().ToLowerInvariant()
            if (-not $sections.Contains($currentSection)) {
                $sections[$currentSection] = New-Object 'System.Collections.Generic.List[string]'
            }
            continue
        }
        if (-not [string]::IsNullOrWhiteSpace($currentSection)) {
            [void]$sections[$currentSection].Add($clean)
        }
    }

    $strings = [ordered]@{}
    if ($sections.Contains('strings')) {
        foreach ($line in $sections['strings']) {
            if ($line -match '^([^=]+)=(.*)$') {
                $k = $matches[1].Trim()
                $v = $matches[2].Trim()
                if ($v.Length -ge 2 -and $v.StartsWith('"') -and $v.EndsWith('"')) {
                    $v = $v.Substring(1, $v.Length - 2)
                }
                if (-not [string]::IsNullOrWhiteSpace($k)) {
                    $strings[$k] = $v
                }
            }
        }
    }

    $schemeName = ''
    $rawSchemeValue = ''
    foreach ($secKey in $sections.Keys) {
        if ($secKey -eq 'strings') { continue }
        foreach ($line in $sections[$secKey]) {
            if ($line -match '(?i)Control Panel\\Cursors\\Schemes"?\s*,\s*([^,]+)\s*,\s*(?:0x[0-9a-f]+|\d+)?\s*,\s*(.+)$') {
                $candName = (Expand-AIOCursorInfVars -Value $matches[1].Trim().Trim('"') -Vars $strings).Trim()
                $candVal = $matches[2].Trim().Trim('"')
                if (-not [string]::IsNullOrWhiteSpace($candVal)) {
                    if ([string]::IsNullOrWhiteSpace($schemeName) -and -not [string]::IsNullOrWhiteSpace($candName)) {
                        $schemeName = $candName
                    }
                    if ([string]::IsNullOrWhiteSpace($rawSchemeValue)) {
                        $rawSchemeValue = $candVal
                    }
                    break
                }
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($rawSchemeValue)) { break }
    }

    if ([string]::IsNullOrWhiteSpace($schemeName)) {
        foreach ($k in $strings.Keys) {
            if ($k -ieq 'SCHEME_NAME') {
                $schemeName = ([string]$strings[$k]).Trim()
                break
            }
        }
    }
    if ([string]::IsNullOrWhiteSpace($schemeName)) {
        $schemeName = [System.IO.Path]::GetFileNameWithoutExtension($infFull)
    }

    $rawRoleMap = [ordered]@{}
    foreach ($r in (Get-AIOCursorRoles)) { $rawRoleMap[$r.RegName] = '' }

    if (-not [string]::IsNullOrWhiteSpace($rawSchemeValue)) {
        $expandedScheme = Expand-AIOCursorInfVars -Value $rawSchemeValue -Vars $strings
        $rawRoleMap = ConvertFrom-AIOCursorSchemeString -SchemeValue $expandedScheme
    } else {
        $stringKeyToRole = @{
            'pointer'      = 'Arrow'
            'normal'       = 'Arrow'
            'help'         = 'Help'
            'work'         = 'AppStarting'
            'working'      = 'AppStarting'
            'busy'         = 'Wait'
            'wait'         = 'Wait'
            'cross'        = 'Crosshair'
            'crosshair'    = 'Crosshair'
            'text'         = 'IBeam'
            'ibeam'        = 'IBeam'
            'hand'         = 'NWPen'
            'handwriting'  = 'NWPen'
            'unavailiable' = 'No'
            'unavailable'  = 'No'
            'no'           = 'No'
            'vert'         = 'SizeNS'
            'vertical'     = 'SizeNS'
            'horz'         = 'SizeWE'
            'horizontal'   = 'SizeWE'
            'dgn1'         = 'SizeNWSE'
            'dgn2'         = 'SizeNESW'
            'move'         = 'SizeAll'
            'alternate'    = 'UpArrow'
            'link'         = 'Hand'
            'pin'          = 'Pin'
            'location'     = 'Pin'
            'person'       = 'Person'
        }
        foreach ($k in $strings.Keys) {
            $kl = ([string]$k).ToLowerInvariant()
            if ($stringKeyToRole.ContainsKey($kl)) {
                $roleName = $stringKeyToRole[$kl]
                if ([string]::IsNullOrWhiteSpace($rawRoleMap[$roleName])) {
                    $rawRoleMap[$roleName] = [string]$strings[$k]
                }
            }
        }
    }

    $resolvedRoles = [ordered]@{}
    $invalidFiles = New-Object 'System.Collections.Generic.List[string]'
    $validCount = 0

    foreach ($r in (Get-AIOCursorRoles)) {
        $rn = $r.RegName
        $rawVal = [string]$rawRoleMap[$rn]
        if ([string]::IsNullOrWhiteSpace($rawVal)) {
            $resolvedRoles[$rn] = ''
            continue
        }

        $resPath = Resolve-AIOCursorInfFilePath -RawPath $rawVal -BaseDir $infDir -Strings $strings
        if ([string]::IsNullOrWhiteSpace($resPath)) {
            [void]$invalidFiles.Add("${rn}: $rawVal")
            $resolvedRoles[$rn] = ''
            continue
        }

        if ($resPath -match '(?i)^%SystemRoot%[\\/]') {
            $resolvedRoles[$rn] = $resPath
            $validCount++
            continue
        }

        $binCheck = Test-AIOCursorBinaryFile -Path $resPath
        if ($binCheck.IsValid) {
            $resolvedRoles[$rn] = $resPath
            $validCount++
        } else {
            [void]$invalidFiles.Add("${rn}: $($binCheck.Error)")
            $resolvedRoles[$rn] = ''
        }
    }

    return [pscustomobject]@{
        Success      = ($validCount -gt 0)
        SchemeName   = $schemeName
        SourceType   = 'INF'
        Roles        = $resolvedRoles
        ValidCount   = $validCount
        InvalidFiles = [string[]]$invalidFiles.ToArray()
        Error        = if ($validCount -gt 0) { '' } else { Get-AIOCursorText -Key 'cursores.err_no_valid_cursors' -Fallback 'No valid .cur/.ani cursor files were found in the pack.' }
    }
}

function Import-AIOCursorPackFromFolderHeuristics {
    param(
        [Parameter(Mandatory = $true)][string]$FolderPath,
        [switch]$TopDirectoryOnly
    )

    $roles = Get-AIOCursorRoles
    $roleMap = [ordered]@{}
    foreach ($r in $roles) { $roleMap[$r.RegName] = '' }

    $enumParams = @{ LiteralPath = $FolderPath; File = $true; ErrorAction = 'SilentlyContinue' }
    if (-not $TopDirectoryOnly) { $enumParams['Recurse'] = $true }
    $allFiles = @(Get-ChildItem @enumParams | Where-Object {
        $_.Extension -ieq '.cur' -or $_.Extension -ieq '.ani'
    } | Sort-Object -Property Name)

    $invalidFiles = New-Object 'System.Collections.Generic.List[string]'
    $validFiles = New-Object 'System.Collections.Generic.List[object]'
    foreach ($fi in $allFiles) {
        $check = Test-AIOCursorBinaryFile -Path $fi.FullName
        if ($check.IsValid) {
            [void]$validFiles.Add($fi)
        } else {
            [void]$invalidFiles.Add($fi.Name)
        }
    }

    $used = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($r in $roles) {
        foreach ($fi in $validFiles) {
            if ($used.Contains($fi.FullName)) { continue }
            $baseName = [System.IO.Path]::GetFileNameWithoutExtension($fi.Name)
            if ($baseName -match $r.HeuristicPattern) {
                $roleMap[$r.RegName] = $fi.FullName
                [void]$used.Add($fi.FullName)
                break
            }
        }
    }

    $validCount = 0
    foreach ($r in $roles) {
        if (-not [string]::IsNullOrWhiteSpace($roleMap[$r.RegName])) { $validCount++ }
    }

    if ($validCount -eq 0 -and $validFiles.Count -gt 0) {
        foreach ($fi in $validFiles) {
            if ($used.Contains($fi.FullName)) { continue }
            $baseName = ([System.IO.Path]::GetFileNameWithoutExtension($fi.Name)).Trim()
            if ($baseName -match '^(\d{1,2})$') {
                $slotNum = [int]$matches[1]
                if ($slotNum -ge 1 -and $slotNum -le $roles.Count) {
                    $targetRole = $roles[$slotNum - 1].RegName
                    if ([string]::IsNullOrWhiteSpace($roleMap[$targetRole])) {
                        $roleMap[$targetRole] = $fi.FullName
                        [void]$used.Add($fi.FullName)
                    }
                }
            }
        }
        foreach ($r in $roles) {
            if (-not [string]::IsNullOrWhiteSpace($roleMap[$r.RegName])) { $validCount++ }
        }
    }

    $schemeName = Split-Path -Path $FolderPath.TrimEnd('\', '/') -Leaf
    if ([string]::IsNullOrWhiteSpace($schemeName)) { $schemeName = 'CustomCursors' }

    return [pscustomobject]@{
        Success          = ($validCount -gt 0)
        SchemeName       = $schemeName
        SourceType       = 'Folder'
        Roles            = $roleMap
        ValidCount       = $validCount
        InvalidFiles     = [string[]]$invalidFiles.ToArray()
        SourceFolder     = $FolderPath
        ExtractedTempDir = ''
        Error            = if ($validCount -gt 0) { '' } else { Get-AIOCursorText -Key 'cursores.err_no_valid_cursors' -Fallback 'No valid .cur/.ani cursor files were found in the folder.' }
    }
}

function Get-AIOHostCursorSchemeIndex {
    [CmdletBinding()]
    param()

    $index = @{}
    $sources = @(
        @{ Base = [Microsoft.Win32.Registry]::CurrentUser; SubKey = 'Control Panel\Cursors\Schemes' },
        @{ Base = [Microsoft.Win32.Registry]::LocalMachine; SubKey = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Control Panel\Cursors\Schemes' }
    )
    foreach ($src in $sources) {
        $k = $null
        try {
            $k = $src.Base.OpenSubKey($src.SubKey, $false)
            if ($null -eq $k) { continue }
            foreach ($sn in ($k.GetValueNames() | Sort-Object)) {
                if ([string]::IsNullOrWhiteSpace($sn)) { continue }
                $sv = [string]$k.GetValue($sn, '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                if ([string]::IsNullOrWhiteSpace($sv)) { continue }
                $parsed = ConvertFrom-AIOCursorSchemeString -SchemeValue $sv
                $commonDir = ''
                $mixed = $false
                foreach ($pv in $parsed.Values) {
                    if ([string]::IsNullOrWhiteSpace($pv)) { continue }
                    $expanded = [Environment]::ExpandEnvironmentVariables(([string]$pv).Trim().Trim('"'))
                    $parent = ''
                    try { $parent = Split-Path -Path $expanded -Parent } catch { $parent = '' }
                    if ([string]::IsNullOrWhiteSpace($parent)) { $mixed = $true; break }
                    $normParent = $parent.TrimEnd('\', '/').ToLowerInvariant()
                    if ([string]::IsNullOrWhiteSpace($commonDir)) {
                        $commonDir = $normParent
                    } elseif ($commonDir -ne $normParent) {
                        $mixed = $true
                        break
                    }
                }
                if (-not $mixed -and -not [string]::IsNullOrWhiteSpace($commonDir)) {
                    if (-not $index.ContainsKey($commonDir)) {
                        $index[$commonDir] = New-Object 'System.Collections.Generic.List[object]'
                    }
                    $exists = $false
                    foreach ($it in $index[$commonDir]) {
                        if ([string]::Equals($it.SchemeName, $sn, [System.StringComparison]::OrdinalIgnoreCase)) {
                            $exists = $true
                            break
                        }
                    }
                    if (-not $exists) {
                        [void]$index[$commonDir].Add([pscustomobject]@{
                            SchemeName = $sn
                            RawRoles   = $parsed
                        })
                    }
                }
            }
        } catch {} finally {
            if ($null -ne $k) { try { $k.Dispose() } catch {} }
        }
    }
    return $index
}

function Resolve-AIOCursorPackFromHostSchemeIndex {
    param(
        [Parameter(Mandatory = $true)][string]$FolderPath,
        [Parameter(Mandatory = $true)][hashtable]$HostIndex
    )

    if ([string]::IsNullOrWhiteSpace($FolderPath) -or $HostIndex.Count -eq 0) { return $null }
    $folderFull = ''
    try { $folderFull = [System.IO.Path]::GetFullPath($FolderPath).TrimEnd('\', '/') } catch { return $null }
    $folderKey = $folderFull.ToLowerInvariant()
    if (-not $HostIndex.ContainsKey($folderKey)) { return $null }

    $folderPrefix = $folderFull + '\'
    $roles = Get-AIOCursorRoles
    foreach ($cand in $HostIndex[$folderKey]) {
        $resolved = [ordered]@{}
        $invalidFiles = New-Object 'System.Collections.Generic.List[string]'
        $validCount = 0
        foreach ($r in $roles) {
            $rn = $r.RegName
            $rawVal = if ($cand.RawRoles.Contains($rn)) { [string]$cand.RawRoles[$rn] } else { '' }
            if ([string]::IsNullOrWhiteSpace($rawVal)) {
                $resolved[$rn] = ''
                continue
            }
            $expanded = [Environment]::ExpandEnvironmentVariables($rawVal.Trim().Trim('"'))
            $fullPath = ''
            try { $fullPath = [System.IO.Path]::GetFullPath($expanded) } catch { $fullPath = '' }
            if (-not [string]::IsNullOrWhiteSpace($fullPath) -and $fullPath.StartsWith($folderPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                $check = Test-AIOCursorBinaryFile -Path $fullPath
                if ($check.IsValid) {
                    $resolved[$rn] = $fullPath
                    $validCount++
                } else {
                    [void]$invalidFiles.Add("${rn}: $($check.Error)")
                    $resolved[$rn] = ''
                }
            } else {
                $resolved[$rn] = ''
            }
        }
        if ($validCount -gt 0) {
            return [pscustomobject]@{
                Success      = $true
                SchemeName   = $cand.SchemeName
                SourceType   = 'HostScheme'
                Roles        = $resolved
                ValidCount   = $validCount
                InvalidFiles = [string[]]$invalidFiles.ToArray()
                SourceFolder = $folderFull
                Error        = ''
            }
        }
    }
    return $null
}

function Add-AIOCursorUniquePack {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$PacksList,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.HashSet[string]]$UsedNames,
        [Parameter(Mandatory = $true)][object]$Pack
    )

    $baseName = if (-not [string]::IsNullOrWhiteSpace([string]$Pack.SchemeName)) { ([string]$Pack.SchemeName).Trim() } else { 'CustomCursors' }
    $uniqueName = $baseName
    $suffix = 2
    while ($UsedNames.Contains($uniqueName)) {
        $uniqueName = "$baseName ($suffix)"
        $suffix++
    }
    [void]$UsedNames.Add($uniqueName)
    $Pack.SchemeName = $uniqueName
    [void]$PacksList.Add($Pack)
}

function Find-AIOCursorPacksInDirectory {
    param(
        [Parameter(Mandatory = $true)][string]$FolderPath,
        [string]$SourceType = 'Folder',
        [int]$Depth = 0,
        [int]$MaxDepth = 3,
        [AllowNull()][hashtable]$HostIndex = $null,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$PacksList,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$SkippedList,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.HashSet[string]]$UsedNames
    )

    $directInfs = @(Get-ChildItem -LiteralPath $FolderPath -Filter '*.inf' -File -ErrorAction SilentlyContinue | Sort-Object -Property Name)
    if ($directInfs.Count -gt 0) {
        foreach ($inf in $directInfs) {
            $infRes = ConvertFrom-AIOCursorInfFile -InfPath $inf.FullName
            if ($infRes.Success -and $infRes.ValidCount -gt 0) {
                $pack = [pscustomobject]@{
                    Success      = $true
                    SchemeName   = $infRes.SchemeName
                    SourceType   = $SourceType
                    Roles        = $infRes.Roles
                    ValidCount   = $infRes.ValidCount
                    InvalidFiles = $infRes.InvalidFiles
                    SourceFolder = $FolderPath
                    Error        = ''
                }
                Add-AIOCursorUniquePack -PacksList $PacksList -UsedNames $UsedNames -Pack $pack
            }
        }
        return
    }

    $directCurs = @(Get-ChildItem -LiteralPath $FolderPath -File -ErrorAction SilentlyContinue | Where-Object {
        $_.Extension -ieq '.cur' -or $_.Extension -ieq '.ani'
    })
    $subDirs = @(Get-ChildItem -LiteralPath $FolderPath -Directory -ErrorAction SilentlyContinue | Sort-Object -Property Name)

    $isCollection = $false
    if ($subDirs.Count -gt 0 -and $Depth -lt $MaxDepth) {
        if ($directCurs.Count -eq 0) {
            $isCollection = $true
        } elseif ($Depth -eq 0) {
            if ($FolderPath -match '(?i)\\Windows\\Cursors\\?$') {
                $isCollection = $true
            } else {
                $subWithAssets = 0
                foreach ($sd in $subDirs) {
                    $hasAsset = Get-ChildItem -LiteralPath $sd.FullName -Recurse -File -ErrorAction SilentlyContinue | Where-Object {
                        $_.Extension -ieq '.inf' -or $_.Extension -ieq '.cur' -or $_.Extension -ieq '.ani'
                    } | Select-Object -First 1
                    if ($null -ne $hasAsset) {
                        $subWithAssets++
                        if ($subWithAssets -ge 2) {
                            $isCollection = $true
                            break
                        }
                    }
                }
            }
        }
    }

    if ($isCollection) {
        foreach ($sd in $subDirs) {
            Find-AIOCursorPacksInDirectory `
                -FolderPath $sd.FullName `
                -SourceType $SourceType `
                -Depth ($Depth + 1) `
                -MaxDepth $MaxDepth `
                -HostIndex $HostIndex `
                -PacksList $PacksList `
                -SkippedList $SkippedList `
                -UsedNames $UsedNames
        }
        return
    }

    $resolvedHost = $null
    if ($null -ne $HostIndex) {
        $resolvedHost = Resolve-AIOCursorPackFromHostSchemeIndex -FolderPath $FolderPath -HostIndex $HostIndex
    }
    if ($null -ne $resolvedHost -and $resolvedHost.Success) {
        $resolvedHost.SourceType = $SourceType
        Add-AIOCursorUniquePack -PacksList $PacksList -UsedNames $UsedNames -Pack $resolvedHost
        return
    }

    $hRes = Import-AIOCursorPackFromFolderHeuristics -FolderPath $FolderPath -TopDirectoryOnly:($directCurs.Count -gt 0)
    if ($hRes.Success -and $hRes.ValidCount -gt 0) {
        $pack = [pscustomobject]@{
            Success      = $true
            SchemeName   = $hRes.SchemeName
            SourceType   = $SourceType
            Roles        = $hRes.Roles
            ValidCount   = $hRes.ValidCount
            InvalidFiles = $hRes.InvalidFiles
            SourceFolder = $FolderPath
            Error        = ''
        }
        Add-AIOCursorUniquePack -PacksList $PacksList -UsedNames $UsedNames -Pack $pack
    } else {
        $leaf = Split-Path -Path $FolderPath.TrimEnd('\', '/') -Leaf
        if (-not [string]::IsNullOrWhiteSpace($leaf)) {
            [void]$SkippedList.Add($leaf)
        }
    }
}

function Import-AIOCursorPacksFromSource {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [string]$TempRoot = '',
        [switch]$DisableHostSchemeLookup
    )

    $packsList = New-Object 'System.Collections.Generic.List[object]'
    $skippedList = New-Object 'System.Collections.Generic.List[string]'
    $usedNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    if ([string]::IsNullOrWhiteSpace($SourcePath) -or -not (Test-Path -LiteralPath $SourcePath)) {
        return [pscustomobject]@{
            Success          = $false
            Packs            = @()
            TotalPacks       = 0
            SkippedFolders   = @()
            ExtractedTempDir = ''
            Error            = (Get-AIOCursorText -Key 'cursores.err_file_missing' -FormatArgs @($SourcePath) -Fallback "Source path not found: $SourcePath")
        }
    }

    $fullSource = [System.IO.Path]::GetFullPath($SourcePath)
    if (Test-Path -LiteralPath $fullSource -PathType Leaf) {
        $ext = [System.IO.Path]::GetExtension($fullSource).ToLowerInvariant()
        if ($ext -eq '.inf') {
            $infRes = ConvertFrom-AIOCursorInfFile -InfPath $fullSource
            if ($infRes.Success -and $infRes.ValidCount -gt 0) {
                $pack = [pscustomobject]@{
                    Success      = $true
                    SchemeName   = $infRes.SchemeName
                    SourceType   = 'INF'
                    Roles        = $infRes.Roles
                    ValidCount   = $infRes.ValidCount
                    InvalidFiles = $infRes.InvalidFiles
                    SourceFolder = (Split-Path -Path $fullSource -Parent)
                    Error        = ''
                }
                Add-AIOCursorUniquePack -PacksList $packsList -UsedNames $usedNames -Pack $pack
            }
            return [pscustomobject]@{
                Success          = ($packsList.Count -gt 0)
                Packs            = @($packsList.ToArray())
                TotalPacks       = $packsList.Count
                SkippedFolders   = @()
                ExtractedTempDir = ''
                Error            = if ($packsList.Count -gt 0) { '' } else { $infRes.Error }
            }
        }

        if ($ext -eq '.zip') {
            $baseTemp = if (-not [string]::IsNullOrWhiteSpace($TempRoot)) { $TempRoot } else { [System.IO.Path]::GetTempPath() }
            if (-not (Test-Path -LiteralPath $baseTemp -PathType Container)) {
                New-Item -Path $baseTemp -ItemType Directory -Force -ErrorAction Stop | Out-Null
            }
            $extractDir = Join-Path -Path $baseTemp -ChildPath ('_AIO_CurZip_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
            $archive = $null
            $keepTemp = $false
            try {
                New-Item -Path $extractDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
                $destPrefix = [System.IO.Path]::GetFullPath($extractDir).TrimEnd('\', '/') + '\'

                Add-Type -AssemblyName System.IO.Compression -ErrorAction Stop
                Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop

                $archive = [System.IO.Compression.ZipFile]::OpenRead($fullSource)
                foreach ($entry in $archive.Entries) {
                    $entryName = $entry.FullName
                    if ([string]::IsNullOrWhiteSpace($entryName)) { continue }
                    if ($entryName.IndexOf([char]0) -ge 0) {
                        throw (Get-AIOCursorText -Key 'cursores.err_zip_traversal' -FormatArgs @($entryName) -Fallback "Unsafe ZIP entry rejected: $entryName")
                    }
                    $normalized = $entryName.Replace('/', '\')
                    if ([System.IO.Path]::IsPathRooted($normalized) -or (($normalized -split '\\') -contains '..')) {
                        throw (Get-AIOCursorText -Key 'cursores.err_zip_traversal' -FormatArgs @($entryName) -Fallback "Unsafe ZIP entry rejected: $entryName")
                    }
                    $targetPath = [System.IO.Path]::GetFullPath((Join-Path -Path $extractDir -ChildPath $normalized))
                    if (-not $targetPath.StartsWith($destPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                        throw (Get-AIOCursorText -Key 'cursores.err_zip_traversal' -FormatArgs @($entryName) -Fallback "Unsafe ZIP entry rejected: $entryName")
                    }
                    if ($entryName.EndsWith('/') -or $entryName.EndsWith('\')) {
                        if (-not (Test-Path -LiteralPath $targetPath -PathType Container)) {
                            New-Item -Path $targetPath -ItemType Directory -Force -ErrorAction Stop | Out-Null
                        }
                        continue
                    }
                    $targetParent = Split-Path -Path $targetPath -Parent
                    if (-not (Test-Path -LiteralPath $targetParent -PathType Container)) {
                        New-Item -Path $targetParent -ItemType Directory -Force -ErrorAction Stop | Out-Null
                    }
                    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $targetPath, $true)
                }

                $zipName = [System.IO.Path]::GetFileNameWithoutExtension($fullSource)
                Find-AIOCursorPacksInDirectory `
                    -FolderPath $extractDir `
                    -SourceType 'ZIP' `
                    -Depth 0 `
                    -MaxDepth 3 `
                    -HostIndex $null `
                    -PacksList $packsList `
                    -SkippedList $skippedList `
                    -UsedNames $usedNames

                if ($packsList.Count -eq 1 -and $packsList[0].SchemeName -match '^_AIO_CurZip_[0-9a-f]{8}$') {
                    $packsList[0].SchemeName = $zipName
                }

                $keepTemp = ($packsList.Count -gt 0)
                return [pscustomobject]@{
                    Success          = $keepTemp
                    Packs            = @($packsList.ToArray())
                    TotalPacks       = $packsList.Count
                    SkippedFolders   = [string[]]$skippedList.ToArray()
                    ExtractedTempDir = if ($keepTemp) { $extractDir } else { '' }
                    Error            = if ($keepTemp) { '' } else { Get-AIOCursorText -Key 'cursores.err_no_valid_cursors' -Fallback 'No valid .cur/.ani cursor files were found in the pack.' }
                }
            } catch {
                return [pscustomobject]@{
                    Success          = $false
                    Packs            = @()
                    TotalPacks       = 0
                    SkippedFolders   = @()
                    ExtractedTempDir = ''
                    Error            = $_.Exception.Message
                }
            } finally {
                if ($null -ne $archive) { try { $archive.Dispose() } catch {} }
                if (-not $keepTemp -and (Test-Path -LiteralPath $extractDir)) {
                    Remove-Item -LiteralPath $extractDir -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        return [pscustomobject]@{
            Success          = $false
            Packs            = @()
            TotalPacks       = 0
            SkippedFolders   = @()
            ExtractedTempDir = ''
            Error            = (Get-AIOCursorText -Key 'cursores.err_unsupported_pack' -FormatArgs @($ext) -Fallback "Unsupported pack format: $ext")
        }
    }

    $hostIndex = if ($DisableHostSchemeLookup) { $null } else { Get-AIOHostCursorSchemeIndex }
    Find-AIOCursorPacksInDirectory `
        -FolderPath $fullSource `
        -SourceType 'Folder' `
        -Depth 0 `
        -MaxDepth 3 `
        -HostIndex $hostIndex `
        -PacksList $packsList `
        -SkippedList $skippedList `
        -UsedNames $usedNames

    $ok = ($packsList.Count -gt 0)
    return [pscustomobject]@{
        Success          = $ok
        Packs            = @($packsList.ToArray())
        TotalPacks       = $packsList.Count
        SkippedFolders   = [string[]]$skippedList.ToArray()
        ExtractedTempDir = ''
        Error            = if ($ok) { '' } else { Get-AIOCursorText -Key 'cursores.err_no_valid_cursors' -Fallback 'No valid .cur/.ani cursor files were found in the folder.' }
    }
}

function Import-AIOCursorPackFromSource {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [string]$TempRoot = ''
    )

    $emptyRoles = [ordered]@{}
    foreach ($r in (Get-AIOCursorRoles)) { $emptyRoles[$r.RegName] = '' }

    $multi = Import-AIOCursorPacksFromSource -SourcePath $SourcePath -TempRoot $TempRoot
    if (-not $multi.Success -or $multi.TotalPacks -eq 0) {
        return [pscustomobject]@{
            Success          = $false
            SchemeName       = ''
            SourceType       = ''
            Roles            = $emptyRoles
            ValidCount       = 0
            InvalidFiles     = @()
            ExtractedTempDir = ''
            Error            = $multi.Error
        }
    }

    $first = $multi.Packs[0]
    return [pscustomobject]@{
        Success          = $true
        SchemeName       = $first.SchemeName
        SourceType       = $first.SourceType
        Roles            = $first.Roles
        ValidCount       = $first.ValidCount
        InvalidFiles     = $first.InvalidFiles
        ExtractedTempDir = $multi.ExtractedTempDir
        Error            = ''
    }
}

# ------------------------------------------------------------------------------
# Helpers de registro (soportan colmenas offline reales o raiz HKCU de prueba)
# ------------------------------------------------------------------------------

function Get-AIOCursorBaseRegistryKey {
    param([string]$RegistryRoot = 'HKLM')
    if ([string]::Equals($RegistryRoot, 'HKCU', [System.StringComparison]::OrdinalIgnoreCase)) {
        return [Microsoft.Win32.Registry]::CurrentUser
    }
    return [Microsoft.Win32.Registry]::LocalMachine
}

function Test-AIOCursorUseCoreOfflineHelper {
    param(
        [string]$RegistryRoot = 'HKLM',
        [string]$SubKey = ''
    )
    if (-not [string]::Equals($RegistryRoot, 'HKLM', [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
    if ($SubKey -notmatch '^(?i)Offline(Software|User|DefaultUser)(\\|$)') { return $false }
    return ($null -ne (Get-Command -Name 'Set-AIOOfflineRegistryValues' -ErrorAction SilentlyContinue))
}

function Set-AIOCursorRegistryValues {
    param(
        [Parameter(Mandatory = $true)][string]$RegistryRoot,
        [Parameter(Mandatory = $true)][string]$SubKey,
        [Parameter(Mandatory = $true)][hashtable]$Values
    )

    if (Test-AIOCursorUseCoreOfflineHelper -RegistryRoot $RegistryRoot -SubKey $SubKey) {
        Set-AIOOfflineRegistryValues -SubPath $SubKey -Values $Values
        return
    }

    $base = Get-AIOCursorBaseRegistryKey -RegistryRoot $RegistryRoot
    $key = $null
    try {
        $key = $base.CreateSubKey($SubKey)
        if ($null -eq $key) {
            throw "Failed to open or create registry key: $RegistryRoot\$SubKey"
        }
        foreach ($kv in $Values.GetEnumerator()) {
            $name = [string]$kv.Key
            $entry = $kv.Value
            $val = $entry
            $kind = [Microsoft.Win32.RegistryValueKind]::String
            if ($entry -is [hashtable] -and $entry.ContainsKey('Value')) {
                $val = $entry['Value']
                if ($entry.ContainsKey('Type') -and $null -ne $entry['Type']) {
                    $kind = if ($entry['Type'] -is [Microsoft.Win32.RegistryValueKind]) {
                        $entry['Type']
                    } else {
                        [Microsoft.Win32.RegistryValueKind]::([string]$entry['Type'])
                    }
                }
            }
            if ($kind -eq [Microsoft.Win32.RegistryValueKind]::DWord) {
                $val = [int32]$val
            } elseif ($kind -eq [Microsoft.Win32.RegistryValueKind]::Binary) {
                $val = [byte[]]$val
            } else {
                $val = if ($null -eq $val) { '' } else { [string]$val }
            }
            $key.SetValue($name, $val, $kind)
        }
    } finally {
        if ($null -ne $key) { try { $key.Dispose() } catch {} }
    }
}

function Remove-AIOCursorRegistryValueSafe {
    param(
        [Parameter(Mandatory = $true)][string]$RegistryRoot,
        [Parameter(Mandatory = $true)][string]$SubKey,
        [Parameter(Mandatory = $true)][string]$ValueName
    )

    $base = Get-AIOCursorBaseRegistryKey -RegistryRoot $RegistryRoot
    $key = $null
    try {
        if (Test-AIOCursorUseCoreOfflineHelper -RegistryRoot $RegistryRoot -SubKey $SubKey) {
            if ($null -ne (Get-Command -Name 'Open-AIOOfflineRegistryKey' -ErrorAction SilentlyContinue)) {
                $key = Open-AIOOfflineRegistryKey -SubPath $SubKey
                if ($null -ne $key) {
                    $key.DeleteValue($ValueName, $false)
                }
                return
            }
        }
        $key = $base.OpenSubKey($SubKey, $true)
        if ($null -ne $key) {
            $key.DeleteValue($ValueName, $false)
        }
    } catch {} finally {
        if ($null -ne $key) { try { $key.Dispose() } catch {} }
        if (Test-AIOCursorUseCoreOfflineHelper -RegistryRoot $RegistryRoot -SubKey $SubKey) {
            if ($null -ne (Get-Command -Name 'Restore-KeyOwner' -ErrorAction SilentlyContinue)) {
                try { Restore-KeyOwner -KeyPath "HKLM:\$SubKey" } catch {}
            }
        }
    }
}

function Test-AIOCursorHiveAvailable {
    param(
        [string]$RegistryRoot = 'HKLM',
        [string]$SubKey = ''
    )
    if ([string]::IsNullOrWhiteSpace($SubKey)) { return $false }
    $topHive = ($SubKey -split '\\')[0]
    $base = Get-AIOCursorBaseRegistryKey -RegistryRoot $RegistryRoot
    $k = $null
    try {
        $k = $base.OpenSubKey($topHive, $false)
        return ($null -ne $k)
    } catch {
        return $false
    } finally {
        if ($null -ne $k) { try { $k.Dispose() } catch {} }
    }
}

# ------------------------------------------------------------------------------
# Estado offline, aplicacion y eliminacion de esquemas de cursor
# ------------------------------------------------------------------------------

function Get-AIOOfflineCursorState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$MountDir,
        [string]$RegistryRoot = 'HKLM',
        [string]$SoftwareSubKey = 'OfflineSoftware\Microsoft\Windows\CurrentVersion\Control Panel\Cursors',
        [string]$UserSubKey = 'OfflineUser\Control Panel\Cursors',
        [string]$DefaultUserSubKey = 'OfflineDefaultUser\Control Panel\Cursors',
        [string]$UserDesktopSubKey = 'OfflineUser\Control Panel\Desktop'
    )

    $base = Get-AIOCursorBaseRegistryKey -RegistryRoot $RegistryRoot
    $rolesList = Get-AIOCursorRoles
    $activeRoles = [ordered]@{}
    foreach ($r in $rolesList) { $activeRoles[$r.RegName] = '' }

    $activeScheme = ''
    $schemeSource = 0
    $cursorBaseSize = 32
    $pointerShadow = $false
    $systemSchemes = [ordered]@{}
    $userSchemes = [ordered]@{}
    $customFolders = @()

    $kUser = $null
    try {
        $kUser = $base.OpenSubKey($UserSubKey, $false)
        if ($null -ne $kUser) {
            $activeScheme = [string]$kUser.GetValue('', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $rawSrc = $kUser.GetValue('Scheme Source', 0)
            if ($null -ne $rawSrc) { $schemeSource = [int]$rawSrc }
            $rawSz = $kUser.GetValue('CursorBaseSize', 32)
            if ($null -ne $rawSz -and [int]$rawSz -ge 16) { $cursorBaseSize = [int]$rawSz }
            foreach ($r in $rolesList) {
                $v = $kUser.GetValue($r.RegName, '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                $activeRoles[$r.RegName] = if ($null -ne $v) { [string]$v } else { '' }
            }
        }
    } catch {} finally {
        if ($null -ne $kUser) { try { $kUser.Dispose() } catch {} }
    }

    $kDesk = $null
    try {
        $kDesk = $base.OpenSubKey($UserDesktopSubKey, $false)
        if ($null -ne $kDesk) {
            $upm = $kDesk.GetValue('UserPreferencesMask', $null)
            if ($upm -is [byte[]] -and $upm.Length -ge 2) {
                $pointerShadow = (($upm[1] -band 0x20) -ne 0)
            }
        }
    } catch {} finally {
        if ($null -ne $kDesk) { try { $kDesk.Dispose() } catch {} }
    }

    $kSysSchemes = $null
    try {
        $kSysSchemes = $base.OpenSubKey("$SoftwareSubKey\Schemes", $false)
        if ($null -ne $kSysSchemes) {
            foreach ($sn in ($kSysSchemes.GetValueNames() | Sort-Object)) {
                $sv = [string]$kSysSchemes.GetValue($sn, '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                $systemSchemes[$sn] = $sv
            }
        }
    } catch {} finally {
        if ($null -ne $kSysSchemes) { try { $kSysSchemes.Dispose() } catch {} }
    }

    $kUserSchemes = $null
    try {
        $kUserSchemes = $base.OpenSubKey("$UserSubKey\Schemes", $false)
        if ($null -ne $kUserSchemes) {
            foreach ($sn in ($kUserSchemes.GetValueNames() | Sort-Object)) {
                $sv = [string]$kUserSchemes.GetValue($sn, '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                $userSchemes[$sn] = $sv
            }
        }
    } catch {} finally {
        if ($null -ne $kUserSchemes) { try { $kUserSchemes.Dispose() } catch {} }
    }

    if (-not [string]::IsNullOrWhiteSpace($MountDir)) {
        $curRoot = Join-Path -Path $MountDir -ChildPath 'Windows\Cursors'
        if (Test-Path -LiteralPath $curRoot -PathType Container) {
            $customFolders = @(Get-ChildItem -LiteralPath $curRoot -Directory -ErrorAction SilentlyContinue | Sort-Object -Property Name | ForEach-Object { $_.Name })
        }
    }

    return [pscustomobject]@{
        ActiveScheme        = $activeScheme
        SchemeSource        = $schemeSource
        CursorBaseSize      = $cursorBaseSize
        PointerShadow       = $pointerShadow
        ActiveRoles         = $activeRoles
        SystemSchemes       = $systemSchemes
        UserSchemes         = $userSchemes
        CustomFolders       = $customFolders
        DefaultHiveMounted  = (Test-AIOCursorHiveAvailable -RegistryRoot $RegistryRoot -SubKey $DefaultUserSubKey)
    }
}

function Update-AIOCursorThemeFiles {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$MountDir,
        [AllowEmptyString()][string]$SchemeName = '',
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$RoleMap
    )

    $updated = New-Object 'System.Collections.Generic.List[string]'
    if ([string]::IsNullOrWhiteSpace($MountDir)) { return [string[]]$updated.ToArray() }

    $themeCandidates = @(
        (Join-Path -Path $MountDir -ChildPath 'Windows\Resources\Themes\oem.theme'),
        (Join-Path -Path $MountDir -ChildPath 'Users\Default\AppData\Local\Microsoft\Windows\Themes\oem.theme')
    )

    $roleOrder = @('AppStarting','Arrow','Crosshair','Hand','Help','IBeam','No','NWPen','Person','Pin','SizeAll','SizeNESW','SizeNS','SizeNWSE','SizeWE','UpArrow','Wait')
    $sbCur = New-Object System.Text.StringBuilder
    [void]$sbCur.Append("[Control Panel\Cursors]`r`n")
    foreach ($rn in $roleOrder) {
        $cv = if ($RoleMap.Contains($rn) -and $null -ne $RoleMap[$rn]) { [string]$RoleMap[$rn] } else { '' }
        [void]$sbCur.Append("$rn=$cv`r`n")
    }
    $defName = if (-not [string]::IsNullOrWhiteSpace($SchemeName)) { $SchemeName.Trim() } else { 'CustomCursors' }
    [void]$sbCur.Append("DefaultValue=$defName`r`n")
    $cursorsSection = $sbCur.ToString()

    foreach ($tp in $themeCandidates) {
        if (-not (Test-Path -LiteralPath $tp -PathType Leaf)) { continue }
        try {
            $rawBytes = [System.IO.File]::ReadAllBytes($tp)
            $content = if ($rawBytes.Length -ge 2 -and $rawBytes[0] -eq 0xFF -and $rawBytes[1] -eq 0xFE) {
                [System.Text.Encoding]::Unicode.GetString($rawBytes, 2, $rawBytes.Length - 2)
            } elseif ($rawBytes.Length -ge 3 -and $rawBytes[0] -eq 0xEF -and $rawBytes[1] -eq 0xBB -and $rawBytes[2] -eq 0xBF) {
                [System.Text.Encoding]::UTF8.GetString($rawBytes, 3, $rawBytes.Length - 3)
            } else {
                [System.Text.Encoding]::UTF8.GetString($rawBytes)
            }
            $norm = ($content -replace "`r`n", "`n" -replace "`r", "`n") -replace "`n", "`r`n"

            if ($norm -match '(?im)^\[Control Panel\\Cursors\]\r?\n') {
                $newContent = [regex]::Replace(
                    $norm,
                    '(?ims)^\[Control Panel\\Cursors\].*?(?=^\[|\z)',
                    [System.Text.RegularExpressions.MatchEvaluator]{ param($m) ($cursorsSection + "`r`n") },
                    1
                )
            } elseif ($norm -match '(?im)^\[Control Panel\\Desktop\]\r?\n') {
                $newContent = [regex]::Replace(
                    $norm,
                    '(?im)^\[Control Panel\\Desktop\]',
                    [System.Text.RegularExpressions.MatchEvaluator]{ param($m) ($cursorsSection + "`r`n" + $m.Value) },
                    1
                )
            } else {
                $trimmed = $norm.TrimEnd("`r", "`n")
                $newContent = $trimmed + "`r`n`r`n" + $cursorsSection
            }

            $outEnc = [System.Text.Encoding]::ASCII
            foreach ($ch in $newContent.ToCharArray()) {
                if ([int]$ch -gt 127) {
                    $outEnc = [System.Text.Encoding]::Unicode
                    break
                }
            }
            [System.IO.File]::WriteAllText($tp, $newContent, $outEnc)
            [void]$updated.Add($tp)
        } catch {
            Write-AIOCursorLog -LogLevel WARN -Message "Failed to update oem.theme '$tp': $($_.Exception.Message)"
        }
    }

    return [string[]]$updated.ToArray()
}

function Invoke-AIOApplyOfflineCursors {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$MountDir,
        [AllowEmptyString()][string]$SchemeName = '',
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$RoleMap,
        [int]$CursorBaseSize = 0,
        [ValidateSet('Unchanged', 'Enabled', 'Disabled')][string]$PointerShadow = 'Unchanged',
        [bool]$RegisterScheme = $true,
        [bool]$ActivateScheme = $true,
        [bool]$ApplyToLogonScreen = $true,
        [string]$RegistryRoot = 'HKLM',
        [string]$SoftwareSubKey = 'OfflineSoftware\Microsoft\Windows\CurrentVersion\Control Panel\Cursors',
        [string]$UserSubKey = 'OfflineUser\Control Panel\Cursors',
        [string]$DefaultUserSubKey = 'OfflineDefaultUser\Control Panel\Cursors',
        [string]$UserDesktopSubKey = 'OfflineUser\Control Panel\Desktop'
    )

    if ([string]::IsNullOrWhiteSpace($MountDir) -or -not (Test-Path -LiteralPath $MountDir -PathType Container)) {
        return [pscustomobject]@{
            Success              = $false
            SchemeName           = $SchemeName
            TargetFolder         = ''
            CopiedFiles          = @()
            AppliedRoles         = [ordered]@{}
            RegisteredSystem     = $false
            ActivatedDefaultUser = $false
            AppliedLogonScreen   = $false
            Error                = (Get-AIOCursorText -Key 'cursores.err_mount_invalid' -FormatArgs @($MountDir) -Fallback "Invalid mount directory: $MountDir")
        }
    }

    $effectiveName = if (-not [string]::IsNullOrWhiteSpace($SchemeName)) { $SchemeName.Trim() } else { 'CustomCursors' }
    $safeFolderName = Get-AIOCursorSafeFolderName -Name $effectiveName
    $winCursorsRoot = Join-Path -Path $MountDir -ChildPath 'Windows\Cursors'
    $targetFolder = Join-Path -Path $winCursorsRoot -ChildPath $safeFolderName
    $fullWinCursorsRoot = [System.IO.Path]::GetFullPath($winCursorsRoot).TrimEnd('\', '/') + '\'

    $rolesList = Get-AIOCursorRoles
    $finalRoles = [ordered]@{}
    $copiedFiles = New-Object 'System.Collections.Generic.List[string]'
    $copiedMap = @{}
    $folderCreated = $false

    try {
        foreach ($r in $rolesList) {
            $rn = $r.RegName
            $rawVal = if ($RoleMap.Contains($rn) -and $null -ne $RoleMap[$rn]) { ([string]$RoleMap[$rn]).Trim().Trim('"') } else { '' }
            if ([string]::IsNullOrWhiteSpace($rawVal)) {
                $finalRoles[$rn] = ''
                continue
            }

            if ($rawVal -match '(?i)^%(?:SystemRoot|WINDIR)%[\\/](.+)$') {
                $relSys = $matches[1].Replace('/', '\').TrimStart('\')
                if (($relSys -split '\\') -contains '..') {
                    throw (Get-AIOCursorText -Key 'cursores.err_invalid_path' -FormatArgs @($rawVal) -Fallback "Invalid cursor path: $rawVal")
                }
                $finalRoles[$rn] = '%SystemRoot%\' + $relSys
                continue
            }

            $srcFull = [System.IO.Path]::GetFullPath($rawVal)
            if ($srcFull.StartsWith($fullWinCursorsRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
                $relUnderWin = $srcFull.Substring(([System.IO.Path]::GetFullPath((Join-Path -Path $MountDir -ChildPath 'Windows')).TrimEnd('\', '/') + '\').Length)
                $finalRoles[$rn] = '%SystemRoot%\' + $relUnderWin.Replace('/', '\')
                continue
            }

            $binCheck = Test-AIOCursorBinaryFile -Path $srcFull
            if (-not $binCheck.IsValid) {
                throw $binCheck.Error
            }

            $safeFile = Get-AIOCursorSafeFileName -FileName ([System.IO.Path]::GetFileName($srcFull))
            if ([string]::IsNullOrWhiteSpace($safeFile)) {
                throw (Get-AIOCursorText -Key 'cursores.err_invalid_ext' -FormatArgs @($srcFull) -Fallback "Invalid cursor filename: $srcFull")
            }

            if (-not $folderCreated) {
                if (-not (Test-Path -LiteralPath $targetFolder -PathType Container)) {
                    New-Item -Path $targetFolder -ItemType Directory -Force -ErrorAction Stop | Out-Null
                }
                $folderCreated = $true
            }

            $dstPath = Join-Path -Path $targetFolder -ChildPath $safeFile
            if (-not $copiedMap.ContainsKey($srcFull.ToLowerInvariant())) {
                if (-not [string]::Equals($srcFull, [System.IO.Path]::GetFullPath($dstPath), [System.StringComparison]::OrdinalIgnoreCase)) {
                    Copy-Item -LiteralPath $srcFull -Destination $dstPath -Force -ErrorAction Stop
                }
                $copiedMap[$srcFull.ToLowerInvariant()] = $dstPath
                [void]$copiedFiles.Add($dstPath)
            }

            $finalRoles[$rn] = '%SystemRoot%\Cursors\' + $safeFolderName + '\' + $safeFile
        }

        $schemeString = ConvertTo-AIOCursorSchemeString -RoleMap $finalRoles
        $registeredSystem = $false
        $activatedDefaultUser = $false
        $appliedLogonScreen = $false

        if ($RegisterScheme -and -not [string]::IsNullOrWhiteSpace($SchemeName)) {
            $schemeHash = @{
                $effectiveName = @{ Value = $schemeString; Type = 'ExpandString' }
            }
            if (Test-AIOCursorHiveAvailable -RegistryRoot $RegistryRoot -SubKey $SoftwareSubKey) {
                Set-AIOCursorRegistryValues -RegistryRoot $RegistryRoot -SubKey "$SoftwareSubKey\Schemes" -Values $schemeHash
                $registeredSystem = $true
            }
            if (Test-AIOCursorHiveAvailable -RegistryRoot $RegistryRoot -SubKey $UserSubKey) {
                Set-AIOCursorRegistryValues -RegistryRoot $RegistryRoot -SubKey "$UserSubKey\Schemes" -Values $schemeHash
            }
        }

        $cursorValues = @{
            '' = @{ Value = $(if ([string]::IsNullOrWhiteSpace($SchemeName)) { '' } else { $effectiveName }); Type = 'String' }
            'Scheme Source' = @{ Value = $(if ([string]::IsNullOrWhiteSpace($SchemeName)) { 0 } elseif ($registeredSystem) { 2 } else { 1 }); Type = 'DWord' }
        }
        if ($CursorBaseSize -ge 32 -and $CursorBaseSize -le 256) {
            $cursorValues['CursorBaseSize'] = @{ Value = [int]$CursorBaseSize; Type = 'DWord' }
        }
        foreach ($r in $rolesList) {
            $cursorValues[$r.RegName] = @{ Value = [string]$finalRoles[$r.RegName]; Type = 'ExpandString' }
        }

        if ($ActivateScheme -and (Test-AIOCursorHiveAvailable -RegistryRoot $RegistryRoot -SubKey $UserSubKey)) {
            Set-AIOCursorRegistryValues -RegistryRoot $RegistryRoot -SubKey $UserSubKey -Values $cursorValues
            $activatedDefaultUser = $true
        } elseif ($CursorBaseSize -ge 32 -and $CursorBaseSize -le 256 -and (Test-AIOCursorHiveAvailable -RegistryRoot $RegistryRoot -SubKey $UserSubKey)) {
            Set-AIOCursorRegistryValues -RegistryRoot $RegistryRoot -SubKey $UserSubKey -Values @{
                'CursorBaseSize' = @{ Value = [int]$CursorBaseSize; Type = 'DWord' }
            }
        }

        if ($PointerShadow -ne 'Unchanged' -and (Test-AIOCursorHiveAvailable -RegistryRoot $RegistryRoot -SubKey $UserDesktopSubKey)) {
            $base = Get-AIOCursorBaseRegistryKey -RegistryRoot $RegistryRoot
            [byte[]]$mask = @(0x9E, 0x3E, 0x07, 0x80, 0x12, 0x00, 0x00, 0x00)
            $kRead = $null
            try {
                $kRead = $base.OpenSubKey($UserDesktopSubKey, $false)
                if ($null -ne $kRead) {
                    $existingMask = $kRead.GetValue('UserPreferencesMask', $null)
                    if ($existingMask -is [byte[]] -and $existingMask.Length -ge 2) {
                        $mask = [byte[]]$existingMask.Clone()
                    }
                }
            } catch {} finally {
                if ($null -ne $kRead) { try { $kRead.Dispose() } catch {} }
            }

            if ($PointerShadow -eq 'Enabled') {
                $mask[1] = [byte]($mask[1] -bor 0x20)
            } else {
                $mask[1] = [byte]($mask[1] -band 0xDF)
            }
            Set-AIOCursorRegistryValues -RegistryRoot $RegistryRoot -SubKey $UserDesktopSubKey -Values @{
                'UserPreferencesMask' = @{ Value = $mask; Type = 'Binary' }
            }
        }

        if ($ActivateScheme -and $ApplyToLogonScreen -and (Test-AIOCursorHiveAvailable -RegistryRoot $RegistryRoot -SubKey $DefaultUserSubKey)) {
            Set-AIOCursorRegistryValues -RegistryRoot $RegistryRoot -SubKey $DefaultUserSubKey -Values $cursorValues
            $appliedLogonScreen = $true
        }

        $updatedThemeFiles = @()
        if ($ActivateScheme) {
            $updatedThemeFiles = @(Update-AIOCursorThemeFiles -MountDir $MountDir -SchemeName $effectiveName -RoleMap $finalRoles)
        }

        Write-AIOCursorLog -LogLevel ACTION -Message "Applied cursors scheme='$effectiveName' copied=$($copiedFiles.Count) regSys=$registeredSystem defaultUser=$activatedDefaultUser logon=$appliedLogonScreen themes=$($updatedThemeFiles.Count) size=$CursorBaseSize shadow=$PointerShadow"

        return [pscustomobject]@{
            Success              = $true
            SchemeName           = $effectiveName
            TargetFolder         = if ($folderCreated) { $targetFolder } else { '' }
            CopiedFiles          = [string[]]$copiedFiles.ToArray()
            AppliedRoles         = $finalRoles
            RegisteredSystem     = $registeredSystem
            ActivatedDefaultUser = $activatedDefaultUser
            AppliedLogonScreen   = $appliedLogonScreen
            UpdatedThemeFiles    = [string[]]$updatedThemeFiles
            Error                = ''
        }
    } catch {
        Write-AIOCursorLog -LogLevel ERROR -Message "Apply failed: $($_.Exception.Message)"
        return [pscustomobject]@{
            Success              = $false
            SchemeName           = $effectiveName
            TargetFolder         = ''
            CopiedFiles          = [string[]]$copiedFiles.ToArray()
            AppliedRoles         = $finalRoles
            RegisteredSystem     = $false
            ActivatedDefaultUser = $false
            AppliedLogonScreen   = $false
            Error                = $_.Exception.Message
        }
    }
}

function Remove-AIOOfflineCursorScheme {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$MountDir,
        [Parameter(Mandatory = $true)][string]$SchemeName,
        [switch]$RemoveFiles,
        [string]$SchemeFolder = '',
        [string]$RegistryRoot = 'HKLM',
        [string]$SoftwareSubKey = 'OfflineSoftware\Microsoft\Windows\CurrentVersion\Control Panel\Cursors',
        [string]$UserSubKey = 'OfflineUser\Control Panel\Cursors'
    )

    if ([string]::IsNullOrWhiteSpace($SchemeName)) {
        return [pscustomobject]@{ Success = $false; RemovedFiles = $false; Error = 'Scheme name is empty.' }
    }

    $candidateSubFolders = New-Object 'System.Collections.Generic.List[string]'
    if (-not [string]::IsNullOrWhiteSpace($SchemeFolder)) {
        [void]$candidateSubFolders.Add($SchemeFolder.Trim())
    }

    $base = Get-AIOCursorBaseRegistryKey -RegistryRoot $RegistryRoot
    foreach ($sk in @("$SoftwareSubKey\Schemes", "$UserSubKey\Schemes")) {
        $k = $null
        try {
            $k = $base.OpenSubKey($sk, $false)
            if ($null -ne $k) {
                $val = [string]$k.GetValue($SchemeName, '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                if (-not [string]::IsNullOrWhiteSpace($val)) {
                    $parsed = ConvertFrom-AIOCursorSchemeString -SchemeValue $val
                    foreach ($pv in $parsed.Values) {
                        if ($pv -match '(?i)^%(?:SystemRoot|WINDIR)%[\\/]Cursors[\\/]([^\\/]+)[\\/]') {
                            $sub = $matches[1]
                            if (-not ($candidateSubFolders -contains $sub)) {
                                [void]$candidateSubFolders.Add($sub)
                            }
                        }
                    }
                }
            }
        } catch {} finally {
            if ($null -ne $k) { try { $k.Dispose() } catch {} }
        }
    }

    Remove-AIOCursorRegistryValueSafe -RegistryRoot $RegistryRoot -SubKey "$SoftwareSubKey\Schemes" -ValueName $SchemeName
    Remove-AIOCursorRegistryValueSafe -RegistryRoot $RegistryRoot -SubKey "$UserSubKey\Schemes" -ValueName $SchemeName

    $removedFiles = $false
    if ($RemoveFiles -and -not [string]::IsNullOrWhiteSpace($MountDir)) {
        $winCursorsRoot = Join-Path -Path $MountDir -ChildPath 'Windows\Cursors'
        if (Test-Path -LiteralPath $winCursorsRoot -PathType Container) {
            $fullRoot = [System.IO.Path]::GetFullPath($winCursorsRoot).TrimEnd('\', '/') + '\'
            foreach ($sub in $candidateSubFolders) {
                if ([string]::IsNullOrWhiteSpace($sub) -or $sub -eq '.' -or $sub -eq '..' -or $sub -match '[\\/]') { continue }
                $targetDir = Join-Path -Path $winCursorsRoot -ChildPath $sub
                if (-not (Test-Path -LiteralPath $targetDir -PathType Container)) { continue }
                $fullTarget = [System.IO.Path]::GetFullPath($targetDir).TrimEnd('\', '/')
                if ($fullTarget.StartsWith($fullRoot, [System.StringComparison]::OrdinalIgnoreCase) -and -not [string]::Equals($fullTarget + '\', $fullRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
                    Remove-Item -LiteralPath $fullTarget -Recurse -Force -ErrorAction Stop
                    $removedFiles = $true
                }
            }
        }
    }

    Write-AIOCursorLog -LogLevel ACTION -Message "Removed cursor scheme '$SchemeName' (removedFiles=$removedFiles)."
    return [pscustomobject]@{
        Success      = $true
        RemovedFiles = $removedFiles
        Error        = ''
    }
}

# ------------------------------------------------------------------------------
# Interfaz grafica WinForms oscura (#1E1E1E / #232327 / #2B2B30)
# ------------------------------------------------------------------------------

function New-CursoresForm {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$MountDir,
        [string]$RegistryRoot = 'HKLM',
        [string]$SoftwareSubKey = 'OfflineSoftware\Microsoft\Windows\CurrentVersion\Control Panel\Cursors',
        [string]$UserSubKey = 'OfflineUser\Control Panel\Cursors',
        [string]$DefaultUserSubKey = 'OfflineDefaultUser\Control Panel\Cursors',
        [string]$UserDesktopSubKey = 'OfflineUser\Control Panel\Desktop',
        [scriptblock]$OnReady = $null
    )

    Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop

    $rolesDef = Get-AIOCursorRoles
    $currentRoleMap = [ordered]@{}
    foreach ($r in $rolesDef) { $currentRoleMap[$r.RegName] = '' }

    $importedTempDirs = New-Object 'System.Collections.Generic.List[string]'
    $importedSchemes = [ordered]@{}
    $ownedFonts = New-Object 'System.Collections.Generic.List[System.Drawing.Font]'
    $trackFont = {
        param([System.Drawing.Font]$F)
        if ($null -ne $F) { [void]$ownedFonts.Add($F) }
        return $F
    }

    $script:Cursores_Suppress = $false
    $script:Cursores_AniStep = 0
    $script:Cursores_AniPath = ''
    $script:Cursores_PreviewBmp = $null
    $script:Cursores_OfflineState = $null
    $script:Cursores_SchemeMap = [ordered]@{}
    $script:Cursores_SystemSchemeNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    # Paleta oscura coherente con Modulo-DescargaISO
    $uiBg       = [System.Drawing.Color]::FromArgb(30, 30, 30)
    $uiGridBg   = [System.Drawing.Color]::FromArgb(35, 35, 39)
    $uiGridAlt  = [System.Drawing.Color]::FromArgb(40, 40, 45)
    $uiSurface  = [System.Drawing.Color]::FromArgb(43, 43, 48)
    $uiGridLine = [System.Drawing.Color]::FromArgb(56, 56, 61)
    $uiSelectBg = [System.Drawing.Color]::FromArgb(14, 99, 156)
    $uiBtnDark  = [System.Drawing.Color]::FromArgb(58, 58, 64)
    $uiBtnBdr   = [System.Drawing.Color]::FromArgb(85, 85, 94)
    $uiText     = [System.Drawing.Color]::FromArgb(230, 230, 230)
    $uiMuted    = [System.Drawing.Color]::FromArgb(164, 164, 174)
    $uiCyan     = [System.Drawing.Color]::FromArgb(79, 193, 255)
    $uiOrange   = [System.Drawing.Color]::FromArgb(229, 160, 68)
    $uiGreen    = [System.Drawing.Color]::FromArgb(78, 201, 120)
    $uiTomato   = [System.Drawing.Color]::FromArgb(240, 106, 94)
    $uiBlueBtn  = [System.Drawing.Color]::FromArgb(40, 100, 200)
    $uiTealBtn  = [System.Drawing.Color]::FromArgb(14, 122, 122)
    $uiRedBtn   = [System.Drawing.Color]::FromArgb(180, 40, 60)
    $uiGreenBtn = [System.Drawing.Color]::FromArgb(34, 139, 34)

    $fontRegular = & $trackFont (New-Object System.Drawing.Font('Segoe UI', 9))
    $fontBold    = & $trackFont (New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold))
    $fontTitle   = & $trackFont (New-Object System.Drawing.Font('Segoe UI', 14, [System.Drawing.FontStyle]::Bold))
    $fontSmall   = & $trackFont (New-Object System.Drawing.Font('Segoe UI', 8.2))
    $fontCta     = & $trackFont (New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold))

    $styleBtn = {
        param([System.Windows.Forms.Button]$Btn, [System.Drawing.Color]$Bg, [System.Drawing.Color]$Fg, [System.Drawing.Color]$Bdr, [int]$BdrSz = 1)
        $Btn.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $Btn.UseVisualStyleBackColor = $false
        $Btn.BackColor = $Bg
        $Btn.ForeColor = $Fg
        $Btn.FlatAppearance.BorderColor = $Bdr
        $Btn.FlatAppearance.BorderSize = $BdrSz
        $Btn.Cursor = [System.Windows.Forms.Cursors]::Hand
    }

    $form = New-Object System.Windows.Forms.Form
    $form.Text = Get-AIOCursorText -Key 'cursores.form_title' -Fallback 'Mouse Pointer Customizer & Injector'
    $form.ClientSize = New-Object System.Drawing.Size(1040, 720)
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.BackColor = $uiBg
    $form.ForeColor = $uiText
    $form.Font = $fontRegular
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $form.MaximizeBox = $false
    $form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Dpi

    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text = Get-AIOCursorText -Key 'cursores.header_title' -Fallback 'Mouse Pointer Customizer & Injector'
    $lblTitle.Font = $fontTitle
    $lblTitle.ForeColor = $uiText
    $lblTitle.Location = New-Object System.Drawing.Point(16, 10)
    $lblTitle.AutoSize = $true
    $form.Controls.Add($lblTitle)

    $lblSub = New-Object System.Windows.Forms.Label
    $lblSub.Text = Get-AIOCursorText -Key 'cursores.header_sub' -Fallback 'Customize default pointers or inject .cur / .ani packs offline'
    $lblSub.ForeColor = $uiMuted
    $lblSub.Location = New-Object System.Drawing.Point(18, 38)
    $lblSub.AutoSize = $true
    $form.Controls.Add($lblSub)

    # --- 1. Esquema e inyeccion de paquetes ---
    $grpScheme = New-Object System.Windows.Forms.GroupBox
    $grpScheme.Text = Get-AIOCursorText -Key 'cursores.grp_scheme' -Fallback '1. Scheme & Pack Injection'
    $grpScheme.Location = New-Object System.Drawing.Point(16, 66)
    $grpScheme.Size = New-Object System.Drawing.Size(1008, 92)
    $grpScheme.ForeColor = $uiCyan
    $grpScheme.BackColor = $uiBg
    $form.Controls.Add($grpScheme)

    $lblScheme = New-Object System.Windows.Forms.Label
    $lblScheme.Text = Get-AIOCursorText -Key 'cursores.lbl_scheme' -Fallback 'Scheme:'
    $lblScheme.ForeColor = $uiMuted
    $lblScheme.Location = New-Object System.Drawing.Point(14, 25)
    $lblScheme.Size = New-Object System.Drawing.Size(80, 22)
    $grpScheme.Controls.Add($lblScheme)

    $cmbScheme = New-Object System.Windows.Forms.ComboBox
    $cmbScheme.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $cmbScheme.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $cmbScheme.BackColor = $uiSurface
    $cmbScheme.ForeColor = $uiText
    $cmbScheme.Location = New-Object System.Drawing.Point(98, 22)
    $cmbScheme.Size = New-Object System.Drawing.Size(330, 25)
    $grpScheme.Controls.Add($cmbScheme)

    $lblSchemeName = New-Object System.Windows.Forms.Label
    $lblSchemeName.Text = Get-AIOCursorText -Key 'cursores.lbl_scheme_name' -Fallback 'Scheme name:'
    $lblSchemeName.ForeColor = $uiMuted
    $lblSchemeName.Location = New-Object System.Drawing.Point(446, 25)
    $lblSchemeName.Size = New-Object System.Drawing.Size(116, 22)
    $grpScheme.Controls.Add($lblSchemeName)

    $txtSchemeName = New-Object System.Windows.Forms.TextBox
    $txtSchemeName.BackColor = $uiSurface
    $txtSchemeName.ForeColor = $uiText
    $txtSchemeName.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $txtSchemeName.Location = New-Object System.Drawing.Point(566, 23)
    $txtSchemeName.Size = New-Object System.Drawing.Size(424, 24)
    $grpScheme.Controls.Add($txtSchemeName)

    $btnImportInfZip = New-Object System.Windows.Forms.Button
    $btnImportInfZip.Text = Get-AIOCursorText -Key 'cursores.btn_import_inf_zip' -Fallback 'Import .INF / .ZIP'
    $btnImportInfZip.Location = New-Object System.Drawing.Point(14, 54)
    $btnImportInfZip.Size = New-Object System.Drawing.Size(188, 28)
    & $styleBtn $btnImportInfZip $uiBlueBtn ([System.Drawing.Color]::White) $uiBlueBtn 0
    $grpScheme.Controls.Add($btnImportInfZip)

    $btnImportFolder = New-Object System.Windows.Forms.Button
    $btnImportFolder.Text = Get-AIOCursorText -Key 'cursores.btn_import_folder' -Fallback 'Import Folder'
    $btnImportFolder.Location = New-Object System.Drawing.Point(210, 54)
    $btnImportFolder.Size = New-Object System.Drawing.Size(172, 28)
    & $styleBtn $btnImportFolder $uiTealBtn ([System.Drawing.Color]::White) $uiTealBtn 0
    $grpScheme.Controls.Add($btnImportFolder)

    $btnAeroDefault = New-Object System.Windows.Forms.Button
    $btnAeroDefault.Text = Get-AIOCursorText -Key 'cursores.btn_aero_default' -Fallback 'Windows Aero'
    $btnAeroDefault.Location = New-Object System.Drawing.Point(390, 54)
    $btnAeroDefault.Size = New-Object System.Drawing.Size(150, 28)
    & $styleBtn $btnAeroDefault $uiBtnDark $uiText $uiBtnBdr 1
    $grpScheme.Controls.Add($btnAeroDefault)

    $btnDeleteScheme = New-Object System.Windows.Forms.Button
    $btnDeleteScheme.Text = Get-AIOCursorText -Key 'cursores.btn_delete_scheme' -Fallback 'Delete Scheme'
    $btnDeleteScheme.Location = New-Object System.Drawing.Point(548, 54)
    $btnDeleteScheme.Size = New-Object System.Drawing.Size(160, 28)
    & $styleBtn $btnDeleteScheme $uiRedBtn ([System.Drawing.Color]::White) $uiRedBtn 0
    $grpScheme.Controls.Add($btnDeleteScheme)

    # --- 2. DataGridView de los 17 roles ---
    $grpRoles = New-Object System.Windows.Forms.GroupBox
    $grpRoles.Text = Get-AIOCursorText -Key 'cursores.grp_roles' -Fallback '2. Scheme Pointers (17 roles)'
    $grpRoles.Location = New-Object System.Drawing.Point(16, 166)
    $grpRoles.Size = New-Object System.Drawing.Size(646, 480)
    $grpRoles.ForeColor = $uiCyan
    $grpRoles.BackColor = $uiBg
    $form.Controls.Add($grpRoles)

    $dgvRoles = New-Object System.Windows.Forms.DataGridView
    $dgvRoles.Location = New-Object System.Drawing.Point(12, 22)
    $dgvRoles.Size = New-Object System.Drawing.Size(622, 408)
    $dgvRoles.EnableHeadersVisualStyles = $false
    $dgvRoles.BackgroundColor = $uiGridBg
    $dgvRoles.GridColor = $uiGridLine
    $dgvRoles.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $dgvRoles.CellBorderStyle = [System.Windows.Forms.DataGridViewCellBorderStyle]::SingleHorizontal
    $dgvRoles.ColumnHeadersHeight = 28
    $dgvRoles.ColumnHeadersHeightSizeMode = [System.Windows.Forms.DataGridViewColumnHeadersHeightSizeMode]::DisableResizing
    $dgvRoles.ColumnHeadersDefaultCellStyle.BackColor = $uiSurface
    $dgvRoles.ColumnHeadersDefaultCellStyle.ForeColor = $uiText
    $dgvRoles.ColumnHeadersDefaultCellStyle.Font = $fontBold
    $dgvRoles.DefaultCellStyle.BackColor = $uiGridBg
    $dgvRoles.DefaultCellStyle.ForeColor = $uiText
    $dgvRoles.DefaultCellStyle.SelectionBackColor = $uiSelectBg
    $dgvRoles.DefaultCellStyle.SelectionForeColor = [System.Drawing.Color]::White
    $dgvRoles.AlternatingRowsDefaultCellStyle.BackColor = $uiGridAlt
    $dgvRoles.AlternatingRowsDefaultCellStyle.ForeColor = $uiText
    $dgvRoles.AlternatingRowsDefaultCellStyle.SelectionBackColor = $uiSelectBg
    $dgvRoles.AlternatingRowsDefaultCellStyle.SelectionForeColor = [System.Drawing.Color]::White
    $dgvRoles.RowTemplate.Height = 22
    $dgvRoles.RowHeadersVisible = $false
    $dgvRoles.ReadOnly = $true
    $dgvRoles.SelectionMode = [System.Windows.Forms.DataGridViewSelectionMode]::FullRowSelect
    $dgvRoles.MultiSelect = $false
    $dgvRoles.AllowUserToAddRows = $false
    $dgvRoles.AllowUserToDeleteRows = $false
    $dgvRoles.AllowUserToResizeRows = $false
    try {
        $dbp = [System.Windows.Forms.DataGridView].GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance, NonPublic')
        if ($null -ne $dbp) { $dbp.SetValue($dgvRoles, $true, $null) }
    } catch {}

    foreach ($cd in @(
        @{ Name = 'colIdx';  Header = '#'; Width = 34; Fill = $false },
        @{ Name = 'colRole'; Header = (Get-AIOCursorText -Key 'cursores.col_role' -Fallback 'Pointer Role'); Width = 200; Fill = $false },
        @{ Name = 'colFile'; Header = (Get-AIOCursorText -Key 'cursores.col_file' -Fallback 'File'); Width = 190; Fill = $true },
        @{ Name = 'colType'; Header = (Get-AIOCursorText -Key 'cursores.col_type' -Fallback 'Type'); Width = 54; Fill = $false },
        @{ Name = 'colOrig'; Header = (Get-AIOCursorText -Key 'cursores.col_origin' -Fallback 'Origin'); Width = 100; Fill = $false }
    )) {
        $c = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $c.Name = $cd.Name
        $c.HeaderText = $cd.Header
        $c.Width = $cd.Width
        $c.SortMode = [System.Windows.Forms.DataGridViewColumnSortMode]::NotSortable
        if ($cd.Fill) { $c.AutoSizeMode = [System.Windows.Forms.DataGridViewAutoSizeColumnMode]::Fill }
        [void]$dgvRoles.Columns.Add($c)
    }
    $grpRoles.Controls.Add($dgvRoles)

    $btnAssignRole = New-Object System.Windows.Forms.Button
    $btnAssignRole.Text = Get-AIOCursorText -Key 'cursores.btn_assign_role' -Fallback 'Assign .CUR/.ANI...'
    $btnAssignRole.Location = New-Object System.Drawing.Point(12, 439)
    $btnAssignRole.Size = New-Object System.Drawing.Size(188, 30)
    & $styleBtn $btnAssignRole $uiSelectBg ([System.Drawing.Color]::White) $uiCyan 1
    $grpRoles.Controls.Add($btnAssignRole)

    $btnClearRole = New-Object System.Windows.Forms.Button
    $btnClearRole.Text = Get-AIOCursorText -Key 'cursores.btn_clear_role' -Fallback 'Remove Role'
    $btnClearRole.Location = New-Object System.Drawing.Point(210, 439)
    $btnClearRole.Size = New-Object System.Drawing.Size(136, 30)
    & $styleBtn $btnClearRole $uiBtnDark $uiText $uiBtnBdr 1
    $grpRoles.Controls.Add($btnClearRole)

    $btnClearAllRoles = New-Object System.Windows.Forms.Button
    $btnClearAllRoles.Text = Get-AIOCursorText -Key 'cursores.btn_clear_all' -Fallback 'Clear All'
    $btnClearAllRoles.Location = New-Object System.Drawing.Point(356, 439)
    $btnClearAllRoles.Size = New-Object System.Drawing.Size(136, 30)
    & $styleBtn $btnClearAllRoles $uiBtnDark $uiText $uiBtnBdr 1
    $grpRoles.Controls.Add($btnClearAllRoles)

    # --- 3. Vista previa y opciones ---
    $grpPreview = New-Object System.Windows.Forms.GroupBox
    $grpPreview.Text = Get-AIOCursorText -Key 'cursores.grp_preview' -Fallback '3. Preview & Options'
    $grpPreview.Location = New-Object System.Drawing.Point(674, 166)
    $grpPreview.Size = New-Object System.Drawing.Size(350, 480)
    $grpPreview.ForeColor = $uiOrange
    $grpPreview.BackColor = $uiBg
    $form.Controls.Add($grpPreview)

    # Checkerboard background bitmap for 128x128 preview
    $checkerBmp = New-Object System.Drawing.Bitmap(128, 128)
    $cg = [System.Drawing.Graphics]::FromImage($checkerBmp)
    $b1 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(43, 43, 48))
    $b2 = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(58, 58, 64))
    try {
        for ($yy = 0; $yy -lt 128; $yy += 16) {
            for ($xx = 0; $xx -lt 128; $xx += 16) {
                $useAlt = ((($xx / 16) + ($yy / 16)) % 2 -eq 0)
                $cg.FillRectangle($(if ($useAlt) { $b1 } else { $b2 }), $xx, $yy, 16, 16)
            }
        }
    } finally {
        $b1.Dispose()
        $b2.Dispose()
        $cg.Dispose()
    }

    $picPreview = New-Object System.Windows.Forms.PictureBox
    $picPreview.Location = New-Object System.Drawing.Point(110, 28)
    $picPreview.Size = New-Object System.Drawing.Size(128, 128)
    $picPreview.BackgroundImage = $checkerBmp
    $picPreview.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $picPreview.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::CenterImage
    $grpPreview.Controls.Add($picPreview)

    $lblPreviewMeta = New-Object System.Windows.Forms.Label
    $lblPreviewMeta.Text = Get-AIOCursorText -Key 'cursores.preview_empty' -Fallback 'Select a role to preview.'
    $lblPreviewMeta.Font = $fontSmall
    $lblPreviewMeta.ForeColor = $uiMuted
    $lblPreviewMeta.Location = New-Object System.Drawing.Point(14, 164)
    $lblPreviewMeta.Size = New-Object System.Drawing.Size(322, 62)
    $lblPreviewMeta.TextAlign = [System.Drawing.ContentAlignment]::TopCenter
    $grpPreview.Controls.Add($lblPreviewMeta)

    $lblSize = New-Object System.Windows.Forms.Label
    $lblSize.Text = Get-AIOCursorText -Key 'cursores.lbl_size' -Fallback 'Pointer size:'
    $lblSize.ForeColor = $uiText
    $lblSize.Location = New-Object System.Drawing.Point(16, 240)
    $lblSize.Size = New-Object System.Drawing.Size(150, 22)
    $grpPreview.Controls.Add($lblSize)

    $cmbSize = New-Object System.Windows.Forms.ComboBox
    $cmbSize.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $cmbSize.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $cmbSize.BackColor = $uiSurface
    $cmbSize.ForeColor = $uiText
    $cmbSize.Location = New-Object System.Drawing.Point(170, 237)
    $cmbSize.Size = New-Object System.Drawing.Size(162, 25)
    $sizeOptions = @(0, 32, 48, 64, 80, 96, 128)
    foreach ($so in $sizeOptions) {
        $lbl = if ($so -eq 0) {
            Get-AIOCursorText -Key 'cursores.opt_unchanged' -Fallback 'Unchanged'
        } elseif ($so -eq 32) {
            Get-AIOCursorText -Key 'cursores.size_32' -Fallback '32 px (Normal)'
        } else {
            "${so} px"
        }
        [void]$cmbSize.Items.Add($lbl)
    }
    $cmbSize.SelectedIndex = 0
    $grpPreview.Controls.Add($cmbSize)

    $lblShadow = New-Object System.Windows.Forms.Label
    $lblShadow.Text = Get-AIOCursorText -Key 'cursores.lbl_shadow' -Fallback 'Pointer shadow:'
    $lblShadow.ForeColor = $uiText
    $lblShadow.Location = New-Object System.Drawing.Point(16, 276)
    $lblShadow.Size = New-Object System.Drawing.Size(150, 22)
    $grpPreview.Controls.Add($lblShadow)

    $cmbShadow = New-Object System.Windows.Forms.ComboBox
    $cmbShadow.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $cmbShadow.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $cmbShadow.BackColor = $uiSurface
    $cmbShadow.ForeColor = $uiText
    $cmbShadow.Location = New-Object System.Drawing.Point(170, 273)
    $cmbShadow.Size = New-Object System.Drawing.Size(162, 25)
    [void]$cmbShadow.Items.Add((Get-AIOCursorText -Key 'cursores.opt_unchanged' -Fallback 'Unchanged'))
    [void]$cmbShadow.Items.Add((Get-AIOCursorText -Key 'cursores.shadow_on' -Fallback 'Enabled'))
    [void]$cmbShadow.Items.Add((Get-AIOCursorText -Key 'cursores.shadow_off' -Fallback 'Disabled'))
    $cmbShadow.SelectedIndex = 0
    $grpPreview.Controls.Add($cmbShadow)

    $chkRegister = New-Object System.Windows.Forms.CheckBox
    $chkRegister.Text = Get-AIOCursorText -Key 'cursores.chk_register' -Fallback 'Register scheme in Windows (Control Panel)'
    $chkRegister.ForeColor = $uiText
    $chkRegister.Location = New-Object System.Drawing.Point(16, 306)
    $chkRegister.Size = New-Object System.Drawing.Size(318, 32)
    $chkRegister.Checked = $true
    $grpPreview.Controls.Add($chkRegister)

    $chkActivate = New-Object System.Windows.Forms.CheckBox
    $chkActivate.Text = Get-AIOCursorText -Key 'cursores.chk_activate' -Fallback 'Set as active default scheme (Default User)'
    $chkActivate.ForeColor = $uiText
    $chkActivate.Location = New-Object System.Drawing.Point(16, 340)
    $chkActivate.Size = New-Object System.Drawing.Size(318, 32)
    $chkActivate.Checked = $true
    $grpPreview.Controls.Add($chkActivate)

    $chkLogon = New-Object System.Windows.Forms.CheckBox
    $chkLogon.Text = Get-AIOCursorText -Key 'cursores.chk_logon' -Fallback 'Also apply to logon / lock screen (DEFAULT)'
    $chkLogon.ForeColor = $uiText
    $chkLogon.Location = New-Object System.Drawing.Point(16, 374)
    $chkLogon.Size = New-Object System.Drawing.Size(318, 32)
    $chkLogon.Checked = $true
    $grpPreview.Controls.Add($chkLogon)

    $chkInjectAllImported = New-Object System.Windows.Forms.CheckBox
    $chkInjectAllImported.Text = Get-AIOCursorText -Key 'cursores.chk_inject_all' -FormatArgs @(0) -Fallback 'Inject all imported packs (0)'
    $chkInjectAllImported.ForeColor = $uiGreen
    $chkInjectAllImported.Location = New-Object System.Drawing.Point(16, 410)
    $chkInjectAllImported.Size = New-Object System.Drawing.Size(318, 38)
    $chkInjectAllImported.Enabled = $false
    $chkInjectAllImported.Checked = $false
    $grpPreview.Controls.Add($chkInjectAllImported)

    # --- Barra inferior ---
    $lblStatus = New-Object System.Windows.Forms.Label
    $lblStatus.Text = Get-AIOCursorText -Key 'cursores.status_ready' -Fallback 'Ready.'
    $lblStatus.ForeColor = $uiCyan
    $lblStatus.Location = New-Object System.Drawing.Point(16, 666)
    $lblStatus.Size = New-Object System.Drawing.Size(680, 34)
    $lblStatus.AutoEllipsis = $true
    $form.Controls.Add($lblStatus)

    $btnClose = New-Object System.Windows.Forms.Button
    $btnClose.Text = Get-AIOCursorText -Key 'cursores.btn_close' -Fallback 'Close'
    $btnClose.Location = New-Object System.Drawing.Point(710, 660)
    $btnClose.Size = New-Object System.Drawing.Size(124, 42)
    & $styleBtn $btnClose $uiBtnDark $uiText $uiBtnBdr 1
    $form.Controls.Add($btnClose)

    $btnApply = New-Object System.Windows.Forms.Button
    $btnApply.Text = Get-AIOCursorText -Key 'cursores.btn_apply' -Fallback 'Apply to Image'
    $btnApply.Font = $fontCta
    $btnApply.Location = New-Object System.Drawing.Point(844, 660)
    $btnApply.Size = New-Object System.Drawing.Size(180, 42)
    & $styleBtn $btnApply $uiGreenBtn ([System.Drawing.Color]::White) $uiGreenBtn 0
    $form.Controls.Add($btnApply)

    # --- Timer de animacion .ani ---
    $aniTimer = New-Object System.Windows.Forms.Timer
    $aniTimer.Interval = 120

    $clearPreviewBitmap = {
        $picPreview.Image = $null
        if ($null -ne $script:Cursores_PreviewBmp) {
            try { $script:Cursores_PreviewBmp.Dispose() } catch {}
            $script:Cursores_PreviewBmp = $null
        }
    }

    $renderSelectedPreview = {
        $aniTimer.Stop()
        & $clearPreviewBitmap
        $script:Cursores_AniPath = ''
        $script:Cursores_AniStep = 0

        if ($dgvRoles.SelectedRows.Count -eq 0) {
            $lblPreviewMeta.Text = Get-AIOCursorText -Key 'cursores.preview_empty' -Fallback 'Select a role to preview.'
            return
        }
        $roleName = [string]$dgvRoles.SelectedRows[0].Tag
        $rawVal = [string]$currentRoleMap[$roleName]
        if ([string]::IsNullOrWhiteSpace($rawVal)) {
            $lblPreviewMeta.Text = Get-AIOCursorText -Key 'cursores.preview_default' -FormatArgs @($roleName) -Fallback "${roleName}: Windows system default."
            return
        }

        $isSystemRel = ($rawVal -match '(?i)^%(?:SystemRoot|WINDIR)%[\\/]')
        $resolvedPath = Resolve-AIOCursorPathToMount -CursorPath $rawVal -MountDir $MountDir -PreferHost:(-not $isSystemRel)
        if ([string]::IsNullOrWhiteSpace($resolvedPath) -or -not (Test-Path -LiteralPath $resolvedPath -PathType Leaf)) {
            $lblPreviewMeta.Text = Get-AIOCursorText -Key 'cursores.preview_missing' -FormatArgs @([System.IO.Path]::GetFileName($rawVal), $rawVal) -Fallback ("Missing: {0}" -f $rawVal)
            return
        }

        $bin = Test-AIOCursorBinaryFile -Path $resolvedPath
        $kb = [Math]::Round(($bin.SizeBytes / 1KB), 1)
        $leaf = [System.IO.Path]::GetFileName($resolvedPath)
        $lblPreviewMeta.Text = "{0} ({1}, {2:F1} KB)`n{3}" -f $leaf, $bin.Kind, $kb, $rawVal

        $pRes = Get-AIOCursorPreviewBitmap -Path $resolvedPath -Size 96 -StepIndex 0
        if ($pRes.Rendered -and $null -ne $pRes.Bitmap) {
            $script:Cursores_PreviewBmp = $pRes.Bitmap
            $picPreview.Image = $pRes.Bitmap
            if ($bin.Kind -eq 'ANI' -and $pRes.HasNextFrame) {
                $script:Cursores_AniPath = $resolvedPath
                $script:Cursores_AniStep = 1
                $aniTimer.Start()
            }
        }
    }

    $aniTimer.Add_Tick({
        if ([string]::IsNullOrWhiteSpace($script:Cursores_AniPath) -or $form.IsDisposed) {
            $aniTimer.Stop()
            return
        }
        $nextRes = Get-AIOCursorPreviewBitmap -Path $script:Cursores_AniPath -Size 96 -StepIndex $script:Cursores_AniStep
        if ($nextRes.Rendered -and $null -ne $nextRes.Bitmap) {
            & $clearPreviewBitmap
            $script:Cursores_PreviewBmp = $nextRes.Bitmap
            $picPreview.Image = $nextRes.Bitmap
            if ($nextRes.HasNextFrame) {
                $script:Cursores_AniStep++
            } else {
                $script:Cursores_AniStep = 0
            }
        } else {
            $aniTimer.Stop()
        }
    })

    $renderRolesGrid = {
        $prevIdx = if ($dgvRoles.SelectedRows.Count -gt 0) { $dgvRoles.SelectedRows[0].Index } else { 0 }
        $dgvRoles.SuspendLayout()
        try {
            $dgvRoles.Rows.Clear()
            foreach ($r in $rolesDef) {
                $val = [string]$currentRoleMap[$r.RegName]
                $roleLabel = Get-AIOCursorText -Key $r.I18nKey -Fallback $r.RegName
                $fileDisp = if ([string]::IsNullOrWhiteSpace($val)) {
                    Get-AIOCursorText -Key 'cursores.val_default' -Fallback '(System default)'
                } else {
                    [System.IO.Path]::GetFileName($val)
                }
                $typeDisp = if ([string]::IsNullOrWhiteSpace($val)) {
                    '-'
                } else {
                    $ext = [System.IO.Path]::GetExtension($val).ToUpperInvariant().TrimStart('.')
                    if ($ext) { $ext } else { '-' }
                }
                $originDisp = if ([string]::IsNullOrWhiteSpace($val)) {
                    Get-AIOCursorText -Key 'cursores.origin_default' -Fallback 'Default'
                } elseif ($val -match '(?i)^%(?:SystemRoot|WINDIR)%') {
                    Get-AIOCursorText -Key 'cursores.origin_image' -Fallback 'Image'
                } else {
                    Get-AIOCursorText -Key 'cursores.origin_external' -Fallback 'External'
                }
                $ri = $dgvRoles.Rows.Add(@(($r.Index + 1), $roleLabel, $fileDisp, $typeDisp, $originDisp))
                $dgvRoles.Rows[$ri].Tag = $r.RegName
                if ($originDisp -eq (Get-AIOCursorText -Key 'cursores.origin_external' -Fallback 'External')) {
                    $dgvRoles.Rows[$ri].Cells[4].Style.ForeColor = $uiGreen
                } elseif ([string]::IsNullOrWhiteSpace($val)) {
                    $dgvRoles.Rows[$ri].Cells[2].Style.ForeColor = $uiMuted
                }
            }
            if ($prevIdx -ge 0 -and $prevIdx -lt $dgvRoles.Rows.Count) {
                $dgvRoles.Rows[$prevIdx].Selected = $true
            }
        } finally {
            $dgvRoles.ResumeLayout()
            $dgvRoles.Invalidate()
        }
        & $renderSelectedPreview
    }

    $loadOfflineState = {
        param([string]$SelectSchemeName = '')
        $st = Get-AIOOfflineCursorState -MountDir $MountDir -RegistryRoot $RegistryRoot -SoftwareSubKey $SoftwareSubKey -UserSubKey $UserSubKey -DefaultUserSubKey $DefaultUserSubKey -UserDesktopSubKey $UserDesktopSubKey
        $script:Cursores_OfflineState = $st
        $script:Cursores_SchemeMap = [ordered]@{}
        $script:Cursores_SystemSchemeNames.Clear()

        $activeLabel = Get-AIOCursorText -Key 'cursores.scheme_active_item' -Fallback '(Current image active scheme)'
        $script:Cursores_SchemeMap[$activeLabel] = $st.ActiveRoles

        foreach ($sk in $st.SystemSchemes.Keys) {
            $script:Cursores_SchemeMap[$sk] = (ConvertFrom-AIOCursorSchemeString -SchemeValue $st.SystemSchemes[$sk])
            [void]$script:Cursores_SystemSchemeNames.Add($sk)
        }
        foreach ($uk in $st.UserSchemes.Keys) {
            if (-not $script:Cursores_SchemeMap.Contains($uk)) {
                $script:Cursores_SchemeMap[$uk] = (ConvertFrom-AIOCursorSchemeString -SchemeValue $st.UserSchemes[$uk])
            }
        }
        foreach ($ik in $importedSchemes.Keys) {
            $script:Cursores_SchemeMap[$ik] = $importedSchemes[$ik]
        }

        $script:Cursores_Suppress = $true
        try {
            $cmbScheme.Items.Clear()
            foreach ($k in $script:Cursores_SchemeMap.Keys) {
                [void]$cmbScheme.Items.Add($k)
            }
            $selIdx = 0
            if (-not [string]::IsNullOrWhiteSpace($SelectSchemeName)) {
                $foundIdx = $cmbScheme.Items.IndexOf($SelectSchemeName)
                if ($foundIdx -ge 0) { $selIdx = $foundIdx }
            }
            if ($cmbScheme.Items.Count -gt 0) { $cmbScheme.SelectedIndex = $selIdx }
        } finally {
            $script:Cursores_Suppress = $false
        }

        $pickedKey = if ($cmbScheme.SelectedItem) { [string]$cmbScheme.SelectedItem } else { '' }
        if (-not [string]::IsNullOrWhiteSpace($pickedKey) -and $script:Cursores_SchemeMap.Contains($pickedKey)) {
            $srcMap = $script:Cursores_SchemeMap[$pickedKey]
            foreach ($r in $rolesDef) {
                $currentRoleMap[$r.RegName] = if ($srcMap.Contains($r.RegName)) { [string]$srcMap[$r.RegName] } else { '' }
            }
            $txtSchemeName.Text = if ($pickedKey -eq $activeLabel) {
                if (-not [string]::IsNullOrWhiteSpace($st.ActiveScheme)) { $st.ActiveScheme } else { 'CustomCursors' }
            } else {
                $pickedKey
            }
        }
        & $renderRolesGrid
    }

    $syncInjectAllOption = {
        param([switch]$ForceCheck)
        $cnt = $importedSchemes.Count
        $chkInjectAllImported.Text = Get-AIOCursorText -Key 'cursores.chk_inject_all' -FormatArgs @($cnt) -Fallback "Inject all imported packs ($cnt)"
        if ($cnt -gt 1) {
            $chkInjectAllImported.Enabled = $true
            if ($ForceCheck) { $chkInjectAllImported.Checked = $true }
        } else {
            $chkInjectAllImported.Checked = $false
            $chkInjectAllImported.Enabled = $false
        }
    }

    $syncCurrentRoleMapToImported = {
        $selKey = if ($cmbScheme.SelectedItem) { [string]$cmbScheme.SelectedItem } else { '' }
        if (-not [string]::IsNullOrWhiteSpace($selKey) -and $importedSchemes.Contains($selKey)) {
            $copyMap = [ordered]@{}
            foreach ($r in $rolesDef) {
                $copyMap[$r.RegName] = [string]$currentRoleMap[$r.RegName]
            }
            $importedSchemes[$selKey] = $copyMap
        }
    }

    $importPackHelper = {
        param([string]$SourcePath)
        $prevCursor = $form.Cursor
        $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        $lblStatus.Text = Get-AIOCursorText -Key 'cursores.status_importing' -Fallback 'Scanning and importing cursor packs...'
        $lblStatus.ForeColor = $uiCyan
        [System.Windows.Forms.Application]::DoEvents()
        $res = $null
        try {
            $res = Import-AIOCursorPacksFromSource -SourcePath $SourcePath
        } finally {
            $form.Cursor = $prevCursor
        }
        if (-not $res.Success -or $res.TotalPacks -eq 0) {
            $lblStatus.Text = $res.Error
            $lblStatus.ForeColor = $uiTomato
            return $res
        }
        if (-not [string]::IsNullOrWhiteSpace($res.ExtractedTempDir)) {
            [void]$importedTempDirs.Add($res.ExtractedTempDir)
        }
        foreach ($pk in $res.Packs) {
            $roleCopy = [ordered]@{}
            foreach ($r in $rolesDef) {
                $roleCopy[$r.RegName] = if ($pk.Roles.Contains($r.RegName)) { [string]$pk.Roles[$r.RegName] } else { '' }
            }
            $importedSchemes[$pk.SchemeName] = $roleCopy
        }
        $firstPack = $res.Packs[0]
        foreach ($r in $rolesDef) {
            $currentRoleMap[$r.RegName] = if ($firstPack.Roles.Contains($r.RegName)) { [string]$firstPack.Roles[$r.RegName] } else { '' }
        }
        $txtSchemeName.Text = $firstPack.SchemeName
        & $syncInjectAllOption -ForceCheck:($res.Packs.Count -gt 1)
        & $loadOfflineState $firstPack.SchemeName
        if ($res.Packs.Count -gt 1) {
            $lblStatus.Text = Get-AIOCursorText -Key 'cursores.status_imported_multi' -FormatArgs @($res.Packs.Count, $firstPack.SchemeName, $firstPack.ValidCount) -Fallback "Imported $($res.Packs.Count) cursor pack(s). Showing '$($firstPack.SchemeName)' ($($firstPack.ValidCount) valid cursor(s))."
        } else {
            $lblStatus.Text = Get-AIOCursorText -Key 'cursores.status_imported' -FormatArgs @($firstPack.SchemeName, $firstPack.ValidCount) -Fallback "Imported '$($firstPack.SchemeName)' ($($firstPack.ValidCount) valid cursor(s))."
        }
        $lblStatus.ForeColor = $uiGreen
        return $res
    }

    # --- Eventos ---
    $cmbScheme.Add_SelectedIndexChanged({
        if ($script:Cursores_Suppress) { return }
        $key = if ($cmbScheme.SelectedItem) { [string]$cmbScheme.SelectedItem } else { '' }
        if ([string]::IsNullOrWhiteSpace($key) -or -not $script:Cursores_SchemeMap.Contains($key)) { return }
        $srcMap = $script:Cursores_SchemeMap[$key]
        foreach ($r in $rolesDef) {
            $currentRoleMap[$r.RegName] = if ($srcMap.Contains($r.RegName)) { [string]$srcMap[$r.RegName] } else { '' }
        }
        $activeLabel = Get-AIOCursorText -Key 'cursores.scheme_active_item' -Fallback '(Current image active scheme)'
        if ($key -ne $activeLabel) {
            $txtSchemeName.Text = $key
        } elseif ($null -ne $script:Cursores_OfflineState -and -not [string]::IsNullOrWhiteSpace($script:Cursores_OfflineState.ActiveScheme)) {
            $txtSchemeName.Text = $script:Cursores_OfflineState.ActiveScheme
        }
        & $renderRolesGrid
    })

    $dgvRoles.Add_SelectionChanged({
        & $renderSelectedPreview
    })

    $btnAeroDefault.Add_Click({
        $aero = Get-AIOWindowsDefaultAeroRoleMap
        foreach ($r in $rolesDef) {
            $currentRoleMap[$r.RegName] = [string]$aero[$r.RegName]
        }
        $txtSchemeName.Text = 'Windows Aero'
        & $renderRolesGrid
        $lblStatus.Text = Get-AIOCursorText -Key 'cursores.status_aero_loaded' -Fallback 'Windows Aero defaults loaded.'
        $lblStatus.ForeColor = $uiCyan
    })

    $btnImportInfZip.Add_Click({
        $filter = Get-AIOCursorText -Key 'cursores.dlg_pack_filter' -Fallback 'Cursor Packs (*.inf;*.zip)|*.inf;*.zip|INF Files (*.inf)|*.inf|ZIP Archives (*.zip)|*.zip'
        $title = Get-AIOCursorText -Key 'cursores.dlg_pack_title' -Fallback 'Select Cursor Pack (.inf or .zip)'
        $dlg = if (Get-Command -Name 'Invoke-AIOIsolatedFileDialog' -ErrorAction SilentlyContinue) {
            Invoke-AIOIsolatedFileDialog -Mode 'OpenFile' -Title $title -Filter $filter -Owner $form
        } else {
            $od = New-Object System.Windows.Forms.OpenFileDialog
            try {
                $od.Title = $title
                $od.Filter = $filter
                $r = $od.ShowDialog($form)
                [pscustomobject]@{ Accepted = ($r -eq [System.Windows.Forms.DialogResult]::OK); Path = [string]$od.FileName }
            } finally { $od.Dispose() }
        }
        if ($null -eq $dlg -or -not $dlg.Accepted -or [string]::IsNullOrWhiteSpace([string]$dlg.Path)) { return }
        $res = & $importPackHelper ([string]$dlg.Path)
        if (-not $res.Success) {
            [System.Windows.Forms.MessageBox]::Show(
                $res.Error,
                (Get-AIOCursorText -Key 'common.error_title' -Fallback 'Error'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error
            ) | Out-Null
        }
    })

    $btnImportFolder.Add_Click({
        $desc = Get-AIOCursorText -Key 'cursores.dlg_folder_desc' -Fallback 'Select folder containing cursor pack (.inf or .cur/.ani files)'
        $dlg = if (Get-Command -Name 'Invoke-AIOIsolatedFileDialog' -ErrorAction SilentlyContinue) {
            Invoke-AIOIsolatedFileDialog -Mode 'Folder' -Description $desc -Owner $form
        } else {
            $fb = New-Object System.Windows.Forms.FolderBrowserDialog
            try {
                $fb.Description = $desc
                $r = $fb.ShowDialog($form)
                [pscustomobject]@{ Accepted = ($r -eq [System.Windows.Forms.DialogResult]::OK); Path = [string]$fb.SelectedPath }
            } finally { $fb.Dispose() }
        }
        if ($null -eq $dlg -or -not $dlg.Accepted -or [string]::IsNullOrWhiteSpace([string]$dlg.Path)) { return }
        $res = & $importPackHelper ([string]$dlg.Path)
        if (-not $res.Success) {
            [System.Windows.Forms.MessageBox]::Show(
                $res.Error,
                (Get-AIOCursorText -Key 'common.error_title' -Fallback 'Error'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error
            ) | Out-Null
        }
    })

    $btnDeleteScheme.Add_Click({
        $sName = $txtSchemeName.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($sName)) { return }
        $activeLabel = Get-AIOCursorText -Key 'cursores.scheme_active_item' -Fallback '(Current image active scheme)'
        if ($sName -eq $activeLabel) { return }
        if ($sName -match '(?i)^Windows (Default|Aero|Black|Inverted|Standard|Magnified)') {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOCursorText -Key 'cursores.err_delete_builtin' -Fallback 'Built-in Windows schemes cannot be deleted.'),
                (Get-AIOCursorText -Key 'common.warning_title' -Fallback 'Warning'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }
        $ans = [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOCursorText -Key 'cursores.msg_confirm_delete' -FormatArgs @($sName) -Fallback "Delete custom scheme '$sName' and its copied folder?"),
            (Get-AIOCursorText -Key 'common.warning_title' -Fallback 'Warning'),
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question
        )
        if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        if ($importedSchemes.Contains($sName)) {
            $importedSchemes.Remove($sName)
            & $syncInjectAllOption
        }
        $delRes = Remove-AIOOfflineCursorScheme -MountDir $MountDir -SchemeName $sName -RemoveFiles -RegistryRoot $RegistryRoot -SoftwareSubKey $SoftwareSubKey -UserSubKey $UserSubKey
        if ($delRes.Success) {
            & $loadOfflineState ''
            $lblStatus.Text = Get-AIOCursorText -Key 'cursores.status_deleted' -FormatArgs @($sName) -Fallback "Deleted scheme '$sName'."
            $lblStatus.ForeColor = $uiCyan
        }
    })

    $btnAssignRole.Add_Click({
        if ($dgvRoles.SelectedRows.Count -eq 0) { return }
        $roleName = [string]$dgvRoles.SelectedRows[0].Tag
        $filter = Get-AIOCursorText -Key 'cursores.dlg_cursor_filter' -Fallback 'Windows Cursors (*.cur;*.ani)|*.cur;*.ani'
        $title = Get-AIOCursorText -Key 'cursores.dlg_cursor_title' -FormatArgs @($roleName) -Fallback "Select cursor file for $roleName"
        $dlg = if (Get-Command -Name 'Invoke-AIOIsolatedFileDialog' -ErrorAction SilentlyContinue) {
            Invoke-AIOIsolatedFileDialog -Mode 'OpenFile' -Title $title -Filter $filter -Owner $form
        } else {
            $od = New-Object System.Windows.Forms.OpenFileDialog
            try {
                $od.Title = $title
                $od.Filter = $filter
                $r = $od.ShowDialog($form)
                [pscustomobject]@{ Accepted = ($r -eq [System.Windows.Forms.DialogResult]::OK); Path = [string]$od.FileName }
            } finally { $od.Dispose() }
        }
        if ($null -eq $dlg -or -not $dlg.Accepted -or [string]::IsNullOrWhiteSpace([string]$dlg.Path)) { return }
        $chk = Test-AIOCursorBinaryFile -Path ([string]$dlg.Path)
        if (-not $chk.IsValid) {
            [System.Windows.Forms.MessageBox]::Show(
                $chk.Error,
                (Get-AIOCursorText -Key 'common.error_title' -Fallback 'Error'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error
            ) | Out-Null
            return
        }
        $currentRoleMap[$roleName] = [string]$dlg.Path
        & $syncCurrentRoleMapToImported
        & $renderRolesGrid
    })

    $btnClearRole.Add_Click({
        if ($dgvRoles.SelectedRows.Count -eq 0) { return }
        $roleName = [string]$dgvRoles.SelectedRows[0].Tag
        $currentRoleMap[$roleName] = ''
        & $syncCurrentRoleMapToImported
        & $renderRolesGrid
    })

    $btnClearAllRoles.Add_Click({
        foreach ($r in $rolesDef) { $currentRoleMap[$r.RegName] = '' }
        & $syncCurrentRoleMapToImported
        & $renderRolesGrid
    })

    $btnApply.Add_Click({
        $sName = $txtSchemeName.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($sName)) { $sName = 'CustomCursors' }
        $selSize = if ($cmbSize.SelectedIndex -ge 0 -and $cmbSize.SelectedIndex -lt $sizeOptions.Count) { [int]$sizeOptions[$cmbSize.SelectedIndex] } else { 0 }
        $selShadow = switch ($cmbShadow.SelectedIndex) {
            1 { 'Enabled' }
            2 { 'Disabled' }
            default { 'Unchanged' }
        }

        if ($chkInjectAllImported.Checked -and $importedSchemes.Count -gt 1) {
            $keys = @($importedSchemes.Keys)
            $totalCount = $keys.Count
            $appliedOk = New-Object 'System.Collections.Generic.List[string]'
            $failedNames = New-Object 'System.Collections.Generic.List[string]'
            $totalCopied = 0
            $selectedWasInBatch = $false
            $prevCursor = $form.Cursor
            $btnApply.Enabled = $false
            $btnClose.Enabled = $false
            $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
            try {
                $idx = 0
                foreach ($kn in $keys) {
                    $idx++
                    $lblStatus.Text = Get-AIOCursorText -Key 'cursores.status_applying_batch' -FormatArgs @($idx, $totalCount, $kn) -Fallback "Injecting pack $idx/$totalCount`: $kn..."
                    $lblStatus.ForeColor = $uiCyan
                    [System.Windows.Forms.Application]::DoEvents()

                    $isSel = [string]::Equals($kn, $sName, [System.StringComparison]::OrdinalIgnoreCase)
                    if ($isSel) { $selectedWasInBatch = $true }
                    $mapToApply = if ($isSel) { $currentRoleMap } else { $importedSchemes[$kn] }
                    $bRes = Invoke-AIOApplyOfflineCursors `
                        -MountDir $MountDir `
                        -SchemeName $kn `
                        -RoleMap $mapToApply `
                        -CursorBaseSize $(if ($isSel) { $selSize } else { 0 }) `
                        -PointerShadow $(if ($isSel) { $selShadow } else { 'Unchanged' }) `
                        -RegisterScheme $(if ($isSel) { $chkRegister.Checked } else { $true }) `
                        -ActivateScheme $(if ($isSel) { $chkActivate.Checked } else { $false }) `
                        -ApplyToLogonScreen $(if ($isSel) { $chkLogon.Checked } else { $false }) `
                        -RegistryRoot $RegistryRoot `
                        -SoftwareSubKey $SoftwareSubKey `
                        -UserSubKey $UserSubKey `
                        -DefaultUserSubKey $DefaultUserSubKey `
                        -UserDesktopSubKey $UserDesktopSubKey
                    if ($bRes.Success) {
                        [void]$appliedOk.Add($kn)
                        $totalCopied += $bRes.CopiedFiles.Count
                    } else {
                        [void]$failedNames.Add("${kn}: $($bRes.Error)")
                    }
                }

                if (-not $selectedWasInBatch) {
                    $extraRes = Invoke-AIOApplyOfflineCursors `
                        -MountDir $MountDir `
                        -SchemeName $sName `
                        -RoleMap $currentRoleMap `
                        -CursorBaseSize $selSize `
                        -PointerShadow $selShadow `
                        -RegisterScheme:($chkRegister.Checked) `
                        -ActivateScheme:($chkActivate.Checked) `
                        -ApplyToLogonScreen:($chkLogon.Checked) `
                        -RegistryRoot $RegistryRoot `
                        -SoftwareSubKey $SoftwareSubKey `
                        -UserSubKey $UserSubKey `
                        -DefaultUserSubKey $DefaultUserSubKey `
                        -UserDesktopSubKey $UserDesktopSubKey
                    if ($extraRes.Success) {
                        [void]$appliedOk.Add($sName)
                        $totalCopied += $extraRes.CopiedFiles.Count
                    } else {
                        [void]$failedNames.Add("${sName}: $($extraRes.Error)")
                    }
                }
            } finally {
                $form.Cursor = $prevCursor
                $btnApply.Enabled = $true
                $btnClose.Enabled = $true
            }

            foreach ($doneName in $appliedOk) {
                if ($importedSchemes.Contains($doneName)) {
                    $importedSchemes.Remove($doneName)
                }
            }
            & $syncInjectAllOption
            & $loadOfflineState $sName

            if ($failedNames.Count -eq 0) {
                $msg = Get-AIOCursorText -Key 'cursores.msg_applied_batch_ok' -FormatArgs @($appliedOk.Count, $totalCopied, $sName) -Fallback "Batch injection completed. Applied: $($appliedOk.Count). Copied: $totalCopied."
                $lblStatus.Text = ($msg -replace '\r?\n', ' | ')
                $lblStatus.ForeColor = $uiGreen
                [System.Windows.Forms.MessageBox]::Show(
                    $msg,
                    (Get-AIOCursorText -Key 'common.info_title' -Fallback 'Information'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Information
                ) | Out-Null
            } else {
                $msg = Get-AIOCursorText -Key 'cursores.msg_applied_batch_partial' -FormatArgs @($appliedOk.Count, $failedNames.Count, $totalCopied, $sName) -Fallback "Batch injection finished with warnings. Applied: $($appliedOk.Count). Failed: $($failedNames.Count)."
                $lblStatus.Text = ($msg -replace '\r?\n', ' | ')
                $lblStatus.ForeColor = $uiOrange
                [System.Windows.Forms.MessageBox]::Show(
                    $msg,
                    (Get-AIOCursorText -Key 'common.warning_title' -Fallback 'Warning'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Warning
                ) | Out-Null
            }
            return
        }

        $res = Invoke-AIOApplyOfflineCursors `
            -MountDir $MountDir `
            -SchemeName $sName `
            -RoleMap $currentRoleMap `
            -CursorBaseSize $selSize `
            -PointerShadow $selShadow `
            -RegisterScheme:($chkRegister.Checked) `
            -ActivateScheme:($chkActivate.Checked) `
            -ApplyToLogonScreen:($chkLogon.Checked) `
            -RegistryRoot $RegistryRoot `
            -SoftwareSubKey $SoftwareSubKey `
            -UserSubKey $UserSubKey `
            -DefaultUserSubKey $DefaultUserSubKey `
            -UserDesktopSubKey $UserDesktopSubKey

        if (-not $res.Success) {
            $lblStatus.Text = $res.Error
            $lblStatus.ForeColor = $uiTomato
            [System.Windows.Forms.MessageBox]::Show(
                $res.Error,
                (Get-AIOCursorText -Key 'common.error_title' -Fallback 'Error'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error
            ) | Out-Null
            return
        }

        if ($importedSchemes.Contains($sName)) {
            $importedSchemes.Remove($sName)
            & $syncInjectAllOption
        }
        $msg = Get-AIOCursorText -Key 'cursores.msg_applied_ok' -FormatArgs @($res.SchemeName, $res.CopiedFiles.Count, $res.RegisteredSystem, $res.ActivatedDefaultUser, $res.AppliedLogonScreen) -Fallback ("Applied scheme '{0}'. Copied: {1} file(s)." -f $res.SchemeName, $res.CopiedFiles.Count)
        $lblStatus.Text = $msg
        $lblStatus.ForeColor = $uiGreen
        & $loadOfflineState $res.SchemeName
        [System.Windows.Forms.MessageBox]::Show(
            $msg,
            (Get-AIOCursorText -Key 'common.info_title' -Fallback 'Information'),
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information
        ) | Out-Null
    })

    $btnClose.Add_Click({
        $form.Close()
    })

    $toolTip = if (Get-Command -Name 'New-AIOToolTip' -ErrorAction SilentlyContinue) {
        New-AIOToolTip
    } else {
        New-Object System.Windows.Forms.ToolTip
    }
    $toolTip.SetToolTip($cmbScheme, (Get-AIOCursorText -Key 'tips.cursores.cmbScheme' -Fallback 'Select an existing or imported cursor scheme.'))
    $toolTip.SetToolTip($txtSchemeName, (Get-AIOCursorText -Key 'tips.cursores.txtSchemeName' -Fallback 'Name used to register the cursor scheme and destination folder.'))
    $toolTip.SetToolTip($btnImportInfZip, (Get-AIOCursorText -Key 'tips.cursores.btnImportInfZip' -Fallback 'Import a cursor pack from an .inf file or .zip archive.'))
    $toolTip.SetToolTip($btnImportFolder, (Get-AIOCursorText -Key 'tips.cursores.btnImportFolder' -Fallback 'Import cursors from a folder containing .inf or .cur/.ani files.'))
    $toolTip.SetToolTip($btnAeroDefault, (Get-AIOCursorText -Key 'tips.cursores.btnAeroDefault' -Fallback 'Load the standard Windows Aero default cursor scheme.'))
    $toolTip.SetToolTip($btnDeleteScheme, (Get-AIOCursorText -Key 'tips.cursores.btnDeleteScheme' -Fallback 'Remove a custom injected scheme and its folder.'))
    $toolTip.SetToolTip($dgvRoles, (Get-AIOCursorText -Key 'tips.cursores.dgvRoles' -Fallback '17 official Windows pointer roles.'))
    $toolTip.SetToolTip($btnAssignRole, (Get-AIOCursorText -Key 'tips.cursores.btnAssignRole' -Fallback 'Assign a .cur or .ani file to the selected role.'))
    $toolTip.SetToolTip($btnClearRole, (Get-AIOCursorText -Key 'tips.cursores.btnClearRole' -Fallback 'Clear the selected role to use the system default.'))
    $toolTip.SetToolTip($btnClearAllRoles, (Get-AIOCursorText -Key 'tips.cursores.btnClearAllRoles' -Fallback 'Clear all 17 roles.'))
    $toolTip.SetToolTip($cmbSize, (Get-AIOCursorText -Key 'tips.cursores.cmbSize' -Fallback 'Default pointer base size (CursorBaseSize).'))
    $toolTip.SetToolTip($cmbShadow, (Get-AIOCursorText -Key 'tips.cursores.cmbShadow' -Fallback 'Enable or disable mouse pointer shadow.'))
    $toolTip.SetToolTip($chkRegister, (Get-AIOCursorText -Key 'tips.cursores.chkRegister' -Fallback 'Register scheme in Control Panel Mouse settings.'))
    $toolTip.SetToolTip($chkActivate, (Get-AIOCursorText -Key 'tips.cursores.chkActivate' -Fallback 'Set as active default scheme for new users.'))
    $toolTip.SetToolTip($chkLogon, (Get-AIOCursorText -Key 'tips.cursores.chkLogon' -Fallback 'Also apply to logon/lock screen (.DEFAULT).'))
    $toolTip.SetToolTip($chkInjectAllImported, (Get-AIOCursorText -Key 'tips.cursores.chkInjectAll' -Fallback 'Copy and register all imported packs in batch, activating only the selected scheme.'))
    $toolTip.SetToolTip($btnApply, (Get-AIOCursorText -Key 'tips.cursores.btnApply' -Fallback 'Copy cursor files and save settings to the offline image.'))
    $toolTip.SetToolTip($btnClose, (Get-AIOCursorText -Key 'tips.cursores.btnClose' -Fallback 'Close this window.'))
    if (Get-Command -Name 'Initialize-AIOFormToolTips' -ErrorAction SilentlyContinue) {
        Initialize-AIOFormToolTips -Form $form -ToolTip $toolTip
    }

    & $loadOfflineState ''

    $disposeAction = {
        try { $aniTimer.Stop(); $aniTimer.Dispose() } catch {}
        & $clearPreviewBitmap
        if ($null -ne $checkerBmp) { try { $checkerBmp.Dispose() } catch {} }
        if ($null -ne $toolTip) { try { $toolTip.Dispose() } catch {} }
        foreach ($f in $ownedFonts) { if ($null -ne $f) { try { $f.Dispose() } catch {} } }
        foreach ($td in $importedTempDirs) {
            if (-not [string]::IsNullOrWhiteSpace($td) -and (Test-Path -LiteralPath $td)) {
                Remove-Item -LiteralPath $td -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        $importedTempDirs.Clear()
        if ($null -ne $form) { try { $form.Dispose() } catch {} }
    }

    $uiObj = [pscustomobject]@{
        Form              = $form
        Grid              = $dgvRoles
        SchemeCombo       = $cmbScheme
        SchemeNameTextBox = $txtSchemeName
        SizeCombo         = $cmbSize
        ShadowCombo       = $cmbShadow
        RegisterCheckBox  = $chkRegister
        ActivateCheckBox  = $chkActivate
        LogonCheckBox     = $chkLogon
        InjectAllCheckBox = $chkInjectAllImported
        PreviewPictureBox = $picPreview
        StatusLabel       = $lblStatus
        ImportPack        = $importPackHelper
        Dispose           = $disposeAction
    }

    if ($null -ne $OnReady) {
        try {
            & $OnReady $uiObj
        } finally {
            & $disposeAction
        }
        return
    }
    return $uiObj
}

function Show-Cursores-GUI {
    [CmdletBinding()]
    param()

    if ($Script:IMAGE_MOUNTED -eq 0 -or [string]::IsNullOrWhiteSpace([string]$Script:MOUNT_DIR)) {
        [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOCursorText -Key 'drivers.mount_first' -Fallback 'Please mount an image first.'),
            (Get-AIOCursorText -Key 'common.error_title' -Fallback 'Error'),
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
        return
    }

    Write-AIOCursorLog -LogLevel INFO -Message 'Mounting offline registry hives (SOFTWARE, USER, DEFAULT)...'
    if (-not (Mount-Hives -Hives @('SOFTWARE', 'USER', 'DEFAULT'))) {
        return
    }

    $hivesUnmounted = $false
    try {
        New-CursoresForm -MountDir $Script:MOUNT_DIR -OnReady {
            param($ui)
            [void]$ui.Form.ShowDialog()
        }
    } finally {
        if (-not $hivesUnmounted) {
            try {
                Unmount-Hives
                $hivesUnmounted = $true
            } catch {
                Write-AIOCursorLog -LogLevel WARN -Message "Error unmounting hives: $($_.Exception.Message)"
            }
        }
    }
}
