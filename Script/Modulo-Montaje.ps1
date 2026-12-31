# =================================================================
#  Modulo-Montaje
#
#  CONTENIDO   : Select-WindowsMediaSource, Mount-Image, 
#                Unmount-Image, Reload-Image
#  DEPENDENCIAS DEL NUCLEO (heredadas via dot-source):
#    - Write-Log              : registro de eventos
#    - $Script:IMAGE_MOUNTED  : estado de montaje (0 = sin imagen, 1 = WIM, 2 = VHD)
#    - $Script:MOUNT_DIR      : ruta al punto de montaje activo
#    - $Script:WIM_FILE_PATH  : ruta del archivo de imagen base
#    - $Script:MOUNTED_INDEX  : indice WIM montado
#    - Select-PathDialog      : ui para seleccion de rutas
#    - Get-UnusedDriveLetter  : deteccion de unidades libres para VHD
#    - Unmount-Hives          : desmontar colmenas offline del registro
#  CARGA       : . "$PSScriptRoot\Modulo-Montaje.ps1"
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

# =============================================
#  FUNCIONES DE ACCION (Montaje/Desmontaje)
# =============================================
# dism.exe nativo del anfitrion. En un proceso de 32 bits sobre Windows de 64 bits,
# System32 se redirige a SysWOW64; Sysnative evita ese redireccionamiento.
function Get-AIOMountNativeDismPath {
    $systemFolder = if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) { 'Sysnative' } else { 'System32' }
    if (-not [string]::IsNullOrWhiteSpace($env:SystemRoot)) {
        $exe = Join-Path $env:SystemRoot "$systemFolder\dism.exe"
        if (Test-Path -LiteralPath $exe -PathType Leaf) { return $exe }
    }
    return 'dism.exe'
}

# Consultas DISM: conservar por separado el texto y el codigo de salida.
# /English hace que el analisis no dependa del idioma del Windows anfitrion.
function Invoke-AIOMountDismQuery {
    param([Parameter(Mandatory = $true)][string[]]$Arguments)

    $ErrorActionPreference = 'Continue'
    $PSNativeCommandUseErrorActionPreference = $false
    $global:LASTEXITCODE = $null
    $dismExe = Get-AIOMountNativeDismPath
    $lines = @(& $dismExe @Arguments /English 2>&1 | ForEach-Object { $_.ToString() })
    $exitCode = $global:LASTEXITCODE
    if ($null -eq $exitCode) { throw (Get-AIOString 'errors.e487') }
    [pscustomobject]@{ ExitCode = [int]$exitCode; Lines = $lines }
}

function ConvertTo-AIOMountPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    $value = $Path.Trim()
    if ($value.StartsWith('\\?\UNC\', [StringComparison]::OrdinalIgnoreCase)) {
        $value = '\\' + $value.Substring(8)
    } elseif ($value.StartsWith('\\?\') -and $value.Length -ge 7 -and $value.Substring(4) -match '^[A-Za-z]:\\') {
        $value = $value.Substring(4)
    } elseif ($value.StartsWith('\\?\')) {
        return $value.Replace('/', '\').TrimEnd('\')
    }
    return [IO.Path]::GetFullPath($value).Replace('/', '\').TrimEnd('\')
}

function ConvertFrom-AIOMountedImageInfo {
    param([AllowEmptyCollection()][string[]]$Lines)
    $entry = $null
    foreach ($line in $Lines) {
        if ($line -match '^\s*Mount Dir\s*:\s*(.+?)\s*$') {
            if ($null -ne $entry) { [pscustomobject]$entry }
            $entry = [ordered]@{ MountDir = $matches[1]; ImageFile = ''; ImageIndex = 0; ReadWrite = ''; Status = '' }
        } elseif ($null -ne $entry) {
            if ($line -match '^\s*Image File\s*:\s*(.+?)\s*$') { $entry.ImageFile = $matches[1] }
            elseif ($line -match '^\s*Image Index\s*:\s*(\d+)\s*$') { $entry.ImageIndex = [int]$matches[1] }
            elseif ($line -match '^\s*Mounted Read/Write\s*:\s*(.+?)\s*$') { $entry.ReadWrite = $matches[1] }
            elseif ($line -match '^\s*Status\s*:\s*(.+?)\s*$') { $entry.Status = $matches[1] }
        }
    }
    if ($null -ne $entry) { [pscustomobject]$entry }
}

function Get-AIOMountedImages {
    $query = Invoke-AIOMountDismQuery -Arguments @('/Get-MountedImageInfo')
    if ($query.ExitCode -ne 0) {
        throw (Get-AIOString 'errors.e480' -FormatArgs @(($query.ExitCode), ($query.Lines -join [Environment]::NewLine)))
    }
    ConvertFrom-AIOMountedImageInfo -Lines $query.Lines
}

function Get-AIOMountForPath {
    param([AllowEmptyCollection()][object[]]$Mounts, [string]$Path)
    $target = ConvertTo-AIOMountPath -Path $Path
    if (-not $target) { return }
    $found = @($Mounts | Where-Object { (ConvertTo-AIOMountPath -Path $_.MountDir) -eq $target })
    if ($found.Count -gt 1) { throw (Get-AIOString 'errors.e033' -FormatArgs @($Path)) }
    if ($found.Count -eq 1) { return $found[0] }
}

function Get-AIOWimIndexes {
    param([Parameter(Mandatory = $true)][string]$ImagePath)
    if (-not (Test-Path -LiteralPath $ImagePath -PathType Leaf)) { throw (Get-AIOString 'errors.e393' -FormatArgs @($ImagePath)) }
    $query = Invoke-AIOMountDismQuery -Arguments @('/Get-WimInfo', "/WimFile:$ImagePath")
    # La lista es salida de pantalla, nunca el valor de retorno del menu.
    $query.Lines | Out-Host
    if ($query.ExitCode -ne 0) { throw (Get-AIOString 'errors.e051' -FormatArgs @(($query.ExitCode))) }
    $indexes = @($query.Lines | ForEach-Object {
        if ($_ -match '^\s*Index\s*:\s*(\d+)\s*$') { [int]$matches[1] }
    } | Sort-Object -Unique)
    if ($indexes.Count -eq 0) { throw (Get-AIOString 'errors.e043') }
    return $indexes
}

# =============================================
#  HELPERS VISUALES (Montaje / Desmontaje)
# =============================================
function Format-AIOMountBytes {
    param([int64]$Bytes)
    if ($Bytes -lt 0) { return '' }
    $ci = [System.Globalization.CultureInfo]::InvariantCulture
    if ($Bytes -ge 1GB) { return ([string]::Format($ci, '{0:0.00} GB', ($Bytes / 1GB))) }
    if ($Bytes -ge 1MB) { return ([string]::Format($ci, '{0:0.0} MB', ($Bytes / 1MB))) }
    if ($Bytes -ge 1KB) { return ([string]::Format($ci, '{0:0.0} KB', ($Bytes / 1KB))) }
    return "$Bytes B"
}

function Write-AIOMountBanner {
    param(
        [Parameter(Mandatory = $true)][string]$Title,
        [string]$Subtitle = '',
        [ConsoleColor]$BorderColor = [ConsoleColor]::Cyan,
        [ConsoleColor]$TitleColor = [ConsoleColor]::Cyan,
        [int]$Width = 76
    )
    $cleanTitle = $Title.Trim()
    $sep = '=' * $Width
    Write-Host $sep -ForegroundColor $BorderColor
    $titlePad = [Math]::Max(0, [int][Math]::Floor(($Width - $cleanTitle.Length) / 2))
    Write-Host ((' ' * $titlePad) + $cleanTitle) -ForegroundColor $TitleColor
    if (-not [string]::IsNullOrWhiteSpace($Subtitle)) {
        $cleanSub = $Subtitle.Trim()
        $subPad = [Math]::Max(0, [int][Math]::Floor(($Width - $cleanSub.Length) / 2))
        Write-Host ((' ' * $subPad) + $cleanSub) -ForegroundColor Gray
    }
    Write-Host $sep -ForegroundColor $BorderColor
}

function Write-AIOMountField {
    param(
        [Parameter(Mandatory = $true)][string]$Label,
        [AllowEmptyString()][string]$Value = '',
        [ConsoleColor]$ValueColor = [ConsoleColor]::White,
        [int]$LabelWidth = 18
    )
    $paddedLabel = $Label.PadRight($LabelWidth)
    Write-Host "  $paddedLabel : " -ForegroundColor Gray -NoNewline
    Write-Host $Value -ForegroundColor $ValueColor
}

function ConvertFrom-AIOMountWimInfo {
    param([AllowEmptyCollection()][string[]]$Lines)

    $entries = New-Object 'System.Collections.Generic.List[object]'
    $current = $null

    foreach ($line in @($Lines)) {
        if ($null -eq $line) { continue }
        if ($line -match '^\s*Index\s*:\s*(\d+)\s*$') {
            if ($null -ne $current) { [void]$entries.Add($current) }
            $current = [pscustomobject]@{
                Index       = [int]$matches[1]
                Name        = ''
                Description = ''
                SizeBytes   = -1L
                SizeText    = ''
            }
            continue
        }
        if ($null -eq $current) { continue }

        if ($line -match '^\s*Name\s*:\s*(.*)$') {
            $current.Name = $matches[1].Trim()
        } elseif ($line -match '^\s*Description\s*:\s*(.*)$') {
            $current.Description = $matches[1].Trim()
        } elseif ($line -match '^\s*Size\s*:\s*([\d,\.\s]+)\s*bytes\s*$') {
            $digits = $matches[1] -replace '[^\d]', ''
            [int64]$parsedBytes = 0
            if ([int64]::TryParse($digits, [ref]$parsedBytes)) {
                $current.SizeBytes = $parsedBytes
                $current.SizeText = Format-AIOMountBytes -Bytes $parsedBytes
            }
        }
    }
    if ($null -ne $current) { [void]$entries.Add($current) }

    foreach ($entry in $entries) {
        if ([string]::IsNullOrWhiteSpace($entry.Name)) {
            $entry.Name = if (-not [string]::IsNullOrWhiteSpace($entry.Description)) { $entry.Description } else { "Index #$($entry.Index)" }
        }
    }

    return @($entries | Sort-Object Index)
}

function Get-AIOMountWimIndexEntries {
    param([Parameter(Mandatory = $true)][string]$ImagePath)
    if (-not (Test-Path -LiteralPath $ImagePath -PathType Leaf)) { throw (Get-AIOString 'errors.e393' -FormatArgs @($ImagePath)) }
    $query = Invoke-AIOMountDismQuery -Arguments @('/Get-WimInfo', "/WimFile:$ImagePath")
    if ($query.ExitCode -ne 0) { throw (Get-AIOString 'errors.e051' -FormatArgs @(($query.ExitCode))) }
    $entries = @(ConvertFrom-AIOMountWimInfo -Lines $query.Lines)
    if ($entries.Count -eq 0) { throw (Get-AIOString 'errors.e043') }
    return $entries
}

function Select-AIOMountWimIndexInteractive {
    param(
        [Parameter(Mandatory = $true)][object[]]$Entries,
        [Parameter(Mandatory = $true)][string]$SectionTitle
    )

    $maxLabelLen = 0
    foreach ($e in $Entries) {
        $lbl = "[$($e.Index)] $($e.Name)"
        if ($lbl.Length -gt $maxLabelLen) { $maxLabelLen = $lbl.Length }
    }
    $padTarget = [Math]::Min(54, ($maxLabelLen + 2))

    $menuItems = New-Object 'System.Collections.Generic.List[object]'
    [void]$menuItems.Add(@{ Type = 'Header'; Text = ("  " + $SectionTitle.Trim()); Color = 'Cyan' })
    foreach ($e in $Entries) {
        $baseLabel = "[$($e.Index)] $($e.Name)"
        $displayLabel = if ($e.SizeText -and $baseLabel.Length -lt $padTarget) { $baseLabel.PadRight($padTarget) } else { $baseLabel }
        $suffixText = if ($e.SizeText) { " ($($e.SizeText))" } else { '' }
        [void]$menuItems.Add(@{
            Value       = [string]$e.Index
            Label       = $displayLabel
            Suffix      = $suffixText
            SuffixColor = 'DarkGray'
            Color       = 'White'
        })
    }

    return [string](Show-AIOConsoleMenu -Items $menuItems.ToArray() -AllowBack -BackValue 'V' -SeparatorText ('-' * 76))
}

function Assert-AIOMountDirectoryAvailable {
    param([Parameter(Mandatory = $true)][string]$MountPath)
    $fullPath = [IO.Path]::GetFullPath($MountPath)
    if ((ConvertTo-AIOMountPath $fullPath) -eq (ConvertTo-AIOMountPath ([IO.Path]::GetPathRoot($fullPath)))) {
        throw (Get-AIOString 'errors.e348')
    }
    # Si falla la consulta, no se asume que la carpeta esta libre.
    $mounts = @(Get-AIOMountedImages)
    $registered = Get-AIOMountForPath -Mounts $mounts -Path $fullPath
    if ($null -ne $registered) { throw (Get-AIOString 'errors.e305' -FormatArgs @(($registered.Status))) }

    if (Test-Path -LiteralPath $fullPath) {
        $directory = Get-Item -LiteralPath $fullPath -Force -ErrorAction Stop
        if (-not $directory.PSIsContainer -or ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw (Get-AIOString 'errors.e185')
        }
        if ($null -ne (Get-ChildItem -LiteralPath $fullPath -Force -ErrorAction Stop | Select-Object -First 1)) {
            throw (Get-AIOString 'errors.e121' -FormatArgs @($fullPath))
        }
    } else {
        New-Item -Path $fullPath -ItemType Directory -ErrorAction Stop | Out-Null
    }
}

function ConvertFrom-AIOSkippedMountLog {
    param([AllowEmptyString()][string]$Text)
    $entry = $null
    foreach ($line in ($Text -split '\r?\n')) {
        if ($line -match 'Skipping invalid mounted image at:') {
            $entry = [ordered]@{ MountDir = ''; ImageFile = ''; ImageIndex = 0; ReadWrite = 'Unknown'; Status = 'Invalid'; Origin = 'Log DISM' }
        } elseif ($null -ne $entry) {
            if ($line -match '^\s*MountDir:\s*\[(.*)\]\s*$') { $entry.MountDir = $matches[1] }
            elseif ($line -match '^\s*WimPath:\s*\[(.*)\]\s*$') { $entry.ImageFile = $matches[1] }
            elseif ($line -match '^\s*Index:\s*\[(\d+)\]\s*$') { $entry.ImageIndex = [int]$matches[1] }
            elseif ($line -match '^\s*Mount Flags:') {
                if ($entry.MountDir -and $entry.ImageFile -and $entry.ImageIndex -gt 0) { [pscustomobject]$entry }
                $entry = $null
            } elseif ($line -match '^\d{4}-\d{2}-\d{2}\s') { $entry = $null }
        }
    }
}

function Get-AIOMountSnapshot {
    param([Parameter(Mandatory = $true)][string]$LogPath)
    $query = Invoke-AIOMountDismQuery -Arguments @('/Get-MountedImageInfo', "/LogPath:$LogPath")
    if ($query.ExitCode -ne 0) { throw (Get-AIOString 'errors.e238' -FormatArgs @(($query.ExitCode), ($query.Lines -join ' '))) }
    $entries = @(ConvertFrom-AIOMountedImageInfo -Lines $query.Lines)
    $logRead = $false; $logComplete = $false
    if (Test-Path -LiteralPath $LogPath -PathType Leaf) {
        $logText = Get-Content -LiteralPath $LogPath -Raw -ErrorAction Stop
        $logRead = $true
        $skippedEntries = @(ConvertFrom-AIOSkippedMountLog -Text $logText)
        $markers = [regex]::Matches([string]$logText, 'Skipping invalid mounted image at:', [Text.RegularExpressions.RegexOptions]::IgnoreCase).Count
        $logComplete = -not [string]::IsNullOrWhiteSpace($logText) -and $markers -eq $skippedEntries.Count
        foreach ($skipped in $skippedEntries) {
            if ($null -eq (Get-AIOMountForPath -Mounts $entries -Path $skipped.MountDir)) { $entries += $skipped }
        }
    }
    [pscustomobject]@{ Mounts = $entries; LogRead = $logRead; LogComplete = $logComplete; LogPath = $LogPath; Output = $query.Lines }
}

function Compare-AIOMountSnapshots {
    param([AllowEmptyCollection()][object[]]$Before, [AllowEmptyCollection()][object[]]$After)
    $gone = @(); $changed = @()
    foreach ($entry in $Before) {
        $current = Get-AIOMountForPath -Mounts $After -Path $entry.MountDir
        $sameImage = $null -ne $current -and $current.ImageIndex -eq $entry.ImageIndex -and
                     (ConvertTo-AIOMountPath $current.ImageFile) -eq (ConvertTo-AIOMountPath $entry.ImageFile)
        if (-not $sameImage) { $gone += $entry }
        if ($entry.Status -in @('OK', 'Needs Remount') -and
            (-not $sameImage -or $current.Status -ne $entry.Status -or $current.ReadWrite -ne $entry.ReadWrite)) {
            $changed += $entry
        }
    }
    [pscustomobject]@{
        NoLongerListed = $gone
        ProtectedChanged = $changed
        Pending = @($After | Where-Object { $_.Status -ne 'OK' })
    }
}

function Repair-InvalidMounts {
    # Elegir [8] autoriza la limpieza global de DISM. No se descartan sesiones.
    Clear-Host
    Write-AIOMountBanner -Title (Get-AIOString 'montaje.repair_title') -Subtitle (Get-AIOString 'montaje.repair_subtitle') -BorderColor Yellow -TitleColor Yellow
    Write-Host ""

    $report = [ordered]@{
        StartedUtc = [DateTime]::UtcNow.ToString('o'); FinishedUtc = $null
        Status = 'NoEjecutada'; CleanupExitCode = $null; Error = $null
        Before = @(); After = @(); Comparison = $null; BeforeLogRead = $false; AfterLogRead = $false; BeforeLogComplete = $false; AfterLogComplete = $false
    }
    $reportDir = $null
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        $root = if ($script:logDir) { $script:logDir } else { Join-Path (Split-Path -Parent $PSScriptRoot) 'Logs' }
        $reportDir = Join-Path $root ('Montajes_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '_' + [guid]::NewGuid().ToString('N'))
        New-Item -Path $reportDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
        Write-AIOWrappedHost ("  " + (Get-AIOString 'montaje.repair_step1').Trim()) -ForegroundColor Yellow
        $before = Get-AIOMountSnapshot -LogPath (Join-Path $reportDir 'Antes.log')
        $report.Before = @($before.Mounts); $report.BeforeLogRead = $before.LogRead; $report.BeforeLogComplete = $before.LogComplete
        $before.Mounts | Format-Table MountDir, ImageFile, ImageIndex, Status -AutoSize | Out-Host
        if (-not $before.LogComplete) { Write-AIOWrappedWarning (Get-AIOString 'montaje.repair_log_incomplete') }

        Write-AIOWrappedHost ("  " + (Get-AIOString 'montaje.repair_step2').Trim()) -ForegroundColor Yellow
        Write-AIOWrappedHost ("  " + (Get-AIOString 'montaje.repair_step2_note')) -ForegroundColor Gray
        Write-Host ('-' * 76) -ForegroundColor DarkGray
        Write-Log -LogLevel ACTION -Message "MountRepair: Cleanup-Mountpoints. Diagnostico: $reportDir"
        $global:LASTEXITCODE = $null
        $PSNativeCommandUseErrorActionPreference = $false
        $cleanupOutput = New-Object 'System.Collections.Generic.List[string]'
        $dismExe = Get-AIOMountNativeDismPath
        & $dismExe /Cleanup-Mountpoints /English "/LogPath:$(Join-Path $reportDir 'Limpieza.log')" 2>&1 | ForEach-Object {
            $line = $_.ToString(); [void]$cleanupOutput.Add($line); Write-Host $line
        }
        $report.CleanupExitCode = $global:LASTEXITCODE
        $cleanupOutput | Set-Content -LiteralPath (Join-Path $reportDir 'Salida_Limpieza.txt') -Encoding UTF8 -ErrorAction Stop
        if ($null -eq $report.CleanupExitCode) { throw (Get-AIOString 'errors.e488') }
        if ($report.CleanupExitCode -ne 0) { throw (Get-AIOString 'errors.e344' -FormatArgs @(($report.CleanupExitCode))) }

        Write-Host ""
        Write-AIOWrappedHost ("  " + (Get-AIOString 'montaje.repair_step3').Trim()) -ForegroundColor Yellow
        $report.Status = 'VerificacionPendiente'
        $after = Get-AIOMountSnapshot -LogPath (Join-Path $reportDir 'Despues.log')
        $report.After = @($after.Mounts); $report.AfterLogRead = $after.LogRead; $report.AfterLogComplete = $after.LogComplete
        $comparison = Compare-AIOMountSnapshots -Before $before.Mounts -After $after.Mounts
        $report.Comparison = $comparison
        $current = Get-AIOMountForPath -Mounts $after.Mounts -Path $Script:MOUNT_DIR
        $oldCurrent = Get-AIOMountForPath -Mounts $before.Mounts -Path $Script:MOUNT_DIR
        $selectedChanged = @($comparison.ProtectedChanged | Where-Object {
            (ConvertTo-AIOMountPath $_.MountDir) -eq (ConvertTo-AIOMountPath $Script:MOUNT_DIR)
        }).Count -gt 0
        if ($Script:IMAGE_MOUNTED -eq 1 -and $selectedChanged) {
            # Conservar archivo/indice para diagnostico, pero bloquear nuevas ediciones
            # sobre una sesion que desaparecio o fue sustituida por otro proceso.
            $Script:IMAGE_MOUNTED = 0; $Script:CachedControlSet = $null
            $Script:OfflineUserClassesPresent = $null
            $Script:AIODashboardCache = $null; $Script:ForceMenuRefresh = $false
            Write-AIOWrappedWarning (Get-AIOString 'montaje.repair_session_changed')
        } elseif ($Script:IMAGE_MOUNTED -eq 1 -and $null -eq $current -and $after.LogComplete -and
            ($null -eq $oldCurrent -or $oldCurrent.Status -eq 'Invalid')) {
            $Script:IMAGE_MOUNTED = 0; $Script:WIM_FILE_PATH = $null; $Script:MOUNTED_INDEX = $null
            $Script:CachedControlSet = $null
            $Script:OfflineUserClassesPresent = $null
            $Script:AIODashboardCache = $null; $Script:ForceMenuRefresh = $false
        }
        $report.Status = 'Completada'
        $needsReview = ($comparison.Pending.Count -gt 0 -or $comparison.ProtectedChanged.Count -gt 0 -or -not $before.LogComplete -or -not $after.LogComplete)
        if ($needsReview) {
            $report.Status = 'RequiereRevision'
            Write-AIOWrappedWarning (Get-AIOString 'montaje.repair_pending_warn')
        }
        if ($comparison.ProtectedChanged.Count -gt 0) {
            Write-AIOWrappedWarning (Get-AIOString 'montaje.repair_valid_changed')
        }
        $after.Mounts | Format-Table MountDir, ImageFile, ImageIndex, ReadWrite, Status -AutoSize | Out-Host
        foreach ($pending in $comparison.Pending) {
            if ($pending.Status -eq 'Needs Remount') {
                Write-AIOWrappedHost ("  " + (Get-AIOString 'montaje.repair_recoverable' $pending.MountDir)) -ForegroundColor Yellow
            } else {
                Write-AIOWrappedHost ("  " + (Get-AIOString 'montaje.repair_pending_item' $pending.MountDir $pending.Status)) -ForegroundColor Yellow
            }
        }
        $sw.Stop()
        Write-Host ""
        if ($needsReview) {
            Write-AIOMountBanner -Title (Get-AIOString 'montaje.repair_review_title') -BorderColor Yellow -TitleColor Yellow
        } else {
            Write-AIOMountBanner -Title (Get-AIOString 'montaje.repair_done_title') -BorderColor Green -TitleColor Green
        }
        Write-Host ""
        $statusText = if ($needsReview) { Get-AIOString 'montaje.repair_pending_warn' } else { Get-AIOString 'montaje.repair_ok' }
        $statusColor = if ($needsReview) { [ConsoleColor]::Yellow } else { [ConsoleColor]::Green }
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_status') -Value $statusText -ValueColor $statusColor
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_removed_count') -Value ([string]$comparison.NoLongerListed.Count) -ValueColor Cyan
        $pendingColor = if ($comparison.Pending.Count -gt 0) { [ConsoleColor]::Yellow } else { [ConsoleColor]::Green }
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_pending_count') -Value ([string]$comparison.Pending.Count) -ValueColor $pendingColor
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_elapsed') -Value $sw.Elapsed.ToString('hh\:mm\:ss') -ValueColor Cyan
    } catch {
        $sw.Stop()
        $report.Error = $_.Exception.Message
        if ($report.Status -ne 'VerificacionPendiente') { $report.Status = 'Fallida' }
        Write-Host ""
        Write-AIOMountBanner -Title (Get-AIOString 'montaje.repair_fail_title') -BorderColor Red -TitleColor Red
        Write-Host ""
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_status') -Value $report.Error -ValueColor Red
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_elapsed') -Value $sw.Elapsed.ToString('hh\:mm\:ss') -ValueColor Gray
        Write-Log -LogLevel ERROR -Message "MountRepair: $($report.Status): $($report.Error)"
    } finally {
        $report.FinishedUtc = [DateTime]::UtcNow.ToString('o')
        if ($reportDir) {
            try {
                $report | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $reportDir 'Informe.json') -Encoding UTF8 -ErrorAction Stop
                Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_report_dir') -Value $reportDir -ValueColor DarkGray
                Write-Log -LogLevel INFO -Message "MountRepair: Resultado $($report.Status). Informe: $reportDir"
            } catch { Write-AIOWrappedWarning (Get-AIOString 'montaje.repair_report_error' $_.Exception.Message) }
        }
        Write-Host ""
    }
}


# Identidad del archivo abierto y ruta efectiva. Dos letras o un enlace pueden nombrar el mismo objeto.
function Get-AIOFileIdentity {
    param([Parameter(Mandatory)][string]$Path)
    if (-not ('AIOFileIdentityV1' -as [type])) {
        Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;
public sealed class AIOFileIdentityV1 {
    public string Path, Id;
    [StructLayout(LayoutKind.Sequential)]
    struct FileInfo {
        public uint Attributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME Created, Accessed, Written;
        public uint Volume, SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
    }
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    static extern SafeFileHandle CreateFile(string path, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    static extern uint GetFinalPathNameByHandle(SafeFileHandle handle, StringBuilder buffer, uint capacity, uint flags);
    [DllImport("kernel32.dll", SetLastError=true)]
    static extern bool GetFileInformationByHandle(SafeFileHandle handle, out FileInfo info);
    public static AIOFileIdentityV1 Read(string path) {
        using (var handle=CreateFile(path,0,7,IntPtr.Zero,3,0x02000000,IntPtr.Zero)) {
            if (handle.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error());
            var buf=new StringBuilder(32768);
            uint n=GetFinalPathNameByHandle(handle,buf,(uint)buf.Capacity,1);
            if (n==0) n=GetFinalPathNameByHandle(handle,buf,(uint)buf.Capacity,0);
            FileInfo info;
            if (n==0 || n>=buf.Capacity || !GetFileInformationByHandle(handle,out info))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            return new AIOFileIdentityV1 {Path=buf.ToString(),Id=String.Format("{0:X8}:{1:X8}{2:X8}",info.Volume,info.IndexHigh,info.IndexLow)};
        }
    }
}
'@
    }
    [AIOFileIdentityV1]::Read([IO.Path]::GetFullPath($Path))
}

function Test-AIOPathWithin {
    param([string]$Path,[string]$Root)
    $separator = [IO.Path]::DirectorySeparatorChar
    $base = $Root.TrimEnd($separator)
    return ($Path.TrimEnd($separator) -ieq $base -or $Path.StartsWith($base + $separator,[StringComparison]::OrdinalIgnoreCase))
}

function Get-AIOOutputSnapshot {
    param([string]$Destination)
    if (Test-Path -LiteralPath $Destination -ErrorAction Stop) {
        $item = Get-Item -LiteralPath $Destination -Force -ErrorAction Stop
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw (Get-AIOString 'errors.e112' -FormatArgs @($Destination))
        }
        return [pscustomobject]@{Id=(Get-AIOFileIdentity $Destination).Id; Size=$item.Length; Written=$item.LastWriteTimeUtc.Ticks}
    }
}

function Publish-AIOVerifiedFile {
    param(
        [string]$Pending,
        [string]$Destination,
        $Previous,
        [int]$MaxAttempts = 6,
        [int]$BaseDelayMs = 400
    )
    $MaxAttempts = [Math]::Max(1, $MaxAttempts)
    $BaseDelayMs = [Math]::Max(50, $BaseDelayMs)

    $classifyLockError = {
        param($Exception)
        $inner = $Exception
        while ($inner -is [System.Management.Automation.MethodInvocationException] -and $inner.InnerException) {
            $inner = $inner.InnerException
        }
        $isSharingLock = ($inner -is [System.IO.IOException]) -and (
            $inner.HResult -eq -2147024864 -or
            $inner.HResult -eq -2147024863 -or
            $inner.Message -match 'being used by another process|siendo utilizado en otro proceso|sharing violation|infracci[oó]n de uso compartido'
        )
        $isTransientAccess = ($inner -is [System.UnauthorizedAccessException])
        return [pscustomobject]@{
            Inner             = $inner
            IsSharingLock     = $isSharingLock
            IsTransientAccess = $isTransientAccess
        }
    }

    if ($null -eq $Previous) {
        for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
            try {
                [IO.File]::Move($Pending, $Destination)
                return
            } catch {
                $errInfo = & $classifyLockError $_.Exception
                if (($errInfo.IsSharingLock -or $errInfo.IsTransientAccess) -and $attempt -lt $MaxAttempts) {
                    [GC]::Collect()
                    [GC]::WaitForPendingFinalizers()
                    Start-Sleep -Milliseconds ($BaseDelayMs * $attempt)
                    continue
                }
                if ($errInfo.IsSharingLock) {
                    throw (Get-AIOString 'montaje.err_publish_in_use' -FormatArgs @($Destination))
                }
                throw $errInfo.Inner
            }
        }
        return
    }

    # Todos los archivos estan en el mismo volumen. Conservar el respaldo hasta completar Replace.
    $backup = "$Pending.anterior"
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        $current = Get-AIOOutputSnapshot $Destination
        if (-not $current -or $current.Id -ne $Previous.Id -or $current.Size -ne $Previous.Size -or $current.Written -ne $Previous.Written) {
            throw (Get-AIOString 'errors.e115' -FormatArgs @($Destination))
        }
        try {
            [IO.File]::Replace($Pending, $Destination, $backup)
            break
        } catch {
            $errInfo = & $classifyLockError $_.Exception
            if (($errInfo.IsSharingLock -or $errInfo.IsTransientAccess) -and $attempt -lt $MaxAttempts) {
                [GC]::Collect()
                [GC]::WaitForPendingFinalizers()
                Start-Sleep -Milliseconds ($BaseDelayMs * $attempt)
                continue
            }
            if ($errInfo.IsSharingLock) {
                throw (Get-AIOString 'montaje.err_publish_in_use' -FormatArgs @($Destination))
            }
            throw $errInfo.Inner
        }
    }

    $backupRemoved = $false
    for ($rmAttempt = 1; $rmAttempt -le 3; $rmAttempt++) {
        try {
            if (-not (Test-Path -LiteralPath $backup)) {
                $backupRemoved = $true
                break
            }
            Remove-Item -LiteralPath $backup -Force -ErrorAction Stop
            $backupRemoved = $true
            break
        } catch {
            if ($rmAttempt -lt 3) {
                Start-Sleep -Milliseconds (300 * $rmAttempt)
            }
        }
    }
    if (-not $backupRemoved) {
        Write-AIOWrappedWarning (Get-AIOString 'montaje.backup_kept' $backup)
    }
}

function Get-AIOVerifiedVhdDisk {
    param([string]$Path)
    $vhd = Get-VHD -Path $Path -ErrorAction Stop
    if (-not $vhd.Attached -or $null -eq $vhd.DiskNumber -or [int]$vhd.DiskNumber -lt 0) { throw (Get-AIOString 'errors.e095') }
    $disk = Get-Disk -Number $vhd.DiskNumber -ErrorAction Stop
    $backing = Get-VHD -DiskNumber $disk.Number -ErrorAction Stop
    $hostPartition = Get-Partition -DriveLetter $env:SystemDrive[0] -ErrorAction Stop
    if ($null -eq $hostPartition.DiskNumber -or $disk.IsBoot -ne $false -or $disk.IsSystem -ne $false -or $disk.Number -eq $hostPartition.DiskNumber -or
        -not $disk.UniqueId -or (Get-AIOFileIdentity $backing.Path).Id -ne (Get-AIOFileIdentity $Path).Id) {
        throw (Get-AIOString 'errors.e517')
    }
    return $disk
}

function Get-AIOVerifiedVhdPartition {
    param($Disk,[int]$Number)
    $part = Get-Partition -DiskNumber $Disk.Number -PartitionNumber $Number -ErrorAction Stop
    if (-not $part.DriveLetter -or $part.IsBoot -or $part.IsSystem) { throw (Get-AIOString 'errors.e538') }
    $byLetter = Get-Partition -DriveLetter $part.DriveLetter -ErrorAction Stop
    if ($byLetter.DiskNumber -ne $Disk.Number -or $byLetter.PartitionNumber -ne $Number -or "$($part.DriveLetter):" -ieq $env:SystemDrive) {
        throw (Get-AIOString 'errors.e343')
    }
    return $part
}

function Restore-AIOVhdSession {
    $record = Join-Path (Split-Path -Parent $script:configFile) 'vhd-session.json'
    if (-not (Test-Path -LiteralPath $record -PathType Leaf)) { return }
    try {
        $saved = Get-Content -LiteralPath $record -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if ($null -eq $saved -or [string]::IsNullOrWhiteSpace([string]$saved.Path) -or -not (Test-Path -LiteralPath $saved.Path -PathType Leaf)) {
            Remove-Item -LiteralPath $record -Force -ErrorAction SilentlyContinue
            Write-Log -LogLevel INFO -Message "Sesion VHD previa descartada (archivo VHD ausente): $($saved.Path)."
            return
        }
        $vhdProbe = Get-VHD -Path $saved.Path -ErrorAction Stop
        if (-not $vhdProbe.Attached) {
            Remove-Item -LiteralPath $record -Force -ErrorAction SilentlyContinue
            Write-Log -LogLevel INFO -Message "Sesion VHD previa descartada (VHD ya desconectado): $($saved.Path)."
            return
        }
        $disk = Get-AIOVerifiedVhdDisk $saved.Path
        $part = Get-AIOVerifiedVhdPartition $disk $saved.Partition
        if ($saved.FileId -ne (Get-AIOFileIdentity $saved.Path).Id -or $saved.DiskId -ne $disk.UniqueId -or
            [string]$saved.Offset -ne [string]$part.Offset -or $saved.VolumeId -ne (Get-AIOFileIdentity "$($part.DriveLetter):\").Id) {
            throw (Get-AIOString 'errors.e336')
        }
        $Script:WIM_FILE_PATH = $saved.Path
        $Script:MOUNTED_INDEX = $part.PartitionNumber
        $Script:MOUNT_DIR = "$($part.DriveLetter):\"
        $Script:IMAGE_MOUNTED = 2
        Write-Log -LogLevel INFO -Message "Sesion VHD verificada: $($saved.Path) en $Script:MOUNT_DIR."
    } catch {
        $warnMsg = Get-AIOString 'montaje.vhd_session_unrecovered' $_.Exception.Message
        Write-Log -LogLevel WARN -Message $warnMsg
        Write-AIOWrappedWarning $warnMsg
    }
}

function Select-WindowsMediaSource {
    param(
        [string]$ExtractDir = ""
    )

    Write-Log -LogLevel INFO -Message "SourceSelector: Iniciando seleccion de fuente de medios (Solo ISO)."
    $SelectedPath = $null

    Add-Type -AssemblyName System.Windows.Forms

    # --- 1. SELECCION DE ISO ---
    $IsoPath = $null
    $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'OpenFile' -Filter (Get-AIOString 'montaje.iso_filter') -Title (Get-AIOString 'montaje.iso_dialog_title')
    if (-not $dlgRes.Accepted -or [string]::IsNullOrWhiteSpace($dlgRes.Path)) {
        Write-Log -LogLevel INFO -Message "SourceSelector: Usuario cancelo la seleccion de ISO."
        Write-Warning (Get-AIOString 'common.operation_cancelled')
        return $null
    }
    $IsoPath = $dlgRes.Path

    Write-Log -LogLevel INFO -Message "SourceSelector: ISO seleccionada -> $IsoPath"

    $isoSizeText = ''
    try {
        if (Test-Path -LiteralPath $IsoPath -PathType Leaf) {
            $isoSizeText = Format-AIOMountBytes -Bytes (Get-Item -LiteralPath $IsoPath -ErrorAction Stop).Length
        }
    } catch {}

    Clear-Host
    Write-AIOMountBanner -Title (Get-AIOString 'montaje.iso_banner_title') -Subtitle (Get-AIOString 'montaje.iso_banner_subtitle') -BorderColor Cyan -TitleColor Cyan
    Write-Host ""
    Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_iso_file') -Value $IsoPath -ValueColor Yellow
    if ($isoSizeText) {
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_file_size') -Value $isoSizeText -ValueColor Cyan
    }

    if ([string]::IsNullOrWhiteSpace($ExtractDir)) {
        $ExtractDir = Join-Path $parentDir "ISO_Extract"
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_extract_dir') -Value $ExtractDir -ValueColor Cyan
        Write-Host ""

        $isoDirItems = @(
            @{ Value = 'DEFAULT'; Label = (Get-AIOString 'montaje.iso_opt_default'); Color = 'Green' }
            @{ Value = 'CUSTOM';  Label = (Get-AIOString 'montaje.iso_opt_custom');  Color = 'Yellow'; SpaceAfter = $true }
        )
        $dirChoice = [string](Show-AIOConsoleMenu -Items $isoDirItems -AllowBack -BackValue 'V' -SeparatorText ('-' * 76))
        if ($dirChoice.ToUpper() -eq 'V') {
            Write-Log -LogLevel INFO -Message "SourceSelector: Usuario cancelo la extraccion de ISO en seleccion de destino."
            return $null
        }
        if ($dirChoice -eq 'CUSTOM') {
            $customExtract = Select-PathDialog -DialogType Folder -Title (Get-AIOString 'montaje.iso_custom_dialog')
            if ($customExtract) {
                $ExtractDir = $customExtract
                Write-Host ("  " + (Get-AIOString 'montaje.iso_new_path' $ExtractDir)) -ForegroundColor Green
                Write-Log -LogLevel INFO -Message "SourceSelector: El usuario cambio la ruta de extraccion a -> $ExtractDir"
            } else {
                Write-Host ("  " + (Get-AIOString 'montaje.iso_keep_path' $ExtractDir)) -ForegroundColor Gray
            }
        }
    } else {
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_extract_dir') -Value $ExtractDir -ValueColor Cyan
    }

    Write-Host ""
    Write-Host ('-' * 76) -ForegroundColor DarkGray
    Expand-AIOSelectedIso -IsoPath $IsoPath -ExtractDir $ExtractDir -ProgramDir $parentDir
}

function Expand-AIOSelectedIso {
    param([string]$IsoPath,[string]$ExtractDir,[string]$ProgramDir)
    $mountedHere = $false
    $progState = @{ Active = $false; LastWidth = 0; LastDrawMs = -500L }
    try {
        $base = [IO.Path]::GetFullPath($ExtractDir)
        if (-not (Test-Path -LiteralPath $base)) {
            $null = New-Item -Path $base -ItemType Directory -ErrorAction Stop
        }
        $baseId = Get-AIOFileIdentity $base
        $toolId = Get-AIOFileIdentity $ProgramDir
        $isoId = Get-AIOFileIdentity $IsoPath
        $rootId = Get-AIOFileIdentity ([IO.Path]::GetPathRoot($base))
        if ($baseId.Id -eq $rootId.Id -or (Test-AIOPathWithin $toolId.Path $baseId.Path) -or (Test-AIOPathWithin $isoId.Path $baseId.Path)) {
            throw (Get-AIOString 'errors.e215')
        }
        $mountResult = Get-DiskImage -ImagePath $IsoPath -ErrorAction Stop
        if (-not $mountResult.Attached) {
            $mountResult = Mount-DiskImage -ImagePath $IsoPath -PassThru -StorageType ISO -ErrorAction Stop
            $mountedHere = $true
        }
        $isoBase = ([IO.Path]::GetFileNameWithoutExtension($IsoPath) -replace '[^A-Za-z0-9._-]', '_').Trim(' ._-')
        if ([string]::IsNullOrWhiteSpace($isoBase) -or $isoBase -match '^(?i)(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$') {
            $isoBase = 'ISO'
        }
        if ($isoBase.Length -gt 20) { $isoBase = $isoBase.Substring(0, 20).TrimEnd(' ._-') }
        $folderStem = "{0}_{1}" -f $isoBase, (Get-Date -Format 'yyMMdd_HHmm')
        $ExtractDir = Join-Path $base $folderStem
        $suffix = 2
        while (Test-Path -LiteralPath $ExtractDir) {
            $ExtractDir = Join-Path $base ("{0}_{1}" -f $folderStem, $suffix)
            $suffix++
        }
        $null = New-Item -Path $ExtractDir -ItemType Directory -ErrorAction Stop
        # Pausa tactica de veterano
        Start-Sleep -Seconds 2

        $vol = $mountResult | Get-Volume -ErrorAction Stop
        if (@($vol).Count -ne 1 -or -not $vol.DriveLetter) { throw (Get-AIOString 'errors.e504') }

        $driveRoot = "$($vol.DriveLetter):\"

        # Inventario rapido previo para calcular porcentaje real por bytes (incluye install.wim/esd).
        $totalFiles = 0
        $totalBytes = 0L
        try {
            Get-ChildItem -LiteralPath $driveRoot -Recurse -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
                $totalFiles++
                $totalBytes += $_.Length
            }
        } catch {}

        Write-Host ""
        Write-Host (Get-AIOString 'montaje.iso_copying' $totalFiles ([Math]::Round($totalBytes / 1GB, 2))) -ForegroundColor Cyan
        Write-Log -LogLevel ACTION -Message "SourceSelector: Copiando contenido de $driveRoot a $ExtractDir via Robocopy (/A-:R /R:2 /W:2). Total=$totalFiles archivos, $totalBytes bytes."

        $barWidth = 24
        $isoFilesAbbr = Get-AIOString 'montaje.iso_files_abbr'
        $swCopy = [Diagnostics.Stopwatch]::StartNew()
        $renderProgress = {
            param([long]$BytesDone, [int]$FilesDone, [string]$CurrentFile, [switch]$Force)
            if (-not $Force -and ($swCopy.ElapsedMilliseconds - $progState.LastDrawMs) -lt 120) { return }
            $progState.LastDrawMs = $swCopy.ElapsedMilliseconds

            $pct = if ($totalBytes -gt 0) {
                [Math]::Min(100.0, [Math]::Max(0.0, ($BytesDone * 100.0) / $totalBytes))
            } elseif ($totalFiles -gt 0) {
                [Math]::Min(100.0, [Math]::Max(0.0, ($FilesDone * 100.0) / $totalFiles))
            } else { 0.0 }

            $filled = [int][Math]::Floor(($pct / 100.0) * $barWidth)
            if ($filled -gt $barWidth) { $filled = $barWidth }
            $barStr = ('#' * $filled) + ('-' * ($barWidth - $filled))
            $doneGB  = [Math]::Round($BytesDone / 1GB, 2)
            $totalGB = [Math]::Round($totalBytes / 1GB, 2)
            $elapsed = $swCopy.Elapsed.ToString('mm\:ss')
            $filesPart = if ($totalFiles -gt 0) { "$FilesDone/$totalFiles" } else { "$FilesDone" }
            $sizePart  = if ($totalBytes -gt 0) { ("{0:N2}/{1:N2} GB" -f $doneGB, $totalGB) } else { ("{0:N2} GB" -f $doneGB) }
            $fileSuffix = if ($CurrentFile) { " | $CurrentFile" } else { '' }
            $line = ("  [{0}] {1,5:N1}% | {2} | {3} {4} | {5}{6}" -f $barStr, $pct, $sizePart, $filesPart, $isoFilesAbbr, $elapsed, $fileSuffix)

            $availableWidth = 79
            try {
                $cw = $Host.UI.RawUI.WindowSize.Width
                if ($cw -gt 1) { $availableWidth = $cw - 1 }
            } catch {}
            if ($line.Length -gt $availableWidth) {
                $line = if ($availableWidth -gt 3) { $line.Substring(0, $availableWidth - 3) + '...' } else { $line.Substring(0, $availableWidth) }
            }
            $padWidth = [Math]::Min($availableWidth, [Math]::Max($progState.LastWidth, $line.Length))
            Write-Host ("`r" + $line.PadRight($padWidth)) -NoNewline
            $progState.LastWidth = $padWidth
            $progState.Active = $true
        }

        $completedBytes = 0L
        $currentFileSize = 0L
        $currentFileName = ''
        $currentFileAccounted = $true
        $copiedFiles = 0

        if (-not ('AIOMountProcReaderV1' -as [type])) {
            Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Diagnostics;
public sealed class AIOMountProcReaderV1 : IDisposable {
    public static string ErrProcessStart = "No se pudo iniciar robocopy.exe.";
    private readonly Process process;
    private bool started;
    private bool disposed;
    public readonly ConcurrentQueue<string> Lines = new ConcurrentQueue<string>();
    public AIOMountProcReaderV1(string fileName, string arguments) {
        process = new Process();
        process.StartInfo = new ProcessStartInfo {
            FileName = fileName, Arguments = arguments,
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardOutput = true, RedirectStandardError = true
        };
        process.OutputDataReceived += (s, e) => { if (e.Data != null) Lines.Enqueue(e.Data); };
        process.ErrorDataReceived  += (s, e) => { if (e.Data != null) Lines.Enqueue(e.Data); };
    }
    public void Start() {
        if (!process.Start()) throw new InvalidOperationException(ErrProcessStart);
        started = true;
        process.BeginOutputReadLine();
        process.BeginErrorReadLine();
    }
    public bool WaitForExit(int ms) { return process.WaitForExit(ms); }
    public void WaitForExit() { process.WaitForExit(); }
    public int ExitCode { get { return process.ExitCode; } }
    public void Dispose() {
        if (disposed) return;
        disposed = true;
        try {
            if (started) {
                try {
                    if (!process.HasExited) {
                        process.Kill();
                    }
                } catch (InvalidOperationException) {
                } catch (System.ComponentModel.Win32Exception) {
                }
                try {
                    process.WaitForExit(5000);
                } catch (InvalidOperationException) {
                }
            }
        } finally {
            process.Dispose();
        }
    }
}
'@
        }
        [AIOMountProcReaderV1]::ErrProcessStart = Get-AIOString 'montaje.err_robocopy_start'

        # /A-:R retira Solo Lectura al vuelo; /R:2 /W:2 evita reintentos infinitos;
        # lector asincrono para actualizar el reloj cada ~250 ms aunque Windows vacie cache.
        $liveBytes = 0L
        $dstQuoted = '"' + $ExtractDir.TrimEnd('\') + '"'
        $roboArgLine = "$driveRoot $dstQuoted /E /XJ /A-:R /R:2 /W:2 /BYTES /NC /NDL /NJH /NJS"
        $roboExit = $null
        $reader = New-Object AIOMountProcReaderV1('robocopy.exe', $roboArgLine)
        try {
            $reader.Start()
            $drainQueue = {
                $rawLine = $null
                while ($reader.Lines.TryDequeue([ref]$rawLine)) {
                    foreach ($seg in ($rawLine -split "`r`n|`r|`n")) {
                        if ([string]::IsNullOrWhiteSpace($seg)) { continue }
                        if ($seg -match '^\s*(\d+(?:[.,]\d+)?)%\s*$') {
                            $filePct = 0.0
                            $pctText = $Matches[1].Replace(',', '.')
                            if ([double]::TryParse($pctText, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$filePct)) {
                                if ($filePct -ge 100.0 -and -not $currentFileAccounted) {
                                    $completedBytes += $currentFileSize
                                    $liveBytes = $completedBytes
                                    $currentFileAccounted = $true
                                } elseif (-not $currentFileAccounted) {
                                    $liveBytes = $completedBytes + [long][Math]::Floor($currentFileSize * ($filePct / 100.0))
                                }
                            }
                        } elseif ($seg -match '^\s*(\d+)\s+(.+)$') {
                            if (-not $currentFileAccounted) {
                                $completedBytes += $currentFileSize
                                $currentFileAccounted = $true
                            }
                            $fileSize = 0L
                            [void][long]::TryParse($Matches[1], [ref]$fileSize)
                            $copiedFiles++
                            $currentFileSize = $fileSize
                            $currentFileName = [IO.Path]::GetFileName($Matches[2].Trim())
                            $currentFileAccounted = $false
                            $liveBytes = $completedBytes
                        }
                    }
                }
            }

            while (-not $reader.WaitForExit(250)) {
                . $drainQueue
                & $renderProgress -BytesDone $liveBytes -FilesDone $copiedFiles -CurrentFile $currentFileName
            }
            $reader.WaitForExit()
            . $drainQueue
            $roboExit = $reader.ExitCode
        } finally {
            $reader.Dispose()
        }
        if (-not $currentFileAccounted) {
            $completedBytes += $currentFileSize
            $currentFileAccounted = $true
        }
        $swCopy.Stop()
        if ($roboExit -in (0..7)) {
            $finalBytes = if ($totalBytes -gt 0) { $totalBytes } else { $completedBytes }
            $finalFiles = if ($totalFiles -gt 0) { $totalFiles } else { $copiedFiles }
            & $renderProgress -BytesDone $finalBytes -FilesDone $finalFiles -CurrentFile (Get-AIOString 'montaje.status_completed') -Force
        }
        if ($progState.Active) { Write-Host ''; $progState.Active = $false }
        if ($null -eq $roboExit -or $roboExit -notin (0..7)) {
            throw (Get-AIOString 'errors.e219' -FormatArgs @($roboExit, $ExtractDir))
        }
        $SelectedPath = $ExtractDir
        Write-AIOWrappedHost (Get-AIOString 'montaje.iso_extracted_ok' $copiedFiles ($completedBytes / 1GB) $swCopy.Elapsed.ToString('mm\:ss')) -ForegroundColor Green
        Write-Log -LogLevel INFO -Message "SourceSelector: Extraccion completada. Archivos=$copiedFiles, Bytes=$completedBytes, Tiempo=$($swCopy.Elapsed.ToString('mm\:ss')), Destino='$ExtractDir'."

    } catch {
        if ($progState.Active) { Write-Host ''; $progState.Active = $false }
        Write-Log -LogLevel ERROR -Message "SourceSelector: Fallo al procesar la ISO - $($_.Exception.Message)"
        Write-AIOWrappedWarning (Get-AIOString 'montaje.iso_extract_error' $_.Exception.Message)

        return $null
    } finally {
        if ($mountedHere) {
            for ($dismountTry = 1; $dismountTry -le 4; $dismountTry++) {
                try {
                    Dismount-DiskImage -ImagePath $IsoPath -ErrorAction Stop | Out-Null
                    break
                } catch {
                    if ($dismountTry -eq 4) {
                        Write-Log -LogLevel WARN -Message "SourceSelector: No se pudo desmontar la ISO '$IsoPath' tras 4 intentos: $($_.Exception.Message)"
                    } else {
                        Start-Sleep -Milliseconds 300
                    }
                }
            }
        }
    }

    return $SelectedPath
}

function Mount-Image {
    Clear-Host
    Write-Log -LogLevel INFO -Message "MountManager: Iniciando solicitud de montaje de imagen."

    if ($Script:IMAGE_MOUNTED -gt 0) {
        Write-Log -LogLevel WARN -Message "MountManager: Operacion cancelada. Ya existe una imagen montada en el entorno."
        Write-Warning (Get-AIOString 'montaje.already_mounted')
        Pause; return
    }

    # =======================================================
    #  SELECCION DE ORIGEN (Archivo individual vs ISO)
    # =======================================================
    Write-AIOMountBanner -Title (Get-AIOString 'montaje.banner_mount_title') -Subtitle (Get-AIOString 'montaje.banner_mount_subtitle') -BorderColor Cyan -TitleColor Cyan
    Write-Host ""
    Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_mount_dir') -Value $Script:MOUNT_DIR -ValueColor White
    Write-Host ""
    $sourceItems = @(
        @{
            Type  = 'Header'
            Text  = ("  " + (Get-AIOString 'montaje.source_question').Trim())
            Color = 'Cyan'
        }
        @{
            Value      = '1'
            Label      = (Get-AIOString 'montaje.source_opt1')
            Color      = 'White'
            Details    = @("   " + (Get-AIOString 'montaje.source_opt1_desc').Trim())
            SpaceAfter = $true
        }
        @{
            Value      = '2'
            Label      = (Get-AIOString 'montaje.source_opt2')
            Color      = 'Yellow'
            Details    = @("   " + (Get-AIOString 'montaje.source_opt2_desc').Trim())
            SpaceAfter = $true
        }
    )
    $sourceType = [string](Show-AIOConsoleMenu -Items $sourceItems -AllowBack -BackValue 'V' -SeparatorText ('-' * 76))

    if ($sourceType.ToUpper() -eq 'V') { return }

    $selectedImagePath = $null
    if ($sourceType -eq '2') {
        Write-Log -LogLevel INFO -Message "MountManager: Usuario eligio extraer desde ISO/Carpeta."

        $ExtractPath = Select-WindowsMediaSource
        if (-not $ExtractPath) {
            Write-Log -LogLevel INFO -Message "MountManager: Seleccion de fuente cancelada."
            return
        }

        # Auto-detectar la imagen del sistema operativo
        $wimPath = Join-Path $ExtractPath "sources\install.wim"
        $esdPath = Join-Path $ExtractPath "sources\install.esd"

        if (Test-Path -LiteralPath $wimPath) {
            $selectedImagePath = $wimPath
            Write-Host ("  " + (Get-AIOString 'montaje.iso_wim_found').Trim()) -ForegroundColor Green
        } elseif (Test-Path -LiteralPath $esdPath) {
            Clear-Host
            Write-AIOMountBanner -Title (Get-AIOString 'montaje.esd_detected_title') -BorderColor Red -TitleColor Yellow
            Write-Host ""
            Write-AIOWrappedHost ("  " + (Get-AIOString 'montaje.esd_detected_line1')) -ForegroundColor White
            Write-AIOWrappedHost ("  " + (Get-AIOString 'montaje.esd_detected_line2')) -ForegroundColor Gray
            Write-Host ""
            Write-Host ("  " + (Get-AIOString 'montaje.esd_solution_header')) -ForegroundColor Cyan
            Write-AIOWrappedHost ("  - " + (Get-AIOString 'montaje.esd_solution_line1')) -ForegroundColor White
            Write-AIOWrappedHost ("  - " + (Get-AIOString 'montaje.esd_solution_line2')) -ForegroundColor Gray
            Write-Host ""
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $esdPath -ValueColor Yellow
            Write-Host ""
            Write-Log -LogLevel WARN -Message "MountManager: install.esd detectado. Abortando montaje directo."
            Pause; return
        } else {
            Write-AIOWrappedWarning (Get-AIOString 'montaje.iso_no_install_found' $ExtractPath)
            Write-Log -LogLevel ERROR -Message "MountManager: No se encontro imagen base en la ISO extraida."
            Pause; return
        }

    } elseif ($sourceType -eq '1') {
        $path = Select-PathDialog -DialogType File -Title (Get-AIOString 'montaje.dialog_select_image') -Filter (Get-AIOString 'montaje.filter_supported')
        if ([string]::IsNullOrEmpty($path)) {
            Write-Log -LogLevel INFO -Message "MountManager: El usuario cancelo el dialogo de seleccion de archivo individual."
            Write-Warning (Get-AIOString 'common.operation_cancelled'); Pause; return
        }
        $selectedImagePath = $path
    } else {
        Write-Warning (Get-AIOString 'common.invalid_option')
        Pause; return
    }

    $extension = [System.IO.Path]::GetExtension($selectedImagePath).ToUpper()
    $selectedFileSizeText = ''
    try {
        if (Test-Path -LiteralPath $selectedImagePath -PathType Leaf) {
            $selectedFileSizeText = Format-AIOMountBytes -Bytes (Get-Item -LiteralPath $selectedImagePath -ErrorAction Stop).Length
        }
    } catch {}
    Write-Log -LogLevel INFO -Message "MountManager: Archivo seleccionado -> $selectedImagePath | Formato detectado: $extension"

    # =======================================================
    #  MODO VHD / VHDX (CON LA PAUSA TACTICA APLICADA)
    # =======================================================
    if ($extension -eq ".VHD" -or $extension -eq ".VHDX") {
        Clear-Host
        Write-AIOMountBanner -Title (Get-AIOString 'montaje.vhd_mode_title') -Subtitle (Get-AIOString 'montaje.vhd_mode_subtitle') -BorderColor Yellow -TitleColor Yellow
        Write-Host ""
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $selectedImagePath -ValueColor Yellow
        if ($selectedFileSizeText) {
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_file_size') -Value $selectedFileSizeText -ValueColor Cyan
        }
        Write-Host ""
        Write-Host ("  " + (Get-AIOString 'montaje.vhd_mode_line1')) -ForegroundColor Gray
        Write-Host ("  " + (Get-AIOString 'montaje.vhd_mode_line2')) -ForegroundColor Gray
        Write-Host ("  " + (Get-AIOString 'montaje.vhd_mode_line3')) -ForegroundColor Red
        Write-Host ""

        Write-Log -LogLevel INFO -Message "MountManager: Cambiando a motor de virtualizacion (Hyper-V/VHD). Solicitando confirmacion al usuario."
        $vhdConfirmItems = @(
            @{ Type = 'Header'; Text = ("  " + (Get-AIOString 'montaje.vhd_sec_confirm').Trim()); Color = 'Yellow' }
            @{ Value = 'ATTACH'; Label = (Get-AIOString 'montaje.vhd_opt_attach'); Color = 'Yellow' }
            @{ Value = 'CANCEL'; Label = (Get-AIOString 'montaje.vhd_opt_cancel'); Color = 'Green'; SpaceAfter = $true }
        )
        $vhdDecision = [string](Show-AIOConsoleMenu -Items $vhdConfirmItems -AllowBack -BackValue 'CANCEL' -SeparatorText ('-' * 76))
        if ($vhdDecision -ne 'ATTACH') {
            Write-Log -LogLevel INFO -Message "MountManager: El usuario aborto el montaje del disco virtual en la confirmacion."
            return
        }

        $attachedHere = $false
        $tempAssignedParts = New-Object 'System.Collections.Generic.List[object]'
        $swVhd = [Diagnostics.Stopwatch]::StartNew()
        try {
            Write-Host ""
            Write-Host ('-' * 76) -ForegroundColor DarkGray
            Write-Host ("  " + (Get-AIOString 'montaje.vhd_mounting')) -ForegroundColor Yellow
            Write-Log -LogLevel ACTION -Message "MountManager: Ejecutando Mount-VHD para adjuntar el disco virtual."
            $vhdInfo = Get-VHD -Path $selectedImagePath -ErrorAction Stop
            if (-not $vhdInfo.Attached) {
                Mount-VHD -Path $selectedImagePath -ErrorAction Stop
                $attachedHere = $true
            }

            # --- Pausa tactica (Respiracion del bus virtual) ---
            Write-Log -LogLevel INFO -Message "MountManager: Esperando 2 segundos para inicializacion logica del disco..."
            Start-Sleep -Seconds 2

            # 1. Escaneo Inteligente de Particiones
            Write-Log -LogLevel INFO -Message "MountManager: Escaneando tabla de particiones del disco virtual montado."
            $disk = Get-AIOVerifiedVhdDisk $selectedImagePath
            $windowsParts = @()
            $partitions = @(Get-Partition -DiskNumber $disk.Number -ErrorAction Stop | Where-Object {
                $_.Type -notin @('System', 'Reserved', 'Recovery') -and
                -not $_.IsHidden -and
                $_.Size -gt 1GB
            })

            foreach ($part in $partitions) {
                $assignedTemp = $false
                $tempLetter = $null
                try {
                    # Auto-Asignar letra si falta
                    if (-not $part.DriveLetter) {
                        $freeLet = Get-UnusedDriveLetter
                        Write-Log -LogLevel INFO -Message "MountManager: Asignando letra temporal [$freeLet] a particion sin montar."
                        Set-Partition -InputObject $part -NewDriveLetter $freeLet -ErrorAction Stop
                        $assignedTemp = $true
                        $tempLetter = $freeLet

                        # --- Active Polling (Max 5 segundos) ---
                        $timeout = 50
                        while (-not (Test-Path -LiteralPath "$($freeLet):\") -and $timeout -gt 0) {
                            Start-Sleep -Milliseconds 100
                            $timeout--
                        }
                        $part = Get-AIOVerifiedVhdPartition $disk $part.PartitionNumber
                    } else {
                        $part = Get-AIOVerifiedVhdPartition $disk $part.PartitionNumber
                    }

                    # Verificar si es Windows
                    if (Test-Path -LiteralPath "$($part.DriveLetter):\Windows\System32\config\SYSTEM") {
                        $windowsParts += $part
                        if ($assignedTemp) {
                            $tempAssignedParts.Add([pscustomobject]@{ DiskNumber = $disk.Number; PartitionNumber = $part.PartitionNumber; Letter = $tempLetter })
                        }
                        Write-Log -LogLevel INFO -Message "MountManager: Instalacion de Windows detectada automaticamente en particion [$($part.DriveLetter):]."
                    } elseif ($assignedTemp -and $tempLetter) {
                        try {
                            Remove-PartitionAccessPath -DiskNumber $disk.Number -PartitionNumber $part.PartitionNumber -AccessPath "$($tempLetter):\" -ErrorAction SilentlyContinue
                        } catch {}
                    }
                } catch {
                    Write-Log -LogLevel WARN -Message "MountManager: Omitiendo particion $($part.PartitionNumber) durante el escaneo VHD: $($_.Exception.Message)"
                    if ($assignedTemp -and $tempLetter) {
                        try {
                            Remove-PartitionAccessPath -DiskNumber $disk.Number -PartitionNumber $part.PartitionNumber -AccessPath "$($tempLetter):\" -ErrorAction SilentlyContinue
                        } catch {}
                    }
                    continue
                }
            }

            # 2. Seleccion (Automatica o Manual)
            if ($windowsParts.Count -eq 1) {
                $targetPart = $windowsParts[0]
                Write-Host ("  " + (Get-AIOString 'montaje.vhd_auto_detected' $targetPart.DriveLetter)) -ForegroundColor Green
                $selectedPart = $targetPart
            } else {
                Write-Log -LogLevel INFO -Message "MountManager: Seleccion manual. Instalaciones Windows detectadas: $($windowsParts.Count)."
                $allParts = @(if ($windowsParts.Count) { $windowsParts } else {
                    Get-Partition -DiskNumber $disk.Number -ErrorAction Stop | Where-Object {
                        $_.DriveLetter -and $_.Type -notin @('System', 'Reserved', 'Recovery') -and -not $_.IsHidden
                    }
                })
                if ($allParts.Count -eq 0) {
                    throw (Get-AIOString 'errors.e576')
                }

                Write-Host ""
                Write-Host ("  " + (Get-AIOString 'montaje.vhd_multi_detected' $windowsParts.Count)) -ForegroundColor Yellow
                Write-Host ""

                $partMap = @{}
                $partMenuItems = New-Object 'System.Collections.Generic.List[object]'
                [void]$partMenuItems.Add(@{ Type = 'Header'; Text = ("  " + (Get-AIOString 'montaje.vhd_sec_partition').Trim()); Color = 'Cyan' })
                $i = 1
                foreach ($p in $allParts) {
                    $gb = [math]::Round($p.Size / 1GB, 2)
                    $key = [string]$i
                    $partMap[$key] = $p
                    [void]$partMenuItems.Add(@{
                        Value = $key
                        Label = (Get-AIOString 'montaje.vhd_partition_item' $i $p.DriveLetter $gb).Trim()
                        Color = 'White'
                    })
                    $i++
                }

                $partChoice = [string](Show-AIOConsoleMenu -Items $partMenuItems.ToArray() -AllowBack -BackValue 'V' -SeparatorText ('-' * 76))
                if ($partChoice.ToUpper() -eq 'V') {
                    Write-Log -LogLevel INFO -Message "MountManager: Usuario cancelo seleccion de particion VHD."
                    foreach ($tmp in $tempAssignedParts) {
                        try {
                            Remove-PartitionAccessPath -DiskNumber $tmp.DiskNumber -PartitionNumber $tmp.PartitionNumber -AccessPath "$($tmp.Letter):\" -ErrorAction SilentlyContinue
                        } catch {}
                    }
                    if ($attachedHere) { Dismount-VHD -Path $selectedImagePath -ErrorAction SilentlyContinue }
                    return
                }
                if ($partMap.ContainsKey($partChoice)) {
                    $selectedPart = $partMap[$partChoice]
                    Write-Log -LogLevel INFO -Message "MountManager: El usuario selecciono manualmente la particion [$($selectedPart.DriveLetter):]."
                } else {
                    throw (Get-AIOString 'errors.e576')
                }
            }

            # Retirar letras temporales asignadas a otras particiones Windows no elegidas
            foreach ($tmp in $tempAssignedParts) {
                if ($tmp.PartitionNumber -ne $selectedPart.PartitionNumber) {
                    try {
                        Remove-PartitionAccessPath -DiskNumber $tmp.DiskNumber -PartitionNumber $tmp.PartitionNumber -AccessPath "$($tmp.Letter):\" -ErrorAction SilentlyContinue
                    } catch {}
                }
            }

            # 3. Configurar Entorno Global
            $disk = Get-AIOVerifiedVhdDisk $selectedImagePath
            $confirmed = Get-AIOVerifiedVhdPartition $disk $selectedPart.PartitionNumber
            if ($confirmed.DiskNumber -ne $selectedPart.DiskNumber -or $confirmed.Offset -ne $selectedPart.Offset) {
                throw (Get-AIOString 'errors.e345')
            }
            $selectedPart = $confirmed
            $driveLetter = "$($selectedPart.DriveLetter):\"
            $record = Join-Path (Split-Path -Parent $script:configFile) 'vhd-session.json'
            $entry = @{Path=$selectedImagePath; FileId=(Get-AIOFileIdentity $selectedImagePath).Id
                DiskId=$disk.UniqueId; Partition=$selectedPart.PartitionNumber; Offset=[string]$selectedPart.Offset
                VolumeId=(Get-AIOFileIdentity $driveLetter).Id}
            $oldRecord = Get-AIOOutputSnapshot $record
            $pendingRecord = "$record.$([Guid]::NewGuid().ToString('N')).tmp"
            try {
                $entry | ConvertTo-Json | Set-Content -LiteralPath $pendingRecord -Encoding UTF8 -ErrorAction Stop
                Publish-AIOVerifiedFile $pendingRecord $record $oldRecord
            } finally {
                if ([IO.File]::Exists($pendingRecord)) { Remove-Item -LiteralPath $pendingRecord -ErrorAction Continue }
            }
            $Script:PreVhdMountDir = $Script:MOUNT_DIR
            $Script:WIM_FILE_PATH = $selectedImagePath
            $Script:MOUNT_DIR = $driveLetter
            $Script:IMAGE_MOUNTED = 2         # Estado 2 = VHD
            $Script:MOUNTED_INDEX = $selectedPart.PartitionNumber
            $Script:CachedControlSet = $null
            $Script:AIODashboardCache = $null
            $Script:ForceMenuRefresh = $false

            $swVhd.Stop()
            Write-Host ""
            Write-AIOMountBanner -Title (Get-AIOString 'montaje.vhd_done_title') -BorderColor Green -TitleColor Green
            Write-Host ""
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_status') -Value (Get-AIOString 'montaje.vhd_mounted_ok' $Script:MOUNT_DIR) -ValueColor Green
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $selectedImagePath -ValueColor White
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_drive') -Value $Script:MOUNT_DIR -ValueColor Cyan
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_partition') -Value "#$($selectedPart.PartitionNumber) ($(Format-AIOMountBytes -Bytes $selectedPart.Size))" -ValueColor White
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_mode') -Value (Get-AIOString 'montaje.vhd_mode_realtime_val') -ValueColor Yellow
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_elapsed') -Value $swVhd.Elapsed.ToString('hh\:mm\:ss') -ValueColor Cyan
            Write-Host ""
            Write-Log -LogLevel INFO -Message "MountManager: VHD Montado y vinculado exitosamente. Entorno local redireccionado a $Script:MOUNT_DIR"

        } catch {
            $swVhd.Stop()
            Write-Host ""
            Write-AIOMountBanner -Title (Get-AIOString 'montaje.vhd_fail_title') -BorderColor Red -TitleColor Red
            Write-Host ""
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_status') -Value (Get-AIOString 'montaje.vhd_error' $_.Exception.Message) -ValueColor Red
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $selectedImagePath -ValueColor White
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_elapsed') -Value $swVhd.Elapsed.ToString('hh\:mm\:ss') -ValueColor Gray
            Write-Host ""
            Write-Log -LogLevel ERROR -Message "MountManager: Fallo critico durante montaje/escaneo VHD: $($_.Exception.Message)"
            foreach ($tmp in $tempAssignedParts) {
                try {
                    Remove-PartitionAccessPath -DiskNumber $tmp.DiskNumber -PartitionNumber $tmp.PartitionNumber -AccessPath "$($tmp.Letter):\" -ErrorAction SilentlyContinue
                } catch {}
            }
            if ($attachedHere) { Dismount-VHD -Path $selectedImagePath -ErrorAction SilentlyContinue }
            if ($Script:IMAGE_MOUNTED -eq 0) { $Script:WIM_FILE_PATH = $null }
        }
        Pause; return
    }

    # =======================================================
    #  MODO WIM (DISM)
    # =======================================================
    if ($extension -ne '.WIM') {
        Write-AIOWrappedWarning (Get-AIOString 'montaje.invalid_ext_warn')
        Pause; return
    }

    Clear-Host
    Write-AIOMountBanner -Title (Get-AIOString 'montaje.wim_banner_title') -Subtitle (Get-AIOString 'montaje.wim_banner_subtitle') -BorderColor Cyan -TitleColor Cyan
    Write-Host ""
    Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $selectedImagePath -ValueColor White
    if ($selectedFileSizeText) {
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_file_size') -Value $selectedFileSizeText -ValueColor Cyan
    }
    Write-Host ""
    Write-Host ("  " + (Get-AIOString 'montaje.wim_reading').Trim()) -ForegroundColor Yellow
    Write-Log -LogLevel INFO -Message "MountManager: Consultando indices de '$selectedImagePath'."
    try {
        $indexEntries = @(Get-AIOMountWimIndexEntries -ImagePath $selectedImagePath)
    } catch {
        Write-AIOWrappedWarning $_.Exception.Message
        Write-Log -LogLevel ERROR -Message "MountManager: No se puede seleccionar un indice: $($_.Exception.Message)"
        Pause; return
    }

    Clear-Host
    Write-AIOMountBanner -Title (Get-AIOString 'montaje.wim_banner_title') -Subtitle (Get-AIOString 'montaje.wim_banner_subtitle') -BorderColor Cyan -TitleColor Cyan
    Write-Host ""
    Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $selectedImagePath -ValueColor White
    if ($selectedFileSizeText) {
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_file_size') -Value $selectedFileSizeText -ValueColor Cyan
    }
    Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_total_indexes') -Value ([string]$indexEntries.Count) -ValueColor Cyan
    Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_mount_dir') -Value $Script:MOUNT_DIR -ValueColor White
    Write-Host ""

    $selection = Select-AIOMountWimIndexInteractive -Entries $indexEntries -SectionTitle (Get-AIOString 'montaje.wim_sec_select_index')
    if ([string]::IsNullOrWhiteSpace($selection) -or $selection.ToUpper() -eq 'V') { return }

    $INDEX = 0
    $selectedEntry = $null
    if ([int]::TryParse($selection, [ref]$INDEX) -and $INDEX -gt 0) {
        $selectedEntry = $indexEntries | Where-Object { $_.Index -eq $INDEX } | Select-Object -First 1
    }
    if ($null -eq $selectedEntry) {
        $validNums = @($indexEntries | ForEach-Object { $_.Index }) -join ', '
        Write-AIOWrappedWarning (Get-AIOString 'montaje.wim_index_invalid' $validNums)
        Pause; return
    }
    Write-Log -LogLevel INFO -Message "MountManager: Indice validado -> [$INDEX] ($($selectedEntry.Name))"

    try {
        Assert-AIOMountDirectoryAvailable -MountPath $Script:MOUNT_DIR
    } catch {
        Write-AIOWrappedWarning $_.Exception.Message
        Write-Log -LogLevel WARN -Message "MountManager: Montaje cancelado: $($_.Exception.Message)"
        Pause; return
    }

    $indexDisplay = if ($selectedEntry.SizeText) { "#$INDEX - $($selectedEntry.Name) ($($selectedEntry.SizeText))" } else { "#$INDEX - $($selectedEntry.Name)" }

    Clear-Host
    Write-AIOMountBanner -Title (Get-AIOString 'montaje.wim_banner_title') -Subtitle (Get-AIOString 'montaje.wim_banner_subtitle') -BorderColor Cyan -TitleColor Cyan
    Write-Host ""
    Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $selectedImagePath -ValueColor White
    Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_index') -Value $indexDisplay -ValueColor Cyan
    Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_mount_dir') -Value $Script:MOUNT_DIR -ValueColor White
    Write-Host ""
    Write-Host ('-' * 76) -ForegroundColor DarkGray
    Write-Host ("  " + (Get-AIOString 'montaje.wim_mounting' $INDEX)) -ForegroundColor Yellow
    Write-Host ""
    Write-Log -LogLevel ACTION -Message "MountManager: Ejecutando DISM /Mount-Wim para adjuntar indice $INDEX en $Script:MOUNT_DIR."

    $swWim = [Diagnostics.Stopwatch]::StartNew()
    $mountResult = $null
    try {
        $mountResult = Invoke-AIOConsoleSystemTool -Tool dism.exe -WaitForToolOnly -TargetWimPath $selectedImagePath -Arguments @(
            '/Mount-Wim',
            "/WimFile:$selectedImagePath",
            "/Index:$INDEX",
            "/MountDir:$Script:MOUNT_DIR"
        )
    } catch {
        $swWim.Stop()
        Write-Log -LogLevel ERROR -Message "MountManager: Excepcion al ejecutar DISM /Mount-Wim - $($_.Exception.Message)"
        Write-Host ""
        Write-AIOMountBanner -Title (Get-AIOString 'montaje.wim_fail_title') -BorderColor Red -TitleColor Red
        Write-Host ""
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_status') -Value $_.Exception.Message -ValueColor Red
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $selectedImagePath -ValueColor White
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_index') -Value $indexDisplay -ValueColor Gray
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_mount_dir') -Value $Script:MOUNT_DIR -ValueColor Gray
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_elapsed') -Value $swWim.Elapsed.ToString('hh\:mm\:ss') -ValueColor Gray
        Write-Host ""
        Pause
        return
    }
    $swWim.Stop()

    Write-Host ""
    if ($mountResult.ExitCode -eq 0) {
        $Script:WIM_FILE_PATH = $selectedImagePath
        $Script:IMAGE_MOUNTED = 1
        $Script:MOUNTED_INDEX = $INDEX
        $Script:CachedControlSet = $null
        $Script:AIODashboardCache = $null
        $Script:ForceMenuRefresh = $false

        Write-AIOMountBanner -Title (Get-AIOString 'montaje.wim_done_title') -BorderColor Green -TitleColor Green
        Write-Host ""
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_status') -Value (Get-AIOString 'montaje.wim_mounted_ok') -ValueColor Green
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $selectedImagePath -ValueColor White
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_index') -Value $indexDisplay -ValueColor Cyan
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_mount_dir') -Value $Script:MOUNT_DIR -ValueColor White
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_elapsed') -Value $swWim.Elapsed.ToString('hh\:mm\:ss') -ValueColor Cyan
        Write-Host ""
        Write-Log -LogLevel INFO -Message "MountManager: Montaje WIM completado exitosamente. Entorno listo para personalizacion."
    } else {
        if ($Script:IMAGE_MOUNTED -eq 0) { $Script:WIM_FILE_PATH = $null }
        Write-AIOMountBanner -Title (Get-AIOString 'montaje.wim_fail_title') -BorderColor Red -TitleColor Red
        Write-Host ""
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_status') -Value (Get-AIOString 'montaje.wim_mount_error' $mountResult.ExitCode) -ValueColor Red
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $selectedImagePath -ValueColor White
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_index') -Value $indexDisplay -ValueColor Gray
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_mount_dir') -Value $Script:MOUNT_DIR -ValueColor Gray
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_elapsed') -Value $swWim.Elapsed.ToString('hh\:mm\:ss') -ValueColor Gray
        # DISM puede devolver HRESULT con signo; el cast directo a uint32 lanza otra excepcion.
        $exitCodeHex = ([int64]$mountResult.ExitCode -band 0xFFFFFFFFL).ToString("X8")
        if ($exitCodeHex -match "C1420116|C1420117") {
            Write-Host ""
            Write-AIOWrappedWarning (Get-AIOString 'montaje.wim_lock_warn')
            Write-Log -LogLevel ERROR -Message "MountManager: Fallo montaje WIM. Codigo DISM ($($mountResult.ExitCode)) indica directorio no vacio o error de acceso (C1420116/C1420117)."
        } else {
            Write-Log -LogLevel ERROR -Message "MountManager: Fallo montaje WIM. Code: $($mountResult.ExitCode)"
        }
        Write-Host ""
    }
    Pause
}

function Unmount-Image {
    param([switch]$Commit)

    Clear-Host
    $modeText = if ($Commit) { Get-AIOString 'montaje.mode_commit' } else { Get-AIOString 'montaje.mode_discard' }
    Write-Log -LogLevel ACTION -Message "UnmountManager: Solicitud de desmontaje iniciada. Modo: [$modeText]"

    if ($Script:IMAGE_MOUNTED -eq 0) {
        Write-Log -LogLevel WARN -Message "UnmountManager: Operacion rechazada. No hay ninguna imagen montada."
        Write-Warning (Get-AIOString 'montaje.no_image_mounted')
        Pause; return
    }

    # --- BLOQUEO ESD (Si el usuario intenta Guardar y Desmontar un ESD) ---
    $isEsd = ($Script:WIM_FILE_PATH -match '\.esd$')
    if ($Commit -and $isEsd) {
        Write-Log -LogLevel WARN -Message "UnmountManager: Bloqueo de seguridad activado. Intento de 'Commit' sobre archivo de compresion solida (.ESD)."
        Write-AIOMountBanner -Title (Get-AIOString 'save.esd_title') -BorderColor Red -TitleColor Yellow
        Write-Host ""
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $Script:WIM_FILE_PATH -ValueColor Yellow
        Write-Host ""
        Write-AIOWrappedHost ("  " + (Get-AIOString 'montaje.esd_unmount_line1')) -ForegroundColor Red
        Write-AIOWrappedHost ("  " + (Get-AIOString 'montaje.esd_unmount_line2')) -ForegroundColor Gray
        Write-Host ""
        Pause
        return
    }

    $wimPathBefore = $Script:WIM_FILE_PATH
    $mountDirBefore = $Script:MOUNT_DIR
    $indexBefore = $Script:MOUNTED_INDEX
    $wasVhd = ($Script:IMAGE_MOUNTED -eq 2)
    $typeLabel = if ($wasVhd) { Get-AIOString 'montaje.val_type_vhd' } else { Get-AIOString 'montaje.val_type_wim' }
    $sizeBeforeText = ''
    try {
        if (-not $wasVhd -and $wimPathBefore -and (Test-Path -LiteralPath $wimPathBefore -PathType Leaf)) {
            $sizeBeforeText = Format-AIOMountBytes -Bytes (Get-Item -LiteralPath $wimPathBefore -ErrorAction Stop).Length
        }
    } catch {}

    $bannerTitle = if ($Commit) { Get-AIOString 'montaje.unmount_commit_title' } else { Get-AIOString 'montaje.unmount_discard_title' }
    $bannerSub   = if ($Commit) { Get-AIOString 'montaje.unmount_commit_subtitle' } else { Get-AIOString 'montaje.unmount_discard_subtitle' }
    $bannerColor = if ($Commit) { [ConsoleColor]::Green } else { [ConsoleColor]::Yellow }

    Write-AIOMountBanner -Title $bannerTitle -Subtitle $bannerSub -BorderColor $bannerColor -TitleColor $bannerColor
    Write-Host ""
    Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $wimPathBefore -ValueColor White
    Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_type') -Value $typeLabel -ValueColor Cyan
    if ($wasVhd) {
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_drive') -Value $mountDirBefore -ValueColor Cyan
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_partition') -Value "#$indexBefore" -ValueColor White
    } else {
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_index') -Value "#$indexBefore" -ValueColor Cyan
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_mount_dir') -Value $mountDirBefore -ValueColor White
    }
    Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_action') -Value $modeText -ValueColor $bannerColor
    Write-Host ""
    Write-Host ('-' * 76) -ForegroundColor DarkGray
    Write-Host ("  " + (Get-AIOString 'montaje.unmount_start')) -ForegroundColor Cyan

    $swUnmount = [Diagnostics.Stopwatch]::StartNew()

    # 1. Cierre proactivo de Hives (CRITICO)
    Write-Host (Get-AIOString 'montaje.unmount_hives') -ForegroundColor Gray
    Write-Log -LogLevel INFO -Message "UnmountManager: Ejecutando Unmount-Hives para liberar bloqueos de registro."
    try {
        Unmount-Hives
    } catch {
        $swUnmount.Stop()
        Write-Log -LogLevel ERROR -Message "UnmountManager: Error al desmontar hives antes del desmontaje: $($_.Exception.Message)"
        Write-Host ""
        Write-AIOWrappedWarning $_.Exception.Message
        Pause
        return
    }

    # 2. Garbage Collection para liberar handles de .NET
    Write-Log -LogLevel INFO -Message "UnmountManager: Forzando recoleccion de basura (.NET GC) para soltar handles residuales."
    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()

    # 3. Desmontaje VHD (Logica separada)
    if ($wasVhd) {
        try {
            Write-Host (Get-AIOString 'montaje.unmount_vhd') -ForegroundColor Yellow
            Write-Log -LogLevel ACTION -Message "UnmountManager: Ejecutando Dismount-VHD para el disco virtual en $Script:WIM_FILE_PATH"
            Dismount-VHD -Path $Script:WIM_FILE_PATH -ErrorAction Stop
            Remove-Item -LiteralPath (Join-Path (Split-Path -Parent $script:configFile) 'vhd-session.json') -ErrorAction SilentlyContinue

            $Script:IMAGE_MOUNTED = 0
            $Script:WIM_FILE_PATH = $null
            $Script:MOUNTED_INDEX = $null
            $Script:AIODashboardCache = $null
            $Script:ForceMenuRefresh = $false
            $fallbackMountDir = if (-not [string]::IsNullOrWhiteSpace($Script:PreVhdMountDir)) {
                $Script:PreVhdMountDir
            } elseif (-not [string]::IsNullOrWhiteSpace($defaultMountDir)) {
                $defaultMountDir
            } else {
                'C:\TEMP'
            }
            $Script:MOUNT_DIR = $fallbackMountDir
            $Script:PreVhdMountDir = $null
            Load-Config
            $Script:CachedControlSet = $null
            $Script:OfflineUserClassesPresent = $null

            $swUnmount.Stop()
            $vhdStatus = if ($Commit) { Get-AIOString 'montaje.unmount_vhd_commit_ok' } else { Get-AIOString 'montaje.unmount_vhd_ok' }
            Write-Host ""
            Write-AIOMountBanner -Title (Get-AIOString 'montaje.unmount_done_title') -BorderColor Green -TitleColor Green
            Write-Host ""
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_status') -Value $vhdStatus -ValueColor Green
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $wimPathBefore -ValueColor White
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_drive') -Value $mountDirBefore -ValueColor Cyan
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_elapsed') -Value $swUnmount.Elapsed.ToString('hh\:mm\:ss') -ValueColor Cyan
            Write-Host ""
            Write-Log -LogLevel INFO -Message "UnmountManager: Desmontaje de VHD exitoso. Entorno virtualizado cerrado."
        } catch {
            $swUnmount.Stop()
            Write-Log -LogLevel ERROR -Message "UnmountManager: Fallo al desmontar VHD - $($_.Exception.Message)"
            Write-Host ""
            Write-AIOMountBanner -Title (Get-AIOString 'montaje.unmount_fail_title') -BorderColor Red -TitleColor Red
            Write-Host ""
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_status') -Value (Get-AIOString 'montaje.vhd_unmount_err' $_.Exception.Message) -ValueColor Red
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $wimPathBefore -ValueColor White
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_elapsed') -Value $swUnmount.Elapsed.ToString('hh\:mm\:ss') -ValueColor Gray
            Write-Host ""
            Write-AIOWrappedWarning (Get-AIOString 'montaje.unmount_vhd_close_warn')
            Write-Host ""
        }
        Pause; return
    }

    # 4. Bucle de Reintentos para WIM (Resiliencia)
    $maxRetries = 3
    $retry = 0
    $success = $false

    $dismArg = if ($Commit) { "/commit" } else { "/discard" }
    $actionText = if ($Commit) { Get-AIOString 'montaje.action_commit' } else { Get-AIOString 'montaje.action_discard' }

    Write-Log -LogLevel ACTION -Message "UnmountManager: Iniciando bucle de desmontaje WIM para '$Script:MOUNT_DIR' con parametros: $dismArg"

    $lastUnmountCode = $null
    while ($retry -lt $maxRetries -and -not $success) {
        $retry++
        Write-Host (Get-AIOString 'montaje.unmount_attempt' $retry $maxRetries $actionText) -ForegroundColor Yellow
        Write-Log -LogLevel INFO -Message "UnmountManager: Ejecutando DISM (Intento $retry de $maxRetries)..."

        if ($Commit) {
            Write-AIOWrappedHost (Get-AIOString 'montaje.unmount_commit_msg1') -ForegroundColor Cyan
            Write-AIOWrappedHost (Get-AIOString 'montaje.unmount_commit_msg2') -ForegroundColor DarkGray
        } else {
            Write-AIOWrappedHost (Get-AIOString 'montaje.unmount_discard_msg1') -ForegroundColor Cyan
            Write-AIOWrappedHost (Get-AIOString 'montaje.unmount_discard_msg2') -ForegroundColor Gray
        }

        try {
            $unmountResult = Invoke-AIOConsoleSystemTool -Tool dism.exe -TargetWimPath $Script:WIM_FILE_PATH -Arguments @('/Unmount-Wim', "/MountDir:$Script:MOUNT_DIR", $dismArg)
        } catch {
            $swUnmount.Stop()
            Write-Log -LogLevel ERROR -Message "UnmountManager: Excepcion al ejecutar DISM /Unmount-Wim (Intento $retry de $maxRetries): $($_.Exception.Message)"
            Write-Host ""
            Write-AIOMountBanner -Title (Get-AIOString 'montaje.unmount_fail_title') -BorderColor Red -TitleColor Red
            Write-Host ""
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_status') -Value $_.Exception.Message -ValueColor Red
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $wimPathBefore -ValueColor White
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_mount_dir') -Value $mountDirBefore -ValueColor Gray
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_elapsed') -Value $swUnmount.Elapsed.ToString('hh\:mm\:ss') -ValueColor Gray
            Write-Host ""
            Pause
            return
        }
        $lastUnmountCode = $unmountResult.ExitCode

        if ($lastUnmountCode -eq 0) {
            $success = $true
        } else {
            Write-AIOWrappedWarning (Get-AIOString 'montaje.unmount_retry_warn' $lastUnmountCode)
            Write-Log -LogLevel WARN -Message "UnmountManager: Intento $retry fallo con codigo $lastUnmountCode. Pausando 3 segundos para liberar bloqueos."
            Start-Sleep -Seconds 3

            # Intento de limpieza intermedio
            if ($retry -eq 2) {
                Write-Host (Get-AIOString 'montaje.unmount_cleanup_try') -ForegroundColor Red
                Write-Log -LogLevel WARN -Message "UnmountManager: Ejecutando DISM /cleanup-wim de emergencia antes del ultimo intento."
                try {
                    [void](Invoke-AIOConsoleSystemTool -Tool dism.exe -Arguments @('/Cleanup-Wim'))
                } catch {
                    Write-Log -LogLevel WARN -Message "UnmountManager: Excepcion en DISM /Cleanup-Wim de emergencia: $($_.Exception.Message)"
                }
            }
        }
    }

    $swUnmount.Stop()
    Write-Host ""
    if ($success) {
        $Script:IMAGE_MOUNTED = 0
        $Script:WIM_FILE_PATH = $null
        $Script:MOUNTED_INDEX = $null
        $Script:CachedControlSet = $null
        $Script:OfflineUserClassesPresent = $null
        $Script:AIODashboardCache = $null
        $Script:ForceMenuRefresh = $false

        $sizeAfterText = ''
        try {
            if ($wimPathBefore -and (Test-Path -LiteralPath $wimPathBefore -PathType Leaf)) {
                $sizeAfterText = Format-AIOMountBytes -Bytes (Get-Item -LiteralPath $wimPathBefore -ErrorAction Stop).Length
            }
        } catch {}
        $sizeSummary = if ($sizeBeforeText -and $sizeAfterText) { "$sizeBeforeText -> $sizeAfterText" } elseif ($sizeAfterText) { $sizeAfterText } else { $sizeBeforeText }

        Write-AIOMountBanner -Title (Get-AIOString 'montaje.unmount_done_title') -BorderColor Green -TitleColor Green
        Write-Host ""
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_status') -Value (Get-AIOString 'montaje.unmount_ok') -ValueColor Green
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $wimPathBefore -ValueColor White
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_index') -Value "#$indexBefore" -ValueColor Cyan
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_mount_dir') -Value $mountDirBefore -ValueColor Gray
        if ($sizeSummary) {
            Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_size_change') -Value $sizeSummary -ValueColor Cyan
        }
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_elapsed') -Value $swUnmount.Elapsed.ToString('hh\:mm\:ss') -ValueColor Cyan
        Write-Host ""
        Write-Log -LogLevel INFO -Message "UnmountManager: Operacion WIM completada exitosamente. Entorno local limpio."
    } else {
        Write-AIOMountBanner -Title (Get-AIOString 'montaje.unmount_fail_title') -BorderColor Red -TitleColor Red
        Write-Host ""
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_status') -Value (Get-AIOString 'montaje.unmount_fatal') -ValueColor Red
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $wimPathBefore -ValueColor White
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_mount_dir') -Value $mountDirBefore -ValueColor Gray
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_elapsed') -Value $swUnmount.Elapsed.ToString('hh\:mm\:ss') -ValueColor Gray
        Write-Host ""
        Write-AIOWrappedHost ("  " + (Get-AIOString 'montaje.unmount_fatal_causes')) -ForegroundColor Gray
        Write-Host ""
        Write-Log -LogLevel ERROR -Message "UnmountManager: Fallo critico y definitivo al intentar desmontar el WIM tras $retry intentos. (Ultimo codigo: $lastUnmountCode)"
    }
    Pause
}

function Reload-Image {
    if ($Script:IMAGE_MOUNTED -ne 1) {
        Write-AIOWrappedWarning (Get-AIOString 'montaje.reload_requires_wim')
        Pause
        return $false
    }

    $reloadWimPath = $Script:WIM_FILE_PATH
    $reloadIndex = $Script:MOUNTED_INDEX
    $reloadMountDir = $Script:MOUNT_DIR

    Clear-Host
    Write-AIOMountBanner -Title (Get-AIOString 'montaje.reload_title') -Subtitle (Get-AIOString 'montaje.reload_subtitle') -BorderColor Cyan -TitleColor Cyan
    Write-Host ""
    Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $reloadWimPath -ValueColor White
    Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_index') -Value "#$reloadIndex" -ValueColor Cyan
    Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_mount_dir') -Value $reloadMountDir -ValueColor White
    Write-Host ""
    Write-Host ('-' * 76) -ForegroundColor DarkGray

    $unmountedInReload = $false
    $swReload = [Diagnostics.Stopwatch]::StartNew()
    try {
        $mounted = Get-AIOMountForPath -Mounts @(Get-AIOMountedImages) -Path $Script:MOUNT_DIR
        if (-not $mounted -or $mounted.Status -ne 'OK' -or $mounted.ImageIndex -ne $Script:MOUNTED_INDEX -or
            (Get-AIOFileIdentity $mounted.ImageFile).Id -ne (Get-AIOFileIdentity $Script:WIM_FILE_PATH).Id) {
            throw (Get-AIOString 'errors.e361')
        }

        Write-AIOWrappedHost ("  " + (Get-AIOString 'montaje.reload_step1')) -ForegroundColor Yellow
        Unmount-Hives | Out-Host

        Write-AIOWrappedHost ("  " + (Get-AIOString 'montaje.reload_step2')) -ForegroundColor Yellow
        $result = Invoke-AIOConsoleSystemTool -Tool dism.exe -TargetWimPath $Script:WIM_FILE_PATH -Arguments @('/Unmount-Image', "/MountDir:$Script:MOUNT_DIR", '/Discard')
        if ($result.ExitCode -ne 0) { throw (Get-AIOString 'errors.e220' -FormatArgs @(($result.ExitCode))) }
        $unmountedInReload = $true
        $Script:IMAGE_MOUNTED = 0
        $Script:AIODashboardCache = $null
        $Script:CachedControlSet = $null
        $Script:OfflineUserClassesPresent = $null
        $Script:ForceMenuRefresh = $false

        Write-AIOWrappedHost ("  " + (Get-AIOString 'montaje.reload_step3' $reloadIndex $reloadMountDir)) -ForegroundColor Yellow
        $result = Invoke-AIOConsoleSystemTool -Tool dism.exe -WaitForToolOnly -TargetWimPath $reloadWimPath -Arguments @('/Mount-Image', "/ImageFile:$reloadWimPath", "/Index:$reloadIndex", "/MountDir:$Script:MOUNT_DIR")
        if ($result.ExitCode -ne 0) { throw (Get-AIOString 'errors.e221' -FormatArgs @(($result.ExitCode))) }
        $Script:IMAGE_MOUNTED = 1

        $swReload.Stop()
        Write-Host ""
        Write-AIOMountBanner -Title (Get-AIOString 'montaje.reload_done_title') -BorderColor Green -TitleColor Green
        Write-Host ""
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_status') -Value (Get-AIOString 'montaje.reload_ok') -ValueColor Green
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $reloadWimPath -ValueColor White
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_index') -Value "#$reloadIndex" -ValueColor Cyan
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_mount_dir') -Value $reloadMountDir -ValueColor White
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_elapsed') -Value $swReload.Elapsed.ToString('hh\:mm\:ss') -ValueColor Cyan
        Write-Host ""
        Pause
        return $true
    } catch {
        $swReload.Stop()
        if ($unmountedInReload -and $Script:IMAGE_MOUNTED -eq 0) {
            $Script:WIM_FILE_PATH = $null
            $Script:MOUNTED_INDEX = $null
            $Script:OfflineUserClassesPresent = $null
        }
        Write-Host ""
        Write-AIOMountBanner -Title (Get-AIOString 'montaje.reload_fail_title') -BorderColor Red -TitleColor Red
        Write-Host ""
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_status') -Value $_.Exception.Message -ValueColor Red
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_image') -Value $reloadWimPath -ValueColor White
        Write-AIOMountField -Label (Get-AIOString 'montaje.lbl_elapsed') -Value $swReload.Elapsed.ToString('hh\:mm\:ss') -ValueColor Gray
        Write-Host ""
        Write-Log -LogLevel ERROR -Message "Recarga WIM: $($_.Exception.Message)"
        Pause
        return $false
    }
}
