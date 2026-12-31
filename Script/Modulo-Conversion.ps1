# =================================================================
#  Modulo-Conversion
#
#  CONTENIDO   : Convert-VHD, Convert-ImageFormat (WIM/ESD/SWM), Convert-WIMToESD
#  DEPENDENCIAS DEL NUCLEO (heredadas via dot-source):
#    - Write-Log              : registro de eventos
#    - $Script:WIM_FILE_PATH  : ruta del archivo de imagen base (se actualiza al convertir)
#    - $Script:Scratch_DIR    : ruta al directorio temporal
#    - Select-PathDialog      : ui para seleccion de rutas de lectura
#    - Select-SavePathDialog  : ui para guardar nuevos archivos WIM/ESD/SWM
#    - Get-UnusedDriveLetter  : deteccion de unidades libres para VHD
#    - Find-AIOUpdateWimlib, Invoke-AIOUpdateWimlibRead, Get-AIOUpdateWimFileSha256,
#      ConvertTo-AIOUpdateNativeArgument : (Modulo-Actualizaciones.ps1) verificacion
#      e incorporacion de WinRE con wimlib, sin montar el WIM
#  CARGA       : . "$PSScriptRoot\Modulo-Conversion.ps1"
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

function Resolve-AIOConversionVhdImageName {
    param(
        [AllowNull()][string]$BaseName,
        [AllowNull()][string]$BuildNumber,
        [switch]$FromCatalog
    )
    if ([string]::IsNullOrWhiteSpace($BaseName)) { return '' }
    $name = $BaseName.Trim()
    $build = 0
    [void][int]::TryParse(([string]$BuildNumber).Trim(), [ref]$build)

    if ($FromCatalog) {
        if ($name -notmatch '^Windows\s+Server\b') {
            if ($build -ge 22000) {
                if ($name -notmatch '^Windows\s+11\b') {
                    $name = $name -replace '^Windows(?:\s+10)?\b', 'Windows 11'
                }
            } elseif ($build -ge 10240) {
                if ($name -notmatch '^Windows\s+(?:10|11)\b') {
                    $name = $name -replace '^Windows\b', 'Windows 10'
                }
            }
        }
    } else {
        if ($build -ge 22000 -and $name -notmatch '^Windows\s+(?:11|Server)\b') {
            $name = $name -replace '^Windows\s+10\b', 'Windows 11'
        }
    }
    return $name
}

# =============================================
#  FUNCIONES DE ACCION (Conversion de Imagen)
# =============================================
function Convert-VHD {
    Clear-Host
    Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_vhd_title') -Color Yellow
    Write-AIOWrappedHost (Get-AIOString 'conversion.vhd_intro') -ForegroundColor Gray
    
    Write-Log -LogLevel INFO -Message "ConvertVHD: Iniciando modulo de conversion inteligente de VHD/VHDX a WIM."

    # 1. Verificar modulo Hyper-V
    if (-not (Get-Command "Mount-Vhd" -ErrorAction SilentlyContinue)) {
        Write-Log -LogLevel ERROR -Message "ConvertVHD: Faltan dependencias. El cmdlet 'Mount-Vhd' no esta disponible."
        Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_dependency_missing') -Color Red
        Write-AIOWrappedHost (Get-AIOString 'conversion.vhd_no_cmdlet') -ForegroundColor Red
        Write-AIOWrappedHost (Get-AIOString 'conversion.vhd_need_hyperv') -ForegroundColor Gray
        Write-Host ""
        Write-AIOWrappedHost (Get-AIOString 'conversion.vhd_fix_hint') -ForegroundColor Yellow
        Write-Host "Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-Management-PowerShell" -ForegroundColor Cyan
        Write-Host ""
        Pause; return
    }

    # 2. Seleccion de Archivo
    Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_source_dest') -Step 1
    Write-AIOWrappedHost (Get-AIOString 'conversion.vhd_select_hint') -ForegroundColor Gray
    $path = Select-PathDialog -DialogType File -Title (Get-AIOString 'conversion.vhd_dialog_src') -Filter (Get-AIOString 'conversion.vhd_filter')
    if (-not $path) { 
        Write-Log -LogLevel INFO -Message "ConvertVHD: El usuario cancelo la seleccion del archivo de origen."
        Write-Warning (Get-AIOString 'common.operation_cancelled'); Pause; return 
    }
    $VHD_FILE_PATH = $path
    Write-Log -LogLevel INFO -Message "ConvertVHD: Archivo origen seleccionado -> $VHD_FILE_PATH"

    # 3. Seleccion de Destino
    try {
        $vhdFileObject = Get-Item -LiteralPath $VHD_FILE_PATH -ErrorAction Stop
    } catch {
        Write-Log -LogLevel ERROR -Message "ConvertVHD: No se pudo acceder al archivo VHD '$VHD_FILE_PATH': $($_.Exception.Message)"
        Write-AIOWrappedWarning $_.Exception.Message
        Pause
        return
    }
    Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_source') -Value $VHD_FILE_PATH
    Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_source_size') -Value (Format-AIOConversionSize -Bytes $vhdFileObject.Length)
    $DEFAULT_DEST_PATH = Join-Path $vhdFileObject.DirectoryName "$($vhdFileObject.BaseName).wim"

    $DEST_WIM_PATH = Select-SavePathDialog -Title (Get-AIOString 'conversion.vhd_dialog_dst') -Filter (Get-AIOString 'save.wim_filter') -DefaultFileName $DEFAULT_DEST_PATH
    if (-not $DEST_WIM_PATH) { 
        Write-Log -LogLevel INFO -Message "ConvertVHD: El usuario cancelo la seleccion del archivo de destino."
        Write-Warning (Get-AIOString 'common.operation_cancelled'); Pause; return 
    }
    Write-Log -LogLevel INFO -Message "ConvertVHD: Archivo destino establecido -> $DEST_WIM_PATH"
    Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_destination') -Value $DEST_WIM_PATH
    Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_compression') -Value (Get-AIOString 'conversion.val_compression_max')

    # 4. Proceso de Montaje y Captura
    Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_windows_recovery') -Step 2
    Write-Host (Get-AIOString 'conversion.vhd_mounting') -ForegroundColor Gray
    Write-Log -LogLevel ACTION -Message "ConvertVHD: Iniciando proceso de montaje y analisis de particiones."

    $DRIVE_LETTER = $null
    $mountedDisk = $null
    $temporaryAccessPaths = New-Object 'System.Collections.Generic.List[object]'
    $workRoot = $null
    $pendingWim = $null
    $cleanupSafe = $true
    $hiveLocked = $false
    $lockedTempHive = $null
    $winreSource = $null
    $winreHash = $null
    $injectWinRE = $false
    $conversionCompleted = $false
    $timer = $null

    try {
        # Publicar el resultado solo cuando la captura y WinRE esten verificados.
        if ([IO.Path]::GetFullPath($DEST_WIM_PATH) -eq [IO.Path]::GetFullPath($VHD_FILE_PATH)) {
            throw (Get-AIOString 'errors.e098')
        }
        if ((Get-VHD -Path $VHD_FILE_PATH -ErrorAction Stop).Attached) {
            throw (Get-AIOString 'errors.e086')
        }
        $sessionId = [guid]::NewGuid().ToString('N')
        $workRoot = Join-Path $Script:Scratch_DIR "ConvertVHD_$sessionId"
        New-Item -Path $workRoot -ItemType Directory -ErrorAction Stop | Out-Null
        $pendingWim = Join-Path (Split-Path -Path $DEST_WIM_PATH -Parent) "ConvertVHD_$sessionId.partial.wim"

        # A. Montar VHD
        $mountedDisk = Mount-Vhd -Path $VHD_FILE_PATH -NoDriveLetter -PassThru -ErrorAction Stop
        Start-Sleep -Seconds 2

        # B. Obtener particiones y encontrar Windows
        $vhdDisk = $mountedDisk | Get-Disk -ErrorAction Stop
        $allPartitions = @(Get-Partition -DiskNumber $vhdDisk.Number -ErrorAction Stop)
        $partitions = $allPartitions | Where-Object { 
            $_.Type -notin @('System', 'Reserved', 'Recovery') -and 
            $_.IsHidden -eq $false -and
            $_.Size -gt 500MB 
        }

        foreach ($part in $partitions) {
            $currentLet = $part.DriveLetter
            $assignedTemp = $false
            
            if (-not $currentLet) {
                try {
                    $freeLet = Get-UnusedDriveLetter
                    Write-Host (Get-AIOString 'conversion.vhd_inspecting_part' $part.PartitionNumber $freeLet) -ForegroundColor Gray
                    Set-Partition -InputObject $part -NewDriveLetter $freeLet -ErrorAction Stop
                    $currentLet = $freeLet
                    $assignedTemp = $true
                    $temporaryAccessPaths.Add([pscustomobject]@{
                        Partition = $part
                        AccessPath = "$($freeLet):\"
                    })
                    
                    $timeout = 50
                    while (-not (Test-Path -LiteralPath "$($freeLet):\") -and $timeout -gt 0) { Start-Sleep -Milliseconds 100; $timeout-- }
                } catch { continue }
            }

            if ($currentLet) {
                $winPath = "$currentLet`:\Windows\System32\config\SYSTEM"
                if (Test-Path -LiteralPath $winPath) {
                    $DRIVE_LETTER = $currentLet
                    Write-AIOConversionField -Label 'Windows' -Value "$DRIVE_LETTER`:\Windows" -Color Green
                    Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_partition') -Value ("{0} | {1}" -f $part.PartitionNumber, (Format-AIOConversionSize -Bytes $part.Size))
                    break 
                } else {
                    Write-Host (Get-AIOString 'conversion.vhd_skip_part' $currentLet) -ForegroundColor Gray
                    if ($assignedTemp) {
                        Remove-PartitionAccessPath -InputObject $part -AccessPath "$($currentLet):\" -ErrorAction Stop
                        $temporaryAccessPaths.RemoveAt($temporaryAccessPaths.Count - 1)
                    }
                }
            }
        }

        if (-not $DRIVE_LETTER) {
            throw (Get-AIOString 'errors.e444')
        }

        # C. Buscar WinRE dentro de Windows y en las particiones del mismo VHD.
        Write-Host ''
        Write-Host (Get-AIOString 'conversion.vhd_searching_winre') -ForegroundColor Gray
        $windowsRoot = "$($DRIVE_LETTER):\"
        $embeddedWinRE = Join-Path $windowsRoot 'Windows\System32\Recovery\winre.wim'
        if (Test-Path -LiteralPath $embeddedWinRE -PathType Leaf -ErrorAction Stop) {
            $winreSource = $embeddedWinRE
            Write-AIOConversionField -Label 'WinRE' -Value (Get-AIOString 'conversion.winre_included_in_windows') -Color Green
        } else {
            $candidates = New-Object 'System.Collections.Generic.List[object]'
            $localRecovery = Join-Path $windowsRoot 'Recovery\WindowsRE\winre.wim'
            if (Test-Path -LiteralPath $localRecovery -PathType Leaf -ErrorAction Stop) {
                $candidates.Add([pscustomobject]@{ Path = $localRecovery; PartitionNumber = $part.PartitionNumber })
            }
            $recoveryPartitions = @($allPartitions | Where-Object {
                $_.Type -eq 'Recovery' -or
                ([string]$_.GptType).Trim('{}') -eq 'de94bba4-06d1-4d40-a16a-bfd50179d6ac' -or
                $_.MbrType -eq 0x27
            })
            foreach ($recoveryPart in $recoveryPartitions) {
                if ($recoveryPart.DriveLetter) {
                    $recoveryRoot = "$($recoveryPart.DriveLetter):\"
                } else {
                    $recoveryRoot = Join-Path $workRoot "Recovery_$($recoveryPart.PartitionNumber)"
                    New-Item -Path $recoveryRoot -ItemType Directory -ErrorAction Stop | Out-Null
                    $temporaryAccessPaths.Add([pscustomobject]@{
                        Partition = $recoveryPart
                        AccessPath = $recoveryRoot
                    })
                    Add-PartitionAccessPath -InputObject $recoveryPart -AccessPath $recoveryRoot -ErrorAction Stop
                }
                $recoveryFile = Join-Path $recoveryRoot 'Recovery\WindowsRE\winre.wim'
                if (Test-Path -LiteralPath $recoveryFile -PathType Leaf -ErrorAction Stop) {
                    $candidates.Add([pscustomobject]@{
                        Path = $recoveryFile
                        PartitionNumber = $recoveryPart.PartitionNumber
                    })
                }
            }
            if ($candidates.Count -eq 1) {
                $winreSource = $candidates[0].Path
            } elseif ($candidates.Count -gt 1) {
                Write-Host ''
                Write-AIOWrappedHost (Get-AIOString 'conversion.vhd_multi_winre') -ForegroundColor Yellow
                Write-Host ('  {0,-8} {1,-11} {2}' -f (Get-AIOString 'conversion.vhd_winre_col_copy'), (Get-AIOString 'conversion.vhd_winre_col_part'), (Get-AIOString 'conversion.vhd_winre_col_file')) -ForegroundColor Gray
                for ($i = 0; $i -lt $candidates.Count; $i++) {
                    Write-Host ('  {0,-8} {1,-11} {2}' -f ('[' + ($i + 1) + ']'), $candidates[$i].PartitionNumber, $candidates[$i].Path) -ForegroundColor White
                }
                Write-Host ''
                $choice = 0
                do {
                    $answer = Read-Host (Get-AIOString 'conversion.vhd_winre_prompt')
                    if ([string]::IsNullOrWhiteSpace($answer)) { throw (Get-AIOString 'errors.e026') }
                } until ([int]::TryParse($answer, [ref]$choice) -and $choice -ge 1 -and $choice -le $candidates.Count)
                $winreSource = $candidates[$choice - 1].Path
            }
            $injectWinRE = -not [string]::IsNullOrEmpty($winreSource)
        }

        if ($winreSource) {
            if ((Get-Item -LiteralPath $winreSource -Force -ErrorAction Stop).Length -eq 0) {
                throw (Get-AIOString 'errors.e089' -FormatArgs @($winreSource))
            }
            Write-Log -LogLevel INFO -Message "ConvertVHD: WinRE seleccionado -> $winreSource"
            Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_winre_source') -Value $winreSource
            # Falla rapido, antes de la captura larga: wimlib verify + dependencias de incorporacion.
            Assert-AIOConversionWinREIntegrity -WinREPath $winreSource
            $winreHash = (Get-FileHash -LiteralPath $winreSource -Algorithm SHA256 -ErrorAction Stop).Hash
            if ($injectWinRE) {
                Write-AIOConversionField -Label 'WinRE' -Value (Get-AIOString 'conversion.val_winre_will_embed') -Color Cyan
            }
        } else {
            Write-AIOWrappedWarning (Get-AIOString 'conversion.vhd_no_winre_warn')
            Write-Log -LogLevel WARN -Message 'ConvertVHD: Captura sin WinRE; archivo ausente en el VHD.'
        }

        # =========================================================
        #  Auto-Detección de Edición y Petición de Metadatos (ACTUALIZADO CON CATÁLOGO)
        # =========================================================
        Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_image_data') -Step 3
        Write-Host (Get-AIOString 'conversion.vhd_detecting_edition') -ForegroundColor Gray
        $defaultName = "Captured VHD"
        $defaultDesc = Get-AIOString 'conversion.vhd_default_desc_fmt' (Get-Date -Format 'yyyy-MM-dd')
        $softwareHive = "$DRIVE_LETTER`:\Windows\System32\config\SOFTWARE"

        if (Test-Path -LiteralPath $softwareHive) {
            $tempSubKey = "TempVhdSoft_$([System.Guid]::NewGuid().ToString('N').Substring(0,8))"
            $tempHive = "HKLM\$tempSubKey"
            $hiveLoaded = $false
            $hiveUnloadFailed = $false
            try {
                & reg.exe load $tempHive $softwareHive 2>$null | Out-Null

                if ($LASTEXITCODE -eq 0) {
                    $hiveLoaded = $true
                    $regData = Get-ItemProperty -Path "Registry::$tempHive\Microsoft\Windows NT\CurrentVersion" -ErrorAction SilentlyContinue

                    if ($regData) {
                        if ($regData.EditionID -and (Get-Command Get-WindowsEditionMetadata -ErrorAction SilentlyContinue)) {
                            $metadata = Get-WindowsEditionMetadata -QueryString $regData.EditionID
                            $defaultName = Resolve-AIOConversionVhdImageName -BaseName ([string]$metadata.Name) -BuildNumber ([string]$regData.CurrentBuildNumber) -FromCatalog
                            $defaultDesc = $metadata.Description
                        } elseif ($regData.ProductName) {
                            $defaultName = Resolve-AIOConversionVhdImageName -BaseName ([string]$regData.ProductName) -BuildNumber ([string]$regData.CurrentBuildNumber)
                        }
                    }
                }
            } catch {
                Write-Log -LogLevel WARN -Message "ConvertVHD: No se pudo auto-detectar la edicion en el registro offline."
            } finally {
                if ($hiveLoaded) {
                    $unloaded = $false
                    for ($attempt = 0; $attempt -lt 4 -and -not $unloaded; $attempt++) {
                        [GC]::Collect()
                        [GC]::WaitForPendingFinalizers()
                        [GC]::Collect()
                        & reg.exe unload $tempHive 2>$null | Out-Null
                        if ($LASTEXITCODE -eq 0) {
                            $unloaded = $true
                            break
                        }
                        if (([System.Management.Automation.PSTypeName]'NativeRegistry').Type) {
                            try {
                                if (Get-Command Enable-Privileges -ErrorAction SilentlyContinue) {
                                    try { Enable-Privileges -Privileges @('SeBackupPrivilege', 'SeRestorePrivilege') } catch {}
                                }
                                if ([NativeRegistry]::RegUnLoadKey([NativeRegistry]::HKEY_LOCAL_MACHINE, $tempSubKey) -eq 0) {
                                    $unloaded = $true
                                    break
                                }
                            } catch {}
                        }
                        if ($attempt -lt 3) { Start-Sleep -Milliseconds (150 * ($attempt + 1)) }
                    }
                    if (-not $unloaded) {
                        $hiveUnloadFailed = $true
                        $hiveLocked = $true
                        $lockedTempHive = $tempHive
                        $cleanupSafe = $false
                        Write-Log -LogLevel ERROR -Message "ConvertVHD: No se pudo descargar la colmena temporal '$tempHive' tras 4 intentos (codigo=$LASTEXITCODE). Abortando captura y desmontaje del VHD para evitar corrupcion mientras permanece bloqueada."
                    }
                }
            }
            if ($hiveUnloadFailed) {
                throw (Get-AIOString 'conversion.throw_unload_hive' $tempHive)
            }
        }

        Write-Host ''
        Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_name') -Value $defaultName
        Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_description') -Value $defaultDesc
        Write-Host ''
        Write-AIOWrappedHost (Get-AIOString 'conversion.vhd_default_hint') -ForegroundColor Gray
        $inputName = Read-Host (Get-AIOString 'conversion.vhd_name_prompt')
        $inputDesc = Read-Host (Get-AIOString 'conversion.vhd_desc_prompt')
        
        if ([string]::IsNullOrWhiteSpace($inputName)) { $IMAGE_NAME = $defaultName } else { $IMAGE_NAME = $inputName }
        if ([string]::IsNullOrWhiteSpace($inputDesc)) { $IMAGE_DESC = $defaultDesc } else { $IMAGE_DESC = $inputDesc }

        Write-Log -LogLevel INFO -Message "ConvertVHD: Metadatos -> Nombre: [$IMAGE_NAME] | Desc: [$IMAGE_DESC]"

        Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_windows_capture') -Step 4
        Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_volume') -Value "$DRIVE_LETTER`:\"
        Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_destination') -Value $DEST_WIM_PATH
        Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_name') -Value $IMAGE_NAME
        Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_description') -Value $IMAGE_DESC
        Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_compression') -Value (Get-AIOString 'conversion.val_compression_max')
        Write-Host ''
        Write-AIOWrappedHost (Get-AIOString 'conversion.vhd_time_note') -ForegroundColor Gray
        $timer = [Diagnostics.Stopwatch]::StartNew()
        Write-Host (Get-AIOString 'conversion.vhd_trimming') -ForegroundColor Gray
        try { Optimize-Volume -DriveLetter $DRIVE_LETTER -ReTrim -ErrorAction Stop | Out-Null } catch {}
        
        # 5. Captura (DISM)
        Write-AIOWrappedHost (Get-AIOString 'conversion.vhd_capturing') -ForegroundColor Cyan
        Write-Host ''
        
        $vhdCaptureScratch = New-AIODismScratchDir -Prefix 'vhdcap' -BaseDir $workRoot
        $captureResult = Invoke-AIOConsoleSystemTool -Tool dism.exe -TargetWimPath $pendingWim -Arguments @(
            '/Capture-Image',
            "/ImageFile:$pendingWim",
            "/CaptureDir:$DRIVE_LETTER`:\",
            "/Name:$IMAGE_NAME",
            "/Description:$IMAGE_DESC",
            '/Compress:max',
            '/CheckIntegrity',
            "/ScratchDir:$vhdCaptureScratch"
        )

        if ($captureResult.ExitCode -ne 0) { throw (Get-AIOString 'errors.e230' -FormatArgs @($captureResult.ExitCode)) }

        Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_winre_finish') -Step 5
        if ($winreSource) {
            if ($injectWinRE) {
                Write-AIOWrappedHost (Get-AIOString 'conversion.vhd_adding_winre') -ForegroundColor Cyan
                Add-AIOConversionWinREToWim -WimPath $pendingWim -WinREPath $winreSource -Index 1
            }

            # Comprobacion final por lectura binaria directa desde el WIM guardado, sin montaje ni copia temporal.
            Write-AIOWrappedHost (Get-AIOString 'conversion.vhd_verifying_winre') -ForegroundColor Gray
            $embeddedHash = Get-AIOUpdateWimFileSha256 -WimPath $pendingWim -Index 1 -ImagePath 'Windows/System32/Recovery/winre.wim'
            if ($embeddedHash -ne $winreHash) {
                throw (Get-AIOString 'errors.e617')
            }
            Write-Log -LogLevel INFO -Message "ConvertVHD: WinRE verificado dentro del WIM. SHA256=$winreHash"
            Write-AIOConversionField -Label 'WinRE' -Value (Get-AIOString 'conversion.val_winre_verified') -Color Green
        } else {
            Write-AIOConversionField -Label 'WinRE' -Value (Get-AIOString 'conversion.val_winre_not_found') -Color Yellow
        }

        Write-Host (Get-AIOString 'conversion.vhd_saving_wim') -ForegroundColor Gray
        # El temporal esta junto al destino para publicar en el mismo volumen.
        if (Test-Path -LiteralPath $DEST_WIM_PATH) {
            [IO.File]::Replace($pendingWim, $DEST_WIM_PATH, [NullString]::Value)
        } else {
            [IO.File]::Move($pendingWim, $DEST_WIM_PATH)
        }
        $pendingWim = $null
        if ($Script:IMAGE_MOUNTED -eq 0) {
            $Script:WIM_FILE_PATH = $DEST_WIM_PATH
        }
        $conversionCompleted = $true
        Write-Log -LogLevel INFO -Message "ConvertVHD: WIM publicado -> $DEST_WIM_PATH"

    } catch {
        Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_not_completed') -Color Red
        Write-AIOWrappedHost "  $($_.Exception.Message)" -ForegroundColor Red
        Write-Log -LogLevel ERROR -Message "ConvertVHD: Excepcion critica durante la conversion - $($_.Exception.Message)"
    } finally {
        if ($hiveLocked) {
            Write-Log -LogLevel WARN -Message "ConvertVHD: Desmontaje automatico del VHD omitido porque la colmena temporal '$lockedTempHive' sigue cargada. Se conserva el VHD montado para limpieza manual segura."
        } else {
            # Retirar solo los accesos temporales creados por esta operacion.
            foreach ($access in $temporaryAccessPaths) {
                try {
                    Remove-PartitionAccessPath -InputObject $access.Partition -AccessPath $access.AccessPath -ErrorAction Stop
                } catch {
                    $cleanupSafe = $false
                    Write-AIOWrappedWarning (Get-AIOString 'conversion.vhd_remove_access_warn' $access.AccessPath $_.Exception.Message)
                }
            }
            if ($mountedDisk) {
                try {
                    Write-Host (Get-AIOString 'conversion.vhd_unmounting') -ForegroundColor Gray
                    Dismount-Vhd -Path $VHD_FILE_PATH -ErrorAction Stop
                } catch {
                    $cleanupSafe = $false
                    Write-AIOWrappedWarning (Get-AIOString 'conversion.vhd_unmount_warn' $_.Exception.Message)
                }
            }
        }
        if ($pendingWim -and (Test-Path -LiteralPath $pendingWim)) {
            Remove-Item -LiteralPath $pendingWim -Force -ErrorAction SilentlyContinue
        }
        # Nunca recorrer recursivamente una carpeta que pueda seguir montada.
        if ($cleanupSafe -and $workRoot -and (Test-Path -LiteralPath $workRoot)) {
            $hasReparseDir = $false
            try {
                $workRootItem = Get-Item -LiteralPath $workRoot -Force -ErrorAction Stop
                if (($workRootItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                    $hasReparseDir = $true
                } else {
                    $pendingDirs = New-Object 'System.Collections.Generic.Queue[System.IO.DirectoryInfo]'
                    $pendingDirs.Enqueue([System.IO.DirectoryInfo]$workRootItem)
                    while ($pendingDirs.Count -gt 0 -and -not $hasReparseDir) {
                        $curDir = $pendingDirs.Dequeue()
                        foreach ($subDir in $curDir.GetDirectories()) {
                            if (($subDir.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                                $hasReparseDir = $true
                                break
                            }
                            $pendingDirs.Enqueue($subDir)
                        }
                    }
                }
            } catch {
                $hasReparseDir = $true
            }
            if ($hasReparseDir) {
                $cleanupSafe = $false
                Write-Log -LogLevel WARN -Message "ConvertVHD: Se omitio la eliminacion recursiva de '$workRoot' porque contiene un directorio ReparsePoint."
            } else {
                Remove-Item -LiteralPath $workRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        if ($timer) { $timer.Stop() }
        if ($conversionCompleted) {
            if ($cleanupSafe) {
                Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_completed') -Color Green
            } else {
                Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_wim_review_cleanup') -Color Yellow
            }
            Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_wim_file') -Value $DEST_WIM_PATH
            Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_name') -Value $IMAGE_NAME
            Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_compression') -Value (Get-AIOString 'conversion.val_compression_lzx')
            $resultFile = Get-Item -LiteralPath $DEST_WIM_PATH -ErrorAction SilentlyContinue
            if ($resultFile) {
                Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_final_size') -Value (Format-AIOConversionSize -Bytes $resultFile.Length)
            }
            if ($timer) {
                Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_elapsed') -Value $timer.Elapsed.ToString('hh\:mm\:ss')
            }
            if ($winreSource) {
                Write-AIOConversionField -Label 'WinRE' -Value 'Windows\System32\Recovery\winre.wim' -Color Green
                Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_verification') -Value (Get-AIOString 'conversion.val_winre_sha_ok') -Color Green
            } else {
                Write-AIOConversionField -Label 'WinRE' -Value (Get-AIOString 'conversion.val_winre_absent') -Color Yellow
            }
            if ($cleanupSafe) {
                Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_mounts') -Value (Get-AIOString 'conversion.val_mounts_closed') -Color Green
            } else {
                Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_mounts') -Value (Get-AIOString 'conversion.val_mounts_review') -Color Yellow
            }
            Write-Host ''
        }
        Pause
    }
}

# Conversion SWM: no montar/aplicar imagenes ni modificar archivos de origen.
function Get-AIOWimContainerInfo {
    param([string]$Path)
    if (-not ('AIOWimContainerV1' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
public static class AIOWimContainerV1 {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct Info {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string WimPath;
        public Guid Guid;
        public uint ImageCount, CompressionType;
        public ushort PartNumber, TotalParts;
        public uint BootIndex, WimAttributes, WimFlagsAndAttr;
    }
    [DllImport("wimgapi.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern IntPtr WIMCreateFile(string path, uint access, uint disposition, uint flags, uint compression, out uint result);
    [DllImport("wimgapi.dll", ExactSpelling = true, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool WIMGetAttributes(IntPtr handle, out Info info, uint size);
    [DllImport("wimgapi.dll", ExactSpelling = true, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool WIMCloseHandle(IntPtr handle);
    public static Info Read(string path) {
        uint result;
        // Acceso de consulta, WIM_OPEN_EXISTING; no se modifica la imagen.
        IntPtr handle = WIMCreateFile(path, 0, 3, 0, 0, out result);
        if (handle == IntPtr.Zero || handle == new IntPtr(-1)) throw new Win32Exception(Marshal.GetLastWin32Error());
        try {
            Info info;
            if (!WIMGetAttributes(handle, out info, (uint)Marshal.SizeOf(typeof(Info)))) throw new Win32Exception(Marshal.GetLastWin32Error());
            return info;
        } finally { WIMCloseHandle(handle); }
    }
}
'@
    }
    [AIOWimContainerV1]::Read([IO.Path]::GetFullPath($Path))
}

function Get-AIOSwmSet {
    param([string]$FirstPart)
    $first = Get-Item -LiteralPath $FirstPart -Force -ErrorAction Stop
    if ($first.Extension -ine '.swm') { throw (Get-AIOString 'errors.e583') }
    $info = Get-AIOWimContainerInfo -Path $first.FullName
    if ($info.PartNumber -ne 1) { throw (Get-AIOString 'errors.e581') }
    if ($info.TotalParts -lt 1 -or $info.ImageCount -lt 1) { throw (Get-AIOString 'errors.e347') }
    # El patron que se pasara a DISM debe contener exclusivamente este conjunto.
    $files = @(Get-ChildItem -LiteralPath $first.DirectoryName -File -Force -ErrorAction Stop | Where-Object {
        $_.Extension -ieq '.swm' -and $_.BaseName.StartsWith($first.BaseName, [StringComparison]::OrdinalIgnoreCase)
    })
    if ($files.Count -ne $info.TotalParts) {
        throw (Get-AIOString 'errors.e024' -FormatArgs @(($info.TotalParts), ($files.Count)))
    }
    $parts = @{}
    foreach ($file in $files) {
        $part = Get-AIOWimContainerInfo -Path $file.FullName
        $number = [int]$part.PartNumber
        if ($part.Guid -ne $info.Guid -or $part.TotalParts -ne $info.TotalParts -or
            $number -lt 1 -or $number -gt $info.TotalParts -or $parts.ContainsKey($number)) {
            throw (Get-AIOString 'errors.e537' -FormatArgs @(($file.Name)))
        }
        $expectedName = $first.BaseName + $(if ($number -eq 1) { '' } else { [string]$number }) + '.swm'
        if ($file.Name -ine $expectedName) { throw (Get-AIOString 'errors.e532' -FormatArgs @(($file.Name), $expectedName)) }
        $parts[$number] = $file
    }
    [pscustomobject]@{
        First = $first.FullName; Pattern = (Join-Path $first.DirectoryName ($first.BaseName + '*.swm'))
        Info = $info; Files = @(1..([int]$info.TotalParts) | ForEach-Object { $parts[$_] })
    }
}

function Invoke-AIOSwmDism {
    param([string[]]$Arguments)

    $result = Invoke-AIOConsoleSystemTool -Tool dism.exe -Arguments $Arguments

    if ($result.ExitCode -ne 0) {
        throw (Get-AIOString 'errors.e035' -FormatArgs @(($Arguments[0]), $result.ExitCode))
    }
}

# Presentacion compartida: Write-Host no agrega datos al resultado de las funciones.
function Write-AIOConversionSection {
    param([string]$Title, [int]$Step = 0, [ConsoleColor]$Color = 'Cyan')
    Write-Host ''
    Write-Host ('  ' + ('-' * 64)) -ForegroundColor DarkCyan
    if ($Step -gt 0) {
        Write-Host ('  [{0}/5] {1}' -f $Step, $Title) -ForegroundColor $Color
    } else {
        Write-Host ('  ' + $Title) -ForegroundColor $Color
    }
    Write-Host ('  ' + ('-' * 64)) -ForegroundColor DarkCyan
}

function Write-AIOConversionField {
    param([string]$Label, [string]$Value, [ConsoleColor]$Color = 'White')
    Write-Host ('  {0,-14} ' -f ($Label + ':')) -NoNewline -ForegroundColor Gray
    Write-Host $Value -ForegroundColor $Color
}

# Verificacion de WinRE equivalente a Modulo-Actualizaciones: wimlib verify sin montaje.
# No usa Assert-AIOUpdateWinREIntegrity porque esta registra en el estado de sesion de Actualizaciones.
# Tambien comprueba aqui (antes de la captura) todas las dependencias de Modulo-Actualizaciones
# que se usaran despues, para no fallar al final de una captura larga.
function Assert-AIOConversionWinREIntegrity {
    param([Parameter(Mandatory = $true)] [string]$WinREPath)

    foreach ($nombre in 'Find-AIOUpdateWimlib', 'Invoke-AIOUpdateWimlibRead', 'Get-AIOUpdateWimFileSha256', 'ConvertTo-AIOUpdateNativeArgument') {
        if (-not (Get-Command $nombre -CommandType Function -ErrorAction SilentlyContinue)) {
            throw (Get-AIOString 'errors.e253' -FormatArgs @($nombre))
        }
    }
    if (-not (Test-Path -LiteralPath $WinREPath -PathType Leaf)) {
        throw (Get-AIOString 'errors.e394' -FormatArgs @($WinREPath))
    }
    if (-not (Find-AIOUpdateWimlib)) {
        throw (Get-AIOString 'errors.e574')
    }

    Write-AIOWrappedHost (Get-AIOString 'conversion.winre_verifying_wimlib') -ForegroundColor Gray
    Write-Log -LogLevel INFO -Message "ConvertVHD: wimlib-imagex verify '$WinREPath'."
    $timer = [Diagnostics.Stopwatch]::StartNew()
    # Solo lectura; sin --nocheck para que se verifiquen todos los datos.
    $result = Invoke-AIOUpdateWimlibRead -Arguments @('verify', $WinREPath)
    $timer.Stop()
    foreach ($line in @($result.Output)) {
        if (-not [string]::IsNullOrWhiteSpace($line)) {
            Write-Log -LogLevel INFO -Message "ConvertVHD wimlib verify: $line"
        }
    }
    if (-not $result.Success -or $result.ExitCode -ne 0) {
        $detail = (@($result.Output | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Last 8) -join ' | ')
        throw (Get-AIOString 'errors.e638' -FormatArgs @($WinREPath, ($result.ExitCode), $detail))
    }
    Write-Log -LogLevel INFO -Message ("ConvertVHD: WinRE verificado con wimlib en {0:N2} s." -f $timer.Elapsed.TotalSeconds)
    Write-Host (Get-AIOString 'conversion.winre_verified_ok') -ForegroundColor Green
}

# Incorpora winre.wim al WIM capturado sin montarlo (wimlib update, append en sitio).
# --include-integrity conserva la tabla de integridad sin verificar antes todo el WIM.
# --no-acls: el archivo hereda permisos del directorio destino, igual que con Copy-Item en el montaje.
function Add-AIOConversionWinREToWim {
    param(
        [Parameter(Mandatory = $true)] [string]$WimPath,
        [Parameter(Mandatory = $true)] [string]$WinREPath,
        [ValidateRange(1, 2147483647)] [int]$Index = 1
    )

    foreach ($nombre in 'Find-AIOUpdateWimlib', 'ConvertTo-AIOUpdateNativeArgument') {
        if (-not (Get-Command $nombre -CommandType Function -ErrorAction SilentlyContinue)) {
            throw (Get-AIOString 'errors.e252' -FormatArgs @($nombre))
        }
    }
    $wimlib = Find-AIOUpdateWimlib
    if (-not $wimlib) { throw (Get-AIOString 'errors.e573') }
    if (-not (Test-Path -LiteralPath $WinREPath -PathType Leaf)) { throw (Get-AIOString 'errors.e395' -FormatArgs @($WinREPath)) }

    # wimupdate interpreta las comillas internas por si mismo; las rutas de Windows no pueden contener comillas dobles.
    $quote = if ($WinREPath.Contains("'")) { '"' } else { "'" }
    $command = "add $quote$WinREPath$quote '/Windows/System32/Recovery/winre.wim'"
    $arguments = @('update', $WimPath, [string]$Index, '--no-acls', '--include-integrity', "--command=$command")

    Write-Log -LogLevel INFO -Message "ConvertVHD: wimlib-imagex update (add WinRE) sobre '$WimPath'."
    $start = New-Object System.Diagnostics.ProcessStartInfo
    $start.FileName = $wimlib
    $start.Arguments = (@($arguments | ForEach-Object { ConvertTo-AIOUpdateNativeArgument -Argument $_ }) -join ' ')
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $start
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $started = $false
    try {
        if (-not $process.Start()) { throw (Get-AIOString 'errors.e501') }
        $started = $true
        # Drenar stderr en paralelo evita bloquear la tuberia de salida.
        $errorsTask = $process.StandardError.ReadToEndAsync()
        $stdout = $process.StandardOutput.ReadToEnd()
        $process.WaitForExit()
        $stderr = $errorsTask.GetAwaiter().GetResult()
        $lines = @(($stdout + "`n" + $stderr) -split "[\r\n]+" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        foreach ($line in $lines) { Write-Log -LogLevel INFO -Message "ConvertVHD wimlib update: $line" }
        if ($process.ExitCode -ne 0) {
            $detail = (@($lines | Select-Object -Last 8) -join ' | ')
            throw (Get-AIOString 'errors.e637' -FormatArgs @(($process.ExitCode), $detail))
        }
        Write-Log -LogLevel INFO -Message ("ConvertVHD: WinRE incorporado con wimlib en {0:N2} s." -f $timer.Elapsed.TotalSeconds)
    }
    finally {
        $timer.Stop()
        if ($started) {
            try {
                if (-not $process.HasExited) {
                    $process.Kill()
                    [void]$process.WaitForExit(5000)
                }
            } catch {}
        }
        if ($null -ne $process) { $process.Dispose() }
    }
}

function Format-AIOConversionSize {
    param([long]$Bytes)
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N2} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N2} KB' -f ($Bytes / 1KB)) }
    return ('{0} bytes' -f $Bytes)
}

function Read-AIOConversionIndices {
    param([object[]]$Images)
    Write-Host ''
    Write-Host ('  {0,-9} {1}' -f (Get-AIOString 'conversion.col_index'), (Get-AIOString 'conversion.col_edition')) -ForegroundColor Gray
    foreach ($image in $Images) {
        Write-Host ('  {0,-9} {1}' -f ('[' + $image.ImageIndex + ']'), $image.ImageName) -ForegroundColor White
    }
    Write-Host ''
    Write-Host (Get-AIOString 'conversion.index_help') -ForegroundColor Yellow
    $available = @($Images | ForEach-Object { [int]$_.ImageIndex })
    while ($true) {
		Write-Host ""
        $answer = ([string](Read-Host (Get-AIOString 'conversion.index_prompt'))).Trim()
        if ($answer -eq '0') { return }
        if ($answer -match '^(T|TODO|TODOS|ALL|\*)$') { return $available }
        if ($answer -notmatch '^\d+(\s*,\s*\d+)*$') { Write-Warning (Get-AIOString 'conversion.index_invalid'); continue }
        $chosen = New-Object 'System.Collections.Generic.List[int]'
        $valid = $true
        foreach ($token in ($answer -split ',')) {
            $index = 0
            if (-not [int]::TryParse($token.Trim(), [ref]$index) -or $available -notcontains $index) { $valid = $false; break }
            if (-not $chosen.Contains($index)) { $chosen.Add($index) }
        }
        if ($valid) { return $chosen.ToArray() }
        Write-Warning (Get-AIOString 'conversion.index_unavailable')
    }
}

function Export-AIOConversionIndices {
    param([string]$Source, [string]$Destination, [int[]]$Indices, [string]$Compression,
        [string]$SwmPattern, [int]$BootIndex, [string]$Scratch)
    $position = 0
    foreach ($index in $Indices) {
        $position++
        Write-Host ''
        Write-Host (Get-AIOString 'conversion.exporting_progress' $position $Indices.Count $index) -ForegroundColor Cyan
        $argsDism = @('/Export-Image', "/SourceImageFile:$Source", "/SourceIndex:$index",
            "/DestinationImageFile:$Destination", '/CheckIntegrity', "/ScratchDir:$Scratch")
        if (-not (Test-Path -LiteralPath $Destination)) { $argsDism += "/Compress:$Compression" }
        if ($SwmPattern) { $argsDism += "/SWMFile:$SwmPattern" }
        if ($BootIndex -gt 0 -and $index -eq $BootIndex) { $argsDism += '/Bootable' }
        Invoke-AIOSwmDism -Arguments $argsDism
    }
}

function Assert-AIOConversionImages {
    param([string]$Path, [object[]]$Expected, [int]$BootIndex)
    $actual = @(Get-WindowsImage -ImagePath $Path -ErrorAction Stop)
    if ($actual.Count -ne $Expected.Count) { throw (Get-AIOString 'errors.e357') }
    for ($i = 0; $i -lt $Expected.Count; $i++) {
        if ($actual[$i].ImageIndex -ne ($i + 1) -or $actual[$i].ImageName -cne $Expected[$i].ImageName) {
            throw (Get-AIOString 'errors.e175')
        }
    }
    $info = Get-AIOWimContainerInfo -Path $Path
    if ($info.BootIndex -ne $BootIndex) { throw (Get-AIOString 'errors.e129') }
}

function Publish-AIOConversionFiles {
    param([object[]]$Files, [string]$DestinationDirectory, [string]$Journal, [string]$FirstSwmName)
    $entries = @($Files | ForEach-Object {
        [pscustomobject]@{ Source = $_.FullName; Destination = (Join-Path $DestinationDirectory $_.Name)
            Hash = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256 -ErrorAction Stop).Hash }
    })
    foreach ($entry in $entries) {
        if (Test-Path -LiteralPath $entry.Destination) { throw (Get-AIOString 'errors.e119' -FormatArgs @(($entry.Destination))) }
    }
    $entries | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath $Journal -Encoding UTF8 -ErrorAction Stop
    $moved = New-Object 'System.Collections.Generic.List[object]'
    try {
        foreach ($entry in $entries) {
            # Trabajo y destino en el mismo volumen; Move nunca sobrescribe.
            [IO.File]::Move($entry.Source, $entry.Destination)
            $moved.Add($entry)
            if ((Get-FileHash -LiteralPath $entry.Destination -Algorithm SHA256 -ErrorAction Stop).Hash -ne $entry.Hash) {
                throw (Get-AIOString 'errors.e235' -FormatArgs @(($entry.Destination)))
            }
        }
        if ($FirstSwmName) { Get-AIOSwmSet -FirstPart (Join-Path $DestinationDirectory $FirstSwmName) | Out-Null }
    } catch {
        $failure = $_.Exception.Message
        foreach ($entry in $moved) {
            try {
                if ((Get-FileHash -LiteralPath $entry.Destination -Algorithm SHA256 -ErrorAction Stop).Hash -ne $entry.Hash) {
                    throw (Get-AIOString 'errors.e097')
                }
                [IO.File]::Move($entry.Destination, $entry.Source)
            } catch { Write-AIOWrappedWarning (Get-AIOString 'conversion.partial_output_warn' $entry.Destination $_.Exception.Message) }
        }
        throw (Get-AIOString 'errors.e541' -FormatArgs @($failure, $Journal))
    }
}

function Convert-ImageFormat {
    param([ValidateSet('ToSWM', 'ToWIM', 'ToESD', 'WIMToESD', 'ESDToWIM')][string]$Mode = 'ToSWM')
    Clear-Host
    $title = switch ($Mode) {
        'ToSWM'    { Get-AIOString 'conversion.mode_toswm_title' }
        'ToWIM'    { Get-AIOString 'conversion.mode_towim_title' }
        'ToESD'    { Get-AIOString 'conversion.mode_toesd_title' }
        'WIMToESD' { Get-AIOString 'conversion.mode_wimtoesd_title' }
        'ESDToWIM' { Get-AIOString 'conversion.mode_esdtowim_title' }
    }
    $description = switch ($Mode) {
        'ToSWM'    { Get-AIOString 'conversion.mode_toswm_desc' }
        'ToWIM'    { Get-AIOString 'conversion.mode_towim_desc' }
        'ToESD'    { Get-AIOString 'conversion.mode_toesd_desc' }
        'WIMToESD' { Get-AIOString 'conversion.mode_wimtoesd_desc' }
        'ESDToWIM' { Get-AIOString 'conversion.mode_esdtowim_desc' }
    }
    Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_images_title')
    Write-Host ('  ' + $title) -ForegroundColor White
    Write-Host ('  ' + $description) -ForegroundColor Gray
    $timer = $null
    $workRoot = $null
    $scratch = $null
    $success = $false
    try {
        Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_source_image') -Step 1
        Write-Host (Get-AIOString 'conversion.select_file_hint') -ForegroundColor Gray
        $filter = switch ($Mode) { 'ToSWM' { Get-AIOString 'conversion.filter_wim_esd' }; 'WIMToESD' { Get-AIOString 'integrar.wim_filter_short' }; 'ESDToWIM' { Get-AIOString 'conversion.filter_esd' }; default { Get-AIOString 'conversion.filter_swm' } }
        $sourceTitle = switch ($Mode) { 'WIMToESD' { Get-AIOString 'conversion.title_wim_to_esd' }; 'ESDToWIM' { Get-AIOString 'conversion.title_esd_to_wim' }; default { Get-AIOString 'conversion.title_src_default' } }
        $source = Select-PathDialog -DialogType File -Title $sourceTitle -Filter $filter
        if (-not $source) { Write-Host (Get-AIOString 'conversion.cancelled_indented') -ForegroundColor Yellow; return }
        $source = [IO.Path]::GetFullPath($source)
        $sourceFile = Get-Item -LiteralPath $source -Force -ErrorAction Stop
        $swmPattern = $null
        if ($Mode -in @('ToSWM', 'WIMToESD', 'ESDToWIM')) {
            if ($Mode -eq 'WIMToESD' -and $sourceFile.Extension -ine '.wim') { throw (Get-AIOString 'errors.e178') }
            if ($Mode -eq 'ESDToWIM' -and $sourceFile.Extension -ine '.esd') { throw (Get-AIOString 'errors.e177') }
            if ($sourceFile.Extension -notin @('.wim', '.esd')) { throw (Get-AIOString 'errors.e176') }
            $sourceInfo = Get-AIOWimContainerInfo -Path $source
            if ($sourceInfo.TotalParts -ne 1) { throw (Get-AIOString 'errors.e179') }
        } else {
            $set = Get-AIOSwmSet -FirstPart $source
            $swmPattern = $set.Pattern
            $sourceInfo = $set.Info
            Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_swm_set') -Value (Get-AIOString 'conversion.val_swm_parts_verified' $set.Files.Count) -Color Green
        }
        Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_file') -Value $source
        Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_format') -Value $sourceFile.Extension.TrimStart('.').ToUpperInvariant()
        $images = @(Get-WindowsImage -ImagePath $source -ErrorAction Stop)
        if ($images.Count -eq 0) { throw (Get-AIOString 'errors.e423') }
        Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_editions') -Value ([string]$images.Count)
        Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_editions') -Step 2
        $indices = @(Read-AIOConversionIndices -Images $images)
        if ($indices.Count -eq 0) { Write-Host (Get-AIOString 'conversion.cancelled_indented') -ForegroundColor Yellow; return }
        $expected = @($indices | ForEach-Object { $n = $_; $images | Where-Object ImageIndex -eq $n })
        $expectedBoot = 0
        for ($i = 0; $i -lt $indices.Count; $i++) {
            if ($indices[$i] -eq $sourceInfo.BootIndex) { $expectedBoot = $i + 1 }
        }
        Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_dest_options') -Step 3
        $extension = switch ($Mode) { 'ToSWM' { '.swm' }; 'ToWIM' { '.wim' }; 'ToESD' { '.esd' }; 'WIMToESD' { '.esd' }; 'ESDToWIM' { '.wim' } }
        $defaultPath = Join-Path $sourceFile.DirectoryName ($sourceFile.BaseName + $extension)
        $destination = Select-SavePathDialog -Title (Get-AIOString 'conversion.save_dialog_title') -Filter (Get-AIOString 'conversion.save_ext_filter' $extension) -DefaultFileName $defaultPath
        if (-not $destination) { Write-Host (Get-AIOString 'conversion.cancelled_indented') -ForegroundColor Yellow; return }
        $destination = [IO.Path]::GetFullPath($destination)
        if ([IO.Path]::GetExtension($destination) -ine $extension) { throw (Get-AIOString 'errors.e114' -FormatArgs @($extension)) }
        $destinationDirectory = Split-Path -Path $destination -Parent
        $baseName = [IO.Path]::GetFileNameWithoutExtension($destination)
        if (-not (Test-Path -LiteralPath $destinationDirectory -PathType Container)) { throw (Get-AIOString 'errors.e299') }
        if (Test-Path -LiteralPath $destination) { throw (Get-AIOString 'errors.e117') }
        Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_destination') -Value $destination
        $sizeMB = 3800
        if ($Mode -eq 'ToSWM') {
            $conflicts = @(Get-ChildItem -LiteralPath $destinationDirectory -File -Force | Where-Object {
                $_.Extension -ieq '.swm' -and $_.BaseName.StartsWith($baseName, [StringComparison]::OrdinalIgnoreCase)
            })
            if ($conflicts.Count) { throw (Get-AIOString 'errors.e624') }
            do {
                $answer = ([string](Read-Host (Get-AIOString 'conversion.swm_size_prompt'))).Trim()
                if ($answer -eq '0') { Write-Host (Get-AIOString 'conversion.cancelled_indented') -ForegroundColor Yellow; return }
                if ($answer -eq '') { $sizeMB = 3800; break }
            } until ([int]::TryParse($answer, [ref]$sizeMB) -and $sizeMB -ge 1 -and $sizeMB -le 32768)
            Write-AIOWrappedHost (Get-AIOString 'conversion.swm_indivisible_note') -ForegroundColor Gray
            if ($sizeMB -le 4095) { Write-AIOWrappedHost (Get-AIOString 'conversion.swm_fat32_note') -ForegroundColor Gray }
        }
        $allInOrder = ($indices.Count -eq $images.Count -and ($indices -join ',') -eq (($images | ForEach-Object ImageIndex) -join ','))
        $useIntermediateWim = ($Mode -eq 'ToSWM' -and ($sourceFile.Extension -ieq '.esd' -or -not $allInOrder -or $sourceInfo.CompressionType -eq 3))
        $compressionLabel = if ($Mode -in @('ToESD', 'WIMToESD')) {
            'RECOVERY (ESD)'
        } elseif ($Mode -eq 'ToSWM' -and -not $useIntermediateWim) {
            switch ([int]$sourceInfo.CompressionType) {
                0 { Get-AIOString 'conversion.comp_none_inherited' }
                1 { Get-AIOString 'conversion.comp_fast_inherited' }
                2 { Get-AIOString 'conversion.comp_max_inherited' }
                default { Get-AIOString 'conversion.comp_preserved' }
            }
        } else { 'MAX (WIM)' }
        Write-Host ''
        Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_selection') -Value (Get-AIOString 'conversion.val_selection_editions' $indices.Count ($indices -join ', '))
        Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_compression') -Value $compressionLabel
        if ($Mode -eq 'ToSWM') { Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_part_size') -Value (Get-AIOString 'conversion.val_part_size_target' $sizeMB) }
        Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_in_progress') -Step 4
        Write-AIOWrappedHost (Get-AIOString 'conversion.dism_percent_note') -ForegroundColor Gray
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $workRoot = Join-Path $destinationDirectory ('AIOConversion_' + [guid]::NewGuid().ToString('N'))
        New-Item -Path $workRoot -ItemType Directory -ErrorAction Stop | Out-Null
        $stage = Join-Path $workRoot 'Salida'
        New-Item -Path $stage -ItemType Directory -ErrorAction Stop | Out-Null
        $scratch = Join-Path $Script:Scratch_DIR ('SWM_' + [guid]::NewGuid().ToString('N'))
        New-Item -Path $scratch -ItemType Directory -ErrorAction Stop | Out-Null
        Write-Log -LogLevel INFO -Message "ConvertSWM: $Mode; origen=$source; destino=$destination; indices=$($indices -join ','); trabajo=$workRoot"
        $stagedOutput = Join-Path $stage ([IO.Path]::GetFileName($destination))
        if ($Mode -eq 'ToSWM') {
            # Split-Image acepta WIM no solido. ESD y selecciones parciales pasan por un WIM temporal.
            $splitSource = $source
            if ($useIntermediateWim) {
                Write-Host (Get-AIOString 'conversion.swm_preparing_wim') -ForegroundColor Yellow
                # El intermedio puede superar 4 GB: usar Scratch, no el USB FAT32 de salida.
                $splitSource = Join-Path $scratch 'intermedio.wim'
                Export-AIOConversionIndices -Source $source -Destination $splitSource -Indices $indices -Compression max -BootIndex $sourceInfo.BootIndex -Scratch $scratch
                Assert-AIOConversionImages -Path $splitSource -Expected $expected -BootIndex $expectedBoot
            }
            Write-Host ''
            Write-Host (Get-AIOString 'conversion.swm_splitting') -ForegroundColor Cyan
            Invoke-AIOSwmDism -Arguments @('/Split-Image', "/ImageFile:$splitSource", "/SWMFile:$stagedOutput", "/FileSize:$sizeMB", '/CheckIntegrity', "/ScratchDir:$scratch")
            Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_verify_save') -Step 5
            Write-Host (Get-AIOString 'conversion.swm_checking') -ForegroundColor Gray
            $resultSet = Get-AIOSwmSet -FirstPart $stagedOutput
            if ($sizeMB -le 4095 -and @($resultSet.Files | Where-Object Length -gt 4294967295).Count) {
                throw (Get-AIOString 'errors.e037')
            }
            Assert-AIOConversionImages -Path $stagedOutput -Expected $expected -BootIndex $expectedBoot
            $filesToPublish = $resultSet.Files
        } else {
            $compression = if ($Mode -in @('ToESD', 'WIMToESD')) { 'recovery' } else { 'max' }
            Export-AIOConversionIndices -Source $source -Destination $stagedOutput -Indices $indices -Compression $compression -SwmPattern $swmPattern -BootIndex $sourceInfo.BootIndex -Scratch $scratch
            Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_verify_save') -Step 5
            Write-Host (Get-AIOString 'conversion.checking_output') -ForegroundColor Gray
            Assert-AIOConversionImages -Path $stagedOutput -Expected $expected -BootIndex $expectedBoot
            $filesToPublish = @(Get-Item -LiteralPath $stagedOutput -ErrorAction Stop)
        }
        $firstSwmName = if ($Mode -eq 'ToSWM') { [IO.Path]::GetFileName($destination) } else { $null }
        $outputDetails = @($filesToPublish | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Length = $_.Length } })
        Write-Host (Get-AIOString 'conversion.saving_and_verifying') -ForegroundColor Gray
        Publish-AIOConversionFiles -Files $filesToPublish -DestinationDirectory $destinationDirectory -Journal (Join-Path $workRoot 'publicacion.json') -FirstSwmName $firstSwmName
        $success = $true
        $timer.Stop()
        Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_completed') -Color Green
        Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_destination') -Value $destination
        Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_editions') -Value ([string]$indices.Count)
        Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_files') -Value ([string]$filesToPublish.Count)
        Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_total_size') -Value (Format-AIOConversionSize -Bytes (($outputDetails | Measure-Object Length -Sum).Sum))
        Write-AIOConversionField -Label (Get-AIOString 'conversion.lbl_elapsed') -Value $timer.Elapsed.ToString('hh\:mm\:ss')
        if ($Mode -eq 'ToSWM') {
            Write-Host ''
            foreach ($file in @($outputDetails | Select-Object -First 5)) {
                Write-Host ('    {0}  ({1})' -f $file.Name, (Format-AIOConversionSize -Bytes $file.Length)) -ForegroundColor White
            }
            if ($outputDetails.Count -gt 5) { Write-Host (Get-AIOString 'conversion.more_files' ($outputDetails.Count - 5)) -ForegroundColor Gray }
            Write-AIOWrappedHost (Get-AIOString 'conversion.keep_parts_together') -ForegroundColor Yellow
        } elseif ($Script:IMAGE_MOUNTED -eq 0) { $Script:WIM_FILE_PATH = $destination }
        Write-Log -LogLevel INFO -Message "ConvertSWM: $Mode completado; $($filesToPublish.Count) archivo(s) verificados."
    } catch {
        Write-AIOConversionSection -Title (Get-AIOString 'conversion.sec_not_finished') -Color Red
        Write-AIOWrappedHost (Get-AIOString 'conversion.reason_prefix' $_.Exception.Message) -ForegroundColor Red
        Write-Log -LogLevel ERROR -Message "ConvertSWM: $($_.Exception.Message)"
    } finally {
        if ($timer -and $timer.IsRunning) { $timer.Stop() }
        if ($workRoot) {
            if ($success) {
                foreach ($folder in @($workRoot, $scratch)) {
                    if ($folder -and (Test-Path -LiteralPath $folder)) {
                        try { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction Stop }
                        catch { Write-AIOWrappedWarning (Get-AIOString 'conversion.temp_pending' $folder) }
                    }
                }
            } else {
                Write-AIOWrappedWarning (Get-AIOString 'conversion.incomplete_warn' $workRoot)
                if ($scratch) { Write-AIOWrappedWarning (Get-AIOString 'conversion.scratch_warn' $scratch) }
            }
        }
    }
    Pause
}

# Reutiliza la seleccion, exportacion y publicacion verificadas del motor de conversion.
function Convert-WIMToESD {
    Convert-ImageFormat -Mode WIMToESD
}
