# =================================================================
#  Modulo-Guardar
#
#  CONTENIDO   : Save-Changes
#  DEPENDENCIAS DEL NUCLEO (heredadas via dot-source):
#    - Write-Log              : registro de eventos
#    - $Script:IMAGE_MOUNTED  : estado de montaje (0 = sin imagen, 1 = WIM, 2 = VHD)
#    - $Script:MOUNT_DIR      : ruta al punto de montaje activo
#    - $Script:WIM_FILE_PATH  : ruta del archivo de imagen base
#    - $Script:Scratch_DIR    : ruta al directorio temporal
#    - $Script:MOUNTED_INDEX  : indice WIM montado
#    - Unmount-Hives          : desmontar colmenas offline del registro
#    - Select-SavePathDialog  : ui para guardar nuevos archivos WIM
#  CARGA       : . "$PSScriptRoot\Modulo-Save.ps1"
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
#  HELPERS VISUALES (Guardar Cambios)
# =============================================
function Format-AIOSaveBytes {
    param([int64]$Bytes)
    if ($Bytes -lt 0) { return '' }
    $ci = [System.Globalization.CultureInfo]::InvariantCulture
    if ($Bytes -ge 1GB) { return ([string]::Format($ci, '{0:0.00} GB', ($Bytes / 1GB))) }
    if ($Bytes -ge 1MB) { return ([string]::Format($ci, '{0:0.0} MB', ($Bytes / 1MB))) }
    if ($Bytes -ge 1KB) { return ([string]::Format($ci, '{0:0.0} KB', ($Bytes / 1KB))) }
    return "$Bytes B"
}

function Write-AIOSaveBanner {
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

function Write-AIOSaveField {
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

# =============================================
#  FUNCIONES DE ACCION (Guardar Cambios)
# =============================================
function Save-Changes {
    param (
        [Parameter(Mandatory = $true)]
        [ValidateSet('Commit', 'Append', 'NewWim')]
        [string]$Mode
    )

    Write-Log -LogLevel INFO -Message "SaveManager: Solicitud de guardado iniciada. Modo solicitado: [$Mode]"

    # 1. Validacion de Montaje
    if ($Script:IMAGE_MOUNTED -eq 0) {
        Write-Log -LogLevel WARN -Message "SaveManager: Operacion rechazada. No hay ninguna imagen montada en el sistema."
        Write-Warning (Get-AIOString 'save.no_image_mounted')
        Pause
        return
    }

    # 2. BLOQUEO VHD (Guardado automatico en tiempo real)
    if ($Script:IMAGE_MOUNTED -eq 2) {
        Write-Log -LogLevel INFO -Message "SaveManager: Operacion omitida. El usuario esta trabajando sobre un VHD/VHDX (Guardado en tiempo real)."
        Clear-Host
        Write-AIOSaveBanner -Title (Get-AIOString 'save.vhd_title') -Subtitle (Get-AIOString 'save.vhd_subtitle') -BorderColor Yellow -TitleColor Yellow
        Write-Host ""
        Write-AIOSaveField -Label (Get-AIOString 'save.lbl_mount_dir') -Value $Script:MOUNT_DIR -ValueColor Cyan
        Write-Host ""
        Write-AIOWrappedHost ("  " + (Get-AIOString 'save.vhd_warn')) -ForegroundColor Yellow
        Write-AIOWrappedHost ("  - " + (Get-AIOString 'save.vhd_realtime')) -ForegroundColor Cyan
        Write-AIOWrappedHost ("  - " + (Get-AIOString 'save.vhd_no_commit')) -ForegroundColor Gray
        Write-AIOWrappedHost ("  - " + (Get-AIOString 'save.vhd_unmount_hint')) -ForegroundColor White
        Write-Host ""
        Pause
        return
    }

    # 3. BLOQUEO ESD
    $isEsd = ($Script:WIM_FILE_PATH -match '\.esd$')
    if ($isEsd -and ($Mode -match 'Commit|Append|NewWim')) {
        Write-Log -LogLevel WARN -Message "SaveManager: Bloqueo de seguridad activado. Intento de escritura directa ('$Mode') sobre un archivo de compresion solida (.ESD)."
        Clear-Host
        Write-AIOSaveBanner -Title (Get-AIOString 'save.esd_title').Trim() -BorderColor Yellow -TitleColor Yellow
        Write-Host ""
        Write-AIOWrappedHost ("  " + (Get-AIOString 'save.esd_attempted' $Mode)) -ForegroundColor Red
        Write-Host ""
        Write-AIOWrappedHost ("  " + (Get-AIOString 'save.esd_tech_header')) -ForegroundColor Cyan
        Write-AIOWrappedHost ("  - " + (Get-AIOString 'save.esd_tech_line1')) -ForegroundColor Gray
        Write-AIOWrappedHost ("  - " + (Get-AIOString 'save.esd_tech_line2')) -ForegroundColor Gray
        Write-Host ""
        Pause
        return
    }

    $wimSizeBeforeText = ''
    if ($Script:WIM_FILE_PATH -and (Test-Path -LiteralPath $Script:WIM_FILE_PATH -PathType Leaf)) {
        try {
            $wimSizeBeforeText = Format-AIOSaveBytes -Bytes (Get-Item -LiteralPath $Script:WIM_FILE_PATH -ErrorAction Stop).Length
        } catch {}
    }

    # 4. Flujos por Modo
    if ($Mode -eq 'Commit' -or $Mode -eq 'Append') {
        $bannerTitle = if ($Mode -eq 'Commit') { Get-AIOString 'save.commit_title' } else { Get-AIOString 'save.append_title' }
        $bannerSub   = if ($Mode -eq 'Commit') { Get-AIOString 'save.commit_subtitle' } else { Get-AIOString 'save.append_subtitle' }
        $idxLabel    = if ($Mode -eq 'Commit') { Get-AIOString 'save.lbl_index' } else { Get-AIOString 'save.lbl_base_index' }

        Clear-Host
        Write-AIOSaveBanner -Title $bannerTitle -Subtitle $bannerSub -BorderColor Cyan -TitleColor Cyan
        Write-Host ""
        Write-AIOSaveField -Label (Get-AIOString 'save.lbl_wim_file') -Value $Script:WIM_FILE_PATH -ValueColor White
        Write-AIOSaveField -Label $idxLabel -Value "#$($Script:MOUNTED_INDEX)" -ValueColor Cyan
        Write-AIOSaveField -Label (Get-AIOString 'save.lbl_mount_dir') -Value $Script:MOUNT_DIR -ValueColor Gray
        if ($wimSizeBeforeText) {
            Write-AIOSaveField -Label (Get-AIOString 'save.lbl_current_size') -Value $wimSizeBeforeText -ValueColor Yellow
        }
        Write-Host ""
        Write-Host ('-' * 76) -ForegroundColor DarkGray
        Write-Host (Get-AIOString 'save.preparing') -ForegroundColor Cyan
        Write-Log -LogLevel INFO -Message "SaveManager: Asegurando que las colmenas de registro (Hives) esten desmontadas antes de llamar a DISM."
        try {
            Unmount-Hives
        } catch {
            Write-Log -LogLevel ERROR -Message "SaveManager: Error al desmontar hives antes de guardar ($Mode): $($_.Exception.Message)"
            Write-AIOWrappedWarning $_.Exception.Message
            Pause
            return
        }

        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $commitScratch = $null
        $saveResult = $null
        try {
            $commitScratch = New-AIODismScratchDir -Prefix 'commit'
            if ($Mode -eq 'Commit') {
                Write-AIOWrappedHost (Get-AIOString 'save.commit_start' $Script:MOUNTED_INDEX) -ForegroundColor Yellow
                Write-AIOWrappedHost (Get-AIOString 'save.commit_wait') -ForegroundColor Gray
                Write-Host ""
                Write-Log -LogLevel ACTION -Message "SaveManager: Ejecutando DISM /Commit-Image para sobrescribir el indice $Script:MOUNTED_INDEX."
                $saveResult = Invoke-AIOConsoleSystemTool -Tool dism.exe -TargetWimPath $Script:WIM_FILE_PATH -Arguments @('/Commit-Image', "/MountDir:$Script:MOUNT_DIR", "/ScratchDir:$commitScratch")
            } else {
                Write-AIOWrappedHost (Get-AIOString 'save.append_start') -ForegroundColor Yellow
                Write-AIOWrappedHost (Get-AIOString 'save.append_wait') -ForegroundColor Gray
                Write-Host ""
                Write-Log -LogLevel ACTION -Message "SaveManager: Ejecutando DISM /Commit-Image /Append para crear un indice nuevo en la imagen."
                $saveResult = Invoke-AIOConsoleSystemTool -Tool dism.exe -TargetWimPath $Script:WIM_FILE_PATH -Arguments @('/Commit-Image', "/MountDir:$Script:MOUNT_DIR", '/Append', "/ScratchDir:$commitScratch")
            }
        } catch {
            $sw.Stop()
            Write-Log -LogLevel ERROR -Message "SaveManager: Excepcion al guardar cambios ($Mode) - $($_.Exception.Message)"
            Write-Host ""
            Write-AIOSaveBanner -Title (Get-AIOString 'save.fail_title') -BorderColor Red -TitleColor Red
            Write-Host ""
            Write-AIOSaveField -Label (Get-AIOString 'save.lbl_status') -Value $_.Exception.Message -ValueColor Red
            Write-AIOSaveField -Label (Get-AIOString 'save.lbl_elapsed') -Value $sw.Elapsed.ToString('hh\:mm\:ss') -ValueColor Gray
            Write-Host ""
            Pause
            return
        } finally {
            if ($sw.IsRunning) { $sw.Stop() }
            Remove-AIODismScratchDir -Path $commitScratch
        }
        $dismExitCode = $saveResult.ExitCode

        $sizeAfterText = ''
        if ($Script:WIM_FILE_PATH -and (Test-Path -LiteralPath $Script:WIM_FILE_PATH -PathType Leaf)) {
            try {
                $sizeAfterText = Format-AIOSaveBytes -Bytes (Get-Item -LiteralPath $Script:WIM_FILE_PATH -ErrorAction Stop).Length
            } catch {}
        }
        $sizeChangeText = if ($wimSizeBeforeText -and $sizeAfterText) { "$wimSizeBeforeText -> $sizeAfterText" } elseif ($sizeAfterText) { $sizeAfterText } else { '' }

        Write-Host ""
        if ($dismExitCode -eq 0) {
            Write-AIOSaveBanner -Title (Get-AIOString 'save.done_title') -BorderColor Green -TitleColor Green
            Write-Host ""
            Write-AIOSaveField -Label (Get-AIOString 'save.lbl_status') -Value (Get-AIOString 'save.saved_ok') -ValueColor Green
            Write-AIOSaveField -Label (Get-AIOString 'save.lbl_wim_file') -Value $Script:WIM_FILE_PATH -ValueColor White
            Write-AIOSaveField -Label $idxLabel -Value "#$($Script:MOUNTED_INDEX)" -ValueColor Cyan
            if ($sizeChangeText) {
                Write-AIOSaveField -Label (Get-AIOString 'save.lbl_size_change') -Value $sizeChangeText -ValueColor Yellow
            }
            Write-AIOSaveField -Label (Get-AIOString 'save.lbl_elapsed') -Value $sw.Elapsed.ToString('hh\:mm\:ss') -ValueColor Gray
            Write-Host ""
            Write-Log -LogLevel INFO -Message "SaveManager: Cambios ($Mode) guardados exitosamente en la imagen original ($sizeChangeText, $($sw.Elapsed.ToString('hh\:mm\:ss')))."
        } else {
            Write-AIOSaveBanner -Title (Get-AIOString 'save.fail_title') -BorderColor Red -TitleColor Red
            Write-Host ""
            Write-AIOSaveField -Label (Get-AIOString 'save.lbl_status') -Value (Get-AIOString 'save.save_failed' $dismExitCode) -ValueColor Red
            Write-AIOSaveField -Label (Get-AIOString 'save.lbl_elapsed') -Value $sw.Elapsed.ToString('hh\:mm\:ss') -ValueColor Gray
            Write-Host ""
            Write-Log -LogLevel ERROR -Message "SaveManager: Fallo en DISM al guardar cambios ($Mode). Codigo: $dismExitCode"
        }
        Pause
        return
    }

    if ($Mode -eq 'NewWim') {
        Clear-Host
        Write-AIOSaveBanner -Title (Get-AIOString 'save.newwim_title') -Subtitle (Get-AIOString 'save.newwim_subtitle') -BorderColor Green -TitleColor Green
        Write-Host ""
        Write-AIOSaveField -Label (Get-AIOString 'save.lbl_wim_file') -Value $Script:WIM_FILE_PATH -ValueColor White
        Write-AIOSaveField -Label (Get-AIOString 'save.lbl_base_index') -Value "#$($Script:MOUNTED_INDEX)" -ValueColor Cyan
        Write-AIOSaveField -Label (Get-AIOString 'save.lbl_mount_dir') -Value $Script:MOUNT_DIR -ValueColor Gray
        Write-Host ""
        Write-Host (Get-AIOString 'save.preparing') -ForegroundColor Cyan
        Write-Log -LogLevel INFO -Message "SaveManager: Modo NewWim (Capture-Image) activado. Descargando hives antes de solicitar destino y metadatos."
        try {
            Unmount-Hives
        } catch {
            Write-Log -LogLevel ERROR -Message "SaveManager: Error al desmontar hives en modo NewWim: $($_.Exception.Message)"
            Write-AIOWrappedWarning $_.Exception.Message
            Pause
            return
        }

        # 1. Seleccionar destino
        if ($Script:WIM_FILE_PATH) {
            try {
                $wimFileObject = Get-Item -LiteralPath $Script:WIM_FILE_PATH -ErrorAction Stop
                $baseName = $wimFileObject.BaseName
                $dirName = $wimFileObject.DirectoryName
            } catch {
                Write-Log -LogLevel ERROR -Message "SaveManager: No se pudo acceder al archivo WIM origen '$($Script:WIM_FILE_PATH)': $($_.Exception.Message)"
                Write-AIOWrappedWarning $_.Exception.Message
                Pause
                return
            }
        } else {
            $baseName = "Imagen"
            $dirName = "C:\"
        }

        $DEFAULT_DEST_PATH = Join-Path $dirName "${baseName}_MOD.wim"

        $DEST_WIM_PATH = Select-SavePathDialog -Title (Get-AIOString 'save.newwim_dialog_title') -Filter (Get-AIOString 'save.wim_filter') -DefaultFileName $DEFAULT_DEST_PATH
        if (-not $DEST_WIM_PATH) {
            Write-Log -LogLevel INFO -Message "SaveManager: El usuario cancelo la seleccion de la ruta destino para NewWim."
            Write-Warning (Get-AIOString 'common.operation_cancelled')
            Pause
            return
        }

        try {
            $destParent = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($DEST_WIM_PATH))
            $parentIdentity = Get-AIOFileIdentity $destParent
            $mountIdentity = Get-AIOFileIdentity $Script:MOUNT_DIR
            $sourceIdentity = Get-AIOFileIdentity $Script:WIM_FILE_PATH
            $previous = Get-AIOOutputSnapshot $DEST_WIM_PATH
            if ((Test-AIOPathWithin $parentIdentity.Path $mountIdentity.Path) -or ($previous -and $previous.Id -eq $sourceIdentity.Id)) {
                throw (Get-AIOString 'errors.e316')
            }
        } catch {
            Write-AIOWrappedWarning $_.Exception.Message
            Pause
            return
        }

        # 2. Auto-deteccion de Edicion y Metadatos
        Write-Host (Get-AIOString 'save.reading_os_meta') -ForegroundColor Yellow
        $defaultName = "Custom Image"
        $defaultDesc = Invoke-AIOWithBaseLanguage { Get-AIOString 'save.default_desc_fmt' (Get-Date -Format 'yyyy-MM-dd') }
        $dashMeta = $null
        try {
            if (Get-Command Get-AIOCachedDashboardMetadata -ErrorAction SilentlyContinue) {
                $dashMeta = Get-AIOCachedDashboardMetadata -MountState $Script:IMAGE_MOUNTED -MountPath $Script:MOUNT_DIR `
                    -ImagePath $Script:WIM_FILE_PATH -Index $Script:MOUNTED_INDEX -ForceRefresh:$Script:ForceMenuRefresh
                $dashName = if ($null -ne $dashMeta) { ([string]$dashMeta.Name).Trim() } else { '' }
                if ($dashName -and -not (Test-AIODashboardValueUnavailable $dashName)) {
                    $defaultName = $dashName
                }
            }
        } catch {
            Write-Log -LogLevel WARN -Message "SaveManager: No se pudo auto-detectar la edicion con los metadatos del Dashboard: $($_.Exception.Message)"
        }

        try {
            $effectiveEdition = if ($null -ne $dashMeta) { ([string]$dashMeta.Edition).Trim() } else { '' }
            if ($effectiveEdition -and -not (Test-AIODashboardValueUnavailable $effectiveEdition)) {
                $catalogPath = Join-Path $PSScriptRoot 'Catalogos\Ediciones.ps1'
                if (Test-Path -LiteralPath $catalogPath -PathType Leaf) {
                    $savedCatalogVar = Get-Variable -Name EditionCatalog -Scope Script -ErrorAction SilentlyContinue
                    $hadSavedCatalog = ($null -ne $savedCatalogVar)
                    $savedCatalogValue = if ($hadSavedCatalog) { $savedCatalogVar.Value } else { $null }
                    try {
                        Invoke-AIOWithBaseLanguage { . $catalogPath } | Out-Null
                        $catalogEntry = $script:EditionCatalog | Where-Object {
                            $_.EditionID -ieq $effectiveEdition
                        } | Select-Object -First 1
                        if ($null -ne $catalogEntry -and -not [string]::IsNullOrWhiteSpace([string]$catalogEntry.Description)) {
                            $defaultDesc = [string]$catalogEntry.Description
                        }
                    } finally {
                        if ($hadSavedCatalog) {
                            $script:EditionCatalog = $savedCatalogValue
                        } else {
                            Remove-Variable -Name EditionCatalog -Scope Script -ErrorAction SilentlyContinue
                        }
                    }
                }
            }
        } catch {
            Write-Log -LogLevel WARN -Message "SaveManager: No se pudo leer la descripcion del catalogo; se conserva la descripcion generica. $($_.Exception.Message)"
        }

        if ($defaultName -eq "Custom Image") {
            try {
                $info = Get-WindowsImage -ImagePath $Script:WIM_FILE_PATH -Index $Script:MOUNTED_INDEX -ErrorAction SilentlyContinue
                if ($info -and $info.ImageName) { $defaultName = $info.ImageName }
            } catch {}
        }

        Write-Host ""
        Write-AIOSaveField -Label (Get-AIOString 'save.lbl_destination') -Value $DEST_WIM_PATH -ValueColor Green
        Write-Host ""
        $IMAGE_NAME = Read-Host (Get-AIOString 'save.prompt_name' $defaultName)
        if ([string]::IsNullOrWhiteSpace($IMAGE_NAME)) { $IMAGE_NAME = $defaultName }

        Write-Host ("  " + (Get-AIOString 'save.default_desc_label')) -ForegroundColor Cyan -NoNewline
        Write-Host $defaultDesc -ForegroundColor Gray
        $IMAGE_DESC = Read-Host (Get-AIOString 'save.prompt_desc')
        if ([string]::IsNullOrWhiteSpace($IMAGE_DESC)) { $IMAGE_DESC = $defaultDesc }

        try {
            $source = Get-AIOWimContainerInfo -Path $Script:WIM_FILE_PATH
        } catch {
            Write-Log -LogLevel ERROR -Message "SaveManager: No se pudo leer el contenedor WIM origen '$($Script:WIM_FILE_PATH)': $($_.Exception.Message)"
            Write-AIOWrappedWarning $_.Exception.Message
            Pause
            return
        }
        $bootable = ($source.BootIndex -gt 0 -and $source.BootIndex -eq $Script:MOUNTED_INDEX)
        $bootableText = if ($bootable) { Get-AIOString 'common.yes' } else { Get-AIOString 'common.no' }

        Clear-Host
        Write-AIOSaveBanner -Title (Get-AIOString 'save.newwim_title') -Subtitle (Get-AIOString 'save.newwim_subtitle') -BorderColor Green -TitleColor Green
        Write-Host ""
        Write-AIOSaveField -Label (Get-AIOString 'save.lbl_mount_dir') -Value $Script:MOUNT_DIR -ValueColor Gray
        Write-AIOSaveField -Label (Get-AIOString 'save.lbl_destination') -Value $DEST_WIM_PATH -ValueColor Green
        Write-AIOSaveField -Label (Get-AIOString 'save.lbl_name') -Value $IMAGE_NAME -ValueColor Cyan
        Write-AIOSaveField -Label (Get-AIOString 'save.lbl_description') -Value $IMAGE_DESC -ValueColor White
        Write-AIOSaveField -Label (Get-AIOString 'save.lbl_compression') -Value (Get-AIOString 'save.val_compression_max') -ValueColor Gray
        Write-AIOSaveField -Label (Get-AIOString 'save.lbl_bootable') -Value $bootableText -ValueColor Yellow
        Write-Host ""
        Write-Host ('-' * 76) -ForegroundColor DarkGray
        Write-AIOWrappedHost (Get-AIOString 'save.capture_start') -ForegroundColor Yellow
        Write-AIOWrappedHost (Get-AIOString 'save.capture_wait') -ForegroundColor Gray
        Write-Host ""
        Write-Log -LogLevel ACTION -Message "SaveManager: Ejecutando DISM /Capture-Image desde la carpeta de montaje hacia '$DEST_WIM_PATH' (Nombre: $IMAGE_NAME)."

        $pending = Join-Path $destParent ('.captura-' + [Guid]::NewGuid().ToString('N') + '.wim')
        $captureScratch = $null
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $captureScratch = New-AIODismScratchDir -Prefix 'capture'
            $arguments = @('/Capture-Image', "/ImageFile:$pending", "/CaptureDir:$Script:MOUNT_DIR", "/Name:$IMAGE_NAME",
                "/Description:$IMAGE_DESC", '/Compress:max', '/CheckIntegrity', "/ScratchDir:$captureScratch")
            if ($bootable) { $arguments += '/Bootable' }
            $result = Invoke-AIOConsoleSystemTool -Tool dism.exe -TargetWimPath $pending -Arguments $arguments
            if ($result.ExitCode -ne 0) { throw (Get-AIOString 'errors.e039' -FormatArgs @(($result.ExitCode))) }
            $indexes = @(Get-WindowsImage -ImagePath $pending -ErrorAction Stop)
            $outputInfo = Get-AIOWimContainerInfo -Path $pending
            if ($indexes.Count -ne 1 -or $indexes[0].ImageIndex -ne 1 -or $indexes[0].ImageName -cne $IMAGE_NAME -or
                $outputInfo.BootIndex -ne [int]$bootable) { throw (Get-AIOString 'errors.e513') }
            if ((Get-AIOFileIdentity $destParent).Id -ne $parentIdentity.Id) { throw (Get-AIOString 'errors.e014') }
            Publish-AIOVerifiedFile $pending $DEST_WIM_PATH $previous
            $sw.Stop()

            $destFileObj = Get-Item -LiteralPath $DEST_WIM_PATH -ErrorAction SilentlyContinue
            $destSizeText = if ($destFileObj) { Format-AIOSaveBytes -Bytes $destFileObj.Length } else { Get-AIOString 'common.not_available' }

            Write-Host ""
            Write-AIOSaveBanner -Title (Get-AIOString 'save.capture_done_title') -BorderColor Green -TitleColor Green
            Write-Host ""
            Write-AIOSaveField -Label (Get-AIOString 'save.lbl_status') -Value (Get-AIOString 'save.capture_ok' $DEST_WIM_PATH) -ValueColor Green
            Write-AIOSaveField -Label (Get-AIOString 'save.lbl_name') -Value $IMAGE_NAME -ValueColor Cyan
            Write-AIOSaveField -Label (Get-AIOString 'save.lbl_output_file') -Value $DEST_WIM_PATH -ValueColor White
            Write-AIOSaveField -Label (Get-AIOString 'save.lbl_final_size') -Value $destSizeText -ValueColor Yellow
            Write-AIOSaveField -Label (Get-AIOString 'save.lbl_bootable') -Value $bootableText -ValueColor Gray
            Write-AIOSaveField -Label (Get-AIOString 'save.lbl_elapsed') -Value $sw.Elapsed.ToString('hh\:mm\:ss') -ValueColor Gray
            Write-Host ""
            Write-Log -LogLevel INFO -Message "SaveManager: Nueva copia verificada en '$DEST_WIM_PATH' ($destSizeText, $($sw.Elapsed.ToString('hh\:mm\:ss')))."
        } catch {
            $sw.Stop()
            Write-Host ""
            Write-AIOSaveBanner -Title (Get-AIOString 'save.capture_fail_title') -BorderColor Red -TitleColor Red
            Write-Host ""
            Write-AIOSaveField -Label (Get-AIOString 'save.lbl_status') -Value $_.Exception.Message -ValueColor Red
            Write-AIOSaveField -Label (Get-AIOString 'save.lbl_elapsed') -Value $sw.Elapsed.ToString('hh\:mm\:ss') -ValueColor Gray
            Write-Host ""
            Write-Log -LogLevel ERROR -Message "SaveManager: $($_.Exception.Message)"
        } finally {
            if ([IO.File]::Exists($pending)) { Remove-Item -LiteralPath $pending -Force -ErrorAction Continue }
            Remove-AIODismScratchDir -Path $captureScratch
        }
        Pause
        return
    }
}
