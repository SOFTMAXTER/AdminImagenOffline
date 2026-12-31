# =================================================================
# Modulo-DismMonitor.ps1 - Monitor DISM en vivo no intrusivo
# Copyright (C) 2026 SOFTMAXTER.
# Distribuido bajo la licencia del proyecto (ver LICENSE).
# Compatible con Windows PowerShell 5.1 (C# 5) y PowerShell 7+.
# =================================================================

$script:AIODismMonFallbackStrings = @{
    'core.dism_mon_phase_init'      = 'Iniciando sesion DISM'
    'core.dism_mon_phase_mount'     = 'Montando imagen'
    'core.dism_mon_phase_scan'      = 'Escaneando cambios'
    'core.dism_mon_phase_write'     = 'Escribiendo WIM'
    'core.dism_mon_phase_unmount'   = 'Desmontando imagen'
    'core.dism_mon_phase_verify'    = 'Verificando integridad'
    'core.dism_mon_phase_servicing' = 'Aplicando servicio'
    'core.dism_mon_phase_working'   = 'Procesando'
    'core.dism_mon_status_line'     = '[{0}] {1} | L:{2} E:{3} ({4}) | CPU:{5}%{6}{7}'
    'core.dism_mon_wim_seg'         = ' | WIM:{0}'
    'core.dism_mon_warn_seg'        = ' | ! {0} aviso(s)'
    'core.dism_mon_lock_seg'        = ' | ! Archivo bloqueado'
    'core.dism_mon_title_silent'    = 'DISM [{0}] {1} | {2} | CPU {3}%{4}'
    'core.dism_mon_title_percent'   = 'DISM {0}% [{1}] {2} | {3} | CPU {4}%{5}'
}

$script:AIODismMonVerbs = @(
    '/Commit-Image',
    '/Unmount-Wim',
    '/Unmount-Image',
    '/Capture-Image',
    '/Mount-Wim',
    '/Mount-Image',
    '/Export-Image',
    '/Apply-Image',
    '/Delete-Image',
    '/Remount-Image',
    '/Cleanup-Image',
    '/Enable-Feature',
    '/Add-Driver',
    '/Split-Image'
)

$script:AIODismMonWimFallbackVerbs = @(
    '/Commit-Image',
    '/Unmount-Wim',
    '/Unmount-Image'
)

function Get-AIODismMonString {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Key,

        [Parameter(Mandatory = $false)]
        [object[]]$FormatArgs = @()
    )

    $text = $null
    $usedI18n = $false

    if (Get-Command -Name Get-AIOString -ErrorAction SilentlyContinue) {
        try {
            $candidate = if ($FormatArgs -and $FormatArgs.Count -gt 0) {
                Get-AIOString $Key @FormatArgs
            } else {
                Get-AIOString $Key
            }
            if (-not [string]::IsNullOrEmpty($candidate) -and
                $candidate -ne $Key -and
                $candidate -ne ("[$Key]") -and
                -not $candidate.StartsWith("[$Key] ", [StringComparison]::Ordinal)) {
                $text = [string]$candidate
                $usedI18n = $true
            }
        } catch {
            $text = $null
        }
    }

    if (-not $usedI18n) {
        $template = if ($script:AIODismMonFallbackStrings.ContainsKey($Key)) {
            [string]$script:AIODismMonFallbackStrings[$Key]
        } else {
            $Key
        }
        if ($FormatArgs -and $FormatArgs.Count -gt 0) {
            try {
                $text = [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, $template, [object[]]$FormatArgs)
            } catch {
                $text = $template
            }
        } else {
            $text = $template
        }
    }

    return $text
}

function Write-AIODismMonLog {
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('INFO', 'ACTION', 'WARN', 'ERROR')]
        [string]$Level,

        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    try {
        if (Get-Command -Name Write-Log -ErrorAction SilentlyContinue) {
            Write-Log -LogLevel $Level -Message $Message
        }
    } catch {
    }
}

function Format-AIODismBytes {
    param(
        [Parameter(Mandatory = $false)]
        [long]$Bytes = 0L
    )

    $val = [double][Math]::Max(0L, $Bytes)
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    if ($val -ge 1073741824.0) {
        return [string]::Format($inv, '{0:0.00} GB', ($val / 1073741824.0))
    }
    if ($val -ge 1048576.0) {
        return [string]::Format($inv, '{0:0.0} MB', ($val / 1048576.0))
    }
    if ($val -ge 1024.0) {
        return [string]::Format($inv, '{0:0.0} KB', ($val / 1024.0))
    }
    return [string]::Format($inv, '{0:0} B', $val)
}

function Format-AIODismSpeed {
    param(
        [Parameter(Mandatory = $false)]
        [double]$BytesPerSec = 0.0
    )

    $val = $BytesPerSec
    if ([double]::IsNaN($val) -or [double]::IsInfinity($val) -or $val -le 0.0) {
        return '0.0 MB/s'
    }
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    if ($val -ge 1073741824.0) {
        return [string]::Format($inv, '{0:0.00} GB/s', ($val / 1073741824.0))
    }
    if ($val -ge 1048576.0) {
        return [string]::Format($inv, '{0:0.0} MB/s', ($val / 1048576.0))
    }
    if ($val -ge 1024.0) {
        return [string]::Format($inv, '{0:0.0} KB/s', ($val / 1024.0))
    }
    return [string]::Format($inv, '{0:0} B/s', $val)
}

function Remove-AIODismMonQuotes {
    param(
        [Parameter(Mandatory = $false)]
        [string]$Value = ''
    )

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return ''
    }
    $trimmed = $Value.Trim()
    if ($trimmed.Length -ge 2 -and $trimmed.StartsWith('"') -and $trimmed.EndsWith('"')) {
        return $trimmed.Substring(1, $trimmed.Length - 2).Trim()
    }
    return $trimmed
}

function Initialize-AIODismMonitorNative {
    if ($null -ne ([System.Management.Automation.PSTypeName]'AIODismMonitorNative').Type) {
        return $true
    }

    $source = @'
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;

public sealed class AIODismProcessMetricSample
{
    public int Pid { get; set; }
    public ulong ReadTransferCount { get; set; }
    public ulong WriteTransferCount { get; set; }
    public ulong CpuTicks { get; set; }
    public bool HasIo { get; set; }
    public bool HasTimes { get; set; }
}

public sealed class AIODismConsoleProgressSnapshot
{
    public bool Available { get; set; }
    public int CursorX { get; set; }
    public int CursorY { get; set; }
    public int BufferWidth { get; set; }
    public int BufferHeight { get; set; }
    public int WindowTop { get; set; }
    public int WindowBottom { get; set; }
    public bool HasPercent { get; set; }
    public string PercentText { get; set; }
    public int PercentRow { get; set; }
    public int PercentEndCol { get; set; }
    public bool CurrentLineEmpty { get; set; }
    public bool NextLineEmpty { get; set; }
    public bool HasTrailingChars { get; set; }
    public string ConsolePhaseHint { get; set; }
}

public static class AIODismMonitorNative
{
    private const uint TH32CS_SNAPPROCESS = 0x00000002u;
    private const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x00001000u;
    private const int STD_OUTPUT_HANDLE = -11;
    private static readonly IntPtr INVALID_HANDLE_VALUE = new IntPtr(-1);
    private static readonly Regex ProgressBarRegex = new Regex(
        "\\[\\s*[=\\s]*([0-9]{1,3}(?:\\.[0-9]+)?)%\\s*[=\\s]*\\]",
        RegexOptions.Compiled | RegexOptions.CultureInvariant);
    private static readonly Regex MonitorLineRegex = new Regex(
        "^\\s*\\[\\d{2}:\\d{2}:\\d{2}\\]",
        RegexOptions.Compiled | RegexOptions.CultureInvariant);
    private static readonly Regex ConsoleUnmountRegex = new Regex(
        "\\b(?:unmounting\\s+image|desmontando\\s+(?:la\\s+)?imagen)\\b",
        RegexOptions.Compiled | RegexOptions.CultureInvariant | RegexOptions.IgnoreCase);
    private static readonly Regex ConsoleMountRegex = new Regex(
        "\\b(?:mounting\\s+image|montando\\s+(?:la\\s+)?imagen)\\b",
        RegexOptions.Compiled | RegexOptions.CultureInvariant | RegexOptions.IgnoreCase);
    private static readonly Regex ConsoleWriteRegex = new Regex(
        "\\b(?:saving\\s+image|guardando\\s+(?:la\\s+)?imagen|exporting\\s+image|exportando\\s+(?:la\\s+)?imagen|applying\\s+image|aplicando\\s+(?:la\\s+)?imagen|splitting\\s+image|dividiendo\\s+(?:la\\s+)?imagen)\\b",
        RegexOptions.Compiled | RegexOptions.CultureInvariant | RegexOptions.IgnoreCase);
    private static readonly Regex ConsoleVerifyRegex = new Regex(
        "\\b(?:verifying|verificando|checking\\s+integrity|comprobando\\s+(?:la\\s+)?integridad)\\b",
        RegexOptions.Compiled | RegexOptions.CultureInvariant | RegexOptions.IgnoreCase);
    private static readonly Regex ConsoleScanRegex = new Regex(
        "\\b(?:scanning|escaneando|capturing\\s+image|capturando\\s+(?:la\\s+)?imagen)\\b",
        RegexOptions.Compiled | RegexOptions.CultureInvariant | RegexOptions.IgnoreCase);
    private static readonly Regex ConsoleServicingRegex = new Regex(
        "(?:\\b(?:enabling\\s+features?|habilitando|adding\\s+package|agregando\\s+paquete|processing\\s+\\d+\\s+of\\s+\\d+|procesando\\s+\\d+\\s+de\\s+\\d+)\\b|\\b(?:installing|instalando)\\s)",
        RegexOptions.Compiled | RegexOptions.CultureInvariant | RegexOptions.IgnoreCase);

    public static string DetectConsolePhaseKey(string line)
    {
        if (string.IsNullOrEmpty(line))
        {
            return string.Empty;
        }
        if (line.IndexOf("| CPU:", StringComparison.OrdinalIgnoreCase) >= 0 || MonitorLineRegex.IsMatch(line))
        {
            return string.Empty;
        }
        if (ConsoleUnmountRegex.IsMatch(line))
        {
            return "core.dism_mon_phase_unmount";
        }
        if (ConsoleMountRegex.IsMatch(line))
        {
            return "core.dism_mon_phase_mount";
        }
        if (ConsoleWriteRegex.IsMatch(line))
        {
            return "core.dism_mon_phase_write";
        }
        if (ConsoleVerifyRegex.IsMatch(line))
        {
            return "core.dism_mon_phase_verify";
        }
        if (ConsoleScanRegex.IsMatch(line))
        {
            return "core.dism_mon_phase_scan";
        }
        if (ConsoleServicingRegex.IsMatch(line))
        {
            return "core.dism_mon_phase_servicing";
        }
        return string.Empty;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct PROCESSENTRY32W
    {
        public uint dwSize;
        public uint cntUsage;
        public uint th32ProcessID;
        public IntPtr th32DefaultHeapID;
        public uint th32ModuleID;
        public uint cntThreads;
        public uint th32ParentProcessID;
        public int pcPriClassBase;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
        public string szExeFile;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct IO_COUNTERS
    {
        public ulong ReadOperationCount;
        public ulong WriteOperationCount;
        public ulong OtherOperationCount;
        public ulong ReadTransferCount;
        public ulong WriteTransferCount;
        public ulong OtherTransferCount;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NATIVE_FILETIME
    {
        public uint dwLowDateTime;
        public uint dwHighDateTime;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct COORD
    {
        public short X;
        public short Y;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SMALL_RECT
    {
        public short Left;
        public short Top;
        public short Right;
        public short Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct CONSOLE_SCREEN_BUFFER_INFO
    {
        public COORD dwSize;
        public COORD dwCursorPosition;
        public ushort wAttributes;
        public SMALL_RECT srWindow;
        public COORD dwMaximumWindowSize;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr CreateToolhelp32Snapshot(uint dwFlags, uint th32ProcessID);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool Process32FirstW(IntPtr hSnapshot, ref PROCESSENTRY32W lppe);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool Process32NextW(IntPtr hSnapshot, ref PROCESSENTRY32W lppe);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr OpenProcess(
        uint dwDesiredAccess,
        [MarshalAs(UnmanagedType.Bool)] bool bInheritHandle,
        uint dwProcessId);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetProcessIoCounters(IntPtr hProcess, out IO_COUNTERS lpIoCounters);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetProcessTimes(
        IntPtr hProcess,
        out NATIVE_FILETIME lpCreationTime,
        out NATIVE_FILETIME lpExitTime,
        out NATIVE_FILETIME lpKernelTime,
        out NATIVE_FILETIME lpUserTime);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CloseHandle(IntPtr hObject);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr GetStdHandle(int nStdHandle);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetConsoleScreenBufferInfo(
        IntPtr hConsoleOutput,
        out CONSOLE_SCREEN_BUFFER_INFO lpConsoleScreenBufferInfo);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool ReadConsoleOutputCharacterW(
        IntPtr hConsoleOutput,
        [Out] char[] lpCharacter,
        uint nLength,
        COORD dwReadCoord,
        out uint lpNumberOfCharsRead);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool FillConsoleOutputCharacterW(
        IntPtr hConsoleOutput,
        char cCharacter,
        uint nLength,
        COORD dwWriteCoord,
        out uint lpNumberOfCharsWritten);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool WriteConsoleOutputCharacterW(
        IntPtr hConsoleOutput,
        string lpCharacter,
        uint nLength,
        COORD dwWriteCoord,
        out uint lpNumberOfCharsWritten);

    private static ulong FileTimeToTicks(NATIVE_FILETIME ft)
    {
        return (((ulong)ft.dwHighDateTime) << 32) | (ulong)ft.dwLowDateTime;
    }

    private static int[] CollectTargetPids(int rootPid, bool includeRootTree, bool includeWimserv)
    {
        HashSet<int> resultSet = new HashSet<int>();
        Dictionary<int, List<int>> childrenByParent = new Dictionary<int, List<int>>();
        List<int> wimservPids = new List<int>();

        IntPtr snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0u);
        if (snapshot == IntPtr.Zero || snapshot == INVALID_HANDLE_VALUE)
        {
            if (includeRootTree && rootPid > 0)
            {
                return new int[] { rootPid };
            }
            return new int[0];
        }

        try
        {
            PROCESSENTRY32W entry = new PROCESSENTRY32W();
            entry.dwSize = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32W));
            if (Process32FirstW(snapshot, ref entry))
            {
                do
                {
                    int pid = (int)entry.th32ProcessID;
                    int ppid = (int)entry.th32ParentProcessID;
                    if (pid > 0)
                    {
                        List<int> list;
                        if (!childrenByParent.TryGetValue(ppid, out list))
                        {
                            list = new List<int>();
                            childrenByParent[ppid] = list;
                        }
                        list.Add(pid);

                        if (includeWimserv &&
                            !string.IsNullOrEmpty(entry.szExeFile) &&
                            string.Equals(entry.szExeFile, "wimserv.exe", StringComparison.OrdinalIgnoreCase))
                        {
                            wimservPids.Add(pid);
                        }
                    }

                    entry.dwSize = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32W));
                }
                while (Process32NextW(snapshot, ref entry));
            }
        }
        finally
        {
            CloseHandle(snapshot);
        }

        if (includeRootTree && rootPid > 0)
        {
            Queue<int> queue = new Queue<int>();
            resultSet.Add(rootPid);
            queue.Enqueue(rootPid);
            while (queue.Count > 0)
            {
                int current = queue.Dequeue();
                List<int> children;
                if (childrenByParent.TryGetValue(current, out children))
                {
                    for (int i = 0; i < children.Count; i++)
                    {
                        int child = children[i];
                        if (resultSet.Add(child))
                        {
                            queue.Enqueue(child);
                        }
                    }
                }
            }
        }

        if (includeWimserv)
        {
            for (int i = 0; i < wimservPids.Count; i++)
            {
                resultSet.Add(wimservPids[i]);
            }
        }

        int[] output = new int[resultSet.Count];
        resultSet.CopyTo(output);
        return output;
    }

    public static int[] GetProcessTreePids(int rootPid)
    {
        return CollectTargetPids(rootPid, true, true);
    }

    public static int[] GetWimservPids()
    {
        return CollectTargetPids(0, false, true);
    }

    public static AIODismProcessMetricSample SampleSingleProcess(int pid)
    {
        if (pid <= 0)
        {
            return null;
        }

        IntPtr hProc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, (uint)pid);
        if (hProc == IntPtr.Zero)
        {
            return null;
        }

        try
        {
            AIODismProcessMetricSample sample = new AIODismProcessMetricSample();
            sample.Pid = pid;

            IO_COUNTERS io;
            if (GetProcessIoCounters(hProc, out io))
            {
                sample.HasIo = true;
                sample.ReadTransferCount = io.ReadTransferCount;
                sample.WriteTransferCount = io.WriteTransferCount;
            }

            NATIVE_FILETIME cTime;
            NATIVE_FILETIME eTime;
            NATIVE_FILETIME kTime;
            NATIVE_FILETIME uTime;
            if (GetProcessTimes(hProc, out cTime, out eTime, out kTime, out uTime))
            {
                sample.HasTimes = true;
                sample.CpuTicks = FileTimeToTicks(kTime) + FileTimeToTicks(uTime);
            }

            if (!sample.HasIo && !sample.HasTimes)
            {
                return null;
            }
            return sample;
        }
        finally
        {
            CloseHandle(hProc);
        }
    }

    public static AIODismProcessMetricSample[] SampleProcessTree(int rootPid)
    {
        int[] pids = CollectTargetPids(rootPid, true, true);
        List<AIODismProcessMetricSample> samples = new List<AIODismProcessMetricSample>(pids.Length);
        for (int i = 0; i < pids.Length; i++)
        {
            AIODismProcessMetricSample sample = SampleSingleProcess(pids[i]);
            if (sample != null)
            {
                samples.Add(sample);
            }
        }
        return samples.ToArray();
    }

    public static AIODismProcessMetricSample[] SampleWimservProcesses()
    {
        int[] pids = CollectTargetPids(0, false, true);
        List<AIODismProcessMetricSample> samples = new List<AIODismProcessMetricSample>(pids.Length);
        for (int i = 0; i < pids.Length; i++)
        {
            AIODismProcessMetricSample sample = SampleSingleProcess(pids[i]);
            if (sample != null)
            {
                samples.Add(sample);
            }
        }
        return samples.ToArray();
    }

    public static bool TryParseProgressBar(string line, out string percentText, out int endCol)
    {
        percentText = string.Empty;
        endCol = -1;
        if (string.IsNullOrEmpty(line))
        {
            return false;
        }

        MatchCollection matches = ProgressBarRegex.Matches(line);
        for (int i = matches.Count - 1; i >= 0; i--)
        {
            Match match = matches[i];
            if (!match.Success || match.Groups.Count < 2)
            {
                continue;
            }
            string candidate = match.Groups[1].Value;
            double parsed;
            if (double.TryParse(candidate, NumberStyles.Float, CultureInfo.InvariantCulture, out parsed) &&
                parsed >= 0.0 &&
                parsed <= 100.0)
            {
                percentText = candidate;
                endCol = match.Index + match.Length;
                return true;
            }
        }
        return false;
    }

    public static AIODismConsoleProgressSnapshot GetConsoleProgressState(int maxLines)
    {
        AIODismConsoleProgressSnapshot result = new AIODismConsoleProgressSnapshot();
        result.Available = false;
        result.PercentText = string.Empty;
        result.PercentRow = -1;
        result.PercentEndCol = -1;
        result.ConsolePhaseHint = string.Empty;

        if (maxLines < 1)
        {
            maxLines = 1;
        }
        if (maxLines > 32)
        {
            maxLines = 32;
        }

        IntPtr hOut = GetStdHandle(STD_OUTPUT_HANDLE);
        if (hOut == IntPtr.Zero || hOut == INVALID_HANDLE_VALUE)
        {
            return result;
        }

        CONSOLE_SCREEN_BUFFER_INFO csbi;
        if (!GetConsoleScreenBufferInfo(hOut, out csbi))
        {
            return result;
        }

        if (csbi.dwSize.X <= 0 || csbi.dwSize.Y <= 0)
        {
            return result;
        }

        result.Available = true;
        result.CursorX = csbi.dwCursorPosition.X;
        result.CursorY = csbi.dwCursorPosition.Y;
        result.BufferWidth = csbi.dwSize.X;
        result.BufferHeight = csbi.dwSize.Y;
        result.WindowTop = csbi.srWindow.Top;
        result.WindowBottom = csbi.srWindow.Bottom;
        result.NextLineEmpty = false;

        int readWidth = (int)csbi.dwSize.X;
        if (readWidth > 1024)
        {
            readWidth = 1024;
        }

        int cursorY = (int)csbi.dwCursorPosition.Y;
        if (cursorY < 0)
        {
            cursorY = 0;
        }
        if (cursorY >= (int)csbi.dwSize.Y)
        {
            cursorY = (int)csbi.dwSize.Y - 1;
        }

        int startRow = cursorY - (maxLines - 1);
        if (startRow < 0)
        {
            startRow = 0;
        }

        char[] buffer = new char[readWidth];
        for (int row = cursorY; row >= startRow; row--)
        {
            COORD coord;
            coord.X = 0;
            coord.Y = (short)row;

            uint charsRead = 0u;
            if (!ReadConsoleOutputCharacterW(hOut, buffer, (uint)readWidth, coord, out charsRead) || charsRead == 0u)
            {
                if (row == cursorY)
                {
                    result.CurrentLineEmpty = true;
                }
                continue;
            }

            int len = (int)charsRead;
            for (int c = 0; c < len; c++)
            {
                if (buffer[c] == '\0')
                {
                    buffer[c] = ' ';
                }
            }
            string rowText = new string(buffer, 0, len);
            if (row == cursorY)
            {
                result.CurrentLineEmpty = (rowText.Trim().Length == 0);
            }

            if (string.IsNullOrEmpty(result.ConsolePhaseHint))
            {
                string phaseHint = DetectConsolePhaseKey(rowText);
                if (!string.IsNullOrEmpty(phaseHint))
                {
                    result.ConsolePhaseHint = phaseHint;
                }
            }

            if (!result.HasPercent)
            {
                string pct;
                int endCol;
                if (TryParseProgressBar(rowText, out pct, out endCol))
                {
                    result.HasPercent = true;
                    result.PercentText = pct;
                    result.PercentRow = row;
                    result.PercentEndCol = endCol;
                    bool trailing = false;
                    for (int t = endCol; t < len; t++)
                    {
                        if (rowText[t] != ' ')
                        {
                            trailing = true;
                            break;
                        }
                    }
                    result.HasTrailingChars = trailing;
                }
            }
        }

        int nextRow = cursorY + 1;
        if (nextRow <= (int)csbi.srWindow.Bottom && nextRow < (int)csbi.dwSize.Y)
        {
            COORD nextCoord;
            nextCoord.X = 0;
            nextCoord.Y = (short)nextRow;
            uint nextRead = 0u;
            if (!ReadConsoleOutputCharacterW(hOut, buffer, (uint)readWidth, nextCoord, out nextRead) || nextRead == 0u)
            {
                result.NextLineEmpty = true;
            }
            else
            {
                bool allEmpty = true;
                int nLen = (int)nextRead;
                for (int c = 0; c < nLen; c++)
                {
                    if (buffer[c] != '\0' && !char.IsWhiteSpace(buffer[c]))
                    {
                        allEmpty = false;
                        break;
                    }
                }
                result.NextLineEmpty = allEmpty;
            }
        }

        return result;
    }

    public static bool WriteRowText(short row, string text, short width)
    {
        IntPtr hOut = GetStdHandle(STD_OUTPUT_HANDLE);
        if (hOut == IntPtr.Zero || hOut == INVALID_HANDLE_VALUE)
        {
            return false;
        }

        CONSOLE_SCREEN_BUFFER_INFO csbi;
        if (!GetConsoleScreenBufferInfo(hOut, out csbi))
        {
            return false;
        }

        if (row < 0 || row >= csbi.dwSize.Y || csbi.dwSize.X <= 1)
        {
            return false;
        }

        int effectiveWidth = (width > 0 && (int)width < (int)csbi.dwSize.X) ? (int)width : (int)csbi.dwSize.X;
        int maxLen = effectiveWidth - 1;
        if (maxLen <= 0)
        {
            return false;
        }

        string safeText = text ?? string.Empty;
        if (safeText.Length > maxLen)
        {
            safeText = safeText.Substring(0, maxLen);
        }
        else if (safeText.Length < maxLen)
        {
            safeText = safeText.PadRight(maxLen, ' ');
        }

        COORD coord;
        coord.X = 0;
        coord.Y = row;
        uint written = 0u;
        return WriteConsoleOutputCharacterW(hOut, safeText, (uint)safeText.Length, coord, out written);
    }

    public static int ComputeResidualSplitColumn(string rowText, string lastInlineText)
    {
        if (string.IsNullOrEmpty(rowText) || string.IsNullOrEmpty(lastInlineText))
        {
            return -1;
        }

        string rowTrim = rowText.TrimEnd(' ', '\0');
        string inlineTrim = lastInlineText.TrimEnd(' ', '\0');
        if (string.IsNullOrEmpty(inlineTrim) || inlineTrim.Length < 10 || string.IsNullOrEmpty(rowTrim))
        {
            return -1;
        }

        if (string.Equals(rowTrim, inlineTrim, StringComparison.Ordinal))
        {
            return 0;
        }

        if (rowTrim.Length == inlineTrim.Length)
        {
            int i = inlineTrim.Length - 1;
            while (i >= 0 && rowTrim[i] == inlineTrim[i])
            {
                i--;
            }
            int splitCol = i + 1;
            int matchLen = inlineTrim.Length - splitCol;
            if (matchLen >= 10)
            {
                return splitCol;
            }
        }

        return -1;
    }

    public static int CleanResidualInlineRows(string lastInlineText, int maxScanRows)
    {
        if (string.IsNullOrEmpty(lastInlineText))
        {
            return 0;
        }
        string inlineTrim = lastInlineText.TrimEnd(' ', '\0');
        if (inlineTrim.Length < 10)
        {
            return 0;
        }

        if (maxScanRows < 1)
        {
            maxScanRows = 1;
        }
        if (maxScanRows > 64)
        {
            maxScanRows = 64;
        }

        IntPtr hOut = GetStdHandle(STD_OUTPUT_HANDLE);
        if (hOut == IntPtr.Zero || hOut == INVALID_HANDLE_VALUE)
        {
            return 0;
        }

        CONSOLE_SCREEN_BUFFER_INFO csbi;
        if (!GetConsoleScreenBufferInfo(hOut, out csbi))
        {
            return 0;
        }

        if (csbi.dwSize.X <= 0 || csbi.dwSize.Y <= 0)
        {
            return 0;
        }

        int readWidth = (int)csbi.dwSize.X;
        if (readWidth > 1024)
        {
            readWidth = 1024;
        }

        int topRow = Math.Max(0, (int)csbi.dwCursorPosition.Y - maxScanRows);
        int bottomRow = Math.Min((int)csbi.dwSize.Y - 1, (int)csbi.dwCursorPosition.Y + 1);
        char[] buffer = new char[readWidth];
        int cleaned = 0;

        for (int row = bottomRow; row >= topRow; row--)
        {
            COORD coord;
            coord.X = 0;
            coord.Y = (short)row;
            uint charsRead = 0u;
            if (!ReadConsoleOutputCharacterW(hOut, buffer, (uint)readWidth, coord, out charsRead) || charsRead == 0u)
            {
                continue;
            }
            int len = (int)charsRead;
            for (int c = 0; c < len; c++)
            {
                if (buffer[c] == '\0')
                {
                    buffer[c] = ' ';
                }
            }
            string rowText = new string(buffer, 0, len);
            int splitCol = ComputeResidualSplitColumn(rowText, inlineTrim);
            if (splitCol >= 0)
            {
                if (ClearRowTail((short)row, (short)splitCol, csbi.dwSize.X))
                {
                    cleaned++;
                }
            }
        }

        return cleaned;
    }

    public static bool ClearRowTail(short row, short startCol, short width)
    {
        IntPtr hOut = GetStdHandle(STD_OUTPUT_HANDLE);
        if (hOut == IntPtr.Zero || hOut == INVALID_HANDLE_VALUE)
        {
            return false;
        }

        CONSOLE_SCREEN_BUFFER_INFO csbi;
        if (!GetConsoleScreenBufferInfo(hOut, out csbi))
        {
            return false;
        }

        if (row < 0 || row >= csbi.dwSize.Y || startCol < 0 || startCol >= csbi.dwSize.X)
        {
            return false;
        }

        int maxChars = (int)csbi.dwSize.X - (int)startCol;
        int clearCount = (width > 0 && (int)width < maxChars) ? (int)width : maxChars;
        if (clearCount <= 0)
        {
            return false;
        }

        COORD coord;
        coord.X = startCol;
        coord.Y = row;
        uint written = 0u;
        return FillConsoleOutputCharacterW(hOut, ' ', (uint)clearCount, coord, out written);
    }
}
'@

    try {
        Add-Type -TypeDefinition $source -Language CSharp -IgnoreWarnings -WarningAction SilentlyContinue -ErrorAction Stop
        return ($null -ne ([System.Management.Automation.PSTypeName]'AIODismMonitorNative').Type)
    } catch {
        Write-AIODismMonLog -Level WARN -Message "DISM Monitor: No se pudo compilar AIODismMonitorNative: $($_.Exception.Message)"
        return $false
    }
}

function Test-AIODismShouldMonitor {
    param(
        [Parameter(Mandatory = $false)]
        [AllowEmptyCollection()]
        [string[]]$Arguments = @()
    )

    if ($null -eq $Arguments -or $Arguments.Count -eq 0) {
        return $false
    }

    foreach ($arg in $Arguments) {
        if ([string]::IsNullOrWhiteSpace($arg)) {
            continue
        }
        $trimmed = $arg.Trim()
        foreach ($verb in $script:AIODismMonVerbs) {
            if ($trimmed.Equals($verb, [StringComparison]::OrdinalIgnoreCase) -or
                $trimmed.StartsWith(($verb + ':'), [StringComparison]::OrdinalIgnoreCase)) {
                return $true
            }
        }
    }

    return $false
}

function Get-AIODismTargetWimPath {
    param(
        [Parameter(Mandatory = $false)]
        [AllowEmptyCollection()]
        [string[]]$Arguments = @(),

        [Parameter(Mandatory = $false)]
        [string]$ExplicitTargetWimPath = ''
    )

    $explicit = Remove-AIODismMonQuotes -Value $ExplicitTargetWimPath
    if (-not [string]::IsNullOrWhiteSpace($explicit)) {
        return $explicit
    }

    $destPath = ''
    $imageFilePath = ''
    $wimFilePath = ''
    $hasFallbackVerb = $false

    if ($null -ne $Arguments) {
        foreach ($arg in $Arguments) {
            if ([string]::IsNullOrWhiteSpace($arg)) {
                continue
            }
            $trimmed = $arg.Trim()
            if ($trimmed.StartsWith('/DestinationImageFile:', [StringComparison]::OrdinalIgnoreCase)) {
                $destPath = Remove-AIODismMonQuotes -Value $trimmed.Substring('/DestinationImageFile:'.Length)
            } elseif ($trimmed.StartsWith('/ImageFile:', [StringComparison]::OrdinalIgnoreCase)) {
                $imageFilePath = Remove-AIODismMonQuotes -Value $trimmed.Substring('/ImageFile:'.Length)
            } elseif ($trimmed.StartsWith('/WimFile:', [StringComparison]::OrdinalIgnoreCase)) {
                $wimFilePath = Remove-AIODismMonQuotes -Value $trimmed.Substring('/WimFile:'.Length)
            } else {
                foreach ($fbVerb in $script:AIODismMonWimFallbackVerbs) {
                    if ($trimmed.Equals($fbVerb, [StringComparison]::OrdinalIgnoreCase)) {
                        $hasFallbackVerb = $true
                        break
                    }
                }
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($destPath)) {
        return $destPath
    }
    if (-not [string]::IsNullOrWhiteSpace($imageFilePath)) {
        return $imageFilePath
    }
    if (-not [string]::IsNullOrWhiteSpace($wimFilePath)) {
        return $wimFilePath
    }
    if ($hasFallbackVerb -and -not [string]::IsNullOrWhiteSpace([string]$Script:WIM_FILE_PATH)) {
        return (Remove-AIODismMonQuotes -Value ([string]$Script:WIM_FILE_PATH))
    }

    return ''
}

function New-AIODismMonitorSession {
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [string[]]$Arguments,

        [Parameter(Mandatory = $false)]
        [string]$ScratchDir = '',

        [Parameter(Mandatory = $false)]
        [string]$TargetWimPath = ''
    )

    $effectiveList = New-Object System.Collections.Generic.List[string]
    $hasLogPath = $false
    $existingLogPath = ''
    $hasLogLevel = $false
    $argScratchDir = ''
    $primaryVerb = ''

    foreach ($arg in $Arguments) {
        if ($null -eq $arg) {
            continue
        }
        $effectiveList.Add([string]$arg)
        $trimmed = ([string]$arg).Trim()
        if ([string]::IsNullOrEmpty($primaryVerb)) {
            foreach ($verb in $script:AIODismMonVerbs) {
                if ($trimmed.Equals($verb, [StringComparison]::OrdinalIgnoreCase) -or
                    $trimmed.StartsWith(($verb + ':'), [StringComparison]::OrdinalIgnoreCase)) {
                    $primaryVerb = $verb.TrimStart('/')
                    break
                }
            }
        }
        if ($trimmed.StartsWith('/LogPath:', [StringComparison]::OrdinalIgnoreCase)) {
            $hasLogPath = $true
            $existingLogPath = Remove-AIODismMonQuotes -Value $trimmed.Substring('/LogPath:'.Length)
        } elseif ($trimmed.StartsWith('/LogLevel:', [StringComparison]::OrdinalIgnoreCase)) {
            $hasLogLevel = $true
        } elseif ($trimmed.StartsWith('/ScratchDir:', [StringComparison]::OrdinalIgnoreCase)) {
            $argScratchDir = Remove-AIODismMonQuotes -Value $trimmed.Substring('/ScratchDir:'.Length)
        }
    }

    $candidates = @(
        (Remove-AIODismMonQuotes -Value $ScratchDir),
        $argScratchDir,
        (Remove-AIODismMonQuotes -Value ([string]$Script:Scratch_DIR)),
        [System.IO.Path]::GetTempPath()
    )
    $resolvedScratchDir = [System.IO.Path]::GetTempPath()
    foreach ($candidate in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($candidate)) {
            try {
                if (Test-Path -LiteralPath $candidate -PathType Container) {
                    $resolvedScratchDir = $candidate
                    break
                }
            } catch {
            }
        }
    }

    $logPath = ''
    $ownsLogFile = $false
    if ($hasLogPath) {
        $logPath = $existingLogPath
        $ownsLogFile = $false
    } else {
        $guid8 = [guid]::NewGuid().ToString('N').Substring(0, 8)
        $logPath = Join-Path $resolvedScratchDir ("AIO_dism_mon_{0}.log" -f $guid8)
        $ownsLogFile = $true
        $effectiveList.Add("/LogPath:$logPath")
        if (-not $hasLogLevel) {
            $effectiveList.Add('/LogLevel:4')
        }
    }

    $resolvedTargetWim = Get-AIODismTargetWimPath -Arguments $Arguments -ExplicitTargetWimPath $TargetWimPath
    $initialWimBytes = 0L
    if (-not [string]::IsNullOrWhiteSpace($resolvedTargetWim)) {
        try {
            if (Test-Path -LiteralPath $resolvedTargetWim -PathType Leaf) {
                $initialWimBytes = [long]([System.IO.FileInfo]::new($resolvedTargetWim).Length)
            }
        } catch {
            $initialWimBytes = 0L
        }
    }

    $nativeAvailable = [bool](Initialize-AIODismMonitorNative)
    $pidPeaks = @{}
    $baselineRead = 0L
    $baselineWrite = 0L
    $baselineCpu = 0L

    if ($nativeAvailable) {
        try {
            $wimservSamples = [AIODismMonitorNative]::SampleWimservProcesses()
            if ($null -ne $wimservSamples) {
                foreach ($sample in $wimservSamples) {
                    $r = if ($sample.ReadTransferCount -gt [uint64][long]::MaxValue) { [long]::MaxValue } else { [long]$sample.ReadTransferCount }
                    $w = if ($sample.WriteTransferCount -gt [uint64][long]::MaxValue) { [long]::MaxValue } else { [long]$sample.WriteTransferCount }
                    $c = if ($sample.CpuTicks -gt [uint64][long]::MaxValue) { [long]::MaxValue } else { [long]$sample.CpuTicks }
                    $pidPeaks[[int]$sample.Pid] = @{
                        Read     = $r
                        Write    = $w
                        CpuTicks = $c
                    }
                    $baselineRead += $r
                    $baselineWrite += $w
                    $baselineCpu += $c
                }
            }
        } catch {
        }
    }

    $nowUtc = [DateTime]::UtcNow
    $initialWimLabel = if ($initialWimBytes -gt 0L) { Format-AIODismBytes -Bytes $initialWimBytes } else { '' }
    $loggedWarnings = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    return [pscustomobject]@{
        EffectiveArguments   = [string[]]$effectiveList.ToArray()
        LogPath              = $logPath
        OwnsLogFile          = $ownsLogFile
        TargetWimPath        = $resolvedTargetWim
        PrimaryVerb          = $primaryVerb
        InitialWimBytes      = $initialWimBytes
        ScratchDir           = $resolvedScratchDir
        StartTimeUtc         = $nowUtc
        LastSampleUtc        = $nowUtc
        LogOffset            = 0L
        PartialLine          = ''
        PhaseKey             = 'core.dism_mon_phase_init'
        WarningCount         = 0
        HasLockedFileWarning = $false
        LastWarning          = ''
        NewWarnings          = [string[]]@()
        LoggedWarnings       = $loggedWarnings
        PidPeaks             = $pidPeaks
        BaselineReadBytes    = $baselineRead
        BaselineWriteBytes   = $baselineWrite
        BaselineCpuTicks     = $baselineCpu
        PrevReadBytes        = 0L
        PrevWriteBytes       = 0L
        PrevCpuTicks         = 0L
        SmoothedSpeedBps     = 0.0
        SpeedBytesPerSec     = 0.0
        TotalReadBytes       = 0L
        TotalWriteBytes      = 0L
        CpuPercent           = 0.0
        CurrentWimBytes      = $initialWimBytes
        PeakWimBytes         = $initialWimBytes
        CurrentWimLabel      = $initialWimLabel
        CurrentWimPath       = $resolvedTargetWim
        NativeAvailable      = $nativeAvailable
    }
}

function Invoke-AIODismMonProcessLogLine {
    param(
        [Parameter(Mandatory = $true)]
        [psobject]$Session,

        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Line,

        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[string]]$NewWarnings
    )

    $trimmed = $Line.Trim()
    if ([string]::IsNullOrEmpty($trimmed)) {
        return
    }

    $isCommandLineEcho = ($trimmed -match '(?i)\b(?:Executing|Parent process)\s+command\s+line\s*:')
    if (-not $isCommandLineEcho) {
        if ($trimmed -match '(?i)\bunmount(?:ing)?\b|\bdesmontando\b|DISM\s+WIM\s+Provider.*\bunmount(?:ing)?\b') {
            $Session.PhaseKey = 'core.dism_mon_phase_unmount'
        } elseif ($trimmed -match '(?i)check(?:ing)?\s+integrity|\bcheckintegrity\b|\bverify(?:ing)?\b|\bverificando\b|\bvalidat(?:ing|ion)\b') {
            $Session.PhaseKey = 'core.dism_mon_phase_verify'
        } elseif ($trimmed -match '(?i)\bmount(?:ing)?\s+(?:the\s+)?image\b|\bmontando\b|DISM\s+WIM\s+Provider.*\b(?:mounting\b|mount(?:image|wim)\b|mount\s+(?:the\s+)?image\b)|/Mount-(?:Wim|Image)\b') {
            $Session.PhaseKey = 'core.dism_mon_phase_mount'
        } elseif ($trimmed -match '(?i)\bservicing\b|\b(?:applying|adding|installing)\s+package\b|\benabling\s+feature\b|\badding\s+driver\b|DISM\s+(?:Package|Driver|Appx)\s+Manager') {
            $Session.PhaseKey = 'core.dism_mon_phase_servicing'
        } elseif ($trimmed -match '(?i)\bsaving\s+image\b|\bwriting\b|\bexport(?:ing)?\b|\bapply(?:ing)?\b|\bcompress(?:ing)?\b|\bsplitting\b|DISM\s+WIM\s+Provider.*\b(?:save|saving|apply|applying|export|exporting|write|writing|split|splitting)\b') {
            $Session.PhaseKey = 'core.dism_mon_phase_write'
        } elseif ($trimmed -match '(?i)(?<![\\/])\b(?:scanning|escaneando|capturing|capturando|enumerating)\b|\bcommit(?:ting)?\s+(?:changes|image)\b') {
            $Session.PhaseKey = 'core.dism_mon_phase_scan'
        } elseif ($Session.PhaseKey -eq 'core.dism_mon_phase_init' -and $trimmed -match '(?i)\bprocessing\b|\bworking\b') {
            $Session.PhaseKey = 'core.dism_mon_phase_working'
        }
    }

    $isLocked = ($trimmed -match '(?i)0x80070020|0x80070005|sharing\s+violation|being\s+used\s+by\s+another\s+process|access\s+is\s+denied|\blocked\b|file\s+in\s+use')
    $isWarning = $isLocked -or ($trimmed -match '(?i)DISM.*\bWarning\b|Error.*WIM|,\s*Warning\b|,\s*Error\b')

    if ($isWarning) {
        if ($isLocked) {
            $Session.HasLockedFileWarning = $true
        }
        $dedupKey = [regex]::Replace($trimmed, '^\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2},\s*', '')
        $dedupKey = [regex]::Replace($dedupKey, '\s+', ' ').Trim()
        if ([string]::IsNullOrEmpty($dedupKey)) {
            $dedupKey = $trimmed
        }
        if ($Session.LoggedWarnings.Add($dedupKey)) {
            $displayLine = if ($trimmed.Length -gt 240) { $trimmed.Substring(0, 240) } else { $trimmed }
            $Session.WarningCount = [int]$Session.WarningCount + 1
            $Session.LastWarning = $displayLine
            $NewWarnings.Add($displayLine)
        }
    }
}

function Update-AIODismMonitorLogState {
    param(
        [Parameter(Mandatory = $true)]
        [psobject]$Session,

        [switch]$FlushPartial
    )

    $newWarnings = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Session -or [string]::IsNullOrWhiteSpace([string]$Session.LogPath)) {
        if ($null -ne $Session) {
            $Session.NewWarnings = [string[]]@()
        }
        return [string[]]@()
    }

    try {
        if (-not (Test-Path -LiteralPath $Session.LogPath -PathType Leaf)) {
            $Session.NewWarnings = [string[]]@()
            return [string[]]@()
        }
    } catch {
        $Session.NewWarnings = [string[]]@()
        return [string[]]@()
    }

    $fs = $null
    $ms = $null
    $chunkText = ''
    $startOffset = [long]$Session.LogOffset
    $bytesReadTotal = 0L

    try {
        $shareMode = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
        $fs = New-Object System.IO.FileStream ($Session.LogPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $shareMode)
        $length = [long]$fs.Length
        if ($length -lt $startOffset) {
            $startOffset = 0L
            $Session.LogOffset = 0L
            $Session.PartialLine = ''
        }

        if ($length -gt $startOffset) {
            [void]$fs.Seek($startOffset, [System.IO.SeekOrigin]::Begin)
            $ms = New-Object System.IO.MemoryStream
            $buffer = New-Object byte[] 65536
            while ($true) {
                $readCount = $fs.Read($buffer, 0, $buffer.Length)
                if ($readCount -le 0) {
                    break
                }
                $ms.Write($buffer, 0, $readCount)
                $bytesReadTotal += [long]$readCount
            }
            if ($bytesReadTotal -gt 0L) {
                $chunkBytes = $ms.ToArray()
                $chunkText = [System.Text.Encoding]::UTF8.GetString($chunkBytes)
                if ($startOffset -eq 0L -and $chunkText.Length -gt 0 -and $chunkText[0] -eq [char]0xFEFF) {
                    $chunkText = $chunkText.Substring(1)
                }
            }
        }
    } catch {
        $Session.NewWarnings = [string[]]@()
        return [string[]]@()
    } finally {
        if ($null -ne $ms) { $ms.Dispose() }
        if ($null -ne $fs) { $fs.Dispose() }
    }

    if ($bytesReadTotal -gt 0L) {
        $Session.LogOffset = $startOffset + $bytesReadTotal
        $combined = [string]$Session.PartialLine + $chunkText
        $endsWithNewline = ($combined.EndsWith("`n") -or $combined.EndsWith("`r"))
        $parts = [regex]::Split($combined, "\r\n|\n|\r")
        $limit = if ($endsWithNewline) { $parts.Length } else { $parts.Length - 1 }
        for ($i = 0; $i -lt $limit; $i++) {
            if (-not [string]::IsNullOrWhiteSpace($parts[$i])) {
                Invoke-AIODismMonProcessLogLine -Session $Session -Line $parts[$i] -NewWarnings $newWarnings
            }
        }
        $Session.PartialLine = if ($endsWithNewline -or $parts.Length -eq 0) { '' } else { [string]$parts[$parts.Length - 1] }
    }

    if ($FlushPartial -and -not [string]::IsNullOrEmpty([string]$Session.PartialLine)) {
        Invoke-AIODismMonProcessLogLine -Session $Session -Line ([string]$Session.PartialLine) -NewWarnings $newWarnings
        $Session.PartialLine = ''
    }

    $resultArray = [string[]]$newWarnings.ToArray()
    $Session.NewWarnings = $resultArray
    return $resultArray
}

function Update-AIODismMonitorProcessMetrics {
    param(
        [Parameter(Mandatory = $true)]
        [psobject]$Session,

        [Parameter(Mandatory = $true)]
        [int]$RootPid
    )

    if ($null -eq $Session) {
        return $null
    }

    $nativeReady = [bool](Initialize-AIODismMonitorNative)
    if (-not $nativeReady) {
        return [pscustomobject]@{
            TotalReadBytes      = [long]$Session.TotalReadBytes
            TotalWriteBytes     = [long]$Session.TotalWriteBytes
            SpeedBytesPerSec    = [double]$Session.SmoothedSpeedBps
            CpuPercent          = [double]$Session.CpuPercent
            SampledProcessCount = 0
        }
    }

    $sampledCount = 0
    try {
        $samples = [AIODismMonitorNative]::SampleProcessTree($RootPid)
        if ($null -ne $samples) {
            $sampledCount = $samples.Length
            foreach ($sample in $samples) {
                $pidKey = [int]$sample.Pid
                $r = if ($sample.ReadTransferCount -gt [uint64][long]::MaxValue) { [long]::MaxValue } else { [long]$sample.ReadTransferCount }
                $w = if ($sample.WriteTransferCount -gt [uint64][long]::MaxValue) { [long]::MaxValue } else { [long]$sample.WriteTransferCount }
                $c = if ($sample.CpuTicks -gt [uint64][long]::MaxValue) { [long]::MaxValue } else { [long]$sample.CpuTicks }

                if (-not $Session.PidPeaks.ContainsKey($pidKey)) {
                    $Session.PidPeaks[$pidKey] = @{
                        Read     = $r
                        Write    = $w
                        CpuTicks = $c
                    }
                } else {
                    $peak = $Session.PidPeaks[$pidKey]
                    if ($r -gt [long]$peak.Read) { $peak.Read = $r }
                    if ($w -gt [long]$peak.Write) { $peak.Write = $w }
                    if ($c -gt [long]$peak.CpuTicks) { $peak.CpuTicks = $c }
                }
            }
        }
    } catch {
    }

    $sumRead = 0L
    $sumWrite = 0L
    $sumCpu = 0L
    foreach ($entry in $Session.PidPeaks.Values) {
        $sumRead += [long]$entry.Read
        $sumWrite += [long]$entry.Write
        $sumCpu += [long]$entry.CpuTicks
    }

    $totalRead = [Math]::Max(0L, $sumRead - [long]$Session.BaselineReadBytes)
    $totalWrite = [Math]::Max(0L, $sumWrite - [long]$Session.BaselineWriteBytes)
    $totalCpu = [Math]::Max(0L, $sumCpu - [long]$Session.BaselineCpuTicks)

    $nowUtc = [DateTime]::UtcNow
    $elapsedSec = ($nowUtc - [DateTime]$Session.LastSampleUtc).TotalSeconds

    if ($elapsedSec -ge 0.05) {
        $deltaRead = [Math]::Max(0L, $totalRead - [long]$Session.PrevReadBytes)
        $deltaWrite = [Math]::Max(0L, $totalWrite - [long]$Session.PrevWriteBytes)
        $deltaCpu = [Math]::Max(0L, $totalCpu - [long]$Session.PrevCpuTicks)

        $instantBps = ([double]($deltaRead + $deltaWrite)) / $elapsedSec
        if ([double]$Session.SmoothedSpeedBps -le 0.0) {
            $Session.SmoothedSpeedBps = $instantBps
        } else {
            $Session.SmoothedSpeedBps = ([double]$Session.SmoothedSpeedBps * 0.6) + ($instantBps * 0.4)
        }
        $Session.SpeedBytesPerSec = $Session.SmoothedSpeedBps

        $elapsedTicks = $elapsedSec * [double][TimeSpan]::TicksPerSecond
        $procCount = [Math]::Max(1, [Environment]::ProcessorCount)
        $cpuPct = ([double]$deltaCpu / ($elapsedTicks * [double]$procCount)) * 100.0
        if ($cpuPct -lt 0.0) { $cpuPct = 0.0 }
        if ($cpuPct -gt 100.0) { $cpuPct = 100.0 }
        $Session.CpuPercent = $cpuPct

        $Session.PrevReadBytes = $totalRead
        $Session.PrevWriteBytes = $totalWrite
        $Session.PrevCpuTicks = $totalCpu
        $Session.LastSampleUtc = $nowUtc
    }

    $Session.TotalReadBytes = $totalRead
    $Session.TotalWriteBytes = $totalWrite

    return [pscustomobject]@{
        TotalReadBytes      = $totalRead
        TotalWriteBytes     = $totalWrite
        SpeedBytesPerSec    = [double]$Session.SmoothedSpeedBps
        CpuPercent          = [double]$Session.CpuPercent
        SampledProcessCount = $sampledCount
    }
}

function Get-AIODismMonitorWimSize {
    param(
        [Parameter(Mandatory = $true)]
        [psobject]$Session
    )

    if ($null -eq $Session) {
        return [pscustomobject]@{ Bytes = 0L; Path = ''; Label = '' }
    }

    $bestBytes = 0L
    $bestPath = ''
    $targetPath = [string]$Session.TargetWimPath
    $targetDir = ''
    $targetBasePrefix = ''

    if (-not [string]::IsNullOrWhiteSpace($targetPath)) {
        try {
            $targetDir = [System.IO.Path]::GetDirectoryName($targetPath)
            $targetBasePrefix = [System.IO.Path]::GetFileNameWithoutExtension($targetPath)
            if (Test-Path -LiteralPath $targetPath -PathType Leaf) {
                $len = [long]([System.IO.FileInfo]::new($targetPath).Length)
                if ($len -ge $bestBytes) {
                    $bestBytes = $len
                    $bestPath = $targetPath
                }
            }
        } catch {
        }
    }

    $systemTemp = ''
    try {
        $systemTemp = [System.IO.Path]::GetTempPath().TrimEnd('\')
    } catch {
        $systemTemp = ''
    }

    $cutoffUtc = ([DateTime]$Session.StartTimeUtc).AddSeconds(-2)
    $dirsToScan = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($d in @($targetDir, [string]$Session.ScratchDir)) {
        if (-not [string]::IsNullOrWhiteSpace($d)) {
            $norm = $d.Trim().TrimEnd('\')
            if (-not [string]::IsNullOrEmpty($norm)) {
                [void]$dirsToScan.Add($norm)
            }
        }
    }

    $validExts = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    [void]$validExts.Add('.wim')
    [void]$validExts.Add('.esd')
    [void]$validExts.Add('.swm')
    [void]$validExts.Add('.tmp')

    foreach ($dir in $dirsToScan) {
        try {
            if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
                continue
            }
            $isSystemTempRoot = (-not [string]::IsNullOrEmpty($systemTemp) -and $dir.Equals($systemTemp, [StringComparison]::OrdinalIgnoreCase))
            $dirInfo = [System.IO.DirectoryInfo]::new($dir)
            $scanned = 0
            foreach ($fi in $dirInfo.EnumerateFiles()) {
                $scanned++
                if ($scanned -gt 500) {
                    break
                }
                if (-not $validExts.Contains($fi.Extension)) {
                    continue
                }
                if ($isSystemTempRoot) {
                    if ([string]::IsNullOrEmpty($targetBasePrefix) -or
                        -not $fi.Name.StartsWith($targetBasePrefix, [StringComparison]::OrdinalIgnoreCase)) {
                        continue
                    }
                }
                if ($fi.LastWriteTimeUtc -ge $cutoffUtc) {
                    $fileLen = [long]$fi.Length
                    if ($fileLen -gt $bestBytes) {
                        $bestBytes = $fileLen
                        $bestPath = $fi.FullName
                    }
                }
            }
        } catch {
        }
    }

    $Session.CurrentWimBytes = $bestBytes
    $Session.CurrentWimPath = $bestPath
    if ($bestBytes -gt [long]$Session.PeakWimBytes) {
        $Session.PeakWimBytes = $bestBytes
    }
    $label = if ($bestBytes -gt 0L) { Format-AIODismBytes -Bytes $bestBytes } else { '' }
    $Session.CurrentWimLabel = $label

    return [pscustomobject]@{
        Bytes = $bestBytes
        Path  = $bestPath
        Label = $label
    }
}

function Get-AIODismConsoleProgressState {
    param(
        [Parameter(Mandatory = $false)]
        [int]$MaxLines = 6
    )

    $unavailable = [pscustomobject]@{
        Available        = $false
        CursorX          = 0
        CursorY          = 0
        BufferWidth      = 0
        BufferHeight     = 0
        WindowTop        = 0
        WindowBottom     = 0
        HasPercent       = $false
        PercentText      = ''
        PercentRow       = -1
        PercentEndCol    = -1
        CurrentLineEmpty = $false
        NextLineEmpty    = $false
        ConsolePhaseHint = ''
    }

    if (-not (Initialize-AIODismMonitorNative)) {
        return $unavailable
    }

    try {
        $snap = [AIODismMonitorNative]::GetConsoleProgressState($MaxLines)
        if ($null -eq $snap) {
            return $unavailable
        }
        return [pscustomobject]@{
            Available        = [bool]$snap.Available
            CursorX          = [int]$snap.CursorX
            CursorY          = [int]$snap.CursorY
            BufferWidth      = [int]$snap.BufferWidth
            BufferHeight     = [int]$snap.BufferHeight
            WindowTop        = [int]$snap.WindowTop
            WindowBottom     = [int]$snap.WindowBottom
            HasPercent       = [bool]$snap.HasPercent
            PercentText      = [string]$snap.PercentText
            PercentRow       = [int]$snap.PercentRow
            PercentEndCol    = [int]$snap.PercentEndCol
            CurrentLineEmpty = [bool]$snap.CurrentLineEmpty
            NextLineEmpty    = [bool]$snap.NextLineEmpty
            ConsolePhaseHint = [string]$snap.ConsolePhaseHint
        }
    } catch {
        return $unavailable
    }
}

function Resolve-AIODismEffectivePhase {
    param(
        [Parameter(Mandatory = $true)]
        [psobject]$Session,

        [Parameter(Mandatory = $false)]
        [psobject]$ConsoleState = $null,

        [Parameter(Mandatory = $false)]
        [psobject]$WimInfo = $null
    )

    $primaryVerb = if ($null -ne $Session.PSObject.Properties['PrimaryVerb']) { [string]$Session.PrimaryVerb } else { '' }
    $initialWimBytes = if ($null -ne $Session.PSObject.Properties['InitialWimBytes']) { [long]$Session.InitialWimBytes } else { 0L }
    $totalReadBytes = if ($null -ne $Session.PSObject.Properties['TotalReadBytes']) { [long]$Session.TotalReadBytes } else { 0L }
    $phaseKey = if ($null -ne $Session.PSObject.Properties['PhaseKey']) { [string]$Session.PhaseKey } else { 'core.dism_mon_phase_init' }

    $wimBytes = 0L
    if ($null -ne $WimInfo -and $null -ne $WimInfo.PSObject.Properties['Bytes']) {
        $wimBytes = [long]$WimInfo.Bytes
    } elseif ($null -ne $Session.PSObject.Properties['CurrentWimBytes']) {
        $wimBytes = [long]$Session.CurrentWimBytes
    }

    $wimDelta = [Math]::Max(0L, $wimBytes - $initialWimBytes)
    $wimGrowing = ($wimDelta -ge 1MB)

    $consoleAvailable = ($null -ne $ConsoleState -and $null -ne $ConsoleState.PSObject.Properties['Available'] -and [bool]$ConsoleState.Available)
    $consoleHint = if ($consoleAvailable -and $null -ne $ConsoleState.PSObject.Properties['ConsolePhaseHint']) {
        [string]$ConsoleState.ConsolePhaseHint
    } else {
        ''
    }
    $consoleHasPercent = ($consoleAvailable -and $null -ne $ConsoleState.PSObject.Properties['HasPercent'] -and [bool]$ConsoleState.HasPercent)

    if ($consoleAvailable -and -not [string]::IsNullOrWhiteSpace($consoleHint)) {
        if ($consoleHint -eq 'core.dism_mon_phase_write' -and
            (-not $wimGrowing) -and
            (-not $consoleHasPercent) -and
            ($totalReadBytes -ge 1MB) -and
            ($primaryVerb -in @('Capture-Image', 'Commit-Image', 'Unmount-Wim', 'Unmount-Image'))) {
            return 'core.dism_mon_phase_scan'
        }
        return $consoleHint
    }

    if ($wimGrowing -and ($phaseKey -in @('core.dism_mon_phase_init', 'core.dism_mon_phase_scan', 'core.dism_mon_phase_working'))) {
        return 'core.dism_mon_phase_write'
    }

    if (($phaseKey -eq 'core.dism_mon_phase_init') -and ($totalReadBytes -ge 1MB)) {
        return 'core.dism_mon_phase_scan'
    }

    return $phaseKey
}

function Invoke-AIODismLiveMonitorLoop {
    param(
        [Parameter(Mandatory = $true)]
        [System.Diagnostics.Process]$Process,

        [Parameter(Mandatory = $true)]
        [psobject]$Session,

        [switch]$WaitForToolOnly,

        [Parameter(Mandatory = $false)]
        [int]$PollIntervalMs = 1000
    )

    if ($PollIntervalMs -lt 100) { $PollIntervalMs = 100 }
    if ($PollIntervalMs -gt 5000) { $PollIntervalMs = 5000 }

    $originalTitle = ''
    $canSetTitle = $false
    $titleWasModified = $false
    try {
        $originalTitle = [Console]::Title
        $canSetTitle = $true
    } catch {
        $canSetTitle = $false
    }

    $inlineActive = $false
    $inlineRow = -1
    $inlineUsesNextRow = $false
    $lastInlineText = ''
    $postPercentEmptyTicks = 0
    $suppressedForPercentRow = -1
    $dismissedPercentRow = -1
    $dismissedPercentText = ''
    $lastConsoleWidth = 0

    try {
        while (-not $Process.WaitForExit($PollIntervalMs)) {
            $newWarnings = Update-AIODismMonitorLogState -Session $Session
            if ($null -ne $newWarnings) {
                foreach ($w in $newWarnings) {
                    Write-AIODismMonLog -Level WARN -Message "DISM Monitor: $w"
                }
            }

            [void](Update-AIODismMonitorProcessMetrics -Session $Session -RootPid $Process.Id)
            $wimInfo = Get-AIODismMonitorWimSize -Session $Session
            $consoleState = Get-AIODismConsoleProgressState -MaxLines 8
            $effectivePhase = Resolve-AIODismEffectivePhase -Session $Session -ConsoleState $consoleState -WimInfo $wimInfo
            $Session.PhaseKey = $effectivePhase

            $elapsedTs = [DateTime]::UtcNow - [DateTime]$Session.StartTimeUtc
            if ($elapsedTs.TotalSeconds -lt 0.0) {
                $elapsedTs = [TimeSpan]::Zero
            }
            $elapsedText = [string]::Format(
                [System.Globalization.CultureInfo]::InvariantCulture,
                '{0:00}:{1:00}:{2:00}',
                [int][Math]::Floor($elapsedTs.TotalHours),
                $elapsedTs.Minutes,
                $elapsedTs.Seconds)

            $phaseLabel = Get-AIODismMonString -Key ([string]$Session.PhaseKey)
            $readText = Format-AIODismBytes -Bytes ([long]$Session.TotalReadBytes)
            $writeText = Format-AIODismBytes -Bytes ([long]$Session.TotalWriteBytes)
            $speedText = Format-AIODismSpeed -BytesPerSec ([double]$Session.SmoothedSpeedBps)
            $cpuInt = [int][Math]::Round([Math]::Max(0.0, [Math]::Min(100.0, [double]$Session.CpuPercent)))

            $wimSeg = ''
            if ($null -ne $wimInfo -and -not [string]::IsNullOrWhiteSpace([string]$wimInfo.Label)) {
                $wimSeg = Get-AIODismMonString -Key 'core.dism_mon_wim_seg' -FormatArgs @([string]$wimInfo.Label)
            }

            $warnSeg = ''
            if ($Session.HasLockedFileWarning) {
                $warnSeg = Get-AIODismMonString -Key 'core.dism_mon_lock_seg'
            } elseif ([int]$Session.WarningCount -gt 0) {
                $warnSeg = Get-AIODismMonString -Key 'core.dism_mon_warn_seg' -FormatArgs @([int]$Session.WarningCount)
            }

            if ($consoleState.Available) {
                $lastConsoleWidth = [int]$consoleState.BufferWidth
                $prevInlineActive = $inlineActive
                $prevInlineRow = $inlineRow
                $prevInlineText = $lastInlineText
                if ($inlineActive) {
                    $expectedInlineRow = if ($inlineUsesNextRow) { [int]$consoleState.CursorY + 1 } else { [int]$consoleState.CursorY }
                    if ($expectedInlineRow -ne $inlineRow) {
                        if (-not [string]::IsNullOrEmpty($lastInlineText)) {
                            try {
                                [void][AIODismMonitorNative]::CleanResidualInlineRows($lastInlineText, 10)
                            } catch {
                            }
                        }
                        $inlineActive = $false
                        $inlineRow = -1
                        $inlineUsesNextRow = $false
                        $lastInlineText = ''
                    }
                }

                if (-not $consoleState.HasPercent) {
                    $suppressedForPercentRow = -1
                    $dismissedPercentRow = -1
                    $dismissedPercentText = ''
                    $postPercentEmptyTicks = 0
                } elseif (($suppressedForPercentRow -ge 0 -or $dismissedPercentRow -lt $consoleState.PercentRow) -and
                    $consoleState.CursorY -gt $consoleState.PercentRow -and
                    $consoleState.CurrentLineEmpty) {
                    $dismissedPercentRow = [int]$consoleState.PercentRow
                    $dismissedPercentText = [string]$consoleState.PercentText
                    $suppressedForPercentRow = -1
                    $postPercentEmptyTicks = 1
                } elseif ($dismissedPercentRow -ge 0 -and
                    $consoleState.CursorY -gt $dismissedPercentRow -and
                    $consoleState.CurrentLineEmpty) {
                    $postPercentEmptyTicks++
                }

                $isDismissedPercent = $false
                if ($consoleState.HasPercent -and $dismissedPercentRow -ge 0 -and $consoleState.PercentRow -le $dismissedPercentRow) {
                    $isNewBarAtCursor = ($consoleState.PercentRow -eq $consoleState.CursorY -and
                        -not $consoleState.CurrentLineEmpty -and
                        [string]$consoleState.PercentText -ne $dismissedPercentText)
                    if ($isNewBarAtCursor) {
                        $dismissedPercentRow = -1
                        $dismissedPercentText = ''
                        $postPercentEmptyTicks = 0
                    } else {
                        $isDismissedPercent = $true
                    }
                }

                if ($consoleState.HasPercent -and -not $isDismissedPercent -and $consoleState.PercentRow -ge $suppressedForPercentRow) {
                    if ($prevInlineActive -and $prevInlineRow -eq $consoleState.PercentRow -and $consoleState.PercentEndCol -ge 0) {
                        try {
                            [void][AIODismMonitorNative]::ClearRowTail(
                                [int16]$consoleState.PercentRow,
                                [int16]$consoleState.PercentEndCol,
                                [int16]$consoleState.BufferWidth)
                        } catch {
                        }
                    }
                    if (-not [string]::IsNullOrEmpty($prevInlineText)) {
                        try {
                            [void][AIODismMonitorNative]::CleanResidualInlineRows($prevInlineText, 10)
                        } catch {
                        }
                    }
                    $inlineActive = $false
                    $inlineRow = -1
                    $inlineUsesNextRow = $false
                    $lastInlineText = ''
                    $postPercentEmptyTicks = 0
                    $suppressedForPercentRow = [int]$consoleState.PercentRow
                    $dismissedPercentRow = -1
                    $dismissedPercentText = ''

                    if ($canSetTitle) {
                        try {
                            $title = Get-AIODismMonString -Key 'core.dism_mon_title_percent' -FormatArgs @(
                                [string]$consoleState.PercentText,
                                $elapsedText,
                                $phaseLabel,
                                $speedText,
                                $cpuInt,
                                $wimSeg)
                            [Console]::Title = $title
                            $titleWasModified = $true
                        } catch {
                            $canSetTitle = $false
                        }
                    }
                } else {
                    if ($canSetTitle) {
                        try {
                            $title = Get-AIODismMonString -Key 'core.dism_mon_title_silent' -FormatArgs @(
                                $elapsedText,
                                $phaseLabel,
                                $speedText,
                                $cpuInt,
                                $wimSeg)
                            [Console]::Title = $title
                            $titleWasModified = $true
                        } catch {
                            $canSetTitle = $false
                        }
                    }

                    $debounceReady = ($dismissedPercentRow -lt 0 -or $postPercentEmptyTicks -ge 3)
                    $targetNextRow = [int]$consoleState.CursorY + 1
                    $hasNextRowRoom = ($targetNextRow -le [int]$consoleState.WindowBottom -and $targetNextRow -lt [int]$consoleState.BufferHeight)
                    $canDrawOnNextRow = ($suppressedForPercentRow -lt 0) -and
                        $debounceReady -and
                        ($consoleState.BufferWidth -gt 4) -and
                        $hasNextRowRoom -and
                        ($consoleState.NextLineEmpty -or ($inlineActive -and $inlineUsesNextRow -and $inlineRow -eq $targetNextRow))
                    $canDrawOnCurrentRow = ($suppressedForPercentRow -lt 0) -and
                        $debounceReady -and
                        ($consoleState.BufferWidth -gt 4) -and
                        (-not $hasNextRowRoom) -and
                        ($consoleState.CurrentLineEmpty -or ($inlineActive -and -not $inlineUsesNextRow -and $consoleState.CursorY -eq $inlineRow -and $consoleState.CursorX -eq 0))

                    if ($canDrawOnNextRow -or $canDrawOnCurrentRow) {
                        $statusLine = Get-AIODismMonString -Key 'core.dism_mon_status_line' -FormatArgs @(
                            $elapsedText,
                            $phaseLabel,
                            $readText,
                            $writeText,
                            $speedText,
                            $cpuInt,
                            $wimSeg,
                            $warnSeg)
                        $maxLen = [Math]::Max(1, [int]$consoleState.BufferWidth - 1)
                        if ($statusLine.Length -gt $maxLen) {
                            $statusLine = $statusLine.Substring(0, $maxLen)
                        } else {
                            $statusLine = $statusLine.PadRight($maxLen, ' ')
                        }
                        if ($canDrawOnNextRow) {
                            try {
                                if ([AIODismMonitorNative]::WriteRowText([int16]$targetNextRow, $statusLine, [int16]$consoleState.BufferWidth)) {
                                    $inlineActive = $true
                                    $inlineRow = $targetNextRow
                                    $inlineUsesNextRow = $true
                                    $lastInlineText = $statusLine.TrimEnd()
                                }
                            } catch {
                                $inlineActive = $false
                                $inlineRow = -1
                                $inlineUsesNextRow = $false
                            }
                        } else {
                            try {
                                [Console]::Write("`r" + $statusLine + "`r")
                                $inlineActive = $true
                                $inlineRow = [int]$consoleState.CursorY
                                $inlineUsesNextRow = $false
                                $lastInlineText = $statusLine.TrimEnd()
                            } catch {
                                $inlineActive = $false
                                $inlineRow = -1
                                $inlineUsesNextRow = $false
                            }
                        }
                    }
                }
            } elseif ($canSetTitle) {
                try {
                    $title = Get-AIODismMonString -Key 'core.dism_mon_title_silent' -FormatArgs @(
                        $elapsedText,
                        $phaseLabel,
                        $speedText,
                        $cpuInt,
                        $wimSeg)
                    [Console]::Title = $title
                    $titleWasModified = $true
                } catch {
                    $canSetTitle = $false
                }
            }
        }
    } finally {
        if (-not [string]::IsNullOrEmpty($lastInlineText)) {
            try {
                [void][AIODismMonitorNative]::CleanResidualInlineRows($lastInlineText, 10)
            } catch {
            }
        }
        if ($inlineActive -and -not $inlineUsesNextRow -and $lastConsoleWidth -gt 1) {
            try {
                $postState = Get-AIODismConsoleProgressState -MaxLines 3
                $overwrittenByBar = ($postState.Available -and $postState.HasPercent -and $postState.PercentRow -eq $inlineRow)
                if (-not $overwrittenByBar -and $postState.Available -and $postState.CursorY -eq $inlineRow) {
                    $clearLen = [Math]::Max(1, $lastConsoleWidth - 1)
                    [Console]::Write("`r" + (' ' * $clearLen) + "`r")
                }
            } catch {
            }
        }
        if ($titleWasModified) {
            try {
                [Console]::Title = $originalTitle
            } catch {
            }
        }
    }

    $totalElapsed = [DateTime]::UtcNow - [DateTime]$Session.StartTimeUtc
    if ($totalElapsed.TotalSeconds -lt 0.0) {
        $totalElapsed = [TimeSpan]::Zero
    }

    return [pscustomobject]@{
        Elapsed              = $totalElapsed
        WarningCount         = [int]$Session.WarningCount
        HasLockedFileWarning = [bool]$Session.HasLockedFileWarning
        LastWarning          = [string]$Session.LastWarning
        TotalReadBytes       = [long]$Session.TotalReadBytes
        TotalWriteBytes      = [long]$Session.TotalWriteBytes
        PeakWimBytes         = [long]$Session.PeakWimBytes
        LastPhaseKey         = [string]$Session.PhaseKey
    }
}

function Complete-AIODismMonitorSession {
    param(
        [Parameter(Mandatory = $false)]
        [psobject]$Session,

        [Parameter(Mandatory = $false)]
        [int]$ExitCode = -1
    )

    if ($null -eq $Session) {
        return
    }

    try {
        $remainingWarnings = Update-AIODismMonitorLogState -Session $Session -FlushPartial
        if ($null -ne $remainingWarnings) {
            foreach ($w in $remainingWarnings) {
                Write-AIODismMonLog -Level WARN -Message "DISM Monitor: $w"
            }
        }
    } catch {
    }

    if ($ExitCode -ne 0 -or [int]$Session.WarningCount -gt 0) {
        $detail = if (-not [string]::IsNullOrWhiteSpace([string]$Session.LastWarning)) {
            " | LastWarning=$($Session.LastWarning)"
        } else {
            ''
        }
        Write-AIODismMonLog -Level WARN -Message ("DISM Monitor summary: ExitCode={0} Warnings={1} LockedFile={2}{3}" -f $ExitCode, [int]$Session.WarningCount, [bool]$Session.HasLockedFileWarning, $detail)
    }

    if ($Session.OwnsLogFile -eq $true -and -not [string]::IsNullOrWhiteSpace([string]$Session.LogPath)) {
        try {
            if (Test-Path -LiteralPath $Session.LogPath -PathType Leaf) {
                Remove-Item -LiteralPath $Session.LogPath -Force -ErrorAction SilentlyContinue
            }
        } catch {
        }
    }
}
