<#
AdminImagenOffline - Modulo de Diagnostico Offline de Sysprep (Pure PowerShell)
Copyright (C) 2025-2026 SOFTMAXTER
Licensed under GNU GPL v3.0 or later.
#>

# ==============================================================================
# HELPERS DE CONSOLA, REGISTRO Y LOCALIZACION
# ==============================================================================

function Write-AIOSysprepWrappedHost {
    param(
        [Parameter(Position = 0)]
        [AllowEmptyString()]
        [string[]]$Text = @(''),
        [string]$ForegroundColor = ''
    )
    if (Get-Command -Name 'Write-AIOWrappedHost' -ErrorAction SilentlyContinue) {
        if (-not [string]::IsNullOrWhiteSpace($ForegroundColor)) {
            Write-AIOWrappedHost -Text $Text -ForegroundColor $ForegroundColor
        } else {
            Write-AIOWrappedHost -Text $Text
        }
        return
    }
    foreach ($line in @($Text)) {
        if (-not [string]::IsNullOrWhiteSpace($ForegroundColor)) {
            Write-Host $line -ForegroundColor $ForegroundColor
        } else {
            Write-Host $line
        }
    }
}

function Write-AIOSysprepWrappedWarning {
    param(
        [Parameter(Position = 0)]
        [AllowEmptyString()]
        [string]$Text = ''
    )
    if (Get-Command -Name 'Write-AIOWrappedWarning' -ErrorAction SilentlyContinue) {
        Write-AIOWrappedWarning -Text $Text
        return
    }
    Write-Warning $Text
}

function Write-AIOSysprepLog {
    param(
        [string]$LogLevel = 'INFO',
        [string]$Message = ''
    )
    if (Get-Command -Name 'Write-Log' -ErrorAction SilentlyContinue) {
        Write-Log -LogLevel $LogLevel -Message $Message
    }
}

function New-AIOSysprepFinding {
    param(
        [Parameter(Mandatory = $true)][string]$CheckId,
        [Parameter(Mandatory = $true)][string]$Category,
        [Parameter(Mandatory = $true)][ValidateSet('OK', 'Info', 'Warning', 'Blocker')][string]$Severity,
        [Parameter(Mandatory = $true)][string]$Title,
        [Parameter(Mandatory = $true)][string]$Summary,
        [string[]]$Details = @(),
        [string]$Recommendation = '',
        [string]$RepairId = ''
    )
    return [PSCustomObject]@{
        CheckId        = $CheckId
        Category       = $Category
        Severity       = $Severity
        Title          = $Title
        Summary        = $Summary
        Details        = @($Details | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        Recommendation = $Recommendation
        RepairId       = $RepairId
    }
}

function Test-AIOSysprepRegistryKeyExists {
    param([Parameter(Mandatory = $true)][string]$SubKeyPath)
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($SubKeyPath, $false)
        return ($null -ne $key)
    } catch {
        return $false
    } finally {
        if ($null -ne $key) { $key.Dispose() }
    }
}

function Get-AIOSysprepRegistryValue {
    param(
        [Parameter(Mandatory = $true)][string]$SubKeyPath,
        [Parameter(Mandatory = $true)][string]$ValueName
    )
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($SubKeyPath, $false)
        if ($null -eq $key) {
            return [PSCustomObject]@{ KeyExists = $false; ValueExists = $false; Value = $null }
        }
        $names = @($key.GetValueNames())
        $matchedName = $names | Where-Object { $_ -ieq $ValueName } | Select-Object -First 1
        if ($null -eq $matchedName -and $ValueName -ne '') {
            return [PSCustomObject]@{ KeyExists = $true; ValueExists = $false; Value = $null }
        }
        $rawVal = $key.GetValue($ValueName, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $hasVal = ($null -ne $rawVal)
        return [PSCustomObject]@{ KeyExists = $true; ValueExists = $hasVal; Value = $rawVal }
    } catch {
        return [PSCustomObject]@{ KeyExists = $false; ValueExists = $false; Value = $null }
    } finally {
        if ($null -ne $key) { $key.Dispose() }
    }
}

function Get-AIOSysprepRegistrySubKeyNames {
    param([Parameter(Mandatory = $true)][string]$SubKeyPath)
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($SubKeyPath, $false)
        if ($null -eq $key) { return @() }
        return @($key.GetSubKeyNames())
    } catch {
        return @()
    } finally {
        if ($null -ne $key) { $key.Dispose() }
    }
}

function Assert-AIOSysprepOfflineHivePath {
    param([Parameter(Mandatory = $true)][string]$SubKeyPath)
    $allowed = $SubKeyPath -match '^(?i)(OfflineSystem\\|OfflineSoftware\\|OfflineDefaultUser\\|OfflineUser\\|OfflineUserClasses\\|AIO_SysprepTest_)'
    if (-not $allowed) {
        throw (Get-AIOString 'sysprep.err_invalid_offline_hive' $SubKeyPath)
    }
}

function ConvertTo-AIOSysprepInt {
    param(
        [AllowNull()]$Value,
        [int]$Default = 0
    )
    if ($null -eq $Value) { return $Default }
    if ($Value -is [int]) { return $Value }
    $parsed = 0
    if ([int]::TryParse([string]$Value, [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) {
        return $parsed
    }
    return $Default
}

function Set-AIOSysprepRegistryDword {
    param(
        [Parameter(Mandatory = $true)][string]$SubKeyPath,
        [Parameter(Mandatory = $true)][string]$ValueName,
        [Parameter(Mandatory = $true)][int]$Value
    )
    Assert-AIOSysprepOfflineHivePath -SubKeyPath $SubKeyPath
    if (Get-Command -Name 'Unlock-Single-Key' -ErrorAction SilentlyContinue) {
        Unlock-Single-Key -SubKeyPath $SubKeyPath
    }
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.CreateSubKey($SubKeyPath, [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree)
        if ($null -eq $key) { return $false }
        $key.SetValue($ValueName, $Value, [Microsoft.Win32.RegistryValueKind]::DWord)
        return $true
    } finally {
        if ($null -ne $key) { $key.Dispose() }
    }
}

function Remove-AIOSysprepRegistryValues {
    param(
        [Parameter(Mandatory = $true)][string]$SubKeyPath,
        [Parameter(Mandatory = $true)][string[]]$ValueNames
    )
    Assert-AIOSysprepOfflineHivePath -SubKeyPath $SubKeyPath
    $key = $null
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($SubKeyPath, $true)
        if ($null -eq $key) { return $false }
        foreach ($vName in $ValueNames) {
            $existing = $key.GetValue($vName, $null)
            if ($null -ne $existing) {
                $key.DeleteValue($vName, $false)
            }
        }
        return $true
    } finally {
        if ($null -ne $key) { $key.Dispose() }
    }
}

function Get-AIOSysprepMountLogDir {
    if ($Script:logDir -and -not [string]::IsNullOrWhiteSpace($Script:logDir)) {
        return $Script:logDir
    }
    if ($PSScriptRoot) {
        $rootParent = Split-Path -Parent $PSScriptRoot
        return (Join-Path $rootParent 'Logs')
    }
    return (Join-Path (Get-Location).Path 'Logs')
}

# ==============================================================================
# PARSER DE LOGS PANTHER / UNATTENDGC OFFLINE
# ==============================================================================

function Read-AIOSysprepPantherLogs {
    <#
    .SYNOPSIS
        Analiza los logs offline de Sysprep Panther y UnattendGC en una imagen montada.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$MountDir
    )

    $relPaths = @(
        'Windows\System32\Sysprep\Panther\setuperr.log',
        'Windows\System32\Sysprep\Panther\setupact.log',
        'Windows\System32\Sysprep\Panther\IE\setuperr.log',
        'Windows\Panther\setuperr.log',
        'Windows\Panther\UnattendGC\setuperr.log'
    )

    $inspectedFiles = New-Object 'System.Collections.Generic.List[object]'
    $appxBlockers = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $errorCodes = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $failingProviders = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $errorExcerpts = New-Object 'System.Collections.Generic.List[string]'

    $hasSysprepErrorLog = $false
    $totalErrorLines = 0
    $maxExcerpts = 15

    foreach ($rel in $relPaths) {
        $fullPath = Join-Path $MountDir $rel
        if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
            $inspectedFiles.Add([PSCustomObject]@{
                RelativePath = $rel
                Exists       = $false
                SizeBytes    = 0
                ErrorLines   = 0
            })
            continue
        }

        $fileInfo = Get-Item -LiteralPath $fullPath -ErrorAction SilentlyContinue
        $sizeBytes = if ($fileInfo) { [long]$fileInfo.Length } else { 0 }
        $isErrFile = ($rel -match 'setuperr\.log$')
        $fileErrCount = 0

        try {
            $lines = [System.IO.File]::ReadAllLines($fullPath)
        } catch {
            $lines = @()
        }

        if ($isErrFile -and $lines.Count -gt 0 -and ($rel -like 'Windows\System32\Sysprep\Panther\*')) {
            $hasSysprepErrorLog = $true
        }

        foreach ($line in $lines) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }

            $isConfirmedErr = $isErrFile -or ($line -match '\bError\b.*SYSPRP|\bSYSPRP\b.*\bError\b|\bError\b\s+\[')
            if (-not $isConfirmedErr) { continue }

            $fileErrCount++
            $totalErrorLines++
            if ($errorExcerpts.Count -lt $maxExcerpts) {
                $cleanLine = $line.Trim()
                if ($cleanLine.Length -gt 220) { $cleanLine = $cleanLine.Substring(0, 217) + '...' }
                $errorExcerpts.Add("[$rel] $cleanLine")
            }

            $hexMatches = [regex]::Matches($line, '0x[0-9a-fA-F]{6,8}')
            foreach ($hm in $hexMatches) {
                if ($hm.Value -ine '0x00000000') {
                    [void]$errorCodes.Add($hm.Value.ToLowerInvariant())
                }
            }

            if ($line -match '(?i)0x80073cf2|Package\s+([^\s]+)\s+was\s+installed\s+for\s+a\s+user') {
                $pkgCap = if ($Matches.ContainsKey(1)) { [string]$Matches[1] } else { '' }
                $pkgMatches = [regex]::Matches($line, '\b([A-Za-z0-9][A-Za-z0-9\.\-_]+_[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+_[A-Za-z0-9]+__[a-z0-9]{13})\b')
                foreach ($pm in $pkgMatches) {
                    if (-not [string]::IsNullOrWhiteSpace($pm.Groups[1].Value)) {
                        [void]$appxBlockers.Add($pm.Groups[1].Value)
                    }
                }
                if (-not [string]::IsNullOrWhiteSpace($pkgCap) -and ($pkgCap -match '_')) {
                    [void]$appxBlockers.Add($pkgCap)
                }
            }

            $provMatches = [regex]::Matches($line, '(?i)\b(Sysprep_[A-Za-z0-9_]+|BitLocker|WinRE|ActionQueue|Unattend[A-Za-z0-9_]*)\b')
            foreach ($prm in $provMatches) {
                [void]$failingProviders.Add($prm.Groups[1].Value)
            }
        }

        $inspectedFiles.Add([PSCustomObject]@{
            RelativePath = $rel
            Exists       = $true
            SizeBytes    = $sizeBytes
            ErrorLines   = $fileErrCount
        })
    }

    return [PSCustomObject]@{
        InspectedFiles     = $inspectedFiles.ToArray()
        ExistingFilesCount = @($inspectedFiles | Where-Object { $_.Exists }).Count
        HasSysprepErrorLog = $hasSysprepErrorLog
        TotalErrorLines    = $totalErrorLines
        AppxBlockers       = @($appxBlockers)
        ErrorCodes         = @($errorCodes)
        FailingProviders   = @($failingProviders)
        ErrorExcerpts      = $errorExcerpts.ToArray()
    }
}

# ==============================================================================
# MOTOR DE DIAGNOSTICO OFFLINE DE SYSPREP (10 COMPROBACIONES)
# ==============================================================================

function Resolve-AIOSysprepSetupState {
    <#
    .SYNOPSIS
        Evalua ImageState, GeneralizationState, CleanupState y banderas de Setup offline.
    #>
    [CmdletBinding()]
    param(
        [string]$ImageState = 'N/A',
        [string]$GeneralizationState = 'N/A',
        [string]$CleanupState = 'N/A',
        [int]$UpgradeFlag = 0,
        [int]$SystemSetupInProgress = 0,
        [int]$OobeInProgress = 0,
        [int]$SetupPhase = 0,
        [string]$StateIniValue = ''
    )

    $imgNorm = if ([string]::IsNullOrWhiteSpace($ImageState)) { 'N/A' } else { $ImageState.Trim() }
    $genNorm = if ([string]::IsNullOrWhiteSpace($GeneralizationState)) { 'N/A' } else { $GeneralizationState.Trim() }
    $iniNorm = if ([string]::IsNullOrWhiteSpace($StateIniValue)) { '' } else { $StateIniValue.Trim() }

    if ($UpgradeFlag -eq 1) {
        return [PSCustomObject]@{
            Severity          = 'Blocker'
            SummaryKey        = 'sysprep.chk_setup_blocker_upgrade'
            SummaryArgs       = @($imgNorm, $genNorm, $UpgradeFlag, $SystemSetupInProgress)
            RecommendationKey = 'sysprep.chk_setup_rec_upgrade'
            RepairId          = 'CLEAR_UPGRADE_FLAG'
        }
    }

    if ($imgNorm -in @('IMAGE_STATE_UNDEPLOYABLE', 'IMAGE_STATE_DISKS_UNDEPLOYABLE')) {
        return [PSCustomObject]@{
            Severity          = 'Blocker'
            SummaryKey        = 'sysprep.chk_setup_blocker_undeployable'
            SummaryArgs       = @($imgNorm, $genNorm, $SystemSetupInProgress)
            RecommendationKey = 'sysprep.chk_setup_rec_undeployable'
            RepairId          = ''
        }
    }

    if ($imgNorm -eq 'IMAGE_STATE_COMPLETE' -and $SystemSetupInProgress -ne 0) {
        return [PSCustomObject]@{
            Severity          = 'Blocker'
            SummaryKey        = 'sysprep.chk_setup_blocker_stuck'
            SummaryArgs       = @($imgNorm, $SystemSetupInProgress)
            RecommendationKey = 'sysprep.chk_setup_rec_stuck'
            RepairId          = ''
        }
    }

    if ($imgNorm -in @('IMAGE_STATE_SPECIALIZE_RESEAL_TO_OOBE', 'IMAGE_STATE_SPECIALIZE_RESEAL_TO_AUDIT')) {
        return [PSCustomObject]@{
            Severity          = 'Warning'
            SummaryKey        = 'sysprep.chk_setup_warn_specialized'
            SummaryArgs       = @($imgNorm, $genNorm)
            RecommendationKey = 'sysprep.chk_setup_rec_specialized'
            RepairId          = ''
        }
    }

    if ($imgNorm -eq 'IMAGE_STATE_GENERALIZE_RESEAL_TO_AUDIT') {
        return [PSCustomObject]@{
            Severity          = 'Warning'
            SummaryKey        = 'sysprep.chk_setup_warn_audit'
            SummaryArgs       = @($imgNorm, $genNorm)
            RecommendationKey = 'sysprep.chk_setup_rec_audit'
            RepairId          = ''
        }
    }

    if ($imgNorm -eq 'IMAGE_STATE_GENERALIZE_RESEAL_TO_OOBE' -and $genNorm -eq '3') {
        return [PSCustomObject]@{
            Severity          = 'Warning'
            SummaryKey        = 'sysprep.chk_setup_warn_gen3'
            SummaryArgs       = @($imgNorm, $genNorm)
            RecommendationKey = 'sysprep.chk_setup_rec_gen3'
            RepairId          = ''
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($iniNorm) -and $imgNorm -ne 'N/A' -and (-not [string]::Equals($iniNorm, $imgNorm, [System.StringComparison]::OrdinalIgnoreCase))) {
        return [PSCustomObject]@{
            Severity          = 'Warning'
            SummaryKey        = 'sysprep.chk_setup_warn_mismatch'
            SummaryArgs       = @($imgNorm, $iniNorm)
            RecommendationKey = 'sysprep.chk_setup_rec_mismatch'
            RepairId          = ''
        }
    }

    if ($imgNorm -eq 'N/A' -or ($imgNorm -notin @('IMAGE_STATE_GENERALIZE_RESEAL_TO_OOBE', 'IMAGE_STATE_COMPLETE'))) {
        return [PSCustomObject]@{
            Severity          = 'Warning'
            SummaryKey        = 'sysprep.chk_setup_warn_unknown'
            SummaryArgs       = @($imgNorm, $genNorm)
            RecommendationKey = 'sysprep.chk_setup_rec_unknown'
            RepairId          = ''
        }
    }

    if ($imgNorm -eq 'IMAGE_STATE_GENERALIZE_RESEAL_TO_OOBE' -and $SystemSetupInProgress -eq 0 -and $OobeInProgress -eq 0) {
        return [PSCustomObject]@{
            Severity          = 'Warning'
            SummaryKey        = 'sysprep.chk_setup_warn_oobe_flags'
            SummaryArgs       = @($imgNorm, $SystemSetupInProgress, $OobeInProgress)
            RecommendationKey = 'sysprep.chk_setup_rec_oobe_flags'
            RepairId          = ''
        }
    }

    if ($imgNorm -eq 'IMAGE_STATE_GENERALIZE_RESEAL_TO_OOBE') {
        return [PSCustomObject]@{
            Severity          = 'OK'
            SummaryKey        = 'sysprep.chk_setup_ok_oobe'
            SummaryArgs       = @($imgNorm, $genNorm, $SystemSetupInProgress)
            RecommendationKey = ''
            RepairId          = ''
        }
    }

    return [PSCustomObject]@{
        Severity          = 'OK'
        SummaryKey        = 'sysprep.chk_setup_ok_complete'
        SummaryArgs       = @($imgNorm, $genNorm)
        RecommendationKey = ''
        RepairId          = ''
    }
}

function Invoke-AIOSysprepOfflineDiagnostics {
    <#
    .SYNOPSIS
        Ejecuta el diagnostico completo de preparacion para Sysprep en una imagen offline montada.
    #>
    [CmdletBinding()]
    param(
        [string]$MountDir,
        [string]$ImagePath,
        [string]$ImageIndex,
        [int]$MountMode = 0,
        [switch]$SkipHiveMount,
        [string]$SystemHiveRoot = 'OfflineSystem',
        [string]$SoftwareHiveRoot = 'OfflineSoftware',
        [string]$ControlSetOverride
    )

    if ([string]::IsNullOrWhiteSpace($MountDir)) { $MountDir = $Script:MOUNT_DIR }
    if ([string]::IsNullOrWhiteSpace($ImagePath)) { $ImagePath = $Script:WIM_FILE_PATH }
    if ([string]::IsNullOrWhiteSpace($ImageIndex)) { $ImageIndex = [string]$Script:MOUNTED_INDEX }
    if ($MountMode -eq 0 -and $Script:IMAGE_MOUNTED) { $MountMode = [int]$Script:IMAGE_MOUNTED }

    if ([string]::IsNullOrWhiteSpace($MountDir) -or -not (Test-Path -LiteralPath $MountDir -PathType Container)) {
        throw (Get-AIOString 'sysprep.err_mount_invalid' $MountDir)
    }

    Write-AIOSysprepLog -LogLevel 'INFO' -Message "Modulo-Sysprep: Iniciando diagnostico offline en '$MountDir'"

    $findings = New-Object 'System.Collections.Generic.List[object]'
    $mountedByUs = $false
    $hivesAvailable = $false
    $controlSet = 'ControlSet001'
    $pantherSummary = $null

    try {
        if (-not $SkipHiveMount) {
            if (Get-Command -Name 'Mount-Hives' -ErrorAction SilentlyContinue) {
                $mountedByUs = [bool](Mount-Hives -Hives @('SYSTEM', 'SOFTWARE'))
                $hivesAvailable = $mountedByUs
            }
        } else {
            if (-not [string]::IsNullOrWhiteSpace($ControlSetOverride)) {
                $hivesAvailable = (Test-AIOSysprepRegistryKeyExists -SubKeyPath $SystemHiveRoot) -or (Test-AIOSysprepRegistryKeyExists -SubKeyPath $SoftwareHiveRoot)
            }
        }

        if (-not [string]::IsNullOrWhiteSpace($ControlSetOverride)) {
            $controlSet = $ControlSetOverride
        } elseif ($hivesAvailable -and (Get-Command -Name 'Get-OfflineControlSet' -ErrorAction SilentlyContinue)) {
            $detectedCs = Get-OfflineControlSet
            if (-not [string]::IsNullOrWhiteSpace($detectedCs)) { $controlSet = $detectedCs }
        }

        # ----------------------------------------------------------------------
        # 1. BINARIOS DE SYSPREP
        # ----------------------------------------------------------------------
        $sysprepExe = Join-Path $MountDir 'Windows\System32\Sysprep\sysprep.exe'
        $generalizeXml = Join-Path $MountDir 'Windows\System32\Sysprep\ActionFiles\Generalize.xml'
        $hasSysprepExe = Test-Path -LiteralPath $sysprepExe -PathType Leaf
        $hasGeneralizeXml = Test-Path -LiteralPath $generalizeXml -PathType Leaf
        if ($hasSysprepExe) {
            if ($hasGeneralizeXml) {
                $findings.Add((New-AIOSysprepFinding `
                    -CheckId 'SYSPREP_BINARY' -Category 'Core' -Severity 'OK' `
                    -Title (Get-AIOString 'sysprep.chk_bin_title') `
                    -Summary (Get-AIOString 'sysprep.chk_bin_ok') `
                    -Details @("sysprep.exe: OK ($sysprepExe)", 'Generalize.xml: OK')))
            } else {
                $findings.Add((New-AIOSysprepFinding `
                    -CheckId 'SYSPREP_BINARY' -Category 'Core' -Severity 'Warning' `
                    -Title (Get-AIOString 'sysprep.chk_bin_title') `
                    -Summary (Get-AIOString 'sysprep.chk_bin_no_genxml') `
                    -Details @("sysprep.exe: OK ($sysprepExe)", "Missing: $generalizeXml") `
                    -Recommendation (Get-AIOString 'sysprep.chk_bin_rec')))
            }
        } else {
            $findings.Add((New-AIOSysprepFinding `
                -CheckId 'SYSPREP_BINARY' -Category 'Core' -Severity 'Blocker' `
                -Title (Get-AIOString 'sysprep.chk_bin_title') `
                -Summary (Get-AIOString 'sysprep.chk_bin_missing') `
                -Details @($sysprepExe) `
                -Recommendation (Get-AIOString 'sysprep.chk_bin_rec')))
        }

        # ----------------------------------------------------------------------
        # 2. LOGS PANTHER Y UNATTENDGC
        # ----------------------------------------------------------------------
        $pantherSummary = Read-AIOSysprepPantherLogs -MountDir $MountDir
        $pantherDetails = New-Object 'System.Collections.Generic.List[string]'
        foreach ($pf in $pantherSummary.InspectedFiles) {
            if ($pf.Exists) {
                $pantherDetails.Add("$($pf.RelativePath) ($($pf.SizeBytes) bytes, $($pf.ErrorLines) err)")
            }
        }
        if ($pantherSummary.AppxBlockers.Count -gt 0) {
            $pantherDetails.Add((Get-AIOString 'sysprep.chk_panther_appx_list' ($pantherSummary.AppxBlockers -join ', ')))
        }
        if ($pantherSummary.ErrorCodes.Count -gt 0) {
            $pantherDetails.Add((Get-AIOString 'sysprep.chk_panther_codes_list' ($pantherSummary.ErrorCodes -join ', ')))
        }
        if ($pantherSummary.FailingProviders.Count -gt 0) {
            $pantherDetails.Add((Get-AIOString 'sysprep.chk_panther_prov_list' ($pantherSummary.FailingProviders -join ', ')))
        }

        $sysprepPantherErrExists = Test-Path -LiteralPath (Join-Path $MountDir 'Windows\System32\Sysprep\Panther\setuperr.log') -PathType Leaf
        $sysprepPantherActExists = Test-Path -LiteralPath (Join-Path $MountDir 'Windows\System32\Sysprep\Panther\setupact.log') -PathType Leaf
        $pantherRepair = if ($sysprepPantherErrExists -or $sysprepPantherActExists) { 'ARCHIVE_PANTHER_LOGS' } else { '' }

        if ($pantherSummary.TotalErrorLines -gt 0 -or $pantherSummary.AppxBlockers.Count -gt 0) {
            $findings.Add((New-AIOSysprepFinding `
                -CheckId 'PANTHER_LOGS' -Category 'Logs' -Severity 'Warning' `
                -Title (Get-AIOString 'sysprep.chk_panther_title') `
                -Summary (Get-AIOString 'sysprep.chk_panther_warn' $pantherSummary.TotalErrorLines $pantherSummary.AppxBlockers.Count) `
                -Details $pantherDetails.ToArray() `
                -Recommendation (Get-AIOString 'sysprep.chk_panther_rec') `
                -RepairId $pantherRepair))
        } else {
            $findings.Add((New-AIOSysprepFinding `
                -CheckId 'PANTHER_LOGS' -Category 'Logs' -Severity 'OK' `
                -Title (Get-AIOString 'sysprep.chk_panther_title') `
                -Summary (Get-AIOString 'sysprep.chk_panther_ok' $pantherSummary.ExistingFilesCount) `
                -Details $pantherDetails.ToArray()))
        }

        # ----------------------------------------------------------------------
        # 3. OPERACIONES PENDIENTES DE CBS / WINSXS / REINICIO
        # ----------------------------------------------------------------------
        $pendingXml = Join-Path $MountDir 'Windows\WinSxS\pending.xml'
        $cleanupXml = Join-Path $MountDir 'Windows\WinSxS\cleanup.xml'
        $hasPendingXml = Test-Path -LiteralPath $pendingXml -PathType Leaf
        $hasCleanupXml = Test-Path -LiteralPath $cleanupXml -PathType Leaf

        $hasCbsRebootPending = $false
        $hasCbsPackagesPending = $false
        $hasWuRebootRequired = $false
        $pendingRenameCount = 0

        if ($hivesAvailable) {
            $hasCbsRebootPending = Test-AIOSysprepRegistryKeyExists -SubKeyPath "$SoftwareHiveRoot\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending"
            $hasCbsPackagesPending = Test-AIOSysprepRegistryKeyExists -SubKeyPath "$SoftwareHiveRoot\Microsoft\Windows\CurrentVersion\Component Based Servicing\PackagesPending"
            $hasWuRebootRequired = Test-AIOSysprepRegistryKeyExists -SubKeyPath "$SoftwareHiveRoot\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired"

            $pfr1 = Get-AIOSysprepRegistryValue -SubKeyPath "$SystemHiveRoot\$controlSet\Control\Session Manager" -ValueName 'PendingFileRenameOperations'
            $pfr2 = Get-AIOSysprepRegistryValue -SubKeyPath "$SystemHiveRoot\$controlSet\Control\Session Manager" -ValueName 'PendingFileRenameOperations2'
            if ($pfr1.ValueExists -and $null -ne $pfr1.Value) { $pendingRenameCount += @($pfr1.Value | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count }
            if ($pfr2.ValueExists -and $null -ne $pfr2.Value) { $pendingRenameCount += @($pfr2.Value | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count }
        }

        $cbsDetails = New-Object 'System.Collections.Generic.List[string]'
        if ($hasPendingXml) { $cbsDetails.Add('Windows\WinSxS\pending.xml: PRESENT') }
        if ($hasCleanupXml) { $cbsDetails.Add('Windows\WinSxS\cleanup.xml: PRESENT') }
        if ($hasCbsRebootPending) { $cbsDetails.Add('CBS\RebootPending: PRESENT') }
        if ($hasCbsPackagesPending) { $cbsDetails.Add('CBS\PackagesPending: PRESENT') }
        if ($hasWuRebootRequired) { $cbsDetails.Add('WindowsUpdate\RebootRequired: PRESENT') }
        if ($pendingRenameCount -gt 0) { $cbsDetails.Add("PendingFileRenameOperations entries: $pendingRenameCount") }

        if ($hasPendingXml -or $hasCbsRebootPending -or $hasCbsPackagesPending -or $hasWuRebootRequired) {
            $findings.Add((New-AIOSysprepFinding `
                -CheckId 'CBS_PENDING' -Category 'Servicing' -Severity 'Blocker' `
                -Title (Get-AIOString 'sysprep.chk_cbs_title') `
                -Summary (Get-AIOString 'sysprep.chk_cbs_blocker') `
                -Details $cbsDetails.ToArray() `
                -Recommendation (Get-AIOString 'sysprep.chk_cbs_rec_blocker')))
        } elseif ($hasCleanupXml -or $pendingRenameCount -gt 0) {
            $renameRepair = if (-not $hasPendingXml -and $pendingRenameCount -gt 0 -and $hivesAvailable) { 'CLEAR_PENDING_RENAMES' } else { '' }
            $findings.Add((New-AIOSysprepFinding `
                -CheckId 'CBS_PENDING' -Category 'Servicing' -Severity 'Warning' `
                -Title (Get-AIOString 'sysprep.chk_cbs_title') `
                -Summary (Get-AIOString 'sysprep.chk_cbs_warn' $pendingRenameCount) `
                -Details $cbsDetails.ToArray() `
                -Recommendation (Get-AIOString 'sysprep.chk_cbs_rec_warn') `
                -RepairId $renameRepair))
        } else {
            $findings.Add((New-AIOSysprepFinding `
                -CheckId 'CBS_PENDING' -Category 'Servicing' -Severity 'OK' `
                -Title (Get-AIOString 'sysprep.chk_cbs_title') `
                -Summary (Get-AIOString 'sysprep.chk_cbs_ok') `
                -Details @($(if ($hivesAvailable) { Get-AIOString 'sysprep.chk_cbs_ok_detail' } else { Get-AIOString 'sysprep.hives_skipped_note' }))))
        }

        # ----------------------------------------------------------------------
        # 4. ESTADO DEL REGISTRO SETUP / GENERALIZACION
        # ----------------------------------------------------------------------
        if ($hivesAvailable) {
            $imgStateObj = Get-AIOSysprepRegistryValue -SubKeyPath "$SoftwareHiveRoot\Microsoft\Windows\CurrentVersion\Setup\State" -ValueName 'ImageState'
            $genStateObj = Get-AIOSysprepRegistryValue -SubKeyPath "$SystemHiveRoot\Setup\Status\SysprepStatus" -ValueName 'GeneralizationState'
            $clnStateObj = Get-AIOSysprepRegistryValue -SubKeyPath "$SystemHiveRoot\Setup\Status\SysprepStatus" -ValueName 'CleanupState'
            $upgFlagObj = Get-AIOSysprepRegistryValue -SubKeyPath "$SystemHiveRoot\Setup" -ValueName 'Upgrade'
            $inProgObj = Get-AIOSysprepRegistryValue -SubKeyPath "$SystemHiveRoot\Setup" -ValueName 'SystemSetupInProgress'
            $oobeProgObj = Get-AIOSysprepRegistryValue -SubKeyPath "$SystemHiveRoot\Setup" -ValueName 'OOBEInProgress'
            $phaseObj = Get-AIOSysprepRegistryValue -SubKeyPath "$SystemHiveRoot\Setup" -ValueName 'SetupPhase'

            $stateIniVal = ''
            $stateIniPath = Join-Path $MountDir 'Windows\Setup\State\State.ini'
            if (Test-Path -LiteralPath $stateIniPath -PathType Leaf) {
                try {
                    $iniRaw = [System.IO.File]::ReadAllText($stateIniPath)
                    if ($iniRaw -match '(?m)^StateName\s*=\s*([^\r\n]+)') {
                        $stateIniVal = $Matches[1].Trim()
                    }
                } catch {}
            }

            $imgState = if ($imgStateObj.ValueExists) { [string]$imgStateObj.Value } else { 'N/A' }
            $genState = if ($genStateObj.ValueExists) { [string]$genStateObj.Value } else { 'N/A' }
            $clnState = if ($clnStateObj.ValueExists) { [string]$clnStateObj.Value } else { 'N/A' }
            $upgVal = if ($upgFlagObj.ValueExists) { ConvertTo-AIOSysprepInt -Value $upgFlagObj.Value -Default 0 } else { 0 }
            $inProgVal = if ($inProgObj.ValueExists) { ConvertTo-AIOSysprepInt -Value $inProgObj.Value -Default 0 } else { 0 }
            $oobeVal = if ($oobeProgObj.ValueExists) { ConvertTo-AIOSysprepInt -Value $oobeProgObj.Value -Default 0 } else { 0 }
            $phaseVal = if ($phaseObj.ValueExists) { ConvertTo-AIOSysprepInt -Value $phaseObj.Value -Default 0 } else { 0 }

            $setupDetails = @(
                "ImageState: $imgState",
                "State.ini: $(if ([string]::IsNullOrWhiteSpace($stateIniVal)) { 'N/A' } else { $stateIniVal })",
                "GeneralizationState: $genState",
                "CleanupState: $clnState",
                "SYSTEM\\Setup\\Upgrade: $upgVal",
                "SystemSetupInProgress: $inProgVal",
                "OOBEInProgress: $oobeVal",
                "SetupPhase: $phaseVal"
            )

            $setupEval = Resolve-AIOSysprepSetupState `
                -ImageState $imgState `
                -GeneralizationState $genState `
                -CleanupState $clnState `
                -UpgradeFlag $upgVal `
                -SystemSetupInProgress $inProgVal `
                -OobeInProgress $oobeVal `
                -SetupPhase $phaseVal `
                -StateIniValue $stateIniVal

            $setupSummary = if ($setupEval.SummaryArgs.Count -gt 0) {
                Get-AIOString $setupEval.SummaryKey -FormatArgs $setupEval.SummaryArgs
            } else {
                Get-AIOString $setupEval.SummaryKey
            }
            $setupRec = if (-not [string]::IsNullOrWhiteSpace($setupEval.RecommendationKey)) {
                Get-AIOString $setupEval.RecommendationKey
            } else {
                ''
            }

            $findings.Add((New-AIOSysprepFinding `
                -CheckId 'SETUP_STATE' -Category 'Registry' -Severity $setupEval.Severity `
                -Title (Get-AIOString 'sysprep.chk_setup_title') `
                -Summary $setupSummary `
                -Details $setupDetails `
                -Recommendation $setupRec `
                -RepairId $setupEval.RepairId))
        } else {
            $findings.Add((New-AIOSysprepFinding `
                -CheckId 'SETUP_STATE' -Category 'Registry' -Severity 'Info' `
                -Title (Get-AIOString 'sysprep.chk_setup_title') `
                -Summary (Get-AIOString 'sysprep.hives_skipped_note')))
        }

        # ----------------------------------------------------------------------
        # 5. POLITICA SKIPREARM Y GENERALIZEPOLICY
        # ----------------------------------------------------------------------
        if ($hivesAvailable) {
            $skipRearmObj = Get-AIOSysprepRegistryValue -SubKeyPath "$SoftwareHiveRoot\Microsoft\Windows NT\CurrentVersion\SoftwareProtectionPlatform" -ValueName 'SkipRearm'
            $genPolicyObj = Get-AIOSysprepRegistryValue -SubKeyPath "$SoftwareHiveRoot\Microsoft\Windows\CurrentVersion\Setup\Sysprep" -ValueName 'GeneralizePolicy'
            $skipRearm = if ($skipRearmObj.ValueExists) { ConvertTo-AIOSysprepInt -Value $skipRearmObj.Value -Default 0 } else { 0 }
            $genPolicy = if ($genPolicyObj.ValueExists) { [string]$genPolicyObj.Value } else { 'N/A' }
            $rearmDetails = @("SkipRearm: $skipRearm", "GeneralizePolicy: $genPolicy")
            if ($skipRearm -eq 1) {
                $findings.Add((New-AIOSysprepFinding `
                    -CheckId 'SKIP_REARM' -Category 'Registry' -Severity 'Warning' `
                    -Title (Get-AIOString 'sysprep.chk_rearm_title') `
                    -Summary (Get-AIOString 'sysprep.chk_rearm_warn') `
                    -Details $rearmDetails `
                    -Recommendation (Get-AIOString 'sysprep.chk_rearm_rec')))
            } else {
                $findings.Add((New-AIOSysprepFinding `
                    -CheckId 'SKIP_REARM' -Category 'Registry' -Severity 'OK' `
                    -Title (Get-AIOString 'sysprep.chk_rearm_title') `
                    -Summary (Get-AIOString 'sysprep.chk_rearm_ok' $skipRearm) `
                    -Details $rearmDetails))
            }
        } else {
            $findings.Add((New-AIOSysprepFinding `
                -CheckId 'SKIP_REARM' -Category 'Registry' -Severity 'Info' `
                -Title (Get-AIOString 'sysprep.chk_rearm_title') `
                -Summary (Get-AIOString 'sysprep.hives_skipped_note')))
        }

        # ----------------------------------------------------------------------
        # 6. RIESGO DE BITLOCKER / CIFRADO AUTOMATICO
        # ----------------------------------------------------------------------
        if ($hivesAvailable) {
            $bitlockerObj = Get-AIOSysprepRegistryValue -SubKeyPath "$SystemHiveRoot\$controlSet\Control\BitLocker" -ValueName 'PreventDeviceEncryption'
            $preventEnc = if ($bitlockerObj.ValueExists) { ConvertTo-AIOSysprepInt -Value $bitlockerObj.Value -Default -1 } else { -1 }
            if ($preventEnc -eq 1) {
                $findings.Add((New-AIOSysprepFinding `
                    -CheckId 'BITLOCKER_RISK' -Category 'Registry' -Severity 'OK' `
                    -Title (Get-AIOString 'sysprep.chk_bitlocker_title') `
                    -Summary (Get-AIOString 'sysprep.chk_bitlocker_ok') `
                    -Details @("$controlSet\Control\BitLocker\PreventDeviceEncryption = 1")))
            } else {
                $dispVal = if ($preventEnc -lt 0) { 'Not Set' } else { [string]$preventEnc }
                $findings.Add((New-AIOSysprepFinding `
                    -CheckId 'BITLOCKER_RISK' -Category 'Registry' -Severity 'Warning' `
                    -Title (Get-AIOString 'sysprep.chk_bitlocker_title') `
                    -Summary (Get-AIOString 'sysprep.chk_bitlocker_warn' $dispVal) `
                    -Details @("$controlSet\Control\BitLocker\PreventDeviceEncryption = $dispVal") `
                    -Recommendation (Get-AIOString 'sysprep.chk_bitlocker_rec') `
                    -RepairId 'SET_PREVENT_BITLOCKER'))
            }
        } else {
            $findings.Add((New-AIOSysprepFinding `
                -CheckId 'BITLOCKER_RISK' -Category 'Registry' -Severity 'Info' `
                -Title (Get-AIOString 'sysprep.chk_bitlocker_title') `
                -Summary (Get-AIOString 'sysprep.hives_skipped_note')))
        }

        # ----------------------------------------------------------------------
        # 7. RIESGO DE MICROSOFT STORE AUTO-UPDATE / APPX
        # ----------------------------------------------------------------------
        if ($hivesAvailable) {
            $storeAutoObj = Get-AIOSysprepRegistryValue -SubKeyPath "$SoftwareHiveRoot\Policies\Microsoft\WindowsStore" -ValueName 'AutoDownload'
            $consumerObj = Get-AIOSysprepRegistryValue -SubKeyPath "$SoftwareHiveRoot\Policies\Microsoft\Windows\CloudContent" -ValueName 'DisableWindowsConsumerFeatures'
            $autoDownload = if ($storeAutoObj.ValueExists) { ConvertTo-AIOSysprepInt -Value $storeAutoObj.Value -Default -1 } else { -1 }
            $consumerOff = if ($consumerObj.ValueExists) { ConvertTo-AIOSysprepInt -Value $consumerObj.Value -Default -1 } else { -1 }
            $storeDetails = @(
                "Policies\\Microsoft\\WindowsStore\\AutoDownload = $(if ($autoDownload -lt 0) { 'Not Set' } else { $autoDownload })",
                "Policies\\Microsoft\\Windows\\CloudContent\\DisableWindowsConsumerFeatures = $(if ($consumerOff -lt 0) { 'Not Set' } else { $consumerOff })"
            )
            if ($pantherSummary.AppxBlockers.Count -gt 0) {
                $storeDetails += (Get-AIOString 'sysprep.chk_panther_appx_list' ($pantherSummary.AppxBlockers -join ', '))
            }

            if ($autoDownload -eq 2 -and $consumerOff -eq 1) {
                $findings.Add((New-AIOSysprepFinding `
                    -CheckId 'STORE_APPX_RISK' -Category 'Registry' -Severity 'OK' `
                    -Title (Get-AIOString 'sysprep.chk_store_title') `
                    -Summary (Get-AIOString 'sysprep.chk_store_ok') `
                    -Details $storeDetails))
            } else {
                $findings.Add((New-AIOSysprepFinding `
                    -CheckId 'STORE_APPX_RISK' -Category 'Registry' -Severity 'Warning' `
                    -Title (Get-AIOString 'sysprep.chk_store_title') `
                    -Summary (Get-AIOString 'sysprep.chk_store_warn') `
                    -Details $storeDetails `
                    -Recommendation (Get-AIOString 'sysprep.chk_store_rec') `
                    -RepairId 'BLOCK_STORE_AUTOUPDATE'))
            }
        } else {
            $findings.Add((New-AIOSysprepFinding `
                -CheckId 'STORE_APPX_RISK' -Category 'Registry' -Severity 'Info' `
                -Title (Get-AIOString 'sysprep.chk_store_title') `
                -Summary (Get-AIOString 'sysprep.hives_skipped_note')))
        }

        # ----------------------------------------------------------------------
        # 8. SERVICIOS CRITICOS PARA SYSPREP
        # ----------------------------------------------------------------------
        if ($hivesAvailable) {
            $criticalServices = [ordered]@{
                'AppXSvc'          = 3
                'StateRepository'  = 3
                'CryptSvc'         = 2
                'Winmgmt'          = 2
                'TrustedInstaller' = 3
                'ProfSvc'          = 2
                'DcomLaunch'       = 2
                'RpcSs'            = 2
            }
            $disabledSvcs = New-Object 'System.Collections.Generic.List[string]'
            $svcDetails = New-Object 'System.Collections.Generic.List[string]'
            foreach ($svcName in $criticalServices.Keys) {
                $svcVal = Get-AIOSysprepRegistryValue -SubKeyPath "$SystemHiveRoot\$controlSet\Services\$svcName" -ValueName 'Start'
                if ($svcVal.KeyExists -and $svcVal.ValueExists) {
                    $st = ConvertTo-AIOSysprepInt -Value $svcVal.Value -Default -1
                    $svcDetails.Add("${svcName}: Start=$st (default=$($criticalServices[$svcName]))")
                    if ($st -eq 4) { $disabledSvcs.Add($svcName) }
                } else {
                    $svcDetails.Add("${svcName}: N/A")
                }
            }
            if ($disabledSvcs.Count -gt 0) {
                $findings.Add((New-AIOSysprepFinding `
                    -CheckId 'CRITICAL_SERVICES' -Category 'Services' -Severity 'Blocker' `
                    -Title (Get-AIOString 'sysprep.chk_svc_title') `
                    -Summary (Get-AIOString 'sysprep.chk_svc_blocker' ($disabledSvcs -join ', ')) `
                    -Details $svcDetails.ToArray() `
                    -Recommendation (Get-AIOString 'sysprep.chk_svc_rec') `
                    -RepairId 'RESTORE_CRITICAL_SERVICES'))
            } else {
                $findings.Add((New-AIOSysprepFinding `
                    -CheckId 'CRITICAL_SERVICES' -Category 'Services' -Severity 'OK' `
                    -Title (Get-AIOString 'sysprep.chk_svc_title') `
                    -Summary (Get-AIOString 'sysprep.chk_svc_ok') `
                    -Details $svcDetails.ToArray()))
            }
        } else {
            $findings.Add((New-AIOSysprepFinding `
                -CheckId 'CRITICAL_SERVICES' -Category 'Services' -Severity 'Info' `
                -Title (Get-AIOString 'sysprep.chk_svc_title') `
                -Summary (Get-AIOString 'sysprep.hives_skipped_note')))
        }

        # ----------------------------------------------------------------------
        # 9. VALIDACION XML DE ARCHIVOS UNATTEND
        # ----------------------------------------------------------------------
        $unattendCandidates = @(
            'Windows\Panther\unattend.xml',
            'Windows\System32\Sysprep\unattend.xml'
        )
        $unattendFound = 0
        $unattendMalformed = 0
        $unattendDetails = New-Object 'System.Collections.Generic.List[string]'

        foreach ($uRel in $unattendCandidates) {
            $uFull = Join-Path $MountDir $uRel
            if (-not (Test-Path -LiteralPath $uFull -PathType Leaf)) { continue }
            $unattendFound++
            try {
                $readerSettings = New-Object System.Xml.XmlReaderSettings
                $readerSettings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
                $readerSettings.XmlResolver = $null
                $strReader = New-Object System.IO.StringReader ([System.IO.File]::ReadAllText($uFull))
                $xmlReader = [System.Xml.XmlReader]::Create($strReader, $readerSettings)
                try {
                    $xmlDoc = New-Object System.Xml.XmlDocument
                    $xmlDoc.XmlResolver = $null
                    $xmlDoc.Load($xmlReader)
                } finally {
                    if ($null -ne $xmlReader) { $xmlReader.Dispose() }
                    if ($null -ne $strReader) { $strReader.Dispose() }
                }
                $passes = @()
                foreach ($child in $xmlDoc.DocumentElement.ChildNodes) {
                    if ($child.LocalName -eq 'settings' -and $child.Attributes['pass']) {
                        $passes += $child.Attributes['pass'].Value
                    }
                }
                $passList = if ($passes.Count -gt 0) { $passes -join ', ' } else { 'none' }
                $unattendDetails.Add("$uRel -> XML OK (passes: $passList)")
            } catch {
                $unattendMalformed++
                $unattendDetails.Add("$uRel -> XML ERROR: $($_.Exception.Message)")
            }
        }

        if ($unattendMalformed -gt 0) {
            $findings.Add((New-AIOSysprepFinding `
                -CheckId 'UNATTEND_XML' -Category 'Config' -Severity 'Blocker' `
                -Title (Get-AIOString 'sysprep.chk_unattend_title') `
                -Summary (Get-AIOString 'sysprep.chk_unattend_blocker' $unattendMalformed) `
                -Details $unattendDetails.ToArray() `
                -Recommendation (Get-AIOString 'sysprep.chk_unattend_rec')))
        } elseif ($unattendFound -gt 0) {
            $findings.Add((New-AIOSysprepFinding `
                -CheckId 'UNATTEND_XML' -Category 'Config' -Severity 'OK' `
                -Title (Get-AIOString 'sysprep.chk_unattend_title') `
                -Summary (Get-AIOString 'sysprep.chk_unattend_ok' $unattendFound) `
                -Details $unattendDetails.ToArray()))
        } else {
            $findings.Add((New-AIOSysprepFinding `
                -CheckId 'UNATTEND_XML' -Category 'Config' -Severity 'Info' `
                -Title (Get-AIOString 'sysprep.chk_unattend_title') `
                -Summary (Get-AIOString 'sysprep.chk_unattend_none')))
        }

        # ----------------------------------------------------------------------
        # 10. PERFILES DE USUARIO ADICIONALES / TRAZAS DE MODO AUDITORIA
        # ----------------------------------------------------------------------
        $usersDir = Join-Path $MountDir 'Users'
        $builtinFolders = @('Default', 'Default User', 'Public', 'All Users')
        $extraFolderProfiles = New-Object 'System.Collections.Generic.List[string]'
        if (Test-Path -LiteralPath $usersDir -PathType Container) {
            $userDirs = Get-ChildItem -LiteralPath $usersDir -Directory -Force -ErrorAction SilentlyContinue
            foreach ($ud in $userDirs) {
                if ($builtinFolders -contains $ud.Name) { continue }
                if ($ud.Name -match '(?i)^defaultuser\d*$') { continue }
                $extraFolderProfiles.Add($ud.Name)
            }
        }

        $extraRegProfiles = New-Object 'System.Collections.Generic.List[string]'
        if ($hivesAvailable) {
            $profileSids = Get-AIOSysprepRegistrySubKeyNames -SubKeyPath "$SoftwareHiveRoot\Microsoft\Windows NT\CurrentVersion\ProfileList"
            foreach ($sid in $profileSids) {
                if ($sid -match '(?i)^S-1-5-(18|19|20|80-|82-|90-|96-)') { continue }
                $profImg = Get-AIOSysprepRegistryValue -SubKeyPath "$SoftwareHiveRoot\Microsoft\Windows NT\CurrentVersion\ProfileList\$sid" -ValueName 'ProfileImagePath'
                $profPathStr = if ($profImg.ValueExists) { [string]$profImg.Value } else { '' }
                if ($profPathStr -notmatch '(?i)defaultuser\d*$') {
                    $extraRegProfiles.Add("$sid ($profPathStr)")
                }
            }
        }

        $profDetails = New-Object 'System.Collections.Generic.List[string]'
        if ($extraFolderProfiles.Count -gt 0) {
            $profDetails.Add("Users\\: $($extraFolderProfiles -join ', ')")
        }
        if ($extraRegProfiles.Count -gt 0) {
            $profDetails.Add("ProfileList: $($extraRegProfiles -join '; ')")
        }

        if ($extraFolderProfiles.Count -gt 0 -or $extraRegProfiles.Count -gt 0) {
            $findings.Add((New-AIOSysprepFinding `
                -CheckId 'USER_PROFILES' -Category 'Profiles' -Severity 'Warning' `
                -Title (Get-AIOString 'sysprep.chk_profiles_title') `
                -Summary (Get-AIOString 'sysprep.chk_profiles_warn' $extraFolderProfiles.Count $extraRegProfiles.Count) `
                -Details $profDetails.ToArray() `
                -Recommendation (Get-AIOString 'sysprep.chk_profiles_rec')))
        } else {
            $findings.Add((New-AIOSysprepFinding `
                -CheckId 'USER_PROFILES' -Category 'Profiles' -Severity 'OK' `
                -Title (Get-AIOString 'sysprep.chk_profiles_title') `
                -Summary (Get-AIOString 'sysprep.chk_profiles_ok')))
        }

    } finally {
        if ($mountedByUs -and (Get-Command -Name 'Unmount-Hives' -ErrorAction SilentlyContinue)) {
            Unmount-Hives
        }
    }

    $findingsArr = $findings.ToArray()
    $blockersCount = @($findingsArr | Where-Object { $_.Severity -eq 'Blocker' }).Count
    $warningsCount = @($findingsArr | Where-Object { $_.Severity -eq 'Warning' }).Count
    $okCount = @($findingsArr | Where-Object { $_.Severity -in @('OK', 'Info') }).Count

    $overallStatus = if ($blockersCount -gt 0) {
        'Blocked'
    } elseif ($warningsCount -gt 0) {
        'Warning'
    } else {
        'Ready'
    }

    $availableRepairs = @($findingsArr | Where-Object { -not [string]::IsNullOrWhiteSpace($_.RepairId) } | Select-Object -ExpandProperty RepairId -Unique)

    return [PSCustomObject]@{
        GeneratedAt      = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        MountDir         = $MountDir
        ImagePath        = $ImagePath
        ImageIndex       = $ImageIndex
        MountMode        = $MountMode
        ControlSet       = $controlSet
        HivesAnalyzed    = $hivesAvailable
        OverallStatus    = $overallStatus
        BlockersCount    = $blockersCount
        WarningsCount    = $warningsCount
        OkCount          = $okCount
        Findings         = $findingsArr
        PantherSummary   = $pantherSummary
        AvailableRepairs = $availableRepairs
    }
}

# ==============================================================================
# REPARACIONES SEGURAS PASO A PASO (CON CONFIRMACION POR ELEMENTO)
# ==============================================================================

function Invoke-AIOSysprepSafeRepairs {
    <#
    .SYNOPSIS
        Aplica reparaciones seguras opcionales de Sysprep con confirmacion individual del usuario.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Report,
        [string]$MountDir,
        [switch]$SkipHiveMount,
        [string]$SystemHiveRoot = 'OfflineSystem',
        [string]$SoftwareHiveRoot = 'OfflineSoftware',
        [string]$ControlSetOverride,
        [string[]]$AutoConfirmRepairIds = @(),
        [switch]$OnlyAutoConfirmed
    )

    if ([string]::IsNullOrWhiteSpace($MountDir)) { $MountDir = $Report.MountDir }
    if ([string]::IsNullOrWhiteSpace($MountDir)) { $MountDir = $Script:MOUNT_DIR }

    $repairCandidates = @($Report.Findings | Where-Object { -not [string]::IsNullOrWhiteSpace($_.RepairId) })
    if ($repairCandidates.Count -eq 0) {
        Write-AIOSysprepWrappedHost (Get-AIOString 'sysprep.repairs_none') -ForegroundColor Green
        return [PSCustomObject]@{ Applied = @(); Skipped = @(); Failed = @() }
    }

    $applied = New-Object 'System.Collections.Generic.List[string]'
    $skipped = New-Object 'System.Collections.Generic.List[string]'
    $failed = New-Object 'System.Collections.Generic.List[string]'

    $needsHive = @($repairCandidates | Where-Object { $_.RepairId -ne 'ARCHIVE_PANTHER_LOGS' }).Count -gt 0
    $mountedByUs = $false
    $controlSet = if (-not [string]::IsNullOrWhiteSpace($ControlSetOverride)) { $ControlSetOverride } elseif ($Report.ControlSet) { $Report.ControlSet } else { 'ControlSet001' }

    $seenRepairs = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    try {
        if ($needsHive -and -not $SkipHiveMount -and (Get-Command -Name 'Mount-Hives' -ErrorAction SilentlyContinue)) {
            $mountedByUs = [bool](Mount-Hives -Hives @('SYSTEM', 'SOFTWARE'))
            if (-not $mountedByUs) {
                Write-AIOSysprepWrappedWarning (Get-AIOString 'sysprep.repairs_hive_fail')
                return [PSCustomObject]@{ Applied = @(); Skipped = @(); Failed = @('HIVE_MOUNT_FAILED') }
            }
            if (Get-Command -Name 'Get-OfflineControlSet' -ErrorAction SilentlyContinue) {
                $cs = Get-OfflineControlSet
                if (-not [string]::IsNullOrWhiteSpace($cs)) { $controlSet = $cs }
            }
        }

        foreach ($item in $repairCandidates) {
            $rid = $item.RepairId
            if (-not $seenRepairs.Add($rid)) { continue }

            $promptKey = "sysprep.repair_prompt_$($rid.ToLowerInvariant())"
            $descText = Get-AIOString $promptKey
            if ($descText -eq $promptKey) { $descText = $item.Title }

            $confirmed = $false
            if ($AutoConfirmRepairIds -contains $rid) {
                $confirmed = $true
            } elseif (-not $OnlyAutoConfirmed) {
                Write-AIOSysprepWrappedHost ""
                Write-AIOSysprepWrappedHost ("[$rid] $descText") -ForegroundColor Yellow
                $ans = Read-Host (Get-AIOString 'sysprep.repair_confirm_prompt')
                if ((Get-Command -Name 'Test-AIOYesResponse' -ErrorAction SilentlyContinue) -and (Test-AIOYesResponse $ans)) {
                    $confirmed = $true
                } elseif ($ans -match '^(?i)(s|si|sí|y|yes)$') {
                    $confirmed = $true
                }
            }

            if (-not $confirmed) {
                $skipped.Add($rid)
                Write-AIOSysprepWrappedHost (Get-AIOString 'sysprep.repair_skipped' $rid) -ForegroundColor DarkGray
                continue
            }

            try {
                switch ($rid) {
                    'SET_PREVENT_BITLOCKER' {
                        $ok = Set-AIOSysprepRegistryDword -SubKeyPath "$SystemHiveRoot\$controlSet\Control\BitLocker" -ValueName 'PreventDeviceEncryption' -Value 1
                        if (-not $ok) { throw (Get-AIOString 'sysprep.err_repair_bitlocker') }
                    }
                    'BLOCK_STORE_AUTOUPDATE' {
                        $ok1 = Set-AIOSysprepRegistryDword -SubKeyPath "$SoftwareHiveRoot\Policies\Microsoft\WindowsStore" -ValueName 'AutoDownload' -Value 2
                        $ok2 = Set-AIOSysprepRegistryDword -SubKeyPath "$SoftwareHiveRoot\Policies\Microsoft\Windows\CloudContent" -ValueName 'DisableWindowsConsumerFeatures' -Value 1
                        if (-not ($ok1 -and $ok2)) { throw (Get-AIOString 'sysprep.err_repair_store') }
                    }
                    'RESTORE_CRITICAL_SERVICES' {
                        $svcDefaults = @{
                            'AppXSvc'          = 3
                            'StateRepository'  = 3
                            'CryptSvc'         = 2
                            'Winmgmt'          = 2
                            'TrustedInstaller' = 3
                            'ProfSvc'          = 2
                            'DcomLaunch'       = 2
                            'RpcSs'            = 2
                        }
                        foreach ($sn in $svcDefaults.Keys) {
                            $cur = Get-AIOSysprepRegistryValue -SubKeyPath "$SystemHiveRoot\$controlSet\Services\$sn" -ValueName 'Start'
                            if ($cur.KeyExists -and $cur.ValueExists -and ((ConvertTo-AIOSysprepInt -Value $cur.Value -Default -1) -eq 4)) {
                                $ok = Set-AIOSysprepRegistryDword -SubKeyPath "$SystemHiveRoot\$controlSet\Services\$sn" -ValueName 'Start' -Value $svcDefaults[$sn]
                                if (-not $ok) { throw (Get-AIOString 'sysprep.err_repair_service' $sn) }
                            }
                        }
                    }
                    'CLEAR_UPGRADE_FLAG' {
                        $ok = Set-AIOSysprepRegistryDword -SubKeyPath "$SystemHiveRoot\Setup" -ValueName 'Upgrade' -Value 0
                        if (-not $ok) { throw (Get-AIOString 'sysprep.err_repair_upgrade') }
                    }
                    'CLEAR_PENDING_RENAMES' {
                        $pXml = Join-Path $MountDir 'Windows\WinSxS\pending.xml'
                        if (Test-Path -LiteralPath $pXml -PathType Leaf) {
                            throw (Get-AIOString 'sysprep.err_repair_pending_xml')
                        }
                        $ok = Remove-AIOSysprepRegistryValues -SubKeyPath "$SystemHiveRoot\$controlSet\Control\Session Manager" -ValueNames @('PendingFileRenameOperations', 'PendingFileRenameOperations2')
                        if (-not $ok) { throw (Get-AIOString 'sysprep.err_repair_pending_renames') }
                    }
                    'ARCHIVE_PANTHER_LOGS' {
                        $pantherDir = Join-Path $MountDir 'Windows\System32\Sysprep\Panther'
                        $archiveRoot = Join-Path (Get-AIOSysprepMountLogDir) ("SysprepDiag_Archive_{0}" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
                        if (-not (Test-Path -LiteralPath $archiveRoot)) {
                            New-Item -Path $archiveRoot -ItemType Directory -Force | Out-Null
                        }
                        foreach ($lf in @('setuperr.log', 'setupact.log')) {
                            $srcLog = Join-Path $pantherDir $lf
                            if (Test-Path -LiteralPath $srcLog -PathType Leaf) {
                                Move-Item -LiteralPath $srcLog -Destination (Join-Path $archiveRoot $lf) -Force
                            }
                        }
                    }
                }
                $applied.Add($rid)
                Write-AIOSysprepLog -LogLevel 'ACTION' -Message "Modulo-Sysprep: Reparacion segura aplicada -> $rid"
                Write-AIOSysprepWrappedHost (Get-AIOString 'sysprep.repair_applied' $rid) -ForegroundColor Green
            } catch {
                $failed.Add($rid)
                Write-AIOSysprepLog -LogLevel 'ERROR' -Message "Modulo-Sysprep: Fallo al aplicar $rid - $($_.Exception.Message)"
                Write-AIOSysprepWrappedWarning (Get-AIOString 'sysprep.repair_failed' $rid $_.Exception.Message)
            }
        }
    } finally {
        if ($mountedByUs -and (Get-Command -Name 'Unmount-Hives' -ErrorAction SilentlyContinue)) {
            Unmount-Hives
        }
    }

    if ($applied.Count -gt 0) {
        $Script:AIODashboardCache = $null
        $Script:ForceMenuRefresh = $true
    }

    return [PSCustomObject]@{
        Applied = $applied.ToArray()
        Skipped = $skipped.ToArray()
        Failed  = $failed.ToArray()
    }
}

# ==============================================================================
# EXPORTACION DE REPORTES (HTML + JSON)
# ==============================================================================

function Export-AIOSysprepReport {
    <#
    .SYNOPSIS
        Exporta el diagnostico de Sysprep en formatos JSON y HTML dentro de Logs\.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Report,
        [string]$OutputDirectory
    )

    if ([string]::IsNullOrWhiteSpace($OutputDirectory)) {
        $OutputDirectory = Get-AIOSysprepMountLogDir
    }
    if (-not (Test-Path -LiteralPath $OutputDirectory -PathType Container)) {
        New-Item -Path $OutputDirectory -ItemType Directory -Force | Out-Null
    }

    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $jsonPath = Join-Path $OutputDirectory "SysprepDiag_$stamp.json"
    $htmlPath = Join-Path $OutputDirectory "SysprepDiag_$stamp.html"

    $jsonContent = $Report | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText($jsonPath, $jsonContent, (New-Object System.Text.UTF8Encoding($false)))

    $enc = {
        param([string]$s)
        if ($null -eq $s) { return '' }
        return [System.Net.WebUtility]::HtmlEncode($s)
    }

    $statusText = switch ($Report.OverallStatus) {
        'Blocked' { Get-AIOString 'sysprep.status_blocked' }
        'Warning' { Get-AIOString 'sysprep.status_warning' }
        default   { Get-AIOString 'sysprep.status_ready' }
    }
    $statusClass = switch ($Report.OverallStatus) {
        'Blocked' { 'badge-blocker' }
        'Warning' { 'badge-warning' }
        default   { 'badge-ok' }
    }

    $rowsSb = New-Object System.Text.StringBuilder
    foreach ($f in $Report.Findings) {
        $sevClass = switch ($f.Severity) {
            'Blocker' { 'badge-blocker' }
            'Warning' { 'badge-warning' }
            'Info'    { 'badge-info' }
            default   { 'badge-ok' }
        }
        $detailsHtml = ''
        if ($f.Details -and $f.Details.Count -gt 0) {
            $liSb = New-Object System.Text.StringBuilder
            foreach ($d in $f.Details) {
                [void]$liSb.Append("<li>$(& $enc $d)</li>")
            }
            $detailsHtml = "<ul class='details'>$($liSb.ToString())</ul>"
        }
        $recHtml = if (-not [string]::IsNullOrWhiteSpace($f.Recommendation)) {
            "<div class='rec'>$(& $enc $f.Recommendation)</div>"
        } else { '' }

        [void]$rowsSb.AppendLine(@"
<tr>
  <td><span class="badge $sevClass">$(& $enc $f.Severity)</span></td>
  <td><strong>$(& $enc $f.Title)</strong><div class="cat">$(& $enc $f.Category) &bull; $(& $enc $f.CheckId)</div></td>
  <td><div>$(& $enc $f.Summary)</div>$detailsHtml$recHtml</td>
</tr>
"@)
    }

    $pantherExHtml = ''
    if ($Report.PantherSummary -and $Report.PantherSummary.ErrorExcerpts.Count -gt 0) {
        $exSb = New-Object System.Text.StringBuilder
        foreach ($ex in $Report.PantherSummary.ErrorExcerpts) {
            [void]$exSb.AppendLine((& $enc $ex))
        }
        $pantherExHtml = "<section class='card'><h2>$(& $enc (Get-AIOString 'sysprep.html_panther_title'))</h2><pre>$($exSb.ToString())</pre></section>"
    }

    $htmlTitle = & $enc (Get-AIOString 'sysprep.html_title')
    $lblMount = & $enc (Get-AIOString 'sysprep.html_mount_dir')
    $lblImg = & $enc (Get-AIOString 'sysprep.html_image')
    $lblIdx = & $enc (Get-AIOString 'sysprep.html_index')
    $lblDate = & $enc (Get-AIOString 'sysprep.html_date')
    $lblCs = & $enc (Get-AIOString 'sysprep.html_controlset')
    $colSev = & $enc (Get-AIOString 'sysprep.html_col_sev')
    $colChk = & $enc (Get-AIOString 'sysprep.html_col_check')
    $colRes = & $enc (Get-AIOString 'sysprep.html_col_result')
    $lblBlockers = & $enc (Get-AIOString 'sysprep.html_blockers')
    $lblWarnings = & $enc (Get-AIOString 'sysprep.html_warnings')
    $lblOk = & $enc (Get-AIOString 'sysprep.html_ok')

    $htmlDoc = @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>$htmlTitle</title>
<style>
  :root { --bg: #0f172a; --card: #1e293b; --border: #334155; --text: #e2e8f0; --muted: #94a3b8; --ok: #22c55e; --warn: #eab308; --blk: #ef4444; --info: #38bdf8; }
  body { margin: 0; padding: 24px; font-family: 'Segoe UI', system-ui, sans-serif; background: var(--bg); color: var(--text); }
  .wrap { max-width: 1120px; margin: 0 auto; }
  .card { background: var(--card); border: 1px solid var(--border); border-radius: 10px; padding: 20px; margin-bottom: 18px; }
  h1 { margin: 0 0 8px 0; font-size: 22px; color: #f8fafc; }
  h2 { margin: 0 0 12px 0; font-size: 16px; color: #cbd5e1; }
  .meta { display: grid; grid-template-columns: repeat(auto-fit, minmax(220px, 1fr)); gap: 10px; font-size: 13px; color: var(--muted); margin-top: 12px; }
  .stats { display: flex; gap: 12px; flex-wrap: wrap; margin-top: 14px; }
  .stat { background: #0b1220; border: 1px solid var(--border); border-radius: 8px; padding: 10px 14px; font-size: 13px; }
  .badge { display: inline-block; padding: 3px 9px; border-radius: 999px; font-size: 11px; font-weight: 700; text-transform: uppercase; letter-spacing: .04em; }
  .badge-ok { background: rgba(34,197,94,.16); color: var(--ok); border: 1px solid rgba(34,197,94,.4); }
  .badge-warning { background: rgba(234,179,8,.16); color: var(--warn); border: 1px solid rgba(234,179,8,.4); }
  .badge-blocker { background: rgba(239,68,68,.18); color: var(--blk); border: 1px solid rgba(239,68,68,.45); }
  .badge-info { background: rgba(56,189,248,.16); color: var(--info); border: 1px solid rgba(56,189,248,.4); }
  table { width: 100%; border-collapse: collapse; font-size: 13.5px; }
  th, td { text-align: left; padding: 12px 10px; border-bottom: 1px solid var(--border); vertical-align: top; }
  th { color: var(--muted); font-weight: 600; font-size: 12px; text-transform: uppercase; }
  .cat { color: var(--muted); font-size: 11.5px; margin-top: 3px; }
  .details { margin: 8px 0 0 0; padding-left: 18px; color: var(--muted); font-size: 12.5px; }
  .rec { margin-top: 8px; padding: 6px 10px; background: rgba(56,189,248,.08); border-left: 3px solid var(--info); font-size: 12.5px; color: #bae6fd; }
  pre { background: #0b1220; border: 1px solid var(--border); border-radius: 8px; padding: 12px; overflow-x: auto; font-size: 12px; color: #cbd5e1; white-space: pre-wrap; word-break: break-word; }
</style>
</head>
<body>
<div class="wrap">
  <section class="card">
    <h1>$htmlTitle <span class="badge $statusClass">$(& $enc $statusText)</span></h1>
    <div class="meta">
      <div><strong>${lblMount}:</strong> $(& $enc $Report.MountDir)</div>
      <div><strong>${lblImg}:</strong> $(& $enc ([string]$Report.ImagePath))</div>
      <div><strong>${lblIdx}:</strong> $(& $enc ([string]$Report.ImageIndex))</div>
      <div><strong>${lblCs}:</strong> $(& $enc $Report.ControlSet)</div>
      <div><strong>${lblDate}:</strong> $(& $enc $Report.GeneratedAt)</div>
    </div>
    <div class="stats">
      <div class="stat"><strong>${lblBlockers}:</strong> $($Report.BlockersCount)</div>
      <div class="stat"><strong>${lblWarnings}:</strong> $($Report.WarningsCount)</div>
      <div class="stat"><strong>${lblOk}:</strong> $($Report.OkCount)</div>
    </div>
  </section>
  <section class="card">
    <table>
      <thead><tr><th style="width:110px;">$colSev</th><th style="width:240px;">$colChk</th><th>$colRes</th></tr></thead>
      <tbody>$($rowsSb.ToString())</tbody>
    </table>
  </section>
  $pantherExHtml
</div>
</body>
</html>
"@

    [System.IO.File]::WriteAllText($htmlPath, $htmlDoc, (New-Object System.Text.UTF8Encoding($false)))

    Write-AIOSysprepLog -LogLevel 'INFO' -Message "Modulo-Sysprep: Reportes exportados -> JSON: '$jsonPath' | HTML: '$htmlPath'"

    return [PSCustomObject]@{
        JsonPath = $jsonPath
        HtmlPath = $htmlPath
    }
}

# ==============================================================================
# INTERFAZ GRAFICA (WINFORMS DARK MODE)
# ==============================================================================

function New-AIOSysprepDarkGrid {
    param(
        [System.Drawing.Font]$HeaderFont = $null
    )
    $grid = New-Object System.Windows.Forms.DataGridView
    $grid.Dock = 'Fill'
    $grid.RowHeadersVisible = $false
    $grid.AllowUserToAddRows = $false
    $grid.AllowUserToDeleteRows = $false
    $grid.AllowUserToResizeRows = $false
    $grid.SelectionMode = 'FullRowSelect'
    $grid.MultiSelect = $false
    $grid.BorderStyle = 'FixedSingle'
    $grid.GridColor = [System.Drawing.Color]::FromArgb(62, 62, 68)
    $grid.BackgroundColor = [System.Drawing.Color]::FromArgb(38, 38, 42)
    $grid.EnableHeadersVisualStyles = $false
    $grid.ColumnHeadersBorderStyle = 'Single'
    $grid.ColumnHeadersHeightSizeMode = 'DisableResizing'
    $grid.ColumnHeadersHeight = 28
    $grid.ColumnHeadersDefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(50, 50, 56)
    $grid.ColumnHeadersDefaultCellStyle.ForeColor = [System.Drawing.Color]::FromArgb(220, 220, 228)
    $grid.ColumnHeadersDefaultCellStyle.SelectionBackColor = [System.Drawing.Color]::FromArgb(50, 50, 56)
    $grid.ColumnHeadersDefaultCellStyle.SelectionForeColor = [System.Drawing.Color]::FromArgb(220, 220, 228)
    if ($null -ne $HeaderFont) {
        $grid.ColumnHeadersDefaultCellStyle.Font = $HeaderFont
    }
    $grid.DefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(40, 40, 44)
    $grid.DefaultCellStyle.ForeColor = [System.Drawing.Color]::White
    $grid.DefaultCellStyle.SelectionBackColor = [System.Drawing.Color]::FromArgb(0, 90, 158)
    $grid.DefaultCellStyle.SelectionForeColor = [System.Drawing.Color]::White
    $grid.AlternatingRowsDefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(45, 45, 50)
    $grid.RowTemplate.Height = 26
    return $grid
}

function Show-SysprepDiag-GUI {
    <#
    .SYNOPSIS
        Muestra la interfaz grafica WinForms del Diagnostico Offline de Sysprep.
    #>
    [CmdletBinding()]
    param(
        [object]$InitialReport = $null,
        [string]$MountDir = '',
        [switch]$SkipHiveMount,
        [switch]$NoShowDialog
    )

    Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop

    if ($null -eq $InitialReport -and [string]::IsNullOrWhiteSpace($MountDir)) {
        if ($Script:IMAGE_MOUNTED -eq 0 -or [string]::IsNullOrWhiteSpace($Script:MOUNT_DIR)) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'sysprep.err_require_mount'),
                (Get-AIOString 'sysprep.gui_title'),
                'OK', 'Error'
            ) | Out-Null
            return
        }
        $MountDir = $Script:MOUNT_DIR
    }

    if ([string]::IsNullOrWhiteSpace($MountDir) -and $null -ne $InitialReport) {
        $MountDir = [string]$InitialReport.MountDir
    }

    $reportObj = $InitialReport
    if ($null -eq $reportObj) {
        $reportObj = Invoke-AIOSysprepOfflineDiagnostics -MountDir $MountDir -SkipHiveMount:$SkipHiveMount
    }

    $state = [PSCustomObject]@{
        Report        = $reportObj
        MountDir      = $MountDir
        SkipHiveMount = [bool]$SkipHiveMount
        IsBusy        = $false
    }

    $form = $null
    $toolTip = $null
    $ownedFonts = New-Object 'System.Collections.Generic.List[System.Drawing.Font]'

    try {
        $form = New-Object System.Windows.Forms.Form
        $form.Text = Get-AIOString 'sysprep.gui_title'
        $form.Size = New-Object System.Drawing.Size(1040, 680)
        $form.MinimumSize = New-Object System.Drawing.Size(880, 580)
        $form.StartPosition = 'CenterScreen'
        $form.BackColor = [System.Drawing.Color]::FromArgb(30, 30, 30)
        $form.ForeColor = [System.Drawing.Color]::White
        $baseFont = New-Object System.Drawing.Font('Segoe UI', 9)
        $ownedFonts.Add($baseFont)
        $fontBtnBold = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
        $ownedFonts.Add($fontBtnBold)
        $form.Font = $baseFont
        $form.AutoScaleMode = 'Dpi'

        if (Get-Command -Name 'New-AIOToolTip' -ErrorAction SilentlyContinue) {
            $toolTip = New-AIOToolTip -AutoPopDelay 12000 -InitialDelay 350 -ReshowDelay 100
        } else {
            $toolTip = New-Object System.Windows.Forms.ToolTip
            $toolTip.AutoPopDelay = 12000
            $toolTip.InitialDelay = 350
            $toolTip.ReshowDelay = 100
            $toolTip.ShowAlways = $true
            $toolTip.UseFading = $false
            $toolTip.UseAnimation = $false
        }

        # --- Layout raiz (Cabecera | Pestanas | Estado | Botonera) ---
        $root = New-Object System.Windows.Forms.TableLayoutPanel
        $root.Dock = 'Fill'
        $root.Padding = New-Object System.Windows.Forms.Padding(12)
        $root.ColumnCount = 1
        $root.RowCount = 4
        [void]$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 88)))
        [void]$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
        [void]$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 28)))
        [void]$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 46)))
        $form.Controls.Add($root)

        # --- 1. Cabecera + Veredicto ---
        $headerPanel = New-Object System.Windows.Forms.TableLayoutPanel
        $headerPanel.Dock = 'Fill'
        $headerPanel.BackColor = [System.Drawing.Color]::FromArgb(38, 38, 42)
        $headerPanel.Padding = New-Object System.Windows.Forms.Padding(12, 8, 12, 8)
        $headerPanel.ColumnCount = 2
        $headerPanel.RowCount = 1
        [void]$headerPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 64)))
        [void]$headerPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 36)))
        [void]$headerPanel.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
        $root.Controls.Add($headerPanel, 0, 0)

        $headerLeft = New-Object System.Windows.Forms.Panel
        $headerLeft.Dock = 'Fill'
        $headerPanel.Controls.Add($headerLeft, 0, 0)

        $fontTitle = New-Object System.Drawing.Font('Segoe UI', 12, [System.Drawing.FontStyle]::Bold)
        $ownedFonts.Add($fontTitle)
        $lblHeader = New-Object System.Windows.Forms.Label
        $lblHeader.Text = Get-AIOString 'sysprep.gui_header'
        $lblHeader.Font = $fontTitle
        $lblHeader.ForeColor = [System.Drawing.Color]::FromArgb(100, 210, 255)
        $lblHeader.AutoSize = $true
        $lblHeader.Location = New-Object System.Drawing.Point(0, 2)
        $headerLeft.Controls.Add($lblHeader)

        $lblMeta = New-Object System.Windows.Forms.Label
        $lblMeta.ForeColor = [System.Drawing.Color]::Gainsboro
        $lblMeta.AutoSize = $true
        $lblMeta.Location = New-Object System.Drawing.Point(0, 32)
        $headerLeft.Controls.Add($lblMeta)

        $headerRight = New-Object System.Windows.Forms.TableLayoutPanel
        $headerRight.Dock = 'Fill'
        $headerRight.ColumnCount = 1
        $headerRight.RowCount = 2
        $headerRight.Margin = New-Object System.Windows.Forms.Padding(0)
        $headerRight.Padding = New-Object System.Windows.Forms.Padding(0)
        [void]$headerRight.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 100)))
        [void]$headerRight.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 34)))
        [void]$headerRight.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
        $headerPanel.Controls.Add($headerRight, 1, 0)

        $fontVerdict = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
        $ownedFonts.Add($fontVerdict)
        $lblVerdict = New-Object System.Windows.Forms.Label
        $lblVerdict.Dock = 'Fill'
        $lblVerdict.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 2)
        $lblVerdict.TextAlign = 'MiddleCenter'
        $lblVerdict.Font = $fontVerdict
        $lblVerdict.BorderStyle = 'FixedSingle'
        $headerRight.Controls.Add($lblVerdict, 0, 0)

        $lblVerdictStats = New-Object System.Windows.Forms.Label
        $lblVerdictStats.Dock = 'Fill'
        $lblVerdictStats.Margin = New-Object System.Windows.Forms.Padding(0, 2, 0, 0)
        $lblVerdictStats.TextAlign = 'MiddleCenter'
        $lblVerdictStats.ForeColor = [System.Drawing.Color]::Silver
        $headerRight.Controls.Add($lblVerdictStats, 0, 1)

        # --- 2. Control de Pestanas ---
        $tabs = New-Object System.Windows.Forms.TabControl
        $tabs.Dock = 'Fill'
        $tabs.Margin = New-Object System.Windows.Forms.Padding(0, 8, 0, 6)
        $root.Controls.Add($tabs, 0, 1)

        # === Pestana 1: Diagnostico ===
        $tabDiag = New-Object System.Windows.Forms.TabPage
        $tabDiag.Text = Get-AIOString 'sysprep.gui_tab_diag'
        $tabDiag.BackColor = [System.Drawing.Color]::FromArgb(30, 30, 30)
        $tabDiag.ForeColor = [System.Drawing.Color]::White
        $tabDiag.Padding = New-Object System.Windows.Forms.Padding(8)
        [void]$tabs.TabPages.Add($tabDiag)

        $diagLayout = New-Object System.Windows.Forms.TableLayoutPanel
        $diagLayout.Dock = 'Fill'
        $diagLayout.ColumnCount = 1
        $diagLayout.RowCount = 2
        [void]$diagLayout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 36)))
        [void]$diagLayout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
        $tabDiag.Controls.Add($diagLayout)

        $diagBar = New-Object System.Windows.Forms.FlowLayoutPanel
        $diagBar.Dock = 'Fill'
        $diagBar.FlowDirection = 'LeftToRight'
        $diagBar.WrapContents = $false
        $diagLayout.Controls.Add($diagBar, 0, 0)

        $lblFilter = New-Object System.Windows.Forms.Label
        $lblFilter.Text = Get-AIOString 'sysprep.gui_filter_label'
        $lblFilter.AutoSize = $true
        $lblFilter.ForeColor = [System.Drawing.Color]::Gainsboro
        $lblFilter.Margin = New-Object System.Windows.Forms.Padding(0, 6, 8, 0)
        $diagBar.Controls.Add($lblFilter)

        $cmbFilter = New-Object System.Windows.Forms.ComboBox
        $cmbFilter.DropDownStyle = 'DropDownList'
        $cmbFilter.Width = 240
        $cmbFilter.BackColor = [System.Drawing.Color]::FromArgb(45, 45, 50)
        $cmbFilter.ForeColor = [System.Drawing.Color]::White
        [void]$cmbFilter.Items.Add((Get-AIOString 'sysprep.gui_filter_all'))
        [void]$cmbFilter.Items.Add((Get-AIOString 'sysprep.gui_filter_issues'))
        [void]$cmbFilter.Items.Add((Get-AIOString 'sysprep.gui_filter_blockers'))
        $cmbFilter.SelectedIndex = 0
        $toolTip.SetToolTip($cmbFilter, (Get-AIOString 'tips.sysprep.cmbFilter'))
        $diagBar.Controls.Add($cmbFilter)

        $diagSplit = New-Object System.Windows.Forms.SplitContainer
        $diagSplit.Dock = 'Fill'
        $diagSplit.Orientation = 'Horizontal'
        $diagSplit.SplitterDistance = 260
        $diagSplit.SplitterWidth = 6
        $diagLayout.Controls.Add($diagSplit, 0, 1)

        $dgvFindings = New-AIOSysprepDarkGrid -HeaderFont $fontBtnBold
        $dgvFindings.ReadOnly = $true
        $dgvFindings.ShowCellToolTips = $true
        $cF0 = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $cF0.HeaderText = Get-AIOString 'sysprep.gui_col_sev'; $cF0.Width = 96; $cF0.SortMode = 'NotSortable'
        $cF1 = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $cF1.HeaderText = Get-AIOString 'sysprep.gui_col_cat'; $cF1.Width = 100; $cF1.SortMode = 'NotSortable'
        $cF2 = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $cF2.HeaderText = Get-AIOString 'sysprep.gui_col_check'; $cF2.Width = 230; $cF2.SortMode = 'NotSortable'
        $cF3 = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $cF3.HeaderText = Get-AIOString 'sysprep.gui_col_summary'; $cF3.AutoSizeMode = 'Fill'; $cF3.SortMode = 'NotSortable'
        [void]$dgvFindings.Columns.Add($cF0)
        [void]$dgvFindings.Columns.Add($cF1)
        [void]$dgvFindings.Columns.Add($cF2)
        [void]$dgvFindings.Columns.Add($cF3)
        $diagSplit.Panel1.Controls.Add($dgvFindings)

        $grpDetail = New-Object System.Windows.Forms.GroupBox
        $grpDetail.Text = Get-AIOString 'sysprep.gui_detail_group'
        $grpDetail.Dock = 'Fill'
        $grpDetail.ForeColor = [System.Drawing.Color]::FromArgb(180, 215, 255)
        $grpDetail.Padding = New-Object System.Windows.Forms.Padding(8)
        $diagSplit.Panel2.Controls.Add($grpDetail)

        $txtFindingDetail = New-Object System.Windows.Forms.TextBox
        $txtFindingDetail.Dock = 'Fill'
        $txtFindingDetail.Multiline = $true
        $txtFindingDetail.ReadOnly = $true
        $txtFindingDetail.ScrollBars = 'Vertical'
        $txtFindingDetail.BackColor = [System.Drawing.Color]::FromArgb(36, 36, 40)
        $txtFindingDetail.ForeColor = [System.Drawing.Color]::Gainsboro
        $txtFindingDetail.BorderStyle = 'None'
        $grpDetail.Controls.Add($txtFindingDetail)

        # === Pestana 2: Logs Panther / UnattendGC ===
        $tabPanther = New-Object System.Windows.Forms.TabPage
        $tabPanther.Text = Get-AIOString 'sysprep.gui_tab_panther'
        $tabPanther.BackColor = [System.Drawing.Color]::FromArgb(30, 30, 30)
        $tabPanther.ForeColor = [System.Drawing.Color]::White
        $tabPanther.Padding = New-Object System.Windows.Forms.Padding(8)
        [void]$tabs.TabPages.Add($tabPanther)

        $pantherSplit = New-Object System.Windows.Forms.SplitContainer
        $pantherSplit.Dock = 'Fill'
        $pantherSplit.Orientation = 'Horizontal'
        $pantherSplit.SplitterDistance = 210
        $pantherSplit.SplitterWidth = 6
        $tabPanther.Controls.Add($pantherSplit)

        $pantherTopLayout = New-Object System.Windows.Forms.TableLayoutPanel
        $pantherTopLayout.Dock = 'Fill'
        $pantherTopLayout.ColumnCount = 1
        $pantherTopLayout.RowCount = 2
        [void]$pantherTopLayout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
        [void]$pantherTopLayout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 44)))
        $pantherSplit.Panel1.Controls.Add($pantherTopLayout)

        $dgvPantherFiles = New-AIOSysprepDarkGrid -HeaderFont $fontBtnBold
        $dgvPantherFiles.ReadOnly = $true
        $dgvPantherFiles.ShowCellToolTips = $true
        $cP0 = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $cP0.HeaderText = Get-AIOString 'sysprep.gui_panther_col_file'; $cP0.AutoSizeMode = 'Fill'; $cP0.SortMode = 'NotSortable'
        $cP1 = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $cP1.HeaderText = Get-AIOString 'sysprep.gui_panther_col_status'; $cP1.Width = 120; $cP1.SortMode = 'NotSortable'
        $cP2 = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $cP2.HeaderText = Get-AIOString 'sysprep.gui_panther_col_size'; $cP2.Width = 110; $cP2.SortMode = 'NotSortable'
        $cP3 = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $cP3.HeaderText = Get-AIOString 'sysprep.gui_panther_col_errors'; $cP3.Width = 95; $cP3.SortMode = 'NotSortable'
        [void]$dgvPantherFiles.Columns.Add($cP0)
        [void]$dgvPantherFiles.Columns.Add($cP1)
        [void]$dgvPantherFiles.Columns.Add($cP2)
        [void]$dgvPantherFiles.Columns.Add($cP3)
        $pantherTopLayout.Controls.Add($dgvPantherFiles, 0, 0)

        $lblPantherSummary = New-Object System.Windows.Forms.Label
        $lblPantherSummary.Dock = 'Fill'
        $lblPantherSummary.ForeColor = [System.Drawing.Color]::Khaki
        $lblPantherSummary.Padding = New-Object System.Windows.Forms.Padding(2, 4, 2, 0)
        $pantherTopLayout.Controls.Add($lblPantherSummary, 0, 1)

        $pantherBottomLayout = New-Object System.Windows.Forms.TableLayoutPanel
        $pantherBottomLayout.Dock = 'Fill'
        $pantherBottomLayout.ColumnCount = 1
        $pantherBottomLayout.RowCount = 2
        [void]$pantherBottomLayout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
        [void]$pantherBottomLayout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 34)))
        $pantherSplit.Panel2.Controls.Add($pantherBottomLayout)

        $grpExcerpts = New-Object System.Windows.Forms.GroupBox
        $grpExcerpts.Text = Get-AIOString 'sysprep.gui_panther_group'
        $grpExcerpts.Dock = 'Fill'
        $grpExcerpts.ForeColor = [System.Drawing.Color]::FromArgb(180, 215, 255)
        $grpExcerpts.Padding = New-Object System.Windows.Forms.Padding(8)
        $pantherBottomLayout.Controls.Add($grpExcerpts, 0, 0)

        $fontMono = New-Object System.Drawing.Font('Consolas', 9)
        $ownedFonts.Add($fontMono)
        $txtPantherExcerpts = New-Object System.Windows.Forms.TextBox
        $txtPantherExcerpts.Dock = 'Fill'
        $txtPantherExcerpts.Multiline = $true
        $txtPantherExcerpts.ReadOnly = $true
        $txtPantherExcerpts.WordWrap = $false
        $txtPantherExcerpts.ScrollBars = 'Both'
        $txtPantherExcerpts.Font = $fontMono
        $txtPantherExcerpts.BackColor = [System.Drawing.Color]::FromArgb(24, 24, 28)
        $txtPantherExcerpts.ForeColor = [System.Drawing.Color]::Gainsboro
        $txtPantherExcerpts.BorderStyle = 'None'
        $grpExcerpts.Controls.Add($txtPantherExcerpts)

        $pantherActions = New-Object System.Windows.Forms.FlowLayoutPanel
        $pantherActions.Dock = 'Fill'
        $pantherActions.FlowDirection = 'RightToLeft'
        $pantherBottomLayout.Controls.Add($pantherActions, 0, 1)

        $btnCopyExcerpts = New-Object System.Windows.Forms.Button
        $btnCopyExcerpts.Text = Get-AIOString 'sysprep.gui_btn_copy_excerpts'
        $btnCopyExcerpts.Size = New-Object System.Drawing.Size(185, 28)
        $btnCopyExcerpts.BackColor = [System.Drawing.Color]::FromArgb(58, 58, 64)
        $btnCopyExcerpts.ForeColor = [System.Drawing.Color]::White
        $btnCopyExcerpts.FlatStyle = 'Flat'
        $toolTip.SetToolTip($btnCopyExcerpts, (Get-AIOString 'tips.sysprep.btnCopyExcerpts'))
        $pantherActions.Controls.Add($btnCopyExcerpts)

        # === Pestana 3: Reparaciones Seguras ===
        $tabRepairs = New-Object System.Windows.Forms.TabPage
        $tabRepairs.Text = Get-AIOString 'sysprep.gui_tab_repairs'
        $tabRepairs.BackColor = [System.Drawing.Color]::FromArgb(30, 30, 30)
        $tabRepairs.ForeColor = [System.Drawing.Color]::White
        $tabRepairs.Padding = New-Object System.Windows.Forms.Padding(8)
        [void]$tabs.TabPages.Add($tabRepairs)

        $repLayout = New-Object System.Windows.Forms.TableLayoutPanel
        $repLayout.Dock = 'Fill'
        $repLayout.ColumnCount = 1
        $repLayout.RowCount = 4
        [void]$repLayout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 38)))
        [void]$repLayout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 38)))
        [void]$repLayout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
        [void]$repLayout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 40)))
        $tabRepairs.Controls.Add($repLayout)

        $lblRepBanner = New-Object System.Windows.Forms.Label
        $lblRepBanner.Text = Get-AIOString 'sysprep.gui_repairs_banner'
        $lblRepBanner.Dock = 'Fill'
        $lblRepBanner.ForeColor = [System.Drawing.Color]::FromArgb(255, 210, 120)
        $lblRepBanner.BackColor = [System.Drawing.Color]::FromArgb(46, 40, 28)
        $lblRepBanner.TextAlign = 'MiddleLeft'
        $lblRepBanner.Padding = New-Object System.Windows.Forms.Padding(8, 0, 8, 0)
        $repLayout.Controls.Add($lblRepBanner, 0, 0)

        $repToolBar = New-Object System.Windows.Forms.FlowLayoutPanel
        $repToolBar.Dock = 'Fill'
        $repToolBar.FlowDirection = 'LeftToRight'
        $repToolBar.WrapContents = $false
        $repToolBar.Padding = New-Object System.Windows.Forms.Padding(0, 2, 0, 0)
        $repLayout.Controls.Add($repToolBar, 0, 1)

        $btnRepSelAll = New-Object System.Windows.Forms.Button
        $btnRepSelAll.Text = Get-AIOString 'sysprep.gui_btn_sel_all'
        $btnRepSelAll.Size = New-Object System.Drawing.Size(135, 26)
        $btnRepSelAll.BackColor = [System.Drawing.Color]::FromArgb(58, 58, 64)
        $btnRepSelAll.ForeColor = [System.Drawing.Color]::White
        $btnRepSelAll.FlatStyle = 'Flat'
        $toolTip.SetToolTip($btnRepSelAll, (Get-AIOString 'tips.sysprep.btnSelAll'))
        $repToolBar.Controls.Add($btnRepSelAll)

        $btnRepSelNone = New-Object System.Windows.Forms.Button
        $btnRepSelNone.Text = Get-AIOString 'sysprep.gui_btn_sel_none'
        $btnRepSelNone.Size = New-Object System.Drawing.Size(145, 26)
        $btnRepSelNone.BackColor = [System.Drawing.Color]::FromArgb(58, 58, 64)
        $btnRepSelNone.ForeColor = [System.Drawing.Color]::White
        $btnRepSelNone.FlatStyle = 'Flat'
        $toolTip.SetToolTip($btnRepSelNone, (Get-AIOString 'tips.sysprep.btnSelNone'))
        $repToolBar.Controls.Add($btnRepSelNone)

        $lblRepSelCount = New-Object System.Windows.Forms.Label
        $lblRepSelCount.AutoSize = $true
        $lblRepSelCount.ForeColor = [System.Drawing.Color]::Cyan
        $lblRepSelCount.Margin = New-Object System.Windows.Forms.Padding(12, 5, 0, 0)
        $repToolBar.Controls.Add($lblRepSelCount)

        $dgvRepairs = New-AIOSysprepDarkGrid -HeaderFont $fontBtnBold
        $dgvRepairs.ReadOnly = $false
        $dgvRepairs.ShowCellToolTips = $true
        $cR0 = New-Object System.Windows.Forms.DataGridViewCheckBoxColumn
        $cR0.HeaderText = ''; $cR0.Width = 36; $cR0.Resizable = 'False'; $cR0.SortMode = 'NotSortable'
        $cR1 = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $cR1.HeaderText = Get-AIOString 'sysprep.gui_repairs_col_id'; $cR1.Width = 195; $cR1.ReadOnly = $true; $cR1.SortMode = 'NotSortable'
        $cR2 = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $cR2.HeaderText = Get-AIOString 'sysprep.gui_repairs_col_finding'; $cR2.Width = 225; $cR2.ReadOnly = $true; $cR2.SortMode = 'NotSortable'
        $cR3 = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $cR3.HeaderText = Get-AIOString 'sysprep.gui_repairs_col_action'; $cR3.AutoSizeMode = 'Fill'; $cR3.ReadOnly = $true; $cR3.SortMode = 'NotSortable'
        [void]$dgvRepairs.Columns.Add($cR0)
        [void]$dgvRepairs.Columns.Add($cR1)
        [void]$dgvRepairs.Columns.Add($cR2)
        [void]$dgvRepairs.Columns.Add($cR3)
        $repLayout.Controls.Add($dgvRepairs, 0, 2)

        $repBottom = New-Object System.Windows.Forms.FlowLayoutPanel
        $repBottom.Dock = 'Fill'
        $repBottom.FlowDirection = 'RightToLeft'
        $repBottom.Padding = New-Object System.Windows.Forms.Padding(0, 6, 0, 0)
        $repLayout.Controls.Add($repBottom, 0, 3)

        $btnApplyRepairs = New-Object System.Windows.Forms.Button
        $btnApplyRepairs.Text = Get-AIOString 'sysprep.gui_btn_apply_repairs'
        $btnApplyRepairs.Size = New-Object System.Drawing.Size(260, 30)
        $btnApplyRepairs.BackColor = [System.Drawing.Color]::FromArgb(180, 100, 15)
        $btnApplyRepairs.ForeColor = [System.Drawing.Color]::White
        $btnApplyRepairs.FlatStyle = 'Flat'
        $btnApplyRepairs.Font = $fontBtnBold
        $toolTip.SetToolTip($btnApplyRepairs, (Get-AIOString 'sysprep.gui_tip_apply_repairs'))
        $repBottom.Controls.Add($btnApplyRepairs)

        if (Get-Command -Name 'Set-AIOTabControlStyle' -ErrorAction SilentlyContinue) {
            Set-AIOTabControlStyle -TabControl $tabs
        }

        # --- 3. Barra de Estado ---
        $lblStatus = New-Object System.Windows.Forms.Label
        $lblStatus.Dock = 'Fill'
        $lblStatus.ForeColor = [System.Drawing.Color]::Silver
        $lblStatus.TextAlign = 'MiddleLeft'
        $root.Controls.Add($lblStatus, 0, 2)

        # --- 4. Botonera Inferior ---
        $bottomPanel = New-Object System.Windows.Forms.TableLayoutPanel
        $bottomPanel.Dock = 'Fill'
        $bottomPanel.ColumnCount = 2
        $bottomPanel.RowCount = 1
        [void]$bottomPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 75)))
        [void]$bottomPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 25)))
        [void]$bottomPanel.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
        $root.Controls.Add($bottomPanel, 0, 3)

        $leftBtns = New-Object System.Windows.Forms.FlowLayoutPanel
        $leftBtns.Dock = 'Fill'
        $leftBtns.FlowDirection = 'LeftToRight'
        $leftBtns.WrapContents = $false
        $leftBtns.Padding = New-Object System.Windows.Forms.Padding(0, 6, 0, 0)
        $bottomPanel.Controls.Add($leftBtns, 0, 0)

        $btnRescan = New-Object System.Windows.Forms.Button
        $btnRescan.Text = Get-AIOString 'sysprep.gui_btn_rescan'
        $btnRescan.Size = New-Object System.Drawing.Size(150, 32)
        $btnRescan.BackColor = [System.Drawing.Color]::FromArgb(0, 100, 180)
        $btnRescan.ForeColor = [System.Drawing.Color]::White
        $btnRescan.FlatStyle = 'Flat'
        $btnRescan.Font = $fontBtnBold
        $toolTip.SetToolTip($btnRescan, (Get-AIOString 'sysprep.gui_tip_rescan'))
        $leftBtns.Controls.Add($btnRescan)

        $btnExport = New-Object System.Windows.Forms.Button
        $btnExport.Text = Get-AIOString 'sysprep.gui_btn_export'
        $btnExport.Size = New-Object System.Drawing.Size(210, 32)
        $btnExport.BackColor = [System.Drawing.Color]::FromArgb(38, 125, 65)
        $btnExport.ForeColor = [System.Drawing.Color]::White
        $btnExport.FlatStyle = 'Flat'
        $btnExport.Font = $fontBtnBold
        $toolTip.SetToolTip($btnExport, (Get-AIOString 'sysprep.gui_tip_export'))
        $leftBtns.Controls.Add($btnExport)

        $btnOpenLogs = New-Object System.Windows.Forms.Button
        $btnOpenLogs.Text = Get-AIOString 'sysprep.gui_btn_open_logs'
        $btnOpenLogs.Size = New-Object System.Drawing.Size(170, 32)
        $btnOpenLogs.BackColor = [System.Drawing.Color]::FromArgb(58, 58, 64)
        $btnOpenLogs.ForeColor = [System.Drawing.Color]::White
        $btnOpenLogs.FlatStyle = 'Flat'
        $toolTip.SetToolTip($btnOpenLogs, (Get-AIOString 'sysprep.gui_tip_open_logs'))
        $leftBtns.Controls.Add($btnOpenLogs)

        $rightBtns = New-Object System.Windows.Forms.FlowLayoutPanel
        $rightBtns.Dock = 'Fill'
        $rightBtns.FlowDirection = 'RightToLeft'
        $rightBtns.Padding = New-Object System.Windows.Forms.Padding(0, 6, 0, 0)
        $bottomPanel.Controls.Add($rightBtns, 1, 0)

        $btnClose = New-Object System.Windows.Forms.Button
        $btnClose.Text = Get-AIOString 'sysprep.gui_btn_close'
        $btnClose.Size = New-Object System.Drawing.Size(120, 32)
        $btnClose.BackColor = [System.Drawing.Color]::FromArgb(65, 65, 72)
        $btnClose.ForeColor = [System.Drawing.Color]::White
        $btnClose.FlatStyle = 'Flat'
        $toolTip.SetToolTip($btnClose, (Get-AIOString 'tips.sysprep.btnClose'))
        $rightBtns.Controls.Add($btnClose)

        # --- Helpers de actualizacion de interfaz ---
        $updateSelectedRepairCount = {
            $totalR = $dgvRepairs.Rows.Count
            $selR = 0
            foreach ($rw in $dgvRepairs.Rows) {
                if ($rw.Cells[0].Value -eq $true) { $selR++ }
            }
            $lblRepSelCount.Text = Get-AIOString 'sysprep.gui_repairs_sel_count' $selR $totalR
            $canApply = (-not $state.IsBusy) -and ($selR -gt 0)
            $btnApplyRepairs.Enabled = $canApply
            $btnApplyRepairs.BackColor = if ($canApply) { [System.Drawing.Color]::FromArgb(180, 100, 15) } else { [System.Drawing.Color]::FromArgb(68, 68, 74) }
            $btnRepSelAll.Enabled = (-not $state.IsBusy) -and ($totalR -gt 0)
            $btnRepSelNone.Enabled = (-not $state.IsBusy) -and ($totalR -gt 0)
        }

        $renderFindingsGrid = {
            $rep = $state.Report
            $dgvFindings.Rows.Clear()
            $txtFindingDetail.Text = ''
            if ($null -eq $rep) { return }

            $filterIdx = $cmbFilter.SelectedIndex
            foreach ($f in $rep.Findings) {
                if ($filterIdx -eq 1 -and ($f.Severity -notin @('Blocker', 'Warning'))) { continue }
                if ($filterIdx -eq 2 -and ($f.Severity -ne 'Blocker')) { continue }

                $rIdx = $dgvFindings.Rows.Add($f.Severity, $f.Category, $f.Title, $f.Summary)
                $row = $dgvFindings.Rows[$rIdx]
                $row.Tag = $f
                $tipLine = if (-not [string]::IsNullOrWhiteSpace($f.Recommendation)) { "$($f.Summary)`r`n$($f.Recommendation)" } else { $f.Summary }
                foreach ($cell in $row.Cells) { $cell.ToolTipText = $tipLine }
                $sevColor = switch ($f.Severity) {
                    'Blocker' { [System.Drawing.Color]::FromArgb(255, 110, 110) }
                    'Warning' { [System.Drawing.Color]::FromArgb(255, 210, 90) }
                    'Info'    { [System.Drawing.Color]::FromArgb(110, 210, 255) }
                    default   { [System.Drawing.Color]::FromArgb(115, 230, 145) }
                }
                $row.Cells[0].Style.ForeColor = $sevColor
            }
            if ($dgvFindings.Rows.Count -gt 0) {
                $dgvFindings.Rows[0].Selected = $true
            }
        }

        $refreshAll = {
            $rep = $state.Report
            if ($null -eq $rep) { return }

            $lblMeta.Text = Get-AIOString 'sysprep.gui_mount_meta_fmt' $rep.MountDir $rep.ControlSet $rep.GeneratedAt
            switch ($rep.OverallStatus) {
                'Blocked' {
                    $lblVerdict.Text = Get-AIOString 'sysprep.status_blocked'
                    $lblVerdict.BackColor = [System.Drawing.Color]::FromArgb(135, 30, 35)
                    $lblVerdict.ForeColor = [System.Drawing.Color]::White
                }
                'Warning' {
                    $lblVerdict.Text = Get-AIOString 'sysprep.status_warning'
                    $lblVerdict.BackColor = [System.Drawing.Color]::FromArgb(145, 95, 15)
                    $lblVerdict.ForeColor = [System.Drawing.Color]::White
                }
                default {
                    $lblVerdict.Text = Get-AIOString 'sysprep.status_ready'
                    $lblVerdict.BackColor = [System.Drawing.Color]::FromArgb(25, 110, 50)
                    $lblVerdict.ForeColor = [System.Drawing.Color]::White
                }
            }
            $lblVerdictStats.Text = Get-AIOString 'sysprep.gui_verdict_stats_fmt' $rep.BlockersCount $rep.WarningsCount $rep.OkCount
            $lblStatus.Text = Get-AIOString 'sysprep.gui_status_ready' $rep.BlockersCount $rep.WarningsCount $rep.OkCount

            & $renderFindingsGrid

            # Tab 2: Panther
            $dgvPantherFiles.Rows.Clear()
            $p = $rep.PantherSummary
            if ($null -ne $p) {
                foreach ($pf in $p.InspectedFiles) {
                    $stTxt = if ($pf.Exists) { Get-AIOString 'sysprep.gui_panther_present' } else { Get-AIOString 'sysprep.gui_panther_missing' }
                    $rP = $dgvPantherFiles.Rows.Add($pf.RelativePath, $stTxt, ([string]$pf.SizeBytes + ' B'), [string]$pf.ErrorLines)
                    foreach ($cell in $dgvPantherFiles.Rows[$rP].Cells) { $cell.ToolTipText = "$($pf.RelativePath) - $stTxt" }
                    if ($pf.ErrorLines -gt 0) {
                        $dgvPantherFiles.Rows[$rP].Cells[3].Style.ForeColor = [System.Drawing.Color]::FromArgb(255, 200, 90)
                    } elseif ($pf.Exists) {
                        $dgvPantherFiles.Rows[$rP].Cells[1].Style.ForeColor = [System.Drawing.Color]::FromArgb(115, 230, 145)
                    } else {
                        $dgvPantherFiles.Rows[$rP].DefaultCellStyle.ForeColor = [System.Drawing.Color]::Gray
                    }
                }
                $appxTxt = if ($p.AppxBlockers.Count -gt 0) { $p.AppxBlockers -join ', ' } else { '-' }
                $codeTxt = if ($p.ErrorCodes.Count -gt 0) { $p.ErrorCodes -join ', ' } else { '-' }
                $provTxt = if ($p.FailingProviders.Count -gt 0) { $p.FailingProviders -join ', ' } else { '-' }
                $lblPantherSummary.Text = Get-AIOString 'sysprep.gui_panther_meta_fmt' $appxTxt $codeTxt $provTxt
                if ($p.ErrorExcerpts.Count -gt 0) {
                    $txtPantherExcerpts.Text = ($p.ErrorExcerpts -join [Environment]::NewLine)
                } else {
                    $txtPantherExcerpts.Text = Get-AIOString 'sysprep.panther_no_errors'
                }
                $btnCopyExcerpts.Enabled = ($p.ErrorExcerpts.Count -gt 0)
            } else {
                $lblPantherSummary.Text = Get-AIOString 'sysprep.panther_no_data'
                $txtPantherExcerpts.Text = Get-AIOString 'sysprep.panther_no_data'
                $btnCopyExcerpts.Enabled = $false
            }

            # Tab 3: Reparaciones Seguras
            $dgvRepairs.Rows.Clear()
            $seenRep = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($f in $rep.Findings) {
                if ([string]::IsNullOrWhiteSpace($f.RepairId)) { continue }
                if (-not $seenRep.Add($f.RepairId)) { continue }
                $promptKey = "sysprep.repair_prompt_$($f.RepairId.ToLowerInvariant())"
                $actText = Get-AIOString $promptKey
                if ($actText -eq $promptKey) { $actText = $f.Recommendation }
                $rRep = $dgvRepairs.Rows.Add($false, $f.RepairId, $f.Title, $actText)
                foreach ($cell in $dgvRepairs.Rows[$rRep].Cells) { $cell.ToolTipText = $actText }
            }
            & $updateSelectedRepairCount
        }

        # --- Manejadores de Eventos ---
        $dgvFindings.Add_SelectionChanged({
            if ($dgvFindings.SelectedRows.Count -eq 0) {
                $txtFindingDetail.Text = ''
                return
            }
            $f = $dgvFindings.SelectedRows[0].Tag
            if ($null -eq $f) {
                $txtFindingDetail.Text = ''
                return
            }
            $lines = New-Object 'System.Collections.Generic.List[string]'
            $lines.Add("[$($f.Severity)] $($f.Title) ($($f.CheckId))")
            $lines.Add((Get-AIOString 'sysprep.gui_detail_summary') + ' ' + $f.Summary)
            if ($f.Details -and $f.Details.Count -gt 0) {
                $lines.Add('')
                $lines.Add((Get-AIOString 'sysprep.gui_detail_details'))
                foreach ($d in $f.Details) { $lines.Add("  - $d") }
            }
            if (-not [string]::IsNullOrWhiteSpace($f.Recommendation)) {
                $lines.Add('')
                $lines.Add((Get-AIOString 'sysprep.gui_detail_rec') + ' ' + $f.Recommendation)
            }
            if (-not [string]::IsNullOrWhiteSpace($f.RepairId)) {
                $lines.Add((Get-AIOString 'sysprep.gui_detail_repair') + ' ' + $f.RepairId)
            }
            $txtFindingDetail.Text = ($lines.ToArray() -join [Environment]::NewLine)
        })

        $cmbFilter.Add_SelectedIndexChanged({ & $renderFindingsGrid })

        $dgvRepairs.Add_CurrentCellDirtyStateChanged({
            if ($dgvRepairs.IsCurrentCellDirty) {
                [void]$dgvRepairs.CommitEdit([System.Windows.Forms.DataGridViewDataErrorContexts]::Commit)
            }
        })
        $dgvRepairs.Add_CellValueChanged({ param($s, $e) if ($e.ColumnIndex -eq 0) { & $updateSelectedRepairCount } })

        $btnRepSelAll.Add_Click({
            foreach ($rw in $dgvRepairs.Rows) { $rw.Cells[0].Value = $true }
            & $updateSelectedRepairCount
        })
        $btnRepSelNone.Add_Click({
            foreach ($rw in $dgvRepairs.Rows) { $rw.Cells[0].Value = $false }
            & $updateSelectedRepairCount
        })

        $btnCopyExcerpts.Add_Click({
            try {
                if (-not [string]::IsNullOrWhiteSpace($txtPantherExcerpts.Text)) {
                    [System.Windows.Forms.Clipboard]::SetText($txtPantherExcerpts.Text)
                    $lblStatus.Text = Get-AIOString 'sysprep.gui_copied_ok'
                }
            } catch {
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'sysprep.gui_err_clipboard' $_.Exception.Message),
                    (Get-AIOString 'sysprep.gui_title'),
                    'OK', 'Warning'
                ) | Out-Null
            }
        })

        $btnRescan.Add_Click({
            if ($state.IsBusy) { return }
            $state.IsBusy = $true
            $lblStatus.Text = Get-AIOString 'sysprep.gui_status_scanning'
            $form.UseWaitCursor = $true
            try {
                [System.Windows.Forms.Application]::DoEvents()
                $state.Report = Invoke-AIOSysprepOfflineDiagnostics -MountDir $state.MountDir -SkipHiveMount:$state.SkipHiveMount
                & $refreshAll
            } catch {
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'sysprep.gui_err_rescan' $_.Exception.Message),
                    (Get-AIOString 'sysprep.gui_title'),
                    'OK', 'Error'
                ) | Out-Null
            } finally {
                $state.IsBusy = $false
                $form.UseWaitCursor = $false
                & $updateSelectedRepairCount
            }
        })

        $btnApplyRepairs.Add_Click({
            if ($state.IsBusy) { return }
            $selectedIds = New-Object 'System.Collections.Generic.List[string]'
            foreach ($rw in $dgvRepairs.Rows) {
                if ($rw.Cells[0].Value -eq $true) {
                    $selectedIds.Add([string]$rw.Cells[1].Value)
                }
            }
            if ($selectedIds.Count -eq 0) { return }

            $confirmText = Get-AIOString 'sysprep.gui_repairs_confirm_msg' ($selectedIds.ToArray() -join ', ')
            $dlgRes = [System.Windows.Forms.MessageBox]::Show(
                $confirmText,
                (Get-AIOString 'sysprep.gui_title'),
                'YesNo', 'Question'
            )
            if ($dlgRes -ne [System.Windows.Forms.DialogResult]::Yes) { return }

            $state.IsBusy = $true
            $lblStatus.Text = Get-AIOString 'sysprep.gui_status_repairing'
            $form.UseWaitCursor = $true
            try {
                [System.Windows.Forms.Application]::DoEvents()
                $repRes = Invoke-AIOSysprepSafeRepairs -Report $state.Report -MountDir $state.MountDir -SkipHiveMount:$state.SkipHiveMount -AutoConfirmRepairIds $selectedIds.ToArray() -OnlyAutoConfirmed
                $state.Report = Invoke-AIOSysprepOfflineDiagnostics -MountDir $state.MountDir -SkipHiveMount:$state.SkipHiveMount
                & $refreshAll
                $doneMsg = Get-AIOString 'sysprep.gui_repairs_result_msg' $repRes.Applied.Count $repRes.Skipped.Count $repRes.Failed.Count
                $icon = if ($repRes.Failed.Count -gt 0) { 'Warning' } else { 'Information' }
                [System.Windows.Forms.MessageBox]::Show($doneMsg, (Get-AIOString 'sysprep.gui_title'), 'OK', $icon) | Out-Null
            } catch {
                [System.Windows.Forms.MessageBox]::Show(
                    $_.Exception.Message,
                    (Get-AIOString 'sysprep.gui_title'),
                    'OK', 'Error'
                ) | Out-Null
            } finally {
                $state.IsBusy = $false
                $form.UseWaitCursor = $false
                & $updateSelectedRepairCount
            }
        })

        $btnExport.Add_Click({
            try {
                $exp = Export-AIOSysprepReport -Report $state.Report
                $lblStatus.Text = Get-AIOString 'sysprep.gui_status_exported' $exp.HtmlPath
                $askOpen = [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'sysprep.gui_export_open_prompt' $exp.HtmlPath $exp.JsonPath),
                    (Get-AIOString 'sysprep.gui_title'),
                    'YesNo', 'Information'
                )
                if ($askOpen -eq [System.Windows.Forms.DialogResult]::Yes -and (Test-Path -LiteralPath $exp.HtmlPath)) {
                    Start-Process -FilePath $exp.HtmlPath | Out-Null
                }
            } catch {
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'sysprep.gui_err_export' $_.Exception.Message),
                    (Get-AIOString 'sysprep.gui_title'),
                    'OK', 'Error'
                ) | Out-Null
            }
        })

        $btnOpenLogs.Add_Click({
            $logFolder = Get-AIOSysprepMountLogDir
            if (-not (Test-Path -LiteralPath $logFolder)) {
                New-Item -Path $logFolder -ItemType Directory -Force | Out-Null
            }
            Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $logFolder + '"') | Out-Null
        })

        $btnClose.Add_Click({ $form.Close() })

        & $refreshAll
        if (Get-Command -Name 'Initialize-AIOFormToolTips' -ErrorAction SilentlyContinue) {
            Initialize-AIOFormToolTips -Form $form -ToolTip $toolTip
        } else {
            $form.Add_Shown({ $form.Activate() })
        }

        if ($NoShowDialog) {
            return [PSCustomObject]@{
                FormTitle       = $form.Text
                VerdictText     = $lblVerdict.Text
                FindingsRows    = $dgvFindings.Rows.Count
                PantherFileRows = $dgvPantherFiles.Rows.Count
                RepairRows      = $dgvRepairs.Rows.Count
                TabCount        = $tabs.TabPages.Count
            }
        }

        [void]$form.ShowDialog()
    } finally {
        if ($null -ne $toolTip) { $toolTip.Dispose() }
        if ($null -ne $form) { $form.Dispose() }
        foreach ($fnt in $ownedFonts) {
            if ($null -ne $fnt) { $fnt.Dispose() }
        }
    }
}

function Show-SysprepDiag-Menu {
    <#
    .SYNOPSIS
        Punto de entrada del Diagnostico Offline de Sysprep (abre la GUI WinForms).
    #>
    [CmdletBinding()]
    param()

    if ($Script:IMAGE_MOUNTED -eq 0 -or [string]::IsNullOrWhiteSpace($Script:MOUNT_DIR)) {
        Write-AIOSysprepWrappedWarning (Get-AIOString 'sysprep.err_require_mount')
        Pause
        return
    }

    try {
        Show-SysprepDiag-GUI
    } catch {
        Write-AIOSysprepLog -LogLevel 'ERROR' -Message "Modulo-Sysprep: Error al abrir GUI WinForms - $($_.Exception.Message)"
        Write-AIOSysprepWrappedWarning (Get-AIOString 'sysprep.gui_open_failed' $_.Exception.Message)
        Pause
    }
}
