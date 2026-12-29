# ==============================================================================
#  Modulo-MotorUUP
#
#  CONTENIDO   : ConvertFrom-AIOUupBuildListJson, Get-AIOUupBuilds,
#                Get-AIOUupLanguages, Get-AIOUupEditions,
#                ConvertFrom-AIOUupFileListJson, Get-AIOUupFileList,
#                Resolve-AIOUupPackagePlan, Test-AIOUupCacheIntegrity,
#                Invoke-AIOUupDownload, Invoke-AIOUupDownloadUpdatesOnly,
#                Select-AIOUupLanguagePackFiles, Invoke-AIOUupDownloadLanguagePacks,
#                Invoke-AIOUupComposeImage
#  INTEGRACION : Disenado para cargarse mediante dot-source desde
#                AdminImagenOffline. No usa exit ni modifica funciones del nucleo.
#
#  DEPENDENCIAS HEREDADAS (opcionales, con respaldo interno):
#    - Write-Log                 : registro principal de eventos.
#    - Get-AIOString             : resolucion i18n (descargaiso.*).
#    - $Script:ISO_DOWNLOAD_DIR  : directorio raiz de cache de descargas/catalogos.
#    - Test-AIOEsdFileHash       : verificacion criptografica SHA-1/SHA-256.
#    - ConvertFrom-AIOWimlibInfoOutput : parser wimlib-imagex info.
#    - New-AIODismScratchDir     : creacion segura de ScratchDir para DISM.
#    - Remove-AIODismScratchDir  : limpieza segura de ScratchDir para DISM.
#
#  DEPENDENCIAS EXTERNAS:
#    - Tools\wimlib\wimlib-imagex.exe
#    - Tools\oscdimg.exe (Windows ADK o carpeta Tools)
#    - dism.exe (integracion SSU/LCU y opcional .NET Framework 3.5)
#    - robocopy.exe (salida en carpeta editable)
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

$script:AIOUup_ApiBaseUrl = 'https://api.uupdump.net'
$script:AIOUup_UserAgent = 'AdminImagenOffline/1.5.23 (UUP-Engine)'
$script:AIOUup_LastApiCallUtc = [datetime]::MinValue

# ------------------------------------------------------------------------------
# Helpers internos de infraestructura (log, i18n, rutas, validacion, HTTP, proc)
# ------------------------------------------------------------------------------

function Write-AIOUupLog {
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
            Write-Log -LogLevel $LogLevel -Message "MotorUUP: $Message"
            return
        }
    } catch {}
}

function Get-AIOUupText {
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

function Get-AIOUupProjectRoot {
    [CmdletBinding()]
    param()

    $baseDir = if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) {
        $PSScriptRoot
    } else {
        $PWD.Path
    }

    $leaf = Split-Path -Path $baseDir -Leaf
    if ([string]::Equals($leaf, 'Script', [System.StringComparison]::OrdinalIgnoreCase)) {
        $parent = Split-Path -Path $baseDir -Parent
        if (-not [string]::IsNullOrWhiteSpace($parent)) { return $parent }
    }
    return $baseDir
}

function Get-AIOUupRootDownloadDir {
    [CmdletBinding()]
    param()

    $cfgVar = Get-Variable -Name 'ISO_DOWNLOAD_DIR' -Scope Script -ErrorAction SilentlyContinue
    if ($null -ne $cfgVar -and -not [string]::IsNullOrWhiteSpace([string]$cfgVar.Value)) {
        return ([System.IO.Path]::GetFullPath([string]$cfgVar.Value))
    }

    $root = Get-AIOUupProjectRoot
    return (Join-Path -Path $root -ChildPath 'DescargasISO')
}

function Get-AIOUupCatalogCacheDir {
    [CmdletBinding()]
    param([string]$OverrideDir = '')

    if (-not [string]::IsNullOrWhiteSpace($OverrideDir)) {
        return ([System.IO.Path]::GetFullPath($OverrideDir))
    }
    return (Join-Path -Path (Get-AIOUupRootDownloadDir) -ChildPath 'Catalogs\UUP')
}

function Get-AIOUupDownloadsRootDir {
    [CmdletBinding()]
    param([string]$OverrideDir = '')

    if (-not [string]::IsNullOrWhiteSpace($OverrideDir)) {
        return ([System.IO.Path]::GetFullPath($OverrideDir))
    }
    return (Join-Path -Path (Get-AIOUupRootDownloadDir) -ChildPath 'UUP')
}

function Enable-AIOUupTls12 {
    try {
        $tls12 = [System.Net.SecurityProtocolType]::Tls12
        if (([System.Net.ServicePointManager]::SecurityProtocol -band $tls12) -eq 0) {
            [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor $tls12
        }
    } catch {}
    try {
        [System.Net.ServicePointManager]::DefaultConnectionLimit = [Math]::Max(32, [System.Net.ServicePointManager]::DefaultConnectionLimit)
    } catch {}
    try {
        [System.Net.ServicePointManager]::Expect100Continue = $false
    } catch {}
}

function Test-AIOUupGuid {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    return ($Value.Trim() -match '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')
}

function Test-AIOUupHttpUrl {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Url)

    if ([string]::IsNullOrWhiteSpace($Url)) { return $false }
    $parsed = $null
    if (-not [System.Uri]::TryCreate($Url.Trim(), [System.UriKind]::Absolute, [ref]$parsed)) {
        return $false
    }
    return ($parsed.Scheme -eq 'http' -or $parsed.Scheme -eq 'https')
}

function Get-AIOUupSafeFileName {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$FileName)

    if ([string]::IsNullOrWhiteSpace($FileName)) { return '' }
    $trimmed = $FileName.Trim()
    if ($trimmed.IndexOf([char]0) -ge 0) { return '' }
    if ($trimmed -match '[\\/]' -or $trimmed -eq '.' -or $trimmed -eq '..') { return '' }
    $leaf = [System.IO.Path]::GetFileName($trimmed)
    if ([string]::IsNullOrWhiteSpace($leaf)) { return '' }
    $invalidChars = [System.IO.Path]::GetInvalidFileNameChars()
    if ($leaf.IndexOfAny($invalidChars) -ge 0) { return '' }
    if ($leaf.StartsWith('..') -and ($leaf.Length -eq 2 -or $leaf[2] -eq '.')) { return '' }
    return $leaf
}

function Test-AIOUupPathUnderRoot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$CandidatePath,
        [Parameter(Mandatory = $true)][string]$RootDir
    )

    try {
        $fullRoot = [System.IO.Path]::GetFullPath($RootDir).TrimEnd('\', '/') + '\'
        $fullCandidate = [System.IO.Path]::GetFullPath($CandidatePath)
        return $fullCandidate.StartsWith($fullRoot, [System.StringComparison]::OrdinalIgnoreCase)
    } catch {
        return $false
    }
}

function Get-AIOUupSafeToken {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Value,
        [int]$MaxLen = 64
    )

    if ([string]::IsNullOrWhiteSpace($Value)) { return '' }
    $clean = ($Value.Trim() -replace '[^a-zA-Z0-9._-]', '_') -replace '_+', '_'
    $clean = $clean.Trim('_', '.')
    if ($clean.Length -gt $MaxLen) { $clean = $clean.Substring(0, $MaxLen).TrimEnd('_', '.') }
    return $clean
}

function ConvertFrom-AIOUupUnixEpoch {
    [CmdletBinding()]
    param([object]$EpochValue)

    if ($null -eq $EpochValue) { return $null }
    [long]$epoch = 0L
    $raw = ([string]$EpochValue).Trim()
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    if (-not [long]::TryParse($raw, [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$epoch)) {
        return $null
    }
    if ($epoch -le 0) { return $null }
    try {
        return [System.DateTimeOffset]::FromUnixTimeSeconds($epoch).UtcDateTime
    } catch {
        try {
            return ([datetime]'1970-01-01T00:00:00Z').AddSeconds([double]$epoch)
        } catch {
            return $null
        }
    }
}

function Get-AIOUupPropertyValue {
    [CmdletBinding()]
    param(
        [AllowNull()]$Object,
        [Parameter(Mandatory = $true)][string]$Name,
        $Default = $null
    )

    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $Default
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $Default
}

function Get-AIOUupNormalizedArch {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Arch)

    if ([string]::IsNullOrWhiteSpace($Arch)) { return '' }
    $norm = $Arch.Trim().ToLowerInvariant()
    switch ($norm) {
        'x86_64'  { return 'x64' }
        'amd64'   { return 'x64' }
        'x64'     { return 'x64' }
        'aarch64' { return 'arm64' }
        'arm64'   { return 'arm64' }
        'a64'     { return 'arm64' }
        'x86'     { return 'x86' }
        'i386'    { return 'x86' }
        default   { return $norm }
    }
}

function Get-AIOUupStatusObject {
    [CmdletBinding()]
    param([bool]$IsDownloaded)

    if ($IsDownloaded) {
        return [pscustomobject]@{
            Code = 'Downloaded'
            Text = (Get-AIOUupText -Key 'descargaiso.status_downloaded' -Fallback 'Descargado')
        }
    }
    return [pscustomobject]@{
        Code = 'Available'
        Text = (Get-AIOUupText -Key 'descargaiso.status_available' -Fallback 'Disponible')
    }
}

function Format-AIOUupWindowsArg {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Value)

    if ($null -eq $Value) { return '""' }
    if ($Value.Length -eq 0) { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $backslashes = 0
    for ($i = 0; $i -lt $Value.Length; $i++) {
        $ch = $Value[$i]
        if ($ch -eq '\') {
            $backslashes++
        } elseif ($ch -eq '"') {
            [void]$sb.Append('\', ($backslashes * 2 + 1))
            [void]$sb.Append('"')
            $backslashes = 0
        } else {
            if ($backslashes -gt 0) {
                [void]$sb.Append('\', $backslashes)
                $backslashes = 0
            }
            [void]$sb.Append($ch)
        }
    }
    if ($backslashes -gt 0) {
        [void]$sb.Append('\', ($backslashes * 2))
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Wait-AIOUupCancellableMs {
    [CmdletBinding()]
    param(
        [int]$Milliseconds,
        [scriptblock]$CancelCheck = $null
    )

    if ($Milliseconds -le 0) { return $false }
    $remaining = $Milliseconds
    while ($remaining -gt 0) {
        if ($null -ne $CancelCheck) {
            $shouldCancel = $false
            try { $shouldCancel = [bool](& $CancelCheck) } catch {}
            if ($shouldCancel) { return $true }
        }
        $slice = [Math]::Min(200, $remaining)
        Start-Sleep -Milliseconds $slice
        $remaining -= $slice
    }
    return $false
}

function Test-AIOUupCancelRequested {
    [CmdletBinding()]
    param([scriptblock]$CancelCheck = $null)

    if ($null -eq $CancelCheck) { return $false }
    try { return [bool](& $CancelCheck) } catch { return $false }
}

function Get-AIOUupSha256HexShort {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Text)

    $sha = $null
    try {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
        $hash = $sha.ComputeHash($bytes)
        return (([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant().Substring(0, 12))
    } finally {
        if ($null -ne $sha) { try { $sha.Dispose() } catch {} }
    }
}

function Read-AIOUupUtf8File {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)

    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Write-AIOUupUtf8NoBomFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Content
    )

    $parent = Split-Path -Path $Path -Parent
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -Path $parent -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }
    $enc = New-Object System.Text.UTF8Encoding($false)
    $tmpPath = "$Path.tmp"
    try {
        [System.IO.File]::WriteAllText($tmpPath, $Content, $enc)
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
        }
        Move-Item -LiteralPath $tmpPath -Destination $Path -Force -ErrorAction Stop
    } finally {
        if (Test-Path -LiteralPath $tmpPath -PathType Leaf) {
            Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue
        }
    }
}

function Invoke-AIOUupApiJsonRequest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [int]$TimeoutSec = 25,
        [int]$MaxRetries = 4,
        [int]$MinSpacingMs = 500,
        [scriptblock]$CancelCheck = $null
    )

    if (-not (Test-AIOUupHttpUrl -Url $Url)) {
        throw (Get-AIOUupText -Key 'descargaiso.err_invalid_url' -FormatArgs @($Url) -Fallback "Invalid URL: $Url")
    }

    Enable-AIOUupTls12

    $attempt = 0
    while ($true) {
        if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
            throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.'))
        }

        if ($MinSpacingMs -gt 0 -and $script:AIOUup_LastApiCallUtc -gt [datetime]::MinValue) {
            $elapsedMs = ([datetime]::UtcNow - $script:AIOUup_LastApiCallUtc).TotalMilliseconds
            if ($elapsedMs -lt $MinSpacingMs) {
                $waitMs = [int][Math]::Ceiling($MinSpacingMs - $elapsedMs)
                if (Wait-AIOUupCancellableMs -Milliseconds $waitMs -CancelCheck $CancelCheck) {
                    throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.'))
                }
            }
        }

        $req = $null
        $resp = $null
        $inStream = $null
        $reader = $null
        $statusCode = 0
        $retryAfterSec = 0
        $errorBody = ''

        try {
            $script:AIOUup_LastApiCallUtc = [datetime]::UtcNow
            $req = [System.Net.HttpWebRequest]::Create($Url)
            $req.Method = 'GET'
            $req.AllowAutoRedirect = $true
            $req.MaximumAutomaticRedirections = 5
            $req.Timeout = [Math]::Max(5, $TimeoutSec) * 1000
            $req.ReadWriteTimeout = [Math]::Max(10, $TimeoutSec) * 1000
            $req.UserAgent = $script:AIOUup_UserAgent
            $req.Accept = 'application/json'
            $req.AutomaticDecompression = ([System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate)

            $resp = $req.GetResponse()
            $inStream = $resp.GetResponseStream()
            $reader = New-Object System.IO.StreamReader($inStream, [System.Text.Encoding]::UTF8)
            $jsonText = $reader.ReadToEnd()

            # Check API-level error inside HTTP 200 JSON payload (skip re-parsing multi-MB catalog payloads)
            if (-not [string]::IsNullOrWhiteSpace($jsonText) -and $jsonText.Length -lt 4096 -and $jsonText -match '"error"\s*:') {
                $parsedCheck = $null
                try { $parsedCheck = $jsonText | ConvertFrom-Json } catch { $parsedCheck = $null }
                if ($null -ne $parsedCheck) {
                    $respNode = Get-AIOUupPropertyValue -Object $parsedCheck -Name 'response'
                    $apiErr = [string](Get-AIOUupPropertyValue -Object $respNode -Name 'error' -Default '')
                    if (-not [string]::IsNullOrWhiteSpace($apiErr)) {
                        if ($apiErr -eq 'USER_RATE_LIMITED' -and $attempt -lt $MaxRetries) {
                            $attempt++
                            $delayMs = [Math]::Min(20000, 2000 * [Math]::Pow(2, $attempt - 1))
                            Write-AIOUupLog -LogLevel WARN -Message "API rate-limited (JSON error). Retry $attempt/$MaxRetries in ${delayMs}ms: $Url"
                            if (Wait-AIOUupCancellableMs -Milliseconds ([int]$delayMs) -CancelCheck $CancelCheck) {
                                throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.'))
                            }
                            continue
                        }
                        if ($apiErr -eq 'USER_RATE_LIMITED') {
                            throw (Get-AIOUupText -Key 'descargaiso.uup_err_rate_limited' -Fallback 'UUP dump API temporarily rate-limited requests (HTTP 429). Please retry in a few seconds.')
                        }
                        throw (Get-AIOUupText -Key 'descargaiso.uup_err_api_failed' -FormatArgs @('API', $apiErr) -Fallback "UUP dump API error (API): $apiErr")
                    }
                }
            }

            return $jsonText
        } catch [System.OperationCanceledException] {
            throw
        } catch [System.Net.WebException] {
            $webResp = $_.Exception.Response
            if ($null -ne $webResp) {
                try { $statusCode = [int]$webResp.StatusCode } catch {}
                try {
                    $raHeader = $webResp.Headers['Retry-After']
                    if (-not [string]::IsNullOrWhiteSpace($raHeader)) {
                        [int]$parsedRa = 0
                        if ([int]::TryParse($raHeader.Trim(), [ref]$parsedRa)) {
                            $retryAfterSec = [Math]::Max(1, [Math]::Min(20, $parsedRa))
                        }
                    }
                } catch {}
                $errStream = $null
                $errReader = $null
                try {
                    $errStream = $webResp.GetResponseStream()
                    if ($null -ne $errStream) {
                        $errReader = New-Object System.IO.StreamReader($errStream, [System.Text.Encoding]::UTF8)
                        $errorBody = $errReader.ReadToEnd()
                    }
                } catch {} finally {
                    if ($null -ne $errReader) { try { $errReader.Dispose() } catch {} }
                    if ($null -ne $errStream) { try { $errStream.Dispose() } catch {} }
                    try { $webResp.Dispose() } catch {}
                }
            }

            $apiCode = ''
            if (-not [string]::IsNullOrWhiteSpace($errorBody)) {
                try {
                    $errObj = $errorBody | ConvertFrom-Json
                    $errResp = Get-AIOUupPropertyValue -Object $errObj -Name 'response'
                    $apiCode = [string](Get-AIOUupPropertyValue -Object $errResp -Name 'error' -Default '')
                } catch {}
            }

            $isRetryable = ($statusCode -eq 429 -or $statusCode -eq 500 -or $statusCode -eq 502 -or $statusCode -eq 503 -or $statusCode -eq 504 -or $statusCode -eq 0 -or $apiCode -eq 'USER_RATE_LIMITED')
            if ($isRetryable -and $attempt -lt $MaxRetries) {
                $attempt++
                $isTimeout = ($statusCode -eq 0 -or $_.Exception.Status -eq [System.Net.WebExceptionStatus]::Timeout)
                $delayMs = if ($retryAfterSec -gt 0) {
                    $retryAfterSec * 1000
                } elseif ($isTimeout) {
                    2000
                } else {
                    [Math]::Min(20000, 2000 * [Math]::Pow(2, $attempt - 1))
                }
                Write-AIOUupLog -LogLevel WARN -Message "API HTTP $statusCode ($apiCode). Retry $attempt/$MaxRetries in ${delayMs}ms: $Url"
                if (Wait-AIOUupCancellableMs -Milliseconds ([int]$delayMs) -CancelCheck $CancelCheck) {
                    throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.'))
                }
                continue
            }

            if ($statusCode -eq 429 -or $apiCode -eq 'USER_RATE_LIMITED') {
                throw (Get-AIOUupText -Key 'descargaiso.uup_err_rate_limited' -Fallback 'UUP dump API temporarily rate-limited requests (HTTP 429). Please retry in a few seconds.')
            }
            $detail = if (-not [string]::IsNullOrWhiteSpace($apiCode)) { $apiCode } else { $_.Exception.Message }
            throw (Get-AIOUupText -Key 'descargaiso.uup_err_api_failed' -FormatArgs @($statusCode, $detail) -Fallback "UUP dump API error ($statusCode): $detail")
        } finally {
            if ($null -ne $reader)   { try { $reader.Dispose() } catch {} }
            if ($null -ne $inStream) { try { $inStream.Dispose() } catch {} }
            if ($null -ne $resp)     { try { $resp.Dispose() } catch {} }
        }
    }
}

function Resolve-AIOUupToolPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][ValidateSet('wimlib', 'oscdimg', 'dism', 'robocopy')][string]$Tool,
        [string]$OverridePath = ''
    )

    if (-not [string]::IsNullOrWhiteSpace($OverridePath)) {
        if (Test-Path -LiteralPath $OverridePath -PathType Leaf) {
            return (Get-Item -LiteralPath $OverridePath -ErrorAction Stop).FullName
        }
        return ''
    }

    $projectRoot = Get-AIOUupProjectRoot
    $candidates = @()
    $cmdName = ''
    switch ($Tool) {
        'wimlib' {
            $candidates = @((Join-Path -Path $projectRoot -ChildPath 'Tools\wimlib\wimlib-imagex.exe'))
            $cmdName = 'wimlib-imagex.exe'
        }
        'oscdimg' {
            $candidates = @((Join-Path -Path $projectRoot -ChildPath 'Tools\oscdimg.exe'))
            if (-not [string]::IsNullOrWhiteSpace(${env:ProgramFiles(x86)})) {
                $candidates += (Join-Path -Path ${env:ProgramFiles(x86)} -ChildPath 'Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe')
            }
            $cmdName = 'oscdimg.exe'
        }
        'dism' {
            if (-not [string]::IsNullOrWhiteSpace($env:SystemRoot)) {
                $candidates = @((Join-Path -Path $env:SystemRoot -ChildPath 'System32\dism.exe'))
            }
            $cmdName = 'dism.exe'
        }
        'robocopy' {
            if (-not [string]::IsNullOrWhiteSpace($env:SystemRoot)) {
                $candidates = @((Join-Path -Path $env:SystemRoot -ChildPath 'System32\robocopy.exe'))
            }
            $cmdName = 'robocopy.exe'
        }
    }

    foreach ($cand in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($cand) -and (Test-Path -LiteralPath $cand -PathType Leaf)) {
            return (Get-Item -LiteralPath $cand -ErrorAction Stop).FullName
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($cmdName)) {
        $cmd = Get-Command -Name $cmdName -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $cmd -and -not [string]::IsNullOrWhiteSpace($cmd.Source)) {
            return $cmd.Source
        }
    }
    return ''
}

function ConvertFrom-AIOUupConsoleBytes {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][byte[]]$Bytes,
        [switch]$TailTruncated
    )

    if ($null -eq $Bytes -or $Bytes.Length -eq 0) { return '' }

    $offset = 0
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) {
        return [System.Text.Encoding]::UTF8.GetString($Bytes, 3, $Bytes.Length - 3)
    }
    if ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE) {
        return [System.Text.Encoding]::Unicode.GetString($Bytes, 2, $Bytes.Length - 2)
    }
    if ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFE -and $Bytes[1] -eq 0xFF) {
        return [System.Text.Encoding]::BigEndianUnicode.GetString($Bytes, 2, $Bytes.Length - 2)
    }

    if ($TailTruncated) {
        $skip = 0
        while ($skip -lt 3 -and ($offset + $skip) -lt $Bytes.Length -and (($Bytes[$offset + $skip] -band 0xC0) -eq 0x80)) {
            $skip++
        }
        $offset += $skip
    }

    $len = $Bytes.Length - $offset
    if ($len -le 0) { return '' }

    # Prefer strict UTF-8 (preserves UTF-8 console output cleanly); fall back to OEM CP (e.g. CP850/CP437) on invalid UTF-8 bytes
    try {
        $strictUtf8 = [System.Text.UTF8Encoding]::new($false, $true)
        return $strictUtf8.GetString($Bytes, $offset, $len)
    } catch [System.Text.DecoderFallbackException] {
        try {
            $providerType = [type]'System.Text.CodePagesEncodingProvider'
            if ($null -ne $providerType) {
                [System.Text.Encoding]::RegisterProvider([System.Text.CodePagesEncodingProvider]::Instance)
            }
        } catch {}

        $oemCp = 0
        try { $oemCp = [System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage } catch {}
        foreach ($cp in @($oemCp, 850, 437)) {
            if ($cp -le 0) { continue }
            try {
                $enc = [System.Text.Encoding]::GetEncoding($cp)
                return $enc.GetString($Bytes, $offset, $len)
            } catch {}
        }
        return [System.Text.Encoding]::Default.GetString($Bytes, $offset, $len)
    }
}

function Read-AIOUupFileShared {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$MaxTailBytes = 0
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    $fs = $null
    $ms = $null
    try {
        $fs = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))
        $tailTruncated = $false
        if ($MaxTailBytes -gt 0 -and $fs.Length -gt $MaxTailBytes) {
            [void]$fs.Seek(-$MaxTailBytes, [System.IO.SeekOrigin]::End)
            $tailTruncated = $true
        }
        $ms = New-Object System.IO.MemoryStream
        $fs.CopyTo($ms)
        return (ConvertFrom-AIOUupConsoleBytes -Bytes ($ms.ToArray()) -TailTruncated:$tailTruncated)
    } catch {
        return ''
    } finally {
        if ($null -ne $ms) { try { $ms.Dispose() } catch {} }
        if ($null -ne $fs) { try { $fs.Dispose() } catch {} }
    }
}

function Get-AIOUupLastPercent {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return $null }
    $matchesCol = [regex]::Matches($Text, '(\d{1,3}(?:[.,]\d+)?)\s*%')
    for ($i = $matchesCol.Count - 1; $i -ge 0; $i--) {
        $raw = $matchesCol[$i].Groups[1].Value.Replace(',', '.')
        [double]$pct = 0.0
        if ([double]::TryParse($raw, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$pct)) {
            if ($pct -ge 0.0 -and $pct -le 100.0) { return $pct }
        }
    }
    return $null
}

function Invoke-AIOUupExternalProcess {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string]$ArgumentString,
        [Parameter(Mandatory = $true)][string]$TempDir,
        [scriptblock]$OnOutputProgress = $null,
        [scriptblock]$CancelCheck = $null,
        [int]$PollIntervalMs = 200
    )

    if (-not (Test-Path -LiteralPath $TempDir -PathType Container)) {
        New-Item -Path $TempDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    $token = [Guid]::NewGuid().ToString('N').Substring(0, 8)
    $outFile = Join-Path -Path $TempDir -ChildPath "uup_proc_${token}.out.log"
    $errFile = Join-Path -Path $TempDir -ChildPath "uup_proc_${token}.err.log"
    $proc = $null
    $cancelled = $false
    $exitCode = -1
    $stdoutText = ''
    $stderrText = ''
    $lastPct = -1

    try {
        $proc = Start-Process -FilePath $FilePath -ArgumentList $ArgumentString -RedirectStandardOutput $outFile -RedirectStandardError $errFile -NoNewWindow -PassThru -ErrorAction Stop
        try { $null = $proc.Handle } catch {}

        while (-not $proc.HasExited) {
            if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
                $cancelled = $true
                try { $proc.Kill() } catch {}
                try { [void]$proc.WaitForExit(5000) } catch {}
                break
            }

            if ($null -ne $OnOutputProgress) {
                $tailOut = Read-AIOUupFileShared -Path $outFile -MaxTailBytes 16384
                $tailErr = Read-AIOUupFileShared -Path $errFile -MaxTailBytes 16384
                $pct = Get-AIOUupLastPercent -Text ($tailOut + "`n" + $tailErr)
                if ($null -ne $pct) {
                    $intPct = [int][Math]::Floor($pct)
                    if ($intPct -ne $lastPct) {
                        $lastPct = $intPct
                        try { & $OnOutputProgress $intPct } catch {}
                    }
                }
            }

            Start-Sleep -Milliseconds ([Math]::Max(50, $PollIntervalMs))
        }

        if (-not $cancelled) {
            try { $proc.WaitForExit() } catch {}
            try {
                if ($null -ne $proc.ExitCode) { $exitCode = [int]$proc.ExitCode }
            } catch {}
        }

        $stdoutText = Read-AIOUupFileShared -Path $outFile -MaxTailBytes 0
        $stderrText = Read-AIOUupFileShared -Path $errFile -MaxTailBytes 0
    } finally {
        if ($null -ne $proc) { try { $proc.Dispose() } catch {} }
        foreach ($f in @($outFile, $errFile)) {
            if (Test-Path -LiteralPath $f) {
                Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
            }
        }
    }

    return [pscustomobject]@{
        ExitCode  = $exitCode
        Cancelled = $cancelled
        StdOut    = $stdoutText
        StdErr    = $stderrText
    }
}

function Format-AIOUupCompactProcessError {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$StdOut = '',
        [AllowEmptyString()][string]$StdErr = '',
        [int]$MaxLength = 900
    )

    $raw = (@($StdErr, $StdOut) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) -join "`n"
    if ([string]::IsNullOrWhiteSpace($raw)) { return '' }

    $cleanLines = New-Object 'System.Collections.Generic.List[string]'
    foreach ($ln in ($raw -split '\r?\n')) {
        $stripped = ($ln -replace '\[[=\s]*\d+(?:\.\d+)?%[=\s]*\]', ' ')
        $stripped = ($stripped -replace '\s+', ' ').Trim()
        if ($stripped.Length -gt 0) {
            [void]$cleanLines.Add($stripped)
        }
    }

    $combined = (($cleanLines.ToArray() -join ' ') -replace '\s+', ' ').Trim()
    if ($MaxLength -gt 20 -and $combined.Length -gt $MaxLength) {
        $headLen = [Math]::Min(220, [int]([Math]::Floor($MaxLength * 0.25)))
        $tailLen = $MaxLength - $headLen - 5
        $combined = $combined.Substring(0, $headLen).TrimEnd() + ' ... ' + $combined.Substring($combined.Length - $tailLen).TrimStart()
    }
    return $combined
}

function Test-AIOUupLocalFileHash {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string]$Sha1 = '',
        [string]$Sha256 = '',
        [scriptblock]$CancelCheck = $null
    )

    $coreHashCmd = Get-Command -Name 'Test-AIOEsdFileHash' -ErrorAction SilentlyContinue
    if ($null -ne $coreHashCmd) {
        return (Test-AIOEsdFileHash -FilePath $FilePath -Sha1 $Sha1 -Sha256 $Sha256 -CancelCheck $CancelCheck)
    }

    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        return [pscustomobject]@{
            Valid        = $false
            Cancelled    = $false
            Algorithm    = ''
            ExpectedHash = ''
            ActualHash   = ''
            FilePath     = $FilePath
            Error        = (Get-AIOUupText -Key 'descargaiso.err_file_missing' -FormatArgs @($FilePath) -Fallback "File does not exist: $FilePath")
        }
    }

    $cleanSha256 = ($Sha256 -replace '[\s-]', '').ToLowerInvariant()
    $cleanSha1 = ($Sha1 -replace '[\s-]', '').ToLowerInvariant()
    $algo = ''
    $expected = ''
    if (-not [string]::IsNullOrWhiteSpace($cleanSha256)) {
        $algo = 'SHA256'
        $expected = $cleanSha256
    } elseif (-not [string]::IsNullOrWhiteSpace($cleanSha1)) {
        $algo = 'SHA1'
        $expected = $cleanSha1
    } else {
        return [pscustomobject]@{
            Valid        = $false
            Cancelled    = $false
            Algorithm    = ''
            ExpectedHash = ''
            ActualHash   = ''
            FilePath     = $FilePath
            Error        = (Get-AIOUupText -Key 'descargaiso.err_invalid_hash' -FormatArgs @('') -Fallback 'Invalid expected hash.')
        }
    }

    $expectedLen = if ($algo -eq 'SHA256') { 64 } else { 40 }
    if ($expected.Length -ne $expectedLen -or $expected -notmatch '^[0-9a-f]+$') {
        return [pscustomobject]@{
            Valid        = $false
            Cancelled    = $false
            Algorithm    = $algo
            ExpectedHash = $expected
            ActualHash   = ''
            FilePath     = $FilePath
            Error        = (Get-AIOUupText -Key 'descargaiso.err_invalid_hash' -FormatArgs @("$algo/$expected") -Fallback "Invalid expected hash ($algo).")
        }
    }

    $hasher = $null
    $fs = $null
    $cancelled = $false
    $actual = ''
    try {
        $hasher = if ($algo -eq 'SHA256') { [System.Security.Cryptography.SHA256]::Create() } else { [System.Security.Cryptography.SHA1]::Create() }
        $fs = New-Object System.IO.FileStream($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        $buf = New-Object byte[] 4194304
        while ($true) {
            if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
                $cancelled = $true
                break
            }
            $read = $fs.Read($buf, 0, $buf.Length)
            if ($read -le 0) { break }
            [void]$hasher.TransformBlock($buf, 0, $read, $null, 0)
        }
        if (-not $cancelled) {
            $empty = New-Object byte[] 0
            [void]$hasher.TransformFinalBlock($empty, 0, 0)
            $actual = ([System.BitConverter]::ToString($hasher.Hash) -replace '-', '').ToLowerInvariant()
        }
    } catch {
        return [pscustomobject]@{
            Valid        = $false
            Cancelled    = $false
            Algorithm    = $algo
            ExpectedHash = $expected
            ActualHash   = ''
            FilePath     = $FilePath
            Error        = $_.Exception.Message
        }
    } finally {
        if ($null -ne $fs)     { try { $fs.Dispose() } catch {} }
        if ($null -ne $hasher) { try { $hasher.Dispose() } catch {} }
    }

    if ($cancelled) {
        return [pscustomobject]@{
            Valid        = $false
            Cancelled    = $true
            Algorithm    = $algo
            ExpectedHash = $expected
            ActualHash   = ''
            FilePath     = $FilePath
            Error        = (Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')
        }
    }

    $ok = [string]::Equals($actual, $expected, [System.StringComparison]::OrdinalIgnoreCase)
    return [pscustomobject]@{
        Valid        = $ok
        Cancelled    = $false
        Algorithm    = $algo
        ExpectedHash = $expected
        ActualHash   = $actual
        FilePath     = $FilePath
        Error        = if ($ok) { '' } else { Get-AIOUupText -Key 'descargaiso.err_hash_mismatch' -FormatArgs @($algo, $expected, $actual) -Fallback "$algo mismatch (expected $expected, actual $actual)." }
    }
}

function New-AIOUupDismScratch {
    [CmdletBinding()]
    param([string]$Prefix = 'uup')

    $coreCmd = Get-Command -Name 'New-AIODismScratchDir' -ErrorAction SilentlyContinue
    if ($null -ne $coreCmd) {
        return (New-AIODismScratchDir -Prefix $Prefix)
    }
    $fallback = Join-Path -Path ([System.IO.Path]::GetTempPath()) ("AIO_${Prefix}_" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -Path $fallback -ItemType Directory -Force -ErrorAction Stop | Out-Null
    return $fallback
}

function Remove-AIOUupDismScratch {
    [CmdletBinding()]
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) { return }
    $coreCmd = Get-Command -Name 'Remove-AIODismScratchDir' -ErrorAction SilentlyContinue
    if ($null -ne $coreCmd) {
        try { Remove-AIODismScratchDir -Path $Path; return } catch {}
    }
    if (Test-Path -LiteralPath $Path) {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Get-AIOUupBuildFolderName {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$UpdateId,
        [string]$Architecture = '',
        [string]$Build = ''
    )

    $idClean = $UpdateId.Trim().ToLowerInvariant()
    $archClean = Get-AIOUupSafeToken -Value (Get-AIOUupNormalizedArch -Arch $Architecture) -MaxLen 12
    $buildClean = Get-AIOUupSafeToken -Value $Build -MaxLen 24
    $parts = @($idClean)
    if (-not [string]::IsNullOrWhiteSpace($archClean))  { $parts += $archClean }
    if (-not [string]::IsNullOrWhiteSpace($buildClean)) { $parts += $buildClean }
    return ($parts -join '_')
}

function Find-AIOUupExistingBuildDir {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$UpdateId,
        [Parameter(Mandatory = $true)][string]$UupRootDir
    )

    if (-not (Test-Path -LiteralPath $UupRootDir -PathType Container)) {
        return $null
    }

    $prefix = $UpdateId.Trim().ToLowerInvariant() + '_'
    $matches = @(Get-ChildItem -LiteralPath $UupRootDir -Directory -ErrorAction SilentlyContinue | Where-Object {
        $_.Name.ToLowerInvariant().StartsWith($prefix) -or [string]::Equals($_.Name, $UpdateId.Trim(), [System.StringComparison]::OrdinalIgnoreCase)
    } | Sort-Object -Property LastWriteTimeUtc -Descending)

    foreach ($dir in $matches) {
        $manifestPath = Join-Path -Path $dir.FullName -ChildPath 'uup-manifest.json'
        $hasManifest = (Test-Path -LiteralPath $manifestPath -PathType Leaf)
        $hasEsd = (@(Get-ChildItem -LiteralPath $dir.FullName -Filter '*.esd' -File -ErrorAction SilentlyContinue).Count -gt 0)
        if ($hasManifest -or $hasEsd) {
            return [pscustomobject]@{
                FullName     = $dir.FullName
                HasManifest  = $hasManifest
                HasEsd       = $hasEsd
                IsDownloaded = ($hasManifest -or $hasEsd)
            }
        }
    }

    if ($matches.Count -gt 0) {
        return [pscustomobject]@{
            FullName     = $matches[0].FullName
            HasManifest  = $false
            HasEsd       = $false
            IsDownloaded = $false
        }
    }
    return $null
}

function Get-AIOUupVersionLabel {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Title,
        [AllowEmptyString()][string]$Build
    )

    $major = 0
    if (-not [string]::IsNullOrWhiteSpace($Build) -and $Build -match '^(\d+)\.') {
        [void][int]::TryParse($matches[1], [ref]$major)
    } elseif (-not [string]::IsNullOrWhiteSpace($Title) -and $Title -match '\((\d+)\.\d+\)') {
        [void][int]::TryParse($matches[1], [ref]$major)
    }

    if ($Title -match '(?i)Windows\s+11,\s*version\s+(\d{2}H[12])') {
        return ('Windows 11 ' + $matches[1].ToUpperInvariant())
    }
    if ($Title -match '(?i)Windows\s+11\s+Version\s+(\d{2}H[12])') {
        return ('Windows 11 ' + $matches[1].ToUpperInvariant())
    }
    if ($Title -match '(?i)Windows\s+10,\s*version\s+(\d{2}H[12])') {
        return ('Windows 10 ' + $matches[1].ToUpperInvariant())
    }
    if ($Title -match '(?i)Windows\s+10\s+Version\s+(\d{2}H[12])') {
        return ('Windows 10 ' + $matches[1].ToUpperInvariant())
    }

    if ($major -eq 28000) { return 'Windows 11 26H1' }
    if ($major -eq 26300) { return 'Windows 11 26H2' }
    if ($major -eq 26200) { return 'Windows 11 25H2' }
    if ($major -eq 26100) { return 'Windows 11 24H2' }
    if ($major -eq 22631) { return 'Windows 11 23H2' }
    if ($major -eq 22621) { return 'Windows 11 22H2' }
    if ($major -eq 22000) { return 'Windows 11 21H2' }
    if ($major -gt 22000) { return 'Windows 11 Insider' }
    if ($major -eq 19045) { return 'Windows 10 22H2' }
    if ($major -eq 19044) { return 'Windows 10 21H2' }
    if ($major -eq 19043) { return 'Windows 10 21H1' }
    if ($major -eq 19042) { return 'Windows 10 20H2' }
    if ($major -eq 19041) { return 'Windows 10 2004' }
    if ($major -ge 10240 -and $major -lt 19041) { return 'Windows 10' }

    if ($Title -match '(?i)Windows\s+11') { return 'Windows 11' }
    if ($Title -match '(?i)Windows\s+10') { return 'Windows 10' }
    if ($Title -match '(?i)Server')      { return 'Windows Server' }
    return 'Windows'
}

function Get-AIOUupChannelLabel {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Title,
        [AllowEmptyString()][string]$Build,
        [AllowEmptyString()][string]$Ring = ''
    )

    if (-not [string]::IsNullOrWhiteSpace($Ring)) {
        switch ($Ring.Trim().ToUpperInvariant()) {
            'RETAIL'   { return 'Retail' }
            'RP'       { return 'Release Preview' }
            'WIS'      { return 'Insider' }
            'WIF'      { return 'Insider' }
            'DEV'      { return 'Insider' }
            'BETA'     { return 'Insider' }
            'CANARY'   { return 'Insider' }
        }
    }

    $major = 0
    if (-not [string]::IsNullOrWhiteSpace($Build) -and $Build -match '^(\d+)\.') {
        [void][int]::TryParse($matches[1], [ref]$major)
    }

    if ($Title -match '(?i)Release\s+Preview|Preview\s+Update') {
        if ($Title -match '(?i)Insider\s+Preview') { return 'Insider' }
        return 'Release Preview'
    }
    if ($Title -match '(?i)Insider\s+Preview|rs_prerelease|ni_release|zn_release|br_release|Canary\s+Channel|Dev\s+Channel|Beta\s+Channel') {
        return 'Insider'
    }
    if ($major -ge 26220 -and $Title -notmatch '(?i)Windows\s+11,\s*version\s+2[456]H[12]') {
        return 'Insider'
    }
    return 'Retail'
}

function Get-AIOUupKbNumber {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Name)

    if (-not [string]::IsNullOrWhiteSpace($Name) -and $Name -match '(?i)KB(\d{5,9})') {
        [long]$kb = 0L
        if ([long]::TryParse($matches[1], [ref]$kb)) {
            return $kb
        }
    }
    return [long]::MaxValue
}

function Get-AIOUupBuildSortNumber {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Build)

    if ([string]::IsNullOrWhiteSpace($Build)) { return 0.0 }
    $trimmed = $Build.Trim()
    [double]$maj = 0.0
    [double]$min = 0.0
    if ($trimmed -match '^10\.0\.(\d+)\.(\d+)$') {
        [void][double]::TryParse($matches[1], [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$maj)
        [void][double]::TryParse($matches[2], [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$min)
        return ($maj * 1000000.0 + $min)
    }
    if ($trimmed -match '^(\d+)\.(\d+)$') {
        [void][double]::TryParse($matches[1], [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$maj)
        [void][double]::TryParse($matches[2], [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$min)
        return ($maj * 1000000.0 + $min)
    }
    if ($trimmed -match '^(\d+)$') {
        [void][double]::TryParse($matches[1], [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$maj)
        return ($maj * 1000000.0)
    }
    return 0.0
}

function Test-AIOUupIsServerTitle {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Title)

    if ([string]::IsNullOrWhiteSpace($Title)) { return $false }
    return ($Title -match '(?i)\b(Windows\s+Server|Microsoft\s+Server\s+Operating\s+System|Azure\s+Stack|HoloLens|Windows\s+SE|HubOS|WCOS|Windows\s+CPC\s+OS|Factory\s+OS|Server\s+20\d{2}|Server\s+version)\b')
}

function Test-AIOUupIsMinorUpdateTitle {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Title)

    if ([string]::IsNullOrWhiteSpace($Title)) { return $true }
    return ($Title -match '(?i)(\.NET\s+Framework|Critical\s+OOBE|Dynamic\s+Update|Setup\s+Dynamic|Safe\s+OS|Servicing\s+Stack|Update\s+Stack\s+Package|Windows\s+Defender|Hotpatch|Enablement\s+Package|Language\s+Pack|Feature\s+Experience|WebView|Security\s+Intelligence|PowerShell\s+\d|Microsoft\s+Edge|Malicious\s+Software)')
}

function Get-AIOUupCleanVolumeLabel {
    [CmdletBinding()]
    param(
        [string]$Requested = '',
        [string]$FallbackSource = ''
    )

    $raw = if (-not [string]::IsNullOrWhiteSpace($Requested)) {
        $Requested
    } elseif (-not [string]::IsNullOrWhiteSpace($FallbackSource)) {
        [System.IO.Path]::GetFileNameWithoutExtension($FallbackSource)
    } else {
        'WIN_UUP_ISO'
    }

    $clean = ($raw.ToUpperInvariant() -replace '[^A-Z0-9_]', '_') -replace '_+', '_'
    $clean = $clean.Trim('_')
    if ([string]::IsNullOrWhiteSpace($clean)) { $clean = 'WIN_UUP_ISO' }
    if ($clean.Length -gt 32) { $clean = $clean.Substring(0, 32).TrimEnd('_') }
    return $clean
}

function Resolve-AIOUupSxsSource {
    [CmdletBinding()]
    param(
        [string]$ExplicitPath = '',
        [string]$MediaDir = ''
    )

    $candidates = New-Object 'System.Collections.Generic.List[string]'
    if (-not [string]::IsNullOrWhiteSpace($ExplicitPath)) {
        [void]$candidates.Add($ExplicitPath.Trim())
    }
    if (-not [string]::IsNullOrWhiteSpace($MediaDir)) {
        [void]$candidates.Add((Join-Path -Path $MediaDir -ChildPath 'sources\sxs'))
    }

    foreach ($cand in $candidates) {
        if (-not (Test-Path -LiteralPath $cand -PathType Container)) { continue }
        $netfxCabs = @(Get-ChildItem -LiteralPath $cand -Filter '*netfx3*.cab' -File -ErrorAction SilentlyContinue | Where-Object { $_.Length -gt 0 })
        if ($netfxCabs.Count -gt 0) {
            return (Get-Item -LiteralPath $cand -ErrorAction Stop).FullName
        }
    }
    return ''
}

function Test-AIOUupIsLocaleFolderName {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Name = '')

    if ([string]::IsNullOrWhiteSpace($Name)) { return $false }
    $trimmed = $Name.Trim()
    if ($trimmed -notmatch '^[A-Za-z]{2,3}(?:-[A-Za-z]{4})?-[A-Za-z]{2,5}$') { return $false }

    if ($null -eq $script:AIOUup_KnownCultures) {
        $set = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        try {
            foreach ($ci in [System.Globalization.CultureInfo]::GetCultures([System.Globalization.CultureTypes]::AllCultures)) {
                if (-not [string]::IsNullOrWhiteSpace($ci.Name) -and $ci.Name.Contains('-')) {
                    [void]$set.Add($ci.Name)
                }
            }
        } catch {}
        foreach ($extra in @('zh-cn', 'zh-tw', 'zh-hk', 'sr-latn-rs', 'sr-latn-cs', 'bs-latn-ba', 'uz-latn-uz', 'az-latn-az', 'qps-ploc', 'qps-plocm')) {
            [void]$set.Add($extra)
        }
        $script:AIOUup_KnownCultures = $set
    }

    return $script:AIOUup_KnownCultures.Contains($trimmed)
}

function Get-AIOUupMediaKeepLanguages {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$MediaDir,
        [string[]]$ExplicitLanguages = @()
    )

    $keep = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $langIniPath = Join-Path -Path $MediaDir -ChildPath 'sources\lang.ini'
    if (Test-Path -LiteralPath $langIniPath -PathType Leaf) {
        $inAvailable = $false
        try {
            foreach ($rawLine in (Get-Content -LiteralPath $langIniPath -ErrorAction Stop)) {
                $line = ([string]$rawLine).Trim()
                if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith(';')) { continue }
                if ($line -match '^\[([^\]]+)\]$') {
                    $inAvailable = [string]::Equals($matches[1].Trim(), 'Available UI Languages', [System.StringComparison]::OrdinalIgnoreCase)
                    continue
                }
                if ($inAvailable -and $line -match '^([^=]+)=') {
                    $code = $matches[1].Trim()
                    if (Test-AIOUupIsLocaleFolderName -Name $code) {
                        [void]$keep.Add($code)
                    }
                }
            }
        } catch {}
    }

    foreach ($el in @($ExplicitLanguages)) {
        if (-not [string]::IsNullOrWhiteSpace([string]$el) -and (Test-AIOUupIsLocaleFolderName -Name ([string]$el).Trim())) {
            [void]$keep.Add(([string]$el).Trim())
        }
    }

    if ($keep.Count -eq 0) {
        $bootDir = Join-Path -Path $MediaDir -ChildPath 'boot'
        if (Test-Path -LiteralPath $bootDir -PathType Container) {
            foreach ($bd in @(Get-ChildItem -LiteralPath $bootDir -Directory -ErrorAction SilentlyContinue)) {
                if (Test-AIOUupIsLocaleFolderName -Name $bd.Name) {
                    [void]$keep.Add($bd.Name)
                }
            }
        }
    }

    return @($keep | Sort-Object)
}

function Copy-AIOUupDirectoryContentsSafe {
    param(
        [Parameter(Mandatory = $true)][string]$SourceDir,
        [Parameter(Mandatory = $true)][string]$DestDir
    )

    if (-not (Test-Path -LiteralPath $DestDir -PathType Container)) {
        New-Item -Path $DestDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }
    $srcFull = [System.IO.Path]::GetFullPath($SourceDir).TrimEnd('\', '/') + '\'
    foreach ($dir in @(Get-ChildItem -LiteralPath $SourceDir -Recurse -Directory -ErrorAction SilentlyContinue)) {
        $rel = $dir.FullName.Substring($srcFull.Length)
        $targetDir = Join-Path -Path $DestDir -ChildPath $rel
        if (-not (Test-Path -LiteralPath $targetDir -PathType Container)) {
            New-Item -Path $targetDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
        }
    }
    $copied = 0
    foreach ($file in @(Get-ChildItem -LiteralPath $SourceDir -Recurse -File -ErrorAction SilentlyContinue)) {
        $rel = $file.FullName.Substring($srcFull.Length)
        $targetFile = Join-Path -Path $DestDir -ChildPath $rel
        $targetParent = Split-Path -Path $targetFile -Parent
        if (-not (Test-Path -LiteralPath $targetParent -PathType Container)) {
            New-Item -Path $targetParent -ItemType Directory -Force -ErrorAction Stop | Out-Null
        }
        Copy-Item -LiteralPath $file.FullName -Destination $targetFile -Force -ErrorAction Stop
        $copied++
    }
    return $copied
}

function Copy-AIOUupSetupDuFiltered {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$SourceDir,
        [Parameter(Mandatory = $true)][string]$TargetSourcesDir,
        [string[]]$KeepLanguages = @()
    )

    if (-not (Test-Path -LiteralPath $TargetSourcesDir -PathType Container)) {
        New-Item -Path $TargetSourcesDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    $keepSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($kl in @($KeepLanguages)) {
        if (-not [string]::IsNullOrWhiteSpace([string]$kl)) {
            [void]$keepSet.Add(([string]$kl).Trim())
        }
    }

    $copiedItems = 0
    $skippedLangs = New-Object 'System.Collections.Generic.List[string]'

    foreach ($rf in @(Get-ChildItem -LiteralPath $SourceDir -File -ErrorAction SilentlyContinue)) {
        $dstFile = Join-Path -Path $TargetSourcesDir -ChildPath $rf.Name
        Copy-Item -LiteralPath $rf.FullName -Destination $dstFile -Force -ErrorAction Stop
        $copiedItems++
    }

    foreach ($sd in @(Get-ChildItem -LiteralPath $SourceDir -Directory -ErrorAction SilentlyContinue)) {
        $isLocale = Test-AIOUupIsLocaleFolderName -Name $sd.Name
        if ($isLocale -and $keepSet.Count -gt 0 -and (-not $keepSet.Contains($sd.Name))) {
            [void]$skippedLangs.Add($sd.Name)
            continue
        }
        $dstSub = Join-Path -Path $TargetSourcesDir -ChildPath $sd.Name
        $copiedItems += (Copy-AIOUupDirectoryContentsSafe -SourceDir $sd.FullName -DestDir $dstSub)
    }

    return [pscustomobject]@{
        CopiedItems      = $copiedItems
        SkippedLanguages = [string[]]($skippedLangs | Sort-Object -Unique)
    }
}

function Remove-AIOUupExtraMediaLanguageFolders {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$MediaDir,
        [string[]]$ExplicitLanguages = @()
    )

    $keep = @(Get-AIOUupMediaKeepLanguages -MediaDir $MediaDir -ExplicitLanguages $ExplicitLanguages)
    $removed = New-Object 'System.Collections.Generic.List[string]'
    if ($keep.Count -eq 0) {
        return [pscustomobject]@{
            KeptLanguages  = @()
            RemovedFolders = @()
            RemovedCount   = 0
        }
    }

    $keepSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($kl in $keep) { [void]$keepSet.Add($kl) }

    foreach ($relParent in @('sources', 'boot', 'efi\microsoft\boot')) {
        $parentPath = Join-Path -Path $MediaDir -ChildPath $relParent
        if (-not (Test-Path -LiteralPath $parentPath -PathType Container)) { continue }

        $localeDirs = @(Get-ChildItem -LiteralPath $parentPath -Directory -ErrorAction SilentlyContinue | Where-Object {
            Test-AIOUupIsLocaleFolderName -Name $_.Name
        })
        if ($localeDirs.Count -eq 0) { continue }

        $hasKept = $false
        foreach ($ld in $localeDirs) {
            if ($keepSet.Contains($ld.Name)) {
                $hasKept = $true
                break
            }
        }
        if (-not $hasKept) { continue }

        foreach ($ld in $localeDirs) {
            if (-not $keepSet.Contains($ld.Name)) {
                Remove-Item -LiteralPath $ld.FullName -Recurse -Force -ErrorAction Stop
                [void]$removed.Add("$relParent\$($ld.Name)")
            }
        }
    }

    return [pscustomobject]@{
        KeptLanguages  = $keep
        RemovedFolders = [string[]]$removed.ToArray()
        RemovedCount   = $removed.Count
    }
}

function ConvertFrom-AIOUupWimlibInfoFallback {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$OutputText,
        [int]$MinIndex = 4
    )

    $coreParser = Get-Command -Name 'ConvertFrom-AIOWimlibInfoOutput' -ErrorAction SilentlyContinue
    if ($null -ne $coreParser) {
        return @(ConvertFrom-AIOWimlibInfoOutput -InfoOutput $OutputText -MinIndex $MinIndex)
    }

    $results = New-Object 'System.Collections.Generic.List[object]'
    if ([string]::IsNullOrWhiteSpace($OutputText)) { return @() }

    $current = $null
    $flush = {
        if ($null -ne $current -and $current.Index -ge $MinIndex) {
            [void]$results.Add([pscustomobject]$current)
        }
    }

    foreach ($rawLine in ($OutputText -split '\r?\n')) {
        $line = $rawLine.Trim()
        if ($line -match '^Index:\s*(\d+)$') {
            & $flush
            $current = [ordered]@{
                Index        = [int]$matches[1]
                Name         = ''
                Description  = ''
                Architecture = ''
                EditionId    = ''
            }
            continue
        }
        if ($null -eq $current) { continue }
        if ($line -match '^Name:\s*(.*)$')         { $current.Name = $matches[1].Trim() }
        elseif ($line -match '^Description:\s*(.*)$') { $current.Description = $matches[1].Trim() }
        elseif ($line -match '^Architecture:\s*(.*)$') { $current.Architecture = Get-AIOUupNormalizedArch -Arch $matches[1].Trim() }
        elseif ($line -match '^Edition ID:\s*(.*)$')   { $current.EditionId = $matches[1].Trim() }
    }
    & $flush
    return @($results.ToArray())
}

function Test-AIOUupIsBaseEditionEsdName {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$FileName)

    if ([string]::IsNullOrWhiteSpace($FileName)) { return $false }
    if ($FileName -notmatch '(?i)\.esd$') { return $false }
    if ($FileName -match '(?i)^Microsoft[-.]') { return $false }
    if ($FileName -match '(?i)(EditionPack|EditionSpecific|LanguagePack|Client-Desktop|Client-Features|WOW64|Foundation-Package|RegulatedPackages|ShellExperiences|Not-Supported-On-LTSB)') {
        return $false
    }
    # Real UUP dump base edition ESDs: professional_es-es.esd, core_en-us.esd, coren_de-de.esd, ppipro_es-es.esd
    if ($FileName -match '(?i)^[a-z0-9]+_[a-z]{2,3}-[a-z0-9-]+\.esd$') {
        return $true
    }
    # Secondary fallback for generic edition ESD names in tests/mirrors
    if ($FileName -match '(?i)^(core|home|pro|professional|education|enterprise|ppipro|iotenterprise|cloudedition|starter)[a-z0-9]*([_-].*)?\.esd$') {
        return $true
    }
    return $false
}

function Get-AIOUupManifestEntryObject {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Item,
        [string]$BaseDir = ''
    )

    if ($Item -is [string]) {
        $raw = $Item.Trim()
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        $isFull = ($raw -match '[\\/]' -or (Test-Path -LiteralPath $raw -PathType Leaf))
        $leaf = Get-AIOUupSafeFileName -FileName ([System.IO.Path]::GetFileName($raw))
        if ([string]::IsNullOrWhiteSpace($leaf)) { return $null }
        $fullPath = if ($isFull) {
            $raw
        } elseif (-not [string]::IsNullOrWhiteSpace($BaseDir)) {
            Join-Path -Path $BaseDir -ChildPath $leaf
        } else {
            ''
        }
        return [pscustomobject]@{
            FileName  = $leaf
            LocalPath = $fullPath
        }
    }

    if ($Item -is [System.IO.FileInfo]) {
        $leaf = Get-AIOUupSafeFileName -FileName $Item.Name
        if ([string]::IsNullOrWhiteSpace($leaf)) { return $null }
        return [pscustomobject]@{
            FileName  = $leaf
            LocalPath = $Item.FullName
            SizeBytes = [long]$Item.Length
        }
    }

    $name = [string](Get-AIOUupPropertyValue -Object $Item -Name 'FileName' -Default '')
    if ([string]::IsNullOrWhiteSpace($name)) {
        $name = [string](Get-AIOUupPropertyValue -Object $Item -Name 'Name' -Default '')
    }
    $safeName = Get-AIOUupSafeFileName -FileName $name
    if ([string]::IsNullOrWhiteSpace($safeName)) { return $null }
    return $Item
}

# ------------------------------------------------------------------------------
# 1. Parser puro y descarga cacheada de builds (listid.php)
# ------------------------------------------------------------------------------

function ConvertFrom-AIOUupBuildListJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Json,
        [string]$UupCacheDir = '',
        [bool]$IncludeInsider = $false,
        [switch]$IncludeServer,
        [switch]$IncludeMinorUpdates,
        [int]$MaxResults = 0
    )

    if ([string]::IsNullOrWhiteSpace($Json)) { return @() }

    $parsed = $Json | ConvertFrom-Json -ErrorAction Stop
    $respNode = Get-AIOUupPropertyValue -Object $parsed -Name 'response'
    if ($null -eq $respNode) { return @() }

    $apiErr = [string](Get-AIOUupPropertyValue -Object $respNode -Name 'error' -Default '')
    if (-not [string]::IsNullOrWhiteSpace($apiErr)) {
        throw (Get-AIOUupText -Key 'descargaiso.uup_err_api_failed' -FormatArgs @('API', $apiErr) -Fallback "UUP dump API error (API): $apiErr")
    }

    $buildsNode = $null
    if ($respNode -is [System.Collections.IDictionary]) {
        if ($respNode.Contains('builds')) { $buildsNode = $respNode['builds'] }
    } else {
        $buildsProp = $respNode.PSObject.Properties['builds']
        if ($null -ne $buildsProp) { $buildsNode = $buildsProp.Value }
    }
    if ($null -eq $buildsNode) { return @() }

    $rawEntries = New-Object 'System.Collections.Generic.List[object]'
    if ($buildsNode -is [System.Collections.IDictionary]) {
        foreach ($val in $buildsNode.Values) {
            if ($null -ne $val) { [void]$rawEntries.Add($val) }
        }
    } elseif (($buildsNode -is [System.Collections.IEnumerable]) -and -not ($buildsNode -is [string])) {
        foreach ($val in $buildsNode) {
            if ($null -ne $val) { [void]$rawEntries.Add($val) }
        }
    } elseif ($null -ne $buildsNode.PSObject.Properties['uuid']) {
        [void]$rawEntries.Add($buildsNode)
    } else {
        foreach ($prop in $buildsNode.PSObject.Properties) {
            if ($null -ne $prop.Value) { [void]$rawEntries.Add($prop.Value) }
        }
    }

    $effectiveUupRoot = Get-AIOUupDownloadsRootDir -OverrideDir $UupCacheDir
    # Index existing local UUP build directories ONCE (avoids O(N) disk scans on 9,000+ builds)
    $existingByUuid = @{}
    if (Test-Path -LiteralPath $effectiveUupRoot -PathType Container) {
        $existingDirs = @(Get-ChildItem -LiteralPath $effectiveUupRoot -Directory -ErrorAction SilentlyContinue | Sort-Object -Property LastWriteTimeUtc -Descending)
        foreach ($dir in $existingDirs) {
            $dirNameLower = $dir.Name.ToLowerInvariant()
            if ($dirNameLower -match '^([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})(?:_|$)') {
                $dirUuid = $matches[1]
                $hasManifest = (Test-Path -LiteralPath (Join-Path -Path $dir.FullName -ChildPath 'uup-manifest.json') -PathType Leaf)
                $hasEsd = (@(Get-ChildItem -LiteralPath $dir.FullName -Filter '*.esd' -File -ErrorAction SilentlyContinue).Count -gt 0)
                $isDl = ($hasManifest -or $hasEsd)
                if (-not $existingByUuid.ContainsKey($dirUuid)) {
                    $existingByUuid[$dirUuid] = [pscustomobject]@{
                        FullName     = $dir.FullName
                        IsDownloaded = $isDl
                    }
                } elseif (-not $existingByUuid[$dirUuid].IsDownloaded -and $isDl) {
                    $existingByUuid[$dirUuid] = [pscustomobject]@{
                        FullName     = $dir.FullName
                        IsDownloaded = $true
                    }
                }
            }
        }
    }

    # Resolve localized status strings ONCE (instead of 2x per build row)
    $statusDownloaded = Get-AIOUupStatusObject -IsDownloaded $true
    $statusAvailable = Get-AIOUupStatusObject -IsDownloaded $false

    $guidRegex = [regex]::new('^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', [System.Text.RegularExpressions.RegexOptions]::Compiled)
    $serverRegex = [regex]::new('\b(Windows\s+Server|Microsoft\s+Server\s+Operating\s+System|Azure\s+Stack|HoloLens|Windows\s+SE|HubOS|WCOS|Windows\s+CPC\s+OS|Factory\s+OS|Server\s+20\d{2}|Server\s+version)\b', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::Compiled)
    $minorRegex = [regex]::new('(\.NET\s+Framework|Critical\s+OOBE|Dynamic\s+Update|Setup\s+Dynamic|Safe\s+OS|Servicing\s+Stack|Update\s+Stack\s+Package|Windows\s+Defender|Hotpatch|Enablement\s+Package|Language\s+Pack|Feature\s+Experience|WebView|Security\s+Intelligence|PowerShell\s+\d|Microsoft\s+Edge|Malicious\s+Software)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::Compiled)
    $epochOrigin = [datetime]::new(1970, 1, 1, 0, 0, 0, [System.DateTimeKind]::Utc)

    $seenIds = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $items = New-Object 'System.Collections.Generic.List[object]'

    foreach ($entry in $rawEntries) {
        $rawUuid = $entry.uuid
        if ($null -eq $rawUuid) { continue }
        $uuid = ([string]$rawUuid).Trim().ToLowerInvariant()
        if (-not $guidRegex.IsMatch($uuid)) { continue }
        if (-not $seenIds.Add($uuid)) { continue }

        $rawTitle = $entry.title
        if ($null -eq $rawTitle) { continue }
        $title = ([string]$rawTitle).Trim()
        if ($title.Length -eq 0) { continue }

        if (-not $IncludeServer -and $serverRegex.IsMatch($title)) { continue }
        if (-not $IncludeMinorUpdates -and $minorRegex.IsMatch($title)) { continue }

        $rawArch = $entry.arch
        if ($null -eq $rawArch) { continue }
        $archNorm = ([string]$rawArch).Trim().ToLowerInvariant()
        $arch = switch ($archNorm) {
            'x86_64'  { 'x64' }
            'amd64'   { 'x64' }
            'x64'     { 'x64' }
            'aarch64' { 'arm64' }
            'arm64'   { 'arm64' }
            'a64'     { 'arm64' }
            'x86'     { 'x86' }
            'i386'    { 'x86' }
            default   { $archNorm }
        }
        if ($arch.Length -eq 0) { continue }

        $build = if ($null -ne $entry.build) { ([string]$entry.build).Trim() } else { '' }
        $major = 0
        if ($build.Length -gt 0 -and $build -match '^(\d+)\.') {
            [void][int]::TryParse($matches[1], [ref]$major)
        } elseif ($title -match '\((\d+)\.\d+\)') {
            [void][int]::TryParse($matches[1], [ref]$major)
        }

        $version = if ($title -match '(?i)Windows\s+11(?:,\s*|\s+)version\s+(\d{2}H[12])') {
            'Windows 11 ' + $matches[1].ToUpperInvariant()
        } elseif ($title -match '(?i)Windows\s+10(?:,\s*|\s+)version\s+(\d{2}H[12])') {
            'Windows 10 ' + $matches[1].ToUpperInvariant()
        } elseif ($major -eq 28000) { 'Windows 11 26H1' }
        elseif ($major -eq 26300) { 'Windows 11 26H2' }
        elseif ($major -eq 26200) { 'Windows 11 25H2' }
        elseif ($major -eq 26100) { 'Windows 11 24H2' }
        elseif ($major -eq 22631) { 'Windows 11 23H2' }
        elseif ($major -eq 22621) { 'Windows 11 22H2' }
        elseif ($major -eq 22000) { 'Windows 11 21H2' }
        elseif ($major -gt 22000) { 'Windows 11 Insider' }
        elseif ($major -eq 19045) { 'Windows 10 22H2' }
        elseif ($major -eq 19044) { 'Windows 10 21H2' }
        elseif ($major -eq 19043) { 'Windows 10 21H1' }
        elseif ($major -eq 19042) { 'Windows 10 20H2' }
        elseif ($major -eq 19041) { 'Windows 10 2004' }
        elseif ($major -ge 10240 -and $major -lt 19041) { 'Windows 10' }
        elseif ($title -match '(?i)Windows\s+11') { 'Windows 11' }
        elseif ($title -match '(?i)Windows\s+10') { 'Windows 10' }
        elseif ($title -match '(?i)Server') { 'Windows Server' }
        else { 'Windows' }

        if (-not $IncludeServer -and $version -eq 'Windows Server') { continue }
        if ($arch -eq 'x86' -and ($version -like 'Windows 11*' -or $major -ge 22000)) { continue }

        $ringProp = $entry.PSObject.Properties['ring']
        $ringHint = if ($null -ne $ringProp -and $null -ne $ringProp.Value) { ([string]$ringProp.Value).Trim().ToUpperInvariant() } else { '' }
        $channel = if ($ringHint -eq 'RETAIL') {
            'Retail'
        } elseif ($ringHint -eq 'RP') {
            'Release Preview'
        } elseif ($ringHint -in @('WIS', 'WIF', 'DEV', 'BETA', 'CANARY')) {
            'Insider'
        } elseif ($title -match '(?i)Insider\s+Preview|rs_prerelease|ni_release|zn_release|br_release|Canary\s+Channel|Dev\s+Channel|Beta\s+Channel') {
            'Insider'
        } elseif ($title -match '(?i)Release\s+Preview|Preview\s+Update') {
            'Release Preview'
        } elseif ($major -ge 26220 -and $title -notmatch '(?i)Windows\s+11,\s*version\s+2[456]H[12]') {
            'Insider'
        } else {
            'Retail'
        }
        if (-not $IncludeInsider -and ($channel -in @('Insider', 'Release Preview') -or $version -eq 'Windows 11 Insider')) { continue }

        $createdUtc = $null
        $createdDisplay = ''
        $rawCreated = $entry.created
        if ($null -ne $rawCreated) {
            [long]$epochSec = 0L
            if ([long]::TryParse(([string]$rawCreated).Trim(), [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$epochSec) -and $epochSec -gt 0) {
                $createdUtc = $epochOrigin.AddSeconds([double]$epochSec)
                $createdDisplay = $createdUtc.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
            }
        }

        $isDownloaded = $false
        $localDir = ''
        if ($existingByUuid.ContainsKey($uuid)) {
            $hit = $existingByUuid[$uuid]
            $localDir = $hit.FullName
            $isDownloaded = [bool]$hit.IsDownloaded
        } else {
            $safeBuild = ($build -replace '[^a-zA-Z0-9._-]', '_').Trim('_', '.')
            $folderName = if ($safeBuild.Length -gt 0) { "${uuid}_${arch}_${safeBuild}" } else { "${uuid}_${arch}" }
            $localDir = Join-Path -Path $effectiveUupRoot -ChildPath $folderName
        }

        $statusObj = if ($isDownloaded) { $statusDownloaded } else { $statusAvailable }

        [void]$items.Add([pscustomobject]@{
            UpdateId       = $uuid
            Title          = $title
            Build          = $build
            Version        = $version
            Architecture   = $arch
            Channel        = $channel
            CreatedUtc     = $createdUtc
            CreatedDisplay = $createdDisplay
            SourceMode     = 'UUP'
            LocalDir       = $localDir
            IsDownloaded   = $isDownloaded
            StatusCode     = $statusObj.Code
            Status         = $statusObj.Text
        })
    }

    $workingSet = $items.ToArray()
    if ($MaxResults -gt 0 -and $workingSet.Count -gt $MaxResults) {
        # Keep the newest $MaxResults builds across all active branches before final build-descending ordering
        $workingSet = @($workingSet | Sort-Object -Property @(
            @{ Expression = { if ($null -ne $_.CreatedUtc) { $_.CreatedUtc.Ticks } else { 0L } }; Ascending = $false },
            @{ Expression = { Get-AIOUupBuildSortNumber -Build $_.Build }; Ascending = $false }
        ) | Select-Object -First $MaxResults)
    }

    # Order strictly by numeric Build descending (highest to lowest), then channel, arch (x64 first), newest date, title
    $sorted = @($workingSet | Sort-Object -Property @(
        @{ Expression = { Get-AIOUupBuildSortNumber -Build $_.Build }; Ascending = $false },
        @{ Expression = {
            switch ($_.Channel) {
                'Retail'          { 0 }
                'Release Preview' { 1 }
                default           { 2 }
            }
        }; Ascending = $true },
        @{ Expression = {
            switch ($_.Architecture) {
                'x64'   { 0 }
                'arm64' { 1 }
                'x86'   { 2 }
                default { 3 }
            }
        }; Ascending = $true },
        @{ Expression = {
            if ($null -ne $_.CreatedUtc) { $_.CreatedUtc.Ticks } else { 0L }
        }; Ascending = $false },
        @{ Expression = { $_.Title }; Ascending = $true }
    ))

    return $sorted
}

function Get-AIOUupLocalBuildsFallback {
    [CmdletBinding()]
    param([string]$UupCacheDir = '')

    $effectiveUupRoot = Get-AIOUupDownloadsRootDir -OverrideDir $UupCacheDir
    if (-not (Test-Path -LiteralPath $effectiveUupRoot -PathType Container)) { return @() }

    $byUuid = @{}
    $dirs = @(Get-ChildItem -LiteralPath $effectiveUupRoot -Directory -ErrorAction SilentlyContinue | Sort-Object -Property LastWriteTimeUtc -Descending)
    foreach ($dir in $dirs) {
        $manifestPath = Join-Path -Path $dir.FullName -ChildPath 'uup-manifest.json'
        if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { continue }
        $man = $null
        try { $man = Read-AIOUupLocalManifest -BuildDir $dir.FullName } catch { $man = $null }
        if ($null -eq $man) { continue }

        $uuid = ([string](Get-AIOUupPropertyValue -Object $man -Name 'UpdateId' -Default '')).Trim().ToLowerInvariant()
        if (-not (Test-AIOUupGuid -Value $uuid)) { continue }

        $build = ([string](Get-AIOUupPropertyValue -Object $man -Name 'Build' -Default '')).Trim()
        $title = ([string](Get-AIOUupPropertyValue -Object $man -Name 'Title' -Default '')).Trim()
        if ([string]::IsNullOrWhiteSpace($title)) {
            $title = if (-not [string]::IsNullOrWhiteSpace($build)) { "Windows ($build)" } else { $uuid }
        }
        $rawVer = ([string](Get-AIOUupPropertyValue -Object $man -Name 'Version' -Default '')).Trim()
        $version = if (-not [string]::IsNullOrWhiteSpace($rawVer)) {
            $rawVer
        } else {
            Get-AIOUupVersionLabel -Build $build -Title $title
        }
        $arch = Get-AIOUupNormalizedArch -Arch ([string](Get-AIOUupPropertyValue -Object $man -Name 'Architecture' -Default ''))
        $rawChan = ([string](Get-AIOUupPropertyValue -Object $man -Name 'Channel' -Default '')).Trim()
        $channel = if (-not [string]::IsNullOrWhiteSpace($rawChan)) {
            $rawChan
        } else {
            $cl = Get-AIOUupChannelLabel -Title $title -Build $build
            if (-not [string]::IsNullOrWhiteSpace($cl)) { $cl } else { 'Retail' }
        }

        $createdUtc = $null
        $dateRaw = ([string](Get-AIOUupPropertyValue -Object $man -Name 'CompletedUtc' -Default '')).Trim()
        if ([string]::IsNullOrWhiteSpace($dateRaw)) {
            $dateRaw = ([string](Get-AIOUupPropertyValue -Object $man -Name 'SavedUtc' -Default '')).Trim()
        }
        if (-not [string]::IsNullOrWhiteSpace($dateRaw)) {
            [datetime]$parsedDt = [datetime]::MinValue
            if ([datetime]::TryParse($dateRaw, [System.Globalization.CultureInfo]::InvariantCulture, ([System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal), [ref]$parsedDt)) {
                $createdUtc = $parsedDt
            }
        }
        if ($null -eq $createdUtc) {
            try { $createdUtc = (Get-Item -LiteralPath $manifestPath -ErrorAction Stop).LastWriteTimeUtc } catch {}
        }
        $createdDisplay = if ($null -ne $createdUtc) {
            $createdUtc.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
        } else {
            ''
        }

        $statusObj = Get-AIOUupStatusObject -IsDownloaded $true
        $item = [pscustomobject]@{
            UpdateId       = $uuid
            Title          = $title
            Build          = $build
            Version        = $version
            Architecture   = $arch
            Channel        = $channel
            CreatedUtc     = $createdUtc
            CreatedDisplay = $createdDisplay
            SourceMode     = 'UUP'
            LocalDir       = $dir.FullName
            IsDownloaded   = $true
            StatusCode     = $statusObj.Code
            Status         = $statusObj.Text
        }

        if (-not $byUuid.ContainsKey($uuid)) {
            $byUuid[$uuid] = $item
        } else {
            $prevTicks = if ($null -ne $byUuid[$uuid].CreatedUtc) { $byUuid[$uuid].CreatedUtc.Ticks } else { 0L }
            $curTicks = if ($null -ne $createdUtc) { $createdUtc.Ticks } else { 0L }
            if ($curTicks -gt $prevTicks) {
                $byUuid[$uuid] = $item
            }
        }
    }

    if ($byUuid.Count -eq 0) { return @() }
    $sorted = @($byUuid.Values | Sort-Object -Property @(
        @{ Expression = { Get-AIOUupBuildSortNumber -Build $_.Build }; Ascending = $false },
        @{ Expression = {
            switch ($_.Channel) {
                'Retail'          { 0 }
                'Release Preview' { 1 }
                default           { 2 }
            }
        }; Ascending = $true },
        @{ Expression = {
            switch ($_.Architecture) {
                'x64'   { 0 }
                'arm64' { 1 }
                'x86'   { 2 }
                default { 3 }
            }
        }; Ascending = $true },
        @{ Expression = {
            if ($null -ne $_.CreatedUtc) { $_.CreatedUtc.Ticks } else { 0L }
        }; Ascending = $false },
        @{ Expression = { $_.Title }; Ascending = $true }
    ))
    return $sorted
}

function Get-AIOUupBuilds {
    [CmdletBinding()]
    param(
        [string]$Search = '',
        [string]$CacheDir = '',
        [string]$UupCacheDir = '',
        [int]$CacheHours = 12,
        [switch]$ForceRefresh,
        [bool]$IncludeInsider = $false,
        [switch]$IncludeServer,
        [switch]$IncludeMinorUpdates,
        [int]$MaxResults = 150,
        [int]$TimeoutSec = 20,
        [scriptblock]$ProgressCallback = $null,
        [scriptblock]$CancelCheck = $null
    )

    $effectiveCacheDir = Get-AIOUupCatalogCacheDir -OverrideDir $CacheDir
    if (-not (Test-Path -LiteralPath $effectiveCacheDir -PathType Container)) {
        New-Item -Path $effectiveCacheDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    $trimmedSearch = if ($null -ne $Search) { $Search.Trim() } else { '' }
    $cacheKey = if ([string]::IsNullOrWhiteSpace($trimmedSearch)) {
        'all_latest'
    } else {
        'search_' + (Get-AIOUupSha256HexShort -Text $trimmedSearch.ToLowerInvariant())
    }
    $cacheFile = Join-Path -Path $effectiveCacheDir -ChildPath "builds_${cacheKey}.json"

    $jsonText = ''
    $maxAgeHours = [Math]::Max(1, [Math]::Min(168, $CacheHours))
    $useCache = $false
    if (-not $ForceRefresh -and (Test-Path -LiteralPath $cacheFile -PathType Leaf)) {
        try {
            $fi = Get-Item -LiteralPath $cacheFile -ErrorAction Stop
            $age = ([datetime]::UtcNow - $fi.LastWriteTimeUtc)
            if ($fi.Length -gt 20 -and $age.TotalHours -lt $maxAgeHours) {
                $useCache = $true
            }
        } catch {
            $useCache = $false
        }
    }

    if ($useCache) {
        $jsonText = Read-AIOUupUtf8File -Path $cacheFile
        Write-AIOUupLog -LogLevel INFO -Message "Loaded UUP build list from cache: $cacheFile"
    } else {
        if ($null -ne $ProgressCallback) {
            $msg = Get-AIOUupText -Key 'descargaiso.uup_status_fetching_builds' -Fallback 'Fetching latest builds from UUP dump...'
            try {
                & $ProgressCallback ([pscustomobject]@{
                    Phase           = 'UupBuilds'
                    BytesDownloaded = 0L
                    TotalBytes      = 0L
                    Percent         = 10.0
                    SpeedMBps       = 0.0
                    Message         = $msg
                })
            } catch {}
        }

        $url = if ([string]::IsNullOrWhiteSpace($trimmedSearch)) {
            "$($script:AIOUup_ApiBaseUrl)/listid.php?sortByDate=1"
        } else {
            "$($script:AIOUup_ApiBaseUrl)/listid.php?search=$([Uri]::EscapeDataString($trimmedSearch))&sortByDate=1"
        }
        Write-AIOUupLog -LogLevel ACTION -Message "Fetching UUP build list: $url"
        try {
            $jsonText = Invoke-AIOUupApiJsonRequest -Url $url -TimeoutSec $TimeoutSec -MaxRetries 1 -CancelCheck $CancelCheck
            if (-not [string]::IsNullOrWhiteSpace($jsonText)) {
                Write-AIOUupUtf8NoBomFile -Path $cacheFile -Content $jsonText
            }
        } catch [System.OperationCanceledException] {
            throw
        } catch {
            $apiErr = $_
            if (Test-Path -LiteralPath $cacheFile -PathType Leaf) {
                $fiFallback = Get-Item -LiteralPath $cacheFile -ErrorAction SilentlyContinue
                if ($null -ne $fiFallback -and $fiFallback.Length -gt 20) {
                    Write-AIOUupLog -LogLevel WARN -Message "UUP dump API unavailable ($($apiErr.Exception.Message)); falling back to cached build list: $cacheFile"
                    $jsonText = Read-AIOUupUtf8File -Path $cacheFile
                } else {
                    $localBuilds = @(Get-AIOUupLocalBuildsFallback -UupCacheDir $UupCacheDir)
                    if ($localBuilds.Count -gt 0) {
                        Write-AIOUupLog -LogLevel WARN -Message "UUP dump API unavailable ($($apiErr.Exception.Message)); returning $($localBuilds.Count) local build(s) from uup-manifest.json."
                        return $localBuilds
                    }
                    throw
                }
            } else {
                $localBuilds = @(Get-AIOUupLocalBuildsFallback -UupCacheDir $UupCacheDir)
                if ($localBuilds.Count -gt 0) {
                    Write-AIOUupLog -LogLevel WARN -Message "UUP dump API unavailable ($($apiErr.Exception.Message)); returning $($localBuilds.Count) local build(s) from uup-manifest.json."
                    return $localBuilds
                }
                throw
            }
        }
    }

    return @(ConvertFrom-AIOUupBuildListJson -Json $jsonText -UupCacheDir $UupCacheDir -IncludeInsider $IncludeInsider -IncludeServer:$IncludeServer -IncludeMinorUpdates:$IncludeMinorUpdates -MaxResults $MaxResults)
}

# ------------------------------------------------------------------------------
# 2. Idiomas y ediciones disponibles antes de descargar (listlangs / listeditions)
# ------------------------------------------------------------------------------

function Find-AIOUupLocalManifestByUpdateId {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$UpdateId,
        [string]$UupCacheDir = ''
    )

    $id = $UpdateId.Trim().ToLowerInvariant()
    if (-not (Test-AIOUupGuid -Value $id)) { return $null }

    $root = Get-AIOUupDownloadsRootDir -OverrideDir $UupCacheDir
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { return $null }

    $pattern = '^' + [regex]::Escape($id) + '(?:_|$)'
    $dirs = @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $pattern } | Sort-Object -Property LastWriteTimeUtc -Descending)
    foreach ($d in $dirs) {
        try {
            $m = Read-AIOUupLocalManifest -BuildDir $d.FullName
            if ($null -ne $m) { return $m }
        } catch {}
    }
    return $null
}

function Get-AIOUupLanguages {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$UpdateId,
        [string]$CacheDir = '',
        [int]$CacheHours = 24,
        [switch]$ForceRefresh,
        [int]$TimeoutSec = 35,
        [scriptblock]$CancelCheck = $null
    )

    $id = $UpdateId.Trim().ToLowerInvariant()
    if (-not (Test-AIOUupGuid -Value $id)) {
        throw (Get-AIOUupText -Key 'descargaiso.uup_err_invalid_id' -FormatArgs @($UpdateId) -Fallback "Invalid UUP update identifier: $UpdateId")
    }

    $effectiveCacheDir = Get-AIOUupCatalogCacheDir -OverrideDir $CacheDir
    if (-not (Test-Path -LiteralPath $effectiveCacheDir -PathType Container)) {
        New-Item -Path $effectiveCacheDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    $cacheFile = Join-Path -Path $effectiveCacheDir -ChildPath "langs_${id}.json"
    $maxAgeHours = [Math]::Max(1, [Math]::Min(168, $CacheHours))
    $jsonText = ''
    $useCache = $false
    if (-not $ForceRefresh -and (Test-Path -LiteralPath $cacheFile -PathType Leaf)) {
        try {
            $fi = Get-Item -LiteralPath $cacheFile -ErrorAction Stop
            if ($fi.Length -gt 20 -and (([datetime]::UtcNow - $fi.LastWriteTimeUtc).TotalHours -lt $maxAgeHours)) {
                $useCache = $true
            }
        } catch {
            $useCache = $false
        }
    }

    if ($useCache) {
        $jsonText = Read-AIOUupUtf8File -Path $cacheFile
    } else {
        $url = "$($script:AIOUup_ApiBaseUrl)/listlangs.php?id=$id"
        Write-AIOUupLog -LogLevel ACTION -Message "Fetching UUP languages: $url"
        try {
            $jsonText = Invoke-AIOUupApiJsonRequest -Url $url -TimeoutSec $TimeoutSec -MaxRetries 2 -CancelCheck $CancelCheck
            if (-not [string]::IsNullOrWhiteSpace($jsonText)) {
                Write-AIOUupUtf8NoBomFile -Path $cacheFile -Content $jsonText
            }
        } catch [System.OperationCanceledException] {
            throw
        } catch {
            $recovered = $false
            if (Test-Path -LiteralPath $cacheFile -PathType Leaf) {
                $fiFallback = Get-Item -LiteralPath $cacheFile -ErrorAction SilentlyContinue
                if ($null -ne $fiFallback -and $fiFallback.Length -gt 20) {
                    Write-AIOUupLog -LogLevel WARN -Message "UUP dump API unavailable ($($_.Exception.Message)); falling back to cached languages: $cacheFile"
                    $jsonText = Read-AIOUupUtf8File -Path $cacheFile
                    $recovered = $true
                }
            }
            if (-not $recovered) {
                $localMan = Find-AIOUupLocalManifestByUpdateId -UpdateId $id
                $manLang = if ($null -ne $localMan) { ([string](Get-AIOUupPropertyValue -Object $localMan -Name 'Language' -Default '')).Trim().ToLowerInvariant() } else { '' }
                if (-not [string]::IsNullOrWhiteSpace($manLang)) {
                    Write-AIOUupLog -LogLevel WARN -Message "UUP dump API unavailable ($($_.Exception.Message)); using offline local manifest language '$manLang'."
                    return @([pscustomobject]@{
                        Code        = $manLang
                        Name        = "$manLang (Local)"
                        Label       = "$manLang - Local"
                        UpdateId    = $id
                        Ring        = ''
                        Sha256Ready = $true
                    })
                }
                throw
            }
        }
    }

    $parsed = $jsonText | ConvertFrom-Json -ErrorAction Stop
    $respNode = Get-AIOUupPropertyValue -Object $parsed -Name 'response'
    if ($null -eq $respNode) { return @() }

    $apiErr = [string](Get-AIOUupPropertyValue -Object $respNode -Name 'error' -Default '')
    if (-not [string]::IsNullOrWhiteSpace($apiErr)) {
        throw (Get-AIOUupText -Key 'descargaiso.uup_err_api_failed' -FormatArgs @('API', $apiErr) -Fallback "UUP dump API error (API): $apiErr")
    }

    $updateInfo = Get-AIOUupPropertyValue -Object $respNode -Name 'updateInfo'
    $ring = [string](Get-AIOUupPropertyValue -Object $updateInfo -Name 'ring' -Default '')
    $sha256Ready = [bool](Get-AIOUupPropertyValue -Object $updateInfo -Name 'sha256ready' -Default $false)

    $fancyNames = Get-AIOUupPropertyValue -Object $respNode -Name 'langFancyNames'
    $langListNode = Get-AIOUupPropertyValue -Object $respNode -Name 'langList'

    $codes = New-Object 'System.Collections.Generic.List[string]'
    if ($null -ne $langListNode) {
        foreach ($code in @($langListNode)) {
            $c = ([string]$code).Trim().ToLowerInvariant()
            if (-not [string]::IsNullOrWhiteSpace($c) -and $c -match '^[a-z0-9-]+$') {
                [void]$codes.Add($c)
            }
        }
    } elseif ($null -ne $fancyNames) {
        foreach ($prop in $fancyNames.PSObject.Properties) {
            $c = $prop.Name.Trim().ToLowerInvariant()
            if (-not [string]::IsNullOrWhiteSpace($c) -and $c -match '^[a-z0-9-]+$') {
                [void]$codes.Add($c)
            }
        }
    }

    $results = New-Object 'System.Collections.Generic.List[object]'
    foreach ($code in ($codes.ToArray() | Sort-Object -Unique)) {
        $name = [string](Get-AIOUupPropertyValue -Object $fancyNames -Name $code -Default '')
        if ([string]::IsNullOrWhiteSpace($name)) { $name = $code }
        [void]$results.Add([pscustomobject]@{
            Code        = $code
            Name        = $name
            Label       = "$code - $name"
            UpdateId    = $id
            Ring        = $ring
            Sha256Ready = $sha256Ready
        })
    }

    return @($results.ToArray())
}

function Get-AIOUupEditions {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$UpdateId,
        [Parameter(Mandatory = $true)][string]$Language,
        [string]$CacheDir = '',
        [int]$CacheHours = 24,
        [switch]$ForceRefresh,
        [int]$TimeoutSec = 35,
        [scriptblock]$CancelCheck = $null
    )

    $id = $UpdateId.Trim().ToLowerInvariant()
    if (-not (Test-AIOUupGuid -Value $id)) {
        throw (Get-AIOUupText -Key 'descargaiso.uup_err_invalid_id' -FormatArgs @($UpdateId) -Fallback "Invalid UUP update identifier: $UpdateId")
    }
    $langCode = $Language.Trim().ToLowerInvariant()
    if ($langCode -match '^([a-z]{2,3}-[a-z0-9-]+)\s+-') {
        $langCode = $matches[1].ToLowerInvariant()
    }
    if ($langCode -notmatch '^[a-z0-9-]+$') {
        throw (Get-AIOUupText -Key 'descargaiso.uup_err_api_failed' -FormatArgs @('LANG', $Language) -Fallback "Invalid language code: $Language")
    }

    $effectiveCacheDir = Get-AIOUupCatalogCacheDir -OverrideDir $CacheDir
    if (-not (Test-Path -LiteralPath $effectiveCacheDir -PathType Container)) {
        New-Item -Path $effectiveCacheDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    $cacheFile = Join-Path -Path $effectiveCacheDir -ChildPath "editions_${id}_${langCode}.json"
    $maxAgeHours = [Math]::Max(1, [Math]::Min(168, $CacheHours))
    $jsonText = ''
    $useCache = $false
    if (-not $ForceRefresh -and (Test-Path -LiteralPath $cacheFile -PathType Leaf)) {
        try {
            $fi = Get-Item -LiteralPath $cacheFile -ErrorAction Stop
            if ($fi.Length -gt 20 -and (([datetime]::UtcNow - $fi.LastWriteTimeUtc).TotalHours -lt $maxAgeHours)) {
                $useCache = $true
            }
        } catch {
            $useCache = $false
        }
    }

    if ($useCache) {
        $jsonText = Read-AIOUupUtf8File -Path $cacheFile
    } else {
        $url = "$($script:AIOUup_ApiBaseUrl)/listeditions.php?id=$id&lang=$([Uri]::EscapeDataString($langCode))"
        Write-AIOUupLog -LogLevel ACTION -Message "Fetching UUP editions: $url"
        try {
            $jsonText = Invoke-AIOUupApiJsonRequest -Url $url -TimeoutSec $TimeoutSec -MaxRetries 2 -CancelCheck $CancelCheck
            if (-not [string]::IsNullOrWhiteSpace($jsonText)) {
                Write-AIOUupUtf8NoBomFile -Path $cacheFile -Content $jsonText
            }
        } catch [System.OperationCanceledException] {
            throw
        } catch {
            $recovered = $false
            if (Test-Path -LiteralPath $cacheFile -PathType Leaf) {
                $fiFallback = Get-Item -LiteralPath $cacheFile -ErrorAction SilentlyContinue
                if ($null -ne $fiFallback -and $fiFallback.Length -gt 20) {
                    Write-AIOUupLog -LogLevel WARN -Message "UUP dump API unavailable ($($_.Exception.Message)); falling back to cached editions: $cacheFile"
                    $jsonText = Read-AIOUupUtf8File -Path $cacheFile
                    $recovered = $true
                }
            }
            if (-not $recovered) {
                $localMan = Find-AIOUupLocalManifestByUpdateId -UpdateId $id
                $manEds = @()
                if ($null -ne $localMan) {
                    $rawEds = Get-AIOUupPropertyValue -Object $localMan -Name 'Editions' -Default @()
                    if ($null -ne $rawEds) {
                        if ($rawEds -is [string]) {
                            $manEds = @($rawEds)
                        } else {
                            $manEds = @($rawEds | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                        }
                    }
                }
                if ($manEds.Count -gt 0) {
                    Write-AIOUupLog -LogLevel WARN -Message "UUP dump API unavailable ($($_.Exception.Message)); using offline local manifest editions ($($manEds -join ', '))."
                    $offResults = New-Object 'System.Collections.Generic.List[object]'
                    for ($oi = 0; $oi -lt $manEds.Count; $oi++) {
                        $edId = ([string]$manEds[$oi]).Trim().ToLowerInvariant()
                        if ([string]::IsNullOrWhiteSpace($edId)) { continue }
                        [void]$offResults.Add([pscustomobject]@{
                            EditionId         = $edId
                            Name              = "$edId (Local)"
                            Label             = "$edId (Local)"
                            SelectedByDefault = ($oi -eq 0)
                            UpdateId          = $id
                            Language          = $langCode
                        })
                    }
                    if ($offResults.Count -gt 0) {
                        return @($offResults.ToArray())
                    }
                }
                throw
            }
        }
    }

    $parsed = $jsonText | ConvertFrom-Json -ErrorAction Stop
    $respNode = Get-AIOUupPropertyValue -Object $parsed -Name 'response'
    if ($null -eq $respNode) { return @() }

    $apiErr = [string](Get-AIOUupPropertyValue -Object $respNode -Name 'error' -Default '')
    if (-not [string]::IsNullOrWhiteSpace($apiErr)) {
        throw (Get-AIOUupText -Key 'descargaiso.uup_err_api_failed' -FormatArgs @('API', $apiErr) -Fallback "UUP dump API error (API): $apiErr")
    }

    $fancyNames = Get-AIOUupPropertyValue -Object $respNode -Name 'editionFancyNames'
    $listNode = Get-AIOUupPropertyValue -Object $respNode -Name 'editionList'

    $rawIds = New-Object 'System.Collections.Generic.List[string]'
    if ($null -ne $listNode) {
        foreach ($ed in @($listNode)) {
            $clean = ([string]$ed).Trim().ToLowerInvariant()
            if (-not [string]::IsNullOrWhiteSpace($clean) -and $clean -match '^[a-z0-9_]+$') {
                [void]$rawIds.Add($clean)
            }
        }
    } elseif ($null -ne $fancyNames) {
        foreach ($prop in $fancyNames.PSObject.Properties) {
            $clean = $prop.Name.Trim().ToLowerInvariant()
            if (-not [string]::IsNullOrWhiteSpace($clean) -and $clean -match '^[a-z0-9_]+$') {
                [void]$rawIds.Add($clean)
            }
        }
    }

    $uniqueIds = @($rawIds.ToArray() | Sort-Object -Unique)
    $hasProfessional = ($uniqueIds -contains 'professional')

    $results = New-Object 'System.Collections.Generic.List[object]'
    for ($i = 0; $i -lt $uniqueIds.Count; $i++) {
        $edId = $uniqueIds[$i]
        $edUpper = $edId.ToUpperInvariant()
        $name = [string](Get-AIOUupPropertyValue -Object $fancyNames -Name $edUpper -Default '')
        if ([string]::IsNullOrWhiteSpace($name)) {
            $name = [string](Get-AIOUupPropertyValue -Object $fancyNames -Name $edId -Default '')
        }
        if ([string]::IsNullOrWhiteSpace($name)) { $name = $edUpper }

        $selected = if ($hasProfessional) {
            ($edId -eq 'professional')
        } else {
            ($i -eq 0)
        }

        [void]$results.Add([pscustomobject]@{
            EditionId         = $edId
            Name              = $name
            Label             = "$name ($edId)"
            SelectedByDefault = [bool]$selected
            UpdateId          = $id
            Language          = $langCode
        })
    }

    return @($results.ToArray() | Sort-Object -Property @(
        @{ Expression = {
            switch ($_.EditionId) {
                'core'         { 0 }
                'coren'        { 1 }
                'professional' { 2 }
                'professionaln'{ 3 }
                'education'    { 4 }
                'enterprise'   { 5 }
                default        { 10 }
            }
        }; Ascending = $true },
        @{ Expression = { $_.Name }; Ascending = $true }
    ))
}

# ------------------------------------------------------------------------------
# 3. Parser puro y manifiesto de archivos (get.php, 1 edicion por consulta)
# ------------------------------------------------------------------------------

function ConvertFrom-AIOUupFileListJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Json,
        [string]$LocalBuildDir = '',
        [string]$EditionId = ''
    )

    if ([string]::IsNullOrWhiteSpace($Json)) { return @() }

    $parsed = $Json | ConvertFrom-Json -ErrorAction Stop
    $respNode = Get-AIOUupPropertyValue -Object $parsed -Name 'response'
    if ($null -eq $respNode) { return @() }

    $apiErr = [string](Get-AIOUupPropertyValue -Object $respNode -Name 'error' -Default '')
    if (-not [string]::IsNullOrWhiteSpace($apiErr)) {
        throw (Get-AIOUupText -Key 'descargaiso.uup_err_api_failed' -FormatArgs @('API', $apiErr) -Fallback "UUP dump API error (API): $apiErr")
    }

    $filesNode = Get-AIOUupPropertyValue -Object $respNode -Name 'files'
    if ($null -eq $filesNode) { return @() }

    $results = New-Object 'System.Collections.Generic.List[object]'
    $props = if ($filesNode -is [System.Collections.IDictionary]) {
        $tmp = New-Object 'System.Collections.Generic.List[object]'
        foreach ($k in $filesNode.Keys) {
            [void]$tmp.Add([pscustomobject]@{ Name = [string]$k; Value = $filesNode[$k] })
        }
        $tmp.ToArray()
    } else {
        @($filesNode.PSObject.Properties)
    }

    foreach ($prop in $props) {
        $safeName = Get-AIOUupSafeFileName -FileName ([string]$prop.Name)
        if ([string]::IsNullOrWhiteSpace($safeName)) {
            Write-AIOUupLog -LogLevel WARN -Message "Rejected unsafe UUP filename: $($prop.Name)"
            continue
        }

        $meta = $prop.Value
        $dlUrl = ([string](Get-AIOUupPropertyValue -Object $meta -Name 'url' -Default '')).Trim()
        if (-not (Test-AIOUupHttpUrl -Url $dlUrl)) {
            Write-AIOUupLog -LogLevel WARN -Message "Rejected invalid UUP download URL for ${safeName}: $dlUrl"
            continue
        }

        [long]$sizeBytes = 0L
        $rawSize = ([string](Get-AIOUupPropertyValue -Object $meta -Name 'size' -Default '0')).Trim()
        [void][long]::TryParse($rawSize, [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$sizeBytes)
        if ($sizeBytes -lt 0) { $sizeBytes = 0L }

        $sha1 = (([string](Get-AIOUupPropertyValue -Object $meta -Name 'sha1' -Default '')) -replace '[\s-]', '').ToLowerInvariant()
        if ($sha1 -notmatch '^[0-9a-f]{40}$') { $sha1 = '' }

        $sha256 = (([string](Get-AIOUupPropertyValue -Object $meta -Name 'sha256' -Default '')) -replace '[\s-]', '').ToLowerInvariant()
        if ($sha256 -notmatch '^[0-9a-f]{64}$') { $sha256 = '' }

        [long]$expireEpoch = 0L
        $rawExpire = ([string](Get-AIOUupPropertyValue -Object $meta -Name 'expire' -Default '0')).Trim()
        [void][long]::TryParse($rawExpire, [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$expireEpoch)
        $expireUtc = if ($expireEpoch -gt 0) { ConvertFrom-AIOUupUnixEpoch -EpochValue $expireEpoch } else { $null }

        $fileUuid = ([string](Get-AIOUupPropertyValue -Object $meta -Name 'uuid' -Default '')).Trim().ToLowerInvariant()
        $localPath = ''
        if (-not [string]::IsNullOrWhiteSpace($LocalBuildDir)) {
            $candidateLocal = Join-Path -Path $LocalBuildDir -ChildPath $safeName
            if (Test-AIOUupPathUnderRoot -CandidatePath $candidateLocal -RootDir $LocalBuildDir) {
                $localPath = $candidateLocal
            } else {
                Write-AIOUupLog -LogLevel WARN -Message "Rejected UUP path outside build directory: $candidateLocal"
                continue
            }
        }

        [void]$results.Add([pscustomobject]@{
            FileName    = $safeName
            DownloadUrl = $dlUrl
            SizeBytes   = $sizeBytes
            SizeMB      = [Math]::Round(($sizeBytes / 1MB), 2)
            Sha1        = $sha1
            Sha256      = $sha256
            ExpireUtc   = $expireUtc
            ExpireEpoch = $expireEpoch
            Uuid        = $fileUuid
            EditionId   = $EditionId
            LocalPath   = $localPath
        })
    }

    return @($results.ToArray() | Sort-Object -Property FileName)
}

function Get-AIOUupFileList {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$UpdateId,
        [Parameter(Mandatory = $true)][string]$Language,
        [Parameter(Mandatory = $true)][string[]]$Editions,
        [string]$CacheDir = '',
        [string]$LocalBuildDir = '',
        [int]$MinExpireBufferMinutes = 15,
        [switch]$ForceRefresh,
        [int]$TimeoutSec = 25,
        [int]$DelayBetweenRequestsMs = 1500,
        [scriptblock]$CancelCheck = $null
    )

    $id = $UpdateId.Trim().ToLowerInvariant()
    if (-not (Test-AIOUupGuid -Value $id)) {
        throw (Get-AIOUupText -Key 'descargaiso.uup_err_invalid_id' -FormatArgs @($UpdateId) -Fallback "Invalid UUP update identifier: $UpdateId")
    }

    $langCode = $Language.Trim().ToLowerInvariant()
    if ($langCode -match '^([a-z]{2,3}-[a-z0-9-]+)\s+-') {
        $langCode = $matches[1].ToLowerInvariant()
    }
    if ($langCode -notmatch '^[a-z0-9-]+$') {
        throw (Get-AIOUupText -Key 'descargaiso.uup_err_api_failed' -FormatArgs @('LANG', $Language) -Fallback "Invalid language code: $Language")
    }

    $editionTokens = New-Object 'System.Collections.Generic.List[string]'
    foreach ($rawEd in $Editions) {
        if ([string]::IsNullOrWhiteSpace($rawEd)) { continue }
        foreach ($part in ($rawEd -split '[,;\s]+')) {
            $clean = $part.Trim().ToLowerInvariant()
            if (-not [string]::IsNullOrWhiteSpace($clean) -and $clean -match '^[a-z0-9_]+$') {
                [void]$editionTokens.Add($clean)
            }
        }
    }
    $uniqueEditions = @($editionTokens.ToArray() | Sort-Object -Unique)
    if ($uniqueEditions.Count -eq 0) {
        throw (Get-AIOUupText -Key 'descargaiso.msg_select_edition' -Fallback 'Select at least one edition.')
    }

    $effectiveCacheDir = Get-AIOUupCatalogCacheDir -OverrideDir $CacheDir
    if (-not (Test-Path -LiteralPath $effectiveCacheDir -PathType Container)) {
        New-Item -Path $effectiveCacheDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    $merged = @{}
    $bufferCutoff = [datetime]::UtcNow.AddMinutes([Math]::Max(1, $MinExpireBufferMinutes))

    for ($i = 0; $i -lt $uniqueEditions.Count; $i++) {
        if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
            throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.'))
        }

        $edId = $uniqueEditions[$i]
        $cacheFile = Join-Path -Path $effectiveCacheDir -ChildPath "files_${id}_${langCode}_${edId}.json"
        $parsedItems = $null

        if (-not $ForceRefresh -and (Test-Path -LiteralPath $cacheFile -PathType Leaf)) {
            try {
                $cachedJson = Read-AIOUupUtf8File -Path $cacheFile
                $candidateItems = @(ConvertFrom-AIOUupFileListJson -Json $cachedJson -LocalBuildDir $LocalBuildDir -EditionId $edId)
                if ($candidateItems.Count -gt 0) {
                    $hasExpired = $false
                    foreach ($it in $candidateItems) {
                        if ($null -ne $it.ExpireUtc -and $it.ExpireUtc -le $bufferCutoff) {
                            $hasExpired = $true
                            break
                        }
                    }
                    if (-not $hasExpired) {
                        $parsedItems = $candidateItems
                        Write-AIOUupLog -LogLevel INFO -Message "Loaded UUP file list from cache for edition '$edId' ($($candidateItems.Count) files)."
                    }
                }
            } catch {
                $parsedItems = $null
            }
        }

        if ($null -eq $parsedItems) {
            # Query ONE edition per request (live API returns UNSUPPORTED_COMBINATION for comma/semicolon lists)
            $url = "$($script:AIOUup_ApiBaseUrl)/get.php?id=$id&lang=$([Uri]::EscapeDataString($langCode))&edition=$([Uri]::EscapeDataString($edId))"
            Write-AIOUupLog -LogLevel ACTION -Message "Fetching UUP file list ($($i + 1)/$($uniqueEditions.Count)): $url"
            $spacing = if ($i -gt 0) { [Math]::Max(500, $DelayBetweenRequestsMs) } else { 500 }
            try {
                $jsonText = Invoke-AIOUupApiJsonRequest -Url $url -TimeoutSec $TimeoutSec -MaxRetries 2 -MinSpacingMs $spacing -CancelCheck $CancelCheck
                $parsedItems = @(ConvertFrom-AIOUupFileListJson -Json $jsonText -LocalBuildDir $LocalBuildDir -EditionId $edId)
                if ($parsedItems.Count -gt 0) {
                    Write-AIOUupUtf8NoBomFile -Path $cacheFile -Content $jsonText
                }
            } catch [System.OperationCanceledException] {
                throw
            } catch {
                $apiEx = $_.Exception
                if (-not $ForceRefresh -and (Test-Path -LiteralPath $cacheFile -PathType Leaf)) {
                    $staleItems = @()
                    try {
                        $staleJson = Read-AIOUupUtf8File -Path $cacheFile
                        $staleItems = @(ConvertFrom-AIOUupFileListJson -Json $staleJson -LocalBuildDir $LocalBuildDir -EditionId $edId)
                    } catch {
                        $staleItems = @()
                    }
                    if ($staleItems.Count -gt 0) {
                        Write-AIOUupLog -LogLevel WARN -Message "UUP dump API unavailable ($($apiEx.Message)); falling back to stale cached file list: $cacheFile"
                        $parsedItems = $staleItems
                    } else {
                        throw $apiEx
                    }
                } else {
                    throw $apiEx
                }
            }
        }

        foreach ($item in $parsedItems) {
            $key = $item.FileName.ToLowerInvariant()
            if (-not $merged.ContainsKey($key)) {
                $merged[$key] = $item
            } else {
                $existing = $merged[$key]
                $replace = $false
                if ($item.ExpireEpoch -gt $existing.ExpireEpoch) { $replace = $true }
                elseif ([string]::IsNullOrWhiteSpace($existing.Sha256) -and -not [string]::IsNullOrWhiteSpace($item.Sha256)) { $replace = $true }
                if ($replace) { $merged[$key] = $item }
            }
        }
    }

    if ($merged.Count -eq 0) {
        throw (Get-AIOUupText -Key 'descargaiso.uup_err_empty_filelist' -Fallback 'UUP dump API returned no downloadable files for this selection.')
    }

    return @($merged.Values | Sort-Object -Property FileName)
}

# ------------------------------------------------------------------------------
# 4. Clasificador puro de paquetes UUP (100% testeable sin descargas reales)
# ------------------------------------------------------------------------------

function Resolve-AIOUupKbCabRole {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string]$TempRoot = ''
    )

    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        return 'Other'
    }

    $name = [System.IO.Path]::GetFileName($FilePath)
    $ext = [System.IO.Path]::GetExtension($FilePath).ToLowerInvariant()
    if ($ext -eq '.msu') {
        if ($name -match '(?i)(^|[-_\.])(ssu|servicingstack|servicing-stack)([-_\.]|$)') {
            return 'SSU'
        }
        return 'LCU'
    }
    if ($ext -ne '.cab') { return 'Other' }
    if ($name -match '(?i)(^|[-_\.])(ssu|servicingstack|servicing-stack)([-_\.]|$)') {
        return 'SSU'
    }

    $expandExe = Join-Path -Path $env:SystemRoot -ChildPath 'System32\expand.exe'
    if (-not (Test-Path -LiteralPath $expandExe -PathType Leaf)) {
        return 'LCU'
    }

    $baseTemp = if (-not [string]::IsNullOrWhiteSpace($TempRoot) -and (Test-Path -LiteralPath $TempRoot -PathType Container)) {
        $TempRoot
    } else {
        [System.IO.Path]::GetTempPath()
    }
    $workDir = Join-Path -Path $baseTemp -ChildPath ('_uup_role_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    $subDir = Join-Path -Path $workDir -ChildPath 'out'
    try {
        New-Item -Path $subDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
        $extArgs = ('-F:update.mum {0} {1}' -f (Format-AIOUupWindowsArg $FilePath), (Format-AIOUupWindowsArg $subDir))
        [void](Invoke-AIOUupExternalProcess -FilePath $expandExe -ArgumentString $extArgs -TempDir $workDir)

        $mumPath = Join-Path -Path $subDir -ChildPath 'update.mum'
        if (Test-Path -LiteralPath $mumPath -PathType Leaf) {
            $mumText = Read-AIOUupUtf8File -Path $mumPath
            $topName = ''
            if ($mumText -match '(?i)<assemblyIdentity\b[^>]*\bname="([^"]+)"') {
                $topName = $matches[1]
            }
            $assemblyHeader = ''
            if ($mumText -match '(?is)<assembly\b[^>]*>') {
                $assemblyHeader = $matches[0]
            }

            if ($topName -match '(?i)ServicingStack') {
                return 'SSU'
            }
            if ($topName -match '(?i)SafeOSDU|SafeOS') {
                return 'SafeOS'
            }
            if ($topName -match '(?i)RollupFix') {
                return 'LCU'
            }
            if ($topName -match '(?i)DotNetRollup|NDP4\d') {
                return 'DotNet'
            }
            if ($topName -match '(?i)Enablement|Version-Enablement' -or $assemblyHeader -match '(?i)Enablement|Version-Enablement') {
                return 'Enablement'
            }
            $hasWinPeParent = ($mumText -match '(?i)<assemblyIdentity\b[^>]*\bname="WinPE-Rejuv-Package"')
            $hasOsParent = ($mumText -match '(?i)<assemblyIdentity\b[^>]*\bname="Microsoft-Windows-(Core|Professional|Enterprise|Education|IoTEnterprise|Server)[^"]*Edition"')
            if ($hasWinPeParent -and -not $hasOsParent) {
                return 'SafeOS'
            }
            return 'LCU'
        }

        $dirArgs = ('-D {0}' -f (Format-AIOUupWindowsArg $FilePath))
        $dirRes = Invoke-AIOUupExternalProcess -FilePath $expandExe -ArgumentString $dirArgs -TempDir $workDir
        $listing = (($dirRes.StdOut + ' ' + $dirRes.StdErr))
        if ($listing -match '(?i)SetupPlatform\.exe|MediaSetupUIMgr\.dll|setuphost\.exe') {
            return 'SetupDU'
        }
        return 'NonCbs'
    } catch {
        return 'Other'
    } finally {
        if (Test-Path -LiteralPath $workDir) {
            Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Resolve-AIOUupPackagePlan {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Files = @(),
        [string]$DirectoryPath = ''
    )

    $sourceItems = New-Object 'System.Collections.Generic.List[object]'
    if ($Files -and $Files.Count -gt 0) {
        foreach ($f in $Files) {
            if ($null -eq $f) { continue }
            $normalized = Get-AIOUupManifestEntryObject -Item $f -BaseDir $DirectoryPath
            if ($null -ne $normalized) { [void]$sourceItems.Add($normalized) }
        }
    } elseif (-not [string]::IsNullOrWhiteSpace($DirectoryPath) -and (Test-Path -LiteralPath $DirectoryPath -PathType Container)) {
        $dirFiles = @(Get-ChildItem -LiteralPath $DirectoryPath -File -ErrorAction SilentlyContinue | Where-Object {
            $_.Name -ine 'uup-manifest.json' -and $_.Name -notmatch '(?i)\.(part|tmp)$'
        } | Sort-Object -Property Name)
        foreach ($fi in $dirFiles) {
            $normalized = Get-AIOUupManifestEntryObject -Item $fi -BaseDir $DirectoryPath
            if ($null -ne $normalized) { [void]$sourceItems.Add($normalized) }
        }
    }

    $editionEsds = New-Object 'System.Collections.Generic.List[object]'
    $referenceEsds = New-Object 'System.Collections.Generic.List[object]'
    $referenceWims = New-Object 'System.Collections.Generic.List[object]'
    $referenceCabs = New-Object 'System.Collections.Generic.List[object]'
    $metadataCabs = New-Object 'System.Collections.Generic.List[object]'
    $ssuPackages = New-Object 'System.Collections.Generic.List[object]'
    $lcuPackages = New-Object 'System.Collections.Generic.List[object]'
    $dotNetPackages = New-Object 'System.Collections.Generic.List[object]'
    $safeOsPackages = New-Object 'System.Collections.Generic.List[object]'
    $setupDuPackages = New-Object 'System.Collections.Generic.List[object]'
    $psfFiles = New-Object 'System.Collections.Generic.List[object]'
    $otherPackages = New-Object 'System.Collections.Generic.List[object]'

    $seenNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($entry in $sourceItems) {
        $name = [string](Get-AIOUupPropertyValue -Object $entry -Name 'FileName' -Default '')
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        if (-not $seenNames.Add($name)) { continue }

        $ext = [System.IO.Path]::GetExtension($name).ToLowerInvariant()

        if ($ext -eq '.psf') {
            [void]$psfFiles.Add($entry)
            continue
        }

        if ($ext -eq '.wim') {
            [void]$referenceWims.Add($entry)
            continue
        }

        if ($ext -eq '.esd') {
            if (Test-AIOUupIsBaseEditionEsdName -FileName $name) {
                [void]$editionEsds.Add($entry)
            } else {
                [void]$referenceEsds.Add($entry)
            }
            continue
        }

        if ($ext -eq '.cab' -and $name -match '(?i)(AggregatedMetadata|CompDB|DesktopDeployment)') {
            [void]$metadataCabs.Add($entry)
            continue
        }

        if ($ext -eq '.cab' -or $ext -eq '.msu') {
            if ($name -match '(?i)(^|[-_\.])(ssu|servicingstack|servicing-stack)([-_\.]|$)') {
                [void]$ssuPackages.Add($entry)
                continue
            }
            if ($name -match '(?i)(safeos|safe-os|winre)') {
                [void]$safeOsPackages.Add($entry)
                continue
            }
            if ($name -match '(?i)(setupdu|setup-du|setupdynamic|setup-dynamic|mediadu|criticaloobe|oobe-update)') {
                [void]$setupDuPackages.Add($entry)
                continue
            }
            if ($name -match '(?i)(^|[-_\.])(windows\d+\.\d+-kb\d+|kb\d+)') {
                if ($name -match '(?i)(ndp\d+|netfx|dotnet)') {
                    [void]$dotNetPackages.Add($entry)
                } else {
                    [void]$lcuPackages.Add($entry)
                }
                continue
            }
            if ($ext -eq '.cab') {
                [void]$referenceCabs.Add($entry)
                continue
            }
            [void]$otherPackages.Add($entry)
            continue
        }

        [void]$otherPackages.Add($entry)
    }

    $sortByKb = {
        param($list)
        @($list.ToArray() | Sort-Object -Property @(
            @{ Expression = { Get-AIOUupKbNumber -Name ([string](Get-AIOUupPropertyValue -Object $_ -Name 'FileName' -Default '')) }; Ascending = $true },
            @{ Expression = { [string](Get-AIOUupPropertyValue -Object $_ -Name 'FileName' -Default '') }; Ascending = $true }
        ))
    }

    $editionSorted = [object[]]@($editionEsds.ToArray() | Sort-Object -Property @{ Expression = { [string](Get-AIOUupPropertyValue -Object $_ -Name 'FileName' -Default '') } })
    $refSorted = [object[]]@($referenceEsds.ToArray() | Sort-Object -Property @{ Expression = { [string](Get-AIOUupPropertyValue -Object $_ -Name 'FileName' -Default '') } })
    $refWimSorted = [object[]]@($referenceWims.ToArray() | Sort-Object -Property @{ Expression = { [string](Get-AIOUupPropertyValue -Object $_ -Name 'FileName' -Default '') } })
    $refCabSorted = [object[]]@($referenceCabs.ToArray() | Sort-Object -Property @{ Expression = { [string](Get-AIOUupPropertyValue -Object $_ -Name 'FileName' -Default '') } })
    $metaSorted = [object[]]@($metadataCabs.ToArray() | Sort-Object -Property @{ Expression = { [string](Get-AIOUupPropertyValue -Object $_ -Name 'FileName' -Default '') } })
    $ssuSorted = [object[]]@(& $sortByKb $ssuPackages)
    $lcuSorted = [object[]]@(& $sortByKb $lcuPackages)
    $dotNetSorted = [object[]]@(& $sortByKb $dotNetPackages)
    $safeOsSorted = [object[]]@(& $sortByKb $safeOsPackages)
    $setupDuSorted = [object[]]@(& $sortByKb $setupDuPackages)
    $psfSorted = [object[]]@($psfFiles.ToArray() | Sort-Object -Property @{ Expression = { [string](Get-AIOUupPropertyValue -Object $_ -Name 'FileName' -Default '') } })
    $otherSorted = [object[]]@($otherPackages.ToArray() | Sort-Object -Property @{ Expression = { [string](Get-AIOUupPropertyValue -Object $_ -Name 'FileName' -Default '') } })

    [object[]]$orderedInstall = @()
    if ($ssuSorted.Count -gt 0) { $orderedInstall += $ssuSorted }
    if ($lcuSorted.Count -gt 0) { $orderedInstall += $lcuSorted }
    if ($dotNetSorted.Count -gt 0) { $orderedInstall += $dotNetSorted }

    return [pscustomobject]@{
        EditionEsds            = $editionSorted
        ReferenceEsds          = $refSorted
        ReferenceWims          = $refWimSorted
        ReferenceCabs          = $refCabSorted
        MetadataCabs           = $metaSorted
        SsuPackages            = $ssuSorted
        LcuPackages            = $lcuSorted
        DotNetPackages         = $dotNetSorted
        SafeOsPackages         = $safeOsSorted
        SetupDuPackages        = $setupDuSorted
        PsfFiles               = $psfSorted
        OtherPackages          = $otherSorted
        OrderedInstallPackages = $orderedInstall
        TotalFiles             = $seenNames.Count
    }
}

function Select-AIOUupUpdateFiles {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Files = @()
    )

    if (-not $Files -or $Files.Count -eq 0) { return @() }
    $plan = Resolve-AIOUupPackagePlan -Files $Files
    $ordered = New-Object 'System.Collections.Generic.List[object]'
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($group in @(
        $plan.SsuPackages,
        $plan.LcuPackages,
        $plan.DotNetPackages,
        $plan.SafeOsPackages,
        $plan.SetupDuPackages,
        $plan.PsfFiles
    )) {
        if ($null -eq $group) { continue }
        foreach ($entry in @($group)) {
            if ($null -eq $entry) { continue }
            $fn = [string](Get-AIOUupPropertyValue -Object $entry -Name 'FileName' -Default '')
            if ([string]::IsNullOrWhiteSpace($fn)) { continue }
            if ($seen.Add($fn)) {
                [void]$ordered.Add($entry)
            }
        }
    }

    return @($ordered.ToArray())
}

function Select-AIOUupLanguagePackFiles {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Files = @()
    )

    if (-not $Files -or $Files.Count -eq 0) { return @() }

    $selected = New-Object 'System.Collections.Generic.List[object]'
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($rawItem in $Files) {
        if ($null -eq $rawItem) { continue }
        $entry = Get-AIOUupManifestEntryObject -Item $rawItem
        if ($null -eq $entry) { continue }

        $fn = [string](Get-AIOUupPropertyValue -Object $entry -Name 'FileName' -Default '')
        if ([string]::IsNullOrWhiteSpace($fn)) { continue }
        if ($fn -ieq 'uup-manifest.json' -or $fn -match '(?i)\.(part|tmp)$') { continue }

        $ext = [System.IO.Path]::GetExtension($fn).ToLowerInvariant()
        if ($ext -ne '.cab' -and $ext -ne '.esd') { continue }

        # Excluir ESD base de edicion (ej. core_es-mx.esd, professional_en-us.esd)
        if ($ext -eq '.esd' -and (Test-AIOUupIsBaseEditionEsdName -FileName $fn)) { continue }

        # Excluir metadatos, WinPE y paquetes de actualizacion independientes
        if ($fn -match '(?i)(AggregatedMetadata|CompDB|DesktopDeployment|winpe[_/-]|winpe-)') { continue }
        if ($fn -match '(?i)(^|[-_\.])(ssu|servicingstack|servicing-stack)([-_\.]|$)') { continue }
        if ($fn -match '(?i)(safeos|safe-os|winre|setupdu|setup-du|setupdynamic|setup-dynamic|mediadu|criticaloobe|oobe-update)') { continue }
        if ($fn -match '(?i)(^|[-_\.])(windows\d+\.\d+-kb\d+|kb\d+)') { continue }

        $isLangPack = ($fn -match '(?i)(client-languagepack-package|server-languagepack-package|languagepack-package|language-pack|(?:^|[-_/])lp\.(?:cab|esd)$)')
        $isLangFod = ($fn -match '(?i)(languagefeatures-|internationalfeatures-|languagecomponents-|languageexperience)')
        if (-not ($isLangPack -or $isLangFod)) { continue }

        if ($seen.Add($fn)) {
            [void]$selected.Add($entry)
        }
    }

    return @($selected.ToArray() | Sort-Object -Property @(
        @{ Expression = {
            $n = [string](Get-AIOUupPropertyValue -Object $_ -Name 'FileName' -Default '')
            if ($n -match '(?i)(languagepack-package|language-pack|(?:^|[-_/])lp\.(?:cab|esd)$)') { 0 }
            elseif ($n -match '(?i)languagefeatures-basic') { 1 }
            elseif ($n -match '(?i)languagefeatures-fonts') { 2 }
            else { 3 }
        }; Ascending = $true },
        @{ Expression = { [string](Get-AIOUupPropertyValue -Object $_ -Name 'FileName' -Default '') }; Ascending = $true }
    ))
}

# ------------------------------------------------------------------------------
# 5. Verificacion de integridad del cache local UUP
# ------------------------------------------------------------------------------

function Read-AIOUupLocalManifest {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$BuildDir)

    $manifestPath = Join-Path -Path $BuildDir -ChildPath 'uup-manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        return $null
    }
    $text = Read-AIOUupUtf8File -Path $manifestPath
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    return ($text | ConvertFrom-Json -ErrorAction Stop)
}

function Write-AIOUupLocalManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BuildDir,
        [Parameter(Mandatory = $true)][string]$UpdateId,
        [Parameter(Mandatory = $true)][string]$Language,
        [Parameter(Mandatory = $true)][string[]]$Editions,
        [Parameter(Mandatory = $true)][object[]]$Files,
        [string]$Title = '',
        [string]$Build = '',
        [string]$Version = '',
        [string]$Architecture = '',
        [string]$Channel = '',
        [bool]$Complete = $false
    )

    $manifestPath = Join-Path -Path $BuildDir -ChildPath 'uup-manifest.json'
    $fileRecords = New-Object 'System.Collections.Generic.List[object]'
    foreach ($f in $Files) {
        $safeName = Get-AIOUupSafeFileName -FileName ([string](Get-AIOUupPropertyValue -Object $f -Name 'FileName' -Default ''))
        if ([string]::IsNullOrWhiteSpace($safeName)) { continue }
        [void]$fileRecords.Add([ordered]@{
            FileName    = $safeName
            DownloadUrl = [string](Get-AIOUupPropertyValue -Object $f -Name 'DownloadUrl' -Default '')
            SizeBytes   = [long](Get-AIOUupPropertyValue -Object $f -Name 'SizeBytes' -Default 0L)
            Sha1        = [string](Get-AIOUupPropertyValue -Object $f -Name 'Sha1' -Default '')
            Sha256      = [string](Get-AIOUupPropertyValue -Object $f -Name 'Sha256' -Default '')
            ExpireEpoch = [long](Get-AIOUupPropertyValue -Object $f -Name 'ExpireEpoch' -Default 0L)
            Uuid        = [string](Get-AIOUupPropertyValue -Object $f -Name 'Uuid' -Default '')
            EditionId   = [string](Get-AIOUupPropertyValue -Object $f -Name 'EditionId' -Default '')
        })
    }

    $nowIso = [datetime]::UtcNow.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
    $payload = [ordered]@{
        SchemaVersion = 1
        UpdateId      = $UpdateId.Trim().ToLowerInvariant()
        Title         = $Title
        Build         = $Build
        Version       = $Version
        Architecture  = $Architecture
        Channel       = $Channel
        Language      = $Language.Trim().ToLowerInvariant()
        Editions      = @($Editions)
        SavedUtc      = $nowIso
        CompletedUtc  = if ($Complete) { $nowIso } else { '' }
        Complete      = $Complete
        Files         = $fileRecords.ToArray()
    }

    $json = $payload | ConvertTo-Json -Depth 10
    Write-AIOUupUtf8NoBomFile -Path $manifestPath -Content $json
    return $manifestPath
}

function Test-AIOUupCacheIntegrity {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BuildDir,
        [object[]]$Files = @(),
        [scriptblock]$ProgressCallback = $null,
        [scriptblock]$CancelCheck = $null
    )

    $manifestPath = Join-Path -Path $BuildDir -ChildPath 'uup-manifest.json'
    if (-not (Test-Path -LiteralPath $BuildDir -PathType Container)) {
        return [pscustomobject]@{
            Valid         = $false
            Cancelled     = $false
            BuildDir      = $BuildDir
            ManifestPath  = $manifestPath
            VerifiedCount = 0
            MissingCount  = 0
            CorruptCount  = 0
            TotalCount    = 0
            Details       = @()
            Error         = (Get-AIOUupText -Key 'descargaiso.err_file_missing' -FormatArgs @($BuildDir) -Fallback "Directory does not exist: $BuildDir")
        }
    }

    $manifestFiles = @()
    if ($Files -and $Files.Count -gt 0) {
        $manifestFiles = @($Files)
    } else {
        $localManifest = $null
        try { $localManifest = Read-AIOUupLocalManifest -BuildDir $BuildDir } catch { $localManifest = $null }
        if ($null -eq $localManifest) {
            return [pscustomobject]@{
                Valid         = $false
                Cancelled     = $false
                BuildDir      = $BuildDir
                ManifestPath  = $manifestPath
                VerifiedCount = 0
                MissingCount  = 0
                CorruptCount  = 0
                TotalCount    = 0
                Details       = @()
                Error         = (Get-AIOUupText -Key 'descargaiso.uup_err_manifest_missing' -FormatArgs @($BuildDir) -Fallback "Local uup-manifest.json manifest was not found in: $BuildDir")
            }
        }
        $manifestFiles = @(Get-AIOUupPropertyValue -Object $localManifest -Name 'Files' -Default @())
    }

    $total = $manifestFiles.Count
    $verified = 0
    $missing = 0
    $corrupt = 0
    $cancelled = $false
    $details = New-Object 'System.Collections.Generic.List[object]'

    for ($i = 0; $i -lt $total; $i++) {
        if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
            $cancelled = $true
            break
        }

        $entry = $manifestFiles[$i]
        $rawName = [string](Get-AIOUupPropertyValue -Object $entry -Name 'FileName' -Default '')
        $safeName = Get-AIOUupSafeFileName -FileName $rawName
        if ([string]::IsNullOrWhiteSpace($safeName)) {
            $corrupt++
            [void]$details.Add([pscustomobject]@{
                FileName     = $rawName
                Status       = 'InvalidName'
                Algorithm    = ''
                ExpectedHash = ''
                ActualHash   = ''
                Error        = (Get-AIOUupText -Key 'descargaiso.err_invalid_filename' -FormatArgs @($rawName) -Fallback "Invalid filename: $rawName")
            })
            continue
        }

        $filePath = Join-Path -Path $BuildDir -ChildPath $safeName
        if (-not (Test-AIOUupPathUnderRoot -CandidatePath $filePath -RootDir $BuildDir)) {
            $corrupt++
            [void]$details.Add([pscustomobject]@{
                FileName     = $rawName
                Status       = 'InvalidName'
                Algorithm    = ''
                ExpectedHash = ''
                ActualHash   = ''
                Error        = (Get-AIOUupText -Key 'descargaiso.err_invalid_filename' -FormatArgs @($rawName) -Fallback "Path escapes build directory: $rawName")
            })
            continue
        }

        if ($null -ne $ProgressCallback) {
            $pct = (($i + 1) * 100.0) / [Math]::Max(1, $total)
            $msg = Get-AIOUupText -Key 'descargaiso.uup_status_verifying_file' -FormatArgs @(($i + 1), $total, $safeName) -Fallback "Verifying file $($i + 1)/${total}: $safeName"
            try {
                & $ProgressCallback ([pscustomobject]@{
                    Phase            = 'Verify'
                    CurrentFileIndex = ($i + 1)
                    TotalFiles       = $total
                    CurrentFileName  = $safeName
                    BytesDownloaded  = 0L
                    TotalBytes       = 0L
                    Percent          = [Math]::Round($pct, 1)
                    SpeedMBps        = 0.0
                    Message          = $msg
                })
            } catch {}
        }

        if (-not (Test-Path -LiteralPath $filePath -PathType Leaf)) {
            $missing++
            [void]$details.Add([pscustomobject]@{
                FileName     = $safeName
                Status       = 'Missing'
                Algorithm    = ''
                ExpectedHash = ''
                ActualHash   = ''
                Error        = (Get-AIOUupText -Key 'descargaiso.err_file_missing' -FormatArgs @($safeName) -Fallback "File missing: $safeName")
            })
            continue
        }

        [long]$expectedSize = [long](Get-AIOUupPropertyValue -Object $entry -Name 'SizeBytes' -Default 0L)
        $actualSize = (Get-Item -LiteralPath $filePath -ErrorAction Stop).Length
        if ($expectedSize -gt 0 -and $actualSize -ne $expectedSize) {
            $corrupt++
            [void]$details.Add([pscustomobject]@{
                FileName     = $safeName
                Status       = 'SizeMismatch'
                Algorithm    = ''
                ExpectedHash = [string]$expectedSize
                ActualHash   = [string]$actualSize
                Error        = (Get-AIOUupText -Key 'descargaiso.err_size_mismatch' -FormatArgs @($actualSize, $expectedSize) -Fallback "Size mismatch: $actualSize vs $expectedSize")
            })
            continue
        }

        $sha1 = [string](Get-AIOUupPropertyValue -Object $entry -Name 'Sha1' -Default '')
        $sha256 = [string](Get-AIOUupPropertyValue -Object $entry -Name 'Sha256' -Default '')
        if (-not [string]::IsNullOrWhiteSpace($sha256) -or -not [string]::IsNullOrWhiteSpace($sha1)) {
            $hashRes = Test-AIOUupLocalFileHash -FilePath $filePath -Sha1 $sha1 -Sha256 $sha256 -CancelCheck $CancelCheck
            if ($hashRes.Cancelled) {
                $cancelled = $true
                break
            }
            if (-not $hashRes.Valid) {
                $corrupt++
                [void]$details.Add([pscustomobject]@{
                    FileName     = $safeName
                    Status       = 'Corrupt'
                    Algorithm    = $hashRes.Algorithm
                    ExpectedHash = $hashRes.ExpectedHash
                    ActualHash   = $hashRes.ActualHash
                    Error        = $hashRes.Error
                })
                continue
            }
            $verified++
            [void]$details.Add([pscustomobject]@{
                FileName     = $safeName
                Status       = 'Verified'
                Algorithm    = $hashRes.Algorithm
                ExpectedHash = $hashRes.ExpectedHash
                ActualHash   = $hashRes.ActualHash
                Error        = ''
            })
        } else {
            if ($actualSize -gt 0) {
                $verified++
                [void]$details.Add([pscustomobject]@{
                    FileName     = $safeName
                    Status       = 'Verified'
                    Algorithm    = 'SIZE'
                    ExpectedHash = [string]$expectedSize
                    ActualHash   = [string]$actualSize
                    Error        = ''
                })
            } else {
                $corrupt++
                [void]$details.Add([pscustomobject]@{
                    FileName     = $safeName
                    Status       = 'Corrupt'
                    Algorithm    = 'SIZE'
                    ExpectedHash = '>0'
                    ActualHash   = '0'
                    Error        = 'File is empty.'
                })
            }
        }
    }

    $isValid = (-not $cancelled -and $total -gt 0 -and $missing -eq 0 -and $corrupt -eq 0)
    $errText = if ($cancelled) {
        Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.'
    } elseif (-not $isValid) {
        Get-AIOUupText -Key 'descargaiso.uup_verify_summary' -FormatArgs @($verified, $total, $missing, $corrupt) -Fallback "UUP verification: $verified/$total verified, $missing missing, $corrupt corrupt."
    } else {
        ''
    }

    return [pscustomobject]@{
        Valid         = $isValid
        Cancelled     = $cancelled
        BuildDir      = $BuildDir
        ManifestPath  = $manifestPath
        VerifiedCount = $verified
        MissingCount  = $missing
        CorruptCount  = $corrupt
        TotalCount    = $total
        Details       = $details.ToArray()
        Error         = $errText
    }
}

# ------------------------------------------------------------------------------
# 6. Descargador CDN multi-archivo con verificacion, refresh 403 y .part atomico
# ------------------------------------------------------------------------------

function Initialize-AIOUupParallelDownloader {
    [CmdletBinding()]
    param()

    if ($null -ne ('AIOUupParallelDownloader' -as [type])) {
        return $true
    }

    $csharpCode = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net;
using System.Threading;
using System.Threading.Tasks;

public sealed class AIOUupParallelDownloader : IDisposable
{
    private struct SpeedSample
    {
        public long ElapsedMs;
        public long Bytes;
    }

    private readonly string _url;
    private readonly string _destinationFile;
    private readonly long _expectedBytes;
    private readonly int _requestedConnections;
    private readonly long _minSegmentBytes;
    private readonly int _timeoutMs;
    private readonly int _bufferSize;
    private readonly string _userAgent;

    private readonly CancellationTokenSource _cts = new CancellationTokenSource();
    private readonly ManualResetEventSlim _doneEvent = new ManualResetEventSlim(false);
    private readonly Stopwatch _stopwatch = new Stopwatch();
    private readonly object _reqLock = new object();
    private readonly object _errLock = new object();
    private readonly object _speedLock = new object();
    private readonly List<HttpWebRequest> _activeRequests = new List<HttpWebRequest>();
    private readonly List<IDisposable> _activeStreams = new List<IDisposable>();
    private readonly Queue<SpeedSample> _speedSamples = new Queue<SpeedSample>();

    private long _lastSampleMs = -1000L;
    private long _bytesDownloaded;
    private long _totalBytes;
    private volatile bool _isCompleted;
    private volatile bool _success;
    private volatile bool _cancelRequested;
    private volatile bool _internalAbort;
    private volatile bool _usedSegmented;
    private volatile int _connectionsUsed;
    private volatile int _httpStatus;
    private string _error = string.Empty;
    private bool _hasError;
    private bool _disposed;

    private AIOUupParallelDownloader(
        string url,
        string destinationFile,
        long expectedBytes,
        int connections,
        long minSegmentBytes,
        int timeoutMs,
        int bufferSize,
        string userAgent)
    {
        _url = url;
        _destinationFile = destinationFile;
        _expectedBytes = expectedBytes > 0L ? expectedBytes : 0L;
        _requestedConnections = connections < 1 ? 1 : (connections > 16 ? 16 : connections);
        _minSegmentBytes = minSegmentBytes > 0L ? minSegmentBytes : 8388608L;
        _timeoutMs = timeoutMs >= 5000 ? timeoutMs : 45000;
        _bufferSize = bufferSize >= 65536 ? (bufferSize <= 1048576 ? bufferSize : 1048576) : 262144;
        _userAgent = string.IsNullOrEmpty(userAgent) ? "AdminImagenOffline/1.5.23 (UUP-Engine)" : userAgent;
        _totalBytes = _expectedBytes;
        _connectionsUsed = 1;
    }

    public static AIOUupParallelDownloader Start(
        string url,
        string destinationFile,
        long expectedBytes,
        int connections,
        long minSegmentBytes,
        int timeoutMs,
        int bufferSize,
        string userAgent)
    {
        AIOUupParallelDownloader dl = new AIOUupParallelDownloader(
            url, destinationFile, expectedBytes, connections, minSegmentBytes, timeoutMs, bufferSize, userAgent);
        dl.Begin();
        return dl;
    }

    public bool IsCompleted { get { return _isCompleted; } }
    public bool Success { get { return _success; } }
    public bool Cancelled { get { return _cancelRequested && !_success; } }
    public int HttpStatus { get { return _httpStatus; } }
    public long BytesDownloaded { get { return Interlocked.Read(ref _bytesDownloaded); } }
    public long TotalBytes { get { return Interlocked.Read(ref _totalBytes); } }
    public bool UsedSegmented { get { return _usedSegmented; } }
    public int ConnectionsUsed { get { return _connectionsUsed; } }

    public string Error
    {
        get
        {
            lock (_errLock)
            {
                return _error != null ? _error : string.Empty;
            }
        }
    }

    public double SpeedMBps
    {
        get
        {
            long curBytes = Interlocked.Read(ref _bytesDownloaded);
            if (curBytes <= 0L)
            {
                return 0.0;
            }
            double totalSec = _stopwatch.Elapsed.TotalSeconds;
            if (totalSec < 0.001)
            {
                totalSec = 0.001;
            }
            if (_isCompleted || totalSec < 1.0)
            {
                return (curBytes / 1048576.0) / totalSec;
            }

            long nowMs = _stopwatch.ElapsedMilliseconds;
            lock (_speedLock)
            {
                while (_speedSamples.Count > 1 && (nowMs - _speedSamples.Peek().ElapsedMs) > 3000L)
                {
                    _speedSamples.Dequeue();
                }
                if (_speedSamples.Count > 0)
                {
                    SpeedSample oldest = _speedSamples.Peek();
                    long dtMs = nowMs - oldest.ElapsedMs;
                    long dBytes = curBytes - oldest.Bytes;
                    if (dtMs >= 300L && dBytes > 0L)
                    {
                        return (dBytes / 1048576.0) / (dtMs / 1000.0);
                    }
                }
            }
            return (curBytes / 1048576.0) / totalSec;
        }
    }

    public bool Wait(int millisecondsTimeout)
    {
        if (_isCompleted)
        {
            return true;
        }
        try
        {
            return _doneEvent.Wait(millisecondsTimeout);
        }
        catch (ObjectDisposedException)
        {
            return true;
        }
    }

    public void Cancel()
    {
        _cancelRequested = true;
        AbortAllActive();
    }

    public void Dispose()
    {
        if (_disposed)
        {
            return;
        }
        _disposed = true;
        try { _cts.Dispose(); } catch { }
        try { _doneEvent.Dispose(); } catch { }
    }

    private void Begin()
    {
        Task.Factory.StartNew(delegate
        {
            Execute();
        }, TaskCreationOptions.LongRunning);
    }

    private void AbortAllActive()
    {
        HttpWebRequest[] reqs;
        IDisposable[] streams;
        lock (_reqLock)
        {
            reqs = _activeRequests.ToArray();
            streams = _activeStreams.ToArray();
        }
        try { _cts.Cancel(); } catch { }
        for (int i = 0; i < reqs.Length; i++)
        {
            try { reqs[i].Abort(); } catch { }
        }
        for (int i = 0; i < streams.Length; i++)
        {
            try { streams[i].Dispose(); } catch { }
        }
    }

    private void RegisterRequest(HttpWebRequest req)
    {
        if (req == null)
        {
            return;
        }
        bool abortNow = false;
        lock (_reqLock)
        {
            if (_cancelRequested || _internalAbort)
            {
                abortNow = true;
            }
            else
            {
                _activeRequests.Add(req);
            }
        }
        if (abortNow)
        {
            try { req.Abort(); } catch { }
        }
    }

    private void UnregisterRequest(HttpWebRequest req)
    {
        if (req == null)
        {
            return;
        }
        lock (_reqLock)
        {
            _activeRequests.Remove(req);
        }
    }

    private void RegisterStream(IDisposable streamObj)
    {
        if (streamObj == null)
        {
            return;
        }
        bool disposeNow = false;
        lock (_reqLock)
        {
            if (_cancelRequested || _internalAbort)
            {
                disposeNow = true;
            }
            else
            {
                _activeStreams.Add(streamObj);
            }
        }
        if (disposeNow)
        {
            try { streamObj.Dispose(); } catch { }
        }
    }

    private void UnregisterStream(IDisposable streamObj)
    {
        if (streamObj == null)
        {
            return;
        }
        lock (_reqLock)
        {
            _activeStreams.Remove(streamObj);
        }
    }

    private void RecordBytes(int count)
    {
        if (count <= 0)
        {
            return;
        }
        long total = Interlocked.Add(ref _bytesDownloaded, (long)count);
        long nowMs = _stopwatch.ElapsedMilliseconds;
        long prevSampleMs = Interlocked.Read(ref _lastSampleMs);
        if ((nowMs - prevSampleMs) >= 200L)
        {
            lock (_speedLock)
            {
                if ((nowMs - Interlocked.Read(ref _lastSampleMs)) >= 200L)
                {
                    Interlocked.Exchange(ref _lastSampleMs, nowMs);
                    SpeedSample sample;
                    sample.ElapsedMs = nowMs;
                    sample.Bytes = total;
                    _speedSamples.Enqueue(sample);
                    while (_speedSamples.Count > 25 && (nowMs - _speedSamples.Peek().ElapsedMs) > 3500L)
                    {
                        _speedSamples.Dequeue();
                    }
                }
            }
        }
    }

    private void RecordError(int status, string message)
    {
        lock (_errLock)
        {
            if (!_hasError)
            {
                _hasError = true;
                if (status > 0)
                {
                    _httpStatus = status;
                }
                _error = message != null ? message : string.Empty;
            }
            else if (_httpStatus == 0 && status > 0)
            {
                _httpStatus = status;
            }
        }
    }

    private static int ExtractHttpStatus(WebException wex)
    {
        if (wex == null || wex.Response == null)
        {
            return 0;
        }
        HttpWebResponse httpResp = wex.Response as HttpWebResponse;
        if (httpResp != null)
        {
            try
            {
                return (int)httpResp.StatusCode;
            }
            catch { }
            finally
            {
                try { httpResp.Close(); } catch { }
            }
        }
        return 0;
    }

    private static long ParseContentRangeTotal(string headerValue)
    {
        if (string.IsNullOrEmpty(headerValue))
        {
            return -1L;
        }
        int slashIdx = headerValue.LastIndexOf('/');
        if (slashIdx < 0 || slashIdx >= headerValue.Length - 1)
        {
            return -1L;
        }
        string totalPart = headerValue.Substring(slashIdx + 1).Trim();
        if (totalPart == "*")
        {
            return -1L;
        }
        long total;
        if (long.TryParse(totalPart, NumberStyles.Integer, CultureInfo.InvariantCulture, out total) && total > 0L)
        {
            return total;
        }
        return -1L;
    }

    private void EnsureParentDirectory()
    {
        string parent = Path.GetDirectoryName(_destinationFile);
        if (!string.IsNullOrEmpty(parent) && !Directory.Exists(parent))
        {
            Directory.CreateDirectory(parent);
        }
    }

    private void TryDeleteDestinationFile()
    {
        if (string.IsNullOrEmpty(_destinationFile))
        {
            return;
        }
        for (int i = 0; i < 3; i++)
        {
            try
            {
                if (File.Exists(_destinationFile))
                {
                    File.Delete(_destinationFile);
                }
                return;
            }
            catch
            {
                if (i < 2)
                {
                    try { Thread.Sleep(40); } catch { }
                }
            }
        }
    }

    private HttpWebRequest CreateRequest(long rangeStart, long rangeEnd, bool useRange)
    {
        HttpWebRequest req = (HttpWebRequest)WebRequest.Create(_url);
        req.Method = "GET";
        req.AllowAutoRedirect = true;
        req.MaximumAutomaticRedirections = 10;
        req.Timeout = _timeoutMs;
        req.ReadWriteTimeout = Math.Max(20000, _timeoutMs);
        req.UserAgent = _userAgent;
        req.KeepAlive = true;
        try
        {
            ServicePoint sp = req.ServicePoint;
            if (sp != null)
            {
                if (sp.ConnectionLimit < 32)
                {
                    sp.ConnectionLimit = 32;
                }
                sp.Expect100Continue = false;
                sp.UseNagleAlgorithm = false;
            }
        }
        catch { }

        if (useRange)
        {
            req.AddRange(rangeStart, rangeEnd);
        }
        return req;
    }

    private void Execute()
    {
        _stopwatch.Start();
        try
        {
            EnsureParentDirectory();
            if (_cancelRequested)
            {
                return;
            }

            bool shouldProbe = (_requestedConnections > 1) && (_expectedBytes <= 0L || _expectedBytes >= _minSegmentBytes);
            if (!shouldProbe)
            {
                DownloadSingleStream();
                return;
            }

            HttpWebRequest probeReq = null;
            HttpWebResponse probeResp = null;
            bool fallbackSingleStream = false;

            try
            {
                probeReq = CreateRequest(0L, 0L, true);
                RegisterRequest(probeReq);
                if (_cancelRequested)
                {
                    return;
                }

                probeResp = (HttpWebResponse)probeReq.GetResponse();
                int status = (int)probeResp.StatusCode;

                if (status == 206)
                {
                    long probedTotal = ParseContentRangeTotal(probeResp.Headers["Content-Range"]);
                    if (probedTotal <= 0L && _expectedBytes > 0L)
                    {
                        probedTotal = _expectedBytes;
                    }

                    try
                    {
                        if (probeResp.ContentLength >= 0L && probeResp.ContentLength <= 4096L)
                        {
                            using (Stream ps = probeResp.GetResponseStream())
                            {
                                if (ps != null)
                                {
                                    byte[] drain = new byte[64];
                                    while (ps.Read(drain, 0, drain.Length) > 0) { }
                                }
                            }
                        }
                    }
                    catch { }

                    if (probedTotal >= _minSegmentBytes)
                    {
                        UnregisterRequest(probeReq);
                        probeReq = null;
                        probeResp.Close();
                        probeResp = null;

                        DownloadSegmented(probedTotal);
                        return;
                    }
                    else
                    {
                        fallbackSingleStream = true;
                    }
                }
                else
                {
                    _usedSegmented = false;
                    _connectionsUsed = 1;
                    StreamResponseToFile(probeResp, status);
                    return;
                }
            }
            catch (WebException wex)
            {
                if (_cancelRequested)
                {
                    return;
                }
                int status = ExtractHttpStatus(wex);
                if (status == 416)
                {
                    fallbackSingleStream = true;
                }
                else
                {
                    RecordError(status, wex.Message);
                    return;
                }
            }
            finally
            {
                if (probeResp != null)
                {
                    try { probeResp.Close(); } catch { }
                }
                if (probeReq != null)
                {
                    UnregisterRequest(probeReq);
                }
            }

            if (fallbackSingleStream && !_cancelRequested && !_hasError)
            {
                DownloadSingleStream();
            }
        }
        catch (Exception ex)
        {
            if (!_cancelRequested)
            {
                RecordError(0, ex.Message);
            }
        }
        finally
        {
            _stopwatch.Stop();
            if (!_success)
            {
                TryDeleteDestinationFile();
            }
            _isCompleted = true;
            try { _doneEvent.Set(); } catch { }
        }
    }

    private void DownloadSingleStream()
    {
        _usedSegmented = false;
        _connectionsUsed = 1;

        HttpWebRequest req = null;
        HttpWebResponse resp = null;
        try
        {
            req = CreateRequest(0L, 0L, false);
            RegisterRequest(req);
            if (_cancelRequested)
            {
                return;
            }

            resp = (HttpWebResponse)req.GetResponse();
            int status = (int)resp.StatusCode;
            StreamResponseToFile(resp, status);
        }
        catch (WebException wex)
        {
            if (!_cancelRequested)
            {
                int status = ExtractHttpStatus(wex);
                RecordError(status, wex.Message);
            }
        }
        catch (Exception ex)
        {
            if (!_cancelRequested)
            {
                RecordError(0, ex.Message);
            }
        }
        finally
        {
            if (resp != null)
            {
                try { resp.Close(); } catch { }
            }
            if (req != null)
            {
                UnregisterRequest(req);
            }
        }
    }

    private void StreamResponseToFile(HttpWebResponse resp, int status)
    {
        long contentLen = resp.ContentLength;
        if (contentLen > 0L)
        {
            Interlocked.Exchange(ref _totalBytes, contentLen);
        }

        Stream respStream = null;
        try
        {
            respStream = resp.GetResponseStream();
            if (respStream == null)
            {
                throw new IOException("Empty HTTP response stream.");
            }
            RegisterStream(respStream);

            int ioBuf = Math.Min(_bufferSize, 262144);
            if (ioBuf < 65536)
            {
                ioBuf = 65536;
            }
            byte[] buffer = new byte[ioBuf];

            using (FileStream fs = new FileStream(_destinationFile, FileMode.Create, FileAccess.Write, FileShare.None, ioBuf))
            {
                while (true)
                {
                    if (_cancelRequested || _internalAbort)
                    {
                        return;
                    }
                    int read = respStream.Read(buffer, 0, buffer.Length);
                    if (read <= 0)
                    {
                        break;
                    }
                    fs.Write(buffer, 0, read);
                    RecordBytes(read);
                }
                fs.Flush();
            }

            if (_cancelRequested || _internalAbort)
            {
                return;
            }

            long downloaded = Interlocked.Read(ref _bytesDownloaded);
            if (contentLen > 0L && downloaded < contentLen)
            {
                RecordError(0, string.Format(CultureInfo.InvariantCulture, "Download stream truncated ({0}/{1} bytes).", downloaded, contentLen));
                return;
            }

            if (Interlocked.Read(ref _totalBytes) <= 0L)
            {
                Interlocked.Exchange(ref _totalBytes, downloaded);
            }
            _httpStatus = status > 0 ? status : 200;
            _success = true;
        }
        finally
        {
            if (respStream != null)
            {
                UnregisterStream(respStream);
                try { respStream.Dispose(); } catch { }
            }
        }
    }

    private void DownloadSegmented(long totalSize)
    {
        int effectiveConns = _requestedConnections;
        long maxBySize = totalSize / 1048576L;
        if (maxBySize < 1L)
        {
            maxBySize = 1L;
        }
        if ((long)effectiveConns > maxBySize)
        {
            effectiveConns = (int)maxBySize;
        }
        if (effectiveConns < 2)
        {
            DownloadSingleStream();
            return;
        }

        _usedSegmented = true;
        _connectionsUsed = effectiveConns;
        Interlocked.Exchange(ref _totalBytes, totalSize);

        using (FileStream initFs = new FileStream(_destinationFile, FileMode.Create, FileAccess.Write, FileShare.ReadWrite))
        {
            initFs.SetLength(totalSize);
        }

        if (_cancelRequested)
        {
            return;
        }

        Task[] tasks = new Task[effectiveConns];
        long baseLen = totalSize / (long)effectiveConns;
        long remainder = totalSize % (long)effectiveConns;
        long cursor = 0L;

        for (int i = 0; i < effectiveConns; i++)
        {
            long segLen = baseLen + (i < remainder ? 1L : 0L);
            long segStart = cursor;
            long segEnd = cursor + segLen - 1L;
            cursor += segLen;

            int segIdx = i;
            tasks[i] = Task.Factory.StartNew(delegate
            {
                DownloadSegmentWorker(segIdx, segStart, segEnd);
            }, TaskCreationOptions.LongRunning);
        }

        try
        {
            Task.WaitAll(tasks);
        }
        catch (AggregateException)
        {
        }

        if (_cancelRequested || _hasError)
        {
            return;
        }

        long finalBytes = Interlocked.Read(ref _bytesDownloaded);
        if (finalBytes != totalSize)
        {
            RecordError(0, string.Format(CultureInfo.InvariantCulture, "Segmented download byte count mismatch ({0} vs {1}).", finalBytes, totalSize));
            return;
        }

        _httpStatus = 206;
        _success = true;
    }

    private void DownloadSegmentWorker(int segIndex, long segStart, long segEnd)
    {
        long segTotal = (segEnd - segStart) + 1L;
        long segWritten = 0L;
        int maxRetries = 2;
        int ioBuf = Math.Min(_bufferSize, 262144);
        if (ioBuf < 65536)
        {
            ioBuf = 65536;
        }
        byte[] buffer = new byte[ioBuf];

        for (int attempt = 0; attempt <= maxRetries; attempt++)
        {
            if (_cancelRequested || _internalAbort)
            {
                return;
            }

            long reqStart = segStart + segWritten;
            if (reqStart > segEnd)
            {
                return;
            }

            HttpWebRequest req = null;
            HttpWebResponse resp = null;
            Stream respStream = null;
            bool fatalHttp = false;
            int lastStatus = 0;
            string lastErr = string.Empty;

            try
            {
                req = CreateRequest(reqStart, segEnd, true);
                RegisterRequest(req);
                if (_cancelRequested || _internalAbort)
                {
                    return;
                }

                resp = (HttpWebResponse)req.GetResponse();
                int status = (int)resp.StatusCode;
                if (status != 206)
                {
                    fatalHttp = true;
                    lastStatus = status;
                    lastErr = string.Format(CultureInfo.InvariantCulture, "Segment {0} expected HTTP 206 but received HTTP {1}.", segIndex, status);
                }
                else
                {
                    respStream = resp.GetResponseStream();
                    if (respStream == null)
                    {
                        throw new IOException("Empty response stream for segment.");
                    }
                    RegisterStream(respStream);

                    using (FileStream fs = new FileStream(_destinationFile, FileMode.Open, FileAccess.Write, FileShare.ReadWrite, ioBuf))
                    {
                        fs.Seek(reqStart, SeekOrigin.Begin);
                        while (segWritten < segTotal)
                        {
                            if (_cancelRequested || _internalAbort)
                            {
                                return;
                            }
                            int read = respStream.Read(buffer, 0, buffer.Length);
                            if (read <= 0)
                            {
                                break;
                            }
                            long remaining = segTotal - segWritten;
                            int toWrite = (read > remaining) ? (int)remaining : read;
                            fs.Write(buffer, 0, toWrite);
                            segWritten += (long)toWrite;
                            RecordBytes(toWrite);
                        }
                        fs.Flush();
                    }

                    if (segWritten >= segTotal)
                    {
                        return;
                    }

                    if (_cancelRequested || _internalAbort)
                    {
                        return;
                    }
                    lastErr = string.Format(CultureInfo.InvariantCulture, "Segment {0} truncated ({1}/{2} bytes).", segIndex, segWritten, segTotal);
                }
            }
            catch (WebException wex)
            {
                if (_cancelRequested || _internalAbort)
                {
                    return;
                }
                lastStatus = ExtractHttpStatus(wex);
                lastErr = wex.Message;
                if (lastStatus == 401 || lastStatus == 403 || lastStatus == 404 || lastStatus == 410)
                {
                    fatalHttp = true;
                }
            }
            catch (Exception ex)
            {
                if (_cancelRequested || _internalAbort)
                {
                    return;
                }
                lastErr = ex.Message;
            }
            finally
            {
                if (respStream != null)
                {
                    UnregisterStream(respStream);
                    try { respStream.Dispose(); } catch { }
                }
                if (resp != null)
                {
                    try { resp.Close(); } catch { }
                }
                if (req != null)
                {
                    UnregisterRequest(req);
                }
            }

            if (fatalHttp || attempt >= maxRetries)
            {
                RecordError(lastStatus, lastErr);
                _internalAbort = true;
                AbortAllActive();
                return;
            }

            try
            {
                _cts.Token.WaitHandle.WaitOne(500 * (attempt + 1));
            }
            catch { }
        }
    }
}
'@

    Add-Type -TypeDefinition $csharpCode -Language CSharp -IgnoreWarnings -WarningAction SilentlyContinue -ErrorAction Stop
    return $true
}

function Invoke-AIOUupHttpFileStream {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$DestinationFile,
        [long]$ExpectedBytes = 0L,
        [int]$TimeoutSec = 45,
        [int]$BufferSize = 1048576,
        [int]$Connections = 8,
        [long]$MinSegmentBytes = 8388608L,
        [scriptblock]$OnChunkProgress = $null,
        [scriptblock]$CancelCheck = $null
    )

    if (-not (Test-AIOUupHttpUrl -Url $Url)) {
        throw (Get-AIOUupText -Key 'descargaiso.err_invalid_url' -FormatArgs @($Url) -Fallback "Invalid URL: $Url")
    }

    Enable-AIOUupTls12
    [void](Initialize-AIOUupParallelDownloader)

    $totalBytesInit = [Math]::Max(0L, $ExpectedBytes)
    if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
        return [pscustomobject]@{
            Success         = $false
            Cancelled       = $true
            HttpStatus      = 0
            BytesDownloaded = 0L
            TotalBytes      = $totalBytesInit
            UsedSegmented   = $false
            ConnectionsUsed = 0
            Error           = ''
        }
    }

    $effectiveConns = [Math]::Max(1, [Math]::Min(16, $Connections))
    $effectiveMinSeg = [Math]::Max(1048576L, $MinSegmentBytes)
    $timeoutMs = [Math]::Max(10, $TimeoutSec) * 1000
    $bufSize = [Math]::Max(65536, [Math]::Min(1048576, $BufferSize))

    $dl = $null
    try {
        $dl = [AIOUupParallelDownloader]::Start(
            $Url,
            $DestinationFile,
            $totalBytesInit,
            $effectiveConns,
            $effectiveMinSeg,
            $timeoutMs,
            $bufSize,
            $script:AIOUup_UserAgent
        )

        $reportedFinal = $false
        while (-not $dl.IsCompleted) {
            if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
                $dl.Cancel()
                break
            }
            [void]$dl.Wait(125)
            if ($null -ne $OnChunkProgress -and -not $dl.Cancelled) {
                $curBytes = [long]$dl.BytesDownloaded
                $curTotal = [long]$dl.TotalBytes
                if ($curTotal -le 0 -and $totalBytesInit -gt 0) { $curTotal = $totalBytesInit }
                $curSpeed = [double]$dl.SpeedMBps
                if ($curBytes -gt 0 -or $dl.IsCompleted) {
                    if ($dl.IsCompleted -and $dl.Success) { $reportedFinal = $true }
                    try { & $OnChunkProgress $curBytes $curTotal $curSpeed } catch {}
                }
            }
        }

        if (-not $dl.IsCompleted) {
            [void]$dl.Wait(5000)
        }

        if ($dl.Success -and -not $reportedFinal -and $null -ne $OnChunkProgress) {
            $finalBytes = [long]$dl.BytesDownloaded
            $finalTotal = [long]$dl.TotalBytes
            if ($finalTotal -le 0) {
                $finalTotal = if ($totalBytesInit -gt 0) { $totalBytesInit } else { $finalBytes }
            }
            $finalSpeed = [double]$dl.SpeedMBps
            try { & $OnChunkProgress $finalBytes $finalTotal $finalSpeed } catch {}
        }

        if ($dl.Cancelled -and (Test-Path -LiteralPath $DestinationFile -PathType Leaf)) {
            Remove-Item -LiteralPath $DestinationFile -Force -ErrorAction SilentlyContinue
        }

        $resTotal = [long]$dl.TotalBytes
        if ($resTotal -le 0 -and $totalBytesInit -gt 0) { $resTotal = $totalBytesInit }

        return [pscustomobject]@{
            Success         = [bool]$dl.Success
            Cancelled       = [bool]$dl.Cancelled
            HttpStatus      = [int]$dl.HttpStatus
            BytesDownloaded = [long]$dl.BytesDownloaded
            TotalBytes      = $resTotal
            UsedSegmented   = [bool]$dl.UsedSegmented
            ConnectionsUsed = [int]$dl.ConnectionsUsed
            Error           = [string]$dl.Error
        }
    } catch {
        if ($null -ne $dl) {
            try { $dl.Cancel() } catch {}
            try { [void]$dl.Wait(2000) } catch {}
        }
        return [pscustomobject]@{
            Success         = $false
            Cancelled       = $false
            HttpStatus      = 0
            BytesDownloaded = 0L
            TotalBytes      = $totalBytesInit
            UsedSegmented   = $false
            ConnectionsUsed = 0
            Error           = $_.Exception.Message
        }
    } finally {
        if ($null -ne $dl) {
            try { $dl.Dispose() } catch {}
        }
    }
}

function Invoke-AIOUupSmallFileBatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$PendingItems,
        [Parameter(Mandatory = $true)][hashtable]$UrlLookup,
        [Parameter(Mandatory = $true)][hashtable]$RefreshState,
        [scriptblock]$RefreshUrlsCallback = $null,
        [int]$MaxConcurrency = 4,
        [int]$TimeoutSec = 45,
        [int]$MaxRetriesPerFile = 3,
        [int]$TotalFiles = 0,
        [int]$BaseCompletedFiles = 0,
        [long]$BaseCompletedBytes = 0L,
        [long]$TotalBytesAll = 0L,
        [System.Collections.Generic.HashSet[string]]$ActivePartPaths = $null,
        [scriptblock]$ProgressCallback = $null,
        [scriptblock]$CancelCheck = $null
    )

    if (-not $PendingItems -or $PendingItems.Count -eq 0) {
        return [pscustomobject]@{
            Success         = $true
            Cancelled       = $false
            DownloadedCount = 0
            CompletedBytes  = 0L
            Error           = ''
        }
    }

    Enable-AIOUupTls12
    [void](Initialize-AIOUupParallelDownloader)

    $concurrency = [Math]::Max(1, [Math]::Min(8, $MaxConcurrency))
    $maxAttempts = [Math]::Max(1, $MaxRetriesPerFile)
    $timeoutMs = [Math]::Max(10, $TimeoutSec) * 1000

    $queue = New-Object 'System.Collections.Generic.Queue[object]'
    foreach ($it in $PendingItems) {
        $queue.Enqueue([pscustomobject]@{
            FileName         = $it.FileName
            FileKey          = $it.FileKey
            FinalPath        = $it.FinalPath
            ExpectedSize     = [long]$it.ExpectedSize
            Sha1             = [string]$it.Sha1
            Sha256           = [string]$it.Sha256
            Entry            = $it.Entry
            Attempt          = 1
            RefreshedForFile = $false
            LastError        = ''
            RetryAfterUtc    = [datetime]::MinValue
        })
    }

    $activeSlots = New-Object 'System.Collections.Generic.List[object]'
    $batchDownloaded = 0
    $batchCompletedBytes = 0L
    $cancelled = $false
    $fatalError = ''
    $lastSpeedMBps = 0.0
    $swUi = [System.Diagnostics.Stopwatch]::StartNew()
    $lastUiMs = -500L

    $cancelAllSlots = {
        foreach ($sl in $activeSlots) {
            if ($null -ne $sl.Downloader) {
                try { $sl.Downloader.Cancel() } catch {}
            }
        }
    }

    try {
        while (($queue.Count -gt 0 -or $activeSlots.Count -gt 0) -and -not $cancelled -and [string]::IsNullOrEmpty($fatalError)) {
            $nowUiMs = $swUi.ElapsedMilliseconds
            if (($nowUiMs - $lastUiMs) -ge 125 -or $activeSlots.Count -eq 0) {
                if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
                    $cancelled = $true
                    & $cancelAllSlots
                    break
                }
            }

            # Fill available concurrency slots with ready items
            $nowUtc = [datetime]::UtcNow
            $checkedCount = 0
            $initialQueueCount = $queue.Count
            while ($activeSlots.Count -lt $concurrency -and $queue.Count -gt 0 -and $checkedCount -lt $initialQueueCount) {
                $work = $queue.Dequeue()
                $checkedCount++

                if ($work.RetryAfterUtc -gt $nowUtc) {
                    $queue.Enqueue($work)
                    continue
                }

                $curEntry = if ($UrlLookup.ContainsKey($work.FileKey)) { $UrlLookup[$work.FileKey] } else { $work.Entry }
                $curUrl = ([string](Get-AIOUupPropertyValue -Object $curEntry -Name 'DownloadUrl' -Default '')).Trim()
                $curExpEpoch = [long](Get-AIOUupPropertyValue -Object $curEntry -Name 'ExpireEpoch' -Default 0L)
                $needsProactiveRefresh = ([string]::IsNullOrWhiteSpace($curUrl) -or -not (Test-AIOUupHttpUrl -Url $curUrl))
                if (-not $needsProactiveRefresh -and $curExpEpoch -gt 0) {
                    $expUtc = ConvertFrom-AIOUupUnixEpoch -EpochValue $curExpEpoch
                    if ($null -ne $expUtc -and $expUtc -le [datetime]::UtcNow.AddSeconds(60)) {
                        $needsProactiveRefresh = $true
                    }
                }

                if ($needsProactiveRefresh -and -not [bool]$RefreshState['UrlsRefreshed'] -and $null -ne $RefreshUrlsCallback) {
                    try {
                        $curDoneProg = $BaseCompletedBytes + $batchCompletedBytes
                        [void](& $RefreshUrlsCallback $work.FileName ($BaseCompletedFiles + $batchDownloaded + 1) $curDoneProg)
                        $RefreshState['UrlsRefreshed'] = $true
                        $RefreshState['LastRefreshUtc'] = [datetime]::UtcNow
                        $curEntry = if ($UrlLookup.ContainsKey($work.FileKey)) { $UrlLookup[$work.FileKey] } else { $work.Entry }
                        $curUrl = ([string](Get-AIOUupPropertyValue -Object $curEntry -Name 'DownloadUrl' -Default '')).Trim()
                    } catch [System.OperationCanceledException] {
                        $cancelled = $true
                        & $cancelAllSlots
                        break
                    } catch {
                        Write-AIOUupLog -LogLevel WARN -Message "Proactive URL refresh failed: $($_.Exception.Message)"
                    }
                }

                if (-not (Test-AIOUupHttpUrl -Url $curUrl)) {
                    $fatalError = "Missing valid download URL for $($work.FileName)"
                    & $cancelAllSlots
                    break
                }

                $curExpected = [Math]::Max(0L, [long](Get-AIOUupPropertyValue -Object $curEntry -Name 'SizeBytes' -Default $work.ExpectedSize))
                $curSha1 = [string](Get-AIOUupPropertyValue -Object $curEntry -Name 'Sha1' -Default $work.Sha1)
                $curSha256 = [string](Get-AIOUupPropertyValue -Object $curEntry -Name 'Sha256' -Default $work.Sha256)
                $partPath = "$($work.FinalPath).part"
                if (Test-Path -LiteralPath $partPath -PathType Leaf) {
                    Remove-Item -LiteralPath $partPath -Force -ErrorAction SilentlyContinue
                }
                if ($null -ne $ActivePartPaths) { [void]$ActivePartPaths.Add($partPath) }

                $dlHandle = [AIOUupParallelDownloader]::Start(
                    $curUrl,
                    $partPath,
                    $curExpected,
                    1,
                    8388608L,
                    $timeoutMs,
                    262144,
                    $script:AIOUup_UserAgent
                )

                [void]$activeSlots.Add([pscustomobject]@{
                    Work         = $work
                    Downloader   = $dlHandle
                    PartPath     = $partPath
                    FinalPath    = $work.FinalPath
                    ExpectedSize = $curExpected
                    Sha1         = $curSha1
                    Sha256       = $curSha256
                    FileName     = $work.FileName
                })
            }

            if ($cancelled -or -not [string]::IsNullOrEmpty($fatalError)) { break }

            # Wait briefly only if no slot has already finished
            $anyCompleted = $false
            foreach ($sl in $activeSlots) {
                if ($sl.Downloader.IsCompleted) {
                    $anyCompleted = $true
                    break
                }
            }
            if (-not $anyCompleted) {
                if ($activeSlots.Count -gt 0) {
                    $waitSlice = if ($activeSlots.Count -gt 1) { 60 } else { 125 }
                    [void]$activeSlots[0].Downloader.Wait($waitSlice)
                } elseif ($queue.Count -gt 0) {
                    Start-Sleep -Milliseconds 125
                }
            }

            # Emit aggregate progress every ~125 ms
            $nowUiMs = $swUi.ElapsedMilliseconds
            if (($nowUiMs - $lastUiMs) -ge 125) {
                $lastUiMs = $nowUiMs
                if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
                    $cancelled = $true
                    & $cancelAllSlots
                    break
                }
                if ($null -ne $ProgressCallback -and $activeSlots.Count -gt 0) {
                    [long]$inFlightBytes = 0L
                    [double]$aggSpeed = 0.0
                    foreach ($sl in $activeSlots) {
                        $inFlightBytes += [long]$sl.Downloader.BytesDownloaded
                        $aggSpeed += [double]$sl.Downloader.SpeedMBps
                    }
                    if ($aggSpeed -gt 0.0) { $lastSpeedMBps = $aggSpeed }
                    $overallDone = $BaseCompletedBytes + $batchCompletedBytes + $inFlightBytes
                    $overallTotal = if ($TotalBytesAll -gt 0) { [Math]::Max($TotalBytesAll, $overallDone) } else { $overallDone }
                    $overallPct = if ($overallTotal -gt 0) { [Math]::Min(100.0, ($overallDone * 100.0) / [double]$overallTotal) } else { 0.0 }
                    $curIdx = [Math]::Min([Math]::Max(1, $TotalFiles), ($BaseCompletedFiles + $batchDownloaded + 1))
                    $curName = $activeSlots[0].FileName
                    $msg = Get-AIOUupText -Key 'descargaiso.uup_status_downloading_file' -FormatArgs @($curIdx, $TotalFiles, $curName, ($overallDone / 1MB), ($overallTotal / 1MB), $overallPct, $aggSpeed) -Fallback ("File $curIdx/$TotalFiles (${curName}): {0:F1} MB / {1:F1} MB ({2:F1}%) - {3:F2} MB/s" -f ($overallDone / 1MB), ($overallTotal / 1MB), $overallPct, $aggSpeed)
                    try {
                        & $ProgressCallback ([pscustomobject]@{
                            Phase            = 'Download'
                            CurrentFileIndex = $curIdx
                            TotalFiles       = $TotalFiles
                            CurrentFileName  = $curName
                            BytesDownloaded  = $overallDone
                            TotalBytes       = $overallTotal
                            Percent          = [Math]::Round($overallPct, 1)
                            SpeedMBps        = [Math]::Round($aggSpeed, 2)
                            Message          = $msg
                        })
                    } catch {}
                }
            }

            # Harvest any completed slots
            for ($idx = $activeSlots.Count - 1; $idx -ge 0; $idx--) {
                $slot = $activeSlots[$idx]
                if (-not $slot.Downloader.IsCompleted) { continue }

                $activeSlots.RemoveAt($idx)
                $dlSuccess = [bool]$slot.Downloader.Success
                $dlCancelled = [bool]$slot.Downloader.Cancelled
                $dlHttpStatus = [int]$slot.Downloader.HttpStatus
                $dlBytes = [long]$slot.Downloader.BytesDownloaded
                $dlSpeed = [double]$slot.Downloader.SpeedMBps
                $dlErr = [string]$slot.Downloader.Error
                try { $slot.Downloader.Dispose() } catch {}
                $slot.Downloader = $null
                $work = $slot.Work

                if ($dlSpeed -gt 0.0) { $lastSpeedMBps = $dlSpeed }

                if ($dlCancelled) {
                    if (Test-Path -LiteralPath $slot.PartPath -PathType Leaf) {
                        Remove-Item -LiteralPath $slot.PartPath -Force -ErrorAction SilentlyContinue
                    }
                    if ($null -ne $ActivePartPaths) { [void]$ActivePartPaths.Remove($slot.PartPath) }
                    $cancelled = $true
                    & $cancelAllSlots
                    break
                }

                if (-not $dlSuccess) {
                    if (Test-Path -LiteralPath $slot.PartPath -PathType Leaf) {
                        Remove-Item -LiteralPath $slot.PartPath -Force -ErrorAction SilentlyContinue
                    }
                    if ($null -ne $ActivePartPaths) { [void]$ActivePartPaths.Remove($slot.PartPath) }

                    if (($dlHttpStatus -eq 403 -or $dlHttpStatus -eq 410) -and -not $work.RefreshedForFile -and $null -ne $RefreshUrlsCallback) {
                        $work.RefreshedForFile = $true
                        $lastRefUtc = [datetime]$RefreshState['LastRefreshUtc']
                        if (([datetime]::UtcNow - $lastRefUtc).TotalSeconds -ge 10.0) {
                            Write-AIOUupLog -LogLevel WARN -Message "HTTP $dlHttpStatus on $($work.FileName); refreshing UUP CDN URLs..."
                            try {
                                $curDoneProg = $BaseCompletedBytes + $batchCompletedBytes
                                [void](& $RefreshUrlsCallback $work.FileName ($BaseCompletedFiles + $batchDownloaded + 1) $curDoneProg)
                                $RefreshState['UrlsRefreshed'] = $true
                                $RefreshState['LastRefreshUtc'] = [datetime]::UtcNow
                            } catch [System.OperationCanceledException] {
                                $cancelled = $true
                                & $cancelAllSlots
                                break
                            } catch {
                                $dlErr = $_.Exception.Message
                            }
                        }
                        $work.RetryAfterUtc = [datetime]::MinValue
                        $queue.Enqueue($work)
                        continue
                    }

                    if ($work.Attempt -lt $maxAttempts) {
                        $work.Attempt++
                        $work.LastError = $dlErr
                        $work.RetryAfterUtc = [datetime]::UtcNow.AddMilliseconds(1500 * ($work.Attempt - 1))
                        $queue.Enqueue($work)
                        continue
                    }

                    $fatalError = "Failed to download $($work.FileName): $dlErr"
                    & $cancelAllSlots
                    break
                }

                # Size verification
                if ($slot.ExpectedSize -gt 0 -and $dlBytes -ne $slot.ExpectedSize) {
                    if (Test-Path -LiteralPath $slot.PartPath -PathType Leaf) {
                        Remove-Item -LiteralPath $slot.PartPath -Force -ErrorAction SilentlyContinue
                    }
                    if ($null -ne $ActivePartPaths) { [void]$ActivePartPaths.Remove($slot.PartPath) }
                    $sizeErr = Get-AIOUupText -Key 'descargaiso.err_size_mismatch' -FormatArgs @($dlBytes, $slot.ExpectedSize) -Fallback "Size mismatch: $dlBytes vs $($slot.ExpectedSize)"
                    if ($work.Attempt -lt $maxAttempts) {
                        $work.Attempt++
                        $work.LastError = $sizeErr
                        $work.RetryAfterUtc = [datetime]::UtcNow.AddMilliseconds(1000)
                        $queue.Enqueue($work)
                        continue
                    }
                    $fatalError = "Failed to download $($work.FileName): $sizeErr"
                    & $cancelAllSlots
                    break
                }

                # Cryptographic hash verification before atomic rename
                $hasHash = (-not [string]::IsNullOrWhiteSpace($slot.Sha256) -or -not [string]::IsNullOrWhiteSpace($slot.Sha1))
                if ($hasHash) {
                    $hashRes = Test-AIOUupLocalFileHash -FilePath $slot.PartPath -Sha1 $slot.Sha1 -Sha256 $slot.Sha256 -CancelCheck $CancelCheck
                    if ($hashRes.Cancelled) {
                        if (Test-Path -LiteralPath $slot.PartPath -PathType Leaf) {
                            Remove-Item -LiteralPath $slot.PartPath -Force -ErrorAction SilentlyContinue
                        }
                        if ($null -ne $ActivePartPaths) { [void]$ActivePartPaths.Remove($slot.PartPath) }
                        $cancelled = $true
                        & $cancelAllSlots
                        break
                    }
                    if (-not $hashRes.Valid) {
                        if (Test-Path -LiteralPath $slot.PartPath -PathType Leaf) {
                            Remove-Item -LiteralPath $slot.PartPath -Force -ErrorAction SilentlyContinue
                        }
                        if ($null -ne $ActivePartPaths) { [void]$ActivePartPaths.Remove($slot.PartPath) }
                        if ($work.Attempt -lt $maxAttempts) {
                            $work.Attempt++
                            $work.LastError = $hashRes.Error
                            $work.RetryAfterUtc = [datetime]::UtcNow.AddMilliseconds(1000)
                            $queue.Enqueue($work)
                            continue
                        }
                        $fatalError = "Failed to download $($work.FileName): $($hashRes.Error)"
                        & $cancelAllSlots
                        break
                    }
                }

                # Atomic rename .part -> final
                if (Test-Path -LiteralPath $slot.FinalPath -PathType Leaf) {
                    Remove-Item -LiteralPath $slot.FinalPath -Force -ErrorAction Stop
                }
                Move-Item -LiteralPath $slot.PartPath -Destination $slot.FinalPath -Force -ErrorAction Stop
                if ($null -ne $ActivePartPaths) { [void]$ActivePartPaths.Remove($slot.PartPath) }

                $batchDownloaded++
                $batchCompletedBytes += [Math]::Max($slot.ExpectedSize, $dlBytes)

                if ($null -ne $ProgressCallback) {
                    [long]$inFlightBytes = 0L
                    [double]$aggSpeed = 0.0
                    foreach ($rem in $activeSlots) {
                        $inFlightBytes += [long]$rem.Downloader.BytesDownloaded
                        $aggSpeed += [double]$rem.Downloader.SpeedMBps
                    }
                    if ($aggSpeed -le 0.0) { $aggSpeed = $lastSpeedMBps }
                    $overallDone = $BaseCompletedBytes + $batchCompletedBytes + $inFlightBytes
                    $overallTotal = if ($TotalBytesAll -gt 0) { [Math]::Max($TotalBytesAll, $overallDone) } else { $overallDone }
                    $overallPct = if ($overallTotal -gt 0) { [Math]::Min(100.0, ($overallDone * 100.0) / [double]$overallTotal) } else { 0.0 }
                    $curIdx = [Math]::Min([Math]::Max(1, $TotalFiles), ($BaseCompletedFiles + $batchDownloaded))
                    $msg = Get-AIOUupText -Key 'descargaiso.uup_status_downloading_file' -FormatArgs @($curIdx, $TotalFiles, $slot.FileName, ($overallDone / 1MB), ($overallTotal / 1MB), $overallPct, $aggSpeed) -Fallback ("File $curIdx/$TotalFiles ($($slot.FileName)): {0:F1} MB / {1:F1} MB ({2:F1}%) - {3:F2} MB/s" -f ($overallDone / 1MB), ($overallTotal / 1MB), $overallPct, $aggSpeed)
                    try {
                        & $ProgressCallback ([pscustomobject]@{
                            Phase            = 'Download'
                            CurrentFileIndex = $curIdx
                            TotalFiles       = $TotalFiles
                            CurrentFileName  = $slot.FileName
                            BytesDownloaded  = $overallDone
                            TotalBytes       = $overallTotal
                            Percent          = [Math]::Round($overallPct, 1)
                            SpeedMBps        = [Math]::Round($aggSpeed, 2)
                            Message          = $msg
                        })
                    } catch {}
                }
            }
        }
    } finally {
        $swUi.Stop()
        foreach ($sl in $activeSlots) {
            if ($null -ne $sl.Downloader) {
                try { $sl.Downloader.Cancel() } catch {}
            }
        }
        foreach ($sl in $activeSlots) {
            if ($null -ne $sl.Downloader) {
                try { [void]$sl.Downloader.Wait(5000) } catch {}
                try { $sl.Downloader.Dispose() } catch {}
            }
            if (-not [string]::IsNullOrWhiteSpace($sl.PartPath) -and (Test-Path -LiteralPath $sl.PartPath -PathType Leaf)) {
                Remove-Item -LiteralPath $sl.PartPath -Force -ErrorAction SilentlyContinue
            }
            if ($null -ne $ActivePartPaths -and -not [string]::IsNullOrWhiteSpace($sl.PartPath)) {
                [void]$ActivePartPaths.Remove($sl.PartPath)
            }
        }
    }

    return [pscustomobject]@{
        Success         = (-not $cancelled -and [string]::IsNullOrEmpty($fatalError))
        Cancelled       = $cancelled
        DownloadedCount = $batchDownloaded
        CompletedBytes  = $batchCompletedBytes
        Error           = $fatalError
    }
}

function Invoke-AIOUupDownload {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$UpdateId,
        [Parameter(Mandatory = $true)][string]$Language,
        [Parameter(Mandatory = $true)][string[]]$Editions,
        [string]$DestinationDir = '',
        [object[]]$Files = @(),
        [string]$Title = '',
        [string]$Build = '',
        [string]$Version = '',
        [string]$Architecture = '',
        [string]$Channel = '',
        [string]$CacheDir = '',
        [switch]$ForceRedownload,
        [int]$TimeoutSec = 45,
        [int]$MaxRetriesPerFile = 3,
        [int]$Connections = 8,
        [long]$MinSegmentBytes = 8388608L,
        [int]$MaxParallelSmallFiles = 4,
        [scriptblock]$ProgressCallback = $null,
        [scriptblock]$CancelCheck = $null
    )

    $id = $UpdateId.Trim().ToLowerInvariant()
    if (-not (Test-AIOUupGuid -Value $id)) {
        return [pscustomobject]@{
            Success         = $false
            Cancelled       = $false
            BuildDir        = ''
            ManifestPath    = ''
            DownloadedCount = 0
            SkippedCount    = 0
            FailedCount     = 0
            TotalFiles      = 0
            TotalBytes      = 0L
            Files           = @()
            Error           = (Get-AIOUupText -Key 'descargaiso.uup_err_invalid_id' -FormatArgs @($UpdateId) -Fallback "Invalid UUP update identifier: $UpdateId")
        }
    }

    $buildDir = if (-not [string]::IsNullOrWhiteSpace($DestinationDir)) {
        [System.IO.Path]::GetFullPath($DestinationDir)
    } else {
        $folderName = Get-AIOUupBuildFolderName -UpdateId $id -Architecture $Architecture -Build $Build
        Join-Path -Path (Get-AIOUupDownloadsRootDir) -ChildPath $folderName
    }

    if (-not (Test-Path -LiteralPath $buildDir -PathType Container)) {
        New-Item -Path $buildDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    $manifestPath = Join-Path -Path $buildDir -ChildPath 'uup-manifest.json'
    $activePartPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $downloadedCount = 0
    $skippedCount = 0
    $failedCount = 0
    $cancelled = $false

    try {
        $fileList = @()
        $usedOfflineManifest = $false
        $reqLangClean = $Language.Trim().ToLowerInvariant()
        if ($reqLangClean -match '^([a-z]{2,3}-[a-z0-9-]+)\s+-') {
            $reqLangClean = $matches[1].ToLowerInvariant()
        }
        $reqEdClean = New-Object 'System.Collections.Generic.List[string]'
        foreach ($rawEd in $Editions) {
            if ([string]::IsNullOrWhiteSpace($rawEd)) { continue }
            foreach ($part in ($rawEd -split '[,;\s]+')) {
                $clean = $part.Trim().ToLowerInvariant()
                if (-not [string]::IsNullOrWhiteSpace($clean) -and $clean -match '^[a-z0-9_]+$') {
                    [void]$reqEdClean.Add($clean)
                }
            }
        }
        $reqEdUnique = @($reqEdClean.ToArray() | Sort-Object -Unique)

        if ($Files -and $Files.Count -gt 0) {
            foreach ($f in $Files) {
                $safeName = Get-AIOUupSafeFileName -FileName ([string](Get-AIOUupPropertyValue -Object $f -Name 'FileName' -Default ''))
                $url = ([string](Get-AIOUupPropertyValue -Object $f -Name 'DownloadUrl' -Default '')).Trim()
                if ([string]::IsNullOrWhiteSpace($safeName) -or -not (Test-AIOUupHttpUrl -Url $url)) {
                    throw (Get-AIOUupText -Key 'descargaiso.err_invalid_url' -FormatArgs @($url) -Fallback "Invalid manifest entry: $safeName / $url")
                }
                $destLocal = Join-Path -Path $buildDir -ChildPath $safeName
                if (-not (Test-AIOUupPathUnderRoot -CandidatePath $destLocal -RootDir $buildDir)) {
                    throw (Get-AIOUupText -Key 'descargaiso.err_invalid_filename' -FormatArgs @($safeName) -Fallback "Path escapes build dir: $safeName")
                }
                $fileList += [pscustomobject]@{
                    FileName    = $safeName
                    DownloadUrl = $url
                    SizeBytes   = [long](Get-AIOUupPropertyValue -Object $f -Name 'SizeBytes' -Default 0L)
                    SizeMB      = [Math]::Round(([long](Get-AIOUupPropertyValue -Object $f -Name 'SizeBytes' -Default 0L) / 1MB), 2)
                    Sha1        = [string](Get-AIOUupPropertyValue -Object $f -Name 'Sha1' -Default '')
                    Sha256      = [string](Get-AIOUupPropertyValue -Object $f -Name 'Sha256' -Default '')
                    ExpireUtc   = Get-AIOUupPropertyValue -Object $f -Name 'ExpireUtc' -Default $null
                    ExpireEpoch = [long](Get-AIOUupPropertyValue -Object $f -Name 'ExpireEpoch' -Default 0L)
                    Uuid        = [string](Get-AIOUupPropertyValue -Object $f -Name 'Uuid' -Default '')
                    EditionId   = [string](Get-AIOUupPropertyValue -Object $f -Name 'EditionId' -Default '')
                    LocalPath   = $destLocal
                }
            }
        } else {
            # Offline-first bypass: skip api.uupdump.net/get.php completely when local manifest is Complete and matches build/lang/editions/files
            if (-not $ForceRedownload -and (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
                try {
                    $localMan = Read-AIOUupLocalManifest -BuildDir $buildDir
                    if ($null -ne $localMan) {
                        $manComplete = [bool](Get-AIOUupPropertyValue -Object $localMan -Name 'Complete' -Default $false)
                        $manId = ([string](Get-AIOUupPropertyValue -Object $localMan -Name 'UpdateId' -Default '')).Trim().ToLowerInvariant()
                        $manLang = ([string](Get-AIOUupPropertyValue -Object $localMan -Name 'Language' -Default '')).Trim().ToLowerInvariant()
                        $rawManEds = Get-AIOUupPropertyValue -Object $localMan -Name 'Editions' -Default @()
                        $manEdSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
                        if ($null -ne $rawManEds) {
                            $manEdItems = if ($rawManEds -is [string]) { @($rawManEds) } else { @($rawManEds) }
                            foreach ($me in $manEdItems) {
                                $cleanMe = ([string]$me).Trim().ToLowerInvariant()
                                if (-not [string]::IsNullOrWhiteSpace($cleanMe)) { [void]$manEdSet.Add($cleanMe) }
                            }
                        }
                        $edsMatch = ($reqEdUnique.Count -gt 0)
                        foreach ($re in $reqEdUnique) {
                            if (-not $manEdSet.Contains($re)) { $edsMatch = $false; break }
                        }
                        $manFiles = @(Get-AIOUupPropertyValue -Object $localMan -Name 'Files' -Default @())

                        if ($manComplete -and $manId -eq $id -and $manLang -eq $reqLangClean -and $edsMatch -and $manFiles.Count -gt 0) {
                            $allPresent = $true
                            $offlineList = New-Object 'System.Collections.Generic.List[object]'
                            foreach ($mf in $manFiles) {
                                $safeName = Get-AIOUupSafeFileName -FileName ([string](Get-AIOUupPropertyValue -Object $mf -Name 'FileName' -Default ''))
                                if ([string]::IsNullOrWhiteSpace($safeName)) { $allPresent = $false; break }
                                $destLocal = Join-Path -Path $buildDir -ChildPath $safeName
                                if (-not (Test-AIOUupPathUnderRoot -CandidatePath $destLocal -RootDir $buildDir)) { $allPresent = $false; break }
                                if (-not (Test-Path -LiteralPath $destLocal -PathType Leaf)) { $allPresent = $false; break }
                                [long]$expBytes = [long](Get-AIOUupPropertyValue -Object $mf -Name 'SizeBytes' -Default 0L)
                                $diskLen = (Get-Item -LiteralPath $destLocal -ErrorAction Stop).Length
                                if ($diskLen -le 0 -or ($expBytes -gt 0 -and $diskLen -ne $expBytes)) { $allPresent = $false; break }
                                [long]$expEpoch = [long](Get-AIOUupPropertyValue -Object $mf -Name 'ExpireEpoch' -Default 0L)
                                [void]$offlineList.Add([pscustomobject]@{
                                    FileName    = $safeName
                                    DownloadUrl = [string](Get-AIOUupPropertyValue -Object $mf -Name 'DownloadUrl' -Default '')
                                    SizeBytes   = $expBytes
                                    SizeMB      = [Math]::Round(($expBytes / 1MB), 2)
                                    Sha1        = [string](Get-AIOUupPropertyValue -Object $mf -Name 'Sha1' -Default '')
                                    Sha256      = [string](Get-AIOUupPropertyValue -Object $mf -Name 'Sha256' -Default '')
                                    ExpireUtc   = if ($expEpoch -gt 0) { ConvertFrom-AIOUupUnixEpoch -EpochValue $expEpoch } else { $null }
                                    ExpireEpoch = $expEpoch
                                    Uuid        = [string](Get-AIOUupPropertyValue -Object $mf -Name 'Uuid' -Default '')
                                    EditionId   = [string](Get-AIOUupPropertyValue -Object $mf -Name 'EditionId' -Default '')
                                    LocalPath   = $destLocal
                                })
                            }
                            if ($allPresent -and $offlineList.Count -gt 0) {
                                $fileList = @($offlineList.ToArray())
                                $usedOfflineManifest = $true
                                Write-AIOUupLog -LogLevel INFO -Message "Offline-first bypass: using complete local uup-manifest.json ($($fileList.Count) files present); skipping get.php."
                            }
                        }
                    }
                } catch {
                    $usedOfflineManifest = $false
                }
            }

            if (-not $usedOfflineManifest) {
                if ($null -ne $ProgressCallback) {
                    $fetchMsg = Get-AIOUupText -Key 'descargaiso.uup_status_fetching_files' -FormatArgs @(($Editions -join ', ')) -Fallback "Resolving UUP file manifest ($($Editions -join ', '))..."
                    try {
                        & $ProgressCallback ([pscustomobject]@{
                            Phase            = 'FetchManifest'
                            CurrentFileIndex = 0
                            TotalFiles       = 0
                            CurrentFileName  = ''
                            BytesDownloaded  = 0L
                            TotalBytes       = 0L
                            Percent          = 0.0
                            SpeedMBps        = 0.0
                            Message          = $fetchMsg
                        })
                    } catch {}
                }
                $fileList = @(Get-AIOUupFileList -UpdateId $id -Language $Language -Editions $Editions -CacheDir $CacheDir -LocalBuildDir $buildDir -TimeoutSec $TimeoutSec -CancelCheck $CancelCheck)
            }
        }

        if ($fileList.Count -eq 0) {
            throw (Get-AIOUupText -Key 'descargaiso.uup_err_empty_filelist' -Fallback 'UUP dump API returned no downloadable files for this selection.')
        }

        # Persist manifest immediately only when not already reusing a complete offline manifest
        if (-not $usedOfflineManifest) {
            $manifestPath = Write-AIOUupLocalManifest -BuildDir $buildDir -UpdateId $id -Language $Language -Editions $Editions -Files $fileList -Title $Title -Build $Build -Version $Version -Architecture $Architecture -Channel $Channel -Complete $false
        }

        [long]$totalBytesAll = 0L
        foreach ($f in $fileList) { $totalBytesAll += [Math]::Max(0L, [long]$f.SizeBytes) }

        $urlLookup = @{}
        foreach ($f in $fileList) { $urlLookup[$f.FileName.ToLowerInvariant()] = $f }

        [long]$completedBytesAll = 0L
        $totalFiles = $fileList.Count
        $effectiveMinSeg = [Math]::Max(1048576L, $MinSegmentBytes)

        $refreshState = @{
            FileList       = $fileList
            UrlsRefreshed  = $false
            LastRefreshUtc = [datetime]::MinValue
        }

        $refreshUrlsCb = {
            param([string]$FileNameHint, [int]$FileIndexHint, [long]$DoneBytesHint)
            if ($null -ne $ProgressCallback) {
                $rMsg = Get-AIOUupText -Key 'descargaiso.uup_status_refreshing_urls' -Fallback 'Refreshing expired UUP dump CDN links...'
                try {
                    & $ProgressCallback ([pscustomobject]@{
                        Phase            = 'RefreshUrls'
                        CurrentFileIndex = $FileIndexHint
                        TotalFiles       = $totalFiles
                        CurrentFileName  = $FileNameHint
                        BytesDownloaded  = $DoneBytesHint
                        TotalBytes       = $totalBytesAll
                        Percent          = if ($totalBytesAll -gt 0) { [Math]::Round(($DoneBytesHint * 100.0) / [double]$totalBytesAll, 1) } else { 0.0 }
                        SpeedMBps        = 0.0
                        Message          = $rMsg
                    })
                } catch {}
            }
            $refreshed = @(Get-AIOUupFileList -UpdateId $id -Language $Language -Editions $Editions -CacheDir $CacheDir -LocalBuildDir $buildDir -ForceRefresh -TimeoutSec $TimeoutSec -CancelCheck $CancelCheck)
            foreach ($rf in $refreshed) { $urlLookup[$rf.FileName.ToLowerInvariant()] = $rf }
            $refreshState['FileList'] = $refreshed
            return $true
        }

        $smallPending = New-Object 'System.Collections.Generic.List[object]'
        $largePending = New-Object 'System.Collections.Generic.List[object]'

        # Pass 1: verify cached files and partition remaining downloads into small (<8 MB) and large (>=8 MB)
        for ($i = 0; $i -lt $totalFiles; $i++) {
            if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
                $cancelled = $true
                break
            }

            $entry = $fileList[$i]
            $fileKey = $entry.FileName.ToLowerInvariant()
            $finalPath = $entry.LocalPath
            [long]$expectedSize = [Math]::Max(0L, [long]$entry.SizeBytes)
            $hasHash = (-not [string]::IsNullOrWhiteSpace($entry.Sha256) -or -not [string]::IsNullOrWhiteSpace($entry.Sha1))

            if (-not $ForceRedownload -and (Test-Path -LiteralPath $finalPath -PathType Leaf)) {
                $existingLen = (Get-Item -LiteralPath $finalPath -ErrorAction Stop).Length
                $sizeOk = ($existingLen -gt 0 -and ($expectedSize -le 0 -or $existingLen -eq $expectedSize))
                if ($sizeOk) {
                    $hashOk = $true
                    if ($hasHash) {
                        if ($null -ne $ProgressCallback) {
                            $vMsg = Get-AIOUupText -Key 'descargaiso.uup_status_verifying_file' -FormatArgs @(($i + 1), $totalFiles, $entry.FileName) -Fallback "Verifying file $($i + 1)/${totalFiles}: $($entry.FileName)"
                            $vPct = if ($totalBytesAll -gt 0) { [Math]::Min(100.0, ($completedBytesAll * 100.0) / [double]$totalBytesAll) } else { (($i) * 100.0) / [Math]::Max(1, $totalFiles) }
                            try {
                                & $ProgressCallback ([pscustomobject]@{
                                    Phase            = 'Verify'
                                    CurrentFileIndex = ($i + 1)
                                    TotalFiles       = $totalFiles
                                    CurrentFileName  = $entry.FileName
                                    BytesDownloaded  = $completedBytesAll
                                    TotalBytes       = $totalBytesAll
                                    Percent          = [Math]::Round($vPct, 1)
                                    SpeedMBps        = 0.0
                                    Message          = $vMsg
                                })
                            } catch {}
                        }
                        $hv = Test-AIOUupLocalFileHash -FilePath $finalPath -Sha1 $entry.Sha1 -Sha256 $entry.Sha256 -CancelCheck $CancelCheck
                        if ($hv.Cancelled) {
                            $cancelled = $true
                            break
                        }
                        $hashOk = [bool]$hv.Valid
                    }
                    if ($hashOk) {
                        $skippedCount++
                        $completedBytesAll += [Math]::Max($expectedSize, $existingLen)
                        if ($null -ne $ProgressCallback) {
                            $skipPct = if ($totalBytesAll -gt 0) { [Math]::Min(100.0, ($completedBytesAll * 100.0) / [double]$totalBytesAll) } else { (($i + 1) * 100.0) / [Math]::Max(1, $totalFiles) }
                            $skipMsg = Get-AIOUupText -Key 'descargaiso.status_cache_reused' -Fallback 'Verified cached file found. Reusing without re-downloading.'
                            try {
                                & $ProgressCallback ([pscustomobject]@{
                                    Phase            = 'CacheHit'
                                    CurrentFileIndex = ($i + 1)
                                    TotalFiles       = $totalFiles
                                    CurrentFileName  = $entry.FileName
                                    BytesDownloaded  = $completedBytesAll
                                    TotalBytes       = $totalBytesAll
                                    Percent          = [Math]::Round($skipPct, 1)
                                    SpeedMBps        = 0.0
                                    Message          = "$($i + 1)/$totalFiles ($($entry.FileName)) - $skipMsg"
                                })
                            } catch {}
                        }
                        continue
                    }
                    Write-AIOUupLog -LogLevel WARN -Message "Cached UUP file failed verification; re-downloading: $($entry.FileName)"
                }
            }

            $pendingObj = [pscustomobject]@{
                FileName     = $entry.FileName
                FileKey      = $fileKey
                FinalPath    = $finalPath
                ExpectedSize = $expectedSize
                Sha1         = $entry.Sha1
                Sha256       = $entry.Sha256
                Entry        = $entry
            }
            if ($expectedSize -gt 0 -and $expectedSize -lt $effectiveMinSeg) {
                [void]$smallPending.Add($pendingObj)
            } else {
                [void]$largePending.Add($pendingObj)
            }
        }

        # Pass 2: download small/medium files (<8 MB) concurrently (up to 4 at once)
        if (-not $cancelled -and $smallPending.Count -gt 0) {
            $batchRes = Invoke-AIOUupSmallFileBatch `
                -PendingItems $smallPending.ToArray() `
                -UrlLookup $urlLookup `
                -RefreshState $refreshState `
                -RefreshUrlsCallback $refreshUrlsCb `
                -MaxConcurrency $MaxParallelSmallFiles `
                -TimeoutSec $TimeoutSec `
                -MaxRetriesPerFile $MaxRetriesPerFile `
                -TotalFiles $totalFiles `
                -BaseCompletedFiles ($skippedCount + $downloadedCount) `
                -BaseCompletedBytes $completedBytesAll `
                -TotalBytesAll $totalBytesAll `
                -ActivePartPaths $activePartPaths `
                -ProgressCallback $ProgressCallback `
                -CancelCheck $CancelCheck

            $downloadedCount += [int]$batchRes.DownloadedCount
            $completedBytesAll += [long]$batchRes.CompletedBytes
            if ($batchRes.Cancelled) {
                $cancelled = $true
            } elseif (-not $batchRes.Success) {
                $failedCount++
                throw $batchRes.Error
            }
        }

        # Pass 3: download large files (>=8 MB) sequentially with multi-connection HTTP Range segmentation
        if (-not $cancelled -and $largePending.Count -gt 0) {
            foreach ($item in $largePending) {
                if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
                    $cancelled = $true
                    break
                }

                $fileKey = $item.FileKey
                $finalPath = $item.FinalPath
                $partPath = "$finalPath.part"
                $entry = if ($urlLookup.ContainsKey($fileKey)) { $urlLookup[$fileKey] } else { $item.Entry }
                $hasHash = (-not [string]::IsNullOrWhiteSpace($entry.Sha256) -or -not [string]::IsNullOrWhiteSpace($entry.Sha1))
                $curIdx = [Math]::Min($totalFiles, ($skippedCount + $downloadedCount + 1))

                # Proactively refresh URLs once if already expired
                if (-not [bool]$refreshState['UrlsRefreshed'] -and $entry.ExpireEpoch -gt 0) {
                    $expUtc = ConvertFrom-AIOUupUnixEpoch -EpochValue $entry.ExpireEpoch
                    if ($null -ne $expUtc -and $expUtc -le [datetime]::UtcNow.AddSeconds(60)) {
                        try {
                            [void](& $refreshUrlsCb $entry.FileName $curIdx $completedBytesAll)
                            $refreshState['UrlsRefreshed'] = $true
                            $refreshState['LastRefreshUtc'] = [datetime]::UtcNow
                            $entry = if ($urlLookup.ContainsKey($fileKey)) { $urlLookup[$fileKey] } else { $entry }
                            Write-AIOUupLog -LogLevel INFO -Message 'Refreshed expired UUP CDN URLs proactively.'
                        } catch [System.OperationCanceledException] {
                            $cancelled = $true
                            break
                        } catch {
                            Write-AIOUupLog -LogLevel WARN -Message "Proactive URL refresh failed: $($_.Exception.Message)"
                        }
                    }
                }

                $fileSucceeded = $false
                $refreshedForThisFile = $false
                $lastFileErr = ''

                for ($attempt = 1; $attempt -le [Math]::Max(1, $MaxRetriesPerFile); $attempt++) {
                    if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
                        $cancelled = $true
                        break
                    }

                    if (Test-Path -LiteralPath $partPath -PathType Leaf) {
                        Remove-Item -LiteralPath $partPath -Force -ErrorAction SilentlyContinue
                    }
                    [void]$activePartPaths.Add($partPath)

                    $curEntry = if ($urlLookup.ContainsKey($fileKey)) { $urlLookup[$fileKey] } else { $entry }
                    $baseDone = $completedBytesAll
                    $curName = $curEntry.FileName
                    $curExpected = [Math]::Max(0L, [long]$curEntry.SizeBytes)

                    $dlRes = Invoke-AIOUupHttpFileStream -Url $curEntry.DownloadUrl -DestinationFile $partPath -ExpectedBytes $curExpected -TimeoutSec $TimeoutSec -Connections $Connections -MinSegmentBytes $effectiveMinSeg -CancelCheck $CancelCheck -OnChunkProgress {
                        param($fileBytes, $fileTotal, $speedMBps)
                        if ($null -ne $ProgressCallback) {
                            $overallDone = $baseDone + $fileBytes
                            $overallTotal = if ($totalBytesAll -gt 0) { [Math]::Max($totalBytesAll, $overallDone) } else { $fileTotal }
                            $overallPct = if ($overallTotal -gt 0) { [Math]::Min(100.0, ($overallDone * 100.0) / [double]$overallTotal) } else { 0.0 }
                            $msg = Get-AIOUupText -Key 'descargaiso.uup_status_downloading_file' -FormatArgs @($curIdx, $totalFiles, $curName, ($overallDone / 1MB), ($overallTotal / 1MB), $overallPct, $speedMBps) -Fallback ("File $curIdx/$totalFiles (${curName}): {0:F1} MB / {1:F1} MB ({2:F1}%) - {3:F2} MB/s" -f ($overallDone / 1MB), ($overallTotal / 1MB), $overallPct, $speedMBps)
                            try {
                                & $ProgressCallback ([pscustomobject]@{
                                    Phase            = 'Download'
                                    CurrentFileIndex = $curIdx
                                    TotalFiles       = $totalFiles
                                    CurrentFileName  = $curName
                                    BytesDownloaded  = $overallDone
                                    TotalBytes       = $overallTotal
                                    Percent          = [Math]::Round($overallPct, 1)
                                    SpeedMBps        = [Math]::Round($speedMBps, 2)
                                    Message          = $msg
                                })
                            } catch {}
                        }
                    }

                    if ($dlRes.Cancelled) {
                        $cancelled = $true
                        break
                    }

                    if (-not $dlRes.Success) {
                        $lastFileErr = $dlRes.Error
                        if (($dlRes.HttpStatus -eq 403 -or $dlRes.HttpStatus -eq 410) -and -not $refreshedForThisFile) {
                            $refreshedForThisFile = $true
                            Write-AIOUupLog -LogLevel WARN -Message "HTTP $($dlRes.HttpStatus) on $curName; refreshing UUP CDN URLs..."
                            try {
                                [void](& $refreshUrlsCb $curName $curIdx $completedBytesAll)
                                $refreshState['UrlsRefreshed'] = $true
                                $refreshState['LastRefreshUtc'] = [datetime]::UtcNow
                                if ($attempt -eq $MaxRetriesPerFile) { $attempt-- }
                                continue
                            } catch [System.OperationCanceledException] {
                                $cancelled = $true
                                break
                            } catch {
                                $lastFileErr = $_.Exception.Message
                            }
                        }

                        if ($attempt -lt $MaxRetriesPerFile) {
                            $backoffMs = 1500 * $attempt
                            if (Wait-AIOUupCancellableMs -Milliseconds $backoffMs -CancelCheck $CancelCheck) {
                                $cancelled = $true
                                break
                            }
                        }
                        continue
                    }

                    if ($curExpected -gt 0 -and $dlRes.BytesDownloaded -ne $curExpected) {
                        $lastFileErr = Get-AIOUupText -Key 'descargaiso.err_size_mismatch' -FormatArgs @($dlRes.BytesDownloaded, $curExpected) -Fallback "Size mismatch: $($dlRes.BytesDownloaded) vs $curExpected"
                        continue
                    }

                    if ($hasHash) {
                        $hashRes = Test-AIOUupLocalFileHash -FilePath $partPath -Sha1 $curEntry.Sha1 -Sha256 $curEntry.Sha256 -CancelCheck $CancelCheck
                        if ($hashRes.Cancelled) {
                            $cancelled = $true
                            break
                        }
                        if (-not $hashRes.Valid) {
                            $lastFileErr = $hashRes.Error
                            continue
                        }
                    }

                    if (Test-Path -LiteralPath $finalPath -PathType Leaf) {
                        Remove-Item -LiteralPath $finalPath -Force -ErrorAction Stop
                    }
                    Move-Item -LiteralPath $partPath -Destination $finalPath -Force -ErrorAction Stop
                    [void]$activePartPaths.Remove($partPath)
                    $downloadedCount++
                    $completedBytesAll += [Math]::Max($curExpected, $dlRes.BytesDownloaded)
                    $fileSucceeded = $true
                    break
                }

                if ($cancelled) { break }
                if (-not $fileSucceeded) {
                    $failedCount++
                    throw ("Failed to download $($item.FileName): $lastFileErr")
                }
            }
        }

        $fileList = @($refreshState['FileList'])

        if ($cancelled) {
            Write-AIOUupLog -LogLevel WARN -Message "UUP download cancelled by user."
            return [pscustomobject]@{
                Success         = $false
                Cancelled       = $true
                BuildDir        = $buildDir
                ManifestPath    = $manifestPath
                DownloadedCount = $downloadedCount
                SkippedCount    = $skippedCount
                FailedCount     = $failedCount
                TotalFiles      = $fileList.Count
                TotalBytes      = $totalBytesAll
                Files           = $fileList
                Error           = (Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')
            }
        }

        $manifestPath = Write-AIOUupLocalManifest -BuildDir $buildDir -UpdateId $id -Language $Language -Editions $Editions -Files $fileList -Title $Title -Build $Build -Version $Version -Architecture $Architecture -Channel $Channel -Complete $true
        Write-AIOUupLog -LogLevel INFO -Message "UUP download finished: $buildDir (Downloaded=$downloadedCount, Skipped=$skippedCount, Total=$($fileList.Count))"

        return [pscustomobject]@{
            Success         = $true
            Cancelled       = $false
            BuildDir        = $buildDir
            ManifestPath    = $manifestPath
            DownloadedCount = $downloadedCount
            SkippedCount    = $skippedCount
            FailedCount     = 0
            TotalFiles      = $fileList.Count
            TotalBytes      = $totalBytesAll
            Files           = $fileList
            Error           = ''
        }
    } catch [System.OperationCanceledException] {
        return [pscustomobject]@{
            Success         = $false
            Cancelled       = $true
            BuildDir        = $buildDir
            ManifestPath    = $manifestPath
            DownloadedCount = $downloadedCount
            SkippedCount    = $skippedCount
            FailedCount     = $failedCount
            TotalFiles      = 0
            TotalBytes      = 0L
            Files           = @()
            Error           = (Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')
        }
    } catch {
        Write-AIOUupLog -LogLevel ERROR -Message "UUP download failed: $($_.Exception.Message)"
        return [pscustomobject]@{
            Success         = $false
            Cancelled       = $false
            BuildDir        = $buildDir
            ManifestPath    = $manifestPath
            DownloadedCount = $downloadedCount
            SkippedCount    = $skippedCount
            FailedCount     = [Math]::Max(1, $failedCount)
            TotalFiles      = 0
            TotalBytes      = 0L
            Files           = @()
            Error           = $_.Exception.Message
        }
    } finally {
        foreach ($pp in @($activePartPaths)) {
            if (-not [string]::IsNullOrWhiteSpace($pp) -and (Test-Path -LiteralPath $pp -PathType Leaf)) {
                Remove-Item -LiteralPath $pp -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

function Invoke-AIOUupDownloadUpdatesOnly {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$UpdateId,
        [Parameter(Mandatory = $true)][string]$DestinationDir,
        [string]$Language = '',
        [string[]]$Editions = @(),
        [string]$LocalBuildDir = '',
        [string]$CacheDir = '',
        [int]$TimeoutSec = 45,
        [int]$MaxRetriesPerFile = 3,
        [int]$Connections = 8,
        [long]$MinSegmentBytes = 8388608L,
        [int]$MaxParallelSmallFiles = 4,
        [scriptblock]$ProgressCallback = $null,
        [scriptblock]$CancelCheck = $null
    )

    $id = $UpdateId.Trim().ToLowerInvariant()
    if (-not (Test-AIOUupGuid -Value $id)) {
        return [pscustomobject]@{
            Success         = $false
            Cancelled       = $false
            DestinationDir  = ''
            DownloadedCount = 0
            CopiedCount     = 0
            SkippedCount    = 0
            TotalFiles      = 0
            TotalBytes      = 0L
            Files           = @()
            Error           = (Get-AIOUupText -Key 'descargaiso.uup_err_invalid_id' -FormatArgs @($UpdateId) -Fallback "Invalid UUP update identifier: $UpdateId")
        }
    }

    if ([string]::IsNullOrWhiteSpace($DestinationDir)) {
        return [pscustomobject]@{
            Success         = $false
            Cancelled       = $false
            DestinationDir  = ''
            DownloadedCount = 0
            CopiedCount     = 0
            SkippedCount    = 0
            TotalFiles      = 0
            TotalBytes      = 0L
            Files           = @()
            Error           = (Get-AIOUupText -Key 'descargaiso.err_invalid_dest_folder' -FormatArgs @($DestinationDir) -Fallback 'Invalid destination folder.')
        }
    }

    $fullDestDir = [System.IO.Path]::GetFullPath($DestinationDir)
    if ($fullDestDir -match '^[A-Za-z]:\\?$') {
        return [pscustomobject]@{
            Success         = $false
            Cancelled       = $false
            DestinationDir  = $fullDestDir
            DownloadedCount = 0
            CopiedCount     = 0
            SkippedCount    = 0
            TotalFiles      = 0
            TotalBytes      = 0L
            Files           = @()
            Error           = (Get-AIOUupText -Key 'descargaiso.err_invalid_dest_folder' -FormatArgs @($fullDestDir) -Fallback "Invalid destination folder: $fullDestDir")
        }
    }

    if (-not (Test-Path -LiteralPath $fullDestDir -PathType Container)) {
        New-Item -Path $fullDestDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    $activePartPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $downloadedCount = 0
    $copiedCount = 0
    $skippedCount = 0
    $cancelled = $false

    try {
        $resolvedLocalDir = ''
        $localManifest = $null

        if (-not [string]::IsNullOrWhiteSpace($LocalBuildDir) -and (Test-Path -LiteralPath $LocalBuildDir -PathType Container)) {
            $resolvedLocalDir = [System.IO.Path]::GetFullPath($LocalBuildDir)
            try { $localManifest = Read-AIOUupLocalManifest -BuildDir $resolvedLocalDir } catch { $localManifest = $null }
        }

        if ($null -eq $localManifest) {
            $uupRoot = Get-AIOUupDownloadsRootDir
            if (Test-Path -LiteralPath $uupRoot -PathType Container) {
                $pattern = '^' + [regex]::Escape($id) + '(?:_|$)'
                $candDirs = @(Get-ChildItem -LiteralPath $uupRoot -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $pattern } | Sort-Object -Property LastWriteTimeUtc -Descending)
                foreach ($cd in $candDirs) {
                    try {
                        $cm = Read-AIOUupLocalManifest -BuildDir $cd.FullName
                        if ($null -ne $cm) {
                            $resolvedLocalDir = $cd.FullName
                            $localManifest = $cm
                            break
                        }
                    } catch {}
                }
            }
        }

        $effectiveLang = if (-not [string]::IsNullOrWhiteSpace($Language)) { $Language.Trim().ToLowerInvariant() } else { '' }
        if ($effectiveLang -match '^([a-z]{2,3}-[a-z0-9-]+)\s+-') {
            $effectiveLang = $matches[1].ToLowerInvariant()
        }
        $effectiveEditions = @()
        if ($Editions -and $Editions.Count -gt 0) {
            $effectiveEditions = @($Editions | ForEach-Object { ([string]$_).Trim().ToLowerInvariant() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)
        }

        $rawFiles = @()
        $usedLocalManifest = $false
        if ($null -ne $localManifest) {
            $manComplete = [bool](Get-AIOUupPropertyValue -Object $localManifest -Name 'Complete' -Default $false)
            $manFiles = @()
            $rawManFiles = Get-AIOUupPropertyValue -Object $localManifest -Name 'Files' -Default @()
            if ($null -ne $rawManFiles) {
                $manFiles = @($rawManFiles)
            }
            if ($manComplete -and $manFiles.Count -gt 0) {
                $rawFiles = $manFiles
                $usedLocalManifest = $true
                if ([string]::IsNullOrWhiteSpace($effectiveLang)) {
                    $effectiveLang = ([string](Get-AIOUupPropertyValue -Object $localManifest -Name 'Language' -Default '')).Trim().ToLowerInvariant()
                }
                if ($effectiveEditions.Count -eq 0) {
                    $rawManEds = Get-AIOUupPropertyValue -Object $localManifest -Name 'Editions' -Default @()
                    if ($null -ne $rawManEds) {
                        if ($rawManEds -is [string]) {
                            $effectiveEditions = @($rawManEds.Trim().ToLowerInvariant())
                        } else {
                            $effectiveEditions = @($rawManEds | ForEach-Object { ([string]$_).Trim().ToLowerInvariant() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                        }
                    }
                }
            }
        }

        if (-not $usedLocalManifest) {
            if ([string]::IsNullOrWhiteSpace($effectiveLang)) {
                $langs = @(Get-AIOUupLanguages -UpdateId $id -CacheDir $CacheDir -TimeoutSec ([Math]::Min(35, $TimeoutSec)) -CancelCheck $CancelCheck)
                $langCodes = @($langs | ForEach-Object { ([string]$_.Code).Trim().ToLowerInvariant() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                if ($langCodes -contains 'es-mx') { $effectiveLang = 'es-mx' }
                elseif ($langCodes -contains 'es-es') { $effectiveLang = 'es-es' }
                elseif ($langCodes -contains 'en-us') { $effectiveLang = 'en-us' }
                elseif ($langCodes.Count -gt 0) { $effectiveLang = $langCodes[0] }
                else { $effectiveLang = 'en-us' }
            }
            if ($effectiveEditions.Count -eq 0) {
                $eds = @(Get-AIOUupEditions -UpdateId $id -Language $effectiveLang -CacheDir $CacheDir -TimeoutSec ([Math]::Min(35, $TimeoutSec)) -CancelCheck $CancelCheck)
                if ($eds.Count -gt 0) {
                    $effectiveEditions = @(([string]$eds[0].EditionId).Trim().ToLowerInvariant())
                } else {
                    $effectiveEditions = @('professional')
                }
            }

            if ($null -ne $ProgressCallback) {
                $fetchMsg = Get-AIOUupText -Key 'descargaiso.uup_status_fetching_files' -FormatArgs @(($effectiveEditions -join ', ')) -Fallback "Resolving UUP file manifest ($($effectiveEditions -join ', '))..."
                try {
                    & $ProgressCallback ([pscustomobject]@{
                        Phase            = 'FetchManifest'
                        CurrentFileIndex = 0
                        TotalFiles       = 0
                        CurrentFileName  = ''
                        BytesDownloaded  = 0L
                        TotalBytes       = 0L
                        Percent          = 0.0
                        SpeedMBps        = 0.0
                        Message          = $fetchMsg
                    })
                } catch {}
            }
            $rawFiles = @(Get-AIOUupFileList -UpdateId $id -Language $effectiveLang -Editions $effectiveEditions -CacheDir $CacheDir -TimeoutSec $TimeoutSec -CancelCheck $CancelCheck)
        }

        $updateFiles = @(Select-AIOUupUpdateFiles -Files $rawFiles)
        if ($updateFiles.Count -eq 0) {
            return [pscustomobject]@{
                Success         = $true
                Cancelled       = $false
                DestinationDir  = $fullDestDir
                DownloadedCount = 0
                CopiedCount     = 0
                SkippedCount    = 0
                TotalFiles      = 0
                TotalBytes      = 0L
                Files           = @()
                Error           = ''
            }
        }

        [long]$totalBytesAll = 0L
        foreach ($uf in $updateFiles) {
            $totalBytesAll += [Math]::Max(0L, [long](Get-AIOUupPropertyValue -Object $uf -Name 'SizeBytes' -Default 0L))
        }

        $urlLookup = @{}
        foreach ($uf in $updateFiles) {
            $ufName = [string](Get-AIOUupPropertyValue -Object $uf -Name 'FileName' -Default '')
            if (-not [string]::IsNullOrWhiteSpace($ufName)) {
                $urlLookup[$ufName.ToLowerInvariant()] = $uf
            }
        }

        [long]$completedBytesAll = 0L
        $totalFiles = $updateFiles.Count
        $effectiveMinSeg = [Math]::Max(1048576L, $MinSegmentBytes)

        $refreshState = @{
            UrlsRefreshed  = $false
            LastRefreshUtc = [datetime]::MinValue
        }

        $refreshUrlsCb = {
            param([string]$FileNameHint, [int]$FileIndexHint, [long]$DoneBytesHint)
            $rLang = if (-not [string]::IsNullOrWhiteSpace($effectiveLang)) { $effectiveLang } else { 'en-us' }
            $rEds = if ($effectiveEditions.Count -gt 0) { $effectiveEditions } else { @('professional') }
            if ($null -ne $ProgressCallback) {
                $rMsg = Get-AIOUupText -Key 'descargaiso.uup_status_refreshing_urls' -Fallback 'Refreshing expired UUP dump CDN links...'
                try {
                    & $ProgressCallback ([pscustomobject]@{
                        Phase            = 'RefreshUrls'
                        CurrentFileIndex = $FileIndexHint
                        TotalFiles       = $totalFiles
                        CurrentFileName  = $FileNameHint
                        BytesDownloaded  = $DoneBytesHint
                        TotalBytes       = $totalBytesAll
                        Percent          = if ($totalBytesAll -gt 0) { [Math]::Round(($DoneBytesHint * 100.0) / [double]$totalBytesAll, 1) } else { 0.0 }
                        SpeedMBps        = 0.0
                        Message          = $rMsg
                    })
                } catch {}
            }
            $refreshed = @(Select-AIOUupUpdateFiles -Files (Get-AIOUupFileList -UpdateId $id -Language $rLang -Editions $rEds -CacheDir $CacheDir -ForceRefresh -TimeoutSec $TimeoutSec -CancelCheck $CancelCheck))
            foreach ($rf in $refreshed) {
                $rfName = [string](Get-AIOUupPropertyValue -Object $rf -Name 'FileName' -Default '')
                if (-not [string]::IsNullOrWhiteSpace($rfName)) {
                    $urlLookup[$rfName.ToLowerInvariant()] = $rf
                }
            }
            return $true
        }

        $smallPending = New-Object 'System.Collections.Generic.List[object]'
        $largePending = New-Object 'System.Collections.Generic.List[object]'

        # Pass 1: handle existing verified files and local UUP cache copies; queue remaining CDN downloads
        for ($i = 0; $i -lt $totalFiles; $i++) {
            if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
                $cancelled = $true
                break
            }

            $entry = $updateFiles[$i]
            $rawName = [string](Get-AIOUupPropertyValue -Object $entry -Name 'FileName' -Default '')
            $safeName = Get-AIOUupSafeFileName -FileName $rawName
            if ([string]::IsNullOrWhiteSpace($safeName)) {
                throw (Get-AIOUupText -Key 'descargaiso.err_invalid_filename' -FormatArgs @($rawName) -Fallback "Invalid update filename: $rawName")
            }
            $finalPath = Join-Path -Path $fullDestDir -ChildPath $safeName
            if (-not (Test-AIOUupPathUnderRoot -CandidatePath $finalPath -RootDir $fullDestDir)) {
                throw (Get-AIOUupText -Key 'descargaiso.err_invalid_filename' -FormatArgs @($safeName) -Fallback "Path escapes destination dir: $safeName")
            }

            $fileKey = $safeName.ToLowerInvariant()
            $partPath = "$finalPath.part"
            [long]$expectedSize = [Math]::Max(0L, [long](Get-AIOUupPropertyValue -Object $entry -Name 'SizeBytes' -Default 0L))
            $sha1 = [string](Get-AIOUupPropertyValue -Object $entry -Name 'Sha1' -Default '')
            $sha256 = [string](Get-AIOUupPropertyValue -Object $entry -Name 'Sha256' -Default '')
            $hasHash = (-not [string]::IsNullOrWhiteSpace($sha256) -or -not [string]::IsNullOrWhiteSpace($sha1))

            # 1. Skip if already present and verified in destination folder
            if (Test-Path -LiteralPath $finalPath -PathType Leaf) {
                $existingLen = (Get-Item -LiteralPath $finalPath -ErrorAction Stop).Length
                $sizeOk = ($existingLen -gt 0 -and ($expectedSize -le 0 -or $existingLen -eq $expectedSize))
                if ($sizeOk) {
                    $hashOk = $true
                    if ($hasHash) {
                        $hv = Test-AIOUupLocalFileHash -FilePath $finalPath -Sha1 $sha1 -Sha256 $sha256 -CancelCheck $CancelCheck
                        if ($hv.Cancelled) { $cancelled = $true; break }
                        $hashOk = [bool]$hv.Valid
                    }
                    if ($hashOk) {
                        $skippedCount++
                        $completedBytesAll += [Math]::Max($expectedSize, $existingLen)
                        if ($null -ne $ProgressCallback) {
                            $skipPct = if ($totalBytesAll -gt 0) { [Math]::Min(100.0, ($completedBytesAll * 100.0) / [double]$totalBytesAll) } else { (($i + 1) * 100.0) / [Math]::Max(1, $totalFiles) }
                            $skipMsg = Get-AIOUupText -Key 'descargaiso.status_cache_reused' -Fallback 'Verified cached file found. Reusing without re-downloading.'
                            try {
                                & $ProgressCallback ([pscustomobject]@{
                                    Phase            = 'CacheHit'
                                    CurrentFileIndex = ($i + 1)
                                    TotalFiles       = $totalFiles
                                    CurrentFileName  = $safeName
                                    BytesDownloaded  = $completedBytesAll
                                    TotalBytes       = $totalBytesAll
                                    Percent          = [Math]::Round($skipPct, 1)
                                    SpeedMBps        = 0.0
                                    Message          = "$($i + 1)/$totalFiles ($safeName) - $skipMsg"
                                })
                            } catch {}
                        }
                        continue
                    }
                }
            }

            # 2. Fast-path: copy from verified local UUP build cache when available
            if (-not [string]::IsNullOrWhiteSpace($resolvedLocalDir)) {
                $cachedSrc = Join-Path -Path $resolvedLocalDir -ChildPath $safeName
                if (Test-Path -LiteralPath $cachedSrc -PathType Leaf) {
                    $cachedLen = (Get-Item -LiteralPath $cachedSrc -ErrorAction Stop).Length
                    $cacheSizeOk = ($cachedLen -gt 0 -and ($expectedSize -le 0 -or $cachedLen -eq $expectedSize))
                    if ($cacheSizeOk) {
                        $cacheHashOk = $true
                        if ($hasHash) {
                            $chv = Test-AIOUupLocalFileHash -FilePath $cachedSrc -Sha1 $sha1 -Sha256 $sha256 -CancelCheck $CancelCheck
                            if ($chv.Cancelled) { $cancelled = $true; break }
                            $cacheHashOk = [bool]$chv.Valid
                        }
                        if ($cacheHashOk) {
                            if ($null -ne $ProgressCallback) {
                                $cpPct = if ($totalBytesAll -gt 0) { [Math]::Min(100.0, ($completedBytesAll * 100.0) / [double]$totalBytesAll) } else { ($i * 100.0) / [Math]::Max(1, $totalFiles) }
                                $cpMsg = Get-AIOUupText -Key 'descargaiso.uup_status_copying_cached_update' -FormatArgs @(($i + 1), $totalFiles, $safeName) -Fallback "Copying update from local cache ($($i + 1)/$totalFiles): $safeName"
                                try {
                                    & $ProgressCallback ([pscustomobject]@{
                                        Phase            = 'CopyCachedUpdate'
                                        CurrentFileIndex = ($i + 1)
                                        TotalFiles       = $totalFiles
                                        CurrentFileName  = $safeName
                                        BytesDownloaded  = $completedBytesAll
                                        TotalBytes       = $totalBytesAll
                                        Percent          = [Math]::Round($cpPct, 1)
                                        SpeedMBps        = 0.0
                                        Message          = $cpMsg
                                    })
                                } catch {}
                            }
                            if (Test-Path -LiteralPath $partPath -PathType Leaf) {
                                Remove-Item -LiteralPath $partPath -Force -ErrorAction SilentlyContinue
                            }
                            [void]$activePartPaths.Add($partPath)
                            Copy-Item -LiteralPath $cachedSrc -Destination $partPath -Force -ErrorAction Stop
                            if (Test-Path -LiteralPath $finalPath -PathType Leaf) {
                                Remove-Item -LiteralPath $finalPath -Force -ErrorAction Stop
                            }
                            Move-Item -LiteralPath $partPath -Destination $finalPath -Force -ErrorAction Stop
                            [void]$activePartPaths.Remove($partPath)
                            $copiedCount++
                            $completedBytesAll += [Math]::Max($expectedSize, $cachedLen)
                            continue
                        }
                    }
                }
            }

            $pendingObj = [pscustomobject]@{
                FileName     = $safeName
                FileKey      = $fileKey
                FinalPath    = $finalPath
                ExpectedSize = $expectedSize
                Sha1         = $sha1
                Sha256       = $sha256
                Entry        = $entry
            }
            if ($expectedSize -gt 0 -and $expectedSize -lt $effectiveMinSeg) {
                [void]$smallPending.Add($pendingObj)
            } else {
                [void]$largePending.Add($pendingObj)
            }
        }

        # Pass 2: download small/medium update files (<8 MB) concurrently (up to 4 at once)
        if (-not $cancelled -and $smallPending.Count -gt 0) {
            $batchRes = Invoke-AIOUupSmallFileBatch `
                -PendingItems $smallPending.ToArray() `
                -UrlLookup $urlLookup `
                -RefreshState $refreshState `
                -RefreshUrlsCallback $refreshUrlsCb `
                -MaxConcurrency $MaxParallelSmallFiles `
                -TimeoutSec $TimeoutSec `
                -MaxRetriesPerFile $MaxRetriesPerFile `
                -TotalFiles $totalFiles `
                -BaseCompletedFiles ($skippedCount + $copiedCount + $downloadedCount) `
                -BaseCompletedBytes $completedBytesAll `
                -TotalBytesAll $totalBytesAll `
                -ActivePartPaths $activePartPaths `
                -ProgressCallback $ProgressCallback `
                -CancelCheck $CancelCheck

            $downloadedCount += [int]$batchRes.DownloadedCount
            $completedBytesAll += [long]$batchRes.CompletedBytes
            if ($batchRes.Cancelled) {
                $cancelled = $true
            } elseif (-not $batchRes.Success) {
                throw $batchRes.Error
            }
        }

        # Pass 3: download large update files (>=8 MB) sequentially with multi-connection HTTP Range segmentation
        if (-not $cancelled -and $largePending.Count -gt 0) {
            foreach ($item in $largePending) {
                if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
                    $cancelled = $true
                    break
                }

                $safeName = $item.FileName
                $fileKey = $item.FileKey
                $finalPath = $item.FinalPath
                $partPath = "$finalPath.part"
                $curIdx = [Math]::Min($totalFiles, ($skippedCount + $copiedCount + $downloadedCount + 1))

                $curEntry = if ($urlLookup.ContainsKey($fileKey)) { $urlLookup[$fileKey] } else { $item.Entry }
                $curUrl = ([string](Get-AIOUupPropertyValue -Object $curEntry -Name 'DownloadUrl' -Default '')).Trim()
                $curExpEpoch = [long](Get-AIOUupPropertyValue -Object $curEntry -Name 'ExpireEpoch' -Default 0L)
                $needsRefresh = ([string]::IsNullOrWhiteSpace($curUrl) -or -not (Test-AIOUupHttpUrl -Url $curUrl))
                if (-not $needsRefresh -and $curExpEpoch -gt 0) {
                    $expUtc = ConvertFrom-AIOUupUnixEpoch -EpochValue $curExpEpoch
                    if ($null -ne $expUtc -and $expUtc -le [datetime]::UtcNow.AddSeconds(60)) {
                        $needsRefresh = $true
                    }
                }

                if ($needsRefresh -and -not [bool]$refreshState['UrlsRefreshed']) {
                    $refreshState['UrlsRefreshed'] = $true
                    $refreshState['LastRefreshUtc'] = [datetime]::UtcNow
                    [void](& $refreshUrlsCb $safeName $curIdx $completedBytesAll)
                }

                $fileSucceeded = $false
                $refreshedForThisFile = $false
                $lastFileErr = ''
                for ($attempt = 1; $attempt -le [Math]::Max(1, $MaxRetriesPerFile); $attempt++) {
                    if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
                        $cancelled = $true
                        break
                    }
                    if (Test-Path -LiteralPath $partPath -PathType Leaf) {
                        Remove-Item -LiteralPath $partPath -Force -ErrorAction SilentlyContinue
                    }
                    [void]$activePartPaths.Add($partPath)

                    $curEntry = if ($urlLookup.ContainsKey($fileKey)) { $urlLookup[$fileKey] } else { $item.Entry }
                    $curUrl = ([string](Get-AIOUupPropertyValue -Object $curEntry -Name 'DownloadUrl' -Default '')).Trim()
                    $curExpected = [Math]::Max(0L, [long](Get-AIOUupPropertyValue -Object $curEntry -Name 'SizeBytes' -Default 0L))
                    $curSha1 = [string](Get-AIOUupPropertyValue -Object $curEntry -Name 'Sha1' -Default '')
                    $curSha256 = [string](Get-AIOUupPropertyValue -Object $curEntry -Name 'Sha256' -Default '')
                    $curHasHash = (-not [string]::IsNullOrWhiteSpace($curSha256) -or -not [string]::IsNullOrWhiteSpace($curSha1))
                    $baseDone = $completedBytesAll

                    if (-not (Test-AIOUupHttpUrl -Url $curUrl)) {
                        $lastFileErr = "Missing valid download URL for $safeName"
                        break
                    }

                    $dlRes = Invoke-AIOUupHttpFileStream -Url $curUrl -DestinationFile $partPath -ExpectedBytes $curExpected -TimeoutSec $TimeoutSec -Connections $Connections -MinSegmentBytes $effectiveMinSeg -CancelCheck $CancelCheck -OnChunkProgress {
                        param($fileBytes, $fileTotal, $speedMBps)
                        if ($null -ne $ProgressCallback) {
                            $overallDone = $baseDone + $fileBytes
                            $overallTotal = if ($totalBytesAll -gt 0) { [Math]::Max($totalBytesAll, $overallDone) } else { $fileTotal }
                            $overallPct = if ($overallTotal -gt 0) { [Math]::Min(100.0, ($overallDone * 100.0) / [double]$overallTotal) } else { 0.0 }
                            $msg = Get-AIOUupText -Key 'descargaiso.uup_status_downloading_file' -FormatArgs @($curIdx, $totalFiles, $safeName, ($overallDone / 1MB), ($overallTotal / 1MB), $overallPct, $speedMBps) -Fallback ("File $curIdx/$totalFiles (${safeName}): {0:F1} MB / {1:F1} MB ({2:F1}%) - {3:F2} MB/s" -f ($overallDone / 1MB), ($overallTotal / 1MB), $overallPct, $speedMBps)
                            try {
                                & $ProgressCallback ([pscustomobject]@{
                                    Phase            = 'Download'
                                    CurrentFileIndex = $curIdx
                                    TotalFiles       = $totalFiles
                                    CurrentFileName  = $safeName
                                    BytesDownloaded  = $overallDone
                                    TotalBytes       = $overallTotal
                                    Percent          = [Math]::Round($overallPct, 1)
                                    SpeedMBps        = [Math]::Round($speedMBps, 2)
                                    Message          = $msg
                                })
                            } catch {}
                        }
                    }

                    if ($dlRes.Cancelled) { $cancelled = $true; break }
                    if (-not $dlRes.Success) {
                        $lastFileErr = $dlRes.Error
                        if (($dlRes.HttpStatus -eq 403 -or $dlRes.HttpStatus -eq 410) -and -not $refreshedForThisFile) {
                            $refreshedForThisFile = $true
                            try {
                                [void](& $refreshUrlsCb $safeName $curIdx $completedBytesAll)
                                $refreshState['UrlsRefreshed'] = $true
                                $refreshState['LastRefreshUtc'] = [datetime]::UtcNow
                                if ($attempt -eq $MaxRetriesPerFile) { $attempt-- }
                                continue
                            } catch [System.OperationCanceledException] {
                                $cancelled = $true
                                break
                            } catch {
                                $lastFileErr = $_.Exception.Message
                            }
                        }
                        if ($attempt -lt $MaxRetriesPerFile) {
                            if (Wait-AIOUupCancellableMs -Milliseconds (1500 * $attempt) -CancelCheck $CancelCheck) {
                                $cancelled = $true
                                break
                            }
                        }
                        continue
                    }

                    if ($curExpected -gt 0 -and $dlRes.BytesDownloaded -ne $curExpected) {
                        $lastFileErr = Get-AIOUupText -Key 'descargaiso.err_size_mismatch' -FormatArgs @($dlRes.BytesDownloaded, $curExpected) -Fallback "Size mismatch: $($dlRes.BytesDownloaded) vs $curExpected"
                        continue
                    }

                    if ($curHasHash) {
                        $hashRes = Test-AIOUupLocalFileHash -FilePath $partPath -Sha1 $curSha1 -Sha256 $curSha256 -CancelCheck $CancelCheck
                        if ($hashRes.Cancelled) { $cancelled = $true; break }
                        if (-not $hashRes.Valid) {
                            $lastFileErr = $hashRes.Error
                            continue
                        }
                    }

                    if (Test-Path -LiteralPath $finalPath -PathType Leaf) {
                        Remove-Item -LiteralPath $finalPath -Force -ErrorAction Stop
                    }
                    Move-Item -LiteralPath $partPath -Destination $finalPath -Force -ErrorAction Stop
                    [void]$activePartPaths.Remove($partPath)
                    $downloadedCount++
                    $completedBytesAll += [Math]::Max($curExpected, $dlRes.BytesDownloaded)
                    $fileSucceeded = $true
                    break
                }

                if ($cancelled) { break }
                if (-not $fileSucceeded) {
                    throw ("Failed to download update ${safeName}: $lastFileErr")
                }
            }
        }

        if ($cancelled) {
            Write-AIOUupLog -LogLevel WARN -Message 'UUP updates-only download cancelled by user.'
            return [pscustomobject]@{
                Success         = $false
                Cancelled       = $true
                DestinationDir  = $fullDestDir
                DownloadedCount = $downloadedCount
                CopiedCount     = $copiedCount
                SkippedCount    = $skippedCount
                TotalFiles      = $updateFiles.Count
                TotalBytes      = $totalBytesAll
                Files           = $updateFiles
                Error           = (Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')
            }
        }

        Write-AIOUupLog -LogLevel INFO -Message "UUP updates-only finished: $fullDestDir (Downloaded=$downloadedCount, Copied=$copiedCount, Skipped=$skippedCount, Total=$($updateFiles.Count))"
        return [pscustomobject]@{
            Success         = $true
            Cancelled       = $false
            DestinationDir  = $fullDestDir
            DownloadedCount = $downloadedCount
            CopiedCount     = $copiedCount
            SkippedCount    = $skippedCount
            TotalFiles      = $updateFiles.Count
            TotalBytes      = $totalBytesAll
            Files           = $updateFiles
            Error           = ''
        }
    } catch [System.OperationCanceledException] {
        return [pscustomobject]@{
            Success         = $false
            Cancelled       = $true
            DestinationDir  = $fullDestDir
            DownloadedCount = $downloadedCount
            CopiedCount     = $copiedCount
            SkippedCount    = $skippedCount
            TotalFiles      = 0
            TotalBytes      = 0L
            Files           = @()
            Error           = (Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')
        }
    } catch {
        Write-AIOUupLog -LogLevel ERROR -Message "UUP updates-only download failed: $($_.Exception.Message)"
        return [pscustomobject]@{
            Success         = $false
            Cancelled       = $false
            DestinationDir  = $fullDestDir
            DownloadedCount = $downloadedCount
            CopiedCount     = $copiedCount
            SkippedCount    = $skippedCount
            TotalFiles      = 0
            TotalBytes      = 0L
            Files           = @()
            Error           = $_.Exception.Message
        }
    } finally {
        foreach ($pp in @($activePartPaths)) {
            if (-not [string]::IsNullOrWhiteSpace($pp) -and (Test-Path -LiteralPath $pp -PathType Leaf)) {
                Remove-Item -LiteralPath $pp -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

function Invoke-AIOUupDownloadLanguagePacks {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$UpdateId,
        [Parameter(Mandatory = $true)][string]$DestinationDir,
        [string[]]$Languages = @(),
        [string[]]$Editions = @(),
        [string]$LocalBuildDir = '',
        [string]$CacheDir = '',
        [int]$TimeoutSec = 45,
        [int]$MaxRetriesPerFile = 3,
        [int]$Connections = 8,
        [long]$MinSegmentBytes = 8388608L,
        [int]$MaxParallelSmallFiles = 4,
        [scriptblock]$ProgressCallback = $null,
        [scriptblock]$CancelCheck = $null
    )

    $id = $UpdateId.Trim().ToLowerInvariant()
    if (-not (Test-AIOUupGuid -Value $id)) {
        return [pscustomobject]@{
            Success         = $false
            Cancelled       = $false
            DestinationDir  = ''
            Languages       = @()
            DownloadedCount = 0
            CopiedCount     = 0
            SkippedCount    = 0
            TotalFiles      = 0
            TotalBytes      = 0L
            Files           = @()
            Error           = (Get-AIOUupText -Key 'descargaiso.uup_err_invalid_id' -FormatArgs @($UpdateId) -Fallback "Invalid UUP update identifier: $UpdateId")
        }
    }

    if ([string]::IsNullOrWhiteSpace($DestinationDir)) {
        return [pscustomobject]@{
            Success         = $false
            Cancelled       = $false
            DestinationDir  = ''
            Languages       = @()
            DownloadedCount = 0
            CopiedCount     = 0
            SkippedCount    = 0
            TotalFiles      = 0
            TotalBytes      = 0L
            Files           = @()
            Error           = (Get-AIOUupText -Key 'descargaiso.err_invalid_dest_folder' -FormatArgs @($DestinationDir) -Fallback 'Invalid destination folder.')
        }
    }

    $fullDestDir = [System.IO.Path]::GetFullPath($DestinationDir)
    if ($fullDestDir -match '^[A-Za-z]:\\?$') {
        return [pscustomobject]@{
            Success         = $false
            Cancelled       = $false
            DestinationDir  = $fullDestDir
            Languages       = @()
            DownloadedCount = 0
            CopiedCount     = 0
            SkippedCount    = 0
            TotalFiles      = 0
            TotalBytes      = 0L
            Files           = @()
            Error           = (Get-AIOUupText -Key 'descargaiso.err_invalid_dest_folder' -FormatArgs @($fullDestDir) -Fallback "Invalid destination folder: $fullDestDir")
        }
    }

    if (-not (Test-Path -LiteralPath $fullDestDir -PathType Container)) {
        New-Item -Path $fullDestDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    $activePartPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $downloadedCount = 0
    $copiedCount = 0
    $skippedCount = 0
    $cancelled = $false
    $effectiveLanguages = @()

    try {
        # Normalizar y deduplicar idiomas solicitados
        $langList = New-Object 'System.Collections.Generic.List[string]'
        $langSeen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        if ($Languages) {
            foreach ($rawL in $Languages) {
                if ([string]::IsNullOrWhiteSpace($rawL)) { continue }
                $cleanL = $rawL.Trim().ToLowerInvariant()
                if ($cleanL -match '^([a-z]{2,3}-[a-z0-9-]+)\s+-') {
                    $cleanL = $matches[1].ToLowerInvariant()
                }
                if ($cleanL -match '^[a-z0-9-]+$' -and $langSeen.Add($cleanL)) {
                    [void]$langList.Add($cleanL)
                }
            }
        }

        # Recopilar carpetas locales de cache UUP para este UpdateId (copia rapida sin re-descargar)
        $localCacheDirs = New-Object 'System.Collections.Generic.List[string]'
        $localDirSeen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        $localManifestByLang = @{}

        if (-not [string]::IsNullOrWhiteSpace($LocalBuildDir) -and (Test-Path -LiteralPath $LocalBuildDir -PathType Container)) {
            $normLocal = [System.IO.Path]::GetFullPath($LocalBuildDir)
            if ($localDirSeen.Add($normLocal)) { [void]$localCacheDirs.Add($normLocal) }
        }
        $uupRoot = Get-AIOUupDownloadsRootDir
        if (Test-Path -LiteralPath $uupRoot -PathType Container) {
            $pattern = '^' + [regex]::Escape($id) + '(?:_|$)'
            $candDirs = @(Get-ChildItem -LiteralPath $uupRoot -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $pattern } | Sort-Object -Property LastWriteTimeUtc -Descending)
            foreach ($cd in $candDirs) {
                $normCd = [System.IO.Path]::GetFullPath($cd.FullName)
                if ($localDirSeen.Add($normCd)) { [void]$localCacheDirs.Add($normCd) }
            }
        }

        foreach ($ld in $localCacheDirs) {
            try {
                $cm = Read-AIOUupLocalManifest -BuildDir $ld
                if ($null -ne $cm) {
                    $manComplete = [bool](Get-AIOUupPropertyValue -Object $cm -Name 'Complete' -Default $false)
                    $manLang = ([string](Get-AIOUupPropertyValue -Object $cm -Name 'Language' -Default '')).Trim().ToLowerInvariant()
                    $rawManFiles = Get-AIOUupPropertyValue -Object $cm -Name 'Files' -Default @()
                    $manFiles = if ($null -ne $rawManFiles) { @($rawManFiles) } else { @() }
                    if ($manComplete -and -not [string]::IsNullOrWhiteSpace($manLang) -and $manFiles.Count -gt 0 -and -not $localManifestByLang.ContainsKey($manLang)) {
                        $localManifestByLang[$manLang] = [pscustomobject]@{
                            Dir      = $ld
                            Manifest = $cm
                            Files    = $manFiles
                        }
                    }
                }
            } catch {}
        }

        if ($langList.Count -eq 0) {
            $availLangs = @(Get-AIOUupLanguages -UpdateId $id -CacheDir $CacheDir -TimeoutSec ([Math]::Min(35, $TimeoutSec)) -CancelCheck $CancelCheck)
            $availCodes = @($availLangs | ForEach-Object { ([string]$_.Code).Trim().ToLowerInvariant() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            $picked = if ($availCodes -contains 'es-mx') { 'es-mx' }
                elseif ($availCodes -contains 'es-es') { 'es-es' }
                elseif ($availCodes -contains 'en-us') { 'en-us' }
                elseif ($availCodes.Count -gt 0) { $availCodes[0] }
                else { 'en-us' }
            [void]$langList.Add($picked)
        }
        $effectiveLanguages = @($langList.ToArray())

        $preferredEdHint = ''
        if ($Editions -and $Editions.Count -gt 0) {
            foreach ($re in $Editions) {
                $cleanE = ([string]$re).Trim().ToLowerInvariant()
                if (-not [string]::IsNullOrWhiteSpace($cleanE) -and $cleanE -match '^[a-z0-9_]+$') {
                    $preferredEdHint = $cleanE
                    break
                }
            }
        }

        $mergedByFile = @{}
        $fileOwnerLang = @{}
        $langEditionMap = @{}

        $resolveEditionForLang = {
            param([string]$LangCode)
            if ($langEditionMap.ContainsKey($LangCode)) {
                return [string]$langEditionMap[$LangCode]
            }
            $edToUse = $preferredEdHint
            if ([string]::IsNullOrWhiteSpace($edToUse)) {
                try {
                    $eds = @(Get-AIOUupEditions -UpdateId $id -Language $LangCode -CacheDir $CacheDir -TimeoutSec ([Math]::Min(35, $TimeoutSec)) -CancelCheck $CancelCheck)
                    $edIds = @($eds | ForEach-Object { ([string]$_.EditionId).Trim().ToLowerInvariant() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                    if ($edIds -contains 'core') { $edToUse = 'core' }
                    elseif ($edIds -contains 'professional') { $edToUse = 'professional' }
                    elseif ($edIds.Count -gt 0) { $edToUse = $edIds[0] }
                } catch [System.OperationCanceledException] {
                    throw
                } catch {
                    $edToUse = ''
                }
            }
            if ([string]::IsNullOrWhiteSpace($edToUse)) { $edToUse = 'core' }
            $langEditionMap[$LangCode] = $edToUse
            return $edToUse
        }

        foreach ($langCode in $effectiveLanguages) {
            if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
                $cancelled = $true
                break
            }

            if ($null -ne $ProgressCallback) {
                $fetchMsg = Get-AIOUupText -Key 'descargaiso.uup_status_fetching_lang_files' -FormatArgs @($langCode) -Fallback "Resolving language pack manifest ($langCode)..."
                try {
                    & $ProgressCallback ([pscustomobject]@{
                        Phase            = 'FetchManifest'
                        CurrentFileIndex = 0
                        TotalFiles       = 0
                        CurrentFileName  = ''
                        BytesDownloaded  = 0L
                        TotalBytes       = 0L
                        Percent          = 0.0
                        SpeedMBps        = 0.0
                        Message          = $fetchMsg
                    })
                } catch {}
            }

            $rawLangFiles = @()
            if ($localManifestByLang.ContainsKey($langCode)) {
                $manEntry = $localManifestByLang[$langCode]
                $rawLangFiles = @($manEntry.Files)
                $rawManEds = Get-AIOUupPropertyValue -Object $manEntry.Manifest -Name 'Editions' -Default @()
                if ($null -ne $rawManEds) {
                    $manEdArr = if ($rawManEds -is [string]) { @($rawManEds.Trim().ToLowerInvariant()) } else { @($rawManEds | ForEach-Object { ([string]$_).Trim().ToLowerInvariant() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) }
                    if ($manEdArr.Count -gt 0) { $langEditionMap[$langCode] = $manEdArr[0] }
                }
            } else {
                $edForLang = & $resolveEditionForLang $langCode
                $rawLangFiles = @(Get-AIOUupFileList -UpdateId $id -Language $langCode -Editions @($edForLang) -CacheDir $CacheDir -TimeoutSec $TimeoutSec -CancelCheck $CancelCheck)
            }

            $selectedLangFiles = @(Select-AIOUupLanguagePackFiles -Files $rawLangFiles)
            foreach ($sf in $selectedLangFiles) {
                $fn = [string](Get-AIOUupPropertyValue -Object $sf -Name 'FileName' -Default '')
                if ([string]::IsNullOrWhiteSpace($fn)) { continue }
                $key = $fn.ToLowerInvariant()
                if (-not $mergedByFile.ContainsKey($key)) {
                    $mergedByFile[$key] = $sf
                    $fileOwnerLang[$key] = $langCode
                } else {
                    $existing = $mergedByFile[$key]
                    $newExp = [long](Get-AIOUupPropertyValue -Object $sf -Name 'ExpireEpoch' -Default 0L)
                    $oldExp = [long](Get-AIOUupPropertyValue -Object $existing -Name 'ExpireEpoch' -Default 0L)
                    $newSha256 = [string](Get-AIOUupPropertyValue -Object $sf -Name 'Sha256' -Default '')
                    $oldSha256 = [string](Get-AIOUupPropertyValue -Object $existing -Name 'Sha256' -Default '')
                    if ($newExp -gt $oldExp -or ([string]::IsNullOrWhiteSpace($oldSha256) -and -not [string]::IsNullOrWhiteSpace($newSha256))) {
                        $mergedByFile[$key] = $sf
                        $fileOwnerLang[$key] = $langCode
                    }
                }
            }
        }

        if ($cancelled) {
            return [pscustomobject]@{
                Success         = $false
                Cancelled       = $true
                DestinationDir  = $fullDestDir
                Languages       = $effectiveLanguages
                DownloadedCount = 0
                CopiedCount     = 0
                SkippedCount    = 0
                TotalFiles      = 0
                TotalBytes      = 0L
                Files           = @()
                Error           = (Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')
            }
        }

        $langPackFiles = @(Select-AIOUupLanguagePackFiles -Files @($mergedByFile.Values))
        if ($langPackFiles.Count -eq 0) {
            return [pscustomobject]@{
                Success         = $true
                Cancelled       = $false
                DestinationDir  = $fullDestDir
                Languages       = $effectiveLanguages
                DownloadedCount = 0
                CopiedCount     = 0
                SkippedCount    = 0
                TotalFiles      = 0
                TotalBytes      = 0L
                Files           = @()
                Error           = ''
            }
        }

        [long]$totalBytesAll = 0L
        $urlLookup = @{}
        foreach ($lf in $langPackFiles) {
            $totalBytesAll += [Math]::Max(0L, [long](Get-AIOUupPropertyValue -Object $lf -Name 'SizeBytes' -Default 0L))
            $lfName = [string](Get-AIOUupPropertyValue -Object $lf -Name 'FileName' -Default '')
            if (-not [string]::IsNullOrWhiteSpace($lfName)) {
                $urlLookup[$lfName.ToLowerInvariant()] = $lf
            }
        }

        [long]$completedBytesAll = 0L
        $totalFiles = $langPackFiles.Count
        $effectiveMinSeg = [Math]::Max(1048576L, $MinSegmentBytes)

        $refreshState = @{
            UrlsRefreshed  = $false
            LastRefreshUtc = [datetime]::MinValue
        }

        $refreshUrlsCb = {
            param([string]$FileNameHint, [int]$FileIndexHint, [long]$DoneBytesHint)
            if ($null -ne $ProgressCallback) {
                $rMsg = Get-AIOUupText -Key 'descargaiso.uup_status_refreshing_urls' -Fallback 'Refreshing expired UUP dump CDN links...'
                try {
                    & $ProgressCallback ([pscustomobject]@{
                        Phase            = 'RefreshUrls'
                        CurrentFileIndex = $FileIndexHint
                        TotalFiles       = $totalFiles
                        CurrentFileName  = $FileNameHint
                        BytesDownloaded  = $DoneBytesHint
                        TotalBytes       = $totalBytesAll
                        Percent          = if ($totalBytesAll -gt 0) { [Math]::Round(($DoneBytesHint * 100.0) / [double]$totalBytesAll, 1) } else { 0.0 }
                        SpeedMBps        = 0.0
                        Message          = $rMsg
                    })
                } catch {}
            }
            $langsToRefresh = @($effectiveLanguages)
            if (-not [string]::IsNullOrWhiteSpace($FileNameHint)) {
                $hintKey = $FileNameHint.ToLowerInvariant()
                if ($fileOwnerLang.ContainsKey($hintKey)) {
                    $ownerL = [string]$fileOwnerLang[$hintKey]
                    $langsToRefresh = @(@($ownerL) + @($effectiveLanguages | Where-Object { $_ -ine $ownerL }))
                }
            }
            foreach ($rl in $langsToRefresh) {
                $rEd = & $resolveEditionForLang $rl
                $refreshed = @(Select-AIOUupLanguagePackFiles -Files (Get-AIOUupFileList -UpdateId $id -Language $rl -Editions @($rEd) -CacheDir $CacheDir -ForceRefresh -TimeoutSec $TimeoutSec -CancelCheck $CancelCheck))
                foreach ($rf in $refreshed) {
                    $rfName = [string](Get-AIOUupPropertyValue -Object $rf -Name 'FileName' -Default '')
                    if (-not [string]::IsNullOrWhiteSpace($rfName)) {
                        $urlLookup[$rfName.ToLowerInvariant()] = $rf
                    }
                }
            }
            return $true
        }

        $smallPending = New-Object 'System.Collections.Generic.List[object]'
        $largePending = New-Object 'System.Collections.Generic.List[object]'

        # Pass 1: reuse verified destination files or fast-copy from local UUP cache folders
        for ($i = 0; $i -lt $totalFiles; $i++) {
            if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
                $cancelled = $true
                break
            }

            $entry = $langPackFiles[$i]
            $rawName = [string](Get-AIOUupPropertyValue -Object $entry -Name 'FileName' -Default '')
            $safeName = Get-AIOUupSafeFileName -FileName $rawName
            if ([string]::IsNullOrWhiteSpace($safeName)) {
                throw (Get-AIOUupText -Key 'descargaiso.err_invalid_filename' -FormatArgs @($rawName) -Fallback "Invalid language pack filename: $rawName")
            }
            $finalPath = Join-Path -Path $fullDestDir -ChildPath $safeName
            if (-not (Test-AIOUupPathUnderRoot -CandidatePath $finalPath -RootDir $fullDestDir)) {
                throw (Get-AIOUupText -Key 'descargaiso.err_invalid_filename' -FormatArgs @($safeName) -Fallback "Path escapes destination dir: $safeName")
            }

            $fileKey = $safeName.ToLowerInvariant()
            $partPath = "$finalPath.part"
            [long]$expectedSize = [Math]::Max(0L, [long](Get-AIOUupPropertyValue -Object $entry -Name 'SizeBytes' -Default 0L))
            $sha1 = [string](Get-AIOUupPropertyValue -Object $entry -Name 'Sha1' -Default '')
            $sha256 = [string](Get-AIOUupPropertyValue -Object $entry -Name 'Sha256' -Default '')
            $hasHash = (-not [string]::IsNullOrWhiteSpace($sha256) -or -not [string]::IsNullOrWhiteSpace($sha1))

            # 1. Skip if already present and verified in destination folder
            if (Test-Path -LiteralPath $finalPath -PathType Leaf) {
                $existingLen = (Get-Item -LiteralPath $finalPath -ErrorAction Stop).Length
                $sizeOk = ($existingLen -gt 0 -and ($expectedSize -le 0 -or $existingLen -eq $expectedSize))
                if ($sizeOk) {
                    $hashOk = $true
                    if ($hasHash) {
                        $hv = Test-AIOUupLocalFileHash -FilePath $finalPath -Sha1 $sha1 -Sha256 $sha256 -CancelCheck $CancelCheck
                        if ($hv.Cancelled) { $cancelled = $true; break }
                        $hashOk = [bool]$hv.Valid
                    }
                    if ($hashOk) {
                        $skippedCount++
                        $completedBytesAll += [Math]::Max($expectedSize, $existingLen)
                        if ($null -ne $ProgressCallback) {
                            $skipPct = if ($totalBytesAll -gt 0) { [Math]::Min(100.0, ($completedBytesAll * 100.0) / [double]$totalBytesAll) } else { (($i + 1) * 100.0) / [Math]::Max(1, $totalFiles) }
                            $skipMsg = Get-AIOUupText -Key 'descargaiso.status_cache_reused' -Fallback 'Verified cached file found. Reusing without re-downloading.'
                            try {
                                & $ProgressCallback ([pscustomobject]@{
                                    Phase            = 'CacheHit'
                                    CurrentFileIndex = ($i + 1)
                                    TotalFiles       = $totalFiles
                                    CurrentFileName  = $safeName
                                    BytesDownloaded  = $completedBytesAll
                                    TotalBytes       = $totalBytesAll
                                    Percent          = [Math]::Round($skipPct, 1)
                                    SpeedMBps        = 0.0
                                    Message          = "$($i + 1)/$totalFiles ($safeName) - $skipMsg"
                                })
                            } catch {}
                        }
                        continue
                    }
                }
            }

            # 2. Fast-path: copy from any verified local UUP build cache folder for this UpdateId
            $copiedFromCache = $false
            foreach ($cacheBuildDir in $localCacheDirs) {
                $cachedSrc = Join-Path -Path $cacheBuildDir -ChildPath $safeName
                if (-not (Test-Path -LiteralPath $cachedSrc -PathType Leaf)) { continue }
                $cachedLen = (Get-Item -LiteralPath $cachedSrc -ErrorAction Stop).Length
                $cacheSizeOk = ($cachedLen -gt 0 -and ($expectedSize -le 0 -or $cachedLen -eq $expectedSize))
                if (-not $cacheSizeOk) { continue }
                $cacheHashOk = $true
                if ($hasHash) {
                    $chv = Test-AIOUupLocalFileHash -FilePath $cachedSrc -Sha1 $sha1 -Sha256 $sha256 -CancelCheck $CancelCheck
                    if ($chv.Cancelled) { $cancelled = $true; break }
                    $cacheHashOk = [bool]$chv.Valid
                }
                if (-not $cacheHashOk) { continue }

                if ($null -ne $ProgressCallback) {
                    $cpPct = if ($totalBytesAll -gt 0) { [Math]::Min(100.0, ($completedBytesAll * 100.0) / [double]$totalBytesAll) } else { ($i * 100.0) / [Math]::Max(1, $totalFiles) }
                    $cpMsg = Get-AIOUupText -Key 'descargaiso.uup_status_copying_cached_lang' -FormatArgs @(($i + 1), $totalFiles, $safeName) -Fallback "Copying language pack from local cache ($($i + 1)/$totalFiles): $safeName"
                    try {
                        & $ProgressCallback ([pscustomobject]@{
                            Phase            = 'CopyCachedLang'
                            CurrentFileIndex = ($i + 1)
                            TotalFiles       = $totalFiles
                            CurrentFileName  = $safeName
                            BytesDownloaded  = $completedBytesAll
                            TotalBytes       = $totalBytesAll
                            Percent          = [Math]::Round($cpPct, 1)
                            SpeedMBps        = 0.0
                            Message          = $cpMsg
                        })
                    } catch {}
                }
                if (Test-Path -LiteralPath $partPath -PathType Leaf) {
                    Remove-Item -LiteralPath $partPath -Force -ErrorAction SilentlyContinue
                }
                [void]$activePartPaths.Add($partPath)
                Copy-Item -LiteralPath $cachedSrc -Destination $partPath -Force -ErrorAction Stop
                if (Test-Path -LiteralPath $finalPath -PathType Leaf) {
                    Remove-Item -LiteralPath $finalPath -Force -ErrorAction Stop
                }
                Move-Item -LiteralPath $partPath -Destination $finalPath -Force -ErrorAction Stop
                [void]$activePartPaths.Remove($partPath)
                $copiedCount++
                $completedBytesAll += [Math]::Max($expectedSize, $cachedLen)
                $copiedFromCache = $true
                break
            }
            if ($cancelled) { break }
            if ($copiedFromCache) { continue }

            $pendingObj = [pscustomobject]@{
                FileName     = $safeName
                FileKey      = $fileKey
                FinalPath    = $finalPath
                ExpectedSize = $expectedSize
                Sha1         = $sha1
                Sha256       = $sha256
                Entry        = $entry
            }
            if ($expectedSize -gt 0 -and $expectedSize -lt $effectiveMinSeg) {
                [void]$smallPending.Add($pendingObj)
            } else {
                [void]$largePending.Add($pendingObj)
            }
        }

        # Pass 2: download small/medium language FOD files (<8 MB) concurrently
        if (-not $cancelled -and $smallPending.Count -gt 0) {
            $batchRes = Invoke-AIOUupSmallFileBatch `
                -PendingItems $smallPending.ToArray() `
                -UrlLookup $urlLookup `
                -RefreshState $refreshState `
                -RefreshUrlsCallback $refreshUrlsCb `
                -MaxConcurrency $MaxParallelSmallFiles `
                -TimeoutSec $TimeoutSec `
                -MaxRetriesPerFile $MaxRetriesPerFile `
                -TotalFiles $totalFiles `
                -BaseCompletedFiles ($skippedCount + $copiedCount + $downloadedCount) `
                -BaseCompletedBytes $completedBytesAll `
                -TotalBytesAll $totalBytesAll `
                -ActivePartPaths $activePartPaths `
                -ProgressCallback $ProgressCallback `
                -CancelCheck $CancelCheck

            $downloadedCount += [int]$batchRes.DownloadedCount
            $completedBytesAll += [long]$batchRes.CompletedBytes
            if ($batchRes.Cancelled) {
                $cancelled = $true
            } elseif (-not $batchRes.Success) {
                throw $batchRes.Error
            }
        }

        # Pass 3: download larger language pack files (>=8 MB) with multi-connection HTTP Range segmentation
        if (-not $cancelled -and $largePending.Count -gt 0) {
            foreach ($item in $largePending) {
                if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
                    $cancelled = $true
                    break
                }

                $safeName = $item.FileName
                $fileKey = $item.FileKey
                $finalPath = $item.FinalPath
                $partPath = "$finalPath.part"
                $curIdx = [Math]::Min($totalFiles, ($skippedCount + $copiedCount + $downloadedCount + 1))

                $curEntry = if ($urlLookup.ContainsKey($fileKey)) { $urlLookup[$fileKey] } else { $item.Entry }
                $curUrl = ([string](Get-AIOUupPropertyValue -Object $curEntry -Name 'DownloadUrl' -Default '')).Trim()
                $curExpEpoch = [long](Get-AIOUupPropertyValue -Object $curEntry -Name 'ExpireEpoch' -Default 0L)
                $needsRefresh = ([string]::IsNullOrWhiteSpace($curUrl) -or -not (Test-AIOUupHttpUrl -Url $curUrl))
                if (-not $needsRefresh -and $curExpEpoch -gt 0) {
                    $expUtc = ConvertFrom-AIOUupUnixEpoch -EpochValue $curExpEpoch
                    if ($null -ne $expUtc -and $expUtc -le [datetime]::UtcNow.AddSeconds(60)) {
                        $needsRefresh = $true
                    }
                }

                if ($needsRefresh -and -not [bool]$refreshState['UrlsRefreshed']) {
                    $refreshState['UrlsRefreshed'] = $true
                    $refreshState['LastRefreshUtc'] = [datetime]::UtcNow
                    [void](& $refreshUrlsCb $safeName $curIdx $completedBytesAll)
                }

                $fileSucceeded = $false
                $refreshedForThisFile = $false
                $lastFileErr = ''
                for ($attempt = 1; $attempt -le [Math]::Max(1, $MaxRetriesPerFile); $attempt++) {
                    if (Test-AIOUupCancelRequested -CancelCheck $CancelCheck) {
                        $cancelled = $true
                        break
                    }
                    if (Test-Path -LiteralPath $partPath -PathType Leaf) {
                        Remove-Item -LiteralPath $partPath -Force -ErrorAction SilentlyContinue
                    }
                    [void]$activePartPaths.Add($partPath)

                    $curEntry = if ($urlLookup.ContainsKey($fileKey)) { $urlLookup[$fileKey] } else { $item.Entry }
                    $curUrl = ([string](Get-AIOUupPropertyValue -Object $curEntry -Name 'DownloadUrl' -Default '')).Trim()
                    $curExpected = [Math]::Max(0L, [long](Get-AIOUupPropertyValue -Object $curEntry -Name 'SizeBytes' -Default 0L))
                    $curSha1 = [string](Get-AIOUupPropertyValue -Object $curEntry -Name 'Sha1' -Default '')
                    $curSha256 = [string](Get-AIOUupPropertyValue -Object $curEntry -Name 'Sha256' -Default '')
                    $curHasHash = (-not [string]::IsNullOrWhiteSpace($curSha256) -or -not [string]::IsNullOrWhiteSpace($curSha1))
                    $baseDone = $completedBytesAll

                    if (-not (Test-AIOUupHttpUrl -Url $curUrl)) {
                        $lastFileErr = "Missing valid download URL for $safeName"
                        break
                    }

                    $dlRes = Invoke-AIOUupHttpFileStream -Url $curUrl -DestinationFile $partPath -ExpectedBytes $curExpected -TimeoutSec $TimeoutSec -Connections $Connections -MinSegmentBytes $effectiveMinSeg -CancelCheck $CancelCheck -OnChunkProgress {
                        param($fileBytes, $fileTotal, $speedMBps)
                        if ($null -ne $ProgressCallback) {
                            $overallDone = $baseDone + $fileBytes
                            $overallTotal = if ($totalBytesAll -gt 0) { [Math]::Max($totalBytesAll, $overallDone) } else { $fileTotal }
                            $overallPct = if ($overallTotal -gt 0) { [Math]::Min(100.0, ($overallDone * 100.0) / [double]$overallTotal) } else { 0.0 }
                            $msg = Get-AIOUupText -Key 'descargaiso.uup_status_downloading_lang' -FormatArgs @($curIdx, $totalFiles, $safeName, ($overallDone / 1MB), ($overallTotal / 1MB), $overallPct, $speedMBps) -Fallback ("Language pack $curIdx/$totalFiles (${safeName}): {0:F1} MB / {1:F1} MB ({2:F1}%) - {3:F2} MB/s" -f ($overallDone / 1MB), ($overallTotal / 1MB), $overallPct, $speedMBps)
                            try {
                                & $ProgressCallback ([pscustomobject]@{
                                    Phase            = 'Download'
                                    CurrentFileIndex = $curIdx
                                    TotalFiles       = $totalFiles
                                    CurrentFileName  = $safeName
                                    BytesDownloaded  = $overallDone
                                    TotalBytes       = $overallTotal
                                    Percent          = [Math]::Round($overallPct, 1)
                                    SpeedMBps        = [Math]::Round($speedMBps, 2)
                                    Message          = $msg
                                })
                            } catch {}
                        }
                    }

                    if ($dlRes.Cancelled) { $cancelled = $true; break }
                    if (-not $dlRes.Success) {
                        $lastFileErr = $dlRes.Error
                        if (($dlRes.HttpStatus -eq 403 -or $dlRes.HttpStatus -eq 410) -and -not $refreshedForThisFile) {
                            $refreshedForThisFile = $true
                            try {
                                [void](& $refreshUrlsCb $safeName $curIdx $completedBytesAll)
                                $refreshState['UrlsRefreshed'] = $true
                                $refreshState['LastRefreshUtc'] = [datetime]::UtcNow
                                if ($attempt -eq $MaxRetriesPerFile) { $attempt-- }
                                continue
                            } catch [System.OperationCanceledException] {
                                $cancelled = $true
                                break
                            } catch {
                                $lastFileErr = $_.Exception.Message
                            }
                        }
                        if ($attempt -lt $MaxRetriesPerFile) {
                            if (Wait-AIOUupCancellableMs -Milliseconds (1500 * $attempt) -CancelCheck $CancelCheck) {
                                $cancelled = $true
                                break
                            }
                        }
                        continue
                    }

                    if ($curExpected -gt 0 -and $dlRes.BytesDownloaded -ne $curExpected) {
                        $lastFileErr = Get-AIOUupText -Key 'descargaiso.err_size_mismatch' -FormatArgs @($dlRes.BytesDownloaded, $curExpected) -Fallback "Size mismatch: $($dlRes.BytesDownloaded) vs $curExpected"
                        continue
                    }

                    if ($curHasHash) {
                        $hashRes = Test-AIOUupLocalFileHash -FilePath $partPath -Sha1 $curSha1 -Sha256 $curSha256 -CancelCheck $CancelCheck
                        if ($hashRes.Cancelled) { $cancelled = $true; break }
                        if (-not $hashRes.Valid) {
                            $lastFileErr = $hashRes.Error
                            continue
                        }
                    }

                    if (Test-Path -LiteralPath $finalPath -PathType Leaf) {
                        Remove-Item -LiteralPath $finalPath -Force -ErrorAction Stop
                    }
                    Move-Item -LiteralPath $partPath -Destination $finalPath -Force -ErrorAction Stop
                    [void]$activePartPaths.Remove($partPath)
                    $downloadedCount++
                    $completedBytesAll += [Math]::Max($curExpected, $dlRes.BytesDownloaded)
                    $fileSucceeded = $true
                    break
                }

                if ($cancelled) { break }
                if (-not $fileSucceeded) {
                    throw ("Failed to download language pack ${safeName}: $lastFileErr")
                }
            }
        }

        if ($cancelled) {
            Write-AIOUupLog -LogLevel WARN -Message 'UUP language packs download cancelled by user.'
            return [pscustomobject]@{
                Success         = $false
                Cancelled       = $true
                DestinationDir  = $fullDestDir
                Languages       = $effectiveLanguages
                DownloadedCount = $downloadedCount
                CopiedCount     = $copiedCount
                SkippedCount    = $skippedCount
                TotalFiles      = $langPackFiles.Count
                TotalBytes      = $totalBytesAll
                Files           = $langPackFiles
                Error           = (Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')
            }
        }

        Write-AIOUupLog -LogLevel INFO -Message "UUP language packs finished: $fullDestDir (Langs=$($effectiveLanguages -join ','), Downloaded=$downloadedCount, Copied=$copiedCount, Skipped=$skippedCount, Total=$($langPackFiles.Count))"
        return [pscustomobject]@{
            Success         = $true
            Cancelled       = $false
            DestinationDir  = $fullDestDir
            Languages       = $effectiveLanguages
            DownloadedCount = $downloadedCount
            CopiedCount     = $copiedCount
            SkippedCount    = $skippedCount
            TotalFiles      = $langPackFiles.Count
            TotalBytes      = $totalBytesAll
            Files           = $langPackFiles
            Error           = ''
        }
    } catch [System.OperationCanceledException] {
        return [pscustomobject]@{
            Success         = $false
            Cancelled       = $true
            DestinationDir  = $fullDestDir
            Languages       = $effectiveLanguages
            DownloadedCount = $downloadedCount
            CopiedCount     = $copiedCount
            SkippedCount    = $skippedCount
            TotalFiles      = 0
            TotalBytes      = 0L
            Files           = @()
            Error           = (Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')
        }
    } catch {
        Write-AIOUupLog -LogLevel ERROR -Message "UUP language packs download failed: $($_.Exception.Message)"
        return [pscustomobject]@{
            Success         = $false
            Cancelled       = $false
            DestinationDir  = $fullDestDir
            Languages       = $effectiveLanguages
            DownloadedCount = $downloadedCount
            CopiedCount     = $copiedCount
            SkippedCount    = $skippedCount
            TotalFiles      = 0
            TotalBytes      = 0L
            Files           = @()
            Error           = $_.Exception.Message
        }
    } finally {
        foreach ($pp in @($activePartPaths)) {
            if (-not [string]::IsNullOrWhiteSpace($pp) -and (Test-Path -LiteralPath $pp -PathType Leaf)) {
                Remove-Item -LiteralPath $pp -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

# ------------------------------------------------------------------------------
# 7. Composicion completa UUP -> ISO booteable / Carpeta (wimlib + DISM + oscdimg)
# ------------------------------------------------------------------------------

function Get-AIOUupContainerMagic {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$FilePath)

    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) { return '' }
    $fs = $null
    try {
        $fs = [System.IO.File]::Open($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $buf = New-Object byte[] 5
        $n = $fs.Read($buf, 0, 5)
        if ($n -ge 5 -and $buf[0] -eq 0x4D -and $buf[1] -eq 0x53 -and $buf[2] -eq 0x57 -and $buf[3] -eq 0x49 -and $buf[4] -eq 0x4D) {
            return 'MSWIM'
        }
        if ($n -ge 4 -and $buf[0] -eq 0x4D -and $buf[1] -eq 0x53 -and $buf[2] -eq 0x43 -and $buf[3] -eq 0x46) {
            return 'MSCF'
        }
        return ''
    } catch {
        return ''
    } finally {
        if ($null -ne $fs) { try { $fs.Dispose() } catch {} }
    }
}

function Get-AIOUupSsuVersionScore {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Name)

    if (-not [string]::IsNullOrWhiteSpace($Name) -and $Name -match '(?i)SSU-(\d+)\.(\d+)') {
        [double]$maj = 0.0
        [double]$min = 0.0
        [void][double]::TryParse($matches[1], [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$maj)
        [void][double]::TryParse($matches[2], [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$min)
        return ($maj * 1000000.0 + $min)
    }
    return 0.0
}

function New-AIOUupIsolatedPackageDir {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$PackagePath,
        [Parameter(Mandatory = $true)][string]$StagingRoot,
        [string]$SourceDir = ''
    )

    if (-not (Test-Path -LiteralPath $PackagePath -PathType Leaf)) {
        throw (Get-AIOUupText -Key 'descargaiso.err_file_missing' -FormatArgs @($PackagePath) -Fallback "Package does not exist: $PackagePath")
    }

    $isoDir = Join-Path -Path $StagingRoot -ChildPath ('p_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -Path $isoDir -ItemType Directory -Force -ErrorAction Stop | Out-Null

    $linkOrCopy = {
        param([string]$Src, [string]$Dst)
        try {
            New-Item -ItemType HardLink -Path $Dst -Value $Src -ErrorAction Stop | Out-Null
        } catch {
            Copy-Item -LiteralPath $Src -Destination $Dst -Force -ErrorAction Stop
        }
    }

    $pkgName = [System.IO.Path]::GetFileName($PackagePath)
    $dstPkg = Join-Path -Path $isoDir -ChildPath $pkgName
    & $linkOrCopy $PackagePath $dstPkg

    # Include ONLY this package's own matching sibling .psf (never unrelated .msu/.cab siblings)
    $effSrcDir = if (-not [string]::IsNullOrWhiteSpace($SourceDir)) { $SourceDir } else { Split-Path -Path $PackagePath -Parent }
    if (-not [string]::IsNullOrWhiteSpace($effSrcDir)) {
        $baseNoExt = [System.IO.Path]::GetFileNameWithoutExtension($pkgName)
        $psfCand = Join-Path -Path $effSrcDir -ChildPath ($baseNoExt + '.psf')
        if (Test-Path -LiteralPath $psfCand -PathType Leaf) {
            $dstPsf = Join-Path -Path $isoDir -ChildPath ($baseNoExt + '.psf')
            & $linkOrCopy $psfCand $dstPsf
        }
    }

    return [pscustomobject]@{
        Directory   = $isoDir
        PackagePath = $dstPkg
        PackageName = $pkgName
    }
}

function Get-AIOUupHighestEmbeddedSsu {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$MsuPaths = @(),
        [Parameter(Mandatory = $true)][string]$DestinationDir,
        [Parameter(Mandatory = $true)][string]$WimlibExe,
        [string]$ExpandExe = '',
        [string]$TempDir = '',
        [double]$MinScoreExclusive = 0.0,
        [scriptblock]$CancelCheck = $null
    )

    $candidates = New-Object 'System.Collections.Generic.List[object]'
    $logDir = if (-not [string]::IsNullOrWhiteSpace($TempDir)) { $TempDir } else { $DestinationDir }

    foreach ($msuPath in $MsuPaths) {
        if ([string]::IsNullOrWhiteSpace($msuPath) -or -not (Test-Path -LiteralPath $msuPath -PathType Leaf)) { continue }
        $magic = Get-AIOUupContainerMagic -FilePath $msuPath
        if ($magic -eq 'MSWIM') {
            $dirRes = Invoke-AIOUupExternalProcess -FilePath $WimlibExe -ArgumentString ('dir ' + (Format-AIOUupWindowsArg $msuPath)) -TempDir $logDir -CancelCheck $CancelCheck
            if ($dirRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
            if ($dirRes.ExitCode -ne 0) { continue }
            foreach ($line in ($dirRes.StdOut -split '\r?\n')) {
                $t = $line.Trim()
                if ($t -match '(?i)^[/\\]?(SSU-[^/\\:*?"<>|\r\n]+\.cab)$') {
                    $ssuName = $matches[1]
                    $score = Get-AIOUupSsuVersionScore -Name $ssuName
                    [void]$candidates.Add([pscustomobject]@{
                        MsuPath = $msuPath
                        Format  = 'MSWIM'
                        SsuName = $ssuName
                        Score   = $score
                    })
                }
            }
        } elseif ($magic -eq 'MSCF' -and -not [string]::IsNullOrWhiteSpace($ExpandExe) -and (Test-Path -LiteralPath $ExpandExe -PathType Leaf)) {
            $dirRes = Invoke-AIOUupExternalProcess -FilePath $ExpandExe -ArgumentString ('-D ' + (Format-AIOUupWindowsArg $msuPath)) -TempDir $logDir -CancelCheck $CancelCheck
            if ($dirRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
            if ($dirRes.ExitCode -ne 0) { continue }
            foreach ($line in ($dirRes.StdOut -split '\r?\n')) {
                if ($line -match '(?i)(SSU-[^\\/:*?"<>|\r\n]+\.cab)') {
                    $ssuName = $matches[1]
                    $score = Get-AIOUupSsuVersionScore -Name $ssuName
                    [void]$candidates.Add([pscustomobject]@{
                        MsuPath = $msuPath
                        Format  = 'MSCF'
                        SsuName = $ssuName
                        Score   = $score
                    })
                }
            }
        }
    }

    if ($candidates.Count -eq 0) { return $null }
    $best = $candidates.ToArray() | Sort-Object -Property @{ Expression = { $_.Score }; Descending = $true }, @{ Expression = { $_.SsuName }; Descending = $true } | Select-Object -First 1
    if ($null -eq $best -or $best.Score -le $MinScoreExclusive) { return $null }

    if (-not (Test-Path -LiteralPath $DestinationDir -PathType Container)) {
        New-Item -Path $DestinationDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    if ($best.Format -eq 'MSWIM') {
        $extArgs = ('extract {0} 1 {1} {2} --no-acls' -f (Format-AIOUupWindowsArg $best.MsuPath), (Format-AIOUupWindowsArg ('/' + $best.SsuName)), (Format-AIOUupWindowsArg ('--dest-dir=' + $DestinationDir)))
        $extRes = Invoke-AIOUupExternalProcess -FilePath $WimlibExe -ArgumentString $extArgs -TempDir $logDir -CancelCheck $CancelCheck
        if ($extRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
        if ($extRes.ExitCode -ne 0) {
            Write-AIOUupLog -LogLevel WARN -Message "Failed to extract embedded SSU '$($best.SsuName)' from '$($best.MsuPath)' (exit $($extRes.ExitCode))."
            return $null
        }
    } else {
        $extArgs = ('-F:{0} {1} {2}' -f (Format-AIOUupWindowsArg $best.SsuName), (Format-AIOUupWindowsArg $best.MsuPath), (Format-AIOUupWindowsArg $DestinationDir))
        $extRes = Invoke-AIOUupExternalProcess -FilePath $ExpandExe -ArgumentString $extArgs -TempDir $logDir -CancelCheck $CancelCheck
        if ($extRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
        if ($extRes.ExitCode -ne 0) {
            Write-AIOUupLog -LogLevel WARN -Message "Failed to expand embedded SSU '$($best.SsuName)' from '$($best.MsuPath)' (exit $($extRes.ExitCode))."
            return $null
        }
    }

    $outPath = Join-Path -Path $DestinationDir -ChildPath $best.SsuName
    if (-not (Test-Path -LiteralPath $outPath -PathType Leaf)) { return $null }
    return [pscustomobject]@{
        FileName = $best.SsuName
        FullPath = $outPath
        Source   = $best.MsuPath
        Score    = $best.Score
    }
}

function Test-AIOUupIsUpdatesRepoFile {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$FileName)

    if ([string]::IsNullOrWhiteSpace($FileName)) { return $false }
    $leaf = [System.IO.Path]::GetFileName($FileName.Trim())
    if ([string]::IsNullOrWhiteSpace($leaf)) { return $false }
    if ($leaf -ieq 'uup-manifest.json') { return $false }
    if ($leaf -match '(?i)\.(part|tmp|esd|wim)$') { return $false }

    $ext = [System.IO.Path]::GetExtension($leaf).ToLowerInvariant()
    if ($ext -eq '.msu' -or $ext -eq '.psf') { return $true }
    if ($leaf -match '(?i)^(AggregatedMetadata|DesktopDeployment|CompDB)') { return $true }
    if ($ext -eq '.cab') {
        $isUpdateCab = ($leaf -match '(?i)(kb\d+|(^|[-_\.])(ssu|servicing[-_.]?stack|safe[-_.]?os|winre|setup[-_.]?du|setup[-_.]?dynamic|media[-_.]?du|criticaloobe|oobe[-_.]?update|enablement|rollup|cumulative|ndp\d+|dotnet|netfx4|defender|mpam|esu|secureboot)([-_\.]|$)|AggregatedMetadata|DesktopDeployment|CompDB)')
        if ($isUpdateCab) { return $true }
        $isBaseRefCab = ($leaf -match '(?i)(^FoDMetadata|^Microsoft-Windows-|^Microsoft-OneCore-|^OpenSSH-|^Windows-Defender-ApplicationGuard|^Windows-SenseClient|-FoD-|-OnDemand-|-LanguageFeatures-|-LanguagePack-|~31bf3856ad364e35~)')
        return (-not $isBaseRefCab)
    }
    return $false
}

function New-AIOUupUpdatesRepoStage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$SourceUupDir,
        [Parameter(Mandatory = $true)][string]$StagingRoot,
        [string]$FolderName = 'uup_updates_repo'
    )

    if (-not (Test-Path -LiteralPath $SourceUupDir -PathType Container)) {
        throw (Get-AIOUupText -Key 'descargaiso.err_file_missing' -FormatArgs @($SourceUupDir) -Fallback "UUP folder does not exist: $SourceUupDir")
    }
    if (-not (Test-Path -LiteralPath $StagingRoot -PathType Container)) {
        New-Item -Path $StagingRoot -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    $repoDir = Join-Path -Path $StagingRoot -ChildPath $FolderName
    if (Test-Path -LiteralPath $repoDir -PathType Container) {
        Remove-Item -LiteralPath $repoDir -Recurse -Force -ErrorAction Stop
    }
    New-Item -Path $repoDir -ItemType Directory -Force -ErrorAction Stop | Out-Null

    $stagedFiles = New-Object 'System.Collections.Generic.List[string]'
    $hardLinkCount = 0
    $copyCount = 0

    $sourceFiles = @(Get-ChildItem -LiteralPath $SourceUupDir -File -ErrorAction SilentlyContinue | Sort-Object -Property Name)
    foreach ($fi in $sourceFiles) {
        if (-not (Test-AIOUupIsUpdatesRepoFile -FileName $fi.Name)) { continue }
        $dstPath = Join-Path -Path $repoDir -ChildPath $fi.Name
        if (-not (Test-AIOUupPathUnderRoot -CandidatePath $dstPath -RootDir $repoDir)) { continue }

        $linked = $false
        try {
            New-Item -ItemType HardLink -Path $dstPath -Value $fi.FullName -ErrorAction Stop | Out-Null
            $linked = $true
            $hardLinkCount++
        } catch {
            $linked = $false
        }
        if (-not $linked) {
            Copy-Item -LiteralPath $fi.FullName -Destination $dstPath -Force -ErrorAction Stop
            $copyCount++
        }
        [void]$stagedFiles.Add($fi.Name)
    }

    return [pscustomobject]@{
        RepoDir       = $repoDir
        FileCount     = $stagedFiles.Count
        Files         = [string[]]$stagedFiles.ToArray()
        HardLinkCount = $hardLinkCount
        CopyCount     = $copyCount
    }
}

function Test-AIOUupIsBlockedWin10Build {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Build = '',
        [AllowEmptyString()][string]$Version = '',
        [AllowEmptyString()][string]$Title = '',
        [AllowNull()]$BuildItem = $null,
        [AllowEmptyString()][string]$UupDir = ''
    )

    # Retired: Windows 10 22H2+ UUP builds are now serviced offline via Modulo-Actualizaciones.ps1
    # (including automatic offline ESU preparation when applicable).
    return $false
}

function Get-AIOUupBlockedWin10Message {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Label = 'Windows 10 22H2+')

    $effectiveLabel = if ([string]::IsNullOrWhiteSpace($Label)) { 'Windows 10 22H2+' } else { $Label.Trim() }
    $fallback = "UUP image generation and update integration for Windows 10 22H2 or later ($effectiveLabel) is temporarily blocked. Download Base (MCT ESD), use 'Download Updates', and integrate them using the Updates module in AdminImagenOffline."
    return (Get-AIOUupText -Key 'descargaiso.msg_uup_win10_blocked' -FormatArgs @($effectiveLabel) -Fallback $fallback)
}

function Invoke-AIOUupApplyMetadataTemplates {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$WimPath,
        [Parameter(Mandatory = $true)][string]$WimlibPath,
        [string]$TempDir = ''
    )

    try {
        $metaFn = Get-Command -Name 'Invoke-AIOWimApplyMetadataTemplates' -CommandType Function -ErrorAction SilentlyContinue
        if ($null -eq $metaFn) {
            $metaComunPath = Join-Path -Path $PSScriptRoot -ChildPath 'Metadata-Comun.ps1'
            if (-not (Test-Path -LiteralPath $metaComunPath -PathType Leaf)) {
                Write-AIOUupLog -LogLevel WARN -Message "Metadata-Comun.ps1 not found at '$metaComunPath'; skipping automatic metadata normalization."
                return $null
            }
            . $metaComunPath
        }

        $metaRes = Invoke-AIOWimApplyMetadataTemplates -WimPath $WimPath -WimlibPath $WimlibPath -TempDir $TempDir
        if ($null -eq $metaRes) {
            Write-AIOUupLog -LogLevel WARN -Message "Automatic metadata normalization returned no result for '$WimPath'."
            return $null
        }
        $appliedStr = if ($metaRes.AppliedIndexes.Count -gt 0) { $metaRes.AppliedIndexes -join ',' } else { 'none' }
        $skippedStr = if ($metaRes.SkippedIndexes.Count -gt 0) { $metaRes.SkippedIndexes -join ',' } else { 'none' }
        if ($metaRes.Success) {
            Write-AIOUupLog -LogLevel INFO -Message "Automatic metadata templates applied to '$WimPath' (Applied=$($metaRes.AppliedCount) [$appliedStr], Skipped=$($metaRes.SkippedCount) [$skippedStr])."
        } else {
            Write-AIOUupLog -LogLevel WARN -Message "Automatic metadata templates completed with warnings on '$WimPath' (Applied=$($metaRes.AppliedCount) [$appliedStr], Skipped=$($metaRes.SkippedCount) [$skippedStr], Errors=$($metaRes.Errors -join ' | '))."
        }
        return $metaRes
    } catch {
        Write-AIOUupLog -LogLevel WARN -Message "Automatic metadata template normalization failed on '$WimPath': $($_.Exception.Message)"
        return $null
    }
}

function Select-AIOUupTargetEditionEsds {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object[]]$EditionEsds,
        [string[]]$SelectedEditions = @(),
        [string]$Language = '',
        [string]$FallbackManifestLanguage = ''
    )

    $wantedEditions = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($ed in @($SelectedEditions)) {
        if (-not [string]::IsNullOrWhiteSpace([string]$ed)) {
            [void]$wantedEditions.Add(([string]$ed).Trim().ToLowerInvariant())
        }
    }

    $candidates = @()
    if ($wantedEditions.Count -gt 0) {
        $candidates = @($EditionEsds | Where-Object {
            $fn = [string]$_.FileName
            $prefix = ($fn -split '_')[0].ToLowerInvariant()
            $baseNoExt = [System.IO.Path]::GetFileNameWithoutExtension($fn).ToLowerInvariant()
            $wantedEditions.Contains($prefix) -or $wantedEditions.Contains($baseNoExt)
        })
        if ($candidates.Count -eq 0) {
            # Fallback to all discovered edition ESDs if selection matched edition IDs inside a multi-edition ESD
            $candidates = @($EditionEsds)
        }
    } else {
        $candidates = @($EditionEsds)
    }

    $effectiveLang = if (-not [string]::IsNullOrWhiteSpace($Language)) {
        $Language.Trim().ToLowerInvariant()
    } elseif (-not [string]::IsNullOrWhiteSpace($FallbackManifestLanguage)) {
        $FallbackManifestLanguage.Trim().ToLowerInvariant()
    } else {
        ''
    }

    if (-not [string]::IsNullOrWhiteSpace($effectiveLang)) {
        $langPattern = '(?i)_' + [regex]::Escape($effectiveLang) + '\.esd$'
        $langFiltered = @($candidates | Where-Object { ([string]$_.FileName) -match $langPattern })
        if ($langFiltered.Count -gt 0) {
            $candidates = $langFiltered
        }
    }

    # Safeguard: if multiple locale-suffixed ESDs share the same edition prefix (e.g. core_es-es.esd + core_es-mx.esd), keep only the first
    $seenPrefixes = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $deduped = New-Object 'System.Collections.Generic.List[object]'
    foreach ($cand in $candidates) {
        $fn = [string]$cand.FileName
        if ($fn -match '^(?<prefix>.+)_(?<lang>[A-Za-z]{2,3}(?:-[A-Za-z]{4})?-[A-Za-z]{2,5})\.esd$') {
            $pfx = $matches['prefix'].ToLowerInvariant()
            if (-not $seenPrefixes.Add($pfx)) {
                continue
            }
        }
        [void]$deduped.Add($cand)
    }

    return @($deduped.ToArray())
}

function Invoke-AIOUupComposeImage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$UupDir,
        [string[]]$SelectedEditions = @(),
        [Parameter(Mandatory = $true)][string]$OutputPath,
        [ValidateSet('ISO', 'Folder')][string]$OutputFormat = 'ISO',
        [ValidateSet('WIM', 'ESD')][string]$InstallFormat = 'WIM',
        [string]$VolumeLabel = '',
        [string]$Build = '',
        [string]$Version = '',
        [string]$Title = '',
        [string]$Language = '',
        [switch]$KeepAllMediaLanguages,
        [bool]$IntegrateUpdates = $true,
        [switch]$IntegrateNetFx3,
        [string]$SxsSourcePath = '',
        [switch]$SkipMetadataTemplates,
        [switch]$OpenOutputWhenDone,
        [string]$WimlibPath = '',
        [string]$OscdimgPath = '',
        [string]$WorkingRoot = '',
        [scriptblock]$ProgressCallback = $null,
        [scriptblock]$CancelCheck = $null
    )

    $composeProgressCallback = $ProgressCallback
    $composeCancelCheck = $CancelCheck

    $emitProgress = {
        param([string]$Phase, [double]$Percent, [string]$Message)
        if ($null -ne $composeProgressCallback) {
            $clamped = [Math]::Max(0.0, [Math]::Min(100.0, $Percent))
            try {
                & $composeProgressCallback ([pscustomobject]@{
                    Phase           = $Phase
                    BytesDownloaded = 0L
                    TotalBytes      = 0L
                    Percent         = [Math]::Round($clamped, 1)
                    SpeedMBps       = 0.0
                    Message         = $Message
                })
            } catch {}
        }
    }

    $throwIfCancelled = {
        if (Test-AIOUupCancelRequested -CancelCheck $composeCancelCheck) {
            throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.'))
        }
    }

    if (-not (Test-Path -LiteralPath $UupDir -PathType Container)) {
        throw (Get-AIOUupText -Key 'descargaiso.err_file_missing' -FormatArgs @($UupDir) -Fallback "UUP folder does not exist: $UupDir")
    }

    $fullUupDir = [System.IO.Path]::GetFullPath($UupDir)
    $plan = Resolve-AIOUupPackagePlan -DirectoryPath $fullUupDir
    if ($plan.EditionEsds.Count -eq 0) {
        throw (Get-AIOUupText -Key 'descargaiso.uup_err_no_edition_esd' -FormatArgs @($fullUupDir) -Fallback "No base edition ESD files were found in the UUP folder: $fullUupDir")
    }

    $wimlibExe = Resolve-AIOUupToolPath -Tool 'wimlib' -OverridePath $WimlibPath
    if ([string]::IsNullOrWhiteSpace($wimlibExe)) {
        throw (Get-AIOUupText -Key 'descargaiso.err_no_wimlib' -Fallback 'Tools\wimlib\wimlib-imagex.exe was not found.')
    }

    $oscdimgExe = ''
    if ($OutputFormat -eq 'ISO') {
        $oscdimgExe = Resolve-AIOUupToolPath -Tool 'oscdimg' -OverridePath $OscdimgPath
        if ([string]::IsNullOrWhiteSpace($oscdimgExe)) {
            throw (Get-AIOUupText -Key 'descargaiso.err_no_oscdimg' -Fallback 'Tools\oscdimg.exe was not found.')
        }
    }

    $fullOutputPath = [System.IO.Path]::GetFullPath($OutputPath)
    if ($OutputFormat -eq 'Folder' -and $fullOutputPath -match '^[A-Za-z]:\\?$') {
        throw (Get-AIOUupText -Key 'descargaiso.err_invalid_dest_folder' -FormatArgs @($fullOutputPath) -Fallback "Invalid destination folder: $fullOutputPath")
    }

    # Filter edition ESDs by requested EditionIds/names and target language (with manifest fallback & prefix dedup)
    $manifestLang = ''
    if ([string]::IsNullOrWhiteSpace($Language)) {
        try {
            $localMan = Read-AIOUupLocalManifest -BuildDir $fullUupDir
            if ($null -ne $localMan) {
                $manifestLang = ([string](Get-AIOUupPropertyValue -Object $localMan -Name 'Language' -Default '')).Trim()
            }
        } catch {
            $manifestLang = ''
        }
    }

    $targetEditionEsds = @(Select-AIOUupTargetEditionEsds -EditionEsds $plan.EditionEsds -SelectedEditions $SelectedEditions -Language $Language -FallbackManifestLanguage $manifestLang)
    if ($targetEditionEsds.Count -eq 0) {
        throw (Get-AIOUupText -Key 'descargaiso.uup_err_no_edition_esd' -FormatArgs @($fullUupDir) -Fallback "No base edition ESD files matched the selection in: $fullUupDir")
    }

    $baseEsd = $targetEditionEsds[0]
    $baseEsdPath = Join-Path -Path $fullUupDir -ChildPath $baseEsd.FileName

    $baseWorkRoot = if (-not [string]::IsNullOrWhiteSpace($WorkingRoot)) {
        [System.IO.Path]::GetFullPath($WorkingRoot)
    } else {
        $parentOut = Split-Path -Path $fullOutputPath -Parent
        if (-not [string]::IsNullOrWhiteSpace($parentOut) -and (Test-Path -LiteralPath $parentOut -PathType Container)) {
            $parentOut
        } else {
            [System.IO.Path]::GetTempPath()
        }
    }

    $stagingDir = Join-Path -Path $baseWorkRoot -ChildPath ('_AIO_UUP_Stage_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    $mediaDir = Join-Path -Path $stagingDir -ChildPath 'media'
    $mountDir = Join-Path -Path $stagingDir -ChildPath 'mount_uup'
    $logTempDir = Join-Path -Path $stagingDir -ChildPath 'logs'
    $isoTmpPath = if ($OutputFormat -eq 'ISO') { "$fullOutputPath.tmp" } else { '' }
    $dismScratch = ''
    $imageMounted = $false
    $netFx3Skipped = $false
    $netFx3Applied = $false
    $updatesApplied = 0
    $exportedEditions = New-Object 'System.Collections.Generic.List[string]'
    $cancelled = $false

    try {
        New-Item -Path $mediaDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
        New-Item -Path $logTempDir -ItemType Directory -Force -ErrorAction Stop | Out-Null

        Write-AIOUupLog -LogLevel ACTION -Message "UUP compose start: UupDir='$fullUupDir' BaseEsd='$($baseEsd.FileName)' EditionEsds=$($targetEditionEsds.Count) Format=$OutputFormat Install=$InstallFormat IntegrateUpdates=$IntegrateUpdates NetFx3=$IntegrateNetFx3 Out='$fullOutputPath'"

        # 0. Pack UUP reference CABs (FoD, Languages, VBSCRIPT, WebView, drivers, FoDMetadata) into a temporary uncompressed ref WIM
        $expandExe = Join-Path -Path $env:SystemRoot -ChildPath 'System32\expand.exe'
        $cabRefWimPath = Join-Path -Path $stagingDir -ChildPath 'uup_cab_refs.wim'
        $cabExtractDir = Join-Path -Path $stagingDir -ChildPath 'cab_refs'

        if ($plan.ReferenceCabs.Count -gt 0 -and (Test-Path -LiteralPath $expandExe -PathType Leaf)) {
            New-Item -Path $cabExtractDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
            $cabCount = $plan.ReferenceCabs.Count
            $extractedCabs = 0
            for ($cIdx = 0; $cIdx -lt $cabCount; $cIdx++) {
                & $throwIfCancelled
                $cabEntry = $plan.ReferenceCabs[$cIdx]
                $cabFullPath = Join-Path -Path $fullUupDir -ChildPath $cabEntry.FileName
                $subDir = Join-Path -Path $cabExtractDir -ChildPath ('c{0:D4}' -f ($cIdx + 1))
                New-Item -Path $subDir -ItemType Directory -Force -ErrorAction Stop | Out-Null

                $pct = 1.0 + (($cIdx * 5.0) / [Math]::Max(1, $cabCount))
                & $emitProgress 'PrepareRefs' $pct ("Preparing UUP reference packages ($($cIdx + 1)/$cabCount): $($cabEntry.FileName)")

                $expCabArgs = ('-F:* {0} {1}' -f (Format-AIOUupWindowsArg $cabFullPath), (Format-AIOUupWindowsArg $subDir))
                $ecRes = Invoke-AIOUupExternalProcess -FilePath $expandExe -ArgumentString $expCabArgs -TempDir $logTempDir -CancelCheck $CancelCheck
                if ($ecRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
                if ($ecRes.ExitCode -ne 0) {
                    Write-AIOUupLog -LogLevel WARN -Message "expand.exe returned $($ecRes.ExitCode) for reference CAB '$($cabEntry.FileName)'; continuing."
                } else {
                    $extractedCabs++
                }
            }

            $anyRefFiles = @(Get-ChildItem -LiteralPath $cabExtractDir -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 1)
            if ($anyRefFiles.Count -gt 0) {
                & $throwIfCancelled
                & $emitProgress 'PrepareRefs' 6 ("Indexing UUP reference CAB blobs ($extractedCabs/$cabCount)...")
                $capArgs = ('capture {0} {1} "UUPCabRefs" --compress=none --no-acls' -f (Format-AIOUupWindowsArg $cabExtractDir), (Format-AIOUupWindowsArg $cabRefWimPath))
                $capRes = Invoke-AIOUupExternalProcess -FilePath $wimlibExe -ArgumentString $capArgs -TempDir $logTempDir -CancelCheck $CancelCheck
                if ($capRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
                if ($capRes.ExitCode -ne 0) {
                    $detail = Format-AIOUupCompactProcessError -StdOut $capRes.StdOut -StdErr $capRes.StdErr
                    throw (Get-AIOUupText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($capRes.ExitCode, $detail) -Fallback "wimlib-imagex capture (ref CABs) failed ($($capRes.ExitCode)): $detail")
                }
            }

            if (Test-Path -LiteralPath $cabExtractDir) {
                Remove-Item -LiteralPath $cabExtractDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        $refParts = New-Object 'System.Collections.Generic.List[string]'
        [void]$refParts.Add((Format-AIOUupWindowsArg ('--ref=' + (Join-Path -Path $fullUupDir -ChildPath '*.esd'))))
        if ($plan.ReferenceWims.Count -gt 0) {
            [void]$refParts.Add((Format-AIOUupWindowsArg ('--ref=' + (Join-Path -Path $fullUupDir -ChildPath '*.wim'))))
        }
        if (Test-Path -LiteralPath $cabRefWimPath -PathType Leaf) {
            [void]$refParts.Add((Format-AIOUupWindowsArg ('--ref=' + $cabRefWimPath)))
        }
        $refArgs = ($refParts.ToArray() -join ' ')

        # 1. Extract setup media (index 1 of base edition ESD with full --ref)
        & $throwIfCancelled
        $applyArgs = ('apply {0} 1 {1} {2} --no-acls' -f (Format-AIOUupWindowsArg $baseEsdPath), (Format-AIOUupWindowsArg $mediaDir), $refArgs)
        & $emitProgress 'ExtractMedia' 2 (Get-AIOUupText -Key 'descargaiso.status_composing_extract' -FormatArgs @(0) -Fallback 'Extracting setup media (index 1): 0%')
        $applyRes = Invoke-AIOUupExternalProcess -FilePath $wimlibExe -ArgumentString $applyArgs -TempDir $logTempDir -CancelCheck $CancelCheck -OnOutputProgress {
            param($p)
            & $emitProgress 'ExtractMedia' (2 + ($p * 0.08)) (Get-AIOUupText -Key 'descargaiso.status_composing_extract' -FormatArgs @($p) -Fallback "Extracting setup media (index 1): $p%")
        }
        if ($applyRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
        if ($applyRes.ExitCode -ne 0) {
            $detail = Format-AIOUupCompactProcessError -StdOut $applyRes.StdOut -StdErr $applyRes.StdErr
            throw (Get-AIOUupText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($applyRes.ExitCode, $detail) -Fallback "wimlib-imagex apply failed ($($applyRes.ExitCode)): $detail")
        }

        $sourcesDir = Join-Path -Path $mediaDir -ChildPath 'sources'
        if (-not (Test-Path -LiteralPath $sourcesDir -PathType Container)) {
            New-Item -Path $sourcesDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
        }

        $explicitLangs = if (-not [string]::IsNullOrWhiteSpace($Language)) { @($Language.Trim()) } else { @() }
        if (-not $KeepAllMediaLanguages) {
            $pruneRes = Remove-AIOUupExtraMediaLanguageFolders -MediaDir $mediaDir -ExplicitLanguages $explicitLangs
            if ($pruneRes.RemovedCount -gt 0) {
                Write-AIOUupLog -LogLevel INFO -Message "Pruned $($pruneRes.RemovedCount) extra media language folder(s); kept: $($pruneRes.KeptLanguages -join ', ')."
            }
        }

        # 2. Inspect base ESD layout to distinguish 3-index UUP ESD vs 4+-index MCT/Hybrid ESD
        & $throwIfCancelled
        $baseInfoArgs = ('info {0}' -f (Format-AIOUupWindowsArg $baseEsdPath))
        $baseInfoRes = Invoke-AIOUupExternalProcess -FilePath $wimlibExe -ArgumentString $baseInfoArgs -TempDir $logTempDir -CancelCheck $CancelCheck
        if ($baseInfoRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
        if ($baseInfoRes.ExitCode -ne 0) {
            $detail = Format-AIOUupCompactProcessError -StdOut $baseInfoRes.StdOut -StdErr $baseInfoRes.StdErr
            throw (Get-AIOUupText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($baseInfoRes.ExitCode, $detail) -Fallback "wimlib-imagex info failed ($($baseInfoRes.ExitCode)): $detail")
        }
        $baseImages = @(ConvertFrom-AIOUupWimlibInfoFallback -OutputText $baseInfoRes.StdOut -MinIndex 1)
        $idx2 = $baseImages | Where-Object { $_.Index -eq 2 } | Select-Object -First 1
        $idx3 = $baseImages | Where-Object { $_.Index -eq 3 } | Select-Object -First 1
        $idx3IsWinPE = ($null -ne $idx3) -and ([string]::Equals([string]$idx3.EditionId, 'WindowsPE', [System.StringComparison]::OrdinalIgnoreCase) -or ([string]$idx3.Name -match '(?i)(Windows\s+Setup|Windows\s+PE|Recovery\s+Environment)'))
        $archLabel = if ($null -ne $idx2 -and -not [string]::IsNullOrWhiteSpace([string]$idx2.Architecture)) { [string]$idx2.Architecture } else { 'x64' }

        # Build sources\boot.wim OUTSIDE media\sources first to prevent self-recursion during update
        $bootWimPath = Join-Path -Path $sourcesDir -ChildPath 'boot.wim'
        $stageBootWimPath = Join-Path -Path $stagingDir -ChildPath 'boot.wim'
        $winreWimPath = ''
        if (Test-Path -LiteralPath $bootWimPath -PathType Leaf) {
            Remove-Item -LiteralPath $bootWimPath -Force -ErrorAction Stop
        }

        if (-not $idx3IsWinPE) {
            # Branch A: Standard 3-index UUP ESD (#1 Setup Media, #2 WinRE/WinPE, #3+ OS Edition)
            Write-AIOUupLog -LogLevel INFO -Message "Detected 3-index UUP ESD layout in '$($baseEsd.FileName)' (arch=$archLabel)."
            $winreWimPath = Join-Path -Path $stagingDir -ChildPath 'winre.wim'

            & $emitProgress 'ExportBoot' 10 (Get-AIOUupText -Key 'descargaiso.status_composing_boot' -FormatArgs @(0) -Fallback 'Exporting winre.wim / sources\boot.wim: 0%')
            $wrArgs = ('export {0} 2 {1} {2} --compress=LZX --boot' -f (Format-AIOUupWindowsArg $baseEsdPath), (Format-AIOUupWindowsArg $winreWimPath), $refArgs)
            $wrRes = Invoke-AIOUupExternalProcess -FilePath $wimlibExe -ArgumentString $wrArgs -TempDir $logTempDir -CancelCheck $CancelCheck -OnOutputProgress {
                param($p)
                & $emitProgress 'ExportBoot' (10 + ($p * 0.04)) (Get-AIOUupText -Key 'descargaiso.status_composing_boot' -FormatArgs @($p) -Fallback "Exporting winre.wim: $p%")
            }
            if ($wrRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
            if ($wrRes.ExitCode -ne 0) {
                $detail = Format-AIOUupCompactProcessError -StdOut $wrRes.StdOut -StdErr $wrRes.StdErr
                throw (Get-AIOUupText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($wrRes.ExitCode, $detail) -Fallback "wimlib-imagex winre export failed ($($wrRes.ExitCode)): $detail")
            }

            & $throwIfCancelled
            $pe1Args = ('export {0} 1 {1} --compress=LZX' -f (Format-AIOUupWindowsArg $winreWimPath), (Format-AIOUupWindowsArg $stageBootWimPath))
            $pe1Res = Invoke-AIOUupExternalProcess -FilePath $wimlibExe -ArgumentString $pe1Args -TempDir $logTempDir -CancelCheck $CancelCheck -OnOutputProgress {
                param($p)
                & $emitProgress 'ExportBoot' (14 + ($p * 0.02)) (Get-AIOUupText -Key 'descargaiso.status_composing_boot' -FormatArgs @($p) -Fallback "Building boot.wim (index 1 - WinPE): $p%")
            }
            if ($pe1Res.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
            if ($pe1Res.ExitCode -ne 0) {
                $detail = Format-AIOUupCompactProcessError -StdOut $pe1Res.StdOut -StdErr $pe1Res.StdErr
                throw (Get-AIOUupText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($pe1Res.ExitCode, $detail) -Fallback "wimlib-imagex boot index 1 export failed ($($pe1Res.ExitCode)): $detail")
            }

            $pe1UpdArgs = ('update {0} 1 --command="delete --force /Windows/System32/winpeshl.ini"' -f (Format-AIOUupWindowsArg $stageBootWimPath))
            $pe1UpdRes = Invoke-AIOUupExternalProcess -FilePath $wimlibExe -ArgumentString $pe1UpdArgs -TempDir $logTempDir -CancelCheck $CancelCheck
            if ($pe1UpdRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
            if ($pe1UpdRes.ExitCode -ne 0) {
                Write-AIOUupLog -LogLevel WARN -Message "boot.wim index 1 winpeshl.ini delete returned $($pe1UpdRes.ExitCode)."
            }

            $pe1Name = "Microsoft Windows PE ($archLabel)"
            $pe1InfoArgs = ('info {0} 1 {1} {1} --image-property FLAGS=9' -f (Format-AIOUupWindowsArg $stageBootWimPath), (Format-AIOUupWindowsArg $pe1Name))
            $pe1InfoRes = Invoke-AIOUupExternalProcess -FilePath $wimlibExe -ArgumentString $pe1InfoArgs -TempDir $logTempDir -CancelCheck $CancelCheck
            if ($pe1InfoRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
            if ($pe1InfoRes.ExitCode -ne 0) {
                $detail = Format-AIOUupCompactProcessError -StdOut $pe1InfoRes.StdOut -StdErr $pe1InfoRes.StdErr
                throw (Get-AIOUupText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($pe1InfoRes.ExitCode, $detail) -Fallback "wimlib-imagex boot index 1 info failed ($($pe1InfoRes.ExitCode)): $detail")
            }

            & $throwIfCancelled
            $pe2Args = ('export {0} 1 {1} --compress=LZX --boot' -f (Format-AIOUupWindowsArg $winreWimPath), (Format-AIOUupWindowsArg $stageBootWimPath))
            $pe2Res = Invoke-AIOUupExternalProcess -FilePath $wimlibExe -ArgumentString $pe2Args -TempDir $logTempDir -CancelCheck $CancelCheck -OnOutputProgress {
                param($p)
                & $emitProgress 'ExportBoot' (16 + ($p * 0.02)) (Get-AIOUupText -Key 'descargaiso.status_composing_boot' -FormatArgs @($p) -Fallback "Building boot.wim (index 2 - Setup): $p%")
            }
            if ($pe2Res.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
            if ($pe2Res.ExitCode -ne 0) {
                $detail = Format-AIOUupCompactProcessError -StdOut $pe2Res.StdOut -StdErr $pe2Res.StdErr
                throw (Get-AIOUupText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($pe2Res.ExitCode, $detail) -Fallback "wimlib-imagex boot index 2 export failed ($($pe2Res.ExitCode)): $detail")
            }

            $winpeshlPath = Join-Path -Path $stagingDir -ChildPath 'winpeshl.ini'
            [System.IO.File]::WriteAllText($winpeshlPath, "[LaunchApps]`r`n%SYSTEMDRIVE%\setup.exe`r`n", [System.Text.UTF8Encoding]::new($false))

            $pe2Cmds = New-Object 'System.Collections.Generic.List[string]'
            [void]$pe2Cmds.Add('delete --force /Windows/System32/winpeshl.ini')
            [void]$pe2Cmds.Add("add '$($winpeshlPath.Replace("'", "''"))' '/Windows/System32/winpeshl.ini'")
            $rootSetupExe = Join-Path -Path $mediaDir -ChildPath 'setup.exe'
            if (Test-Path -LiteralPath $rootSetupExe -PathType Leaf) {
                [void]$pe2Cmds.Add("add '$($rootSetupExe.Replace("'", "''"))' '/setup.exe'")
            }
            [void]$pe2Cmds.Add("add '$($sourcesDir.Replace("'", "''"))' '/sources'")

            foreach ($cmdStr in $pe2Cmds) {
                & $throwIfCancelled
                $pe2UpdArgs = ('update {0} 2 {1}' -f (Format-AIOUupWindowsArg $stageBootWimPath), (Format-AIOUupWindowsArg ('--command=' + $cmdStr)))
                $pe2UpdRes = Invoke-AIOUupExternalProcess -FilePath $wimlibExe -ArgumentString $pe2UpdArgs -TempDir $logTempDir -CancelCheck $CancelCheck
                if ($pe2UpdRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
                if ($pe2UpdRes.ExitCode -ne 0) {
                    $detail = Format-AIOUupCompactProcessError -StdOut $pe2UpdRes.StdOut -StdErr $pe2UpdRes.StdErr
                    throw (Get-AIOUupText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($pe2UpdRes.ExitCode, $detail) -Fallback "wimlib-imagex boot index 2 update failed ($($pe2UpdRes.ExitCode)): $detail")
                }
            }

            $pe2Name = "Microsoft Windows Setup ($archLabel)"
            $pe2InfoArgs = ('info {0} 2 {1} {1} --image-property FLAGS=2' -f (Format-AIOUupWindowsArg $stageBootWimPath), (Format-AIOUupWindowsArg $pe2Name))
            $pe2InfoRes = Invoke-AIOUupExternalProcess -FilePath $wimlibExe -ArgumentString $pe2InfoArgs -TempDir $logTempDir -CancelCheck $CancelCheck
            if ($pe2InfoRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
            if ($pe2InfoRes.ExitCode -ne 0) {
                $detail = Format-AIOUupCompactProcessError -StdOut $pe2InfoRes.StdOut -StdErr $pe2InfoRes.StdErr
                throw (Get-AIOUupText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($pe2InfoRes.ExitCode, $detail) -Fallback "wimlib-imagex boot index 2 info failed ($($pe2InfoRes.ExitCode)): $detail")
            }

            Move-Item -LiteralPath $stageBootWimPath -Destination $bootWimPath -Force -ErrorAction Stop
        } else {
            # Branch B: 4+-index MCT/Hybrid ESD (#2 = WinPE, #3 = Setup)
            Write-AIOUupLog -LogLevel INFO -Message "Detected 4+-index hybrid/MCT ESD layout in '$($baseEsd.FileName)' (arch=$archLabel)."
            foreach ($bootStep in @(
                @{ Index = 2; BootFlag = '';        BasePct = 10; SpanPct = 4 },
                @{ Index = 3; BootFlag = ' --boot'; BasePct = 14; SpanPct = 4 }
            )) {
                & $throwIfCancelled
                $bootArgs = ('export {0} {1} {2} {3} --compress=LZX{4}' -f (Format-AIOUupWindowsArg $baseEsdPath), $bootStep.Index, (Format-AIOUupWindowsArg $bootWimPath), $refArgs, $bootStep.BootFlag)
                $bootRes = Invoke-AIOUupExternalProcess -FilePath $wimlibExe -ArgumentString $bootArgs -TempDir $logTempDir -CancelCheck $CancelCheck -OnOutputProgress {
                    param($p)
                    & $emitProgress 'ExportBoot' ($bootStep.BasePct + ($p * $bootStep.SpanPct / 100.0)) (Get-AIOUupText -Key 'descargaiso.status_composing_boot' -FormatArgs @($p) -Fallback "Exporting sources\boot.wim (indexes 2 & 3): $p%")
                }
                if ($bootRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
                if ($bootRes.ExitCode -ne 0) {
                    $detail = Format-AIOUupCompactProcessError -StdOut $bootRes.StdOut -StdErr $bootRes.StdErr
                    throw (Get-AIOUupText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($bootRes.ExitCode, $detail) -Fallback "wimlib-imagex boot export failed ($($bootRes.ExitCode)): $detail")
                }
            }
        }

        # 3. Discover OS edition indexes (index 3+ excluding WindowsPE/Setup/Recovery) across each target edition ESD
        $exportQueue = New-Object 'System.Collections.Generic.List[object]'
        $seenImageNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($edEsd in $targetEditionEsds) {
            & $throwIfCancelled
            $esdFullPath = Join-Path -Path $fullUupDir -ChildPath $edEsd.FileName
            $infoArgs = ('info {0}' -f (Format-AIOUupWindowsArg $esdFullPath))
            $infoRes = Invoke-AIOUupExternalProcess -FilePath $wimlibExe -ArgumentString $infoArgs -TempDir $logTempDir -CancelCheck $CancelCheck
            if ($infoRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
            if ($infoRes.ExitCode -ne 0) {
                $detail = Format-AIOUupCompactProcessError -StdOut $infoRes.StdOut -StdErr $infoRes.StdErr
                throw (Get-AIOUupText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($infoRes.ExitCode, $detail) -Fallback "wimlib-imagex info failed ($($infoRes.ExitCode)): $detail")
            }
            $edList = @(ConvertFrom-AIOUupWimlibInfoFallback -OutputText $infoRes.StdOut -MinIndex 2)
            foreach ($edInfo in $edList) {
                if ($edInfo.Index -lt 3) { continue }
                if ([string]::Equals([string]$edInfo.EditionId, 'WindowsPE', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
                if ([string]$edInfo.Name -match '(?i)^(Windows Setup Media|Microsoft Windows (PE|Setup|Recovery))') { continue }
                $edLabel = if (-not [string]::IsNullOrWhiteSpace($edInfo.Name)) { $edInfo.Name } else { $edEsd.FileName }
                if (-not $seenImageNames.Add($edLabel)) {
                    Write-AIOUupLog -LogLevel WARN -Message "Skipping duplicate WIM image name '$edLabel' from '$($edEsd.FileName)' (index $($edInfo.Index))."
                    continue
                }
                [void]$exportQueue.Add([pscustomobject]@{
                    EsdPath   = $esdFullPath
                    FileName  = $edEsd.FileName
                    Index     = [int]$edInfo.Index
                    EditionId = [string]$edInfo.EditionId
                    Name      = $edLabel
                })
            }
        }

        if ($exportQueue.Count -eq 0) {
            throw (Get-AIOUupText -Key 'descargaiso.err_no_indexes' -Fallback 'No exportable OS edition indexes (index 3+) were found.')
        }

        # 4. Determine delegated updates workload, WinRE injection, and optional .NET Framework 3.5
        $hasUpdateCandidates = $false
        if ($IntegrateUpdates) {
            $candRepoFiles = @(Get-ChildItem -LiteralPath $fullUupDir -File -ErrorAction SilentlyContinue | Where-Object {
                Test-AIOUupIsUpdatesRepoFile -FileName $_.Name
            })
            $hasUpdateCandidates = ($candRepoFiles.Count -gt 0)
        }

        $effectiveSxs = ''
        $doNetFx3 = $false
        if ($IntegrateNetFx3) {
            $effectiveSxs = Resolve-AIOUupSxsSource -ExplicitPath $SxsSourcePath -MediaDir $mediaDir
            if (-not [string]::IsNullOrWhiteSpace($effectiveSxs)) {
                $doNetFx3 = $true
                Write-AIOUupLog -LogLevel INFO -Message "NetFx3 SxS source detected: $effectiveSxs"
            } else {
                $netFx3Skipped = $true
                $skipMsg = Get-AIOUupText -Key 'descargaiso.status_netfx3_skipped' -Fallback 'Warning: No valid SxS source found; continuing without .NET 3.5.'
                Write-AIOUupLog -LogLevel WARN -Message $skipMsg
                & $emitProgress 'NetFx3Skipped' 29 $skipMsg
            }
        }

        $hasWinreToInject = (-not [string]::IsNullOrWhiteSpace($winreWimPath) -and (Test-Path -LiteralPath $winreWimPath -PathType Leaf))
        $needsWimStage = ($hasUpdateCandidates -or $doNetFx3 -or $hasWinreToInject)
        $workInstallInMedia = Join-Path -Path $sourcesDir -ChildPath 'install.wim'
        $finalInstallName = if ($InstallFormat -eq 'ESD') { 'install.esd' } else { 'install.wim' }
        $finalInstallPath = Join-Path -Path $sourcesDir -ChildPath $finalInstallName
        if (Test-Path -LiteralPath $finalInstallPath -PathType Leaf) {
            Remove-Item -LiteralPath $finalInstallPath -Force -ErrorAction Stop
        }
        if ($needsWimStage -and (Test-Path -LiteralPath $workInstallInMedia -PathType Leaf)) {
            Remove-Item -LiteralPath $workInstallInMedia -Force -ErrorAction Stop
        }

        # ALWAYS stage as WIM inside $mediaDir\sources\install.wim when updates, WinRE, or NetFx3 are needed
        $workInstallPath = if ($needsWimStage) {
            $workInstallInMedia
        } else {
            $finalInstallPath
        }
        $exportCompressFlags = if ($needsWimStage -or $InstallFormat -eq 'WIM') {
            '--compress=LZX'
        } else {
            '--compress=LZMS --solid'
        }

        # 5. Export each selected OS edition into sources\install.wim (or install.esd directly if no WIM stage needed)
        $expCount = $exportQueue.Count
        $expStartPct = 18.0
        $expEndPct = if ($hasUpdateCandidates) { 30.0 } elseif ($needsWimStage -and $InstallFormat -eq 'ESD') { 62.0 } elseif ($doNetFx3) { 68.0 } else { 90.0 }
        $expSpan = ($expEndPct - $expStartPct) / [Math]::Max(1, $expCount)
        $workLeaf = Split-Path -Path $workInstallPath -Leaf

        for ($i = 0; $i -lt $expCount; $i++) {
            & $throwIfCancelled
            $item = $exportQueue[$i]
            $stepBase = $expStartPct + ($i * $expSpan)
            $expArgs = ('export {0} {1} {2} {3} {4}' -f (Format-AIOUupWindowsArg $item.EsdPath), $item.Index, (Format-AIOUupWindowsArg $workInstallPath), $refArgs, $exportCompressFlags)
            & $emitProgress 'ExportInstall' $stepBase (Get-AIOUupText -Key 'descargaiso.uup_status_exporting_edition' -FormatArgs @(($i + 1), $expCount, $item.Name, $workLeaf, 0) -Fallback "Exporting UUP edition $($i + 1)/$expCount ($($item.Name)) -> ${workLeaf}: 0%")

            $expRes = Invoke-AIOUupExternalProcess -FilePath $wimlibExe -ArgumentString $expArgs -TempDir $logTempDir -CancelCheck $CancelCheck -OnOutputProgress {
                param($p)
                & $emitProgress 'ExportInstall' ($stepBase + ($p * $expSpan / 100.0)) (Get-AIOUupText -Key 'descargaiso.uup_status_exporting_edition' -FormatArgs @(($i + 1), $expCount, $item.Name, $workLeaf, $p) -Fallback "Exporting UUP edition $($i + 1)/$expCount ($($item.Name)) -> ${workLeaf}: $p%")
            }
            if ($expRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
            if ($expRes.ExitCode -ne 0) {
                $detail = Format-AIOUupCompactProcessError -StdOut $expRes.StdOut -StdErr $expRes.StdErr
                throw (Get-AIOUupText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($expRes.ExitCode, $detail) -Fallback "wimlib-imagex edition export failed ($($expRes.ExitCode)): $detail")
            }
            [void]$exportedEditions.Add($item.Name)
        }

        # 5b. Inject Winre.wim into each exported OS edition BEFORE invoking Modulo-Actualizaciones.ps1
        if ($hasWinreToInject) {
            $wrAddCmd = "add '$($winreWimPath.Replace("'", "''"))' '/Windows/System32/Recovery/Winre.wim'"
            for ($wIdx = 1; $wIdx -le $expCount; $wIdx++) {
                & $throwIfCancelled
                $wrUpdArgs = ('update {0} {1} {2}' -f (Format-AIOUupWindowsArg $workInstallPath), $wIdx, (Format-AIOUupWindowsArg ('--command=' + $wrAddCmd)))
                $wrUpdRes = Invoke-AIOUupExternalProcess -FilePath $wimlibExe -ArgumentString $wrUpdArgs -TempDir $logTempDir -CancelCheck $CancelCheck
                if ($wrUpdRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
                if ($wrUpdRes.ExitCode -ne 0) {
                    $detail = Format-AIOUupCompactProcessError -StdOut $wrUpdRes.StdOut -StdErr $wrUpdRes.StdErr
                    throw (Get-AIOUupText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($wrUpdRes.ExitCode, $detail) -Fallback "wimlib-imagex Winre.wim injection failed ($($wrUpdRes.ExitCode)): $detail")
                }
            }
            Write-AIOUupLog -LogLevel INFO -Message "Injected Winre.wim into $expCount edition(s) of $workLeaf."
        }

        # 6. Delegate UUP update integration to Modulo-Actualizaciones.ps1 (Invoke-AIOUpdateMediaIntegration)
        if ($IntegrateUpdates -and $hasUpdateCandidates) {
            & $throwIfCancelled
            if ($null -eq (Get-Command -Name 'Invoke-AIOUpdateMediaIntegration' -ErrorAction SilentlyContinue)) {
                $updatesModulePath = Join-Path -Path (Get-AIOUupProjectRoot) -ChildPath 'Script\Modulo-Actualizaciones.ps1'
                if (-not (Test-Path -LiteralPath $updatesModulePath -PathType Leaf)) {
                    throw (Get-AIOUupText -Key 'descargaiso.err_file_missing' -FormatArgs @($updatesModulePath) -Fallback "Modulo-Actualizaciones.ps1 was not found: $updatesModulePath")
                }
                . $updatesModulePath
            }

            $uupUpdatesRepo = ''
            $scanRoot = Join-Path -Path $stagingDir -ChildPath 'uup_updates_scan'
            $prevUpdateSilentVar = Get-Variable -Name 'AIOUpdateSilentConsole' -Scope Script -ErrorAction SilentlyContinue
            $prevUpdateSilentConsole = if ($null -ne $prevUpdateSilentVar) { [bool]$prevUpdateSilentVar.Value } else { $false }
            try {
                $script:AIOUpdateSilentConsole = $true
                $repoStage = New-AIOUupUpdatesRepoStage -SourceUupDir $fullUupDir -StagingRoot $stagingDir
                $uupUpdatesRepo = $repoStage.RepoDir
                Write-AIOUupLog -LogLevel INFO -Message "Staged UUP updates repo '$uupUpdatesRepo' (Files=$($repoStage.FileCount), HardLinks=$($repoStage.HardLinkCount), Copies=$($repoStage.CopyCount))."

                if ($repoStage.FileCount -gt 0) {
                    & $throwIfCancelled
                    New-Item -Path $scanRoot -ItemType Directory -Force -ErrorAction Stop | Out-Null

                    $needServicingInit = $true
                    $adkVar = Get-Variable -Name 'AIOUpdateAdkInfo' -Scope Script -ErrorAction SilentlyContinue
                    if ($null -ne $adkVar -and $null -ne $adkVar.Value) {
                        $needServicingInit = $false
                    }
                    if ($needServicingInit -and $null -ne (Get-Command -Name 'Initialize-AIOUpdateServicingEnvironment' -ErrorAction SilentlyContinue)) {
                        [void](Initialize-AIOUpdateServicingEnvironment -SilentConsole)
                    }

                    & $emitProgress 'IntegrateUpdates' 30 (Get-AIOUupText -Key 'actualizaciones.reading_repo' -Fallback 'Scanning UUP update packages...')
                    $inventory = @(Get-AIOUpdatePackageInventory -RepositoryRoot $uupUpdatesRepo -ScratchRoot $scanRoot -SilentConsole)
                    $installablePkgs = @($inventory | Where-Object { $null -ne $_ -and [bool]$_.Installable })

                    if ($installablePkgs.Count -gt 0) {
                        & $throwIfCancelled
                        $installImages = @(Get-AIOUpdateImageMetadata -ImagePath $workInstallInMedia)
                        if ($installImages.Count -eq 0) {
                            throw (Get-AIOUupText -Key 'descargaiso.err_no_indexes' -Fallback 'No image metadata indexes were found in sources\install.wim.')
                        }
                        $installIndexes = [int[]](1..$installImages.Count)
                        $compatibility = Assert-AIOUpdateCompatibleIndexes -Images $installImages -Indexes $installIndexes
                        $esuTargets = @(Get-AIOUpdateWindows10EsuTargets -Inventory $inventory -Compatibility $compatibility)
                        $prepareEsu = ($esuTargets.Count -gt 0)
                        $hasSetupDu = (@(Get-AIOUpdatePackages -Inventory $inventory -Category @('SetupDU')).Count -gt 0)
                        $hasBootWim = Test-Path -LiteralPath $bootWimPath -PathType Leaf

                        $compatibleInstallable = New-Object 'System.Collections.Generic.List[object]'
                        $hasCompatTest = ($null -ne (Get-Command -Name 'Test-AIOUpdatePackageCompatibleWithImages' -ErrorAction SilentlyContinue))
                        $hasCompatImages = ($null -ne $compatibility -and $null -ne $compatibility.PSObject.Properties['Images'] -and @($compatibility.Images).Count -gt 0)
                        foreach ($pkg in $installablePkgs) {
                            $isCompat = $true
                            if ($hasCompatTest -and $hasCompatImages) {
                                try {
                                    $chk = Test-AIOUpdatePackageCompatibleWithImages -Package $pkg -Compatibility $compatibility
                                    if ($null -ne $chk -and $null -ne $chk.PSObject.Properties['Compatible']) {
                                        $isCompat = [bool]$chk.Compatible
                                    }
                                } catch {
                                    $isCompat = $true
                                }
                            }
                            if ($isCompat) {
                                [void]$compatibleInstallable.Add($pkg)
                            }
                        }

                        if ($compatibleInstallable.Count -gt 0) {
                            Write-AIOUupLog -LogLevel ACTION -Message "Delegating UUP update integration to Modulo-Actualizaciones.ps1: Indexes=$($installIndexes -join ',') CompatiblePackages=$($compatibleInstallable.Count) UpdateWinRE=True UpdateBootWim=$hasBootWim ApplySetupDU=$hasSetupDu PrepareWindows10Esu=$prepareEsu BootSigningPolicy=Preserve"

                            $lastBridgePct = 30.0
                            $updatesProgressBridge = {
                                param($updProg)
                                if ($null -eq $updProg) { return }
                                $rawPct = 0.0
                                if ($null -ne $updProg.PSObject.Properties['Percent'] -and $null -ne $updProg.Percent) {
                                    try { $rawPct = [double]$updProg.Percent } catch { $rawPct = 0.0 }
                                }
                                $clampedRaw = [Math]::Max(0.0, [Math]::Min(100.0, $rawPct))
                                $mappedPct = 30.0 + (($clampedRaw / 100.0) * 56.0)
                                if ($mappedPct -lt $lastBridgePct) {
                                    $mappedPct = $lastBridgePct
                                } else {
                                    $lastBridgePct = $mappedPct
                                }
                                $msg = ''
                                if ($null -ne $updProg.PSObject.Properties['Message'] -and -not [string]::IsNullOrWhiteSpace([string]$updProg.Message)) {
                                    $msg = [string]$updProg.Message
                                } elseif ($null -ne $updProg.PSObject.Properties['Phase'] -and -not [string]::IsNullOrWhiteSpace([string]$updProg.Phase)) {
                                    $msg = [string]$updProg.Phase
                                } else {
                                    $msg = 'Integrating updates...'
                                }
                                & $emitProgress 'IntegrateUpdates' $mappedPct $msg
                            }

                            $updResult = Invoke-AIOUpdateMediaIntegration `
                                -MediaRoot $mediaDir `
                                -Inventory $inventory `
                                -InstallIndexes $installIndexes `
                                -Compatibility $compatibility `
                                -UpdateWinRE:$true `
                                -UpdateBootWim:$hasBootWim `
                                -ApplySetupDU:$hasSetupDu `
                                -Cleanup:$true `
                                -ResetBase:$true `
                                -OptimizeWims:$true `
                                -UpdateWimCreationTime:$true `
                                -PrepareWindows10Esu:$prepareEsu `
                                -BootSigningPolicy 'Preserve' `
                                -VerifyPrePostCommit $false `
                                -ExportSingleIndex $false `
                                -SkipPreflightBackup `
                                -NonInteractive `
                                -SilentConsole `
                                -ProgressCallback $updatesProgressBridge

                            if ($null -ne $updResult -and $null -ne $updResult.PSObject.Properties['Success'] -and -not [bool]$updResult.Success) {
                                $updErr = if ($null -ne $updResult.PSObject.Properties['Error'] -and -not [string]::IsNullOrWhiteSpace([string]$updResult.Error)) {
                                    [string]$updResult.Error
                                } else {
                                    'Invoke-AIOUpdateMediaIntegration reported failure.'
                                }
                                throw $updErr
                            }

                            $updatesApplied = $compatibleInstallable.Count
                            Write-AIOUupLog -LogLevel INFO -Message "Delegated Modulo-Actualizaciones.ps1 integration completed cleanly (UpdatesApplied=$updatesApplied)."
                        } else {
                            Write-AIOUupLog -LogLevel WARN -Message 'No compatible installable update packages were found for the exported UUP image; skipping update integration.'
                        }
                    } else {
                        Write-AIOUupLog -LogLevel INFO -Message 'UUP updates repository contained no installable packages; skipping update integration.'
                    }
                }
            } finally {
                $script:AIOUpdateSilentConsole = $prevUpdateSilentConsole
                if (-not [string]::IsNullOrWhiteSpace($uupUpdatesRepo) -and (Test-Path -LiteralPath $uupUpdatesRepo)) {
                    Remove-Item -LiteralPath $uupUpdatesRepo -Recurse -Force -ErrorAction SilentlyContinue
                }
                if (-not [string]::IsNullOrWhiteSpace($scanRoot) -and (Test-Path -LiteralPath $scanRoot)) {
                    Remove-Item -LiteralPath $scanRoot -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }

        # 6b. Optional .NET Framework 3.5 via DISM (after update integration and before ESD compression)
        if ($doNetFx3) {
            $dismExe = Resolve-AIOUupToolPath -Tool 'dism'
            if ([string]::IsNullOrWhiteSpace($dismExe)) {
                throw (Get-AIOUupText -Key 'descargaiso.err_dism_failed' -FormatArgs @(-1, 'dism.exe not found') -Fallback 'DISM executable was not found.')
            }

            $dismScratch = New-AIOUupDismScratch -Prefix 'uup_netfx3'
            New-Item -Path $mountDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
            $nfxStartPct = if ($hasUpdateCandidates) { 86.0 } else { $expEndPct }
            $nfxEndPct = if ($InstallFormat -eq 'ESD') { 91.0 } else { 91.0 }
            $nfxPerEd = ($nfxEndPct - $nfxStartPct) / [Math]::Max(1, $expCount)

            for ($edIdx = 1; $edIdx -le $expCount; $edIdx++) {
                & $throwIfCancelled
                $edBase = $nfxStartPct + (($edIdx - 1) * $nfxPerEd)

                $mountArgs = ('/Mount-Image /ImageFile:{0} /Index:{1} /MountDir:{2} /ScratchDir:{3}' -f (Format-AIOUupWindowsArg $workInstallPath), $edIdx, (Format-AIOUupWindowsArg $mountDir), (Format-AIOUupWindowsArg $dismScratch))
                $mRes = Invoke-AIOUupExternalProcess -FilePath $dismExe -ArgumentString $mountArgs -TempDir $logTempDir -CancelCheck $CancelCheck
                if ($mRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
                if ($mRes.ExitCode -ne 0) {
                    $detail = Format-AIOUupCompactProcessError -StdOut $mRes.StdOut -StdErr $mRes.StdErr
                    throw (Get-AIOUupText -Key 'descargaiso.err_dism_failed' -FormatArgs @($mRes.ExitCode, $detail) -Fallback "DISM Mount-Image failed ($($mRes.ExitCode)): $detail")
                }
                $imageMounted = $true

                $nfxMsg = Get-AIOUupText -Key 'descargaiso.status_composing_netfx3' -FormatArgs @($edIdx, $expCount) -Fallback "Integrating .NET Framework 3.5 into edition $edIdx/$expCount..."
                & $emitProgress 'NetFx3' ($edBase + ($nfxPerEd * 0.25)) $nfxMsg
                $swNfx = [System.Diagnostics.Stopwatch]::StartNew()
                $enArgs = ('/Image:{0} /Enable-Feature /FeatureName:NetFx3 /All /LimitAccess /Source:{1} /ScratchDir:{2}' -f (Format-AIOUupWindowsArg $mountDir), (Format-AIOUupWindowsArg $effectiveSxs), (Format-AIOUupWindowsArg $dismScratch))
                $eRes = Invoke-AIOUupExternalProcess -FilePath $dismExe -ArgumentString $enArgs -TempDir $logTempDir -CancelCheck $CancelCheck
                $swNfx.Stop()
                if ($eRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
                if ($eRes.ExitCode -ne 0 -and $eRes.ExitCode -ne 3010) {
                    $detail = Format-AIOUupCompactProcessError -StdOut $eRes.StdOut -StdErr $eRes.StdErr
                    throw (Get-AIOUupText -Key 'descargaiso.err_dism_failed' -FormatArgs @($eRes.ExitCode, $detail) -Fallback "DISM Enable-Feature NetFx3 failed ($($eRes.ExitCode)): $detail")
                }
                Write-AIOUupLog -LogLevel INFO -Message "Enabled NetFx3 on edition index $edIdx (exit $($eRes.ExitCode), $([Math]::Round($swNfx.Elapsed.TotalSeconds, 1))s)."

                $unmountArgs = ('/Unmount-Image /MountDir:{0} /Commit /ScratchDir:{1}' -f (Format-AIOUupWindowsArg $mountDir), (Format-AIOUupWindowsArg $dismScratch))
                $uRes = Invoke-AIOUupExternalProcess -FilePath $dismExe -ArgumentString $unmountArgs -TempDir $logTempDir
                if ($uRes.ExitCode -ne 0) {
                    $detail = Format-AIOUupCompactProcessError -StdOut $uRes.StdOut -StdErr $uRes.StdErr
                    throw (Get-AIOUupText -Key 'descargaiso.err_dism_failed' -FormatArgs @($uRes.ExitCode, $detail) -Fallback "DISM Unmount-Image /Commit failed ($($uRes.ExitCode)): $detail")
                }
                $imageMounted = $false
            }

            $netFx3Applied = $true
        }

        # 6c. Post-check media language folders before final compression/packaging
        if (-not $KeepAllMediaLanguages) {
            $postPruneRes = Remove-AIOUupExtraMediaLanguageFolders -MediaDir $mediaDir -ExplicitLanguages $explicitLangs
            if ($postPruneRes.RemovedCount -gt 0) {
                Write-AIOUupLog -LogLevel INFO -Message "Post-check pruned $($postPruneRes.RemovedCount) extra media language folder(s); kept: $($postPruneRes.KeptLanguages -join ', ')."
            }
        }

        # 6d. Apply official edition metadata templates automatically (before ESD compression)
        if (-not $SkipMetadataTemplates -and (Test-Path -LiteralPath $workInstallPath -PathType Leaf)) {
            [void](Invoke-AIOUupApplyMetadataTemplates -WimPath $workInstallPath -WimlibPath $wimlibExe -TempDir $logTempDir)
        }

        if ($needsWimStage -and $InstallFormat -eq 'ESD') {
            $compStartPct = 91.0
            $compSpanPct = 4.0
            for ($i = 1; $i -le $expCount; $i++) {
                & $throwIfCancelled
                $compArgs = ('export {0} {1} {2} --compress=LZMS --solid' -f (Format-AIOUupWindowsArg $workInstallPath), $i, (Format-AIOUupWindowsArg $finalInstallPath))
                $compRes = Invoke-AIOUupExternalProcess -FilePath $wimlibExe -ArgumentString $compArgs -TempDir $logTempDir -CancelCheck $CancelCheck -OnOutputProgress {
                    param($p)
                    $overall = $compStartPct + ((($i - 1) + ($p / 100.0)) * ($compSpanPct / [Math]::Max(1, $expCount)))
                    & $emitProgress 'CompressEsd' $overall (Get-AIOUupText -Key 'descargaiso.status_composing_compress' -FormatArgs @($p) -Fallback "Compressing install.wim -> install.esd (LZMS solid): $p%")
                }
                if ($compRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
                if ($compRes.ExitCode -ne 0) {
                    $detail = Format-AIOUupCompactProcessError -StdOut $compRes.StdOut -StdErr $compRes.StdErr
                    throw (Get-AIOUupText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($compRes.ExitCode, $detail) -Fallback "wimlib-imagex ESD compression failed ($($compRes.ExitCode)): $detail")
                }
            }
            if (Test-Path -LiteralPath $workInstallPath -PathType Leaf) {
                Remove-Item -LiteralPath $workInstallPath -Force -ErrorAction Stop
            }
        }

        # 7. Output final bootable BIOS/UEFI ISO (oscdimg) OR ready-to-edit Folder (Robocopy)
        & $throwIfCancelled
        if ($OutputFormat -eq 'ISO') {
            $isoParent = Split-Path -Path $fullOutputPath -Parent
            if (-not [string]::IsNullOrWhiteSpace($isoParent) -and -not (Test-Path -LiteralPath $isoParent -PathType Container)) {
                New-Item -Path $isoParent -ItemType Directory -Force -ErrorAction Stop | Out-Null
            }

            $biosBoot = Join-Path -Path $mediaDir -ChildPath 'boot\etfsboot.com'
            $uefiBoot = Join-Path -Path $mediaDir -ChildPath 'efi\microsoft\boot\efisys.bin'
            $hasBios = Test-Path -LiteralPath $biosBoot -PathType Leaf
            $hasUefi = Test-Path -LiteralPath $uefiBoot -PathType Leaf
            if (-not $hasBios -and -not $hasUefi) {
                throw (Get-AIOUupText -Key 'descargaiso.err_no_boot_files' -Fallback 'No valid BIOS/UEFI boot files were found in the extracted setup media.')
            }

            $biosArg = if ($hasBios) { Format-AIOUupWindowsArg $biosBoot } else { '' }
            $uefiArg = if ($hasUefi) { Format-AIOUupWindowsArg $uefiBoot } else { '' }
            $bootArg = if ($hasBios -and $hasUefi) {
                "-bootdata:2#p0,e,b$biosArg#pEF,e,b$uefiArg"
            } elseif ($hasUefi) {
                "-b$uefiArg -pEF -e"
            } else {
                "-b$biosArg -p0 -e"
            }

            $label = Get-AIOUupCleanVolumeLabel -Requested $VolumeLabel -FallbackSource (Split-Path -Path $fullUupDir -Leaf)
            $srcArg = Format-AIOUupWindowsArg $mediaDir
            $isoArg = Format-AIOUupWindowsArg $isoTmpPath

            if (Test-Path -LiteralPath $isoTmpPath -PathType Leaf) {
                Remove-Item -LiteralPath $isoTmpPath -Force -ErrorAction Stop
            }

            $attempts = @(
                "-m -o -h -u2 -udfver102 -l$label $bootArg $srcArg $isoArg",
                "-m -o -u2 -udfver102 -l$label $bootArg $srcArg $isoArg"
            )
            $isoSuccess = $false
            $lastIsoErr = ''
            $lastIsoCode = -1

            foreach ($attemptArgs in $attempts) {
                & $throwIfCancelled
                $isoRes = Invoke-AIOUupExternalProcess -FilePath $oscdimgExe -ArgumentString $attemptArgs -TempDir $logTempDir -CancelCheck $CancelCheck -OnOutputProgress {
                    param($p)
                    & $emitProgress 'BuildIso' (95.0 + ($p * 0.04)) (Get-AIOUupText -Key 'descargaiso.status_composing_iso' -FormatArgs @($p) -Fallback "Building bootable ISO with oscdimg: $p%")
                }
                if ($isoRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
                if ($isoRes.ExitCode -eq 0 -and (Test-Path -LiteralPath $isoTmpPath -PathType Leaf)) {
                    $isoSuccess = $true
                    break
                }
                $lastIsoCode = $isoRes.ExitCode
                $lastIsoErr = Format-AIOUupCompactProcessError -StdOut $isoRes.StdOut -StdErr $isoRes.StdErr
                if (Test-Path -LiteralPath $isoTmpPath -PathType Leaf) {
                    Remove-Item -LiteralPath $isoTmpPath -Force -ErrorAction SilentlyContinue
                }
            }

            if (-not $isoSuccess) {
                throw (Get-AIOUupText -Key 'descargaiso.err_oscdimg_failed' -FormatArgs @($lastIsoCode, $lastIsoErr) -Fallback "oscdimg failed (exit code $lastIsoCode): $lastIsoErr")
            }

            if (Test-Path -LiteralPath $fullOutputPath -PathType Leaf) {
                Remove-Item -LiteralPath $fullOutputPath -Force -ErrorAction Stop
            }
            Move-Item -LiteralPath $isoTmpPath -Destination $fullOutputPath -Force -ErrorAction Stop
        } else {
            & $emitProgress 'CopyFolder' 95 (Get-AIOUupText -Key 'descargaiso.status_composing_folder' -Fallback 'Copying final structure to the output folder...')
            if (-not (Test-Path -LiteralPath $fullOutputPath -PathType Container)) {
                New-Item -Path $fullOutputPath -ItemType Directory -Force -ErrorAction Stop | Out-Null
            }

            $robocopyExe = Resolve-AIOUupToolPath -Tool 'robocopy'
            if ([string]::IsNullOrWhiteSpace($robocopyExe)) {
                Copy-Item -Path (Join-Path -Path $mediaDir -ChildPath '*') -Destination $fullOutputPath -Recurse -Force -ErrorAction Stop
            } else {
                $rcArgs = ('{0} {1} /E /R:1 /W:1 /NJH /NJS /NDL /NC /NS /NP' -f (Format-AIOUupWindowsArg $mediaDir), (Format-AIOUupWindowsArg $fullOutputPath))
                $rcRes = Invoke-AIOUupExternalProcess -FilePath $robocopyExe -ArgumentString $rcArgs -TempDir $logTempDir -CancelCheck $CancelCheck
                if ($rcRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
                if ($rcRes.ExitCode -lt 0 -or $rcRes.ExitCode -ge 8) {
                    throw (Get-AIOUupText -Key 'descargaiso.err_copy_folder_failed' -FormatArgs @($rcRes.ExitCode) -Fallback "Robocopy failed (exit code $($rcRes.ExitCode)).")
                }
            }
        }

        & $emitProgress 'Done' 100 (Get-AIOUupText -Key 'descargaiso.status_done' -FormatArgs @($fullOutputPath) -Fallback "Operation completed: $fullOutputPath")
        Write-AIOUupLog -LogLevel INFO -Message "UUP compose finished: $fullOutputPath (Editions=$($exportedEditions.Count), UpdatesApplied=$updatesApplied, NetFx3Applied=$netFx3Applied, NetFx3Skipped=$netFx3Skipped)"

        if ($OpenOutputWhenDone) {
            try {
                if ($OutputFormat -eq 'ISO') {
                    Start-Process -FilePath 'explorer.exe' -ArgumentList ("/select,`"$fullOutputPath`"") | Out-Null
                } else {
                    Start-Process -FilePath 'explorer.exe' -ArgumentList ("`"$fullOutputPath`"") | Out-Null
                }
            } catch {}
        }

        return [pscustomobject]@{
            Success          = $true
            Cancelled        = $false
            OutputPath       = $fullOutputPath
            OutputFormat     = $OutputFormat
            InstallFormat    = $InstallFormat
            ExportedEditions = $exportedEditions.ToArray()
            UpdatesApplied   = $updatesApplied
            NetFx3Applied    = $netFx3Applied
            NetFx3Skipped    = $netFx3Skipped
            Error            = ''
        }
    } catch [System.OperationCanceledException] {
        $cancelled = $true
        Write-AIOUupLog -LogLevel WARN -Message 'UUP compose cancelled by user.'
        return [pscustomobject]@{
            Success          = $false
            Cancelled        = $true
            OutputPath       = ''
            OutputFormat     = $OutputFormat
            InstallFormat    = $InstallFormat
            ExportedEditions = @()
            UpdatesApplied   = $updatesApplied
            NetFx3Applied    = $false
            NetFx3Skipped    = $netFx3Skipped
            Error            = (Get-AIOUupText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')
        }
    } catch {
        Write-AIOUupLog -LogLevel ERROR -Message "UUP compose failed: $($_.Exception.Message)"
        return [pscustomobject]@{
            Success          = $false
            Cancelled        = $false
            OutputPath       = ''
            OutputFormat     = $OutputFormat
            InstallFormat    = $InstallFormat
            ExportedEditions = @()
            UpdatesApplied   = $updatesApplied
            NetFx3Applied    = $false
            NetFx3Skipped    = $netFx3Skipped
            Error            = $_.Exception.Message
        }
    } finally {
        if ($imageMounted -and (Test-Path -LiteralPath $mountDir -PathType Container)) {
            $cleanupDism = Resolve-AIOUupToolPath -Tool 'dism'
            if (-not [string]::IsNullOrWhiteSpace($cleanupDism)) {
                $discardArgs = ('/Unmount-Image /MountDir:{0} /Discard' -f (Format-AIOUupWindowsArg $mountDir))
                if (-not [string]::IsNullOrWhiteSpace($dismScratch)) {
                    $discardArgs += (' /ScratchDir:{0}' -f (Format-AIOUupWindowsArg $dismScratch))
                }
                try { [void](Invoke-AIOUupExternalProcess -FilePath $cleanupDism -ArgumentString $discardArgs -TempDir $logTempDir) } catch {}
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($dismScratch)) {
            Remove-AIOUupDismScratch -Path $dismScratch
        }
        if (-not [string]::IsNullOrWhiteSpace($isoTmpPath) -and (Test-Path -LiteralPath $isoTmpPath -PathType Leaf)) {
            Remove-Item -LiteralPath $isoTmpPath -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $stagingDir) {
            Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        if ($cancelled) {
            Write-AIOUupLog -LogLevel INFO -Message 'UUP compose staging cleanup completed after cancellation.'
        }
    }
}
