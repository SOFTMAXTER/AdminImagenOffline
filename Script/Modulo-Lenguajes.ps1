<#
.SYNOPSIS
    Integra idiomas y crea medios multilingues de Windows 10/11.
.DESCRIPTION
    Modulo complementario para AdminImagenOffline. Implementa un flujo
    transaccional de mantenimiento para medios de instalacion extraidos:

      - Detecta install.wim o convierte install.esd a WIM antes del servicio.
      - Permite seleccionar uno, varios o todos los indices de install.wim.
      - Detecta automaticamente paquetes de idioma/FOD CAB/ESD y sus metadatos (LXP APPX queda fuera de este flujo CBS).
      - Detecta componentes Language Features on Demand por identidad CBS.
      - Detecta automaticamente el ADK y el complemento de Windows PE.
      - Combina los paquetes WinPE instalados con el repositorio seleccionado.
      - Valida idioma, arquitectura y familia de build antes de modificar el medio.
      - Obtiene bases CBS de cada indice WIM/ESD y consulta aplicabilidad antes de integrar, sin tablas de builds.
      - Aplaza la limpieza si hay operaciones pendientes o no se puede consultar su estado.
      - Distingue paquetes WinPE encontrados de los realmente compatibles con el medio.
      - Diagnostica por separado paquetes WinPE encontrados, compatibles e incompatibles.
      - Integra paquetes de idioma antes de sus componentes dependientes.
      - Integra componentes linguisticos en un orden estable y verificable.
      - Actualiza winre.wim sin reutilizar una copia incompatible entre ediciones.
      - Actualiza opcionalmente todos los indices de boot.wim.
      - Sincroniza archivos localizados de Setup y genera lang.ini.
      - Estrategia WinPE: lp.cab y satelites localizados solo cuando el paquete neutral esta realmente instalado en el indice.
      - Copia lang.ini y recursos MUI de Setup dentro del indice de instalacion de boot.wim.
      - Verifica /Get-Intl, paquetes CBS, lang.ini y recursos MUI antes y despues de guardar boot.wim.
      - Impide declarar exito si el selector inicial de Windows Setup no queda realmente multilingue.
      - Si no hay WinPE Add-on compatible, aplica el modo de compatibilidad: lang.ini y recursos MUI en el indice Setup, sin afirmar que WinPE completo fue traducido.
      - El modo FullWinPE exige lp.cab para cada idioma; para ja/ko/zh tambien exige WinPE-FontSupport.
      - Sin WinPE completo, los idiomas de Asia oriental reutilizan fuentes capturadas desde install.wim en el indice Setup de boot.wim mediante el modo de compatibilidad integrado.
      - Identifica el indice Setup por metadatos, paquetes Setup-Client/Server/ASZ, setup.exe, winpeshl.ini y fallback seguro al indice 2.
      - La verificacion final revisa solamente los indices de boot.wim realmente modificados.
      - Permite conservar el idioma actual o establecer uno nuevo como predeterminado.
      - Exporta solo la edicion seleccionada cuando se elige un unico indice.
      - Reconstruye WIM con compresion maxima y reemplazo atomico real en el volumen de destino.
      - Crea un respaldo Preflight validado antes de la primera modificacion.
      - Muestra un resumen obligatorio del respaldo y progreso SHA-256 compacto.
      - Usa AdminImagenOffline_Backup junto al medio, igual que el modulo de actualizaciones.
      - Puede restaurar el medio desde un respaldo creado por este modulo.
      - Registra la salida de DISM, genera reportes JSON/HTML y un diagnostico ZIP.
      - Maneja codigos HRESULT sin conversiones incompatibles con Windows PowerShell 5.1.
      - Registra montajes antes de DISM para garantizar descarte y recuperacion tras errores.
      - No depende de 7-Zip: usa expand.exe para CAB y DISM para contenedores ESD.
      - Optimiza enumeracion, hashes, metadatos, copias verificadas y escritura atomica sin paralelizar WIM.
      - Al finalizar correctamente, recuerda aplicar el modulo de Actualizaciones.

    Estructura recomendada del repositorio:

        Lenguajes\
        |-- LanguagePacks\
        |   |-- x64\
        |   `-- x86\
        |-- FeaturesOnDemand\
        |   |-- x64\
        |   `-- x86\
        `-- WinPE\
            |-- amd64\WinPE_OCs\
            `-- x86\WinPE_OCs\

    Tambien se admite una carpeta plana. La clasificacion se realiza mediante
    nombres, estructura y metadatos internos de los paquetes.
.NOTES
    Implementacion original para AdminImagenOffline.
.AUTHOR
    SOFTMAXTER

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
#>

$script:AIOLangNativeSystemDirectory = if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) { Join-Path $env:SystemRoot 'Sysnative' } else { Join-Path $env:SystemRoot 'System32' }
$script:AIOLangSystemDismPath = Join-Path $script:AIOLangNativeSystemDirectory 'dism.exe'
$script:AIOLangDismPath = $script:AIOLangSystemDismPath
$script:AIOLangDismSource = 'Sistema'
$script:AIOLangHResultNotApplicable = [uint32]2148468766 # 0x800F081E
$script:AIOLangAdkInfo = $null
$script:AIOLangExpandPath = Join-Path $script:AIOLangNativeSystemDirectory 'expand.exe'
$script:AIOLangSessionRoot = $null
$script:AIOLangDismTranscript = $null
$script:AIOLangCurrentPhase = if (Get-Command -Name Get-AIOString -ErrorAction SilentlyContinue) { Get-AIOString 'lenguajes.phase_init' } else { 'Inicialización' }
$script:AIOLangLastDiagnosticPath = $null
$script:AIOLangLastPersistentLogPath = $null
$script:AIOLangLastTerminalState = $null
$script:AIOLangMountedPaths = New-Object System.Collections.ArrayList
$script:AIOLangOperationLog = New-Object System.Collections.ArrayList
$script:AIOLangPackageMetadataCache = @{}
$script:AIOLangImageServicingCache = @{}
$script:AIOLangWimlibPath = $null
$script:AIOLangApplicationRoot = Split-Path -Parent $PSScriptRoot
$script:AIOLangReportsRoot = Join-Path $script:AIOLangApplicationRoot 'Reportes\Idiomas'
$script:AIOLangDiagnosticsRoot = Join-Path $script:AIOLangApplicationRoot 'Reportes\Diagnosticos\Idiomas'
$script:AIOLangFileHashCache = @{}
$script:AIOLangRepositoryInventoryCache = @{}
$script:AIOLangOptimizationStats = [ordered]@{
    HashCacheHits = 0
    HashCacheMisses = 0
    MetadataCacheHits = 0
    RepositoryCacheHits = 0
}


# Politicas centralizadas para reducir mantenimiento disperso. Las fronteras de
# compatibilidad se basan en metadatos reales; estas tablas solo normalizan
# alias y excepciones de producto/edicion conocidas.
$script:AIOLangPolicy = [ordered]@{
    ArchitectureAliases = [ordered]@{
        x86   = @('0', 'x86', 'i386', 'i686')
        x64   = @('9', 'x64', 'amd64', 'x86_64')
        arm64 = @('12', 'arm64', 'aarch64')
        arm   = @('5', 'arm')
    }
    WinPEFolderMap = [ordered]@{
        x64   = 'amd64'
        x86   = 'x86'
        arm64 = 'arm64'
        arm   = 'arm'
    }
    RestrictedMultilingualEditionPattern = '(?i)(SingleLanguage|CountrySpecific)'
    EastAsianLocales = @('ja-JP','ko-KR','zh-CN','zh-HK','zh-TW')
    WinPEFontSupportPatterns = @('WinPE-FontSupport','FontSupport')
    EastAsianFontFiles = [ordered]@{
        'ja-jp' = @('meiryo.ttc','msgothic.ttc')
        'ko-kr' = @('malgun.ttf','gulim.ttc')
        'zh-cn' = @('msyh.ttc','mingliub.ttc','simsun.ttc','msyhl.ttc')
        'zh-hk' = @('msjh.ttc','mingliub.ttc','simsun.ttc')
        'zh-tw' = @('msjh.ttc','mingliub.ttc','simsun.ttc')
    }
    ProductPatterns = [ordered]@{
        Server = '(?i)(server-languagepack|servercore|windows-server|winpe-setup-server)'
        Client = '(?i)(client-languagepack|windows-client|winpe-setup-client)'
        WinPE  = '(?i)(winpe[_/-]|winpe-)'
    }
    WinPEPriorityRules = @(
        [pscustomobject]@{ Pattern = '(?:^|[-_])lp(?:[._-]|$)|common-foundation'; Priority = 10 },
        [pscustomobject]@{ Pattern = 'rejuv|storagewmi|hta|winpe-srt'; Priority = 20 },
        [pscustomobject]@{ Pattern = 'enhancedstorage|scripting|securestartup|wds-tools|winpe-wmi'; Priority = 30 },
        [pscustomobject]@{ Pattern = 'winpe-setup'; Priority = 40 }
    )
    FodPriorityRules = @(
        [pscustomobject]@{ Pattern = 'languagefeatures-basic'; Priority = 10 },
        [pscustomobject]@{ Pattern = 'languagefeatures-fonts'; Priority = 20 },
        [pscustomobject]@{ Pattern = 'languagefeatures-(texttospeech|handwriting|ocr|speech)|internationalfeatures'; Priority = 30 },
        [pscustomobject]@{ Pattern = 'ethernet|wifi'; Priority = 40 },
        [pscustomobject]@{ Pattern = 'mspaint|notepad|powershell-ise|internetexplorer'; Priority = 50 },
        [pscustomobject]@{ Pattern = 'snippingtool|stepsrecorder|wordpad|printing'; Priority = 60 },
        [pscustomobject]@{ Pattern = 'mediaplayer|wmic|terminalservices|virtualmachineplatform'; Priority = 70 },
        [pscustomobject]@{ Pattern = 'projfs|telnet|tftp|vbscript|winocr|smbdirect|simpletcp|senseclient|enterpriseclientsync|directoryservices'; Priority = 80 },
        [pscustomobject]@{ Pattern = 'servercorefonts'; Priority = 90 }
    )
    SetupCoreMui = @('setup.exe.mui','setupplatform.exe.mui','w32uires.dll.mui','winsetup.dll.mui','spwizres.dll.mui')
    SetupLocalizedFiles = @(
        'appraiser.dll.mui','arunres.dll.mui','cmisetup.dll.mui','compatctrl.dll.mui',
        'compatprovider.dll.mui','deployprovider.dll.mui','dism.exe.mui','dismapi.dll.mui',
        'dismcore.dll.mui','dismprov.dll.mui','folderprovider.dll.mui','imagingprovider.dll.mui',
        'input.dll.mui','logprovider.dll.mui','mediasetupuimgr.dll.mui','nlsbres.dll.mui',
        'osimageprovider.dll.mui','pnpibs.dll.mui','reagent.dll.mui','rollback.exe.mui',
        'setup.exe.mui','setupcompat.dll.mui','setupcore.dll.mui','setupmgr.dll.mui',
        'setupplatform.exe.mui','setupprep.exe.mui','smiengine.dll.mui','spwizres.dll.mui',
        'upgloader.dll.mui','uxlibres.dll.mui','vhdprovider.dll.mui','w32uires.dll.mui',
        'wdsclient.dll.mui','wdsimage.dll.mui','wimgapi.dll.mui','wimprovider.dll.mui',
        'windlp.dll.mui','winsetup.dll.mui','reagent.adml'
    )
    SetupLocalizedRtf = @('vofflps.rtf','credits.rtf','oobe_help_opt_in_details.rtf')
}

function Test-AIOLangPolicyPatternSet {
    [CmdletBinding()]
    param(
        [AllowNull()] [string]$Text,
        [Parameter(Mandatory = $true)] [string[]]$Patterns
    )

    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    foreach ($pattern in @($Patterns)) {
        if ([string]::IsNullOrWhiteSpace([string]$pattern)) { continue }
        if ($Text -match [string]$pattern) { return $true }
    }
    return $false
}

function Write-AIOLangLog {
    [CmdletBinding()]
    param(
        [ValidateSet('INFO', 'ACTION', 'WARN', 'ERROR')]
        [string]$Level = 'INFO',

        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    if (Get-Command Write-Log -ErrorAction SilentlyContinue) {
        try { Write-Log -LogLevel $Level -Message "Idiomas: $Message" }
        catch {}
    }
}

function Write-AIOLangWrappedHost {
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)]
        [AllowEmptyString()]
        [AllowNull()]
        [string[]]$Text,

        [Parameter(Mandatory = $false)]
        [Alias('Color')]
        [string]$ForegroundColor = '',

        [Parameter(Mandatory = $false)]
        [string]$BackgroundColor = '',

        [Parameter(Mandatory = $false)]
        [int]$Indent = 0,

        [Parameter(Mandatory = $false)]
        [string]$FirstPrefix = '',

        [Parameter(Mandatory = $false)]
        [string]$NextPrefix = '',

        [Parameter(Mandatory = $false)]
        [int]$MaxWidth = 0,

        [Parameter(Mandatory = $false)]
        [switch]$NoAutoHang
    )

    if (Get-Command -Name Write-AIOWrappedHost -ErrorAction SilentlyContinue) {
        Write-AIOWrappedHost @PSBoundParameters
        return
    }
    if ($null -eq $Text -or $Text.Count -eq 0) { return }
    $whParams = @{}
    if (-not [string]::IsNullOrWhiteSpace($ForegroundColor)) { $whParams['ForegroundColor'] = $ForegroundColor }
    if (-not [string]::IsNullOrWhiteSpace($BackgroundColor)) { $whParams['BackgroundColor'] = $BackgroundColor }
    $prefix = if ($PSBoundParameters.ContainsKey('FirstPrefix')) { $FirstPrefix } elseif ($Indent -gt 0) { ' ' * $Indent } else { '' }
    foreach ($line in $Text) {
        Write-Host ("$prefix$line") @whParams
    }
}

function Add-AIOLangOperation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Phase,
        [Parameter(Mandatory = $true)] [string]$Context,
        [Parameter(Mandatory = $true)] [string]$State,
        [AllowNull()] [object]$Details
    )

    [void]$script:AIOLangOperationLog.Add([pscustomobject]@{
        Timestamp = (Get-Date).ToString('o')
        Phase     = $Phase
        Context   = $Context
        State     = $State
        Details   = $Details
    })
}

function Wait-AIOLangUser {
    [CmdletBinding()]
    param(
        [string]$Message = ''
    )
    if ([string]::IsNullOrWhiteSpace($Message)) { $Message = Get-AIOString 'lenguajes.press_enter_module' }

    try {
        [void](Read-Host "`n$Message")
    }
    catch {
        # Un host no interactivo no debe ocultar el resumen ni provocar otro error.
        Start-Sleep -Seconds 2
    }
}

function Initialize-AIOLangTerminalState {
    [CmdletBinding()]
    param()

    $script:AIOLangLastTerminalState = [pscustomobject]@{
        Status               = 'NotStarted'
        Phase                = (Get-AIOString 'lenguajes.phase_init')
        Message              = $null
        MediaRoot            = $null
        BackupRoot           = $null
        ReportJson           = $null
        ReportHtml           = $null
        DiagnosticPath       = $null
        LogPath              = $null
        MediaMutationStarted = $false
        RestorationStatus    = (Get-AIOString 'actualizaciones.restore_status_none')
        RestorationState     = 'None'
        CompletedTargets     = [object[]]@()
        ErrorLine            = $null
        ErrorCode            = $null
    }
    return $script:AIOLangLastTerminalState
}

function Show-AIOLangTerminalSummary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Success', 'Failed', 'Cancelled')]
        [string]$Status,
        [AllowNull()] [string]$Message
    )

    $state = $script:AIOLangLastTerminalState
    if (-not $state) { $state = Initialize-AIOLangTerminalState }
    $state.Status = $Status
    if (-not [string]::IsNullOrWhiteSpace($Message)) { $state.Message = $Message }

    $title = switch ($Status) {
        'Success'   { Get-AIOString 'lenguajes.term_title_success' }
        'Failed'    { Get-AIOString 'lenguajes.term_title_failed' }
        'Cancelled' { Get-AIOString 'lenguajes.term_title_cancelled' }
    }
    $color = switch ($Status) {
        'Success'   { 'Green' }
        'Failed'    { 'Red' }
        'Cancelled' { 'Yellow' }
    }

    Write-Host "`n=======================================================" -ForegroundColor $color
    Write-Host (" {0}" -f $title) -ForegroundColor $color
    Write-Host '=======================================================' -ForegroundColor $color
    if ($state.Message) { Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.state_msg' $state.Message) -ForegroundColor White }
    if ($state.Phase) { Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.state_phase' $state.Phase) -ForegroundColor White }
    if ($state.MediaRoot) { Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.state_media' $state.MediaRoot) -ForegroundColor White }
    Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.state_mutated' ([bool]$state.MediaMutationStarted)) -ForegroundColor White
    $notRequiredText = Get-AIOString 'actualizaciones.restore_status_none'
    $restorationState = if ($state.PSObject.Properties['RestorationState']) { [string]$state.RestorationState } else { '' }
    if ($Status -eq 'Failed' -or ($state.RestorationStatus -ne $notRequiredText -and $state.RestorationStatus -ne 'No requerida')) {
        $restoreColor = if ($restorationState -eq 'Restored' -or $state.RestorationStatus -like 'Restaurado*' -or $state.RestorationStatus -like 'Restored*') { 'Green' } elseif ($restorationState -eq 'Failed' -or $state.RestorationStatus -like 'Fallo*' -or $state.RestorationStatus -like 'Failed*') { 'Red' } else { 'Yellow' }
        Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.state_restore' $state.RestorationStatus) -ForegroundColor $restoreColor
    }
    if ($state.BackupRoot) { Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.state_backup' $state.BackupRoot) -ForegroundColor Gray }
    if ($state.ReportJson) { Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.state_json' $state.ReportJson) -ForegroundColor Gray }
    if ($state.ReportHtml) { Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.state_html' $state.ReportHtml) -ForegroundColor Gray }
    if ($state.DiagnosticPath) { Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.state_diag' $state.DiagnosticPath) -ForegroundColor Yellow }
    if ($state.LogPath) { Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.state_dism_log' $state.LogPath) -ForegroundColor DarkGray }
    if ($state.ErrorLine) { Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.state_line' $state.ErrorLine) -ForegroundColor DarkRed }
    if ($state.ErrorCode) { Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.state_code' $state.ErrorCode) -ForegroundColor DarkRed }

    $completed = @($state.CompletedTargets | Where-Object { $null -ne $_ })
    if ($completed.Count -gt 0) {
        Write-Host (Get-AIOString 'actualizaciones.ops_completed') -ForegroundColor Cyan
        foreach ($item in @($completed | Select-Object -First 10)) {
            Write-AIOLangWrappedHost "   [OK] $item" -ForegroundColor Green
        }
        if ($completed.Count -gt 10) {
            Write-Host (Get-AIOString 'actualizaciones.ops_more' ($completed.Count - 10)) -ForegroundColor DarkGray
        }
    }
}

function Select-AIOLangFolder {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Title
    )

    if (Get-Command Select-PathDialog -ErrorAction SilentlyContinue) {
        return Select-PathDialog -DialogType Folder -Title $Title
    }

    $dialog = $null
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
        $dialog.Description = $Title
        if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            return $dialog.SelectedPath
        }
    }
    catch {
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.gui_selector_err' $_.Exception.Message) -ForegroundColor Yellow
    }
    finally {
        if ($dialog) { $dialog.Dispose() }
    }

    $manual = ([string](Read-Host $Title)).Trim().Trim('"')
    if ([string]::IsNullOrWhiteSpace($manual)) { return $null }
    return $manual
}

function Read-AIOLangYesNo {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Prompt,
        [Nullable[bool]]$Default = $null
    )

    # Si Default tiene valor ($true/$false), ENTER acepta ese valor;
    # cuando es $null, exige S/Si/Y/Yes o N/No de forma explicita.
    $recommendation = if ($null -eq $Default) {
        ''
    }
    elseif ([bool]$Default) {
        Get-AIOString 'actualizaciones.yn_rec_yes'
    }
    else {
        Get-AIOString 'actualizaciones.yn_rec_no'
    }

    while ($true) {
        $answer = ([string](Read-Host (Get-AIOString 'actualizaciones.yn_prompt_fmt' $Prompt $recommendation))).Trim().ToUpperInvariant()
        if ($answer -in @('S', 'SI', 'SÍ', 'Y', 'YES')) { return $true }
        if ($answer -in @('N', 'NO')) { return $false }

        if ([string]::IsNullOrWhiteSpace($answer)) {
            if ($null -ne $Default) { return [bool]$Default }
            Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.yn_explicit') -ForegroundColor Yellow
        }
        else {
            Write-Host (Get-AIOString 'actualizaciones.yn_invalid') -ForegroundColor Red
        }
    }
}

function Format-AIOLangByteSize {
    [CmdletBinding()]
    param([long]$Bytes)

    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N2} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N2} KB' -f ($Bytes / 1KB)) }
    return "$Bytes B"
}

function Initialize-AIOLangDirectory {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Path,
        [switch]$Empty
    )

    if ($Empty -and (Test-Path -LiteralPath $Path)) {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
    }
    if (-not (Test-Path -LiteralPath $Path)) {
        [void](New-Item -Path $Path -ItemType Directory -Force -ErrorAction Stop)
    }
}

function Test-AIOLangAdministrator {
    [CmdletBinding()]
    param()

    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    catch { return $false }
}

function Convert-AIOLangArchitectureName {
    [CmdletBinding()]
    param([AllowNull()] [object]$Architecture)

    $value = ([string]$Architecture).Trim().ToLowerInvariant()
    if ([string]::IsNullOrWhiteSpace($value)) { return 'Unknown' }

    foreach ($entry in $script:AIOLangPolicy.ArchitectureAliases.GetEnumerator()) {
        if ($value -in @($entry.Value)) { return [string]$entry.Key }
    }
    return $value
}


function Convert-AIOLangExitCodeToUInt32 {
    [CmdletBinding()]
    param([int]$ExitCode)

    if ($ExitCode -lt 0) { return [uint32]([int64]$ExitCode + 4294967296) }
    return [uint32]$ExitCode
}

function Get-AIOLangExitCodeText {
    [CmdletBinding()]
    param([int]$ExitCode)

    $code = Convert-AIOLangExitCodeToUInt32 -ExitCode $ExitCode
    switch ($code) {
        0          { return (Get-AIOString 'lenguajes.exit_0') }
        2          { return (Get-AIOString 'lenguajes.exit_2') }
        3          { return (Get-AIOString 'lenguajes.exit_3') }
        5          { return (Get-AIOString 'lenguajes.exit_5') }
        32         { return (Get-AIOString 'lenguajes.exit_32') }
        87         { return (Get-AIOString 'lenguajes.exit_87') }
        112        { return (Get-AIOString 'lenguajes.exit_112') }
        123        { return (Get-AIOString 'lenguajes.exit_123') }
        740        { return (Get-AIOString 'lenguajes.exit_740') }
        3010       { return (Get-AIOString 'lenguajes.exit_3010') }
        2147942402 { return (Get-AIOString 'lenguajes.exit_2') } # 0x80070002
        2147942403 { return (Get-AIOString 'lenguajes.exit_3') } # 0x80070003
        2147942405 { return (Get-AIOString 'lenguajes.exit_5') } # 0x80070005
        2147942432 { return (Get-AIOString 'lenguajes.exit_80070020') } # 0x80070020
        2147942512 { return (Get-AIOString 'lenguajes.exit_80070070') } # 0x80070070
        2148468741 { return (Get-AIOString 'lenguajes.exit_800f0805') } # 0x800F0805
        2148468766 { return (Get-AIOString 'lenguajes.exit_800f081e') } # 0x800F081E
        2148468771 { return (Get-AIOString 'lenguajes.exit_800f0823') } # 0x800F0823
        2148468773 { return (Get-AIOString 'lenguajes.exit_800f0825') } # 0x800F0825
        2148468784 { return (Get-AIOString 'lenguajes.exit_800f0830') } # 0x800F0830
        2148468785 { return (Get-AIOString 'lenguajes.exit_800f0831') } # 0x800F0831
        2148468998 { return (Get-AIOString 'lenguajes.exit_800f0906') } # 0x800F0906
        2148469076 { return (Get-AIOString 'lenguajes.exit_800f0954') } # 0x800F0954
        3242328343 { return (Get-AIOString 'lenguajes.exit_c1420117') } # 0xC1420117
        default    { return (Get-AIOString 'lenguajes.exit_unknown') }
    }
}

function ConvertTo-AIOLangNativeArgument {
    [CmdletBinding()]
    param([AllowEmptyString()] [string]$Argument)

    if ($null -eq $Argument -or $Argument.Length -eq 0) { return '""' }
    if ($Argument -notmatch '[\s"]') { return $Argument }

    $builder = New-Object System.Text.StringBuilder
    $backslash = [char]92
    [void]$builder.Append('"')
    $slashes = 0

    foreach ($character in $Argument.ToCharArray()) {
        if ($character -eq $backslash) {
            $slashes++
            continue
        }
        if ($character -eq '"') {
            if ($slashes -gt 0) {
                [void]$builder.Append(($backslash.ToString() * ($slashes * 2)))
            }
            [void]$builder.Append($backslash)
            [void]$builder.Append('"')
            $slashes = 0
            continue
        }
        if ($slashes -gt 0) {
            [void]$builder.Append(($backslash.ToString() * $slashes))
            $slashes = 0
        }
        [void]$builder.Append($character)
    }

    if ($slashes -gt 0) {
        [void]$builder.Append(($backslash.ToString() * ($slashes * 2)))
    }
    [void]$builder.Append('"')
    return $builder.ToString()
}

function Add-AIOLangDismTranscriptLine {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [AllowEmptyString()] [AllowNull()] [string]$Line)

    if (-not $script:AIOLangDismTranscript) { return }
    try {
        if ($null -eq $Line) { $Line = '' }
        ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $Line) |
            Out-File -LiteralPath $script:AIOLangDismTranscript -Append -Encoding utf8
    }
    catch {}
}


function Invoke-AIOLangDism {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string[]]$Arguments,
        [Parameter(Mandatory = $true)] [string]$Context,
        [int[]]$SuccessCodes = @(0, 3010),
        [switch]$AllowNotApplicable,
        [switch]$NoThrow,
        [switch]$Quiet
    )

    if (-not (Test-Path -LiteralPath $script:AIOLangDismPath -PathType Leaf)) {
        throw (Get-AIOString 'errors.e434' -FormatArgs @($script:AIOLangDismPath))
    }

    $safeContext = ($Context -replace '[^A-Za-z0-9_.-]', '_')
    if ($safeContext.Length -gt 72) { $safeContext = $safeContext.Substring(0, 72) }
    $isTempDismLog = $false
    $dismLog = if ($script:AIOLangSessionRoot) {
        Join-Path $script:AIOLangSessionRoot ("DISM_{0}_{1}.log" -f (Get-Date -Format 'HHmmssfff'), $safeContext)
    }
    else {
        $isTempDismLog = $true
        Join-Path $env:TEMP ("AIO_LANG_DISM_{0}.log" -f [guid]::NewGuid().ToString('N'))
    }

    $effectiveArguments = @('/English') + $Arguments
    if (@($effectiveArguments | Where-Object { $_ -match '^/LogPath:' }).Count -eq 0) {
        $effectiveArguments += "/LogPath:$dismLog"
    }
    else {
        $isTempDismLog = $false
    }

    Write-AIOLangLog -Level ACTION -Message "$Context | dism.exe $($effectiveArguments -join ' ')"
    Add-AIOLangDismTranscriptLine -Line ("INICIO | {0} | dism.exe {1}" -f $Context, ($effectiveArguments -join ' '))
    if (-not $Quiet) { Write-Host "`n>> $Context" -ForegroundColor Cyan }

    $nativeArgumentLine = (@($effectiveArguments | ForEach-Object {
        ConvertTo-AIOLangNativeArgument -Argument ([string]$_)
    }) -join ' ')

    $captured = New-Object System.Collections.Generic.List[string]
    $process = $null
    $dismSucceeded = $false
    try {
        try {
            $startInfo = New-Object System.Diagnostics.ProcessStartInfo
            $startInfo.FileName = $script:AIOLangDismPath
            $startInfo.Arguments = $nativeArgumentLine
            $startInfo.UseShellExecute = $false
            $startInfo.CreateNoWindow = [bool]$Quiet
            if ($Quiet) {
                $startInfo.RedirectStandardOutput = $true
                $startInfo.RedirectStandardError = $true
            }

            $process = New-Object System.Diagnostics.Process
            $process.StartInfo = $startInfo
            if (-not $process.Start()) { throw (Get-AIOString 'errors.e498') }

            $stdoutTask = $null
            $stderrTask = $null
            if ($Quiet) {
                $stdoutTask = $process.StandardOutput.ReadToEndAsync()
                $stderrTask = $process.StandardError.ReadToEndAsync()
            }

            $process.WaitForExit()
            $exitCode = [int]$process.ExitCode
            if ($Quiet) {
                $stdout = $stdoutTask.Result
                $stderr = $stderrTask.Result
                foreach ($line in @($stdout -split "`r?`n") + @($stderr -split "`r?`n")) {
                    if (-not [string]::IsNullOrWhiteSpace($line)) {
                        [void]$captured.Add($line.TrimEnd())
                    }
                }
            }
        }
        catch {
            $message = Get-AIOString 'lenguajes.dism_start_err' $Context $_.Exception.Message
            Write-AIOLangLog -Level ERROR -Message $message
            Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context $Context -State 'FailedToStart' -Details $message
            if (-not $NoThrow) { throw $message }
            return [pscustomobject]@{
                Success = $false; State = 'FailedToStart'; ExitCode = -1; UnsignedCode = [uint32]::MaxValue
                Output = [string[]]$captured.ToArray(); LogPath = $dismLog; Context = $Context
            }
        }
        finally {
            if ($process) {
                try {
                    if (-not $process.HasExited) {
                        $process.Kill()
                        [void]$process.WaitForExit(3000)
                    }
                }
                catch {}
                try { $process.Dispose() } catch {}
            }
        }

        $unsigned = Convert-AIOLangExitCodeToUInt32 -ExitCode $exitCode
        $notApplicable = ($unsigned -eq $script:AIOLangHResultNotApplicable)
        $success = ($exitCode -in $SuccessCodes) -or ($AllowNotApplicable -and $notApplicable)
        Add-AIOLangDismTranscriptLine -Line ("FIN | {0} | Codigo={1} | Hex=0x{2}" -f $Context, $exitCode, ('{0:X8}' -f $unsigned))

        if ($success) {
            $dismSucceeded = $true
            $state = if ($notApplicable) { 'NotApplicable' } else { 'Success' }
            $level = if ($notApplicable) { 'WARN' } else { 'INFO' }
            Write-AIOLangLog -Level $level -Message "$Context finalizo con codigo $exitCode."
            Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context $Context -State $state -Details @{ ExitCode = $exitCode; LogPath = $dismLog }
            return [pscustomobject]@{
                Success = $true; State = $state; ExitCode = $exitCode; UnsignedCode = $unsigned
                Output = [string[]]$captured.ToArray(); LogPath = $dismLog; Context = $Context
            }
        }

        $hexCode = '0x{0:X8}' -f $unsigned
        $description = Get-AIOLangExitCodeText -ExitCode $exitCode
        $message = Get-AIOString 'lenguajes.err_dism_failed' $Context $exitCode $hexCode $description
        Write-AIOLangLog -Level ERROR -Message $message
        Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context $Context -State 'Failed' -Details @{ ExitCode = $exitCode; HexCode = $hexCode; Description = $description; LogPath = $dismLog }
        if (-not $NoThrow) { throw $message }

        return [pscustomobject]@{
            Success = $false; State = 'Failed'; ExitCode = $exitCode; UnsignedCode = $unsigned
            Output = [string[]]$captured.ToArray(); LogPath = $dismLog; Context = $Context
        }
    }
    finally {
        if ($isTempDismLog -and (Test-Path -LiteralPath $dismLog -PathType Leaf)) {
            if (-not $dismSucceeded -and $script:logDir -and (Test-Path -LiteralPath $script:logDir -PathType Container)) {
                try {
                    Copy-Item -LiteralPath $dismLog -Destination (Join-Path $script:logDir ([System.IO.Path]::GetFileName($dismLog))) -Force -ErrorAction SilentlyContinue
                } catch {}
            }
            Remove-Item -LiteralPath $dismLog -Force -ErrorAction SilentlyContinue
        }
    }
}

function Assert-AIOLangNoMountedImages {
    [CmdletBinding()]
    param()

    if ($Script:IMAGE_MOUNTED -and [int]$Script:IMAGE_MOUNTED -ne 0) {
        throw (Get-AIOString 'errors.e000')
    }

    # Consultar el mismo DISM elegido para el mantenimiento. Un fallo o una
    # salida desconocida no demuestra que sea seguro iniciar otro montaje.
    $result = Invoke-AIOLangDism -Arguments @('/Get-MountedImageInfo') -Context 'Comprobar montajes existentes' -SuccessCodes @(0) -Quiet
    if (-not $result.Success) { throw (Get-AIOString 'errors.e478') }
    $paths = @($result.Output | ForEach-Object {
        if ([string]$_ -match '(?i)^\s*Mount (?:Dir|Directory)\s*:\s*(.*?)\s*$') { $matches[1] }
    })
    if ($paths.Count -gt 0) {
        throw (Get-AIOString 'errors.e280' -FormatArgs @(($paths -join ', ')))
    }
    if (($result.Output -join "`n") -notmatch '(?im)^\s*No mounted images found\.?\s*$') {
        throw (Get-AIOString 'errors.e040')
    }
}

function Test-AIOLangMediaWritable {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$MediaRoot)

    $probe = Join-Path $MediaRoot ('.aio_lang_write_' + [guid]::NewGuid().ToString('N'))
    try {
        [System.IO.File]::WriteAllText($probe, 'test')
        Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
        return $true
    }
    catch {
        Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
        return $false
    }
}

function Clear-AIOLangReadOnlyAttribute {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    $current = [System.IO.File]::GetAttributes($Path)
    if (([int]$current -band [int][System.IO.FileAttributes]::ReadOnly) -eq 0) { return }
    $settableMask = [int](
        [System.IO.FileAttributes]::Hidden -bor
        [System.IO.FileAttributes]::System -bor
        [System.IO.FileAttributes]::Archive -bor
        [System.IO.FileAttributes]::Temporary -bor
        [System.IO.FileAttributes]::Offline -bor
        [System.IO.FileAttributes]::NotContentIndexed
    )
    $remaining = [int]$current -band $settableMask
    $newAttributes = if ($remaining -eq 0) { [System.IO.FileAttributes]::Normal } else { [System.IO.FileAttributes]$remaining }
    [System.IO.File]::SetAttributes($Path, $newAttributes)
}

function Mount-AIOLangImage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$ImagePath,
        [Parameter(Mandatory = $true)] [int]$Index,
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [string]$ScratchPath,
        [Parameter(Mandatory = $true)] [string]$Context,
        [switch]$ReadOnly
    )

    if ($MountPath -in $script:AIOLangMountedPaths) {
        throw (Get-AIOString 'errors.e169' -FormatArgs @($MountPath))
    }
    Initialize-AIOLangDirectory -Path $MountPath -Empty

    if (-not $ReadOnly) {
        Clear-AIOLangReadOnlyAttribute -Path $ImagePath
    }

    # Registrar antes de invocar DISM. Si DISM monta la imagen y una validacion
    # posterior falla, la rutina global de recuperacion aun podra descartarla.
    if ($MountPath -notin $script:AIOLangMountedPaths) {
        [void]$script:AIOLangMountedPaths.Add($MountPath)
    }

    try {
        $mountArguments = @(
            '/Mount-Image', "/ImageFile:$ImagePath", "/Index:$Index", "/MountDir:$MountPath", "/ScratchDir:$ScratchPath"
        )
        if ($ReadOnly) { $mountArguments += '/ReadOnly' }
        [void](Invoke-AIOLangDism -Arguments $mountArguments -Context $Context)
    }
    catch {
        # La ruta permanece registrada para Clear-AIOLangMountedImages. Si el
        # montaje nunca se creo, DISM devolvera un error controlado al descartar.
        throw
    }
}

function Dismount-AIOLangImage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [ValidateSet('Commit', 'Discard')] [string]$Mode,
        [Parameter(Mandatory = $true)] [string]$Context,
        [switch]$NoThrow
    )

    # --- INYECCIÓN DE SEGURIDAD: Liberación forzada de handles ---
    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    [GC]::Collect()

    $action = if ($Mode -eq 'Commit') { '/Commit' } else { '/Discard' }
    $arguments = @('/Unmount-Image', "/MountDir:$MountPath", $action)
    if ($Mode -eq 'Commit') { $arguments += '/CheckIntegrity' }
    
    $result = Invoke-AIOLangDism -Arguments $arguments -Context $Context -NoThrow:$NoThrow
    
    if ($result.Success) {
        [void]$script:AIOLangMountedPaths.Remove($MountPath)
        if (Test-Path -LiteralPath $MountPath) {
            Get-ChildItem -LiteralPath $MountPath -Force -ErrorAction SilentlyContinue |
                Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    return $result
}

function Clear-AIOLangMountedImages {
    [CmdletBinding()]
    param()

    foreach ($mountPath in @($script:AIOLangMountedPaths | Select-Object -Unique)) {
        try {
            $result = Dismount-AIOLangImage -MountPath $mountPath -Mode Discard -Context (Get-AIOString 'lenguajes.ctx_discard_pending' $mountPath) -NoThrow
            if ($result.Success) { continue }
        }
        catch { Write-AIOLangLog -Level WARN -Message "No se pudo desmontar '${mountPath}': $($_.Exception.Message)" }

        # Si /Mount-Image fallo antes de crear el montaje, solo liberar la
        # ruta cuando DISM confirme que ya no figura en su registro.
        try {
            $query = Invoke-AIOLangDism -Arguments @('/Get-MountedImageInfo') -Context "Comprobar montaje pendiente $mountPath" -SuccessCodes @(0) -Quiet -NoThrow
            if ($query.Success) {
                $mountedDirs = @($query.Output | ForEach-Object {
                    if ([string]$_ -match '(?i)^\s*Mount (?:Dir|Directory)\s*:\s*(.*?)\s*$') { $matches[1].Trim() }
                })
                $pending = @($mountedDirs | Where-Object {
                    ([string]$_).TrimEnd('\', '/') -ieq $mountPath.TrimEnd('\', '/')
                })
                if ($pending.Count -eq 0) {
                    [void]$script:AIOLangMountedPaths.Remove($mountPath)
                    continue
                }
            }
        }
        catch { Write-AIOLangLog -Level WARN -Message "No se pudo comprobar el estado de '${mountPath}': $($_.Exception.Message)" }
        Write-AIOLangLog -Level WARN -Message "Se conserva el montaje pendiente '$mountPath' y su carpeta de trabajo."
    }
    return ($script:AIOLangMountedPaths.Count -eq 0)
}

function Expand-AIOLangCabNative {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$CabPath,
        [Parameter(Mandatory = $true)] [string]$Destination,
        [string[]]$FilePatterns = @('*'),
        [switch]$AllowEmpty
    )

    if (-not (Test-Path -LiteralPath $script:AIOLangExpandPath -PathType Leaf)) {
        throw (Get-AIOString 'errors.e439' -FormatArgs @($script:AIOLangExpandPath))
    }
    if (-not (Test-Path -LiteralPath $CabPath -PathType Leaf)) {
        throw (Get-AIOString 'errors.e388' -FormatArgs @($CabPath))
    }

    Initialize-AIOLangDirectory -Path $Destination
    $before = @(Get-ChildItem -LiteralPath $Destination -Recurse -File -ErrorAction SilentlyContinue).Count
    $attempts = New-Object System.Collections.Generic.List[object]

    $previousErrorActionPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $PSNativeCommandUseErrorActionPreference = $false
    try {
        foreach ($filePattern in @($FilePatterns | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
            # No usar -i: expand.exe conserva la estructura de directorios del CAB.
            $global:LASTEXITCODE = 0
            $output = @(& $script:AIOLangExpandPath $CabPath ("-F:$filePattern") $Destination 2>&1 | ForEach-Object { [string]$_ })
            $exitCode = [int]$global:LASTEXITCODE
            [void]$attempts.Add([pscustomobject]@{
                Pattern  = $filePattern
                ExitCode = $exitCode
                Output   = [string[]]$output
            })
        }
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }

    $failedAttempts = @($attempts | Where-Object { $_.ExitCode -ne 0 })
    if ($failedAttempts.Count -gt 0) {
        $details = @($failedAttempts | ForEach-Object { "Patron '$($_.Pattern)' codigo $($_.ExitCode)" }) -join '; '
        throw (Get-AIOString 'errors.e626' -FormatArgs @($CabPath, $details))
    }

    $after = @(Get-ChildItem -LiteralPath $Destination -Recurse -File -ErrorAction SilentlyContinue).Count
    $extracted = [int]($after - $before)
    if ($extracted -le 0 -and -not $AllowEmpty) {
        $details = @($attempts | ForEach-Object { "Patron '$($_.Pattern)' codigo $($_.ExitCode)" }) -join '; '
        throw (Get-AIOString 'errors.e626' -FormatArgs @($CabPath, $details))
    }

    return [pscustomobject]@{
        ArchivePath    = $CabPath
        Destination    = $Destination
        ExtractedFiles = $extracted
        Attempts       = [object[]]$attempts.ToArray()
    }
}


function Get-AIOLangImageIndexes {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$ImagePath)

    $indexes = New-Object System.Collections.Generic.List[int]
    $query = Invoke-AIOLangDism -Arguments @('/Get-ImageInfo', "/ImageFile:$ImagePath") -Context "Inspeccionar imagen $([System.IO.Path]::GetFileName($ImagePath))" -Quiet -NoThrow
    if ($query.Success) {
        foreach ($line in @($query.Output)) {
            if ([string]$line -match '(?i)^\s*Index\s*:\s*(\d+)\s*$') {
                $index = [int]$matches[1]
                if ($index -gt 0 -and $index -notin $indexes) { [void]$indexes.Add($index) }
            }
        }
    }

    if ($indexes.Count -eq 0 -and (Get-Command Get-WindowsImage -ErrorAction SilentlyContinue)) {
        try {
            foreach ($image in @(Get-WindowsImage -ImagePath $ImagePath -ErrorAction Stop)) {
                $index = [int]$image.ImageIndex
                if ($index -gt 0 -and $index -notin $indexes) { [void]$indexes.Add($index) }
            }
        }
        catch {}
    }

    if ($indexes.Count -eq 0) { throw (Get-AIOString 'errors.e466' -FormatArgs @($ImagePath)) }
    return [int[]]@($indexes.ToArray() | Sort-Object -Unique)
}

function Get-AIOLangImageDetailFromDism {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$ImagePath,
        [Parameter(Mandatory = $true)] [int]$Index
    )

    $query = Invoke-AIOLangDism -Arguments @('/Get-ImageInfo', "/ImageFile:$ImagePath", "/Index:$Index") -Context "Consultar metadatos $([System.IO.Path]::GetFileName($ImagePath)) indice $Index" -Quiet -NoThrow
    if (-not $query.Success) { return $null }

    $fields = @{}
    $languages = New-Object System.Collections.Generic.List[string]
    $defaultLanguage = $null
    $inLanguages = $false
    $inImageBlock = $false
    foreach ($rawLine in @($query.Output)) {
        $line = [string]$rawLine
        if (-not $inImageBlock) {
            if ($line -match '^\s*Index\s*:\s*\d+\s*$') {
                $inImageBlock = $true
            }
            continue
        }
        if ($line -match '^\s*Languages\s*:\s*$') { $inLanguages = $true; continue }
        if ($inLanguages) {
            if ($line -match '(?i)^\s+([a-z]{2,3}(?:-[a-z]{4})?-(?:[a-z]{2}|\d{3})(?:-[a-z0-9]{5,8})?)(?:\s+\(Default\))?\s*$') {
                $locale = Normalize-AIOLangLocale -Locale $matches[1]
                if ($locale -and $locale -notin $languages) { [void]$languages.Add($locale) }
                if ($line -match '(?i)\(Default\)') { $defaultLanguage = $locale }
                continue
            }
            if (-not [string]::IsNullOrWhiteSpace($line)) { $inLanguages = $false }
        }
        if ($line -match '^\s*([^:]+?)\s*:\s*(.*?)\s*$') {
            $key = ($matches[1] -replace '\s+', '').ToLowerInvariant()
            $fields[$key] = $matches[2]
        }
    }

    $version = $null
    try { if ($fields.ContainsKey('version')) { $version = [version]$fields['version'] } } catch {}
    if (-not $version) { return $null }
    # DISM separa Version (major.minor.build) y ServicePack Build (revision).
    # Conservar una revision explicita; completar solo con un valor informado valido.
    [int]$revision = 0
    if ($version.Build -ge 0 -and $version.Revision -lt 0 -and
        $fields.ContainsKey('servicepackbuild') -and
        [int]::TryParse([string]$fields['servicepackbuild'], [ref]$revision) -and $revision -ge 0) {
        $version = New-Object version($version.Major, $version.Minor, $version.Build, $revision)
    }
    $architecture = if ($fields.ContainsKey('architecture')) { Convert-AIOLangArchitectureName -Architecture $fields['architecture'] } else { 'Unknown' }
    $editionId = $null
    foreach ($key in @('edition','editionid')) { if ($fields.ContainsKey($key) -and $fields[$key]) { $editionId = [string]$fields[$key]; break } }
    $installationType = $null
    foreach ($key in @('installation','installationtype')) { if ($fields.ContainsKey($key) -and $fields[$key]) { $installationType = [string]$fields[$key]; break } }
    if (-not $defaultLanguage -and $languages.Count -eq 1) { $defaultLanguage = $languages[0] }

    return [pscustomobject]@{
        ImageIndex       = $Index
        ImageName        = $(if ($fields.ContainsKey('name')) { [string]$fields['name'] } else { '' })
        ImageDescription = $(if ($fields.ContainsKey('description')) { [string]$fields['description'] } else { '' })
        Architecture     = $architecture
        Version          = $version
        Build            = [int]$version.Build
        DefaultLanguage  = $defaultLanguage
        Languages        = [string[]]$languages.ToArray()
        InstallationType = $installationType
        EditionId        = $editionId
    }
}

function Get-AIOLangImageRecords {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$ImagePath)

    $records = New-Object System.Collections.Generic.List[object]
    foreach ($index in @(Get-AIOLangImageIndexes -ImagePath $ImagePath)) {
        $detail = Get-AIOLangImageDetailFromDism -ImagePath $ImagePath -Index $index
        if (-not $detail -and (Get-Command Get-WindowsImage -ErrorAction SilentlyContinue)) {
            try {
                $legacy = Get-WindowsImage -ImagePath $ImagePath -Index $index -ErrorAction Stop
                $langs = New-Object System.Collections.Generic.List[string]
                foreach ($propertyName in @('Languages','Language')) {
                    $property = $legacy.PSObject.Properties[$propertyName]
                    if ($property -and $property.Value) {
                        foreach ($language in @($property.Value)) {
                            $normalized = Normalize-AIOLangLocale -Locale ([string]$language)
                            if ($normalized -and $normalized -notin $langs) { [void]$langs.Add($normalized) }
                        }
                    }
                }
                $defaultLanguage = $null
                foreach ($propertyName in @('DefaultLanguage','Default Language','Language')) {
                    $property = $legacy.PSObject.Properties[$propertyName]
                    if ($property -and $property.Value) { $defaultLanguage = Normalize-AIOLangLocale -Locale ([string]$property.Value); break }
                }
                $editionId = $null
                foreach ($propertyName in @('EditionId','EditionID','Edition')) {
                    $property = $legacy.PSObject.Properties[$propertyName]
                    if ($property -and $property.Value) { $editionId = [string]$property.Value; break }
                }
                $detail = [pscustomobject]@{
                    ImageIndex       = [int]$legacy.ImageIndex
                    ImageName        = [string]$legacy.ImageName
                    ImageDescription = [string]$legacy.ImageDescription
                    Architecture     = Convert-AIOLangArchitectureName -Architecture $legacy.Architecture
                    Version          = [version]$legacy.Version
                    Build            = [int]([version]$legacy.Version).Build
                    DefaultLanguage  = $defaultLanguage
                    Languages        = [string[]]$langs.ToArray()
                    InstallationType = [string]$legacy.InstallationType
                    EditionId        = $editionId
                }
            }
            catch {}
        }
        if (-not $detail) { throw (Get-AIOString 'errors.e470' -FormatArgs @($index, $ImagePath)) }
        [void]$records.Add($detail)
    }
    return [object[]]$records.ToArray()
}

function Get-AIOLangEsdImageIndexes {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$EsdPath)

    return [int[]]@(Get-AIOLangImageIndexes -ImagePath $EsdPath)
}


function Expand-AIOLangEsdNative {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$EsdPath,
        [Parameter(Mandatory = $true)] [string]$Destination
    )

    if (-not (Test-Path -LiteralPath $EsdPath -PathType Leaf)) {
        throw (Get-AIOString 'errors.e389' -FormatArgs @($EsdPath))
    }

    Initialize-AIOLangDirectory -Path $Destination -Empty
    $indexes = @(Get-AIOLangEsdImageIndexes -EsdPath $EsdPath)
    if ($indexes.Count -eq 0) {
        throw (Get-AIOString 'errors.e050' -FormatArgs @($EsdPath))
    }

    foreach ($index in $indexes) {
        $applyRoot = if ($indexes.Count -eq 1) { $Destination } else { Join-Path $Destination ("Index_{0}" -f $index) }
        Initialize-AIOLangDirectory -Path $applyRoot -Empty
        $arguments = @('/Apply-Image', "/ImageFile:$EsdPath", "/Index:$index", "/ApplyDir:$applyRoot", '/CheckIntegrity')
        $nativeScratch = if ($script:AIOLangSessionRoot) { Join-Path $script:AIOLangSessionRoot 'Scratch' } else { $null }
        if ($nativeScratch -and (Test-Path -LiteralPath $nativeScratch -PathType Container)) {
            $arguments += "/ScratchDir:$nativeScratch"
        }
        [void](Invoke-AIOLangDism -Arguments $arguments -Context "Extraer ESD $([System.IO.Path]::GetFileName($EsdPath)) - indice $index/$($indexes.Count)" -Quiet)
    }

    $count = @(Get-ChildItem -LiteralPath $Destination -Recurse -File -ErrorAction SilentlyContinue).Count
    if ($count -eq 0) { throw (Get-AIOString 'errors.e047' -FormatArgs @($EsdPath)) }
    return $Destination
}

function Get-AIOLangExecutableVersion {
    [CmdletBinding()]
    param([AllowNull()] [string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try {
        $versionInfo = (Get-Item -LiteralPath $Path -ErrorAction Stop).VersionInfo
        foreach ($candidate in @($versionInfo.FileVersion, $versionInfo.ProductVersion)) {
            if ([string]$candidate -match '(\d+\.\d+\.\d+\.\d+)') {
                try { return [version]$matches[1] } catch {}
            }
        }
    }
    catch {}
    return $null
}

function Get-AIOLangRegistryKitsRoots {
    [CmdletBinding()]
    param()

    $results = New-Object System.Collections.Generic.List[object]
    foreach ($view in @([Microsoft.Win32.RegistryView]::Registry64, [Microsoft.Win32.RegistryView]::Registry32)) {
        $baseKey = $null
        $subKey = $null
        try {
            $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, $view)
            $subKey = $baseKey.OpenSubKey('SOFTWARE\Microsoft\Windows Kits\Installed Roots')
            if ($subKey) {
                $root = [string]$subKey.GetValue('KitsRoot10')
                if (-not [string]::IsNullOrWhiteSpace($root)) {
                    [void]$results.Add([pscustomobject]@{
                        Path   = [Environment]::ExpandEnvironmentVariables($root.Trim().Trim('"'))
                        Source = "Registro $view"
                    })
                }
            }
        }
        catch {}
        finally {
            if ($subKey) { $subKey.Dispose() }
            if ($baseKey) { $baseKey.Dispose() }
        }
    }

    return [object[]]($results.ToArray() | Group-Object Path | ForEach-Object { $_.Group[0] })
}

function Get-AIOLangAdkUninstallLocations {
    [CmdletBinding()]
    param()

    $results = New-Object System.Collections.Generic.List[object]
    foreach ($view in @([Microsoft.Win32.RegistryView]::Registry64, [Microsoft.Win32.RegistryView]::Registry32)) {
        $baseKey = $null
        $uninstallKey = $null
        try {
            $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, $view)
            $uninstallKey = $baseKey.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')
            if (-not $uninstallKey) { continue }

            foreach ($subKeyName in $uninstallKey.GetSubKeyNames()) {
                $itemKey = $null
                try {
                    $itemKey = $uninstallKey.OpenSubKey($subKeyName)
                    if (-not $itemKey) { continue }
                    $displayName = [string]$itemKey.GetValue('DisplayName')
                    if ($displayName -notmatch '(?i)Assessment and Deployment Kit|Windows Preinstallation Environment.*Add-ons?|Windows PE.*Add-on') { continue }
                    $installLocation = [string]$itemKey.GetValue('InstallLocation')
                    if (-not [string]::IsNullOrWhiteSpace($installLocation)) {
                        [void]$results.Add([pscustomobject]@{
                            Path        = [Environment]::ExpandEnvironmentVariables($installLocation.Trim().Trim('"'))
                            Source      = "Programas instalados $view"
                            DisplayName = $displayName
                        })
                    }
                }
                catch {}
                finally { if ($itemKey) { $itemKey.Dispose() } }
            }
        }
        catch {}
        finally {
            if ($uninstallKey) { $uninstallKey.Dispose() }
            if ($baseKey) { $baseKey.Dispose() }
        }
    }

    return [object[]]($results.ToArray() | Group-Object Path | ForEach-Object { $_.Group[0] })
}

function Find-AIOLangAdkDismPath {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$DeploymentToolsRoot)

    $nativeArchitecture = if ($env:PROCESSOR_ARCHITEW6432) { [string]$env:PROCESSOR_ARCHITEW6432 } else { [string]$env:PROCESSOR_ARCHITECTURE }
    $folders = switch -Regex ($nativeArchitecture) {
        'ARM64' { @('arm64', 'x86'); break }
        'AMD64' { @('amd64', 'x86'); break }
        default { @('x86') }
    }
    foreach ($folder in $folders) {
        $candidate = Join-Path $DeploymentToolsRoot "$folder\DISM\dism.exe"
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return (Resolve-Path -LiteralPath $candidate).Path }
    }
    return $null
}

function Get-AIOLangAdkInfo {
    [CmdletBinding()]
    param()

    $candidateMap = @{}
    $addCandidate = {
        param([AllowNull()] [string]$CandidatePath, [string]$Source)
        if ([string]::IsNullOrWhiteSpace($CandidatePath)) { return }
        $expanded = [Environment]::ExpandEnvironmentVariables($CandidatePath.Trim().Trim('"')).TrimEnd('\')
        if ([string]::IsNullOrWhiteSpace($expanded)) { return }

        $possibleRoots = New-Object System.Collections.Generic.List[string]
        $leaf = Split-Path -Leaf $expanded
        if ($leaf -in @('Deployment Tools', 'Windows Preinstallation Environment')) {
            [void]$possibleRoots.Add((Split-Path -Parent $expanded))
        }
        elseif ($leaf -eq 'Assessment and Deployment Kit') {
            [void]$possibleRoots.Add($expanded)
        }
        else {
            [void]$possibleRoots.Add((Join-Path $expanded 'Assessment and Deployment Kit'))
            [void]$possibleRoots.Add($expanded)
        }

        foreach ($possibleRoot in $possibleRoots) {
            if (-not (Test-Path -LiteralPath $possibleRoot -PathType Container)) { continue }
            try { $resolved = (Resolve-Path -LiteralPath $possibleRoot -ErrorAction Stop).Path.TrimEnd('\') }
            catch { continue }
            if (-not $candidateMap.ContainsKey($resolved)) { $candidateMap[$resolved] = $Source }
        }
    }

    foreach ($entry in Get-AIOLangRegistryKitsRoots) { & $addCandidate $entry.Path $entry.Source }
    foreach ($entry in Get-AIOLangAdkUninstallLocations) { & $addCandidate $entry.Path $entry.Source }

    foreach ($environmentPath in @(
        $env:WindowsSdkDir,
        $env:KitsRoot10,
        $env:ADK_PATH,
        $env:ADKPath,
        $env:WINPEPATH,
        $env:WinPEPath
    )) {
        & $addCandidate $environmentPath 'Variable de entorno'
    }

    foreach ($standardPath in @(
        $(if (${env:ProgramFiles(x86)}) { Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10' }),
        $(if ($env:ProgramFiles) { Join-Path $env:ProgramFiles 'Windows Kits\10' }),
        'C:\Program Files (x86)\Windows Kits\10',
        'C:\Program Files\Windows Kits\10',
        (Join-Path $script:AIOLangApplicationRoot 'WinPE'),
        (Join-Path $script:AIOLangApplicationRoot 'Tools\WinPE')
    )) {
        & $addCandidate $standardPath 'Ruta estandar'
    }

    $records = New-Object System.Collections.Generic.List[object]
    foreach ($adkRoot in $candidateMap.Keys) {
        $deploymentToolsRoot = Join-Path $adkRoot 'Deployment Tools'
        $winPeRoot = Join-Path $adkRoot 'Windows Preinstallation Environment'
        if (-not (Test-Path -LiteralPath $winPeRoot -PathType Container)) {
            $directWinPE = @('amd64', 'x86', 'arm64', 'arm') | Where-Object {
                Test-Path -LiteralPath (Join-Path $adkRoot "$_\WinPE_OCs") -PathType Container
            }
            if (@($directWinPE).Count -gt 0) { $winPeRoot = $adkRoot }
        }
        $dismPath = if (Test-Path -LiteralPath $deploymentToolsRoot -PathType Container) {
            Find-AIOLangAdkDismPath -DeploymentToolsRoot $deploymentToolsRoot
        }
        else { $null }

        $architectures = New-Object System.Collections.Generic.List[string]
        # No se enumeran recursivamente los CAB del Add-on durante la deteccion
        # inicial. Ese recorrido era costoso y se repetia antes de conocer la
        # arquitectura e idiomas requeridos por el medio. El inventario se
        # difiere y se limita despues a las carpetas realmente aplicables.
        $localizedPackageCount = -1
        if (Test-Path -LiteralPath $winPeRoot -PathType Container) {
            foreach ($architectureName in @($script:AIOLangPolicy.WinPEFolderMap.Keys)) {
                $folder = [string]$script:AIOLangPolicy.WinPEFolderMap[$architectureName]
                $ocRoot = Join-Path $winPeRoot "$folder\WinPE_OCs"
                if (Test-Path -LiteralPath $ocRoot -PathType Container) {
                    [void]$architectures.Add([string]$architectureName)
                }
            }
        }

        if ($dismPath -or $architectures.Count -gt 0) {
            [void]$records.Add([pscustomobject]@{
                Root                  = $adkRoot
                Source                = $candidateMap[$adkRoot]
                DeploymentToolsRoot   = $(if ($dismPath) { $deploymentToolsRoot } else { $null })
                DismPath              = $dismPath
                DismVersion           = Get-AIOLangExecutableVersion -Path $dismPath
                WinPERoot             = $(if ($architectures.Count -gt 0) { $winPeRoot } else { $null })
                WinPEArchitectures    = [string[]]$architectures.ToArray()
                WinPELocalizedPackages = $localizedPackageCount
            })
        }
    }

    $recordArray = [object[]]$records.ToArray()
    $bestDism = @($recordArray | Where-Object { $_.DismPath } | Sort-Object @{ Expression = {
        if ($_.DismVersion) { $_.DismVersion } else { [version]'0.0.0.0' }
    }; Descending = $true }, Root | Select-Object -First 1)
    $bestWinPE = @($recordArray | Where-Object { $_.WinPERoot } | Sort-Object @{ Expression = { @($_.WinPEArchitectures).Count }; Descending = $true }, Root | Select-Object -First 1)

    $dismRecord = if ($bestDism.Count -gt 0) { $bestDism[0] } else { $null }
    $winPeRecord = if ($bestWinPE.Count -gt 0) { $bestWinPE[0] } else { $null }
    $primary = if ($dismRecord) { $dismRecord } elseif ($winPeRecord) { $winPeRecord } else { $null }

    $adkInstalled = [bool](@($recordArray | Where-Object {
        $_.DeploymentToolsRoot -or ([string]$_.Root -match '(?i)\\Windows Kits\\10\\Assessment and Deployment Kit$')
    }).Count -gt 0)

    return [pscustomobject]@{
        Detected                = ($null -ne $primary)
        AdkInstalled            = $adkInstalled
        Root                    = $(if ($primary) { $primary.Root } else { $null })
        DetectionSources        = [string[]]@($recordArray | Select-Object -ExpandProperty Source -Unique)
        DeploymentToolsRoot     = $(if ($dismRecord) { $dismRecord.DeploymentToolsRoot } else { $null })
        DismPath                = $(if ($dismRecord) { $dismRecord.DismPath } else { $null })
        DismVersion             = $(if ($dismRecord) { $dismRecord.DismVersion } else { $null })
        WinPERoot               = $(if ($winPeRecord) { $winPeRecord.WinPERoot } else { $null })
        WinPEArchitectures      = $(if ($winPeRecord) { [string[]]$winPeRecord.WinPEArchitectures } else { [string[]]@() })
        WinPELocalizedPackages  = $(if ($winPeRecord) { [int]$winPeRecord.WinPELocalizedPackages } else { 0 })
        ActiveDismPath          = $null
        ActiveDismVersion       = $null
        ActiveDismSource        = $null
    }
}

function Initialize-AIOLangServicingEnvironment {
    [CmdletBinding()]
    param()

    $adkInfo = Get-AIOLangAdkInfo
    $systemVersion = Get-AIOLangExecutableVersion -Path $script:AIOLangSystemDismPath
    $selectedPath = $script:AIOLangSystemDismPath
    $selectedVersion = $systemVersion
    $selectedSource = 'Sistema'

    if ($adkInfo.DismPath) {
        $preferAdk = -not (Test-Path -LiteralPath $selectedPath -PathType Leaf)
        if (-not $preferAdk) {
            if ($adkInfo.DismVersion -and $systemVersion) { $preferAdk = ($adkInfo.DismVersion -gt $systemVersion) }
            elseif ($adkInfo.DismVersion -and -not $systemVersion) { $preferAdk = $true }
        }
        if ($preferAdk) {
            $selectedPath = $adkInfo.DismPath
            $selectedVersion = $adkInfo.DismVersion
            $selectedSource = 'ADK'
        }
    }

    if (-not (Test-Path -LiteralPath $selectedPath -PathType Leaf)) {
        throw (Get-AIOString 'errors.e448')
    }

    $script:AIOLangDismPath = $selectedPath
    $script:AIOLangDismSource = $selectedSource
    $adkInfo.ActiveDismPath = $selectedPath
    $adkInfo.ActiveDismVersion = $selectedVersion
    $adkInfo.ActiveDismSource = $selectedSource
    $script:AIOLangAdkInfo = $adkInfo
    return $adkInfo
}

function Show-AIOLangAdkStatus {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [object]$AdkInfo,
        [AllowEmptyCollection()] [string[]]$MediaArchitectures = @()
    )

    $mediaArchitectureNames = @($MediaArchitectures | Where-Object { $_ -and $_ -ne 'Unknown' } | Select-Object -Unique)
    $mediaArchitectureText = if ($mediaArchitectureNames.Count -gt 0) { $mediaArchitectureNames -join ', ' } else { 'N/D' }
    Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.media_archs' $mediaArchitectureText) -ForegroundColor White

    $adkInstalled = if ($AdkInfo.PSObject.Properties['AdkInstalled']) { [bool]$AdkInfo.AdkInstalled } else { [bool]$AdkInfo.Detected }
    if ($adkInstalled) {
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.adk_installed') -ForegroundColor Green
        if ($AdkInfo.Root -and [string]$AdkInfo.Root -match '(?i)Windows Kits') { Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.adk_root' $AdkInfo.Root) -ForegroundColor White }
    }
    else {
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.adk_missing') -ForegroundColor Yellow
    }

    if ($AdkInfo.WinPERoot) {
        $architectures = if (@($AdkInfo.WinPEArchitectures).Count -gt 0) { @($AdkInfo.WinPEArchitectures) -join ', ' } else { 'N/D' }
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_found') -ForegroundColor Green
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_archs' $architectures) -ForegroundColor White
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_path' $AdkInfo.WinPERoot) -ForegroundColor DarkGray
    }
    else {
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_missing') -ForegroundColor DarkYellow
    }

    $versionText = if ($AdkInfo.ActiveDismVersion) { [string]$AdkInfo.ActiveDismVersion } else { 'N/D' }
    Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.dism_active' $AdkInfo.ActiveDismSource $versionText) -ForegroundColor White
    Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.dism_path' $AdkInfo.ActiveDismPath) -ForegroundColor DarkGray
}

function Get-AIOLangServicingBuildEvidence {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] [string[]]$Paths,
        [Parameter(Mandatory = $true)] [string]$Architecture
    )

    $evidence = New-Object System.Collections.Generic.List[object]
    # Identidades de la base y de sus idiomas. No aceptar LCUs, FOD ajenos,
    # WinSxS, un CAB del repositorio o una cadena de version en otro archivo.
    $identity = 'Microsoft-Windows-(?:(?:Client|Server|WinPE)-LanguagePack|Foundation|WinPE)-Package'
    $pattern = '(?i)^[\\/]?Windows[\\/]servicing[\\/]Packages[\\/](' + $identity + ')~31bf3856ad364e35~([^~]+)~[^~]*~(\d+\.\d+\.\d+\.\d+)\.mum$'
    foreach ($path in $Paths) {
        if ([string]$path -notmatch $pattern) { continue }
        $name = $matches[1]; $arch = $matches[2]; $version = [version]$matches[3]
        if ((Convert-AIOLangArchitectureName -Architecture $arch) -ne $Architecture) { continue }
        if ($version.Build -le 0) { continue }
        [void]$evidence.Add([pscustomobject]@{ Build = $version.Build; Identity = $name; Path = $path })
    }
    return [object[]]$evidence.ToArray()
}

function Find-AIOLangWimlib {
    [CmdletBinding()]
    param()

    if ($script:AIOLangWimlibPath -and (Test-Path -LiteralPath $script:AIOLangWimlibPath -PathType Leaf)) {
        return $script:AIOLangWimlibPath
    }

    # Directorio compartido de herramientas de AdminImagenOffline:
    #   <AdminImagenOffline>\Tools\wimlib\wimlib-imagex.exe
    $applicationRoot = Split-Path -Parent $PSScriptRoot
    $candidates = New-Object System.Collections.Generic.List[string]
    [void]$candidates.Add((Join-Path $applicationRoot 'Tools\wimlib\wimlib-imagex.exe'))

    try {
        $command = Get-Command wimlib-imagex.exe -ErrorAction Stop
        if ($command.Source) { [void]$candidates.Add([string]$command.Source) }
    }
    catch {}

    foreach ($programRoot in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if ([string]::IsNullOrWhiteSpace($programRoot)) { continue }
        [void]$candidates.Add((Join-Path $programRoot 'wimlib\wimlib-imagex.exe'))
        [void]$candidates.Add((Join-Path $programRoot 'wimlib-imagex\wimlib-imagex.exe'))
    }

    foreach ($candidate in @($candidates | Select-Object -Unique)) {
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            $script:AIOLangWimlibPath = (Resolve-Path -LiteralPath $candidate).Path
            return $script:AIOLangWimlibPath
        }
    }

    return $null
}

function Invoke-AIOLangWimlibRead {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string[]]$Arguments,
        [int]$TimeoutSeconds = 60
    )
    $wimlib = Find-AIOLangWimlib
    if (-not $wimlib) {
        return [pscustomobject]@{ Success = $false; Output = [string[]]@(); StdErr = [string[]]@(); ExitCode = -1 }
    }

    $process = $null
    try {
        $argLine = (@($Arguments | ForEach-Object {
            ConvertTo-AIOLangNativeArgument -Argument ([string]$_)
        }) -join ' ')

        $startInfo = New-Object System.Diagnostics.ProcessStartInfo
        $startInfo.FileName = $wimlib
        $startInfo.Arguments = $argLine
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardInput = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true

        $process = New-Object System.Diagnostics.Process
        $process.StartInfo = $startInfo
        if (-not $process.Start()) {
            return [pscustomobject]@{
                Success  = $false
                Output   = [string[]]@('No se pudo iniciar wimlib-imagex.')
                StdErr   = [string[]]@('No se pudo iniciar wimlib-imagex.')
                ExitCode = -1
            }
        }
        try { $process.StandardInput.Close() } catch {}

        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()

        $exited = if ($TimeoutSeconds -gt 0) {
            $process.WaitForExit($TimeoutSeconds * 1000)
        }
        else {
            $process.WaitForExit()
            $true
        }

        if (-not $exited) {
            try { $process.Kill() } catch {}
            try { [void]$process.WaitForExit(3000) } catch {}
            return [pscustomobject]@{
                Success  = $false
                Output   = [string[]]@("Tiempo de espera agotado ($TimeoutSeconds s) en wimlib-imagex.")
                StdErr   = [string[]]@("Tiempo de espera agotado ($TimeoutSeconds s) en wimlib-imagex.")
                ExitCode = -2
            }
        }
        try { $process.WaitForExit() } catch {}

        $code = [int]$process.ExitCode
        $stdout = try { $stdoutTask.GetAwaiter().GetResult() } catch { '' }
        $stderr = try { $stderrTask.GetAwaiter().GetResult() } catch { '' }

        $stdoutLines = New-Object System.Collections.Generic.List[string]
        if (-not [string]::IsNullOrEmpty($stdout)) {
            foreach ($line in @($stdout -split "`r?`n")) {
                if (-not [string]::IsNullOrWhiteSpace($line)) {
                    [void]$stdoutLines.Add($line.TrimEnd())
                }
            }
        }

        $stderrLines = New-Object System.Collections.Generic.List[string]
        if (-not [string]::IsNullOrEmpty($stderr)) {
            foreach ($line in @($stderr -split "`r?`n")) {
                if (-not [string]::IsNullOrWhiteSpace($line)) {
                    [void]$stderrLines.Add($line.TrimEnd())
                }
            }
        }

        $outputLines = New-Object System.Collections.Generic.List[string]
        foreach ($line in $stdoutLines) { [void]$outputLines.Add($line) }
        if ($code -ne 0) {
            foreach ($line in $stderrLines) { [void]$outputLines.Add($line) }
        }

        return [pscustomobject]@{
            Success  = ($code -eq 0)
            Output   = [string[]]$outputLines.ToArray()
            StdErr   = [string[]]$stderrLines.ToArray()
            ExitCode = $code
        }
    }
    catch {
        return [pscustomobject]@{
            Success  = $false
            Output   = [string[]]@($_.Exception.Message)
            StdErr   = [string[]]@($_.Exception.Message)
            ExitCode = -1
        }
    }
    finally {
        if ($process) {
            try {
                if (-not $process.HasExited) {
                    $process.Kill()
                    [void]$process.WaitForExit(3000)
                }
            }
            catch {}
            try { $process.Dispose() } catch {}
        }
    }
}

function Set-AIOLangImageServicingMetadata {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$ImagePath,
        [Parameter(Mandatory = $true)] [object[]]$Images)
    $position = 0
    $progMetaAct = Get-AIOString 'lenguajes.prog_meta_act'
    try {
        foreach ($image in $Images) {
            $position++
            $status = Get-AIOString 'lenguajes.cbs_status_fmt' ([System.IO.Path]::GetFileName($ImagePath)) $image.ImageIndex $position $Images.Count
            Write-Host (Get-AIOString 'lenguajes.cbs_reading' $status) -ForegroundColor DarkCyan
            Write-Progress -Id 71 -Activity $progMetaAct -Status $status -PercentComplete ([int](100 * ($position - 1) / [math]::Max(1, $Images.Count)))
            $timer = [System.Diagnostics.Stopwatch]::StartNew()
            $evidence = @(Get-AIOLangImageServicingEvidence -ImagePath $ImagePath -Index $image.ImageIndex -Architecture $image.Architecture)
            $image | Add-Member -NotePropertyName ServicingBuilds -NotePropertyValue ([int[]]@($evidence | Select-Object -ExpandProperty Build -Unique)) -Force
            $image | Add-Member -NotePropertyName ServicingEvidence -NotePropertyValue ([object[]]$evidence) -Force
            Write-AIOLangLog -Level INFO -Message ("Metadatos CBS: {0}; segundos={1:N2}." -f $status, $timer.Elapsed.TotalSeconds)
        }
    }
    finally { Write-Progress -Id 71 -Activity $progMetaAct -Completed }
}

function Get-AIOLangImageServicingEvidence {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$ImagePath,
        [Parameter(Mandatory = $true)] [int]$Index,
        [Parameter(Mandatory = $true)] [string]$Architecture
    )

    $file = Get-Item -LiteralPath $ImagePath -ErrorAction Stop
    $key = '{0}|{1}|{2}|{3}|{4}|{5}' -f $file.FullName, $Index, $file.Length, $file.LastWriteTimeUtc.Ticks, $Architecture, $script:AIOLangDismPath
    if (-not $script:AIOLangImageServicingCache) { $script:AIOLangImageServicingCache = @{} }
    if ($script:AIOLangImageServicingCache.ContainsKey($key)) {
        return [object[]]$script:AIOLangImageServicingCache[$key]
    }
    # Leer solo el directorio de paquetes, sin montar ni enumerar todo Windows.
    $listing = Invoke-AIOLangWimlibRead -Arguments @('dir', $ImagePath, [string]$Index, '--path=/Windows/servicing/Packages')
    if (-not $listing.Success) {
        Write-AIOLangLog -Level INFO -Message "Consulta CBS con DISM de respaldo: indice $Index."
        $listing = Invoke-AIOLangDism -Arguments @('/List-Image', "/ImageFile:$ImagePath", "/Index:$Index") -Context "Consultar base CBS del indice $Index" -Quiet
    }
    $paths = [string[]]@($listing.Output | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ -match '(?i)^[\\/]?Windows[\\/]servicing[\\/]Packages[\\/].+\.mum$' })
    $evidence = @(Get-AIOLangServicingBuildEvidence -Paths $paths -Architecture $Architecture)
    $script:AIOLangImageServicingCache[$key] = [object[]]$evidence
    $bases = @($evidence | Select-Object -ExpandProperty Build -Unique | Sort-Object)
    Write-AIOLangLog -Level INFO -Message "Base CBS observada: '$ImagePath', indice $Index, $Architecture; builds=$($bases -join ',')."
    if ($bases.Count -eq 0) {
        Write-AIOLangLog -Level WARN -Message 'No se identifico una base CBS: solo se aceptara coincidencia exacta de build, sin inferir equivalencias.'
    }
    return [object[]]$evidence
}

function Get-AIOLangImageServicingBuilds {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [object]$Image)
    if ($Image.PSObject.Properties['ServicingBuilds']) { return [int[]]@($Image.ServicingBuilds) }
    return [int[]]@()
}

function Test-AIOLangBuildCompatibility {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [int]$TargetBuild,
        [AllowNull()] [object]$PackageBuild,
        [AllowNull()] [AllowEmptyCollection()] [int[]]$ServicingBuilds = @()
    )

    [int]$package = 0
    if ($TargetBuild -le 0 -or $null -eq $PackageBuild -or
        -not [int]::TryParse([string]$PackageBuild, [ref]$package) -or $package -le 0) {
        return $false
    }
    # Las bases proceden de los paquetes del indice concreto, nunca del
    # repositorio ni de proximidad numerica entre versiones comerciales.
    $observed = @($ServicingBuilds | Where-Object { $_ -gt 0 } | Sort-Object -Unique)
    if ($observed.Count -gt 0) { return ($package -in $observed) }
    return ($package -eq $TargetBuild)
}

function Get-AIOLangBuildFamily {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [int]$Build,
        [AllowEmptyCollection()] [int[]]$ReferenceBuilds = @(),
        [AllowNull()] [AllowEmptyCollection()] [int[]]$ServicingBuilds = @()
    )

    if ($Build -le 0) { return $Build }

    # Solo relacionar referencias con bases CBS observadas en el indice.
    # La mera presencia de un CAB en el repositorio no acredita compatibilidad.
    $compatibleReferences = @($ReferenceBuilds | Where-Object {
        $_ -gt 0 -and (Test-AIOLangBuildCompatibility -TargetBuild $Build -PackageBuild $_ -ServicingBuilds $ServicingBuilds)
    } | Sort-Object -Unique -Descending)

    if ($compatibleReferences.Count -gt 0) {
        return [int]$compatibleReferences[0]
    }

    return $Build
}

function Get-AIOLangBuildFamiliesFromImages {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()] [object[]]$Images = @(),
        [AllowEmptyCollection()] [int[]]$ReferenceBuilds = @()
    )

    $families = New-Object System.Collections.Generic.List[int]
    foreach ($image in @($Images | Where-Object { $null -ne $_ })) {
        $build = 0
        try {
            if ($image.PSObject.Properties['Build'] -and $null -ne $image.Build) {
                $build = [int]$image.Build
            }
        }
        catch { $build = 0 }

        if ($build -le 0) { continue }
        $family = Get-AIOLangBuildFamily -Build $build -ReferenceBuilds $ReferenceBuilds -ServicingBuilds (Get-AIOLangImageServicingBuilds -Image $image)
        if ($family -gt 0 -and $family -notin $families) { [void]$families.Add($family) }
    }
    return [int[]]@($families.ToArray() | Sort-Object)
}

function Get-AIOLangBuildFamiliesFromPackages {
    [CmdletBinding()]
    param([AllowEmptyCollection()] [object[]]$Packages = @())

    $builds = New-Object System.Collections.Generic.List[int]
    foreach ($package in @($Packages | Where-Object { $null -ne $_ })) {
        $build = 0
        try {
            if ($package.PSObject.Properties['Build'] -and $null -ne $package.Build) {
                $build = [int]$package.Build
            }
        }
        catch { $build = 0 }

        if ($build -gt 0 -and $build -notin $builds) { [void]$builds.Add($build) }
    }
    return [int[]]@($builds.ToArray() | Sort-Object)
}

function Normalize-AIOLangLocale {
    [CmdletBinding()]
    param([AllowNull()] [string]$Locale)

    if ([string]::IsNullOrWhiteSpace($Locale)) { return $null }
    $parts = @($Locale.Trim().Replace('_', '-').Split('-') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($parts.Count -eq 0) { return $null }
    if ($parts.Count -eq 1) { return $parts[0].ToLowerInvariant() }

    $normalized = New-Object System.Collections.Generic.List[string]
    [void]$normalized.Add($parts[0].ToLowerInvariant())
    for ($i = 1; $i -lt $parts.Count; $i++) {
        $subtag = $parts[$i]
        if ($subtag -match '^[a-zA-Z]{4}$') {
            [void]$normalized.Add($subtag.Substring(0, 1).ToUpperInvariant() + $subtag.Substring(1).ToLowerInvariant())
        }
        elseif ($subtag -match '^[a-zA-Z]{2}$') {
            [void]$normalized.Add($subtag.ToUpperInvariant())
        }
        elseif ($subtag -match '^\d{3}$') {
            [void]$normalized.Add($subtag)
        }
        else {
            [void]$normalized.Add($subtag.ToLowerInvariant())
        }
    }
    return ($normalized.ToArray() -join '-')
}

function Test-AIOLangValidLocale {
    [CmdletBinding()]
    param([AllowNull()] [string]$Locale)

    if ([string]::IsNullOrWhiteSpace($Locale)) { return $false }
    $trimmed = $Locale.Trim().Replace('_', '-')
    if ($trimmed -in @('qps-ploc', 'qps-plocm', 'qps-ploca')) {
        return $true
    }
    if ($trimmed -notmatch '(?i)^[a-z]{2,3}(?:-[a-z]{4})?-(?:[a-z]{2}|\d{3})(?:-[a-z0-9]{5,8})?$') {
        return $false
    }

    if (-not $script:AIOLangKnownCultureNames) {
        $set = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        try {
            foreach ($culture in [System.Globalization.CultureInfo]::GetCultures([System.Globalization.CultureTypes]::AllCultures)) {
                if (-not [string]::IsNullOrWhiteSpace($culture.Name)) {
                    [void]$set.Add($culture.Name)
                }
            }
        }
        catch {}
        foreach ($extra in @('es-419', 'ca-ES-valencia', 'sr-Latn-RS', 'sr-Cyrl-RS', 'sr-Latn-CS', 'sr-Cyrl-CS', 'zh-CN', 'zh-HK', 'zh-TW', 'zh-Hans-CN', 'zh-Hant-TW', 'qps-ploc', 'qps-plocm', 'qps-ploca')) {
            [void]$set.Add($extra)
        }
        $script:AIOLangKnownCultureNames = $set
    }

    return $script:AIOLangKnownCultureNames.Contains($trimmed)
}

function Get-AIOLangLocaleFromText {
    [CmdletBinding()]
    param([AllowNull()] [string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    # Lookahead con solapamiento para que prefijos de 2-3 letras (p. ej. OCR-en-us,
    # IME-ja-jp, TTS-es-mx, FOD-es-es) no consuman el inicio del codigo de idioma.
    $regexMatches = [regex]::Matches($Text, '(?i)(?<![a-z0-9])(?=(?<full>(?<base>(?:qps[-_]ploc[ma]?|[a-z]{2,3}(?:[-_][a-z]{4})?[-_](?:[a-z]{2}|\d{3})))(?:[-_](?<variant>[a-z0-9]{5,8}))?(?![a-z0-9])))')
    for ($i = $regexMatches.Count - 1; $i -ge 0; $i--) {
        $m = $regexMatches[$i]
        $fullCandidate = $m.Groups['full'].Value
        $baseCandidate = $m.Groups['base'].Value
        if ($m.Groups['variant'].Success -and (Test-AIOLangValidLocale -Locale $fullCandidate)) {
            return Normalize-AIOLangLocale -Locale $fullCandidate
        }
        if (Test-AIOLangValidLocale -Locale $baseCandidate) {
            return Normalize-AIOLangLocale -Locale $baseCandidate
        }
    }
    return $null
}

function Get-AIOLangArchitectureFromText {
    [CmdletBinding()]
    param([AllowNull()] [string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    if ($Text -match '(?i)(?:^|[^a-z0-9])(amd64|x64|x86_64)(?:[^a-z0-9]|$)') { return 'x64' }
    if ($Text -match '(?i)(?:^|[^a-z0-9])(arm64|aarch64)(?:[^a-z0-9]|$)') { return 'arm64' }
    if ($Text -match '(?i)(?:^|[^a-z0-9])(x86|i386|i686)(?:[^a-z0-9]|$)') { return 'x86' }
    if ($Text -match '(?i)(?:^|[^a-z0-9])(arm)(?:[^a-z0-9]|$)') { return 'arm' }
    return $null
}

function Get-AIOLangVersionFromText {
    [CmdletBinding()]
    param([AllowNull()] [string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $matches = [regex]::Matches($Text, '(?<!\d)(\d+\.\d+\.\d+\.\d+)(?!\d)')
    if ($matches.Count -gt 0) {
        try { return [version]$matches[$matches.Count - 1].Groups[1].Value }
        catch {}
    }
    return $null
}

function Expand-AIOLangEsdMetadataWimlib {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$EsdPath,
        [Parameter(Mandatory = $true)] [string]$Destination
    )

    if (-not (Find-AIOLangWimlib)) { return $false }

    $info = Invoke-AIOLangWimlibRead -Arguments @('info', $EsdPath, '--header') -TimeoutSeconds 20
    if (-not $info.Success) { return $false }

    [int]$imageCount = 0
    foreach ($rawLine in @($info.Output)) {
        if ([string]$rawLine -match '(?i)^\s*Image\s+Count\s*=\s*(\d+)\s*$') {
            $imageCount = [int]$matches[1]
            break
        }
    }
    if ($imageCount -le 0) { return $false }

    $matchedAny = $false
    for ($index = 1; $index -le $imageCount; $index++) {
        $listing = Invoke-AIOLangWimlibRead -Arguments @('dir', $EsdPath, [string]$index) -TimeoutSeconds 30
        if (-not $listing.Success) { return $false }

        $langCfgPaths = New-Object System.Collections.Generic.List[string]
        $updateMumPaths = New-Object System.Collections.Generic.List[string]
        $otherMumPaths = New-Object System.Collections.Generic.List[string]
        foreach ($entry in @($listing.Output)) {
            $line = [string]$entry
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            if ($line -match '(?i)(^|[\\/])langcfg\.ini$') {
                [void]$langCfgPaths.Add($line)
            }
            elseif ($line -match '(?i)(^|[\\/])update\.mum$') {
                [void]$updateMumPaths.Add($line)
            }
            elseif ($line -match '(?i)(^|[\\/])[^\\/]+\.mum$') {
                [void]$otherMumPaths.Add($line)
            }
        }

        $targets = New-Object System.Collections.Generic.List[string]
        foreach ($p in $langCfgPaths) { [void]$targets.Add($p) }
        foreach ($p in $updateMumPaths) { [void]$targets.Add($p) }

        # Si el indice ya contiene update.mum, basta con extraer ese manifiesto
        # principal (y langcfg.ini) en lugar de miles de sub-manifiestos CBS.
        if ($updateMumPaths.Count -eq 0 -and $otherMumPaths.Count -gt 0) {
            $selectedMums = if ($otherMumPaths.Count -le 20) {
                $otherMumPaths.ToArray()
            }
            else {
                @($otherMumPaths.ToArray() | Sort-Object @{ Expression = {
                    if ($_ -match '(?i)languagepack|common-foundation|languagefeatures|internationalfeatures|languageexperience|languagecomponents|winpe') { 0 } else { 1 }
                }}, @{ Expression = { ($_ -split '[\\/]').Count } }, { $_ } | Select-Object -First 20)
            }
            foreach ($p in @($selectedMums)) { [void]$targets.Add([string]$p) }
        }

        if ($targets.Count -eq 0) { continue }

        $applyRoot = if ($imageCount -eq 1) { $Destination } else { Join-Path $Destination ("Index_{0}" -f $index) }
        Initialize-AIOLangDirectory -Path $applyRoot -Empty

        $extractArgs = New-Object System.Collections.Generic.List[string]
        [void]$extractArgs.Add('extract')
        [void]$extractArgs.Add($EsdPath)
        [void]$extractArgs.Add([string]$index)
        foreach ($targetPath in $targets) {
            [void]$extractArgs.Add($targetPath)
        }
        [void]$extractArgs.Add("--dest-dir=$applyRoot")
        [void]$extractArgs.Add('--no-acls')
        [void]$extractArgs.Add('--no-attributes')
        [void]$extractArgs.Add('--no-globs')
        [void]$extractArgs.Add('--preserve-dir-structure')
        [void]$extractArgs.Add('--quiet')

        $extract = Invoke-AIOLangWimlibRead -Arguments ([string[]]$extractArgs.ToArray()) -TimeoutSeconds 30
        if (-not $extract.Success) { return $false }
        $matchedAny = $true
    }

    if ($matchedAny) {
        $extractedCount = @(Get-ChildItem -LiteralPath $Destination -Recurse -File -ErrorAction SilentlyContinue | Where-Object {
            $_.Extension -ieq '.mum' -or $_.Name -ieq 'langcfg.ini'
        }).Count
        if ($extractedCount -eq 0) { return $false }
    }

    return $true
}

function Get-AIOLangArchiveMetadataFiles {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$PackagePath,
        [Parameter(Mandatory = $true)] [string]$Destination
    )

    Initialize-AIOLangDirectory -Path $Destination -Empty
    $extension = [System.IO.Path]::GetExtension($PackagePath).ToLowerInvariant()

    try {
        switch ($extension) {
            '.cab' {
                [void](Expand-AIOLangCabNative -CabPath $PackagePath -Destination $Destination -FilePatterns @('*.mum', 'langcfg.ini') -AllowEmpty)
            }
            '.esd' {
                $handledByWimlib = $false
                try {
                    $handledByWimlib = Expand-AIOLangEsdMetadataWimlib -EsdPath $PackagePath -Destination $Destination
                }
                catch {
                    $handledByWimlib = $false
                }
                if (-not $handledByWimlib) {
                    Initialize-AIOLangDirectory -Path $Destination -Empty
                    [void](Expand-AIOLangEsdNative -EsdPath $PackagePath -Destination $Destination)
                }
            }
            default { return $false }
        }
    }
    catch {
        Write-AIOLangLog -Level WARN -Message "No se pudieron extraer metadatos de '$PackagePath': $($_.Exception.Message)"
        return $false
    }

    return (@(Get-ChildItem -LiteralPath $Destination -Recurse -File -ErrorAction SilentlyContinue | Where-Object {
        $_.Extension -ieq '.mum' -or $_.Name -ieq 'langcfg.ini'
    }).Count -gt 0)
}

function Read-AIOLangAssemblyIdentity {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$MumPath)

    $text = Get-Content -LiteralPath $MumPath -Raw -ErrorAction SilentlyContinue
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }

    $name = $null; $arch = $null; $language = $null; $version = $null; $token = $null
    $declaredLocale = $null
    $xmlParsed = $false
    try {
        [xml]$xml = $text
        $xmlParsed = $true
        $node = $xml.SelectSingleNode("//*[local-name()='assemblyIdentity']")
        if ($node) {
            $name = [string]$node.name
            $arch = [string]$node.processorArchitecture
            $language = [string]$node.language
            $version = [string]$node.version
            $token = [string]$node.publicKeyToken
        }

        # Los FOD de idioma suelen declarar language="neutral" en assemblyIdentity
        # y exponer su idioma real en <declareCapability>/<capabilityIdentity>
        # o en <satelliteInfo>/<declare type="language" value="..."/>.
        foreach ($capNode in @($xml.SelectNodes("//*[local-name()='declareCapability']//*[local-name()='capabilityIdentity']"))) {
            if (-not $capNode) { continue }
            $capLang = [string]$capNode.language
            if (-not [string]::IsNullOrWhiteSpace($capLang) -and $capLang -notin @('neutral', '*', 'none') -and (Test-AIOLangValidLocale -Locale $capLang)) {
                $declaredLocale = Normalize-AIOLangLocale -Locale $capLang
                break
            }
        }
        if (-not $declaredLocale) {
            foreach ($satNode in @($xml.SelectNodes("//*[local-name()='satelliteInfo']//*[local-name()='declare']"))) {
                if (-not $satNode -or [string]$satNode.type -ine 'language') { continue }
                $satLang = [string]$satNode.value
                if (-not [string]::IsNullOrWhiteSpace($satLang) -and $satLang -notin @('neutral', '*', 'none') -and (Test-AIOLangValidLocale -Locale $satLang)) {
                    $declaredLocale = Normalize-AIOLangLocale -Locale $satLang
                    break
                }
            }
        }
    }
    catch {}

    if (-not $xmlParsed) {
        if (-not $name -and $text -match '(?is)<assemblyIdentity\b[^>]*\bname\s*=\s*["'']([^"'']+)') { $name = $matches[1] }
        if (-not $arch -and $text -match '(?is)<assemblyIdentity\b[^>]*\bprocessorArchitecture\s*=\s*["'']([^"'']+)') { $arch = $matches[1] }
        if (-not $language -and $text -match '(?is)<assemblyIdentity\b[^>]*\blanguage\s*=\s*["'']([^"'']+)') { $language = $matches[1] }
        if (-not $version -and $text -match '(?is)<assemblyIdentity\b[^>]*\bversion\s*=\s*["'']([^"'']+)') { $version = $matches[1] }
        if (-not $token -and $text -match '(?is)<assemblyIdentity\b[^>]*\bpublicKeyToken\s*=\s*["'']([^"'']+)') { $token = $matches[1] }
        if (-not $declaredLocale -and $text -match '(?is)<declareCapability\b[^>]*>(?:(?!</declareCapability>).)*?<capabilityIdentity\b[^>]*\blanguage\s*=\s*["'']([^"'']+)') {
            $cand = $matches[1]
            if (-not [string]::IsNullOrWhiteSpace($cand) -and $cand -notin @('neutral', '*', 'none') -and (Test-AIOLangValidLocale -Locale $cand)) {
                $declaredLocale = Normalize-AIOLangLocale -Locale $cand
            }
        }
        if (-not $declaredLocale -and $text -match '(?is)<satelliteInfo\b[^>]*>(?:(?!</satelliteInfo>).)*?<declare\b[^>]*\btype\s*=\s*["'']language["''][^>]*\bvalue\s*=\s*["'']([^"'']+)') {
            $cand = $matches[1]
            if (-not [string]::IsNullOrWhiteSpace($cand) -and $cand -notin @('neutral', '*', 'none') -and (Test-AIOLangValidLocale -Locale $cand)) {
                $declaredLocale = Normalize-AIOLangLocale -Locale $cand
            }
        }
        if (-not $declaredLocale -and $text -match '(?is)<satelliteInfo\b[^>]*>(?:(?!</satelliteInfo>).)*?<declare\b[^>]*\bvalue\s*=\s*["'']([^"'']+)["''][^>]*\btype\s*=\s*["'']language["'']') {
            $cand = $matches[1]
            if (-not [string]::IsNullOrWhiteSpace($cand) -and $cand -notin @('neutral', '*', 'none') -and (Test-AIOLangValidLocale -Locale $cand)) {
                $declaredLocale = Normalize-AIOLangLocale -Locale $cand
            }
        }
    }

    if (-not $name) { return $null }
    $versionObject = $null
    try { if ($version) { $versionObject = [version]$version } } catch {}
    $hasValidAssemblyLanguage = (-not [string]::IsNullOrWhiteSpace($language) -and $language -notin @('neutral', '*', 'none') -and (Test-AIOLangValidLocale -Locale $language))
    $locale = if ($hasValidAssemblyLanguage) {
        Normalize-AIOLangLocale -Locale $language
    }
    elseif ($declaredLocale) {
        $declaredLocale
    }
    else {
        Get-AIOLangLocaleFromText -Text $name
    }
    $architecture = if ($arch) { Convert-AIOLangArchitectureName -Architecture $arch } else { Get-AIOLangArchitectureFromText -Text $name }
    $packageLanguageSegment = if ($hasValidAssemblyLanguage) { $language } else { '' }
    $packageName = if ($token -and $arch -and $version) {
        '{0}~{1}~{2}~{3}~{4}' -f $name, $token, $arch, $packageLanguageSegment, $version
    }
    else { $null }

    return [pscustomobject]@{
        Name            = $name
        Architecture    = $architecture
        RawArchitecture = $arch
        Locale          = $locale
        RawLanguage     = $language
        Version         = $versionObject
        PackageName     = $packageName
        MumPath         = $MumPath
    }
}


function Get-AIOLangPackageProductFamily {
    [CmdletBinding()]
    param(
        [AllowNull()] [string]$IdentityName,
        [Parameter(Mandatory = $true)] [string]$FilePath,
        [AllowNull()] [string]$Category
    )

    if ($Category -eq 'WinPE') { return 'WinPE' }
    $identityText = ([string]$IdentityName).Trim().ToLowerInvariant()
    if (-not [string]::IsNullOrWhiteSpace($identityText)) {
        if ($identityText -match $script:AIOLangPolicy.ProductPatterns.Server) { return 'Server' }
        if ($identityText -match $script:AIOLangPolicy.ProductPatterns.Client) { return 'Client' }
        if ($identityText -match $script:AIOLangPolicy.ProductPatterns.WinPE) { return 'WinPE' }
    }
    $textValue = (([System.IO.Path]::GetFileName($FilePath)) + ' ' + $FilePath).ToLowerInvariant()
    if ($textValue -match $script:AIOLangPolicy.ProductPatterns.Server) { return 'Server' }
    if ($textValue -match $script:AIOLangPolicy.ProductPatterns.Client) { return 'Client' }
    if ($textValue -match $script:AIOLangPolicy.ProductPatterns.WinPE) { return 'WinPE' }
    return 'Neutral'
}

function Get-AIOLangImageProductFamily {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [object]$Image)

    $installationType = if ($Image.PSObject.Properties['InstallationType']) { [string]$Image.InstallationType } else { '' }
    $name = if ($Image.PSObject.Properties['ImageName']) { [string]$Image.ImageName } else { '' }
    $description = if ($Image.PSObject.Properties['ImageDescription']) { [string]$Image.ImageDescription } else { '' }
    $combined = "$installationType $name $description"
    if ($combined -match '(?i)(Windows PE|Windows Setup|WinPE)') { return 'WinPE' }
    if ($combined -match '(?i)(Server|Azure Stack HCI)') { return 'Server' }
    if ($installationType -match '(?i)Client') { return 'Client' }
    return 'Client'
}

function Test-AIOLangProductCompatibility {
    [CmdletBinding()]
    param(
        [AllowNull()] [string]$ImageFamily,
        [AllowNull()] [string]$PackageFamily,
        [AllowNull()] [string]$Category
    )

    if ([string]::IsNullOrWhiteSpace($PackageFamily) -or $PackageFamily -eq 'Neutral') { return $true }
    if ([string]::IsNullOrWhiteSpace($ImageFamily) -or $ImageFamily -eq 'Unknown') { return $true }
    if ($Category -eq 'WinPE') { return ($PackageFamily -in @('WinPE','Neutral')) }
    if ($ImageFamily -eq 'WinPE') { return $true }
    return ($ImageFamily -eq $PackageFamily)
}

function Test-AIOLangEditionSupportsAdditionalLanguages {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [object]$Image)

    $editionId = if ($Image.PSObject.Properties['EditionId']) { [string]$Image.EditionId } else { '' }
    $name = if ($Image.PSObject.Properties['ImageName']) { [string]$Image.ImageName } else { '' }
    return -not (("$editionId $name") -match $script:AIOLangPolicy.RestrictedMultilingualEditionPattern)
}

function Assert-AIOLangEditionLanguageSupport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [object[]]$Images,
        [Parameter(Mandatory = $true)] [int[]]$Indexes
    )

    $restricted = @($Images | Where-Object { [int]$_.ImageIndex -in $Indexes -and -not (Test-AIOLangEditionSupportsAdditionalLanguages -Image $_) })
    if ($restricted.Count -gt 0) {
        $details = @($restricted | ForEach-Object {
            $edition = if ($_.PSObject.Properties['EditionId'] -and $_.EditionId) { $_.EditionId } else { $_.ImageName }
            "indice $($_.ImageIndex): $edition"
        }) -join '; '
        throw (Get-AIOString 'errors.e371' -FormatArgs @($details))
    }
}

function Assert-AIOLangProductFamilyConsistency {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [object[]]$Images,
        [Parameter(Mandatory = $true)] [int[]]$Indexes
    )

    $selected = @($Images | Where-Object { [int]$_.ImageIndex -in $Indexes })
    $families = @($selected | ForEach-Object {
        if ($_.PSObject.Properties['ProductFamily'] -and $_.ProductFamily) { [string]$_.ProductFamily }
        else { Get-AIOLangImageProductFamily -Image $_ }
    } | Where-Object { $_ -in @('Client','Server') } | Select-Object -Unique)
    if ($families.Count -gt 1) {
        throw (Get-AIOString 'errors.e358')
    }
}

function Get-AIOLangPackageCategory {
    [CmdletBinding()]
    param(
        [AllowNull()] [string]$IdentityName,
        [Parameter(Mandatory = $true)] [string]$FilePath
    )

    $pathText = ($FilePath -replace '\\', '/').ToLowerInvariant()
    if ($pathText -match '/winpe_ocs/') { return 'WinPE' }

    # La identidad CBS es la autoridad para el resto de casos. El nombre y la
    # carpeta solo se usan cuando el contenedor no expone una identidad
    # utilizable.
    $identityText = ([string]$IdentityName).Trim().ToLowerInvariant()
    if (-not [string]::IsNullOrWhiteSpace($identityText)) {
        if ($identityText -match 'winpe[_/-]|winpe-') { return 'WinPE' }
        if ($identityText -match 'languagepack-package|language-pack|client-languagepack|server-languagepack|common-foundation-package') { return 'LanguagePack' }
        if ($identityText -match 'languagefeatures-|internationalfeatures|languageexperience|languagecomponents|fod-package|ondemand-package') { return 'LanguageFOD' }
        if ($identityText -match 'microsoft-windows-(?:mediaplayer|internetexplorer(?:-optional)?|stepsrecorder|snippingtool|servercorefonts|wordpad|notepad|mspaint|quickassist|hello-face|mathrecognizer|print-fax|printing|powershell-ise|wmic|vbscript|ethernet|wifi|terminalservices|virtualmachineplatform|projfs|telnet|tftp|winocr|smbdirect|simpletcp|senseclient|enterpriseclientsync|directoryservices)-') { return 'LanguageFOD' }
        return 'Unknown'
    }

    $fallbackText = (([System.IO.Path]::GetFileName($FilePath) + ' ' + $FilePath) -replace '\\', '/').ToLowerInvariant()
    if ($fallbackText -match 'winpe[_/-]|winpe-|/winpe/') { return 'WinPE' }
    if ($fallbackText -match 'languagepack-package|language-pack|client-languagepack|server-languagepack|common-foundation-package|(?:^|/)lp\.(?:cab|esd)$') { return 'LanguagePack' }
    if ($fallbackText -match 'languagefeatures-|internationalfeatures|languageexperience|languagecomponents|fod-package') { return 'LanguageFOD' }
    if ($fallbackText -match '/(fod|featuresondemand|ondemand|languagesandoptionalfeatures)/|(?:^|[-_/])fod(?:[-_./]|$)') { return 'LanguageFOD' }
    return 'Unknown'
}

function Get-AIOLangPackagePriority {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Category,
        [AllowNull()] [string]$IdentityName,
        [Parameter(Mandatory = $true)] [string]$FilePath
    )

    $textValue = ($IdentityName + ' ' + [System.IO.Path]::GetFileName($FilePath)).ToLowerInvariant()
    if ($Category -eq 'LanguagePack') { return 0 }
    if ($Category -eq 'WinPE') {
        if (Test-AIOLangPolicyPatternSet -Text $textValue -Patterns ([string[]]$script:AIOLangPolicy.WinPEFontSupportPatterns)) { return 15 }
        foreach ($rule in @($script:AIOLangPolicy.WinPEPriorityRules)) {
            if ($textValue -match [string]$rule.Pattern) { return [int]$rule.Priority }
        }
        return 35
    }
    foreach ($rule in @($script:AIOLangPolicy.FodPriorityRules)) {
        if ($textValue -match [string]$rule.Pattern) { return [int]$rule.Priority }
    }
    return 75
}

function Get-AIOLangPreferredPackageIdentity {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [object[]]$Identities,
        [Parameter(Mandatory = $true)] [string]$PackagePath
    )

    if (-not $Identities -or $Identities.Count -eq 0) { return $null }
    $fileStem = [System.IO.Path]::GetFileNameWithoutExtension($PackagePath).ToLowerInvariant()

    $isWow64Identity = {
        param($Identity)
        $rawArch = if ($Identity.PSObject.Properties['RawArchitecture'] -and $Identity.RawArchitecture) { ([string]$Identity.RawArchitecture).ToLowerInvariant() } else { '' }
        $arch = if ($Identity.PSObject.Properties['Architecture'] -and $Identity.Architecture) { ([string]$Identity.Architecture).ToLowerInvariant() } else { '' }
        $pkgName = if ($Identity.PSObject.Properties['PackageName'] -and $Identity.PackageName) { ([string]$Identity.PackageName).ToLowerInvariant() } else { '' }
        $idName = if ($Identity.PSObject.Properties['Name'] -and $Identity.Name) { ([string]$Identity.Name).ToLowerInvariant() } else { '' }
        $mumName = if ($Identity.PSObject.Properties['MumPath'] -and $Identity.MumPath) { [System.IO.Path]::GetFileName([string]$Identity.MumPath).ToLowerInvariant() } else { '' }
        return [bool](
            $rawArch -eq 'wow64' -or
            $arch -eq 'wow64' -or
            $pkgName -match '(?i)~wow64~' -or
            $idName -match '(?i)(?:^|[-_~])wow64(?:[-_~]|$)' -or
            $mumName -match '(?i)(?:^|[-_~])wow64(?:[-_~]|$)'
        )
    }

    $nativeCandidates = @($Identities | Where-Object { -not (& $isWow64Identity $_) })
    $pool = if ($nativeCandidates.Count -gt 0) { $nativeCandidates } else { @($Identities) }

    $preferred = @($pool | Sort-Object @{ Expression = {
        $mumName = if ($_.PSObject.Properties['MumPath'] -and $_.MumPath) { [System.IO.Path]::GetFileName([string]$_.MumPath).ToLowerInvariant() } else { '' }
        if ($mumName -eq 'update.mum') { 0 } else { 1 }
    }}, @{ Expression = {
        if (& $isWow64Identity $_) { 1 } else { 0 }
    }}, @{ Expression = {
        $identityName = ([string]$_.Name).ToLowerInvariant()
        $score = 500

        # La identidad cuyo nombre coincide con el CAB tiene prioridad absoluta.
        # Algunos CAB contienen manifiestos auxiliares (por ejemplo WordBreaking)
        # que no representan el paquete principal y antes podian usarse como etiqueta.
        if (-not [string]::IsNullOrWhiteSpace($identityName)) {
            if ($fileStem.StartsWith($identityName)) { $score = 0 }
            elseif ($fileStem.Contains($identityName)) { $score = 5 }
            elseif ($fileStem -match 'languagefeatures-texttospeech' -and $identityName -match 'languagefeatures-texttospeech') { $score = 10 }
            elseif ($fileStem -match 'languagefeatures-handwriting' -and $identityName -match 'languagefeatures-handwriting') { $score = 10 }
            elseif ($fileStem -match 'languagefeatures-speech' -and $identityName -match 'languagefeatures-speech') { $score = 10 }
            elseif ($fileStem -match 'languagefeatures-basic' -and $identityName -match 'languagefeatures-basic') { $score = 10 }
            elseif ($fileStem -match 'languagefeatures-ocr' -and $identityName -match 'languagefeatures-ocr') { $score = 10 }
            elseif ($fileStem -match 'languagefeatures-fonts' -and $identityName -match 'languagefeatures-fonts') { $score = 10 }
            elseif ($fileStem -match 'languagepack|language-pack|client-languagepack|server-languagepack' -and $identityName -match 'languagepack|language-pack|client-languagepack|server-languagepack') { $score = 20 }
            elseif ($fileStem -match 'winpe' -and $identityName -match 'winpe') { $score = 30 }
            elseif ($identityName -match 'languagefeatures|internationalfeatures') { $score = 60 }
            elseif ($identityName -match 'languagepack') { $score = 65 }
            elseif ($identityName -match 'common-foundation') { $score = 72 }
            elseif ($identityName -match 'winpe') { $score = 80 }
        }
        $score
    }}, @{ Expression = {
        if ($_.PSObject.Properties['MumPath'] -and $_.MumPath) { ([string]$_.MumPath -split '[\\/]').Count } else { 999 }
    }}, @{ Expression = { ([string]$_.Name).Length }; Descending = $false }, Name, @{ Expression = {
        if ($_.PSObject.Properties['MumPath'] -and $_.MumPath) { [string]$_.MumPath } else { '' }
    }} | Select-Object -First 1)

    if ($preferred.Count -gt 0) { return $preferred[0] }
    return $null
}

function Get-AIOLangPackageMetadata {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$PackagePath,
        [Parameter(Mandatory = $true)] [string]$MetadataRoot
    )

    $resolved = (Resolve-Path -LiteralPath $PackagePath -ErrorAction Stop).Path
    $file = Get-Item -LiteralPath $resolved -ErrorAction Stop
    $metadataCacheKey = ('{0}|{1}|{2}' -f $resolved.ToLowerInvariant(), [int64]$file.Length, [int64]$file.LastWriteTimeUtc.Ticks)
    if ($script:AIOLangPackageMetadataCache.ContainsKey($metadataCacheKey)) {
        $script:AIOLangOptimizationStats.MetadataCacheHits++
        return $script:AIOLangPackageMetadataCache[$metadataCacheKey]
    }
    $nameText = $file.Name + ' ' + $file.DirectoryName
    $architecture = Get-AIOLangArchitectureFromText -Text $nameText
    $localeFromFileName = Get-AIOLangLocaleFromText -Text $file.Name
    $localeFromDirectory = if (-not $localeFromFileName) { Get-AIOLangLocaleFromText -Text $file.DirectoryName } else { $null }
    $locale = if ($localeFromFileName) { $localeFromFileName } else { $localeFromDirectory }
    $version = Get-AIOLangVersionFromText -Text $nameText
    $identityName = $null
    $packageName = $null
    $detectedProductFamily = 'Neutral'
    $reason = Get-AIOString 'lenguajes.meta_reason_name_path'
    $supported = $true

    $metaDir = Join-Path $MetadataRoot ([guid]::NewGuid().ToString('N'))
    $expanded = $false
    $preferred = $null
    try {
        try { $expanded = Get-AIOLangArchiveMetadataFiles -PackagePath $resolved -Destination $metaDir }
        catch { $expanded = $false }

        if ($expanded) {
            $langCfgLocale = $null
            $ini = Get-ChildItem -LiteralPath $metaDir -Recurse -File -Filter 'langcfg.ini' -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($ini) {
                foreach ($line in Get-Content -LiteralPath $ini.FullName -ErrorAction SilentlyContinue) {
                    if ($line -match '(?i)^\s*Language\s*=\s*(.+?)\s*$') {
                        $langCfgLocale = Normalize-AIOLangLocale -Locale $matches[1]
                        if ($langCfgLocale) { $locale = $langCfgLocale }
                        break
                    }
                }
            }

            $identities = New-Object System.Collections.Generic.List[object]
            foreach ($mum in @(Get-ChildItem -LiteralPath $metaDir -Recurse -File -Filter '*.mum' -ErrorAction SilentlyContinue | Sort-Object FullName)) {
                $identity = Read-AIOLangAssemblyIdentity -MumPath $mum.FullName
                if ($identity) { [void]$identities.Add($identity) }
            }

            $preferred = Get-AIOLangPreferredPackageIdentity -Identities ([object[]]$identities.ToArray()) -PackagePath $resolved

            if ($preferred -and -not [string]::IsNullOrWhiteSpace([string]$preferred.Name)) {
                $preferredName = [string]$preferred.Name
                if ($preferredName -match $script:AIOLangPolicy.ProductPatterns.Server) { $detectedProductFamily = 'Server' }
                elseif ($preferredName -match $script:AIOLangPolicy.ProductPatterns.Client) { $detectedProductFamily = 'Client' }
                elseif ($preferredName -match $script:AIOLangPolicy.ProductPatterns.WinPE) { $detectedProductFamily = 'WinPE' }
            }
            if ($detectedProductFamily -eq 'Neutral') {
                $identityNames = @($identities.ToArray() | Select-Object -ExpandProperty Name -Unique)
                $allIdentityText = ($identityNames -join ' ')
                if ($allIdentityText -match $script:AIOLangPolicy.ProductPatterns.Server) { $detectedProductFamily = 'Server' }
                elseif ($allIdentityText -match $script:AIOLangPolicy.ProductPatterns.Client) { $detectedProductFamily = 'Client' }
                elseif ($allIdentityText -match $script:AIOLangPolicy.ProductPatterns.WinPE) { $detectedProductFamily = 'WinPE' }
            }

            if ($preferred) {
                $identityName = $preferred.Name
                if ($preferred.Architecture -and $preferred.Architecture -ne 'Unknown') { $architecture = $preferred.Architecture }
                if ($preferred.Locale) {
                    $locale = $preferred.Locale
                }
                elseif (-not $langCfgLocale -and $preferred.PSObject.Properties['RawLanguage'] -and ([string]$preferred.RawLanguage -in @('neutral', '*', 'none', ''))) {
                    # Un paquete neutral por manifiesto no debe heredar un token de
                    # idioma desde carpetas padre del repositorio o del ADK.
                    $locale = $localeFromFileName
                }
                if ($preferred.Version) { $version = $preferred.Version }
                if ($preferred.PackageName) { $packageName = $preferred.PackageName }
                $reason = Get-AIOString 'lenguajes.meta_reason_cbs_manifest'
            }
        }
        elseif ([System.IO.Path]::GetExtension($resolved).ToLowerInvariant() -eq '.esd') {
            $supported = $false
            $reason = Get-AIOString 'lenguajes.meta_reason_esd_unreadable'
        }
    }
    finally {
        if (Test-Path -LiteralPath $metaDir) {
            Remove-Item -LiteralPath $metaDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    $category = Get-AIOLangPackageCategory -IdentityName $identityName -FilePath $resolved
    if (-not $identityName) { $identityName = [System.IO.Path]::GetFileNameWithoutExtension($resolved) }
    if (-not $locale) { $locale = Get-AIOLangLocaleFromText -Text $identityName }
    if (-not $architecture) { $architecture = Get-AIOLangArchitectureFromText -Text $identityName }
    if (-not $version) { $version = Get-AIOLangVersionFromText -Text $identityName }
    $architecture = if ($architecture) { Convert-AIOLangArchitectureName -Architecture $architecture } else { 'Unknown' }
    $build = if ($version) { [int]$version.Build } else { $null }

    if ($category -ne 'Unknown') {
        $metadataProblems = New-Object System.Collections.Generic.List[string]
        if (-not $locale) { [void]$metadataProblems.Add((Get-AIOString 'lenguajes.meta_prob_lang')) }
        if ($architecture -eq 'Unknown') { [void]$metadataProblems.Add((Get-AIOString 'lenguajes.meta_prob_arch')) }
        if ($null -eq $build -or $build -le 0) { [void]$metadataProblems.Add((Get-AIOString 'lenguajes.meta_prob_build')) }
        if ($metadataProblems.Count -gt 0) {
            $supported = $false
            $reason = Get-AIOString 'lenguajes.meta_reason_incomplete' ($metadataProblems -join ', ')
        }
    }

    $productFamily = if ($category -eq 'WinPE') {
        'WinPE'
    }
    elseif ($detectedProductFamily -ne 'Neutral') {
        $detectedProductFamily
    }
    elseif ($expanded -and $preferred) {
        'Neutral'
    }
    else {
        Get-AIOLangPackageProductFamily -IdentityName $identityName -FilePath $resolved -Category $category
    }

    $object = [pscustomobject]@{
        FilePath      = $resolved
        Name          = $file.Name
        Extension     = $file.Extension.ToLowerInvariant()
        Size          = [long]$file.Length
        Category      = $category
        Locale        = $locale
        Architecture  = $architecture
        Version       = $version
        Build         = $build
        IdentityName  = $identityName
        PackageName   = $packageName
        ProductFamily = $productFamily
        Priority      = Get-AIOLangPackagePriority -Category $category -IdentityName $identityName -FilePath $resolved
        Supported     = $supported
        Reason        = $reason
    }
    $script:AIOLangPackageMetadataCache[$metadataCacheKey] = $object
    return $object
}

function Test-AIOLangCandidatePackage {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [System.IO.FileInfo]$File)

    # No se exige que el nombre contenga "language", "FOD" o "WinPE".
    # La clasificacion real se realiza despues mediante manifiestos CBS,
    # langcfg.ini y metadatos del contenedor.
    return ($File.Extension -in @('.cab', '.esd'))
}

function Get-AIOLangAdkWinPEPackageFiles {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$WinPERoot,
        [AllowEmptyCollection()] [string[]]$LocaleFilter = @(),
        [AllowEmptyCollection()] [string[]]$ArchitectureFilter = @()
    )

    $resolved = (Resolve-Path -LiteralPath $WinPERoot -ErrorAction Stop).Path
    $locales = [string[]]@(
        $LocaleFilter |
            ForEach-Object { Normalize-AIOLangLocale -Locale $_ } |
            Where-Object { $_ } |
            Select-Object -Unique
    )
    $architectures = [string[]]@(
        $ArchitectureFilter |
            ForEach-Object { Convert-AIOLangArchitectureName -Architecture $_ } |
            Where-Object { $_ -and $_ -ne 'Unknown' } |
            Select-Object -Unique
    )
    if ($architectures.Count -eq 0) { $architectures = @('x64', 'x86', 'arm64', 'arm') }

    $folderMap = $script:AIOLangPolicy.WinPEFolderMap
    $files = New-Object System.Collections.Generic.List[System.IO.FileInfo]
    $seen = @{}

    foreach ($architecture in $architectures) {
        if (-not $folderMap.Contains($architecture)) { continue }
        $ocRoot = Join-Path $resolved "$($folderMap[$architecture])\WinPE_OCs"
        if (-not (Test-Path -LiteralPath $ocRoot -PathType Container)) { continue }

        if ($locales.Count -eq 0) {
            # Sin filtro de idioma se enumeran solo carpetas con formato locale,
            # no todo el arbol neutral del ADK.
            foreach ($directory in @(Get-ChildItem -LiteralPath $ocRoot -Directory -ErrorAction SilentlyContinue | Where-Object {
                Test-AIOLangValidLocale -Locale $_.Name
            })) {
                foreach ($path in [System.IO.Directory]::EnumerateFiles($directory.FullName, '*.cab', [System.IO.SearchOption]::AllDirectories)) {
                    $key = $path.ToLowerInvariant()
                    if (-not $seen.ContainsKey($key)) {
                        $seen[$key] = $true
                        [void]$files.Add((New-Object System.IO.FileInfo -ArgumentList $path))
                    }
                }
            }
            continue
        }

        foreach ($locale in $locales) {
            $localeDirectory = Join-Path $ocRoot $locale
            if (Test-Path -LiteralPath $localeDirectory -PathType Container) {
                foreach ($path in [System.IO.Directory]::EnumerateFiles($localeDirectory, '*.cab', [System.IO.SearchOption]::AllDirectories)) {
                    $key = $path.ToLowerInvariant()
                    if (-not $seen.ContainsKey($key)) {
                        $seen[$key] = $true
                        [void]$files.Add((New-Object System.IO.FileInfo -ArgumentList $path))
                    }
                }
            }

            # Algunos complementos colocan CAB localizados en la raiz de WinPE_OCs.
            $escapedLocale = [regex]::Escape($locale)
            foreach ($path in [System.IO.Directory]::EnumerateFiles($ocRoot, '*.cab', [System.IO.SearchOption]::TopDirectoryOnly)) {
                $name = [System.IO.Path]::GetFileName($path)
                $isLocaleCab = [bool]($name -match "(?i)(?:_|-)$escapedLocale\.cab$")
                $isFontSupport = (Test-AIOLangPolicyPatternSet -Text $name -Patterns ([string[]]$script:AIOLangPolicy.WinPEFontSupportPatterns))
                if (-not $isLocaleCab -and -not ($isFontSupport -and $name -match "(?i)$escapedLocale")) { continue }
                $key = $path.ToLowerInvariant()
                if (-not $seen.ContainsKey($key)) {
                    $seen[$key] = $true
                    [void]$files.Add((New-Object System.IO.FileInfo -ArgumentList $path))
                }
            }
        }
    }

    return [System.IO.FileInfo[]]@($files.ToArray() | Sort-Object FullName)
}

function Get-AIOLangAdkProbeFiles {
    [CmdletBinding()]
    param([AllowEmptyCollection()] [System.IO.FileInfo[]]$Files = @())

    return [System.IO.FileInfo[]]@(
        $Files |
            Group-Object {
                $architecture = Get-AIOLangArchitectureFromText -Text $_.FullName
                $locale = Get-AIOLangLocaleFromText -Text $_.FullName
                "$architecture|$locale"
            } |
            ForEach-Object {
                @($_.Group | Sort-Object @{ Expression = {
                    if ($_.Name -ieq 'lp.cab') { 0 }
                    elseif ($_.Name -match '(?i)languagepack|common-foundation') { 1 }
                    else { 2 }
                }}, Length, Name | Select-Object -First 1)[0]
            }
    )
}

function Get-AIOLangLogicalPackageKey {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [object]$Package)

    $identity = if ($Package.IdentityName) { [string]$Package.IdentityName } else { [System.IO.Path]::GetFileNameWithoutExtension([string]$Package.Name) }
    $version = if ($Package.Version) { [string]$Package.Version } elseif ($Package.Build) { [string]$Package.Build } else { '0' }
    $productFamily = if ($Package.PSObject.Properties['ProductFamily'] -and $Package.ProductFamily) { [string]$Package.ProductFamily } else { 'Neutral' }
    return ('{0}|{1}|{2}|{3}|{4}|{5}' -f $Package.Category, $Package.Locale, $Package.Architecture, $productFamily, $identity, $version).ToLowerInvariant()
}

function Merge-AIOLangLogicalInventory {
    [CmdletBinding()]
    param([AllowEmptyCollection()] [object[]]$Inventory = @())

    $result = New-Object System.Collections.Generic.List[object]
    foreach ($group in @($Inventory | Where-Object { $null -ne $_ } | Group-Object { Get-AIOLangLogicalPackageKey -Package $_ })) {
        $sortProperties = @(
            @{ Expression = { if ($_.Supported) { 0 } else { 1 } } }
            @{ Expression = { if ($_.Source -eq 'Repositorio') { 0 } else { 1 } } }
            @{ Expression = { if ($_.Extension -eq '.cab') { 0 } elseif ($_.Extension -eq '.esd') { 1 } else { 2 } } }
            'Priority'
            'FilePath'
        )
        $ordered = @($group.Group | Sort-Object -Property $sortProperties)
        if ($ordered.Count -eq 0) { continue }
        $selected = $ordered[0]
        $alternates = [string[]]@($ordered | Select-Object -Skip 1 | Select-Object -ExpandProperty FilePath)
        if ($selected.PSObject.Properties['DuplicateCount']) { $selected.DuplicateCount = $ordered.Count }
        else { $selected | Add-Member -MemberType NoteProperty -Name DuplicateCount -Value $ordered.Count }
        if ($selected.PSObject.Properties['AlternateFiles']) { $selected.AlternateFiles = $alternates }
        else { $selected | Add-Member -MemberType NoteProperty -Name AlternateFiles -Value $alternates }
        [void]$result.Add($selected)
    }
    return [object[]]@($result.ToArray() | Sort-Object Category, Locale, Architecture, Priority, Name)
}

function Get-AIOLangRepositoryInventory {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$RepositoryRoot,
        [Parameter(Mandatory = $true)] [string]$ScratchRoot,
        [string]$SourceName = 'Repositorio',
        [switch]$LocalizedWinPEOnly,
        [string[]]$LocaleFilter,
        [string[]]$ArchitectureFilter,
        [int[]]$TargetBuilds,
        [switch]$FastAdkProbe,
        [switch]$AllowEmpty
    )

    $normalizedLocales = [string[]]@(
        $LocaleFilter |
            ForEach-Object { Normalize-AIOLangLocale -Locale $_ } |
            Where-Object { $_ } |
            Select-Object -Unique
    )
    $normalizedArchitectures = [string[]]@(
        $ArchitectureFilter |
            ForEach-Object { Convert-AIOLangArchitectureName -Architecture $_ } |
            Where-Object { $_ -and $_ -ne 'Unknown' } |
            Select-Object -Unique
    )

    $files = if ($LocalizedWinPEOnly) {
        @(Get-AIOLangAdkWinPEPackageFiles -WinPERoot $RepositoryRoot -LocaleFilter $normalizedLocales -ArchitectureFilter $normalizedArchitectures)
    }
    else {
        @(Get-AIOLangRepositoryPackageFiles -RepositoryRoot $RepositoryRoot)
    }

    if ($SourceName -eq 'ADK WinPE') {
        $script:AIOLangAdkScanSummary = [pscustomobject]@{
            CandidateCount  = $files.Count
            AnalyzedCount   = 0
            FullScanSkipped = $false
            Reason          = $null
        }
    }

    $signatureLines = New-Object System.Collections.Generic.List[string]
    foreach ($file in $files) {
        [void]$signatureLines.Add(('{0}|{1}|{2}' -f $file.FullName.ToLowerInvariant(), [int64]$file.Length, [int64]$file.LastWriteTimeUtc.Ticks))
    }
    [void]$signatureLines.Add(('Locales={0};Architectures={1};Builds={2};Fast={3}' -f ($normalizedLocales -join ','), ($normalizedArchitectures -join ','), (@($TargetBuilds) -join ','), [bool]$FastAdkProbe))
    $inventoryCacheKey = Get-AIOLangTextSha256 -Text (([string]$SourceName + "`n" + ($signatureLines -join "`n")) + "`n")

    $rawInventory = $null
    if ($script:AIOLangRepositoryInventoryCache.ContainsKey($inventoryCacheKey)) {
        $script:AIOLangOptimizationStats.RepositoryCacheHits++
        $rawInventory = [object[]]$script:AIOLangRepositoryInventoryCache[$inventoryCacheKey]
        if ($SourceName -eq 'ADK WinPE' -and $script:AIOLangAdkScanSummary) {
            $script:AIOLangAdkScanSummary.AnalyzedCount = $rawInventory.Count
            $script:AIOLangAdkScanSummary.Reason = Get-AIOString 'lenguajes.adk_reason_cached'
        }
    }
    else {
        if ($files.Count -eq 0) {
            if ($AllowEmpty) { return [object[]]@() }
            throw (Get-AIOString 'errors.e418')
        }

        $metadataRoot = Join-Path $ScratchRoot 'Metadata'
        Initialize-AIOLangDirectory -Path $metadataRoot -Empty
        $inventory = New-Object System.Collections.Generic.List[object]
        $scanFiles = [System.IO.FileInfo[]]$files
        $skipFullScan = $false
        $progScanAct = Get-AIOString 'lenguajes.prog_scan_act' $SourceName

        try {
            if ($FastAdkProbe -and $LocalizedWinPEOnly -and @($TargetBuilds).Count -gt 0) {
                $probeFiles = @(Get-AIOLangAdkProbeFiles -Files $files)
                $probeInventory = New-Object System.Collections.Generic.List[object]
                foreach ($probeFile in $probeFiles) {
                    try {
                        $probeItem = Get-AIOLangPackageMetadata -PackagePath $probeFile.FullName -MetadataRoot $metadataRoot
                        if ($probeItem.Category -ne 'Unknown') {
                            $probeItem = $probeItem.PSObject.Copy()
                            if ($probeItem.PSObject.Properties['Source']) { $probeItem.Source = $SourceName }
                            else { $probeItem | Add-Member -MemberType NoteProperty -Name Source -Value $SourceName }
                            if ($probeItem.PSObject.Properties['SourceRoot']) { $probeItem.SourceRoot = $RepositoryRoot }
                            else { $probeItem | Add-Member -MemberType NoteProperty -Name SourceRoot -Value $RepositoryRoot }
                            [void]$probeInventory.Add($probeItem)
                        }
                    }
                    catch {
                        Write-AIOLangLog -Level WARN -Message "No se pudo sondear '$($probeFile.FullName)': $($_.Exception.Message)"
                    }
                }

                $probeItems = [object[]]$probeInventory.ToArray()
                $knownProbeBuilds = @($probeItems | Where-Object { $_.Build } | Select-Object -ExpandProperty Build -Unique)
                $hasCompatibleFamily = $false
                foreach ($targetBuild in @($TargetBuilds | Where-Object { $_ -gt 0 })) {
                    foreach ($packageBuild in $knownProbeBuilds) {
                        if (Test-AIOLangBuildCompatibility -TargetBuild $targetBuild -PackageBuild $packageBuild) {
                            $hasCompatibleFamily = $true
                            break
                        }
                    }
                    if ($hasCompatibleFamily) { break }
                }

                if ($probeItems.Count -gt 0 -and $knownProbeBuilds.Count -gt 0 -and -not $hasCompatibleFamily) {
                    foreach ($probeItem in $probeItems) { [void]$inventory.Add($probeItem) }
                    $skipFullScan = $true
                    if ($script:AIOLangAdkScanSummary) {
                        $script:AIOLangAdkScanSummary.AnalyzedCount = $probeItems.Count
                        $script:AIOLangAdkScanSummary.FullScanSkipped = $true
                        $script:AIOLangAdkScanSummary.Reason = Get-AIOString 'lenguajes.adk_reason_incompat' ($knownProbeBuilds -join ', ')
                    }
                    Write-AIOLangLog -Level INFO -Message ("ADK WinPE: se analizaron {0} paquete(s) representativo(s) de {1}; el escaneo completo se omitio porque la build {2} no es compatible con los objetivos {3}." -f $probeItems.Count, $files.Count, ($knownProbeBuilds -join ', '), (@($TargetBuilds) -join ', '))
                }
            }

            if (-not $skipFullScan) {
                $position = 0
                foreach ($file in $scanFiles) {
                    Write-Progress -Activity $progScanAct -Status (Get-AIOString 'lenguajes.prog_scan_cur' $position $scanFiles.Count $file.Name) -PercentComplete ([int][math]::Floor(($position * 100.0) / [math]::Max(1, $scanFiles.Count)))
                    try {
                        $item = Get-AIOLangPackageMetadata -PackagePath $file.FullName -MetadataRoot $metadataRoot
                        if ($item.Category -ne 'Unknown') {
                            $item = $item.PSObject.Copy()
                            if ($item.PSObject.Properties['Source']) { $item.Source = $SourceName }
                            else { $item | Add-Member -MemberType NoteProperty -Name Source -Value $SourceName }
                            if ($item.PSObject.Properties['SourceRoot']) { $item.SourceRoot = $RepositoryRoot }
                            else { $item | Add-Member -MemberType NoteProperty -Name SourceRoot -Value $RepositoryRoot }
                            [void]$inventory.Add($item)
                        }
                        else {
                            Write-AIOLangLog -Level WARN -Message "Archivo CAB/ESD no reconocido como paquete de idioma: '$($file.FullName)'."
                        }
                    }
                    catch {
                        Write-AIOLangLog -Level WARN -Message "No se pudo analizar '$($file.FullName)': $($_.Exception.Message)"
                    }
                    finally {
                        $position++
                        Write-Progress -Activity $progScanAct -Status (Get-AIOString 'lenguajes.prog_scan_done' $position $scanFiles.Count $file.Name) -PercentComplete ([int][math]::Floor(($position * 100.0) / [math]::Max(1, $scanFiles.Count)))
                    }
                }
                if ($script:AIOLangAdkScanSummary) {
                    $script:AIOLangAdkScanSummary.AnalyzedCount = $scanFiles.Count
                    $script:AIOLangAdkScanSummary.FullScanSkipped = $false
                    $script:AIOLangAdkScanSummary.Reason = Get-AIOString 'lenguajes.adk_reason_compat'
                }
            }
        }
        finally {
            Write-Progress -Activity $progScanAct -Completed
            Remove-Item -LiteralPath $metadataRoot -Recurse -Force -ErrorAction SilentlyContinue
        }

        $rawInventory = [object[]]($inventory.ToArray() | Sort-Object Category, Locale, Architecture, Priority, Name)
        $script:AIOLangRepositoryInventoryCache[$inventoryCacheKey] = $rawInventory
    }

    $resultInventory = [object[]]$rawInventory
    if ($normalizedLocales.Count -gt 0) {
        $resultInventory = [object[]]@(
            $rawInventory | Where-Object {
                $_.Locale -and (Normalize-AIOLangLocale -Locale ([string]$_.Locale)) -in $normalizedLocales
            }
        )
    }
    if ($normalizedArchitectures.Count -gt 0) {
        $resultInventory = [object[]]@($resultInventory | Where-Object { $_.Architecture -in $normalizedArchitectures })
    }

    if ($resultInventory.Count -eq 0 -and -not $AllowEmpty) {
        if ($normalizedLocales.Count -gt 0) {
            throw (Get-AIOString 'errors.e430' -FormatArgs @(($normalizedLocales -join ', ')))
        }
        throw (Get-AIOString 'errors.e427')
    }

    return $resultInventory
}

function Show-AIOLangInventorySummary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [object[]]$Inventory,
        [object[]]$TargetImages
    )

    $languages = @($Inventory | Where-Object { $_.Category -eq 'LanguagePack' -and $_.Locale } | Group-Object Locale | Sort-Object Name)
    if ($languages.Count -eq 0) {
        Write-Host (Get-AIOString 'lenguajes.no_lp_detected') -ForegroundColor Red
        return
    }

    $showCompatibilityLegend = $false
    foreach ($group in $languages) {
        $locale = $group.Name
        Write-Host " $locale" -ForegroundColor Cyan
        $targetArchitectures = @($TargetImages | ForEach-Object { Convert-AIOLangArchitectureName -Architecture $_.Architecture } | Where-Object { $_ } | Select-Object -Unique)
        foreach ($archGroup in @($group.Group | Group-Object Architecture | Sort-Object Name)) {
            $architecture = Convert-AIOLangArchitectureName -Architecture $archGroup.Name
            if ($targetArchitectures.Count -gt 0 -and $architecture -notin $targetArchitectures) { continue }
            $targetImagesForArchitecture = @($TargetImages | Where-Object {
                (Convert-AIOLangArchitectureName -Architecture $_.Architecture) -eq $architecture
            })

            $lpCount = @($archGroup.Group | Where-Object { $_.Supported }).Count
            $allFod = @($Inventory | Where-Object {
                $_.Category -eq 'LanguageFOD' -and $_.Locale -eq $locale -and
                $_.Architecture -eq $architecture -and $_.Supported
            })
            $allWinPE = @($Inventory | Where-Object {
                $_.Category -eq 'WinPE' -and $_.Locale -eq $locale -and
                $_.Architecture -eq $architecture -and $_.Supported
            })

            if ($targetImagesForArchitecture.Count -gt 0) {
                $compatibleFod = @(Get-AIOLangCompatiblePackagesForTargets -Inventory $Inventory -TargetImages $targetImagesForArchitecture -Locales @($locale) -Category 'LanguageFOD')
                $compatibleWinPE = @(Get-AIOLangCompatiblePackagesForTargets -Inventory $Inventory -TargetImages $targetImagesForArchitecture -Locales @($locale) -Category 'WinPE')
            }
            else {
                $compatibleFod = $allFod
                $compatibleWinPE = $allWinPE
            }

            $fodText = if ($compatibleFod.Count -eq $allFod.Count) {
                [string]$compatibleFod.Count
            }
            else {
                $showCompatibilityLegend = $true
                "$($compatibleFod.Count)/$($allFod.Count)"
            }

            $winPeText = if ($compatibleWinPE.Count -eq $allWinPE.Count) {
                [string]$compatibleWinPE.Count
            }
            else {
                $showCompatibilityLegend = $true
                "$($compatibleWinPE.Count)/$($allWinPE.Count)"
            }

            $bytes = [long](($archGroup.Group | Measure-Object Size -Sum).Sum)
            Write-Host (Get-AIOString 'lenguajes.inv_arch_row' $architecture $lpCount $fodText $winPeText (Format-AIOLangByteSize -Bytes $bytes)) -ForegroundColor White
        }
    }

    if ($showCompatibilityLegend) {
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.fmt_compat_media') -ForegroundColor DarkGray
    }

    $targetArchitectures = @($TargetImages | ForEach-Object { Convert-AIOLangArchitectureName -Architecture $_.Architecture } | Where-Object { $_ } | Select-Object -Unique)
    $hiddenArchitectures = @($Inventory | Where-Object {
        $_.Category -eq 'LanguagePack' -and $_.Supported -and
        $targetArchitectures.Count -gt 0 -and $_.Architecture -notin $targetArchitectures
    } | Select-Object -ExpandProperty Architecture -Unique | Sort-Object)
    if ($hiddenArchitectures.Count -gt 0) {
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.hidden_archs' ($hiddenArchitectures -join ', ')) -ForegroundColor DarkGray
    }

    $unsupported = @($Inventory | Where-Object { -not $_.Supported })
    if ($unsupported.Count -gt 0) {
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.unsupported_warn' $unsupported.Count) -ForegroundColor Yellow
        foreach ($item in $unsupported | Select-Object -First 12) {
            Write-AIOLangWrappedHost "   - $($item.Name): $($item.Reason)" -ForegroundColor DarkGray
        }
    }
}

function Get-AIOLangInstallImagePath {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$MediaRoot)

    $sources = Join-Path $MediaRoot 'sources'
    $wim = Join-Path $sources 'install.wim'
    $esd = Join-Path $sources 'install.esd'
    $swm = Join-Path $sources 'install.swm'
    if (Test-Path -LiteralPath $wim -PathType Leaf) { return $wim }
    if (Test-Path -LiteralPath $esd -PathType Leaf) { return $esd }
    if (Test-Path -LiteralPath $swm -PathType Leaf) {
        throw (Get-AIOString 'errors.e165')
    }
    throw (Get-AIOString 'errors.e445' -FormatArgs @($MediaRoot))
}

function Get-AIOLangImageMetadata {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$ImagePath, [switch]$SkipServicingEvidence)

    $records = @(Get-AIOLangImageRecords -ImagePath $ImagePath)
    if ($records.Count -eq 0) { throw (Get-AIOString 'errors.e425' -FormatArgs @($ImagePath)) }
    $details = New-Object System.Collections.Generic.List[object]
    foreach ($record in $records) {
        $languages = New-Object System.Collections.Generic.List[string]
        foreach ($language in @($record.Languages)) {
            $normalized = Normalize-AIOLangLocale -Locale ([string]$language)
            if ($normalized -and $normalized -notin $languages) { [void]$languages.Add($normalized) }
        }
        $defaultLanguage = Normalize-AIOLangLocale -Locale ([string]$record.DefaultLanguage)
        if ($defaultLanguage -and $defaultLanguage -notin $languages) { [void]$languages.Add($defaultLanguage) }
        $obj = [pscustomobject]@{
            ImageIndex       = [int]$record.ImageIndex
            ImageName        = [string]$record.ImageName
            ImageDescription = [string]$record.ImageDescription
            Architecture     = Convert-AIOLangArchitectureName -Architecture $record.Architecture
            Version          = [version]$record.Version
            Build            = [int]$record.Build
            DefaultLanguage  = $defaultLanguage
            Languages        = [string[]]$languages.ToArray()
            InstallationType = [string]$record.InstallationType
            EditionId        = [string]$record.EditionId
            ProductFamily    = $null
        }
        $obj.ProductFamily = Get-AIOLangImageProductFamily -Image $obj
        [void]$details.Add($obj)
    }
    if (-not $SkipServicingEvidence) { Set-AIOLangImageServicingMetadata -ImagePath $ImagePath -Images ([object[]]$details.ToArray()) }
    return [object[]]$details.ToArray()
}


function Select-AIOLangInstallIndexes {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [object[]]$Images)

    Write-Host (Get-AIOString 'lenguajes.avail_indexes') -ForegroundColor Yellow
    foreach ($image in $Images) {
        $knownLanguages = @($image.Languages | Where-Object { $_ } | Select-Object -Unique)
        $languageText = if ($image.DefaultLanguage) {
            $image.DefaultLanguage
        }
        elseif ($knownLanguages.Count -eq 1) {
            $knownLanguages[0]
        }
        elseif ($knownLanguages.Count -gt 1) {
            "$($knownLanguages[0]) (+$($knownLanguages.Count - 1))"
        }
        else {
            'N/D'
        }
        Write-Host (Get-AIOString 'lenguajes.img_list_fmt' $image.ImageIndex $image.ImageName $image.Version $image.Architecture $languageText) -ForegroundColor White
    }

    while ($true) {
        $answer = ([string](Read-Host (Get-AIOString 'lenguajes.indexes_prompt'))).Trim().ToUpperInvariant()
        if ($answer -eq 'T') { return @($Images | ForEach-Object { [int]$_.ImageIndex }) }
        $tokens = @($answer -split '[,; ]+' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        $requestedList = New-Object System.Collections.Generic.List[int]
        $hasBadToken = $false
        foreach ($token in $tokens) {
            $parsed = 0
            if ([int]::TryParse($token, [System.Globalization.NumberStyles]::None, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) {
                [void]$requestedList.Add($parsed)
            }
            else {
                $hasBadToken = $true
                break
            }
        }
        $requested = @($requestedList.ToArray() | Sort-Object -Unique)
        $valid = @($Images | ForEach-Object { [int]$_.ImageIndex })
        $invalid = @($requested | Where-Object { $_ -notin $valid })
        if (-not $hasBadToken -and $requested.Count -gt 0 -and $invalid.Count -eq 0) { return $requested }
        Write-Host (Get-AIOString 'actualizaciones.indexes_invalid') -ForegroundColor Red
    }
}

function Get-AIOLangCompatiblePackagesForTargets {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [object[]]$Inventory,
        [Parameter(Mandatory = $true)] [object[]]$TargetImages,
        [Parameter(Mandatory = $true)] [string[]]$Locales,
        [Parameter(Mandatory = $true)] [ValidateSet('LanguagePack', 'LanguageFOD', 'WinPE')] [string]$Category
    )

    $seen = @{}
    $result = New-Object System.Collections.Generic.List[object]
    foreach ($image in @($TargetImages)) {
        foreach ($package in @(Get-AIOLangPackagesForImage -Inventory $Inventory -Image $image -Locales $Locales -Category $Category)) {
            if (-not $package -or [string]::IsNullOrWhiteSpace([string]$package.FilePath)) { continue }
            if ($seen.ContainsKey($package.FilePath)) { continue }
            $seen[$package.FilePath] = $true
            [void]$result.Add($package)
        }
    }
    return [object[]]$result.ToArray()
}

function Select-AIOLangLocales {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [object[]]$Inventory,
        [object[]]$TargetImages,
        [AllowNull()] [AllowEmptyCollection()] [object[]]$BootImages = @()
    )

    $setupBootTarget = $null
    $mediaProductFamily = 'Unknown'
    if (@($TargetImages).Count -gt 0) {
        $selectedProductFamilies = @($TargetImages | ForEach-Object {
            if ($_.PSObject.Properties['ProductFamily'] -and $_.ProductFamily) { [string]$_.ProductFamily }
            else { Get-AIOLangImageProductFamily -Image $_ }
        } | Where-Object { $_ -and $_ -ne 'WinPE' } | Select-Object -Unique)
        if ($selectedProductFamilies.Count -eq 1) { $mediaProductFamily = [string]$selectedProductFamilies[0] }
    }
    if (@($BootImages).Count -gt 0) {
        $setupBootIndex = Get-AIOLangSetupBootImageIndex -Images $BootImages
        $setupBootTarget = @($BootImages | Where-Object { [int]$_.ImageIndex -eq $setupBootIndex } | Select-Object -First 1)[0]
    }

    $coverageImagesForArch = @($TargetImages) + $(if ($setupBootTarget) { @($setupBootTarget) } else { @() })
    $targetArchitectures = @($coverageImagesForArch | ForEach-Object { Convert-AIOLangArchitectureName -Architecture $_.Architecture } | Where-Object { $_ } | Select-Object -Unique)
    $candidateLocales = @($Inventory | Where-Object {
        $_.Category -eq 'LanguagePack' -and $_.Locale -and $_.Supported -and
        ($targetArchitectures.Count -eq 0 -or $_.Architecture -in $targetArchitectures)
    } | Select-Object -ExpandProperty Locale -Unique | Sort-Object)
    if (@($TargetImages).Count -gt 0) {
        $locales = @($candidateLocales | Where-Object {
            $localeCandidate = [string]$_
            $missingTarget = @($TargetImages | Where-Object {
                $family = if ($_.PSObject.Properties['ProductFamily'] -and $_.ProductFamily) { [string]$_.ProductFamily } else { Get-AIOLangImageProductFamily -Image $_ }
                -not (Get-AIOLangBestPackage -Packages $Inventory -Locale $localeCandidate -Architecture $_.Architecture -Build $_.Build -Category 'LanguagePack' -ProductFamily $family -ServicingBuilds (Get-AIOLangImageServicingBuilds -Image $_))
            })
            if ($missingTarget.Count -gt 0) { return $false }
            if ($setupBootTarget) {
                $bootSetupPkg = Get-AIOLangBestPackage -Packages $Inventory -Locale $localeCandidate -Architecture $setupBootTarget.Architecture -Build $setupBootTarget.Build -Category 'LanguagePack' -ProductFamily $mediaProductFamily -ServicingBuilds (Get-AIOLangImageServicingBuilds -Image $setupBootTarget)
                if (-not $bootSetupPkg) { return $false }
            }
            return $true
        })
    }
    else { $locales = $candidateLocales }
    if ($locales.Count -eq 0) { throw (Get-AIOString 'errors.e404') }

    Write-Host (Get-AIOString 'lenguajes.avail_langs') -ForegroundColor Yellow
    for ($i = 0; $i -lt $locales.Count; $i++) {
        $locale = $locales[$i]
        $architectures = @($Inventory | Where-Object {
            $_.Category -eq 'LanguagePack' -and $_.Locale -eq $locale -and $_.Supported -and
            ($targetArchitectures.Count -eq 0 -or $_.Architecture -in $targetArchitectures)
        } | Select-Object -ExpandProperty Architecture -Unique | Sort-Object)
        $allFod = @($Inventory | Where-Object {
            $_.Category -eq 'LanguageFOD' -and $_.Locale -eq $locale -and $_.Supported -and
            ($targetArchitectures.Count -eq 0 -or $_.Architecture -in $targetArchitectures)
        })
        $allWinPE = @($Inventory | Where-Object {
            $_.Category -eq 'WinPE' -and $_.Locale -eq $locale -and $_.Supported -and
            ($targetArchitectures.Count -eq 0 -or $_.Architecture -in $targetArchitectures)
        })

        if (@($TargetImages).Count -gt 0) {
            $compatibleFod = @(Get-AIOLangCompatiblePackagesForTargets -Inventory $Inventory -TargetImages $TargetImages -Locales @($locale) -Category 'LanguageFOD')
            $compatibleWinPE = @(Get-AIOLangCompatiblePackagesForTargets -Inventory $Inventory -TargetImages $TargetImages -Locales @($locale) -Category 'WinPE')
        }
        else {
            $compatibleFod = $allFod
            $compatibleWinPE = $allWinPE
        }

        $fodText = if ($compatibleFod.Count -eq $allFod.Count) { [string]$compatibleFod.Count } else { "$($compatibleFod.Count)/$($allFod.Count)" }
        $winPeText = if ($compatibleWinPE.Count -eq $allWinPE.Count) { [string]$compatibleWinPE.Count } else { "$($compatibleWinPE.Count)/$($allWinPE.Count)" }
        Write-Host (Get-AIOString 'lenguajes.locale_row_fmt' ($i + 1) $locale ($architectures -join ', ') $fodText $winPeText) -ForegroundColor White
    }

    Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.fmt_compat_other') -ForegroundColor DarkGray

    while ($true) {
        $answer = ([string](Read-Host (Get-AIOString 'lenguajes.langs_prompt'))).Trim().ToUpperInvariant()
        if ($answer -eq 'T') { return [string[]]$locales }
        $tokens = @($answer -split '[,; ]+' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        $numbersList = New-Object System.Collections.Generic.List[int]
        $hasBadToken = $false
        foreach ($token in $tokens) {
            $parsed = 0
            if ([int]::TryParse($token, [System.Globalization.NumberStyles]::None, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) {
                [void]$numbersList.Add($parsed)
            }
            else {
                $hasBadToken = $true
                break
            }
        }
        $numbers = @($numbersList.ToArray() | Sort-Object -Unique)
        $invalid = @($numbers | Where-Object { $_ -lt 1 -or $_ -gt $locales.Count })
        if (-not $hasBadToken -and $numbers.Count -gt 0 -and $invalid.Count -eq 0) {
            return [string[]]@($numbers | ForEach-Object { $locales[$_ - 1] })
        }
        Write-Host (Get-AIOString 'conversion.index_invalid') -ForegroundColor Red
    }
}

function Get-AIOLangBestPackage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [AllowNull()] [AllowEmptyCollection()] [object[]]$Packages,
        [Parameter(Mandatory = $true)] [string]$Locale,
        [Parameter(Mandatory = $true)] [string]$Architecture,
        [Parameter(Mandatory = $true)] [int]$Build,
        [Parameter(Mandatory = $true)] [string]$Category,
        [string]$ProductFamily = 'Unknown',
        [AllowNull()] [AllowEmptyCollection()] [int[]]$ServicingBuilds = @()
    )

    $normalizedPackages = @($Packages | Where-Object { $null -ne $_ })
    if ($normalizedPackages.Count -eq 0) { return $null }

    $candidates = @($normalizedPackages | Where-Object {
        $packageFamily = if ($_.PSObject.Properties['ProductFamily']) { [string]$_.ProductFamily } else { 'Neutral' }
        $_.Category -eq $Category -and $_.Supported -and $_.Locale -eq $Locale -and
        $_.Architecture -eq $Architecture -and
        (Test-AIOLangBuildCompatibility -TargetBuild $Build -PackageBuild $_.Build -ServicingBuilds $ServicingBuilds) -and
        (Test-AIOLangProductCompatibility -ImageFamily $ProductFamily -PackageFamily $packageFamily -Category $Category)
    })
    if ($candidates.Count -eq 0) { return $null }

    return @($candidates | Sort-Object @{ Expression = {
        $packageFamily = if ($_.PSObject.Properties['ProductFamily']) { [string]$_.ProductFamily } else { 'Neutral' }
        if ($ProductFamily -notin @('Unknown','WinPE') -and $packageFamily -eq $ProductFamily) { 0 }
        elseif ($packageFamily -eq 'Neutral') { 1 }
        else { 2 }
    }}, @{ Expression = {
        if ($null -ne $_.Build -and [int]$_.Build -eq $Build) { 0 }
        elseif ($null -ne $_.Build -and [int]$_.Build -gt 0) { 1 }
        else { 2 }
    }}, @{ Expression = { if ($null -ne $_.Build) { [int]$_.Build } else { 0 } }; Descending = $true },
       @{ Expression = { if ($_.Version) { $_.Version } else { [version]'0.0.0.0' } }; Descending = $true }, Name | Select-Object -First 1)[0]
}


function Assert-AIOLangPackageCoverage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [object[]]$Inventory,
        [Parameter(Mandatory = $true)] [object[]]$Images,
        [Parameter(Mandatory = $true)] [int[]]$Indexes,
        [Parameter(Mandatory = $true)] [string[]]$Locales,
        [AllowNull()] [AllowEmptyCollection()] [object[]]$BootImages = @()
    )

    $selectedImages = @($Images | Where-Object { [int]$_.ImageIndex -in $Indexes })
    $missing = New-Object System.Collections.Generic.List[string]
    foreach ($image in $selectedImages) {
        foreach ($locale in $Locales) {
            $imageFamily = if ($image.PSObject.Properties['ProductFamily'] -and $image.ProductFamily) { [string]$image.ProductFamily } else { Get-AIOLangImageProductFamily -Image $image }
            $package = Get-AIOLangBestPackage -Packages $Inventory -Locale $locale -Architecture $image.Architecture -Build $image.Build -Category 'LanguagePack' -ProductFamily $imageFamily -ServicingBuilds (Get-AIOLangImageServicingBuilds -Image $image)
            if (-not $package) {
                [void]$missing.Add("$locale / $($image.Architecture) / build $($image.Build) (indice $($image.ImageIndex))")
            }
        }
    }

    if (@($BootImages).Count -gt 0) {
        $setupBootIndex = Get-AIOLangSetupBootImageIndex -Images $BootImages
        $setupBootImage = @($BootImages | Where-Object { [int]$_.ImageIndex -eq $setupBootIndex } | Select-Object -First 1)[0]
        if ($setupBootImage) {
            $selectedProductFamilies = @($selectedImages | ForEach-Object {
                if ($_.PSObject.Properties['ProductFamily'] -and $_.ProductFamily) { [string]$_.ProductFamily }
                else { Get-AIOLangImageProductFamily -Image $_ }
            } | Where-Object { $_ -and $_ -ne 'WinPE' } | Select-Object -Unique)
            $mediaProductFamily = if ($selectedProductFamilies.Count -eq 1) { [string]$selectedProductFamilies[0] } else { 'Unknown' }
            foreach ($locale in $Locales) {
                $setupPackage = Get-AIOLangBestPackage -Packages $Inventory -Locale $locale -Architecture $setupBootImage.Architecture -Build $setupBootImage.Build -Category 'LanguagePack' -ProductFamily $mediaProductFamily -ServicingBuilds (Get-AIOLangImageServicingBuilds -Image $setupBootImage)
                if (-not $setupPackage) {
                    [void]$missing.Add("$locale / $($setupBootImage.Architecture) / build $($setupBootImage.Build) (boot.wim Setup indice $($setupBootImage.ImageIndex))")
                }
            }
        }
    }

    if ($missing.Count -gt 0) {
        throw (Get-AIOString 'errors.e263' -FormatArgs @(($missing -join '; ')))
    }

    return [pscustomobject]@{
        Images        = $selectedImages
        Architectures = @($selectedImages | Select-Object -ExpandProperty Architecture -Unique | Sort-Object)
        Builds        = @($selectedImages | Select-Object -ExpandProperty Build -Unique | Sort-Object)
    }
}

function Select-AIOLangDefaultLocale {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [object[]]$SelectedImages,
        [Parameter(Mandatory = $true)] [string[]]$SelectedLocales
    )

    $commonExisting = @()
    $imagesWithLanguageMetadata = @($SelectedImages | Where-Object { @($_.Languages | Where-Object { $_ }).Count -gt 0 })
    if ($imagesWithLanguageMetadata.Count -eq $SelectedImages.Count -and $SelectedImages.Count -gt 0) {
        $commonExisting = @($imagesWithLanguageMetadata[0].Languages | Where-Object { $_ } | ForEach-Object { Normalize-AIOLangLocale -Locale $_ } | Select-Object -Unique)
        foreach ($image in $imagesWithLanguageMetadata | Select-Object -Skip 1) {
            $imageLanguages = @($image.Languages | Where-Object { $_ } | ForEach-Object { Normalize-AIOLangLocale -Locale $_ } | Select-Object -Unique)
            $commonExisting = @($commonExisting | Where-Object { $_ -in $imageLanguages })
        }
    }
    else {
        $defaults = @($SelectedImages | Where-Object { $_.DefaultLanguage } | Select-Object -ExpandProperty DefaultLanguage -Unique)
        if ($defaults.Count -eq 1 -and @($SelectedImages | Where-Object { $_.DefaultLanguage -eq $defaults[0] }).Count -eq $SelectedImages.Count) {
            $commonExisting = @($defaults[0])
        }
    }

    $options = New-Object System.Collections.Generic.List[string]
    foreach ($item in @($commonExisting | Sort-Object) + $SelectedLocales) {
        if ($item -and $item -notin $options) { [void]$options.Add($item) }
    }
    if ($options.Count -eq 0) { return $SelectedLocales[0] }

    Write-Host (Get-AIOString 'lenguajes.default_lang_header') -ForegroundColor Yellow
    for ($i = 0; $i -lt $options.Count; $i++) {
        $tag = if ($options[$i] -in $commonExisting) { Get-AIOString 'lenguajes.tag_existing_all' } else { Get-AIOString 'lenguajes.tag_new' }
        Write-Host ("   [{0}] {1} ({2})" -f ($i + 1), $options[$i], $tag) -ForegroundColor White
    }
    while ($true) {
        $answer = ([string](Read-Host (Get-AIOString 'lenguajes.default_lang_prompt'))).Trim()
        $number = 0
        if ([int]::TryParse($answer, [System.Globalization.NumberStyles]::None, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$number)) {
            if ($number -ge 1 -and $number -le $options.Count) { return $options[$number - 1] }
        }
        Write-Host (Get-AIOString 'conversion.index_invalid') -ForegroundColor Red
    }
}

function Get-AIOLangPackagesForImage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [object[]]$Inventory,
        [Parameter(Mandatory = $true)] [object]$Image,
        [Parameter(Mandatory = $true)] [string[]]$Locales,
        [Parameter(Mandatory = $true)] [ValidateSet('LanguagePack', 'LanguageFOD', 'WinPE')] [string]$Category
    )

    $imageFamily = if ($Image.PSObject.Properties['ProductFamily'] -and $Image.ProductFamily) { [string]$Image.ProductFamily } else { Get-AIOLangImageProductFamily -Image $Image }
    $result = @($Inventory | Where-Object {
        $packageFamily = if ($_.PSObject.Properties['ProductFamily']) { [string]$_.ProductFamily } else { 'Neutral' }
        $_.Category -eq $Category -and $_.Supported -and $_.Locale -in $Locales -and
        $_.Architecture -eq $Image.Architecture -and
        (Test-AIOLangBuildCompatibility -TargetBuild ([int]$Image.Build) -PackageBuild $_.Build -ServicingBuilds (Get-AIOLangImageServicingBuilds -Image $Image)) -and
        (Test-AIOLangProductCompatibility -ImageFamily $imageFamily -PackageFamily $packageFamily -Category $Category)
    })

    if ($Category -eq 'LanguagePack') {
        $best = New-Object System.Collections.Generic.List[object]
        foreach ($locale in $Locales) {
            $item = Get-AIOLangBestPackage -Packages $result -Locale $locale -Architecture $Image.Architecture -Build $Image.Build -Category 'LanguagePack' -ProductFamily $imageFamily -ServicingBuilds (Get-AIOLangImageServicingBuilds -Image $Image)
            if ($item) { [void]$best.Add($item) }
        }
        return [object[]]$best.ToArray()
    }

    $deduplicated = New-Object System.Collections.Generic.List[object]
    foreach ($group in @($result | Group-Object Locale, IdentityName)) {
        $item = @($group.Group | Sort-Object @{ Expression = {
            $packageFamily = if ($_.PSObject.Properties['ProductFamily']) { [string]$_.ProductFamily } else { 'Neutral' }
            if ($imageFamily -notin @('Unknown','WinPE') -and $packageFamily -eq $imageFamily) { 0 }
            elseif ($packageFamily -eq 'Neutral' -or $Category -eq 'WinPE') { 1 }
            else { 2 }
        }}, @{ Expression = {
            if ($null -ne $_.Build -and [int]$_.Build -eq [int]$Image.Build) { 0 }
            elseif ($null -ne $_.Build -and [int]$_.Build -gt 0) { 1 }
            else { 2 }
        }}, @{ Expression = { if ($null -ne $_.Build) { [int]$_.Build } else { 0 } }; Descending = $true },
           @{ Expression = { if ($_.Version) { $_.Version } else { [version]'0.0.0.0' } }; Descending = $true }, Name | Select-Object -First 1)[0]
        [void]$deduplicated.Add($item)
    }
    # Sin coincidencias, devolver cero elementos: el cast de una tuberia
    # vacia sin @() emite $null y crea un paquete fantasma en los consumidores.
    return [object[]]@($deduplicated.ToArray() | Sort-Object Priority, Locale, Name)
}


function Get-AIOLangWinPECompatibilityReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [object[]]$Inventory,
        [Parameter(Mandatory = $true)] [object[]]$TargetImages,
        [Parameter(Mandatory = $true)] [string[]]$Locales,
        [Parameter(Mandatory = $true)] [string]$Context,
        [switch]$ExcludeAdkSource
    )

    $rows = New-Object System.Collections.Generic.List[object]
    $seenTargets = @{}
    $filteredInventory = if ($ExcludeAdkSource) {
        @($Inventory | Where-Object {
            $pkgSource = if ($_.PSObject.Properties['Source']) { $_.Source } else { 'Repositorio' }
            -not ($_.Category -eq 'WinPE' -and $pkgSource -eq 'ADK WinPE')
        })
    }
    else {
        $Inventory
    }
    foreach ($image in @($TargetImages)) {
        $architecture = Convert-AIOLangArchitectureName -Architecture $image.Architecture
        $build = [int]$image.Build
        $key = "$architecture|$build|$((Get-AIOLangImageServicingBuilds -Image $image) -join ',')"
        if ($seenTargets.ContainsKey($key)) { continue }
        $seenTargets[$key] = $true

        $compatibleRaw = @(Get-AIOLangPackagesForImage -Inventory $Inventory -Image $image -Locales $Locales -Category 'WinPE')
        $compatible = @(if ($ExcludeAdkSource) {
            if (@($filteredInventory).Count -gt 0) {
                Get-AIOLangPackagesForImage -Inventory $filteredInventory -Image $image -Locales $Locales -Category 'WinPE'
            }
        }
        else {
            $compatibleRaw
        })
        # Microsoft indica usar el idioma del ISO de Languages and Optional
        # Features (no el ADK) para localizar WinRE. Si el unico CAB WinPE
        # compatible por build/arquitectura/idioma viene del ADK, se marca
        # para que el diagnostico lo explique en vez de mostrar un simple
        # desfase de build.
        $adkOnlyMatch = [bool]($ExcludeAdkSource -and @($compatible).Count -eq 0 -and @($compatibleRaw).Count -gt 0)
        $sameTarget = @($Inventory | Where-Object {
            $_.Category -eq 'WinPE' -and $_.Supported -and $_.Locale -in $Locales -and $_.Architecture -eq $architecture
        })
        $availableBuilds = @($sameTarget | Where-Object { $null -ne $_.Build } | Select-Object -ExpandProperty Build -Unique | Sort-Object)
        $referenceBuilds = @($Inventory | Where-Object {
            $_.Supported -and $_.Locale -in $Locales -and $_.Architecture -eq $architecture -and
            $_.Category -in @('LanguagePack', 'LanguageFOD') -and $null -ne $_.Build
        } | Select-Object -ExpandProperty Build -Unique | Sort-Object)
        $family = Get-AIOLangBuildFamily -Build $build -ReferenceBuilds $referenceBuilds -ServicingBuilds (Get-AIOLangImageServicingBuilds -Image $image)
        $availableFamilies = @(Get-AIOLangBuildFamiliesFromPackages -Packages $sameTarget)
        $availableVersions = @($sameTarget | Where-Object { $_.Version } | Select-Object -ExpandProperty Version -Unique | Sort-Object)
        $availableSources = @($sameTarget | ForEach-Object { if ($_.PSObject.Properties['Source']) { $_.Source } else { 'Repositorio' } } | Select-Object -Unique | Sort-Object)

        [void]$rows.Add([pscustomobject]@{
            Context           = $Context
            Architecture      = $architecture
            ImageBuild        = $build
            RequiredFamily    = $family
            Locales           = [string[]]$Locales
            CompatibleCount   = @($compatible).Count
            AdkOnlyMatch      = $adkOnlyMatch
            AvailableCount    = $sameTarget.Count
            AvailableBuilds   = [int[]]$availableBuilds
            AvailableFamilies = [int[]]$availableFamilies
            AvailableVersions = [version[]]$availableVersions
            AvailableSources  = [string[]]$availableSources
        })
    }
    return [object[]]$rows.ToArray()
}

function Show-AIOLangWinPECompatibilityDiagnostics {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [object[]]$Reports,
        [Parameter(Mandatory = $true)] [string]$RepositoryRoot,
        [AllowNull()] [object]$AdkInfo
    )

    $mismatches = @($Reports | Where-Object { $_.CompatibleCount -eq 0 })
    if ($mismatches.Count -eq 0) { return }

    Write-Host (Get-AIOString 'lenguajes.winpe_diag_hdr') -ForegroundColor Yellow
    foreach ($report in $mismatches) {
        $requiredText = if ($report.ImageBuild -eq $report.RequiredFamily) {
            "build $($report.ImageBuild)"
        }
        else {
            "build $($report.ImageBuild), familia $($report.RequiredFamily)"
        }

        if ($report.PSObject.Properties['AdkOnlyMatch'] -and $report.AdkOnlyMatch) {
            Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_not_allowed' $report.Context $report.Architecture $requiredText) -ForegroundColor Yellow
            Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_not_allowed_hint') -ForegroundColor DarkYellow
        }
        elseif ($report.AvailableCount -gt 0) {
            $buildText = if (@($report.AvailableBuilds).Count -gt 0) { @($report.AvailableBuilds) -join ', ' } else { 'N/D' }
            $familyText = if (@($report.AvailableFamilies).Count -gt 0) { @($report.AvailableFamilies) -join ', ' } else { 'N/D' }
            $sourceText = if (@($report.AvailableSources).Count -gt 0) { @($report.AvailableSources) -join ', ' } else { 'N/D' }
            Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.incompat_fmt' $report.Context $report.Architecture $requiredText $buildText $familyText) -ForegroundColor Yellow
            Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_source_locales' $sourceText (@($report.Locales) -join ', ')) -ForegroundColor DarkYellow
        }
        else {
            Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_missing_cab' $report.Context $report.Architecture $requiredText) -ForegroundColor Yellow
        }
    }

    $requiredFamilies = @($mismatches | Select-Object -ExpandProperty RequiredFamily -Unique | Sort-Object)
    $requiredArchitectures = @($mismatches | Select-Object -ExpandProperty Architecture -Unique | Sort-Object)
    Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_action' ($requiredFamilies -join ', ') ($requiredArchitectures -join ', ')) -ForegroundColor Cyan
    Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_repo_hint' $RepositoryRoot) -ForegroundColor DarkCyan
    if ($AdkInfo -and $AdkInfo.ActiveDismSource -eq 'ADK') {
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_dism_note' $AdkInfo.ActiveDismVersion) -ForegroundColor DarkGray
    }
}


function Test-AIOLangEastAsianLocale {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$Locale)

    $normalized = Normalize-AIOLangLocale -Locale $Locale
    return [bool]($normalized -and $normalized -in @($script:AIOLangPolicy.EastAsianLocales))
}

function Test-AIOLangWinPEBaseLanguagePack {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [object]$Package)

    $identity = if ($Package.PSObject.Properties['IdentityName']) { [string]$Package.IdentityName } else { '' }
    $packageName = if ($Package.PSObject.Properties['PackageName']) { [string]$Package.PackageName } else { '' }
    $name = if ($Package.PSObject.Properties['Name']) { [string]$Package.Name } else { '' }
    $combined = "$identity $packageName $name"
    return [bool]($combined -match '(?i)Microsoft-Windows-WinPE-LanguagePack-Package' -or $name -ieq 'lp.cab')
}

function Test-AIOLangWinPEFontSupportPackage {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [object]$Package)

    $identity = if ($Package.PSObject.Properties['IdentityName']) { [string]$Package.IdentityName } else { '' }
    $packageName = if ($Package.PSObject.Properties['PackageName']) { [string]$Package.PackageName } else { '' }
    $name = if ($Package.PSObject.Properties['Name']) { [string]$Package.Name } else { '' }
    return (Test-AIOLangPolicyPatternSet -Text "$identity $packageName $name" -Patterns ([string[]]$script:AIOLangPolicy.WinPEFontSupportPatterns))
}

function Get-AIOLangWinPELocalizationMode {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [object[]]$Inventory,
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] [object[]]$TargetImages,
        [Parameter(Mandatory = $true)] [string[]]$Locales
    )

    $targets = @($TargetImages | Where-Object { $null -ne $_ })
    if ($targets.Count -eq 0) {
        return [pscustomobject]@{ Mode = 'NotAvailable'; Complete = $false; MissingBase = [string[]]@(); MissingFontSupport = [string[]]@() }
    }

    $missingBase = New-Object System.Collections.Generic.List[string]
    $missingFonts = New-Object System.Collections.Generic.List[string]
    foreach ($image in $targets) {
        foreach ($locale in $Locales) {
            $packages = @(Get-AIOLangPackagesForImage -Inventory $Inventory -Image $image -Locales @($locale) -Category 'WinPE')
            if (@($packages | Where-Object { Test-AIOLangWinPEBaseLanguagePack -Package $_ }).Count -eq 0) {
                [void]$missingBase.Add("$($image.Architecture):$locale")
                continue
            }
            if ((Test-AIOLangEastAsianLocale -Locale $locale) -and @($packages | Where-Object { Test-AIOLangWinPEFontSupportPackage -Package $_ }).Count -eq 0) {
                [void]$missingFonts.Add("$($image.Architecture):$locale")
            }
        }
    }

    $complete = ($missingBase.Count -eq 0 -and $missingFonts.Count -eq 0)
    return [pscustomobject]@{
        Mode = $(if ($complete) { 'FullWinPE' } else { 'SetupResourcesOnly' })
        Complete = [bool]$complete
        MissingBase = [string[]]$missingBase.ToArray()
        MissingFontSupport = [string[]]$missingFonts.ToArray()
    }
}

function Save-AIOLangEastAsianFontPayload {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [object[]]$Payloads,
        [Parameter(Mandatory = $true)] [string]$Architecture,
        [Parameter(Mandatory = $true)] [string[]]$Locales,
        [Parameter(Mandatory = $true)] [string]$CacheRoot,
        [int]$Build = 0
    )

    $eastAsian = @($Locales | ForEach-Object { Normalize-AIOLangLocale -Locale $_ } | Where-Object { $_ -and (Test-AIOLangEastAsianLocale -Locale $_) } | Select-Object -Unique)
    if ($eastAsian.Count -eq 0) { return @() }

    $archFolder = if ($Build -gt 0) { "{0}_{1}" -f $Architecture, $Build } else { $Architecture }
    $archRoot = Join-Path $CacheRoot $archFolder
    $bootSource = Join-Path $MountPath 'Windows\Boot\Fonts'
    $bootCache = Join-Path $archRoot 'BootFonts'
    if (-not (Test-Path -LiteralPath $bootSource -PathType Container)) {
        throw (Get-AIOString 'errors.e387' -FormatArgs @($Architecture))
    }
    if (-not (Test-Path -LiteralPath $bootCache -PathType Container) -or @(Get-ChildItem -LiteralPath $bootCache -File -ErrorAction SilentlyContinue).Count -eq 0) {
        Initialize-AIOLangDirectory -Path $bootCache -Empty
        Copy-AIOLangTree -Source $bootSource -Destination $bootCache
    }
    $bootCount = @(Get-ChildItem -LiteralPath $bootCache -File -ErrorAction SilentlyContinue).Count
    if ($bootCount -eq 0) { throw (Get-AIOString 'errors.e464' -FormatArgs @($Architecture)) }

    $results = New-Object System.Collections.Generic.List[object]
    foreach ($locale in $eastAsian) {
        $key = $locale.ToLowerInvariant()
        $fontNames = @($script:AIOLangPolicy.EastAsianFontFiles[$key])
        if ($fontNames.Count -eq 0) { continue }
        $systemCache = Join-Path $archRoot ("$locale\SystemFonts")
        Initialize-AIOLangDirectory -Path $systemCache -Empty
        $captured = New-Object System.Collections.Generic.List[string]
        foreach ($fontName in $fontNames) {
            $source = Join-Path $MountPath ("Windows\Fonts\$fontName")
            if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
                Write-AIOLangLog -Level WARN -Message "Fuente EA '$fontName' no encontrada para $locale en install.wim; se continuara con las disponibles."
                continue
            }
            Copy-AIOLangFileWithRetry -Source $source -Destination (Join-Path $systemCache $fontName)
            [void]$captured.Add($fontName)
        }
        if ($captured.Count -eq 0) {
            throw (Get-AIOString 'errors.e422' -FormatArgs @($locale))
        }

        $support = [pscustomobject]@{
            Locale = $locale
            Architecture = $Architecture
            Build = $Build
            BootFontsRoot = $bootCache
            BootFontCount = $bootCount
            SystemFontsRoot = $systemCache
            SystemFontNames = [string[]]$captured.ToArray()
        }
        $matchingPayloads = @($Payloads | Where-Object {
            $_.Architecture -eq $Architecture -and $_.Locale -eq $locale -and
            ($Build -le 0 -or $null -eq $_.Build -or [int]$_.Build -eq $Build)
        })
        if ($matchingPayloads.Count -eq 0) {
            $matchingPayloads = @($Payloads | Where-Object { $_.Architecture -eq $Architecture -and $_.Locale -eq $locale })
        }
        foreach ($payload in $matchingPayloads) {
            $payload | Add-Member -MemberType NoteProperty -Name EastAsianFontSupport -Value $support -Force
        }
        [void]$results.Add($support)
        Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context (Get-AIOString 'lenguajes.op_ctx_capture_ea' $locale) -State 'Success' -Details $support
    }
    return [object[]]$results.ToArray()
}

function Add-AIOLangEastAsianFontSupport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [object[]]$Payloads,
        [Parameter(Mandatory = $true)] [string]$Architecture,
        [Parameter(Mandatory = $true)] [string[]]$Locales,
        [Parameter(Mandatory = $true)] [string]$Context,
        [int]$Build = 0,
        [AllowNull()] [AllowEmptyCollection()] [int[]]$ServicingBuilds = @()
    )

    $allSupportPayloads = @($Payloads | Where-Object {
        $_.Locale -in $Locales -and
        $_.PSObject.Properties['EastAsianFontSupport'] -and $null -ne $_.EastAsianFontSupport
    })
    $archPayloads = @($allSupportPayloads | Where-Object { $_.Architecture -eq $Architecture })
    $selectedSupports = New-Object System.Collections.Generic.List[object]
    foreach ($locale in @($Locales | Select-Object -Unique)) {
        $localePayloads = @($archPayloads | Where-Object { $_.Locale -eq $locale })
        if ($localePayloads.Count -eq 0) {
            # Los archivos TTF/TTC de fuentes son independientes de arquitectura.
            $localePayloads = @($allSupportPayloads | Where-Object { $_.Locale -eq $locale })
        }
        if ($localePayloads.Count -eq 0) { continue }
        $chosenPayload = if ($Build -gt 0) {
            $compat = @($localePayloads | Where-Object {
                $null -ne $_.Build -and (Test-AIOLangBuildCompatibility -TargetBuild $Build -PackageBuild $_.Build -ServicingBuilds $ServicingBuilds)
            } | Sort-Object @{ Expression = { if ([int]$_.Build -eq $Build) { 0 } else { 1 } } }, @{ Expression = { [int]$_.Build }; Descending = $true } | Select-Object -First 1)
            if ($compat.Count -gt 0) { $compat[0] } else { $localePayloads[0] }
        }
        else {
            $localePayloads[0]
        }
        if ($chosenPayload -and $chosenPayload.EastAsianFontSupport) {
            [void]$selectedSupports.Add($chosenPayload.EastAsianFontSupport)
        }
    }
    $supports = [object[]]$selectedSupports.ToArray()
    if ($supports.Count -eq 0) {
        return [pscustomobject]@{ Applied = $false; FileCount = 0; Locales = [string[]]@(); SystemFontNames = [string[]]@() }
    }

    $bootDestination = Join-Path $MountPath 'Windows\Boot\Fonts'
    $systemDestination = Join-Path $MountPath 'Windows\Fonts'
    Initialize-AIOLangDirectory -Path $bootDestination
    Initialize-AIOLangDirectory -Path $systemDestination
    $files = New-Object System.Collections.Generic.List[string]
    $processed = New-Object System.Collections.Generic.List[string]
    $copiedBootRoots = @{}
    foreach ($support in $supports) {
        if ($support.BootFontsRoot -and (Test-Path -LiteralPath $support.BootFontsRoot -PathType Container)) {
            $bootRootKey = ([string]$support.BootFontsRoot).TrimEnd('\', '/').ToLowerInvariant()
            if (-not $copiedBootRoots.ContainsKey($bootRootKey)) {
                Copy-AIOLangTree -Source $support.BootFontsRoot -Destination $bootDestination -Protected
                $copiedBootRoots[$bootRootKey] = $true
            }
        }
        foreach ($fontName in @($support.SystemFontNames)) {
            $source = Join-Path $support.SystemFontsRoot $fontName
            if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw (Get-AIOString 'errors.e260' -FormatArgs @($source)) }
            Copy-AIOLangFileWithRetry -Source $source -Destination (Join-Path $systemDestination $fontName)
            if ($fontName -notin $files) { [void]$files.Add($fontName) }
        }
        if ($support.Locale -notin $processed) { [void]$processed.Add($support.Locale) }
    }

    $result = [pscustomobject]@{
        Applied = $true
        FileCount = $files.Count
        Locales = [string[]]$processed.ToArray()
        SystemFontNames = [string[]]$files.ToArray()
    }
    Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context $Context -State 'Success' -Details $result
    Write-AIOLangLog -Level INFO -Message ("Soporte de fuentes EA aplicado en boot.wim: idiomas {0}; fuentes especificas {1}." -f ($processed -join ', '), ($files -join ', '))
    return $result
}

function Assert-AIOLangEastAsianFontSupport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] [string[]]$ExpectedFontFiles,
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] [string[]]$Locales,
        [Parameter(Mandatory = $true)] [string]$Context,
        [string]$Mode = 'FontSupportOnly'
    )

    $bootRoot = Join-Path $MountPath 'Windows\Boot\Fonts'
    $bootCount = if (Test-Path -LiteralPath $bootRoot -PathType Container) { @(Get-ChildItem -LiteralPath $bootRoot -File -ErrorAction SilentlyContinue).Count } else { 0 }
    $missing = @($ExpectedFontFiles | Where-Object { -not (Test-Path -LiteralPath (Join-Path $MountPath ("Windows\Fonts\$_")) -PathType Leaf) })
    if ($bootCount -eq 0 -or $missing.Count -gt 0) {
        throw (Get-AIOString 'errors.e646' -FormatArgs @($Context, $bootCount, ($missing -join ', ')))
    }
    $result = [pscustomobject]@{
        Context = $Context
        Mode = $Mode
        EastAsianLocales = [string[]]$Locales
        ExpectedSystemFonts = [string[]]$ExpectedFontFiles
        MissingSystemFonts = [string[]]$missing
        BootFontCount = $bootCount
        Complete = $true
    }
    Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context $Context -State 'VerifiedEastAsianFonts' -Details $result
    return $result
}

function Expand-AIOLangArchiveFull {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$ArchivePath,
        [Parameter(Mandatory = $true)] [string]$Destination
    )

    Initialize-AIOLangDirectory -Path $Destination -Empty
    $extension = [System.IO.Path]::GetExtension($ArchivePath).ToLowerInvariant()

    switch ($extension) {
        '.cab' {
            [void](Expand-AIOLangCabNative -CabPath $ArchivePath -Destination $Destination -FilePatterns @('*'))
        }
        '.esd' {
            [void](Expand-AIOLangEsdNative -EsdPath $ArchivePath -Destination $Destination)
        }
        default {
            throw (Get-AIOString 'errors.e270' -FormatArgs @($ArchivePath))
        }
    }

    $count = @(Get-ChildItem -LiteralPath $Destination -Recurse -File -ErrorAction SilentlyContinue).Count
    if ($count -eq 0) { throw (Get-AIOString 'errors.e456' -FormatArgs @($ArchivePath)) }
    return $Destination
}

function Initialize-AIOLangLanguagePayloads {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [object[]]$LanguagePackages,
        [Parameter(Mandatory = $true)] [string]$PayloadRoot
    )

    $result = New-Object System.Collections.Generic.List[object]
    foreach ($package in $LanguagePackages) {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $pathBytes = [System.Text.Encoding]::UTF8.GetBytes(([string]$package.FilePath).ToLowerInvariant())
            $hashBytes = $sha.ComputeHash($pathBytes)
            $hashSuffix = ([System.BitConverter]::ToString($hashBytes) -replace '-', '').Substring(0, 8).ToLowerInvariant()
        }
        finally {
            $sha.Dispose()
        }
        $prefix = (($package.Architecture + '_' + $package.Locale + '_' + [System.IO.Path]::GetFileNameWithoutExtension($package.Name)) -replace '[^A-Za-z0-9_.-]', '_')
        if ($prefix.Length -gt 91) { $prefix = $prefix.Substring(0, 91) }
        $safe = "${prefix}_${hashSuffix}"
        $destination = Join-Path $PayloadRoot $safe
        Write-Host (Get-AIOString 'lenguajes.extracting_res' $package.Locale $package.Architecture) -ForegroundColor DarkGray
        Expand-AIOLangArchiveFull -ArchivePath $package.FilePath -Destination $destination | Out-Null

        $packagePath = $package.FilePath
        if ($package.Extension -eq '.esd') {
            $mumCandidates = @(Get-ChildItem -LiteralPath $destination -Recurse -File -Filter '*.mum' -ErrorAction SilentlyContinue | Where-Object {
                $_.Name -match '(?i)LanguagePack|Common-Foundation|^update\.mum$'
            } | Sort-Object @{ Expression = { if ($_.Name -ieq 'update.mum') { 0 } else { 1 } } }, FullName)
            if ($mumCandidates.Count -eq 0) { throw (Get-AIOString 'errors.e447' -FormatArgs @(($package.Name))) }
            $packagePath = $mumCandidates[0].FullName
        }

        [void]$result.Add([pscustomobject]@{
            Locale       = $package.Locale
            Architecture = $package.Architecture
            Build        = $package.Build
            Package      = $package
            PackagePath  = $packagePath
            ExtractRoot  = $destination
        })
    }
    return [object[]]$result.ToArray()
}

function Copy-AIOLangTree {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Source,
        [Parameter(Mandatory = $true)] [string]$Destination,
        [switch]$Protected
    )

    if (-not (Test-Path -LiteralPath $Source)) { return }
    Initialize-AIOLangDirectory -Path $Destination
    if ($Protected) {
        $sourceRoot = (Resolve-Path -LiteralPath $Source -ErrorAction Stop).Path.TrimEnd('\', '/')
        foreach ($filePath in [System.IO.Directory]::EnumerateFiles($sourceRoot, '*', [System.IO.SearchOption]::AllDirectories)) {
            $relative = $filePath.Substring($sourceRoot.Length).TrimStart('\', '/')
            $targetPath = Join-Path $Destination $relative
            $targetParent = Split-Path -Parent $targetPath
            if (-not [string]::IsNullOrWhiteSpace($targetParent)) {
                Initialize-AIOLangDirectory -Path $targetParent
            }
            Copy-AIOLangFileWithRetry -Source $filePath -Destination $targetPath
        }
        return
    }
    Get-ChildItem -LiteralPath $Source -Force -ErrorAction SilentlyContinue | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination $Destination -Recurse -Force -ErrorAction Stop
    }
}

function Merge-AIOLangSetupPayload {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [object]$Payload,
        [Parameter(Mandatory = $true)] [string]$MediaRoot,
        [switch]$Server,
        [switch]$AzureStackHci
    )

    $locale = $Payload.Locale
    $extractRoot = $Payload.ExtractRoot
    $sourcesLocale = Join-Path $MediaRoot ("sources\$locale")
    Initialize-AIOLangDirectory -Path $sourcesLocale

    $setupLocaleDirs = @(Get-ChildItem -LiteralPath $extractRoot -Recurse -Directory -ErrorAction SilentlyContinue | Where-Object {
        $_.FullName -match '(?i)[\\/]setup[\\/]sources[\\/]' + [regex]::Escape($locale) + '$'
    })
    if ($setupLocaleDirs.Count -eq 0) {
        # Algunos paquetes almacenan directamente los recursos bajo Setup\\Sources,
        # sin una carpeta intermedia con el nombre del idioma.
        $setupRoots = @(Get-ChildItem -LiteralPath $extractRoot -Recurse -Directory -ErrorAction SilentlyContinue | Where-Object {
            $_.FullName -match '(?i)[\\/]setup[\\/]sources$'
        })
        foreach ($root in $setupRoots) {
            $localizedChildren = @(Get-ChildItem -LiteralPath $root.FullName -Directory -ErrorAction SilentlyContinue | Where-Object {
                $_.Name -match '^[a-z]{2,3}-[a-z0-9]{2,8}(?:-[a-z0-9]{2,8})?$'
            })
            $directResources = @(Get-ChildItem -LiteralPath $root.FullName -Recurse -File -ErrorAction SilentlyContinue | Where-Object {
                $_.Extension -in @('.mui','.rtf','.adml')
            })
            if ($localizedChildren.Count -eq 0 -and $directResources.Count -gt 0) {
                $setupLocaleDirs += $root
                Write-AIOLangLog -Level WARN -Message "Se normalizo el arbol Setup\\Sources sin carpeta de idioma para '$locale'."
            }
        }
    }
    if ($setupLocaleDirs.Count -eq 0) {
        Write-AIOLangLog -Level WARN -Message "No se encontro el arbol Setup\\Sources para '$locale' dentro de '$($Payload.Package.Name)'."
    }
    foreach ($directory in $setupLocaleDirs) {
        $children = @(Get-ChildItem -LiteralPath $directory.FullName -Force -ErrorAction SilentlyContinue)
        $cliDir = $null
        $svrDir = $null
        $aszDir = $null

        # Copiar primero los archivos genericos de la raiz del idioma para que
        # las sobrecargas especificas de edicion (cli/svr/asz) prevalezcan.
        foreach ($child in $children) {
            if ($child.PSIsContainer -and $child.Name -in @('dlmanifests','etwproviders','replacementmanifests','tdb')) { continue }
            if ($child.PSIsContainer -and $child.Name -eq 'cli') { $cliDir = $child; continue }
            if ($child.PSIsContainer -and $child.Name -eq 'svr') { $svrDir = $child; continue }
            if ($child.PSIsContainer -and $child.Name -eq 'asz') { $aszDir = $child; continue }
            Copy-Item -LiteralPath $child.FullName -Destination $sourcesLocale -Recurse -Force -ErrorAction Stop
        }

        if (-not $Server -and -not $AzureStackHci) {
            if ($cliDir) { Copy-AIOLangTree -Source $cliDir.FullName -Destination $sourcesLocale }
        }
        else {
            if ($Server -and $svrDir) { Copy-AIOLangTree -Source $svrDir.FullName -Destination $sourcesLocale }
            if ($AzureStackHci -and $aszDir) { Copy-AIOLangTree -Source $aszDir.FullName -Destination $sourcesLocale }
        }
    }

    foreach ($name in @('credits.rtf','oobe_help_opt_in_details.rtf','vofflps.rtf')) {
        $file = Get-ChildItem -LiteralPath $extractRoot -Recurse -File -Filter $name -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($file) {
            Copy-Item -LiteralPath $file.FullName -Destination $sourcesLocale -Force -ErrorAction Stop
            if ($name -eq 'vofflps.rtf') { Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $sourcesLocale 'privacy.rtf') -Force -ErrorAction Stop }
        }
    }

    $bootMui = Get-ChildItem -LiteralPath $extractRoot -Recurse -File -Filter 'bootsect.exe.mui' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($bootMui) {
        $bootLocale = Join-Path $MediaRoot ("boot\$locale")
        Initialize-AIOLangDirectory -Path $bootLocale
        Copy-Item -LiteralPath $bootMui.FullName -Destination $bootLocale -Force -ErrorAction Stop
    }

    foreach ($setupDir in $setupLocaleDirs) {
        foreach ($kind in @('dlmanifests','replacementmanifests')) {
            $kindRoot = Join-Path $setupDir.FullName $kind
            if (-not (Test-Path -LiteralPath $kindRoot)) { continue }
            foreach ($component in Get-ChildItem -LiteralPath $kindRoot -Directory -ErrorAction SilentlyContinue) {
                $destination = Join-Path $MediaRoot ("sources\$kind\$($component.Name)\$locale")
                Copy-AIOLangTree -Source $component.FullName -Destination $destination
            }
        }
        $etw = Join-Path $setupDir.FullName 'etwproviders'
        if (Test-Path -LiteralPath $etw) {
            Copy-AIOLangTree -Source $etw -Destination (Join-Path $MediaRoot ("sources\etwproviders\$locale"))
            Copy-AIOLangTree -Source $etw -Destination (Join-Path $MediaRoot ("support\logging\$locale"))
        }
    }
}


function Get-AIOLangFileCacheKey {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$Path)

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    return ('{0}|{1}|{2}' -f $item.FullName.ToLowerInvariant(), [int64]$item.Length, [int64]$item.LastWriteTimeUtc.Ticks)
}

function Clear-AIOLangFileHashCache {
    [CmdletBinding()]
    param([AllowNull()] [string]$Path)

    if ([string]::IsNullOrWhiteSpace([string]$Path)) {
        $script:AIOLangFileHashCache = @{}
        return
    }
    try {
        $full = [System.IO.Path]::GetFullPath($Path).ToLowerInvariant() + '|'
        foreach ($key in @($script:AIOLangFileHashCache.Keys)) {
            if (([string]$key).StartsWith($full, [System.StringComparison]::OrdinalIgnoreCase)) { $script:AIOLangFileHashCache.Remove($key) }
        }
    }
    catch {}
}

function Write-AIOLangAtomicText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Path,
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string]$Text
    )

    $parent = Split-Path -Parent $Path
    Initialize-AIOLangDirectory -Path $parent
    $temporary = Join-Path $parent ('.' + [System.IO.Path]::GetFileName($Path) + '.tmp-' + [guid]::NewGuid().ToString('N'))
    $encoding = New-Object System.Text.UTF8Encoding($true)
    try {
        [System.IO.File]::WriteAllText($temporary, $Text, $encoding)
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            Clear-AIOLangReadOnlyAttribute -Path $Path
            [System.IO.File]::Replace($temporary, $Path, [NullString]::Value)
        }
        else { [System.IO.File]::Move($temporary, $Path) }
    }
    finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue }
    }
}

function Write-AIOLangAtomicJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Path,
        [Parameter(Mandatory = $true)] [object]$InputObject,
        [int]$Depth = 12
    )
    Write-AIOLangAtomicText -Path $Path -Text ($InputObject | ConvertTo-Json -Depth $Depth)
}

function Copy-AIOLangFileVerified {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Source,
        [Parameter(Mandatory = $true)] [string]$Destination
    )

    $sourceItem = Get-Item -LiteralPath $Source -Force -ErrorAction Stop
    $parent = Split-Path -Parent $Destination
    Initialize-AIOLangDirectory -Path $parent
    $temporary = Join-Path $parent ('.' + [System.IO.Path]::GetFileName($Destination) + '.copy-' + [guid]::NewGuid().ToString('N'))
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $sourceStream = $null
    $destinationStream = $null
    try {
        $sourceStream = New-Object -TypeName System.IO.FileStream -ArgumentList @($sourceItem.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read, 1048576, [System.IO.FileOptions]::SequentialScan)
        $destinationStream = New-Object -TypeName System.IO.FileStream -ArgumentList @($temporary, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None, 1048576, [System.IO.FileOptions]::SequentialScan)
        $buffer = New-Object byte[] 1048576
        [int64]$length = 0
        while (($read = $sourceStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
            [void]$sha.TransformBlock($buffer, 0, $read, $buffer, 0)
            $destinationStream.Write($buffer, 0, $read)
            $length += $read
        }
        [void]$sha.TransformFinalBlock((New-Object byte[] 0), 0, 0)
        $destinationStream.Flush($true)
        $destinationStream.Dispose(); $destinationStream = $null
        $sourceStream.Dispose(); $sourceStream = $null
        if ($length -ne [int64]$sourceItem.Length) { throw (Get-AIOString 'errors.e312' -FormatArgs @($Source)) }
        if (Test-Path -LiteralPath $Destination -PathType Leaf) {
            Clear-AIOLangReadOnlyAttribute -Path $Destination
            [System.IO.File]::Replace($temporary, $Destination, [NullString]::Value)
        }
        else { [System.IO.File]::Move($temporary, $Destination) }
        [System.IO.File]::SetLastWriteTimeUtc($Destination, $sourceItem.LastWriteTimeUtc)
        Clear-AIOLangFileHashCache -Path $Destination
        $sourceHash = ([System.BitConverter]::ToString($sha.Hash)).Replace('-', '').ToUpperInvariant()
        $sourceKey = Get-AIOLangFileCacheKey -Path $Source
        $script:AIOLangFileHashCache[$sourceKey] = $sourceHash
        $destinationHash = Get-AIOLangFileHashRequired -Path $Destination
        if ($sourceHash -ne $destinationHash) { throw (Get-AIOString 'errors.e313' -FormatArgs @($Source)) }
        return [pscustomobject]@{ SHA256 = $sourceHash; Length = $length; Destination = $Destination }
    }
    finally {
        if ($destinationStream) { $destinationStream.Dispose() }
        if ($sourceStream) { $sourceStream.Dispose() }
        $sha.Dispose()
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue }
    }
}

function Get-AIOLangRepositoryPackageFiles {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$RepositoryRoot)

    $resolved = (Resolve-Path -LiteralPath $RepositoryRoot -ErrorAction Stop).Path
    $list = New-Object System.Collections.Generic.List[System.IO.FileInfo]
    foreach ($path in [System.IO.Directory]::EnumerateFiles($resolved, '*', [System.IO.SearchOption]::AllDirectories)) {
        $file = New-Object -TypeName System.IO.FileInfo -ArgumentList $path
        if (Test-AIOLangCandidatePackage -File $file) { [void]$list.Add($file) }
    }
    return [System.IO.FileInfo[]]@($list.ToArray() | Sort-Object FullName)
}


function Get-AIOLangFileHashSafe {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Path,
        [switch]$BypassCache
    )

    try { return Get-AIOLangFileHashRequired -Path $Path -BypassCache:$BypassCache }
    catch { return $null }
}


function Get-AIOLangFileHashRequired {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Path,
        [switch]$BypassCache
    )

    $key = Get-AIOLangFileCacheKey -Path $Path
    if (-not $BypassCache -and $script:AIOLangFileHashCache.ContainsKey($key)) {
        $script:AIOLangOptimizationStats.HashCacheHits++
        return [string]$script:AIOLangFileHashCache[$key]
    }
    $script:AIOLangOptimizationStats.HashCacheMisses++
    $hash = (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash
    if ([string]::IsNullOrWhiteSpace([string]$hash) -or $hash -notmatch '^[A-Fa-f0-9]{64}$') {
        throw (Get-AIOString 'errors.e505' -FormatArgs @($Path))
    }
    $normalized = $hash.ToUpperInvariant()
    $script:AIOLangFileHashCache[$key] = $normalized
    return $normalized
}

function Get-AIOLangTextSha256 {
    [CmdletBinding()]
    param([AllowEmptyString()] [string]$Text = '')

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes([string]$Text)
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '')
    }
    finally { $sha.Dispose() }
}


function Get-AIOLangDirectoryTreeHash {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Path,
        [switch]$BypassCache
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { throw (Get-AIOString 'errors.e397' -FormatArgs @($Path)) }
    $root = (Resolve-Path -LiteralPath $Path -ErrorAction Stop).Path.TrimEnd('\')
    $paths = [string[]]@([System.IO.Directory]::EnumerateFiles($root, '*', [System.IO.SearchOption]::AllDirectories))
    [Array]::Sort($paths, [System.StringComparer]::OrdinalIgnoreCase)
    $lines = New-Object System.Collections.Generic.List[string]
    [int64]$totalBytes = 0
    foreach ($path in $paths) {
        $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        $relative = $path.Substring($root.Length).TrimStart('\').Replace('/', '\').ToLowerInvariant()
        $hash = Get-AIOLangFileHashRequired -Path $path -BypassCache:$BypassCache
        [void]$lines.Add(('{0}|{1}|{2}' -f $relative, [int64]$item.Length, $hash))
        $totalBytes += [int64]$item.Length
    }
    return [pscustomobject]@{
        SHA256 = Get-AIOLangTextSha256 -Text (($lines -join "`n") + "`n")
        FileCount = $paths.Count
        TotalBytes = $totalBytes
    }
}

function Get-AIOLangEntriesIndexSha256 {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [AllowEmptyCollection()] [object[]]$Entries)

    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($entry in @($Entries | Sort-Object { ([string]$_.RelativePath).ToLowerInvariant() })) {
        $relative = ([string]$entry.RelativePath).Replace('/', '\').TrimStart('\').ToLowerInvariant()
        $hash = ([string]$entry.Sha256).ToUpperInvariant()
        [void]$lines.Add(('{0}|{1}|{2}|{3}|{4}|{5}' -f $relative, [bool]$entry.Existed, [string]$entry.Type, [int64]$entry.Size, [int]$entry.FileCount, $hash))
    }
    return Get-AIOLangTextSha256 -Text (($lines -join "`n") + "`n")
}


function Get-AIOLangVolumeFreeSpace {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$Path)

    $probe = $Path
    while (-not (Test-Path -LiteralPath $probe) -and -not [string]::IsNullOrWhiteSpace($probe)) {
        $parent = Split-Path -Parent $probe
        if ($parent -eq $probe) { break }
        $probe = $parent
    }
    if ([string]::IsNullOrWhiteSpace($probe)) { throw (Get-AIOString 'errors.e507' -FormatArgs @($Path)) }
    $resolvedProbe = (Resolve-Path -LiteralPath $probe -ErrorAction Stop).Path
    $root = [System.IO.Path]::GetPathRoot($resolvedProbe)
    try {
        $drive = New-Object -TypeName System.IO.DriveInfo -ArgumentList $root
        return [pscustomobject]@{ Root = $root; FreeBytes = [int64]$drive.AvailableFreeSpace; TotalBytes = [int64]$drive.TotalSize; Measurable = $true }
    }
    catch {
        $psDrive = @(Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue | Where-Object { $_.Root -and $resolvedProbe.StartsWith([string]$_.Root, [System.StringComparison]::OrdinalIgnoreCase) } | Sort-Object { ([string]$_.Root).Length } -Descending | Select-Object -First 1)
        if ($psDrive.Count -gt 0 -and $null -ne $psDrive[0].Free) {
            return [pscustomobject]@{ Root = [string]$psDrive[0].Root; FreeBytes = [int64]$psDrive[0].Free; TotalBytes = [int64]($psDrive[0].Used + $psDrive[0].Free); Measurable = $true }
        }
        Write-AIOLangLog -Level WARN -Message "No se pudo medir espacio libre para '$Path'; se conserva el resto del Preflight."
        return [pscustomobject]@{ Root = $root; FreeBytes = [int64]-1; TotalBytes = [int64]-1; Measurable = $false }
    }
}

function Assert-AIOLangPreflightDiskSpace {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MediaRoot,
        [Parameter(Mandatory = $true)] [string]$SessionRoot,
        [Parameter(Mandatory = $true)] [object[]]$Inventory,
        [Parameter(Mandatory = $true)] [object[]]$SelectedImages,
        [Parameter(Mandatory = $true)] [string[]]$Locales
    )

    $backupPlan = Get-AIOLangBackupPlan -MediaRoot $MediaRoot -Locales $Locales
    [int64]$wimBytes = 0
    [int64]$largestWim = 0
    foreach ($candidate in @('sources\install.wim','sources\install.esd','sources\boot.wim')) {
        $path = Join-Path $MediaRoot $candidate
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $length = [int64](Get-Item -LiteralPath $path -ErrorAction Stop).Length
            $wimBytes += $length
            if ($length -gt $largestWim) { $largestWim = $length }
        }
    }

    $packagePathSet = @{}
    foreach ($image in @($SelectedImages)) {
        foreach ($category in @('LanguagePack','LanguageFOD','WinPE')) {
            foreach ($package in @(Get-AIOLangPackagesForImage -Inventory $Inventory -Image $image -Locales $Locales -Category $category)) {
                if ($package -and $package.FilePath) { $packagePathSet[[string]$package.FilePath] = $true }
            }
        }
    }
    $packagePaths = @($packagePathSet.Keys)
    [int64]$packageBytes = 0
    foreach ($path in $packagePaths) {
        if (Test-Path -LiteralPath $path -PathType Leaf) { $packageBytes += [int64](Get-Item -LiteralPath $path -ErrorAction SilentlyContinue).Length }
    }

    [int64]$gb = 1GB
    [int64]$mediaNeed = [int64]([math]::Ceiling([double]$backupPlan.TotalBytes + ([double]$largestWim * 1.20) + (2 * $gb)))
    [int64]$scratchNeed = [int64]([math]::Ceiling(([double]$wimBytes * 2.0) + ([double]$packageBytes * 1.5) + (5 * $gb)))
    $mediaSpace = Get-AIOLangVolumeFreeSpace -Path $MediaRoot
    $scratchSpace = Get-AIOLangVolumeFreeSpace -Path $SessionRoot

    if ($mediaSpace.Root -ieq $scratchSpace.Root) {
        $required = $mediaNeed + $scratchNeed
        if ($mediaSpace.Measurable) {
            Write-AIOLangLog -Level INFO -Message ("Preflight de espacio: requerido aprox. {0}; disponible {1} en {2}." -f (Format-AIOLangByteSize -Bytes $required), (Format-AIOLangByteSize -Bytes $mediaSpace.FreeBytes), $mediaSpace.Root)
            if ($mediaSpace.FreeBytes -lt $required) {
                throw (Get-AIOString 'errors.e224' -FormatArgs @(($mediaSpace.Root), (Format-AIOLangByteSize -Bytes $required), (Format-AIOLangByteSize -Bytes $mediaSpace.FreeBytes)))
            }
        }
    }
    else {
        if ($mediaSpace.Measurable) {
            Write-AIOLangLog -Level INFO -Message ("Preflight de espacio del medio: requerido {0}; disponible {1} en {2}." -f (Format-AIOLangByteSize -Bytes $mediaNeed), (Format-AIOLangByteSize -Bytes $mediaSpace.FreeBytes), $mediaSpace.Root)
            if ($mediaSpace.FreeBytes -lt $mediaNeed) { throw (Get-AIOString 'errors.e222' -FormatArgs @(($mediaSpace.Root))) }
        }
        if ($scratchSpace.Measurable) {
            Write-AIOLangLog -Level INFO -Message ("Preflight de espacio temporal: requerido {0}; disponible {1} en {2}." -f (Format-AIOLangByteSize -Bytes $scratchNeed), (Format-AIOLangByteSize -Bytes $scratchSpace.FreeBytes), $scratchSpace.Root)
            if ($scratchSpace.FreeBytes -lt $scratchNeed) { throw (Get-AIOString 'errors.e223' -FormatArgs @(($scratchSpace.Root))) }
        }
    }

    return [pscustomobject]@{
        BackupBytes = [int64]$backupPlan.TotalBytes
        WimBytes = $wimBytes
        PackageBytes = $packageBytes
        MediaRequiredBytes = $mediaNeed
        ScratchRequiredBytes = $scratchNeed
        MediaVolume = $mediaSpace.Root
        ScratchVolume = $scratchSpace.Root
    }
}

function Get-AIOLangBackupTargets {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MediaRoot,
        [Parameter(Mandatory = $true)] [string[]]$Locales
    )

    # Se respaldan completos los arboles compartidos que pueden recibir recursos
    # de varios idiomas. De este modo tambien se eliminan correctamente durante
    # una restauracion los componentes creados por primera vez.
    $relativePaths = New-Object System.Collections.Generic.List[string]
    foreach ($path in @(
        'sources\install.wim', 'sources\install.esd', 'sources\boot.wim',
        'sources\lang.ini', 'sources\setup.exe', 'sources\setuphost.exe', 'setup.exe',
        'boot\fonts', 'efi\microsoft\boot\fonts',
        'sources\dlmanifests', 'sources\replacementmanifests',
        'sources\etwproviders', 'support\logging'
    )) {
        if ($path -notin $relativePaths) { [void]$relativePaths.Add($path) }
    }

    foreach ($locale in $Locales) {
        foreach ($path in @("sources\$locale", "boot\$locale")) {
            if ($path -notin $relativePaths) { [void]$relativePaths.Add($path) }
        }
    }
    return [string[]]$relativePaths.ToArray()
}

function Get-AIOLangBackupLayout {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$MediaRoot)

    $resolved = (Resolve-Path -LiteralPath $MediaRoot -ErrorAction Stop).Path
    $pathRoot = [System.IO.Path]::GetPathRoot($resolved)
    $isRoot = ($resolved.TrimEnd('\', '/') -ieq $pathRoot.TrimEnd('\', '/'))

    if ($isRoot) {
        $media = if ($pathRoot.EndsWith('\')) { $pathRoot } else { "$pathRoot\" }
        $mediaParent = $media
        $driveToken = ($pathRoot -replace '[^A-Za-z0-9_-]', '')
        $mediaLeaf = if ([string]::IsNullOrWhiteSpace($driveToken)) { 'MediaWindows' } else { "Drive_$driveToken" }
    }
    else {
        $media = $resolved.TrimEnd('\', '/')
        $mediaParent = Split-Path -Parent $media
        $mediaLeaf = Split-Path -Leaf $media
        if ([string]::IsNullOrWhiteSpace($mediaParent)) { $mediaParent = $pathRoot }
        if ([string]::IsNullOrWhiteSpace($mediaLeaf)) { $mediaLeaf = 'MediaWindows' }
    }

    $safeLeaf = ($mediaLeaf -replace '[<>:"/\\|?*]', '_').Trim()
    if ([string]::IsNullOrWhiteSpace($safeLeaf)) { $safeLeaf = 'MediaWindows' }

    $backupBase = Join-Path $mediaParent 'AdminImagenOffline_Backup'
    $sessionRoot = Join-Path (Join-Path $backupBase $safeLeaf) (Get-Date -Format 'yyyyMMdd_HHmmss')
    $preflightRoot = Join-Path $sessionRoot 'Preflight'

    return [pscustomobject]@{
        MediaRoot     = $media
        BackupBase    = $backupBase
        SessionRoot   = $sessionRoot
        PreflightRoot = $preflightRoot
    }
}

function Resolve-AIOLangPreflightBackup {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$Path)

    $selected = (Resolve-Path -LiteralPath $Path -ErrorAction Stop).Path.TrimEnd('\')
    if (-not (Test-Path -LiteralPath $selected -PathType Container)) {
        throw (Get-AIOString 'errors.e400' -FormatArgs @($selected))
    }
    if ((Split-Path -Leaf $selected) -ine 'Preflight') {
        throw (Get-AIOString 'errors.e579')
    }

    $manifestPath = Join-Path $selected 'manifest.json'
    $payloadRoot = Join-Path $selected 'Media'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        throw (Get-AIOString 'errors.e191' -FormatArgs @($selected))
    }
    if (-not (Test-Path -LiteralPath $payloadRoot -PathType Container)) {
        throw (Get-AIOString 'errors.e190' -FormatArgs @($selected))
    }

    return [pscustomobject]@{
        Root         = $selected
        ManifestPath = $manifestPath
        PayloadRoot  = $payloadRoot
    }
}

function Get-AIOLangBackupPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MediaRoot,
        [Parameter(Mandatory = $true)] [string[]]$Locales
    )

    $resolvedMedia = (Resolve-Path -LiteralPath $MediaRoot -ErrorAction Stop).Path
    if ($resolvedMedia -notmatch '^[A-Za-z]:\\$') { $resolvedMedia = $resolvedMedia.TrimEnd('\') }
    $entries = New-Object System.Collections.Generic.List[object]
    [int64]$totalBytes = 0
    [int]$totalFiles = 0

    foreach ($relative in Get-AIOLangBackupTargets -MediaRoot $resolvedMedia -Locales $Locales) {
        $source = Join-Path $resolvedMedia $relative
        if (-not (Test-Path -LiteralPath $source)) {
            [void]$entries.Add([pscustomobject]@{
                RelativePath = $relative
                SourcePath   = $source
                Existed      = $false
                Type         = 'Missing'
                Files        = [object[]]@()
                FileCount    = 0
                TotalBytes   = [int64]0
            })
            continue
        }

        $item = Get-Item -LiteralPath $source -Force -ErrorAction Stop
        if (-not $item.PSIsContainer) {
            $fileRecord = [pscustomobject]@{
                SourcePath        = $item.FullName
                RelativeInTarget  = ''
                MediaRelativePath = $relative.Replace('/', '\')
                Length            = [int64]$item.Length
            }
            [void]$entries.Add([pscustomobject]@{
                RelativePath = $relative
                SourcePath   = $item.FullName
                Existed      = $true
                Type         = 'File'
                Files        = [object[]]@($fileRecord)
                FileCount    = 1
                TotalBytes   = [int64]$item.Length
            })
            $totalFiles++
            $totalBytes += [int64]$item.Length
            continue
        }

        $sourceRoot = $item.FullName.TrimEnd('\')
        $paths = [string[]]@([System.IO.Directory]::EnumerateFiles($sourceRoot, '*', [System.IO.SearchOption]::AllDirectories))
        [Array]::Sort($paths, [System.StringComparer]::OrdinalIgnoreCase)
        $files = New-Object System.Collections.Generic.List[object]
        [int64]$entryBytes = 0
        foreach ($path in $paths) {
            $file = Get-Item -LiteralPath $path -Force -ErrorAction Stop
            $relativeInTarget = $path.Substring($sourceRoot.Length).TrimStart('\').Replace('/', '\')
            $mediaRelative = if ([string]::IsNullOrWhiteSpace($relativeInTarget)) {
                $relative.Replace('/', '\')
            }
            else {
                (($relative.TrimEnd('\').TrimEnd('/')) + '\' + $relativeInTarget).Replace('/', '\')
            }
            [void]$files.Add([pscustomobject]@{
                SourcePath        = $file.FullName
                RelativeInTarget  = $relativeInTarget
                MediaRelativePath = $mediaRelative
                Length            = [int64]$file.Length
            })
            $entryBytes += [int64]$file.Length
        }

        [void]$entries.Add([pscustomobject]@{
            RelativePath = $relative
            SourcePath   = $sourceRoot
            Existed      = $true
            Type         = 'Directory'
            Files        = [object[]]$files.ToArray()
            FileCount    = $files.Count
            TotalBytes   = $entryBytes
        })
        $totalFiles += $files.Count
        $totalBytes += $entryBytes
    }

    return [pscustomobject]@{
        Entries    = [object[]]$entries.ToArray()
        TotalFiles = $totalFiles
        TotalBytes = $totalBytes
    }
}

function Copy-AIOLangBackupPlanEntry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [object]$PlanEntry,
        [Parameter(Mandatory = $true)] [string]$PayloadRoot,
        [Parameter(Mandatory = $true)] [hashtable]$ProgressState
    )

    $destination = Join-Path $PayloadRoot ([string]$PlanEntry.RelativePath)
    if (-not [bool]$PlanEntry.Existed) {
        return [pscustomobject]@{ SHA256 = $null; FileCount = 0; TotalBytes = [int64]0 }
    }

    if ([string]$PlanEntry.Type -eq 'File') {
        Initialize-AIOLangDirectory -Path (Split-Path -Parent $destination)
        $file = @($PlanEntry.Files)[0]
        $showDetail = ([string]$file.MediaRelativePath -match '(?i)^sources\\(boot|install)\.(wim|esd)$')
        if ($showDetail) {
            Write-Host (Get-AIOString 'actualizaciones.preflight_copying' ([int]$ProgressState.Current + 1) $ProgressState.Total $file.MediaRelativePath) -ForegroundColor Gray
        }
        $copy = Copy-AIOLangFileVerified -Source $file.SourcePath -Destination $destination
        # Solo una copia cuya verificacion SHA-256 termino cuenta como respaldada.
        $ProgressState.Current = [int]$ProgressState.Current + 1
        $percent = if ([int]$ProgressState.Total -gt 0) {
            [math]::Min(100, [math]::Floor(([double]$ProgressState.Current / [double]$ProgressState.Total) * 100))
        }
        else { 100 }
        Write-Progress -Activity (Get-AIOString 'lenguajes.prog_preflight_act') -Status (Get-AIOString 'lenguajes.prog_preflight_status' $ProgressState.Current $ProgressState.Total $percent) -PercentComplete $percent
        if ($showDetail) {
            Write-Host (Get-AIOString 'actualizaciones.preflight_sha_ok') -ForegroundColor Green
        }
        return [pscustomobject]@{ SHA256 = [string]$copy.SHA256; FileCount = 1; TotalBytes = [int64]$copy.Length }
    }

    Initialize-AIOLangDirectory -Path $destination -Empty
    $records = New-Object System.Collections.Generic.List[object]
    [int64]$totalBytes = 0
    foreach ($file in @($PlanEntry.Files)) {
        $target = Join-Path $destination ([string]$file.RelativeInTarget)
        $showDetail = ([string]$file.MediaRelativePath -match '(?i)^sources\\(boot|install)\.(wim|esd)$')
        if ($showDetail) {
            Write-Host (Get-AIOString 'actualizaciones.preflight_copying' ([int]$ProgressState.Current + 1) $ProgressState.Total $file.MediaRelativePath) -ForegroundColor Gray
        }
        $copy = Copy-AIOLangFileVerified -Source $file.SourcePath -Destination $target
        # Solo una copia cuya verificacion SHA-256 termino cuenta como respaldada.
        $ProgressState.Current = [int]$ProgressState.Current + 1
        $percent = if ([int]$ProgressState.Total -gt 0) {
            [math]::Min(100, [math]::Floor(([double]$ProgressState.Current / [double]$ProgressState.Total) * 100))
        }
        else { 100 }
        Write-Progress -Activity (Get-AIOString 'lenguajes.prog_preflight_act') -Status (Get-AIOString 'lenguajes.prog_preflight_status' $ProgressState.Current $ProgressState.Total $percent) -PercentComplete $percent
        if ($showDetail) {
            Write-Host (Get-AIOString 'actualizaciones.preflight_sha_ok') -ForegroundColor Green
        }
        [void]$records.Add([pscustomobject]@{
            RelativePath = ([string]$file.RelativeInTarget).ToLowerInvariant()
            Length       = [int64]$copy.Length
            SHA256       = [string]$copy.SHA256
        })
        $totalBytes += [int64]$copy.Length
    }

    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($record in $records) {
        [void]$lines.Add(('{0}|{1}|{2}' -f $record.RelativePath, $record.Length, $record.SHA256))
    }
    return [pscustomobject]@{
        SHA256    = Get-AIOLangTextSha256 -Text (($lines -join "`n") + "`n")
        FileCount = $records.Count
        TotalBytes = $totalBytes
    }
}

function New-AIOLangPreflightBackup {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MediaRoot,
        [Parameter(Mandatory = $true)] [string[]]$Locales
    )

    $layout = Get-AIOLangBackupLayout -MediaRoot $MediaRoot
    $backupRoot = $layout.PreflightRoot
    $payloadRoot = Join-Path $backupRoot 'Media'
    $manifestPath = Join-Path $backupRoot 'manifest.json'
    $incompletePath = Join-Path $backupRoot 'BACKUP_INCOMPLETO.txt'
    $plan = Get-AIOLangBackupPlan -MediaRoot $layout.MediaRoot -Locales $Locales

    Initialize-AIOLangDirectory -Path $backupRoot -Empty
    Initialize-AIOLangDirectory -Path $payloadRoot
    Set-Content -LiteralPath $incompletePath -Value 'El respaldo no se completo. No utilizar como restauracion.' -Encoding utf8

    Write-Host ''
    Write-Host '=======================================================' -ForegroundColor Cyan
    Write-Host (Get-AIOString 'actualizaciones.preflight_title') -ForegroundColor Cyan
    Write-Host '=======================================================' -ForegroundColor Cyan
    Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.preflight_files' $plan.TotalFiles) -ForegroundColor White
    Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.preflight_size_fmt' (Format-AIOLangByteSize -Bytes $plan.TotalBytes)) -ForegroundColor White
    Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.preflight_dest' $backupRoot) -ForegroundColor White
    Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.preflight_hash') -ForegroundColor White

    $entries = New-Object System.Collections.Generic.List[object]
    [int64]$totalBytes = 0
    [int]$hashedFileCount = 0
    $progress = @{ Current = 0; Total = [int]$plan.TotalFiles }
    $progPreflightAct = Get-AIOString 'lenguajes.prog_preflight_act'
    Write-Progress -Activity $progPreflightAct -Status (Get-AIOString 'lenguajes.prog_preflight_status' 0 $progress.Total 0) -PercentComplete 0

    try {
        foreach ($planEntry in @($plan.Entries)) {
            $result = Copy-AIOLangBackupPlanEntry -PlanEntry $planEntry -PayloadRoot $payloadRoot -ProgressState $progress
            $hash = if ([bool]$planEntry.Existed) { [string]$result.SHA256 } else { $null }
            $size = if ([bool]$planEntry.Existed) { [int64]$result.TotalBytes } else { [int64]0 }
            $fileCount = if ([bool]$planEntry.Existed) { [int]$result.FileCount } else { 0 }
            $totalBytes += $size
            $hashedFileCount += $fileCount

            [void]$entries.Add([pscustomobject]@{
                RelativePath = [string]$planEntry.RelativePath
                Existed      = [bool]$planEntry.Existed
                Type         = [string]$planEntry.Type
                Size         = $size
                FileCount    = $fileCount
                Sha256       = $hash
            })
        }
    }
    finally {
        Write-Progress -Activity $progPreflightAct -Completed
    }

    if ($hashedFileCount -ne [int]$plan.TotalFiles -or $progress.Current -ne [int]$plan.TotalFiles) {
        throw (Get-AIOString 'errors.e307' -FormatArgs @(($plan.TotalFiles), $hashedFileCount, ($progress.Current)))
    }
    if ($totalBytes -ne [int64]$plan.TotalBytes) {
        throw (Get-AIOString 'errors.e211' -FormatArgs @(($plan.TotalBytes), $totalBytes))
    }

    $entriesIndexSha256 = Get-AIOLangEntriesIndexSha256 -Entries ([object[]]$entries.ToArray())
    $manifest = [pscustomobject]@{
        SchemaVersion      = 3
        FormatVersion      = 3
        CreatedAt          = (Get-Date).ToString('o')
        MediaRoot          = $layout.MediaRoot
        BackupRoot         = $backupRoot
        Locales            = $Locales
        HashAlgorithm      = 'SHA256'
        HashCoverage       = 'FilesAndDirectoryTrees'
        HashedFileCount    = $hashedFileCount
        EntriesIndexSha256 = $entriesIndexSha256
        EntryCount         = $entries.Count
        TotalBytes         = $totalBytes
        Entries            = [object[]]$entries.ToArray()
    }
    Write-AIOLangAtomicJson -Path $manifestPath -InputObject $manifest -Depth 8

    $writtenManifest = Get-Content -LiteralPath $manifestPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if ([int]$writtenManifest.SchemaVersion -ne 3 -or
        [int]$writtenManifest.FormatVersion -ne 3 -or
        [string]$writtenManifest.EntriesIndexSha256 -ne $entriesIndexSha256 -or
        [int]$writtenManifest.HashedFileCount -ne $hashedFileCount) {
        throw (Get-AIOString 'errors.e142')
    }

    Remove-Item -LiteralPath $incompletePath -Force -ErrorAction Stop

    Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.preflight_done' $hashedFileCount) -ForegroundColor Green
    Write-AIOLangLog -Level INFO -Message "Respaldo Preflight creado en '$backupRoot' con $hashedFileCount archivo(s) cubiertos por SHA-256; indice=$entriesIndexSha256."
    Add-AIOLangOperation -Phase (Get-AIOString 'lenguajes.phase_preflight') -Context (Get-AIOString 'lenguajes.op_ctx_create_backup') -State 'Success' -Details @{ BackupRoot = $backupRoot; Entries = $entries.Count; TotalBytes = $totalBytes; HashedFileCount = $hashedFileCount; EntriesIndexSha256 = $entriesIndexSha256 }

    return [pscustomobject]@{
        Root               = $backupRoot
        SessionRoot        = $layout.SessionRoot
        PayloadRoot        = $payloadRoot
        ManifestPath       = $manifestPath
        Manifest           = $manifest
        HashedFileCount    = $hashedFileCount
        EntriesIndexSha256 = $entriesIndexSha256
    }
}

function Test-AIOLangPreflightBackup {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$BackupRoot)

    $context = Resolve-AIOLangPreflightBackup -Path $BackupRoot
    $incompletePath = Join-Path $context.Root 'BACKUP_INCOMPLETO.txt'
    if (Test-Path -LiteralPath $incompletePath -PathType Leaf) {
        throw (Get-AIOString 'errors.e194' -FormatArgs @(($context.Root)))
    }

    $manifest = Get-Content -LiteralPath $context.ManifestPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    $requiredManifestProperties = @(
        'SchemaVersion', 'FormatVersion', 'CreatedAt', 'MediaRoot',
        'BackupRoot', 'Locales', 'HashAlgorithm', 'HashCoverage',
        'HashedFileCount', 'EntriesIndexSha256', 'EntryCount',
        'TotalBytes', 'Entries'
    )
    foreach ($propertyName in $requiredManifestProperties) {
        if (-not $manifest.PSObject.Properties[$propertyName]) {
            throw (Get-AIOString 'errors.e146' -FormatArgs @(($context.ManifestPath), $propertyName))
        }
    }

    $schema = [int]$manifest.SchemaVersion
    $format = [int]$manifest.FormatVersion
    if ($schema -ne 3 -or $format -ne 3) {
        throw (Get-AIOString 'errors.e559' -FormatArgs @($schema, $format))
    }
    if ([string]::IsNullOrWhiteSpace([string]$manifest.MediaRoot) -or
        [string]::IsNullOrWhiteSpace([string]$manifest.BackupRoot)) {
        throw (Get-AIOString 'errors.e144' -FormatArgs @(($context.ManifestPath)))
    }

    $createdAt = [datetimeoffset]::MinValue
    $rawCreatedAt = $manifest.CreatedAt
    if ($rawCreatedAt -is [datetimeoffset]) {
        $createdAt = $rawCreatedAt
    }
    elseif ($rawCreatedAt -is [datetime]) {
        $createdAt = [datetimeoffset]$rawCreatedAt
    }
    elseif (-not [datetimeoffset]::TryParse(
        [string]$rawCreatedAt,
        [System.Globalization.CultureInfo]::InvariantCulture,
        [System.Globalization.DateTimeStyles]::RoundtripKind,
        [ref]$createdAt)) {
        throw (Get-AIOString 'errors.e145' -FormatArgs @(($context.ManifestPath)))
    }

    $entries = @($manifest.Entries)
    if ([int]$manifest.EntryCount -ne $entries.Count) {
        throw (Get-AIOString 'errors.e159' -FormatArgs @(($manifest.EntryCount), ($entries.Count)))
    }

    if ([string]$manifest.HashAlgorithm -cne 'SHA256' -or [string]$manifest.HashCoverage -cne 'FilesAndDirectoryTrees') {
        throw (Get-AIOString 'errors.e147')
    }
    $indexHash = Get-AIOLangEntriesIndexSha256 -Entries $entries
    if ($indexHash -ne [string]$manifest.EntriesIndexSha256) {
        throw (Get-AIOString 'errors.e218')
    }

    $seenPaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    [int64]$calculatedTotalBytes = 0
    [int]$calculatedHashedFiles = 0
    foreach ($entry in $entries) {
        $requiredEntryProperties = @('RelativePath', 'Existed', 'Type', 'Size', 'FileCount', 'Sha256')
        foreach ($propertyName in $requiredEntryProperties) {
            if (-not $entry.PSObject.Properties[$propertyName]) {
                throw (Get-AIOString 'errors.e603' -FormatArgs @($propertyName))
            }
        }

        $relative = [string]$entry.RelativePath
        if ([string]::IsNullOrWhiteSpace($relative) -or [System.IO.Path]::IsPathRooted($relative) -or
            (@($relative -split '[\\/]' | Where-Object { $_ -in @('.', '..') }).Count -gt 0)) {
            throw (Get-AIOString 'errors.e158' -FormatArgs @($relative))
        }
        if (-not $seenPaths.Add($relative)) {
            throw (Get-AIOString 'errors.e157' -FormatArgs @($relative))
        }

        $entryType = [string]$entry.Type
        $entrySize = [int64]$entry.Size
        $entryFileCount = [int]$entry.FileCount
        $existed = [bool]$entry.Existed
        if ($entrySize -lt 0 -or $entryFileCount -lt 0) {
            throw (Get-AIOString 'errors.e322' -FormatArgs @($relative))
        }

        $path = Join-Path $context.PayloadRoot $relative
        if (-not $existed) {
            if ($entryType -ne 'Missing' -or $entrySize -ne 0 -or $entryFileCount -ne 0 -or -not [string]::IsNullOrWhiteSpace([string]$entry.Sha256)) {
                throw (Get-AIOString 'errors.e325' -FormatArgs @($relative))
            }
            if (Test-Path -LiteralPath $path) {
                throw (Get-AIOString 'errors.e196' -FormatArgs @($relative))
            }
            continue
        }

        if ($entryType -notin @('File', 'Directory')) {
            throw (Get-AIOString 'errors.e327' -FormatArgs @($relative, $entryType))
        }
        if (-not (Test-Path -LiteralPath $path)) {
            throw (Get-AIOString 'errors.e204' -FormatArgs @($relative))
        }

        if ($entryType -eq 'File') {
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
                throw (Get-AIOString 'errors.e323' -FormatArgs @($relative))
            }
            if ([string]::IsNullOrWhiteSpace([string]$entry.Sha256) -or [string]$entry.Sha256 -notmatch '^[A-Fa-f0-9]{64}$') {
                throw (Get-AIOString 'errors.e326' -FormatArgs @($relative))
            }
            $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
            if ([int64]$item.Length -ne $entrySize) {
                throw (Get-AIOString 'errors.e596' -FormatArgs @($relative))
            }
            $hash = Get-AIOLangFileHashRequired -Path $path
            if ($hash -ne [string]$entry.Sha256) {
                throw (Get-AIOString 'errors.e276' -FormatArgs @($relative))
            }
            if ($entryFileCount -ne 1) {
                throw (Get-AIOString 'errors.e265' -FormatArgs @($relative))
            }
        }
        else {
            if (-not (Test-Path -LiteralPath $path -PathType Container)) {
                throw (Get-AIOString 'errors.e324' -FormatArgs @($relative))
            }
            if ([string]::IsNullOrWhiteSpace([string]$entry.Sha256) -or [string]$entry.Sha256 -notmatch '^[A-Fa-f0-9]{64}$') {
                throw (Get-AIOString 'errors.e120' -FormatArgs @($relative))
            }
            $tree = Get-AIOLangDirectoryTreeHash -Path $path
            if ([int64]$tree.TotalBytes -ne $entrySize -or [int]$tree.FileCount -ne $entryFileCount -or [string]$tree.SHA256 -ne [string]$entry.Sha256) {
                throw (Get-AIOString 'errors.e275' -FormatArgs @($relative))
            }
        }

        $calculatedTotalBytes += $entrySize
        $calculatedHashedFiles += $entryFileCount
    }

    if ([int64]$manifest.TotalBytes -ne $calculatedTotalBytes) {
        throw (Get-AIOString 'errors.e213')
    }
    if ([int]$manifest.HashedFileCount -ne $calculatedHashedFiles) {
        throw (Get-AIOString 'errors.e278')
    }

    return [pscustomobject]@{
        Root            = $context.Root
        Manifest        = $manifest
        PayloadRoot     = $context.PayloadRoot
        ManifestPath    = $context.ManifestPath
        ValidatedHashes = $calculatedHashedFiles
    }
}

function Restore-AIOLangPreflightBackup {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$BackupRoot,
        [string]$MediaRoot,
        [switch]$Force
    )

    Assert-AIOLangNoMountedImages
    $validated = Test-AIOLangPreflightBackup -BackupRoot $BackupRoot
    $manifest = $validated.Manifest
    if ([string]::IsNullOrWhiteSpace($MediaRoot)) { $MediaRoot = [string]$manifest.MediaRoot }
    if (-not (Test-Path -LiteralPath $MediaRoot -PathType Container)) { throw (Get-AIOString 'errors.e398' -FormatArgs @($MediaRoot)) }
    if (-not $Force -and -not (Read-AIOLangYesNo -Prompt (Get-AIOString 'lenguajes.yn_restore_media' $MediaRoot) -Default $false)) { return $false }

    $entries = @($manifest.Entries)
    $mediaRootPrefix = [System.IO.Path]::GetFullPath($MediaRoot).TrimEnd('\') + '\'
    $position = 0
    $progRestoreAct = Get-AIOString 'lenguajes.prog_restore_act'
    Write-Progress -Activity $progRestoreAct -Status (Get-AIOString 'lenguajes.prog_restore_status' 0 $entries.Count 0) -PercentComplete 0

    try {
        Clear-AIOLangFileHashCache
        foreach ($entry in $entries) {
            $position++
            $relative = [string]$entry.RelativePath
            $destination = Join-Path $MediaRoot $relative
            $destinationFull = [System.IO.Path]::GetFullPath($destination)
            if (-not $destinationFull.StartsWith($mediaRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                throw (Get-AIOString 'errors.e158' -FormatArgs @($relative))
            }
            
            if (Test-Path -LiteralPath $destination) {
                Remove-Item -LiteralPath $destination -Recurse -Force -ErrorAction Stop
            }
            if ($entry.Existed) {
                $source = Join-Path $validated.PayloadRoot $relative
                Initialize-AIOLangDirectory -Path (Split-Path -Parent $destination)
                Copy-Item -LiteralPath $source -Destination $destination -Recurse -Force -ErrorAction Stop
                
                if ($entry.Type -eq 'File' -and $entry.Sha256) {
                    $hash = Get-AIOLangFileHashSafe -Path $destination -BypassCache
                    if ($hash -ne [string]$entry.Sha256) { throw (Get-AIOString 'errors.e352' -FormatArgs @($relative)) }
                }
                elseif ($entry.Type -eq 'Directory') {
                    $tree = Get-AIOLangDirectoryTreeHash -Path $destination -BypassCache
                    if ([long]$tree.TotalBytes -ne [long]$entry.Size -or
                        [int]$tree.FileCount -ne [int]$entry.FileCount -or
                        [string]$tree.SHA256 -ne [string]$entry.Sha256) {
                        throw (Get-AIOString 'errors.e353' -FormatArgs @($relative))
                    }
                }
            }

            $percent = if ($entries.Count -gt 0) { [math]::Min(100, [math]::Floor(($position * 100.0) / $entries.Count)) } else { 100 }
            Write-Progress -Activity $progRestoreAct -Status (Get-AIOString 'lenguajes.prog_restore_status' $position $entries.Count $percent) -PercentComplete $percent
        }
    } finally {
        Write-Progress -Activity $progRestoreAct -Completed
    }

    Write-AIOLangLog -Level INFO -Message "Medio restaurado desde '$($validated.Root)'."
    return $true
}

function Show-AIOLangRestoreMenu {
    [CmdletBinding()]
    param()

    Clear-Host
    Write-Host '=======================================================' -ForegroundColor Cyan
    Write-Host (Get-AIOString 'lenguajes.restore_menu_title') -ForegroundColor Cyan
    Write-Host '=======================================================' -ForegroundColor Cyan
    Write-Host ''

    $selected = Select-AIOLangFolder -Title (Get-AIOString 'pickers.lang_preflight_folder')
    if (-not $selected) { return }

    try {
        $validated = Test-AIOLangPreflightBackup -BackupRoot $selected
        $manifest = $validated.Manifest
        $target = [string]$manifest.MediaRoot
        if (-not (Test-Path -LiteralPath $target -PathType Container)) {
            $target = Select-AIOLangFolder -Title (Get-AIOString 'pickers.lang_restore_media')
            if (-not $target) { return }
        }

        $created = if ($manifest.CreatedAt -is [datetimeoffset]) {
            $manifest.CreatedAt.ToString('yyyy-MM-dd HH:mm:ss zzz')
        }
        elseif ($manifest.CreatedAt -is [datetime]) {
            $manifest.CreatedAt.ToString('yyyy-MM-dd HH:mm:ss')
        }
        else {
            [string]$manifest.CreatedAt
        }
        $entryCount = [int]$manifest.EntryCount
        Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.backup_lbl' $validated.Root) -ForegroundColor White
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.restore_created_lbl' $created) -ForegroundColor White
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.restore_elements_lbl' $entryCount) -ForegroundColor White
        Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.dest_lbl' $target) -ForegroundColor White
        Write-Host ''
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.restore_replace_warn') -ForegroundColor Yellow
        $confirmation = ([string](Read-Host (Get-AIOString 'actualizaciones.restore_confirm_prompt'))).Trim().ToUpperInvariant()
        if ($confirmation -notin @('RESTAURAR', 'RESTORE')) {
            Write-Host (Get-AIOString 'actualizaciones.restore_cancelled') -ForegroundColor Yellow
            Wait-AIOLangUser
            return
        }

        [void](Restore-AIOLangPreflightBackup -BackupRoot $validated.Root -MediaRoot $target -Force)
        Write-Host (Get-AIOString 'lenguajes.restore_done_short') -ForegroundColor Green
    }
    catch { Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.err_inline' $_.Exception.Message) -ForegroundColor Red }
    Wait-AIOLangUser
}

function Invoke-AIOLangAtomicReplacement {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$SourcePath,
        [Parameter(Mandatory = $true)] [string]$DestinationPath
    )

    if (-not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) { throw (Get-AIOString 'errors.e383' -FormatArgs @($SourcePath)) }
    $destinationDirectory = Split-Path -Parent $DestinationPath
    Initialize-AIOLangDirectory -Path $destinationDirectory

    # El archivo nuevo se materializa y verifica primero EN EL MISMO VOLUMEN
    # del destino. Solo el ultimo File.Replace/Move es el cambio visible.
    $stagedNew = Join-Path $destinationDirectory ('.' + [System.IO.Path]::GetFileName($DestinationPath) + '.aio_new_' + [guid]::NewGuid().ToString('N'))
    $temporaryOld = Join-Path $destinationDirectory ('.' + [System.IO.Path]::GetFileName($DestinationPath) + '.aio_old_' + [guid]::NewGuid().ToString('N'))
    $sourceResolved = (Resolve-Path -LiteralPath $SourcePath -ErrorAction Stop).Path
    $replacementComplete = $false
    $replacementPublished = $false
    $hadDestination = Test-Path -LiteralPath $DestinationPath -PathType Leaf
    try {
        $stagedCopy = Copy-AIOLangFileVerified -Source $sourceResolved -Destination $stagedNew
        if ($hadDestination) {
            Clear-AIOLangReadOnlyAttribute -Path $DestinationPath
            [System.IO.File]::Replace($stagedNew, $DestinationPath, $temporaryOld, $true)
        }
        else {
            [System.IO.File]::Move($stagedNew, $DestinationPath)
        }
        $replacementPublished = $true
        Clear-AIOLangFileHashCache -Path $DestinationPath
        $sourceHash = [string]$stagedCopy.SHA256
        $destinationHash = (Get-FileHash -LiteralPath $DestinationPath -Algorithm SHA256 -ErrorAction Stop).Hash
        if (-not $sourceHash -or $sourceHash -ne $destinationHash) { throw (Get-AIOString 'errors.e608' -FormatArgs @($DestinationPath)) }
        $replacementComplete = $true
    }
    catch {
        $replacementError = $_
        if (Test-Path -LiteralPath $temporaryOld -PathType Leaf) {
            try {
                # Restaurar sin borrar primero el destino. Si el archivo esta
                # bloqueado, File.Replace falla conservando el respaldo.
                if (Test-Path -LiteralPath $DestinationPath -PathType Leaf) {
                    Clear-AIOLangReadOnlyAttribute -Path $DestinationPath
                    [System.IO.File]::Replace($temporaryOld, $DestinationPath, $stagedNew, $true)
                }
                else { [System.IO.File]::Move($temporaryOld, $DestinationPath) }
                Clear-AIOLangFileHashCache -Path $DestinationPath
            }
            catch {
                throw (Get-AIOString 'errors.e240' -FormatArgs @(($replacementError.Exception.Message), $DestinationPath, ($_.Exception.Message), $temporaryOld))
            }
        }
        elseif (-not $hadDestination -and $replacementPublished) {
            try { Remove-Item -LiteralPath $DestinationPath -Force -ErrorAction Stop }
            catch { throw (Get-AIOString 'errors.e239' -FormatArgs @(($replacementError.Exception.Message), $DestinationPath, ($_.Exception.Message))) }
        }
        throw $replacementError
    }
    finally {
        # Nunca eliminar temporaryOld desde finally: puede ser la unica copia
        # local recuperable si fallo la restauracion.
        if (Test-Path -LiteralPath $stagedNew -PathType Leaf) { Remove-Item -LiteralPath $stagedNew -Force -ErrorAction SilentlyContinue }
    }
    if ($replacementComplete) {
        if (Test-Path -LiteralPath $temporaryOld -PathType Leaf) {
            try { Remove-Item -LiteralPath $temporaryOld -Force -ErrorAction Stop }
            catch { Write-AIOLangLog -Level WARN -Message "Reemplazo verificado; se conserva el respaldo temporal '$temporaryOld' porque no pudo eliminarse: $($_.Exception.Message)" }
        }
        if ($sourceResolved -ine $DestinationPath -and (Test-Path -LiteralPath $sourceResolved -PathType Leaf)) {
            Remove-Item -LiteralPath $sourceResolved -Force -ErrorAction SilentlyContinue
        }
    }
}


function Convert-AIOLangEsdToWim {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$EsdPath,
        [Parameter(Mandatory = $true)] [string]$ScratchPath
    )

    $destination = Join-Path (Split-Path -Parent $EsdPath) 'install.wim'
    $temporary = Join-Path $ScratchPath 'install.converted.wim'
    if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
    $indexes = @(Get-AIOLangImageIndexes -ImagePath $EsdPath)
    if ($indexes.Count -eq 0) { throw (Get-AIOString 'errors.e425' -FormatArgs @($EsdPath)) }

    $position = 0
    $esdScratch = if ($ScratchPath) { $ScratchPath } elseif ($script:AIOLangSessionRoot) { Join-Path $script:AIOLangSessionRoot 'Scratch' } else { $null }
    $ephemeralEsdScratch = $null
    try {
        if ([string]::IsNullOrWhiteSpace($esdScratch)) {
            $ephemeralEsdScratch = New-AIODismScratchDir -Prefix 'langesd'
            $esdScratch = $ephemeralEsdScratch
        } else {
            Initialize-AIOLangDirectory -Path $esdScratch
        }
        foreach ($index in $indexes) {
            $position++
            [void](Invoke-AIOLangDism -Arguments @(
                '/Export-Image', "/SourceImageFile:$EsdPath", "/SourceIndex:$index",
                "/DestinationImageFile:$temporary", '/Compress:max', '/CheckIntegrity', "/ScratchDir:$esdScratch"
            ) -Context (Get-AIOString 'lenguajes.ctx_convert_esd' $position $indexes.Count))
        }
    } finally {
        if ($ephemeralEsdScratch) { Remove-AIODismScratchDir -Path $ephemeralEsdScratch }
    }
    Invoke-AIOLangAtomicReplacement -SourcePath $temporary -DestinationPath $destination
    Remove-Item -LiteralPath $EsdPath -Force -ErrorAction Stop
    Write-AIOLangLog -Level INFO -Message 'install.esd convertido a install.wim.'
    return $destination
}


function Get-AIOLangWimBootIndex {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$WimPath)

    if (-not (Test-Path -LiteralPath $WimPath -PathType Leaf)) { return 0 }

    # Leer dwBootIndex directamente de la cabecera binaria MSWIM (offset 120, uint32 LE).
    # Nota: en DISM /Get-ImageInfo, 'WIM Bootable' corresponde al flag WIMBoot (compact OS),
    # no a dwBootIndex de arranque WinPE/Setup/WinRE.
    $stream = $null
    try {
        $stream = New-Object System.IO.FileStream($WimPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        if ($stream.Length -ge 124) {
            $header = New-Object byte[] 124
            $read = $stream.Read($header, 0, 124)
            if ($read -ge 124) {
                $magic = [System.Text.Encoding]::ASCII.GetString($header, 0, 8)
                $cbSize = [System.BitConverter]::ToUInt32($header, 8)
                if ($magic -eq "MSWIM`0`0`0" -and $cbSize -ge 124) {
                    return [int][System.BitConverter]::ToUInt32($header, 120)
                }
            }
        }
    }
    catch {}
    finally {
        if ($stream) { $stream.Dispose() }
    }

    # Respaldo con wimlib si la lectura binaria no pudo determinar dwBootIndex.
    try {
        $info = Invoke-AIOLangWimlibRead -Arguments @('info', $WimPath, '--header')
        if ($info.Success) {
            foreach ($line in @($info.Output)) {
                if ([string]$line -match '(?i)^\s*Boot Index\s*[:=]\s*(\d+)\s*$') {
                    return [int]$matches[1]
                }
            }
        }
    }
    catch {}

    return 0
}

function Rebuild-AIOLangWim {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$WimPath,
        [Parameter(Mandatory = $true)] [string]$ScratchPath,
        [string]$Context = 'Reconstruir WIM',
        [switch]$Bootable,
        [int]$BootIndex = 0
    )

    $indexes = @(Get-AIOLangImageIndexes -ImagePath $WimPath)
    $resolvedBootIndex = if ($BootIndex -gt 0) {
        $BootIndex
    }
    else {
        Get-AIOLangWimBootIndex -WimPath $WimPath
    }
    if ($resolvedBootIndex -le 0 -and $Bootable -and $indexes.Count -gt 0) {
        $resolvedBootIndex = if ($indexes.Count -eq 1) { [int]$indexes[0] } else { [int]$indexes[$indexes.Count - 1] }
    }
    if ($resolvedBootIndex -gt 0) {
        Write-AIOLangLog -Level INFO -Message "${Context}: conservando indice arrancable (/Bootable) en el indice $resolvedBootIndex."
    }

    $temporary = Join-Path $ScratchPath (([System.IO.Path]::GetFileNameWithoutExtension($WimPath)) + '.rebuild.wim')
    if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
    $position = 0
    $rebuildScratch = if ($ScratchPath) { $ScratchPath } elseif ($script:AIOLangSessionRoot) { Join-Path $script:AIOLangSessionRoot 'Scratch' } else { $null }
    $ephemeralRebuildScratch = $null
    try {
        if ([string]::IsNullOrWhiteSpace($rebuildScratch)) {
            $ephemeralRebuildScratch = New-AIODismScratchDir -Prefix 'langrebuild'
            $rebuildScratch = $ephemeralRebuildScratch
        } else {
            Initialize-AIOLangDirectory -Path $rebuildScratch
        }
        foreach ($index in $indexes) {
            $position++
            $exportArgs = @(
                '/Export-Image', "/SourceImageFile:$WimPath", "/SourceIndex:$index",
                "/DestinationImageFile:$temporary", '/Compress:max', '/CheckIntegrity', "/ScratchDir:$rebuildScratch"
            )
            if ($resolvedBootIndex -gt 0 -and $index -eq $resolvedBootIndex) {
                $exportArgs += '/Bootable'
            }
            [void](Invoke-AIOLangDism -Arguments $exportArgs -Context (Get-AIOString 'lenguajes.ctx_rebuild_idx' $Context $position $indexes.Count))
        }
    } finally {
        if ($ephemeralRebuildScratch) { Remove-AIODismScratchDir -Path $ephemeralRebuildScratch }
    }
    Invoke-AIOLangAtomicReplacement -SourcePath $temporary -DestinationPath $WimPath
}


function Export-AIOLangSingleInstallIndex {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$InstallWim,
        [Parameter(Mandatory = $true)] [int]$Index,
        [Parameter(Mandatory = $true)] [string]$ScratchPath
    )

    $temporary = Join-Path $ScratchPath 'install.single.wim'
    if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
    $singleScratch = if ($ScratchPath) { $ScratchPath } elseif ($script:AIOLangSessionRoot) { Join-Path $script:AIOLangSessionRoot 'Scratch' } else { $null }
    $ephemeralSingleScratch = $null
    try {
        if ([string]::IsNullOrWhiteSpace($singleScratch)) {
            $ephemeralSingleScratch = New-AIODismScratchDir -Prefix 'langsingle'
            $singleScratch = $ephemeralSingleScratch
        } else {
            Initialize-AIOLangDirectory -Path $singleScratch
        }
        [void](Invoke-AIOLangDism -Arguments @(
            '/Export-Image', "/SourceImageFile:$InstallWim", "/SourceIndex:$Index",
            "/DestinationImageFile:$temporary", '/Compress:max', '/CheckIntegrity', "/ScratchDir:$singleScratch"
        ) -Context (Get-AIOString 'lenguajes.ctx_export_single' $Index))
    } finally {
        if ($ephemeralSingleScratch) { Remove-AIODismScratchDir -Path $ephemeralSingleScratch }
    }
    Invoke-AIOLangAtomicReplacement -SourcePath $temporary -DestinationPath $InstallWim
}

function Get-AIOLangMountedPackageInventory {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$MountPath)

    # Usar el DISM seleccionado por el modulo (sistema o ADK) y su salida
    # /English estable. No depender de la version del modulo PowerShell DISM.
    $result = Invoke-AIOLangDism -Arguments @("/Image:$MountPath", '/Get-Packages', '/Format:List') -Context 'Consultar estado CBS de los paquetes' -Quiet
    $packages = New-Object System.Collections.Generic.List[object]
    $identity = $null
    foreach ($line in @($result.Output)) {
        if ([string]$line -match '^\s*Package Identity\s*:\s*(.+?)\s*$') {
            $identity = $matches[1]
        }
        elseif ($identity -and [string]$line -match '^\s*State\s*:\s*(.+?)\s*$') {
            [void]$packages.Add([pscustomobject]@{ PackageName = $identity; PackageState = ($matches[1] -replace '\s', '') })
            $identity = $null
        }
    }
    if ($packages.Count -eq 0) { throw (Get-AIOString 'errors.e045' -FormatArgs @($MountPath)) }
    return [object[]]$packages.ToArray()
}

function Get-AIOLangPackageInstallMatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [object]$Package,
        [AllowNull()] [AllowEmptyCollection()] [object[]]$InstalledInventory
    )

    if (-not $PSBoundParameters.ContainsKey('InstalledInventory')) {
        $InstalledInventory = @(Get-AIOLangMountedPackageInventory -MountPath $MountPath)
    }
    $expected = [string]$Package.PackageName
    $expectedParts = $expected -split '~'
    $expectedVersion = $null
    if ($expectedParts.Count -eq 5) {
        [void][version]::TryParse($expectedParts[4], [ref]$expectedVersion)
    }
    $found = $null
    foreach ($entry in @($InstalledInventory)) {
        $state = ([string]$entry.PackageState -replace '\s', '')
        if ($state -notin @('Installed', 'InstallPending')) { continue }
        $name = [string]$entry.PackageName
        $parts = $name -split '~'
        if ($parts.Count -ne 5) { continue }
        $version = $null
        if (-not [version]::TryParse($parts[4], [ref]$version)) { continue }
        $matchesIdentity = $false
        if ($expectedParts.Count -eq 5 -and $expectedVersion) {
            # Misma identidad, token, arquitectura e idioma; version igual o
            # posterior. Un manifiesto antiguo no satisface el paquete pedido.
            $matchesIdentity = (($parts[0..3] -join '~') -ieq ($expectedParts[0..3] -join '~') -and $version -ge $expectedVersion)
        }
        elseif ($Package.IdentityName -and $Package.Version -and $Package.Architecture -and $Package.Locale) {
            $arch = Convert-AIOLangArchitectureName -Architecture $parts[2]
            $requestedArch = Convert-AIOLangArchitectureName -Architecture $Package.Architecture
            $matchesIdentity = ($parts[0] -ieq [string]$Package.IdentityName -and
                $arch -ne 'Unknown' -and $arch -eq $requestedArch -and
                $parts[3] -ieq [string]$Package.Locale -and $version -ge [version]$Package.Version)
        }
        if ($matchesIdentity) { $found = $entry; break }
    }
    return [pscustomobject]@{
        Installed = [bool]($null -ne $found)
        MatchedBy = $(if ($found) { 'CbsIdentityAndState' } else { 'NoInstalledCbsMatch' })
        MatchPath = $(if ($found) { Join-Path (Join-Path $MountPath 'Windows\Servicing\Packages') ($found.PackageName + '.mum') } else { $null })
        PackageState = $(if ($found) { [string]$found.PackageState } else { $null })
    }
}

function Get-AIOLangPackageDisplayName {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [object]$Package)

    if (-not [string]::IsNullOrWhiteSpace([string]$Package.IdentityName)) { return [string]$Package.IdentityName }
    if (-not [string]::IsNullOrWhiteSpace([string]$Package.Name)) { return [System.IO.Path]::GetFileNameWithoutExtension([string]$Package.Name) }
    return 'Paquete sin nombre'
}

function Test-AIOLangNeutralParentPresent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [object]$Package,
        [AllowNull()] [AllowEmptyCollection()] [object[]]$InstalledInventory
    )

    if ($Package.Category -eq 'LanguagePack') { return $true }
    $packagesRoot = Join-Path $MountPath 'Windows\Servicing\Packages'
    if (-not (Test-Path -LiteralPath $packagesRoot)) { return $true }
    $text = ([string]$Package.IdentityName + ' ' + [string]$Package.Name).ToLowerInvariant()

    if ($Package.Category -eq 'WinPE') {
        # Paquetes base globales de WinPE y fuentes que no requieren un componente neutral previo.
        if ((Test-AIOLangPolicyPatternSet -Text $text -Patterns ([string[]]$script:AIOLangPolicy.WinPEFontSupportPatterns)) -or $text -match '(?:^|[-_])lp(?:[._-]|$)|common-foundation|winpe-languagepack') { return $true }

        # Para satelites WinPE, no basta con que exista un .mum neutral en
        # Windows\Servicing\Packages: el manifiesto puede estar almacenado pero
        # el paquete padre no estar instalado/aplicable en ese indice. Consultar
        # el estado CBS real y exigir un padre neutral Installed/InstallPending.
        $packageName = if ($Package.PSObject.Properties['PackageName']) { [string]$Package.PackageName } else { '' }
        $parts = @($packageName -split '~')
        if ($parts.Count -eq 5 -and -not [string]::IsNullOrWhiteSpace($parts[3])) {
            $requestedVersion = $null
            if ([version]::TryParse($parts[4], [ref]$requestedVersion)) {
                $inventory = if ($PSBoundParameters.ContainsKey('InstalledInventory')) { @($InstalledInventory) } else { @(Get-AIOLangMountedPackageInventory -MountPath $MountPath) }
                foreach ($entry in $inventory) {
                    $state = ([string]$entry.PackageState -replace '\s', '')
                    if ($state -notin @('Installed', 'InstallPending')) { continue }

                    $candidateParts = @(([string]$entry.PackageName) -split '~')
                    if ($candidateParts.Count -ne 5) { continue }
                    if (-not [string]::IsNullOrWhiteSpace($candidateParts[3])) { continue }
                    if ($candidateParts[0] -ine $parts[0] -or $candidateParts[1] -ine $parts[1] -or $candidateParts[2] -ine $parts[2]) { continue }

                    $candidateVersion = $null
                    if (-not [version]::TryParse($candidateParts[4], [ref]$candidateVersion)) { continue }

                    # CBS declara para estos satelites una relacion de padre con
                    # Major/Minor/Build iguales y revision igual o posterior.
                    if ($candidateVersion.Major -eq $requestedVersion.Major -and
                        $candidateVersion.Minor -eq $requestedVersion.Minor -and
                        $candidateVersion.Build -eq $requestedVersion.Build -and
                        $candidateVersion.Revision -ge $requestedVersion.Revision) {
                        return $true
                    }
                }

                Write-AIOLangLog -Level INFO -Message ("WinPE: se omite {0}; el padre neutral {1}~~{2} no esta Installed/InstallPending con version compatible." -f $Package.Name, $parts[0], $parts[4])
                return $false
            }
        }

        # Fallback para paquetes antiguos cuyo metadata no expone PackageName.
        # En ese caso conservar la deteccion por manifiesto, pero sin considerar
        # el propio satelite localizado como prueba del padre neutral.
        $featureName = $null
        if ($Package.IdentityName -match '(?i)^(WinPE-[A-Za-z0-9_-]+?)(?:-Package)?$') {
            $featureName = $matches[1]
        }
        elseif ($Package.Name -match '(?i)^(WinPE-[A-Za-z0-9-]+?)(?:_[a-z]{2,3}(?:-[a-z]{4})?-(?:[a-z]{2}|\d{3})(?:-[a-z0-9]{5,8})?)?\.cab$') {
            $featureName = $matches[1]
        }

        if ($featureName) {
            if ($featureName -match '(?i)^WinPE-Setup') {
                return (@(Get-ChildItem -LiteralPath $packagesRoot -File -Filter "*$featureName*~~*.mum" -ErrorAction SilentlyContinue).Count -gt 0)
            }
            return (@(Get-ChildItem -LiteralPath $packagesRoot -File -Filter "*$featureName*~~*.mum" -ErrorAction SilentlyContinue).Count -gt 0)
        }

        return $false
    }

    # Paquetes FOD (Features on Demand)
    if ($text -match 'languagefeatures-|internationalfeatures|languageexperience|client-languagepack|server-languagepack') {
        return $true
    }

    $patterns = @()
    if ($text -match 'mspaint') { $patterns = @('*MSPaint*Package*.mum') }
    elseif ($text -match 'notepad-system') { $patterns = @('*Notepad-System*Package*.mum') }
    elseif ($text -match 'notepad') { $patterns = @('*Notepad-FoD*Package*.mum') }
    elseif ($text -match 'powershell-ise') { $patterns = @('*PowerShell-ISE*Package*.mum') }
    elseif ($text -match 'printing-pmcppc') { $patterns = @('*Printing-PMCPPC*Package*.mum') }
    elseif ($text -match 'printing-wfs') { $patterns = @('*Printing-WFS*Package*.mum') }
    elseif ($text -match 'wordpad') { $patterns = @('*WordPad*Package*.mum') }
    elseif ($text -match 'stepsrecorder') { $patterns = @('*StepsRecorder*Package*.mum') }
    elseif ($text -match 'snippingtool') { $patterns = @('*SnippingTool*Package*.mum') }
    elseif ($text -match 'internetexplorer') { $patterns = @('*InternetExplorer-Optional*Package*.mum') }
    elseif ($text -match 'ethernet') { $patterns = @('*Ethernet-Client*Package*.mum') }
    elseif ($text -match 'wifi') { $patterns = @('*Wifi-Client*Package*.mum') }
    elseif ($text -match 'mediaplayer') { $patterns = @('*MediaPlayer*Package*.mum') }
    elseif ($text -match 'wmic') { $patterns = @('*WMIC*Package*.mum') }
    elseif ($text -match 'terminalservices') { $patterns = @('*TerminalServices-AppServer-Client*Package*.mum') }
    elseif ($text -match 'virtualmachineplatform') { $patterns = @('*VirtualMachinePlatform-Client-Disabled*Package*.mum') }
    elseif ($text -match 'projfs') { $patterns = @('*ProjFS*Package*.mum') }
    elseif ($text -match 'telnet') { $patterns = @('*Telnet-Client*Package*.mum') }
    elseif ($text -match 'tftp') { $patterns = @('*TFTP-Client*Package*.mum') }
    elseif ($text -match 'vbscript') { $patterns = @('*VBSCRIPT*Package*.mum') }
    elseif ($text -match 'winocr') { $patterns = @('*WinOcr*Package*.mum') }
    elseif ($text -match 'smbdirect') { $patterns = @('*SmbDirect*Package*.mum') }
    elseif ($text -match 'simpletcp') { $patterns = @('*SimpleTCP*Package*.mum') }
    elseif ($text -match 'senseclient') { $patterns = @('*SenseClient*Package*.mum') }
    elseif ($text -match 'enterpriseclientsync') { $patterns = @('*EnterpriseClientSync*Package*.mum') }
    elseif ($text -match 'directoryservices-adam') { $patterns = @('*DirectoryServices-ADAM*Package*.mum') }
    elseif ($text -match 'servercorefonts') { $patterns = @('*ServerCoreFonts*Package*.mum') }
    else { return $true }

    foreach ($pattern in $patterns) {
        if (@(Get-ChildItem -LiteralPath $packagesRoot -File -Filter $pattern -ErrorAction SilentlyContinue).Count -gt 0) { return $true }
    }
    return $false
}

function Resolve-AIOLangInstallablePackagePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$PackagePath,
        [string]$PackageName = ''
    )

    if ([System.IO.Path]::GetExtension($PackagePath) -ine '.esd') {
        return [pscustomobject]@{
            PackagePath      = $PackagePath
            CleanupDirectory = $null
        }
    }

    $displayName = if ([string]::IsNullOrWhiteSpace($PackageName)) { [System.IO.Path]::GetFileName($PackagePath) } else { $PackageName }
    $cleanupDirectory = $null

    if ($script:AIOLangSessionRoot) {
        $cacheRoot = Join-Path $script:AIOLangSessionRoot 'ExpandedEsd'
        Initialize-AIOLangDirectory -Path $cacheRoot
        $cacheKeyHash = (Get-AIOLangTextSha256 -Text (Get-AIOLangFileCacheKey -Path $PackagePath)).Substring(0, 16)
        $safeStem = ([System.IO.Path]::GetFileNameWithoutExtension($PackagePath) -replace '[^A-Za-z0-9_.-]', '_')
        if ($safeStem.Length -gt 48) { $safeStem = $safeStem.Substring(0, 48) }
        $destination = Join-Path $cacheRoot ("{0}_{1}" -f $safeStem, $cacheKeyHash)
        $existingUpdateMum = Join-Path $destination 'update.mum'
        if (-not (Test-Path -LiteralPath $existingUpdateMum -PathType Leaf)) {
            $existingAnyMum = if (Test-Path -LiteralPath $destination -PathType Container) {
                @(Get-ChildItem -LiteralPath $destination -Recurse -File -Filter '*.mum' -ErrorAction SilentlyContinue)
            }
            else { @() }
            if ($existingAnyMum.Count -eq 0) {
                [void](Expand-AIOLangEsdNative -EsdPath $PackagePath -Destination $destination)
            }
        }
    }
    else {
        $base = if ($Script:Scratch_DIR -and (Test-Path -LiteralPath $Script:Scratch_DIR -PathType Container)) { $Script:Scratch_DIR } else { $env:TEMP }
        $destination = Join-Path $base ('AIOL_ESD_' + [guid]::NewGuid().ToString('N'))
        $cleanupDirectory = $destination
        [void](Expand-AIOLangEsdNative -EsdPath $PackagePath -Destination $destination)
    }

    $rootUpdateMum = Join-Path $destination 'update.mum'
    if (Test-Path -LiteralPath $rootUpdateMum -PathType Leaf) {
        return [pscustomobject]@{
            PackagePath      = $rootUpdateMum
            CleanupDirectory = $cleanupDirectory
        }
    }

    $mumCandidates = @(Get-ChildItem -LiteralPath $destination -Recurse -File -Filter 'update.mum' -ErrorAction SilentlyContinue |
        Sort-Object @{ Expression = { ($_.FullName -split '[\\/]').Count } }, FullName)
    if ($mumCandidates.Count -eq 0) {
        $mumCandidates = @(Get-ChildItem -LiteralPath $destination -Recurse -File -Filter '*.mum' -ErrorAction SilentlyContinue |
            Sort-Object @{ Expression = { ($_.FullName -split '[\\/]').Count } }, FullName)
    }
    if ($mumCandidates.Count -eq 0) {
        if ($cleanupDirectory -and (Test-Path -LiteralPath $cleanupDirectory)) {
            Remove-Item -LiteralPath $cleanupDirectory -Recurse -Force -ErrorAction SilentlyContinue
        }
        throw (Get-AIOString 'errors.e447' -FormatArgs @($displayName))
    }

    return [pscustomobject]@{
        PackagePath      = $mumCandidates[0].FullName
        CleanupDirectory = $cleanupDirectory
    }
}

function Add-AIOLangPackageToImage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [object]$Package,
        [Parameter(Mandatory = $true)] [string]$PackagePath,
        [Parameter(Mandatory = $true)] [string]$Context,
        [AllowNull()] [AllowEmptyCollection()] [object[]]$InstalledInventory,
        [switch]$AllowNotApplicable
    )

    $displayName = Get-AIOLangPackageDisplayName -Package $Package
    $installMatch = if ($PSBoundParameters.ContainsKey('InstalledInventory')) { Get-AIOLangPackageInstallMatch -MountPath $MountPath -Package $Package -InstalledInventory $InstalledInventory } else { Get-AIOLangPackageInstallMatch -MountPath $MountPath -Package $Package }
    if ($installMatch.Installed) {
        Write-Host (Get-AIOString 'lenguajes.pkg_already_present' $displayName) -ForegroundColor DarkGray
        Add-AIOLangDismTranscriptLine -Line ("VERIFICAR | {0} | Estado=YaPresente | Coincidencia={1} | Archivo={2}" -f $displayName, $installMatch.MatchedBy, $installMatch.MatchPath)
        Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context $Context -State 'AlreadyPresent' -Details ([pscustomobject]@{
            Package   = $displayName
            MatchedBy = $installMatch.MatchedBy
            MatchPath = $installMatch.MatchPath
        })
        return [pscustomobject]@{ Success = $true; State = 'AlreadyPresent'; ExitCode = 0; Match = $installMatch }
    }
    $parentPresent = if ($PSBoundParameters.ContainsKey('InstalledInventory')) { Test-AIOLangNeutralParentPresent -MountPath $MountPath -Package $Package -InstalledInventory $InstalledInventory } else { Test-AIOLangNeutralParentPresent -MountPath $MountPath -Package $Package }
    if (-not $parentPresent) {
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.skip_neutral_missing' $Package.Name) -ForegroundColor DarkYellow
        Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context $Context -State 'SkippedMissingParent' -Details $Package.Name
        return [pscustomobject]@{ Success = $true; State = 'SkippedMissingParent'; ExitCode = 0 }
    }

    $resolvedInstall = Resolve-AIOLangInstallablePackagePath -PackagePath $PackagePath -PackageName ([string]$Package.Name)
    $effectivePackagePath = $resolvedInstall.PackagePath
    try {
        # Get-PackageInfo admite CAB. Los manifiestos expandidos de un ESD
        # conservan la comprobacion nativa de Add-Package y la verificacion CBS
        # posterior; no asumir que Get-PackageInfo admite un archivo .mum.
        if ([System.IO.Path]::GetExtension($effectivePackagePath) -ieq '.cab') {
            $info = Invoke-AIOLangDism -Arguments @("/Image:$MountPath", '/Get-PackageInfo', "/PackagePath:$effectivePackagePath") -Context (Get-AIOString 'lenguajes.ctx_check_cbs' $Context) -Quiet -AllowNotApplicable:$AllowNotApplicable
            if ($info.State -eq 'NotApplicable') {
                Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context $Context -State 'NotApplicable' -Details @{ Package = $Package.Name; MountPath = $MountPath; ExitCode = $info.ExitCode }
                Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.skip_cbs_not_applicable' $Package.Name) -ForegroundColor DarkYellow
                return [pscustomobject]@{ Success = $true; State = 'NotApplicable'; ExitCode = $info.ExitCode }
            }
            $applicability = @($info.Output | Where-Object { [string]$_ -match '^\s*Applicable\s*:\s*(Yes|No)\s*$' })
            if ($applicability.Count -ne 1) { throw (Get-AIOString 'errors.e484' -FormatArgs @(($Package.Name), $MountPath)) }
            if ([string]$applicability[0] -match ':\s*No\s*$') {
                Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context $Context -State 'NotApplicable' -Details @{ Package = $Package.Name; MountPath = $MountPath; Evidence = [string]$applicability[0] }
                if (-not $AllowNotApplicable) { throw (Get-AIOString 'errors.e009' -FormatArgs @(($Package.Name), $MountPath)) }
                Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.skip_cbs_not_applicable' $Package.Name) -ForegroundColor DarkYellow
                return [pscustomobject]@{ Success = $true; State = 'NotApplicable'; ExitCode = 0 }
            }
        }
        else {
            Write-AIOLangLog -Level INFO -Message "${Context}: manifiesto expandido ('$effectivePackagePath'); aplicabilidad a cargo de Add-Package y verificacion posterior de identidades CBS."
        }

        $ephemeralPkgScratch = $null
        $scratch = if ($script:AIOLangSessionRoot) { Join-Path $script:AIOLangSessionRoot 'Scratch' } else { $ephemeralPkgScratch = New-AIODismScratchDir -Prefix 'langpkg'; $ephemeralPkgScratch }
        Initialize-AIOLangDirectory -Path $scratch
        return Invoke-AIOLangDism -Arguments @(
            "/Image:$MountPath", '/Add-Package', "/PackagePath:$effectivePackagePath", "/ScratchDir:$scratch"
        ) -Context $Context -AllowNotApplicable:$AllowNotApplicable
    }
    finally {
        if ($ephemeralPkgScratch) { Remove-AIODismScratchDir -Path $ephemeralPkgScratch }
        if ($resolvedInstall.CleanupDirectory -and (Test-Path -LiteralPath $resolvedInstall.CleanupDirectory)) {
            Remove-Item -LiteralPath $resolvedInstall.CleanupDirectory -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Add-AIOLangLanguagePacks {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [object[]]$Packages,
        [Parameter(Mandatory = $true)] [object[]]$Payloads,
        [Parameter(Mandatory = $true)] [string]$ContextPrefix
    )

    foreach ($package in $Packages | Sort-Object Locale, Name) {
        $payload = $Payloads | Where-Object { $_.Package.FilePath -eq $package.FilePath } | Select-Object -First 1
        if (-not $payload) { throw (Get-AIOString 'errors.e462' -FormatArgs @(($package.Name))) }
        $context = Get-AIOString 'lenguajes.ctx_lp_add' $ContextPrefix $package.Locale
        $result = Add-AIOLangPackageToImage -MountPath $MountPath -Package $package -PackagePath $payload.PackagePath -Context $context
        if (-not $result.Success) { throw (Get-AIOString 'errors.e644' -FormatArgs @($context)) }
    }
}

function Add-AIOLangFeaturePackages {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [AllowNull()] [AllowEmptyCollection()] [object[]]$Packages,
        [Parameter(Mandatory = $true)] [string]$ContextPrefix
    )

    $normalizedPackages = @($Packages | Where-Object { $null -ne $_ } | Sort-Object Priority, Locale, Name)
    if ($normalizedPackages.Count -eq 0) {
        Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context $ContextPrefix -State 'NoCompatiblePackages' -Details @{ Count = 0 }
        return @()
    }

    $applied = New-Object System.Collections.Generic.List[object]
    $installedInventory = @(Get-AIOLangMountedPackageInventory -MountPath $MountPath)
    foreach ($package in $normalizedPackages) {
        $context = "$ContextPrefix - $($package.Locale) - $($package.IdentityName)"
        $resolvedInstall = $null
        try {
            $packagePathToInstall = $package.FilePath
            if ([System.IO.Path]::GetExtension($package.FilePath) -ieq '.esd') {
                $preMatch = Get-AIOLangPackageInstallMatch -MountPath $MountPath -Package $package -InstalledInventory $installedInventory
                $preParent = if (-not $preMatch.Installed) { Test-AIOLangNeutralParentPresent -MountPath $MountPath -Package $package -InstalledInventory $installedInventory } else { $true }
                if (-not $preMatch.Installed -and $preParent) {
                    $resolvedInstall = Resolve-AIOLangInstallablePackagePath -PackagePath $package.FilePath -PackageName ([string]$package.Name)
                    $packagePathToInstall = $resolvedInstall.PackagePath
                }
            }
            $res = Add-AIOLangPackageToImage -MountPath $MountPath -Package $package -PackagePath $packagePathToInstall -Context $context -InstalledInventory $installedInventory -AllowNotApplicable
            if ($res -and $res.Success -and ($res.State -in @('Success', 'AlreadyPresent'))) {
                [void]$applied.Add($package)
                # Actualizar el inventario solamente cuando DISM pudo cambiar el
                # estado CBS. Esto permite que un satelite posterior detecte un
                # padre neutral instalado durante la misma secuencia.
                if ($res.State -eq 'Success') {
                    $installedInventory = @(Get-AIOLangMountedPackageInventory -MountPath $MountPath)
                }
            }
        }
        finally {
            if ($resolvedInstall -and $resolvedInstall.CleanupDirectory -and (Test-Path -LiteralPath $resolvedInstall.CleanupDirectory)) {
                Remove-Item -LiteralPath $resolvedInstall.CleanupDirectory -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
    return [object[]]$applied.ToArray()
}

function Assert-AIOLangInstalledPackages {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [object[]]$Packages,
        [Parameter(Mandatory = $true)] [string]$Context
    )

    $installedInventory = @(Get-AIOLangMountedPackageInventory -MountPath $MountPath)
    $results = New-Object System.Collections.Generic.List[object]
    $missing = New-Object System.Collections.Generic.List[string]

    foreach ($package in @($Packages | Where-Object { $null -ne $_ } | Sort-Object Category, Locale, Name -Unique)) {
        $displayName = Get-AIOLangPackageDisplayName -Package $package
        $match = Get-AIOLangPackageInstallMatch -MountPath $MountPath -Package $package -InstalledInventory $installedInventory
        $state = if ($match.Installed) { $match.PackageState } else { 'Missing' }
        $result = [pscustomobject]@{
            Category   = $package.Category
            Locale     = $package.Locale
            Package    = $displayName
            Installed  = [bool]$match.Installed
            PackageState = $match.PackageState
            MatchedBy  = $match.MatchedBy
            MatchPath  = $match.MatchPath
        }
        [void]$results.Add($result)

        Add-AIOLangDismTranscriptLine -Line ("VERIFICAR | {0} | Categoria={1} | Idioma={2} | Estado={3} | Coincidencia={4} | Archivo={5}" -f $displayName, $package.Category, $package.Locale, $state, $match.MatchedBy, $match.MatchPath)
        Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context $Context -State $state -Details $result

        if ($match.Installed) {
            Write-Host (Get-AIOString 'lenguajes.pkg_verified' $displayName) -ForegroundColor DarkGreen
        }
        else {
            Write-Host (Get-AIOString 'lenguajes.pkg_missing' $displayName) -ForegroundColor Red
            [void]$missing.Add($displayName)
        }
    }

    if ($missing.Count -gt 0) {
        throw (Get-AIOString 'errors.e364' -FormatArgs @(($missing -join ', ')))
    }
    return [object[]]$results.ToArray()
}

function Set-AIOLangInternationalSettings {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [string]$DefaultLocale,
        [Parameter(Mandatory = $true)] [string]$ContextPrefix,
        [string]$DistributionPath,
        [switch]$SkipLangIni
    )

    [void](Invoke-AIOLangDism -Arguments @("/Image:$MountPath", "/Set-AllIntl:$DefaultLocale", '/Quiet') -Context "$ContextPrefix - Set-AllIntl")
    [void](Invoke-AIOLangDism -Arguments @("/Image:$MountPath", "/Set-SKUIntlDefaults:$DefaultLocale", '/Quiet') -Context "$ContextPrefix - Set-SKUIntlDefaults")
    if ($DistributionPath) {
        # Gen-LangINI reconstruye sources\lang.ini a partir del inventario de
        # paquetes de ESTA imagen. Microsoft (Add languages to Windows Setup,
        # paso 4) solo lo ejecuta una vez, contra install.wim -- la unica
        # imagen que conoce todas las ediciones/idiomas reales del medio. Si
        # tambien corriera contra boot.wim (WinPE), el lang.ini queda
        # truncado al inventario de WinPE y corrompe el selector de idioma
        # de Windows Setup. $SkipLangIni evita eso cuando $MountPath es boot.wim.
        if (-not $SkipLangIni) {
            [void](Invoke-AIOLangDism -Arguments @("/Image:$MountPath", '/Gen-LangINI', "/Distribution:$DistributionPath", '/Quiet') -Context "$ContextPrefix - Gen-LangINI")
        }
        [void](Invoke-AIOLangDism -Arguments @("/Image:$MountPath", "/Set-SetupUILang:$DefaultLocale", "/Distribution:$DistributionPath", '/Quiet') -Context "$ContextPrefix - Set-SetupUILang")
    }
}

function Get-AIOLangPendingServicingState {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$MountPath)
    try {
        if (Test-Path -LiteralPath (Join-Path $MountPath 'Windows\WinSxS\pending.xml') -PathType Leaf -ErrorAction Stop) {
            return [pscustomobject]@{ Known = $true; Pending = $true; Reason = (Get-AIOString 'lenguajes.pending_xml_reason') }
        }
        $packages = @(Get-AIOLangMountedPackageInventory -MountPath $MountPath)
        $pending = @($packages | Where-Object { ([string]$_.PackageState -replace '\s', '') -in @('InstallPending', 'UninstallPending', 'PartiallyInstalled') })
        return [pscustomobject]@{ Known = $true; Pending = ($pending.Count -gt 0); Reason = $(if ($pending.Count) { Get-AIOString 'lenguajes.pending_cbs_pkgs' (($pending | ForEach-Object { $_.PackageName }) -join ', ') } else { Get-AIOString 'lenguajes.pending_none' }) }
    }
    catch {
        return [pscustomobject]@{ Known = $false; Pending = $false; Reason = (Get-AIOString 'lenguajes.pending_check_err' $_.Exception.Message) }
    }
}

function Invoke-AIOLangComponentCleanup {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [string]$Context,
        [switch]$ResetBase
    )

    $state = Get-AIOLangPendingServicingState -MountPath $MountPath
    if (-not $state.Known -or $state.Pending) {
        $status = if ($state.Pending) { 'SkippedPendingActions' } else { 'SkippedUnknownServicingState' }
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.cleanup_deferred' $Context $state.Reason) -ForegroundColor Yellow
        Write-AIOLangLog -Level WARN -Message "${Context}: $status; $($state.Reason)"
        Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context $Context -State $status -Details $state
        return
    }
    $ephemeralCleanupScratch = $null
    $scratch = if ($script:AIOLangSessionRoot) { Join-Path $script:AIOLangSessionRoot 'Scratch' } else { $ephemeralCleanupScratch = New-AIODismScratchDir -Prefix 'langclean'; $ephemeralCleanupScratch }
    try {
        Initialize-AIOLangDirectory -Path $scratch
        $arguments = @("/Image:$MountPath", '/Cleanup-Image', '/StartComponentCleanup', "/ScratchDir:$scratch")
        if ($ResetBase) { $arguments += '/ResetBase' }
        [void](Invoke-AIOLangDism -Arguments $arguments -Context $Context)
    } finally {
        if ($ephemeralCleanupScratch) { Remove-AIODismScratchDir -Path $ephemeralCleanupScratch }
    }
}

function Get-AIOLangWinPEImageDescriptor {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [string]$Architecture,
        [Parameter(Mandatory = $true)] [int]$Build
    )

    return [pscustomobject]@{
        Architecture = $Architecture
        Build        = $Build
        ImageIndex   = 1
        ImageName    = 'WinPE'
        ImageDescription = 'Windows Recovery Environment / WinPE'
        InstallationType = 'WinPE'
        EditionId    = 'WinPE'
        ProductFamily = 'WinPE'
    }
}

function Update-AIOLangWinREImage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$WinREPath,
        [Parameter(Mandatory = $true)] [string]$Architecture,
        [Parameter(Mandatory = $true)] [int]$Build,
        [Parameter(Mandatory = $true)] [object[]]$Inventory,
        [Parameter(Mandatory = $true)] [string[]]$Locales,
        [Parameter(Mandatory = $true)] [string]$DefaultLocale,
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [string]$ScratchPath,
        [switch]$Cleanup,
        [switch]$ResetBase,
        [switch]$OptimizeWims
    )

    $winREImages = @(Get-AIOLangBootImageMetadata -BootWim $WinREPath)
    if ($winREImages.Count -ne 1) { throw (Get-AIOString 'errors.e642') }
    $descriptor = $winREImages[0]
    if ($descriptor.Architecture -ne $Architecture) { throw (Get-AIOString 'errors.e295') }
    $Build = [int]$descriptor.Build
    # Microsoft: "Use languages from the Languages and Optional Features ISO,
    # not from the Windows 10 ADK, to localize WinRE." El ADK solo es fuente
    # valida para boot.wim/Setup; aqui se excluye para no depender de un
    # arbol WinPE_OCs que puede no coincidir con el build real de winre.wim.
    $winREInventory = @($Inventory | Where-Object {
        $pkgSource = if ($_.PSObject.Properties['Source']) { $_.Source } else { 'Repositorio' }
        $_.Category -ne 'WinPE' -or ($pkgSource -ne 'ADK WinPE')
    })
    $packages = @(Get-AIOLangPackagesForImage -Inventory $winREInventory -Image $descriptor -Locales $Locales -Category 'WinPE')
    if ($packages.Count -eq 0) { throw (Get-AIOString 'errors.e429' -FormatArgs @($Architecture, $Build)) }
    $winREPlan = Get-AIOLangWinPELocalizationMode -Inventory $winREInventory -TargetImages @($descriptor) -Locales $Locales
    if (-not $winREPlan.Complete) {
        $missingParts = New-Object System.Collections.Generic.List[string]
        if (@($winREPlan.MissingBase).Count -gt 0) { [void]$missingParts.Add("LP base faltante: $(@($winREPlan.MissingBase) -join ', ')") }
        if (@($winREPlan.MissingFontSupport).Count -gt 0) { [void]$missingParts.Add("FontSupport faltante: $(@($winREPlan.MissingFontSupport) -join ', ')") }
        $detail = $missingParts -join '; '
        Write-AIOLangLog -Level WARN -Message "winre.wim ($Architecture / build $Build) no cuenta con cobertura WinPE completa: $detail."
        throw ((Get-AIOString 'errors.e429' -FormatArgs @($Architecture, $Build)) + $(if ($detail) { " ($detail)" } else { '' }))
    }

    $previousPhase = $script:AIOLangCurrentPhase
    $script:AIOLangCurrentPhase = 'WinRE'
    try {
        Mount-AIOLangImage -ImagePath $WinREPath -Index 1 -MountPath $MountPath -ScratchPath $ScratchPath -Context (Get-AIOString 'lenguajes.ctx_winre_mount')
        $committed = $false
        try {
            $appliedWinRE = @(Add-AIOLangFeaturePackages -MountPath $MountPath -Packages $packages -ContextPrefix (Get-AIOString 'lenguajes.ctx_winre_add'))
            Set-AIOLangInternationalSettings -MountPath $MountPath -DefaultLocale $DefaultLocale -ContextPrefix (Get-AIOString 'lenguajes.ctx_winre_intl')
            if ($appliedWinRE.Count -gt 0) {
                [void](Assert-AIOLangInstalledPackages -MountPath $MountPath -Packages $appliedWinRE -Context (Get-AIOString 'lenguajes.ctx_winre_verify_pkgs'))
            }
            [void](Assert-AIOLangMountedWinPELocalization -MountPath $MountPath -Locales $Locales -Context (Get-AIOString 'lenguajes.ctx_winre_verify_langs'))
            if ($Cleanup) { Invoke-AIOLangComponentCleanup -MountPath $MountPath -Context (Get-AIOString 'lenguajes.ctx_winre_cleanup') -ResetBase:$ResetBase }
            [void](Dismount-AIOLangImage -MountPath $MountPath -Mode Commit -Context (Get-AIOString 'lenguajes.ctx_winre_commit'))
            $committed = $true
        }
        finally {
            if (-not $committed -and $MountPath -in $script:AIOLangMountedPaths) {
                [void](Dismount-AIOLangImage -MountPath $MountPath -Mode Discard -Context (Get-AIOString 'lenguajes.ctx_winre_abort') -NoThrow)
            }
        }

        if ($OptimizeWims) {
            Rebuild-AIOLangWim -WimPath $WinREPath -ScratchPath $ScratchPath -Context (Get-AIOString 'lenguajes.ctx_winre_opt') -Bootable
        }
        else {
            Add-AIOLangOperation -Phase 'WinRE' -Context (Get-AIOString 'lenguajes.ctx_winre_opt') -State 'SkippedByUser' -Details @{ OptimizeWims = $false }
        }
    }
    finally {
        $script:AIOLangCurrentPhase = $previousPhase
    }
}

function Initialize-AIOLangFileReparseNative {
    [CmdletBinding()]
    param()

    if ('AdminImagenOffline.AIOLangReparseNative' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace AdminImagenOffline {
    public static class AIOLangReparseNative {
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
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "No se pudo abrir para consultar el reparse tag: " + path);
                }
                AttributeTagInformation information;
                if (!GetFileInformationByHandleEx(handle, 9, out information,
                    (uint)Marshal.SizeOf(typeof(AttributeTagInformation)))) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "No se pudo consultar el reparse tag: " + path);
                }
                if ((information.FileAttributes & 0x400) == 0) information.ReparseTag = 0;
                return information;
            }
        }
    }
}
'@ -ErrorAction Stop
}

function Get-AIOLangFileReparseInfo {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$Path)

    Initialize-AIOLangFileReparseNative
    $info = [AdminImagenOffline.AIOLangReparseNative]::ReadInfo($Path)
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

function Assert-AIOLangFileReparsePolicy {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Path,
        [Parameter(Mandatory = $true)] [object]$Snapshot
    )

    if (($Snapshot.AttributesValue -band [int][System.IO.FileAttributes]::ReparsePoint) -eq 0) { return }
    if ($null -eq $Snapshot.ReparseTag) {
        throw (Get-AIOString 'errors.e494' -FormatArgs @(${Path}, ($Snapshot.Errors -join ' | ')))
    }
    # WIM y WOF son filtros de almacenamiento, no enlaces que redirigen a
    # otra ruta. El filtro gestiona su materializacion durante la escritura.
    # No borrar el reparse point ni modificar las ACL de su carpeta padre.
    $tagHex = '0x{0:X8}' -f [uint32]$Snapshot.ReparseTag
    $isDirectory = ($Snapshot.AttributesValue -band [int][System.IO.FileAttributes]::Directory) -ne 0
    if ($isDirectory -or $tagHex -notin @('0x80000008', '0x80000017')) {
        throw (Get-AIOString 'errors.e544' -FormatArgs @($Path, $tagHex))
    }
    Write-AIOLangLog -Level INFO -Message "Archivo respaldado por WIM/WOF admitido para copia: '$Path' (tag $tagHex)."
}


function Get-AIOLangFileAccessSnapshot {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$Path)

    $state = [ordered]@{
        Path = $Path; Exists = $false; Attributes = $null; AttributesValue = $null
        OwnerSid = $null; Sddl = $null; AccessSddl = $null; Errors = @()
        ReparseTag = $null; ReparseTagHex = $null; ReparseKind = $null
    }
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        $state.Exists = $true
        $state.Attributes = [string]$item.Attributes
        $state.AttributesValue = [int]$item.Attributes
    }
    catch { $state.Errors += $_.Exception.Message }
    if ($state.Exists -and ($state.AttributesValue -band [int][System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        try {
            $reparse = Get-AIOLangFileReparseInfo -Path $Path
            # Leer atributos y tag del mismo handle. Si el filtro materializo
            # el archivo desde Get-Item, aceptar su nuevo estado sin reparse.
            $state.AttributesValue = $reparse.AttributesValue
            $state.Attributes = [string][System.IO.FileAttributes]$reparse.AttributesValue
            $state.ReparseTag = $reparse.Tag
            $state.ReparseTagHex = $reparse.TagHex
            $state.ReparseKind = $reparse.Kind
        }
        catch { $state.Errors += "ReparseTag: $($_.Exception.Message)" }
    }
    if ($state.Exists) {
        try {
            $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
            $sections = [System.Security.AccessControl.AccessControlSections]::Access -bor [System.Security.AccessControl.AccessControlSections]::Owner
            $state.OwnerSid = $acl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
            $state.Sddl = $acl.GetSecurityDescriptorSddlForm($sections)
            $state.AccessSddl = $acl.GetSecurityDescriptorSddlForm([System.Security.AccessControl.AccessControlSections]::Access)
        }
        catch { $state.Errors += $_.Exception.Message }
    }
    return [pscustomobject]$state
}

function Write-AIOLangFileCopyDiagnostic {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Source,
        [Parameter(Mandatory = $true)] [string]$Destination,
        [Parameter(Mandatory = $true)] [string]$Phase,
        [Parameter(Mandatory = $true)] [string]$Message,
        [AllowNull()] [object]$OriginalDestination
    )

    # Se captura antes del desmontaje de emergencia; el paquete de diagnostico
    # ya recoge los .log de la sesion, incluso cuando el WIM fue descartado.
    try {
        $record = [ordered]@{
            Timestamp = (Get-Date).ToString('o'); Phase = $Phase; Message = $Message
            OriginalDestination = $OriginalDestination
            Source = Get-AIOLangFileAccessSnapshot -Path $Source
            Destination = Get-AIOLangFileAccessSnapshot -Path $Destination
            Parent = Get-AIOLangFileAccessSnapshot -Path (Split-Path -Parent $Destination)
        }
        $json = $record | ConvertTo-Json -Depth 8 -Compress
        Write-AIOLangLog -Level WARN -Message "Idiomas/acceso: $json"
        if ($script:AIOLangSessionRoot -and (Test-Path -LiteralPath $script:AIOLangSessionRoot -PathType Container)) {
            Add-Content -LiteralPath (Join-Path $script:AIOLangSessionRoot 'Idiomas_FileAccess.log') -Value $json -Encoding UTF8 -ErrorAction Stop
        }
    }
    catch { Write-AIOLangLog -Level WARN -Message "No se pudo registrar el acceso de Idiomas a '${Destination}': $($_.Exception.Message)" }
}

function Invoke-AIOLangFileSecurityCommand {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [ValidateSet('takeown.exe', 'icacls.exe')] [string]$Name,
        [Parameter(Mandatory = $true)] [string[]]$Arguments
    )

    $executable = Join-Path $script:AIOLangNativeSystemDirectory $Name
    if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) { throw (Get-AIOString 'errors.e433' -FormatArgs @($executable)) }
    # En Windows PowerShell 5.1 stderr nativo puede producir ErrorRecord.
    # Capturarlo no debe impedir leer y comprobar el codigo real del proceso.
    $ErrorActionPreference = 'Continue'
    # El proceso nativo actualiza la variable global, no una copia local.
    $global:LASTEXITCODE = $null
    $output = & $executable @Arguments 2>&1
    $exitCode = $global:LASTEXITCODE
    $detail = ($output | Out-String).Trim()
    Write-AIOLangLog -Level INFO -Message "Idiomas: $Name; codigo=$exitCode; $detail"
    if ($null -eq $exitCode -or $exitCode -ne 0) { throw (Get-AIOString 'errors.e286' -FormatArgs @($Name, ${exitCode}, $detail)) }
}

function Set-AIOLangCopyFileAttributes {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Path,
        [Parameter(Mandatory = $true)] [System.IO.FileAttributes]$Attributes
    )

    # File.SetAttributes solo admite estos atributos basicos. SparseFile,
    # Compressed, Encrypted, Directory y ReparsePoint requieren otras APIs
    # o describen el almacenamiento/tipo del archivo. No se restauran aqui.
    # Al sobrescribir un archivo disperso de un WIM, SparseFile puede cambiar
    # sin alterar los bytes; su integridad se verifica por SHA-256 en la copia.
    $settableMask = [System.IO.FileAttributes]::ReadOnly -bor
        [System.IO.FileAttributes]::Hidden -bor
        [System.IO.FileAttributes]::System -bor
        [System.IO.FileAttributes]::Archive -bor
        [System.IO.FileAttributes]::Temporary -bor
        [System.IO.FileAttributes]::Offline -bor
        [System.IO.FileAttributes]::NotContentIndexed
    $requested = [System.IO.FileAttributes]([int]$Attributes -band [int]$settableMask)
    $current = [System.IO.File]::GetAttributes($Path)
    if (([int]$current -band [int]$settableMask) -eq [int]$requested) { return }

    # Normal es el valor para quitar todos los atributos editables; no se
    # combina con otros bits ni se compara como un indicador independiente.
    $toSet = if ([int]$requested -eq 0) { [System.IO.FileAttributes]::Normal } else { $requested }
    [System.IO.File]::SetAttributes($Path, $toSet)
    $observed = [System.IO.File]::GetAttributes($Path)
    if (([int]$observed -band [int]$settableMask) -ne [int]$requested) {
        throw (Get-AIOString 'errors.e467' -FormatArgs @($requested, $Path, $observed))
    }
}

function Test-AIOLangSddlEquivalent {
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

function Restore-AIOLangCopyFileSecurity {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Path,
        [Parameter(Mandatory = $true)] [object]$Original
    )

    $failures = New-Object System.Collections.Generic.List[string]
    # Devolver el propietario mientras el permiso temporal aun permite WRITE_DAC.
    # El SID permite restaurarlo sin depender del idioma del sistema.
    try {
        $current = Get-Acl -LiteralPath $Path -ErrorAction Stop
        if ($current.GetOwner([System.Security.Principal.SecurityIdentifier]).Value -ne $Original.OwnerSid) {
            Invoke-AIOLangFileSecurityCommand -Name 'icacls.exe' -Arguments @($Path, '/setowner', ('*' + $Original.OwnerSid), '/Q')
        }
    }
    catch { [void]$failures.Add("Propietario: $($_.Exception.Message)") }
    # Restaurar solo la DACL; no cambiar grupo ni auditoria, ni inventar un
    # propietario TrustedInstaller como alternativa a la identidad original.
    try {
        $current = Get-Acl -LiteralPath $Path -ErrorAction Stop
        $currentAccessSddl = $current.GetSecurityDescriptorSddlForm([System.Security.AccessControl.AccessControlSections]::Access)
        if (-not (Test-AIOLangSddlEquivalent -Current $currentAccessSddl -Expected $Original.AccessSddl)) {
            $restoreAcl = New-Object System.Security.AccessControl.FileSecurity
            $restoreAcl.SetSecurityDescriptorSddlForm($Original.Sddl, [System.Security.AccessControl.AccessControlSections]::Access)
            Set-Acl -LiteralPath $Path -AclObject $restoreAcl -ErrorAction Stop
        }
    }
    catch { [void]$failures.Add("DACL: $($_.Exception.Message)") }
    try {
        $restored = Get-AIOLangFileAccessSnapshot -Path $Path
        if ($restored.OwnerSid -ne $Original.OwnerSid -or -not (Test-AIOLangSddlEquivalent -Current $restored.Sddl -Expected $Original.Sddl)) {
            throw (Get-AIOString 'errors.e308')
        }
    }
    catch { [void]$failures.Add($_.Exception.Message) }
    if ($failures.Count -gt 0) { throw (Get-AIOString 'errors.e508' -FormatArgs @(${Path}, ($failures -join ' | '))) }
}

function Copy-AIOLangProtectedFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Source,
        [Parameter(Mandatory = $true)] [string]$Destination
    )

    $original = $null
    $securityTouched = $false
    $attributesTouched = $false
    $copyError = $null
    try {
        if (-not (Test-Path -LiteralPath $Source -PathType Leaf -ErrorAction Stop)) { throw (Get-AIOString 'errors.e391' -FormatArgs @($Source)) }
        if (Test-Path -LiteralPath $Destination -PathType Container -ErrorAction Stop) { throw (Get-AIOString 'errors.e108' -FormatArgs @($Destination)) }
        $hadDestination = Test-Path -LiteralPath $Destination -PathType Leaf -ErrorAction Stop
        if ($hadDestination) {
            $original = Get-AIOLangFileAccessSnapshot -Path $Destination
            if ($null -eq $original.AttributesValue) { throw (Get-AIOString 'errors.e471' -FormatArgs @($Destination)) }
            if (($original.AttributesValue -band [int][System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                Assert-AIOLangFileReparsePolicy -Path $Destination -Snapshot $original
            }
            $mask = [System.IO.FileAttributes]::ReadOnly -bor [System.IO.FileAttributes]::System -bor [System.IO.FileAttributes]::Hidden
            $writableAttributes = [System.IO.FileAttributes]($original.AttributesValue -band (-bnot [int]$mask))
        }

        try {
            try {
                if ($hadDestination) {
                    $attributesTouched = $true
                    Set-AIOLangCopyFileAttributes -Path $Destination -Attributes $writableAttributes
                }
                Copy-Item -LiteralPath $Source -Destination $Destination -Force -ErrorAction Stop
            }
            catch {
                $accessDenied = $false
                $exception = $_.Exception
                while ($null -ne $exception) {
                    if ($exception -is [System.UnauthorizedAccessException] -or (($exception.HResult -band 0xFFFF) -eq 5)) { $accessDenied = $true; break }
                    $exception = $exception.InnerException
                }
                if (-not $hadDestination -or -not $accessDenied) { throw }
                Write-AIOLangFileCopyDiagnostic -Source $Source -Destination $Destination -Phase 'BeforePermissionRetry' -Message $_.Exception.Message -OriginalDestination $original

                if (-not $original.Sddl -or -not $original.OwnerSid -or -not $original.AccessSddl) {
                    throw (Get-AIOString 'errors.e524' -FormatArgs @($Destination, ($original.Errors -join ' | ')))
                }
                $securityTouched = $true
                Invoke-AIOLangFileSecurityCommand -Name 'takeown.exe' -Arguments @('/F', $Destination, '/A')
                Invoke-AIOLangFileSecurityCommand -Name 'icacls.exe' -Arguments @($Destination, '/grant', '*S-1-5-32-544:F', '/Q')
                Set-AIOLangCopyFileAttributes -Path $Destination -Attributes $writableAttributes
                Copy-Item -LiteralPath $Source -Destination $Destination -Force -ErrorAction Stop
                Write-AIOLangLog -Level INFO -Message "Idiomas: copia recuperada tras ajustar permisos de '$Destination'."
            }
            $sourceHash = (Get-FileHash -LiteralPath $Source -Algorithm SHA256 -ErrorAction Stop).Hash
            $destinationHash = (Get-FileHash -LiteralPath $Destination -Algorithm SHA256 -ErrorAction Stop).Hash
            if ($sourceHash -ne $destinationHash) { throw (Get-AIOString 'errors.e609' -FormatArgs @($Destination)) }
        }
        catch {
            $copyError = $_
            Write-AIOLangFileCopyDiagnostic -Source $Source -Destination $Destination -Phase 'CopyFailed' -Message $_.Exception.Message -OriginalDestination $original
            throw
        }
        finally {
            $restoreErrors = New-Object System.Collections.Generic.List[string]
            # Atributos primero: todavia contamos con el permiso temporal.
            if ($attributesTouched) {
                try { Set-AIOLangCopyFileAttributes -Path $Destination -Attributes ([System.IO.FileAttributes]$original.AttributesValue) }
                catch { [void]$restoreErrors.Add("Atributos: $($_.Exception.Message)") }
            }
            if ($securityTouched) {
                try { Restore-AIOLangCopyFileSecurity -Path $Destination -Original $original }
                catch { [void]$restoreErrors.Add($_.Exception.Message) }
            }
            if ($restoreErrors.Count -gt 0) {
                $copyDetail = if ($copyError) { " Error de copia: $($copyError.Exception.Message)." } else { '' }
                # Una restauracion fallida impide commit aunque la copia funciono.
                throw (Get-AIOString 'errors.e285' -FormatArgs @(${Destination}, ($restoreErrors -join ' | '), $copyDetail))
            }
        }
    }
    catch {
        Write-AIOLangFileCopyDiagnostic -Source $Source -Destination $Destination -Phase 'FinalFailure' -Message $_.Exception.Message -OriginalDestination $original
        throw
    }
}

function Copy-AIOLangFileWithRetry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Source,
        [Parameter(Mandatory = $true)] [string]$Destination,
        [ValidateRange(1, 20)] [int]$Retries = 8
    )

    for ($attempt = 1; $attempt -le $Retries; $attempt++) {
        try {
            Copy-AIOLangProtectedFile -Source $Source -Destination $Destination
            return
        }
        catch {
            # Solo repetir bloqueos transitorios; un error de permisos o de
            # restauracion de seguridad debe detener el commit de la imagen.
            $transient = $false
            $exception = $_.Exception
            while ($null -ne $exception) {
                if (($exception.HResult -band 0xFFFF) -in @(32, 33)) { $transient = $true; break }
                $exception = $exception.InnerException
            }
            if (-not $transient -or $attempt -eq $Retries) { throw }
            Start-Sleep -Milliseconds (250 * $attempt)
        }
    }
}

function Update-AIOLangInstallWim {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$InstallWim,
        [Parameter(Mandatory = $true)] [object[]]$Images,
        [Parameter(Mandatory = $true)] [int[]]$Indexes,
        [Parameter(Mandatory = $true)] [object[]]$Inventory,
        [Parameter(Mandatory = $true)] [object[]]$Payloads,
        [Parameter(Mandatory = $true)] [string[]]$Locales,
        [Parameter(Mandatory = $true)] [string]$DefaultLocale,
        [Parameter(Mandatory = $true)] [string]$MediaRoot,
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [string]$WinREMountPath,
        [Parameter(Mandatory = $true)] [string]$ScratchPath,
        [Parameter(Mandatory = $true)] [string]$WinRECacheRoot,
        [Parameter(Mandatory = $true)] [string]$EastAsianFontCacheRoot,
        [switch]$IntegrateFod,
        [switch]$UpdateWinRE,
        [switch]$Cleanup,
        [switch]$ResetBase,
        [switch]$OptimizeWims,
        [switch]$UpdateBootWim,
        [bool]$NeedEastAsianFonts = $true
    )

    $winreCache = @{}
    $selectedImages = @($Images | Where-Object { [int]$_.ImageIndex -in $Indexes } | Sort-Object ImageIndex)
    $lastPositionByArchBuild = @{}
    for ($i = 0; $i -lt $selectedImages.Count; $i++) {
        $archBuildKey = "{0}|{1}" -f $selectedImages[$i].Architecture, ([int]$selectedImages[$i].Build)
        $lastPositionByArchBuild[$archBuildKey] = $i
    }
    for ($position = 0; $position -lt $selectedImages.Count; $position++) {
        $image = $selectedImages[$position]
        $index = [int]$image.ImageIndex
        $script:AIOLangCurrentPhase = Get-AIOString 'lenguajes.phase_install_idx' $index
        Mount-AIOLangImage -ImagePath $InstallWim -Index $index -MountPath $MountPath -ScratchPath $ScratchPath -Context (Get-AIOString 'lenguajes.ctx_install_mount' $index $Images.Count)
        $committed = $false
        try {
            $languagePackages = @(Get-AIOLangPackagesForImage -Inventory $Inventory -Image $image -Locales $Locales -Category 'LanguagePack')
            Add-AIOLangLanguagePacks -MountPath $MountPath -Packages $languagePackages -Payloads $Payloads -ContextPrefix "install.wim #$index"

            $fodPackages = @()
            $appliedFod = @()
            if ($IntegrateFod) {
                $fodPackages = @(Get-AIOLangPackagesForImage -Inventory $Inventory -Image $image -Locales $Locales -Category 'LanguageFOD')
                if ($fodPackages.Count -gt 0) {
                    $appliedFod = @(Add-AIOLangFeaturePackages -MountPath $MountPath -Packages $fodPackages -ContextPrefix "FOD #$index")
                }
                else {
                    Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.no_compat_fod') -ForegroundColor DarkYellow
                }
            }

            $expectedPackages = @($languagePackages) + @($appliedFod)
            [void](Assert-AIOLangInstalledPackages -MountPath $MountPath -Packages $expectedPackages -Context (Get-AIOString 'lenguajes.ctx_install_verify_pkgs' $index))

            # En modo sin localizacion WinPE completa, se conservan las fuentes de
            # Asia oriental desde install.wim. Se capturan por cada combinacion
            # arquitectura/build seleccionada (en el ultimo indice de cada una),
            # despues de integrar LP/FOD, para reutilizarlas en boot.wim.
            $archBuildKey = "{0}|{1}" -f $image.Architecture, ([int]$image.Build)
            if ($UpdateBootWim -and $NeedEastAsianFonts -and $position -eq $lastPositionByArchBuild[$archBuildKey]) {
                [void](Save-AIOLangEastAsianFontPayload -MountPath $MountPath -Payloads $Payloads -Architecture $image.Architecture -Locales $Locales -CacheRoot $EastAsianFontCacheRoot -Build ([int]$image.Build))
            }

            $distribution = if ($position -eq ($selectedImages.Count - 1)) { $MediaRoot } else { $null }
            Set-AIOLangInternationalSettings -MountPath $MountPath -DefaultLocale $DefaultLocale -ContextPrefix (Get-AIOString 'lenguajes.ctx_install_intl' $index) -DistributionPath $distribution

            $winreSource = Join-Path $MountPath 'Windows\System32\Recovery\winre.wim'
            if ($UpdateWinRE -and (Test-Path -LiteralPath $winreSource -PathType Leaf)) {
                $hash = (Get-FileHash -LiteralPath $winreSource -Algorithm SHA256 -ErrorAction Stop).Hash
                $hashToken = ($hash -replace '[^A-Za-z0-9]', '')
                if ([string]::IsNullOrWhiteSpace($hashToken)) { $hashToken = [guid]::NewGuid().ToString('N') }
                $cacheKey = "$($image.Architecture)_$hash"
                if (-not $winreCache.ContainsKey($cacheKey)) {
                    $winreWork = Join-Path $WinRECacheRoot ("winre_{0}_{1}.wim" -f $image.Architecture, $hashToken)
                    Copy-AIOLangFileWithRetry -Source $winreSource -Destination $winreWork
                    Update-AIOLangWinREImage -WinREPath $winreWork -Architecture $image.Architecture -Build $image.Build -Inventory $Inventory -Locales $Locales -DefaultLocale $DefaultLocale -MountPath $WinREMountPath -ScratchPath $ScratchPath -Cleanup:$Cleanup -ResetBase:$ResetBase -OptimizeWims:$OptimizeWims
                    $winreCache[$cacheKey] = $winreWork
                }
                Copy-AIOLangFileWithRetry -Source $winreCache[$cacheKey] -Destination $winreSource
                Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context (Get-AIOString 'lenguajes.op_ctx_reinject_winre') -State 'Success' -Details @{ Index = $index; CacheKey = $cacheKey }
            }
            elseif ($UpdateWinRE) {
                Write-Host (Get-AIOString 'lenguajes.no_winre_in_idx') -ForegroundColor DarkYellow
            }

            if ($Cleanup) { Invoke-AIOLangComponentCleanup -MountPath $MountPath -Context (Get-AIOString 'lenguajes.ctx_install_cleanup' $index) -ResetBase:$ResetBase }
            [void](Dismount-AIOLangImage -MountPath $MountPath -Mode Commit -Context (Get-AIOString 'lenguajes.ctx_install_commit' $index))
            $committed = $true
        }
        finally {
            if (-not $committed -and $MountPath -in $script:AIOLangMountedPaths) {
                [void](Dismount-AIOLangImage -MountPath $MountPath -Mode Discard -Context (Get-AIOString 'lenguajes.ctx_install_abort' $index) -NoThrow)
            }
        }
    }
}

function Get-AIOLangBootImageMetadata {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [string]$BootWim)
    $images = @(Get-AIOLangImageMetadata -ImagePath $BootWim)
    foreach ($image in $images) {
        $image.InstallationType = 'WinPE'; $image.EditionId = 'WinPE'; $image.ProductFamily = 'WinPE'
    }
    return [object[]]$images
}

function Get-AIOLangPayloadFileIndex {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [object]$Payload)

    if ($Payload.PSObject.Properties['FileIndex'] -and $null -ne $Payload.FileIndex) {
        return $Payload.FileIndex
    }

    $root = [string]$Payload.ExtractRoot
    if ([string]::IsNullOrWhiteSpace($root) -or -not (Test-Path -LiteralPath $root -PathType Container)) {
        throw (Get-AIOString 'errors.e390' -FormatArgs @(($Payload.Locale), $root))
    }

    $builders = @{}
    foreach ($file in [System.IO.Directory]::EnumerateFiles($root, '*', [System.IO.SearchOption]::AllDirectories)) {
        $key = [System.IO.Path]::GetFileName($file).ToLowerInvariant()
        if (-not $builders.ContainsKey($key)) {
            $builders[$key] = New-Object System.Collections.Generic.List[string]
        }
        [void]$builders[$key].Add($file)
    }

    $index = @{}
    foreach ($key in @($builders.Keys)) {
        $index[$key] = [string[]]@($builders[$key].ToArray() | Sort-Object)
    }

    $Payload | Add-Member -MemberType NoteProperty -Name FileIndex -Value $index -Force
    return $index
}

function Get-AIOLangPreferredPayloadFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [object]$Payload,
        [Parameter(Mandatory = $true)] [string]$FileName,
        [Parameter(Mandatory = $true)] [string]$Locale,
        [switch]$Server,
        [switch]$AzureStackHci
    )

    $index = Get-AIOLangPayloadFileIndex -Payload $Payload
    $key = $FileName.ToLowerInvariant()
    if (-not $index.ContainsKey($key)) { return $null }

    $localeLower = $Locale.ToLowerInvariant()
    $ranked = New-Object System.Collections.Generic.List[object]
    foreach ($candidate in @($index[$key])) {
        $normalized = ([string]$candidate).Replace('/', '\').ToLowerInvariant()
        $directory = [System.IO.Path]::GetDirectoryName($normalized)
        $score = 100

        if ($AzureStackHci -and $normalized -match ('\\setup\\sources\\' + [regex]::Escape($localeLower) + '\\asz\\')) { $score = 0 }
        elseif ($Server -and $normalized -match ('\\setup\\sources\\' + [regex]::Escape($localeLower) + '\\svr\\')) { $score = 0 }
        elseif (-not $Server -and -not $AzureStackHci -and $normalized -match ('\\setup\\sources\\' + [regex]::Escape($localeLower) + '\\cli\\')) { $score = 0 }
        elseif ($directory -and $directory.EndsWith("\setup\sources\$localeLower")) { $score = 5 }
        elseif ($normalized -match ('\\setup\\sources\\' + [regex]::Escape($localeLower) + '\\cli\\')) { $score = 8 }
        elseif ($normalized -match ('\\setup\\sources\\' + [regex]::Escape($localeLower) + '\\')) { $score = 15 }
        elseif ($normalized -match '\\setup\\sources\\') { $score = 30 }
        elseif ($normalized -match ('\\' + [regex]::Escape($localeLower) + '\\')) { $score = 50 }

        [void]$ranked.Add([pscustomobject]@{ Score = $score; Path = [string]$candidate })
    }

    $selected = @($ranked.ToArray() | Sort-Object Score, Path | Select-Object -First 1)
    if ($selected.Count -eq 0) { return $null }
    return [string]$selected[0].Path
}

function Get-AIOLangLangIniLocalesFromPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$Path,
        [int[]]$AllowedValues = @(3)
    )

    $locales = New-Object System.Collections.Generic.List[string]
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return [string[]]@() }

    $inAvailableUiSection = $false
    foreach ($rawLine in Get-Content -LiteralPath $Path -ErrorAction Stop) {
        $line = ([string]$rawLine).Trim()
        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith(';') -or $line.StartsWith('#')) { continue }
        if ($line -match '^\[(.+?)\]$') {
            $sectionName = $matches[1].Trim()
            $inAvailableUiSection = ($sectionName -ieq 'Available UI Languages')
            continue
        }
        if (-not $inAvailableUiSection) { continue }
        if ($line -match '^(?i)([a-z]{2,3}(?:-[a-z]{4})?-(?:[a-z]{2}|\d{3})(?:-[a-z0-9]{5,8})?)\s*=\s*(\d+)\s*$') {
            $value = [int]$matches[2]
            if (@($AllowedValues).Count -gt 0 -and $value -notin $AllowedValues) { continue }
            $locale = Normalize-AIOLangLocale -Locale $matches[1]
            if ($locale -and $locale -notin $locales) { [void]$locales.Add($locale) }
        }
    }
    return [string[]]$locales.ToArray()
}

function Copy-AIOLangMediaLangIniToBootImage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MediaRoot,
        [Parameter(Mandatory = $true)] [string]$MountPath
    )

    $source = Join-Path $MediaRoot 'sources\lang.ini'
    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
        throw (Get-AIOString 'errors.e384' -FormatArgs @($source))
    }
    $destinationDirectory = Join-Path $MountPath 'sources'
    Initialize-AIOLangDirectory -Path $destinationDirectory
    Copy-AIOLangFileWithRetry -Source $source -Destination (Join-Path $destinationDirectory 'lang.ini')
    Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context (Get-AIOString 'lenguajes.op_ctx_copy_langini') -State 'Success' -Details @{ Source = $source }
}

function Get-AIOLangIntlLocalesFromMount {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [string]$Context
    )

    $result = Invoke-AIOLangDism -Arguments @("/Image:$MountPath", '/Get-Intl') -Context $Context -Quiet
    $locales = New-Object System.Collections.Generic.List[string]
    # Invoke-AIOLangDism fuerza /English; aceptar exclusivamente las entradas
    # de idiomas instalados, nunca System locale, teclado o idioma de reserva.
    foreach ($line in @($result.Output)) {
        if ([string]$line -match '^\s*Installed language\(s\)\s*:\s*(\S+)\s*$') {
            $locale = Normalize-AIOLangLocale -Locale $matches[1]
            if ($locale -and $locale -notin $locales) { [void]$locales.Add($locale) }
        }
    }
    return [string[]]$locales.ToArray()
}

function Assert-AIOLangMountedWinPELocalization {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [string[]]$Locales,
        [Parameter(Mandatory = $true)] [string]$Context,
        [switch]$SetupImage,
        [switch]$AllowSetupResourcesOnly
    )

    $intlLocales = @(Get-AIOLangIntlLocalesFromMount -MountPath $MountPath -Context "$Context - Get-Intl")
    $missingIntl = @($Locales | Where-Object { $_ -notin $intlLocales })
    $resourcesOnly = [bool]($missingIntl.Count -gt 0 -and $SetupImage -and $AllowSetupResourcesOnly)
    if ($missingIntl.Count -gt 0 -and -not $resourcesOnly) {
        throw (Get-AIOString 'errors.e649' -FormatArgs @(${Context}, ($missingIntl -join ', ')))
    }

    $langIniLocales = @()
    $resourceChecks = New-Object System.Collections.Generic.List[object]
    if ($SetupImage) {
        $langIni = Join-Path $MountPath 'sources\lang.ini'
        $langIniLocales = @(Get-AIOLangLangIniLocalesFromPath -Path $langIni)
        $missingLangIni = @($Locales | Where-Object { $_ -notin $langIniLocales })
        if ($missingLangIni.Count -gt 0) {
            throw (Get-AIOString 'errors.e655' -FormatArgs @(${Context}, ($missingLangIni -join ', ')))
        }

        $coreNames = [string[]]$script:AIOLangPolicy.SetupCoreMui
        foreach ($locale in $Locales) {
            $localeRoot = Join-Path $MountPath "sources\$locale"
            $muiFiles = if (Test-Path -LiteralPath $localeRoot -PathType Container) {
                @(Get-ChildItem -LiteralPath $localeRoot -File -Filter '*.mui' -ErrorAction SilentlyContinue)
            }
            else { @() }
            $coreFound = @($coreNames | Where-Object { Test-Path -LiteralPath (Join-Path $localeRoot $_) -PathType Leaf })
            if ($muiFiles.Count -eq 0 -or $coreFound.Count -eq 0) {
                throw (Get-AIOString 'errors.e652' -FormatArgs @(${Context}, $locale, $localeRoot))
            }
            [void]$resourceChecks.Add([pscustomobject]@{
                Locale = $locale
                MuiCount = $muiFiles.Count
                CoreFiles = [string[]]$coreFound
            })
        }
    }

    $mode = if ($resourcesOnly) { 'SetupResourcesOnly' } else { 'FullWinPE' }
    $verification = [pscustomobject]@{
        Context = $Context
        Mode = $mode
        SetupImage = [bool]$SetupImage
        IntlLocales = [string[]]$intlLocales
        MissingIntlLocales = [string[]]$missingIntl
        LangIniLocales = [string[]]$langIniLocales
        ResourceChecks = [object[]]$resourceChecks.ToArray()
        Complete = $true
    }
    $state = if ($resourcesOnly) { 'VerifiedSetupResourcesOnly' } else { 'Verified' }
    Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context $Context -State $state -Details $verification
    if ($resourcesOnly) {
        Write-AIOLangLog -Level WARN -Message "${Context}: selector de Setup habilitado por lang.ini/MUI; WinPE no contiene todos los paquetes de idioma compatibles."
    }
    return $verification
}

function Get-AIOLangSetupBootImageIndex {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)] [object[]]$Images)

    $normalized = @($Images | Where-Object { $null -ne $_ } | Sort-Object ImageIndex)
    if ($normalized.Count -eq 0) { return 0 }

    $named = @($normalized | Where-Object {
        ([string]$_.ImageName -match '(?i)\bsetup\b') -or
        ([string]$_.ImageDescription -match '(?i)\bsetup\b')
    } | Select-Object -First 1)
    if ($named.Count -gt 0) { return [int]$named[0].ImageIndex }

    # Los medios cliente de Microsoft usan normalmente el indice 2 para Windows Setup.
    # Se conserva como fallback solo cuando los metadatos no identifican el rol.
    $indexTwo = @($normalized | Where-Object { [int]$_.ImageIndex -eq 2 } | Select-Object -First 1)
    if ($indexTwo.Count -gt 0) { return 2 }

    return [int](@($normalized | Sort-Object ImageIndex -Descending | Select-Object -First 1)[0].ImageIndex)
}

function Get-AIOLangMountedBootImageRole {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [object]$Image,
        [Parameter(Mandatory = $true)] [int]$FallbackSetupIndex
    )

    $reasons = New-Object System.Collections.Generic.List[string]
    $nameText = ('{0} {1}' -f [string]$Image.ImageName, [string]$Image.ImageDescription)
    if ($nameText -match '(?i)\bsetup\b') { [void]$reasons.Add('MetadataSetup') }

    $packagesRoot = Join-Path $MountPath 'Windows\Servicing\Packages'
    if (Test-Path -LiteralPath $packagesRoot -PathType Container) {
        foreach ($mum in [System.IO.Directory]::EnumerateFiles($packagesRoot, '*.mum', [System.IO.SearchOption]::TopDirectoryOnly)) {
            $name = [System.IO.Path]::GetFileName($mum)
            # Incluye WinPE-Setup-Package, WinPE-Setup-Client-Package,
            # WinPE-Setup-Server-Package y WinPE-Setup-ASZ-Package.
            if ($name -match '(?i)WinPE-Setup(?:-[A-Za-z0-9]+)*-Package') {
                [void]$reasons.Add('WinPESetupPackage')
                break
            }
        }
    }

    if (Test-Path -LiteralPath (Join-Path $MountPath 'sources\setup.exe') -PathType Leaf) {
        [void]$reasons.Add('SourcesSetupExe')
    }

    $winpeshl = Join-Path $MountPath 'Windows\System32\winpeshl.ini'
    if (Test-Path -LiteralPath $winpeshl -PathType Leaf) {
        try {
            $winpeshlText = Get-Content -LiteralPath $winpeshl -Raw -ErrorAction Stop
            if ($winpeshlText -match '(?i)(?:\\|/)sources(?:\\|/)setup\.exe|\bsetup\.exe\b') {
                [void]$reasons.Add('WinPEShellSetup')
            }
        }
        catch {
            Write-AIOLangLog -Level WARN -Message "No se pudo leer '$winpeshl' para identificar el rol de boot.wim: $($_.Exception.Message)"
        }
    }

    if ($FallbackSetupIndex -gt 0 -and $reasons.Count -eq 0 -and [int]$Image.ImageIndex -eq $FallbackSetupIndex) {
        [void]$reasons.Add('FallbackSetupIndex')
    }

    return [pscustomobject]@{
        IsSetup = [bool]($reasons.Count -gt 0)
        Reasons = [string[]]$reasons.ToArray()
        FallbackSetupIndex = $FallbackSetupIndex
    }
}

function Test-AIOLangBootWimLocalization {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$BootWim,
        [Parameter(Mandatory = $true)] [string[]]$Locales,
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [string]$ScratchPath,
        [object[]]$UpdateResults,
        [switch]$AllowSetupResourcesOnly
    )

    $images = @(Get-AIOLangBootImageMetadata -BootWim $BootWim)
    $fallbackSetupIndex = Get-AIOLangSetupBootImageIndex -Images $images
    $results = New-Object System.Collections.Generic.List[object]
    $updatesByIndex = @{}
    foreach ($update in @($UpdateResults | Where-Object { $null -ne $_ })) {
        $updatesByIndex[[int]$update.Index] = $update
    }
    $hasUpdatePlan = [bool]($updatesByIndex.Count -gt 0)
    $foundConfirmedSetupIndex = $false

    foreach ($image in $images) {
        $index = [int]$image.ImageIndex
        $plannedUpdate = if ($updatesByIndex.ContainsKey($index)) { $updatesByIndex[$index] } else { $null }

        # La verificacion final debe reflejar el plan real. Los indices omitidos
        # deliberadamente no tienen que contener los idiomas nuevos.
        if ($hasUpdatePlan -and ($null -eq $plannedUpdate -or [string]$plannedUpdate.Mode -eq 'NotModified')) {
            [void]$results.Add([pscustomobject]@{
                Context = (Get-AIOString 'lenguajes.ctx_boot_final_verify' $index)
                Index = $index
                Mode = 'NotModified'
                SetupImage = [bool]($plannedUpdate -and $plannedUpdate.SetupImage)
                Complete = $true
            })
            Write-AIOLangLog -Level INFO -Message "Verificacion final boot.wim indice ${index}: omitida porque el indice no fue modificado."
            continue
        }

        Mount-AIOLangImage -ImagePath $BootWim -Index $index -MountPath $MountPath -ScratchPath $ScratchPath -Context (Get-AIOString 'lenguajes.ctx_boot_verify_loc' $index) -ReadOnly
        $mounted = $true
        try {
            $effectiveFallback = if ($foundConfirmedSetupIndex) { 0 } else { $fallbackSetupIndex }
            $role = Get-AIOLangMountedBootImageRole -MountPath $MountPath -Image $image -FallbackSetupIndex $effectiveFallback
            if ($role.IsSetup -and ('FallbackSetupIndex' -notin @($role.Reasons))) {
                $foundConfirmedSetupIndex = $true
            }
            $isSetup = if ($plannedUpdate -and $plannedUpdate.PSObject.Properties['SetupImage']) { [bool]$plannedUpdate.SetupImage } else { [bool]$role.IsSetup }

            if ($plannedUpdate -and [string]$plannedUpdate.Mode -eq 'FontSupportOnly') {
                $fontResult = Assert-AIOLangEastAsianFontSupport -MountPath $MountPath -ExpectedFontFiles @($plannedUpdate.EastAsianFontFiles) -Locales @($plannedUpdate.EastAsianLocales) -Context (Get-AIOString 'lenguajes.ctx_boot_final_ea' $index) -Mode 'FontSupportOnly'
                $fontResult | Add-Member -MemberType NoteProperty -Name Index -Value $index -Force
                [void]$results.Add($fontResult)
                [void](Dismount-AIOLangImage -MountPath $MountPath -Mode Discard -Context (Get-AIOString 'lenguajes.ctx_boot_close_ea' $index))
                $mounted = $false
                continue
            }

            $allowResourcesOnlyForIndex = [bool](
                ($plannedUpdate -and [string]$plannedUpdate.Mode -eq 'SetupResourcesOnly') -or
                ($AllowSetupResourcesOnly -and $isSetup)
            )
            Write-AIOLangLog -Level INFO -Message ("boot.wim indice {0}: rol Setup={1}; deteccion={2}." -f $index, $isSetup, (@($role.Reasons) -join ','))

            $result = Assert-AIOLangMountedWinPELocalization -MountPath $MountPath -Locales $Locales -Context (Get-AIOString 'lenguajes.ctx_boot_final_verify' $index) -SetupImage:$isSetup -AllowSetupResourcesOnly:$allowResourcesOnlyForIndex
            if ($plannedUpdate -and [string]$plannedUpdate.Mode -eq 'SetupResourcesOnly') { $result | Add-Member -MemberType NoteProperty -Name Mode -Value 'SetupResourcesOnly' -Force }
            if ($plannedUpdate -and @($plannedUpdate.EastAsianFontFiles).Count -gt 0) {
                $fontVerification = Assert-AIOLangEastAsianFontSupport -MountPath $MountPath -ExpectedFontFiles @($plannedUpdate.EastAsianFontFiles) -Locales @($plannedUpdate.EastAsianLocales) -Context (Get-AIOString 'lenguajes.ctx_boot_final_ea' $index) -Mode ([string]$plannedUpdate.Mode)
                $result | Add-Member -MemberType NoteProperty -Name EastAsianFontVerification -Value $fontVerification -Force
            }
            $result | Add-Member -MemberType NoteProperty -Name Index -Value $index -Force
            [void]$results.Add($result)
            [void](Dismount-AIOLangImage -MountPath $MountPath -Mode Discard -Context (Get-AIOString 'lenguajes.ctx_boot_verify_close' $index))
            $mounted = $false
        }
        finally {
            if ($mounted -and $MountPath -in $script:AIOLangMountedPaths) {
                [void](Dismount-AIOLangImage -MountPath $MountPath -Mode Discard -Context (Get-AIOString 'lenguajes.ctx_boot_verify_abort' $index) -NoThrow)
            }
        }
    }
    return [object[]]$results.ToArray()
}

function Merge-AIOLangPayloadIntoBootImage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [object[]]$Payloads,
        [Parameter(Mandatory = $true)] [string]$Architecture,
        [Parameter(Mandatory = $true)] [string[]]$Locales,
        [int]$Build = 0,
        [AllowNull()] [AllowEmptyCollection()] [int[]]$ServicingBuilds = @(),
        [switch]$SetupImage,
        [switch]$Server,
        [switch]$AzureStackHci
    )

    if (-not $SetupImage) {
        return [pscustomobject]@{ Copied = 0; Locales = [string[]]@(); SetupImage = $false }
    }

    $bootMuiNames = [string[]]$script:AIOLangPolicy.SetupLocalizedFiles
    $rtfNames = [string[]]$script:AIOLangPolicy.SetupLocalizedRtf
    $coreNames = [string[]]$script:AIOLangPolicy.SetupCoreMui
    $copied = 0
    $processedLocales = New-Object System.Collections.Generic.List[string]

    $archPayloads = @($Payloads | Where-Object { $_.Architecture -eq $Architecture -and $_.Locale -in $Locales })
    $selectedPayloads = New-Object System.Collections.Generic.List[object]
    foreach ($locale in @($Locales | Select-Object -Unique)) {
        $localePayloads = @($archPayloads | Where-Object { $_.Locale -eq $locale })
        if ($localePayloads.Count -eq 0) { continue }
        $chosen = if ($Build -gt 0) {
            $compat = @($localePayloads | Where-Object {
                $null -ne $_.Build -and (Test-AIOLangBuildCompatibility -TargetBuild $Build -PackageBuild $_.Build -ServicingBuilds $ServicingBuilds)
            } | Sort-Object @{ Expression = { if ([int]$_.Build -eq $Build) { 0 } else { 1 } } }, @{ Expression = { [int]$_.Build }; Descending = $true }, @{ Expression = { if ($_.Package -and $_.Package.Version) { $_.Package.Version } else { [version]'0.0.0.0' } }; Descending = $true } | Select-Object -First 1)
            if ($compat.Count -gt 0) { $compat[0] } else { $localePayloads[0] }
        }
        else {
            $localePayloads[0]
        }
        if ($chosen) { [void]$selectedPayloads.Add($chosen) }
    }

    foreach ($payload in $selectedPayloads) {
        $localeDestination = Join-Path $MountPath ("sources\$($payload.Locale)")
        Initialize-AIOLangDirectory -Path $localeDestination
        $coreCopied = New-Object System.Collections.Generic.List[string]

        foreach ($name in $bootMuiNames) {
            $source = Get-AIOLangPreferredPayloadFile -Payload $payload -FileName $name -Locale $payload.Locale -Server:$Server -AzureStackHci:$AzureStackHci
            if (-not $source) { continue }
            $destination = Join-Path $localeDestination $name
            Copy-AIOLangFileWithRetry -Source $source -Destination $destination
            $copied++
            if ($name -in $coreNames) { [void]$coreCopied.Add($name) }
        }

        foreach ($name in $rtfNames) {
            $source = Get-AIOLangPreferredPayloadFile -Payload $payload -FileName $name -Locale $payload.Locale -Server:$Server -AzureStackHci:$AzureStackHci
            if (-not $source) { continue }
            Copy-AIOLangFileWithRetry -Source $source -Destination (Join-Path $localeDestination $name)
            $copied++
            if ($name -eq 'vofflps.rtf') {
                Copy-AIOLangFileWithRetry -Source $source -Destination (Join-Path $localeDestination 'privacy.rtf')
                $copied++
            }
        }

        if ($coreCopied.Count -eq 0) {
            throw (Get-AIOString 'errors.e181' -FormatArgs @(($payload.Locale), $Architecture))
        }
        if ($payload.Locale -notin $processedLocales) { [void]$processedLocales.Add($payload.Locale) }
    }

    $result = [pscustomobject]@{
        Copied = $copied
        Locales = [string[]]$processedLocales.ToArray()
        SetupImage = $true
    }
    Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context (Get-AIOString 'lenguajes.op_ctx_copy_setup_mui') -State 'Success' -Details $result
    Write-AIOLangLog -Level INFO -Message "Recursos MUI de Setup integrados en boot.wim: $copied archivo(s), idiomas: $($processedLocales -join ', ')."
    return $result
}

function Sync-AIOLangBootFiles {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [string]$MediaRoot,
        [Parameter(Mandatory = $true)] [int]$Index,
        [Parameter(Mandatory = $true)] [string[]]$Locales,
        [switch]$SetupImage
    )

    $mountedSources = Join-Path $MountPath 'sources'
    $mediaSources = Join-Path $MediaRoot 'sources'

    # Solo exportar los binarios de sources del indice Setup. El lanzador
    # setup.exe de la raiz de WinPE NO es el setup.exe de la raiz del medio.
    if ($SetupImage) {
        foreach ($name in @('setup.exe', 'setuphost.exe')) {
            $source = Join-Path $mountedSources $name
            if (Test-Path -LiteralPath $source -PathType Leaf) {
                Copy-AIOLangFileWithRetry -Source $source -Destination (Join-Path $mediaSources $name)
            }
        }
    }

    # sources\<locale> y sources\lang.ini en el medio ya los puebla
    # Merge-AIOLangSetupPayload directamente desde el Language Pack completo
    # (arbol real de Setup, con dlmanifests/etwproviders/cli/svr/asz).
    # Copiar de vuelta el subconjunto de boot.wim (~39 MUI de WinPE) o su
    # lang.ini (regenerado solo con inventario de WinPE) pisaria ese
    # resultado completo. La sincronizacion es de un solo sentido: medio ->
    # boot.wim (Copy-AIOLangMediaLangIniToBootImage), nunca al reves.

    $mountedBootFonts = Join-Path $MountPath 'Windows\Boot\Fonts'
    if (Test-Path -LiteralPath $mountedBootFonts -PathType Container) {
        Copy-AIOLangTree -Source $mountedBootFonts -Destination (Join-Path $MediaRoot 'boot\fonts')
        Copy-AIOLangTree -Source $mountedBootFonts -Destination (Join-Path $MediaRoot 'efi\microsoft\boot\fonts')
    }

    Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context (Get-AIOString 'lenguajes.op_ctx_sync_boot' $Index) -State 'Success' -Details @{ Locales = $Locales; SetupImage = [bool]$SetupImage }
}

function Update-AIOLangBootWim {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$BootWim,
        [Parameter(Mandatory = $true)] [object[]]$Inventory,
        [Parameter(Mandatory = $true)] [object[]]$Payloads,
        [Parameter(Mandatory = $true)] [string[]]$Locales,
        [Parameter(Mandatory = $true)] [string]$DefaultLocale,
        [Parameter(Mandatory = $true)] [string]$MediaRoot,
        [Parameter(Mandatory = $true)] [string]$MountPath,
        [Parameter(Mandatory = $true)] [string]$ScratchPath,
        [switch]$Cleanup,
        [switch]$ResetBase
    )

    $images = @(Get-AIOLangBootImageMetadata -BootWim $BootWim)
    $fallbackSetupIndex = Get-AIOLangSetupBootImageIndex -Images $images
    $explicitSetupImages = @($images | Where-Object {
        ([string]$_.ImageName -match '(?i)\bsetup\b') -or
        ([string]$_.ImageDescription -match '(?i)\bsetup\b')
    })
    $hasExplicitMetadataSetup = ($explicitSetupImages.Count -gt 0)
    $hasEastAsianLocales = (@($Locales | Where-Object { Test-AIOLangEastAsianLocale -Locale $_ }).Count -gt 0)
    $localizationPlan = Get-AIOLangWinPELocalizationMode -Inventory $Inventory -TargetImages $images -Locales $Locales
    $useFullWinPE = ([string]$localizationPlan.Mode -eq 'FullWinPE')
    Write-AIOLangLog -Level INFO -Message ("Modo de localizacion boot.wim: {0}; LP base faltantes={1}; FontSupport faltantes={2}." -f $localizationPlan.Mode, (@($localizationPlan.MissingBase) -join ','), (@($localizationPlan.MissingFontSupport) -join ','))
    $results = New-Object System.Collections.Generic.List[object]
    $foundConfirmedSetupIndex = $false
    foreach ($image in $images) {
        $index = [int]$image.ImageIndex
        # En SetupResourcesOnly, solo omitir antes de montar cuando:
        # 1) los metadatos identifican explicitamente el indice Setup (no un
        #    simple fallback que podria fallar en medios no ingleses o
        #    personalizados), y
        # 2) no hay idiomas de Asia oriental que requieran FontSupportOnly en
        #    los indices WinPE auxiliares.
        if (-not $useFullWinPE -and $hasExplicitMetadataSetup -and -not $hasEastAsianLocales -and $index -ne $fallbackSetupIndex) {
            Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.boot_skip_nonsetup' $index $fallbackSetupIndex) -ForegroundColor DarkYellow
            Write-AIOLangLog -Level INFO -Message "boot.wim indice ${index}: montaje omitido por SetupResourcesOnly; indice Setup=$fallbackSetupIndex."
            [void]$results.Add([pscustomobject]@{
                Index = $index; Mode = 'NotModified'; SetupImage = $false; PackageCount = 0
                EastAsianFontFiles = [string[]]@(); EastAsianLocales = [string[]]@()
                Detection = [string[]]@('SkippedBySetupResourcesOnlyPlan')
            })
            continue
        }
        $script:AIOLangCurrentPhase = Get-AIOString 'lenguajes.phase_boot_idx' $index
        Mount-AIOLangImage -ImagePath $BootWim -Index $index -MountPath $MountPath -ScratchPath $ScratchPath -Context (Get-AIOString 'lenguajes.ctx_boot_mount' $index $images.Count)
        $committed = $false
        try {
            $packagesRoot = Join-Path $MountPath 'Windows\Servicing\Packages'
            $effectiveFallback = if ($foundConfirmedSetupIndex) { 0 } else { $fallbackSetupIndex }
            $role = Get-AIOLangMountedBootImageRole -MountPath $MountPath -Image $image -FallbackSetupIndex $effectiveFallback
            if ($role.IsSetup -and ('FallbackSetupIndex' -notin @($role.Reasons))) {
                $foundConfirmedSetupIndex = $true
            }
            $isSetup = [bool]$role.IsSetup
            $setupMums = if (Test-Path -LiteralPath $packagesRoot -PathType Container) {
                @([System.IO.Directory]::EnumerateFiles($packagesRoot, '*.mum', [System.IO.SearchOption]::TopDirectoryOnly) | Where-Object {
                    [System.IO.Path]::GetFileName($_) -match '(?i)WinPE-Setup(?:-[A-Za-z0-9]+)*-Package'
                })
            }
            else { @() }
            $isServerSetup = @($setupMums | Where-Object { [System.IO.Path]::GetFileName($_) -match '(?i)WinPE-Setup-Server-Package' }).Count -gt 0
            $isAzureStackHci = @($setupMums | Where-Object { [System.IO.Path]::GetFileName($_) -match '(?i)WinPE-Setup-ASZ-Package' }).Count -gt 0
            Write-AIOLangLog -Level INFO -Message ("boot.wim indice {0}: rol Setup={1}; deteccion={2}; fallback={3}." -f $index, $isSetup, (@($role.Reasons) -join ','), $fallbackSetupIndex)

            # La localizacion WinPE completa exige el Language Pack base (lp.cab)
            # para todos los idiomas. Para idiomas de Asia oriental tambien se exige
            # el paquete FontSupport correspondiente; si falta cualquiera de esos
            # componentes, todo boot.wim entra en SetupResourcesOnly para evitar una
            # localizacion parcial e inconsistente.
            $packageList = New-Object System.Collections.Generic.List[object]
            if ($useFullWinPE) {
                foreach ($candidate in @(Get-AIOLangPackagesForImage -Inventory $Inventory -Image $image -Locales $Locales -Category 'WinPE')) {
                    if ($null -ne $candidate) { [void]$packageList.Add($candidate) }
                }
            }
            $packages = [object[]]$packageList.ToArray()
            $fullWinPE = [bool]$useFullWinPE
            $appliedWinPE = @()
            $eaFonts = [pscustomobject]@{ Applied = $false; FileCount = 0; Locales = [string[]]@(); SystemFontNames = [string[]]@() }
            if ($fullWinPE) {
                $appliedWinPE = @(Add-AIOLangFeaturePackages -MountPath $MountPath -Packages ([object[]]$packageList.ToArray()) -ContextPrefix "WinPE #$index")
            }
            else {
                $eaFonts = Add-AIOLangEastAsianFontSupport -MountPath $MountPath -Payloads $Payloads -Architecture $image.Architecture -Locales $Locales -Context (Get-AIOString 'lenguajes.ctx_boot_ea' $index) -Build ([int]$image.Build) -ServicingBuilds (Get-AIOLangImageServicingBuilds -Image $image)
            }

            if (-not $fullWinPE -and -not $isSetup -and -not $eaFonts.Applied) {
                Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.boot_skip_no_ea' $index) -ForegroundColor DarkYellow
                [void](Dismount-AIOLangImage -MountPath $MountPath -Mode Discard -Context (Get-AIOString 'lenguajes.ctx_boot_close_unchanged' $index))
                $committed = $true
                [void]$results.Add([pscustomobject]@{ Index = $index; Mode = 'NotModified'; SetupImage = $false; PackageCount = 0; EastAsianFontFiles = [string[]]@(); EastAsianLocales = [string[]]@(); Detection = [string[]]$role.Reasons })
                continue
            }
            elseif (-not $fullWinPE -and -not $isSetup -and $eaFonts.Applied) {
                Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.ea_fonts_idx' $index (@($eaFonts.Locales) -join ', ')) -ForegroundColor Yellow
                $fontVerification = Assert-AIOLangEastAsianFontSupport -MountPath $MountPath -ExpectedFontFiles @($eaFonts.SystemFontNames) -Locales @($eaFonts.Locales) -Context (Get-AIOString 'lenguajes.ctx_boot_verify_ea' $index) -Mode 'FontSupportOnly'
                Sync-AIOLangBootFiles -MountPath $MountPath -MediaRoot $MediaRoot -Index $index -Locales $Locales -SetupImage:$false
                [void](Dismount-AIOLangImage -MountPath $MountPath -Mode Commit -Context (Get-AIOString 'lenguajes.ctx_boot_commit' $index))
                $committed = $true
                [void]$results.Add([pscustomobject]@{
                    Index = $index; Mode = 'FontSupportOnly'; SetupImage = $false; PackageCount = 0
                    EastAsianFontFiles = [string[]]$eaFonts.SystemFontNames; EastAsianLocales = [string[]]$eaFonts.Locales
                    Verification = $fontVerification; Detection = [string[]]$role.Reasons
                })
                continue
            }
            elseif (-not $fullWinPE) {
                Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.setup_res_only_mode') -ForegroundColor Yellow
                if ($eaFonts.Applied) { Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.ea_fonts_add' (@($eaFonts.Locales) -join ', ')) -ForegroundColor Yellow }
                Write-AIOLangLog -Level INFO -Message "boot.wim indice ${index}: SetupResourcesOnly sin localizacion WinPE completa."
            }

            if ($isSetup) {
                [void](Merge-AIOLangPayloadIntoBootImage -MountPath $MountPath -Payloads $Payloads -Architecture $image.Architecture -Locales $Locales -Build ([int]$image.Build) -ServicingBuilds (Get-AIOLangImageServicingBuilds -Image $image) -SetupImage -Server:$isServerSetup -AzureStackHci:$isAzureStackHci)
            }

            if ($fullWinPE) {
                if ($isSetup) {
                    # Set-SetupUILang se aplica sobre boot.wim, pero /Distribution
                    # apunta al medio real (MediaRoot), nunca a $MountPath; Gen-LangINI
                    # se omite aqui porque ya corrio una vez contra install.wim.
                    Set-AIOLangInternationalSettings -MountPath $MountPath -DefaultLocale $DefaultLocale -ContextPrefix (Get-AIOString 'lenguajes.ctx_boot_intl' $index) -DistributionPath $MediaRoot -SkipLangIni
                }
                else {
                    Set-AIOLangInternationalSettings -MountPath $MountPath -DefaultLocale $DefaultLocale -ContextPrefix (Get-AIOString 'lenguajes.ctx_boot_intl' $index)
                }
                if ($appliedWinPE.Count -gt 0) {
                    [void](Assert-AIOLangInstalledPackages -MountPath $MountPath -Packages $appliedWinPE -Context (Get-AIOString 'lenguajes.ctx_boot_verify_winpe' $index))
                }
            }

            if ($isSetup) {
                # Se copia al final, ya con Set-SetupUILang aplicado sobre el
                # lang.ini maestro del medio (orden documentado por Microsoft:
                # Gen-LangINI -> Set-SetupUILang -> xcopy hacia boot.wim).
                Copy-AIOLangMediaLangIniToBootImage -MediaRoot $MediaRoot -MountPath $MountPath
            }

            $verification = Assert-AIOLangMountedWinPELocalization -MountPath $MountPath -Locales $Locales -Context (Get-AIOString 'lenguajes.ctx_boot_verify_precommit' $index) -SetupImage:$isSetup -AllowSetupResourcesOnly:(-not $fullWinPE)
            if (-not $fullWinPE -and $isSetup) { $verification | Add-Member -MemberType NoteProperty -Name Mode -Value 'SetupResourcesOnly' -Force }
            if ($eaFonts.Applied) {
                $fontVerification = Assert-AIOLangEastAsianFontSupport -MountPath $MountPath -ExpectedFontFiles @($eaFonts.SystemFontNames) -Locales @($eaFonts.Locales) -Context (Get-AIOString 'lenguajes.ctx_boot_verify_ea' $index) -Mode ([string]$verification.Mode)
                $verification | Add-Member -MemberType NoteProperty -Name EastAsianFontVerification -Value $fontVerification -Force
            }

            if ($Cleanup -and $fullWinPE) { Invoke-AIOLangComponentCleanup -MountPath $MountPath -Context (Get-AIOString 'lenguajes.ctx_boot_cleanup' $index) -ResetBase:$ResetBase }
            Sync-AIOLangBootFiles -MountPath $MountPath -MediaRoot $MediaRoot -Index $index -Locales $Locales -SetupImage:$isSetup
            [void](Dismount-AIOLangImage -MountPath $MountPath -Mode Commit -Context (Get-AIOString 'lenguajes.ctx_boot_commit' $index))
            $committed = $true
            [void]$results.Add([pscustomobject]@{
                Index = $index
                Mode = $verification.Mode
                SetupImage = [bool]$isSetup
                PackageCount = $packages.Count
                EastAsianFontFiles = [string[]]$eaFonts.SystemFontNames
                EastAsianLocales = [string[]]$eaFonts.Locales
                Verification = $verification
                Detection = [string[]]$role.Reasons
            })
        }
        finally {
            if (-not $committed -and $MountPath -in $script:AIOLangMountedPaths) {
                [void](Dismount-AIOLangImage -MountPath $MountPath -Mode Discard -Context (Get-AIOString 'lenguajes.ctx_boot_abort' $index) -NoThrow)
            }
        }
    }
    return [object[]]$results.ToArray()
}

function Get-AIOLangMediaVerification {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MediaRoot,
        [Parameter(Mandatory = $true)] [string]$InstallWim,
        [Parameter(Mandatory = $true)] [string[]]$Locales,
        [Parameter(Mandatory = $true)] [string]$DefaultLocale,
        [int[]]$Indexes
    )

    $installImages = @(Get-AIOLangImageMetadata -ImagePath $InstallWim)
    $selectedImages = if ($Indexes -and $Indexes.Count -gt 0) {
        @($installImages | Where-Object { $_.ImageIndex -in $Indexes })
    }
    else { $installImages }

    if (@($selectedImages).Count -eq 0) { throw (Get-AIOString 'errors.e424') }
    if ($Indexes -and @($Indexes | Where-Object { $_ -notin @($selectedImages.ImageIndex) }).Count -gt 0) {
        throw (Get-AIOString 'errors.e262')
    }
    $imageLanguageChecks = New-Object System.Collections.Generic.List[object]
    foreach ($image in $selectedImages) {
        $reportedLanguages = @($image.Languages | Where-Object { $_ } | ForEach-Object { Normalize-AIOLangLocale -Locale $_ } | Select-Object -Unique)
        $missing = @($Locales | Where-Object { $_ -notin $reportedLanguages })
        [void]$imageLanguageChecks.Add([pscustomobject]@{
            ImageIndex        = $image.ImageIndex
            ImageName         = $image.ImageName
            DefaultLanguage   = $image.DefaultLanguage
            ReportedLanguages = [string[]]$reportedLanguages
            MetadataAvailable = [bool]($reportedLanguages.Count -gt 0)
            MissingLanguages  = [string[]]$missing
            Complete          = [bool]($reportedLanguages.Count -gt 0 -and $missing.Count -eq 0)
        })
    }

    $bootWim = Join-Path $MediaRoot 'sources\boot.wim'
    $bootImages = if (Test-Path -LiteralPath $bootWim -PathType Leaf) { @(Get-AIOLangBootImageMetadata -BootWim $bootWim) } else { @() }
    $payloadChecks = New-Object System.Collections.Generic.List[object]
    foreach ($locale in $Locales) {
        $sourcesLocale = Join-Path $MediaRoot "sources\$locale"
        $sourceResources = if (Test-Path -LiteralPath $sourcesLocale -PathType Container) {
            @(Get-ChildItem -LiteralPath $sourcesLocale -Recurse -File -ErrorAction SilentlyContinue | Where-Object {
                $_.Extension -in @('.mui','.rtf','.adml')
            })
        }
        else { @() }
        [void]$payloadChecks.Add([pscustomobject]@{
            Locale               = $locale
            SourcesFolder        = Test-Path -LiteralPath $sourcesLocale -PathType Container
            SourcesResourceCount = $sourceResources.Count
            SourcesPopulated     = [bool]($sourceResources.Count -gt 0)
            BootFolder           = Test-Path -LiteralPath (Join-Path $MediaRoot "boot\$locale") -PathType Container
        })
    }

    $langIniPath = Join-Path $MediaRoot 'sources\lang.ini'
    $langIniLocales = if (Test-Path -LiteralPath $langIniPath -PathType Leaf) {
        try { @(Get-AIOLangLangIniLocalesFromPath -Path $langIniPath -AllowedValues @(3)) }
        catch { @() }
    }
    else { @() }

    $missingLangIniLocales = @($Locales | Where-Object { $_ -notin $langIniLocales })

    Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context (Get-AIOString 'lenguajes.op_ctx_verify_install_langs') -State $(if (@($imageLanguageChecks | Where-Object { -not $_.Complete }).Count -eq 0) { 'Success' } else { 'Failed' }) -Details @{ ImagesChecked = @($selectedImages).Count }
    Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context (Get-AIOString 'lenguajes.op_ctx_verify_folders') -State 'Success' -Details @{ LocalesChecked = $Locales.Count }
    
    if (Test-Path -LiteralPath $langIniPath -PathType Leaf) {
        Add-AIOLangOperation -Phase $script:AIOLangCurrentPhase -Context (Get-AIOString 'lenguajes.op_ctx_verify_langini') -State 'Success' -Details @{ LocalesEncontrados = $langIniLocales.Count }
    }

    return [pscustomobject]@{
        MediaRoot          = $MediaRoot
        InstallWim         = $InstallWim
        InstallWimHash     = Get-AIOLangFileHashSafe -Path $InstallWim
        InstallImages      = $installImages
        ImageLanguageChecks = [object[]]$imageLanguageChecks.ToArray()
        BootWim            = $(if (Test-Path -LiteralPath $bootWim) { $bootWim } else { $null })
        BootWimHash        = $(if (Test-Path -LiteralPath $bootWim) { Get-AIOLangFileHashSafe -Path $bootWim } else { $null })
        BootImages         = $bootImages
        LangIniPresent      = Test-Path -LiteralPath $langIniPath -PathType Leaf
        LangIniLocales      = [string[]]@($langIniLocales)
        MissingLangIniLocales = [string[]]$missingLangIniLocales
        DefaultLocale       = $DefaultLocale
        DefaultInLangIni    = [bool]($DefaultLocale -in $langIniLocales)
        PayloadChecks       = [object[]]$payloadChecks.ToArray()
    }
}

function Export-AIOLangReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [psobject]$Report,
        [AllowNull()] [string]$OutputDirectory
    )

    $targetDirectory = if ([string]::IsNullOrWhiteSpace($OutputDirectory)) { $script:AIOLangReportsRoot } else { $OutputDirectory }
    Initialize-AIOLangDirectory -Path $targetDirectory
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $jsonPath = Join-Path $targetDirectory ("Idiomas_$stamp.json")
    $htmlPath = Join-Path $targetDirectory ("Idiomas_$stamp.html")
    Write-AIOLangAtomicJson -Path $jsonPath -InputObject $Report -Depth 12

    $htmlEncode = {
        param([AllowNull()]$Value)
        if ($null -eq $Value) { return '' }
        return [System.Net.WebUtility]::HtmlEncode([string]$Value)
    }

    $formatLangState = {
        param([AllowNull()][string]$RawState)
        switch -Regex ([string]$RawState) {
            '^(?i)Success$'                      { return (Get-AIOString 'lenguajes.html_status_success') }
            '^(?i)Completed$'                    { return (Get-AIOString 'lenguajes.html_status_completed') }
            '^(?i)Installed$'                    { return (Get-AIOString 'lenguajes.html_status_installed') }
            '^(?i)Install\s*Pending$'            { return (Get-AIOString 'lenguajes.html_status_install_pending') }
            '^(?i)Verified$'                     { return (Get-AIOString 'lenguajes.html_status_verified') }
            '^(?i)VerifiedSetupResourcesOnly$'   { return (Get-AIOString 'lenguajes.html_status_verified_setup_only') }
            '^(?i)VerifiedEastAsianFonts$'       { return (Get-AIOString 'lenguajes.html_status_verified_ea') }
            '^(?i)Applied$'                      { return (Get-AIOString 'lenguajes.html_status_applied') }
            '^(?i)Committed$'                    { return (Get-AIOString 'lenguajes.html_status_committed') }
            '^(?i)Exported$'                     { return (Get-AIOString 'lenguajes.html_status_exported') }
            '^(?i)Optimized$'                    { return (Get-AIOString 'lenguajes.html_status_optimized') }
            '^(?i)Restored$'                     { return (Get-AIOString 'lenguajes.html_status_restored') }
            '^(?i)Created$'                      { return (Get-AIOString 'lenguajes.html_status_created') }
            '^(?i)Updated$'                      { return (Get-AIOString 'lenguajes.html_status_updated') }
            '^(?i)Staged$'                       { return (Get-AIOString 'lenguajes.html_status_staged') }
            '^(?i)Skipped$'                      { return (Get-AIOString 'lenguajes.html_status_skipped') }
            '^(?i)SkippedByUser$'                { return (Get-AIOString 'lenguajes.html_status_skipped_user') }
            '^(?i)SkippedMissingParent$'         { return (Get-AIOString 'lenguajes.html_status_skipped_parent') }
            '^(?i)SkippedPendingActions$'        { return (Get-AIOString 'lenguajes.html_status_skipped_pending') }
            '^(?i)SkippedUnknownServicingState$' { return (Get-AIOString 'lenguajes.html_status_skipped_unknown_servicing') }
            '^(?i)AlreadyInstalled$'             { return (Get-AIOString 'lenguajes.html_status_already_installed') }
            '^(?i)AlreadyPresent$'               { return (Get-AIOString 'lenguajes.html_status_already_present') }
            '^(?i)NotApplicable$'                { return (Get-AIOString 'lenguajes.html_status_not_applicable') }
            '^(?i)NoCompatiblePackages$'         { return (Get-AIOString 'lenguajes.html_status_no_compat') }
            '^(?i)Partial$'                      { return (Get-AIOString 'lenguajes.html_status_partial') }
            '^(?i)Fallback$'                     { return (Get-AIOString 'lenguajes.html_status_fallback') }
            '^(?i)Warning$'                      { return (Get-AIOString 'lenguajes.html_status_warning') }
            '^(?i)Cancelled$'                    { return (Get-AIOString 'lenguajes.html_status_cancelled') }
            '^(?i)Info$'                         { return (Get-AIOString 'lenguajes.html_status_info') }
            '^(?i)NotStarted$'                   { return (Get-AIOString 'lenguajes.html_status_not_started') }
            '^(?i)Running$'                      { return (Get-AIOString 'lenguajes.html_status_running') }
            '^(?i)Missing$'                      { return (Get-AIOString 'lenguajes.html_status_missing') }
            '^(?i)Failed$'                       { return (Get-AIOString 'lenguajes.html_status_failed') }
            '^(?i)FailedToStart$'                { return (Get-AIOString 'lenguajes.html_status_failed_start') }
            '^(?i)Error$'                        { return (Get-AIOString 'lenguajes.html_status_error') }
            '^(?i)Aborted$'                      { return (Get-AIOString 'lenguajes.html_status_aborted') }
            '^(?i)Rejected$'                     { return (Get-AIOString 'lenguajes.html_status_rejected') }
            default                              { return [string]$RawState }
        }
    }

    $getLangStateClass = {
        param([AllowNull()][string]$RawState)
        switch -Regex ([string]$RawState) {
            '^(?i)(Success|Completed|Installed|Install\s*Pending|Verified|VerifiedSetupResourcesOnly|VerifiedEastAsianFonts|Applied|Committed|Exported|Optimized|Restored|Created|Updated|Staged)$' { return 'ok' }
            '^(?i)(Skipped|SkippedByUser|SkippedMissingParent|SkippedPendingActions|SkippedUnknownServicingState|AlreadyInstalled|AlreadyPresent|NotApplicable|NoCompatiblePackages|Partial|Fallback|Warning|Cancelled)$' { return 'warn' }
            '^(?i)(Info|NotStarted|Running)$' { return 'info' }
            '^(?i)(Failed|FailedToStart|Error|Aborted|Rejected|Missing)$' { return 'failed' }
            default { return 'skipped' }
        }
    }

    $htmlLang = if (-not [string]::IsNullOrWhiteSpace([string]$Script:AIOI18nActiveLanguage)) {
        ([string]$Script:AIOI18nActiveLanguage).Trim().ToLowerInvariant()
    } else { 'es' }

    $operationsList = @($Report.Operations | Where-Object { $null -ne $_ })
    $operationsHtml = if ($operationsList.Count -gt 0) {
        $rows = foreach ($operation in $operationsList) {
            $opStateClass = & $getLangStateClass ([string]$operation.State)
            $opStateLabel = & $formatLangState ([string]$operation.State)
            '        <tr><td>{0}</td><td>{1}</td><td>{2}</td><td><span class="{3}">{4}</span></td></tr>' -f
                (& $htmlEncode $operation.Timestamp),
                (& $htmlEncode $operation.Phase),
                (& $htmlEncode $operation.Context),
                $opStateClass,
                (& $htmlEncode $opStateLabel)
        }
        @"
<table>
    <thead>
        <tr><th>$(& $htmlEncode (Get-AIOString 'lenguajes.html_col_timestamp'))</th><th>$(& $htmlEncode (Get-AIOString 'lenguajes.html_col_phase'))</th><th>$(& $htmlEncode (Get-AIOString 'lenguajes.html_col_context'))</th><th>$(& $htmlEncode (Get-AIOString 'lenguajes.html_col_state'))</th></tr>
    </thead>
    <tbody>
$($rows -join "`n")
    </tbody>
</table>
"@
    } else {
        "<p>$(& $htmlEncode (Get-AIOString 'lenguajes.html_no_operations'))</p>"
    }

    $errorHtml = ''
    if ($Report.PSObject.Properties['Error'] -and $null -ne $Report.Error) {
        $errObj = $Report.Error
        if ($errObj -is [string]) {
            if (-not [string]::IsNullOrWhiteSpace($errObj)) {
                $errorHtml = @"
<section class="error-box">
<h2>$(& $htmlEncode (Get-AIOString 'lenguajes.html_sec_error'))</h2>
<pre>$(& $htmlEncode $errObj)</pre>
</section>
"@
            }
        }
        else {
            $errPhase = if ($errObj.PSObject.Properties['Phase']) { [string]$errObj.Phase } else { '' }
            $errMsg = if ($errObj.PSObject.Properties['Message']) { [string]$errObj.Message } else { [string]$errObj }
            $errLine = if ($errObj.PSObject.Properties['Line'] -and $null -ne $errObj.Line) { [string]$errObj.Line } else { '' }
            $errCode = if ($errObj.PSObject.Properties['Code']) { [string]$errObj.Code } else { '' }
            $errRows = New-Object System.Collections.Generic.List[string]
            if (-not [string]::IsNullOrWhiteSpace($errPhase)) {
                [void]$errRows.Add(('        <tr><th>{0}</th><td>{1}</td></tr>' -f (& $htmlEncode (Get-AIOString 'lenguajes.html_lbl_error_phase')), (& $htmlEncode $errPhase)))
            }
            if (-not [string]::IsNullOrWhiteSpace($errMsg)) {
                [void]$errRows.Add(('        <tr><th>{0}</th><td><span class="failed">{1}</span></td></tr>' -f (& $htmlEncode (Get-AIOString 'lenguajes.html_lbl_error_message')), (& $htmlEncode $errMsg)))
            }
            if (-not [string]::IsNullOrWhiteSpace($errLine)) {
                [void]$errRows.Add(('        <tr><th>{0}</th><td><code>{1}</code></td></tr>' -f (& $htmlEncode (Get-AIOString 'lenguajes.html_lbl_error_line')), (& $htmlEncode $errLine)))
            }
            if (-not [string]::IsNullOrWhiteSpace($errCode)) {
                [void]$errRows.Add(('        <tr><th>{0}</th><td><pre>{1}</pre></td></tr>' -f (& $htmlEncode (Get-AIOString 'lenguajes.html_lbl_error_code')), (& $htmlEncode $errCode.Trim())))
            }
            if ($errRows.Count -gt 0) {
                $errorHtml = @"
<section class="error-box">
<h2>$(& $htmlEncode (Get-AIOString 'lenguajes.html_sec_error'))</h2>
<table class="kv">
    <tbody>
$($errRows -join "`n")
    </tbody>
</table>
</section>
"@
            }
        }
    }

    $cfg = if ($Report.PSObject.Properties['Configuration']) { $Report.Configuration } else { $null }
    $languages = & $htmlEncode $(if ($cfg -and $cfg.PSObject.Properties['Locales']) { @($cfg.Locales) -join ', ' } else { '' })
    $indexes = & $htmlEncode $(if ($cfg -and $cfg.PSObject.Properties['Indexes']) { @($cfg.Indexes) -join ', ' } else { '' })
    $media = & $htmlEncode $(if ($cfg -and $cfg.PSObject.Properties['MediaRoot']) { [string]$cfg.MediaRoot } else { '' })
    $defaultLocale = & $htmlEncode $(if ($cfg -and $cfg.PSObject.Properties['DefaultLocale']) { [string]$cfg.DefaultLocale } else { '' })
    $startedText = & $htmlEncode ([string]$Report.Started)
    $finishedText = & $htmlEncode ([string]$Report.Finished)
    $statusDisplay = & $formatLangState ([string]$Report.Status)
    $statusClass = & $getLangStateClass ([string]$Report.Status)
    $pageTitle = & $htmlEncode (Get-AIOString 'lenguajes.html_title' $statusDisplay)
    $pageHeading = & $htmlEncode (Get-AIOString 'lenguajes.html_heading')

    $html = @"
<!doctype html>
<html lang="$(& $htmlEncode $htmlLang)">
<head>
<meta charset="utf-8">
<title>$pageTitle</title>
<style>
body{font-family:Segoe UI,Arial,sans-serif;margin:24px;background:#f5f5f5;color:#202020}
main{max-width:1400px;margin:auto;background:white;padding:24px;border-radius:8px;box-shadow:0 2px 12px rgba(0,0,0,.12)}
table{border-collapse:collapse;width:100%;margin:12px 0 28px}
table.kv th{width:220px}
th,td{border:1px solid #ccc;padding:7px;text-align:left;vertical-align:top}
th{background:#ececec}
h1{margin-top:0}
pre{white-space:pre-wrap;background:#f0f0f0;padding:12px;border-radius:4px;margin:0}
.ok{color:#167217;font-weight:600}.warn{color:#9a6700;font-weight:600}.failed{color:#a31515;font-weight:600}.info{color:#0b5394;font-weight:600}.skipped{color:#666;font-weight:600}
.error-box{border-left:4px solid #a31515;background:#fdf2f2;padding:12px 16px;margin:16px 0 24px;border-radius:4px}
.error-box h2{margin-top:0;color:#a31515}
code{background:#f0f0f0;padding:2px 5px;border-radius:4px}
</style>
</head>
<body><main>
<h1>$pageHeading</h1>

<h2>$(& $htmlEncode (Get-AIOString 'lenguajes.html_sec_summary'))</h2>
<table class="kv">
    <tbody>
        <tr><th>$(& $htmlEncode (Get-AIOString 'lenguajes.html_lbl_status'))</th><td><span class="$statusClass">$(& $htmlEncode $statusDisplay)</span></td></tr>
        <tr><th>$(& $htmlEncode (Get-AIOString 'lenguajes.html_lbl_media'))</th><td><code>$media</code></td></tr>
        <tr><th>$(& $htmlEncode (Get-AIOString 'lenguajes.html_lbl_indexes'))</th><td>$indexes</td></tr>
        <tr><th>$(& $htmlEncode (Get-AIOString 'lenguajes.html_lbl_languages'))</th><td>$languages</td></tr>
        <tr><th>$(& $htmlEncode (Get-AIOString 'lenguajes.html_lbl_default'))</th><td>$defaultLocale</td></tr>
        <tr><th>$(& $htmlEncode (Get-AIOString 'lenguajes.html_lbl_start'))</th><td>$startedText</td></tr>
        <tr><th>$(& $htmlEncode (Get-AIOString 'lenguajes.html_lbl_end'))</th><td>$finishedText</td></tr>
    </tbody>
</table>

$errorHtml
<h2>$(& $htmlEncode (Get-AIOString 'lenguajes.html_sec_operations'))</h2>
$operationsHtml
</main></body>
</html>
"@
    Write-AIOLangAtomicText -Path $htmlPath -Text $html
    return [pscustomobject]@{ JsonPath = $jsonPath; HtmlPath = $htmlPath }
}

function New-AIOLangDiagnosticBundle {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [System.Management.Automation.ErrorRecord]$ErrorRecord,
        [AllowNull()] [psobject]$Configuration,
        [AllowNull()] [string]$BackupRoot,
        [datetime]$StartedAt = (Get-Date),
        [AllowNull()] [string]$Phase,
        [bool]$MediaMutationStarted
    )

    $diagnosticBase = if (-not [string]::IsNullOrWhiteSpace([string]$script:AIOLangDiagnosticsRoot)) {
        $script:AIOLangDiagnosticsRoot
    }
    else {
        Join-Path $env:TEMP 'AdminImagenOffline_Diagnosticos'
    }
    Initialize-AIOLangDirectory -Path $diagnosticBase

    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $folder = Join-Path $diagnosticBase "Diagnostico_AIOL_$stamp"
    Initialize-AIOLangDirectory -Path $folder -Empty
    $logsRoot = Join-Path $folder 'Logs'
    Initialize-AIOLangDirectory -Path $logsRoot

    $mediaRoot = if ($Configuration) { [string]$Configuration.MediaRoot } else { '' }
    $errorText = @(
        "Fecha: $(Get-Date -Format 'o')"
        "Fase: $script:AIOLangCurrentPhase"
        "Medio: $mediaRoot"
        "Mensaje: $($ErrorRecord.Exception.Message)"
        "Tipo: $($ErrorRecord.Exception.GetType().FullName)"
        "Linea: $($ErrorRecord.InvocationInfo.ScriptLineNumber)"
        "Codigo: $($ErrorRecord.InvocationInfo.Line)"
        "PositionMessage: $($ErrorRecord.InvocationInfo.PositionMessage)"
        "StackTrace:"
        [string]$ErrorRecord.ScriptStackTrace
    )
    Set-Content -LiteralPath (Join-Path $folder 'Error.txt') -Value $errorText -Encoding utf8

    if ($Configuration) { Write-AIOLangAtomicJson -Path (Join-Path $folder 'Configuracion.json') -InputObject $Configuration -Depth 10 }
    Write-AIOLangAtomicJson -Path (Join-Path $folder 'Operaciones.json') -InputObject ([object[]]@($script:AIOLangOperationLog)) -Depth 10

    try {
        & $script:AIOLangDismPath '/English' '/Get-MountedImageInfo' *> (Join-Path $folder 'DISM_MountedImageInfo.txt')
    }
    catch {}

    if ($script:AIOLangSessionRoot -and (Test-Path -LiteralPath $script:AIOLangSessionRoot -PathType Container)) {
        $counter = 0
        foreach ($file in @(
            # Logs nativos de DISM en la raiz de la sesion; sin recursion para
            # no entrar en imagenes montadas ni carpetas protegidas del SO.
            Get-ChildItem -LiteralPath $script:AIOLangSessionRoot -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Extension.ToLowerInvariant() -in @('.log', '.txt', '.json') }
        )) {
            $counter++
            $safeName = ('{0:D4}_{1}' -f $counter, $file.Name)
            Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $logsRoot $safeName) -Force -ErrorAction SilentlyContinue
        }
    }
    if ($script:AIOLangDismTranscript -and (Test-Path -LiteralPath $script:AIOLangDismTranscript -PathType Leaf)) {
        Copy-Item -LiteralPath $script:AIOLangDismTranscript -Destination (Join-Path $logsRoot 'DISM_Consola.log') -Force -ErrorAction SilentlyContinue
    }

    if ($BackupRoot) {
        try {
            $backupContext = Resolve-AIOLangPreflightBackup -Path $BackupRoot
            Copy-Item -LiteralPath $backupContext.ManifestPath -Destination (Join-Path $folder 'Preflight_manifest.json') -Force -ErrorAction SilentlyContinue
        }
        catch {}
    }

    $logVariable = Get-Variable -Name logFile -Scope Script -ErrorAction SilentlyContinue
    if ($logVariable -and $logVariable.Value -and (Test-Path -LiteralPath ([string]$logVariable.Value) -PathType Leaf)) {
        Copy-Item -LiteralPath ([string]$logVariable.Value) -Destination (Join-Path $logsRoot 'AdminImagenOffline.log') -Force -ErrorAction SilentlyContinue
    }

    $report = $null
    try {
        $failureReport = [pscustomobject]@{
            Status               = 'Failed'
            Started              = $StartedAt.ToString('o')
            Finished             = (Get-Date).ToString('o')
            Configuration        = $Configuration
            BackupRoot           = $(if ($BackupRoot) { $BackupRoot } else { $null })
            Error                = [pscustomobject]@{
                Message = $ErrorRecord.Exception.Message
                Line    = $ErrorRecord.InvocationInfo.ScriptLineNumber
                Code    = $ErrorRecord.InvocationInfo.Line
                Phase   = $(if ($Phase) { $Phase } else { $script:AIOLangCurrentPhase })
            }
            MediaMutationStarted = $MediaMutationStarted
            Operations           = [object[]]@($script:AIOLangOperationLog)
        }
        $report = Export-AIOLangReport -Report $failureReport -OutputDirectory $folder
    }
    catch {
        Write-AIOLangLog -Level WARN -Message "No se pudo generar el reporte de fallo: $($_.Exception.Message)"
    }

    $zipPath = "$folder.zip"
    Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue
    try {
        $diagnosticFiles = @(Get-ChildItem -LiteralPath $folder -Force -ErrorAction Stop)
        if ($diagnosticFiles.Count -eq 0) {
            throw (Get-AIOString 'errors.e300')
        }

        if (Test-Path -LiteralPath $zipPath) {
            Remove-Item -LiteralPath $zipPath -Force -ErrorAction Stop
        }
        if (-not ('System.IO.Compression.ZipFile' -as [type])) {
            Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
        }
        [System.IO.Compression.ZipFile]::CreateFromDirectory($folder, $zipPath, [System.IO.Compression.CompressionLevel]::Optimal, $false)

        if (-not (Test-Path -LiteralPath $zipPath -PathType Leaf) -or (Get-Item -LiteralPath $zipPath).Length -eq 0) {
            throw (Get-AIOString 'errors.e096')
        }
    }
    catch {
        Write-AIOLangLog -Level WARN -Message "No se pudo comprimir el diagnostico: $($_.Exception.Message)"
        $zipPath = $null
    }

    return [pscustomobject]@{
        FolderPath = $folder
        ZipPath    = $zipPath
        Report     = $report
    }
}

function Invoke-AIOLangMediaIntegration {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string]$MediaRoot,
        [Parameter(Mandatory = $true)] [string]$RepositoryRoot,
        [Parameter(Mandatory = $true)] [object[]]$Inventory,
        [Parameter(Mandatory = $true)] [object[]]$Images,
        [Parameter(Mandatory = $true)] [int[]]$Indexes,
        [Parameter(Mandatory = $true)] [string[]]$Locales,
        [Parameter(Mandatory = $true)] [string]$DefaultLocale,
        [switch]$IntegrateFod,
        [switch]$UpdateWinRE,
        [switch]$UpdateBootWim,
        [switch]$Cleanup,
        [switch]$ResetBase,
        [switch]$ExportSingleIndex,
        [switch]$OptimizeWims
    )

    if ($script:AIOLangMountedPaths.Count -gt 0 -and -not (Clear-AIOLangMountedImages)) {
        throw (Get-AIOString 'errors.e282' -FormatArgs @(($script:AIOLangMountedPaths -join ', ')))
    }
    $started = Get-Date
    $script:AIOLangOperationLog = New-Object System.Collections.ArrayList
    $script:AIOLangMountedPaths = New-Object System.Collections.ArrayList
    $script:AIOLangLastDiagnosticPath = $null
    $script:AIOLangLastPersistentLogPath = $null
    if (-not $script:AIOLangLastTerminalState) { [void](Initialize-AIOLangTerminalState) }
    $script:AIOLangLastTerminalState.Status = 'Running'
    $script:AIOLangLastTerminalState.Phase = (Get-AIOString 'lenguajes.phase_init')
    $script:AIOLangLastTerminalState.MediaRoot = $MediaRoot
    $script:AIOLangCurrentPhase = (Get-AIOString 'lenguajes.phase_init')
    $backup = $null
    $reportPaths = $null
    $mediaMutationStarted = $false
    $configuration = $null
    try {
        $sessionBase = if ($Script:Scratch_DIR -and (Test-Path -LiteralPath $Script:Scratch_DIR -PathType Container)) { $Script:Scratch_DIR } else { $env:TEMP }
        $script:AIOLangSessionRoot = Join-Path $sessionBase ('AIOL_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        Initialize-AIOLangDirectory -Path $script:AIOLangSessionRoot -Empty
        $script:AIOLangDismTranscript = Join-Path $script:AIOLangSessionRoot 'DISM_Consola.log'

        $scratch = Join-Path $script:AIOLangSessionRoot 'Scratch'
        $payloadRoot = Join-Path $script:AIOLangSessionRoot 'Payloads'
        $mountInstall = Join-Path $script:AIOLangSessionRoot 'Mount_Install'
        $mountWinRE = Join-Path $script:AIOLangSessionRoot 'Mount_WinRE'
        $mountBoot = Join-Path $script:AIOLangSessionRoot 'Mount_Boot'
        $winreCacheRoot = Join-Path $script:AIOLangSessionRoot 'WinRE_Cache'
        $eastAsianFontCacheRoot = Join-Path $script:AIOLangSessionRoot 'EastAsianFonts'
        foreach ($path in @($scratch, $payloadRoot, $mountInstall, $mountWinRE, $mountBoot, $winreCacheRoot, $eastAsianFontCacheRoot)) {
            Initialize-AIOLangDirectory -Path $path
        }

        $selectedImages = @($Images | Where-Object { [int]$_.ImageIndex -in $Indexes } | Sort-Object ImageIndex)
        $configuration = [pscustomobject]@{
            MediaRoot       = $MediaRoot
            RepositoryRoot  = $RepositoryRoot
            PackageSources  = [string[]]@($Inventory | ForEach-Object { if ($_.PSObject.Properties['Source']) { $_.Source } else { 'Repositorio' } } | Select-Object -Unique)
            AdkDetected     = [bool]$(if ($script:AIOLangAdkInfo -and $script:AIOLangAdkInfo.PSObject.Properties['AdkInstalled']) { $script:AIOLangAdkInfo.AdkInstalled } elseif ($script:AIOLangAdkInfo) { $script:AIOLangAdkInfo.Detected } else { $false })
            AdkRoot         = $(if ($script:AIOLangAdkInfo) { $script:AIOLangAdkInfo.Root } else { $null })
            WinPERoot       = $(if ($script:AIOLangAdkInfo) { $script:AIOLangAdkInfo.WinPERoot } else { $null })
            DismPath        = $script:AIOLangDismPath
            DismSource      = $script:AIOLangDismSource
            DismVersion     = Get-AIOLangExecutableVersion -Path $script:AIOLangDismPath
            Indexes         = $Indexes
            Locales         = $Locales
            DefaultLocale   = $DefaultLocale
            IntegrateFod    = [bool]$IntegrateFod
            UpdateWinRE     = [bool]$UpdateWinRE
            UpdateBootWim   = [bool]$UpdateBootWim
            Cleanup         = [bool]$Cleanup
            ResetBase       = [bool]$ResetBase
            ExportSingle    = [bool]$ExportSingleIndex
            OptimizeWims    = [bool]$OptimizeWims
            ImageServicingEvidence = [object[]]@($selectedImages | Select-Object ImageIndex, Build, Architecture, ServicingBuilds, ServicingEvidence)
        }

        $installImage = Get-AIOLangInstallImagePath -MediaRoot $MediaRoot
        Assert-AIOLangNoMountedImages
        if (-not (Test-AIOLangMediaWritable -MediaRoot $MediaRoot)) { throw (Get-AIOString 'errors.e163' -FormatArgs @($MediaRoot)) }

        # El respaldo debe existir antes de cualquier extraccion de payloads o
        # normalizacion de recursos. Aunque esas operaciones usan la sesion
        # temporal, este orden garantiza un punto de restauracion inequivoco.
        $script:AIOLangCurrentPhase = (Get-AIOString 'lenguajes.phase_preflight')
        [void](Assert-AIOLangPreflightDiskSpace -MediaRoot $MediaRoot -SessionRoot $script:AIOLangSessionRoot -Inventory $Inventory -SelectedImages $selectedImages -Locales $Locales)
        Write-Host (Get-AIOString 'lenguajes.creating_backup') -ForegroundColor Cyan
        $backup = New-AIOLangPreflightBackup -MediaRoot $MediaRoot -Locales $Locales
        $script:AIOLangLastTerminalState.BackupRoot = $backup.Root
        [void](Test-AIOLangPreflightBackup -BackupRoot $backup.Root)

        $script:AIOLangCurrentPhase = (Get-AIOString 'lenguajes.phase_prepare')
        $languagePackages = New-Object System.Collections.Generic.List[object]
        foreach ($image in $selectedImages) {
            foreach ($package in Get-AIOLangPackagesForImage -Inventory $Inventory -Image $image -Locales $Locales -Category 'LanguagePack') {
                if ($package.FilePath -notin @($languagePackages | ForEach-Object { $_.FilePath })) { [void]$languagePackages.Add($package) }
            }
        }

        $bootWim = Join-Path $MediaRoot 'sources\boot.wim'
        $bootDescriptors = if (Test-Path -LiteralPath $bootWim -PathType Leaf) { @(Get-AIOLangBootImageMetadata -BootWim $bootWim) } else { @() }
        $setupDescriptor = if ($bootDescriptors.Count -gt 0) {
            $setupBootIndex = Get-AIOLangSetupBootImageIndex -Images $bootDescriptors
            @($bootDescriptors | Where-Object { [int]$_.ImageIndex -eq $setupBootIndex } | Select-Object -First 1)[0]
        }
        else { $selectedImages[0] }
        if (-not $setupDescriptor -and $bootDescriptors.Count -gt 0) { $setupDescriptor = @($bootDescriptors | Sort-Object ImageIndex -Descending | Select-Object -First 1)[0] }
        $selectedProductFamilies = @($selectedImages | ForEach-Object { if ($_.PSObject.Properties['ProductFamily']) { $_.ProductFamily } else { Get-AIOLangImageProductFamily -Image $_ } } | Where-Object { $_ -and $_ -ne 'WinPE' } | Select-Object -Unique)
        $mediaProductFamily = if ($selectedProductFamilies.Count -eq 1) { [string]$selectedProductFamilies[0] } else { 'Unknown' }
        $setupPackagePaths = New-Object System.Collections.Generic.List[string]
        foreach ($locale in $Locales) {
            $setupPackage = Get-AIOLangBestPackage -Packages $Inventory -Locale $locale -Architecture $setupDescriptor.Architecture -Build $setupDescriptor.Build -Category 'LanguagePack' -ProductFamily $mediaProductFamily -ServicingBuilds (Get-AIOLangImageServicingBuilds -Image $setupDescriptor)
            if (-not $setupPackage) {
                throw (Get-AIOString 'errors.e257' -FormatArgs @($locale, ($setupDescriptor.Architecture), ($setupDescriptor.Build)))
            }
            if ($setupPackage.FilePath -notin $setupPackagePaths.ToArray()) { [void]$setupPackagePaths.Add($setupPackage.FilePath) }
            if ($setupPackage.FilePath -notin @($languagePackages | ForEach-Object { $_.FilePath })) { [void]$languagePackages.Add($setupPackage) }
        }
        $payloads = @(Initialize-AIOLangLanguagePayloads -LanguagePackages ([object[]]$languagePackages.ToArray()) -PayloadRoot $payloadRoot)

        if ([System.IO.Path]::GetExtension($installImage).ToLowerInvariant() -eq '.esd') {
            $mediaMutationStarted = $true
            $script:AIOLangCurrentPhase = (Get-AIOString 'lenguajes.phase_convert_esd')
            $installImage = Convert-AIOLangEsdToWim -EsdPath $installImage -ScratchPath $scratch
        }

        $server = @($selectedImages | Where-Object { $_.InstallationType -match '(?i)Server' -or $_.ImageName -match '(?i)Server' }).Count -gt 0
        $asz = @($selectedImages | Where-Object { $_.ImageName -match '(?i)Azure\s*Stack\s*HCI' -or ($_.PSObject.Properties['EditionId'] -and $_.EditionId -match '(?i)Azure\s*Stack\s*HCI') }).Count -gt 0
        $script:AIOLangCurrentPhase = (Get-AIOString 'lenguajes.phase_setup_files')
        $setupPayloads = @($payloads | Where-Object { $_.Package.FilePath -in $setupPackagePaths.ToArray() })
        if ($setupPayloads.Count -gt 0) { $mediaMutationStarted = $true }
        foreach ($payload in $setupPayloads) {
            Merge-AIOLangSetupPayload -Payload $payload -MediaRoot $MediaRoot -Server:$server -AzureStackHci:$asz
        }

        $bootLocalizationMode = if ($UpdateBootWim -and $bootDescriptors.Count -gt 0) {
            (Get-AIOLangWinPELocalizationMode -Inventory $Inventory -TargetImages $bootDescriptors -Locales $Locales).Mode
        }
        else {
            'NotAvailable'
        }
        $needEastAsianFonts = [bool]($UpdateBootWim -and $bootDescriptors.Count -gt 0 -and $bootLocalizationMode -ne 'FullWinPE')

        $mediaMutationStarted = $true
        $script:AIOLangCurrentPhase = 'install.wim'
        Update-AIOLangInstallWim -InstallWim $installImage -Images $Images -Indexes $Indexes -Inventory $Inventory -Payloads $payloads -Locales $Locales -DefaultLocale $DefaultLocale -MediaRoot $MediaRoot -MountPath $mountInstall -WinREMountPath $mountWinRE -ScratchPath $scratch -WinRECacheRoot $winreCacheRoot -EastAsianFontCacheRoot $eastAsianFontCacheRoot -IntegrateFod:$IntegrateFod -UpdateWinRE:$UpdateWinRE -Cleanup:$Cleanup -ResetBase:$ResetBase -OptimizeWims:$OptimizeWims -UpdateBootWim:$UpdateBootWim -NeedEastAsianFonts:$needEastAsianFonts

        if ($ExportSingleIndex -and $Indexes.Count -eq 1) {
            $script:AIOLangCurrentPhase = (Get-AIOString 'lenguajes.phase_export_single')
            Export-AIOLangSingleInstallIndex -InstallWim $installImage -Index $Indexes[0] -ScratchPath $scratch
        }
        elseif ($OptimizeWims) {
            $script:AIOLangCurrentPhase = (Get-AIOString 'lenguajes.phase_opt_install')
            Rebuild-AIOLangWim -WimPath $installImage -ScratchPath $scratch -Context (Get-AIOString 'lenguajes.phase_opt_install')
        }

        $bootUpdateResults = @()
        $bootLocalizationVerification = @()
        if ($UpdateBootWim -and (Test-Path -LiteralPath $bootWim -PathType Leaf)) {
            $script:AIOLangCurrentPhase = 'boot.wim'
            $bootUpdateResults = @(Update-AIOLangBootWim -BootWim $bootWim -Inventory $Inventory -Payloads $payloads -Locales $Locales -DefaultLocale $DefaultLocale -MediaRoot $MediaRoot -MountPath $mountBoot -ScratchPath $scratch -Cleanup:$Cleanup -ResetBase:$ResetBase)
            $bootChanged = @($bootUpdateResults | Where-Object { $_.Mode -ne 'NotModified' }).Count -gt 0
            if ($OptimizeWims -and $bootChanged) {
                $script:AIOLangCurrentPhase = (Get-AIOString 'lenguajes.phase_opt_boot')
                Rebuild-AIOLangWim -WimPath $bootWim -ScratchPath $scratch -Context (Get-AIOString 'lenguajes.phase_opt_boot') -Bootable
            }
            elseif ($OptimizeWims) {
                Write-AIOLangLog -Level INFO -Message 'Se omitio la reconstruccion de boot.wim porque ningun indice fue modificado.'
            }
            $setupResourcesOnly = @($bootUpdateResults | Where-Object { $_.Mode -eq 'SetupResourcesOnly' }).Count -gt 0
            $actualBootModes = [string[]]@($bootUpdateResults | Select-Object -ExpandProperty Mode -Unique)
            $configuration | Add-Member -MemberType NoteProperty -Name BootLocalizationMode -Value $(if ($actualBootModes.Count -gt 0) { $actualBootModes -join '+' } else { 'NotModified' }) -Force
            $script:AIOLangCurrentPhase = (Get-AIOString 'lenguajes.phase_verify_boot')
            $bootLocalizationVerification = @(Test-AIOLangBootWimLocalization -BootWim $bootWim -Locales $Locales -MountPath $mountBoot -ScratchPath $scratch -UpdateResults $bootUpdateResults -AllowSetupResourcesOnly:$setupResourcesOnly)
        }

        $script:AIOLangCurrentPhase = (Get-AIOString 'lenguajes.phase_verify')
        $verificationIndexes = if ($ExportSingleIndex -and $Indexes.Count -eq 1) { [int[]]@(1) } else { [int[]]$Indexes }
        $verification = Get-AIOLangMediaVerification -MediaRoot $MediaRoot -InstallWim $installImage -Locales $Locales -DefaultLocale $DefaultLocale -Indexes $verificationIndexes
        $missingPayload = @($verification.PayloadChecks | Where-Object { -not $_.SourcesFolder -or -not $_.SourcesPopulated })
        if ($missingPayload.Count -gt 0) {
            throw (Get-AIOString 'errors.e264' -FormatArgs @((@($missingPayload.Locale) -join ', ')))
        }
        if (-not $verification.LangIniPresent) { throw (Get-AIOString 'errors.e457') }
        if (@($verification.MissingLangIniLocales).Count -gt 0) {
            throw (Get-AIOString 'errors.e631' -FormatArgs @((@($verification.MissingLangIniLocales) -join ', ')))
        }
        if (-not $verification.DefaultInLangIni) {
            throw (Get-AIOString 'errors.e128' -FormatArgs @($DefaultLocale))
        }
        $failedLanguageChecks = @($verification.ImageLanguageChecks | Where-Object { -not $_.Complete })
        if ($failedLanguageChecks.Count -gt 0) {
            $details = @($failedLanguageChecks | ForEach-Object {
                "indice $($_.ImageIndex): $(@($_.MissingLanguages) -join ', ')"
            }) -join '; '
            throw (Get-AIOString 'errors.e362' -FormatArgs @($details))
        }

		Write-Host "`n=======================================================" -ForegroundColor DarkCyan
        Write-Host (Get-AIOString 'actualizaciones.summary_title') -ForegroundColor Cyan
        Write-Host "=======================================================" -ForegroundColor DarkCyan
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.summary_install_ok') -ForegroundColor Green
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.summary_setup_ok') -ForegroundColor Green
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.summary_langini_ok') -ForegroundColor Green
        if ($UpdateWinRE) { Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.summary_winre_ok') -ForegroundColor Green }
        if ($UpdateBootWim) {
            $resourcesOnlyCount = @($bootLocalizationVerification | Where-Object { $_.Mode -eq 'SetupResourcesOnly' }).Count
            $fontOnlyCount = @($bootLocalizationVerification | Where-Object { $_.Mode -eq 'FontSupportOnly' -and $_.Complete }).Count
            $eaVerifiedCount = @($bootLocalizationVerification | Where-Object {
                $_.PSObject.Properties['EastAsianFontVerification'] -and $null -ne $_.EastAsianFontVerification -and $_.EastAsianFontVerification.Complete
            }).Count
            if ($resourcesOnlyCount -gt 0) {
                Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.summary_selector_ok') -ForegroundColor Green
                if ($fontOnlyCount -gt 0 -or $eaVerifiedCount -gt 0) {
                    Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.summary_eafonts_ok') -ForegroundColor Green
                }
                Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_partial_warn') -ForegroundColor Yellow
            }
            else {
                Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.summary_boot_ok') -ForegroundColor Green
            }
        }
        if ($ExportSingleIndex -and $Indexes.Count -eq 1) { Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.summary_single_ok') -ForegroundColor Green }
        elseif ($OptimizeWims) { Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.summary_opt_ok') -ForegroundColor Green }
        Write-Host ""
        Add-AIOLangOperation -Phase (Get-AIOString 'lenguajes.phase_done') -Context (Get-AIOString 'lenguajes.op_ctx_post_suggestion') -State 'Info' -Details @{ Recommendation = (Get-AIOString 'lenguajes.op_rec_apply_updates') }

        $report = [pscustomobject]@{
            Status        = 'Success'
            Started       = $started.ToString('o')
            Finished      = (Get-Date).ToString('o')
            Configuration = $configuration
            BackupRoot    = $backup.Root
            Verification  = $verification
            BootUpdateResults = [object[]]$bootUpdateResults
            BootLocalizationVerification = [object[]]$bootLocalizationVerification
            Operations    = [object[]]@($script:AIOLangOperationLog)
        }
        $reportPaths = Export-AIOLangReport -Report $report
        Write-AIOLangLog -Level INFO -Message 'Integracion de idiomas completada y verificada.'
        Write-AIOLangLog -Level INFO -Message ("Optimizacion: HashCacheHits={0}; HashCacheMisses={1}; MetadataCacheHits={2}; RepositoryCacheHits={3}." -f $script:AIOLangOptimizationStats.HashCacheHits, $script:AIOLangOptimizationStats.HashCacheMisses, $script:AIOLangOptimizationStats.MetadataCacheHits, $script:AIOLangOptimizationStats.RepositoryCacheHits)
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.suggestion_l1') -ForegroundColor Cyan
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.suggestion_l2') -ForegroundColor Cyan
        $script:AIOLangLastTerminalState.Status = 'Success'
        $script:AIOLangLastTerminalState.Phase = (Get-AIOString 'lenguajes.phase_done')
        $script:AIOLangLastTerminalState.Message = (Get-AIOString 'lenguajes.msg_integration_ok')
        $script:AIOLangLastTerminalState.MediaRoot = $MediaRoot
        $script:AIOLangLastTerminalState.BackupRoot = $backup.Root
        $script:AIOLangLastTerminalState.ReportJson = $reportPaths.JsonPath
        $script:AIOLangLastTerminalState.ReportHtml = $reportPaths.HtmlPath
        $script:AIOLangLastTerminalState.MediaMutationStarted = [bool]$mediaMutationStarted
        $script:AIOLangLastTerminalState.RestorationStatus = (Get-AIOString 'actualizaciones.restore_status_none')
        $script:AIOLangLastTerminalState.RestorationState = 'None'
        $script:AIOLangLastTerminalState.CompletedTargets = [object[]]@($script:AIOLangOperationLog | Where-Object { $_.State -eq 'Success' } | Select-Object -ExpandProperty Context -Unique)
        return [pscustomobject]@{
            Success          = $true
            MediaRoot        = $MediaRoot
            InstallWim       = $installImage
            BackupRoot       = $backup.Root
            ReportJson       = $reportPaths.JsonPath
            ReportHtml       = $reportPaths.HtmlPath
            Verification     = $verification
            BootUpdateResults = [object[]]$bootUpdateResults
            BootLocalizationVerification = [object[]]$bootLocalizationVerification
        }
    }
    catch {
        $integrationError = $_
        $failedPhase = $script:AIOLangCurrentPhase
        $restorationStatus = Get-AIOString 'actualizaciones.restore_status_none'
        $restorationState = 'None'
        $mountsCleared = Clear-AIOLangMountedImages
        $diagnostic = $null
        try {
            $diagnostic = New-AIOLangDiagnosticBundle -ErrorRecord $integrationError -Configuration $configuration -BackupRoot $(if ($backup) { $backup.Root } else { $null }) -StartedAt $started -Phase $failedPhase -MediaMutationStarted ([bool]$mediaMutationStarted)
            $script:AIOLangLastDiagnosticPath = if ($diagnostic.ZipPath) { $diagnostic.ZipPath } else { $diagnostic.FolderPath }
            Write-AIOLangLog -Level ERROR -Message "Diagnostico automatico: $($script:AIOLangLastDiagnosticPath)"
            Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.auto_diag' $script:AIOLangLastDiagnosticPath) -ForegroundColor Yellow
        }
        catch {
            Write-AIOLangLog -Level WARN -Message "No se pudo generar el diagnostico automatico: $($_.Exception.Message)"
        }
        if ($backup -and $mediaMutationStarted -and -not $mountsCleared) {
            $restorationStatus = Get-AIOString 'actualizaciones.restore_status_pending_mounts'
            $restorationState = 'Pending'
            Write-AIOLangLog -Level WARN -Message "Restauracion aplazada. Se conserva el respaldo '$($backup.Root)' y la sesion '$script:AIOLangSessionRoot'."
        }
        elseif ($backup -and $mediaMutationStarted) {
            Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.fail_after_mutation') -ForegroundColor Yellow
            $shouldAutoRestore = $false
            try {
                $shouldAutoRestore = Read-AIOLangYesNo -Prompt (Get-AIOString 'lenguajes.yn_auto_restore') -Default $true
            }
            catch {
                $shouldAutoRestore = $false
            }
            if ($shouldAutoRestore) {
                try {
                    $script:AIOLangCurrentPhase = (Get-AIOString 'lenguajes.phase_recovery')
                    [void](Restore-AIOLangPreflightBackup -BackupRoot $backup.Root -MediaRoot $MediaRoot -Force)
                    Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.media_restored_ok') -ForegroundColor Green
                    $restorationStatus = Get-AIOString 'actualizaciones.restore_status_restored'
                    $restorationState = 'Restored'
                    Add-AIOLangOperation -Phase (Get-AIOString 'lenguajes.phase_recovery') -Context (Get-AIOString 'lenguajes.op_ctx_auto_restore') -State 'Success' -Details @{ BackupRoot = $backup.Root }
                }
                catch {
                    Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.auto_restore_err' $_.Exception.Message) -ForegroundColor Red
                    $restorationStatus = Get-AIOString 'actualizaciones.restore_status_failed' $_.Exception.Message
                    $restorationState = 'Failed'
                    Add-AIOLangOperation -Phase (Get-AIOString 'lenguajes.phase_recovery') -Context (Get-AIOString 'lenguajes.op_ctx_auto_restore') -State 'Failed' -Details $_.Exception.Message
                }
            }
            else {
                $restorationStatus = Get-AIOString 'actualizaciones.restore_status_declined'
                $restorationState = 'Declined'
            }
        }
        elseif ($backup) {
            Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.fail_before_mutation') -ForegroundColor Yellow
            Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.preflight_kept' $backup.Root) -ForegroundColor DarkGray
            $restorationStatus = Get-AIOString 'actualizaciones.restore_status_unmodified'
            $restorationState = 'Unmodified'
            Add-AIOLangOperation -Phase (Get-AIOString 'lenguajes.phase_recovery') -Context (Get-AIOString 'lenguajes.op_ctx_restore_not_req') -State 'Skipped' -Details @{ BackupRoot = $backup.Root; Reason = (Get-AIOString 'lenguajes.op_reason_fail_before_mut') }
        }

        $script:AIOLangLastTerminalState.Status = 'Failed'
        $script:AIOLangLastTerminalState.Phase = $failedPhase
        $script:AIOLangLastTerminalState.Message = $integrationError.Exception.Message
        $script:AIOLangLastTerminalState.MediaRoot = $MediaRoot
        $script:AIOLangLastTerminalState.BackupRoot = $(if ($backup) { $backup.Root } else { $null })
        $script:AIOLangLastTerminalState.DiagnosticPath = $script:AIOLangLastDiagnosticPath
        $script:AIOLangLastTerminalState.ReportJson = $(if ($diagnostic -and $diagnostic.Report) { $diagnostic.Report.JsonPath } else { $null })
        $script:AIOLangLastTerminalState.ReportHtml = $(if ($diagnostic -and $diagnostic.Report) { $diagnostic.Report.HtmlPath } else { $null })
        $script:AIOLangLastTerminalState.MediaMutationStarted = [bool]$mediaMutationStarted
        $script:AIOLangLastTerminalState.RestorationStatus = $restorationStatus
        $script:AIOLangLastTerminalState.RestorationState = $restorationState
        $script:AIOLangLastTerminalState.CompletedTargets = [object[]]@($script:AIOLangOperationLog | Where-Object { $_.State -eq 'Success' } | Select-Object -ExpandProperty Context -Unique)
        $script:AIOLangLastTerminalState.ErrorLine = $integrationError.InvocationInfo.ScriptLineNumber
        $script:AIOLangLastTerminalState.ErrorCode = $(if ($integrationError.InvocationInfo.Line) { $integrationError.InvocationInfo.Line.Trim() } else { $null })
        throw $integrationError
    }
    finally {
        $mountsCleared = Clear-AIOLangMountedImages
        if ($script:AIOLangSessionRoot -and (Test-Path -LiteralPath $script:AIOLangSessionRoot)) {
            if ($script:logDir -and (Test-Path -LiteralPath $script:logDir) -and $script:AIOLangDismTranscript -and (Test-Path -LiteralPath $script:AIOLangDismTranscript)) {
                $transcriptCopy = Join-Path $script:logDir ("Idiomas_{0}.log" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
                Copy-Item -LiteralPath $script:AIOLangDismTranscript -Destination $transcriptCopy -Force -ErrorAction SilentlyContinue
                $script:AIOLangLastPersistentLogPath = $transcriptCopy
                if ($script:AIOLangLastTerminalState) { $script:AIOLangLastTerminalState.LogPath = $transcriptCopy }
                Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.lang_log_lbl' $transcriptCopy) -ForegroundColor DarkGray
            }
            if ($mountsCleared) {
                Remove-Item -LiteralPath $script:AIOLangSessionRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
            else {
                Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.session_kept' $script:AIOLangSessionRoot) -ForegroundColor Yellow
                Write-AIOLangLog -Level WARN -Message "Limpieza aplazada: $script:AIOLangSessionRoot"
            }
        }
        if ($mountsCleared) {
            $script:AIOLangSessionRoot = $null
            $script:AIOLangDismTranscript = $null
        }
        $script:AIOLangCurrentPhase = if (Get-Command -Name Get-AIOString -ErrorAction SilentlyContinue) { Get-AIOString 'lenguajes.phase_init' } else { 'Inicialización' }
    }
}

function Start-AIOLangIntegrationWizard {
    [CmdletBinding()]
    param()

    $scanRoot = $null
    [void](Initialize-AIOLangTerminalState)
    $script:AIOLangCurrentPhase = (Get-AIOString 'lenguajes.phase_init')
    try {
        if (-not (Test-AIOLangAdministrator)) { throw (Get-AIOString 'errors.e082') }
        $adkInfo = Initialize-AIOLangServicingEnvironment
        Assert-AIOLangNoMountedImages

        $mediaRoot = Select-AIOLangFolder -Title (Get-AIOString 'pickers.lang_media_root')
        if (-not $mediaRoot) { return }
        $mediaRoot = (Resolve-Path -LiteralPath $mediaRoot -ErrorAction Stop).Path
        $script:AIOLangLastTerminalState.MediaRoot = $mediaRoot
        if (-not (Test-Path -LiteralPath (Join-Path $mediaRoot 'sources') -PathType Container)) { throw (Get-AIOString 'errors.e302') }
        $installImage = Get-AIOLangInstallImagePath -MediaRoot $mediaRoot
        $bootWim = Join-Path $mediaRoot 'sources\boot.wim'

        $defaultRepository = Join-Path $script:AIOLangApplicationRoot 'Lenguajes'
        $repositoryRoot = $null
        if (Test-Path -LiteralPath $defaultRepository -PathType Container) {
            Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.repo_detected' $defaultRepository) -ForegroundColor Cyan
            if (Read-AIOLangYesNo -Prompt (Get-AIOString 'lenguajes.yn_use_repo') -Default $true) { $repositoryRoot = $defaultRepository }
        }
        if (-not $repositoryRoot) {
            $repositoryRoot = Select-AIOLangFolder -Title (Get-AIOString 'pickers.lang_repo')
            if (-not $repositoryRoot) { return }
        }
        $repositoryRoot = (Resolve-Path -LiteralPath $repositoryRoot -ErrorAction Stop).Path

        $scanBase = if ($Script:Scratch_DIR -and (Test-Path -LiteralPath $Script:Scratch_DIR -PathType Container)) { $Script:Scratch_DIR } else { $env:TEMP }
        $scanRoot = Join-Path $scanBase ('AIOL_SCAN_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        Initialize-AIOLangDirectory -Path $scanRoot -Empty
        $script:AIOLangPackageMetadataCache = @{}
        $script:AIOLangImageServicingCache = @{}

        # Se obtiene primero la metadata de las imagenes. Asi el ADK se limita
        # desde el principio a la arquitectura, idiomas y builds realmente
        # requeridos, en lugar de inspeccionar miles de CAB de todo el Add-on.
        Write-Host (Get-AIOString 'lenguajes.reading_media') -ForegroundColor DarkCyan
        $images = @(Get-AIOLangImageMetadata -ImagePath $installImage -SkipServicingEvidence)
        $indexes = @(Select-AIOLangInstallIndexes -Images $images)
        Assert-AIOLangEditionLanguageSupport -Images $images -Indexes $indexes
        Assert-AIOLangProductFamilyConsistency -Images $images -Indexes $indexes
        $selectedImagesForChoice = @($images | Where-Object { [int]$_.ImageIndex -in $indexes })
        Set-AIOLangImageServicingMetadata -ImagePath $installImage -Images $selectedImagesForChoice
        $bootImages = if (Test-Path -LiteralPath $bootWim -PathType Leaf) { @(Get-AIOLangBootImageMetadata -BootWim $bootWim) } else { @() }
        $targetImagesForAdk = @($selectedImagesForChoice) + @($bootImages)
        $targetArchitecturesForAdk = [string[]]@($targetImagesForAdk | ForEach-Object {
            Convert-AIOLangArchitectureName -Architecture $_.Architecture
        } | Where-Object { $_ -and $_ -ne 'Unknown' } | Select-Object -Unique)
        $targetBuildsForAdk = [int[]]@($targetImagesForAdk | ForEach-Object { $_.Build; Get-AIOLangImageServicingBuilds -Image $_ } | Where-Object { $_ -gt 0 } | Sort-Object -Unique)

        $script:AIOLangAdkScanSummary = $null
        $adkInventoryError = $null
        $inventoryBuffer = New-Object System.Collections.Generic.List[object]
        $repositoryInventory = @(Get-AIOLangRepositoryInventory -RepositoryRoot $repositoryRoot -ScratchRoot (Join-Path $scanRoot 'Repositorio') -SourceName 'Repositorio')
        foreach ($item in $repositoryInventory) { [void]$inventoryBuffer.Add($item) }

        $adkInventory = @()
        if ($adkInfo.WinPERoot) {
            $repositoryLocales = [string[]]@($repositoryInventory | Where-Object {
                $_.Category -eq 'LanguagePack' -and $_.Locale -and
                ($targetArchitecturesForAdk.Count -eq 0 -or $_.Architecture -in $targetArchitecturesForAdk)
            } | Select-Object -ExpandProperty Locale -Unique)
            try {
                $adkInventoryParameters = @{
                    RepositoryRoot    = $adkInfo.WinPERoot
                    ScratchRoot       = (Join-Path $scanRoot 'ADK')
                    SourceName        = 'ADK WinPE'
                    LocalizedWinPEOnly = $true
                    LocaleFilter      = $repositoryLocales
                    ArchitectureFilter = $targetArchitecturesForAdk
                    TargetBuilds      = $targetBuildsForAdk
                    FastAdkProbe      = $true
                    AllowEmpty        = $true
                }
                $adkInventory = @(Get-AIOLangRepositoryInventory @adkInventoryParameters)
                foreach ($item in $adkInventory) { [void]$inventoryBuffer.Add($item) }
            }
            catch {
                $adkInventoryError = $_.Exception.Message
                Write-AIOLangLog -Level WARN -Message "No se pudo analizar el complemento WinPE detectado: $adkInventoryError"
                Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_scan_err' $adkInventoryError) -ForegroundColor Yellow
            }
        }

        $inventory = @(Merge-AIOLangLogicalInventory -Inventory ([object[]]$inventoryBuffer.ToArray()))

        Clear-Host
        Write-Host '=======================================================' -ForegroundColor Cyan
        Write-Host (Get-AIOString 'actualizaciones.preview_title') -ForegroundColor Cyan
        Write-Host '=======================================================' -ForegroundColor Cyan
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.preview_src' $mediaRoot) -ForegroundColor White
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.preview_repo' $repositoryRoot) -ForegroundColor White
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.preview_img' ([System.IO.Path]::GetFileName($installImage))) -ForegroundColor White
        Show-AIOLangAdkStatus -AdkInfo $adkInfo -MediaArchitectures $targetArchitecturesForAdk
        if ($adkInfo.WinPERoot) {
            $adkWinPeBuilds = @($adkInventory | Where-Object { $_.Build } | Select-Object -ExpandProperty Build -Unique | Sort-Object)
            $adkBuildText = if ($adkWinPeBuilds.Count -gt 0) { $adkWinPeBuilds -join ", " } else { 'N/D' }
            $adkLocales = [string[]]@($adkInventory | Where-Object { $_.Locale } | Select-Object -ExpandProperty Locale -Unique)
            $adkPreviewTargets = if ($bootImages.Count -gt 0) { $bootImages } else { $selectedImagesForChoice }
            $adkCompatibleInstall = if (@($adkInventory).Count -gt 0 -and $adkLocales.Count -gt 0) {
                @(Get-AIOLangCompatiblePackagesForTargets -Inventory $adkInventory -TargetImages $adkPreviewTargets -Locales $adkLocales -Category 'WinPE')
            }
            else {
                @()
            }
            $scanSummary = $script:AIOLangAdkScanSummary
            if ($adkInventoryError) {
                Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_inventory_err' $adkInventoryError) -ForegroundColor Yellow
            }
            elseif ($scanSummary -and $scanSummary.FullScanSkipped) {
                Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_inv_partial' $scanSummary.AnalyzedCount $scanSummary.CandidateCount $adkBuildText) -ForegroundColor White
                Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_inv_skip') -ForegroundColor DarkGray
            }
            else {
                $analyzedCount = if ($scanSummary) { $scanSummary.AnalyzedCount } else { @($adkInventory).Count }
                Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_inv_full' $analyzedCount $adkBuildText) -ForegroundColor White
            }
            if (-not $adkInventoryError) {
                Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_compat_count' (@($adkCompatibleInstall).Count)) -ForegroundColor White
            }
        }
        Write-Host ''
        Show-AIOLangInventorySummary -Inventory $inventory -TargetImages $selectedImagesForChoice

        $locales = Select-AIOLangLocales -Inventory $inventory -TargetImages $selectedImagesForChoice -BootImages $bootImages
        $coverage = Assert-AIOLangPackageCoverage -Inventory $inventory -Images $images -Indexes $indexes -Locales $locales -BootImages $bootImages
        $defaultLocale = Select-AIOLangDefaultLocale -SelectedImages $coverage.Images -SelectedLocales $locales

        # Microsoft: "Use languages from the Languages and Optional Features
        # ISO, not from the Windows 10 ADK, to localize WinRE." El ADK solo es
        # fuente valida para boot.wim/Setup; winre.wim solo debe tomar CAB
        # WinPE del repositorio del usuario (LOF ISO).
        $winReWinPEInventory = @($inventory | Where-Object {
            $pkgSource = if ($_.PSObject.Properties['Source']) { $_.Source } else { 'Repositorio' }
            $_.Category -ne 'WinPE' -or ($pkgSource -ne 'ADK WinPE')
        })

        $relevantFod = @()
        $winRePackages = @()
        foreach ($image in $coverage.Images) {
            $relevantFod += @(Get-AIOLangPackagesForImage -Inventory $inventory -Image $image -Locales $locales -Category 'LanguageFOD')
            $winRePackages += @(Get-AIOLangPackagesForImage -Inventory $winReWinPEInventory -Image $image -Locales $locales -Category 'WinPE')
        }
        $relevantFod = @($relevantFod | Sort-Object FilePath -Unique)
        $winRePackages = @($winRePackages | Sort-Object FilePath -Unique)
        $winReLocalizationPlan = Get-AIOLangWinPELocalizationMode -Inventory $winReWinPEInventory -TargetImages $coverage.Images -Locales $locales

        $bootPackages = @()
        foreach ($bootImage in $bootImages) {
            $bootPackages += @(Get-AIOLangPackagesForImage -Inventory $inventory -Image $bootImage -Locales $locales -Category 'WinPE')
        }
        $bootPackages = @($bootPackages | Sort-Object FilePath -Unique)
        $bootLocalizationPlan = if ($bootImages.Count -gt 0) { Get-AIOLangWinPELocalizationMode -Inventory $inventory -TargetImages $bootImages -Locales $locales } else { [pscustomobject]@{ Mode = 'NotAvailable'; Complete = $false; MissingBase = [string[]]@(); MissingFontSupport = [string[]]@() } }
        $relevantWinPE = @($winRePackages + $bootPackages | Sort-Object FilePath -Unique)

        $winPeCompatibility = @()
        $winPeCompatibility += @(Get-AIOLangWinPECompatibilityReport -Inventory $inventory -TargetImages $coverage.Images -Locales $locales -Context 'winre.wim' -ExcludeAdkSource)
        if ($bootImages.Count -gt 0) {
            $winPeCompatibility += @(Get-AIOLangWinPECompatibilityReport -Inventory $inventory -TargetImages $bootImages -Locales $locales -Context 'boot.wim')
        }

        $winPeMismatchReports = @($winPeCompatibility | Where-Object {
            $null -ne $_ -and $_.PSObject.Properties['CompatibleCount'] -and [int]$_.CompatibleCount -eq 0
        })

        Write-Host (Get-AIOString 'actualizaciones.config_header') -ForegroundColor Yellow
        if ($winPeMismatchReports.Count -gt 0) {
            Show-AIOLangWinPECompatibilityDiagnostics -Reports $winPeMismatchReports -RepositoryRoot $repositoryRoot -AdkInfo $adkInfo
        }

        $integrateFod = $false
        if ($relevantFod.Count -gt 0) {
            $integrateFod = Read-AIOLangYesNo -Prompt (Get-AIOString 'lenguajes.yn_integrate_fod' $relevantFod.Count) -Default $true
        }
        else { Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.skip_no_fod') -ForegroundColor DarkGray }

        $updateWinRE = $false
        if ($winRePackages.Count -gt 0 -and $winReLocalizationPlan.Complete) {
            $updateWinRE = Read-AIOLangYesNo -Prompt (Get-AIOString 'lenguajes.yn_update_winre' $winRePackages.Count) -Default $true
        }
        else {
            if ($winRePackages.Count -gt 0 -and -not $winReLocalizationPlan.Complete) {
                if (@($winReLocalizationPlan.MissingBase).Count -gt 0) {
                    Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winre_missing_lp' (@($winReLocalizationPlan.MissingBase) -join ', ')) -ForegroundColor DarkGray
                }
                if (@($winReLocalizationPlan.MissingFontSupport).Count -gt 0) {
                    Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winre_missing_fonts' (@($winReLocalizationPlan.MissingFontSupport) -join ', ')) -ForegroundColor DarkGray
                }
            }
            Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.no_winpe_for_winre') -ForegroundColor DarkGray
        }

        $updateBootWim = $false
        if (-not (Test-Path -LiteralPath $bootWim -PathType Leaf)) {
            Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.no_boot_wim') -ForegroundColor DarkGray
        }
        elseif ([string]$bootLocalizationPlan.Mode -eq 'FullWinPE') {
            $updateBootWim = Read-AIOLangYesNo -Prompt (Get-AIOString 'lenguajes.yn_update_boot' $bootPackages.Count) -Default $true
        }
        else {
            Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.setup_res_only_hdr') -ForegroundColor Yellow
            Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.setup_res_only_install') -ForegroundColor DarkYellow
            Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.setup_res_only_boot') -ForegroundColor DarkYellow
            if (@($locales | Where-Object { Test-AIOLangEastAsianLocale -Locale $_ }).Count -gt 0) { Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.setup_res_only_ea') -ForegroundColor DarkYellow }
            Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.setup_res_only_winre') -ForegroundColor DarkYellow
            if (@($bootLocalizationPlan.MissingBase).Count -gt 0) { Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.boot_missing_lp' (@($bootLocalizationPlan.MissingBase) -join ', ')) -ForegroundColor DarkGray }
            if (@($bootLocalizationPlan.MissingFontSupport).Count -gt 0) { Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.boot_missing_fonts' (@($bootLocalizationPlan.MissingFontSupport) -join ', ')) -ForegroundColor DarkGray }
            $updateBootWim = $true
            Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.setup_res_only_auto') -ForegroundColor DarkCyan
        }

        if ($relevantWinPE.Count -eq 0 -and $adkInfo.WinPERoot -and $winPeMismatchReports.Count -eq 0) {
            # Ruta de respaldo: no depende del objeto de diagnostico. Esto evita mensajes
            # vacios si una fuente no devuelve filas de compatibilidad.
            $requiredTargetImages = @($coverage.Images) + @($bootImages)
            $targetArchitectures = @($requiredTargetImages | Where-Object { $null -ne $_ } | ForEach-Object {
                Convert-AIOLangArchitectureName -Architecture $_.Architecture
            } | Where-Object { $_ } | Select-Object -Unique)
            $referenceBuilds = @($inventory | Where-Object {
                $_.Supported -and $_.Locale -in $locales -and
                $_.Category -in @('LanguagePack', 'LanguageFOD') -and
                ($targetArchitectures.Count -eq 0 -or $_.Architecture -in $targetArchitectures) -and
                $null -ne $_.Build
            } | Select-Object -ExpandProperty Build -Unique | Sort-Object)
            $requiredFamilies = @(Get-AIOLangBuildFamiliesFromImages -Images $requiredTargetImages -ReferenceBuilds $referenceBuilds)
            $availableWinPePackages = @($inventory | Where-Object {
                $_.Category -eq 'WinPE' -and $_.Supported -and $_.Locale -in $locales -and
                ($targetArchitectures.Count -eq 0 -or $_.Architecture -in $targetArchitectures)
            })
            $availableFamilies = @(Get-AIOLangBuildFamiliesFromPackages -Packages $availableWinPePackages)

            $requiredText = if ($requiredFamilies.Count -gt 0) { $requiredFamilies -join ', ' } else { 'N/D' }
            $availableText = if ($availableFamilies.Count -gt 0) { $availableFamilies -join ', ' } else { 'N/D' }
            Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.winpe_not_applicable' $requiredText $availableText) -ForegroundColor Yellow
        }

        $cleanup = Read-AIOLangYesNo -Prompt (Get-AIOString 'lenguajes.yn_cleanup') -Default $true
        $resetBase = $false
        if ($cleanup) { $resetBase = Read-AIOLangYesNo -Prompt (Get-AIOString 'lenguajes.yn_resetbase') -Default $false }
        $optimizeWims = Read-AIOLangYesNo -Prompt (Get-AIOString 'lenguajes.yn_optimize_wims') -Default $true
        $exportSingle = ($indexes.Count -eq 1)
        if ($exportSingle) { Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.single_idx_auto') -ForegroundColor DarkCyan }

        Write-Host "`n=======================================================" -ForegroundColor DarkCyan
        Write-Host (Get-AIOString 'actualizaciones.plan_title') -ForegroundColor Cyan
        Write-Host '=======================================================' -ForegroundColor DarkCyan
        Write-AIOLangWrappedHost (Get-AIOString 'actualizaciones.plan_indexes' ($indexes -join ', ')) -ForegroundColor White
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.plan_langs' ($locales -join ', ')) -ForegroundColor White
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.plan_default' $defaultLocale) -ForegroundColor White
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.plan_fod' $integrateFod $relevantFod.Count) -ForegroundColor White
        $adkInstalledForPlan = if ($adkInfo.PSObject.Properties['AdkInstalled']) { [bool]$adkInfo.AdkInstalled } else { [bool]$adkInfo.Detected }
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.plan_adk' $adkInstalledForPlan) -ForegroundColor White
        $compatibleWinPeCount = @($relevantWinPE).Count
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.plan_winpe_src' ([bool]$adkInfo.WinPERoot) (@($adkInventory).Count) $compatibleWinPeCount) -ForegroundColor White
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.plan_winre' $updateWinRE $winRePackages.Count) -ForegroundColor White
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.plan_boot' $updateBootWim $bootPackages.Count) -ForegroundColor White
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.plan_boot_mode' $bootLocalizationPlan.Mode) -ForegroundColor White
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.plan_dism' $adkInfo.ActiveDismSource $adkInfo.ActiveDismVersion) -ForegroundColor White
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.plan_cleanup' $cleanup $resetBase) -ForegroundColor White
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.plan_optimize' $optimizeWims) -ForegroundColor White
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.plan_single' $exportSingle) -ForegroundColor White
        Write-AIOLangWrappedHost (Get-AIOString 'lenguajes.plan_backup') -ForegroundColor White
        Write-Host ''
        $startItems = @(
            @{ Value = 'I'; Label = (Get-AIOString 'actualizaciones.start_opt'); Color = 'Green'; SpaceAfter = $true }
        )
        $start = ([string](Show-AIOConsoleMenu -Items $startItems -AllowBack -BackValue 'V')).Trim().ToUpperInvariant()
        if ($start -ne 'I') {
            $script:AIOLangLastTerminalState.Status = 'Cancelled'
            $script:AIOLangLastTerminalState.Phase = (Get-AIOString 'lenguajes.phase_plan_confirm')
            $script:AIOLangLastTerminalState.Message = (Get-AIOString 'lenguajes.msg_cancelled_no_changes')
            Show-AIOLangTerminalSummary -Status Cancelled -Message $script:AIOLangLastTerminalState.Message
            Wait-AIOLangUser
            return
        }

        $result = Invoke-AIOLangMediaIntegration -MediaRoot $mediaRoot -RepositoryRoot $repositoryRoot -Inventory $inventory -Images $images -Indexes $indexes -Locales $locales -DefaultLocale $defaultLocale -IntegrateFod:$integrateFod -UpdateWinRE:$updateWinRE -UpdateBootWim:$updateBootWim -Cleanup:$cleanup -ResetBase:$resetBase -ExportSingleIndex:$exportSingle -OptimizeWims:$optimizeWims

        Show-AIOLangTerminalSummary -Status Success -Message (Get-AIOString 'lenguajes.msg_integration_ok')
        Wait-AIOLangUser
    }
    catch {
        $errorLine = $_.InvocationInfo.ScriptLineNumber
        $errorCode = if ($_.InvocationInfo.Line) { $_.InvocationInfo.Line.Trim() } else { '' }
        if (-not $script:AIOLangLastTerminalState) { [void](Initialize-AIOLangTerminalState) }
        $script:AIOLangLastTerminalState.Status = 'Failed'
        $initPhaseText = Get-AIOString 'lenguajes.phase_init'
        if (-not $script:AIOLangLastTerminalState.Phase -or $script:AIOLangLastTerminalState.Phase -in @('Inicializacion', 'Inicialización', $initPhaseText)) {
            $script:AIOLangLastTerminalState.Phase = $script:AIOLangCurrentPhase
        }
        $script:AIOLangLastTerminalState.Message = $_.Exception.Message
        $script:AIOLangLastTerminalState.ErrorLine = $errorLine
        $script:AIOLangLastTerminalState.ErrorCode = $errorCode
        if ($script:AIOLangLastDiagnosticPath) { $script:AIOLangLastTerminalState.DiagnosticPath = $script:AIOLangLastDiagnosticPath }
        if ($script:AIOLangLastPersistentLogPath) { $script:AIOLangLastTerminalState.LogPath = $script:AIOLangLastPersistentLogPath }
        Write-AIOLangLog -Level ERROR -Message $_.Exception.Message
        if ($errorLine) { Write-AIOLangLog -Level ERROR -Message "Linea ${errorLine}: $errorCode" }
        Show-AIOLangTerminalSummary -Status Failed -Message $_.Exception.Message
        Wait-AIOLangUser
    }
    finally {
        if ($scanRoot -and (Test-Path -LiteralPath $scanRoot)) { Remove-Item -LiteralPath $scanRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Show-LanguageIntegrator-Menu {
    [CmdletBinding()]
    param()

    while ($true) {
        Clear-Host
        Write-Host '=======================================================' -ForegroundColor Cyan
        Write-Host (Get-AIOString 'lenguajes.menu_title') -ForegroundColor Cyan
        Write-Host '=======================================================' -ForegroundColor Cyan
        Write-Host ''
        $langMenuItems = @(
            @{
                Value      = '1'
                Label      = (Get-AIOString 'lenguajes.menu_opt1')
                Color      = 'Green'
                Details    = @(@{ Text = (Get-AIOString 'lenguajes.menu_opt1_desc'); Color = 'Gray' })
                SpaceAfter = $true
            }
            @{
                Value      = '2'
                Label      = (Get-AIOString 'lenguajes.menu_opt2')
                Color      = 'Yellow'
                Details    = @(@{ Text = (Get-AIOString 'lenguajes.menu_opt2_desc'); Color = 'Gray' })
                SpaceAfter = $true
            }
        )
        $choice = ([string](Show-AIOConsoleMenu -Items $langMenuItems -AllowBack -BackValue 'V' -MenuId 'LanguageIntegratorMenu')).Trim().ToUpperInvariant()
        switch ($choice) {
            '1' { Start-AIOLangIntegrationWizard }
            '2' { Show-AIOLangRestoreMenu }
            'V' { return }
            default {
                Write-Host (Get-AIOString 'common.invalid_option') -ForegroundColor Red
                Start-Sleep -Seconds 1
            }
        }
    }
}

function LanguagePack-Menu {
    [CmdletBinding()]
    param()

    Show-LanguageIntegrator-Menu
}
