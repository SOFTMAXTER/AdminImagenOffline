# ==============================================================================
#  Modulo-DescargaISO
#
#  CONTENIDO   : Show-DescargaISO-GUI, Get-AIOMsEsdCatalogSources,
#                ConvertFrom-AIOMsEsdProductsXml, Get-AIOMsEsdCatalog,
#                Filter-AIOMsEsdCatalogItems, Test-AIOEsdFileHash,
#                Invoke-AIOEsdDownload, ConvertFrom-AIOWimlibInfoOutput,
#                Get-AIOEsdEditions, Invoke-AIOEsdComposeImage,
#                Invoke-AIODescargaIsoExpiredCacheCleanup,
#                Select-AIODescargaUupLanguagesDialog
#  INTEGRACION : Disenado para cargarse mediante dot-source desde
#                AdminImagenOffline. No usa exit ni modifica funciones del nucleo.
#
#  DEPENDENCIAS HEREDADAS (opcionales, con respaldo interno):
#    - Write-Log                     : registro principal de eventos.
#    - Get-AIOString                 : resolucion i18n (descargaiso.* / tips.descargaiso.*).
#    - $Script:ISO_DOWNLOAD_DIR      : directorio de cache de descargas ESD/catalogos.
#    - Save-Config                   : persistencia de config.json.
#    - Invoke-AIOIsolatedFileDialog  : selector unificado WinForms de archivos/carpetas.
#    - New-AIOToolTip                : motor centralizado de tooltips WinForms.
#    - Initialize-AIOFormToolTips    : enlace de tooltips en controles habilitados/deshabilitados.
#    - New-AIODismScratchDir         : creacion segura de ScratchDir para DISM.
#    - Remove-AIODismScratchDir      : limpieza segura de ScratchDir para DISM.
#    - Test-AIOConfigDirectorySelection : validacion de solapamiento de carpetas.
#
#  DEPENDENCIAS EXTERNAS:
#    - expand.exe (incluido en Windows)
#    - Tools\wimlib\wimlib-imagex.exe
#    - Tools\oscdimg.exe (Windows ADK o carpeta Tools)
#    - dism.exe (opcional, solo al integrar .NET Framework 3.5 desde SxS)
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
# Helpers internos de infraestructura (log, i18n, rutas, quoting y procesos)
# ------------------------------------------------------------------------------

function Write-AIODescargaLog {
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
            Write-Log -LogLevel $LogLevel -Message "DescargaISO: $Message"
            return
        }
    } catch {}
}

function Get-AIODescargaText {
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

function Get-AIODescargaProjectRoot {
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

function Get-AIODescargaIsoCacheDir {
    [CmdletBinding()]
    param()

    $cfgVar = Get-Variable -Name 'ISO_DOWNLOAD_DIR' -Scope Script -ErrorAction SilentlyContinue
    if ($null -ne $cfgVar -and -not [string]::IsNullOrWhiteSpace([string]$cfgVar.Value)) {
        return ([System.IO.Path]::GetFullPath([string]$cfgVar.Value))
    }

    $root = Get-AIODescargaProjectRoot
    return (Join-Path -Path $root -ChildPath 'DescargasISO')
}

function Enable-AIODescargaTls12 {
    try {
        $tls12 = [System.Net.SecurityProtocolType]::Tls12
        if (([System.Net.ServicePointManager]::SecurityProtocol -band $tls12) -eq 0) {
            [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor $tls12
        }
    } catch {}
    try {
        [System.Net.ServicePointManager]::DefaultConnectionLimit = [Math]::Max(32, [System.Net.ServicePointManager]::DefaultConnectionLimit)
        [System.Net.ServicePointManager]::Expect100Continue = $false
    } catch {}
}

function Test-AIODescargaHttpUrl {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Url)

    if ([string]::IsNullOrWhiteSpace($Url)) { return $false }
    $parsed = $null
    if (-not [System.Uri]::TryCreate($Url.Trim(), [System.UriKind]::Absolute, [ref]$parsed)) {
        return $false
    }
    return ($parsed.Scheme -eq 'http' -or $parsed.Scheme -eq 'https')
}

function Get-AIODescargaSafeFileName {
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
    return $leaf
}

function Format-AIODescargaWindowsArg {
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

function Resolve-AIODescargaToolPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][ValidateSet('wimlib', 'oscdimg', 'expand', 'dism', 'robocopy')][string]$Tool,
        [string]$OverridePath = ''
    )

    if (-not [string]::IsNullOrWhiteSpace($OverridePath)) {
        if (Test-Path -LiteralPath $OverridePath -PathType Leaf) {
            return (Get-Item -LiteralPath $OverridePath -ErrorAction Stop).FullName
        }
        return ''
    }

    $projectRoot = Get-AIODescargaProjectRoot
    $candidates = @()
    switch ($Tool) {
        'wimlib' {
            $candidates = @(
                (Join-Path -Path $projectRoot -ChildPath 'Tools\wimlib\wimlib-imagex.exe')
            )
            $cmdName = 'wimlib-imagex.exe'
        }
        'oscdimg' {
            $candidates = @(
                (Join-Path -Path $projectRoot -ChildPath 'Tools\oscdimg.exe')
            )
            if (-not [string]::IsNullOrWhiteSpace(${env:ProgramFiles(x86)})) {
                $candidates += (Join-Path -Path ${env:ProgramFiles(x86)} -ChildPath 'Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe')
            }
            $cmdName = 'oscdimg.exe'
        }
        'expand' {
            if (-not [string]::IsNullOrWhiteSpace($env:SystemRoot)) {
                $candidates += (Join-Path -Path $env:SystemRoot -ChildPath 'System32\expand.exe')
            }
            $cmdName = 'expand.exe'
        }
        'dism' {
            if (-not [string]::IsNullOrWhiteSpace($env:SystemRoot)) {
                if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
                    $candidates += (Join-Path -Path $env:SystemRoot -ChildPath 'Sysnative\dism.exe')
                }
                $candidates += (Join-Path -Path $env:SystemRoot -ChildPath 'System32\dism.exe')
            }
            $cmdName = 'dism.exe'
        }
        'robocopy' {
            if (-not [string]::IsNullOrWhiteSpace($env:SystemRoot)) {
                $candidates += (Join-Path -Path $env:SystemRoot -ChildPath 'System32\robocopy.exe')
            }
            $cmdName = 'robocopy.exe'
        }
    }

    foreach ($c in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($c) -and (Test-Path -LiteralPath $c -PathType Leaf)) {
            return (Get-Item -LiteralPath $c -ErrorAction Stop).FullName
        }
    }

    $foundCmd = Get-Command -Name $cmdName -ErrorAction SilentlyContinue
    if ($null -ne $foundCmd -and -not [string]::IsNullOrWhiteSpace($foundCmd.Source)) {
        return $foundCmd.Source
    }
    return ''
}

function Get-AIODescargaOemEncoding {
    [CmdletBinding()]
    param()

    try {
        $providerType = 'System.Text.CodePagesEncodingProvider' -as [type]
        if ($null -ne $providerType) {
            [System.Text.Encoding]::RegisterProvider([System.Text.CodePagesEncodingProvider]::Instance)
        }
    } catch {}

    try {
        $oemCp = [int][System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage
        if ($oemCp -gt 0) {
            return [System.Text.Encoding]::GetEncoding($oemCp)
        }
    } catch {}

    try {
        if ($null -ne [Console]::OutputEncoding) {
            return [Console]::OutputEncoding
        }
    } catch {}

    return [System.Text.Encoding]::Default
}

function ConvertFrom-AIODescargaProcessBytes {
    [CmdletBinding()]
    param(
        [byte[]]$Bytes = @(),
        [switch]$IsTailSlice
    )

    if ($null -eq $Bytes -or $Bytes.Length -eq 0) { return '' }

    $offset = 0
    $count = $Bytes.Length

    if ($count -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) {
        return [System.Text.Encoding]::UTF8.GetString($Bytes, 3, ($count - 3))
    }

    if ($IsTailSlice) {
        # Si el corte cayo en medio de una secuencia UTF-8 multibyte, saltar bytes de continuacion (0x80..0xBF).
        $skipped = 0
        while ($offset -lt $count -and $skipped -lt 3 -and ($Bytes[$offset] -band 0xC0) -eq 0x80) {
            $offset++
            $skipped++
        }
        $count = $Bytes.Length - $offset
        if ($count -le 0) { return '' }
    }

    try {
        $strictUtf8 = New-Object System.Text.UTF8Encoding($false, $true)
        return $strictUtf8.GetString($Bytes, $offset, $count)
    } catch [System.Text.DecoderFallbackException] {
        $oemEnc = Get-AIODescargaOemEncoding
        return $oemEnc.GetString($Bytes, 0, $Bytes.Length)
    }
}

function Read-AIODescargaFileShared {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$MaxTailBytes = 65536
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    $fs = $null
    try {
        $fs = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $isTail = $false
        $toRead = [long]$fs.Length
        if ($MaxTailBytes -gt 0 -and $fs.Length -gt $MaxTailBytes) {
            [void]$fs.Seek(($fs.Length - $MaxTailBytes), [System.IO.SeekOrigin]::Begin)
            $toRead = [long]$MaxTailBytes
            $isTail = $true
        }
        if ($toRead -le 0) { return '' }
        $buf = New-Object byte[] ([int]$toRead)
        $totalRead = 0
        while ($totalRead -lt $buf.Length) {
            $read = $fs.Read($buf, $totalRead, ($buf.Length - $totalRead))
            if ($read -le 0) { break }
            $totalRead += $read
        }
        if ($totalRead -le 0) { return '' }
        if ($totalRead -lt $buf.Length) {
            $trimmed = New-Object byte[] $totalRead
            [Array]::Copy($buf, 0, $trimmed, 0, $totalRead)
            $buf = $trimmed
        }
        return (ConvertFrom-AIODescargaProcessBytes -Bytes $buf -IsTailSlice:$isTail)
    } catch {
        return ''
    } finally {
        if ($null -ne $fs) { try { $fs.Dispose() } catch {} }
    }
}

function Get-AIODescargaLastPercent {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return $null }
    $normalized = $Text -replace "`r", "`n"
    $matchesList = [regex]::Matches($normalized, '(?<!\d)(\d{1,3}(?:[.,]\d+)?)\s*%')
    if ($matchesList.Count -eq 0) { return $null }
    $lastVal = $matchesList[$matchesList.Count - 1].Groups[1].Value -replace ',', '.'
    [double]$pct = 0
    if ([double]::TryParse($lastVal, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$pct)) {
        if ($pct -lt 0) { $pct = 0 }
        if ($pct -gt 100) { $pct = 100 }
        return $pct
    }
    return $null
}

function Invoke-AIODescargaExternalProcess {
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
    $outFile = Join-Path -Path $TempDir -ChildPath "proc_${token}.out.log"
    $errFile = Join-Path -Path $TempDir -ChildPath "proc_${token}.err.log"
    $proc = $null
    $cancelled = $false
    $exitCode = -1
    $stdoutText = ''
    $stderrText = ''
    $lastPct = -1

    try {
        $proc = Start-Process -FilePath $FilePath -ArgumentList $ArgumentString -RedirectStandardOutput $outFile -RedirectStandardError $errFile -NoNewWindow -PassThru -ErrorAction Stop
        # Cache handle right away so PS 5.1 always exposes ExitCode reliably after exit.
        try { $null = $proc.Handle } catch {}

        while (-not $proc.HasExited) {
            if ($null -ne $CancelCheck) {
                $shouldCancel = $false
                try { $shouldCancel = [bool](& $CancelCheck) } catch {}
                if ($shouldCancel) {
                    $cancelled = $true
                    try { $proc.Kill() } catch {}
                    try { [void]$proc.WaitForExit(5000) } catch {}
                    break
                }
            }

            if ($null -ne $OnOutputProgress) {
                $tailOut = Read-AIODescargaFileShared -Path $outFile -MaxTailBytes 16384
                $tailErr = Read-AIODescargaFileShared -Path $errFile -MaxTailBytes 16384
                $pct = Get-AIODescargaLastPercent -Text ($tailOut + "`n" + $tailErr)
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

        $stdoutText = Read-AIODescargaFileShared -Path $outFile -MaxTailBytes 0
        $stderrText = Read-AIODescargaFileShared -Path $errFile -MaxTailBytes 0
    } finally {
        if ($null -ne $proc) {
            try { $proc.Dispose() } catch {}
        }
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

function Format-AIODescargaCompactProcessError {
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

function Initialize-AIODescargaParallelDownloader {
    [CmdletBinding()]
    param()

    if ($null -ne ([System.Management.Automation.PSTypeName]'AIODescargaParallelDownloader').Type) {
        return
    }

    $csharpSource = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net;
using System.Threading;
using System.Threading.Tasks;

public sealed class AIODescargaParallelDownloader : IDisposable
{
    private readonly string _url;
    private readonly string _destinationFile;
    private readonly long _expectedBytes;
    private readonly int _timeoutSec;
    private readonly int _bufferSize;
    private readonly int _connections;
    private readonly long _minSegmentBytes;
    private readonly string _userAgent;

    private readonly ManualResetEventSlim _doneEvent;
    private readonly CancellationTokenSource _cts;
    private readonly object _reqLock;
    private readonly List<HttpWebRequest> _activeRequests;
    private readonly object _errLock;
    private readonly Stopwatch _stopwatch;

    private long _bytesDownloaded;
    private long _totalBytes;
    private volatile bool _isCompleted;
    private volatile bool _success;
    private volatile bool _userCancelled;
    private volatile bool _internalAbort;
    private volatile bool _usedSegmented;
    private volatile int _connectionsUsed;
    private volatile int _httpStatus;
    private Exception _errorException;
    private string _errorMessage;

    private AIODescargaParallelDownloader(
        string url,
        string destinationFile,
        long expectedBytes,
        int timeoutSec,
        int bufferSize,
        int connections,
        long minSegmentBytes,
        string userAgent)
    {
        _url = url;
        _destinationFile = destinationFile;
        _expectedBytes = expectedBytes > 0L ? expectedBytes : 0L;
        _timeoutSec = timeoutSec < 5 ? 5 : timeoutSec;
        _bufferSize = bufferSize < 65536 ? 65536 : bufferSize;
        _connections = connections < 1 ? 1 : connections;
        _minSegmentBytes = minSegmentBytes < 65536L ? 65536L : minSegmentBytes;
        _userAgent = string.IsNullOrEmpty(userAgent) ? "AdminImagenOffline/1.5.24" : userAgent;

        _doneEvent = new ManualResetEventSlim(false);
        _cts = new CancellationTokenSource();
        _reqLock = new object();
        _activeRequests = new List<HttpWebRequest>();
        _errLock = new object();
        _stopwatch = new Stopwatch();

        _bytesDownloaded = 0L;
        _totalBytes = _expectedBytes;
        _isCompleted = false;
        _success = false;
        _userCancelled = false;
        _internalAbort = false;
        _usedSegmented = false;
        _connectionsUsed = 1;
        _httpStatus = 0;
        _errorException = null;
        _errorMessage = string.Empty;
    }

    public static AIODescargaParallelDownloader Start(
        string url,
        string destinationFile,
        long expectedBytes,
        int timeoutSec,
        int bufferSize,
        int connections,
        long minSegmentBytes,
        string userAgent)
    {
        AIODescargaParallelDownloader handle = new AIODescargaParallelDownloader(
            url,
            destinationFile,
            expectedBytes,
            timeoutSec,
            bufferSize,
            connections,
            minSegmentBytes,
            userAgent);

        Thread worker = new Thread(new ThreadStart(handle.Run));
        worker.IsBackground = true;
        worker.Start();
        return handle;
    }

    public bool IsCompleted
    {
        get { return _isCompleted; }
    }

    public bool Success
    {
        get { return _success; }
    }

    public bool Cancelled
    {
        get { return _userCancelled; }
    }

    public int HttpStatus
    {
        get { return _httpStatus; }
    }

    public long BytesDownloaded
    {
        get { return Interlocked.Read(ref _bytesDownloaded); }
    }

    public long TotalBytes
    {
        get { return Interlocked.Read(ref _totalBytes); }
    }

    public bool UsedSegmented
    {
        get { return _usedSegmented; }
    }

    public int ConnectionsUsed
    {
        get { return _connectionsUsed; }
    }

    public string ErrorMessage
    {
        get { return _errorMessage; }
    }

    public Exception ErrorException
    {
        get { return _errorException; }
    }

    public double ElapsedSeconds
    {
        get { return _stopwatch.Elapsed.TotalSeconds; }
    }

    public double SpeedMBps
    {
        get
        {
            long bytes = Interlocked.Read(ref _bytesDownloaded);
            double sec = _stopwatch.Elapsed.TotalSeconds;
            if (sec < 0.001) sec = 0.001;
            return (bytes / 1048576.0) / sec;
        }
    }

    public void Cancel()
    {
        _userCancelled = true;
        AbortAllInternal();
    }

    public bool Wait(int millisecondsTimeout)
    {
        if (_isCompleted) return true;
        try
        {
            return _doneEvent.Wait(millisecondsTimeout);
        }
        catch (ObjectDisposedException)
        {
            return _isCompleted;
        }
    }

    public void Dispose()
    {
        try { _doneEvent.Dispose(); } catch { }
        try { _cts.Dispose(); } catch { }
    }

    private void AbortAllInternal()
    {
        _internalAbort = true;
        try { _cts.Cancel(); } catch { }
        HttpWebRequest[] snapshot;
        lock (_reqLock)
        {
            snapshot = _activeRequests.ToArray();
            _activeRequests.Clear();
        }
        for (int i = 0; i < snapshot.Length; i++)
        {
            try { snapshot[i].Abort(); } catch { }
        }
    }

    private void RegisterRequest(HttpWebRequest req)
    {
        bool abortNow = false;
        lock (_reqLock)
        {
            if (_internalAbort || _userCancelled)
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
            throw new OperationCanceledException("Download cancelled.");
        }
    }

    private void UnregisterRequest(HttpWebRequest req)
    {
        if (req == null) return;
        lock (_reqLock)
        {
            _activeRequests.Remove(req);
        }
    }

    private void RecordError(Exception ex)
    {
        if (ex == null) return;
        lock (_errLock)
        {
            if (_errorException == null)
            {
                _errorException = ex;
                _errorMessage = ex.Message;
            }
        }
    }

    private HttpWebRequest CreateRequest(string url)
    {
        HttpWebRequest req = (HttpWebRequest)WebRequest.Create(url);
        req.Method = "GET";
        req.AllowAutoRedirect = true;
        req.MaximumAutomaticRedirections = 10;
        req.Timeout = _timeoutSec * 1000;
        req.ReadWriteTimeout = Math.Max(15, _timeoutSec) * 1000;
        req.UserAgent = _userAgent;
        req.KeepAlive = true;
        try
        {
            if (req.ServicePoint != null && req.ServicePoint.ConnectionLimit < 32)
            {
                req.ServicePoint.ConnectionLimit = Math.Max(32, _connections * 2);
            }
        }
        catch { }
        return req;
    }

    private static long ParseContentRangeTotalLength(string contentRange)
    {
        if (string.IsNullOrEmpty(contentRange)) return -1L;
        int slashIdx = contentRange.LastIndexOf('/');
        if (slashIdx < 0 || slashIdx >= contentRange.Length - 1) return -1L;
        string totalPart = contentRange.Substring(slashIdx + 1).Trim();
        if (totalPart == "*") return -1L;
        long total;
        if (long.TryParse(totalPart, NumberStyles.Integer, CultureInfo.InvariantCulture, out total) && total > 0L)
        {
            return total;
        }
        return -1L;
    }

    private static int ExtractWebExceptionStatus(WebException wex)
    {
        if (wex == null) return 0;
        HttpWebResponse errResp = wex.Response as HttpWebResponse;
        if (errResp == null) return 0;
        try
        {
            return (int)errResp.StatusCode;
        }
        finally
        {
            try { errResp.Close(); } catch { }
        }
    }

    private static bool IsNonRetryableHttpStatus(int statusCode)
    {
        return statusCode == 400
            || statusCode == 401
            || statusCode == 403
            || statusCode == 404
            || statusCode == 410
            || statusCode == 416;
    }

    private void Run()
    {
        _stopwatch.Start();
        try
        {
            try
            {
                ServicePointManager.DefaultConnectionLimit = Math.Max(32, ServicePointManager.DefaultConnectionLimit);
                ServicePointManager.Expect100Continue = false;
            }
            catch { }

            if (_userCancelled || _internalAbort)
            {
                return;
            }

            if (_connections <= 1)
            {
                DownloadSingleStream(_url);
            }
            else
            {
                ProbeAndDownload();
            }

            if (!_userCancelled && !_internalAbort && _errorException == null)
            {
                _success = true;
            }
        }
        catch (OperationCanceledException)
        {
            if (!_userCancelled && _errorException == null)
            {
                RecordError(new OperationCanceledException("Download aborted."));
            }
        }
        catch (Exception ex)
        {
            if (!_userCancelled)
            {
                WebException wex = ex as WebException;
                if (wex != null && _httpStatus == 0)
                {
                    int code = ExtractWebExceptionStatus(wex);
                    if (code > 0) _httpStatus = code;
                }
                RecordError(ex);
            }
        }
        finally
        {
            _stopwatch.Stop();
            if (_userCancelled || !_success)
            {
                try
                {
                    if (File.Exists(_destinationFile))
                    {
                        File.Delete(_destinationFile);
                    }
                }
                catch { }
            }
            _isCompleted = true;
            try { _doneEvent.Set(); } catch (ObjectDisposedException) { }
        }
    }

    private void ProbeAndDownload()
    {
        HttpWebRequest probeReq = null;
        HttpWebResponse probeResp = null;
        bool fallbackToSingle = false;
        string effectiveUrl = _url;
        long rangeTotal = -1L;
        bool useSegmented = false;

        try
        {
            probeReq = CreateRequest(_url);
            probeReq.AddRange(0L, 0L);
            RegisterRequest(probeReq);
            probeResp = (HttpWebResponse)probeReq.GetResponse();

            int status = (int)probeResp.StatusCode;
            _httpStatus = status;
            if (probeResp.ResponseUri != null && !string.IsNullOrEmpty(probeResp.ResponseUri.AbsoluteUri))
            {
                effectiveUrl = probeResp.ResponseUri.AbsoluteUri;
            }

            if (status == 206)
            {
                rangeTotal = ParseContentRangeTotalLength(probeResp.Headers["Content-Range"]);
                if (rangeTotal > 0L)
                {
                    Interlocked.Exchange(ref _totalBytes, rangeTotal);
                }

                // Close probe response before starting parallel or single-stream transfer.
                try { probeResp.Close(); } catch { }
                probeResp = null;
                UnregisterRequest(probeReq);
                probeReq = null;

                if (rangeTotal >= _minSegmentBytes && _connections > 1)
                {
                    useSegmented = true;
                }
                else
                {
                    fallbackToSingle = true;
                }
            }
            else
            {
                // Server ignored Range and returned 200 OK with full content; stream it directly.
                _usedSegmented = false;
                _connectionsUsed = 1;
                if (probeResp.ContentLength > 0L)
                {
                    Interlocked.Exchange(ref _totalBytes, probeResp.ContentLength);
                }
                StreamOpenResponseToFile(probeResp);
                return;
            }
        }
        catch (WebException wex)
        {
            if (_userCancelled || _internalAbort)
            {
                try { if (wex.Response != null) wex.Response.Close(); } catch { }
                throw new OperationCanceledException("Download cancelled.");
            }
            int errCode = ExtractWebExceptionStatus(wex);
            if (errCode > 0) _httpStatus = errCode;
            if (errCode == 400 || errCode == 405 || errCode == 416 || errCode == 501)
            {
                fallbackToSingle = true;
            }
            else
            {
                throw;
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

        if (_userCancelled || _internalAbort)
        {
            return;
        }

        if (useSegmented)
        {
            DownloadSegmented(effectiveUrl, rangeTotal);
        }
        else if (fallbackToSingle)
        {
            DownloadSingleStream(effectiveUrl);
        }
    }

    private void DownloadSingleStream(string url)
    {
        _usedSegmented = false;
        _connectionsUsed = 1;
        HttpWebRequest req = null;
        HttpWebResponse resp = null;
        try
        {
            req = CreateRequest(url);
            RegisterRequest(req);
            resp = (HttpWebResponse)req.GetResponse();
            _httpStatus = (int)resp.StatusCode;
            if (resp.ContentLength > 0L)
            {
                Interlocked.Exchange(ref _totalBytes, resp.ContentLength);
            }
            StreamOpenResponseToFile(resp);
        }
        catch (WebException wex)
        {
            if (_userCancelled || _internalAbort)
            {
                try { if (wex.Response != null) wex.Response.Close(); } catch { }
                throw new OperationCanceledException("Download cancelled.");
            }
            int errCode = ExtractWebExceptionStatus(wex);
            if (errCode > 0) _httpStatus = errCode;
            throw;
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

    private void StreamOpenResponseToFile(HttpWebResponse resp)
    {
        int bufLen = Math.Max(65536, Math.Min(_bufferSize, 1048576));
        byte[] buf = new byte[bufLen];
        using (Stream inStream = resp.GetResponseStream())
        using (FileStream outStream = new FileStream(_destinationFile, FileMode.Create, FileAccess.Write, FileShare.None, bufLen))
        {
            while (true)
            {
                if (_userCancelled || _internalAbort)
                {
                    throw new OperationCanceledException("Download cancelled.");
                }
                int read = inStream.Read(buf, 0, buf.Length);
                if (read <= 0) break;
                outStream.Write(buf, 0, read);
                Interlocked.Add(ref _bytesDownloaded, read);
            }
            outStream.Flush();
        }
    }

    private void DownloadSegmented(string url, long totalSize)
    {
        int segCount = _connections;
        if (totalSize < segCount)
        {
            segCount = (int)Math.Max(1L, totalSize);
        }
        _usedSegmented = true;
        _connectionsUsed = segCount;
        Interlocked.Exchange(ref _totalBytes, totalSize);

        using (FileStream preAlloc = new FileStream(_destinationFile, FileMode.Create, FileAccess.Write, FileShare.ReadWrite))
        {
            preAlloc.SetLength(totalSize);
        }

        long baseChunk = totalSize / segCount;
        long remainder = totalSize % segCount;
        long offset = 0L;
        Task[] tasks = new Task[segCount];

        for (int i = 0; i < segCount; i++)
        {
            long segLen = baseChunk + (i < remainder ? 1L : 0L);
            long segStart = offset;
            long segEnd = offset + segLen - 1L;
            offset += segLen;

            long capturedStart = segStart;
            long capturedEnd = segEnd;
            tasks[i] = Task.Factory.StartNew(delegate
            {
                DownloadSegmentWorker(url, capturedStart, capturedEnd);
            }, TaskCreationOptions.LongRunning);
        }

        try
        {
            Task.WaitAll(tasks);
        }
        catch (AggregateException aex)
        {
            if (!_userCancelled && _errorException == null)
            {
                RecordError(aex.InnerException != null ? aex.InnerException : aex);
            }
        }

        if (_userCancelled)
        {
            throw new OperationCanceledException("Download cancelled.");
        }
        if (_errorException != null)
        {
            throw _errorException;
        }
        long downloaded = Interlocked.Read(ref _bytesDownloaded);
        if (downloaded != totalSize)
        {
            throw new IOException(string.Format(
                CultureInfo.InvariantCulture,
                "Segmented download incomplete: received {0} of {1} bytes.",
                downloaded,
                totalSize));
        }
    }

    private void DownloadSegmentWorker(string url, long segStart, long segEnd)
    {
        long expectedLen = segEnd - segStart + 1L;
        long segWritten = 0L;
        int maxRetries = 2;
        int segBufLen = Math.Max(65536, Math.Min(_bufferSize, 262144));
        byte[] buf = new byte[segBufLen];

        for (int attempt = 0; attempt <= maxRetries; attempt++)
        {
            if (_userCancelled || _internalAbort)
            {
                return;
            }

            long currentPos = segStart + segWritten;
            HttpWebRequest req = null;
            HttpWebResponse resp = null;
            try
            {
                req = CreateRequest(url);
                req.AddRange(currentPos, segEnd);
                RegisterRequest(req);

                resp = (HttpWebResponse)req.GetResponse();
                int code = (int)resp.StatusCode;
                if (code != 206)
                {
                    throw new IOException(string.Format(
                        CultureInfo.InvariantCulture,
                        "Expected HTTP 206 Partial Content for range {0}-{1}, received HTTP {2}.",
                        currentPos,
                        segEnd,
                        code));
                }

                using (Stream inStream = resp.GetResponseStream())
                using (FileStream fs = new FileStream(_destinationFile, FileMode.Open, FileAccess.Write, FileShare.ReadWrite, segBufLen))
                {
                    fs.Seek(currentPos, SeekOrigin.Begin);
                    while (segWritten < expectedLen)
                    {
                        if (_userCancelled || _internalAbort)
                        {
                            return;
                        }
                        long remaining = expectedLen - segWritten;
                        int toRead = remaining < buf.Length ? (int)remaining : buf.Length;
                        int read = inStream.Read(buf, 0, toRead);
                        if (read <= 0)
                        {
                            break;
                        }
                        fs.Write(buf, 0, read);
                        segWritten += read;
                        Interlocked.Add(ref _bytesDownloaded, read);
                    }
                    fs.Flush();
                }

                if (segWritten >= expectedLen)
                {
                    return;
                }

                if (_userCancelled || _internalAbort)
                {
                    return;
                }

                if (attempt < maxRetries)
                {
                    try { _cts.Token.WaitHandle.WaitOne(250 * (attempt + 1)); } catch { }
                    continue;
                }

                Exception truncEx = new IOException(string.Format(
                    CultureInfo.InvariantCulture,
                    "Segment {0}-{1} ended prematurely after {2} of {3} bytes.",
                    segStart,
                    segEnd,
                    segWritten,
                    expectedLen));
                RecordError(truncEx);
                AbortAllInternal();
                return;
            }
            catch (Exception ex)
            {
                if (_userCancelled || _internalAbort)
                {
                    WebException cancelWex = ex as WebException;
                    if (cancelWex != null)
                    {
                        try { if (cancelWex.Response != null) cancelWex.Response.Close(); } catch { }
                    }
                    return;
                }

                WebException wex = ex as WebException;
                int errCode = 0;
                if (wex != null)
                {
                    errCode = ExtractWebExceptionStatus(wex);
                }

                if (errCode > 0 && IsNonRetryableHttpStatus(errCode))
                {
                    _httpStatus = errCode;
                    RecordError(ex);
                    AbortAllInternal();
                    return;
                }

                if (attempt < maxRetries)
                {
                    try { _cts.Token.WaitHandle.WaitOne(250 * (attempt + 1)); } catch { }
                    continue;
                }

                if (errCode > 0) _httpStatus = errCode;
                RecordError(ex);
                AbortAllInternal();
                return;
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
    }
}
'@

    Add-Type -TypeDefinition $csharpSource -Language CSharp -IgnoreWarnings -WarningAction SilentlyContinue -ErrorAction Stop
}

function Invoke-AIODescargaHttpDownloadToFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$DestinationFile,
        [long]$ExpectedBytes = 0L,
        [int]$TimeoutSec = 30,
        [int]$BufferSize = 1048576,
        [scriptblock]$ProgressCallback = $null,
        [scriptblock]$CancelCheck = $null,
        [int]$Connections = 8,
        [long]$MinSegmentBytes = 8388608L
    )

    if (-not (Test-AIODescargaHttpUrl -Url $Url)) {
        $msg = Get-AIODescargaText -Key 'descargaiso.err_invalid_url' -FormatArgs @($Url) -Fallback "Invalid URL: $Url"
        throw $msg
    }

    Enable-AIODescargaTls12
    Initialize-AIODescargaParallelDownloader

    $parentDir = Split-Path -Path $DestinationFile -Parent
    if (-not [string]::IsNullOrWhiteSpace($parentDir) -and -not (Test-Path -LiteralPath $parentDir -PathType Container)) {
        New-Item -Path $parentDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    if ($null -ne $CancelCheck) {
        $preCancel = $false
        try { $preCancel = [bool](& $CancelCheck) } catch {}
        if ($preCancel) {
            return [pscustomobject]@{
                Success         = $false
                Cancelled       = $true
                HttpStatus      = 0
                BytesDownloaded = 0L
                TotalBytes      = [Math]::Max(0L, $ExpectedBytes)
                ElapsedSeconds  = 0.0
                UsedSegmented   = $false
                ConnectionsUsed = 0
            }
        }
    }

    $emitProgress = {
        param([long]$downloaded, [long]$total, [double]$speedMBps)
        if ($null -eq $ProgressCallback) { return }
        $pct = if ($total -gt 0) {
            [Math]::Min(100.0, ([double]$downloaded * 100.0) / [double]$total)
        } else {
            0.0
        }
        $msg = if ($total -gt 0) {
            Get-AIODescargaText -Key 'descargaiso.status_downloading' -FormatArgs @(($downloaded / 1MB), ($total / 1MB), $pct, $speedMBps) -Fallback ("{0:F1} MB / {1:F1} MB ({2:F1}%) - {3:F2} MB/s" -f ($downloaded / 1MB), ($total / 1MB), $pct, $speedMBps)
        } else {
            Get-AIODescargaText -Key 'descargaiso.status_downloading_indet' -FormatArgs @(($downloaded / 1MB), $speedMBps) -Fallback ("{0:F1} MB - {1:F2} MB/s" -f ($downloaded / 1MB), $speedMBps)
        }
        try {
            & $ProgressCallback ([pscustomobject]@{
                Phase           = 'Download'
                BytesDownloaded = $downloaded
                TotalBytes      = $total
                Percent         = [Math]::Round($pct, 1)
                SpeedMBps       = [Math]::Round($speedMBps, 2)
                Message         = $msg
            })
        } catch {}
    }

    $effectiveConnections = [Math]::Max(1, $Connections)
    $effectiveMinSeg = [Math]::Max(65536L, $MinSegmentBytes)
    $handle = $null
    $cancelled = $false
    $succeeded = $false
    $bytesReadTotal = 0L
    $totalBytes = [Math]::Max(0L, $ExpectedBytes)
    $elapsedSec = 0.0
    $httpStatus = 0
    $usedSegmented = $false
    $connectionsUsed = 0
    $pollIntervalMs = 125

    try {
        $handle = [AIODescargaParallelDownloader]::Start(
            $Url,
            $DestinationFile,
            $totalBytes,
            [Math]::Max(5, $TimeoutSec),
            [Math]::Max(65536, $BufferSize),
            $effectiveConnections,
            $effectiveMinSeg,
            'AdminImagenOffline/1.5.24'
        )

        while (-not $handle.IsCompleted) {
            if ($null -ne $CancelCheck) {
                $shouldCancel = $false
                try { $shouldCancel = [bool](& $CancelCheck) } catch {}
                if ($shouldCancel) {
                    $cancelled = $true
                    $handle.Cancel()
                    break
                }
            }

            $bytesNow = [long]$handle.BytesDownloaded
            $totalNow = [long]$handle.TotalBytes
            if ($bytesNow -gt 0 -or $totalNow -gt 0) {
                & $emitProgress $bytesNow $totalNow ([double]$handle.SpeedMBps)
            }

            [void]$handle.Wait($pollIntervalMs)
        }

        if ($cancelled) {
            $cancelWait = [System.Diagnostics.Stopwatch]::StartNew()
            while (-not $handle.IsCompleted -and $cancelWait.ElapsedMilliseconds -lt 3000) {
                [void]$handle.Wait(50)
            }
            $cancelWait.Stop()
        }

        $bytesReadTotal = [long]$handle.BytesDownloaded
        $totalBytes = [long]$handle.TotalBytes
        $elapsedSec = [double]$handle.ElapsedSeconds
        $httpStatus = [int]$handle.HttpStatus
        $usedSegmented = [bool]$handle.UsedSegmented
        $connectionsUsed = [int]$handle.ConnectionsUsed

        if ($cancelled -or $handle.Cancelled) {
            $cancelled = $true
        } elseif (-not $handle.Success) {
            if ($null -ne $handle.ErrorException) {
                throw $handle.ErrorException
            }
            $errText = if (-not [string]::IsNullOrWhiteSpace($handle.ErrorMessage)) {
                $handle.ErrorMessage
            } else {
                "Download failed (HTTP $httpStatus)."
            }
            throw $errText
        } else {
            $succeeded = $true
            if ($null -ne $ProgressCallback) {
                & $emitProgress $bytesReadTotal $totalBytes ([double]$handle.SpeedMBps)
            }
        }
    } finally {
        if ($null -ne $handle) {
            if (-not $handle.IsCompleted) {
                try { $handle.Cancel() } catch {}
                $cleanupWait = [System.Diagnostics.Stopwatch]::StartNew()
                while (-not $handle.IsCompleted -and $cleanupWait.ElapsedMilliseconds -lt 2000) {
                    [void]$handle.Wait(50)
                }
                $cleanupWait.Stop()
            }
            try { $handle.Dispose() } catch {}
        }
        if (($cancelled -or -not $succeeded) -and (Test-Path -LiteralPath $DestinationFile)) {
            Remove-Item -LiteralPath $DestinationFile -Force -ErrorAction SilentlyContinue
        }
    }

    return [pscustomobject]@{
        Success         = (-not $cancelled)
        Cancelled       = $cancelled
        HttpStatus      = $httpStatus
        BytesDownloaded = $bytesReadTotal
        TotalBytes      = $totalBytes
        ElapsedSeconds  = [Math]::Round($elapsedSec, 2)
        UsedSegmented   = $usedSegmented
        ConnectionsUsed = $connectionsUsed
    }
}

function Get-AIODescargaNormalizedArch {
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

function Get-AIODescargaChannelFromEntry {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$FileName,
        [AllowEmptyString()][string]$EditionLoc,
        [string[]]$Editions = @()
    )

    if ($FileName -match '(?i)CLIENTCONSUMER') { return 'Consumer' }
    if ($FileName -match '(?i)CLIENTBUSINESS') { return 'Business' }
    if ($FileName -match '(?i)CLIENTCHINA')    { return 'China' }
    if ($EditionLoc -match '(?i)VOLUME|BUSINESS') { return 'Business' }
    if ($EditionLoc -match '(?i)CLIENT')          { return 'Consumer' }
    if ($Editions -and $Editions.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace($Editions[0])) {
        return $Editions[0]
    }
    return 'Consumer'
}

function Get-AIODescargaStatusObject {
    [CmdletBinding()]
    param([bool]$IsDownloaded)

    if ($IsDownloaded) {
        return [pscustomobject]@{
            Code = 'Downloaded'
            Text = (Get-AIODescargaText -Key 'descargaiso.status_downloaded' -Fallback 'Descargado')
        }
    }
    return [pscustomobject]@{
        Code = 'Available'
        Text = (Get-AIODescargaText -Key 'descargaiso.status_available' -Fallback 'Disponible')
    }
}

function Update-AIODescargaCatalogItemCacheState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Item,
        [string]$CacheDir = ''
    )

    $effectiveCache = if (-not [string]::IsNullOrWhiteSpace($CacheDir)) { $CacheDir } else { Get-AIODescargaIsoCacheDir }
    $safeName = Get-AIODescargaSafeFileName -FileName ([string]$Item.FileName)
    $localPath = if (-not [string]::IsNullOrWhiteSpace($safeName)) { Join-Path -Path $effectiveCache -ChildPath $safeName } else { '' }
    $exists = $false
    if (-not [string]::IsNullOrWhiteSpace($localPath) -and (Test-Path -LiteralPath $localPath -PathType Leaf)) {
        try {
            $fi = Get-Item -LiteralPath $localPath -ErrorAction Stop
            $exists = ($fi.Length -gt 0)
        } catch {
            $exists = $false
        }
    }
    $st = Get-AIODescargaStatusObject -IsDownloaded $exists
    $Item.LocalPath = $localPath
    $Item.IsDownloaded = $exists
    $Item.StatusCode = $st.Code
    $Item.Status = $st.Text
    return $Item
}

# ------------------------------------------------------------------------------
# 1. Fuentes oficiales del catalogo MCT de Microsoft (products.cab)
# ------------------------------------------------------------------------------

function Get-AIOMsEsdCatalogSources {
    [CmdletBinding()]
    param()

    return @(
        [pscustomobject]@{
            Id             = 'win11'
            Name           = 'Windows 11'
            DisplayName    = 'Windows 11 (Microsoft MCT ESD)'
            Url            = 'https://go.microsoft.com/fwlink/?LinkId=2156292'
            DefaultVersion = 'Windows 11'
        }
        [pscustomobject]@{
            Id             = 'win10'
            Name           = 'Windows 10'
            DisplayName    = 'Windows 10 (Microsoft MCT ESD)'
            Url            = 'https://go.microsoft.com/fwlink/?LinkId=841361'
            DefaultVersion = 'Windows 10'
        }
    )
}

# ------------------------------------------------------------------------------
# 2. Parser puro de products.xml y descarga/cache de products.cab
# ------------------------------------------------------------------------------

function Get-AIODescargaBuildSortNumber {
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

function ConvertFrom-AIOMsEsdProductsXml {
    [CmdletBinding(DefaultParameterSetName = 'FromContent')]
    param(
        [Parameter(Mandatory = $true, Position = 0, ParameterSetName = 'FromContent')]
        [AllowEmptyString()]
        [string]$XmlContent,

        [Parameter(Mandatory = $true, Position = 0, ParameterSetName = 'FromDocument')]
        [xml]$XmlDocument,

        [string]$DefaultVersion = '',
        [string]$CacheDir = '',
        [switch]$IncludeAllEntries
    )

    $doc = $null
    if ($PSCmdlet.ParameterSetName -eq 'FromDocument') {
        $doc = $XmlDocument
    } else {
        if ([string]::IsNullOrWhiteSpace($XmlContent)) {
            return @()
        }
        $settings = New-Object System.Xml.XmlReaderSettings
        $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
        $settings.XmlResolver = $null
        $sr = $null
        $xr = $null
        try {
            $sr = New-Object System.IO.StringReader($XmlContent)
            $xr = [System.Xml.XmlReader]::Create($sr, $settings)
            $doc = New-Object System.Xml.XmlDocument
            $doc.XmlResolver = $null
            $doc.Load($xr)
        } finally {
            if ($null -ne $xr) { try { $xr.Dispose() } catch {} }
            if ($null -ne $sr) { try { $sr.Dispose() } catch {} }
        }
    }

    if ($null -eq $doc -or $null -eq $doc.DocumentElement) {
        return @()
    }

    $effectiveCache = if (-not [string]::IsNullOrWhiteSpace($CacheDir)) { $CacheDir } else { '' }
    $fileNodes = $doc.SelectNodes('//Catalog/PublishedMedia/Files/File')
    if ($null -eq $fileNodes -or $fileNodes.Count -eq 0) {
        $fileNodes = $doc.SelectNodes('//File')
    }
    if ($null -eq $fileNodes -or $fileNodes.Count -eq 0) {
        return @()
    }

    $getNodeText = {
        param($ParentNode, [string]$ChildName)
        if ($null -eq $ParentNode) { return '' }
        $child = $ParentNode.SelectSingleNode($ChildName)
        if ($null -ne $child -and $null -ne $child.InnerText) {
            return $child.InnerText.Trim()
        }
        if ($null -ne $ParentNode.Attributes) {
            $attr = $ParentNode.Attributes[$ChildName]
            if ($null -ne $attr -and $null -ne $attr.Value) {
                return $attr.Value.Trim()
            }
        }
        return ''
    }

    $grouped = New-Object 'System.Collections.Generic.Dictionary[string, object]' ([System.StringComparer]::OrdinalIgnoreCase)
    $results = New-Object 'System.Collections.Generic.List[object]'

    foreach ($node in $fileNodes) {
        $rawFileName = & $getNodeText $node 'FileName'
        $safeFileName = Get-AIODescargaSafeFileName -FileName $rawFileName
        $downloadUrl = & $getNodeText $node 'FilePath'
        if ([string]::IsNullOrWhiteSpace($safeFileName) -or -not (Test-AIODescargaHttpUrl -Url $downloadUrl)) {
            continue
        }

        $langCode = (& $getNodeText $node 'LanguageCode').ToLowerInvariant()
        $langName = & $getNodeText $node 'Language'
        $rawEdition = & $getNodeText $node 'Edition'
        $editionLoc = & $getNodeText $node 'Edition_Loc'
        $rawArch = & $getNodeText $node 'Architecture'
        $normArch = Get-AIODescargaNormalizedArch -Arch $rawArch

        $sizeRaw = & $getNodeText $node 'Size'
        [long]$sizeBytes = 0L
        [void][long]::TryParse($sizeRaw, [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$sizeBytes)

        $sha1 = ((& $getNodeText $node 'Sha1') -replace '[\s-]', '').ToLowerInvariant()
        $sha256 = ((& $getNodeText $node 'Sha256') -replace '[\s-]', '').ToLowerInvariant()

        $build = ''
        $majorBuild = 0
        if ($safeFileName -match '^(\d+)\.(\d+)') {
            $build = "$($Matches[1]).$($Matches[2])"
            [void][int]::TryParse($Matches[1], [ref]$majorBuild)
        }

        $version = $DefaultVersion.Trim()
        if ([string]::IsNullOrWhiteSpace($version)) {
            if ($majorBuild -ge 22000) {
                $version = 'Windows 11'
            } elseif ($majorBuild -ge 10240) {
                $version = 'Windows 10'
            } else {
                $version = 'Windows'
            }
        }

        $groupKey = if ($IncludeAllEntries) {
            "$safeFileName|$normArch|$langCode|$rawEdition|$downloadUrl"
        } else {
            "$safeFileName|$normArch|$langCode|$downloadUrl"
        }

        if ($grouped.ContainsKey($groupKey)) {
            $existing = $grouped[$groupKey]
            if (-not [string]::IsNullOrWhiteSpace($rawEdition) -and -not ($existing.Editions -contains $rawEdition)) {
                $existing.Editions += $rawEdition
            }
            if ([string]::IsNullOrWhiteSpace($existing.Sha256) -and -not [string]::IsNullOrWhiteSpace($sha256)) {
                $existing.Sha256 = $sha256
            }
            if ([string]::IsNullOrWhiteSpace($existing.Sha1) -and -not [string]::IsNullOrWhiteSpace($sha1)) {
                $existing.Sha1 = $sha1
            }
            continue
        }

        $editionsList = @()
        if (-not [string]::IsNullOrWhiteSpace($rawEdition)) {
            $editionsList = @($rawEdition)
        }
        $channel = Get-AIODescargaChannelFromEntry -FileName $safeFileName -EditionLoc $editionLoc -Editions $editionsList

        $hashAlgo = if (-not [string]::IsNullOrWhiteSpace($sha256)) {
            'SHA256'
        } elseif (-not [string]::IsNullOrWhiteSpace($sha1)) {
            'SHA1'
        } else {
            ''
        }
        $expectedHash = if ($hashAlgo -eq 'SHA256') { $sha256 } elseif ($hashAlgo -eq 'SHA1') { $sha1 } else { '' }

        $localPath = if (-not [string]::IsNullOrWhiteSpace($effectiveCache)) {
            Join-Path -Path $effectiveCache -ChildPath $safeFileName
        } else {
            ''
        }
        $isDownloaded = $false
        if (-not [string]::IsNullOrWhiteSpace($localPath) -and (Test-Path -LiteralPath $localPath -PathType Leaf)) {
            try {
                $fi = Get-Item -LiteralPath $localPath -ErrorAction Stop
                $isDownloaded = ($fi.Length -gt 0)
            } catch {
                $isDownloaded = $false
            }
        }
        $statusObj = Get-AIODescargaStatusObject -IsDownloaded $isDownloaded

        $entry = [pscustomobject]@{
            Version       = $version
            Build         = $build
            Channel       = $channel
            Edition       = if ($IncludeAllEntries -and -not [string]::IsNullOrWhiteSpace($rawEdition)) { $rawEdition } else { $channel }
            Editions      = $editionsList
            EditionsText  = ($editionsList -join ', ')
            Architecture  = $normArch
            LanguageCode  = $langCode
            Language      = $langName
            SizeBytes     = $sizeBytes
            SizeMB        = [Math]::Round(($sizeBytes / 1MB), 1)
            SizeGB        = [Math]::Round(($sizeBytes / 1GB), 2)
            FileName      = $safeFileName
            DownloadUrl   = $downloadUrl
            Sha1          = $sha1
            Sha256        = $sha256
            HashAlgorithm = $hashAlgo
            ExpectedHash  = $expectedHash
            LocalPath     = $localPath
            IsDownloaded  = $isDownloaded
            StatusCode    = $statusObj.Code
            Status        = $statusObj.Text
        }

        $grouped[$groupKey] = $entry
        [void]$results.Add($entry)
    }

    foreach ($entry in $results) {
        if ($entry.Editions.Count -gt 1) {
            $entry.Editions = @($entry.Editions | Sort-Object -Unique)
        }
        $entry.EditionsText = ($entry.Editions -join ', ')
        $hashAlgo = if (-not [string]::IsNullOrWhiteSpace($entry.Sha256)) {
            'SHA256'
        } elseif (-not [string]::IsNullOrWhiteSpace($entry.Sha1)) {
            'SHA1'
        } else {
            ''
        }
        $entry.HashAlgorithm = $hashAlgo
        $entry.ExpectedHash = if ($hashAlgo -eq 'SHA256') { $entry.Sha256 } elseif ($hashAlgo -eq 'SHA1') { $entry.Sha1 } else { '' }
    }

    return @($results.ToArray() | Sort-Object -Property @(
        @{ Expression = { Get-AIODescargaBuildSortNumber -Build $_.Build }; Ascending = $false },
        @{ Expression = 'Version'; Ascending = $false },
        @{ Expression = {
            switch ($_.Architecture) {
                'x64'   { 0 }
                'arm64' { 1 }
                'x86'   { 2 }
                default { 3 }
            }
        }; Ascending = $true },
        @{ Expression = 'LanguageCode'; Ascending = $true },
        @{ Expression = 'Channel'; Ascending = $true },
        @{ Expression = 'FileName'; Ascending = $true }
    ))
}

function Get-AIOMsEsdCatalog {
    [CmdletBinding()]
    param(
        [string]$CacheDir = '',
        [object[]]$Sources = $null,
        [switch]$ForceRefresh,
        [int]$TimeoutSec = 30,
        [int]$CacheTtlHours = 24,
        [scriptblock]$CancelCheck = $null
    )

    $effectiveCache = if (-not [string]::IsNullOrWhiteSpace($CacheDir)) { $CacheDir } else { Get-AIODescargaIsoCacheDir }
    if (-not (Test-Path -LiteralPath $effectiveCache -PathType Container)) {
        New-Item -Path $effectiveCache -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }
    $catalogCacheDir = Join-Path -Path $effectiveCache -ChildPath 'Catalogs'
    if (-not (Test-Path -LiteralPath $catalogCacheDir -PathType Container)) {
        New-Item -Path $catalogCacheDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    $effectiveSources = if ($null -ne $Sources -and $Sources.Count -gt 0) {
        @($Sources)
    } else {
        @(Get-AIOMsEsdCatalogSources)
    }
    if ($effectiveSources.Count -eq 0) {
        throw (Get-AIODescargaText -Key 'descargaiso.err_no_catalog_sources' -Fallback 'No catalog sources are configured.')
    }

    $expandExe = Resolve-AIODescargaToolPath -Tool 'expand'
    $allItems = New-Object 'System.Collections.Generic.List[object]'
    $errors = New-Object 'System.Collections.Generic.List[string]'

    foreach ($src in $effectiveSources) {
        $srcId = ($src.Id -replace '[^A-Za-z0-9_-]', '')
        if ([string]::IsNullOrWhiteSpace($srcId)) { $srcId = 'catalog' }
        $cachedXmlPath = Join-Path -Path $catalogCacheDir -ChildPath "products_${srcId}.xml"
        $useCachedXml = $false

        if (-not $ForceRefresh -and (Test-Path -LiteralPath $cachedXmlPath -PathType Leaf)) {
            try {
                $cachedFile = Get-Item -LiteralPath $cachedXmlPath -ErrorAction Stop
                if ($cachedFile.Length -gt 0 -and ((Get-Date) - $cachedFile.LastWriteTime).TotalHours -lt $CacheTtlHours) {
                    $useCachedXml = $true
                }
            } catch {
                $useCachedXml = $false
            }
        }

        if (-not $useCachedXml) {
            if ([string]::IsNullOrWhiteSpace($expandExe)) {
                $errMsg = Get-AIODescargaText -Key 'descargaiso.err_no_expand' -Fallback 'expand.exe was not found on the system.'
                if (Test-Path -LiteralPath $cachedXmlPath -PathType Leaf) {
                    Write-AIODescargaLog -LogLevel WARN -Message "$errMsg Using cached XML for $srcId."
                    $useCachedXml = $true
                } else {
                    [void]$errors.Add("${srcId}: $errMsg")
                    continue
                }
            }
        }

        $xmlContent = ''
        if (-not $useCachedXml) {
            $tempWork = Join-Path -Path ([System.IO.Path]::GetTempPath()) ("aio_mct_${srcId}_" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
            $cabPath = Join-Path -Path $tempWork -ChildPath 'products.cab'
            $extractDir = Join-Path -Path $tempWork -ChildPath 'ext'
            try {
                New-Item -Path $extractDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
                Write-AIODescargaLog -LogLevel INFO -Message "Downloading catalog '$srcId' from $($src.Url)"
                $dl = Invoke-AIODescargaHttpDownloadToFile -Url ([string]$src.Url) -DestinationFile $cabPath -TimeoutSec $TimeoutSec -CancelCheck $CancelCheck
                if ($dl.Cancelled) {
                    throw [System.OperationCanceledException]::new((Get-AIODescargaText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.'))
                }

                $directXmlPath = Join-Path -Path $extractDir -ChildPath 'products.xml'
                $expandDirectArgs = ('{0} {1}' -f (Format-AIODescargaWindowsArg $cabPath), (Format-AIODescargaWindowsArg $directXmlPath))
                $expRes = Invoke-AIODescargaExternalProcess -FilePath $expandExe -ArgumentString $expandDirectArgs -TempDir $tempWork -CancelCheck $CancelCheck
                if ($expRes.Cancelled) {
                    throw [System.OperationCanceledException]::new((Get-AIODescargaText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.'))
                }

                $xmlFile = $directXmlPath
                if ($expRes.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $xmlFile -PathType Leaf)) {
                    # Fallback para CAB multifichero: extraer con -F:* y localizar products.xml / *.xml / archivo unico.
                    $expandAllArgs = ('-F:* {0} {1}' -f (Format-AIODescargaWindowsArg $cabPath), (Format-AIODescargaWindowsArg $extractDir))
                    $expRes = Invoke-AIODescargaExternalProcess -FilePath $expandExe -ArgumentString $expandAllArgs -TempDir $tempWork -CancelCheck $CancelCheck
                    if ($expRes.Cancelled) {
                        throw [System.OperationCanceledException]::new((Get-AIODescargaText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.'))
                    }
                    if ($expRes.ExitCode -ne 0) {
                        throw "expand.exe failed (exit code $($expRes.ExitCode))"
                    }
                    $xmlFile = Join-Path -Path $extractDir -ChildPath 'products.xml'
                    if (-not (Test-Path -LiteralPath $xmlFile -PathType Leaf)) {
                        $xmlFallback = Get-ChildItem -LiteralPath $extractDir -Filter '*.xml' -File -ErrorAction SilentlyContinue | Select-Object -First 1
                        if ($null -eq $xmlFallback) {
                            $xmlFallback = Get-ChildItem -LiteralPath $extractDir -File -ErrorAction SilentlyContinue | Sort-Object Length -Descending | Select-Object -First 1
                        }
                        if ($null -ne $xmlFallback) {
                            $xmlFile = $xmlFallback.FullName
                        } else {
                            throw (Get-AIODescargaText -Key 'descargaiso.err_no_xml_in_cab' -FormatArgs @($srcId) -Fallback "products.xml not found inside products.cab ($srcId).")
                        }
                    }
                }

                $xmlContent = [System.IO.File]::ReadAllText($xmlFile, [System.Text.Encoding]::UTF8)
                $tmpCacheXml = "$cachedXmlPath.tmp"
                [System.IO.File]::WriteAllText($tmpCacheXml, $xmlContent, (New-Object System.Text.UTF8Encoding($false)))
                if (Test-Path -LiteralPath $cachedXmlPath -PathType Leaf) {
                    Remove-Item -LiteralPath $cachedXmlPath -Force -ErrorAction Stop
                }
                Move-Item -LiteralPath $tmpCacheXml -Destination $cachedXmlPath -Force -ErrorAction Stop
            } catch [System.OperationCanceledException] {
                throw
            } catch {
                $errDetail = "${srcId}: $($_.Exception.Message)"
                Write-AIODescargaLog -LogLevel WARN -Message "Failed refreshing catalog $errDetail"
                if (Test-Path -LiteralPath $cachedXmlPath -PathType Leaf) {
                    try {
                        $xmlContent = [System.IO.File]::ReadAllText($cachedXmlPath, [System.Text.Encoding]::UTF8)
                        Write-AIODescargaLog -LogLevel INFO -Message "Falling back to cached catalog XML for $srcId"
                    } catch {
                        [void]$errors.Add($errDetail)
                        continue
                    }
                } else {
                    [void]$errors.Add($errDetail)
                    continue
                }
            } finally {
                if (Test-Path -LiteralPath $tempWork) {
                    Remove-Item -LiteralPath $tempWork -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        } else {
            try {
                $xmlContent = [System.IO.File]::ReadAllText($cachedXmlPath, [System.Text.Encoding]::UTF8)
            } catch {
                [void]$errors.Add("${srcId}: $($_.Exception.Message)")
                continue
            }
        }

        if (-not [string]::IsNullOrWhiteSpace($xmlContent)) {
            $parsed = @(ConvertFrom-AIOMsEsdProductsXml -XmlContent $xmlContent -DefaultVersion ([string]$src.DefaultVersion) -CacheDir $effectiveCache)
            foreach ($item in $parsed) {
                [void]$allItems.Add($item)
            }
        }
    }

    if ($allItems.Count -eq 0 -and $errors.Count -gt 0) {
        $joinedErrors = ($errors -join "`n")
        throw (Get-AIODescargaText -Key 'descargaiso.msg_catalog_error' -FormatArgs @($joinedErrors) -Fallback "Could not retrieve any official Microsoft catalog.`n$joinedErrors")
    }

    return @($allItems.ToArray() | Sort-Object -Property @(
        @{ Expression = { Get-AIODescargaBuildSortNumber -Build $_.Build }; Ascending = $false },
        @{ Expression = 'Version'; Ascending = $false },
        @{ Expression = {
            switch ($_.Architecture) {
                'x64'   { 0 }
                'arm64' { 1 }
                'x86'   { 2 }
                default { 3 }
            }
        }; Ascending = $true },
        @{ Expression = 'LanguageCode'; Ascending = $true },
        @{ Expression = 'Channel'; Ascending = $true },
        @{ Expression = 'FileName'; Ascending = $true }
    ))
}

# ------------------------------------------------------------------------------
# 3. Filtros combinables por Version, Arquitectura, Idioma y Canal
# ------------------------------------------------------------------------------

function Filter-AIOMsEsdCatalogItems {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$Items = @(),

        [string]$Version = '',
        [string]$Architecture = '',
        [string]$Language = '',
        [string]$Channel = '',
        [string]$SearchText = ''
    )

    if ($null -eq $Items -or $Items.Count -eq 0) {
        return @()
    }

    $isAllFilter = {
        param([string]$Val)
        if ([string]::IsNullOrWhiteSpace($Val)) { return $true }
        $t = $Val.Trim()
        if ($t -eq '*') { return $true }
        return ($t -in @('All', 'Todas', 'Todos'))
    }

    $filterVersion = -not (& $isAllFilter $Version)
    $filterArch = -not (& $isAllFilter $Architecture)
    $filterLang = -not (& $isAllFilter $Language)
    $filterChannel = -not (& $isAllFilter $Channel)
    $filterSearch = -not [string]::IsNullOrWhiteSpace($SearchText)

    $vNeedle = if ($filterVersion) { $Version.Trim() } else { '' }
    $aNeedle = if ($filterArch) { Get-AIODescargaNormalizedArch -Arch $Architecture } else { '' }
    $lNeedle = if ($filterLang) {
        $lt = $Language.Trim()
        # Allow GUI combo values like "es-es - Spanish (Spain)" to match cleanly.
        if ($lt -match '^([a-zA-Z]{2,3}-[a-zA-Z0-9-]{2,})\s*[-\u2013]\s*') {
            $Matches[1].ToLowerInvariant()
        } else {
            $lt.ToLowerInvariant()
        }
    } else { '' }
    $cNeedle = if ($filterChannel) { $Channel.Trim() } else { '' }
    $sNeedle = if ($filterSearch) { $SearchText.Trim() } else { '' }

    $out = New-Object 'System.Collections.Generic.List[object]'
    foreach ($item in $Items) {
        if ($null -eq $item) { continue }

        if ($filterVersion) {
            $iv = [string]$item.Version
            $ib = [string]$item.Build
            $vMatch = ([string]::Equals($iv, $vNeedle, [System.StringComparison]::OrdinalIgnoreCase)) -or
                      ([string]::Equals($ib, $vNeedle, [System.StringComparison]::OrdinalIgnoreCase)) -or
                      ($iv.IndexOf($vNeedle, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) -or
                      ($ib.IndexOf($vNeedle, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
            if (-not $vMatch) { continue }
        }

        if ($filterArch) {
            $ia = Get-AIODescargaNormalizedArch -Arch ([string]$item.Architecture)
            if (-not [string]::Equals($ia, $aNeedle, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        }

        if ($filterLang) {
            $ilCode = ([string]$item.LanguageCode).Trim().ToLowerInvariant()
            $ilName = ([string]$item.Language).Trim().ToLowerInvariant()
            $lMatch = ($ilCode -eq $lNeedle) -or ($ilName -eq $lNeedle) -or ($ilName.IndexOf($lNeedle, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
            if (-not $lMatch) { continue }
        }

        if ($filterChannel) {
            $ic = [string]$item.Channel
            if (-not [string]::Equals($ic, $cNeedle, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        }

        if ($filterSearch) {
            $haystack = (@(
                [string]$item.FileName,
                [string]$item.Edition,
                [string]$item.EditionsText,
                [string]$item.Language,
                [string]$item.LanguageCode,
                [string]$item.Build,
                [string]$item.Channel
            ) -join ' ')
            if ($haystack.IndexOf($sNeedle, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
        }

        [void]$out.Add($item)
    }

    return @($out.ToArray())
}

# ------------------------------------------------------------------------------
# 4. Verificacion criptografica SHA-1 / SHA-256 en streaming
# ------------------------------------------------------------------------------

function Test-AIOEsdFileHash {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string]$ExpectedHash = '',
        [ValidateSet('Auto', 'SHA1', 'SHA256')][string]$Algorithm = 'Auto',
        [string]$Sha1 = '',
        [string]$Sha256 = '',
        [scriptblock]$ProgressCallback = $null,
        [scriptblock]$CancelCheck = $null
    )

    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        $msg = Get-AIODescargaText -Key 'descargaiso.err_file_missing' -FormatArgs @($FilePath) -Fallback "File does not exist: $FilePath"
        return [pscustomobject]@{
            Valid        = $false
            Cancelled    = $false
            Algorithm    = ''
            ExpectedHash = ''
            ActualHash   = ''
            FilePath     = $FilePath
            Error        = $msg
        }
    }

    $cleanExpected = ($ExpectedHash -replace '[\s-]', '').ToLowerInvariant()
    $cleanSha1 = ($Sha1 -replace '[\s-]', '').ToLowerInvariant()
    $cleanSha256 = ($Sha256 -replace '[\s-]', '').ToLowerInvariant()

    $targetAlgo = $Algorithm
    $targetHash = $cleanExpected

    if ([string]::IsNullOrWhiteSpace($targetHash)) {
        if (-not [string]::IsNullOrWhiteSpace($cleanSha256)) {
            $targetAlgo = 'SHA256'
            $targetHash = $cleanSha256
        } elseif (-not [string]::IsNullOrWhiteSpace($cleanSha1)) {
            $targetAlgo = 'SHA1'
            $targetHash = $cleanSha1
        }
    }

    if ($targetAlgo -eq 'Auto') {
        if ($targetHash.Length -eq 64) {
            $targetAlgo = 'SHA256'
        } elseif ($targetHash.Length -eq 40) {
            $targetAlgo = 'SHA1'
        } else {
            $msg = Get-AIODescargaText -Key 'descargaiso.err_invalid_hash' -FormatArgs @($targetHash) -Fallback "Invalid expected hash or unsupported algorithm ($targetHash)."
            return [pscustomobject]@{
                Valid        = $false
                Cancelled    = $false
                Algorithm    = ''
                ExpectedHash = $targetHash
                ActualHash   = ''
                FilePath     = $FilePath
                Error        = $msg
            }
        }
    }

    $expectedLen = if ($targetAlgo -eq 'SHA256') { 64 } else { 40 }
    if ($targetHash.Length -ne $expectedLen -or $targetHash -notmatch '^[0-9a-f]+$') {
        $msg = Get-AIODescargaText -Key 'descargaiso.err_invalid_hash' -FormatArgs @("$targetAlgo/$targetHash") -Fallback "Invalid expected hash ($targetAlgo)."
        return [pscustomobject]@{
            Valid        = $false
            Cancelled    = $false
            Algorithm    = $targetAlgo
            ExpectedHash = $targetHash
            ActualHash   = ''
            FilePath     = $FilePath
            Error        = $msg
        }
    }

    $hasher = $null
    $fs = $null
    $cancelled = $false
    $actualHash = ''
    $lastReportMs = -500L
    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    try {
        $hasher = if ($targetAlgo -eq 'SHA256') {
            [System.Security.Cryptography.SHA256]::Create()
        } else {
            [System.Security.Cryptography.SHA1]::Create()
        }

        $fs = New-Object System.IO.FileStream($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        $totalLen = [long]$fs.Length
        $readTotal = 0L
        $buf = New-Object byte[] 4194304

        while ($true) {
            if ($null -ne $CancelCheck) {
                $shouldCancel = $false
                try { $shouldCancel = [bool](& $CancelCheck) } catch {}
                if ($shouldCancel) {
                    $cancelled = $true
                    break
                }
            }

            $read = $fs.Read($buf, 0, $buf.Length)
            if ($read -le 0) { break }
            [void]$hasher.TransformBlock($buf, 0, $read, $null, 0)
            $readTotal += [long]$read

            if ($null -ne $ProgressCallback -and (($sw.ElapsedMilliseconds - $lastReportMs) -ge 150 -or ($totalLen -gt 0 -and $readTotal -ge $totalLen))) {
                $lastReportMs = $sw.ElapsedMilliseconds
                $pct = if ($totalLen -gt 0) { [Math]::Min(100.0, ([double]$readTotal * 100.0) / [double]$totalLen) } else { 100.0 }
                $msg = Get-AIODescargaText -Key 'descargaiso.status_verifying' -FormatArgs @($targetAlgo, $pct) -Fallback ("Verifying ($targetAlgo): {0:F1}%" -f $pct)
                try {
                    & $ProgressCallback ([pscustomobject]@{
                        Phase           = 'Verify'
                        BytesDownloaded = $readTotal
                        TotalBytes      = $totalLen
                        Percent         = [Math]::Round($pct, 1)
                        SpeedMBps       = 0.0
                        Message         = $msg
                    })
                } catch {}
            }
        }

        if (-not $cancelled) {
            $empty = New-Object byte[] 0
            [void]$hasher.TransformFinalBlock($empty, 0, 0)
            $actualHash = ([System.BitConverter]::ToString($hasher.Hash) -replace '-', '').ToLowerInvariant()
        }
    } catch {
        return [pscustomobject]@{
            Valid        = $false
            Cancelled    = $false
            Algorithm    = $targetAlgo
            ExpectedHash = $targetHash
            ActualHash   = ''
            FilePath     = $FilePath
            Error        = $_.Exception.Message
        }
    } finally {
        $sw.Stop()
        if ($null -ne $fs)     { try { $fs.Dispose() } catch {} }
        if ($null -ne $hasher) { try { $hasher.Dispose() } catch {} }
    }

    if ($cancelled) {
        return [pscustomobject]@{
            Valid        = $false
            Cancelled    = $true
            Algorithm    = $targetAlgo
            ExpectedHash = $targetHash
            ActualHash   = ''
            FilePath     = $FilePath
            Error        = (Get-AIODescargaText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')
        }
    }

    $isValid = [string]::Equals($actualHash, $targetHash, [System.StringComparison]::OrdinalIgnoreCase)
    $errText = if ($isValid) {
        ''
    } else {
        Get-AIODescargaText -Key 'descargaiso.err_hash_mismatch' -FormatArgs @($targetAlgo, $targetHash, $actualHash) -Fallback "$targetAlgo mismatch (expected $targetHash, actual $actualHash)."
    }

    return [pscustomobject]@{
        Valid        = $isValid
        Cancelled    = $false
        Algorithm    = $targetAlgo
        ExpectedHash = $targetHash
        ActualHash   = $actualHash
        FilePath     = $FilePath
        Error        = $errText
    }
}

# ------------------------------------------------------------------------------
# 5. Descarga directa con progreso, cancelacion segura, .part atomico y cache
# ------------------------------------------------------------------------------

function Invoke-AIOEsdDownload {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$CatalogItem,
        [string]$DestinationDir = '',
        [scriptblock]$ProgressCallback = $null,
        [scriptblock]$CancelCheck = $null,
        [switch]$ForceRedownload,
        [int]$TimeoutSec = 30,
        [int]$Connections = 8,
        [long]$MinSegmentBytes = 8388608L
    )

    $effectiveDir = if (-not [string]::IsNullOrWhiteSpace($DestinationDir)) { $DestinationDir } else { Get-AIODescargaIsoCacheDir }
    if (-not (Test-Path -LiteralPath $effectiveDir -PathType Container)) {
        New-Item -Path $effectiveDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    $downloadUrl = [string]$CatalogItem.DownloadUrl
    if (-not (Test-AIODescargaHttpUrl -Url $downloadUrl)) {
        $msg = Get-AIODescargaText -Key 'descargaiso.err_invalid_url' -FormatArgs @($downloadUrl) -Fallback "Invalid URL: $downloadUrl"
        return [pscustomobject]@{
            Success    = $false
            FilePath   = ''
            UsedCache  = $false
            Verified   = $false
            Cancelled  = $false
            HashResult = $null
            Error      = $msg
        }
    }

    $safeFileName = Get-AIODescargaSafeFileName -FileName ([string]$CatalogItem.FileName)
    if ([string]::IsNullOrWhiteSpace($safeFileName)) {
        $msg = Get-AIODescargaText -Key 'descargaiso.err_invalid_filename' -FormatArgs @([string]$CatalogItem.FileName) -Fallback "Invalid filename: $($CatalogItem.FileName)"
        return [pscustomobject]@{
            Success    = $false
            FilePath   = ''
            UsedCache  = $false
            Verified   = $false
            Cancelled  = $false
            HashResult = $null
            Error      = $msg
        }
    }

    $sha1 = if ($null -ne $CatalogItem.PSObject.Properties['Sha1']) { [string]$CatalogItem.Sha1 } else { '' }
    $sha256 = if ($null -ne $CatalogItem.PSObject.Properties['Sha256']) { [string]$CatalogItem.Sha256 } else { '' }
    $hasHash = (-not [string]::IsNullOrWhiteSpace($sha256) -or -not [string]::IsNullOrWhiteSpace($sha1))
    [long]$expectedBytes = 0L
    if ($null -ne $CatalogItem.PSObject.Properties['SizeBytes'] -and $null -ne $CatalogItem.SizeBytes) {
        $expectedBytes = [long]$CatalogItem.SizeBytes
    }

    $finalPath = Join-Path -Path $effectiveDir -ChildPath $safeFileName
    $partPath = "$finalPath.part"

    # Reutilizar cache local si el archivo ya existe y supera verificacion criptografica.
    if (-not $ForceRedownload -and (Test-Path -LiteralPath $finalPath -PathType Leaf)) {
        $existingLen = (Get-Item -LiteralPath $finalPath -ErrorAction Stop).Length
        if ($existingLen -gt 0 -and ($expectedBytes -le 0 -or $existingLen -eq $expectedBytes)) {
            if ($hasHash) {
                $cachedHash = Test-AIOEsdFileHash -FilePath $finalPath -Sha1 $sha1 -Sha256 $sha256 -ProgressCallback $ProgressCallback -CancelCheck $CancelCheck
                if ($cachedHash.Cancelled) {
                    return [pscustomobject]@{
                        Success    = $false
                        FilePath   = ''
                        UsedCache  = $false
                        Verified   = $false
                        Cancelled  = $true
                        HashResult = $cachedHash
                        Error      = $cachedHash.Error
                    }
                }
                if ($cachedHash.Valid) {
                    $reuseMsg = Get-AIODescargaText -Key 'descargaiso.status_cache_reused' -Fallback 'Verified cached file found. Reusing without re-downloading.'
                    if ($null -ne $ProgressCallback) {
                        try {
                            & $ProgressCallback ([pscustomobject]@{
                                Phase           = 'CacheHit'
                                BytesDownloaded = $existingLen
                                TotalBytes      = $existingLen
                                Percent         = 100.0
                                SpeedMBps       = 0.0
                                Message         = $reuseMsg
                            })
                        } catch {}
                    }
                    [void](Update-AIODescargaCatalogItemCacheState -Item $CatalogItem -CacheDir $effectiveDir)
                    return [pscustomobject]@{
                        Success    = $true
                        FilePath   = $finalPath
                        UsedCache  = $true
                        Verified   = $true
                        Cancelled  = $false
                        HashResult = $cachedHash
                        Error      = ''
                    }
                }
                Write-AIODescargaLog -LogLevel WARN -Message "Cached file failed hash verification ($($cachedHash.Error)). Re-downloading: $finalPath"
            } else {
                [void](Update-AIODescargaCatalogItemCacheState -Item $CatalogItem -CacheDir $effectiveDir)
                return [pscustomobject]@{
                    Success    = $true
                    FilePath   = $finalPath
                    UsedCache  = $true
                    Verified   = $false
                    Cancelled  = $false
                    HashResult = $null
                    Error      = ''
                }
            }
        }
    }

    $dlRes = $null
    $hashRes = $null
    try {
        if (Test-Path -LiteralPath $partPath -PathType Leaf) {
            Remove-Item -LiteralPath $partPath -Force -ErrorAction Stop
        }

        Write-AIODescargaLog -LogLevel ACTION -Message "Starting ESD download: $safeFileName -> $partPath"
        $dlRes = Invoke-AIODescargaHttpDownloadToFile -Url $downloadUrl -DestinationFile $partPath -ExpectedBytes $expectedBytes -TimeoutSec $TimeoutSec -ProgressCallback $ProgressCallback -CancelCheck $CancelCheck -Connections $Connections -MinSegmentBytes $MinSegmentBytes

        if ($dlRes.Cancelled) {
            return [pscustomobject]@{
                Success    = $false
                FilePath   = ''
                UsedCache  = $false
                Verified   = $false
                Cancelled  = $true
                HashResult = $null
                Error      = (Get-AIODescargaText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')
            }
        }

        if ($expectedBytes -gt 0 -and $dlRes.BytesDownloaded -ne $expectedBytes) {
            $msg = Get-AIODescargaText -Key 'descargaiso.err_size_mismatch' -FormatArgs @($dlRes.BytesDownloaded, $expectedBytes) -Fallback "Size mismatch: $($dlRes.BytesDownloaded) vs $expectedBytes"
            throw $msg
        }

        $verified = $false
        if ($hasHash) {
            $hashRes = Test-AIOEsdFileHash -FilePath $partPath -Sha1 $sha1 -Sha256 $sha256 -ProgressCallback $ProgressCallback -CancelCheck $CancelCheck
            if ($hashRes.Cancelled) {
                return [pscustomobject]@{
                    Success    = $false
                    FilePath   = ''
                    UsedCache  = $false
                    Verified   = $false
                    Cancelled  = $true
                    HashResult = $hashRes
                    Error      = $hashRes.Error
                }
            }
            if (-not $hashRes.Valid) {
                throw $hashRes.Error
            }
            $verified = $true
        }

        # Renombrado atomico .part -> final solamente tras completar y verificar hash.
        if (Test-Path -LiteralPath $finalPath -PathType Leaf) {
            Remove-Item -LiteralPath $finalPath -Force -ErrorAction Stop
        }
        Move-Item -LiteralPath $partPath -Destination $finalPath -Force -ErrorAction Stop
        [void](Update-AIODescargaCatalogItemCacheState -Item $CatalogItem -CacheDir $effectiveDir)
        Write-AIODescargaLog -LogLevel INFO -Message "ESD download completed and verified=$verified : $finalPath"

        return [pscustomobject]@{
            Success    = $true
            FilePath   = $finalPath
            UsedCache  = $false
            Verified   = $verified
            Cancelled  = $false
            HashResult = $hashRes
            Error      = ''
        }
    } catch {
        Write-AIODescargaLog -LogLevel ERROR -Message "ESD download failed for ${safeFileName}: $($_.Exception.Message)"
        return [pscustomobject]@{
            Success    = $false
            FilePath   = ''
            UsedCache  = $false
            Verified   = $false
            Cancelled  = $false
            HashResult = $hashRes
            Error      = $_.Exception.Message
        }
    } finally {
        if (Test-Path -LiteralPath $partPath -PathType Leaf) {
            Remove-Item -LiteralPath $partPath -Force -ErrorAction SilentlyContinue
        }
    }
}

# ------------------------------------------------------------------------------
# 6. Inspeccion de ediciones dentro del .esd (parser puro + wrapper wimlib)
# ------------------------------------------------------------------------------

function ConvertFrom-AIOWimlibInfoOutput {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$InfoOutput,

        [int]$MinIndex = 4,
        [switch]$IncludeSystemImages
    )

    if ([string]::IsNullOrWhiteSpace($InfoOutput)) {
        return @()
    }

    $blocks = New-Object 'System.Collections.Generic.List[hashtable]'
    $current = $null
    $lines = $InfoOutput -split "`r?`n"

    foreach ($line in $lines) {
        if ($line -match '^\s*Index\s*:\s*(\d+)\s*$') {
            if ($null -ne $current) {
                [void]$blocks.Add($current)
            }
            $current = @{
                Index = [int]$Matches[1]
            }
            continue
        }
        if ($null -eq $current) { continue }
        if ($line -match '^\s*([A-Za-z][A-Za-z0-9 \-]*?)\s*:\s*(.*)$') {
            $k = $Matches[1].Trim()
            $v = $Matches[2].Trim()
            $current[$k] = $v
        }
    }
    if ($null -ne $current) {
        [void]$blocks.Add($current)
    }

    $results = New-Object 'System.Collections.Generic.List[object]'
    foreach ($b in $blocks) {
        $idx = [int]$b['Index']
        if (-not $IncludeSystemImages -and $idx -lt $MinIndex) {
            continue
        }

        $name = if ($b.ContainsKey('Name')) { [string]$b['Name'] } else { '' }
        $desc = if ($b.ContainsKey('Description')) { [string]$b['Description'] } else { '' }
        $displayName = if ($b.ContainsKey('Display Name') -and -not [string]::IsNullOrWhiteSpace($b['Display Name'])) {
            [string]$b['Display Name']
        } else {
            $name
        }
        $editionId = if ($b.ContainsKey('Edition ID')) { [string]$b['Edition ID'] } else { '' }
        $rawArch = if ($b.ContainsKey('Architecture')) { [string]$b['Architecture'] } else { '' }
        $normArch = Get-AIODescargaNormalizedArch -Arch $rawArch
        $langs = if ($b.ContainsKey('Languages')) { [string]$b['Languages'] } else { '' }
        $defLang = if ($b.ContainsKey('Default Language')) { [string]$b['Default Language'] } else { '' }
        $flags = if ($b.ContainsKey('Flags')) { [string]$b['Flags'] } else { '' }
        $buildBase = if ($b.ContainsKey('Build')) { [string]$b['Build'] } else { '' }
        $spBuild = if ($b.ContainsKey('Service Pack Build')) { [string]$b['Service Pack Build'] } else { '' }
        $buildFull = if (-not [string]::IsNullOrWhiteSpace($buildBase) -and -not [string]::IsNullOrWhiteSpace($spBuild)) {
            "$buildBase.$spBuild"
        } else {
            $buildBase
        }

        [long]$totalBytes = 0L
        if ($b.ContainsKey('Total Bytes')) {
            [void][long]::TryParse(([string]$b['Total Bytes'] -replace '[^\d]', ''), [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$totalBytes)
        }

        [void]$results.Add([pscustomobject]@{
            Index           = $idx
            Name            = $name
            Description     = $desc
            DisplayName     = $displayName
            EditionId       = $editionId
            Architecture    = $normArch
            RawArchitecture = $rawArch
            Languages       = $langs
            DefaultLanguage = $defLang
            Build           = $buildFull
            TotalBytes      = $totalBytes
            SizeGB          = [Math]::Round(($totalBytes / 1GB), 2)
            Flags           = $flags
        })
    }

    return @($results.ToArray() | Sort-Object 'Index')
}

function Get-AIOEsdEditions {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$EsdPath,
        [string]$WimlibPath = '',
        [int]$MinIndex = 4,
        [switch]$IncludeSystemImages
    )

    if (-not (Test-Path -LiteralPath $EsdPath -PathType Leaf)) {
        throw (Get-AIODescargaText -Key 'descargaiso.err_file_missing' -FormatArgs @($EsdPath) -Fallback "File does not exist: $EsdPath")
    }

    $wimlibExe = Resolve-AIODescargaToolPath -Tool 'wimlib' -OverridePath $WimlibPath
    if ([string]::IsNullOrWhiteSpace($wimlibExe)) {
        throw (Get-AIODescargaText -Key 'descargaiso.err_no_wimlib' -Fallback 'Tools\wimlib\wimlib-imagex.exe was not found.')
    }

    $tempWork = Join-Path -Path ([System.IO.Path]::GetTempPath()) ('aio_esdinfo_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        $argStr = ('info {0}' -f (Format-AIODescargaWindowsArg $EsdPath))
        $res = Invoke-AIODescargaExternalProcess -FilePath $wimlibExe -ArgumentString $argStr -TempDir $tempWork
        if ($res.ExitCode -ne 0) {
            $detail = Format-AIODescargaCompactProcessError -StdOut $res.StdOut -StdErr $res.StdErr
            if ($detail.Length -gt 400) { $detail = $detail.Substring($detail.Length - 400) }
            throw (Get-AIODescargaText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($res.ExitCode, $detail) -Fallback "wimlib-imagex failed (exit code $($res.ExitCode)): $detail")
        }
        return @(ConvertFrom-AIOWimlibInfoOutput -InfoOutput $res.StdOut -MinIndex $MinIndex -IncludeSystemImages:$IncludeSystemImages)
    } finally {
        if (Test-Path -LiteralPath $tempWork) {
            Remove-Item -LiteralPath $tempWork -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

# ------------------------------------------------------------------------------
# 7. Composicion de imagen (ISO BIOS/UEFI o carpeta, install.wim / install.esd,
#    multi-edicion, integracion opcional .NET 3.5 via DISM, limpieza en finally)
# ------------------------------------------------------------------------------

function New-AIODescargaDismScratch {
    [CmdletBinding()]
    param([string]$Prefix = 'esd')

    $coreCmd = Get-Command -Name 'New-AIODismScratchDir' -ErrorAction SilentlyContinue
    if ($null -ne $coreCmd) {
        return (New-AIODismScratchDir -Prefix $Prefix)
    }
    $fallback = Join-Path -Path ([System.IO.Path]::GetTempPath()) ("AIO_${Prefix}_" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -Path $fallback -ItemType Directory -Force -ErrorAction Stop | Out-Null
    return $fallback
}

function Remove-AIODescargaDismScratch {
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

function Get-AIODescargaCleanVolumeLabel {
    [CmdletBinding()]
    param(
        [string]$Requested = '',
        [string]$SourceFileName = ''
    )

    $raw = if (-not [string]::IsNullOrWhiteSpace($Requested)) {
        $Requested
    } elseif (-not [string]::IsNullOrWhiteSpace($SourceFileName)) {
        [System.IO.Path]::GetFileNameWithoutExtension($SourceFileName)
    } else {
        'WIN_CUSTOM_ISO'
    }

    $clean = ($raw.ToUpperInvariant() -replace '[^A-Z0-9_]', '_') -replace '_+', '_'
    $clean = $clean.Trim('_')
    if ([string]::IsNullOrWhiteSpace($clean)) { $clean = 'WIN_CUSTOM_ISO' }
    if ($clean.Length -gt 32) { $clean = $clean.Substring(0, 32).TrimEnd('_') }
    return $clean
}

function Resolve-AIODescargaSxsSource {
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

function Test-AIODescargaIsLocaleFolderName {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Name = '')

    if ([string]::IsNullOrWhiteSpace($Name)) { return $false }
    $trimmed = $Name.Trim()
    if ($trimmed -notmatch '^[A-Za-z]{2,3}(?:-[A-Za-z]{4})?-[A-Za-z]{2,5}$') { return $false }

    if ($null -eq $script:DescargaISO_KnownCultures) {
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
        $script:DescargaISO_KnownCultures = $set
    }

    return $script:DescargaISO_KnownCultures.Contains($trimmed)
}

function Get-AIODescargaMediaKeepLanguages {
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
                    if (Test-AIODescargaIsLocaleFolderName -Name $code) {
                        [void]$keep.Add($code)
                    }
                }
            }
        } catch {}
    }

    foreach ($el in @($ExplicitLanguages)) {
        if (-not [string]::IsNullOrWhiteSpace([string]$el) -and (Test-AIODescargaIsLocaleFolderName -Name ([string]$el).Trim())) {
            [void]$keep.Add(([string]$el).Trim())
        }
    }

    if ($keep.Count -eq 0) {
        $bootDir = Join-Path -Path $MediaDir -ChildPath 'boot'
        if (Test-Path -LiteralPath $bootDir -PathType Container) {
            foreach ($bd in @(Get-ChildItem -LiteralPath $bootDir -Directory -ErrorAction SilentlyContinue)) {
                if (Test-AIODescargaIsLocaleFolderName -Name $bd.Name) {
                    [void]$keep.Add($bd.Name)
                }
            }
        }
    }

    return @($keep | Sort-Object)
}

function Remove-AIODescargaExtraMediaLanguageFolders {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$MediaDir,
        [string[]]$ExplicitLanguages = @()
    )

    $keep = @(Get-AIODescargaMediaKeepLanguages -MediaDir $MediaDir -ExplicitLanguages $ExplicitLanguages)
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
            Test-AIODescargaIsLocaleFolderName -Name $_.Name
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

function Invoke-AIODescargaApplyMetadataTemplates {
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
                Write-AIODescargaLog -LogLevel WARN -Message "Metadata-Comun.ps1 not found at '$metaComunPath'; skipping automatic metadata normalization."
                return $null
            }
            . $metaComunPath
        }

        $metaRes = Invoke-AIOWimApplyMetadataTemplates -WimPath $WimPath -WimlibPath $WimlibPath -TempDir $TempDir
        if ($null -eq $metaRes) {
            Write-AIODescargaLog -LogLevel WARN -Message "Automatic metadata normalization returned no result for '$WimPath'."
            return $null
        }
        $appliedStr = if ($metaRes.AppliedIndexes.Count -gt 0) { $metaRes.AppliedIndexes -join ',' } else { 'none' }
        $skippedStr = if ($metaRes.SkippedIndexes.Count -gt 0) { $metaRes.SkippedIndexes -join ',' } else { 'none' }
        if ($metaRes.Success) {
            Write-AIODescargaLog -LogLevel INFO -Message "Automatic metadata templates applied to '$WimPath' (Applied=$($metaRes.AppliedCount) [$appliedStr], Skipped=$($metaRes.SkippedCount) [$skippedStr])."
        } else {
            Write-AIODescargaLog -LogLevel WARN -Message "Automatic metadata templates completed with warnings on '$WimPath' (Applied=$($metaRes.AppliedCount) [$appliedStr], Skipped=$($metaRes.SkippedCount) [$skippedStr], Errors=$($metaRes.Errors -join ' | '))."
        }
        return $metaRes
    } catch {
        Write-AIODescargaLog -LogLevel WARN -Message "Automatic metadata template normalization failed on '$WimPath': $($_.Exception.Message)"
        return $null
    }
}

function Invoke-AIOEsdComposeImage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$EsdPath,
        [Parameter(Mandatory = $true)][int[]]$EditionIndexes,
        [Parameter(Mandatory = $true)][string]$OutputPath,
        [ValidateSet('ISO', 'Folder')][string]$OutputFormat = 'ISO',
        [ValidateSet('WIM', 'ESD')][string]$InstallFormat = 'WIM',
        [string]$VolumeLabel = '',
        [string]$Language = '',
        [switch]$KeepAllMediaLanguages,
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

    $emitProgress = {
        param([string]$Phase, [double]$Percent, [string]$Message)
        if ($null -ne $ProgressCallback) {
            $clamped = [Math]::Max(0.0, [Math]::Min(100.0, $Percent))
            try {
                & $ProgressCallback ([pscustomobject]@{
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
        if ($null -ne $CancelCheck) {
            $shouldCancel = $false
            try { $shouldCancel = [bool](& $CancelCheck) } catch {}
            if ($shouldCancel) {
                throw [System.OperationCanceledException]::new((Get-AIODescargaText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.'))
            }
        }
    }

    if (-not (Test-Path -LiteralPath $EsdPath -PathType Leaf)) {
        throw (Get-AIODescargaText -Key 'descargaiso.err_file_missing' -FormatArgs @($EsdPath) -Fallback "File does not exist: $EsdPath")
    }

    $cleanIndexes = @($EditionIndexes | Where-Object { $_ -ge 1 } | Sort-Object -Unique)
    if ($cleanIndexes.Count -eq 0) {
        throw (Get-AIODescargaText -Key 'descargaiso.err_no_indexes' -Fallback 'At least one valid edition index must be specified.')
    }

    $wimlibExe = Resolve-AIODescargaToolPath -Tool 'wimlib' -OverridePath $WimlibPath
    if ([string]::IsNullOrWhiteSpace($wimlibExe)) {
        throw (Get-AIODescargaText -Key 'descargaiso.err_no_wimlib' -Fallback 'Tools\wimlib\wimlib-imagex.exe was not found.')
    }

    $oscdimgExe = ''
    if ($OutputFormat -eq 'ISO') {
        $oscdimgExe = Resolve-AIODescargaToolPath -Tool 'oscdimg' -OverridePath $OscdimgPath
        if ([string]::IsNullOrWhiteSpace($oscdimgExe)) {
            throw (Get-AIODescargaText -Key 'descargaiso.err_no_oscdimg' -Fallback 'Tools\oscdimg.exe was not found.')
        }
    }

    $fullOutputPath = [System.IO.Path]::GetFullPath($OutputPath)
    if ($OutputFormat -eq 'Folder' -and $fullOutputPath -match '^[A-Za-z]:\\?$') {
        throw (Get-AIODescargaText -Key 'descargaiso.err_invalid_dest_folder' -FormatArgs @($fullOutputPath) -Fallback "Invalid destination folder: $fullOutputPath")
    }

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

    $stagingDir = Join-Path -Path $baseWorkRoot -ChildPath ('_AIO_ESD_Stage_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    $mediaDir = Join-Path -Path $stagingDir -ChildPath 'media'
    $mountDir = Join-Path -Path $stagingDir -ChildPath 'mount_netfx3'
    $logTempDir = Join-Path -Path $stagingDir -ChildPath 'logs'
    $isoTmpPath = if ($OutputFormat -eq 'ISO') { "$fullOutputPath.tmp" } else { '' }
    $dismScratch = ''
    $imageMounted = $false
    $netFx3Skipped = $false
    $netFx3Applied = $false
    $metadataApplied = $false
    $cancelled = $false

    try {
        New-Item -Path $mediaDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
        New-Item -Path $logTempDir -ItemType Directory -Force -ErrorAction Stop | Out-Null

        Write-AIODescargaLog -LogLevel ACTION -Message "Compose start: Esd='$EsdPath' Indexes=$($cleanIndexes -join ',') Format=$OutputFormat Install=$InstallFormat NetFx3=$IntegrateNetFx3 Out='$fullOutputPath'"

        # 1. Extraer indice 1 (medios de instalacion / setup)
        & $throwIfCancelled
        $applyArgs = ('apply {0} 1 {1} --no-acls' -f (Format-AIODescargaWindowsArg $EsdPath), (Format-AIODescargaWindowsArg $mediaDir))
        $applyMsg0 = Get-AIODescargaText -Key 'descargaiso.status_composing_extract' -FormatArgs @(0) -Fallback 'Extracting setup media (index 1): 0%'
        & $emitProgress 'ExtractMedia' 2 $applyMsg0
        $applyRes = Invoke-AIODescargaExternalProcess -FilePath $wimlibExe -ArgumentString $applyArgs -TempDir $logTempDir -CancelCheck $CancelCheck -OnOutputProgress {
            param($p)
            $msg = Get-AIODescargaText -Key 'descargaiso.status_composing_extract' -FormatArgs @($p) -Fallback "Extracting setup media (index 1): $p%"
            & $emitProgress 'ExtractMedia' (2 + ($p * 0.13)) $msg
        }
        if ($applyRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIODescargaText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
        if ($applyRes.ExitCode -ne 0) {
            $detail = Format-AIODescargaCompactProcessError -StdOut $applyRes.StdOut -StdErr $applyRes.StdErr
            throw (Get-AIODescargaText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($applyRes.ExitCode, $detail) -Fallback "wimlib-imagex apply failed ($($applyRes.ExitCode)): $detail")
        }

        $sourcesDir = Join-Path -Path $mediaDir -ChildPath 'sources'
        if (-not (Test-Path -LiteralPath $sourcesDir -PathType Container)) {
            New-Item -Path $sourcesDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
        }

        if (-not $KeepAllMediaLanguages) {
            $explicitLangs = if (-not [string]::IsNullOrWhiteSpace($Language)) { @($Language.Trim()) } else { @() }
            $pruneRes = Remove-AIODescargaExtraMediaLanguageFolders -MediaDir $mediaDir -ExplicitLanguages $explicitLangs
            if ($pruneRes.RemovedCount -gt 0) {
                Write-AIODescargaLog -LogLevel INFO -Message "Pruned $($pruneRes.RemovedCount) extra media language folder(s); kept: $($pruneRes.KeptLanguages -join ', ')."
            }
        }

        # 2. Exportar indices 2 & 3 a sources\boot.wim (indice 2 en boot.wim marcado --boot)
        # En el ESD oficial: indice 2 = Windows PE (-> boot.wim #1), indice 3 = Windows Setup (-> boot.wim #2, --boot).
        $bootWimPath = Join-Path -Path $sourcesDir -ChildPath 'boot.wim'
        if (Test-Path -LiteralPath $bootWimPath -PathType Leaf) {
            Remove-Item -LiteralPath $bootWimPath -Force -ErrorAction Stop
        }

        foreach ($bootStep in @(
            @{ Index = 2; BootFlag = '';       BasePct = 15; SpanPct = 8 },
            @{ Index = 3; BootFlag = ' --boot'; BasePct = 23; SpanPct = 10 }
        )) {
            & $throwIfCancelled
            $bootArgs = ('export {0} {1} {2} --compress=LZX{3}' -f (Format-AIODescargaWindowsArg $EsdPath), $bootStep.Index, (Format-AIODescargaWindowsArg $bootWimPath), $bootStep.BootFlag)
            $bootRes = Invoke-AIODescargaExternalProcess -FilePath $wimlibExe -ArgumentString $bootArgs -TempDir $logTempDir -CancelCheck $CancelCheck -OnOutputProgress {
                param($p)
                $overall = $bootStep.BasePct + ($p * $bootStep.SpanPct / 100.0)
                $msg = Get-AIODescargaText -Key 'descargaiso.status_composing_boot' -FormatArgs @($p) -Fallback "Exporting sources\boot.wim (indexes 2 & 3): $p%"
                & $emitProgress 'ExportBoot' $overall $msg
            }
            if ($bootRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIODescargaText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
            if ($bootRes.ExitCode -ne 0) {
                $detail = Format-AIODescargaCompactProcessError -StdOut $bootRes.StdOut -StdErr $bootRes.StdErr
                throw (Get-AIODescargaText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($bootRes.ExitCode, $detail) -Fallback "wimlib-imagex boot export failed ($($bootRes.ExitCode)): $detail")
            }
        }

        # 3. Comprobar origen SxS si se solicito .NET Framework 3.5
        $effectiveSxs = ''
        $doNetFx3 = $false
        if ($IntegrateNetFx3) {
            $effectiveSxs = Resolve-AIODescargaSxsSource -ExplicitPath $SxsSourcePath -MediaDir $mediaDir
            if (-not [string]::IsNullOrWhiteSpace($effectiveSxs)) {
                $doNetFx3 = $true
                Write-AIODescargaLog -LogLevel INFO -Message "NetFx3 SxS source detected: $effectiveSxs"
            } else {
                $netFx3Skipped = $true
                $skipMsg = Get-AIODescargaText -Key 'descargaiso.status_netfx3_skipped' -Fallback 'Warning: No valid SxS source found; continuing without .NET 3.5.'
                Write-AIODescargaLog -LogLevel WARN -Message $skipMsg
                & $emitProgress 'NetFx3Skipped' 34 $skipMsg
            }
        }

        # 4. Exportar ediciones seleccionadas (index 4+) a install.wim o install.esd
        $finalInstallName = if ($InstallFormat -eq 'ESD') { 'install.esd' } else { 'install.wim' }
        $finalInstallPath = Join-Path -Path $sourcesDir -ChildPath $finalInstallName
        if (Test-Path -LiteralPath $finalInstallPath -PathType Leaf) {
            Remove-Item -LiteralPath $finalInstallPath -Force -ErrorAction Stop
        }

        $exportTargetPath = if ($doNetFx3 -and $InstallFormat -eq 'ESD') {
            Join-Path -Path $stagingDir -ChildPath 'work_install.wim'
        } else {
            $finalInstallPath
        }
        $exportCompressFlags = if ($doNetFx3 -or $InstallFormat -eq 'WIM') {
            '--compress=LZX'
        } else {
            '--compress=LZMS --solid'
        }

        $edCount = $cleanIndexes.Count
        $exportEndPct = if ($doNetFx3 -and $InstallFormat -eq 'ESD') {
            58.0
        } elseif ($doNetFx3) {
            65.0
        } else {
            82.0
        }
        $exportSpan = ($exportEndPct - 33.0) / [Math]::Max(1, $edCount)

        for ($i = 0; $i -lt $edCount; $i++) {
            & $throwIfCancelled
            $srcIdx = $cleanIndexes[$i]
            $stepBase = 33.0 + ($i * $exportSpan)
            $expLabelName = Split-Path -Path $exportTargetPath -Leaf
            $expArgs = ('export {0} {1} {2} {3}' -f (Format-AIODescargaWindowsArg $EsdPath), $srcIdx, (Format-AIODescargaWindowsArg $exportTargetPath), $exportCompressFlags)
            $initMsg = Get-AIODescargaText -Key 'descargaiso.status_composing_install' -FormatArgs @(($i + 1), $edCount, $srcIdx, $expLabelName, 0) -Fallback "Exporting edition $($i + 1)/$edCount (index $srcIdx) -> ${expLabelName}: 0%"
            & $emitProgress 'ExportInstall' $stepBase $initMsg

            $expRes = Invoke-AIODescargaExternalProcess -FilePath $wimlibExe -ArgumentString $expArgs -TempDir $logTempDir -CancelCheck $CancelCheck -OnOutputProgress {
                param($p)
                $overall = $stepBase + ($p * $exportSpan / 100.0)
                $msg = Get-AIODescargaText -Key 'descargaiso.status_composing_install' -FormatArgs @(($i + 1), $edCount, $srcIdx, $expLabelName, $p) -Fallback "Exporting edition $($i + 1)/$edCount (index $srcIdx) -> ${expLabelName}: $p%"
                & $emitProgress 'ExportInstall' $overall $msg
            }
            if ($expRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIODescargaText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
            if ($expRes.ExitCode -ne 0) {
                $detail = Format-AIODescargaCompactProcessError -StdOut $expRes.StdOut -StdErr $expRes.StdErr
                throw (Get-AIODescargaText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($expRes.ExitCode, $detail) -Fallback "wimlib-imagex install export failed ($($expRes.ExitCode)): $detail")
            }
        }

        # 5. Integracion opcional de .NET Framework 3.5 via DISM (antes de comprimir a ESD)
        if ($doNetFx3) {
            $dismExe = Resolve-AIODescargaToolPath -Tool 'dism'
            if ([string]::IsNullOrWhiteSpace($dismExe)) {
                $netFx3Skipped = $true
                $warnMsg = Get-AIODescargaText -Key 'descargaiso.status_netfx3_skipped' -Fallback 'Warning: DISM not found; continuing without .NET 3.5.'
                Write-AIODescargaLog -LogLevel WARN -Message $warnMsg
                & $emitProgress 'NetFx3Skipped' 66 $warnMsg
            } else {
                $dismScratch = New-AIODescargaDismScratch -Prefix 'esd_netfx3'
                New-Item -Path $mountDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
                for ($i = 1; $i -le $edCount; $i++) {
                    & $throwIfCancelled
                    $nfxMsg = Get-AIODescargaText -Key 'descargaiso.status_composing_netfx3' -FormatArgs @($i, $edCount) -Fallback "Integrating .NET Framework 3.5 into edition $i/$edCount..."
                    $nfxBase = $exportEndPct + (($i - 1) * (12.0 / [Math]::Max(1, $edCount)))
                    & $emitProgress 'NetFx3' $nfxBase $nfxMsg

                    $mountArgs = ('/Mount-Image /ImageFile:{0} /Index:{1} /MountDir:{2} /ScratchDir:{3}' -f (Format-AIODescargaWindowsArg $exportTargetPath), $i, (Format-AIODescargaWindowsArg $mountDir), (Format-AIODescargaWindowsArg $dismScratch))
                    $mRes = Invoke-AIODescargaExternalProcess -FilePath $dismExe -ArgumentString $mountArgs -TempDir $logTempDir -CancelCheck $CancelCheck
                    if ($mRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIODescargaText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
                    if ($mRes.ExitCode -ne 0) {
                        $detail = Format-AIODescargaCompactProcessError -StdOut $mRes.StdOut -StdErr $mRes.StdErr
                        throw (Get-AIODescargaText -Key 'descargaiso.err_dism_failed' -FormatArgs @($mRes.ExitCode, $detail) -Fallback "DISM Mount-Image failed ($($mRes.ExitCode)): $detail")
                    }
                    $imageMounted = $true

                    $enArgs = ('/Image:{0} /Enable-Feature /FeatureName:NetFx3 /All /LimitAccess /Source:{1} /ScratchDir:{2}' -f (Format-AIODescargaWindowsArg $mountDir), (Format-AIODescargaWindowsArg $effectiveSxs), (Format-AIODescargaWindowsArg $dismScratch))
                    $eRes = Invoke-AIODescargaExternalProcess -FilePath $dismExe -ArgumentString $enArgs -TempDir $logTempDir -CancelCheck $CancelCheck
                    if ($eRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIODescargaText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
                    if ($eRes.ExitCode -ne 0) {
                        $detail = Format-AIODescargaCompactProcessError -StdOut $eRes.StdOut -StdErr $eRes.StdErr
                        throw (Get-AIODescargaText -Key 'descargaiso.err_dism_failed' -FormatArgs @($eRes.ExitCode, $detail) -Fallback "DISM Enable-Feature NetFx3 failed ($($eRes.ExitCode)): $detail")
                    }

                    $unmountArgs = ('/Unmount-Image /MountDir:{0} /Commit /ScratchDir:{1}' -f (Format-AIODescargaWindowsArg $mountDir), (Format-AIODescargaWindowsArg $dismScratch))
                    $uRes = Invoke-AIODescargaExternalProcess -FilePath $dismExe -ArgumentString $unmountArgs -TempDir $logTempDir
                    if ($uRes.ExitCode -ne 0) {
                        $detail = Format-AIODescargaCompactProcessError -StdOut $uRes.StdOut -StdErr $uRes.StdErr
                        throw (Get-AIODescargaText -Key 'descargaiso.err_dism_failed' -FormatArgs @($uRes.ExitCode, $detail) -Fallback "DISM Unmount-Image /Commit failed ($($uRes.ExitCode)): $detail")
                    }
                    $imageMounted = $false
                }
                $netFx3Applied = $true

                if (-not $SkipMetadataTemplates -and (Test-Path -LiteralPath $exportTargetPath -PathType Leaf)) {
                    [void](Invoke-AIODescargaApplyMetadataTemplates -WimPath $exportTargetPath -WimlibPath $wimlibExe -TempDir $logTempDir)
                    $metadataApplied = $true
                }

                if ($InstallFormat -eq 'ESD') {
                    for ($i = 1; $i -le $edCount; $i++) {
                        & $throwIfCancelled
                        $compArgs = ('export {0} {1} {2} --compress=LZMS --solid' -f (Format-AIODescargaWindowsArg $exportTargetPath), $i, (Format-AIODescargaWindowsArg $finalInstallPath))
                        $compRes = Invoke-AIODescargaExternalProcess -FilePath $wimlibExe -ArgumentString $compArgs -TempDir $logTempDir -CancelCheck $CancelCheck -OnOutputProgress {
                            param($p)
                            $overall = 70.0 + ((($i - 1) + ($p / 100.0)) * (12.0 / [Math]::Max(1, $edCount)))
                            $msg = Get-AIODescargaText -Key 'descargaiso.status_composing_compress' -FormatArgs @($p) -Fallback "Compressing install.wim -> install.esd (LZMS solid): $p%"
                            & $emitProgress 'CompressEsd' $overall $msg
                        }
                        if ($compRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIODescargaText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
                        if ($compRes.ExitCode -ne 0) {
                            $detail = Format-AIODescargaCompactProcessError -StdOut $compRes.StdOut -StdErr $compRes.StdErr
                            throw (Get-AIODescargaText -Key 'descargaiso.err_wimlib_failed' -FormatArgs @($compRes.ExitCode, $detail) -Fallback "wimlib-imagex ESD compression failed ($($compRes.ExitCode)): $detail")
                        }
                    }
                    if (Test-Path -LiteralPath $exportTargetPath -PathType Leaf) {
                        Remove-Item -LiteralPath $exportTargetPath -Force -ErrorAction SilentlyContinue
                    }
                }
            }
        }

        # 5b. Aplicar plantillas oficiales de metadatos automaticamente si no se aplicaron antes de comprimir
        if (-not $SkipMetadataTemplates -and -not $metadataApplied -and (Test-Path -LiteralPath $finalInstallPath -PathType Leaf)) {
            [void](Invoke-AIODescargaApplyMetadataTemplates -WimPath $finalInstallPath -WimlibPath $wimlibExe -TempDir $logTempDir)
            $metadataApplied = $true
        }

        # 6. Empaquetado final: ISO booteable BIOS/UEFI (oscdimg) o carpeta lista para editar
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
                throw (Get-AIODescargaText -Key 'descargaiso.err_no_boot_files' -Fallback 'No valid BIOS/UEFI boot files were found in the extracted setup media.')
            }

            $biosArg = if ($hasBios) { Format-AIODescargaWindowsArg $biosBoot } else { '' }
            $uefiArg = if ($hasUefi) { Format-AIODescargaWindowsArg $uefiBoot } else { '' }
            # Mismos indicadores de arranque BIOS/UEFI que Modulo-IsoMaker.ps1
            $bootArg = if ($hasBios -and $hasUefi) {
                "-bootdata:2#p0,e,b$biosArg#pEF,e,b$uefiArg"
            } elseif ($hasUefi) {
                "-b$uefiArg -pEF -e"
            } else {
                "-b$biosArg -p0 -e"
            }

            $label = Get-AIODescargaCleanVolumeLabel -Requested $VolumeLabel -SourceFileName ([System.IO.Path]::GetFileName($EsdPath))
            $srcArg = Format-AIODescargaWindowsArg $mediaDir
            $isoArg = Format-AIODescargaWindowsArg $isoTmpPath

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
                $isoRes = Invoke-AIODescargaExternalProcess -FilePath $oscdimgExe -ArgumentString $attemptArgs -TempDir $logTempDir -CancelCheck $CancelCheck -OnOutputProgress {
                    param($p)
                    $overall = 83.0 + ($p * 0.16)
                    $msg = Get-AIODescargaText -Key 'descargaiso.status_composing_iso' -FormatArgs @($p) -Fallback "Building bootable ISO with oscdimg: $p%"
                    & $emitProgress 'BuildIso' $overall $msg
                }
                if ($isoRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIODescargaText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
                if ($isoRes.ExitCode -eq 0 -and (Test-Path -LiteralPath $isoTmpPath -PathType Leaf)) {
                    $isoSuccess = $true
                    break
                }
                $lastIsoCode = $isoRes.ExitCode
                $lastIsoErr = Format-AIODescargaCompactProcessError -StdOut $isoRes.StdOut -StdErr $isoRes.StdErr
                if (Test-Path -LiteralPath $isoTmpPath -PathType Leaf) {
                    Remove-Item -LiteralPath $isoTmpPath -Force -ErrorAction SilentlyContinue
                }
            }

            if (-not $isoSuccess) {
                throw (Get-AIODescargaText -Key 'descargaiso.err_oscdimg_failed' -FormatArgs @($lastIsoCode, $lastIsoErr) -Fallback "oscdimg failed (exit code $lastIsoCode): $lastIsoErr")
            }

            if (Test-Path -LiteralPath $fullOutputPath -PathType Leaf) {
                Remove-Item -LiteralPath $fullOutputPath -Force -ErrorAction Stop
            }
            Move-Item -LiteralPath $isoTmpPath -Destination $fullOutputPath -Force -ErrorAction Stop
        } else {
            $folderMsg = Get-AIODescargaText -Key 'descargaiso.status_composing_folder' -Fallback 'Copying final structure to the output folder...'
            & $emitProgress 'CopyFolder' 86 $folderMsg
            if (-not (Test-Path -LiteralPath $fullOutputPath -PathType Container)) {
                New-Item -Path $fullOutputPath -ItemType Directory -Force -ErrorAction Stop | Out-Null
            }

            $robocopyExe = Resolve-AIODescargaToolPath -Tool 'robocopy'
            if ([string]::IsNullOrWhiteSpace($robocopyExe)) {
                Copy-Item -Path (Join-Path -Path $mediaDir -ChildPath '*') -Destination $fullOutputPath -Recurse -Force -ErrorAction Stop
            } else {
                $rcArgs = ('{0} {1} /E /R:1 /W:1 /NJH /NJS /NDL /NC /NS /NP' -f (Format-AIODescargaWindowsArg $mediaDir), (Format-AIODescargaWindowsArg $fullOutputPath))
                $rcRes = Invoke-AIODescargaExternalProcess -FilePath $robocopyExe -ArgumentString $rcArgs -TempDir $logTempDir -CancelCheck $CancelCheck
                if ($rcRes.Cancelled) { throw [System.OperationCanceledException]::new((Get-AIODescargaText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')) }
                if ($rcRes.ExitCode -lt 0 -or $rcRes.ExitCode -ge 8) {
                    throw (Get-AIODescargaText -Key 'descargaiso.err_copy_folder_failed' -FormatArgs @($rcRes.ExitCode) -Fallback "Robocopy failed (exit code $($rcRes.ExitCode)).")
                }
            }
        }

        $doneMsg = Get-AIODescargaText -Key 'descargaiso.status_done' -FormatArgs @($fullOutputPath) -Fallback "Operation completed: $fullOutputPath"
        & $emitProgress 'Done' 100 $doneMsg
        Write-AIODescargaLog -LogLevel INFO -Message "Compose finished: $fullOutputPath (NetFx3Applied=$netFx3Applied, NetFx3Skipped=$netFx3Skipped)"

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
            Success       = $true
            Cancelled     = $false
            OutputPath    = $fullOutputPath
            OutputFormat  = $OutputFormat
            InstallFormat = $InstallFormat
            NetFx3Applied = $netFx3Applied
            NetFx3Skipped = $netFx3Skipped
            Error         = ''
        }
    } catch [System.OperationCanceledException] {
        $cancelled = $true
        Write-AIODescargaLog -LogLevel WARN -Message "Compose cancelled by user."
        return [pscustomobject]@{
            Success       = $false
            Cancelled     = $true
            OutputPath    = ''
            OutputFormat  = $OutputFormat
            InstallFormat = $InstallFormat
            NetFx3Applied = $false
            NetFx3Skipped = $netFx3Skipped
            Error         = (Get-AIODescargaText -Key 'descargaiso.err_cancelled' -Fallback 'Operation cancelled.')
        }
    } catch {
        Write-AIODescargaLog -LogLevel ERROR -Message "Compose failed: $($_.Exception.Message)"
        return [pscustomobject]@{
            Success       = $false
            Cancelled     = $false
            OutputPath    = ''
            OutputFormat  = $OutputFormat
            InstallFormat = $InstallFormat
            NetFx3Applied = $false
            NetFx3Skipped = $netFx3Skipped
            Error         = $_.Exception.Message
        }
    } finally {
        if ($imageMounted -and (Test-Path -LiteralPath $mountDir -PathType Container)) {
            $cleanupDism = Resolve-AIODescargaToolPath -Tool 'dism'
            if (-not [string]::IsNullOrWhiteSpace($cleanupDism)) {
                $discardArgs = ('/Unmount-Image /MountDir:{0} /Discard' -f (Format-AIODescargaWindowsArg $mountDir))
                if (-not [string]::IsNullOrWhiteSpace($dismScratch)) {
                    $discardArgs += (' /ScratchDir:{0}' -f (Format-AIODescargaWindowsArg $dismScratch))
                }
                try { [void](Invoke-AIODescargaExternalProcess -FilePath $cleanupDism -ArgumentString $discardArgs -TempDir $logTempDir) } catch {}
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($dismScratch)) {
            Remove-AIODescargaDismScratch -Path $dismScratch
        }
        if (-not [string]::IsNullOrWhiteSpace($isoTmpPath) -and (Test-Path -LiteralPath $isoTmpPath -PathType Leaf)) {
            Remove-Item -LiteralPath $isoTmpPath -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $stagingDir) {
            Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        if ($cancelled) {
            Write-AIODescargaLog -LogLevel INFO -Message 'Compose staging cleanup completed after cancellation.'
        }
    }
}

function Invoke-AIODescargaIsoExpiredCacheCleanup {
    [CmdletBinding()]
    param(
        [string]$CacheDir = '',
        [double]$MaxAgeHours = 48,
        [datetime]$ReferenceUtc = ([datetime]::UtcNow)
    )

    $effectiveCache = if (-not [string]::IsNullOrWhiteSpace($CacheDir)) {
        [System.IO.Path]::GetFullPath($CacheDir)
    } else {
        Get-AIODescargaIsoCacheDir
    }
    $removedUupDirs = New-Object 'System.Collections.Generic.List[string]'
    $removedEsdFiles = New-Object 'System.Collections.Generic.List[string]'
    $errors = New-Object 'System.Collections.Generic.List[string]'
    [long]$freedBytes = 0L

    $refUtc = $ReferenceUtc.ToUniversalTime()
    $cutoffUtc = $refUtc.AddHours(-1.0 * $MaxAgeHours)

    if ($MaxAgeHours -le 0 -or -not (Test-Path -LiteralPath $effectiveCache -PathType Container)) {
        return [pscustomobject]@{
            CacheDir        = $effectiveCache
            MaxAgeHours     = $MaxAgeHours
            CutoffUtc       = $cutoffUtc
            Skipped         = ($MaxAgeHours -le 0)
            RemovedUupDirs  = @($removedUupDirs.ToArray())
            RemovedEsdFiles = @($removedEsdFiles.ToArray())
            RemovedCount    = 0
            FreedBytes      = $freedBytes
            Errors          = @($errors.ToArray())
        }
    }

    $cacheRootPrefix = $effectiveCache.TrimEnd('\', '/') + '\'

    # 1. Carpetas de compilaciones UUP (CacheDir\UUP\*)
    $uupRoot = Join-Path -Path $effectiveCache -ChildPath 'UUP'
    if (Test-Path -LiteralPath $uupRoot -PathType Container) {
        $uupRootItem = $null
        try { $uupRootItem = Get-Item -LiteralPath $uupRoot -Force -ErrorAction Stop } catch { $uupRootItem = $null }
        if ($null -ne $uupRootItem -and (($uupRootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0)) {
            $uupRootPrefix = ([System.IO.Path]::GetFullPath($uupRoot)).TrimEnd('\', '/') + '\'
            $uupDirs = @(Get-ChildItem -LiteralPath $uupRoot -Directory -Force -ErrorAction SilentlyContinue)
            foreach ($dir in $uupDirs) {
                if (($dir.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                    continue
                }
                $dirFull = ([System.IO.Path]::GetFullPath($dir.FullName)).TrimEnd('\', '/')
                if (-not $dirFull.StartsWith($uupRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                    continue
                }

                # Recorrido iterativo para no seguir junctions/symlinks anidados en PS 5.1.
                $latestUtc = $dir.LastWriteTimeUtc
                [long]$dirBytes = 0L
                $hasNestedReparse = $false
                $pending = New-Object 'System.Collections.Generic.Stack[string]'
                $pending.Push($dirFull)

                while ($pending.Count -gt 0 -and -not $hasNestedReparse) {
                    $curr = $pending.Pop()
                    $subDirs = @(Get-ChildItem -LiteralPath $curr -Directory -Force -ErrorAction SilentlyContinue)
                    foreach ($sub in $subDirs) {
                        if (($sub.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                            $hasNestedReparse = $true
                            break
                        }
                        $pending.Push($sub.FullName)
                    }
                    if ($hasNestedReparse) { break }

                    $files = @(Get-ChildItem -LiteralPath $curr -File -Force -ErrorAction SilentlyContinue)
                    foreach ($f in $files) {
                        if (($f.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                            continue
                        }
                        if ($f.LastWriteTimeUtc -gt $latestUtc) {
                            $latestUtc = $f.LastWriteTimeUtc
                        }
                        $dirBytes += $f.Length
                    }
                }

                if ($hasNestedReparse) {
                    Write-AIODescargaLog -LogLevel WARN -Message "Skipping UUP cache folder containing reparse point: '$dirFull'"
                    continue
                }

                if ($latestUtc -lt $cutoffUtc) {
                    try {
                        Remove-Item -LiteralPath $dirFull -Recurse -Force -ErrorAction Stop
                        [void]$removedUupDirs.Add($dir.Name)
                        $freedBytes += $dirBytes
                        Write-AIODescargaLog -LogLevel INFO -Message "Removed expired UUP cache folder '$($dir.Name)' (last modified UTC: $($latestUtc.ToString('o')), $([Math]::Round($dirBytes / 1MB, 1)) MB)."
                    } catch {
                        $errMsg = "Failed removing expired UUP folder '$($dir.Name)': $($_.Exception.Message)"
                        [void]$errors.Add($errMsg)
                        Write-AIODescargaLog -LogLevel WARN -Message $errMsg
                    }
                }
            }
        }
    }

    # 2. Archivos ESD base y descargas parciales .esd.part (CacheDir\*.esd / *.esd.part)
    #    No toca Catalogs\ ni otros archivos.
    $esdFiles = @(Get-ChildItem -LiteralPath $effectiveCache -File -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '(?i)\.esd(\.part)?$' })
    foreach ($file in $esdFiles) {
        if (($file.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            continue
        }
        $fileFull = [System.IO.Path]::GetFullPath($file.FullName)
        if (-not $fileFull.StartsWith($cacheRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            continue
        }
        if ($file.LastWriteTimeUtc -lt $cutoffUtc) {
            [long]$fBytes = $file.Length
            try {
                Remove-Item -LiteralPath $fileFull -Force -ErrorAction Stop
                [void]$removedEsdFiles.Add($file.Name)
                $freedBytes += $fBytes
                Write-AIODescargaLog -LogLevel INFO -Message "Removed expired ESD cache file '$($file.Name)' (last modified UTC: $($file.LastWriteTimeUtc.ToString('o')), $([Math]::Round($fBytes / 1MB, 1)) MB)."
            } catch {
                $errMsg = "Failed removing expired ESD file '$($file.Name)': $($_.Exception.Message)"
                [void]$errors.Add($errMsg)
                Write-AIODescargaLog -LogLevel WARN -Message $errMsg
            }
        }
    }

    if ($removedUupDirs.Count -gt 0 -or $removedEsdFiles.Count -gt 0) {
        Write-AIODescargaLog -LogLevel INFO -Message "Expired cache cleanup (> ${MaxAgeHours}h): removed $($removedUupDirs.Count) UUP folder(s), $($removedEsdFiles.Count) ESD file(s), freed $([Math]::Round($freedBytes / 1MB, 1)) MB."
    }

    return [pscustomobject]@{
        CacheDir        = $effectiveCache
        MaxAgeHours     = $MaxAgeHours
        CutoffUtc       = $cutoffUtc
        Skipped         = $false
        RemovedUupDirs  = @($removedUupDirs.ToArray())
        RemovedEsdFiles = @($removedEsdFiles.ToArray())
        RemovedCount    = ($removedUupDirs.Count + $removedEsdFiles.Count)
        FreedBytes      = $freedBytes
        Errors          = @($errors.ToArray())
    }
}

# ------------------------------------------------------------------------------
# 8. Interfaz grafica WinForms oscura (#1E1E1E / #232327 / #2B2B30) con
#    DataGridView oscuro, controles de alto contraste y selector UUP / Base ESD
# ------------------------------------------------------------------------------

function Get-AIODescargaUupCatalogCacheDir {
    [CmdletBinding()]
    param([string]$CacheDir = '')

    $effectiveCache = if (-not [string]::IsNullOrWhiteSpace($CacheDir)) {
        [System.IO.Path]::GetFullPath($CacheDir)
    } else {
        Get-AIODescargaIsoCacheDir
    }
    if ($effectiveCache -match '(?i)[\\/]Catalogs[\\/]UUP[\\/]?$') {
        if (-not (Test-Path -LiteralPath $effectiveCache -PathType Container)) {
            New-Item -Path $effectiveCache -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
        }
        return $effectiveCache
    }
    $targetDir = Join-Path -Path $effectiveCache -ChildPath 'Catalogs\UUP'
    if (-not (Test-Path -LiteralPath $targetDir -PathType Container)) {
        New-Item -Path $targetDir -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
    }
    # Compatibilidad retroactiva no destructiva: si hay caches JSON antiguos en la raiz de DescargasISO
    # que aun no existen en Catalogs\UUP, copiarlos sin borrar los originales.
    if (Test-Path -LiteralPath $effectiveCache -PathType Container) {
        $legacyPatterns = @('builds_all_latest.json', 'langs_*.json', 'editions_*.json', 'files_*.json')
        foreach ($pat in $legacyPatterns) {
            $legacyFiles = @(Get-ChildItem -LiteralPath $effectiveCache -Filter $pat -File -ErrorAction SilentlyContinue)
            foreach ($lf in $legacyFiles) {
                if ($lf.Length -le 0) { continue }
                $dest = Join-Path -Path $targetDir -ChildPath $lf.Name
                if (-not (Test-Path -LiteralPath $dest -PathType Leaf)) {
                    try { Copy-Item -LiteralPath $lf.FullName -Destination $dest -ErrorAction Stop } catch {}
                }
            }
        }
    }
    return $targetDir
}

function Get-AIODescargaLocalUupManifest {
    [CmdletBinding()]
    param([string]$LocalDir = '')

    if ([string]::IsNullOrWhiteSpace($LocalDir)) { return $null }
    if (-not (Test-Path -LiteralPath $LocalDir -PathType Container)) { return $null }
    $manifestPath = Join-Path -Path $LocalDir -ChildPath 'uup-manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { return $null }
    try {
        $raw = [System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8)
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        $obj = $raw | ConvertFrom-Json
        if ($null -eq $obj) { return $null }
        return $obj
    } catch {
        return $null
    }
}

function Test-AIODescargaUupLocalComplete {
    [CmdletBinding()]
    param(
        [string]$LocalDir = '',
        [string]$UpdateId = '',
        [string]$Language = '',
        [string[]]$Editions = @()
    )

    $manifest = Get-AIODescargaLocalUupManifest -LocalDir $LocalDir
    if ($null -eq $manifest) { return $false }

    $completeProp = $manifest.PSObject.Properties['Complete']
    if ($null -eq $completeProp -or -not [bool]$completeProp.Value) { return $false }

    if (-not [string]::IsNullOrWhiteSpace($UpdateId)) {
        $mIdProp = $manifest.PSObject.Properties['UpdateId']
        $mId = if ($null -ne $mIdProp) { [string]$mIdProp.Value } else { '' }
        if (-not [string]::Equals($mId.Trim(), $UpdateId.Trim(), [System.StringComparison]::OrdinalIgnoreCase)) {
            return $false
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($Language)) {
        $mLangProp = $manifest.PSObject.Properties['Language']
        $mLang = if ($null -ne $mLangProp) { [string]$mLangProp.Value } else { '' }
        if (-not [string]::Equals($mLang.Trim(), $Language.Trim(), [System.StringComparison]::OrdinalIgnoreCase)) {
            return $false
        }
    }

    if ($Editions -and $Editions.Count -gt 0) {
        $mEdsProp = $manifest.PSObject.Properties['Editions']
        $mEds = if ($null -ne $mEdsProp -and $null -ne $mEdsProp.Value) {
            @($mEdsProp.Value | ForEach-Object { ([string]$_).Trim().ToLowerInvariant() })
        } else {
            @()
        }
        foreach ($reqEd in $Editions) {
            $normEd = ([string]$reqEd).Trim().ToLowerInvariant()
            if ([string]::IsNullOrWhiteSpace($normEd)) { continue }
            if ($mEds -notcontains $normEd) { return $false }
        }
    }

    $filesProp = $manifest.PSObject.Properties['Files']
    $filesList = if ($null -ne $filesProp -and $null -ne $filesProp.Value) { @($filesProp.Value) } else { @() }
    if ($filesList.Count -eq 0) { return $false }

    foreach ($f in $filesList) {
        if ($null -eq $f) { return $false }
        $fNameProp = $f.PSObject.Properties['FileName']
        $fName = if ($null -ne $fNameProp) { Get-AIODescargaSafeFileName -FileName ([string]$fNameProp.Value) } else { '' }
        if ([string]::IsNullOrWhiteSpace($fName)) { return $false }
        $fp = Join-Path -Path $LocalDir -ChildPath $fName
        if (-not (Test-Path -LiteralPath $fp -PathType Leaf)) { return $false }
        try {
            $fi = Get-Item -LiteralPath $fp -ErrorAction Stop
            $szProp = $f.PSObject.Properties['SizeBytes']
            [long]$expectedSz = 0L
            if ($null -ne $szProp -and $null -ne $szProp.Value) {
                $expectedSz = [long]$szProp.Value
            }
            if ($expectedSz -gt 0 -and $fi.Length -ne $expectedSz) { return $false }
            if ($expectedSz -le 0 -and $fi.Length -le 0) { return $false }
        } catch {
            return $false
        }
    }

    return $true
}

function Update-AIODescargaUupBuildState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$BuildItem,
        [string]$CacheDir = ''
    )

    $effectiveCache = if (-not [string]::IsNullOrWhiteSpace($CacheDir)) { $CacheDir } else { Get-AIODescargaIsoCacheDir }
    $uupRoot = Join-Path -Path $effectiveCache -ChildPath 'UUP'
    $localDir = ''
    if ($null -ne $BuildItem.PSObject.Properties['LocalDir'] -and -not [string]::IsNullOrWhiteSpace([string]$BuildItem.LocalDir)) {
        $candLocal = [string]$BuildItem.LocalDir
        if (Test-Path -LiteralPath $candLocal -PathType Container) {
            $localDir = $candLocal
        }
    }
    if ([string]::IsNullOrWhiteSpace($localDir) -and (Test-Path -LiteralPath $uupRoot -PathType Container)) {
        $uid = [string]$BuildItem.UpdateId
        if (-not [string]::IsNullOrWhiteSpace($uid)) {
            $matchDir = Get-ChildItem -LiteralPath $uupRoot -Directory -ErrorAction SilentlyContinue | Where-Object {
                $_.Name -like "${uid}_*" -or $_.Name -ieq $uid
            } | Select-Object -First 1
            if ($null -ne $matchDir) { $localDir = $matchDir.FullName }
        }
    }

    $isDownloaded = $false
    if (-not [string]::IsNullOrWhiteSpace($localDir) -and (Test-Path -LiteralPath $localDir -PathType Container)) {
        $manifestObj = Get-AIODescargaLocalUupManifest -LocalDir $localDir
        if ($null -ne $manifestObj) {
            $cProp = $manifestObj.PSObject.Properties['Complete']
            if ($null -eq $cProp -or [bool]$cProp.Value) {
                $isDownloaded = $true
            }
        }
    }

    $st = Get-AIODescargaStatusObject -IsDownloaded $isDownloaded
    if ($null -ne $BuildItem.PSObject.Properties['LocalDir']) {
        $BuildItem.LocalDir = $localDir
    } else {
        Add-Member -InputObject $BuildItem -NotePropertyName 'LocalDir' -NotePropertyValue $localDir -Force
    }
    if ($null -ne $BuildItem.PSObject.Properties['IsDownloaded']) {
        $BuildItem.IsDownloaded = $isDownloaded
    } else {
        Add-Member -InputObject $BuildItem -NotePropertyName 'IsDownloaded' -NotePropertyValue $isDownloaded -Force
    }
    if ($null -ne $BuildItem.PSObject.Properties['StatusCode']) {
        $BuildItem.StatusCode = $st.Code
    } else {
        Add-Member -InputObject $BuildItem -NotePropertyName 'StatusCode' -NotePropertyValue $st.Code -Force
    }
    if ($null -ne $BuildItem.PSObject.Properties['Status']) {
        $BuildItem.Status = $st.Text
    } else {
        Add-Member -InputObject $BuildItem -NotePropertyName 'Status' -NotePropertyValue $st.Text -Force
    }
    return $BuildItem
}

function Filter-AIOUupBuildsClient {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$Items = @(),
        [string]$Version = '',
        [string]$Architecture = ''
    )

    if ($null -eq $Items -or $Items.Count -eq 0) { return @() }
    $isAll = {
        param([string]$Val)
        if ([string]::IsNullOrWhiteSpace($Val)) { return $true }
        $t = $Val.Trim()
        return ($t -eq '*' -or $t -in @('All', 'Todas', 'Todos'))
    }
    $fVer = -not (& $isAll $Version)
    $fArch = -not (& $isAll $Architecture)
    $vNeedle = if ($fVer) { $Version.Trim() } else { '' }
    $isWin11Filter = $fVer -and ($vNeedle -match '(?i)\bWindows\s*11\b')
    $aNeedle = if ($fArch) { Get-AIODescargaNormalizedArch -Arch $Architecture } else { '' }

    $out = New-Object 'System.Collections.Generic.List[object]'
    foreach ($it in $Items) {
        if ($null -eq $it) { continue }
        $ia = Get-AIODescargaNormalizedArch -Arch ([string]$it.Architecture)
        if ($isWin11Filter -and [string]::Equals($ia, 'x86', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($fVer) {
            $iv = [string]$it.Version
            if (-not [string]::Equals($iv, $vNeedle, [System.StringComparison]::OrdinalIgnoreCase) -and
                $iv.IndexOf($vNeedle, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
                continue
            }
        }
        if ($fArch) {
            if (-not [string]::Equals($ia, $aNeedle, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        }
        [void]$out.Add($it)
    }
    return @($out.ToArray())
}

function Get-AIODescargaAvailableArchitectures {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$Items = @(),
        [string]$SelectedVersion = ''
    )

    if ($null -eq $Items -or $Items.Count -eq 0) { return @() }

    $tVer = if ($null -ne $SelectedVersion) { $SelectedVersion.Trim() } else { '' }
    $hasVerFilter = (-not [string]::IsNullOrWhiteSpace($tVer)) -and ($tVer -ne '*') -and ($tVer -notin @('All', 'Todas', 'Todos'))
    $isWin11 = $hasVerFilter -and ($tVer -match '(?i)\bWindows\s*11\b')

    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($it in $Items) {
        if ($null -eq $it) { continue }
        if ($hasVerFilter) {
            $iv = [string]$it.Version
            $ib = [string]$it.Build
            $vMatch = ([string]::Equals($iv, $tVer, [System.StringComparison]::OrdinalIgnoreCase)) -or
                      ([string]::Equals($ib, $tVer, [System.StringComparison]::OrdinalIgnoreCase)) -or
                      ($iv.IndexOf($tVer, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) -or
                      ($ib.IndexOf($tVer, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
            if (-not $vMatch) { continue }
        }
        $arch = Get-AIODescargaNormalizedArch -Arch ([string]$it.Architecture)
        if ([string]::IsNullOrWhiteSpace($arch)) { continue }
        if ($isWin11 -and [string]::Equals($arch, 'x86', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        [void]$seen.Add($arch)
    }

    return @($seen | Sort-Object -Property @(
        @{ Expression = {
            switch ($_.ToLowerInvariant()) {
                'x64'   { 0 }
                'arm64' { 1 }
                'x86'   { 2 }
                default { 3 }
            }
        }; Ascending = $true },
        @{ Expression = { $_ }; Ascending = $true }
    ))
}

function Test-AIODescargaIsBlockedWin10UupItem {
    [CmdletBinding()]
    param([AllowNull()]$Item = $null)

    # Retired: Windows 10 22H2+ UUP builds are now supported via Modulo-Actualizaciones.ps1
    # (including automatic offline ESU preparation when applicable).
    return $false
}

function New-DescargaISOForm {
    [CmdletBinding()]
    param(
        [string]$InitialMode = 'UUP',
        [scriptblock]$OnReady = $null
    )

    Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop

    $hasUupModule = ($null -ne (Get-Command -Name 'Get-AIOUupBuilds' -ErrorAction SilentlyContinue))
    $effectiveStartMode = if ($InitialMode -eq 'UUP' -and $hasUupModule) { 'UUP' } elseif ($InitialMode -eq 'ESD') { 'ESD' } elseif ($hasUupModule) { 'UUP' } else { 'ESD' }

    $script:DescargaISO_Busy = $false
    $script:DescargaISO_CancelRequested = $false
    $script:DescargaISO_SourceMode = $effectiveStartMode
    $script:DescargaISO_SuppressEvents = $false
    $script:DescargaISO_EsdCatalog = @()
    $script:DescargaISO_EsdFiltered = @()
    $script:DescargaISO_UupCatalog = @()
    $script:DescargaISO_UupFiltered = @()
    $script:DescargaISO_CurrentEsdPath = ''
    $script:DescargaISO_EsdEditions = @()
    $script:DescargaISO_CurrentUupId = ''
    $script:DescargaISO_CurrentUupBuild = $null
    $script:DescargaISO_UupLangs = @()
    $script:DescargaISO_UupEditions = @()
    $script:DescargaISO_UupLangLoadedForId = ''
    $script:DescargaISO_CacheDir = Get-AIODescargaIsoCacheDir
    $script:DescargaISO_GridPlaceholder = ''
    $script:DescargaISO_PrevVerIdx = 0
    $script:DescargaISO_PrevArchIdx = 0
    $script:DescargaISO_PrevLangIdx = 0
    $script:DescargaISO_ProgressPct = 0
    $script:DescargaISO_ProgressMarquee = $false
    $script:DescargaISO_MarqueePos = 0
    $toolTip = $null

    $ownedFonts = New-Object 'System.Collections.Generic.List[System.Drawing.Font]'
    $trackFont = {
        param([System.Drawing.Font]$Font)
        if ($null -ne $Font) { [void]$ownedFonts.Add($Font) }
        return $Font
    }

    # --- Paleta oscura coherente (#1E1E1E / #232327 / #2B2B30) ---
    $uiBg = [System.Drawing.Color]::FromArgb(30, 30, 30)             # #1E1E1E
    $uiGridBg = [System.Drawing.Color]::FromArgb(35, 35, 39)         # #232327
    $uiGridAlt = [System.Drawing.Color]::FromArgb(40, 40, 45)        # #28282D
    $uiSurface = [System.Drawing.Color]::FromArgb(43, 43, 48)        # #2B2B30
    $uiGridLine = [System.Drawing.Color]::FromArgb(56, 56, 61)       # #38383D
    $uiSelectBg = [System.Drawing.Color]::FromArgb(14, 99, 156)      # #0E639C
    $uiBtnDark = [System.Drawing.Color]::FromArgb(58, 58, 64)        # #3A3A40
    $uiBtnBorder = [System.Drawing.Color]::FromArgb(85, 85, 94)      # #55555E
    $uiBtnDisBg = [System.Drawing.Color]::FromArgb(45, 45, 50)       # #2D2D32
    $uiBtnDisFg = [System.Drawing.Color]::FromArgb(128, 128, 138)    # #80808A
    $uiBtnDisBorder = [System.Drawing.Color]::FromArgb(66, 66, 74)   # #42424A
    $uiText = [System.Drawing.Color]::FromArgb(230, 230, 230)        # #E6E6E6
    $uiMuted = [System.Drawing.Color]::FromArgb(164, 164, 174)       # #A4A4AE
    $uiCyan = [System.Drawing.Color]::FromArgb(79, 193, 255)         # #4FC1FF
    $uiOrange = [System.Drawing.Color]::FromArgb(229, 160, 68)       # #E5A044
    $uiGreen = [System.Drawing.Color]::FromArgb(78, 201, 120)        # #4EC978
    $uiTomato = [System.Drawing.Color]::FromArgb(240, 106, 94)       # #F06A5E
    $uiBlueBtn = [System.Drawing.Color]::FromArgb(40, 100, 200)      # #2864C8
    $uiTealBtn = [System.Drawing.Color]::FromArgb(14, 122, 122)      # #0E7A7A
    $uiRedBtn = [System.Drawing.Color]::FromArgb(180, 40, 60)        # #B4283C
    $uiGreenBtn = [System.Drawing.Color]::FromArgb(34, 139, 34)      # #228B22
    $uiCancelBg = [System.Drawing.Color]::FromArgb(230, 138, 0)      # #E68A00
    $uiCancelFg = [System.Drawing.Color]::FromArgb(20, 20, 20)       # #141414

    $fontRegular = & $trackFont (New-Object System.Drawing.Font('Segoe UI', 9))
    $fontBold = & $trackFont (New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold))
    $fontTitle = & $trackFont (New-Object System.Drawing.Font('Segoe UI', 14.5, [System.Drawing.FontStyle]::Bold))
    $fontBtnBold = & $trackFont (New-Object System.Drawing.Font('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold))
    $fontCtaBold = & $trackFont (New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold))

    $form = New-Object System.Windows.Forms.Form
    $form.Text = Get-AIOString 'descargaiso.form_title'
    $form.ClientSize = New-Object System.Drawing.Size(1120, 770)
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.BackColor = $uiBg
    $form.ForeColor = $uiText
    $form.Font = $fontRegular
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $form.MaximizeBox = $false
    $form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Dpi

    # Helpers de estilo de alto contraste (evitan botones negros/ilegibles y grids blancos en WinForms)
    $registerButtonPalette = {
        param(
            [System.Windows.Forms.Button]$Button,
            [System.Drawing.Color]$ActiveBg,
            [System.Drawing.Color]$ActiveFg,
            [System.Drawing.Color]$ActiveBorder,
            [int]$BorderSize = 1
        )
        $Button.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $Button.UseVisualStyleBackColor = $false
        $Button.FlatAppearance.BorderSize = $BorderSize
        $Button.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(
            [Math]::Min(255, $ActiveBg.R + 18),
            [Math]::Min(255, $ActiveBg.G + 18),
            [Math]::Min(255, $ActiveBg.B + 18)
        )
        $Button.Tag = @{
            ActiveBg       = $ActiveBg
            ActiveFg       = $ActiveFg
            ActiveBorder   = $ActiveBorder
            BorderSize     = $BorderSize
            LogicalEnabled = $true
        }
        $Button.BackColor = $ActiveBg
        $Button.ForeColor = $ActiveFg
        $Button.FlatAppearance.BorderColor = $ActiveBorder
        $Button.Cursor = [System.Windows.Forms.Cursors]::Hand
    }

    $setBtnState = {
        param([System.Windows.Forms.Button]$Button, [bool]$IsActive)
        $meta = $Button.Tag
        if ($null -eq $meta) { return }
        $meta.LogicalEnabled = $IsActive
        # Mantenemos Enabled=$true para que WinForms NO sobrescriba ForeColor a negro sobre fondo oscuro.
        $Button.Enabled = $true
        if ($IsActive) {
            $Button.BackColor = $meta.ActiveBg
            $Button.ForeColor = $meta.ActiveFg
            $Button.FlatAppearance.BorderColor = $meta.ActiveBorder
            $Button.FlatAppearance.BorderSize = $meta.BorderSize
            $Button.Cursor = [System.Windows.Forms.Cursors]::Hand
        } else {
            $Button.BackColor = $uiBtnDisBg
            $Button.ForeColor = $uiBtnDisFg
            $Button.FlatAppearance.BorderColor = $uiBtnDisBorder
            $Button.FlatAppearance.BorderSize = 1
            $Button.Cursor = [System.Windows.Forms.Cursors]::Default
        }
        $Button.Invalidate()
    }

    $drawDarkComboItem = {
        param($sender, $e)
        if ($e.Index -lt 0 -or $e.Index -ge $sender.Items.Count) {
            $bgBrush = New-Object System.Drawing.SolidBrush($uiSurface)
            try { $e.Graphics.FillRectangle($bgBrush, $e.Bounds) } finally { $bgBrush.Dispose() }
            return
        }
        $isSelected = (($e.State -band [System.Windows.Forms.DrawItemState]::Selected) -ne 0)
        $isComboEdit = (($e.State -band [System.Windows.Forms.DrawItemState]::ComboBoxEdit) -ne 0)
        $bgColor = if ($isSelected -and -not $isComboEdit -and -not $script:DescargaISO_Busy) { $uiSelectBg } else { $uiSurface }
        $fgColor = if ($script:DescargaISO_Busy) { $uiBtnDisFg } else { $uiText }
        $bgBrush = New-Object System.Drawing.SolidBrush($bgColor)
        try {
            $e.Graphics.FillRectangle($bgBrush, $e.Bounds)
            $itemText = [string]$sender.Items[$e.Index]
            $textRect = New-Object System.Drawing.Rectangle(($e.Bounds.X + 4), $e.Bounds.Y, [Math]::Max(1, $e.Bounds.Width - 6), $e.Bounds.Height)
            $flags = [System.Windows.Forms.TextFormatFlags]::Left -bor
                     [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor
                     [System.Windows.Forms.TextFormatFlags]::EndEllipsis -bor
                     [System.Windows.Forms.TextFormatFlags]::NoPrefix
            [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, $itemText, $sender.Font, $textRect, $fgColor, $flags)
        } finally {
            $bgBrush.Dispose()
        }
    }

    $newDarkCombo = {
        param([int]$X, [int]$Y, [int]$W)
        $cmb = New-Object System.Windows.Forms.ComboBox
        $cmb.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
        $cmb.DrawMode = [System.Windows.Forms.DrawMode]::OwnerDrawFixed
        $cmb.ItemHeight = 20
        $cmb.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $cmb.Location = New-Object System.Drawing.Point($X, $Y)
        $cmb.Size = New-Object System.Drawing.Size($W, 26)
        $cmb.BackColor = $uiSurface
        $cmb.ForeColor = $uiText
        $cmb.Add_DrawItem($drawDarkComboItem)
        $cmb.Add_DropDown({
            param($sender, $e)
            if ($script:DescargaISO_Busy) {
                $sender.DroppedDown = $false
            }
        })
        return $cmb
    }

    # --- Cabecera ---
    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text = Get-AIOString 'descargaiso.header_title'
    $lblTitle.Font = $fontTitle
    $lblTitle.ForeColor = $uiText
    $lblTitle.Location = New-Object System.Drawing.Point(16, 9)
    $lblTitle.AutoSize = $true
    $form.Controls.Add($lblTitle)

    $lblSub = New-Object System.Windows.Forms.Label
    $lblSub.Text = Get-AIOString 'descargaiso.header_sub'
    $lblSub.ForeColor = $uiMuted
    $lblSub.Location = New-Object System.Drawing.Point(18, 37)
    $lblSub.AutoSize = $true
    $form.Controls.Add($lblSub)

    $lblCache = New-Object System.Windows.Forms.Label
    $lblCache.Text = (Get-AIOString 'descargaiso.lbl_cache_dir' $script:DescargaISO_CacheDir)
    $lblCache.ForeColor = $uiCyan
    $lblCache.Location = New-Object System.Drawing.Point(500, 20)
    $lblCache.Size = New-Object System.Drawing.Size(464, 24)
    $lblCache.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
    $lblCache.AutoEllipsis = $true
    $form.Controls.Add($lblCache)

    $btnCacheDir = New-Object System.Windows.Forms.Button
    $btnCacheDir.Text = Get-AIOString 'descargaiso.btn_cache_dir'
    $btnCacheDir.Location = New-Object System.Drawing.Point(974, 17)
    $btnCacheDir.Size = New-Object System.Drawing.Size(130, 30)
    & $registerButtonPalette $btnCacheDir $uiBtnDark $uiText $uiBtnBorder 1
    $form.Controls.Add($btnCacheDir)

    # --- 1. Origen y Filtros del catalogo ---
    $grpFilters = New-Object System.Windows.Forms.GroupBox
    $grpFilters.Text = Get-AIOString 'descargaiso.grp_filters'
    $grpFilters.Location = New-Object System.Drawing.Point(16, 62)
    $grpFilters.Size = New-Object System.Drawing.Size(1088, 94)
    $grpFilters.ForeColor = $uiCyan
    $grpFilters.BackColor = $uiBg
    $form.Controls.Add($grpFilters)

    $lblSourceMode = New-Object System.Windows.Forms.Label
    $lblSourceMode.Text = Get-AIOString 'descargaiso.lbl_source_mode'
    $lblSourceMode.ForeColor = $uiMuted
    $lblSourceMode.Location = New-Object System.Drawing.Point(14, 22)
    $lblSourceMode.Size = New-Object System.Drawing.Size(66, 22)
    $lblSourceMode.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $grpFilters.Controls.Add($lblSourceMode)

    $radModeUup = New-Object System.Windows.Forms.RadioButton
    $radModeUup.Appearance = [System.Windows.Forms.Appearance]::Button
    $radModeUup.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $radModeUup.Text = Get-AIOString 'descargaiso.rad_mode_uup'
    $radModeUup.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $radModeUup.Location = New-Object System.Drawing.Point(84, 18)
    $radModeUup.Size = New-Object System.Drawing.Size(176, 28)
    $radModeUup.Font = $fontBold
    $radModeUup.UseVisualStyleBackColor = $false
    $radModeUup.Checked = ($effectiveStartMode -eq 'UUP')
    $radModeUup.Cursor = [System.Windows.Forms.Cursors]::Hand
    $grpFilters.Controls.Add($radModeUup)

    $radModeEsd = New-Object System.Windows.Forms.RadioButton
    $radModeEsd.Appearance = [System.Windows.Forms.Appearance]::Button
    $radModeEsd.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $radModeEsd.Text = Get-AIOString 'descargaiso.rad_mode_esd'
    $radModeEsd.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $radModeEsd.Location = New-Object System.Drawing.Point(264, 18)
    $radModeEsd.Size = New-Object System.Drawing.Size(156, 28)
    $radModeEsd.Font = $fontBold
    $radModeEsd.UseVisualStyleBackColor = $false
    $radModeEsd.Checked = ($effectiveStartMode -eq 'ESD')
    $radModeEsd.Cursor = [System.Windows.Forms.Cursors]::Hand
    $grpFilters.Controls.Add($radModeEsd)

    $lblSourceHint = New-Object System.Windows.Forms.Label
    $lblSourceHint.Text = if ($effectiveStartMode -eq 'UUP') { Get-AIOString 'descargaiso.source_hint_uup' } else { Get-AIOString 'descargaiso.source_hint_esd' }
    $lblSourceHint.ForeColor = $uiMuted
    $lblSourceHint.Location = New-Object System.Drawing.Point(434, 21)
    $lblSourceHint.Size = New-Object System.Drawing.Size(638, 22)
    $lblSourceHint.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $lblSourceHint.AutoEllipsis = $true
    $grpFilters.Controls.Add($lblSourceHint)

    $lblVersion = New-Object System.Windows.Forms.Label
    $lblVersion.Text = Get-AIOString 'descargaiso.lbl_version'
    $lblVersion.ForeColor = $uiMuted
    $lblVersion.Location = New-Object System.Drawing.Point(14, 57)
    $lblVersion.Size = New-Object System.Drawing.Size(68, 22)
    $lblVersion.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $grpFilters.Controls.Add($lblVersion)

    $cmbVersion = & $newDarkCombo 84 55 170
    $grpFilters.Controls.Add($cmbVersion)

    $lblArch = New-Object System.Windows.Forms.Label
    $lblArch.Text = Get-AIOString 'descargaiso.lbl_arch'
    $lblArch.ForeColor = $uiMuted
    $lblArch.Location = New-Object System.Drawing.Point(272, 57)
    $lblArch.Size = New-Object System.Drawing.Size(92, 22)
    $lblArch.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $grpFilters.Controls.Add($lblArch)

    $cmbArch = & $newDarkCombo 366 55 104
    $grpFilters.Controls.Add($cmbArch)

    $lblLang = New-Object System.Windows.Forms.Label
    $lblLang.Text = if ($effectiveStartMode -eq 'UUP') { Get-AIOString 'descargaiso.lbl_lang_build' } else { Get-AIOString 'descargaiso.lbl_lang' }
    $lblLang.ForeColor = $uiMuted
    $lblLang.Location = New-Object System.Drawing.Point(488, 57)
    $lblLang.Size = New-Object System.Drawing.Size(88, 22)
    $lblLang.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $grpFilters.Controls.Add($lblLang)

    $cmbLang = & $newDarkCombo 578 55 322
    $grpFilters.Controls.Add($cmbLang)

    $btnReload = New-Object System.Windows.Forms.Button
    $btnReload.Text = Get-AIOString 'descargaiso.btn_reload_catalog'
    $btnReload.Location = New-Object System.Drawing.Point(914, 53)
    $btnReload.Size = New-Object System.Drawing.Size(160, 29)
    & $registerButtonPalette $btnReload $uiSelectBg $uiText $uiCyan 1
    $grpFilters.Controls.Add($btnReload)

    # --- 2. DataGridView oscuro del catalogo ---
    $grpCatalog = New-Object System.Windows.Forms.GroupBox
    $grpCatalog.Text = Get-AIOString 'descargaiso.grp_catalog'
    $grpCatalog.Location = New-Object System.Drawing.Point(16, 164)
    $grpCatalog.Size = New-Object System.Drawing.Size(1088, 292)
    $grpCatalog.ForeColor = $uiCyan
    $grpCatalog.BackColor = $uiBg
    $form.Controls.Add($grpCatalog)

    $dgvCatalog = New-Object System.Windows.Forms.DataGridView
    $dgvCatalog.Location = New-Object System.Drawing.Point(12, 22)
    $dgvCatalog.Size = New-Object System.Drawing.Size(1064, 218)
    $dgvCatalog.EnableHeadersVisualStyles = $false
    $dgvCatalog.BackgroundColor = $uiGridBg
    $dgvCatalog.GridColor = $uiGridLine
    $dgvCatalog.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $dgvCatalog.CellBorderStyle = [System.Windows.Forms.DataGridViewCellBorderStyle]::SingleHorizontal
    $dgvCatalog.ColumnHeadersBorderStyle = [System.Windows.Forms.DataGridViewHeaderBorderStyle]::Single
    $dgvCatalog.ColumnHeadersHeightSizeMode = [System.Windows.Forms.DataGridViewColumnHeadersHeightSizeMode]::DisableResizing
    $dgvCatalog.ColumnHeadersHeight = 28
    $dgvCatalog.ColumnHeadersDefaultCellStyle.BackColor = $uiSurface
    $dgvCatalog.ColumnHeadersDefaultCellStyle.ForeColor = $uiText
    $dgvCatalog.ColumnHeadersDefaultCellStyle.SelectionBackColor = $uiSurface
    $dgvCatalog.ColumnHeadersDefaultCellStyle.SelectionForeColor = $uiText
    $dgvCatalog.ColumnHeadersDefaultCellStyle.Font = $fontBold
    $dgvCatalog.ColumnHeadersDefaultCellStyle.Padding = New-Object System.Windows.Forms.Padding(4, 0, 4, 0)
    $dgvCatalog.DefaultCellStyle.BackColor = $uiGridBg
    $dgvCatalog.DefaultCellStyle.ForeColor = $uiText
    $dgvCatalog.DefaultCellStyle.SelectionBackColor = $uiSelectBg
    $dgvCatalog.DefaultCellStyle.SelectionForeColor = [System.Drawing.Color]::White
    $dgvCatalog.DefaultCellStyle.Padding = New-Object System.Windows.Forms.Padding(4, 1, 4, 1)
    $dgvCatalog.AlternatingRowsDefaultCellStyle.BackColor = $uiGridAlt
    $dgvCatalog.AlternatingRowsDefaultCellStyle.ForeColor = $uiText
    $dgvCatalog.AlternatingRowsDefaultCellStyle.SelectionBackColor = $uiSelectBg
    $dgvCatalog.AlternatingRowsDefaultCellStyle.SelectionForeColor = [System.Drawing.Color]::White
    $dgvCatalog.RowTemplate.Height = 24
    $dgvCatalog.RowHeadersVisible = $false
    $dgvCatalog.ReadOnly = $true
    $dgvCatalog.SelectionMode = [System.Windows.Forms.DataGridViewSelectionMode]::FullRowSelect
    $dgvCatalog.MultiSelect = $false
    $dgvCatalog.AllowUserToAddRows = $false
    $dgvCatalog.AllowUserToDeleteRows = $false
    $dgvCatalog.AllowUserToResizeRows = $false
    $dgvCatalog.AllowUserToOrderColumns = $false
    $dgvCatalog.AutoSizeColumnsMode = [System.Windows.Forms.DataGridViewAutoSizeColumnsMode]::None
    $dgvCatalog.ScrollBars = [System.Windows.Forms.ScrollBars]::Both
    # DoubleBuffered para scroll suave sin parpadeo
    try {
        $dbProp = [System.Windows.Forms.DataGridView].GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance, NonPublic')
        if ($null -ne $dbProp) { $dbProp.SetValue($dgvCatalog, $true, $null) }
    } catch {}
    $dgvCatalog.Add_Paint({
        param($sender, $e)
        if ($sender.Rows.Count -eq 0 -and -not [string]::IsNullOrWhiteSpace($script:DescargaISO_GridPlaceholder)) {
            $rect = New-Object System.Drawing.Rectangle(12, ($sender.ColumnHeadersHeight + 12), [Math]::Max(20, $sender.ClientSize.Width - 24), [Math]::Max(20, $sender.ClientSize.Height - $sender.ColumnHeadersHeight - 24))
            $phColor = if ($script:DescargaISO_Busy) { $uiCyan } else { $uiMuted }
            $flags = [System.Windows.Forms.TextFormatFlags]::HorizontalCenter -bor
                     [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor
                     [System.Windows.Forms.TextFormatFlags]::WordBreak -bor
                     [System.Windows.Forms.TextFormatFlags]::NoPrefix
            [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, $script:DescargaISO_GridPlaceholder, $fontRegular, $rect, $phColor, $flags)
        }
    })
    $grpCatalog.Controls.Add($dgvCatalog)

    # Botones de accion del catalogo (alto contraste siempre; fila alineada 12..1076 con el grid)
    $btnDownloadInspect = New-Object System.Windows.Forms.Button
    $btnDownloadInspect.Text = if ($effectiveStartMode -eq 'UUP') { Get-AIOString 'descargaiso.btn_download_updates' } else { Get-AIOString 'descargaiso.btn_download_inspect' }
    $btnDownloadInspect.Location = New-Object System.Drawing.Point(12, 249)
    $btnDownloadInspect.Size = New-Object System.Drawing.Size(224, 31)
    & $registerButtonPalette $btnDownloadInspect $uiBlueBtn ([System.Drawing.Color]::White) $uiBlueBtn 0
    $grpCatalog.Controls.Add($btnDownloadInspect)

    $btnDownloadLangPacks = New-Object System.Windows.Forms.Button
    $btnDownloadLangPacks.Text = Get-AIOString 'descargaiso.btn_download_langpacks'
    $btnDownloadLangPacks.Location = New-Object System.Drawing.Point(244, 249)
    $btnDownloadLangPacks.Size = New-Object System.Drawing.Size(192, 31)
    & $registerButtonPalette $btnDownloadLangPacks $uiBlueBtn ([System.Drawing.Color]::White) $uiBlueBtn 0
    $grpCatalog.Controls.Add($btnDownloadLangPacks)

    $btnInspect = New-Object System.Windows.Forms.Button
    $btnInspect.Text = if ($effectiveStartMode -eq 'UUP') { Get-AIOString 'descargaiso.btn_load_uup_editions' } else { Get-AIOString 'descargaiso.btn_inspect' }
    $btnInspect.Location = New-Object System.Drawing.Point(444, 249)
    $btnInspect.Size = New-Object System.Drawing.Size(172, 31)
    & $registerButtonPalette $btnInspect $uiBtnDark $uiText $uiBtnBorder 1
    $grpCatalog.Controls.Add($btnInspect)

    $btnVerify = New-Object System.Windows.Forms.Button
    $btnVerify.Text = Get-AIOString 'descargaiso.btn_verify'
    $btnVerify.Location = New-Object System.Drawing.Point(624, 249)
    $btnVerify.Size = New-Object System.Drawing.Size(136, 31)
    & $registerButtonPalette $btnVerify $uiTealBtn ([System.Drawing.Color]::White) $uiTealBtn 0
    $grpCatalog.Controls.Add($btnVerify)

    $btnOpenFolder = New-Object System.Windows.Forms.Button
    $btnOpenFolder.Text = Get-AIOString 'descargaiso.btn_open_folder'
    $btnOpenFolder.Location = New-Object System.Drawing.Point(768, 249)
    $btnOpenFolder.Size = New-Object System.Drawing.Size(160, 31)
    & $registerButtonPalette $btnOpenFolder $uiBtnDark $uiText $uiBtnBorder 1
    $grpCatalog.Controls.Add($btnOpenFolder)

    $btnDelete = New-Object System.Windows.Forms.Button
    $btnDelete.Text = Get-AIOString 'descargaiso.btn_delete'
    $btnDelete.Location = New-Object System.Drawing.Point(936, 249)
    $btnDelete.Size = New-Object System.Drawing.Size(140, 31)
    & $registerButtonPalette $btnDelete $uiRedBtn ([System.Drawing.Color]::White) $uiRedBtn 0
    $grpCatalog.Controls.Add($btnDelete)

    # --- 3. Ediciones seleccionables (izquierda) ---
    $grpEditions = New-Object System.Windows.Forms.GroupBox
    $grpEditions.Text = if ($effectiveStartMode -eq 'UUP') { Get-AIOString 'descargaiso.lbl_editions_title_uup' } else { Get-AIOString 'descargaiso.grp_editions' }
    $grpEditions.Location = New-Object System.Drawing.Point(16, 464)
    $grpEditions.Size = New-Object System.Drawing.Size(526, 218)
    $grpEditions.ForeColor = $uiOrange
    $grpEditions.BackColor = $uiBg
    $form.Controls.Add($grpEditions)

    $clbEditions = New-Object System.Windows.Forms.CheckedListBox
    $clbEditions.Location = New-Object System.Drawing.Point(12, 22)
    $clbEditions.Size = New-Object System.Drawing.Size(502, 144)
    $clbEditions.CheckOnClick = $true
    $clbEditions.IntegralHeight = $false
    $clbEditions.BackColor = $uiGridBg
    $clbEditions.ForeColor = $uiText
    $clbEditions.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $grpEditions.Controls.Add($clbEditions)

    $btnSelectAll = New-Object System.Windows.Forms.Button
    $btnSelectAll.Text = Get-AIOString 'descargaiso.btn_select_all'
    $btnSelectAll.Location = New-Object System.Drawing.Point(12, 176)
    $btnSelectAll.Size = New-Object System.Drawing.Size(78, 28)
    & $registerButtonPalette $btnSelectAll $uiBtnDark $uiText $uiBtnBorder 1
    $grpEditions.Controls.Add($btnSelectAll)

    $btnSelectNone = New-Object System.Windows.Forms.Button
    $btnSelectNone.Text = Get-AIOString 'descargaiso.btn_select_none'
    $btnSelectNone.Location = New-Object System.Drawing.Point(96, 176)
    $btnSelectNone.Size = New-Object System.Drawing.Size(84, 28)
    & $registerButtonPalette $btnSelectNone $uiBtnDark $uiText $uiBtnBorder 1
    $grpEditions.Controls.Add($btnSelectNone)

    $lblEditionsCount = New-Object System.Windows.Forms.Label
    $lblEditionsCount.Text = if ($effectiveStartMode -eq 'UUP') { Get-AIOString 'descargaiso.lbl_editions_empty_uup' } else { Get-AIOString 'descargaiso.lbl_editions_empty_esd' }
    $lblEditionsCount.ForeColor = $uiMuted
    $lblEditionsCount.Location = New-Object System.Drawing.Point(188, 171)
    $lblEditionsCount.Size = New-Object System.Drawing.Size(326, 38)
    $lblEditionsCount.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
    $grpEditions.Controls.Add($lblEditionsCount)

    # --- 4. Opciones de composicion (derecha, holgura extra para cero recortes) ---
    $grpOutput = New-Object System.Windows.Forms.GroupBox
    $grpOutput.Text = Get-AIOString 'descargaiso.grp_output'
    $grpOutput.Location = New-Object System.Drawing.Point(554, 464)
    $grpOutput.Size = New-Object System.Drawing.Size(550, 218)
    $grpOutput.ForeColor = $uiOrange
    $grpOutput.BackColor = $uiBg
    $form.Controls.Add($grpOutput)

    $lblOutFormat = New-Object System.Windows.Forms.Label
    $lblOutFormat.Text = Get-AIOString 'descargaiso.lbl_out_format'
    $lblOutFormat.ForeColor = $uiMuted
    $lblOutFormat.Location = New-Object System.Drawing.Point(14, 26)
    $lblOutFormat.Size = New-Object System.Drawing.Size(140, 20)
    $grpOutput.Controls.Add($lblOutFormat)

    $pnlOutFormat = New-Object System.Windows.Forms.Panel
    $pnlOutFormat.Location = New-Object System.Drawing.Point(156, 22)
    $pnlOutFormat.Size = New-Object System.Drawing.Size(384, 26)
    $pnlOutFormat.BackColor = $uiBg
    $grpOutput.Controls.Add($pnlOutFormat)

    $radOutIso = New-Object System.Windows.Forms.RadioButton
    $radOutIso.Text = Get-AIOString 'descargaiso.rad_out_iso'
    $radOutIso.Location = New-Object System.Drawing.Point(0, 2)
    $radOutIso.AutoSize = $true
    $radOutIso.ForeColor = $uiText
    $radOutIso.Checked = $true
    $pnlOutFormat.Controls.Add($radOutIso)

    $radOutFolder = New-Object System.Windows.Forms.RadioButton
    $radOutFolder.Text = Get-AIOString 'descargaiso.rad_out_folder'
    $radOutFolder.Location = New-Object System.Drawing.Point(198, 2)
    $radOutFolder.AutoSize = $true
    $radOutFolder.ForeColor = $uiText
    $pnlOutFormat.Controls.Add($radOutFolder)

    $lblInstallFormat = New-Object System.Windows.Forms.Label
    $lblInstallFormat.Text = Get-AIOString 'descargaiso.lbl_install_format'
    $lblInstallFormat.ForeColor = $uiMuted
    $lblInstallFormat.Location = New-Object System.Drawing.Point(14, 56)
    $lblInstallFormat.Size = New-Object System.Drawing.Size(140, 20)
    $grpOutput.Controls.Add($lblInstallFormat)

    $pnlInstallFormat = New-Object System.Windows.Forms.Panel
    $pnlInstallFormat.Location = New-Object System.Drawing.Point(156, 52)
    $pnlInstallFormat.Size = New-Object System.Drawing.Size(384, 26)
    $pnlInstallFormat.BackColor = $uiBg
    $grpOutput.Controls.Add($pnlInstallFormat)

    $radInstallWim = New-Object System.Windows.Forms.RadioButton
    $radInstallWim.Text = Get-AIOString 'descargaiso.rad_install_wim'
    $radInstallWim.Location = New-Object System.Drawing.Point(0, 2)
    $radInstallWim.AutoSize = $true
    $radInstallWim.ForeColor = $uiText
    $radInstallWim.Checked = $true
    $pnlInstallFormat.Controls.Add($radInstallWim)

    $radInstallEsd = New-Object System.Windows.Forms.RadioButton
    $radInstallEsd.Text = Get-AIOString 'descargaiso.rad_install_esd'
    $radInstallEsd.Location = New-Object System.Drawing.Point(198, 2)
    $radInstallEsd.AutoSize = $true
    $radInstallEsd.ForeColor = $uiText
    $pnlInstallFormat.Controls.Add($radInstallEsd)

    $chkIntegrateUpdates = New-Object System.Windows.Forms.CheckBox
    $chkIntegrateUpdates.Text = Get-AIOString 'descargaiso.chk_integrate_updates'
    $chkIntegrateUpdates.Location = New-Object System.Drawing.Point(14, 86)
    $chkIntegrateUpdates.Size = New-Object System.Drawing.Size(522, 22)
    $chkIntegrateUpdates.ForeColor = if ($effectiveStartMode -eq 'UUP') { $uiCyan } else { $uiBtnDisFg }
    $chkIntegrateUpdates.Checked = $true
    $grpOutput.Controls.Add($chkIntegrateUpdates)

    $chkNetFx3 = New-Object System.Windows.Forms.CheckBox
    $chkNetFx3.Text = Get-AIOString 'descargaiso.chk_netfx3'
    $chkNetFx3.Location = New-Object System.Drawing.Point(14, 114)
    $chkNetFx3.Size = New-Object System.Drawing.Size(522, 22)
    $chkNetFx3.ForeColor = $uiText
    $grpOutput.Controls.Add($chkNetFx3)

    $lblSxs = New-Object System.Windows.Forms.Label
    $lblSxs.Text = Get-AIOString 'descargaiso.lbl_sxs_src'
    $lblSxs.ForeColor = $uiMuted
    $lblSxs.Location = New-Object System.Drawing.Point(14, 144)
    $lblSxs.Size = New-Object System.Drawing.Size(140, 20)
    $lblSxs.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $grpOutput.Controls.Add($lblSxs)

    $txtSxs = New-Object System.Windows.Forms.TextBox
    $txtSxs.Location = New-Object System.Drawing.Point(156, 141)
    $txtSxs.Size = New-Object System.Drawing.Size(284, 24)
    $txtSxs.BackColor = $uiSurface
    $txtSxs.ForeColor = $uiText
    $txtSxs.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $txtSxs.ReadOnly = $true
    $grpOutput.Controls.Add($txtSxs)

    $btnBrowseSxs = New-Object System.Windows.Forms.Button
    $btnBrowseSxs.Text = Get-AIOString 'descargaiso.btn_browse_sxs'
    $btnBrowseSxs.Location = New-Object System.Drawing.Point(446, 139)
    $btnBrowseSxs.Size = New-Object System.Drawing.Size(92, 27)
    & $registerButtonPalette $btnBrowseSxs $uiBtnDark $uiText $uiBtnBorder 1
    & $setBtnState $btnBrowseSxs $false
    $grpOutput.Controls.Add($btnBrowseSxs)

    $chkOpenOutput = New-Object System.Windows.Forms.CheckBox
    $chkOpenOutput.Text = Get-AIOString 'descargaiso.chk_open_output'
    $chkOpenOutput.Location = New-Object System.Drawing.Point(14, 178)
    $chkOpenOutput.Size = New-Object System.Drawing.Size(522, 22)
    $chkOpenOutput.ForeColor = $uiText
    $chkOpenOutput.Checked = $true
    $grpOutput.Controls.Add($chkOpenOutput)

    # --- Barra de progreso oscura personalizada y acciones principales ---
    $prgTrack = New-Object System.Windows.Forms.Panel
    $prgTrack.Location = New-Object System.Drawing.Point(16, 697)
    $prgTrack.Size = New-Object System.Drawing.Size(748, 22)
    $prgTrack.BackColor = $uiSurface
    try {
        $pDb = [System.Windows.Forms.Panel].GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance, NonPublic')
        if ($null -ne $pDb) { $pDb.SetValue($prgTrack, $true, $null) }
    } catch {}
    $prgTrack.Add_Paint({
        param($sender, $e)
        $w = $sender.ClientSize.Width
        $h = $sender.ClientSize.Height
        $fillBrush = $null
        $borderPen = $null
        try {
            $bgBrush = New-Object System.Drawing.SolidBrush($uiSurface)
            try { $e.Graphics.FillRectangle($bgBrush, 0, 0, $w, $h) } finally { $bgBrush.Dispose() }
            if ($script:DescargaISO_ProgressMarquee) {
                $segW = [Math]::Max(80, [int]($w * 0.24))
                $posX = ($script:DescargaISO_MarqueePos % ($w + $segW)) - $segW
                $fillBrush = New-Object System.Drawing.SolidBrush($uiSelectBg)
                $e.Graphics.FillRectangle($fillBrush, $posX, 1, $segW, ($h - 2))
            } elseif ($script:DescargaISO_ProgressPct -gt 0) {
                $barW = [int][Math]::Round((($w - 2) * [Math]::Min(100, $script:DescargaISO_ProgressPct)) / 100.0)
                $barColor = if ($script:DescargaISO_ProgressPct -ge 100) { $uiGreenBtn } else { $uiSelectBg }
                $fillBrush = New-Object System.Drawing.SolidBrush($barColor)
                $e.Graphics.FillRectangle($fillBrush, 1, 1, $barW, ($h - 2))
            }
            $borderPen = New-Object System.Drawing.Pen($uiGridLine, 1)
            $e.Graphics.DrawRectangle($borderPen, 0, 0, ($w - 1), ($h - 1))
            if (-not $script:DescargaISO_ProgressMarquee -and $script:DescargaISO_ProgressPct -gt 0) {
                $pctRect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
                $flags = [System.Windows.Forms.TextFormatFlags]::HorizontalCenter -bor
                         [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor
                         [System.Windows.Forms.TextFormatFlags]::SingleLine
                [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, ("{0}%" -f $script:DescargaISO_ProgressPct), $fontBold, $pctRect, [System.Drawing.Color]::White, $flags)
            }
        } finally {
            if ($null -ne $fillBrush) { $fillBrush.Dispose() }
            if ($null -ne $borderPen) { $borderPen.Dispose() }
        }
    })
    $form.Controls.Add($prgTrack)

    $marqueeTimer = New-Object System.Windows.Forms.Timer
    $marqueeTimer.Interval = 35
    $marqueeTimer.Add_Tick({
        if ($script:DescargaISO_ProgressMarquee -and -not $prgTrack.IsDisposed) {
            $script:DescargaISO_MarqueePos += 14
            $prgTrack.Invalidate()
        }
    })

    $lblStatus = New-Object System.Windows.Forms.Label
    $lblStatus.Text = Get-AIOString 'descargaiso.status_ready'
    $lblStatus.ForeColor = $uiCyan
    $lblStatus.Location = New-Object System.Drawing.Point(16, 724)
    $lblStatus.Size = New-Object System.Drawing.Size(748, 36)
    $lblStatus.AutoEllipsis = $true
    $form.Controls.Add($lblStatus)

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text = Get-AIOString 'descargaiso.btn_cancel'
    $btnCancel.Location = New-Object System.Drawing.Point(780, 697)
    $btnCancel.Size = New-Object System.Drawing.Size(142, 46)
    $btnCancel.Font = $fontBtnBold
    & $registerButtonPalette $btnCancel $uiCancelBg $uiCancelFg $uiCancelBg 0
    & $setBtnState $btnCancel $false
    $form.Controls.Add($btnCancel)

    $btnCompose = New-Object System.Windows.Forms.Button
    $btnCompose.Text = Get-AIOString 'descargaiso.btn_compose'
    $btnCompose.Location = New-Object System.Drawing.Point(934, 697)
    $btnCompose.Size = New-Object System.Drawing.Size(170, 46)
    $btnCompose.Font = $fontCtaBold
    & $registerButtonPalette $btnCompose $uiGreenBtn ([System.Drawing.Color]::White) $uiGreenBtn 0
    $form.Controls.Add($btnCompose)

    # --- Helpers de estado y renderizado ---
    $updateModeToggleStyle = {
        $isUup = ($script:DescargaISO_SourceMode -eq 'UUP')
        if ($isUup) {
            $uupBg = if ($script:DescargaISO_Busy) { $uiBtnDisBg } else { $uiSelectBg }
            $radModeUup.BackColor = $uupBg
            $radModeUup.FlatAppearance.CheckedBackColor = $uupBg
            $radModeUup.ForeColor = if ($script:DescargaISO_Busy) { $uiBtnDisFg } else { [System.Drawing.Color]::White }
            $radModeUup.FlatAppearance.BorderColor = if ($script:DescargaISO_Busy) { $uiBtnDisBorder } else { $uiCyan }
            $radModeEsd.BackColor = $uiSurface
            $radModeEsd.FlatAppearance.CheckedBackColor = $uiSurface
            $radModeEsd.ForeColor = if ($script:DescargaISO_Busy) { $uiBtnDisFg } else { $uiMuted }
            $radModeEsd.FlatAppearance.BorderColor = $uiBtnDisBorder
        } else {
            $esdBg = if ($script:DescargaISO_Busy) { $uiBtnDisBg } else { $uiSelectBg }
            $radModeEsd.BackColor = $esdBg
            $radModeEsd.FlatAppearance.CheckedBackColor = $esdBg
            $radModeEsd.ForeColor = if ($script:DescargaISO_Busy) { $uiBtnDisFg } else { [System.Drawing.Color]::White }
            $radModeEsd.FlatAppearance.BorderColor = if ($script:DescargaISO_Busy) { $uiBtnDisBorder } else { $uiCyan }
            $radModeUup.BackColor = $uiSurface
            $radModeUup.FlatAppearance.CheckedBackColor = $uiSurface
            $radModeUup.ForeColor = if ($script:DescargaISO_Busy) { $uiBtnDisFg } else { $uiMuted }
            $radModeUup.FlatAppearance.BorderColor = $uiBtnDisBorder
        }
    }

    $setProgress = {
        param([int]$Percent = -1, [switch]$Marquee)
        if ($Marquee) {
            if (-not $script:DescargaISO_ProgressMarquee) {
                $script:DescargaISO_MarqueePos = 260
            }
            $script:DescargaISO_ProgressMarquee = $true
            if (-not $marqueeTimer.Enabled) { $marqueeTimer.Start() }
            $prgTrack.Invalidate()
        } else {
            if ($marqueeTimer.Enabled) { $marqueeTimer.Stop() }
            $script:DescargaISO_ProgressMarquee = $false
            if ($Percent -ge 0) {
                $script:DescargaISO_ProgressPct = [Math]::Max(0, [Math]::Min(100, $Percent))
            }
            $prgTrack.Invalidate()
        }
    }

    $setStatus = {
        param([string]$Text, [System.Drawing.Color]$Color = $uiCyan, [int]$Percent = -1, [switch]$Marquee)
        if ($null -ne $form -and -not $form.IsDisposed) {
            $lblStatus.Text = $Text
            $lblStatus.ForeColor = $Color
            if ($Marquee) {
                & $setProgress -Marquee
            } elseif ($Percent -ge 0) {
                & $setProgress -Percent $Percent
            }
            if ($dgvCatalog.Rows.Count -eq 0) {
                $script:DescargaISO_GridPlaceholder = $Text
                $dgvCatalog.Invalidate()
            }
            $prgTrack.Update()
            $lblStatus.Update()
            [System.Windows.Forms.Application]::DoEvents()
        }
    }

    $setBusyState = {
        param([bool]$Busy)
        $script:DescargaISO_Busy = $Busy
        if (-not $Busy) {
            $script:DescargaISO_CancelRequested = $false
            if ($marqueeTimer.Enabled) { $marqueeTimer.Stop() }
            $script:DescargaISO_ProgressMarquee = $false
        }
        $active = -not $Busy
        foreach ($btn in @($btnCacheDir, $btnReload, $btnDownloadInspect, $btnInspect, $btnVerify, $btnOpenFolder, $btnDelete, $btnSelectAll, $btnSelectNone, $btnCompose)) {
            & $setBtnState $btn $active
        }
        & $setBtnState $btnDownloadLangPacks ($active -and $script:DescargaISO_SourceMode -eq 'UUP')
        & $setBtnState $btnBrowseSxs ($active -and $chkNetFx3.Checked)
        & $setBtnState $btnCancel $Busy
        $txtSxs.ReadOnly = (-not ($active -and $chkNetFx3.Checked))
        $txtSxs.ForeColor = if ($active -and $chkNetFx3.Checked) { $uiText } else { $uiBtnDisFg }
        $clbEditions.ForeColor = if ($active) { $uiText } else { $uiBtnDisFg }
        $radOutIso.ForeColor = if ($active) { $uiText } else { $uiBtnDisFg }
        $radOutFolder.ForeColor = if ($active) { $uiText } else { $uiBtnDisFg }
        $radInstallWim.ForeColor = if ($active) { $uiText } else { $uiBtnDisFg }
        $radInstallEsd.ForeColor = if ($active) { $uiText } else { $uiBtnDisFg }
        $chkNetFx3.ForeColor = if ($active) { $uiText } else { $uiBtnDisFg }
        $chkOpenOutput.ForeColor = if ($active) { $uiText } else { $uiBtnDisFg }
        $chkIntegrateUpdates.ForeColor = if ($active -and $script:DescargaISO_SourceMode -eq 'UUP') { $uiCyan } else { $uiBtnDisFg }
        & $updateModeToggleStyle
        $cmbVersion.Invalidate()
        $cmbArch.Invalidate()
        $cmbLang.Invalidate()
        $dgvCatalog.Invalidate()
        $prgTrack.Invalidate()
        [System.Windows.Forms.Application]::DoEvents()
    }

    $configureGridColumns = {
        param([string]$Mode)
        $dgvCatalog.Columns.Clear()
        if ($Mode -eq 'UUP') {
            $defs = @(
                @{ Name = 'colVer';   Header = (Get-AIOString 'descargaiso.col_version'); Width = 126; Fill = $false }
                @{ Name = 'colBuild'; Header = (Get-AIOString 'descargaiso.col_build');   Width = 104; Fill = $false }
                @{ Name = 'colChan';  Header = (Get-AIOString 'descargaiso.col_channel'); Width = 108; Fill = $false }
                @{ Name = 'colArch';  Header = (Get-AIOString 'descargaiso.col_arch');    Width = 58;  Fill = $false }
                @{ Name = 'colDate';  Header = (Get-AIOString 'descargaiso.col_date');    Width = 102; Fill = $false }
                @{ Name = 'colStat';  Header = (Get-AIOString 'descargaiso.col_status');  Width = 98;  Fill = $false }
                @{ Name = 'colTitle'; Header = (Get-AIOString 'descargaiso.col_title');   Width = 440; Fill = $true  }
            )
        } else {
            $defs = @(
                @{ Name = 'colVer';   Header = (Get-AIOString 'descargaiso.col_version');  Width = 90;  Fill = $false }
                @{ Name = 'colBuild'; Header = (Get-AIOString 'descargaiso.col_build');    Width = 88;  Fill = $false }
                @{ Name = 'colChan';  Header = (Get-AIOString 'descargaiso.col_channel');  Width = 102; Fill = $false }
                @{ Name = 'colArch';  Header = (Get-AIOString 'descargaiso.col_arch');     Width = 56;  Fill = $false }
                @{ Name = 'colLang';  Header = (Get-AIOString 'descargaiso.col_language'); Width = 178; Fill = $false }
                @{ Name = 'colSize';  Header = (Get-AIOString 'descargaiso.col_size');     Width = 86;  Fill = $false }
                @{ Name = 'colStat';  Header = (Get-AIOString 'descargaiso.col_status');   Width = 96;  Fill = $false }
                @{ Name = 'colFile';  Header = (Get-AIOString 'descargaiso.col_filename'); Width = 340; Fill = $true  }
            )
        }
        foreach ($d in $defs) {
            $col = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
            $col.Name = $d.Name
            $col.HeaderText = $d.Header
            $col.Width = $d.Width
            $col.MinimumWidth = [Math]::Min($d.Width, 54)
            $col.SortMode = [System.Windows.Forms.DataGridViewColumnSortMode]::NotSortable
            if ($d.Fill) {
                $col.AutoSizeMode = [System.Windows.Forms.DataGridViewAutoSizeColumnMode]::Fill
            }
            [void]$dgvCatalog.Columns.Add($col)
        }
    }

    $getSelectedItem = {
        if ($dgvCatalog.SelectedRows.Count -eq 0) { return $null }
        return $dgvCatalog.SelectedRows[0].Tag
    }

    $updateEditionCount = {
        $totalEd = $clbEditions.Items.Count
        $checkedEd = $clbEditions.CheckedItems.Count
        if ($totalEd -eq 0) {
            $lblEditionsCount.Text = if ($script:DescargaISO_SourceMode -eq 'UUP') {
                Get-AIOString 'descargaiso.lbl_editions_empty_uup'
            } else {
                Get-AIOString 'descargaiso.lbl_editions_empty_esd'
            }
            $lblEditionsCount.ForeColor = $uiMuted
        } else {
            $lblEditionsCount.Text = (Get-AIOString 'descargaiso.lbl_editions_count' $totalEd $checkedEd)
            $lblEditionsCount.ForeColor = if ($checkedEd -gt 0) { $uiGreen } else { $uiOrange }
        }
    }

    $renderCatalogGrid = {
        $script:DescargaISO_SuppressEvents = $true
        $dgvCatalog.SuspendLayout()
        try {
            $prevKey = ''
            if ($dgvCatalog.SelectedRows.Count -gt 0 -and $null -ne $dgvCatalog.SelectedRows[0].Tag) {
                $prevTag = $dgvCatalog.SelectedRows[0].Tag
                $prevKey = if ($script:DescargaISO_SourceMode -eq 'UUP') { [string]$prevTag.UpdateId } else { [string]$prevTag.FileName }
            }
            $dgvCatalog.Rows.Clear()
            $restoreRowIdx = -1

            if ($script:DescargaISO_SourceMode -eq 'UUP') {
                for ($i = 0; $i -lt $script:DescargaISO_UupFiltered.Count; $i++) {
                    $b = $script:DescargaISO_UupFiltered[$i]
                    [void](Update-AIODescargaUupBuildState -BuildItem $b -CacheDir $script:DescargaISO_CacheDir)
                    $dateStr = if ($null -ne $b.PSObject.Properties['CreatedDisplay'] -and -not [string]::IsNullOrWhiteSpace([string]$b.CreatedDisplay)) {
                        [string]$b.CreatedDisplay
                    } elseif ($null -ne $b.PSObject.Properties['CreatedUtc'] -and $b.CreatedUtc -is [datetime]) {
                        $b.CreatedUtc.ToString('yyyy-MM-dd')
                    } else { '' }
                    $rowIdx = $dgvCatalog.Rows.Add(@(
                        [string]$b.Version,
                        [string]$b.Build,
                        [string]$b.Channel,
                        [string]$b.Architecture,
                        $dateStr,
                        [string]$b.Status,
                        [string]$b.Title
                    ))
                    $row = $dgvCatalog.Rows[$rowIdx]
                    $row.Tag = $b
                    if ($b.IsDownloaded) {
                        $row.Cells[5].Style.ForeColor = $uiGreen
                        $row.Cells[5].Style.Font = $fontBold
                    } else {
                        $row.Cells[5].Style.ForeColor = $uiMuted
                    }
                    if ($prevKey -and [string]::Equals($prevKey, [string]$b.UpdateId, [System.StringComparison]::OrdinalIgnoreCase)) {
                        $restoreRowIdx = $rowIdx
                    }
                }
            } else {
                for ($i = 0; $i -lt $script:DescargaISO_EsdFiltered.Count; $i++) {
                    $entry = $script:DescargaISO_EsdFiltered[$i]
                    [void](Update-AIODescargaCatalogItemCacheState -Item $entry -CacheDir $script:DescargaISO_CacheDir)
                    $langDisp = if (-not [string]::IsNullOrWhiteSpace([string]$entry.Language)) { "$($entry.LanguageCode) - $($entry.Language)" } else { [string]$entry.LanguageCode }
                    $sizeDisp = if ($entry.SizeGB -ge 1) { ("{0:F2} GB" -f $entry.SizeGB) } else { ("{0:F1} MB" -f $entry.SizeMB) }
                    $rowIdx = $dgvCatalog.Rows.Add(@(
                        [string]$entry.Version,
                        [string]$entry.Build,
                        [string]$entry.Channel,
                        [string]$entry.Architecture,
                        $langDisp,
                        $sizeDisp,
                        [string]$entry.Status,
                        [string]$entry.FileName
                    ))
                    $row = $dgvCatalog.Rows[$rowIdx]
                    $row.Tag = $entry
                    if ($entry.IsDownloaded) {
                        $row.Cells[6].Style.ForeColor = $uiGreen
                        $row.Cells[6].Style.Font = $fontBold
                    } else {
                        $row.Cells[6].Style.ForeColor = $uiMuted
                    }
                    if ($prevKey -and [string]::Equals($prevKey, [string]$entry.FileName, [System.StringComparison]::OrdinalIgnoreCase)) {
                        $restoreRowIdx = $rowIdx
                    }
                }
            }

            if ($restoreRowIdx -ge 0 -and $restoreRowIdx -lt $dgvCatalog.Rows.Count) {
                $dgvCatalog.Rows[$restoreRowIdx].Selected = $true
            }
        } finally {
            $dgvCatalog.ResumeLayout()
            $dgvCatalog.Invalidate()
            $script:DescargaISO_SuppressEvents = $false
        }
    }

    $refreshArchCombo = {
        param([string]$PreferredArch = '')
        $wasSuppressed = $script:DescargaISO_SuppressEvents
        $script:DescargaISO_SuppressEvents = $true
        try {
            $targetArch = if (-not [string]::IsNullOrWhiteSpace($PreferredArch)) {
                $PreferredArch
            } elseif ($cmbArch.SelectedItem) {
                [string]$cmbArch.SelectedItem
            } else {
                ''
            }
            $sourceList = if ($script:DescargaISO_SourceMode -eq 'UUP') { $script:DescargaISO_UupCatalog } else { $script:DescargaISO_EsdCatalog }
            $selVer = if ($cmbVersion.SelectedIndex -gt 0) { [string]$cmbVersion.SelectedItem } else { '' }
            $availArchs = @(Get-AIODescargaAvailableArchitectures -Items $sourceList -SelectedVersion $selVer)

            $cmbArch.Items.Clear()
            [void]$cmbArch.Items.Add((Get-AIOString 'descargaiso.filter_all'))
            foreach ($a in $availArchs) {
                [void]$cmbArch.Items.Add([string]$a)
            }

            $idxA = if (-not [string]::IsNullOrWhiteSpace($targetArch)) { $cmbArch.Items.IndexOf($targetArch) } else { -1 }
            $cmbArch.SelectedIndex = if ($idxA -ge 0) { $idxA } else { 0 }
            $script:DescargaISO_PrevArchIdx = [Math]::Max(0, $cmbArch.SelectedIndex)
        } finally {
            $script:DescargaISO_SuppressEvents = $wasSuppressed
        }
    }

    $populateFilterCombos = {
        $script:DescargaISO_SuppressEvents = $true
        try {
            $prevVer = if ($cmbVersion.SelectedItem) { [string]$cmbVersion.SelectedItem } else { '' }
            $prevArch = if ($cmbArch.SelectedItem) { [string]$cmbArch.SelectedItem } else { '' }
            $prevLang = if ($cmbLang.SelectedItem) { [string]$cmbLang.SelectedItem } else { '' }

            $sourceList = if ($script:DescargaISO_SourceMode -eq 'UUP') { $script:DescargaISO_UupCatalog } else { $script:DescargaISO_EsdCatalog }

            $cmbVersion.Items.Clear()
            [void]$cmbVersion.Items.Add((Get-AIOString 'descargaiso.filter_all'))
            $verMaxBuild = @{}
            foreach ($row in @($sourceList)) {
                if ($null -eq $row) { continue }
                $vStr = [string]$row.Version
                if ([string]::IsNullOrWhiteSpace($vStr)) { continue }
                $bNum = Get-AIODescargaBuildSortNumber -Build ([string]$row.Build)
                if (-not $verMaxBuild.ContainsKey($vStr) -or $bNum -gt $verMaxBuild[$vStr]) {
                    $verMaxBuild[$vStr] = $bNum
                }
            }
            $sortedVersions = @($verMaxBuild.Keys | Sort-Object -Property @(
                @{ Expression = { $verMaxBuild[$_] }; Ascending = $false },
                @{ Expression = { $_ }; Ascending = $false }
            ))
            foreach ($v in $sortedVersions) {
                [void]$cmbVersion.Items.Add([string]$v)
            }

            $idxV = $cmbVersion.Items.IndexOf($prevVer); $cmbVersion.SelectedIndex = if ($idxV -ge 0) { $idxV } else { 0 }
            $script:DescargaISO_PrevVerIdx = [Math]::Max(0, $cmbVersion.SelectedIndex)

            & $refreshArchCombo $prevArch

            $cmbLang.Items.Clear()
            if ($script:DescargaISO_SourceMode -eq 'ESD') {
                [void]$cmbLang.Items.Add((Get-AIOString 'descargaiso.filter_all_masc'))
                $langPairs = @($sourceList | ForEach-Object {
                    if (-not [string]::IsNullOrWhiteSpace($_.LanguageCode)) {
                        if (-not [string]::IsNullOrWhiteSpace($_.Language)) { "$($_.LanguageCode) - $($_.Language)" } else { $_.LanguageCode }
                    }
                } | Sort-Object -Unique)
                foreach ($lp in $langPairs) { [void]$cmbLang.Items.Add([string]$lp) }
                $idxL = $cmbLang.Items.IndexOf($prevLang); $cmbLang.SelectedIndex = if ($idxL -ge 0) { $idxL } else { 0 }
            } else {
                foreach ($lg in $script:DescargaISO_UupLangs) {
                    $label = if (-not [string]::IsNullOrWhiteSpace([string]$lg.Label)) { [string]$lg.Label } else { "$($lg.Code) - $($lg.Name)" }
                    [void]$cmbLang.Items.Add($label)
                }
                if ($cmbLang.Items.Count -gt 0) { $cmbLang.SelectedIndex = 0 }
            }

            $script:DescargaISO_PrevLangIdx = [Math]::Max(0, $cmbLang.SelectedIndex)
        } finally {
            $script:DescargaISO_SuppressEvents = $false
        }
    }

    $applyFilters = {
        $selVer = if ($cmbVersion.SelectedIndex -gt 0) { [string]$cmbVersion.SelectedItem } else { '' }
        $selArch = if ($cmbArch.SelectedIndex -gt 0) { [string]$cmbArch.SelectedItem } else { '' }
        if ($script:DescargaISO_SourceMode -eq 'UUP') {
            $script:DescargaISO_UupFiltered = @(Filter-AIOUupBuildsClient -Items $script:DescargaISO_UupCatalog -Version $selVer -Architecture $selArch)
            & $renderCatalogGrid
            if ($script:DescargaISO_UupFiltered.Count -eq 0) {
                & $setStatus (Get-AIOString 'descargaiso.status_catalog_empty') $uiOrange
            } else {
                & $setStatus (Get-AIOString 'descargaiso.status_uup_loaded' $script:DescargaISO_UupCatalog.Count $script:DescargaISO_UupFiltered.Count) $uiCyan
            }
        } else {
            $selLang = if ($cmbLang.SelectedIndex -gt 0) { [string]$cmbLang.SelectedItem } else { '' }
            $script:DescargaISO_EsdFiltered = @(Filter-AIOMsEsdCatalogItems -Items $script:DescargaISO_EsdCatalog -Version $selVer -Architecture $selArch -Language $selLang)
            & $renderCatalogGrid
            if ($script:DescargaISO_EsdFiltered.Count -eq 0) {
                & $setStatus (Get-AIOString 'descargaiso.status_catalog_empty') $uiOrange
            } else {
                & $setStatus (Get-AIOString 'descargaiso.status_catalog_loaded' $script:DescargaISO_EsdCatalog.Count $script:DescargaISO_EsdFiltered.Count) $uiCyan
            }
        }
    }

    $clearEditionsPanel = {
        $clbEditions.Items.Clear()
        $script:DescargaISO_EsdEditions = @()
        $script:DescargaISO_CurrentEsdPath = ''
        $script:DescargaISO_UupEditions = @()
        & $updateEditionCount
    }

    $cancelCheckSb = {
        [System.Windows.Forms.Application]::DoEvents()
        return [bool]$script:DescargaISO_CancelRequested
    }

    $progressSb = {
        param($info)
        if ($null -eq $info) { return }
        $pct = [int][Math]::Round([Math]::Max(0.0, [Math]::Min(100.0, [double]$info.Percent)))
        $color = if ($info.Phase -eq 'NetFx3Skipped') { $uiOrange } else { $uiCyan }
        & $setStatus ([string]$info.Message) $color $pct
    }

    $loadEsdEditionsForFile = {
        param([string]$EsdFile)
        & $clearEditionsPanel
        if ([string]::IsNullOrWhiteSpace($EsdFile) -or -not (Test-Path -LiteralPath $EsdFile -PathType Leaf)) { return }
        & $setStatus (Get-AIOString 'descargaiso.status_inspecting') $uiCyan -Marquee
        try {
            $eds = @(Get-AIOEsdEditions -EsdPath $EsdFile)
            $script:DescargaISO_EsdEditions = $eds
            $script:DescargaISO_CurrentEsdPath = $EsdFile
            foreach ($ed in $eds) {
                $label = if (-not [string]::IsNullOrWhiteSpace([string]$ed.DisplayName)) { [string]$ed.DisplayName } else { [string]$ed.Name }
                [void]$clbEditions.Items.Add(("[{0}] {1} ({2}, {3:F2} GB)" -f $ed.Index, $label, $ed.Architecture, $ed.SizeGB), $false)
            }
            & $updateEditionCount
            & $setStatus (Get-AIOString 'descargaiso.status_editions_loaded' $eds.Count ([System.IO.Path]::GetFileName($EsdFile))) $uiGreen 100
        } catch {
            & $updateEditionCount
            & $setStatus $_.Exception.Message $uiTomato 0
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_inspect_err' $_.Exception.Message),
                (Get-AIOString 'descargaiso.msg_common_error'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error
            ) | Out-Null
        }
    }

    $loadUupFromLocalManifest = {
        param($BuildItem)
        if ($null -eq $BuildItem) { return $false }
        [void](Update-AIODescargaUupBuildState -BuildItem $BuildItem -CacheDir $script:DescargaISO_CacheDir)
        $localDir = if ($null -ne $BuildItem.PSObject.Properties['LocalDir']) { [string]$BuildItem.LocalDir } else { '' }
        $manifest = Get-AIODescargaLocalUupManifest -LocalDir $localDir
        if ($null -eq $manifest) { return $false }

        $mLangProp = $manifest.PSObject.Properties['Language']
        $mLang = if ($null -ne $mLangProp) { ([string]$mLangProp.Value).Trim().ToLowerInvariant() } else { '' }
        $mEdsProp = $manifest.PSObject.Properties['Editions']
        $mEds = if ($null -ne $mEdsProp -and $null -ne $mEdsProp.Value) {
            @($mEdsProp.Value | ForEach-Object { ([string]$_).Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        } else { @() }
        if ([string]::IsNullOrWhiteSpace($mLang) -or $mEds.Count -eq 0) { return $false }

        $bChan = if ($null -ne $BuildItem.PSObject.Properties['Channel']) { [string]$BuildItem.Channel } else { '' }
        $bBuild = if ($null -ne $BuildItem.PSObject.Properties['Build']) { [string]$BuildItem.Build } else { '' }
        $script:DescargaISO_UupLangs = @([pscustomobject]@{
            Code        = $mLang
            Name        = $mLang
            Label       = $mLang
            UpdateId    = [string]$BuildItem.UpdateId
            Ring        = $bChan
            Sha256Ready = $true
        })
        $script:DescargaISO_UupLangLoadedForId = [string]$BuildItem.UpdateId
        $script:DescargaISO_CurrentUupId = [string]$BuildItem.UpdateId
        $script:DescargaISO_CurrentUupBuild = $BuildItem

        $script:DescargaISO_SuppressEvents = $true
        try {
            $cmbLang.Items.Clear()
            [void]$cmbLang.Items.Add($mLang)
            $cmbLang.SelectedIndex = 0
            $script:DescargaISO_PrevLangIdx = 0
        } finally {
            $script:DescargaISO_SuppressEvents = $false
        }

        $clbEditions.Items.Clear()
        $edObjs = @()
        foreach ($edId in $mEds) {
            $edObj = [pscustomobject]@{
                EditionId         = $edId
                Name              = $edId
                Label             = $edId
                SelectedByDefault = $true
                UpdateId          = [string]$BuildItem.UpdateId
                Language          = $mLang
            }
            $edObjs += $edObj
            [void]$clbEditions.Items.Add($edId, $true)
        }
        $script:DescargaISO_UupEditions = @($edObjs)
        & $updateEditionCount
        & $setStatus (Get-AIOString 'descargaiso.status_uup_editions_loaded' $edObjs.Count $bBuild $mLang) $uiGreen 100
        return $true
    }

    $loadUupEditionsForSelection = {
        param($BuildItem, [string]$LangCode)
        $clbEditions.Items.Clear()
        $script:DescargaISO_UupEditions = @()
        if ($null -eq $BuildItem -or [string]::IsNullOrWhiteSpace($LangCode)) {
            & $updateEditionCount
            return
        }
        $uupCatCache = Get-AIODescargaUupCatalogCacheDir -CacheDir $script:DescargaISO_CacheDir
        & $setStatus (Get-AIOString 'descargaiso.uup_status_fetching_editions') $uiCyan -Marquee
        $eds = @(Get-AIOUupEditions -UpdateId ([string]$BuildItem.UpdateId) -Language $LangCode -CacheDir $uupCatCache -CancelCheck $cancelCheckSb)
        $script:DescargaISO_UupEditions = $eds
        $script:DescargaISO_CurrentUupId = [string]$BuildItem.UpdateId
        $script:DescargaISO_CurrentUupBuild = $BuildItem
        foreach ($ed in $eds) {
            $edLabel = if (-not [string]::IsNullOrWhiteSpace([string]$ed.Label)) { [string]$ed.Label } else { "$($ed.Name) ($($ed.EditionId))" }
            $chk = ($null -ne $ed.PSObject.Properties['SelectedByDefault'] -and [bool]$ed.SelectedByDefault)
            [void]$clbEditions.Items.Add($edLabel, $chk)
        }
        & $updateEditionCount
        & $setStatus (Get-AIOString 'descargaiso.status_uup_editions_loaded' $eds.Count ([string]$BuildItem.Build) $LangCode) $uiGreen 100
    }

    $loadUupLanguagesAndEditions = {
        param($BuildItem, [bool]$Force = $false)
        if ($null -eq $BuildItem) { return }
        if ($null -eq (Get-Command -Name 'Get-AIOUupLanguages' -ErrorAction SilentlyContinue)) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_uup_module_missing'),
                (Get-AIOString 'descargaiso.msg_common_warn'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }
        & $setBusyState $true
        try {
            $uupCatCache = Get-AIODescargaUupCatalogCacheDir -CacheDir $script:DescargaISO_CacheDir
            & $setStatus (Get-AIOString 'descargaiso.uup_status_fetching_langs') $uiCyan -Marquee
            $langs = @(Get-AIOUupLanguages -UpdateId ([string]$BuildItem.UpdateId) -CacheDir $uupCatCache -ForceRefresh:$Force -CancelCheck $cancelCheckSb)
            $script:DescargaISO_UupLangs = $langs
            $script:DescargaISO_UupLangLoadedForId = [string]$BuildItem.UpdateId

            $script:DescargaISO_SuppressEvents = $true
            try {
                $cmbLang.Items.Clear()
                $preferredIdx = 0
                $uiLangPref = 'es-es'
                $uiLangVar = Get-Variable -Name 'UI_LANGUAGE' -Scope Script -ErrorAction SilentlyContinue
                if ($null -ne $uiLangVar -and [string]$uiLangVar.Value -match '^en') { $uiLangPref = 'en-us' }
                for ($i = 0; $i -lt $langs.Count; $i++) {
                    $lg = $langs[$i]
                    $lbl = if (-not [string]::IsNullOrWhiteSpace([string]$lg.Label)) { [string]$lg.Label } else { "$($lg.Code) - $($lg.Name)" }
                    [void]$cmbLang.Items.Add($lbl)
                    if ([string]::Equals([string]$lg.Code, $uiLangPref, [System.StringComparison]::OrdinalIgnoreCase)) {
                        $preferredIdx = $i
                    }
                }
                if ($cmbLang.Items.Count -gt 0) {
                    $cmbLang.SelectedIndex = $preferredIdx
                    $script:DescargaISO_PrevLangIdx = $preferredIdx
                }
            } finally {
                $script:DescargaISO_SuppressEvents = $false
            }

            if ($langs.Count -gt 0 -and $cmbLang.SelectedIndex -ge 0) {
                $selCode = [string]$langs[$cmbLang.SelectedIndex].Code
                & $loadUupEditionsForSelection $BuildItem $selCode
            } else {
                & $clearEditionsPanel
            }
        } catch [System.OperationCanceledException] {
            & $setStatus (Get-AIOString 'descargaiso.status_cancelled') $uiOrange 0
        } catch {
            if (& $loadUupFromLocalManifest $BuildItem) {
                Write-AIODescargaLog -LogLevel WARN -Message "UUP API unavailable ($($_.Exception.Message)); loaded language/editions from local uup-manifest.json."
            } else {
                & $setStatus $_.Exception.Message $uiTomato 0
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'descargaiso.msg_inspect_err' $_.Exception.Message),
                    (Get-AIOString 'descargaiso.msg_common_error'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Error
                ) | Out-Null
            }
        } finally {
            & $setBusyState $false
        }
    }

    $loadCatalogAction = {
        param([bool]$Force = $false)
        if ($script:DescargaISO_Busy) { return }
        & $setBusyState $true
        try {
            if ($script:DescargaISO_SourceMode -eq 'UUP') {
                if ($null -eq (Get-Command -Name 'Get-AIOUupBuilds' -ErrorAction SilentlyContinue)) {
                    throw (Get-AIOString 'descargaiso.msg_uup_module_missing')
                }
                $uupCatCache = Get-AIODescargaUupCatalogCacheDir -CacheDir $script:DescargaISO_CacheDir
                $uupDlRoot = Join-Path -Path $script:DescargaISO_CacheDir -ChildPath 'UUP'
                & $setStatus (Get-AIOString 'descargaiso.uup_status_fetching_builds') $uiCyan -Marquee
                $uupItems = @(Get-AIOUupBuilds -CacheDir $uupCatCache -UupCacheDir $uupDlRoot -IncludeInsider:$false -ForceRefresh:$Force -ProgressCallback $progressSb -CancelCheck $cancelCheckSb)
                $script:DescargaISO_UupCatalog = $uupItems
                $script:DescargaISO_UupLangs = @()
                $script:DescargaISO_UupLangLoadedForId = ''
                & $populateFilterCombos
                & $applyFilters
                & $setProgress -Percent 100
            } else {
                & $setStatus (Get-AIOString 'descargaiso.status_loading_catalog') $uiCyan -Marquee
                $esdItems = @(Get-AIOMsEsdCatalog -CacheDir $script:DescargaISO_CacheDir -ForceRefresh:$Force -CancelCheck $cancelCheckSb)
                $script:DescargaISO_EsdCatalog = $esdItems
                & $populateFilterCombos
                & $applyFilters
                & $setProgress -Percent 100
            }
        } catch [System.OperationCanceledException] {
            & $setStatus (Get-AIOString 'descargaiso.status_cancelled') $uiOrange 0
        } catch {
            & $setStatus $_.Exception.Message $uiTomato 0
            $errMsgKey = if ($script:DescargaISO_SourceMode -eq 'UUP') {
                'descargaiso.msg_uup_catalog_error'
            } else {
                'descargaiso.msg_catalog_error'
            }
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString $errMsgKey $_.Exception.Message),
                (Get-AIOString 'descargaiso.msg_common_error'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error
            ) | Out-Null
        } finally {
            & $setBusyState $false
        }
    }

    $setSourceMode = {
        param([string]$Mode, [bool]$AutoLoad = $false)
        if ($Mode -eq 'UUP' -and $null -eq (Get-Command -Name 'Get-AIOUupBuilds' -ErrorAction SilentlyContinue) -and $AutoLoad) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_uup_module_missing'),
                (Get-AIOString 'descargaiso.msg_common_warn'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            $Mode = 'ESD'
        }
        $script:DescargaISO_SuppressEvents = $true
        try {
            $script:DescargaISO_SourceMode = $Mode
            $radModeUup.Checked = ($Mode -eq 'UUP')
            $radModeEsd.Checked = ($Mode -eq 'ESD')
            $lblSourceHint.Text = if ($Mode -eq 'UUP') { Get-AIOString 'descargaiso.source_hint_uup' } else { Get-AIOString 'descargaiso.source_hint_esd' }
            $lblLang.Text = if ($Mode -eq 'UUP') { Get-AIOString 'descargaiso.lbl_lang_build' } else { Get-AIOString 'descargaiso.lbl_lang' }
            $btnDownloadInspect.Text = if ($Mode -eq 'UUP') { Get-AIOString 'descargaiso.btn_download_updates' } else { Get-AIOString 'descargaiso.btn_download_inspect' }
            if ($null -ne $toolTip) {
                $tipKey = if ($Mode -eq 'UUP') { 'tips.descargaiso.btnDownloadUpdates' } else { 'tips.descargaiso.btnDownloadInspect' }
                $toolTip.SetToolTip($btnDownloadInspect, (Get-AIOString $tipKey))
            }
            $btnInspect.Text = if ($Mode -eq 'UUP') { Get-AIOString 'descargaiso.btn_load_uup_editions' } else { Get-AIOString 'descargaiso.btn_inspect' }
            $grpEditions.Text = if ($Mode -eq 'UUP') { Get-AIOString 'descargaiso.lbl_editions_title_uup' } else { Get-AIOString 'descargaiso.grp_editions' }
            & $setBtnState $btnDownloadLangPacks ((-not $script:DescargaISO_Busy) -and $Mode -eq 'UUP')
            $chkIntegrateUpdates.ForeColor = if ($Mode -eq 'UUP' -and -not $script:DescargaISO_Busy) { $uiCyan } else { $uiBtnDisFg }
            & $updateModeToggleStyle
            & $configureGridColumns $Mode
            & $clearEditionsPanel
            & $populateFilterCombos
            & $applyFilters
        } finally {
            $script:DescargaISO_SuppressEvents = $false
        }
        if ($AutoLoad) {
            $hasData = if ($Mode -eq 'UUP') { $script:DescargaISO_UupCatalog.Count -gt 0 } else { $script:DescargaISO_EsdCatalog.Count -gt 0 }
            if (-not $hasData) { & $loadCatalogAction $false }
        }
    }

    # --- Eventos ---
    $radModeUup.Add_Click({
        if ($script:DescargaISO_Busy) {
            $script:DescargaISO_SuppressEvents = $true
            try { $radModeUup.Checked = ($script:DescargaISO_SourceMode -eq 'UUP'); $radModeEsd.Checked = ($script:DescargaISO_SourceMode -eq 'ESD') } finally { $script:DescargaISO_SuppressEvents = $false }
            return
        }
        if ($script:DescargaISO_SourceMode -ne 'UUP') { & $setSourceMode 'UUP' $true }
    })
    $radModeEsd.Add_Click({
        if ($script:DescargaISO_Busy) {
            $script:DescargaISO_SuppressEvents = $true
            try { $radModeUup.Checked = ($script:DescargaISO_SourceMode -eq 'UUP'); $radModeEsd.Checked = ($script:DescargaISO_SourceMode -eq 'ESD') } finally { $script:DescargaISO_SuppressEvents = $false }
            return
        }
        if ($script:DescargaISO_SourceMode -ne 'ESD') { & $setSourceMode 'ESD' $true }
    })

    $cmbVersion.Add_SelectedIndexChanged({
        if ($script:DescargaISO_SuppressEvents) { return }
        if ($script:DescargaISO_Busy) {
            $script:DescargaISO_SuppressEvents = $true
            try { if ($script:DescargaISO_PrevVerIdx -lt $cmbVersion.Items.Count) { $cmbVersion.SelectedIndex = $script:DescargaISO_PrevVerIdx } } finally { $script:DescargaISO_SuppressEvents = $false }
            return
        }
        $script:DescargaISO_PrevVerIdx = [Math]::Max(0, $cmbVersion.SelectedIndex)
        & $refreshArchCombo
        & $applyFilters
    })
    $cmbArch.Add_SelectedIndexChanged({
        if ($script:DescargaISO_SuppressEvents) { return }
        if ($script:DescargaISO_Busy) {
            $script:DescargaISO_SuppressEvents = $true
            try { if ($script:DescargaISO_PrevArchIdx -lt $cmbArch.Items.Count) { $cmbArch.SelectedIndex = $script:DescargaISO_PrevArchIdx } } finally { $script:DescargaISO_SuppressEvents = $false }
            return
        }
        $script:DescargaISO_PrevArchIdx = [Math]::Max(0, $cmbArch.SelectedIndex)
        & $applyFilters
    })
    $cmbLang.Add_SelectedIndexChanged({
        if ($script:DescargaISO_SuppressEvents) { return }
        if ($script:DescargaISO_Busy) {
            $script:DescargaISO_SuppressEvents = $true
            try { if ($script:DescargaISO_PrevLangIdx -lt $cmbLang.Items.Count) { $cmbLang.SelectedIndex = $script:DescargaISO_PrevLangIdx } } finally { $script:DescargaISO_SuppressEvents = $false }
            return
        }
        $script:DescargaISO_PrevLangIdx = [Math]::Max(0, $cmbLang.SelectedIndex)
        if ($script:DescargaISO_SourceMode -eq 'ESD') {
            & $applyFilters
        } elseif ($null -ne $script:DescargaISO_CurrentUupBuild -and $cmbLang.SelectedIndex -ge 0 -and $cmbLang.SelectedIndex -lt $script:DescargaISO_UupLangs.Count) {
            $langCode = [string]$script:DescargaISO_UupLangs[$cmbLang.SelectedIndex].Code
            & $setBusyState $true
            try {
                & $loadUupEditionsForSelection $script:DescargaISO_CurrentUupBuild $langCode
            } catch [System.OperationCanceledException] {
                & $setStatus (Get-AIOString 'descargaiso.status_cancelled') $uiOrange 0
            } catch {
                & $setStatus $_.Exception.Message $uiTomato 0
            } finally {
                & $setBusyState $false
            }
        }
    })

    $btnReload.Add_Click({
        if ($script:DescargaISO_Busy) { return }
        & $loadCatalogAction $true
    })

    $chkNetFx3.Add_CheckedChanged({
        $en = ($chkNetFx3.Checked -and -not $script:DescargaISO_Busy)
        $txtSxs.ReadOnly = (-not $en)
        $txtSxs.ForeColor = if ($en) { $uiText } else { $uiBtnDisFg }
        & $setBtnState $btnBrowseSxs $en
    })
    $chkIntegrateUpdates.Add_CheckedChanged({
        if ($script:DescargaISO_SuppressEvents) { return }
        if ($script:DescargaISO_SourceMode -ne 'UUP') {
            $chkIntegrateUpdates.ForeColor = $uiBtnDisFg
        }
    })

    $btnBrowseSxs.Add_Click({
        if ($script:DescargaISO_Busy -or -not $chkNetFx3.Checked) { return }
        $dlg = if (Get-Command -Name 'Invoke-AIOIsolatedFileDialog' -ErrorAction SilentlyContinue) {
            Invoke-AIOIsolatedFileDialog -Mode 'Folder' -Description (Get-AIOString 'descargaiso.dlg_sxs_desc') -Owner $form
        } else {
            $fb = New-Object System.Windows.Forms.FolderBrowserDialog
            try {
                $fb.Description = Get-AIOString 'descargaiso.dlg_sxs_desc'
                $r = $fb.ShowDialog($form)
                [pscustomobject]@{ Accepted = ($r -eq [System.Windows.Forms.DialogResult]::OK); Path = [string]$fb.SelectedPath }
            } finally { $fb.Dispose() }
        }
        if ($dlg.Accepted -and -not [string]::IsNullOrWhiteSpace($dlg.Path)) {
            $txtSxs.Text = $dlg.Path
        }
    })

    $btnSelectAll.Add_Click({
        if ($script:DescargaISO_Busy) { return }
        for ($i = 0; $i -lt $clbEditions.Items.Count; $i++) { $clbEditions.SetItemChecked($i, $true) }
        & $updateEditionCount
    })
    $btnSelectNone.Add_Click({
        if ($script:DescargaISO_Busy) { return }
        for ($i = 0; $i -lt $clbEditions.Items.Count; $i++) { $clbEditions.SetItemChecked($i, $false) }
        & $updateEditionCount
    })
    $clbEditions.Add_ItemCheck({
        param($sender, $e)
        if ($script:DescargaISO_Busy) {
            $e.NewValue = $e.CurrentValue
            return
        }
        $delta = 0
        if ($e.NewValue -eq [System.Windows.Forms.CheckState]::Checked -and $e.CurrentValue -ne [System.Windows.Forms.CheckState]::Checked) {
            $delta = 1
        } elseif ($e.NewValue -ne [System.Windows.Forms.CheckState]::Checked -and $e.CurrentValue -eq [System.Windows.Forms.CheckState]::Checked) {
            $delta = -1
        }
        $totalEd = $clbEditions.Items.Count
        $checkedEd = [Math]::Max(0, ($clbEditions.CheckedItems.Count + $delta))
        if ($totalEd -eq 0) {
            $lblEditionsCount.Text = if ($script:DescargaISO_SourceMode -eq 'UUP') { Get-AIOString 'descargaiso.lbl_editions_empty_uup' } else { Get-AIOString 'descargaiso.lbl_editions_empty_esd' }
            $lblEditionsCount.ForeColor = $uiMuted
        } else {
            $lblEditionsCount.Text = (Get-AIOString 'descargaiso.lbl_editions_count' $totalEd $checkedEd)
            $lblEditionsCount.ForeColor = if ($checkedEd -gt 0) { $uiGreen } else { $uiOrange }
        }
    })

    $btnCacheDir.Add_Click({
        if ($script:DescargaISO_Busy) { return }
        $dlg = if (Get-Command -Name 'Invoke-AIOIsolatedFileDialog' -ErrorAction SilentlyContinue) {
            Invoke-AIOIsolatedFileDialog -Mode 'Folder' -Description (Get-AIOString 'descargaiso.dlg_cache_desc') -InitialDirectory $script:DescargaISO_CacheDir -Owner $form
        } else {
            $fb = New-Object System.Windows.Forms.FolderBrowserDialog
            try {
                $fb.Description = Get-AIOString 'descargaiso.dlg_cache_desc'
                $fb.SelectedPath = $script:DescargaISO_CacheDir
                $r = $fb.ShowDialog($form)
                [pscustomobject]@{ Accepted = ($r -eq [System.Windows.Forms.DialogResult]::OK); Path = [string]$fb.SelectedPath }
            } finally { $fb.Dispose() }
        }
        if (-not $dlg.Accepted -or [string]::IsNullOrWhiteSpace($dlg.Path)) { return }
        $newDir = $dlg.Path.Trim()
        try {
            $validator = Get-Command -Name 'Test-AIOConfigDirectorySelection' -ErrorAction SilentlyContinue
            if ($null -ne $validator) {
                $mVar = Get-Variable -Name 'MOUNT_DIR' -Scope Script -ErrorAction SilentlyContinue
                $sVar = Get-Variable -Name 'Scratch_DIR' -Scope Script -ErrorAction SilentlyContinue
                $mDir = if ($null -ne $mVar) { [string]$mVar.Value } else { '' }
                $sDir = if ($null -ne $sVar) { [string]$sVar.Value } else { '' }
                if (-not (Test-AIOConfigDirectorySelection -CandidatePath $newDir -OtherPath $mDir -AdditionalPaths @($sDir) -OverlapMessageKey 'config.invalid_iso_dir_overlap')) {
                    return
                }
            }
            if (-not (Test-Path -LiteralPath $newDir -PathType Container)) {
                New-Item -Path $newDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
            }
            $script:DescargaISO_CacheDir = [System.IO.Path]::GetFullPath($newDir)
            $Script:ISO_DOWNLOAD_DIR = $script:DescargaISO_CacheDir
            $script:DescargaISO_UupLangLoadedForId = ''
            $script:DescargaISO_CurrentUupId = ''
            $script:DescargaISO_CurrentEsdPath = ''
            & $clearEditionsPanel
            $lblCache.Text = (Get-AIOString 'descargaiso.lbl_cache_dir' $script:DescargaISO_CacheDir)
            if (Get-Command -Name 'Save-Config' -ErrorAction SilentlyContinue) {
                Save-Config
            }
            & $renderCatalogGrid
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_cache_changed' $script:DescargaISO_CacheDir),
                (Get-AIOString 'descargaiso.msg_common_info'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Information
            ) | Out-Null
        } catch {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_cache_change_err' $_.Exception.Message),
                (Get-AIOString 'descargaiso.msg_common_error'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error
            ) | Out-Null
        }
    })

    $dgvCatalog.Add_SelectionChanged({
        if ($script:DescargaISO_SuppressEvents -or $script:DescargaISO_Busy) { return }
        $item = & $getSelectedItem
        if ($null -eq $item) { return }
        if ($script:DescargaISO_SourceMode -eq 'UUP') {
            if (-not [string]::Equals([string]$item.UpdateId, $script:DescargaISO_CurrentUupId, [System.StringComparison]::OrdinalIgnoreCase)) {
                $script:DescargaISO_CurrentUupBuild = $item
                $script:DescargaISO_CurrentUupId = ''
                $script:DescargaISO_UupLangs = @()
                $script:DescargaISO_UupLangLoadedForId = ''
                $script:DescargaISO_SuppressEvents = $true
                try { $cmbLang.Items.Clear() } finally { $script:DescargaISO_SuppressEvents = $false }
                & $clearEditionsPanel
                [void](& $loadUupFromLocalManifest $item)
            }
        } else {
            [void](Update-AIODescargaCatalogItemCacheState -Item $item -CacheDir $script:DescargaISO_CacheDir)
            if (-not [string]::Equals([string]$item.LocalPath, $script:DescargaISO_CurrentEsdPath, [System.StringComparison]::OrdinalIgnoreCase)) {
                & $clearEditionsPanel
            }
        }
    })

    $downloadAndInspectAction = {
        if ($script:DescargaISO_Busy) { return }
        $item = & $getSelectedItem
        if ($null -eq $item) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_select_item'),
                (Get-AIOString 'descargaiso.msg_common_warn'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }

        if ($script:DescargaISO_SourceMode -eq 'UUP') {
            $dlg = if (Get-Command -Name 'Invoke-AIOIsolatedFileDialog' -ErrorAction SilentlyContinue) {
                Invoke-AIOIsolatedFileDialog -Mode 'Folder' -Description (Get-AIOString 'descargaiso.dlg_updates_folder_desc') -InitialDirectory $script:DescargaISO_CacheDir -Owner $form
            } else {
                $fb = New-Object System.Windows.Forms.FolderBrowserDialog
                try {
                    $fb.Description = Get-AIOString 'descargaiso.dlg_updates_folder_desc'
                    $fb.SelectedPath = $script:DescargaISO_CacheDir
                    $r = $fb.ShowDialog($form)
                    [pscustomobject]@{ Accepted = ($r -eq [System.Windows.Forms.DialogResult]::OK); Path = [string]$fb.SelectedPath }
                } finally { $fb.Dispose() }
            }
            if ($null -eq $dlg -or -not $dlg.Accepted -or [string]::IsNullOrWhiteSpace([string]$dlg.Path)) {
                return
            }
            $destUpdatesDir = [string]$dlg.Path
            if ($destUpdatesDir -match '^[A-Za-z]:\\?$') {
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'descargaiso.err_invalid_dest_folder' $destUpdatesDir),
                    (Get-AIOString 'descargaiso.msg_common_warn'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Warning
                ) | Out-Null
                return
            }

            $langHint = ''
            if ($cmbLang.SelectedIndex -ge 0 -and $cmbLang.SelectedIndex -lt $script:DescargaISO_UupLangs.Count) {
                $langHint = [string]$script:DescargaISO_UupLangs[$cmbLang.SelectedIndex].Code
            }
            $edHints = @()
            foreach ($ci in $clbEditions.CheckedIndices) {
                $pos = [int]$ci
                if ($pos -ge 0 -and $pos -lt $script:DescargaISO_UupEditions.Count) {
                    $edHints += [string]$script:DescargaISO_UupEditions[$pos].EditionId
                }
            }
            [void](Update-AIODescargaUupBuildState -BuildItem $item -CacheDir $script:DescargaISO_CacheDir)
            $uupLocalDir = if ($null -ne $item.PSObject.Properties['LocalDir']) { [string]$item.LocalDir } else { '' }
            $uupCatCache = Get-AIODescargaUupCatalogCacheDir -CacheDir $script:DescargaISO_CacheDir

            & $setBusyState $true
            try {
                $updRes = Invoke-AIOUupDownloadUpdatesOnly `
                    -UpdateId ([string]$item.UpdateId) `
                    -DestinationDir $destUpdatesDir `
                    -Language $langHint `
                    -Editions $edHints `
                    -LocalBuildDir $uupLocalDir `
                    -CacheDir $uupCatCache `
                    -ProgressCallback $progressSb `
                    -CancelCheck $cancelCheckSb

                if ($updRes.Cancelled) {
                    & $setStatus (Get-AIOString 'descargaiso.status_cancelled') $uiOrange 0
                    return
                }
                if (-not $updRes.Success) {
                    & $setStatus ([string]$updRes.Error) $uiTomato 0
                    [System.Windows.Forms.MessageBox]::Show(
                        (Get-AIOString 'descargaiso.msg_download_err' $updRes.Error),
                        (Get-AIOString 'descargaiso.msg_common_error'),
                        [System.Windows.Forms.MessageBoxButtons]::OK,
                        [System.Windows.Forms.MessageBoxIcon]::Error
                    ) | Out-Null
                    return
                }
                if ($updRes.TotalFiles -eq 0) {
                    & $setStatus (Get-AIOString 'descargaiso.msg_uup_no_updates') $uiOrange 0
                    [System.Windows.Forms.MessageBox]::Show(
                        (Get-AIOString 'descargaiso.msg_uup_no_updates'),
                        (Get-AIOString 'descargaiso.msg_common_info'),
                        [System.Windows.Forms.MessageBoxButtons]::OK,
                        [System.Windows.Forms.MessageBoxIcon]::Information
                    ) | Out-Null
                    return
                }

                & $setStatus (Get-AIOString 'descargaiso.status_uup_updates_done' $updRes.DownloadedCount $updRes.CopiedCount $updRes.SkippedCount $updRes.DestinationDir) $uiGreen 100
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'descargaiso.msg_uup_updates_done' $updRes.DownloadedCount $updRes.CopiedCount $updRes.SkippedCount $updRes.DestinationDir),
                    (Get-AIOString 'descargaiso.msg_common_info'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Information
                ) | Out-Null
                if ($chkOpenOutput.Checked -and (Test-Path -LiteralPath $updRes.DestinationDir -PathType Container)) {
                    try { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $updRes.DestinationDir + '"') | Out-Null } catch {}
                }
            } finally {
                & $setBusyState $false
            }
            return
        }

        & $setBusyState $true
        try {
            $dlRes = Invoke-AIOEsdDownload -CatalogItem $item -DestinationDir $script:DescargaISO_CacheDir -ProgressCallback $progressSb -CancelCheck $cancelCheckSb
            if ($dlRes.Cancelled) {
                & $setStatus (Get-AIOString 'descargaiso.status_cancelled') $uiOrange 0
                return
            }
            if (-not $dlRes.Success) {
                & $setStatus $dlRes.Error $uiTomato 0
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'descargaiso.msg_download_err' $dlRes.Error),
                    (Get-AIOString 'descargaiso.msg_common_error'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Error
                ) | Out-Null
                return
            }
            & $renderCatalogGrid
            & $loadEsdEditionsForFile $dlRes.FilePath
        } finally {
            & $setBusyState $false
        }
    }

    $btnDownloadInspect.Add_Click($downloadAndInspectAction)

    $downloadLangPacksAction = {
        if ($script:DescargaISO_Busy -or $script:DescargaISO_SourceMode -ne 'UUP') { return }
        $item = & $getSelectedItem
        if ($null -eq $item) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_select_item'),
                (Get-AIOString 'descargaiso.msg_common_warn'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }
        if ($null -eq (Get-Command -Name 'Invoke-AIOUupDownloadLanguagePacks' -ErrorAction SilentlyContinue) -or
            $null -eq (Get-Command -Name 'Get-AIOUupLanguages' -ErrorAction SilentlyContinue)) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_uup_module_missing'),
                (Get-AIOString 'descargaiso.msg_common_warn'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }

        [void](Update-AIODescargaUupBuildState -BuildItem $item -CacheDir $script:DescargaISO_CacheDir)
        $uupLocalDir = if ($null -ne $item.PSObject.Properties['LocalDir']) { [string]$item.LocalDir } else { '' }
        $uupCatCache = Get-AIODescargaUupCatalogCacheDir -CacheDir $script:DescargaISO_CacheDir

        $langOptions = @()
        $currentItemId = [string]$item.UpdateId
        $sameLoadedBuild = [string]::Equals($script:DescargaISO_UupLangLoadedForId, $currentItemId, [System.StringComparison]::OrdinalIgnoreCase)

        if ($sameLoadedBuild -and $script:DescargaISO_UupLangs.Count -gt 1) {
            $langOptions = @($script:DescargaISO_UupLangs)
        } else {
            & $setBusyState $true
            try {
                & $setStatus (Get-AIOString 'descargaiso.uup_status_fetching_langs') $uiCyan -Marquee
                $langOptions = @(Get-AIOUupLanguages -UpdateId $currentItemId -CacheDir $uupCatCache -CancelCheck $cancelCheckSb)
                if ($langOptions.Count -gt 0) {
                    $script:DescargaISO_UupLangs = $langOptions
                    $script:DescargaISO_UupLangLoadedForId = $currentItemId
                    $script:DescargaISO_CurrentUupBuild = $item
                    $script:DescargaISO_SuppressEvents = $true
                    try {
                        $prevSelCode = if ($cmbLang.SelectedIndex -ge 0 -and $cmbLang.SelectedItem) { ([string]$cmbLang.SelectedItem -split '\s+-')[0].Trim() } else { '' }
                        $cmbLang.Items.Clear()
                        $restoreIdx = 0
                        $uiLangPref = 'es-es'
                        $uiLangVar = Get-Variable -Name 'UI_LANGUAGE' -Scope Script -ErrorAction SilentlyContinue
                        if ($null -ne $uiLangVar -and [string]$uiLangVar.Value -match '^en') { $uiLangPref = 'en-us' }
                        for ($li = 0; $li -lt $langOptions.Count; $li++) {
                            $lg = $langOptions[$li]
                            $lbl = if (-not [string]::IsNullOrWhiteSpace([string]$lg.Label)) { [string]$lg.Label } else { "$($lg.Code) - $($lg.Name)" }
                            [void]$cmbLang.Items.Add($lbl)
                            if (-not [string]::IsNullOrWhiteSpace($prevSelCode) -and [string]::Equals([string]$lg.Code, $prevSelCode, [System.StringComparison]::OrdinalIgnoreCase)) {
                                $restoreIdx = $li
                            } elseif ([string]::IsNullOrWhiteSpace($prevSelCode) -and [string]::Equals([string]$lg.Code, $uiLangPref, [System.StringComparison]::OrdinalIgnoreCase)) {
                                $restoreIdx = $li
                            }
                        }
                        if ($cmbLang.Items.Count -gt 0) {
                            $cmbLang.SelectedIndex = $restoreIdx
                            $script:DescargaISO_PrevLangIdx = $restoreIdx
                        }
                    } finally {
                        $script:DescargaISO_SuppressEvents = $false
                    }
                }
            } catch [System.OperationCanceledException] {
                & $setStatus (Get-AIOString 'descargaiso.status_cancelled') $uiOrange 0
                return
            } catch {
                $manifest = Get-AIODescargaLocalUupManifest -LocalDir $uupLocalDir
                $mLang = if ($null -ne $manifest -and $null -ne $manifest.PSObject.Properties['Language']) { ([string]$manifest.Language).Trim().ToLowerInvariant() } else { '' }
                if (-not [string]::IsNullOrWhiteSpace($mLang)) {
                    $langOptions = @([pscustomobject]@{
                        Code  = $mLang
                        Name  = $mLang
                        Label = $mLang
                    })
                    Write-AIODescargaLog -LogLevel WARN -Message "UUP API unavailable ($($_.Exception.Message)); offering local manifest language '$mLang' for language pack download."
                } else {
                    & $setStatus $_.Exception.Message $uiTomato 0
                    [System.Windows.Forms.MessageBox]::Show(
                        (Get-AIOString 'descargaiso.msg_inspect_err' $_.Exception.Message),
                        (Get-AIOString 'descargaiso.msg_common_error'),
                        [System.Windows.Forms.MessageBoxButtons]::OK,
                        [System.Windows.Forms.MessageBoxIcon]::Error
                    ) | Out-Null
                    return
                }
            } finally {
                & $setBusyState $false
            }
        }

        if (-not $langOptions -or $langOptions.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_uup_no_langpacks'),
                (Get-AIOString 'descargaiso.msg_common_info'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Information
            ) | Out-Null
            return
        }

        $preselectedCodes = @()
        if ($cmbLang.SelectedIndex -ge 0 -and $cmbLang.SelectedIndex -lt $langOptions.Count -and
            [string]::Equals($script:DescargaISO_UupLangLoadedForId, $currentItemId, [System.StringComparison]::OrdinalIgnoreCase)) {
            $preselectedCodes = @([string]$langOptions[$cmbLang.SelectedIndex].Code)
        } else {
            $uiLangVar = Get-Variable -Name 'UI_LANGUAGE' -Scope Script -ErrorAction SilentlyContinue
            $prefList = if ($null -ne $uiLangVar -and [string]$uiLangVar.Value -match '^en') { @('en-us', 'es-mx', 'es-es') } else { @('es-mx', 'es-es', 'en-us') }
            $allCodes = @($langOptions | ForEach-Object { ([string]$_.Code).Trim().ToLowerInvariant() })
            foreach ($pf in $prefList) {
                if ($allCodes -contains $pf) { $preselectedCodes = @($pf); break }
            }
            if ($preselectedCodes.Count -eq 0) { $preselectedCodes = @($allCodes[0]) }
        }

        $buildLabel = ("{0} ({1})" -f [string]$item.Version, [string]$item.Build).Trim()
        $selectedLangs = @(Select-AIODescargaUupLanguagesDialog -Languages $langOptions -PreselectedCodes $preselectedCodes -BuildLabel $buildLabel -Owner $form)
        if ($selectedLangs.Count -eq 0) {
            & $setStatus (Get-AIOString 'descargaiso.status_ready') $uiMuted 0
            return
        }

        $defaultLangDir = Join-Path -Path (Get-AIODescargaProjectRoot) -ChildPath 'Lenguajes'
        $initialLangDir = if (Test-Path -LiteralPath $defaultLangDir -PathType Container) { $defaultLangDir } else { $script:DescargaISO_CacheDir }

        $dlg = if (Get-Command -Name 'Invoke-AIOIsolatedFileDialog' -ErrorAction SilentlyContinue) {
            Invoke-AIOIsolatedFileDialog -Mode 'Folder' -Description (Get-AIOString 'descargaiso.dlg_langpacks_folder_desc') -InitialDirectory $initialLangDir -Owner $form
        } else {
            $fb = New-Object System.Windows.Forms.FolderBrowserDialog
            try {
                $fb.Description = Get-AIOString 'descargaiso.dlg_langpacks_folder_desc'
                $fb.SelectedPath = $initialLangDir
                $r = $fb.ShowDialog($form)
                [pscustomobject]@{ Accepted = ($r -eq [System.Windows.Forms.DialogResult]::OK); Path = [string]$fb.SelectedPath }
            } finally { $fb.Dispose() }
        }
        if ($null -eq $dlg -or -not $dlg.Accepted -or [string]::IsNullOrWhiteSpace([string]$dlg.Path)) {
            return
        }
        $destLangDir = [string]$dlg.Path
        if ($destLangDir -match '^[A-Za-z]:\\?$') {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.err_invalid_dest_folder' $destLangDir),
                (Get-AIOString 'descargaiso.msg_common_warn'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }

        $edHints = @()
        if ($selectedLangs.Count -eq 1 -and
            [string]::Equals($script:DescargaISO_CurrentUupId, $currentItemId, [System.StringComparison]::OrdinalIgnoreCase) -and
            $cmbLang.SelectedIndex -ge 0 -and $cmbLang.SelectedIndex -lt $script:DescargaISO_UupLangs.Count -and
            [string]::Equals([string]$script:DescargaISO_UupLangs[$cmbLang.SelectedIndex].Code, $selectedLangs[0], [System.StringComparison]::OrdinalIgnoreCase)) {
            foreach ($ci in $clbEditions.CheckedIndices) {
                $pos = [int]$ci
                if ($pos -ge 0 -and $pos -lt $script:DescargaISO_UupEditions.Count) {
                    $edHints += [string]$script:DescargaISO_UupEditions[$pos].EditionId
                    break
                }
            }
        }

        & $setBusyState $true
        try {
            $lpRes = Invoke-AIOUupDownloadLanguagePacks `
                -UpdateId $currentItemId `
                -DestinationDir $destLangDir `
                -Languages $selectedLangs `
                -Editions $edHints `
                -LocalBuildDir $uupLocalDir `
                -CacheDir $uupCatCache `
                -ProgressCallback $progressSb `
                -CancelCheck $cancelCheckSb

            if ($lpRes.Cancelled) {
                & $setStatus (Get-AIOString 'descargaiso.status_cancelled') $uiOrange 0
                return
            }
            if (-not $lpRes.Success) {
                & $setStatus ([string]$lpRes.Error) $uiTomato 0
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'descargaiso.msg_download_err' $lpRes.Error),
                    (Get-AIOString 'descargaiso.msg_common_error'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Error
                ) | Out-Null
                return
            }
            if ($lpRes.TotalFiles -eq 0) {
                & $setStatus (Get-AIOString 'descargaiso.msg_uup_no_langpacks') $uiOrange 0
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'descargaiso.msg_uup_no_langpacks'),
                    (Get-AIOString 'descargaiso.msg_common_info'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Information
                ) | Out-Null
                return
            }

            $langsSummary = ($lpRes.Languages -join ', ')
            & $setStatus (Get-AIOString 'descargaiso.status_uup_langpacks_done' $langsSummary $lpRes.DownloadedCount $lpRes.CopiedCount $lpRes.SkippedCount $lpRes.DestinationDir) $uiGreen 100
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_uup_langpacks_done' $langsSummary $lpRes.DownloadedCount $lpRes.CopiedCount $lpRes.SkippedCount $lpRes.DestinationDir),
                (Get-AIOString 'descargaiso.msg_common_info'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Information
            ) | Out-Null
            if ($chkOpenOutput.Checked -and (Test-Path -LiteralPath $lpRes.DestinationDir -PathType Container)) {
                try { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $lpRes.DestinationDir + '"') | Out-Null } catch {}
            }
        } finally {
            & $setBusyState $false
        }
    }
    $btnDownloadLangPacks.Add_Click($downloadLangPacksAction)
    $dgvCatalog.Add_CellDoubleClick({
        param($sender, $e)
        if ($e.RowIndex -lt 0) { return }
        if ($script:DescargaISO_SourceMode -eq 'UUP') {
            $btnInspect.PerformClick()
        } else {
            & $downloadAndInspectAction
        }
    })

    $btnInspect.Add_Click({
        if ($script:DescargaISO_Busy) { return }
        $item = & $getSelectedItem
        if ($null -eq $item) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_select_item'),
                (Get-AIOString 'descargaiso.msg_common_warn'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }
        if ($script:DescargaISO_SourceMode -eq 'UUP') {
            & $loadUupLanguagesAndEditions $item $false
            return
        }
        [void](Update-AIODescargaCatalogItemCacheState -Item $item -CacheDir $script:DescargaISO_CacheDir)
        if (-not $item.IsDownloaded) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_not_downloaded'),
                (Get-AIOString 'descargaiso.msg_common_warn'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }
        & $setBusyState $true
        try {
            & $loadEsdEditionsForFile $item.LocalPath
        } finally {
            & $setBusyState $false
        }
    })

    $btnVerify.Add_Click({
        if ($script:DescargaISO_Busy) { return }
        $item = & $getSelectedItem
        if ($null -eq $item) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_select_item'),
                (Get-AIOString 'descargaiso.msg_common_warn'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }

        if ($script:DescargaISO_SourceMode -eq 'UUP') {
            [void](Update-AIODescargaUupBuildState -BuildItem $item -CacheDir $script:DescargaISO_CacheDir)
            if (-not $item.IsDownloaded -or [string]::IsNullOrWhiteSpace([string]$item.LocalDir)) {
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'descargaiso.msg_uup_not_downloaded'),
                    (Get-AIOString 'descargaiso.msg_common_warn'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Warning
                ) | Out-Null
                return
            }
            & $setBusyState $true
            try {
                $vRes = Test-AIOUupCacheIntegrity -BuildDir ([string]$item.LocalDir) -ProgressCallback $progressSb -CancelCheck $cancelCheckSb
                if ($vRes.Cancelled) {
                    & $setStatus (Get-AIOString 'descargaiso.status_cancelled') $uiOrange 0
                    return
                }
                if ($vRes.Valid) {
                    & $setStatus (Get-AIOString 'descargaiso.uup_verify_summary' $vRes.VerifiedCount $vRes.TotalCount $vRes.MissingCount $vRes.CorruptCount) $uiGreen 100
                    [System.Windows.Forms.MessageBox]::Show(
                        (Get-AIOString 'descargaiso.msg_uup_verify_ok' $vRes.VerifiedCount $vRes.TotalCount $vRes.BuildDir),
                        (Get-AIOString 'descargaiso.msg_common_info'),
                        [System.Windows.Forms.MessageBoxButtons]::OK,
                        [System.Windows.Forms.MessageBoxIcon]::Information
                    ) | Out-Null
                } else {
                    & $setStatus (Get-AIOString 'descargaiso.uup_verify_summary' $vRes.VerifiedCount $vRes.TotalCount $vRes.MissingCount $vRes.CorruptCount) $uiTomato 0
                    [System.Windows.Forms.MessageBox]::Show(
                        (Get-AIOString 'descargaiso.msg_uup_verify_fail' $vRes.VerifiedCount $vRes.TotalCount $vRes.MissingCount $vRes.CorruptCount $vRes.Error),
                        (Get-AIOString 'descargaiso.msg_common_error'),
                        [System.Windows.Forms.MessageBoxButtons]::OK,
                        [System.Windows.Forms.MessageBoxIcon]::Error
                    ) | Out-Null
                }
            } finally {
                & $setBusyState $false
            }
            return
        }

        [void](Update-AIODescargaCatalogItemCacheState -Item $item -CacheDir $script:DescargaISO_CacheDir)
        if (-not $item.IsDownloaded) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_not_downloaded'),
                (Get-AIOString 'descargaiso.msg_common_warn'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }
        if ([string]::IsNullOrWhiteSpace([string]$item.ExpectedHash)) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_verify_no_hash'),
                (Get-AIOString 'descargaiso.msg_common_warn'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }
        & $setBusyState $true
        try {
            $hRes = Test-AIOEsdFileHash -FilePath $item.LocalPath -Sha1 $item.Sha1 -Sha256 $item.Sha256 -ProgressCallback $progressSb -CancelCheck $cancelCheckSb
            if ($hRes.Cancelled) {
                & $setStatus (Get-AIOString 'descargaiso.status_cancelled') $uiOrange 0
                return
            }
            if ($hRes.Valid) {
                & $setStatus (Get-AIOString 'descargaiso.status_done' $item.FileName) $uiGreen 100
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'descargaiso.msg_verify_ok' $hRes.Algorithm $item.FileName $hRes.ActualHash),
                    (Get-AIOString 'descargaiso.msg_common_info'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Information
                ) | Out-Null
            } else {
                & $setStatus $hRes.Error $uiTomato 0
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'descargaiso.msg_verify_fail' $hRes.Algorithm $item.FileName $hRes.ExpectedHash $hRes.ActualHash),
                    (Get-AIOString 'descargaiso.msg_common_error'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Error
                ) | Out-Null
            }
        } finally {
            & $setBusyState $false
        }
    })

    $btnOpenFolder.Add_Click({
        if ($script:DescargaISO_Busy) { return }
        if (-not (Test-Path -LiteralPath $script:DescargaISO_CacheDir -PathType Container)) {
            New-Item -Path $script:DescargaISO_CacheDir -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
        }
        $item = & $getSelectedItem
        if ($null -ne $item) {
            if ($script:DescargaISO_SourceMode -eq 'UUP') {
                [void](Update-AIODescargaUupBuildState -BuildItem $item -CacheDir $script:DescargaISO_CacheDir)
                if ($item.IsDownloaded -and (Test-Path -LiteralPath ([string]$item.LocalDir) -PathType Container)) {
                    Start-Process -FilePath 'explorer.exe' -ArgumentList ("`"$($item.LocalDir)`"") | Out-Null
                    return
                }
                $uupDir = Join-Path -Path $script:DescargaISO_CacheDir -ChildPath 'UUP'
                if (Test-Path -LiteralPath $uupDir -PathType Container) {
                    Start-Process -FilePath 'explorer.exe' -ArgumentList ("`"$uupDir`"") | Out-Null
                    return
                }
            } else {
                [void](Update-AIODescargaCatalogItemCacheState -Item $item -CacheDir $script:DescargaISO_CacheDir)
                if ($item.IsDownloaded) {
                    Start-Process -FilePath 'explorer.exe' -ArgumentList ("/select,`"$($item.LocalPath)`"") | Out-Null
                    return
                }
            }
        }
        Start-Process -FilePath 'explorer.exe' -ArgumentList ("`"$($script:DescargaISO_CacheDir)`"") | Out-Null
    })

    $btnDelete.Add_Click({
        if ($script:DescargaISO_Busy) { return }
        $item = & $getSelectedItem
        if ($null -eq $item) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_select_item'),
                (Get-AIOString 'descargaiso.msg_common_warn'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }

        if ($script:DescargaISO_SourceMode -eq 'UUP') {
            [void](Update-AIODescargaUupBuildState -BuildItem $item -CacheDir $script:DescargaISO_CacheDir)
            if (-not $item.IsDownloaded -or [string]::IsNullOrWhiteSpace([string]$item.LocalDir)) {
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'descargaiso.msg_uup_not_downloaded'),
                    (Get-AIOString 'descargaiso.msg_common_warn'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Warning
                ) | Out-Null
                return
            }
            $uupRoot = ([System.IO.Path]::GetFullPath((Join-Path -Path $script:DescargaISO_CacheDir -ChildPath 'UUP'))).TrimEnd('\', '/') + '\'
            $targetFull = ([System.IO.Path]::GetFullPath([string]$item.LocalDir)).TrimEnd('\', '/')
            if (-not $targetFull.StartsWith($uupRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'descargaiso.err_invalid_dest_folder' $targetFull),
                    (Get-AIOString 'descargaiso.msg_common_error'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Error
                ) | Out-Null
                return
            }
            $dirLeaf = Split-Path -Path $targetFull -Leaf
            $ans = [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_uup_confirm_delete' $dirLeaf),
                (Get-AIOString 'descargaiso.msg_common_warn'),
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Question
            )
            if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }
            try {
                Remove-Item -LiteralPath $targetFull -Recurse -Force -ErrorAction Stop
                [void](Update-AIODescargaUupBuildState -BuildItem $item -CacheDir $script:DescargaISO_CacheDir)
                & $renderCatalogGrid
                & $setStatus (Get-AIOString 'descargaiso.msg_uup_deleted_ok' $dirLeaf) $uiCyan 0
            } catch {
                [System.Windows.Forms.MessageBox]::Show(
                    $_.Exception.Message,
                    (Get-AIOString 'descargaiso.msg_common_error'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Error
                ) | Out-Null
            }
            return
        }

        [void](Update-AIODescargaCatalogItemCacheState -Item $item -CacheDir $script:DescargaISO_CacheDir)
        if (-not $item.IsDownloaded) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_not_downloaded'),
                (Get-AIOString 'descargaiso.msg_common_warn'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }
        $ans = [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOString 'descargaiso.msg_confirm_delete' $item.FileName),
            (Get-AIOString 'descargaiso.msg_common_warn'),
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question
        )
        if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        try {
            Remove-Item -LiteralPath $item.LocalPath -Force -ErrorAction Stop
            [void](Update-AIODescargaCatalogItemCacheState -Item $item -CacheDir $script:DescargaISO_CacheDir)
            if ([string]::Equals([string]$item.LocalPath, $script:DescargaISO_CurrentEsdPath, [System.StringComparison]::OrdinalIgnoreCase)) {
                & $clearEditionsPanel
            }
            & $renderCatalogGrid
            & $setStatus (Get-AIOString 'descargaiso.msg_deleted_ok' $item.FileName) $uiCyan 0
        } catch {
            [System.Windows.Forms.MessageBox]::Show(
                $_.Exception.Message,
                (Get-AIOString 'descargaiso.msg_common_error'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error
            ) | Out-Null
        }
    })

    $btnCompose.Add_Click({
        if ($script:DescargaISO_Busy) { return }
        $item = & $getSelectedItem
        if ($null -eq $item) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_select_item'),
                (Get-AIOString 'descargaiso.msg_common_warn'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }

        $outFmt = if ($radOutFolder.Checked) { 'Folder' } else { 'ISO' }
        $instFmt = if ($radInstallEsd.Checked) { 'ESD' } else { 'WIM' }

        if ($script:DescargaISO_SourceMode -eq 'UUP') {
            if (-not [string]::Equals([string]$item.UpdateId, $script:DescargaISO_UupLangLoadedForId, [System.StringComparison]::OrdinalIgnoreCase) -or $clbEditions.Items.Count -eq 0) {
                if (-not (& $loadUupFromLocalManifest $item)) {
                    & $loadUupLanguagesAndEditions $item $false
                    return
                }
            }
            if ($cmbLang.SelectedIndex -lt 0 -or $cmbLang.SelectedIndex -ge $script:DescargaISO_UupLangs.Count) {
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'descargaiso.msg_uup_select_lang'),
                    (Get-AIOString 'descargaiso.msg_common_warn'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Warning
                ) | Out-Null
                return
            }
            $selEdIds = @()
            foreach ($ci in $clbEditions.CheckedIndices) {
                $pos = [int]$ci
                if ($pos -ge 0 -and $pos -lt $script:DescargaISO_UupEditions.Count) {
                    $selEdIds += [string]$script:DescargaISO_UupEditions[$pos].EditionId
                }
            }
            if ($selEdIds.Count -eq 0) {
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'descargaiso.msg_select_edition'),
                    (Get-AIOString 'descargaiso.msg_common_warn'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Warning
                ) | Out-Null
                return
            }
            $langCode = [string]$script:DescargaISO_UupLangs[$cmbLang.SelectedIndex].Code
            $defaultName = ("{0}_{1}_{2}_{3}" -f ($item.Version -replace '\s+', ''), $item.Build, $item.Architecture, $langCode) -replace '[^A-Za-z0-9._-]', '_'
        } else {
            $defaultName = [System.IO.Path]::GetFileNameWithoutExtension([string]$item.FileName)
        }

        $outTarget = ''
        if ($outFmt -eq 'ISO') {
            $dlg = if (Get-Command -Name 'Invoke-AIOIsolatedFileDialog' -ErrorAction SilentlyContinue) {
                Invoke-AIOIsolatedFileDialog -Mode 'SaveFile' -Title (Get-AIOString 'descargaiso.dlg_iso_title') -Filter (Get-AIOString 'descargaiso.dlg_iso_filter') -FileName "$defaultName.iso" -DefaultExt 'iso' -InitialDirectory $script:DescargaISO_CacheDir -Owner $form
            } else {
                $sd = New-Object System.Windows.Forms.SaveFileDialog
                try {
                    $sd.Title = Get-AIOString 'descargaiso.dlg_iso_title'
                    $sd.Filter = Get-AIOString 'descargaiso.dlg_iso_filter'
                    $sd.FileName = "$defaultName.iso"
                    $sd.DefaultExt = 'iso'
                    $sd.InitialDirectory = $script:DescargaISO_CacheDir
                    $r = $sd.ShowDialog($form)
                    [pscustomobject]@{ Accepted = ($r -eq [System.Windows.Forms.DialogResult]::OK); Path = [string]$sd.FileName }
                } finally { $sd.Dispose() }
            }
            if (-not $dlg.Accepted -or [string]::IsNullOrWhiteSpace($dlg.Path)) { return }
            $outTarget = $dlg.Path
        } else {
            $dlg = if (Get-Command -Name 'Invoke-AIOIsolatedFileDialog' -ErrorAction SilentlyContinue) {
                Invoke-AIOIsolatedFileDialog -Mode 'Folder' -Description (Get-AIOString 'descargaiso.dlg_folder_desc') -InitialDirectory $script:DescargaISO_CacheDir -Owner $form
            } else {
                $fb = New-Object System.Windows.Forms.FolderBrowserDialog
                try {
                    $fb.Description = Get-AIOString 'descargaiso.dlg_folder_desc'
                    $fb.SelectedPath = $script:DescargaISO_CacheDir
                    $r = $fb.ShowDialog($form)
                    [pscustomobject]@{ Accepted = ($r -eq [System.Windows.Forms.DialogResult]::OK); Path = [string]$fb.SelectedPath }
                } finally { $fb.Dispose() }
            }
            if (-not $dlg.Accepted -or [string]::IsNullOrWhiteSpace($dlg.Path)) { return }
            $outTarget = $dlg.Path
            if ((Test-Path -LiteralPath $outTarget -PathType Container) -and @(Get-ChildItem -LiteralPath $outTarget -Force -ErrorAction SilentlyContinue).Count -gt 0) {
                $owAns = [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'descargaiso.msg_confirm_overwrite_folder' $outTarget),
                    (Get-AIOString 'descargaiso.msg_common_warn'),
                    [System.Windows.Forms.MessageBoxButtons]::YesNo,
                    [System.Windows.Forms.MessageBoxIcon]::Warning
                )
                if ($owAns -ne [System.Windows.Forms.DialogResult]::Yes) { return }
            }
        }

        & $setBusyState $true
        try {
            if ($script:DescargaISO_SourceMode -eq 'UUP') {
                [void](Update-AIODescargaUupBuildState -BuildItem $item -CacheDir $script:DescargaISO_CacheDir)
                $composeUupDir = if ($null -ne $item.PSObject.Properties['LocalDir']) { [string]$item.LocalDir } else { '' }
                $isOfflineReady = Test-AIODescargaUupLocalComplete -LocalDir $composeUupDir -UpdateId ([string]$item.UpdateId) -Language $langCode -Editions $selEdIds
                if (-not $isOfflineReady) {
                    $uupCatCache = Get-AIODescargaUupCatalogCacheDir -CacheDir $script:DescargaISO_CacheDir
                    $dlArgs = @{
                        UpdateId         = [string]$item.UpdateId
                        Language         = $langCode
                        Editions         = $selEdIds
                        Title            = [string]$item.Title
                        Build            = [string]$item.Build
                        Version          = [string]$item.Version
                        Architecture     = [string]$item.Architecture
                        Channel          = [string]$item.Channel
                        CacheDir         = $uupCatCache
                        ProgressCallback = $progressSb
                        CancelCheck      = $cancelCheckSb
                    }
                    if (-not [string]::IsNullOrWhiteSpace($composeUupDir)) {
                        $dlArgs['DestinationDir'] = $composeUupDir
                    }
                    $dlRes = Invoke-AIOUupDownload @dlArgs
                    if ($dlRes.Cancelled) {
                        & $setStatus (Get-AIOString 'descargaiso.status_cancelled') $uiOrange 0
                        return
                    }
                    if (-not $dlRes.Success) {
                        & $setStatus ([string]$dlRes.Error) $uiTomato 0
                        [System.Windows.Forms.MessageBox]::Show(
                            (Get-AIOString 'descargaiso.msg_download_err' $dlRes.Error),
                            (Get-AIOString 'descargaiso.msg_common_error'),
                            [System.Windows.Forms.MessageBoxButtons]::OK,
                            [System.Windows.Forms.MessageBoxIcon]::Error
                        ) | Out-Null
                        return
                    }
                    $composeUupDir = [string]$dlRes.BuildDir
                    & $renderCatalogGrid
                } else {
                    Write-AIODescargaLog -LogLevel INFO -Message "UUP build already complete on disk; skipping download/API calls: $composeUupDir"
                    & $setStatus (Get-AIOString 'descargaiso.status_cache_reused') $uiCyan 10
                }
                $volLabel = Get-AIODescargaCleanVolumeLabel -SourceFileName $defaultName
                $cRes = Invoke-AIOUupComposeImage -UupDir $composeUupDir -SelectedEditions $selEdIds -OutputPath $outTarget -OutputFormat $outFmt -InstallFormat $instFmt -VolumeLabel $volLabel -Build ([string]$item.Build) -Version ([string]$item.Version) -Title ([string]$item.Title) -Language $langCode -IntegrateUpdates:($chkIntegrateUpdates.Checked) -IntegrateNetFx3:($chkNetFx3.Checked) -SxsSourcePath ($txtSxs.Text.Trim()) -OpenOutputWhenDone:($chkOpenOutput.Checked) -ProgressCallback $progressSb -CancelCheck $cancelCheckSb
                if ($cRes.Cancelled) {
                    & $setStatus (Get-AIOString 'descargaiso.status_cancelled') $uiOrange 0
                    return
                }
                if (-not $cRes.Success) {
                    & $setStatus ([string]$cRes.Error) $uiTomato 0
                    [System.Windows.Forms.MessageBox]::Show(
                        (Get-AIOString 'descargaiso.msg_compose_err' $cRes.Error),
                        (Get-AIOString 'descargaiso.msg_common_error'),
                        [System.Windows.Forms.MessageBoxButtons]::OK,
                        [System.Windows.Forms.MessageBoxIcon]::Error
                    ) | Out-Null
                    return
                }
                $doneBody = if ($cRes.NetFx3Skipped) {
                    Get-AIOString 'descargaiso.msg_uup_compose_done_netfx3_warn' $cRes.OutputPath $cRes.UpdatesApplied
                } else {
                    Get-AIOString 'descargaiso.msg_uup_compose_done' $cRes.OutputPath $cRes.UpdatesApplied
                }
                & $setStatus (Get-AIOString 'descargaiso.status_done' $cRes.OutputPath) $uiGreen 100
                [System.Windows.Forms.MessageBox]::Show(
                    $doneBody,
                    (Get-AIOString 'descargaiso.msg_common_info'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Information
                ) | Out-Null
                return
            }

            $dlRes = Invoke-AIOEsdDownload -CatalogItem $item -DestinationDir $script:DescargaISO_CacheDir -ProgressCallback $progressSb -CancelCheck $cancelCheckSb
            if ($dlRes.Cancelled) {
                & $setStatus (Get-AIOString 'descargaiso.status_cancelled') $uiOrange 0
                return
            }
            if (-not $dlRes.Success) {
                & $setStatus $dlRes.Error $uiTomato 0
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'descargaiso.msg_download_err' $dlRes.Error),
                    (Get-AIOString 'descargaiso.msg_common_error'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Error
                ) | Out-Null
                return
            }
            & $renderCatalogGrid

            if (-not [string]::Equals($dlRes.FilePath, $script:DescargaISO_CurrentEsdPath, [System.StringComparison]::OrdinalIgnoreCase) -or $clbEditions.Items.Count -eq 0) {
                & $loadEsdEditionsForFile $dlRes.FilePath
            }

            $selectedIndexes = @()
            foreach ($checkedIdx in $clbEditions.CheckedIndices) {
                $pos = [int]$checkedIdx
                if ($pos -ge 0 -and $pos -lt $script:DescargaISO_EsdEditions.Count) {
                    $selectedIndexes += [int]$script:DescargaISO_EsdEditions[$pos].Index
                }
            }
            if ($selectedIndexes.Count -eq 0) {
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'descargaiso.msg_select_edition'),
                    (Get-AIOString 'descargaiso.msg_common_warn'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Warning
                ) | Out-Null
                return
            }

            $volLabel = Get-AIODescargaCleanVolumeLabel -SourceFileName ("{0}_{1}_{2}" -f ($item.Version -replace '\s+', ''), $item.Architecture, $item.LanguageCode)
            $cRes = Invoke-AIOEsdComposeImage -EsdPath $dlRes.FilePath -EditionIndexes $selectedIndexes -OutputPath $outTarget -OutputFormat $outFmt -InstallFormat $instFmt -VolumeLabel $volLabel -Language ([string]$item.LanguageCode) -IntegrateNetFx3:($chkNetFx3.Checked) -SxsSourcePath ($txtSxs.Text.Trim()) -OpenOutputWhenDone:($chkOpenOutput.Checked) -ProgressCallback $progressSb -CancelCheck $cancelCheckSb
            if ($cRes.Cancelled) {
                & $setStatus (Get-AIOString 'descargaiso.status_cancelled') $uiOrange 0
                return
            }
            if (-not $cRes.Success) {
                & $setStatus $cRes.Error $uiTomato 0
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'descargaiso.msg_compose_err' $cRes.Error),
                    (Get-AIOString 'descargaiso.msg_common_error'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Error
                ) | Out-Null
                return
            }
            $doneBody = if ($cRes.NetFx3Skipped) {
                Get-AIOString 'descargaiso.msg_compose_done_netfx3_warn' $cRes.OutputPath
            } else {
                Get-AIOString 'descargaiso.msg_compose_done' $cRes.OutputPath
            }
            & $setStatus (Get-AIOString 'descargaiso.status_done' $cRes.OutputPath) $uiGreen 100
            [System.Windows.Forms.MessageBox]::Show(
                $doneBody,
                (Get-AIOString 'descargaiso.msg_common_info'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Information
            ) | Out-Null
        } finally {
            & $setBusyState $false
        }
    })

    $btnCancel.Add_Click({
        if (-not $script:DescargaISO_Busy) { return }
        $script:DescargaISO_CancelRequested = $true
        & $setBtnState $btnCancel $false
        & $setStatus (Get-AIOString 'descargaiso.status_cancelling') $uiOrange
    })

    $form.Add_FormClosing({
        param($sender, $e)
        if ($script:DescargaISO_Busy) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'descargaiso.msg_busy_close'),
                (Get-AIOString 'descargaiso.msg_common_warn'),
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            $e.Cancel = $true
        }
    })

    # --- Tooltips centralizados ---
    $toolTip = if (Get-Command -Name 'New-AIOToolTip' -ErrorAction SilentlyContinue) {
        New-AIOToolTip
    } else {
        New-Object System.Windows.Forms.ToolTip
    }
    $toolTip.SetToolTip($radModeUup, (Get-AIOString 'tips.descargaiso.radModeUup'))
    $toolTip.SetToolTip($radModeEsd, (Get-AIOString 'tips.descargaiso.radModeEsd'))
    $toolTip.SetToolTip($cmbVersion, (Get-AIOString 'tips.descargaiso.cmbVersion'))
    $toolTip.SetToolTip($cmbArch, (Get-AIOString 'tips.descargaiso.cmbArch'))
    $toolTip.SetToolTip($cmbLang, (Get-AIOString 'tips.descargaiso.cmbLang'))
    $toolTip.SetToolTip($btnReload, (Get-AIOString 'tips.descargaiso.btnReload'))
    $toolTip.SetToolTip($dgvCatalog, (Get-AIOString 'tips.descargaiso.dgvCatalog'))
    $toolTip.SetToolTip($btnDownloadInspect, (Get-AIOString $(if ($effectiveStartMode -eq 'UUP') { 'tips.descargaiso.btnDownloadUpdates' } else { 'tips.descargaiso.btnDownloadInspect' })))
    $toolTip.SetToolTip($btnDownloadLangPacks, (Get-AIOString 'tips.descargaiso.btnDownloadLangPacks'))
    $toolTip.SetToolTip($btnInspect, (Get-AIOString 'tips.descargaiso.btnInspect'))
    $toolTip.SetToolTip($btnVerify, (Get-AIOString 'tips.descargaiso.btnVerify'))
    $toolTip.SetToolTip($btnOpenFolder, (Get-AIOString 'tips.descargaiso.btnOpenFolder'))
    $toolTip.SetToolTip($btnDelete, (Get-AIOString 'tips.descargaiso.btnDelete'))
    $toolTip.SetToolTip($btnCacheDir, (Get-AIOString 'tips.descargaiso.btnCacheDir'))
    $toolTip.SetToolTip($clbEditions, (Get-AIOString 'tips.descargaiso.clbEditions'))
    $toolTip.SetToolTip($btnSelectAll, (Get-AIOString 'tips.descargaiso.btnSelectAll'))
    $toolTip.SetToolTip($btnSelectNone, (Get-AIOString 'tips.descargaiso.btnSelectNone'))
    $toolTip.SetToolTip($radOutIso, (Get-AIOString 'tips.descargaiso.radOutIso'))
    $toolTip.SetToolTip($radOutFolder, (Get-AIOString 'tips.descargaiso.radOutFolder'))
    $toolTip.SetToolTip($radInstallWim, (Get-AIOString 'tips.descargaiso.radInstallWim'))
    $toolTip.SetToolTip($radInstallEsd, (Get-AIOString 'tips.descargaiso.radInstallEsd'))
    $toolTip.SetToolTip($chkIntegrateUpdates, (Get-AIOString 'tips.descargaiso.chkIntegrateUpdates'))
    $toolTip.SetToolTip($chkNetFx3, (Get-AIOString 'tips.descargaiso.chkNetFx3'))
    $toolTip.SetToolTip($txtSxs, (Get-AIOString 'tips.descargaiso.txtSxs'))
    $toolTip.SetToolTip($btnBrowseSxs, (Get-AIOString 'tips.descargaiso.btnBrowseSxs'))
    $toolTip.SetToolTip($chkOpenOutput, (Get-AIOString 'tips.descargaiso.chkOpenOutput'))
    $toolTip.SetToolTip($btnCompose, (Get-AIOString 'tips.descargaiso.btnCompose'))
    $toolTip.SetToolTip($btnCancel, (Get-AIOString 'tips.descargaiso.btnCancel'))
    if (Get-Command -Name 'Initialize-AIOFormToolTips' -ErrorAction SilentlyContinue) {
        Initialize-AIOFormToolTips -Form $form -ToolTip $toolTip
    }

    # Inicializar columnas y estilo visual del modo por defecto
    & $setSourceMode $effectiveStartMode $false

    $disposeAction = {
        if ($null -ne $marqueeTimer) {
            try { $marqueeTimer.Stop(); $marqueeTimer.Dispose() } catch {}
        }
        if ($null -ne $toolTip) { try { $toolTip.Dispose() } catch {} }
        foreach ($f in $ownedFonts) {
            if ($null -ne $f) { try { $f.Dispose() } catch {} }
        }
        if ($null -ne $form) { try { $form.Dispose() } catch {} }
        $script:DescargaISO_Busy = $false
        $script:DescargaISO_CancelRequested = $false
    }

    $uiObj = [pscustomobject]@{
        Form            = $form
        Grid            = $dgvCatalog
        EditionsList    = $clbEditions
        StatusLabel     = $lblStatus
        ComposeButton   = $btnCompose
        DownloadLangPacksButton = $btnDownloadLangPacks
        IntegrateUpdatesCheckBox = $chkIntegrateUpdates
        LoadCatalog     = $loadCatalogAction
        SetBusyState    = $setBusyState
        SetStatus       = $setStatus
        SetSourceMode   = $setSourceMode
        SetCatalogItems = {
            param([string]$Mode, [object[]]$Items)
            if ($Mode -eq 'UUP') {
                $script:DescargaISO_UupCatalog = @($Items)
            } else {
                $script:DescargaISO_EsdCatalog = @($Items)
            }
            & $setSourceMode $Mode $false
        }
        Dispose         = $disposeAction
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

function Select-AIODescargaUupLanguagesDialog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Languages,
        [string[]]$PreselectedCodes = @(),
        [string]$BuildLabel = '',
        [System.Windows.Forms.IWin32Window]$Owner = $null
    )

    if (-not $Languages -or $Languages.Count -eq 0) { return @() }

    $uiBg = [System.Drawing.Color]::FromArgb(30, 30, 30)
    $uiInputBg = [System.Drawing.Color]::FromArgb(35, 35, 39)
    $uiBtnDark = [System.Drawing.Color]::FromArgb(58, 58, 64)
    $uiBtnBorder = [System.Drawing.Color]::FromArgb(85, 85, 94)
    $uiBlueBtn = [System.Drawing.Color]::FromArgb(40, 100, 200)
    $uiText = [System.Drawing.Color]::FromArgb(230, 230, 230)
    $uiMuted = [System.Drawing.Color]::FromArgb(164, 164, 174)
    $uiCyan = [System.Drawing.Color]::FromArgb(79, 193, 255)
    $uiGreen = [System.Drawing.Color]::FromArgb(78, 201, 120)
    $uiOrange = [System.Drawing.Color]::FromArgb(229, 160, 68)

    $fontRegular = New-Object System.Drawing.Font('Segoe UI', 9)
    $fontBold = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $dlg = New-Object System.Windows.Forms.Form

    try {
        $dlg.Text = Get-AIOString 'descargaiso.dlg_langpacks_title'
        $dlg.ClientSize = New-Object System.Drawing.Size(470, 466)
        $dlg.StartPosition = if ($null -ne $Owner) { [System.Windows.Forms.FormStartPosition]::CenterParent } else { [System.Windows.Forms.FormStartPosition]::CenterScreen }
        $dlg.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
        $dlg.MaximizeBox = $false
        $dlg.MinimizeBox = $false
        $dlg.ShowInTaskbar = $false
        $dlg.KeyPreview = $true
        $dlg.BackColor = $uiBg
        $dlg.ForeColor = $uiText
        $dlg.Font = $fontRegular

        $lblDesc = New-Object System.Windows.Forms.Label
        $lblDesc.Text = (Get-AIOString 'descargaiso.dlg_langpacks_desc' $BuildLabel)
        $lblDesc.Location = New-Object System.Drawing.Point(14, 12)
        $lblDesc.Size = New-Object System.Drawing.Size(442, 34)
        $lblDesc.ForeColor = $uiCyan
        $dlg.Controls.Add($lblDesc)

        $lblSearch = New-Object System.Windows.Forms.Label
        $lblSearch.Text = Get-AIOString 'descargaiso.dlg_langpacks_search'
        $lblSearch.Location = New-Object System.Drawing.Point(14, 54)
        $lblSearch.Size = New-Object System.Drawing.Size(68, 22)
        $lblSearch.ForeColor = $uiText
        $dlg.Controls.Add($lblSearch)

        $txtSearch = New-Object System.Windows.Forms.TextBox
        $txtSearch.Location = New-Object System.Drawing.Point(84, 51)
        $txtSearch.Size = New-Object System.Drawing.Size(372, 23)
        $txtSearch.BackColor = $uiInputBg
        $txtSearch.ForeColor = $uiText
        $txtSearch.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
        $dlg.Controls.Add($txtSearch)

        $clb = New-Object System.Windows.Forms.CheckedListBox
        $clb.Location = New-Object System.Drawing.Point(14, 82)
        $clb.Size = New-Object System.Drawing.Size(442, 294)
        $clb.CheckOnClick = $true
        $clb.IntegralHeight = $false
        $clb.BackColor = $uiInputBg
        $clb.ForeColor = $uiText
        $clb.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
        $dlg.Controls.Add($clb)

        $lblCount = New-Object System.Windows.Forms.Label
        $lblCount.Location = New-Object System.Drawing.Point(186, 384)
        $lblCount.Size = New-Object System.Drawing.Size(270, 22)
        $lblCount.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
        $dlg.Controls.Add($lblCount)

        $btnAll = New-Object System.Windows.Forms.Button
        $btnAll.Text = Get-AIOString 'descargaiso.btn_select_all'
        $btnAll.Location = New-Object System.Drawing.Point(14, 382)
        $btnAll.Size = New-Object System.Drawing.Size(76, 26)
        $btnAll.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $btnAll.UseVisualStyleBackColor = $false
        $btnAll.BackColor = $uiBtnDark
        $btnAll.ForeColor = $uiText
        $btnAll.FlatAppearance.BorderColor = $uiBtnBorder
        $dlg.Controls.Add($btnAll)

        $btnNone = New-Object System.Windows.Forms.Button
        $btnNone.Text = Get-AIOString 'descargaiso.btn_select_none'
        $btnNone.Location = New-Object System.Drawing.Point(98, 382)
        $btnNone.Size = New-Object System.Drawing.Size(76, 26)
        $btnNone.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $btnNone.UseVisualStyleBackColor = $false
        $btnNone.BackColor = $uiBtnDark
        $btnNone.ForeColor = $uiText
        $btnNone.FlatAppearance.BorderColor = $uiBtnBorder
        $dlg.Controls.Add($btnNone)

        $btnCancelDlg = New-Object System.Windows.Forms.Button
        $btnCancelDlg.Text = Get-AIOString 'descargaiso.btn_cancel'
        $btnCancelDlg.Location = New-Object System.Drawing.Point(224, 420)
        $btnCancelDlg.Size = New-Object System.Drawing.Size(108, 32)
        $btnCancelDlg.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $btnCancelDlg.UseVisualStyleBackColor = $false
        $btnCancelDlg.BackColor = $uiBtnDark
        $btnCancelDlg.ForeColor = $uiText
        $btnCancelDlg.FlatAppearance.BorderColor = $uiBtnBorder
        $btnCancelDlg.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
        $dlg.Controls.Add($btnCancelDlg)

        $btnOkDlg = New-Object System.Windows.Forms.Button
        $btnOkDlg.Text = Get-AIOString 'descargaiso.dlg_langpacks_download'
        $btnOkDlg.Location = New-Object System.Drawing.Point(340, 420)
        $btnOkDlg.Size = New-Object System.Drawing.Size(116, 32)
        $btnOkDlg.Font = $fontBold
        $btnOkDlg.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $btnOkDlg.UseVisualStyleBackColor = $false
        $btnOkDlg.BackColor = $uiBlueBtn
        $btnOkDlg.ForeColor = [System.Drawing.Color]::White
        $btnOkDlg.FlatAppearance.BorderSize = 0
        $dlg.Controls.Add($btnOkDlg)

        $dlg.CancelButton = $btnCancelDlg

        # Normalize entries once
        $allEntries = New-Object 'System.Collections.Generic.List[object]'
        $seenEntries = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($lg in $Languages) {
            if ($null -eq $lg) { continue }
            $code = ([string]$lg.Code).Trim().ToLowerInvariant()
            if ([string]::IsNullOrWhiteSpace($code) -or -not $seenEntries.Add($code)) { continue }
            $lbl = if ($null -ne $lg.PSObject.Properties['Label'] -and -not [string]::IsNullOrWhiteSpace([string]$lg.Label)) {
                [string]$lg.Label
            } elseif ($null -ne $lg.PSObject.Properties['Name'] -and -not [string]::IsNullOrWhiteSpace([string]$lg.Name)) {
                "$code - $($lg.Name)"
            } else {
                $code
            }
            [void]$allEntries.Add([pscustomobject]@{ Code = $code; Label = $lbl })
        }

        $checkedCodes = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($pc in $PreselectedCodes) {
            if (-not [string]::IsNullOrWhiteSpace($pc)) {
                [void]$checkedCodes.Add($pc.Trim().ToLowerInvariant())
            }
        }

        $state = @{
            VisibleCodes = @()
            Suppress     = $false
        }

        $updateCount = {
            $lblCount.Text = (Get-AIOString 'descargaiso.dlg_langpacks_count' $allEntries.Count $checkedCodes.Count)
            $lblCount.ForeColor = if ($checkedCodes.Count -gt 0) { $uiGreen } else { $uiOrange }
        }

        $renderList = {
            $q = $txtSearch.Text.Trim()
            $state.Suppress = $true
            $clb.BeginUpdate()
            try {
                $clb.Items.Clear()
                $vis = New-Object 'System.Collections.Generic.List[string]'
                foreach ($ent in $allEntries) {
                    if ([string]::IsNullOrEmpty($q) -or
                        $ent.Code.IndexOf($q, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                        $ent.Label.IndexOf($q, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                        [void]$vis.Add($ent.Code)
                        [void]$clb.Items.Add($ent.Label, $checkedCodes.Contains($ent.Code))
                    }
                }
                $state.VisibleCodes = $vis.ToArray()
            } finally {
                $clb.EndUpdate()
                $state.Suppress = $false
            }
            & $updateCount
        }

        $clb.Add_ItemCheck({
            param($sender, $e)
            if ($state.Suppress) { return }
            $idx = [int]$e.Index
            if ($idx -ge 0 -and $idx -lt $state.VisibleCodes.Count) {
                $code = [string]$state.VisibleCodes[$idx]
                if ($e.NewValue -eq [System.Windows.Forms.CheckState]::Checked) {
                    [void]$checkedCodes.Add($code)
                } else {
                    [void]$checkedCodes.Remove($code)
                }
                & $updateCount
            }
        })

        $txtSearch.Add_TextChanged({ & $renderList })

        $btnAll.Add_Click({
            $state.Suppress = $true
            try {
                for ($i = 0; $i -lt $clb.Items.Count; $i++) {
                    $clb.SetItemChecked($i, $true)
                    if ($i -lt $state.VisibleCodes.Count) {
                        [void]$checkedCodes.Add([string]$state.VisibleCodes[$i])
                    }
                }
            } finally {
                $state.Suppress = $false
            }
            & $updateCount
        })

        $btnNone.Add_Click({
            $state.Suppress = $true
            try {
                for ($i = 0; $i -lt $clb.Items.Count; $i++) {
                    $clb.SetItemChecked($i, $false)
                    if ($i -lt $state.VisibleCodes.Count) {
                        [void]$checkedCodes.Remove([string]$state.VisibleCodes[$i])
                    }
                }
            } finally {
                $state.Suppress = $false
            }
            & $updateCount
        })

        $btnOkDlg.Add_Click({
            if ($checkedCodes.Count -eq 0) {
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'descargaiso.msg_langpacks_select_one'),
                    (Get-AIOString 'descargaiso.msg_common_warn'),
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Warning
                ) | Out-Null
                return
            }
            $dlg.DialogResult = [System.Windows.Forms.DialogResult]::OK
            $dlg.Close()
        })

        & $renderList

        $dr = if ($null -ne $Owner) { $dlg.ShowDialog($Owner) } else { $dlg.ShowDialog() }
        if ($dr -ne [System.Windows.Forms.DialogResult]::OK) {
            return @()
        }
        return @($checkedCodes | Sort-Object)
    } finally {
        if ($null -ne $fontRegular) { try { $fontRegular.Dispose() } catch {} }
        if ($null -ne $fontBold) { try { $fontBold.Dispose() } catch {} }
        if ($null -ne $dlg) { try { $dlg.Dispose() } catch {} }
    }
}

function Show-DescargaISO-GUI {
    [CmdletBinding()]
    param()

    $isWindowsPlatform = ($PSVersionTable.PSEdition -eq 'Desktop') -or
                         ($null -ne (Get-Variable -Name 'IsWindows' -ErrorAction SilentlyContinue) -and $IsWindows)
    if (-not $isWindowsPlatform) {
        Write-AIODescargaLog -LogLevel ERROR -Message 'Show-DescargaISO-GUI is only supported on Windows.'
        return
    }

    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        Add-Type -AssemblyName System.Drawing -ErrorAction Stop
    } catch {
        Write-AIODescargaLog -LogLevel ERROR -Message "Failed loading WinForms assemblies: $($_.Exception.Message)"
        return
    }

    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator
    )
    if (-not $isAdmin) {
        [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOString 'descargaiso.msg_admin_required'),
            (Get-AIOString 'descargaiso.msg_common_warn'),
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        ) | Out-Null
        return
    }

    try {
        try {
            [void](Invoke-AIODescargaIsoExpiredCacheCleanup -CacheDir (Get-AIODescargaIsoCacheDir) -MaxAgeHours 48)
        } catch {
            Write-AIODescargaLog -LogLevel WARN -Message "Expired UUP/ESD cache cleanup failed: $($_.Exception.Message)"
        }
        New-DescargaISOForm -InitialMode 'UUP' -OnReady {
            param($ui)
            $ui.Form.Add_Shown({
                & $ui.LoadCatalog $false
            })
            [void]$ui.Form.ShowDialog()
        }
    } catch {
        Write-AIODescargaLog -LogLevel ERROR -Message "Unexpected error in Show-DescargaISO-GUI: $($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show(
            $_.Exception.Message,
            (Get-AIOString 'descargaiso.msg_common_error'),
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
}
