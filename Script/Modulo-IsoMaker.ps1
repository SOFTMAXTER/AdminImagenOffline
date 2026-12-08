# ==============================================================================
#  Modulo-IsoMaker
#
#  CONTENIDO   : Show-IsoMaker-GUI
#  INTEGRACION : Diseñado para cargarse mediante dot-source desde
#                AdminImagenOffline. No usa exit ni modifica funciones del nucleo.
#
#  DEPENDENCIAS HEREDADAS (opcionales, con respaldo interno):
#    - Write-Log        : registro principal de eventos.
#    - $script:logDir   : directorio de logs de compilacion.
#
#  DEPENDENCIA EXTERNA:
#    - oscdimg.exe (Windows ADK Deployment Tools o carpeta Tools).
#
#  CARACTERISTICAS PRINCIPALES:
#    - Perfiles dinamicos BIOS, UEFI, BIOS+UEFI y ARM64 UEFI-only.
#    - Reintento automatico OPTIMIZADO / ESTANDAR / COMPATIBILIDAD.
#    - BootOrder para fuentes mayores de 4.5 GB, UDF 1.02 y archivos ocultos.
#    - Lectura asincronica de oscdimg sin bloqueos de stdout/stderr.
#    - Respaldo y restauracion de ISO/hash anteriores.
#    - Inyeccion y segura de autounattend.xml.
#    - Hash SHA-256 y logs detallados por compilacion.
#    - Arquitectura desconocida segura: nunca se asume X64.
#    - Validacion estructural y DISM de conjuntos install*.swm.
#    - Huella profunda y revalidacion sincronica durante preflight.
#    - Firma Authenticode y SHA-256 del motor oscdimg.exe.
#    - Verificacion post-build de arranque, imagen, etiqueta e inyecciones.
#
#  NO modificar la firma Show-IsoMaker-GUI; el nucleo la invoca por nombre.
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

function Get-IsoMakerWimHeader {
    param([Parameter(Mandatory = $true)][string]$Path)
    $getStr = {
        param([string]$Key, [object[]]$Fmt)
        if (Get-Command Get-AIOString -ErrorAction SilentlyContinue) {
            if ($Fmt -and $Fmt.Count -gt 0) { return Get-AIOString $Key -FormatArgs $Fmt }
            return Get-AIOString $Key
        }
        if ($Fmt -and $Fmt.Count -gt 0) { return "$Key ($($Fmt -join ', '))" }
        return $Key
    }
    $stream = $null
    try {
        $stream = [System.IO.File]::Open(
            $Path,
            [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read,
            [System.IO.FileShare]::ReadWrite
        )
        if ($stream.Length -lt 208) {
            return [pscustomobject]@{
                Valid = $false; HeaderSize = 0; Guid = [Guid]::Empty
                PartNumber = 0; TotalParts = 0; ImageCount = 0
                Error = (& $getStr 'isomaker.wim_hdr_too_small' @($stream.Length))
            }
        }
        $buf = New-Object byte[] 208
        $offset = 0
        while ($offset -lt 208) {
            $read = $stream.Read($buf, $offset, 208 - $offset)
            if ($read -le 0) { break }
            $offset += $read
        }
        if ($offset -lt 208) {
            return [pscustomobject]@{
                Valid = $false; HeaderSize = 0; Guid = [Guid]::Empty
                PartNumber = 0; TotalParts = 0; ImageCount = 0
                Error = (& $getStr 'isomaker.wim_hdr_incomplete' @($offset))
            }
        }
        $magic = [byte[]]@(0x4D, 0x53, 0x57, 0x49, 0x4D, 0x00, 0x00, 0x00) # "MSWIM\0\0\0"
        for ($i = 0; $i -lt 8; $i++) {
            if ($buf[$i] -ne $magic[$i]) {
                return [pscustomobject]@{
                    Valid = $false; HeaderSize = 0; Guid = [Guid]::Empty
                    PartNumber = 0; TotalParts = 0; ImageCount = 0
                    Error = (& $getStr 'isomaker.wim_hdr_bad_sig' @())
                }
            }
        }
        $headerSize = [int][BitConverter]::ToUInt32($buf, 8)
        if ($headerSize -lt 208) {
            return [pscustomobject]@{
                Valid = $false; HeaderSize = $headerSize; Guid = [Guid]::Empty
                PartNumber = 0; TotalParts = 0; ImageCount = 0
                Error = (& $getStr 'isomaker.wim_hdr_bad_size' @($headerSize))
            }
        }
        $guidBytes = New-Object byte[] 16
        [Array]::Copy($buf, 24, $guidBytes, 0, 16)
        $guid = [Guid]::new($guidBytes)
        $partNumber = [int][BitConverter]::ToUInt16($buf, 40)
        $totalParts = [int][BitConverter]::ToUInt16($buf, 42)
        $imageCount = [int][BitConverter]::ToUInt32($buf, 44)
        return [pscustomobject]@{
            Valid      = $true
            HeaderSize = $headerSize
            Guid       = $guid
            PartNumber = $partNumber
            TotalParts = $totalParts
            ImageCount = $imageCount
            Error      = $null
        }
    } catch {
        return [pscustomobject]@{
            Valid = $false; HeaderSize = 0; Guid = [Guid]::Empty
            PartNumber = 0; TotalParts = 0; ImageCount = 0
            Error = $_.Exception.Message
        }
    } finally {
        if ($null -ne $stream) { $stream.Dispose() }
    }
}

function Get-IsoMakerSwmSetValidation {
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [bool]$ValidateWithDism = $false
    )

    $getStr = {
        param([string]$Key, [object[]]$Fmt)
        if (Get-Command Get-AIOString -ErrorAction SilentlyContinue) {
            if ($Fmt -and $Fmt.Count -gt 0) { return Get-AIOString $Key -FormatArgs $Fmt }
            return Get-AIOString $Key
        }
        if ($Fmt -and $Fmt.Count -gt 0) { return "$Key ($($Fmt -join ', '))" }
        return $Key
    }

    $result = [ordered]@{
        Exists       = $false
        Valid        = $false
        PartCount    = 0
        TotalParts   = 0
        TotalBytes   = 0L
        ImageCount   = 0
        BasePath     = $null
        Pattern      = $null
        Parts        = @()
        MissingParts = @()
        Errors       = @()
        Summary      = (& $getStr 'isomaker.swm_not_found' @())
    }

    try {
        $sourcesDir = Join-Path $SourcePath 'sources'
        if (-not (Test-Path -LiteralPath $sourcesDir -PathType Container)) { return [pscustomobject]$result }

        $allCandidates = @(Get-ChildItem -LiteralPath $sourcesDir -Filter 'install*.swm' -File -ErrorAction SilentlyContinue)
        if ($allCandidates.Count -eq 0) { return [pscustomobject]$result }
        $result.Exists = $true

        $numbered = @{}
        foreach ($file in $allCandidates) {
            if ($file.Name -notmatch '^install(?<n>\d*)\.swm$') {
                $result.Errors += (& $getStr 'isomaker.swm_err_bad_name' @($file.Name))
                continue
            }
            $part = if ([string]::IsNullOrWhiteSpace($matches['n'])) { 1 } else { [int]$matches['n'] }
            if ($part -lt 1) {
                $result.Errors += (& $getStr 'isomaker.swm_err_bad_part_num' @($file.Name))
                continue
            }
            if ($part -eq 1 -and $file.Name -ine 'install.swm') {
                $result.Errors += (& $getStr 'isomaker.swm_err_first_name' @($file.Name))
                continue
            }
            if ($numbered.ContainsKey($part)) {
                $result.Errors += (& $getStr 'isomaker.swm_err_dup_part' @($part))
                continue
            }
            if ($file.Length -le 0) { $result.Errors += (& $getStr 'isomaker.swm_err_empty_part' @($file.Name)) }
            $numbered[$part] = $file
            $result.TotalBytes += [long]$file.Length
        }

        if (-not $numbered.ContainsKey(1) -or $numbered[1].Name -ine 'install.swm') {
            $result.Errors += (& $getStr 'isomaker.swm_err_missing_first' @())
        }

        if ($numbered.Count -gt 0) {
            $result.Parts = @($numbered.GetEnumerator() | Sort-Object Key | ForEach-Object { $_.Value.FullName })
            $result.PartCount = $result.Parts.Count
            $result.BasePath = if ($numbered.ContainsKey(1)) { $numbered[1].FullName } else { $null }
            $result.Pattern = Join-Path $sourcesDir 'install*.swm'

            # Validacion estructural del encabezado binario WIM de cada parte install*.swm:
            # verifica firma MSWIM, GUID identico en todas las partes, PartNumber == 1..TotalParts
            # y coincidencia exacta con TotalParts (detecta partes finales faltantes o conjuntos mezclados).
            $headersByPart = @{}
            foreach ($partNum in ($numbered.Keys | Sort-Object)) {
                $partFile = $numbered[$partNum]
                $hdr = Get-IsoMakerWimHeader -Path $partFile.FullName
                if (-not $hdr.Valid) {
                    $result.Errors += (& $getStr 'isomaker.swm_err_bad_hdr' @($partFile.Name, $hdr.Error))
                } else {
                    $headersByPart[$partNum] = $hdr
                }
            }

            $expectedTotal = 0
            $baseGuid = $null
            if ($headersByPart.ContainsKey(1)) {
                $baseHdr = $headersByPart[1]
                $baseGuid = $baseHdr.Guid
                $expectedTotal = [int]$baseHdr.TotalParts
                $result.TotalParts = $expectedTotal
                if ($baseHdr.PartNumber -ne 1) {
                    $result.Errors += (& $getStr 'isomaker.swm_err_base_partnum' @($baseHdr.PartNumber))
                }
                if ($expectedTotal -lt 1) {
                    $result.Errors += (& $getStr 'isomaker.swm_err_base_totalparts' @($expectedTotal))
                }
                if ($baseHdr.ImageCount -lt 1) {
                    $result.Errors += (& $getStr 'isomaker.swm_err_base_imgcount' @($baseHdr.ImageCount))
                }
            }

            foreach ($partNum in ($headersByPart.Keys | Sort-Object)) {
                $hdr = $headersByPart[$partNum]
                $partName = $numbered[$partNum].Name
                if ($hdr.PartNumber -ne $partNum) {
                    $result.Errors += (& $getStr 'isomaker.swm_err_part_num_mismatch' @($partName, $hdr.PartNumber, $partNum))
                }
                if ($null -ne $baseGuid -and $hdr.Guid -ne $baseGuid) {
                    $result.Errors += (& $getStr 'isomaker.swm_err_guid_mismatch' @($partName))
                }
                if ($expectedTotal -gt 0 -and $hdr.TotalParts -ne $expectedTotal) {
                    $result.Errors += (& $getStr 'isomaker.swm_err_totalparts_mismatch' @($partName, $hdr.TotalParts, $expectedTotal))
                }
            }

            $maxPart = [int](($numbered.Keys | Measure-Object -Maximum).Maximum)
            $upperBound = if ($expectedTotal -gt 0) { [Math]::Max($expectedTotal, $maxPart) } else { $maxPart }
            for ($n = 1; $n -le $upperBound; $n++) {
                if (-not $numbered.ContainsKey($n)) { $result.MissingParts += $n }
            }
            if ($result.MissingParts.Count -gt 0) {
                $result.Errors += (& $getStr 'isomaker.swm_err_missing_parts' @(($result.MissingParts -join ', ')))
            }
            if ($expectedTotal -gt 0 -and $maxPart -gt $expectedTotal) {
                $result.Errors += (& $getStr 'isomaker.swm_err_extra_parts' @($maxPart, $expectedTotal))
            }
            if ($expectedTotal -gt 0 -and $numbered.Count -ne $expectedTotal -and $result.MissingParts.Count -eq 0) {
                $result.Errors += (& $getStr 'isomaker.swm_err_count_mismatch' @($numbered.Count, $expectedTotal))
            }
        }

        if ($result.Errors.Count -eq 0 -and $ValidateWithDism -and $result.BasePath) {
            # DISM /Get-ImageInfo no acepta /SWMFile (devuelve Error 87).
            # Se valida install.swm con /Get-ImageInfo /ImageFile:<base> y todas las
            # partes restantes ya fueron verificadas estructuralmente mediante sus cabeceras WIM.
            $readable = $false
            $dismCmd = Get-Command dism.exe -ErrorAction SilentlyContinue
            if ($dismCmd) {
                $dismOutput = @(& $dismCmd.Source '/English' '/Get-ImageInfo' "/ImageFile:$($result.BasePath)" 2>&1)
                $dismExitCode = $LASTEXITCODE
                if ($dismExitCode -eq 0) {
                    $result.ImageCount = @($dismOutput | Where-Object { [string]$_ -match '^\s*Index\s*:' }).Count
                    $readable = ($result.ImageCount -gt 0)
                    if (-not $readable) {
                        $result.Errors += (& $getStr 'isomaker.swm_err_dism_no_idx' @())
                    }
                } else {
                    $detail = @($dismOutput | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Last 6) -join ' | '
                    $result.Errors += ((& $getStr 'isomaker.swm_err_dism_fail' @($dismExitCode, $detail))).Trim()
                }
            } else {
                $result.Errors += (& $getStr 'isomaker.swm_err_dism_missing' @())
            }
            if (-not $readable -and $result.Errors.Count -eq 0) {
                $result.Errors += (& $getStr 'isomaker.swm_err_dism_empty' @())
            }
        }

        $result.Valid = ($result.Errors.Count -eq 0)
        if ($result.Valid) {
            $imagesText = if ($result.ImageCount -gt 0) { (& $getStr 'isomaker.swm_indices_fmt' @($result.ImageCount)) } else { '' }
            $result.Summary = & $getStr 'isomaker.swm_valid_fmt' @($result.PartCount, $imagesText)
        } else {
            $result.Summary = & $getStr 'isomaker.swm_invalid_fmt' @(($result.Errors -join ' | '))
        }
    } catch {
        $result.Errors += $_.Exception.Message
        $result.Valid = $false
        $result.Summary = & $getStr 'isomaker.swm_validate_err' @($_.Exception.Message)
    }
    return [pscustomobject]$result
}

function Show-IsoMaker-GUI {

    # Adaptador de registro: utiliza Write-Log del nucleo y mantiene un respaldo
    # local cuando el modulo se prueba de forma independiente.
    function Write-IsoMakerLog {
        [CmdletBinding()]
        param(
            [Parameter(Mandatory=$true)]
            [ValidateSet('INFO','ACTION','WARN','ERROR')]
            [string]$LogLevel,

            [Parameter(Mandatory=$true)]
            [string]$Message
        )

        try {
            $coreLogger = Get-Command -Name Write-Log -CommandType Function -ErrorAction SilentlyContinue
            if ($null -ne $coreLogger) {
                Write-Log -LogLevel $LogLevel -Message $Message
                return
            }
        } catch {}

        try {
            if (-not $script:IsoMaker_fallbackLog) {
                $fallbackRoot = Join-Path ([System.IO.Path]::GetTempPath()) 'IsoMakerLogs'
                if (-not (Test-Path -LiteralPath $fallbackRoot -PathType Container)) {
                    New-Item -Path $fallbackRoot -ItemType Directory -Force -ErrorAction Stop | Out-Null
                }
                $script:IsoMaker_fallbackLog = Join-Path $fallbackRoot 'Registro.log'
            }
            $stamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
            "[$stamp] [$LogLevel] - $Message" | Out-File -LiteralPath $script:IsoMaker_fallbackLog -Append -Encoding utf8
        } catch {
            Write-Warning (Get-AIOString 'isomaker.warn_log_event' $Message)
        }
    }

    # El modulo puede cargarse por dot-sourcing: nunca usar exit, porque cerraria
    # tambien AdminImagenOffline. Las validaciones terminan solo esta funcion.
    $isWindowsPlatform = ($PSVersionTable.PSEdition -eq 'Desktop') -or
                         ($null -ne (Get-Variable -Name IsWindows -ErrorAction SilentlyContinue) -and $IsWindows)
    if (-not $isWindowsPlatform) {
        Write-IsoMakerLog -LogLevel ERROR -Message 'ISO_Maker: Este modulo solo puede ejecutarse en Windows.'
        return
    }

    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
    } catch {
        Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: No se pudo cargar System.Windows.Forms: $($_.Exception.Message)"
        return
    }

    $isAdministrator = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator
    )
    if (-not $isAdministrator) {
        Write-IsoMakerLog -LogLevel WARN -Message 'ISO_Maker: Se requieren permisos de Administrador.'
        [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOString 'isomaker.admin_req_body'),
            (Get-AIOString 'isomaker.admin_req_title'),
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        ) | Out-Null
        return
    }

    # Directorio de logs individuales de oscdimg. Respeta $script:logDir heredado.
    try {
        $inheritedLogDir = Get-Variable -Name logDir -Scope Script -ErrorAction SilentlyContinue
        if ($null -ne $inheritedLogDir -and -not [string]::IsNullOrWhiteSpace([string]$inheritedLogDir.Value)) {
            $script:IsoMaker_logDir = [System.IO.Path]::GetFullPath([string]$inheritedLogDir.Value)
        } else {
            $moduleRoot = if ($PSScriptRoot) { $PSScriptRoot } else { $PWD.Path }
            $script:IsoMaker_logDir = Join-Path (Split-Path -Parent $moduleRoot) 'Logs'
        }
        if (-not (Test-Path -LiteralPath $script:IsoMaker_logDir -PathType Container)) {
            New-Item -Path $script:IsoMaker_logDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
        }
    } catch {
        $script:IsoMaker_logDir = Join-Path ([System.IO.Path]::GetTempPath()) 'IsoMakerLogs'
        New-Item -Path $script:IsoMaker_logDir -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
        Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: No se pudo usar el directorio de Logs del nucleo. Se usara: $script:IsoMaker_logDir"
    }

    Write-IsoMakerLog -LogLevel INFO -Message '================================================='
    Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker iniciado en modo Administrador."

    # Reiniciar el estado propio del modulo para evitar residuos de una ejecucion
    # anterior y mantener compatibilidad con Set-StrictMode del nucleo.
    $isoMakerRuntimeState = @(
        'AnalyzeSrc','CaptureInterruptedBuildLog','CleanupInjectedFiles','DisposeIsoProcess','FinalizeIsoOutput',
        'InitializeInjectionState','NewBootOrderFile','PrepareInjectionTarget',
        'QuoteWindowsArgument','RemoveBootOrderFile',
        'RestoreCompileUI','SetPhase','StartOscdimgAttempt','UpdateDiskSpace',
        'UpdateValidation','analyzedSource','attemptIndex','attemptOutLogBuilder',
        'bootOrderFile','buildAttempts','buildDone','cdAngle','cleanLogBuilder',
        'detectedArchitecture','dismHandle','dismPS','dismQueue','dismRS','dismTimer',
        'errLogBuilder','errQueue','hashHandle','hashPS','hashRS','hashTimer',
        'injectedFiles','injectionBackupRoot','injectionBackups','iso','isoProc',
        'labelUserEdited','lastBuildHash','lastBuildLog','lastPct',
        'oscdimgExe','outQueue','outputTransactionStarted','pollTimer',
        'previousHashBackup','previousIsoBackup','reparsePointCount','rxPercent',
        'sizeHandle','sizePS','sizeQueue','sizeRS','sizeTimer','sourceBytes',
        'stderrHandler','stdoutHandler','sourceSnapshot','expectedIsoFiles','expectedVolumeLabel','requireInstallImage','verificationResult','buildBootProfile'
    )
    foreach ($stateName in $isoMakerRuntimeState) {
        Set-Variable -Name ("IsoMaker_" + $stateName) -Scope Script -Value $null -Force
    }
    $form       = $null
    $cdTimer    = $null
    $uiToolTip  = $null
    $ownedFonts = New-Object 'System.Collections.Generic.List[System.Drawing.Font]'
    $trackFont  = {
        param([System.Drawing.Font]$Font)
        if ($null -ne $Font) { [void]$ownedFonts.Add($Font) }
        return $Font
    }

    try {
        Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Iniciando interfaz grafica del generador ISO."

    # ------------------------------------------------------------------
    # 1. Busqueda de oscdimg.exe
    # ------------------------------------------------------------------
    $scriptPath = if ($PSScriptRoot) { $PSScriptRoot } else { $PWD.Path }

    # Tools se resuelve desde la raiz del proyecto. Si el modulo se aloja en
    # la carpeta Script, la dependencia se resuelve desde la raiz.
    $projectRoot = if ([string]::Equals(
        (Split-Path -Path $scriptPath -Leaf),
        'Script',
        [System.StringComparison]::OrdinalIgnoreCase
    )) {
        Split-Path -Path $scriptPath -Parent
    } else {
        $scriptPath
    }

    $oscdimgPaths = @(
        (Join-Path -Path $projectRoot -ChildPath 'Tools\oscdimg.exe'),
        "${env:ProgramFiles(x86)}\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe"
    )

    $oscdimgExe = $null
    foreach ($path in $oscdimgPaths) {
        if (Test-Path -LiteralPath $path -PathType Leaf) { $oscdimgExe = $path; break }
    }

    if (-not $oscdimgExe) {
        $cmd = Get-Command "oscdimg.exe" -ErrorAction SilentlyContinue
        if ($cmd) { $oscdimgExe = $cmd.Source }
    }

    if (-not $oscdimgExe) {
        Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: oscdimg.exe no encontrado en rutas estandar. Solicitando ubicacion manual..."

        Add-Type -AssemblyName System.Windows.Forms
        $res = [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOString 'isomaker.oscdimg_missing_prompt'),
            (Get-AIOString 'isomaker.oscdimg_missing_title'),
            'YesNo',
            'Warning'
        )

        if ($res -eq 'Yes') {
            $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'OpenFile' -Filter "Oscdimg (oscdimg.exe)|oscdimg.exe"
            if ($dlgRes.Accepted -and $dlgRes.Path) {
                $oscdimgExe = $dlgRes.Path
                Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: oscdimg.exe localizado manualmente por el usuario en: $oscdimgExe"
            } else {
                Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: El usuario cancelo el cuadro de dialogo de busqueda manual. Saliendo."
                return
            }
        } else {
            Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: Dependencia faltante. El usuario declino buscar oscdimg.exe. Saliendo."
            $msg = Get-AIOString 'isomaker.adk_missing_body'
            [System.Windows.Forms.MessageBox]::Show($msg, (Get-AIOString 'isomaker.adk_missing_title'), 'OK', 'Error')
            return
        }
    }

    try {
        $oscdimgItem = Get-Item -LiteralPath $oscdimgExe -ErrorAction Stop
        if ($oscdimgItem.Length -le 0) { throw (Get-AIOString 'errors.e123') }
        $oscdimgExe = $oscdimgItem.FullName
    } catch {
        Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: oscdimg.exe no es valido: $($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOString 'isomaker.oscdimg_invalid_body' $_.Exception.Message),
            (Get-AIOString 'isomaker.oscdimg_invalid_title'),
            'OK',
            'Error'
        ) | Out-Null
        return
    }

    # [F4] Leer la version de oscdimg desde su encabezado PE.
    # Permite registrar exactamente que motor esta en uso y diagnosticar
    # posibles diferencias de comportamiento en UDF.
    $oscdimgVerStr = ""
    try {
        $vi = (Get-Item -LiteralPath $oscdimgExe).VersionInfo
        $oscdimgVerStr = "$($vi.FileMajorPart).$($vi.FileMinorPart).$($vi.FileBuildPart).$($vi.FilePrivatePart)"
        Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: oscdimg.exe encontrado — version $oscdimgVerStr — ruta: $oscdimgExe"
    } catch {
        Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: No se pudo leer la version del PE de oscdimg.exe."
    }

    # ------------------------------------------------------------------
    # 2. Cargar assemblies GUI
    # ------------------------------------------------------------------
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop

# Verificar identidad e integridad del motor antes de utilizarlo.
$oscdimgHash = $null
$oscdimgSignatureStatus = 'Unknown'
$oscdimgSigner = $null
try {
    $oscdimgHash = (Get-FileHash -LiteralPath $oscdimgExe -Algorithm SHA256 -ErrorAction Stop).Hash
    $signature = Get-AuthenticodeSignature -LiteralPath $oscdimgExe -ErrorAction Stop
    $oscdimgSignatureStatus = [string]$signature.Status
    if ($signature.SignerCertificate) { $oscdimgSigner = [string]$signature.SignerCertificate.Subject }
    $signerLog = if ($oscdimgSigner) { $oscdimgSigner } else { 'Sin firmante' }
    $signerDisplay = if ($oscdimgSigner) { $oscdimgSigner } else { Get-AIOString 'isomaker.no_signer' }
    $isTrustedMicrosoft = ($signature.Status -eq [System.Management.Automation.SignatureStatus]::Valid) -and
                          ($oscdimgSigner -match 'Microsoft')
    & Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: oscdimg SHA-256: $oscdimgHash | Firma: $oscdimgSignatureStatus | Firmante: $signerLog"
    if (-not $isTrustedMicrosoft) {
        $choice = [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOString 'isomaker.oscdimg_untrusted_body' $oscdimgSignatureStatus $signerDisplay $oscdimgHash $oscdimgExe),
            (Get-AIOString 'isomaker.oscdimg_untrusted_title'),
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        )
        if ($choice -ne [System.Windows.Forms.DialogResult]::Yes) {
            & Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: Ejecucion cancelada porque oscdimg.exe no tiene una firma Microsoft valida."
            return
        }
    }
} catch {
    & Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: No se pudo verificar la integridad de oscdimg.exe: $($_.Exception.Message)"
    [System.Windows.Forms.MessageBox]::Show(
        (Get-AIOString 'isomaker.oscdimg_verify_err_body' $_.Exception.Message),
        (Get-AIOString 'isomaker.oscdimg_verify_err_title'), 'OK', 'Error'
    ) | Out-Null
    return
}

    # Lector asincronico puro .NET para stdout/stderr. Evita el bloqueo producido por
    # StreamReader.Peek() cuando oscdimg escribe progreso principalmente en stderr.
    if ($null -eq ("IsoMaker.ProcessOutputPump" -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Collections.Concurrent;
using System.Diagnostics;

namespace IsoMaker
{
    public static class ProcessOutputPump
    {
        public static DataReceivedEventHandler CreateHandler(ConcurrentQueue<string> queue)
        {
            if (queue == null) throw new ArgumentNullException("queue");
            return delegate(object sender, DataReceivedEventArgs e)
            {
                if (e.Data != null) queue.Enqueue(e.Data);
            };
        }
    }
}
"@ -Language CSharp -ErrorAction Stop
    }

    $picCD   = $null

    # Estado derivado del analisis de la fuente. Se utiliza para seleccionar
    # un perfil de arranque compatible y para aplicar el archivo BootOrder.
    $script:IsoMaker_detectedArchitecture = $null
    $script:IsoMaker_analyzedSource       = $null
    $script:IsoMaker_sourceBytes          = 0L
    $script:IsoMaker_reparsePointCount    = 0
    $script:IsoMaker_bootOrderFile        = $null
    $script:IsoMaker_sourceSnapshot       = $null
    $script:IsoMaker_expectedIsoFiles     = @()
    $script:IsoMaker_requireInstallImage  = $true
    $script:IsoMaker_verificationResult   = $null

    # ------------------------------------------------------------------
    # 3. Construccion del formulario
    # ------------------------------------------------------------------
    $uiBg        = [System.Drawing.Color]::FromArgb(30, 30, 30)
    $uiPanel     = [System.Drawing.Color]::White
    $uiText      = [System.Drawing.Color]::White
    $uiInputText = [System.Drawing.Color]::Black
    $uiSecondary = [System.Drawing.Color]::Silver
    $uiMuted     = [System.Drawing.Color]::Gray
    $uiCyan      = [System.Drawing.Color]::Cyan
    $uiGreen     = [System.Drawing.Color]::LimeGreen
    $uiOrange    = [System.Drawing.Color]::Orange

    $form                 = New-Object System.Windows.Forms.Form
    $form.Text            = Get-AIOString 'isomaker.form_title'
    $form.ClientSize      = New-Object System.Drawing.Size(930, 650)
    $form.StartPosition   = "CenterScreen"
    $form.BackColor       = $uiBg
    $form.ForeColor       = $uiText
    $form.Font            = & $trackFont (New-Object System.Drawing.Font("Segoe UI", 9))
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox     = $false
    $form.AutoScaleMode   = [System.Windows.Forms.AutoScaleMode]::Dpi

    # --- Header ---
    $lblHeaderTitle           = New-Object System.Windows.Forms.Label
    $lblHeaderTitle.Text      = "ISO Maker"
    $lblHeaderTitle.Font      = & $trackFont (New-Object System.Drawing.Font("Segoe UI", 16, [System.Drawing.FontStyle]::Bold))
    $lblHeaderTitle.ForeColor = $uiText
    $lblHeaderTitle.Location  = "15, 10"
    $lblHeaderTitle.AutoSize  = $true
    $form.Controls.Add($lblHeaderTitle)

    $lblHeaderSub           = New-Object System.Windows.Forms.Label
    $lblHeaderSub.Text      = Get-AIOString 'isomaker.header_sub'
    $lblHeaderSub.Font      = & $trackFont (New-Object System.Drawing.Font("Segoe UI", 9))
    $lblHeaderSub.ForeColor = $uiSecondary
    $lblHeaderSub.Location  = New-Object System.Drawing.Point(([Math]::Max(140, $lblHeaderTitle.Right + 10)), 19)
    $lblHeaderSub.AutoSize  = $true
    $form.Controls.Add($lblHeaderSub)

    # ================= COLUMNA IZQUIERDA =================

    # --- 1. CONFIGURACION DE IMAGEN ---
    $grpCfg           = New-Object System.Windows.Forms.GroupBox
    $grpCfg.Text      = Get-AIOString 'isomaker.grp_cfg'
    $grpCfg.Location  = "15, 50"
    $grpCfg.Size      = "450, 190"
    $grpCfg.ForeColor = $uiCyan
    $grpCfg.BackColor = $uiBg
    $form.Controls.Add($grpCfg)

    $lblSrc           = New-Object System.Windows.Forms.Label
    $lblSrc.Text      = Get-AIOString 'isomaker.lbl_src'
    $lblSrc.Location  = "15, 25"
    $lblSrc.Size      = "425, 20"
    $lblSrc.AutoSize  = $false
    $lblSrc.BackColor = $uiBg
    $lblSrc.ForeColor = $uiSecondary
    $grpCfg.Controls.Add($lblSrc)

    $txtSrc             = New-Object System.Windows.Forms.TextBox
    $txtSrc.Location    = "15, 52"
    $txtSrc.Size        = "340, 23"
    $txtSrc.BackColor   = $uiPanel
    $txtSrc.ForeColor   = $uiInputText
    $txtSrc.BorderStyle = "FixedSingle"
    $grpCfg.Controls.Add($txtSrc)

    $btnSrc                           = New-Object System.Windows.Forms.Button
    $btnSrc.Text                      = Get-AIOString 'isomaker.btn_src'
    $btnSrc.Location                  = "365, 51"
    $btnSrc.Size                      = "75, 25"
    $btnSrc.BackColor                 = [System.Drawing.Color]::Silver
    $btnSrc.ForeColor                 = [System.Drawing.Color]::Black
    $btnSrc.FlatStyle                 = "Flat"
    $btnSrc.FlatAppearance.BorderSize = 0
    $grpCfg.Controls.Add($btnSrc)

    $lblDst           = New-Object System.Windows.Forms.Label
    $lblDst.Text      = Get-AIOString 'isomaker.lbl_dst'
    $lblDst.Location  = "15, 84"
    $lblDst.Size      = "425, 20"
    $lblDst.AutoSize  = $false
    $lblDst.BackColor = $uiBg
    $lblDst.ForeColor = $uiSecondary
    $grpCfg.Controls.Add($lblDst)

    $txtDst             = New-Object System.Windows.Forms.TextBox
    $txtDst.Location    = "15, 111"
    $txtDst.Size        = "340, 23"
    $txtDst.BackColor   = $uiPanel
    $txtDst.ForeColor   = $uiInputText
    $txtDst.BorderStyle = "FixedSingle"
    $grpCfg.Controls.Add($txtDst)

    $btnDst                           = New-Object System.Windows.Forms.Button
    $btnDst.Text                      = Get-AIOString 'isomaker.btn_dst'
    $btnDst.Location                  = "365, 110"
    $btnDst.Size                      = "75, 25"
    $btnDst.BackColor                 = [System.Drawing.Color]::Silver
    $btnDst.ForeColor                 = [System.Drawing.Color]::Black
    $btnDst.FlatStyle                 = "Flat"
    $btnDst.FlatAppearance.BorderSize = 0
    $grpCfg.Controls.Add($btnDst)

    $lblLabel           = New-Object System.Windows.Forms.Label
    $lblLabel.Text      = Get-AIOString 'isomaker.lbl_label'
    $lblLabel.Location  = "15, 151"
    $lblLabel.Size      = "145, 22"
    $lblLabel.AutoSize  = $false
    $lblLabel.BackColor = $uiBg
    $lblLabel.ForeColor = $uiSecondary
    $lblLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $grpCfg.Controls.Add($lblLabel)

    $txtLabel             = New-Object System.Windows.Forms.TextBox
    $txtLabel.Location    = "165, 150"
    $txtLabel.Size        = "275, 23"
    $txtLabel.Text        = "WINDOWS_CUSTOM"
    $txtLabel.BackColor   = $uiPanel
    $txtLabel.ForeColor   = $uiInputText
    $txtLabel.BorderStyle = "FixedSingle"
    $grpCfg.Controls.Add($txtLabel)

    # --- 2. AUTOMATIZACION OOBE ---
    $grpAuto           = New-Object System.Windows.Forms.GroupBox
    $grpAuto.Text      = Get-AIOString 'isomaker.grp_auto'
    $grpAuto.Location  = "15, 250"
    $grpAuto.Size      = "450, 112"
    $grpAuto.ForeColor = $uiOrange
    $grpAuto.BackColor = $uiBg
    $form.Controls.Add($grpAuto)

    $lblAutoInfo           = New-Object System.Windows.Forms.Label
    $lblAutoInfo.Text      = Get-AIOString 'isomaker.lbl_auto_info'
    $lblAutoInfo.Location  = "15, 25"
    $lblAutoInfo.Size      = "425, 20"
    $lblAutoInfo.AutoSize  = $false
    $lblAutoInfo.BackColor = $uiBg
    $lblAutoInfo.ForeColor = $uiSecondary
    $grpAuto.Controls.Add($lblAutoInfo)

    $txtUnattend             = New-Object System.Windows.Forms.TextBox
    $txtUnattend.Location    = "15, 52"
    $txtUnattend.Size        = "340, 23"
    $txtUnattend.BackColor   = $uiPanel
    $txtUnattend.ForeColor   = $uiInputText
    $txtUnattend.BorderStyle = "FixedSingle"
    $grpAuto.Controls.Add($txtUnattend)

    $btnUnattend                           = New-Object System.Windows.Forms.Button
    $btnUnattend.Text                      = "XML..."
    $btnUnattend.Location                  = "365, 51"
    $btnUnattend.Size                      = "75, 25"
    $btnUnattend.BackColor                 = [System.Drawing.Color]::Silver
    $btnUnattend.ForeColor                 = [System.Drawing.Color]::Black
    $btnUnattend.FlatStyle                 = "Flat"
    $btnUnattend.FlatAppearance.BorderSize = 0
    $grpAuto.Controls.Add($btnUnattend)

    $lnkWeb                 = New-Object System.Windows.Forms.LinkLabel
    $lnkWeb.Text            = Get-AIOString 'isomaker.lnk_web'
    $lnkWeb.Location        = "15, 84"
    $lnkWeb.Size            = "280, 22"
    $lnkWeb.AutoSize        = $false
    $lnkWeb.BackColor       = $uiBg
    $lnkWeb.LinkColor       = [System.Drawing.Color]::Yellow
    $lnkWeb.ActiveLinkColor = [System.Drawing.Color]::White
    $grpAuto.Controls.Add($lnkWeb)


    # --- 3. VALIDACION DE ORIGEN ---
    $grpVal           = New-Object System.Windows.Forms.GroupBox
    $grpVal.Text      = Get-AIOString 'isomaker.grp_val'
    $grpVal.Location  = "15, 372"
    $grpVal.Size      = "450, 160"
    $grpVal.ForeColor = [System.Drawing.Color]::Gray
    $grpVal.BackColor = $uiBg
    $form.Controls.Add($grpVal)

    $validationFont = & $trackFont (New-Object System.Drawing.Font("Consolas", 8.25))

    $lblValBoot           = New-Object System.Windows.Forms.Label
    $lblValBoot.Text      = "• boot\etfsboot.com"
    $lblValBoot.Location  = "10, 24"
    $lblValBoot.Size      = "430, 18"
    $lblValBoot.ForeColor = $uiMuted
    $lblValBoot.BackColor = $uiBg
    $lblValBoot.Font      = $validationFont
    $lblValBoot.AutoEllipsis = $true
    $grpVal.Controls.Add($lblValBoot)

    $lblValEfi           = New-Object System.Windows.Forms.Label
    $lblValEfi.Text      = "• efisys.bin (UEFI)"
    $lblValEfi.Location  = "10, 46"
    $lblValEfi.Size      = "430, 18"
    $lblValEfi.ForeColor = $uiMuted
    $lblValEfi.BackColor = $uiBg
    $lblValEfi.Font      = $validationFont
    $lblValEfi.AutoEllipsis = $true
    $grpVal.Controls.Add($lblValEfi)

    $lblValWim           = New-Object System.Windows.Forms.Label
    $lblValWim.Text      = "• sources\install.*"
    $lblValWim.Location  = "10, 68"
    $lblValWim.Size      = "430, 18"
    $lblValWim.ForeColor = $uiMuted
    $lblValWim.BackColor = $uiBg
    $lblValWim.Font      = $validationFont
    $lblValWim.AutoEllipsis = $true
    $grpVal.Controls.Add($lblValWim)

    $lblValSpace           = New-Object System.Windows.Forms.Label
    $lblValSpace.Text      = Get-AIOString 'isomaker.val_space_wait'
    $lblValSpace.Location  = "10, 90"
    $lblValSpace.Size      = "430, 18"
    $lblValSpace.ForeColor = $uiMuted
    $lblValSpace.BackColor = $uiBg
    $lblValSpace.Font      = $validationFont
    $lblValSpace.AutoEllipsis = $true
    $grpVal.Controls.Add($lblValSpace)

    $lblValSrcSize           = New-Object System.Windows.Forms.Label
    $lblValSrcSize.Text      = Get-AIOString 'isomaker.val_src_size_wait'
    $lblValSrcSize.Location  = "10, 112"
    $lblValSrcSize.Size      = "430, 18"
    $lblValSrcSize.ForeColor = $uiMuted
    $lblValSrcSize.BackColor = $uiBg
    $lblValSrcSize.Font      = $validationFont
    $lblValSrcSize.AutoEllipsis = $true
    $grpVal.Controls.Add($lblValSrcSize)

    $lblValLang           = New-Object System.Windows.Forms.Label
    $lblValLang.Text      = Get-AIOString 'isomaker.val_lang_wait'
    $lblValLang.Location  = "10, 134"
    $lblValLang.Size      = "430, 18"
    $lblValLang.ForeColor = $uiMuted
    $lblValLang.BackColor = $uiBg
    $lblValLang.Font      = $validationFont
    $lblValLang.AutoEllipsis = $true
    $grpVal.Controls.Add($lblValLang)

    # ================= COLUMNA DERECHA =================

    # --- 4. PROGRESO DE COMPILACION ---
    $grpProg           = New-Object System.Windows.Forms.GroupBox
    $grpProg.Text      = Get-AIOString 'isomaker.grp_prog'
    $grpProg.Location  = "475, 50"
    $grpProg.Size      = "440, 515"
    $grpProg.ForeColor = [System.Drawing.Color]::LightGreen
    $grpProg.BackColor = $uiBg
    $form.Controls.Add($grpProg)

    # [F4] Texto del motor incluye version de oscdimg leida del PE header.
    # Si la lectura fallo, muestra solo la ruta (comportamiento anterior).
    $motorText = if ($oscdimgVerStr) {
        Get-AIOString 'isomaker.motor_ver_fmt' $oscdimgExe $oscdimgVerStr
    } else {
        Get-AIOString 'isomaker.motor_fmt' $oscdimgExe
    }
    $lblMotorInfo           = New-Object System.Windows.Forms.Label
    $lblMotorInfo.Text      = $motorText
    $lblMotorInfo.Location  = "15, 25"
    $lblMotorInfo.Size      = "355, 42"
    $lblMotorInfo.ForeColor = $uiSecondary
    $lblMotorInfo.Font      = & $trackFont (New-Object System.Drawing.Font("Consolas", 8.25))
    $lblMotorInfo.AutoEllipsis = $true
    $grpProg.Controls.Add($lblMotorInfo)

    # ANIMACION DE CD GIRATORIO
    $script:IsoMaker_cdAngle = 0
    $picCD          = New-Object System.Windows.Forms.PictureBox
    $picCD.Location = "385, 24"
    $picCD.Size     = "40, 40"
    $picCD.BackColor = [System.Drawing.Color]::Transparent
    $picCD.Visible   = $false
    $grpProg.Controls.Add($picCD)

    $cdTimer          = New-Object System.Windows.Forms.Timer
    $cdTimer.Interval = 40
    $cdTimer.Add_Tick({
        $script:IsoMaker_cdAngle = ($script:IsoMaker_cdAngle + 15) % 360
        $picCD.Refresh()
    })

    $picCD.Add_Paint({
        param($sender, $e)
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias

        $g.TranslateTransform(20, 20)
        $g.RotateTransform($script:IsoMaker_cdAngle)
        $g.TranslateTransform(-20, -20)

        $g.FillEllipse([System.Drawing.Brushes]::MediumSpringGreen, 2, 2, 36, 36)
        $g.FillPie([System.Drawing.Brushes]::DarkSlateGray, 2, 2, 36, 36, 45, 40)
        $g.FillPie([System.Drawing.Brushes]::DarkSlateGray, 2, 2, 36, 36, 225, 40)

        $bgBrush = New-Object System.Drawing.SolidBrush($uiBg)
        $g.FillEllipse($bgBrush, 14, 14, 12, 12)
        $bgBrush.Dispose()

        $g.DrawEllipse([System.Drawing.Pens]::DarkGreen, 14, 14, 12, 12)
        $g.DrawEllipse([System.Drawing.Pens]::SeaGreen,  2,  2, 36, 36)
    })

    $lblPhase           = New-Object System.Windows.Forms.Label
    $lblPhase.Text      = Get-AIOString 'isomaker.phase_waiting'
    $lblPhase.Location  = "15, 82"
    $lblPhase.Size      = "410, 42"
    $lblPhase.ForeColor = $uiCyan
    $lblPhase.Font      = & $trackFont (New-Object System.Drawing.Font("Segoe UI", 10.5, [System.Drawing.FontStyle]::Bold))
    $lblPhase.AutoEllipsis = $true
    $grpProg.Controls.Add($lblPhase)

    $pbMain          = New-Object System.Windows.Forms.ProgressBar
    $pbMain.Location = "15, 130"
    $pbMain.Size     = "410, 25"
    $pbMain.Minimum  = 0
    $pbMain.Maximum  = 100
    $pbMain.Value    = 0
    $pbMain.Style     = [System.Windows.Forms.ProgressBarStyle]::Continuous
    $pbMain.ForeColor = $uiGreen
    $grpProg.Controls.Add($pbMain)

    $lblPercent           = New-Object System.Windows.Forms.Label
    $lblPercent.Text      = Get-AIOString 'isomaker.pct_0'
    $lblPercent.Location  = "15, 165"
    $lblPercent.AutoSize  = $true
    $lblPercent.ForeColor = $uiGreen
    $lblPercent.Font      = & $trackFont (New-Object System.Drawing.Font("Segoe UI", 14, [System.Drawing.FontStyle]::Bold))
    $grpProg.Controls.Add($lblPercent)

    $lblFileInfo           = New-Object System.Windows.Forms.Label
    $lblFileInfo.Text      = ""
    $lblFileInfo.Location  = "15, 205"
    $lblFileInfo.Size      = "410, 20"
    $lblFileInfo.ForeColor = $uiSecondary
    $grpProg.Controls.Add($lblFileInfo)

    $lblSizeInfo           = New-Object System.Windows.Forms.Label
    $lblSizeInfo.Text      = ""
    $lblSizeInfo.Location  = "15, 232"
    $lblSizeInfo.Size      = "410, 20"
    $lblSizeInfo.ForeColor = $uiSecondary
    $grpProg.Controls.Add($lblSizeInfo)

    $lblHashInfo           = New-Object System.Windows.Forms.Label
    $lblHashInfo.Text      = ""
    $lblHashInfo.Location  = "15, 260"
    $lblHashInfo.Size      = "410, 55"
    $lblHashInfo.ForeColor = $uiGreen
    $lblHashInfo.Font      = & $trackFont (New-Object System.Drawing.Font("Consolas", 8))
    $grpProg.Controls.Add($lblHashInfo)

    # ================= FILA INFERIOR DE BOTONES =================

    $btnExportLog                            = New-Object System.Windows.Forms.Button
    $btnExportLog.Text                       = Get-AIOString 'isomaker.btn_export_log'
    $btnExportLog.Location                   = "15, 575"
    $btnExportLog.Size                       = "140, 40"
    $btnExportLog.BackColor                  = [System.Drawing.Color]::FromArgb(45, 45, 48)
    $btnExportLog.ForeColor                  = [System.Drawing.Color]::Silver
    $btnExportLog.FlatStyle                  = "Flat"
    $btnExportLog.FlatAppearance.BorderSize  = 1
    $btnExportLog.FlatAppearance.BorderColor = [System.Drawing.Color]::Gray
    $btnExportLog.Enabled                    = $false
    $form.Controls.Add($btnExportLog)

    # [F1] btnMake ocupa 590 px en reposo.
    # Al iniciar compilacion se reduce a 430 px para que aparezca btnCancel.
    $btnMake                           = New-Object System.Windows.Forms.Button
    $btnMake.Text                      = Get-AIOString 'isomaker.btn_make'
    $btnMake.Location                  = "165, 575"
    $btnMake.Size                      = "590, 40"
    $btnMake.BackColor                 = [System.Drawing.Color]::SeaGreen
    $btnMake.ForeColor                 = [System.Drawing.Color]::White
    $btnMake.FlatStyle                 = "Flat"
    $btnMake.FlatAppearance.BorderSize = 0
    $btnMake.Font                      = & $trackFont (New-Object System.Drawing.Font("Segoe UI", 11, [System.Drawing.FontStyle]::Bold))
    $form.Controls.Add($btnMake)

    # [F1] Boton Cancelar — visible solo durante la compilacion.
    # Se ubica donde estaba la mitad derecha de btnMake (605..755).
    $btnCancel                           = New-Object System.Windows.Forms.Button
    $btnCancel.Text                      = Get-AIOString 'isomaker.btn_cancel'
    $btnCancel.Location                  = "605, 575"
    $btnCancel.Size                      = "150, 40"
    $btnCancel.BackColor                 = [System.Drawing.Color]::DarkRed
    $btnCancel.ForeColor                 = [System.Drawing.Color]::White
    $btnCancel.FlatStyle                 = "Flat"
    $btnCancel.FlatAppearance.BorderSize = 0
    $btnCancel.Font                      = & $trackFont (New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold))
    $btnCancel.Visible                   = $false
    $form.Controls.Add($btnCancel)

    $btnOpenFolder                           = New-Object System.Windows.Forms.Button
    $btnOpenFolder.Text                      = Get-AIOString 'isomaker.btn_open_folder'
    $btnOpenFolder.Location                  = "15, 620"
    $btnOpenFolder.Size                      = "880, 25"
    $btnOpenFolder.BackColor                 = [System.Drawing.Color]::FromArgb(0, 80, 0)
    $btnOpenFolder.ForeColor                 = [System.Drawing.Color]::LimeGreen
    $btnOpenFolder.FlatStyle                 = "Flat"
    $btnOpenFolder.FlatAppearance.BorderSize = 0
    $btnOpenFolder.Visible                   = $false
    $form.Controls.Add($btnOpenFolder)

    # Tooltips: conservan la información completa cuando una ruta o estado es
    # demasiado largo para el ancho disponible, sin llenar la interfaz de texto.
    $uiToolTip = New-Object System.Windows.Forms.ToolTip
    $uiToolTip.AutoPopDelay = 15000
    $uiToolTip.InitialDelay = 350
    $uiToolTip.ReshowDelay  = 100
    $uiToolTip.ShowAlways   = $true
    $uiToolTip.SetToolTip($lblMotorInfo, $motorText)
    foreach ($statusLabel in @($lblValBoot, $lblValEfi, $lblValWim, $lblValSpace, $lblValSrcSize, $lblValLang, $lblPhase, $lblFileInfo, $lblSizeInfo, $lblHashInfo)) {
        $statusLabel.Add_MouseEnter({
            try { $uiToolTip.SetToolTip($this, $this.Text) } catch {}
        })
    }

    # ------------------------------------------------------------------
    # 4. Helpers de UI
    # ------------------------------------------------------------------

    $script:IsoMaker_SetPhase = {
        param([string]$Text, [System.Drawing.Color]$Color = $uiCyan)
        $lblPhase.Text      = $Text
        $lblPhase.ForeColor = $Color
        try { $uiToolTip.SetToolTip($lblPhase, $Text) } catch {}
        $form.Refresh()
    }

    # Helper: restablecer barra de progreso al modo normal (Continuous) y
    # los botones de compilacion a su estado de reposo.
    # Usado por los paths de exito, error, cancelacion y excepcion.
    $script:IsoMaker_RestoreCompileUI = {
        if ($null -ne $cdTimer) { try { $cdTimer.Stop() } catch {} }
        if ($null -ne $picCD   -and -not $picCD.IsDisposed)   { $picCD.Visible = $false }
        if ($null -ne $btnCancel -and -not $btnCancel.IsDisposed) { $btnCancel.Visible = $false }
        if ($null -ne $btnMake   -and -not $btnMake.IsDisposed)   { $btnMake.Size = "590, 40" }
        if ($null -ne $form -and -not $form.IsDisposed) {
            $btnMake.Enabled  = $true
            $grpCfg.Enabled   = $true
            $grpAuto.Enabled  = $true
            $form.Cursor      = [System.Windows.Forms.Cursors]::Default
        }
    }

    # Libera el proceso y sus lectores asincronicos sin dejar callbacks asociados.
    $script:IsoMaker_DisposeIsoProcess = {
        param([bool]$KillProcess = $false)

        if ($null -ne $script:IsoMaker_isoProc) {
            if ($KillProcess) {
                try {
                    if (-not $script:IsoMaker_isoProc.HasExited) {
                        $script:IsoMaker_isoProc.Kill()
                        # Esperar brevemente permite que los callbacks asincronicos
                        # entreguen las ultimas lineas antes de liberar el proceso.
                        [void]$script:IsoMaker_isoProc.WaitForExit(3000)
                    }
                } catch {}
            }
            try { $script:IsoMaker_isoProc.CancelOutputRead() } catch {}
            try { $script:IsoMaker_isoProc.CancelErrorRead()  } catch {}
            if ($null -ne $script:IsoMaker_stdoutHandler) {
                try { $script:IsoMaker_isoProc.remove_OutputDataReceived($script:IsoMaker_stdoutHandler) } catch {}
            }
            if ($null -ne $script:IsoMaker_stderrHandler) {
                try { $script:IsoMaker_isoProc.remove_ErrorDataReceived($script:IsoMaker_stderrHandler) } catch {}
            }
            try { $script:IsoMaker_isoProc.Dispose() } catch {}
        }
        $script:IsoMaker_isoProc       = $null
        $script:IsoMaker_stdoutHandler = $null
        $script:IsoMaker_stderrHandler = $null
    }

    # Conserva la salida disponible cuando el usuario cancela o fuerza el cierre.
    # De esta forma Exportar Log nunca apunta a una compilacion anterior y queda
    # evidencia suficiente para diagnosticar una interrupcion voluntaria.
    $script:IsoMaker_CaptureInterruptedBuildLog = {
        param(
            [string]$ResultText = '',
            [string]$FilePrefix = 'ISO_Build_CANCELLED'
        )
        if ([string]::IsNullOrEmpty($ResultText)) {
            $ResultText = Get-AIOString 'isomaker.build_cancelled_by_user'
        }

        try {
            $line = $null
            if ($null -ne $script:IsoMaker_outQueue -and $null -ne $script:IsoMaker_attemptOutLogBuilder) {
                while ($script:IsoMaker_outQueue.TryDequeue([ref]$line)) {
                    [void]$script:IsoMaker_attemptOutLogBuilder.AppendLine($line)
                }
            }
            if ($null -ne $script:IsoMaker_errQueue -and $null -ne $script:IsoMaker_errLogBuilder) {
                while ($script:IsoMaker_errQueue.TryDequeue([ref]$line)) {
                    if (-not [string]::IsNullOrWhiteSpace($line)) {
                        [void]$script:IsoMaker_errLogBuilder.AppendLine($line)
                    }
                }
            }

            if ($null -eq $script:IsoMaker_cleanLogBuilder) {
                $script:IsoMaker_cleanLogBuilder = New-Object System.Text.StringBuilder
                [void]$script:IsoMaker_cleanLogBuilder.AppendLine('COMPILACION ISO INTERRUMPIDA')
            }

            if ($null -ne $script:IsoMaker_attemptOutLogBuilder) {
                $partialOutput = $script:IsoMaker_attemptOutLogBuilder.ToString()
                if (-not [string]::IsNullOrEmpty($partialOutput)) {
                    [void]$script:IsoMaker_cleanLogBuilder.Append($partialOutput)
                }
            }

            [void]$script:IsoMaker_cleanLogBuilder.AppendLine('')
            [void]$script:IsoMaker_cleanLogBuilder.AppendLine("RESULTADO: $ResultText")

            if ($null -ne $script:IsoMaker_errLogBuilder) {
                $partialError = $script:IsoMaker_errLogBuilder.ToString().Trim()
                if (-not [string]::IsNullOrWhiteSpace($partialError)) {
                    [void]$script:IsoMaker_cleanLogBuilder.AppendLine('SALIDA STDERR DISPONIBLE:')
                    [void]$script:IsoMaker_cleanLogBuilder.AppendLine($partialError)
                }
            }

            $script:IsoMaker_lastBuildLog = $script:IsoMaker_cleanLogBuilder.ToString()
            if (-not [string]::IsNullOrWhiteSpace($script:IsoMaker_lastBuildLog) -and
                $script:IsoMaker_logDir -and
                (Test-Path -LiteralPath $script:IsoMaker_logDir -PathType Container)) {
                $interruptedLog = Join-Path $script:IsoMaker_logDir ("{0}_{1}.log" -f $FilePrefix, (Get-Date -Format 'yyyyMMdd_HHmmss'))
                [System.IO.File]::WriteAllText(
                    $interruptedLog,
                    $script:IsoMaker_lastBuildLog,
                    ([System.Text.UTF8Encoding]::new($true))
                )
                Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Log de compilacion interrumpida guardado en: $interruptedLog"
                return $interruptedLog
            }
        } catch {
            Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: No se pudo conservar el log parcial: $($_.Exception.Message)"
        }
        return $null
    }

    # Cita un argumento conforme a las reglas de CommandLineToArgvW. En especial,
    # duplica las barras finales para que una ruta raiz como C:\ no escape la comilla.
    $script:IsoMaker_QuoteWindowsArgument = {
        param([Parameter(Mandatory=$true)][string]$Value)
        if ($Value.IndexOf([char]34) -ge 0) {
            throw (Get-AIOString 'errors.e356' -FormatArgs @($Value))
        }
        $escaped = [regex]::Replace($Value, '(\\+)$', '$1$1')
        return '"' + $escaped + '"'
    }

    # El archivo de orden mantiene los componentes de arranque al principio de la
    # imagen. Microsoft lo exige para imagenes mayores de 4.5 GB; ISO Maker lo genera
    # siempre porque no perjudica a imagenes menores y evita depender de una estimacion.
    $script:IsoMaker_RemoveBootOrderFile = {
        if ($script:IsoMaker_bootOrderFile -and (Test-Path -LiteralPath $script:IsoMaker_bootOrderFile)) {
            try {
                Remove-Item -LiteralPath $script:IsoMaker_bootOrderFile -Force -ErrorAction Stop
            } catch {
                Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: No se pudo eliminar BootOrder temporal '$script:IsoMaker_bootOrderFile': $($_.Exception.Message)"
            }
        }
        $script:IsoMaker_bootOrderFile = $null
    }

    $script:IsoMaker_NewBootOrderFile = {
        param([Parameter(Mandatory=$true)][string]$SourcePath)

        & $script:IsoMaker_RemoveBootOrderFile

        $candidates = @(
            'boot\bcd',
            'boot\boot.sdi',
            'boot\bootfix.bin',
            'boot\bootsect.exe',
            'boot\etfsboot.com',
            'boot\memtest.efi',
            'boot\memtest.exe',
            'efi\microsoft\boot\bcd',
            'efi\microsoft\boot\efisys.bin',
            'efi\microsoft\boot\efisys_noprompt.bin',
            'efi\boot\bootia32.efi',
            'efi\boot\bootx64.efi',
            'efi\boot\bootaa64.efi',
            'sources\boot.wim'
        )

        $orderedFiles = @(
            $candidates | Where-Object {
                Test-Path -LiteralPath (Join-Path $SourcePath $_) -PathType Leaf
            }
        )
        if ($orderedFiles.Count -eq 0) {
            throw (Get-AIOString 'errors.e419')
        }

        # Oscdimg documenta -yo<archivo> sin espacios. Para maximizar la
        # compatibilidad con analizadores de argumentos antiguos, crear el archivo
        # temporal en una ruta corta y sin espacios y pasarla sin comillas.
        $tempRoots = @(
            (Join-Path $env:SystemRoot 'Temp'),
            (Join-Path $env:SystemDrive 'IsoMakerTemp'),
            ([System.IO.Path]::GetTempPath())
        ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }

        $tempRoot = $null
        foreach ($candidateRoot in $tempRoots) {
            try {
                $candidateFull = [System.IO.Path]::GetFullPath($candidateRoot)
                if ($candidateFull -match '\s') { continue }
                if (-not (Test-Path -LiteralPath $candidateFull -PathType Container)) {
                    New-Item -Path $candidateFull -ItemType Directory -Force -ErrorAction Stop | Out-Null
                }
                $probe = Join-Path $candidateFull "IsoMaker_$([guid]::NewGuid().ToString('N')).tmp"
                [System.IO.File]::WriteAllText($probe, 'OK', [System.Text.Encoding]::ASCII)
                Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
                $tempRoot = $candidateFull
                break
            } catch {}
        }
        if (-not $tempRoot) {
            throw (Get-AIOString 'errors.e454')
        }

        $tempName = "IsoMaker_BootOrder_$([guid]::NewGuid().ToString('N')).txt"
        $script:IsoMaker_bootOrderFile = Join-Path $tempRoot $tempName
        $content = ($orderedFiles -join "`r`n") + "`r`n"
        [System.IO.File]::WriteAllText(
            $script:IsoMaker_bootOrderFile,
            $content,
            [System.Text.Encoding]::ASCII
        )
        return $script:IsoMaker_bootOrderFile
    }

    # Transaccion ligera para el archivo de salida. Si se reemplaza una ISO previa,
    # se renombra temporalmente en el mismo volumen y se restaura ante fallo/cancelacion.
    $script:IsoMaker_FinalizeIsoOutput = {
        param([bool]$Success)

        # No tocar archivos cuando la transaccion de salida nunca comenzo.
        # Esto evita eliminar una ISO existente solo por cerrar el formulario.
        $transactionActive = [bool]$script:IsoMaker_outputTransactionStarted -or
                             -not [string]::IsNullOrWhiteSpace([string]$script:IsoMaker_previousIsoBackup) -or
                             -not [string]::IsNullOrWhiteSpace([string]$script:IsoMaker_previousHashBackup)
        if (-not $transactionActive) {
            return @{ Restored = $false; BackupPath = [string]$null }
        }

        $hashPath = if ($script:IsoMaker_iso) { [System.IO.Path]::ChangeExtension($script:IsoMaker_iso, '.sha256') } else { $null }

        # Si fallo la preparacion de los respaldos antes de lanzar oscdimg,
        # restaurar exclusivamente lo que ya se habia movido. No borrar las
        # rutas de destino porque aun pueden contener los archivos originales.
        if (-not [bool]$script:IsoMaker_outputTransactionStarted) {
            $prepHadBackup = $false
            $prepRestoreFailed = $false
            $prepPreservedPath = [string]$null
            if ($script:IsoMaker_previousIsoBackup -and (Test-Path -LiteralPath $script:IsoMaker_previousIsoBackup)) {
                $prepHadBackup = $true
                if (-not (Test-Path -LiteralPath $script:IsoMaker_iso)) {
                    try { Move-Item -LiteralPath $script:IsoMaker_previousIsoBackup -Destination $script:IsoMaker_iso -Force -ErrorAction Stop } catch {
                        $prepRestoreFailed = $true
                        $prepPreservedPath = [string]$script:IsoMaker_previousIsoBackup
                        Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: No se pudo restaurar la ISO durante la preparacion: $($_.Exception.Message)"
                    }
                } else {
                    $prepRestoreFailed = $true
                    $prepPreservedPath = [string]$script:IsoMaker_previousIsoBackup
                    Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: No se restauro '$script:IsoMaker_previousIsoBackup' porque el destino '$script:IsoMaker_iso' ya existe."
                }
            }
            if ($script:IsoMaker_previousHashBackup -and (Test-Path -LiteralPath $script:IsoMaker_previousHashBackup)) {
                $prepHadBackup = $true
                if (-not (Test-Path -LiteralPath $hashPath)) {
                    try { Move-Item -LiteralPath $script:IsoMaker_previousHashBackup -Destination $hashPath -Force -ErrorAction Stop } catch {
                        $prepRestoreFailed = $true
                        if ([string]::IsNullOrWhiteSpace($prepPreservedPath)) { $prepPreservedPath = [string]$script:IsoMaker_previousHashBackup }
                        Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: No se pudo restaurar el hash durante la preparacion: $($_.Exception.Message)"
                    }
                } else {
                    $prepRestoreFailed = $true
                    if ([string]::IsNullOrWhiteSpace($prepPreservedPath)) { $prepPreservedPath = [string]$script:IsoMaker_previousHashBackup }
                    Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: No se restauro '$script:IsoMaker_previousHashBackup' porque el destino '$hashPath' ya existe."
                }
            }
            $script:IsoMaker_previousIsoBackup        = $null
            $script:IsoMaker_previousHashBackup       = $null
            $script:IsoMaker_outputTransactionStarted = $false
            return @{ Restored = ($prepHadBackup -and -not $prepRestoreFailed); BackupPath = $prepPreservedPath }
        }

        $hadAnyBackup = $false
        $restoreFailed = $false
        $preservedBackupPath = [string]$null
        if ($Success) {
            foreach ($backup in @($script:IsoMaker_previousIsoBackup, $script:IsoMaker_previousHashBackup)) {
                if ($backup -and (Test-Path -LiteralPath $backup)) {
                    try { Remove-Item -LiteralPath $backup -Force -ErrorAction Stop } catch {
                        Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: No se pudo eliminar el respaldo temporal '$backup': $($_.Exception.Message)"
                    }
                }
            }
        } else {
            if ($script:IsoMaker_iso -and (Test-Path -LiteralPath $script:IsoMaker_iso)) {
                try { Remove-Item -LiteralPath $script:IsoMaker_iso -Force -ErrorAction Stop } catch {
                    Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: No se pudo retirar la ISO parcial '$script:IsoMaker_iso': $($_.Exception.Message)"
                }
            }
            if ($hashPath -and (Test-Path -LiteralPath $hashPath)) {
                try { Remove-Item -LiteralPath $hashPath -Force -ErrorAction Stop } catch {
                    Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: No se pudo retirar el hash parcial '$hashPath': $($_.Exception.Message)"
                }
            }
            if ($script:IsoMaker_previousIsoBackup -and (Test-Path -LiteralPath $script:IsoMaker_previousIsoBackup)) {
                $hadAnyBackup = $true
                try { Move-Item -LiteralPath $script:IsoMaker_previousIsoBackup -Destination $script:IsoMaker_iso -Force -ErrorAction Stop } catch {
                    $restoreFailed = $true
                    $preservedBackupPath = [string]$script:IsoMaker_previousIsoBackup
                    Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: No se pudo restaurar la ISO anterior: $($_.Exception.Message)"
                }
            }
            if ($script:IsoMaker_previousHashBackup -and (Test-Path -LiteralPath $script:IsoMaker_previousHashBackup)) {
                $hadAnyBackup = $true
                try { Move-Item -LiteralPath $script:IsoMaker_previousHashBackup -Destination $hashPath -Force -ErrorAction Stop } catch {
                    $restoreFailed = $true
                    if ([string]::IsNullOrWhiteSpace($preservedBackupPath)) { $preservedBackupPath = [string]$script:IsoMaker_previousHashBackup }
                    Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: No se pudo restaurar el hash anterior: $($_.Exception.Message)"
                }
            }
        }
        $script:IsoMaker_previousIsoBackup       = $null
        $script:IsoMaker_previousHashBackup      = $null
        $script:IsoMaker_outputTransactionStarted = $false
        return @{ Restored = (-not $Success -and $hadAnyBackup -and -not $restoreFailed); BackupPath = $preservedBackupPath }
    }

# ------------------------------------------------------------------
# Helpers de integridad, arquitectura, SWM, huella y verificacion ISO
# ------------------------------------------------------------------
$script:IsoMaker_GetStringSha256 = {
    param([AllowEmptyString()][string]$Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes([string]$Text)
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '')
    } finally {
        $sha.Dispose()
    }
}

$script:IsoMaker_ResolveArchitecture = {
    param([string]$ArchitectureValue, [string]$SourcePath)

    $normalized = if ([string]::IsNullOrWhiteSpace($ArchitectureValue)) { '' } else { $ArchitectureValue.Trim().ToUpperInvariant() }
    $known = switch -Regex ($normalized) {
        '^(0|X86|INTEL)$'      { 'X86'; break }
        '^(9|X64|AMD64)$'      { 'X64'; break }
        '^(12|ARM64|AARCH64)$' { 'ARM64'; break }
        default                { $null }
    }
    if ($known) { return $known }

    $detected = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($SourcePath)) {
        if (Test-Path -LiteralPath (Join-Path $SourcePath 'efi\boot\bootaa64.efi') -PathType Leaf) { $detected.Add('ARM64') }
        if (Test-Path -LiteralPath (Join-Path $SourcePath 'efi\boot\bootx64.efi')  -PathType Leaf) { $detected.Add('X64') }
        if (Test-Path -LiteralPath (Join-Path $SourcePath 'efi\boot\bootia32.efi') -PathType Leaf) { $detected.Add('X86') }
    }
    $unique = @($detected | Select-Object -Unique)
    if ($unique.Count -eq 1) { return [string]$unique[0] }
    return 'DESCONOCIDA'
}

$script:IsoMaker_GetSwmSetInfo = {
    param(
        [Parameter(Mandatory=$true)][string]$SourcePath,
        [bool]$ValidateWithDism = $false
    )
    return Get-IsoMakerSwmSetValidation -SourcePath $SourcePath -ValidateWithDism $ValidateWithDism
}

$script:IsoMaker_NormalizeDirectoryPath = {
    param([Parameter(Mandatory=$true)][string]$Path)
    $full = [System.IO.Path]::GetFullPath($Path)
    $root = [System.IO.Path]::GetPathRoot($full)
    if ([string]::Equals($full, $root, [StringComparison]::OrdinalIgnoreCase)) { return $root }
    return $full.TrimEnd([char[]]@('\','/'))
}

$script:IsoMaker_GetQuickSourceFingerprint = {
    param([Parameter(Mandatory=$true)][string]$SourcePath)
    $full = & $script:IsoMaker_NormalizeDirectoryPath $SourcePath
    $items = New-Object System.Collections.Generic.List[string]
    $items.Add("PATH|$full")
    foreach ($relative in @('', 'sources', 'boot', 'efi', 'sources\boot.wim', 'sources\install.wim', 'sources\install.esd', 'sources\lang.ini')) {
        $candidate = if ([string]::IsNullOrEmpty($relative)) { $full } else { Join-Path $full $relative }
        if (Test-Path -LiteralPath $candidate) {
            $item = Get-Item -LiteralPath $candidate -Force -ErrorAction SilentlyContinue
            if ($item) {
                $length = if ($item.PSIsContainer) { 0L } else { [long]$item.Length }
                $items.Add("$relative|$length|$($item.LastWriteTimeUtc.Ticks)")
            }
        } else {
            $items.Add("$relative|MISSING")
        }
    }
    $sources = Join-Path $full 'sources'
    if (Test-Path -LiteralPath $sources -PathType Container) {
        foreach ($swm in @(Get-ChildItem -LiteralPath $sources -Filter 'install*.swm' -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
            $items.Add("SWM|$($swm.Name)|$($swm.Length)|$($swm.LastWriteTimeUtc.Ticks)")
        }
    }
    $material = $items -join "`n"
    return [pscustomobject]@{
        Path     = $full
        Value    = (& $script:IsoMaker_GetStringSha256 $material)
        Material = $material
    }
}

$script:IsoMaker_GetSourceSnapshot = {
    param(
        [Parameter(Mandatory=$true)][string]$SourcePath,
        [scriptblock]$ProgressCallback = $null
    )

    $full = & $script:IsoMaker_NormalizeDirectoryPath $SourcePath
    $bytes = 0L; $files = 0; $dirs = 0; $reparse = 0; $latestTicks = 0L
    $metadata = New-Object System.Collections.Generic.List[string]
    $lastProgress = [DateTime]::UtcNow

    Get-ChildItem -LiteralPath $full -Recurse -Force -ErrorAction Stop | ForEach-Object {
        $isReparse = (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
        if ($isReparse) { $reparse++ }
        if ($_.PSIsContainer) { $dirs++; $kind = 'D'; $length = 0L } else { $files++; $kind = 'F'; $length = [long]$_.Length; $bytes += $length }
        if ($_.LastWriteTimeUtc.Ticks -gt $latestTicks) { $latestTicks = $_.LastWriteTimeUtc.Ticks }

        $relative = $_.FullName.Substring($full.Length).TrimStart([char[]]@('\','/'))
        $metadata.Add("$relative|$kind|$length|$($_.LastWriteTimeUtc.Ticks)|$([int]$_.Attributes)")

        if ($ProgressCallback -and (([DateTime]::UtcNow - $lastProgress).TotalMilliseconds -ge 250)) {
            & $ProgressCallback $files $dirs $bytes
            $lastProgress = [DateTime]::UtcNow
        }
    }

    if ($ProgressCallback) { & $ProgressCallback $files $dirs $bytes }

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $encoding = [System.Text.Encoding]::UTF8
        foreach ($line in @($metadata | Sort-Object)) {
            $buffer = $encoding.GetBytes($line + "`n")
            [void]$sha.TransformBlock($buffer, 0, $buffer.Length, $buffer, 0)
        }
        $empty = [byte[]]@()
        [void]$sha.TransformFinalBlock($empty, 0, 0)
        $metadataFingerprint = ([System.BitConverter]::ToString($sha.Hash)).Replace('-', '')
    } finally {
        $sha.Dispose()
    }

    $quick = & $script:IsoMaker_GetQuickSourceFingerprint $full
    $material = "$full|$bytes|$files|$dirs|$reparse|$latestTicks|$($quick.Value)|$metadataFingerprint"
    return [pscustomobject]@{
        Path = $full; Bytes = $bytes; FileCount = $files; DirCount = $dirs
        ReparsePointCount = $reparse; LatestWriteTicks = $latestTicks
        QuickFingerprint = $quick.Value; MetadataFingerprint = $metadataFingerprint
        FullFingerprint = (& $script:IsoMaker_GetStringSha256 $material)
    }
}



$script:IsoMaker_TestIsoImage = {
    param(
        [Parameter(Mandatory=$true)][string]$IsoPath,
        [Parameter(Mandatory=$true)][ValidateSet('BIOS','UEFI','DUAL')][string]$BootProfile,
        [bool]$RequireInstallImage = $true,
        [string[]]$ExpectedFiles = @(),
        [string]$ExpectedVolumeLabel = $null
    )

    $result = [ordered]@{ Valid = $false; Root = $null; Checks = @(); Errors = @(); Warnings = @() }
    $diskImage = $null
    $mountedByIsoCore = $false
    $isNonEmptyFile = {
        param([string]$Path)
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
        try { return ((Get-Item -LiteralPath $Path -Force -ErrorAction Stop).Length -gt 0) } catch { return $false }
    }

    try {
        if (-not (Test-Path -LiteralPath $IsoPath -PathType Leaf)) { throw (Get-AIOString 'errors.e293') }
        if ((Get-Item -LiteralPath $IsoPath -ErrorAction Stop).Length -le 0) { throw (Get-AIOString 'errors.e292') }
        if (-not (Get-Command Mount-DiskImage -ErrorAction SilentlyContinue) -or
            -not (Get-Command Get-DiskImage -ErrorAction SilentlyContinue) -or
            -not (Get-Command Get-Volume -ErrorAction SilentlyContinue)) {
            throw (Get-AIOString 'errors.e377')
        }

        $diskImage = Get-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue
        if ($null -eq $diskImage -or -not $diskImage.Attached) {
            $diskImage = Mount-DiskImage -ImagePath $IsoPath -PassThru -ErrorAction Stop
            $mountedByIsoCore = $true
        }

        $volumes = @()
        for ($retry = 0; $retry -lt 20 -and $volumes.Count -eq 0; $retry++) {
            $volumes = @($diskImage | Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter })
            if ($volumes.Count -eq 0) { Start-Sleep -Milliseconds 250 }
        }
        if ($volumes.Count -eq 0) { throw (Get-AIOString 'errors.e294') }

        $root = "$($volumes[0].DriveLetter):\"
        $result.Root = $root
        if (-not [string]::IsNullOrWhiteSpace($ExpectedVolumeLabel)) {
            $actualLabel = [string]$volumes[0].FileSystemLabel
            $labelMatches = [string]::Equals($actualLabel, $ExpectedVolumeLabel, [StringComparison]::OrdinalIgnoreCase)
            $result.Checks += [pscustomobject]@{ Item=(Get-AIOString 'isomaker.verify_item_label' $ExpectedVolumeLabel); Present=$labelMatches }
            if (-not $labelMatches) { $result.Errors += (Get-AIOString 'isomaker.verify_err_label' $actualLabel $ExpectedVolumeLabel) }
        }
        $fileSystem = [string]$volumes[0].FileSystem
        if (-not [string]::IsNullOrWhiteSpace($fileSystem) -and $fileSystem -notmatch '^UDF') {
            $result.Warnings += (Get-AIOString 'isomaker.verify_warn_fs' $fileSystem)
        }

        $required = New-Object System.Collections.Generic.List[string]
        $required.Add('sources\boot.wim')
        if ($BootProfile -in @('BIOS','DUAL')) { $required.Add('boot\etfsboot.com') }
        if ($BootProfile -in @('UEFI','DUAL')) {
            $efiStandard = Join-Path $root 'efi\microsoft\boot\efisys.bin'
            $efiNoPrompt = Join-Path $root 'efi\microsoft\boot\efisys_noprompt.bin'
            $hasEfi = (& $isNonEmptyFile $efiStandard) -or (& $isNonEmptyFile $efiNoPrompt)
            $result.Checks += [pscustomobject]@{ Item=(Get-AIOString 'isomaker.verify_item_uefi'); Present=$hasEfi }
            if (-not $hasEfi) { $result.Errors += (Get-AIOString 'isomaker.verify_err_uefi') }
        }

        foreach ($relative in $required) {
            $present = & $isNonEmptyFile (Join-Path $root $relative)
            $result.Checks += [pscustomobject]@{ Item=$relative; Present=$present }
            if (-not $present) { $result.Errors += (Get-AIOString 'isomaker.verify_err_missing_file' $relative) }
        }

        if ($RequireInstallImage) {
            $hasWim = & $isNonEmptyFile (Join-Path $root 'sources\install.wim')
            $hasEsd = & $isNonEmptyFile (Join-Path $root 'sources\install.esd')
            $swmInfo = & $script:IsoMaker_GetSwmSetInfo $root $false
            if ($swmInfo.Exists -and -not $swmInfo.Valid) {
                $result.Errors += (Get-AIOString 'isomaker.verify_err_swm' ($swmInfo.Errors -join ' | '))
            }
            $hasInstall = $hasWim -or $hasEsd -or ($swmInfo.Exists -and $swmInfo.Valid)
            $result.Checks += [pscustomobject]@{ Item=(Get-AIOString 'isomaker.verify_item_install'); Present=$hasInstall }
            if (-not $hasInstall) { $result.Errors += (Get-AIOString 'isomaker.verify_err_no_install') }
        }

        foreach ($relative in @($ExpectedFiles | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)) {
            $cleanRelative = ([string]$relative).TrimStart([char[]]@('\','/'))
            if ([System.IO.Path]::IsPathRooted($cleanRelative) -or $cleanRelative -match '(^|\\)\.\.(\\|$)' -or $cleanRelative -match ':') {
                $result.Errors += (Get-AIOString 'isomaker.verify_err_unsafe_path' $relative)
                continue
            }
            $present = Test-Path -LiteralPath (Join-Path $root $cleanRelative) -PathType Leaf
            $result.Checks += [pscustomobject]@{ Item=$cleanRelative; Present=$present }
            if (-not $present) { $result.Errors += (Get-AIOString 'isomaker.verify_err_expected_file' $cleanRelative) }
        }
        $result.Valid = ($result.Errors.Count -eq 0)
    } catch {
        $result.Errors += $_.Exception.Message
        $result.Valid = $false
    } finally {
        if ($mountedByIsoCore) {
            $dismounted = $false
            $lastDismountError = $null
            for ($attempt = 1; $attempt -le 4 -and -not $dismounted; $attempt++) {
                try {
                    Dismount-DiskImage -ImagePath $IsoPath -ErrorAction Stop | Out-Null
                    $dismounted = $true
                } catch {
                    $lastDismountError = $_.Exception.Message
                    Start-Sleep -Milliseconds 300
                }
            }
            if (-not $dismounted) {
                $result.Warnings += (Get-AIOString 'isomaker.verify_warn_dismount' $lastDismountError)
            }
        }
    }
    return [pscustomobject]$result
}



    $script:IsoMaker_UpdateValidation = {
        param([string]$srcPath)
        $okC   = $uiGreen
        $errC  = [System.Drawing.Color]::Crimson
        $warnC = [System.Drawing.Color]::Orange
        $grayC = $uiMuted

        if ([string]::IsNullOrWhiteSpace($srcPath)) {
            $lblValBoot.Text = "• boot\etfsboot.com"; $lblValBoot.ForeColor = $grayC
            $lblValEfi.Text  = "• efisys.bin (UEFI)"; $lblValEfi.ForeColor  = $grayC
            $lblValWim.Text  = "• sources\install.*"; $lblValWim.ForeColor  = $grayC
            $lblValLang.Text = Get-AIOString 'isomaker.val_lang_wait'; $lblValLang.ForeColor = $grayC
            return
        }
        $biosPath = Join-Path $srcPath 'boot\etfsboot.com'
        $hasBoot  = (Test-Path -LiteralPath $biosPath -PathType Leaf) -and ((Get-Item -LiteralPath $biosPath -ErrorAction SilentlyContinue).Length -gt 0)
        $lblValBoot.Text      = if ($hasBoot) { Get-AIOString 'isomaker.val_boot_ok' } else { Get-AIOString 'isomaker.val_boot_no' }
        $lblValBoot.ForeColor = if ($hasBoot) { $okC } else { $warnC }

        $efiStandardPath = Join-Path $srcPath 'efi\microsoft\boot\efisys.bin'
        $efiNoPromptPath = Join-Path $srcPath 'efi\microsoft\boot\efisys_noprompt.bin'
        $hasEfiStandard  = (Test-Path -LiteralPath $efiStandardPath -PathType Leaf) -and ((Get-Item -LiteralPath $efiStandardPath -ErrorAction SilentlyContinue).Length -gt 0)
        $hasEfiNoPrompt  = (Test-Path -LiteralPath $efiNoPromptPath -PathType Leaf) -and ((Get-Item -LiteralPath $efiNoPromptPath -ErrorAction SilentlyContinue).Length -gt 0)
        $hasEfi          = $hasEfiStandard -or $hasEfiNoPrompt
        $lblValEfi.Text  = if ($hasEfiStandard) {
            "• efisys.bin (UEFI)"
        } elseif ($hasEfiNoPrompt) {
            Get-AIOString 'isomaker.val_efi_noprompt'
        } else {
            Get-AIOString 'isomaker.val_efi_none'
        }
        $lblValEfi.ForeColor = if ($hasEfi) { $okC } else { $warnC }

        $hasBootWim = Test-Path -LiteralPath (Join-Path $srcPath 'sources\boot.wim') -PathType Leaf
        $hasWim = Test-Path -LiteralPath (Join-Path $srcPath 'sources\install.wim') -PathType Leaf
        $hasEsd = Test-Path -LiteralPath (Join-Path $srcPath 'sources\install.esd') -PathType Leaf
        $swmInfo = & $script:IsoMaker_GetSwmSetInfo $srcPath $false
        $hasInstall = $hasWim -or $hasEsd -or ($swmInfo.Exists -and $swmInfo.Valid)
        $lblValWim.Text = if (-not $hasBootWim) {
            Get-AIOString 'isomaker.val_bootwim_missing'
        } elseif ($hasWim) {
            "• boot.wim + install.wim"
        } elseif ($hasEsd) {
            "• boot.wim + install.esd"
        } elseif ($swmInfo.Exists -and $swmInfo.Valid) {
            Get-AIOString 'isomaker.val_wim_swm_ok' $swmInfo.PartCount
        } elseif ($swmInfo.Exists) {
            Get-AIOString 'isomaker.val_wim_swm_err' ($swmInfo.Errors -join '; ')
        } else {
            Get-AIOString 'isomaker.val_wim_no_install'
        }
        $lblValWim.ForeColor = if (-not $hasBootWim) { $errC } elseif ($hasInstall) { $okC } else { $warnC }
    }

    $script:IsoMaker_UpdateDiskSpace = {
        param([string]$srcPath, [string]$dstPath)

        if ([string]::IsNullOrWhiteSpace($dstPath)) {
            $lblValSpace.Text      = Get-AIOString 'isomaker.val_space_wait'
            $lblValSpace.ForeColor = $uiMuted
            return
        }

        try {
            $q = Split-Path -Qualifier $dstPath -ErrorAction SilentlyContinue
            if (-not $q) {
                $lblValSpace.Text      = Get-AIOString 'isomaker.val_space_na_path'
                $lblValSpace.ForeColor = $uiMuted
                return
            }

            $drive = Get-PSDrive -Name $q.TrimEnd(':') -ErrorAction SilentlyContinue
            if (-not $drive) {
                $lblValSpace.Text      = Get-AIOString 'isomaker.val_space_na'
                $lblValSpace.ForeColor = $uiMuted
                return
            }

            $sourceMatches = $false
            try {
                if (-not [string]::IsNullOrWhiteSpace($srcPath) -and
                    -not [string]::IsNullOrWhiteSpace([string]$script:IsoMaker_analyzedSource)) {
                    $sourceMatches = [string]::Equals(
                        (& $script:IsoMaker_NormalizeDirectoryPath $srcPath),
                        (& $script:IsoMaker_NormalizeDirectoryPath ([string]$script:IsoMaker_analyzedSource)),
                        [StringComparison]::OrdinalIgnoreCase
                    )
                }
            } catch {}

            $requiredBytes = 5GB
            if ($sourceMatches -and [long]$script:IsoMaker_sourceBytes -gt 0) {
                $requiredBytes = [long][math]::Ceiling(([double]$script:IsoMaker_sourceBytes * 1.08) + 256MB)
            }

            $freeGB     = [math]::Round($drive.Free / 1GB, 1)
            $requiredGB = [math]::Round($requiredBytes / 1GB, 1)
            $lblValSpace.Text = Get-AIOString 'isomaker.val_space_fmt' $freeGB $requiredGB
            $lblValSpace.ForeColor = if ($drive.Free -ge $requiredBytes) { $uiGreen } else { [System.Drawing.Color]::Orange }
        } catch {
            $lblValSpace.Text      = Get-AIOString 'isomaker.val_space_err'
            $lblValSpace.ForeColor = [System.Drawing.Color]::Orange
        }
    }

    $script:IsoMaker_AnalyzeSrc = {
        param([string]$srcPath)
        $txtSrc.Text = $srcPath
        # [FIX D2] Nueva carpeta origen -> permitir que DISM auto-complete la etiqueta de nuevo
        $script:IsoMaker_labelUserEdited = $false
        try { $script:IsoMaker_analyzedSource = [System.IO.Path]::GetFullPath($srcPath) } catch { $script:IsoMaker_analyzedSource = $srcPath }
        $script:IsoMaker_detectedArchitecture = $null
        $script:IsoMaker_sourceBytes          = 0L
        $script:IsoMaker_reparsePointCount    = 0
        $btnMake.Enabled = $false
        Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Carpeta origen seleccionada: $srcPath"

        # ------------------------------------------------------------------
        # [FIX E1] Cancelar timers y runspaces de un analisis anterior que
        # pudiera seguir en curso. Sin esto, los timers huerfanos siguen
        # disparandose y acceden a $script:IsoMaker_sizeQueue / $script:IsoMaker_dismQueue
        # despues de que ya fueron nulificados por la segunda llamada,
        # provocando NullReferenceException en el tick ("No se puede llamar
        # a un metodo en una expresion con valor NULL").
        # ------------------------------------------------------------------
        if ($null -ne $script:IsoMaker_sizeTimer) {
            try { $script:IsoMaker_sizeTimer.Stop(); $script:IsoMaker_sizeTimer.Dispose() } catch {}
            $script:IsoMaker_sizeTimer = $null
        }
        if ($null -ne $script:IsoMaker_sizePS) {
            try { $script:IsoMaker_sizePS.Stop(); $script:IsoMaker_sizePS.Dispose() } catch {}
            $script:IsoMaker_sizePS = $null
        }
        if ($null -ne $script:IsoMaker_sizeRS) {
            try { $script:IsoMaker_sizeRS.Close(); $script:IsoMaker_sizeRS.Dispose() } catch {}
            $script:IsoMaker_sizeRS = $null
        }
        $script:IsoMaker_sizeHandle = $null
        $script:IsoMaker_sizeQueue  = $null

        if ($null -ne $script:IsoMaker_dismTimer) {
            try { $script:IsoMaker_dismTimer.Stop(); $script:IsoMaker_dismTimer.Dispose() } catch {}
            $script:IsoMaker_dismTimer = $null
        }
        if ($null -ne $script:IsoMaker_dismPS) {
            try { $script:IsoMaker_dismPS.Stop(); $script:IsoMaker_dismPS.Dispose() } catch {}
            $script:IsoMaker_dismPS = $null
        }
        if ($null -ne $script:IsoMaker_dismRS) {
            try { $script:IsoMaker_dismRS.Close(); $script:IsoMaker_dismRS.Dispose() } catch {}
            $script:IsoMaker_dismRS = $null
        }
        $script:IsoMaker_dismHandle = $null
        $script:IsoMaker_dismQueue  = $null

        # Restaurar btnSrc por si quedara desactivado de un analisis DISM previo interrumpido
        $btnSrc.Enabled = $true

        # Restaurar barra al modo Continuous si quedara atascada en Marquee
        if ($pbMain.Style -eq [System.Windows.Forms.ProgressBarStyle]::Marquee) {
            $pbMain.Style = [System.Windows.Forms.ProgressBarStyle]::Continuous
            $pbMain.Value = 0
        }

        & $script:IsoMaker_UpdateValidation $srcPath
        & $script:IsoMaker_UpdateDiskSpace  $srcPath $txtDst.Text

        $lblValSrcSize.Text      = Get-AIOString 'isomaker.val_src_size_calc'
        $lblValSrcSize.ForeColor = $uiMuted
        $lblValLang.Text         = Get-AIOString 'isomaker.val_lang_detecting'
        $lblValLang.ForeColor    = $uiMuted

        # --- Calculo de Tamaño de la carpeta (async) ---
        $script:IsoMaker_sizeQueue = [System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new()
        $script:IsoMaker_sizeRS    = [runspacefactory]::CreateRunspace()
        $script:IsoMaker_sizeRS.Open()
        $script:IsoMaker_sizeRS.SessionStateProxy.SetVariable('srcPath',   $srcPath)
        $script:IsoMaker_sizeRS.SessionStateProxy.SetVariable('sizeQueue', $script:IsoMaker_sizeQueue)

        $script:IsoMaker_sizePS = [powershell]::Create()
        $script:IsoMaker_sizePS.Runspace = $script:IsoMaker_sizeRS
        [void]$script:IsoMaker_sizePS.AddScript({
            $result = @{ Bytes = 0L; Count = 0; DirCount = 0; ReparsePointCount = 0; Error = $null }
            try {
                # Recorrido unico y en streaming: evita enumerar dos veces el medio y
                # no conserva miles de FileInfo/DirectoryInfo simultaneamente en memoria.
                Get-ChildItem -LiteralPath $srcPath -Recurse -Force -ErrorAction SilentlyContinue |
                    ForEach-Object {
                        if (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                            $result.ReparsePointCount++
                        }
                        if ($_.PSIsContainer) {
                            $result.DirCount++
                        } else {
                            $result.Count++
                            $result.Bytes += [long]$_.Length
                        }
                    }
            } catch {
                $result.Error = $_.Exception.Message
            }
            $sizeQueue.Enqueue($result)
        })
        $script:IsoMaker_sizeHandle = $script:IsoMaker_sizePS.BeginInvoke()

        $script:IsoMaker_sizeTimer          = New-Object System.Windows.Forms.Timer
        $script:IsoMaker_sizeTimer.Interval = 150
        $script:IsoMaker_sizeTimer.Add_Tick({
            if ($null -eq $script:IsoMaker_sizeQueue) { return }
            $res = $null
            if (-not $script:IsoMaker_sizeQueue.TryDequeue([ref]$res)) { return }

            $script:IsoMaker_sizeTimer.Stop()
            $script:IsoMaker_sizeTimer.Dispose()
            $script:IsoMaker_sizeTimer = $null
            try { $script:IsoMaker_sizePS.EndInvoke($script:IsoMaker_sizeHandle) } catch {}
            try { $script:IsoMaker_sizePS.Dispose()                     } catch {}
            try { $script:IsoMaker_sizeRS.Close(); $script:IsoMaker_sizeRS.Dispose() } catch {}
            $script:IsoMaker_sizePS = $null; $script:IsoMaker_sizeRS = $null
            $script:IsoMaker_sizeHandle = $null; $script:IsoMaker_sizeQueue = $null

            if ($null -ne $res.Error) {
                $lblValSrcSize.Text      = Get-AIOString 'isomaker.val_src_size_err'
                $lblValSrcSize.ForeColor = [System.Drawing.Color]::Orange
                Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: No se pudo calcular el Tamaño de la carpeta origen: $($res.Error)"
            } else {
                $bytes = [long]$res.Bytes
                $script:IsoMaker_sourceBytes       = $bytes
                $script:IsoMaker_reparsePointCount = [int]$res.ReparsePointCount
                $strSz = if ($bytes -ge 1GB)  { "$([math]::Round($bytes/1GB, 2)) GB"  }
                         elseif ($bytes -ge 1MB) { "$([math]::Round($bytes/1MB, 1)) MB"  }
                         else   { "$bytes bytes" }
                $color = if ($bytes -ge 8GB) { [System.Drawing.Color]::Orange }  # > 8 GB: probablemente incluye drivers/updates adicionales fuera de lo habitual
                         else                { $uiGreen }
                $lblValSrcSize.Text      = Get-AIOString 'isomaker.val_src_size_fmt' $strSz $res.Count $res.DirCount
                $lblValSrcSize.ForeColor = $color
                Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Tamaño carpeta origen: $strSz ($($res.Count) archivos | $($res.DirCount) directorios) | Reparse points: $($res.ReparsePointCount)."
            }
        })
        $script:IsoMaker_sizeTimer.Start()

        # --- Extraccion de metadatos DISM (async) ---
        $installWim  = Join-Path $srcPath "sources\install.wim"
        $installEsd  = Join-Path $srcPath "sources\install.esd"
        $bootWimMeta = Join-Path $srcPath "sources\boot.wim"
        $swmInfoAnalysis = & $script:IsoMaker_GetSwmSetInfo $srcPath $false
        $targetImage = $null
        $metadataFromBootWim = $false
        if     (Test-Path -LiteralPath $installWim -PathType Leaf) { $targetImage = $installWim }
        elseif (Test-Path -LiteralPath $installEsd -PathType Leaf) { $targetImage = $installEsd }
        elseif ($swmInfoAnalysis.Exists -and $swmInfoAnalysis.Valid -and (Test-Path -LiteralPath $bootWimMeta -PathType Leaf)) {
            # Get-WindowsImage no siempre resuelve conjuntos SWM sin un patron
            # adicional. boot.wim es suficiente para arquitectura; lang.ini
            # conserva prioridad para el idioma de Setup.
            $targetImage = $bootWimMeta
            $metadataFromBootWim = $true
        }

        if ($targetImage) {
            Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Imagen base detectada: $targetImage. Extrayendo metadatos DISM (async)..."
            # [FIX E5] Pasar color explicito (azul claro) en lugar del default Cyan
            & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_analyzing_dism') ($uiCyan)
            $btnSrc.Enabled = $false

            # [F2] Activar modo Marquee mientras DISM trabaja en background,
            # para que el usuario vea actividad visual en lugar de una barra vacia.
            $pbMain.Style                 = [System.Windows.Forms.ProgressBarStyle]::Marquee
            $pbMain.MarqueeAnimationSpeed = 20

            $script:IsoMaker_dismQueue = [System.Collections.Concurrent.ConcurrentQueue[hashtable]]::new()
            $script:IsoMaker_dismRS    = [runspacefactory]::CreateRunspace()
            $script:IsoMaker_dismRS.Open()
            $langIniPath = Join-Path $srcPath "sources\lang.ini"
            $script:IsoMaker_dismRS.SessionStateProxy.SetVariable('targetImage', $targetImage)
            $script:IsoMaker_dismRS.SessionStateProxy.SetVariable('langIniPath', $langIniPath)
            $script:IsoMaker_dismRS.SessionStateProxy.SetVariable('dismQueue',   $script:IsoMaker_dismQueue)

            $script:IsoMaker_dismPS = [powershell]::Create()
            $script:IsoMaker_dismPS.Runspace = $script:IsoMaker_dismRS
            [void]$script:IsoMaker_dismPS.AddScript({
                $result = @{
                    Label              = $null
                    Architecture       = $null
                    DefaultLanguage    = $null
                    LanguageSource     = $null
                    InstalledLanguages = @()
                    Error              = $null
                }
                try {
                    Import-Module Dism -ErrorAction Stop

                    $prefix    = "CCCOMA"
                    $allImages = Get-WindowsImage -ImagePath $targetImage -ErrorAction Stop
                    $allNames  = $allImages.ImageName -join " "

                    if     ($allNames -match "Server")                            { $prefix = "SSS"   }
                    elseif ($allNames -match "Enterprise.*LTSC|LTSC.*Enterprise") { $prefix = "CCCEA" }
                    elseif ($allNames -match "Enterprise")                        { $prefix = "CCCEA" }

                    $detailedImage = Get-WindowsImage -ImagePath $targetImage -Index 1 -ErrorAction Stop

                    $archRaw = [string]$detailedImage.Architecture
                    $archStr = switch -Regex ($archRaw.Trim().ToUpperInvariant()) {
                        '^(0|X86|INTEL)$'       { "X86"; break }
                        '^(9|X64|AMD64)$'       { "X64"; break }
                        '^(12|ARM64|AARCH64)$'  { "ARM64"; break }
                        default                 { "DESCONOCIDA" }
                    }

                    # Idiomas instalados: se conservan para diagnostico, pero ya no se
                    # utiliza automaticamente Languages[0] como si fuera el predeterminado.
                    if ($null -ne $detailedImage.Languages) {
                        $result.InstalledLanguages = @(
                            $detailedImage.Languages |
                                ForEach-Object { $_.ToString().ToUpperInvariant() } |
                                Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
                                Select-Object -Unique
                        )
                    }

                    $langStr    = $null
                    $langSource = $null

                    # 1) lang.ini representa el idioma predeterminado de Windows Setup
                    # y tiene prioridad cuando existe. Esto evita confundir el idioma
                    # interno de boot.wim con el idioma principal del medio.
                    if (-not [string]::IsNullOrWhiteSpace($langIniPath) -and
                        (Test-Path -LiteralPath $langIniPath)) {

                        $currentSection    = ''
                        $explicitDefault   = $null
                        $availableLanguages = New-Object System.Collections.Generic.List[object]
                        $order = 0

                        foreach ($rawLine in (Get-Content -LiteralPath $langIniPath -ErrorAction Stop)) {
                            $line = ($rawLine -split '[;#]', 2)[0].Trim()
                            if ([string]::IsNullOrWhiteSpace($line)) { continue }

                            if ($line -match '^\[(?<section>[^\]]+)\]$') {
                                $currentSection = $matches['section'].Trim()
                                continue
                            }

                            if ($currentSection -ieq 'Default UI Language' -and
                                $line -match '^(?:[^=]+?\s*=\s*)?(?<lang>[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8})+)\s*$') {
                                $explicitDefault = $matches['lang']
                                break
                            }

                            if ($currentSection -ieq 'Available UI Languages' -and
                                $line -match '^\s*(?<lang>[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8})+)\s*=\s*(?<rank>\d+)\s*$') {
                                $availableLanguages.Add([pscustomobject]@{
                                    Language = $matches['lang']
                                    Rank     = [int]$matches['rank']
                                    Order    = $order
                                })
                                $order++
                            }
                        }

                        if (-not [string]::IsNullOrWhiteSpace($explicitDefault)) {
                            $langStr    = $explicitDefault
                            $langSource = 'sources\lang.ini [Default UI Language]'
                        } elseif ($availableLanguages.Count -gt 0) {
                            $preferred = $availableLanguages |
                                Sort-Object -Property @{ Expression = 'Rank'; Descending = $true },
                                                      @{ Expression = 'Order'; Descending = $false } |
                                Select-Object -First 1
                            if ($null -ne $preferred) {
                                $langStr    = [string]$preferred.Language
                                $langSource = 'sources\lang.ini [Available UI Languages]'
                            }
                        }
                    }

                    # 2) Algunas versiones del modulo DISM exponen DefaultLanguage.
                    if ([string]::IsNullOrWhiteSpace($langStr)) {
                        $defaultLanguageProperty = $detailedImage.PSObject.Properties['DefaultLanguage']
                        if ($null -ne $defaultLanguageProperty -and
                            -not [string]::IsNullOrWhiteSpace([string]$defaultLanguageProperty.Value)) {
                            $langStr    = [string]$defaultLanguageProperty.Value
                            $langSource = 'Get-WindowsImage.DefaultLanguage'
                        }
                    }

                    # 3) La propiedad singular Language representa el idioma principal
                    # de la imagen y tiene prioridad sobre la lista Languages.
                    if ([string]::IsNullOrWhiteSpace($langStr)) {
                        $languageProperty = $detailedImage.PSObject.Properties['Language']
                        if ($null -ne $languageProperty -and
                            -not [string]::IsNullOrWhiteSpace([string]$languageProperty.Value)) {
                            $langStr    = [string]$languageProperty.Value
                            $langSource = 'Get-WindowsImage.Language'
                        }
                    }

                    # 4) Ultimo recurso: primer idioma instalado informado por DISM.
                    if ([string]::IsNullOrWhiteSpace($langStr) -and $result.InstalledLanguages.Count -gt 0) {
                        $langStr    = [string]$result.InstalledLanguages[0]
                        $langSource = 'Get-WindowsImage.Languages[0] (respaldo)'
                    }

                    # 5) No inventar EN-US cuando el medio no contiene metadatos.
                    # MULTI comunica de forma honesta que no se pudo identificar un idioma unico.
                    if ([string]::IsNullOrWhiteSpace($langStr)) {
                        $langStr    = 'MULTI'
                        $langSource = 'sin metadatos concluyentes'
                    }

                    $langStr = $langStr.Trim().ToUpperInvariant()
                    $result.Architecture      = $archStr
                    $result.DefaultLanguage   = $langStr
                    $result.LanguageSource    = $langSource
                    $archLabel = if ($archStr -eq 'DESCONOCIDA') { 'UNK' } else { $archStr }
                    $result.Label             = "${prefix}_${archLabel}FRE_${langStr}_DV9"
                } catch {
                    $result.Error = $_.Exception.Message
                }
                $dismQueue.Enqueue($result)
            })
            $script:IsoMaker_dismHandle = $script:IsoMaker_dismPS.BeginInvoke()

            $script:IsoMaker_dismTimer          = New-Object System.Windows.Forms.Timer
            $script:IsoMaker_dismTimer.Interval = 100
            $script:IsoMaker_dismTimer.Add_Tick({
                if ($null -eq $script:IsoMaker_dismQueue) { return }
                $res = $null
                if (-not $script:IsoMaker_dismQueue.TryDequeue([ref]$res)) { return }

                $script:IsoMaker_dismTimer.Stop()
                $script:IsoMaker_dismTimer.Dispose()
                $script:IsoMaker_dismTimer = $null
                try { $script:IsoMaker_dismPS.EndInvoke($script:IsoMaker_dismHandle) } catch {}
                try { $script:IsoMaker_dismPS.Dispose()                     } catch {}
                try { $script:IsoMaker_dismRS.Close(); $script:IsoMaker_dismRS.Dispose() } catch {}
                $script:IsoMaker_dismPS = $null; $script:IsoMaker_dismRS = $null
                $script:IsoMaker_dismHandle = $null; $script:IsoMaker_dismQueue = $null
                $btnSrc.Enabled  = $true
                $btnMake.Enabled = $true

                # [F2] Restaurar barra al modo continuo al terminar el analisis DISM.
                $pbMain.Style = [System.Windows.Forms.ProgressBarStyle]::Continuous
                $pbMain.Value = 0

                if ($null -ne $res.Error) {
                    if (-not $script:IsoMaker_labelUserEdited) {
                        $txtLabel.Text = "WINDOWS_CUSTOM"
                        $script:IsoMaker_labelUserEdited = $false
                    }
                    $lblValLang.Text      = Get-AIOString 'isomaker.val_lang_not_found'
                    $lblValLang.ForeColor = [System.Drawing.Color]::Orange
                    Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: Fallo al extraer metadatos DISM: $($res.Error). Etiqueta por defecto aplicada."
                    & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_dism_err') ([System.Drawing.Color]::Orange)
                } else {
                    $resolvedArchitecture = & $script:IsoMaker_ResolveArchitecture ([string]$res.Architecture) ([string]$script:IsoMaker_analyzedSource)
                    $res.Architecture = $resolvedArchitecture
                    if ($resolvedArchitecture -ne 'DESCONOCIDA' -and $res.Label -match '_UNKFRE_') {
                        $res.Label = $res.Label -replace '_UNKFRE_', "_${resolvedArchitecture}FRE_"
                    }
                    $script:IsoMaker_detectedArchitecture = [string]$resolvedArchitecture
                    $archDisplay = if ($resolvedArchitecture -eq 'DESCONOCIDA') { Get-AIOString 'isomaker.arch_unknown' } else { $resolvedArchitecture }
                    $lblValLang.Text = Get-AIOString 'isomaker.val_lang_fmt' $res.DefaultLanguage $archDisplay
                    $lblValLang.ForeColor = if ($res.DefaultLanguage -eq 'MULTI') {
                        [System.Drawing.Color]::Orange
                    } else {
                        $uiGreen
                    }
                    Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Arquitectura: $resolvedArchitecture | Idioma predeterminado: $($res.DefaultLanguage) | Fuente: $($res.LanguageSource) | Instalados: $($res.InstalledLanguages -join ', ')."

                    if (-not $script:IsoMaker_labelUserEdited) {
                        $txtLabel.Text          = $res.Label
                        $script:IsoMaker_labelUserEdited = $false   # reset: fue escritura automatica, no del usuario
                        Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Etiqueta generada dinamicamente: $($txtLabel.Text)"
                        & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_dism_ok' $res.DefaultLanguage $txtLabel.Text) ($uiGreen)
                    } else {
                        Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Etiqueta DISM ignorada (usuario edito manualmente): '$($txtLabel.Text)'."
                        & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_dism_custom_lbl' $res.DefaultLanguage) ([System.Drawing.Color]::FromArgb(255, 200, 40))
                    }
                }
            })
            $script:IsoMaker_dismTimer.Start()

        } else {
            $btnMake.Enabled        = $true
            $txtLabel.Text          = "WINDOWS_CUSTOM"
            $script:IsoMaker_labelUserEdited = $false
            $lblValLang.Text        = Get-AIOString 'isomaker.val_lang_na'
            $lblValLang.ForeColor   = [System.Drawing.Color]::Orange
            Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: No se detecto una imagen de metadatos compatible (install.wim/esd o boot.wim para SWM). Aplicando etiqueta base."
            & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_dism_no_img') ([System.Drawing.Color]::Orange)
        }
    }

    # ------------------------------------------------------------------
    # Inyeccion de autounattend.xml
    # ------------------------------------------------------------------
    # Conserva una copia temporal cuando autounattend.xml ya existe y elimina
    # solamente el archivo nuevo cuando fue agregado por ISO Maker.
    $script:IsoMaker_InitializeInjectionState = {
        & $script:IsoMaker_CleanupInjectedFiles
        $script:IsoMaker_injectedFiles      = [System.Collections.Generic.List[string]]::new()
        $script:IsoMaker_injectionBackups   = [System.Collections.Generic.List[object]]::new()
        $script:IsoMaker_injectionBackupRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("IsoMaker_Backup_" + [guid]::NewGuid().ToString('N'))
        New-Item -Path $script:IsoMaker_injectionBackupRoot -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    $script:IsoMaker_PrepareInjectionTarget = {
        param([Parameter(Mandatory=$true)][string]$TargetPath)

        if (Test-Path -LiteralPath $TargetPath -PathType Container) {
            throw (Get-AIOString 'errors.e523' -FormatArgs @($TargetPath))
        }

        if (Test-Path -LiteralPath $TargetPath -PathType Leaf) {
            $alreadyBackedUp = $false
            foreach ($entry in $script:IsoMaker_injectionBackups) {
                if ([string]::Equals($entry.Original, $TargetPath, [StringComparison]::OrdinalIgnoreCase)) {
                    $alreadyBackedUp = $true
                    break
                }
            }
            if (-not $alreadyBackedUp) {
                $backupPath = Join-Path $script:IsoMaker_injectionBackupRoot ([guid]::NewGuid().ToString('N'))
                Copy-Item -LiteralPath $TargetPath -Destination $backupPath -Force -ErrorAction Stop
                $script:IsoMaker_injectionBackups.Add([pscustomobject]@{
                    Original = $TargetPath
                    Backup   = $backupPath
                })
            }
        } else {
            if (-not $script:IsoMaker_injectedFiles.Contains($TargetPath)) {
                $script:IsoMaker_injectedFiles.Add($TargetPath)
            }
        }
    }


    $script:IsoMaker_CleanupInjectedFiles = {
        # BootOrder se crea fuera de la fuente y debe retirarse en exito, error,
        # cancelacion o cierre forzado.
        & $script:IsoMaker_RemoveBootOrderFile

        # Primero eliminar archivos y carpetas creados por ISO Maker, de mayor a menor profundidad.
        if ($null -ne $script:IsoMaker_injectedFiles) {
            $paths = $script:IsoMaker_injectedFiles |
                Select-Object -Unique |
                Sort-Object { $_.Split([IO.Path]::DirectorySeparatorChar).Count } -Descending

            foreach ($path in $paths) {
                try {
                    if (Test-Path -LiteralPath $path -PathType Leaf) {
                        Remove-Item -LiteralPath $path -Force -ErrorAction Stop
                    } elseif (Test-Path -LiteralPath $path -PathType Container) {
                        if (-not (Get-ChildItem -LiteralPath $path -Force -ErrorAction SilentlyContinue)) {
                            Remove-Item -LiteralPath $path -Force -ErrorAction Stop
                        }
                    }
                } catch {
                    Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: No se pudo eliminar el elemento temporal '$path': $($_.Exception.Message)"
                }
            }
        }

        # Despues restaurar exactamente los archivos que ya existian antes de la inyeccion.
        if ($null -ne $script:IsoMaker_injectionBackups) {
            foreach ($entry in $script:IsoMaker_injectionBackups) {
                try {
                    $parent = Split-Path -Parent $entry.Original
                    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
                        New-Item -Path $parent -ItemType Directory -Force | Out-Null
                    }
                    Copy-Item -LiteralPath $entry.Backup -Destination $entry.Original -Force -ErrorAction Stop
                } catch {
                    Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: No se pudo restaurar '$($entry.Original)': $($_.Exception.Message)"
                }
            }
        }

        if ($script:IsoMaker_injectionBackupRoot -and (Test-Path -LiteralPath $script:IsoMaker_injectionBackupRoot)) {
            try { Remove-Item -LiteralPath $script:IsoMaker_injectionBackupRoot -Recurse -Force -ErrorAction Stop } catch {}
        }

        $script:IsoMaker_injectedFiles       = $null
        $script:IsoMaker_injectionBackups    = $null
        $script:IsoMaker_injectionBackupRoot = $null
    }

    # ------------------------------------------------------------------
    # 5. Eventos de controles
    # ------------------------------------------------------------------

    $txtSrc.Add_TextChanged({ & $script:IsoMaker_UpdateValidation $txtSrc.Text; & $script:IsoMaker_UpdateDiskSpace $txtSrc.Text $txtDst.Text })

    # [FIX F5] TextChanged solo realiza comprobaciones rápidas. Al abandonar el
    # campo, analizar también rutas escritas o pegadas para actualizar tamaño,
    # idioma y arquitectura, sin repetir el análisis de la misma ruta.
    $txtSrc.Add_Leave({
        $typedSource = ([string]$txtSrc.Text).Trim()
        if ([string]::IsNullOrWhiteSpace($typedSource)) { return }

        # Aceptar rutas copiadas con comillas externas.
        if ($typedSource.Length -ge 2 -and
            $typedSource.StartsWith('"') -and $typedSource.EndsWith('"')) {
            $typedSource = $typedSource.Substring(1, $typedSource.Length - 2).Trim()
        }
        if ([string]::IsNullOrWhiteSpace($typedSource)) { return }

        try {
            $sourceItem = Get-Item -LiteralPath $typedSource -Force -ErrorAction Stop
            if (-not $sourceItem.PSIsContainer) { return }
            $fullPath = [System.IO.Path]::GetFullPath([string]$sourceItem.FullName)
        } catch {
            return
        }

        # Canonicalizar el contenido para que el preflight reciba una ruta limpia.
        if (-not [string]::Equals($txtSrc.Text, $fullPath, [StringComparison]::OrdinalIgnoreCase)) {
            $txtSrc.Text = $fullPath
        }

        $normalizedTyped = $fullPath.TrimEnd([char[]]@('\','/'))
        $normalizedAnalyzed = ''
        if (-not [string]::IsNullOrWhiteSpace([string]$script:IsoMaker_analyzedSource)) {
            try {
                $normalizedAnalyzed = ([System.IO.Path]::GetFullPath([string]$script:IsoMaker_analyzedSource)).TrimEnd([char[]]@('\','/'))
            } catch {
                $normalizedAnalyzed = ([string]$script:IsoMaker_analyzedSource).TrimEnd([char[]]@('\','/'))
            }
        }

        if ([string]::Equals($normalizedTyped, $normalizedAnalyzed, [StringComparison]::OrdinalIgnoreCase)) {
            return
        }

        & $script:IsoMaker_AnalyzeSrc $fullPath
    })
    $txtDst.Add_TextChanged({ & $script:IsoMaker_UpdateDiskSpace $txtSrc.Text $txtDst.Text })


    # [FIX D2] Rastrear si el usuario ha editado manualmente la etiqueta, para que el resultado
    # del analisis DISM asincronico no sobreescriba un valor introducido intencionalmente.
    $script:IsoMaker_labelUserEdited = $false

    # [F3] Validacion en tiempo real de la etiqueta de volumen.
    # ISO 9660 / UDF solo admiten A-Z, 0-9, guion y guion_bajo, maximo 32 chars.
    # [FIX E3] Se fuerza uppercase en el handler para que la conversion posterior de
    # la sanitizacion (ToUpper) no sorprenda al usuario. La posicion del cursor se
    # preserva para que escribir en mitad del texto siga funcionando con naturalidad.
    $txtLabel.Add_TextChanged({
        $pos = $txtLabel.SelectionStart
        $up  = $txtLabel.Text.ToUpper()
        if ($txtLabel.Text -cne $up) {
            $txtLabel.Text           = $up
            $txtLabel.SelectionStart = [Math]::Min($pos, $up.Length)
        }
        $script:IsoMaker_labelUserEdited = $true
        $raw     = $txtLabel.Text
        $invalid = $raw -match '[^A-Z0-9_\-]'
        $tooLong = $raw.Length -gt 32
        if ($invalid -or $tooLong) {
            $txtLabel.BackColor = [System.Drawing.Color]::FromArgb(60, 20, 20)
            $txtLabel.ForeColor = [System.Drawing.Color]::Tomato
        } else {
            $txtLabel.BackColor = [System.Drawing.Color]::White
            $txtLabel.ForeColor = [System.Drawing.Color]::Black
        }
    })

    $btnSrc.Add_Click({
        $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'Folder' -Description (Get-AIOString 'isomaker.fbd_desc') -Owner $form
        if ($dlgRes.Accepted -and $dlgRes.Path) { & $script:IsoMaker_AnalyzeSrc $dlgRes.Path }
    })

    $btnDst.Add_Click({
        $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'SaveFile' -Filter (Get-AIOString 'isomaker.iso_filter') -Owner $form
        if ($dlgRes.Accepted -and $dlgRes.Path) {
            $txtDst.Text = $dlgRes.Path
            Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Archivo de destino configurado: $($txtDst.Text)"
            & $script:IsoMaker_UpdateDiskSpace $txtSrc.Text $txtDst.Text
        }
    })

    $btnUnattend.Add_Click({
        $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'OpenFile' -Filter (Get-AIOString 'isomaker.xml_filter') -Owner $form
        if ($dlgRes.Accepted -and $dlgRes.Path) {
            $txtUnattend.Text = $dlgRes.Path
            Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Archivo Unattend.xml configurado: $($txtUnattend.Text)"
        }
    })

    $lnkWeb.Add_Click({
        $lnkWeb.LinkVisited = $true   # [FIX C6] Actualizar estado visual del enlace
        Start-Process "https://schneegans.de/windows/unattend-generator/"
    })

    # [F5] Tooltips en controles clave (consolidadas en la instancia unica $uiToolTip).
    $uiToolTip.SetToolTip($txtSrc,      (Get-AIOString 'tips.iso.txtSrc'))
    $uiToolTip.SetToolTip($btnSrc,      (Get-AIOString 'tips.iso.btnSrc'))
    $uiToolTip.SetToolTip($txtDst,      (Get-AIOString 'tips.iso.txtDst'))
    $uiToolTip.SetToolTip($btnDst,      (Get-AIOString 'tips.iso.btnDst'))
    $uiToolTip.SetToolTip($txtLabel,    (Get-AIOString 'tips.iso.txtLabel'))
    $uiToolTip.SetToolTip($lblValLang,  (Get-AIOString 'tips.iso.lblValLang'))
    $uiToolTip.SetToolTip($txtUnattend, (Get-AIOString 'tips.iso.txtUnattend'))
    $uiToolTip.SetToolTip($btnUnattend, (Get-AIOString 'tips.iso.btnUnattend'))
    $uiToolTip.SetToolTip($lnkWeb,      (Get-AIOString 'tips.iso.lnkWeb'))
    $uiToolTip.SetToolTip($btnExportLog,(Get-AIOString 'tips.iso.btnExportLog'))
    $uiToolTip.SetToolTip($btnMake,     (Get-AIOString 'tips.iso.btnMake'))
    $uiToolTip.SetToolTip($btnCancel,   (Get-AIOString 'tips.iso.btnCancel'))

    # ------------------------------------------------------------------
    # [F1] Boton Cancelar
    # Cancela el proceso oscdimg en curso, limpia todos los recursos y
    # restaura la UI al estado de reposo sin necesidad de cerrar el form.
    # ------------------------------------------------------------------
    $btnCancel.Add_Click({
        if ($null -eq $script:IsoMaker_isoProc -or $script:IsoMaker_isoProc.HasExited) { return }

        # Pausar timers antes del dialogo modal para evitar re-entrancia de DoEvents/WinForms.
        $pollWasEnabled = ($null -ne $script:IsoMaker_pollTimer -and $script:IsoMaker_pollTimer.Enabled)
        $hashWasEnabled = ($null -ne $script:IsoMaker_hashTimer -and $script:IsoMaker_hashTimer.Enabled)
        if ($pollWasEnabled) { try { $script:IsoMaker_pollTimer.Stop() } catch {} }
        if ($hashWasEnabled) { try { $script:IsoMaker_hashTimer.Stop() } catch {} }

        $res = [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOString 'isomaker.cancel_confirm_body'),
            (Get-AIOString 'isomaker.cancel_confirm_title'),
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        )
        if ($res -eq 'No') {
            if ($pollWasEnabled -and $null -ne $script:IsoMaker_pollTimer) { try { $script:IsoMaker_pollTimer.Start() } catch {} }
            if ($hashWasEnabled -and $null -ne $script:IsoMaker_hashTimer) { try { $script:IsoMaker_hashTimer.Start() } catch {} }
            return
        }

        # Re-comprobar si build/hash ya terminaron completamente mientras el dialogo estaba abierto.
        $buildAlreadyFinished = ($null -eq $script:IsoMaker_pollTimer) -and
                                ($null -eq $script:IsoMaker_hashTimer) -and
                                ($null -eq $script:IsoMaker_hashPS) -and
                                ($null -eq $script:IsoMaker_hashRS) -and
                                ($null -eq $script:IsoMaker_hashHandle) -and
                                ($null -eq $script:IsoMaker_isoProc -or $script:IsoMaker_isoProc.HasExited)
        if ($buildAlreadyFinished) { return }

        Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: Compilacion cancelada por el usuario desde el boton Cancelar."

        # Detener timer de progreso y liberar wait handle
        if ($null -ne $script:IsoMaker_pollTimer) {
            try { $script:IsoMaker_pollTimer.Stop(); $script:IsoMaker_pollTimer.Dispose() } catch {}
            $script:IsoMaker_pollTimer = $null
        }
        if ($null -ne $script:IsoMaker_buildDone) {
            try { $script:IsoMaker_buildDone.Dispose() } catch {}
            $script:IsoMaker_buildDone = $null
        }

        # Si el calculo SHA-256 ya estaba activo o alcanzo a iniciarse, detener y liberar su runspace
        # antes de eliminar la ISO parcial o restaurar respaldos.
        if ($null -ne $script:IsoMaker_hashTimer) {
            try { $script:IsoMaker_hashTimer.Stop(); $script:IsoMaker_hashTimer.Dispose() } catch {}
            $script:IsoMaker_hashTimer = $null
        }
        if ($null -ne $script:IsoMaker_hashPS) {
            try { $script:IsoMaker_hashPS.Stop(); $script:IsoMaker_hashPS.Dispose() } catch {}
            $script:IsoMaker_hashPS = $null
        }
        if ($null -ne $script:IsoMaker_hashRS) {
            try { $script:IsoMaker_hashRS.Close(); $script:IsoMaker_hashRS.Dispose() } catch {}
            $script:IsoMaker_hashRS = $null
        }
        $script:IsoMaker_hashHandle = $null

        # Terminar oscdimg, esperar callbacks y conservar el log parcial antes
        # de descartar las colas. Esto evita exportar accidentalmente un log viejo.
        & $script:IsoMaker_DisposeIsoProcess $true
        [void](& $script:IsoMaker_CaptureInterruptedBuildLog (Get-AIOString 'isomaker.build_cancelled_by_user') 'ISO_Build_CANCELLED')
        $script:IsoMaker_outQueue = $null
        $script:IsoMaker_errQueue = $null

        # Limpiar archivos inyectados y restaurar una ISO anterior, si existia.
        & $script:IsoMaker_CleanupInjectedFiles
        [void](& $script:IsoMaker_FinalizeIsoOutput $false)

        # Actualizar HUD
        & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_cancelled') ([System.Drawing.Color]::Orange)
        $pbMain.Value         = 0
        $lblPercent.Text      = Get-AIOString 'isomaker.pct_cancelled'
        $lblPercent.ForeColor = [System.Drawing.Color]::Orange
        $btnExportLog.Enabled = -not [string]::IsNullOrWhiteSpace($script:IsoMaker_lastBuildLog)

        Write-IsoMakerLog -LogLevel ACTION -Message "ISO_Maker: Recursos liberados correctamente tras la cancelacion. Listo para nueva compilacion."
        & $script:IsoMaker_RestoreCompileUI
    })

    # ------------------------------------------------------------------
    # 6. Logica principal — CREAR ISO BOOTEABLE
    # ------------------------------------------------------------------
    $btnMake.Add_Click({
        $src        = $txtSrc.Text
        $script:IsoMaker_iso = $txtDst.Text
        $xmlPath    = $txtUnattend.Text
        $iso        = $script:IsoMaker_iso

        if (-not $src -or -not $iso) {
            Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: El usuario intento compilar sin definir rutas de origen o destino."
            [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'isomaker.err_missing_paths'), (Get-AIOString 'common.error_title'), 'OK', 'Error')
            return
        }

        if (-not (Test-Path -LiteralPath $src -PathType Container)) {
            Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: La carpeta origen no existe: $src"
            [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'isomaker.err_src_missing'), (Get-AIOString 'common.error_title'), 'OK', 'Error')
            return
        }

        try {
            $src = [System.IO.Path]::GetFullPath($src)
            $iso = [System.IO.Path]::GetFullPath($iso)
            if ([System.IO.Path]::GetExtension($iso) -ine '.iso') {
                $iso = [System.IO.Path]::ChangeExtension($iso, '.iso')
            }
            $script:IsoMaker_iso = $iso
            $txtDst.Text = $iso
            $replaceExistingIso = $false

            $srcCompare = $src.TrimEnd([char[]]@('\','/'))
            $srcPrefix  = $srcCompare + [System.IO.Path]::DirectorySeparatorChar
            if ($iso.StartsWith($srcPrefix, [StringComparison]::OrdinalIgnoreCase)) {
                throw (Get-AIOString 'errors.e093')
            }

            $dstParent = Split-Path -Parent $iso
            if ([string]::IsNullOrWhiteSpace($dstParent)) {
                throw (Get-AIOString 'errors.e485')
            }
            if (-not (Test-Path -LiteralPath $dstParent)) {
                New-Item -Path $dstParent -ItemType Directory -Force -ErrorAction Stop | Out-Null
            }

            if (Test-Path -LiteralPath $iso) {
                $overwrite = [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'isomaker.replace_iso_body' $iso),
                    (Get-AIOString 'isomaker.replace_iso_title'),
                    [System.Windows.Forms.MessageBoxButtons]::YesNo,
                    [System.Windows.Forms.MessageBoxIcon]::Question
                )
                if ($overwrite -eq [System.Windows.Forms.DialogResult]::No) { return }
                $replaceExistingIso = $true
            }
        } catch {
            Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: Ruta de origen/destino no valida: $($_.Exception.Message)"
            [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, (Get-AIOString 'isomaker.err_invalid_path_title'), 'OK', 'Error') | Out-Null
            return
        }

        # Resolver imagenes El Torito disponibles. Se acepta BIOS-only,
        # UEFI-only o arranque dual. ARM64 se fuerza a UEFI-only.
        $biosBoot          = Join-Path $src "boot\etfsboot.com"
        $uefiBootStandard  = Join-Path $src "efi\microsoft\boot\efisys.bin"
        $uefiBootNoPrompt  = Join-Path $src "efi\microsoft\boot\efisys_noprompt.bin"

        $biosDisponible = (Test-Path -LiteralPath $biosBoot -PathType Leaf) -and
                          ((Get-Item -LiteralPath $biosBoot -ErrorAction SilentlyContinue).Length -gt 0)
        $uefiStandardDisponible = (Test-Path -LiteralPath $uefiBootStandard -PathType Leaf) -and
                                  ((Get-Item -LiteralPath $uefiBootStandard -ErrorAction SilentlyContinue).Length -gt 0)
        $uefiNoPromptDisponible = (Test-Path -LiteralPath $uefiBootNoPrompt -PathType Leaf) -and
                                  ((Get-Item -LiteralPath $uefiBootNoPrompt -ErrorAction SilentlyContinue).Length -gt 0)

        # Mantener efisys.bin como predeterminado para evitar ciclos de arranque
        # automatico despues del primer reinicio. noprompt se usa como respaldo.
        $uefiBoot = if ($uefiStandardDisponible) { $uefiBootStandard }
                    elseif ($uefiNoPromptDisponible) { $uefiBootNoPrompt }
                    else { $null }
        $uefiDisponible = -not [string]::IsNullOrWhiteSpace($uefiBoot)

        $sourceMatchesAnalysis = $false
        try {
            $sourceMatchesAnalysis = [string]::Equals(
                (& $script:IsoMaker_NormalizeDirectoryPath $src),
                (& $script:IsoMaker_NormalizeDirectoryPath ([string]$script:IsoMaker_analyzedSource)),
                [StringComparison]::OrdinalIgnoreCase
            )
        } catch {}

        $detectedArch = if ($sourceMatchesAnalysis) { [string]$script:IsoMaker_detectedArchitecture } else { $null }
        $detectedArch = & $script:IsoMaker_ResolveArchitecture $detectedArch $src
        if ($detectedArch -eq 'DESCONOCIDA') {
            & Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: No fue posible determinar con certeza la arquitectura. No se asumira X64."
        }

        # Revalidacion sincronica: el preflight nunca confia ciegamente en un
        # analisis anterior. La huella completa detecta archivos agregados, eliminados
        # o modificados incluso si el usuario no abandono el campo de ruta.
        try {
            & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_revalidating') ($uiCyan)
            $currentSnapshot = & $script:IsoMaker_GetSourceSnapshot $src
            $normalizedSrc   = & $script:IsoMaker_NormalizeDirectoryPath $src
            $previousSnapshot = $script:IsoMaker_sourceSnapshot
            $hasDeepFingerprint = ($null -ne $previousSnapshot) -and
                                  ($null -ne $previousSnapshot.PSObject.Properties['MetadataFingerprint']) -and
                                  (-not [string]::IsNullOrWhiteSpace([string]$previousSnapshot.MetadataFingerprint))
            $snapshotChanged = (-not $sourceMatchesAnalysis) -or
                               (-not $hasDeepFingerprint) -or
                               ($previousSnapshot.FullFingerprint -ne $currentSnapshot.FullFingerprint)
            # Sincronizar siempre analyzedSource, sourceBytes y reparsePointCount con el preflight
            # para que UpdateDiskSpace y la advertencia de reparse-points funcionen aunque la ruta
            # se haya pegado directamente sin pasar por AnalyzeSrc.
            $script:IsoMaker_analyzedSource    = $normalizedSrc
            $script:IsoMaker_sourceBytes       = [long]$currentSnapshot.Bytes
            $script:IsoMaker_reparsePointCount = [int]$currentSnapshot.ReparsePointCount
            $sourceMatchesAnalysis = $true
            if ($snapshotChanged) {
                $quickChanged = ($null -eq $previousSnapshot) -or
                                ($previousSnapshot.QuickFingerprint -ne $currentSnapshot.QuickFingerprint)
                if ($hasDeepFingerprint) {
                    & Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: La fuente cambio desde el ultimo preflight; se actualizaron tamano, conteos y puntos de reanalisis."
                } else {
                    & Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Huella profunda inicial completada durante preflight."
                }
                $script:IsoMaker_sourceSnapshot = $currentSnapshot
                $detectedArch = if ($quickChanged) {
                    & $script:IsoMaker_ResolveArchitecture $null $src
                } else {
                    & $script:IsoMaker_ResolveArchitecture $detectedArch $src
                }
                $script:IsoMaker_detectedArchitecture = $detectedArch
                & $script:IsoMaker_UpdateValidation $src
                & $script:IsoMaker_UpdateDiskSpace $src $iso
            } else {
                & Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Huella profunda de la fuente sin cambios desde el ultimo preflight."
            }
            $currentSourceBytes = [long]$currentSnapshot.Bytes
        } catch {
            & Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: No se pudo revalidar la fuente durante preflight: $($_.Exception.Message)"
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'isomaker.preflight_err_body' $_.Exception.Message),
                (Get-AIOString 'isomaker.preflight_err_title'), 'OK', 'Error'
            ) | Out-Null
            return
        }

        $bootProfile = $null
        if ($detectedArch -eq 'ARM64') {
            if (-not $uefiDisponible) {
                Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: Fuente ARM64 sin efisys.bin ni efisys_noprompt.bin; no es posible crear una ISO arrancable."
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'isomaker.arm64_no_uefi_body'),
                    (Get-AIOString 'isomaker.arm64_no_uefi_title'),
                    'OK',
                    'Error'
                ) | Out-Null
                return
            }
            $bootProfile = 'UEFI'
        } elseif ($biosDisponible -and $uefiDisponible) {
            $bootProfile = 'DUAL'
        } elseif ($biosDisponible) {
            $bootProfile = 'BIOS'
        } elseif ($uefiDisponible) {
            $bootProfile = 'UEFI'
        } else {
            Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: No se encontro ninguna imagen El Torito valida para BIOS o UEFI."
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'isomaker.no_boot_img_body'),
                (Get-AIOString 'isomaker.no_boot_img_title'),
                'OK',
                'Error'
            ) | Out-Null
            return
        }

        if ($detectedArch -eq 'DESCONOCIDA') {
            $unknownChoice = [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'isomaker.unknown_arch_body' $bootProfile),
                (Get-AIOString 'isomaker.unknown_arch_title'),
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            )
            if ($unknownChoice -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        }

        if ($bootProfile -eq 'BIOS') {
            $confirmBoot = [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'isomaker.bios_only_body'),
                (Get-AIOString 'isomaker.bios_only_title'),
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            )
            if ($confirmBoot -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        } elseif ($bootProfile -eq 'UEFI' -and $detectedArch -ne 'ARM64') {
            $confirmBoot = [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'isomaker.uefi_only_body'),
                (Get-AIOString 'isomaker.uefi_only_title'),
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            )
            if ($confirmBoot -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        }

        if ($uefiNoPromptDisponible -and -not $uefiStandardDisponible) {
            Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: Se usara efisys_noprompt.bin porque efisys.bin no esta disponible. El arranque UEFI sera automatico."
        }
        Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Perfil de arranque resuelto: $bootProfile | Arquitectura: $detectedArch | BIOS: $biosDisponible | UEFI: $uefiDisponible | Imagen UEFI: $uefiBoot"

        # -r solo se activa con consentimiento explicito. Resolver junctions o
        # enlaces simbolicos puede incorporar archivos ubicados fuera de la fuente.
        $resolveReparsePoints = $false
        if ($sourceMatchesAnalysis -and [int]$script:IsoMaker_reparsePointCount -gt 0) {
            $linkChoice = [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'isomaker.reparse_body' $script:IsoMaker_reparsePointCount),
                (Get-AIOString 'isomaker.reparse_title'),
                [System.Windows.Forms.MessageBoxButtons]::YesNoCancel,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            )
            if ($linkChoice -eq [System.Windows.Forms.DialogResult]::Cancel) { return }
            $resolveReparsePoints = ($linkChoice -eq [System.Windows.Forms.DialogResult]::Yes)
            Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Enlaces detectados: $($script:IsoMaker_reparsePointCount) | Resolver con -r: $resolveReparsePoints"
        }

        $bootWim = Join-Path $src "sources\boot.wim"
        if (-not (Test-Path -LiteralPath $bootWim -PathType Leaf) -or
            ((Get-Item -LiteralPath $bootWim -ErrorAction SilentlyContinue).Length -le 0)) {
            Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: Falta sources\boot.wim o el archivo está vacío; la fuente no puede iniciar Windows Setup/WinPE."
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'isomaker.bootwim_missing_body'),
                (Get-AIOString 'isomaker.bootwim_missing_title'),
                'OK',
                'Error'
            ) | Out-Null
            return
        }

        $srcWim = Join-Path $src "sources\install.wim"
        $srcEsd = Join-Path $src "sources\install.esd"
        $swmInfoPreflight = & $script:IsoMaker_GetSwmSetInfo $src $true
        if ($swmInfoPreflight.Exists -and -not $swmInfoPreflight.Valid) {
            & Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: Conjunto SWM no valido: $($swmInfoPreflight.Errors -join ' | ')"
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'isomaker.swm_invalid_body' ($swmInfoPreflight.Errors -join "`n")),
                (Get-AIOString 'isomaker.swm_invalid_title'), 'OK', 'Error'
            ) | Out-Null
            return
        }
        $hasInstallImage = (Test-Path -LiteralPath $srcWim -PathType Leaf) -or
                           (Test-Path -LiteralPath $srcEsd -PathType Leaf) -or
                           ($swmInfoPreflight.Exists -and $swmInfoPreflight.Valid)
        if (-not $hasInstallImage) {
            & Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: No se encontro sources\install.wim, install.esd ni un conjunto SWM valido."
            $resWim = [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'isomaker.no_install_img_body'),
                (Get-AIOString 'isomaker.no_install_img_title'),
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            )
            if ($resWim -eq 'No') { return }
            & Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Usuario acepto continuar sin imagen de instalacion."
        } elseif ($swmInfoPreflight.Exists) {
            & Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: $($swmInfoPreflight.Summary) | Tamano: $($swmInfoPreflight.TotalBytes) bytes."
        }
        $script:IsoMaker_requireInstallImage = [bool]$hasInstallImage

        try {
            $dstQ = Split-Path -Qualifier $iso -ErrorAction SilentlyContinue
            if ($dstQ) {
                $drive = Get-PSDrive -Name $dstQ.TrimEnd(':') -ErrorAction SilentlyContinue
                if ($drive) {
                    $requiredBytes = 5GB
                    if ([long]$currentSourceBytes -gt 0) {
                        $requiredBytes = [long][math]::Ceiling(([double]$currentSourceBytes * 1.08) + 256MB)
                    }
                    $driveFormat = $null
                    try {
                        $driveRoot = [System.IO.Path]::GetPathRoot($iso)
                        if (-not [string]::IsNullOrWhiteSpace($driveRoot)) {
                            $driveInfo   = New-Object System.IO.DriveInfo($driveRoot)
                            $driveFormat = $driveInfo.DriveFormat
                        }
                    } catch {}

                    if ($driveFormat -eq 'FAT32' -and [long]$currentSourceBytes -ge 4GB) {
                        Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: El destino usa FAT32 y la ISO estimada supera el limite de 4 GB por archivo."
                        [System.Windows.Forms.MessageBox]::Show(
                            (Get-AIOString 'isomaker.fat32_body'),
                            (Get-AIOString 'isomaker.fat32_title'),
                            'OK',
                            'Error'
                        ) | Out-Null
                        return
                    }
                    if (-not [string]::IsNullOrWhiteSpace($driveFormat)) {
                        Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Sistema de archivos del destino: $driveFormat."
                    }

                    if ($drive.Free -lt $requiredBytes) {
                        $freeGB     = [math]::Round($drive.Free / 1GB, 1)
                        $requiredGB = [math]::Round($requiredBytes / 1GB, 1)
                        $proceed = [System.Windows.Forms.MessageBox]::Show(
                            (Get-AIOString 'isomaker.low_space_body' $freeGB $requiredGB),
                            (Get-AIOString 'isomaker.low_space_title'),
                            [System.Windows.Forms.MessageBoxButtons]::YesNo,
                            [System.Windows.Forms.MessageBoxIcon]::Warning
                        )
                        if ($proceed -eq [System.Windows.Forms.DialogResult]::No) {
                            Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: El usuario cancelo la compilacion por espacio insuficiente ($freeGB GB libres; $requiredGB GB estimados)."
                            return
                        }
                        Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Usuario acepto continuar con espacio limitado ($freeGB GB libres; $requiredGB GB estimados)."
                    }
                }
            }
        } catch {
            Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: No se pudo validar el espacio del destino: $($_.Exception.Message)"
        }

        $btnOpenFolder.Visible = $false
        $lblHashInfo.Text      = ""
        $lblHashInfo.ForeColor = $uiGreen

        try {
            & $script:IsoMaker_InitializeInjectionState
        } catch {
            Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: No se pudo preparar el respaldo temporal de inyeccion: $($_.Exception.Message)"
            [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'isomaker.err_prep_inject' $_.Exception.Message), (Get-AIOString 'common.error_title'), 'OK', 'Error') | Out-Null
            return
        }

        if (-not [string]::IsNullOrWhiteSpace($xmlPath)) {
            if (-not (Test-Path -LiteralPath $xmlPath -PathType Leaf)) {
                [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'isomaker.err_xml_missing' $xmlPath), (Get-AIOString 'isomaker.err_file_not_found_title'), 'OK', 'Error') | Out-Null
                & $script:IsoMaker_CleanupInjectedFiles
                return
            }
            try {
                [xml]$unattendDocument = Get-Content -LiteralPath $xmlPath -Raw -ErrorAction Stop
                if ($null -eq $unattendDocument.DocumentElement -or
                    $unattendDocument.DocumentElement.LocalName -ine 'unattend') {
                    throw (Get-AIOString 'errors.e124')
                }
            } catch {
                Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: autounattend.xml no es valido: $($_.Exception.Message)"
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'isomaker.invalid_xml_body' $_.Exception.Message),
                    (Get-AIOString 'isomaker.invalid_xml_title'),
                    'OK',
                    'Error'
                ) | Out-Null
                & $script:IsoMaker_CleanupInjectedFiles
                return
            }

            Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Archivo Unattend.xml valido detectado. Inyectando en la raiz de la ISO."
            try {
                $xmlDest = Join-Path $src "autounattend.xml"
                $xmlFullPath  = [System.IO.Path]::GetFullPath($xmlPath)
                $destFullPath = [System.IO.Path]::GetFullPath($xmlDest)
                if ([string]::Equals($xmlFullPath, $destFullPath, [StringComparison]::OrdinalIgnoreCase)) {
                    Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: El autounattend.xml seleccionado ya se encuentra en la raiz del medio; no se requiere copiarlo."
                } else {
                    & $script:IsoMaker_PrepareInjectionTarget $xmlDest
                    Copy-Item -LiteralPath $xmlPath -Destination $xmlDest -Force -ErrorAction Stop
                    Write-IsoMakerLog -LogLevel ACTION -Message "ISO_Maker: autounattend.xml inyectado correctamente en: $xmlDest"
                }
            } catch {
                Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: Fallo al copiar el archivo XML a la raiz - $($_.Exception.Message)"
                [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'isomaker.err_copy_xml' $_.Exception.Message), (Get-AIOString 'common.error_title'), 'OK', 'Error') | Out-Null
                & $script:IsoMaker_CleanupInjectedFiles
                return
            }
        }

        # Ajustar el tamano efectivo despues de inyectar archivos opcionales.
        # Esto evita omitir BootOrder cuando autounattend/MRP hacen que la fuente
        # supere el umbral de 4.5 GB despues del preflight.
        $injectionDeltaBytes = 0L
        foreach ($createdPath in @($script:IsoMaker_injectedFiles)) {
            if ($createdPath -and (Test-Path -LiteralPath $createdPath -PathType Leaf)) {
                $injectionDeltaBytes += [long](Get-Item -LiteralPath $createdPath -Force).Length
            }
        }
        foreach ($backupEntry in @($script:IsoMaker_injectionBackups)) {
            if ($backupEntry -and $backupEntry.Original -and $backupEntry.Backup -and
                (Test-Path -LiteralPath $backupEntry.Original -PathType Leaf) -and
                (Test-Path -LiteralPath $backupEntry.Backup -PathType Leaf)) {
                $newLength = [long](Get-Item -LiteralPath $backupEntry.Original -Force).Length
                $oldLength = [long](Get-Item -LiteralPath $backupEntry.Backup -Force).Length
                $injectionDeltaBytes += ($newLength - $oldLength)
            }
        }
        if ($injectionDeltaBytes -ne 0) {
            $currentSourceBytes = [long][math]::Max([long]0, ([long]$currentSourceBytes + [long]$injectionDeltaBytes))
            Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Ajuste de tamano por inyecciones: $injectionDeltaBytes bytes | Tamano efectivo: $currentSourceBytes bytes."
        }

        # Bloquear controles y mostrar indicadores de actividad
        $btnMake.Enabled      = $false
        $grpCfg.Enabled       = $false
        $grpAuto.Enabled      = $false
        $form.Cursor          = [System.Windows.Forms.Cursors]::WaitCursor
        $pbMain.Value         = 0
        $lblPercent.Text      = Get-AIOString 'isomaker.pct_0'
        $lblPercent.ForeColor = $uiGreen
        $lblFileInfo.Text     = ""
        $lblSizeInfo.Text     = ""

        & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_starting') ($uiCyan)
        $picCD.Visible = $true
        $cdTimer.Start()

        # [F1] Mostrar boton Cancelar y ajustar ancho de btnMake para hacerle espacio
        $btnMake.Size      = "430, 40"
        $btnCancel.Visible = $true


        # [FIX B8] Sanitizacion estricta ISO 9660 / UDF.
        # Solo A-Z, 0-9, guion y guion_bajo. UDF no admite minusculas.
        $label = ($txtLabel.Text -replace '[^A-Za-z0-9_\-]', '_').ToUpper().Trim('_')
        if ($label.Length -eq 0)  { $label = "WINDOWS_CUSTOM" }
        if ($label.Length -gt 32) { $label = $label.Substring(0, 32) }
        $script:IsoMaker_expectedVolumeLabel = $label
        if ($label -ne $txtLabel.Text.ToUpper()) {
            Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Etiqueta sanitizada (ISO 9660/UDF): '$($txtLabel.Text)' -> '$label'."
        } else {
            Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Etiqueta de volumen: '$label'."
        }

        $script:IsoMaker_lastPct = 0

        # [FIX B5] Interpolacion de strings en lugar del operador -f.
        # -f interpreta { } como especificadores de formato y lanza FormatException
        # si las rutas contienen esos caracteres.
        # [FIX E2] TrimEnd('\') en $srcNorm: FolderBrowserDialog puede devolver rutas
        # de unidad raiz con backslash final (ej. "C:\"). Al embeber en "$srcNorm",
        # CommandLineToArgvW interpreta \" como comilla escapada, dejando el argumento
        # abierto y absorbiendo los parametros siguientes. TrimEnd garantiza que el
        # argumento cierre correctamente en todos los casos.
        $srcNorm = [System.IO.Path]::GetFullPath($src)
        $srcArg  = & $script:IsoMaker_QuoteWindowsArgument $srcNorm
        $isoArg  = & $script:IsoMaker_QuoteWindowsArgument $iso
        $biosArg = if ($biosDisponible) { & $script:IsoMaker_QuoteWindowsArgument $biosBoot } else { $null }
        $uefiArg = if ($uefiDisponible) { & $script:IsoMaker_QuoteWindowsArgument $uefiBoot } else { $null }

        $bootArg = switch ($bootProfile) {
            'DUAL' { "-bootdata:2#p0,e,b$biosArg#pEF,e,b$uefiArg"; break }
            'BIOS' { "-b$biosArg -p0 -e"; break }
            'UEFI' { "-b$uefiArg -pEF -e"; break }
            default { throw (Get-AIOString 'errors.e539' -FormatArgs @($bootProfile)) }
        }

        # BootOrder solo se aplica a fuentes mayores de 4.5 GB. Se intenta en el
        # primer perfil y, si la compilacion antigua de oscdimg lo rechaza, ISO Maker
        # reintenta automaticamente con argumentos conservadores.
        $largeSource = ([long]$currentSourceBytes -gt [long](4.5 * 1GB))
        $bootOrderPath = $null
        $bootOrderSwitch = $null
        if ($largeSource) {
            try {
                $bootOrderPath   = & $script:IsoMaker_NewBootOrderFile $srcNorm
                $bootOrderSwitch = "-yo$bootOrderPath"
                Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: BootOrder generado (fuente mayor de 4.5 GB): $bootOrderPath"
            } catch {
                Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: No se pudo preparar BootOrder; se continuara con perfil compatible. Detalle: $($_.Exception.Message)"
                $bootOrderPath = $null
                $bootOrderSwitch = $null
            }
        } else {
            & $script:IsoMaker_RemoveBootOrderFile
            Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: BootOrder no requerido (fuente de 4.5 GB o menor)."
        }

        $script:IsoMaker_buildBootProfile = $bootProfile
        $script:IsoMaker_expectedIsoFiles = @()
        $sourcePrefixForExpected = $src.TrimEnd('\') + '\'
        $expectedSourcePaths = New-Object System.Collections.Generic.List[string]
        foreach ($injectedPath in @($script:IsoMaker_injectedFiles)) {
            if ($injectedPath -and (Test-Path -LiteralPath $injectedPath -PathType Leaf)) { $expectedSourcePaths.Add([string]$injectedPath) }
        }
        foreach ($backupEntry in @($script:IsoMaker_injectionBackups)) {
            if ($backupEntry -and $backupEntry.Original -and (Test-Path -LiteralPath $backupEntry.Original -PathType Leaf)) {
                $expectedSourcePaths.Add([string]$backupEntry.Original)
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($xmlPath)) {
            $expectedSourcePaths.Add((Join-Path $src 'autounattend.xml'))
        }
        foreach ($expectedSourcePath in @($expectedSourcePaths | Select-Object -Unique)) {
            if ($expectedSourcePath.StartsWith($sourcePrefixForExpected, [StringComparison]::OrdinalIgnoreCase)) {
                $script:IsoMaker_expectedIsoFiles += $expectedSourcePath.Substring($sourcePrefixForExpected.Length)
            }
        }

        $reparseArg = if ($resolveReparsePoints) { ' -r' } else { '' }

        # Perfiles escalonados. Con UDF puro (-u1/-u2), oscdimg 2.56 rechaza
        # expresamente -a y -s; por eso ningun perfil UDF los incorpora. El ultimo
        # reproduce el comando minimo verificado: -m -o -u2 -udfver102 + etiqueta + arranque.
        $attempts = New-Object System.Collections.ArrayList
        if ($bootOrderSwitch) {
            [void]$attempts.Add([pscustomobject]@{
                Name = 'OPTIMIZADO'
                DisplayName = (Get-AIOString 'isomaker.profile_optimized_name')
                # oscdimg 2.56 no permite -a ni -s junto con -u1/-u2.
                # Se conserva BootOrder y -h, pero se elimina el modificador incompatible.
                Description = (Get-AIOString 'isomaker.profile_optimized_desc')
                Args = "-m -o -h -u2 -udfver102 -l$label $bootOrderSwitch$reparseArg $bootArg $srcArg $isoArg"
            })
        }
        [void]$attempts.Add([pscustomobject]@{
            Name = 'ESTANDAR'
            DisplayName = (Get-AIOString 'isomaker.profile_standard_name')
            Description = (Get-AIOString 'isomaker.profile_standard_desc')
            Args = "-m -o -h -u2 -udfver102 -l$label$reparseArg $bootArg $srcArg $isoArg"
        })
        [void]$attempts.Add([pscustomobject]@{
            Name = 'COMPATIBILIDAD'
            DisplayName = (Get-AIOString 'isomaker.profile_compat_name')
            Description = (Get-AIOString 'isomaker.profile_compat_desc')
            Args = "-m -o -u2 -udfver102 -l$label$reparseArg $bootArg $srcArg $isoArg"
        })

        $script:IsoMaker_buildAttempts = @($attempts)
        $script:IsoMaker_attemptIndex  = 0
        $script:IsoMaker_oscdimgExe    = $oscdimgExe

        Write-IsoMakerLog -LogLevel ACTION -Message "ISO_Maker: Iniciando compilacion de ISO..."
        & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_scanning') ($uiCyan)

        $script:IsoMaker_cleanLogBuilder = New-Object System.Text.StringBuilder
        $script:IsoMaker_cleanLogBuilder.AppendLine("PERFIL DE ARRANQUE: $bootProfile | ARQUITECTURA: $detectedArch") | Out-Null
        $script:IsoMaker_cleanLogBuilder.AppendLine("UEFI: $(if ($uefiDisponible) { Split-Path -Leaf $uefiBoot } else { 'No' }) | BIOS: $biosDisponible") | Out-Null

        $rxOptsC = [System.Text.RegularExpressions.RegexOptions]::Compiled
        $script:IsoMaker_rxPercent = [regex]::new('(\d+)%\s+complete', $rxOptsC)

        $script:IsoMaker_StartOscdimgAttempt = {
            param([Parameter(Mandatory=$true)][int]$AttemptIndex)

            $attempt = $script:IsoMaker_buildAttempts[$AttemptIndex]
            $script:IsoMaker_attemptIndex = $AttemptIndex
            $script:IsoMaker_lastPct = 0
            $pbMain.Value = 0
            $lblPercent.Text = Get-AIOString 'isomaker.pct_0'
            $lblPercent.Refresh()

            $script:IsoMaker_outQueue = [System.Collections.Concurrent.ConcurrentQueue[string]]::new()
            $script:IsoMaker_errQueue = [System.Collections.Concurrent.ConcurrentQueue[string]]::new()
            $script:IsoMaker_errLogBuilder = New-Object System.Text.StringBuilder
            $script:IsoMaker_attemptOutLogBuilder = New-Object System.Text.StringBuilder
            if ($null -ne $script:IsoMaker_buildDone) {
                try { $script:IsoMaker_buildDone.Dispose() } catch {}
                $script:IsoMaker_buildDone = $null
            }
            $script:IsoMaker_buildDone = [System.Threading.ManualResetEventSlim]::new($false)

            $script:IsoMaker_cleanLogBuilder.AppendLine("") | Out-Null
            $script:IsoMaker_cleanLogBuilder.AppendLine("INTENTO $($AttemptIndex + 1)/$($script:IsoMaker_buildAttempts.Count): $($attempt.Name)") | Out-Null
            $script:IsoMaker_cleanLogBuilder.AppendLine("DESCRIPCION: $($attempt.Description)") | Out-Null
            $script:IsoMaker_cleanLogBuilder.AppendLine("COMANDO:") | Out-Null
            $script:IsoMaker_cleanLogBuilder.AppendLine("oscdimg.exe $($attempt.Args)") | Out-Null
            $script:IsoMaker_cleanLogBuilder.AppendLine("----------------") | Out-Null

            $pInfo = New-Object System.Diagnostics.ProcessStartInfo
            $pInfo.FileName               = $script:IsoMaker_oscdimgExe
            $pInfo.Arguments              = $attempt.Args
            $pInfo.RedirectStandardOutput = $true
            $pInfo.RedirectStandardError  = $true
            $pInfo.UseShellExecute        = $false
            $pInfo.CreateNoWindow         = $true

            $script:IsoMaker_isoProc           = New-Object System.Diagnostics.Process
            $script:IsoMaker_isoProc.StartInfo = $pInfo
            $script:IsoMaker_stdoutHandler     = [IsoMaker.ProcessOutputPump]::CreateHandler($script:IsoMaker_outQueue)
            $script:IsoMaker_stderrHandler     = [IsoMaker.ProcessOutputPump]::CreateHandler($script:IsoMaker_errQueue)
            $script:IsoMaker_isoProc.add_OutputDataReceived($script:IsoMaker_stdoutHandler)
            $script:IsoMaker_isoProc.add_ErrorDataReceived($script:IsoMaker_stderrHandler)

            if (-not $script:IsoMaker_isoProc.Start()) {
                if ($null -ne $script:IsoMaker_buildDone) {
                    try { $script:IsoMaker_buildDone.Dispose() } catch {}
                    $script:IsoMaker_buildDone = $null
                }
                throw (Get-AIOString 'errors.e410')
            }
            $script:IsoMaker_isoProc.BeginOutputReadLine()
            $script:IsoMaker_isoProc.BeginErrorReadLine()

            Write-IsoMakerLog -LogLevel ACTION -Message "ISO_Maker: Intento $($AttemptIndex + 1)/$($script:IsoMaker_buildAttempts.Count) [$($attempt.Name)] lanzado (PID: $($script:IsoMaker_isoProc.Id)). Argumentos: oscdimg.exe $($attempt.Args)"
            & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_building_profile' $attempt.DisplayName) ($uiCyan)
        }

        try {
            $script:IsoMaker_previousIsoBackup        = $null
            $script:IsoMaker_previousHashBackup       = $null
            $script:IsoMaker_outputTransactionStarted = $false
            $oldHashPath = [System.IO.Path]::ChangeExtension($iso, '.sha256')

            if ($replaceExistingIso -and (Test-Path -LiteralPath $iso)) {
                $script:IsoMaker_previousIsoBackup = "$iso.isomaker.$([guid]::NewGuid().ToString('N')).bak"
                Move-Item -LiteralPath $iso -Destination $script:IsoMaker_previousIsoBackup -Force -ErrorAction Stop
            }
            if (Test-Path -LiteralPath $oldHashPath) {
                $script:IsoMaker_previousHashBackup = "$oldHashPath.isomaker.$([guid]::NewGuid().ToString('N')).bak"
                Move-Item -LiteralPath $oldHashPath -Destination $script:IsoMaker_previousHashBackup -Force -ErrorAction Stop
            }

            $script:IsoMaker_outputTransactionStarted = $true
            & $script:IsoMaker_StartOscdimgAttempt 0

            # ============================================================
            # TEMPORIZADOR DE PROGRESO
            # ============================================================
            $script:IsoMaker_pollTimer          = New-Object System.Windows.Forms.Timer
            $script:IsoMaker_pollTimer.Interval = 50

            $pollTickScript = {
                if ($null -eq $script:IsoMaker_pollTimer) { return }

                try {
                    $line = $null

                    if ($null -ne $script:IsoMaker_outQueue) {
                        while ($script:IsoMaker_outQueue.TryDequeue([ref]$line)) {
                            # Preservar todas las lineas, incluidas las en blanco, para
                            # que el log refleje el espaciado original de la salida de oscdimg.
                            $script:IsoMaker_attemptOutLogBuilder.AppendLine($line) | Out-Null
                            if (-not [string]::IsNullOrWhiteSpace($line) -and
                                $line -match '(\d+) files in (\d+) directories') {
                                $lblFileInfo.Text = Get-AIOString 'isomaker.file_info_fmt' $matches[1] $matches[2]
                                $lblFileInfo.Refresh()
                            }
                        }
                    }

                    if ($null -ne $script:IsoMaker_errQueue) {
                        while ($script:IsoMaker_errQueue.TryDequeue([ref]$line)) {
                            if ([string]::IsNullOrWhiteSpace($line)) { continue }
                            $script:IsoMaker_errLogBuilder.AppendLine($line) | Out-Null

                            $m = $script:IsoMaker_rxPercent.Match($line)
                            if ($m.Success) {
                                $pct = [int]$m.Groups[1].Value
                                $script:IsoMaker_lastPct = $pct
                                if ($pct -gt $pbMain.Value) {
                                    if ($pbMain.Value -eq 0 -and $pct -gt 0) {
                                        & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_writing') ($uiCyan)
                                    }
                                    # [FIX B1] Clampar al maximo para evitar ArgumentOutOfRangeException
                                    $pbMain.Value    = [Math]::Min($pct, $pbMain.Maximum)
                                    $lblPercent.Text = Get-AIOString 'isomaker.pct_fmt' $pct
                                    $lblPercent.Refresh()
                                    if ($pct -eq 100) {
                                        & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_optimizing') ([System.Drawing.Color]::Orange)
                                    }
                                }
                            }
                        }
                    }

                    if ($null -ne $script:IsoMaker_isoProc -and $script:IsoMaker_isoProc.HasExited -and
                        $null -ne $script:IsoMaker_buildDone -and -not $script:IsoMaker_buildDone.IsSet) {
                        # WaitForExit despues de HasExited garantiza que los callbacks
                        # asincronicos de stdout/stderr hayan terminado de entregar datos.
                        try { $script:IsoMaker_isoProc.WaitForExit() } catch {}
                        $script:IsoMaker_buildDone.Set()
                    }

                    if ($null -eq $script:IsoMaker_buildDone -or -not $script:IsoMaker_buildDone.IsSet) { return }

                    # ============================================================
                    # VACIADO FINAL Y CIERRE DE HILOS
                    # ============================================================
                    while ($script:IsoMaker_outQueue.TryDequeue([ref]$line)) {
                        # Sin filtro: preservar blancos del stdout de oscdimg
                        $script:IsoMaker_attemptOutLogBuilder.AppendLine($line) | Out-Null
                    }
                    while ($script:IsoMaker_errQueue.TryDequeue([ref]$line)) {
                        if (-not [string]::IsNullOrWhiteSpace($line)) {
                            $script:IsoMaker_errLogBuilder.AppendLine($line) | Out-Null
                            $m2 = $script:IsoMaker_rxPercent.Match($line)
                            if ($m2.Success) { $script:IsoMaker_lastPct = [int]$m2.Groups[1].Value }
                        }
                    }

                    # Incorporar exclusivamente la salida del intento actual. Asi un
                    # reintento no vuelve a modificar las secciones de perfiles anteriores.
                    $attemptLogText = $script:IsoMaker_attemptOutLogBuilder.ToString()
                    if ($script:IsoMaker_lastPct -gt 0) {
                        $pctLine = "$($script:IsoMaker_lastPct)% complete"
                        $writingRegex = [regex]::new(
                            '(?im)(Writing \d+ files in \d+ directories[^\r\n]*)',
                            [System.Text.RegularExpressions.RegexOptions]::Compiled
                        )
                        if ($writingRegex.IsMatch($attemptLogText)) {
                            $attemptLogText = $writingRegex.Replace($attemptLogText, "`$1`r`n`r`n$pctLine", 1)
                        } else {
                            $attemptLogText += "`r`n$pctLine`r`n"
                        }
                    }
                    if (-not [string]::IsNullOrEmpty($attemptLogText)) {
                        [void]$script:IsoMaker_cleanLogBuilder.Append($attemptLogText)
                    }

                    # El evento pertenece al intento actual. El pollTimer se conserva
                    # mientras existan perfiles de compatibilidad por probar.
                    try { $script:IsoMaker_buildDone.Dispose() } catch {}
                    $script:IsoMaker_buildDone = $null

                    $exitCode = 0
                    if ($null -ne $script:IsoMaker_isoProc) {
                        try { $exitCode = $script:IsoMaker_isoProc.ExitCode } catch { $exitCode = -1 }
                    }

                    if ($exitCode -ne 0 -and
                        $script:IsoMaker_attemptIndex -lt ($script:IsoMaker_buildAttempts.Count - 1)) {

                        $failedAttempt = $script:IsoMaker_buildAttempts[$script:IsoMaker_attemptIndex]
                        $stderrAttempt = $script:IsoMaker_errLogBuilder.ToString().Trim()
                        $stdoutAttempt = $script:IsoMaker_attemptOutLogBuilder.ToString().Trim()
                        $diagnosticAttempt = if (-not [string]::IsNullOrWhiteSpace($stderrAttempt)) { $stderrAttempt } else { $stdoutAttempt }
                        $script:IsoMaker_cleanLogBuilder.AppendLine("") | Out-Null
                        $script:IsoMaker_cleanLogBuilder.AppendLine("RESULTADO: ERROR $exitCode EN PERFIL $($failedAttempt.Name)") | Out-Null
                        if (-not [string]::IsNullOrWhiteSpace($stderrAttempt)) {
                            $script:IsoMaker_cleanLogBuilder.AppendLine("SALIDA STDERR:") | Out-Null
                            $script:IsoMaker_cleanLogBuilder.AppendLine($stderrAttempt) | Out-Null
                        }

                        $nextIndex = $script:IsoMaker_attemptIndex + 1
                        $nextAttempt = $script:IsoMaker_buildAttempts[$nextIndex]
                        $detail = if ($diagnosticAttempt) {
                            ($diagnosticAttempt -split "`r?`n" |
                                Where-Object { $_.Trim() -and $_.Trim() -notmatch '^\d+%\s+complete$' } |
                                Select-Object -First 1)
                        } else {
                            'sin detalle devuelto por oscdimg'
                        }
                        Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: Perfil $($failedAttempt.Name) fallo con codigo $exitCode ($detail). Reintentando automaticamente con $($nextAttempt.Name)."
                        & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_retry_profile' $failedAttempt.DisplayName $nextAttempt.DisplayName) ($uiOrange)

                        & $script:IsoMaker_DisposeIsoProcess $false
                        if (Test-Path -LiteralPath $script:IsoMaker_iso) {
                            try { Remove-Item -LiteralPath $script:IsoMaker_iso -Force -ErrorAction Stop } catch {
                                throw (Get-AIOString 'errors.e491' -FormatArgs @(($_.Exception.Message)))
                            }
                        }

                        try {
                            & $script:IsoMaker_StartOscdimgAttempt $nextIndex
                            return
                        } catch {
                            $exitCode = -3
                            $script:IsoMaker_errLogBuilder.AppendLine("ISO_Maker: No se pudo iniciar el perfil de reintento: $($_.Exception.Message)") | Out-Null
                        }
                    }

                    if ($null -ne $script:IsoMaker_pollTimer) {
                        try { $script:IsoMaker_pollTimer.Stop() } catch {}
                        try { $script:IsoMaker_pollTimer.Dispose() } catch {}
                        $script:IsoMaker_pollTimer = $null
                    }

                    if ($exitCode -eq 0) {
                        try {
                            $isoItem = Get-Item -LiteralPath $script:IsoMaker_iso -ErrorAction Stop
                            if ($isoItem.Length -le 0) { throw (Get-AIOString 'errors.e094') }
                        } catch {
                            $exitCode = -2
                            $script:IsoMaker_errLogBuilder.AppendLine("ISO_Maker: oscdimg finalizo sin producir una ISO valida: $($_.Exception.Message)") | Out-Null
                        }
                    }

                    # ==================== PATH EXITO ====================
                    if ($exitCode -eq 0) {
                        $successfulAttempt = $script:IsoMaker_buildAttempts[$script:IsoMaker_attemptIndex]
                        $script:IsoMaker_cleanLogBuilder.AppendLine("") | Out-Null
                        $script:IsoMaker_cleanLogBuilder.AppendLine("RESULTADO: CORRECTO EN PERFIL $($successfulAttempt.Name)") | Out-Null
                        Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Compilacion completada correctamente con el perfil $($successfulAttempt.Name)."

                        # Diferir la eliminacion de respaldos previos hasta despues de completar
                        # el calculo SHA-256 y la validacion post-build (TestIsoImage).
                        & $script:IsoMaker_CleanupInjectedFiles
                        $btnCancel.Visible = $false
                        $btnMake.Size      = "590, 40"
                        & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_hashing') ([System.Drawing.Color]::Orange)

                        $script:IsoMaker_hashRS = [runspacefactory]::CreateRunspace()
                        $script:IsoMaker_hashRS.Open()
                        # [FIX C1] Inyectar la ruta via SessionStateProxy en lugar de AddArgument.
                        # AddArgument pasa el valor como elemento de pipeline ($input), no como
                        # argumento del param() declarado en el script-block -> $isoPath era $null.
                        $script:IsoMaker_hashRS.SessionStateProxy.SetVariable('isoPath', $script:IsoMaker_iso)
                        $script:IsoMaker_hashPS = [powershell]::Create()
                        $script:IsoMaker_hashPS.Runspace = $script:IsoMaker_hashRS
                        [void]$script:IsoMaker_hashPS.AddScript({
                            try {
                                $sha256   = (Get-FileHash -LiteralPath $isoPath -Algorithm SHA256).Hash
                                $hashFile = [System.IO.Path]::ChangeExtension($isoPath, '.sha256')
                                $hashLine = "$sha256  $([System.IO.Path]::GetFileName($isoPath))`r`n"
                                [System.IO.File]::WriteAllText($hashFile, $hashLine, [System.Text.Encoding]::ASCII)
                                return $sha256
                            } catch {
                                return "ERROR: $($_.Exception.Message)"
                            }
                        })
                        $script:IsoMaker_hashHandle = $script:IsoMaker_hashPS.BeginInvoke()

                        $script:IsoMaker_hashTimer          = New-Object System.Windows.Forms.Timer
                        $script:IsoMaker_hashTimer.Interval = 200
                        $script:IsoMaker_hashTimer.Add_Tick({
                            if ($null -eq $script:IsoMaker_hashHandle -or $null -eq $script:IsoMaker_hashPS) { return }
                            if (-not $script:IsoMaker_hashHandle.IsCompleted) { return }

                            try {
                                try {
                                    if ($null -ne $script:IsoMaker_hashTimer) {
                                        $script:IsoMaker_hashTimer.Stop()
                                        $script:IsoMaker_hashTimer.Dispose()
                                        $script:IsoMaker_hashTimer = $null
                                    }

                                    # EndInvoke puede fallar si el formulario se cierra o el runspace se interrumpe.
                                    # Convertir cualquier excepcion en un resultado visible y continuar con el resumen.
                                    $script:IsoMaker_lastBuildHash = [string]($script:IsoMaker_hashPS.EndInvoke($script:IsoMaker_hashHandle) | Select-Object -First 1)
                                    if ([string]::IsNullOrWhiteSpace($script:IsoMaker_lastBuildHash)) {
                                        $script:IsoMaker_lastBuildHash = 'ERROR: El calculo SHA-256 no devolvio ningun resultado.'
                                    }
                                } catch {
                                    $script:IsoMaker_lastBuildHash = "ERROR: $($_.Exception.Message)"
                                } finally {
                                    if ($null -ne $script:IsoMaker_hashPS) { try { $script:IsoMaker_hashPS.Dispose() } catch {} }
                                    if ($null -ne $script:IsoMaker_hashRS) { try { $script:IsoMaker_hashRS.Close(); $script:IsoMaker_hashRS.Dispose() } catch {} }
                                    $script:IsoMaker_hashPS = $null; $script:IsoMaker_hashRS = $null; $script:IsoMaker_hashHandle = $null
                                }

                                $hashOk = (-not [string]::IsNullOrWhiteSpace($script:IsoMaker_lastBuildHash)) -and ($script:IsoMaker_lastBuildHash -notmatch '^ERROR')
                                if ($hashOk) {
                                    Write-IsoMakerLog -LogLevel ACTION -Message "ISO_Maker: SHA-256 calculado: $script:IsoMaker_lastBuildHash"
                                } else {
                                    Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: Fallo el calculo del hash SHA-256: $script:IsoMaker_lastBuildHash"
                                }

                                & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_verifying') ($uiCyan)
                                $script:IsoMaker_verificationResult = & $script:IsoMaker_TestIsoImage `
                                    -IsoPath $script:IsoMaker_iso `
                                    -BootProfile $script:IsoMaker_buildBootProfile `
                                    -RequireInstallImage ([bool]$script:IsoMaker_requireInstallImage) `
                                    -ExpectedFiles @($script:IsoMaker_expectedIsoFiles) `
                                    -ExpectedVolumeLabel $script:IsoMaker_expectedVolumeLabel
                                $script:IsoMaker_cleanLogBuilder.AppendLine('') | Out-Null
                                $script:IsoMaker_cleanLogBuilder.AppendLine('VALIDACION POST-BUILD:') | Out-Null
                                foreach($check in @($script:IsoMaker_verificationResult.Checks)) {
                                    $script:IsoMaker_cleanLogBuilder.AppendLine(" - $($check.Item): $(if($check.Present){'CORRECTO'}else{'FALTA'})") | Out-Null
                                }
                                if ($script:IsoMaker_verificationResult.Errors.Count -gt 0) {
                                    foreach($verifyError in $script:IsoMaker_verificationResult.Errors) { $script:IsoMaker_cleanLogBuilder.AppendLine(" - ERROR: $verifyError") | Out-Null }
                                }
                                if ($script:IsoMaker_verificationResult.Warnings.Count -gt 0) {
                                    foreach($verifyWarning in $script:IsoMaker_verificationResult.Warnings) { $script:IsoMaker_cleanLogBuilder.AppendLine(" - ADVERTENCIA: $verifyWarning") | Out-Null }
                                }

                                $hadBackup = (-not [string]::IsNullOrWhiteSpace([string]$script:IsoMaker_previousIsoBackup)) -or
                                             (-not [string]::IsNullOrWhiteSpace([string]$script:IsoMaker_previousHashBackup))
                                $backupRestored = $false
                                $restoreBackupPath = $null
                                if ($script:IsoMaker_verificationResult.Valid -and $hashOk) {
                                    # Tanto el hash SHA-256 como la verificacion post-build fueron exitosos: eliminar respaldos previos.
                                    [void](& $script:IsoMaker_FinalizeIsoOutput $true)
                                    Write-IsoMakerLog -LogLevel ACTION -Message 'ISO_Maker: Validacion post-build completada correctamente.'
                                } elseif ($hadBackup) {
                                    # Si existia una ISO/hash previa y la verificacion o el hash fallaron, restaurar el respaldo.
                                    Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: Fallo la validacion post-build o el calculo SHA-256; restaurando respaldo previo."
                                    $restoreResult = & $script:IsoMaker_FinalizeIsoOutput $false
                                    $backupRestored = ($null -ne $restoreResult -and [bool]$restoreResult.Restored)
                                    $restoreBackupPath = if ($null -ne $restoreResult -and -not [string]::IsNullOrWhiteSpace([string]$restoreResult.BackupPath)) { [string]$restoreResult.BackupPath } else { [string]$script:IsoMaker_iso }
                                    if ($backupRestored) {
                                        & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_verify_restored') ([System.Drawing.Color]::Orange)
                                    } else {
                                        & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_verify_warn') ([System.Drawing.Color]::Orange)
                                        $restoreWarnMsg = Get-AIOString 'isomaker.warn_restore_backup_failed' $restoreBackupPath
                                        Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: $restoreWarnMsg"
                                        Write-Warning $restoreWarnMsg
                                    }
                                } else {
                                    # Sin respaldo previo: conservar la ISO para diagnostico y cerrar la transaccion para que FormClosing no la borre.
                                    $script:IsoMaker_outputTransactionStarted = $false
                                    if (-not $script:IsoMaker_verificationResult.Valid) {
                                        Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: La ISO se creo, pero fallo la validacion post-build: $($script:IsoMaker_verificationResult.Errors -join ' | ')"
                                        & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_verify_warn') ([System.Drawing.Color]::Orange)
                                    } else {
                                        Write-IsoMakerLog -LogLevel WARN -Message 'ISO_Maker: Validacion post-build correcta, pero fallo el calculo SHA-256.'
                                    }
                                }

                                $fullLogText = $script:IsoMaker_cleanLogBuilder.ToString()

                                # ==============================================================================
                                # LIMPIEZA DE LOG (OSCDIMG)
                                # ==============================================================================
                                # 1. Agrupar la cabecera: Unir "Premastering Utility" con "Copyright"
                                $fullLogText = $fullLogText -replace "(?im)(Premastering Utility)\s+(Copyright)", "`$1`r`n`$2"

                                # 2. Agrupar las líneas de "Scanning source tree" (absorbiendo espacios invisibles finales)
                                $fullLogText = [regex]::Replace($fullLogText, '(?im)(Scanning source tree[^\r\n]*)\r?\n\s*(Scanning source tree complete)', "`$1`r`n`$2")

                                # 3. Agrupar las líneas de "Computing directory information"
                                $fullLogText = [regex]::Replace($fullLogText, '(?im)(Computing directory information[^\r\n]*)\r?\n\s*(Computing directory information complete)', "`$1`r`n`$2")

                                # 4. Fijar estrictamente el espaciado alrededor del porcentaje.
                                $fullLogText = [regex]::Replace($fullLogText, '(?im)\s*(100% complete)\s+', "`r`n`r`n`$1`r`n`r`n")

                                # 5. Reducir cualquier exceso de saltos de línea (3 o más) a exactamente una línea en blanco (\r\n\r\n) en el resto del documento
                                $fullLogText = [regex]::Replace($fullLogText, '(\r?\n){3,}', "`r`n`r`n")

                                # 6. (Opcional) Restaurar un salto doble para separar el comando de la cabecera oscdimg
                                $fullLogText = $fullLogText -replace "----------------\r?\nOSCDIMG", "----------------`r`n`r`nOSCDIMG"

                                $script:IsoMaker_lastBuildLog = $fullLogText

                                try {
                                    $timestamp   = Get-Date -Format "yyyyMMdd_HHmmss"
                                    $logFileName = "ISO_Build_$timestamp.log"
                                    if ($null -ne $script:IsoMaker_logDir) {
                                        $logPath = Join-Path $script:IsoMaker_logDir $logFileName
                                        $fullLogText | Out-File -LiteralPath $logPath -Encoding utf8 -Force
                                        Write-IsoMakerLog -LogLevel ACTION -Message "ISO_Maker: Log de compilacion guardado en: $logPath"
                                    }
                                } catch {}

                                $rxOptsCI  = [System.Text.RegularExpressions.RegexOptions]::Compiled -bor
                                             [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
                                $mScanFull = [regex]::Match($fullLogText, 'Scanning source tree complete \((\d+) files in (\d+) directories\)', $rxOptsCI)
                                $mImgBefor = [regex]::Match($fullLogText, 'Image file is (\d+) bytes',                                          $rxOptsCI)
                                $mOptSaved = [regex]::Match($fullLogText, '(Storage optimization saved [^\r\n]+)',                               $rxOptsCI)
                                $mImgAfter = [regex]::Match($fullLogText, 'After optimization, image file is (\d+) bytes',                      $rxOptsCI)
                                $mSpcSaved = [regex]::Match($fullLogText, 'Space saved.*?=\s*(\d+)',                                             $rxOptsCI)

                                $cFiles  = if ($mScanFull.Success) { $mScanFull.Groups[1].Value } else { "0" }
                                $cDirs   = if ($mScanFull.Success) { $mScanFull.Groups[2].Value } else { "0" }
                                $bBefore = if ($mImgBefor.Success) { [long]$mImgBefor.Groups[1].Value } else { 0 }
                                $bAfter  = if ($mImgAfter.Success) { [long]$mImgAfter.Groups[1].Value } else { 0 }
                                $bSaved  = if ($mSpcSaved.Success) { [long]$mSpcSaved.Groups[1].Value } else { 0 }

                                $fmt = { param($b) if ($b -ge 1GB) { "$([math]::Round($b/1GB,2)) GB" } elseif ($b -ge 1MB) { "$([math]::Round($b/1MB,2)) MB" } else { "$b bytes" } }
                                $strBefore = & $fmt $bBefore
                                $strAfter  = & $fmt $bAfter
                                $strSaved  = & $fmt $bSaved

                                $btnExportLog.Enabled   = $true
                                $btnExportLog.ForeColor = [System.Drawing.Color]::Silver
                                if ($script:IsoMaker_verificationResult.Valid -and $hashOk) {
                                    & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_done_ok' $script:IsoMaker_iso) ($uiGreen)
                                } elseif ($backupRestored) {
                                    & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_done_restored' $script:IsoMaker_iso) ([System.Drawing.Color]::Orange)
                                } else {
                                    & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_done_err' $script:IsoMaker_iso) ([System.Drawing.Color]::Orange)
                                }
                                $btnOpenFolder.Visible = $true

                                $lblFileInfo.Text = if ($mOptSaved.Success) {
                                    Get-AIOString 'isomaker.file_info_opt_fmt' $cFiles $cDirs ($mOptSaved.Groups[1].Value.Replace('Storage optimization saved ',''))
                                } else {
                                    Get-AIOString 'isomaker.file_info_fmt' $cFiles $cDirs
                                }
                                if ($bAfter -gt 0) { $lblSizeInfo.Text = Get-AIOString 'isomaker.size_final_fmt' $strAfter $bAfter }

                                if ($hashOk) {
                                    $lblHashInfo.Text      = "SHA-256:`n$script:IsoMaker_lastBuildHash"
                                    $lblHashInfo.ForeColor = $uiGreen
                                } else {
                                    $lblHashInfo.Text      = Get-AIOString 'isomaker.sha256_err'
                                    $lblHashInfo.ForeColor = [System.Drawing.Color]::Orange
                                }

                                $form.Refresh()

                                if ($script:IsoMaker_verificationResult.Valid -and $hashOk) {
                                    Write-IsoMakerLog -LogLevel ACTION -Message "ISO_Maker: ISO generada y verificada correctamente. Archivos: $cFiles | Tamaño final: $strAfter | Espacio ahorrado: $strSaved | Destino: $script:IsoMaker_iso"
                                    $msgSummary = Get-AIOString 'isomaker.summary_ok_hdr'
                                } else {
                                    Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: ISO generada, pero con errores de verificacion o SHA-256. Destino: $script:IsoMaker_iso"
                                    $msgSummary = Get-AIOString 'isomaker.summary_err_hdr'
                                }
                                $postBuildStatus = if ($script:IsoMaker_verificationResult.Valid) { Get-AIOString 'isomaker.postbuild_ok' } else { Get-AIOString 'isomaker.postbuild_err' }
                                $msgSummary += Get-AIOString 'isomaker.summary_stats' $cFiles $cDirs $strBefore $strAfter $strSaved $script:IsoMaker_iso $postBuildStatus
                                if (-not $script:IsoMaker_verificationResult.Valid) {
                                    $msgSummary += "`n" + (($script:IsoMaker_verificationResult.Errors | ForEach-Object { " - $_" }) -join "`n")
                                }
                                if ($backupRestored) {
                                    $msgSummary += Get-AIOString 'isomaker.summary_restored_note'
                                } elseif ($hadBackup) {
                                    $msgSummary += "`n`n" + (Get-AIOString 'isomaker.warn_restore_backup_failed' $restoreBackupPath)
                                }
                                if ($script:IsoMaker_verificationResult.Warnings.Count -gt 0) {
                                    $msgSummary += (Get-AIOString 'isomaker.summary_warnings_hdr') + (($script:IsoMaker_verificationResult.Warnings | ForEach-Object { " - $_" }) -join "`n")
                                }
                                if ($hashOk) {
                                    $msgSummary += "`n`nSHA-256:`n$script:IsoMaker_lastBuildHash"
                                }
                                $summaryTitle = if ($script:IsoMaker_verificationResult.Valid -and $hashOk) { Get-AIOString 'isomaker.summary_title_ok' } else { Get-AIOString 'isomaker.summary_title_warn' }
                                $summaryIcon  = if ($script:IsoMaker_verificationResult.Valid -and $hashOk) { 'Information' } else { 'Warning' }
                                [System.Windows.Forms.MessageBox]::Show($msgSummary, $summaryTitle, 'OK', $summaryIcon)
                            } catch {
                                $hashTickErr = $_.Exception.Message
                                Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: Error critico durante el cierre post-build (hash/verificacion): $hashTickErr"
                                if ($script:IsoMaker_outputTransactionStarted) {
                                    [void](& $script:IsoMaker_FinalizeIsoOutput $false)
                                }
                                try {
                                    & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_postbuild_err' $hashTickErr) ([System.Drawing.Color]::Crimson)
                                    [System.Windows.Forms.MessageBox]::Show(
                                        (Get-AIOString 'isomaker.postbuild_exception_body' $hashTickErr),
                                        (Get-AIOString 'common.error_title'),
                                        'OK',
                                        'Error'
                                    ) | Out-Null
                                } catch {}
                            } finally {
                                # [FIX B3] Cleanup garantizado incluso ante excepcion
                                & $script:IsoMaker_CleanupInjectedFiles
                                & $script:IsoMaker_DisposeIsoProcess $false
                                & $script:IsoMaker_RestoreCompileUI
                            }
                        })
                        $script:IsoMaker_hashTimer.Start()

                    # ==================== PATH ERROR ====================
                    } else {
                        if ($null -ne $script:IsoMaker_buildDone) {
                            try { $script:IsoMaker_buildDone.Dispose() } catch {}
                            $script:IsoMaker_buildDone = $null
                        }
                        $script:IsoMaker_cleanLogBuilder.AppendLine("`r`n=== ERRORES REPORTADOS ===") | Out-Null
                        $script:IsoMaker_cleanLogBuilder.AppendLine($script:IsoMaker_errLogBuilder.ToString()) | Out-Null
                        $script:IsoMaker_lastBuildLog = $script:IsoMaker_cleanLogBuilder.ToString()

                        $finalDiagnosticText = $script:IsoMaker_errLogBuilder.ToString().Trim()
                        if ([string]::IsNullOrWhiteSpace($finalDiagnosticText)) {
                            $finalDiagnosticText = $script:IsoMaker_attemptOutLogBuilder.ToString().Trim()
                        }
                        $errorLines = @(
                            $finalDiagnosticText -split "`r?`n" |
                            Where-Object {
                                -not [string]::IsNullOrWhiteSpace($_) -and
                                $_.Trim() -notmatch '^\d+%\s+complete$'
                            } |
                            Select-Object -First 8
                        )
                        $errorSummary = if ($errorLines.Count -gt 0) { $errorLines -join ' | ' } else { 'oscdimg no devolvio texto de error.' }
                        $errorSummaryUi = if ($errorLines.Count -gt 0) { $errorSummary } else { Get-AIOString 'isomaker.no_error_detail' }
                        Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: Fallo la compilacion. Codigo de salida $exitCode. Detalle: $errorSummary"

                        try {
                            if ($script:IsoMaker_logDir) {
                                $failureStamp = Get-Date -Format 'yyyyMMdd_HHmmss'
                                $failureLog = Join-Path $script:IsoMaker_logDir "ISO_Build_ERROR_$failureStamp.log"
                                [System.IO.File]::WriteAllText($failureLog, $script:IsoMaker_lastBuildLog, ([System.Text.UTF8Encoding]::new($true)))
                                Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Log detallado del fallo guardado automaticamente en: $failureLog"
                            }
                        } catch {
                            Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: No se pudo guardar automaticamente el log detallado del fallo: $($_.Exception.Message)"
                        }
                        $pbMain.Value    = 0
                        $lblPercent.Text = Get-AIOString 'isomaker.pct_error' $exitCode
                        $lblPercent.Refresh()
                        & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.phase_build_failed' $exitCode) ([System.Drawing.Color]::Crimson)
                        [System.Windows.Forms.MessageBox]::Show(
                            (Get-AIOString 'isomaker.build_failed_body' $exitCode $errorSummaryUi),
                            (Get-AIOString 'isomaker.build_failed_title'),
                            'OK',
                            'Error'
                        )

                        & $script:IsoMaker_CleanupInjectedFiles
                        [void](& $script:IsoMaker_FinalizeIsoOutput $false)
                        & $script:IsoMaker_DisposeIsoProcess $true
                        $btnExportLog.Enabled = $true

                        & $script:IsoMaker_RestoreCompileUI
                    }

                } catch {
                    Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: Error critico en el bucle de actualizacion de progreso: $($_.Exception.Message)"
                    # [FIX B2] Garantizar liberacion en el path de excepcion del propio tick
                    if ($null -ne $script:IsoMaker_pollTimer) {
                        try { $script:IsoMaker_pollTimer.Stop(); $script:IsoMaker_pollTimer.Dispose() } catch {}
                        $script:IsoMaker_pollTimer = $null
                    }
                    if ($null -ne $script:IsoMaker_buildDone) {
                        try { $script:IsoMaker_buildDone.Dispose() } catch {}
                        $script:IsoMaker_buildDone = $null
                    }
                    & $script:IsoMaker_DisposeIsoProcess $true
                    & $script:IsoMaker_CleanupInjectedFiles
                    [void](& $script:IsoMaker_FinalizeIsoOutput $false)
                    Write-Warning (Get-AIOString 'isomaker.warn_poll_timer' $_.Exception.Message $_.Exception.StackTrace)
                    & $script:IsoMaker_RestoreCompileUI
                }
            }

            $script:IsoMaker_pollTimer.Add_Tick($pollTickScript)
            $script:IsoMaker_pollTimer.Start()

        } catch {
            Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: Excepcion no controlada en el motor de compilacion: $($_.Exception.Message)"
            & $script:IsoMaker_SetPhase (Get-AIOString 'isomaker.err_crash' $_.Exception.Message) ([System.Drawing.Color]::Crimson)
            [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'isomaker.err_crash' $_), (Get-AIOString 'isomaker.crash_title'), 'OK', 'Error')

            # [FIX B2] Liberar timer y buildDone en el catch exterior del btnMake
            if ($null -ne $script:IsoMaker_pollTimer) {
                try { $script:IsoMaker_pollTimer.Stop(); $script:IsoMaker_pollTimer.Dispose() } catch {}
                $script:IsoMaker_pollTimer = $null
            }
            if ($null -ne $script:IsoMaker_buildDone) {
                try { $script:IsoMaker_buildDone.Dispose() } catch {}
                $script:IsoMaker_buildDone = $null
            }
            & $script:IsoMaker_DisposeIsoProcess $true
            & $script:IsoMaker_CleanupInjectedFiles
            [void](& $script:IsoMaker_FinalizeIsoOutput $false)
            & $script:IsoMaker_RestoreCompileUI
        }
    })

    # ------------------------------------------------------------------
    # 7. Botones de accion post-build
    # ------------------------------------------------------------------
    $btnExportLog.Add_Click({
        if (-not $script:IsoMaker_lastBuildLog) {
            [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'isomaker.no_log_body'), (Get-AIOString 'isomaker.no_log_title'), 'OK', 'Information')
            return
        }
        $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'SaveFile' -Filter (Get-AIOString 'isomaker.filter_log') -FileName "ISO_Maker_Build_$(Get-Date -Format 'yyyyMMdd_HHmmss').txt" -Owner $form
        if ($dlgRes.Accepted -and $dlgRes.Path) {
            try {
                $script:IsoMaker_lastBuildLog | Out-File -LiteralPath $dlgRes.Path -Encoding utf8 -Force
                Write-IsoMakerLog -LogLevel ACTION -Message "ISO_Maker: Log exportado manualmente a: $($dlgRes.Path)"
                [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'isomaker.log_exported_body' $dlgRes.Path), (Get-AIOString 'isomaker.log_exported_title'), 'OK', 'Information')
            } catch {
                [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'isomaker.log_export_err' $_.Exception.Message), (Get-AIOString 'common.error_title'), 'OK', 'Error')
            }
        }
    })

    $btnOpenFolder.Add_Click({
        $target = if ($script:IsoMaker_iso) { Split-Path -Parent $script:IsoMaker_iso } else { $null }
        if ($target -and (Test-Path -LiteralPath $target)) {
            Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: El usuario abrio la carpeta de destino: $target"
            Invoke-Item -LiteralPath $target
        } else {
            [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'isomaker.dest_folder_err'), (Get-AIOString 'common.error_title'), 'OK', 'Warning')
        }
    })

    # ------------------------------------------------------------------
    # 8. Evento FormClosing — [FIX B4]
    # Cleanup incondicional de runspaces DISM/Size al inicio, fuera de
    # cualquier condicional, para que se ejecute siempre independientemente
    # de si hay o no una compilacion activa.
    # ------------------------------------------------------------------
    $form.Add_FormClosing({
        param($sender, $e)

        # Si hay compilacion activa o fase asincronica de hash SHA-256 / verificacion, pedir confirmacion antes de abortar
        $isCompiling = ($null -ne $script:IsoMaker_isoProc -and -not $script:IsoMaker_isoProc.HasExited)
        $isHashing   = ($null -ne $script:IsoMaker_hashTimer) -or
                       ($null -ne $script:IsoMaker_hashHandle -and -not $script:IsoMaker_hashHandle.IsCompleted)
        if ($isCompiling -or $isHashing) {
            # Pausar timers activos antes de abrir MessageBox para evitar re-entrancia.
            $pollWasEnabled = ($null -ne $script:IsoMaker_pollTimer -and $script:IsoMaker_pollTimer.Enabled)
            $hashWasEnabled = ($null -ne $script:IsoMaker_hashTimer -and $script:IsoMaker_hashTimer.Enabled)
            if ($pollWasEnabled) { try { $script:IsoMaker_pollTimer.Stop() } catch {} }
            if ($hashWasEnabled) { try { $script:IsoMaker_hashTimer.Stop() } catch {} }

            $closePrompt = if ($isCompiling) {
                Get-AIOString 'isomaker.close_compiling_body'
            } else {
                Get-AIOString 'isomaker.close_hashing_body'
            }
            $res = [System.Windows.Forms.MessageBox]::Show(
                $closePrompt,
                (Get-AIOString 'isomaker.close_interrupt_title'),
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            )
            if ($res -eq 'No') {
                if ($pollWasEnabled -and $null -ne $script:IsoMaker_pollTimer) { try { $script:IsoMaker_pollTimer.Start() } catch {} }
                if ($hashWasEnabled -and $null -ne $script:IsoMaker_hashTimer) { try { $script:IsoMaker_hashTimer.Start() } catch {} }
                $e.Cancel = $true
            } else {
                $phaseDesc = if ($isCompiling) { 'compilacion' } else { 'calculo SHA-256/verificacion' }
                Write-IsoMakerLog -LogLevel WARN -Message "ISO_Maker: El usuario forzo el cierre de la aplicacion durante la fase de $phaseDesc."

                if ($null -ne $script:IsoMaker_pollTimer) {
                    try { $script:IsoMaker_pollTimer.Stop(); $script:IsoMaker_pollTimer.Dispose() } catch {}
                    $script:IsoMaker_pollTimer = $null
                }
                if ($null -ne $script:IsoMaker_hashTimer) {
                    try { $script:IsoMaker_hashTimer.Stop(); $script:IsoMaker_hashTimer.Dispose() } catch {}
                    $script:IsoMaker_hashTimer = $null
                }
                if ($null -ne $script:IsoMaker_buildDone) {
                    try { $script:IsoMaker_buildDone.Dispose() } catch {}
                    $script:IsoMaker_buildDone = $null
                }
                if ($null -ne $script:IsoMaker_hashPS) { try { $script:IsoMaker_hashPS.Stop(); $script:IsoMaker_hashPS.Dispose() } catch {}; $script:IsoMaker_hashPS = $null }
                if ($null -ne $script:IsoMaker_hashRS) { try { $script:IsoMaker_hashRS.Close(); $script:IsoMaker_hashRS.Dispose() } catch {}; $script:IsoMaker_hashRS = $null }
                $script:IsoMaker_hashHandle = $null

                & $script:IsoMaker_DisposeIsoProcess $true
                [void](& $script:IsoMaker_CaptureInterruptedBuildLog (Get-AIOString 'isomaker.build_interrupted_close') 'ISO_Build_INTERRUPTED')
                $script:IsoMaker_outQueue = $null
                $script:IsoMaker_errQueue = $null
                & $script:IsoMaker_CleanupInjectedFiles
                [void](& $script:IsoMaker_FinalizeIsoOutput $false)
            }
        }
        if (-not $e.Cancel) {
            # Cleanup de runspaces de analisis en background (DISM y Tamano) solo si el cierre procede.
            foreach ($t in @($script:IsoMaker_sizeTimer, $script:IsoMaker_dismTimer)) {
                if ($null -ne $t) { try { $t.Stop(); $t.Dispose() } catch {} }
            }
            foreach ($p in @($script:IsoMaker_sizePS, $script:IsoMaker_dismPS)) {
                if ($null -ne $p) { try { $p.Stop(); $p.Dispose() } catch {} }
            }
            foreach ($r in @($script:IsoMaker_sizeRS, $script:IsoMaker_dismRS)) {
                if ($null -ne $r) { try { $r.Close(); $r.Dispose() } catch {} }
            }
            $script:IsoMaker_sizeTimer = $null; $script:IsoMaker_dismTimer = $null
            $script:IsoMaker_sizePS    = $null; $script:IsoMaker_dismPS    = $null
            $script:IsoMaker_sizeRS    = $null; $script:IsoMaker_dismRS    = $null

            # El hash se ejecuta despues de que oscdimg termina; por eso debe limpiarse
            # incluso cuando ya no existe un proceso de compilacion activo.
            if ($null -ne $script:IsoMaker_hashTimer) {
                try { $script:IsoMaker_hashTimer.Stop(); $script:IsoMaker_hashTimer.Dispose() } catch {}
                $script:IsoMaker_hashTimer = $null
            }
            if ($null -ne $script:IsoMaker_hashPS) { try { $script:IsoMaker_hashPS.Stop(); $script:IsoMaker_hashPS.Dispose() } catch {}; $script:IsoMaker_hashPS = $null }
            if ($null -ne $script:IsoMaker_hashRS) { try { $script:IsoMaker_hashRS.Close(); $script:IsoMaker_hashRS.Dispose() } catch {}; $script:IsoMaker_hashRS = $null }
            $script:IsoMaker_hashHandle = $null

            if ($null -ne $script:IsoMaker_pollTimer) {
                try { $script:IsoMaker_pollTimer.Stop(); $script:IsoMaker_pollTimer.Dispose() } catch {}
                $script:IsoMaker_pollTimer = $null
            }
            if ($null -ne $script:IsoMaker_buildDone) {
                try { $script:IsoMaker_buildDone.Dispose() } catch {}
                $script:IsoMaker_buildDone = $null
            }

            & $script:IsoMaker_DisposeIsoProcess $false
            & $script:IsoMaker_CleanupInjectedFiles
            [void](& $script:IsoMaker_FinalizeIsoOutput $false)

            # Detener Timer de animacion; su liberacion y la de ToolTip/Fonts ocurren en el finally exterior.
            if ($null -ne $cdTimer) { try { $cdTimer.Stop() } catch {} }
            Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Sesion finalizada. Formulario cerrado por el usuario."
        }
    })

    # ------------------------------------------------------------------
    # 9. Mostrar y limpiar
    # ------------------------------------------------------------------
        if (Get-Command -Name 'Initialize-AIOFormToolTips' -ErrorAction SilentlyContinue) { Initialize-AIOFormToolTips -Form $form -ToolTip $uiToolTip }
        $form.ShowDialog() | Out-Null
        $form.Dispose()
        [GC]::Collect()
    } catch {
        $startupError = $_.Exception.Message
        Write-IsoMakerLog -LogLevel ERROR -Message "ISO_Maker: Error fatal durante el inicio o ejecucion de la interfaz: $startupError | $($_.ScriptStackTrace)"
        try {
            if ($null -ne $form -and -not $form.IsDisposed) { $form.Dispose() }
        } catch {}
        try {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'isomaker.startup_err_body' $startupError),
                (Get-AIOString 'isomaker.startup_err_title'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error
            ) | Out-Null
        } catch {
            Write-Warning (Get-AIOString 'isomaker.warn_startup_err' $startupError)
        }
    } finally {
        try {
            if ($null -ne $form -and -not $form.IsDisposed) { $form.Dispose() }
        } catch {}
        if ($null -ne $cdTimer) { try { $cdTimer.Stop(); $cdTimer.Dispose() } catch {}; $cdTimer = $null }
        if ($null -ne $uiToolTip) { try { $uiToolTip.Dispose() } catch {}; $uiToolTip = $null }
        foreach ($font in $ownedFonts) {
            if ($null -ne $font) { try { $font.Dispose() } catch {} }
        }
        Write-IsoMakerLog -LogLevel INFO -Message "ISO_Maker: Control devuelto al menu principal."
    }
}