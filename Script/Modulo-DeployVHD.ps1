# =================================================================
#  Modulo-DeployVHD
#
#  CONTENIDO   : Show-Deploy-To-VHD-GUI
#  DEPENDENCIAS DEL NUCLEO (heredadas via dot-source):
#    - Write-Log   : registro de eventos
#  CARGA       : . "$PSScriptRoot\Modulo-DeployVHD.ps1"
#
#  NOTA: Esta funcion NO requiere imagen montada ($Script:IMAGE_MOUNTED).
#  Opera directamente sobre imagenes WIM/ESD y conjuntos SWM y discos del
#  sistema host. Reutiliza las comprobaciones de identidad y publicacion de Modulo-Montaje.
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

# Lectura de cabeceras SWM en modo consulta; sin dependencia del modulo de conversion.
function Get-AIODeployWimContainerInfo {
    param([string]$Path)
    if (-not ('AIODeployWimContainerV1' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
public static class AIODeployWimContainerV1 {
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
    [AIODeployWimContainerV1]::Read([IO.Path]::GetFullPath($Path))
}

function Get-AIODeploySwmSet {
    param([string]$FirstPart)
    $first = Get-Item -LiteralPath $FirstPart -Force -ErrorAction Stop
    if ($first.Extension -ine '.swm') { throw (Get-AIOString 'errors.e583') }
    $info = Get-AIODeployWimContainerInfo -Path $first.FullName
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
        $part = Get-AIODeployWimContainerInfo -Path $file.FullName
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

function Get-AIOSelectedExternalDisk {
    param($Selected)
    if (-not $Selected.UniqueId) { throw (Get-AIOString 'errors.e059') }
    $matchesById = @(Get-Disk -UniqueId $Selected.UniqueId -ErrorAction Stop)
    $hostPart = Get-Partition -DriveLetter $env:SystemDrive[0] -ErrorAction Stop
    if ($null -eq $hostPart.DiskNumber -or $matchesById.Count -ne 1) { throw (Get-AIOString 'errors.e122') }
    $disk = $matchesById[0]
    if ($disk.Number -ne $Selected.Number -or $disk.UniqueId -ne $Selected.UniqueId -or
        $disk.Size -ne $Selected.Size -or $disk.BusType -ne $Selected.BusType -or
        $disk.IsBoot -ne $false -or $disk.IsSystem -ne $false -or $disk.IsOffline -ne $false -or
        $disk.Number -eq $hostPart.DiskNumber -or $disk.BusType -notin @('USB','SD','1394')) {
        throw (Get-AIOString 'errors.e015')
    }
    return $disk
}

function Assert-AIODeployFileOutsideDisk {
    param([string]$File,$Target,[hashtable]$Seen)
    $identity = Get-AIOFileIdentity $File
    if ($Seen[$identity.Path] -eq 'Verified') { return }
    if ($Seen[$identity.Path] -eq 'Checking') { throw (Get-AIOString 'errors.e056') }
    $Seen[$identity.Path] = 'Checking'
    if ($identity.Path -notmatch '^(\\\\\?\\Volume\{[0-9a-f-]+\}\\)') {
        throw (Get-AIOString 'errors.e519' -FormatArgs @($File))
    }
    $volume = @(Get-Volume -Path $Matches[1] -ErrorAction Stop)
    if ($volume.Count -ne 1) { throw (Get-AIOString 'errors.e611' -FormatArgs @($File)) }
    if ($volume[0].DriveType -eq 'CD-ROM') {
        $image = @(Get-DiskImage -Volume $volume[0] -ErrorAction Stop)
        if ($image.Count -ne 1 -or -not $image[0].ImagePath) { throw (Get-AIOString 'errors.e495' -FormatArgs @($File)) }
        Assert-AIODeployFileOutsideDisk $image[0].ImagePath $Target $Seen
        $Seen[$identity.Path] = 'Verified'
        return
    }
    $parts = @(Get-Partition -Volume $volume[0] -ErrorAction Stop)
    if ($parts.Count -ne 1) { throw (Get-AIOString 'errors.e518' -FormatArgs @($File)) }
    $disk = Get-Disk -Number $parts[0].DiskNumber -ErrorAction Stop
    if ($disk.Number -eq $Target.Number -or $disk.UniqueId -eq $Target.UniqueId) {
        throw (Get-AIOString 'errors.e331' -FormatArgs @($File))
    }
    if ($disk.BusType -eq 'File Backed Virtual' -or $disk.BusType -eq 'FileBackedVirtual') {
        $vhd = Get-VHD -DiskNumber $disk.Number -ErrorAction Stop
        if (-not $vhd.Path) { throw (Get-AIOString 'errors.e025') }
        $parents = @{}
        while ($vhd) {
            if (-not $vhd.Path -or $parents.ContainsKey($vhd.Path)) { throw (Get-AIOString 'errors.e013') }
            $parents[$vhd.Path] = $true
            Assert-AIODeployFileOutsideDisk $vhd.Path $Target $Seen
            if (-not $vhd.ParentPath) { break }
            $vhd = Get-VHD -Path $vhd.ParentPath -ErrorAction Stop
        }
    } elseif ($disk.BusType -notin @('ATA','SATA','NVMe','USB','SD','1394','SCSI','SAS','MMC','iSCSI','ATAPI','Fibre Channel')) {
        throw (Get-AIOString 'errors.e512' -FormatArgs @($File, ($disk.BusType)))
    }
    $Seen[$identity.Path] = 'Verified'
}

function Assert-AIODeployPartitionLetter {
    param([string]$Letter,[string]$DiskId,[int]$PartitionNumber)
    $partition = Get-Partition -DriveLetter $Letter[0] -ErrorAction Stop
    $disk = Get-Disk -Number $partition.DiskNumber -ErrorAction Stop
    if (-not $DiskId -or $disk.UniqueId -ne $DiskId -or $partition.PartitionNumber -ne $PartitionNumber -or
        $disk.IsBoot -ne $false -or $disk.IsSystem -ne $false) { throw (Get-AIOString 'errors.e274' -FormatArgs @($Letter)) }
}

function Assert-AIODeploySource {
    param([string]$Path,[int]$Index,$Target)
    $image = Get-WindowsImage -ImagePath $Path -Index $Index -ErrorAction Stop
    if ($image.ImageIndex -ne $Index) { throw (Get-AIOString 'errors.e133') }
    $files = @($Path)
    if ([IO.Path]::GetExtension($Path) -ieq '.swm') {
        $set = Get-AIODeploySwmSet -FirstPart $Path
        $files = @($set.Files | ForEach-Object { $_.FullName })
    }
    if ($Target) {
        $seen = @{}
        foreach ($file in $files) { Assert-AIODeployFileOutsideDisk $file $Target $seen }
    }
}

function Format-AIODeployElapsedTime {
    param([TimeSpan]$Elapsed)
    # Horas acumuladas: no volver a 00 al superar un dia de despliegue.
    return ('{0:00}:{1:00}:{2:00}' -f [math]::Floor($Elapsed.TotalHours), $Elapsed.Minutes, $Elapsed.Seconds)
}

function Assert-AIODeployNotCancelled {
    param([hashtable]$State)
    if ($State -and $State.CancelRequested) {
        throw [OperationCanceledException]::new((Get-AIOString 'errors.e058'))
    }
}

function Assert-AIODeployVhdTargetWritable {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return }

    if (Get-Command 'Get-VHD' -ErrorAction SilentlyContinue) {
        try {
            $existingVhd = Get-VHD -Path $Path -ErrorAction SilentlyContinue
            if ($existingVhd -and $existingVhd.Attached) {
                throw (Get-AIOString 'deployvhd.err_vhd_attached' -FormatArgs @($Path))
            }
        } catch {
            if ($_.Exception.Message -eq (Get-AIOString 'deployvhd.err_vhd_attached' -FormatArgs @($Path))) {
                throw
            }
        }
    }

    $stream = $null
    try {
        $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch {
        $inner = $_.Exception
        while ($inner -is [System.Management.Automation.MethodInvocationException] -and $inner.InnerException) {
            $inner = $inner.InnerException
        }
        $isSharingLock = ($inner -is [System.IO.IOException]) -and (
            $inner.HResult -eq -2147024864 -or
            $inner.HResult -eq -2147024863 -or
            $inner.Message -match 'being used by another process|siendo utilizado en otro proceso|sharing violation|infracci[oó]n de uso compartido'
        )
        if ($isSharingLock) {
            throw (Get-AIOString 'deployvhd.err_vhd_in_use' -FormatArgs @($Path))
        }
        if ($inner -is [System.UnauthorizedAccessException]) {
            throw (Get-AIOString 'deployvhd.err_vhd_access_denied' -FormatArgs @($Path, $inner.Message))
        }
        throw $inner
    } finally {
        if ($stream) { $stream.Dispose() }
    }
}

function Wait-AIODeployVhdReleased {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$TimeoutSeconds = 10
    )
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $hasGetVhd = [bool](Get-Command 'Get-VHD' -ErrorAction SilentlyContinue)
    $deadline = [DateTime]::UtcNow.AddSeconds([Math]::Max(1, $TimeoutSeconds))
    while ([DateTime]::UtcNow -lt $deadline) {
        $stillAttached = $false
        if ($hasGetVhd) {
            try {
                $vhdInfo = Get-VHD -Path $Path -ErrorAction SilentlyContinue
                if ($vhdInfo -and $vhdInfo.Attached) { $stillAttached = $true }
            } catch { }
        }
        if (-not $stillAttached) {
            $probe = $null
            try {
                $probe = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
                return
            } catch {
            } finally {
                if ($probe) { $probe.Dispose() }
            }
        }
        [GC]::Collect()
        [GC]::WaitForPendingFinalizers()
        Start-Sleep -Milliseconds 400
    }
}

function Remove-AIODeployPartialVhd {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $vhd = Get-VHD -Path $Path -ErrorAction Stop
    if ($vhd.Attached) {
        Dismount-VHD -Path $Path -ErrorAction Stop
        Wait-AIODeployVhdReleased -Path $Path -TimeoutSeconds 6
        $vhd = Get-VHD -Path $Path -ErrorAction Stop
    } else {
        Wait-AIODeployVhdReleased -Path $Path -TimeoutSeconds 3
    }
    if ($vhd.Attached) { throw (Get-AIOString 'errors.e085' -FormatArgs @($Path)) }
    Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
}

function Assert-AIODeployPartitionLayoutFits {
    param(
        [Parameter(Mandatory = $true)][long]$DiskSizeBytes,
        [Parameter(Mandatory = $true)][bool]$IsGpt,
        [Parameter(Mandatory = $true)][int]$BootMB,
        [Parameter(Mandatory = $true)][int]$MsrMB,
        [Parameter(Mandatory = $true)][int]$RecoveryMB,
        [long]$MinOsBytes = 1GB
    )
    if ($DiskSizeBytes -le 0) {
        throw (Get-AIOString 'deployvhd.err_invalid_disk_size' $DiskSizeBytes)
    }
    if ($BootMB -le 0 -or $MsrMB -lt 0 -or $RecoveryMB -lt 0) {
        throw (Get-AIOString 'deployvhd.err_invalid_part_sizes' $BootMB $MsrMB $RecoveryMB)
    }
    $bootBytes = [long]$BootMB * 1MB
    $msrBytes  = if ($IsGpt -and $MsrMB -gt 0) { [long]$MsrMB * 1MB } else { 0L }
    $recBytes  = if ($RecoveryMB -gt 0) { ([long]$RecoveryMB * 1MB) + 10MB } else { 0L }
    $overheadBytes = 16MB
    $minRequired = $bootBytes + $msrBytes + $recBytes + $overheadBytes + $MinOsBytes
    if ($DiskSizeBytes -lt $minRequired) {
        $availGB = [math]::Round($DiskSizeBytes / 1GB, 2)
        $reqGB   = [math]::Round($minRequired / 1GB, 2)
        $scheme  = if ($IsGpt) { 'GPT' } else { 'MBR' }
        throw (Get-AIOString 'deployvhd.err_disk_too_small' $availGB $scheme $BootMB $(if ($IsGpt) { $MsrMB } else { 0 }) $RecoveryMB $reqGB)
    }
}

function Show-Deploy-To-VHD-GUI {

    # ------------------------------------------------------------------
    # 1. Verificacion de requisitos del modulo Storage
    # ------------------------------------------------------------------
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing

    if (-not (Get-Command "Initialize-Disk" -ErrorAction SilentlyContinue)) {
        [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOString 'deployvhd.err_storage_module'), (Get-AIOString 'common.error_title'), 'OK', 'Error')
        return
    }

    $script:isDeploying = $false
    $deployState = @{ CancelRequested = $false }
    $CheckDeployCancellation = {
        # Atender el boton solo entre operaciones, nunca desmontar mientras
        # Storage, DISM o BCDBOOT sigan escribiendo en el destino.
        [System.Windows.Forms.Application]::DoEvents()
        Assert-AIODeployNotCancelled $deployState
    }

    # Los lectores nativos drenan ambos canales en segundo plano. Solo el hilo
    # de WinForms actualiza los controles; no se ejecutan scriptblocks en esos hilos.
    if (-not ('AIODeployNativeReader' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Diagnostics;

public sealed class AIODeployNativeReader : IDisposable {
    private readonly Process process;
    public readonly ConcurrentQueue<string> Output = new ConcurrentQueue<string>();
    public readonly ConcurrentQueue<string> Error = new ConcurrentQueue<string>();

    public AIODeployNativeReader(string fileName, string arguments) {
        process = new Process();
        process.StartInfo = new ProcessStartInfo {
            FileName = fileName, Arguments = arguments,
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardOutput = true, RedirectStandardError = true
        };
        process.OutputDataReceived += (sender, args) => {
            if (args.Data != null) Output.Enqueue(args.Data);
        };
        process.ErrorDataReceived += (sender, args) => {
            if (args.Data != null) Error.Enqueue(args.Data);
        };
    }

    public void Start() {
        if (!process.Start()) throw new InvalidOperationException("No se pudo iniciar el proceso.");
        process.BeginOutputReadLine();
        process.BeginErrorReadLine();
    }
    public bool HasExited { get { return process.HasExited; } }
    public int ExitCode { get { return process.ExitCode; } }
    public void WaitForExit() { process.WaitForExit(); }
    public void Dispose() { process.Dispose(); }
}
'@
    }

    function Invoke-AIODeployNativeProcess {
        param([string]$FileName, [string]$Arguments, [scriptblock]$OnPercent)

        & $CheckDeployCancellation
        $reader = New-Object AIODeployNativeReader($FileName, $Arguments)
        $started = $false
        $lastPercent = -1.0
        $tail = New-Object System.Collections.Generic.List[string]
        try {
            try {
                $reader.Start()
            } catch [System.InvalidOperationException] {
                if ($_.Exception.Message -eq 'No se pudo iniciar el proceso.') {
                    throw (Get-AIOString 'deployvhd.err_proc_start' $FileName)
                }
                throw
            }
            $started = $true
            do {
                $exited = $reader.HasExited
                # WaitForExit sin timeout tambien termina las entregas asincronas.
                if ($exited) { $reader.WaitForExit() }
                $line = $null
                while ($reader.Output.TryDequeue([ref]$line)) {
                    if ($OnPercent) {
                        foreach ($match in [regex]::Matches($line, '(?<![\d.,])(?<percent>\d{1,3}(?:[.,]\d+)?)\s*%')) {
                            $percent = [double]::Parse($match.Groups['percent'].Value.Replace(',', '.'), [System.Globalization.CultureInfo]::InvariantCulture)
                            if ($percent -ge 0 -and $percent -le 100 -and $percent -gt $lastPercent) {
                                $lastPercent = $percent
                                & $OnPercent $percent
                            }
                        }
                    }
                    if (-not [string]::IsNullOrWhiteSpace($line)) {
                        [void]$tail.Add($line)
                        if ($tail.Count -gt 20) { $tail.RemoveAt(0) }
                    }
                }
                while ($reader.Error.TryDequeue([ref]$line)) {
                    if (-not [string]::IsNullOrWhiteSpace($line)) {
                        [void]$tail.Add($line)
                        if ($tail.Count -gt 20) { $tail.RemoveAt(0) }
                    }
                }
                [System.Windows.Forms.Application]::DoEvents()
                if (-not $exited) { Start-Sleep -Milliseconds 100 }
            } while (-not $exited)

            $exitCode = [int]$reader.ExitCode
            if ($exitCode -ne 0 -and $tail.Count -gt 0) {
                Write-Log -LogLevel ERROR -Message ("DEPLOY: {0} devolvio {1}: {2}" -f $FileName, $exitCode, ($tail -join ' | '))
            }
            # Cancelacion cooperativa: esperar la salida real del proceso antes
            # de lanzar la excepcion que inicia la limpieza del destino.
            & $CheckDeployCancellation
            return $exitCode
        } finally {
            # Nunca entregar el control a la limpieza mientras DISM siga escribiendo.
            if ($started) { $reader.WaitForExit() }
            $reader.Dispose()
        }
    }

    # ------------------------------------------------------------------
    # 2. Construccion del formulario
    # ------------------------------------------------------------------
    $form                 = New-Object System.Windows.Forms.Form
    $form.Text            = Get-AIOString 'deployvhd.form_title'
    $form.Size            = New-Object System.Drawing.Size(720, 680)
    $form.StartPosition   = "CenterScreen"
    $form.BackColor       = [System.Drawing.Color]::FromArgb(30, 30, 30)
    $form.ForeColor       = [System.Drawing.Color]::White
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox     = $false

    # --- Grupo 1: Imagen de Origen ---
    $grpSource           = New-Object System.Windows.Forms.GroupBox
    $grpSource.Text      = Get-AIOString 'deployvhd.grp_source'
    $grpSource.Location  = New-Object System.Drawing.Point(20, 15)
    $grpSource.Size      = New-Object System.Drawing.Size(660, 120)
    $grpSource.ForeColor = [System.Drawing.Color]::Cyan
    $form.Controls.Add($grpSource)

    $txtWim           = New-Object System.Windows.Forms.TextBox
    $txtWim.Location  = "20, 25"
    $txtWim.Size      = "540, 23"
    $txtWim.ReadOnly  = $true
    $txtWim.BackColor = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $txtWim.ForeColor = [System.Drawing.Color]::White
    $grpSource.Controls.Add($txtWim)

    $btnBrowseWim           = New-Object System.Windows.Forms.Button
    $btnBrowseWim.Text      = "..."
    $btnBrowseWim.Location  = "570, 24"
    $btnBrowseWim.Size      = "70, 25"
    $btnBrowseWim.BackColor = [System.Drawing.Color]::Silver
    $btnBrowseWim.FlatStyle = "Flat"
    $grpSource.Controls.Add($btnBrowseWim)

    $lblIdx           = New-Object System.Windows.Forms.Label
    $lblIdx.Text      = Get-AIOString 'deployvhd.lbl_idx'
    $lblIdx.Location  = "20, 60"
    $lblIdx.AutoSize  = $true
    $lblIdx.ForeColor = [System.Drawing.Color]::Silver
    $grpSource.Controls.Add($lblIdx)

    $cmbIndex               = New-Object System.Windows.Forms.ComboBox
    $cmbIndex.Location      = "20, 80"
    $cmbIndex.Size          = "620, 25"
    $cmbIndex.DropDownStyle = "DropDownList"
    $cmbIndex.BackColor     = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $cmbIndex.ForeColor     = [System.Drawing.Color]::White
    $grpSource.Controls.Add($cmbIndex)

    # --- Grupo 2: Tipo de Destino ---
    $grpTargetMode           = New-Object System.Windows.Forms.GroupBox
    $grpTargetMode.Text      = Get-AIOString 'deployvhd.grp_target_mode'
    $grpTargetMode.Location  = "20, 140"
    $grpTargetMode.Size      = "660, 55"
    $grpTargetMode.ForeColor = [System.Drawing.Color]::Yellow
    $form.Controls.Add($grpTargetMode)

    $radVhd           = New-Object System.Windows.Forms.RadioButton
    $radVhd.Text      = Get-AIOString 'deployvhd.rad_vhd'
    $radVhd.Location  = "20, 22"
    $radVhd.AutoSize  = $true
    $radVhd.Checked   = $true
    $radVhd.ForeColor = [System.Drawing.Color]::White
    $grpTargetMode.Controls.Add($radVhd)

    $radPhysical           = New-Object System.Windows.Forms.RadioButton
    $radPhysical.Text      = Get-AIOString 'deployvhd.rad_physical'
    $radPhysical.Location  = "250, 22"
    $radPhysical.AutoSize  = $true
    $radPhysical.ForeColor = [System.Drawing.Color]::White
    $grpTargetMode.Controls.Add($radPhysical)

    # --- Grupo 3: Configuracion de Disco y Particiones ---
    $grpDest           = New-Object System.Windows.Forms.GroupBox
    $grpDest.Text      = Get-AIOString 'deployvhd.grp_dest'
    $grpDest.Location  = "20, 205"
    $grpDest.Size      = "660, 220"
    $grpDest.ForeColor = [System.Drawing.Color]::Orange
    $form.Controls.Add($grpDest)

    # Controles VHD
    $lblVhdPath           = New-Object System.Windows.Forms.Label
    $lblVhdPath.Text      = Get-AIOString 'deployvhd.lbl_vhd_path'
    $lblVhdPath.Location  = "20, 25"
    $lblVhdPath.AutoSize  = $true
    $lblVhdPath.ForeColor = [System.Drawing.Color]::Silver
    $grpDest.Controls.Add($lblVhdPath)

    $txtVhd           = New-Object System.Windows.Forms.TextBox
    $txtVhd.Location  = "20, 45"
    $txtVhd.Size      = "540, 23"
    $txtVhd.ReadOnly  = $true
    $txtVhd.BackColor = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $txtVhd.ForeColor = [System.Drawing.Color]::White
    $grpDest.Controls.Add($txtVhd)

    $btnBrowseVhd           = New-Object System.Windows.Forms.Button
    $btnBrowseVhd.Text      = Get-AIOString 'deployvhd.btn_save'
    $btnBrowseVhd.Location  = "570, 44"
    $btnBrowseVhd.Size      = "70, 25"
    $btnBrowseVhd.BackColor = [System.Drawing.Color]::Silver
    $btnBrowseVhd.FlatStyle = "Flat"
    $grpDest.Controls.Add($btnBrowseVhd)

    $lblSize          = New-Object System.Windows.Forms.Label
    $lblSize.Text     = Get-AIOString 'deployvhd.lbl_size'
    $lblSize.Location = "20, 85"
    $lblSize.AutoSize = $true
    $grpDest.Controls.Add($lblSize)

    $numSize          = New-Object System.Windows.Forms.NumericUpDown
    $numSize.Location = "140, 83"
    $numSize.Size     = "80, 25"
    $numSize.Minimum  = 40
    $numSize.Maximum  = 10000
    $numSize.Value    = 64
    $grpDest.Controls.Add($numSize)

    $chkDynamic          = New-Object System.Windows.Forms.CheckBox
    $chkDynamic.Text     = Get-AIOString 'deployvhd.chk_dynamic'
    $chkDynamic.Location = "250, 85"
    $chkDynamic.AutoSize = $true
    $chkDynamic.Checked  = $true
    $grpDest.Controls.Add($chkDynamic)

    # Controles Disco Fisico (ocultos por defecto)
    $lblPhysicalDisk           = New-Object System.Windows.Forms.Label
    $lblPhysicalDisk.Text      = Get-AIOString 'deployvhd.lbl_physical_disk'
    $lblPhysicalDisk.Location  = "20, 25"
    $lblPhysicalDisk.AutoSize  = $true
    $lblPhysicalDisk.ForeColor = [System.Drawing.Color]::Silver
    $lblPhysicalDisk.Visible   = $false
    $grpDest.Controls.Add($lblPhysicalDisk)

    $cmbDisks               = New-Object System.Windows.Forms.ComboBox
    $cmbDisks.Location      = "20, 45"
    $cmbDisks.Size          = "450, 25"
    $cmbDisks.DropDownStyle = "DropDownList"
    $cmbDisks.BackColor     = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $cmbDisks.ForeColor     = [System.Drawing.Color]::White
    $cmbDisks.Visible       = $false
    $grpDest.Controls.Add($cmbDisks)

    $btnRefreshDisks           = New-Object System.Windows.Forms.Button
    $btnRefreshDisks.Text      = Get-AIOString 'deployvhd.btn_refresh_disks'
    $btnRefreshDisks.Location  = "480, 44"
    $btnRefreshDisks.Size      = "160, 25"
    $btnRefreshDisks.BackColor = [System.Drawing.Color]::DodgerBlue
    $btnRefreshDisks.FlatStyle = "Flat"
    $btnRefreshDisks.Visible   = $false
    $grpDest.Controls.Add($btnRefreshDisks)

    # Controles comunes — tamaños de particiones
    $chkUEFI           = New-Object System.Windows.Forms.CheckBox
    $chkUEFI.Text      = Get-AIOString 'deployvhd.chk_uefi'
    $chkUEFI.Location  = "420, 85"
    $chkUEFI.AutoSize  = $true
    $chkUEFI.Checked   = $true
    $chkUEFI.ForeColor = [System.Drawing.Color]::LightGreen
    $grpDest.Controls.Add($chkUEFI)

    $lblPartInfo           = New-Object System.Windows.Forms.Label
    $lblPartInfo.Text      = Get-AIOString 'deployvhd.lbl_part_info'
    $lblPartInfo.Location  = "20, 125"
    $lblPartInfo.AutoSize  = $true
    $lblPartInfo.ForeColor = [System.Drawing.Color]::Silver
    $grpDest.Controls.Add($lblPartInfo)

    $lblEfiSize          = New-Object System.Windows.Forms.Label
    $lblEfiSize.Text     = Get-AIOString 'deployvhd.lbl_efi_size'
    $lblEfiSize.Location = "20, 155"
    $lblEfiSize.AutoSize = $true
    $grpDest.Controls.Add($lblEfiSize)

    $numEfiSize          = New-Object System.Windows.Forms.NumericUpDown
    $numEfiSize.Location = "140, 153"
    $numEfiSize.Size     = "80, 25"
    $numEfiSize.Minimum  = 100
    $numEfiSize.Maximum  = 2000
    $numEfiSize.Value    = 260
    $grpDest.Controls.Add($numEfiSize)

    $lblMsrSize          = New-Object System.Windows.Forms.Label
    $lblMsrSize.Text     = Get-AIOString 'deployvhd.lbl_msr_size'
    $lblMsrSize.Location = "250, 155"
    $lblMsrSize.AutoSize = $true
    $grpDest.Controls.Add($lblMsrSize)

    $numMsrSize          = New-Object System.Windows.Forms.NumericUpDown
    $numMsrSize.Location = "330, 153"
    $numMsrSize.Size     = "80, 25"
    $numMsrSize.Minimum  = 0
    $numMsrSize.Maximum  = 500
    $numMsrSize.Value    = 16
    $grpDest.Controls.Add($numMsrSize)

    $lblRecSize           = New-Object System.Windows.Forms.Label
    $lblRecSize.Text     = Get-AIOString 'deployvhd.lbl_rec_size'
    $lblRecSize.Location  = "430, 155"
    $lblRecSize.AutoSize  = $true
    $lblRecSize.ForeColor = [System.Drawing.Color]::White
    $grpDest.Controls.Add($lblRecSize)

    $numRecSize          = New-Object System.Windows.Forms.NumericUpDown
    $numRecSize.Location = "520, 153"
    $numRecSize.Size     = "80, 25"
    $numRecSize.Minimum  = 0
    $numRecSize.Maximum  = 5000
    $numRecSize.Value    = 1024
    $grpDest.Controls.Add($numRecSize)

    # Compact OS se aplica a Windows dentro del destino (VHD o disco fisico).
    $chkCompactOS           = New-Object System.Windows.Forms.CheckBox
    $chkCompactOS.Text      = Get-AIOString 'deployvhd.chk_compact_os'
    $chkCompactOS.Location  = "20, 187"
    $chkCompactOS.AutoSize  = $true
    $chkCompactOS.Checked   = $false
    $chkCompactOS.ForeColor = [System.Drawing.Color]::LightGreen
    $grpDest.Controls.Add($chkCompactOS)

    # Etiqueta de estado y boton principal
    $lblStatus           = New-Object System.Windows.Forms.Label
    $lblStatus.Text      = Get-AIOString 'deployvhd.status_waiting'
    $lblStatus.Location  = "20, 438"
    $lblStatus.Size      = "660, 36"
    $lblStatus.AutoSize  = $false
    $lblStatus.ForeColor = [System.Drawing.Color]::Yellow
    $form.Controls.Add($lblStatus)

    $ownedFonts = New-Object 'System.Collections.Generic.List[System.Drawing.Font]'

    $btnDeploy           = New-Object System.Windows.Forms.Button
    $btnDeploy.Text      = Get-AIOString 'deployvhd.btn_deploy'
    $btnDeploy.Location  = "20, 586"
    $btnDeploy.Size      = "300, 40"
    $btnDeploy.BackColor = [System.Drawing.Color]::SeaGreen
    $btnDeploy.ForeColor = [System.Drawing.Color]::White
    $btnDeploy.FlatStyle = "Flat"
    $btnDeployFont       = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
    $ownedFonts.Add($btnDeployFont)
    $btnDeploy.Font      = $btnDeployFont
    $form.Controls.Add($btnDeploy)

    $btnCancel           = New-Object System.Windows.Forms.Button
    $btnCancel.Text      = Get-AIOString 'deployvhd.btn_cancel'
    $btnCancel.Location  = "500, 586"
    $btnCancel.Size      = "180, 40"
    $btnCancel.BackColor = [System.Drawing.Color]::Firebrick
    $btnCancel.ForeColor = [System.Drawing.Color]::White
    $btnCancel.FlatStyle = "Flat"
    $btnCancelFont       = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
    $ownedFonts.Add($btnCancelFont)
    $btnCancel.Font      = $btnCancelFont
    $btnCancel.Enabled   = $false
    $form.Controls.Add($btnCancel)

    $lblDeployProgress           = New-Object System.Windows.Forms.Label
    $lblDeployProgress.Text      = Get-AIOString 'deployvhd.progress_initial'
    $lblDeployProgress.Location  = "20, 478"
    $lblDeployProgress.Size      = "660, 20"
    $lblDeployProgress.ForeColor = [System.Drawing.Color]::Silver
    $form.Controls.Add($lblDeployProgress)

    # La barra general representa etapas discretas. Un Panel evita la animacion
    # del ProgressBar nativo, que puede seguir avanzando durante la etapa siguiente.
    $progressDeploy          = New-Object System.Windows.Forms.Panel
    $progressDeploy.Location = "20, 502"
    $progressDeploy.Size     = "660, 18"
    $progressDeploy.BorderStyle = "FixedSingle"
    $progressDeploy.BackColor = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $form.Controls.Add($progressDeploy)

    $progressDeployFill = New-Object System.Windows.Forms.Panel
    $progressDeployFill.Location = "0, 0"
    $progressDeployFill.Size = New-Object System.Drawing.Size(0, $progressDeploy.ClientSize.Height)
    $progressDeployFill.BackColor = [System.Drawing.Color]::LightGreen
    $progressDeploy.Controls.Add($progressDeployFill)

    $lblImageProgress           = New-Object System.Windows.Forms.Label
    $lblImageProgress.Text      = Get-AIOString 'deployvhd.img_progress_idle'
    $lblImageProgress.Location  = "20, 530"
    $lblImageProgress.Size      = "660, 20"
    $lblImageProgress.ForeColor = [System.Drawing.Color]::Silver
    $form.Controls.Add($lblImageProgress)

    $progressImage          = New-Object System.Windows.Forms.ProgressBar
    $progressImage.Location = "20, 554"
    $progressImage.Size     = "660, 14"
    $progressImage.Style    = "Continuous"
    $progressImage.Minimum  = 0
    $progressImage.Maximum  = 1000
    $progressImage.Value    = 0
    $form.Controls.Add($progressImage)

    # Stopwatch conserva el tiempo real aunque Storage bloquee temporalmente
    # la GUI. El Timer solo refresca porcentaje y tiempo en el hilo WinForms.
    $deployWatch = New-Object System.Diagnostics.Stopwatch
    $deployProgress = @{ Completed = 0; Total = 6; Caption = (Get-AIOString 'deployvhd.cap_overall') }
    $RefreshDeployProgress = {
        $percent = [int][math]::Floor(100.0 * $deployProgress.Completed / $deployProgress.Total)
        $progressDeployFill.Width = [int][math]::Floor(
            $progressDeploy.ClientSize.Width * $deployProgress.Completed / $deployProgress.Total)
        $elapsedText = Format-AIODeployElapsedTime $deployWatch.Elapsed
        $lblDeployProgress.Text = Get-AIOString 'deployvhd.progress_fmt' $deployProgress.Caption $deployProgress.Completed $deployProgress.Total $percent $elapsedText
        $progressDeploy.Refresh()
        $lblDeployProgress.Refresh()
    }
    $deployTimer = New-Object System.Windows.Forms.Timer
    $deployTimer.Interval = 500
    $deployTimer.Add_Tick({ & $RefreshDeployProgress })
    $StopDeployTime = {
        $deployWatch.Stop()
        $deployTimer.Stop()
        & $RefreshDeployProgress
    }
    $CompleteDeployStage = {
        param([int]$Stage, [switch]$Final)
        # Solo se llama despues de terminar la etapa. El numero explicito impide
        # contabilizar dos veces una etapa o saltar una que no se haya completado.
        if ($Stage -ne ($deployProgress.Completed + 1) -or $Stage -gt $deployProgress.Total) {
            throw (Get-AIOString 'errors.e021' -FormatArgs @($Stage, ($deployProgress.Completed)))
        }
        $deployProgress.Completed = $Stage
        & $RefreshDeployProgress
        $form.Refresh()
        if (-not $Final -and $Stage -lt $deployProgress.Total) {
            & $CheckDeployCancellation
        }
    }

    $ReportImagePercent = {
        param([double]$Percent)
        # DISM puede imprimir 100% antes de devolver un error final. Solo su salida
        # exitosa permite completar esta barra y contabilizar la etapa de imagen.
        $progressImage.Value = [int][math]::Floor([math]::Min(99.9, $Percent) * 10)
        if ($Percent -ge 100) {
            $lblImageProgress.Text = Get-AIOString 'deployvhd.img_progress_finishing'
        } else {
            $lblImageProgress.Text = Get-AIOString 'deployvhd.img_progress_pct' ($Percent.ToString('0.#'))
        }
        $form.Refresh()
    }

    # ------------------------------------------------------------------
    # 3. Eventos de interfaz
    # ------------------------------------------------------------------

    # Alternar visibilidad de controles VHD / Disco Fisico
    $radVhd.Add_CheckedChanged({
        $isVhd = $radVhd.Checked
        $lblVhdPath.Visible    = $isVhd
        $txtVhd.Visible        = $isVhd
        $btnBrowseVhd.Visible  = $isVhd
        $lblSize.Visible       = $isVhd
        $numSize.Visible       = $isVhd
        $chkDynamic.Visible    = $isVhd
        $lblPhysicalDisk.Visible = -not $isVhd
        $cmbDisks.Visible        = -not $isVhd
        $btnRefreshDisks.Visible = -not $isVhd
    })

    # Ajustar etiqueta EFI y visibilidad MSR segun esquema
    $chkUEFI.Add_CheckedChanged({
        if ($chkUEFI.Checked) {
            $numEfiSize.Value      = 260
            $lblMsrSize.Visible    = $true
            $numMsrSize.Visible    = $true
            $lblEfiSize.Text       = Get-AIOString 'deployvhd.lbl_efi_size'
        } else {
            $numEfiSize.Value      = 500
            $lblMsrSize.Visible    = $false
            $numMsrSize.Visible    = $false
            $lblEfiSize.Text       = Get-AIOString 'deployvhd.lbl_sys_rsvd'
        }
    })

    # Poblar lista de discos fisicos seguros (excluye sistema y boot)
    $PopulateDisks = {
        $cmbDisks.Items.Clear()
        $cmbDisks.Tag = @{}
        $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        try {
            $sysDriveLetter = (Get-Item $env:SystemRoot).Root.Name.Replace("\", "")
            $sysPart = Get-Partition -DriveLetter $sysDriveLetter[0] -ErrorAction SilentlyContinue
            
            $sysDiskNum = -1
            if ($sysPart -and $sysPart.DiskNumber -ne $null) {
                $sysDiskNum = $sysPart.DiskNumber
            }

            # BLOQUEO EXTREMO: Solo permitimos buses extraíbles (USB, SD, 1394)
            # Esto ignora automáticamente cualquier disco SATA, NVMe, RAID o SAS interno.
            $safeDisks = Get-Disk | Where-Object {
                $_.IsSystem  -eq $false -and
                $_.IsBoot    -eq $false -and
                $_.IsOffline -eq $false -and
                $_.Number    -ne $sysDiskNum -and
                $_.BusType   -match '(?i)^(USB|SD|1394)$'
            }

            foreach ($d in $safeDisks) {
                $sizeGB = [math]::Round($d.Size / 1GB, 2)
                if (-not $d.UniqueId) { continue }
                $row = $cmbDisks.Items.Add((Get-AIOString 'deployvhd.disk_item' $d.Number $d.FriendlyName $sizeGB $d.BusType))
                $cmbDisks.Tag[$row] = $d
            }
        } catch {
            Write-Log -LogLevel ERROR -Message "Error enumerando discos fisicos: $_"
        } finally {
            $form.Cursor = [System.Windows.Forms.Cursors]::Default
        }

        if ($cmbDisks.Items.Count -eq 0) {
            $cmbDisks.Items.Add((Get-AIOString 'deployvhd.no_usb_disks'))
        }
        $cmbDisks.SelectedIndex = 0
    }

    $btnRefreshDisks.Add_Click($PopulateDisks)

    # Carga inicial: poblar la lista de discos
    $form.Add_Shown({ & $PopulateDisks })

    # SWM: seleccionar la primera parte y mantener el conjunto en una sola carpeta.
    $btnBrowseWim.Add_Click({
        $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'OpenFile' -Filter (Get-AIOString 'deployvhd.filter_wim_esd_swm') -Title (Get-AIOString 'deployvhd.ofd_title') -Owner $form
        if (-not $dlgRes.Accepted -or [string]::IsNullOrWhiteSpace($dlgRes.Path)) { return }
        $txtWim.Text = ''
        $cmbIndex.Items.Clear()
        $lblStatus.Text = Get-AIOString 'deployvhd.status_reading_img'
        $form.Refresh()
        try {
            $swmSet = $null
            if ([IO.Path]::GetExtension($dlgRes.Path) -ieq '.swm') {
                $swmSet = Get-AIODeploySwmSet -FirstPart $dlgRes.Path
            }
            $info = @(Get-WindowsImage -ImagePath $dlgRes.Path -ErrorAction Stop)
            if ($info.Count -eq 0) { throw (Get-AIOString 'errors.e426') }
            foreach ($img in $info) {
                [void]$cmbIndex.Items.Add("[$($img.ImageIndex)] $($img.ImageName)")
            }
            $cmbIndex.SelectedIndex = 0
            $txtWim.Text = $dlgRes.Path
            $lblStatus.Text = if ($swmSet) { Get-AIOString 'deployvhd.status_swm_loaded' $swmSet.Files.Count } else { Get-AIOString 'deployvhd.status_img_loaded' }
        } catch {
            $txtWim.Text = ''
            $cmbIndex.Items.Clear()
            $lblStatus.Text = Get-AIOString 'deployvhd.status_img_read_err'
            Write-Log -LogLevel ERROR -Message "DEPLOY: Origen no valido: $($_.Exception.Message)"
            [void][System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'deployvhd.err_load_img_body' $_.Exception.Message), (Get-AIOString 'deployvhd.err_load_img_title'), 'OK', 'Error')
        }
    })

    # Guardar ruta del VHDX destino
    $btnBrowseVhd.Add_Click({
        $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'SaveFile' -Filter "VHDX (*.vhdx)|*.vhdx|VHD (*.vhd)|*.vhd" -Owner $form
        if ($dlgRes.Accepted -and $dlgRes.Path) { $txtVhd.Text = $dlgRes.Path }
    })

    # ------------------------------------------------------------------
    # 4. Motor de despliegue
    # ------------------------------------------------------------------
    $btnCancel.Add_Click({
        if (-not $script:isDeploying -or $deployState.CancelRequested) { return }
        $deployState.CancelRequested = $true
        $btnCancel.Text = Get-AIOString 'deployvhd.btn_cancelling'
        $btnCancel.Enabled = $false
        $deployProgress.Caption = Get-AIOString 'deployvhd.cap_cancelling'
        $lblStatus.Text = Get-AIOString 'deployvhd.status_cancel_req'
        $lblStatus.ForeColor = [System.Drawing.Color]::Gold
        & $RefreshDeployProgress
        $form.Refresh()
    })

    $btnDeploy.Add_Click({
        if ($script:isDeploying) { return }

        # Validaciones previas
        if (-not $txtWim.Text) {
            [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'deployvhd.err_missing_src'), (Get-AIOString 'common.error_title'), 'OK', 'Error')
            return
        }

        # validacion estricta del ComboBox ANTES de tocar discos
        if ($cmbIndex.Items.Count -eq 0 -or $cmbIndex.SelectedIndex -lt 0) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'deployvhd.err_select_idx'), (Get-AIOString 'common.error_title'), 'OK', 'Error')
            return
        }

        $isVhdMode  = $radVhd.Checked
        $vhdPath    = $txtVhd.Text
        $wimPath    = $txtWim.Text
        
        # --- FIX: Extraccion segura del indice real usando Regex ---
        # Busca un numero entre corchetes al inicio del texto seleccionado
        if ($cmbIndex.Text -match '^\[(\d+)\]') {
            $idx = [int]$Matches[1]
        } else {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'deployvhd.err_parse_idx_body'),
                (Get-AIOString 'deployvhd.err_parse_idx_title'), 'OK', 'Error')
            return
        }

        # Revalidar SWM al pulsar Desplegar, ANTES de borrar/crear/formatear el destino.
        $swmPattern = $null
        $swmImage = $null
        if ([IO.Path]::GetExtension($wimPath) -ieq '.swm') {
            try {
                $swmSet = Get-AIODeploySwmSet -FirstPart $wimPath
                $wimPath = $swmSet.First
                $swmPattern = $swmSet.Pattern
                $swmImage = Get-WindowsImage -ImagePath $wimPath -Index $idx -ErrorAction Stop
                if (-not $swmImage -or $swmImage.ImageIndex -ne $idx) {
                    throw (Get-AIOString 'errors.e132')
                }
                Write-Log -LogLevel INFO -Message "DEPLOY: SWM validado; $($swmSet.Files.Count) partes; indice $idx; origen=$wimPath"
            } catch {
                Write-Log -LogLevel ERROR -Message "DEPLOY: Conjunto SWM no valido: $($_.Exception.Message)"
                [void][System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'deployvhd.err_swm_deploy_body' $_.Exception.Message), (Get-AIOString 'deployvhd.err_swm_deploy_title'), 'OK', 'Error')
                return
            }
        }

        # Leer una sola vez la opcion. El grupo queda bloqueado durante el trabajo.
        $useCompactOS = [bool]$chkCompactOS.Checked
        if ($useCompactOS) {
            # Comprobar la imagen ANTES de borrar un VHD o formatear un disco.
            try {
                $compactImage = if ($swmImage) { $swmImage } else { Get-WindowsImage -ImagePath $wimPath -Index $idx -ErrorAction Stop }
                $compactVersion = [version]$compactImage.Version
                if ($null -eq $compactVersion -or $compactVersion.Major -lt 10 -or
                    ([string]$compactImage.InstallationType).Trim() -ne 'Client') {
                    throw (Get-AIOString 'errors.e022')
                }
            } catch {
                Write-Log -LogLevel ERROR -Message "DEPLOY: No se pudo validar Compact OS: $($_.Exception.Message)"
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'deployvhd.err_compact_deploy_body' $_.Exception.Message),
                    (Get-AIOString 'deployvhd.err_compact_deploy_title'), 'OK', 'Error')
                return
            }
        }

        $isGPT      = $chkUEFI.Checked
        $sizeBootMB = [int]$numEfiSize.Value
        $sizeMsrMB  = [int]$numMsrSize.Value
        $sizeRecMB  = [int]$numRecSize.Value

        $targetId = $null
        $diskNum             = $null
        $driveLetterSystem   = $null
        $driveLetterBoot     = $null
        $driveLetterRecovery = $null

        if ($isVhdMode) {
            if (-not $vhdPath) {
                [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'deployvhd.err_empty_vhd'), (Get-AIOString 'common.error_title'), 'OK', 'Error')
                return
            }
            try {
                Assert-AIODeployPartitionLayoutFits -DiskSizeBytes ([long]$numSize.Value * 1GB) -IsGpt $isGPT -BootMB $sizeBootMB -MsrMB $sizeMsrMB -RecoveryMB $sizeRecMB
                $finalVhd = [IO.Path]::GetFullPath($vhdPath)
                $extension = [IO.Path]::GetExtension($finalVhd)
                if ($extension -notin @('.vhd','.vhdx')) { throw (Get-AIOString 'errors.e113') }
                $previousVhd = Get-AIOOutputSnapshot $finalVhd
                if ($previousVhd) {
                    Assert-AIODeployVhdTargetWritable -Path $finalVhd
                    $previousVhd = Get-AIOOutputSnapshot $finalVhd
                    if ([System.Windows.Forms.MessageBox]::Show((Get-AIOString 'deployvhd.confirm_replace_vhd' $finalVhd),
                        (Get-AIOString 'deployvhd.title_confirm_replace'),'YesNo','Warning') -ne 'Yes') { return }
                }
                $vhdStagingPath = Join-Path ([IO.Path]::GetDirectoryName($finalVhd)) ('.despliegue-' + [Guid]::NewGuid().ToString('N'))
            } catch {
                Write-Log -LogLevel WARN -Message "DEPLOY: Destino VHD no valido o bloqueado: $($_.Exception.Message)"
                [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message,(Get-AIOString 'deployvhd.title_vhd_dest'))
                return
            }
        } else {
            try {
                $selectedDisk = $cmbDisks.Tag[$cmbDisks.SelectedIndex]
                $disk = Get-AIOSelectedExternalDisk $selectedDisk
                Assert-AIODeploySource $wimPath $idx $disk
                Assert-AIODeployPartitionLayoutFits -DiskSizeBytes ([long]$disk.Size) -IsGpt $isGPT -BootMB $sizeBootMB -MsrMB $sizeMsrMB -RecoveryMB $sizeRecMB
            } catch { [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message,(Get-AIOString 'deployvhd.title_deploy_dest')); return }
            $diskNum = $disk.Number
            $msg = Get-AIOString 'deployvhd.confirm_wipe_disk' $diskNum $disk.FriendlyName ([Math]::Round($disk.Size / 1GB, 1)) $disk.UniqueId
            if ([System.Windows.Forms.MessageBox]::Show($msg,(Get-AIOString 'deployvhd.title_data_loss'),'YesNo','Warning') -ne 'Yes') { return }
        }

        $deployState.CancelRequested = $false
        $vhdCreationStarted   = $false
        $ownedVhdStage = $null
        $script:isDeploying   = $true
        $btnDeploy.Enabled    = $false
        $btnCancel.Text       = Get-AIOString 'deployvhd.btn_cancel'
        $btnCancel.Enabled    = $true
        $grpSource.Enabled    = $false
        $grpTargetMode.Enabled = $false
        $grpDest.Enabled      = $false
        $form.Cursor          = [System.Windows.Forms.Cursors]::WaitCursor

        $deployProgress.Completed = 0
        $deployProgress.Total = if ($isVhdMode) { 6 } else { 5 }
        $deployProgress.Caption = Get-AIOString 'deployvhd.cap_overall'
        $deployWatch.Reset()
        $lblDeployProgress.ForeColor = [System.Drawing.Color]::Silver
        & $RefreshDeployProgress
        $progressImage.Value = 0
        $lblImageProgress.Text = Get-AIOString 'deployvhd.img_progress_idle'
        $lblImageProgress.ForeColor = [System.Drawing.Color]::Silver
        $lblStatus.ForeColor = [System.Drawing.Color]::Yellow
        $form.Refresh()
        [System.Windows.Forms.Application]::DoEvents()

        try {
            # Excluir configuracion y confirmaciones; reiniciar por cada despliegue.
            $deployWatch.Restart()
            & $RefreshDeployProgress
            $deployTimer.Start()
            & $CheckDeployCancellation

            # Bug 1 corregido: acumulador en memoria para evitar colisiones de letras por latencia VDS
            $reservedLetters = @()

            # ── Fase 1: Preparacion del disco ─────────────────────────
            if ($isVhdMode) {
                $lblStatus.Text = Get-AIOString 'deployvhd.status_creating_vhd'
                $form.Refresh()

                $totalSize = [long]$numSize.Value * 1GB
                Assert-AIODeploySource $wimPath $idx $null
                $ownedVhdStage = (New-Item -Path $vhdStagingPath -ItemType Directory -ErrorAction Stop).FullName
                $vhdPath = Join-Path $ownedVhdStage ([IO.Path]::GetFileName($finalVhd))
                $vhdCreationStarted = $true
                if ($chkDynamic.Checked) {
                    New-VHD -Path $vhdPath -SizeBytes $totalSize -Dynamic -ErrorAction Stop | Out-Null
                } else {
                    New-VHD -Path $vhdPath -SizeBytes $totalSize -Fixed   -ErrorAction Stop | Out-Null
                }

                & $CheckDeployCancellation
                Mount-VHD -Path $vhdPath -ErrorAction Stop | Out-Null
                
                $diskNum = $null
                $maxRetries = 15
                $retryCount = 0

                # Bucle de espera activa: evalúa cada 500ms si el disco ya está expuesto
                while ($null -eq $diskNum -and $retryCount -lt $maxRetries) {
                    Start-Sleep -Milliseconds 500
                    & $CheckDeployCancellation
                    $vhdInfo = Get-VHD -Path $vhdPath -ErrorAction SilentlyContinue
                    if ($vhdInfo.Attached -and $null -ne $vhdInfo.DiskNumber -and $vhdInfo.DiskNumber -ge 0) {
                        $diskNum = $vhdInfo.DiskNumber
                    }
                    $retryCount++
                }

                if ($null -eq $diskNum -or $diskNum -lt 0) {
                    throw (Get-AIOString 'errors.e597')
                }
                $targetDisk = Get-AIOVerifiedVhdDisk $vhdPath
            } else {
                Assert-AIODeploySource $wimPath $idx $selectedDisk
                $targetDisk = Get-AIOSelectedExternalDisk $selectedDisk
                Assert-AIODeployPartitionLayoutFits -DiskSizeBytes ([long]$targetDisk.Size) -IsGpt $isGPT -BootMB $sizeBootMB -MsrMB $sizeMsrMB -RecoveryMB $sizeRecMB
                if ($targetDisk.PartitionStyle -ne 'RAW') {
                    Clear-Disk -InputObject $targetDisk -RemoveData -RemoveOEM -Confirm:$false -ErrorAction Stop
                }
            }
            $diskNum = $targetDisk.Number
            $targetId = $targetDisk.UniqueId

            & $CompleteDeployStage -Stage 1

            # ── Fase 2: Inicializacion y particionado ─────────────────
            $lblStatus.Text = Get-AIOString 'deployvhd.status_init_disk'
            $form.Refresh()
            $partStyle = if ($isGPT) { "GPT" } else { "MBR" }
            Initialize-Disk -UniqueId $targetId -PartitionStyle $partStyle -ErrorAction Stop
            & $CheckDeployCancellation

            # Prevencion de anomalias: Purga proactiva de particiones automaticas 
            # (Ej. particion MSR fantasma de 16MB inyectada por el motor de Initialize-Disk en GPT)
            Get-Disk -UniqueId $targetId -ErrorAction Stop |
                Get-Partition -ErrorAction SilentlyContinue |
                Remove-Partition -Confirm:$false -ErrorAction SilentlyContinue
            & $CheckDeployCancellation

            Write-Log -LogLevel INFO -Message "DEPLOY: Formateando y asignando particiones en Disco $diskNum con esquema $partStyle..."

            if ($isGPT) {
                $lblStatus.Text = Get-AIOString 'deployvhd.status_part_gpt'
                $form.Refresh()

                # 1. EFI (Arranque del Sistema)
                $pEFI = New-Partition -DiskId $targetId -Size ($sizeBootMB * 1MB) `
                    -GptType "{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}" -ErrorAction Stop
                Format-Volume -Partition $pEFI -FileSystem FAT32 -Confirm:$false -ErrorAction Stop | Out-Null
                & $CheckDeployCancellation
                $freeLetBoot      = Get-UnusedDriveLetter -AlreadyReserved $reservedLetters
                $reservedLetters += $freeLetBoot.ToString()
                Set-Partition -InputObject $pEFI -NewDriveLetter $freeLetBoot -ErrorAction Stop
                $driveLetterBoot  = "$($freeLetBoot):"
                & $CheckDeployCancellation

                # 2. MSR (Microsoft Reserved)
                if ($sizeMsrMB -gt 0) {
                    New-Partition -DiskId $targetId -Size ($sizeMsrMB * 1MB) `
                        -GptType "{e3c9e316-0b5c-4db8-817d-f92df00215ae}" -ErrorAction Stop | Out-Null
                    & $CheckDeployCancellation
                }

                # 3. Windows (Volumen principal del SO)
                $diskObj   = Get-Disk -UniqueId $targetId -ErrorAction Stop
                $freeSpace = $diskObj.LargestFreeExtent

                if ($sizeRecMB -gt 0) {
                    $winSize = $freeSpace - ($sizeRecMB * 1MB) - 10MB
                    if ($winSize -le 0) { throw (Get-AIOString 'deployvhd.err_no_space_gpt') }
                    $pWin = New-Partition -DiskId $targetId -Size $winSize -ErrorAction Stop
                } else {
                    $pWin = New-Partition -DiskId $targetId -UseMaximumSize -ErrorAction Stop
                }
                Format-Volume -Partition $pWin -FileSystem NTFS -Confirm:$false -ErrorAction Stop | Out-Null
                & $CheckDeployCancellation
                $freeLetSys       = Get-UnusedDriveLetter -AlreadyReserved $reservedLetters
                $reservedLetters += $freeLetSys.ToString()
                Set-Partition -InputObject $pWin -NewDriveLetter $freeLetSys -ErrorAction Stop
                $driveLetterSystem = "$($freeLetSys):"
                & $CheckDeployCancellation

                # 4. Recovery (Entorno de Recuperacion)
                if ($sizeRecMB -gt 0) {
                    $pRec = New-Partition -DiskId $targetId -UseMaximumSize `
                        -GptType "{de94bba4-06d1-4d40-a16a-bfd50179d6ac}" -ErrorAction Stop
                    Format-Volume -Partition $pRec -FileSystem NTFS -Confirm:$false -ErrorAction Stop | Out-Null
                    & $CheckDeployCancellation
                    $freeLetRec       = Get-UnusedDriveLetter -AlreadyReserved $reservedLetters
                    $reservedLetters += $freeLetRec.ToString()
                    Set-Partition -InputObject $pRec -NewDriveLetter $freeLetRec -ErrorAction Stop
                    $driveLetterRecovery = "$($freeLetRec):"
                }

            } else {
                $lblStatus.Text = Get-AIOString 'deployvhd.status_part_mbr'
                $form.Refresh()

                # 1. System Reserved (Arranque Activo)
                $pBoot = New-Partition -DiskId $targetId -Size ($sizeBootMB * 1MB) -IsActive -ErrorAction Stop
                Format-Volume -Partition $pBoot -FileSystem NTFS -Confirm:$false -ErrorAction Stop | Out-Null
                & $CheckDeployCancellation
                $freeLetBoot      = Get-UnusedDriveLetter -AlreadyReserved $reservedLetters
                $reservedLetters += $freeLetBoot.ToString()
                Set-Partition -InputObject $pBoot -NewDriveLetter $freeLetBoot -ErrorAction Stop
                $driveLetterBoot  = "$($freeLetBoot):"
                & $CheckDeployCancellation

                # 2. Windows (Volumen principal del SO)
                $diskObj   = Get-Disk -UniqueId $targetId -ErrorAction Stop
                $freeSpace = $diskObj.LargestFreeExtent

                if ($sizeRecMB -gt 0) {
                    $winSize = $freeSpace - ($sizeRecMB * 1MB) - 10MB
                    if ($winSize -le 0) { throw (Get-AIOString 'deployvhd.err_no_space_mbr') }
                    $pWin = New-Partition -DiskId $targetId -Size $winSize -ErrorAction Stop
                } else {
                    $pWin = New-Partition -DiskId $targetId -UseMaximumSize -ErrorAction Stop
                }
                Format-Volume -Partition $pWin -FileSystem NTFS -Confirm:$false -ErrorAction Stop | Out-Null
                & $CheckDeployCancellation
                $freeLetSys       = Get-UnusedDriveLetter -AlreadyReserved $reservedLetters
                $reservedLetters += $freeLetSys.ToString()
                Set-Partition -InputObject $pWin -NewDriveLetter $freeLetSys -ErrorAction Stop
                $driveLetterSystem = "$($freeLetSys):"
                & $CheckDeployCancellation

                # 3. Recovery (Proteccion Legacy Oculta)
                if ($sizeRecMB -gt 0) {
                    $pRec = New-Partition -DiskId $targetId -UseMaximumSize -MbrType IFS -ErrorAction Stop
                    Format-Volume -Partition $pRec -FileSystem NTFS -Confirm:$false -ErrorAction Stop | Out-Null
                    & $CheckDeployCancellation
                    $freeLetRec       = Get-UnusedDriveLetter -AlreadyReserved $reservedLetters
                    $reservedLetters += $freeLetRec.ToString()
                    Set-Partition -InputObject $pRec -NewDriveLetter $freeLetRec -ErrorAction Stop
                    $driveLetterRecovery = "$($freeLetRec):"
                }
            }

            & $CompleteDeployStage -Stage 2

            # ── Fase 3: Aplicacion de la imagen principal ─────────────────
            $lblStatus.Text = if ($useCompactOS) {
                Get-AIOString 'deployvhd.status_applying_compact'
            } else { Get-AIOString 'deployvhd.status_applying' }
            $lblImageProgress.Text = Get-AIOString 'deployvhd.img_progress_0'
            $form.Refresh()

            Write-Log -LogLevel ACTION -Message "DEPLOY: Ejecutando DISM nativo hacia $driveLetterSystem\. Compact OS solicitado: $useCompactOS."
            Assert-AIODeployPartitionLetter $driveLetterSystem $targetId $pWin.PartitionNumber
            $dismArgs = "/English /Apply-Image /ImageFile:`"$wimPath`" /Index:$idx /ApplyDir:$driveLetterSystem\"
            if ($swmPattern) {
                $dismArgs += " /SWMFile:`"$swmPattern`" /CheckIntegrity /Verify"
            }
            $deployScratch = $null
            try {
                $targetVolume = Get-Volume -DriveLetter $freeLetSys[0] -ErrorAction Stop
                if ($useCompactOS -and $targetVolume.FileSystem -ne 'NTFS') {
                    throw (Get-AIOString 'errors.e110')
                }
                if ($targetVolume.FileSystem -eq 'NTFS') {
                    # Scratch en el volumen NTFS de Windows; nunca en la particion EFI FAT32.
                    $deployScratch = Join-Path "$driveLetterSystem\" ("AIODeployScratch_" + [guid]::NewGuid().ToString('N'))
                    New-Item -Path $deployScratch -ItemType Directory -ErrorAction Stop | Out-Null
                    if ($useCompactOS) {
                        $dismArgs += " /Compact"
                    }
                    $dismArgs += " /ScratchDir:`"$deployScratch`""
                }
                $dismExitCode = Invoke-AIODeployNativeProcess -FileName "dism.exe" -Arguments $dismArgs -OnPercent $ReportImagePercent
            } finally {
                # El ejecutor espera a que DISM termine antes de llegar a esta limpieza.
                if ($deployScratch -and (Test-Path -LiteralPath $deployScratch)) {
                    try { Remove-Item -LiteralPath $deployScratch -Recurse -Force -ErrorAction Stop }
                    catch { Write-Log -LogLevel WARN -Message "DEPLOY: Temporal de Scratch pendiente en '$deployScratch': $($_.Exception.Message)" }
                }
            }

            if ($dismExitCode -ne 0) {
                $lblImageProgress.Text = Get-AIOString 'deployvhd.img_progress_err' $dismExitCode
                $lblImageProgress.ForeColor = [System.Drawing.Color]::Red
                throw (Get-AIOString 'errors.e229' -FormatArgs @($dismExitCode))
            }
            $progressImage.Value = $progressImage.Maximum
            $lblImageProgress.Text = Get-AIOString 'deployvhd.img_progress_100'
            $lblImageProgress.ForeColor = [System.Drawing.Color]::LightGreen
            & $CompleteDeployStage -Stage 3

            # ── Fase 4: Escritura del sector de arranque ───────────────
            $lblStatus.Text = Get-AIOString 'deployvhd.status_boot_sectors'
            $form.Refresh()

            $fw       = if ($isGPT) { "UEFI" } else { "BIOS" }
            Write-Log -LogLevel ACTION -Message "DEPLOY: Escribiendo BCD ($fw)..."

            $bootNumber = if ($isGPT) { $pEFI.PartitionNumber } else { $pBoot.PartitionNumber }
            Assert-AIODeployPartitionLetter $driveLetterSystem $targetId $pWin.PartitionNumber
            Assert-AIODeployPartitionLetter $driveLetterBoot $targetId $bootNumber
            $bcdExitCode = Invoke-AIODeployNativeProcess -FileName "bcdboot.exe" `
                -Arguments "$driveLetterSystem\Windows /s $driveLetterBoot /f $fw"
            if ($bcdExitCode -ne 0) {
                throw (Get-AIOString 'errors.e243')
            }
            & $CompleteDeployStage -Stage 4

            # ── Fase 5: Ocultar y proteger particiones de sistema ─────────
            if ($sizeRecMB -gt 0 -and $driveLetterRecovery) {
                $lblStatus.Text = Get-AIOString 'deployvhd.status_protect_winre'
                $form.Refresh()

                Remove-PartitionAccessPath -InputObject $pRec -AccessPath $driveLetterRecovery -ErrorAction SilentlyContinue
                $driveLetterRecovery = $null

                # Aplicar atributos GPT oficiales de Microsoft (0x8000000000000001 = Required + NoDefaultDriveLetter).
                # Set-Partition solo admite -IsHidden/-NoDefaultDriveLetter en particiones Basic Data, no en Recovery.
                if ($isGPT) {
                    Write-Log -LogLevel INFO -Message "DEPLOY: Inyectando atributos GPT protectivos (0x8000000000000001) a la particion Recovery."
                    $dpScript = $null
                    try {
                        $verifiedDisk = Get-Disk -UniqueId $targetId -ErrorAction Stop
                        $recPart = $verifiedDisk | Get-Partition -ErrorAction Stop |
                            Where-Object { $_.PartitionNumber -eq $pRec.PartitionNumber } |
                            Select-Object -First 1
                        if ($recPart) {
                            $dpScript = Join-Path ([IO.Path]::GetTempPath()) ("aio_rec_gpt_" + [Guid]::NewGuid().ToString('N') + ".txt")
                            $dpContent = @(
                                "select disk $($verifiedDisk.Number)",
                                "select partition $($recPart.PartitionNumber)",
                                "gpt attributes=0x8000000000000001",
                                "exit"
                            ) -join "`r`n"
                            [IO.File]::WriteAllText($dpScript, $dpContent, [Text.Encoding]::ASCII)
                            $dpExit = Invoke-AIODeployNativeProcess -FileName "diskpart.exe" -Arguments "/s `"$dpScript`""
                            if ($dpExit -ne 0) { throw (Get-AIOString 'errors.e625' -FormatArgs @($dpExit)) }
                        } else {
                            Write-Log -LogLevel WARN -Message "DEPLOY: No se encontro la particion Recovery (numero $($pRec.PartitionNumber)) para aplicar atributos GPT."
                        }
                    } catch {
                        Write-Log -LogLevel WARN -Message "DEPLOY: No se pudieron establecer los atributos GPT de la particion Recovery. Error: $($_.Exception.Message)"
                        } finally {
                            if ($dpScript -and (Test-Path -LiteralPath $dpScript)) {
                                Remove-Item -LiteralPath $dpScript -Force -ErrorAction SilentlyContinue
                            }
                        }
                } else {
                    Write-Log -LogLevel INFO -Message "DEPLOY: Estableciendo tipo MBR 0x27 (Recovery oculta) a la particion Recovery."
                    $dpScript = $null
                    try {
                        $verifiedDisk = Get-Disk -UniqueId $targetId -ErrorAction Stop
                        $recPart = $verifiedDisk | Get-Partition -ErrorAction Stop |
                            Where-Object { $_.PartitionNumber -eq $pRec.PartitionNumber } |
                            Select-Object -First 1
                        if ($recPart) {
                            $dpScript = Join-Path ([IO.Path]::GetTempPath()) ("aio_rec_mbr_" + [Guid]::NewGuid().ToString('N') + ".txt")
                            $dpContent = @(
                                "select disk $($verifiedDisk.Number)",
                                "select partition $($recPart.PartitionNumber)",
                                "set id=27 override",
                                "exit"
                            ) -join "`r`n"
                            [IO.File]::WriteAllText($dpScript, $dpContent, [Text.Encoding]::ASCII)
                            $dpExit = Invoke-AIODeployNativeProcess -FileName "diskpart.exe" -Arguments "/s `"$dpScript`""
                            if ($dpExit -ne 0) { throw (Get-AIOString 'errors.e625' -FormatArgs @($dpExit)) }
                        } else {
                            Write-Log -LogLevel WARN -Message "DEPLOY: No se encontro la particion Recovery (numero $($pRec.PartitionNumber)) para establecer tipo MBR 0x27."
                        }
                    } catch {
                        Write-Log -LogLevel WARN -Message "DEPLOY: No se pudo establecer el tipo MBR 0x27 de la particion Recovery. Error: $($_.Exception.Message)"
                    } finally {
                        if ($dpScript -and (Test-Path -LiteralPath $dpScript)) {
                            Remove-Item -LiteralPath $dpScript -Force -ErrorAction SilentlyContinue
                        }
                    }
                }
            }

            & $CheckDeployCancellation
            $lblStatus.Text = Get-AIOString 'deployvhd.status_hide_boot'
            $form.Refresh()

            # En GPT, el propio tipo EFI ({c12a7328-...}) ya impide la asignacion automatica de letra
            # y no admite Set-Partition -IsHidden/-NoDefaultDriveLetter; basta con retirar la letra temporal.
            $bootPart = Get-Partition -DriveLetter $freeLetBoot[0] -ErrorAction SilentlyContinue
            if ($bootPart -and $bootPart.DiskNumber -eq $diskNum -and $bootPart.PartitionNumber -eq $bootNumber) {
                Remove-PartitionAccessPath -InputObject $bootPart -AccessPath $driveLetterBoot -ErrorAction SilentlyContinue
                $driveLetterBoot = $null
            }

            & $CompleteDeployStage -Stage 5 -Final:(-not $isVhdMode)

            # ── Fase 6: Desmontar VHD si aplica ───────────────────────
            if ($isVhdMode) {
                $lblStatus.Text = Get-AIOString 'deployvhd.status_dismount_vhd'
                $form.Refresh()
                Dismount-VHD -Path $vhdPath -ErrorAction Stop
                Wait-AIODeployVhdReleased -Path $vhdPath -TimeoutSeconds 10
                if (-not (Test-VHD -Path $vhdPath -ErrorAction Stop)) { throw (Get-AIOString 'errors.e173') }
                Wait-AIODeployVhdReleased -Path $vhdPath -TimeoutSeconds 6
                & $CheckDeployCancellation
                $btnCancel.Enabled = $false
                Publish-AIOVerifiedFile $vhdPath $finalVhd $previousVhd
                $vhdCreationStarted = $false
                & $CompleteDeployStage -Stage 6 -Final
            }

            $lblStatus.Text      = if ($useCompactOS) { Get-AIOString 'deployvhd.status_done_compact' } else { Get-AIOString 'deployvhd.status_done' }
            $lblStatus.ForeColor = [System.Drawing.Color]::LightGreen
            $btnCancel.Enabled = $false
            # Detener antes del dialogo: leer el resultado no suma tiempo de trabajo.
            & $StopDeployTime
            $lblDeployProgress.ForeColor = [System.Drawing.Color]::LightGreen
            $elapsedText = Format-AIODeployElapsedTime $deployWatch.Elapsed
            Write-Log -LogLevel INFO -Message "DEPLOY: Despliegue finalizado con exito. Compact OS solicitado: $useCompactOS. Tiempo total: $elapsedText."
            $successMessage = Get-AIOString 'deployvhd.msg_success_base'
            if ($useCompactOS) { $successMessage += Get-AIOString 'deployvhd.msg_success_compact' }
            $successMessage += Get-AIOString 'deployvhd.msg_elapsed_fmt' $elapsedText
            [System.Windows.Forms.MessageBox]::Show(
                $successMessage,
                (Get-AIOString 'deployvhd.title_success'), 'OK', 'Information')

        } catch {
            $failureMessage = $_.Exception.Message
            $cancelled = $_.Exception -is [OperationCanceledException]
            $btnCancel.Enabled = $false
            $deployProgress.Caption = if ($cancelled) { Get-AIOString 'deployvhd.cap_cancelling' } else { Get-AIOString 'deployvhd.cap_stopped' }
            $resultColor = if ($cancelled) { [System.Drawing.Color]::Gold } else { [System.Drawing.Color]::Red }
            $lblStatus.Text = if ($cancelled) { Get-AIOString 'deployvhd.status_cancelling_cleanup' } else { Get-AIOString 'deployvhd.status_err_cleanup' }
            $lblStatus.ForeColor = $resultColor
            $lblDeployProgress.ForeColor = $resultColor
            if ($deployProgress.Completed -eq 2 -and $progressImage.Value -lt $progressImage.Maximum) {
                $lblImageProgress.Text = if ($cancelled) { Get-AIOString 'deployvhd.img_progress_cancelled' } else { Get-AIOString 'deployvhd.img_progress_incomplete' }
                $lblImageProgress.ForeColor = $resultColor
            }
            & $RefreshDeployProgress
            $form.Refresh()
            $resultLevel = if ($cancelled) { 'INFO' } else { 'ERROR' }
            Write-Log -LogLevel $resultLevel -Message "DEPLOY: $failureMessage"
            $cleanupWarnings = New-Object 'System.Collections.Generic.List[string]'

            # DISM/BCDBOOT ya han terminado. Retirar solo accesos del disco destino.
            foreach ($letter in @($driveLetterSystem, $driveLetterBoot, $driveLetterRecovery)) {
                try {
                    if ($letter -and (Test-Path "$letter\")) {
                        $part = Get-Partition -DriveLetter $letter[0] -ErrorAction Stop
                        if ($part -and $targetId -and (Get-Disk -Number $part.DiskNumber -ErrorAction Stop).UniqueId -eq $targetId) {
                            Remove-PartitionAccessPath -InputObject $part `
                                -AccessPath $letter `
                                -ErrorAction Stop
                        }
                    }
                } catch {
                    [void]$cleanupWarnings.Add((Get-AIOString 'deployvhd.cleanup_letter_failed' $letter $_.Exception.Message))
                }
                [System.Windows.Forms.Application]::DoEvents()
            }

            # Solo retirar el VHD de esta ejecucion, y nunca si sigue montado.
            if ($isVhdMode -and $vhdCreationStarted -and $vhdPath) {
                try {
                    Remove-AIODeployPartialVhd -Path $vhdPath
                } catch {
                    [void]$cleanupWarnings.Add((Get-AIOString 'deployvhd.cleanup_vhd_failed' $vhdPath $_.Exception.Message))
                }
            }

            $deployProgress.Caption = if ($cancelled) { Get-AIOString 'deployvhd.cap_cancelled' } else { Get-AIOString 'deployvhd.cap_stopped' }
            $lblStatus.Text = if ($cancelled) { Get-AIOString 'deployvhd.status_cancelled' } else { Get-AIOString 'deployvhd.status_failed' }
            if ($cleanupWarnings.Count) { $lblStatus.Text += Get-AIOString 'deployvhd.status_cleanup_pending_suffix' }
            & $StopDeployTime
            $elapsedText = Format-AIODeployElapsedTime $deployWatch.Elapsed
            Write-Log -LogLevel $resultLevel -Message "DEPLOY: $($deployProgress.Caption). Tiempo total: $elapsedText."
            $resultMessage = if ($cancelled) {
                Get-AIOString 'deployvhd.msg_cancelled'
            } else { Get-AIOString 'deployvhd.msg_failed_fmt' $failureMessage }
            if (-not $isVhdMode) {
                $resultMessage += Get-AIOString 'deployvhd.msg_physical_incomplete'
            } elseif ($cancelled -and $vhdCreationStarted -and -not $cleanupWarnings.Count) {
                $resultMessage += Get-AIOString 'deployvhd.msg_vhd_removed'
            }
            foreach ($warning in $cleanupWarnings) { Write-Log -LogLevel WARN -Message "DEPLOY: $warning" }
            if ($cleanupWarnings.Count) { $resultMessage += (Get-AIOString 'deployvhd.msg_cleanup_hdr') + ($cleanupWarnings -join "`n") }
            $resultMessage += Get-AIOString 'deployvhd.msg_elapsed_fmt' $elapsedText
            $resultTitle = if ($cancelled) { Get-AIOString 'deployvhd.title_cancelled' } else { Get-AIOString 'deployvhd.title_failed' }
            $resultIcon = if ($cancelled) { 'Information' } else { 'Error' }
            if ($cleanupWarnings.Count) { $resultIcon = 'Warning' }
            [System.Windows.Forms.MessageBox]::Show(
                $resultMessage, $resultTitle, 'OK', $resultIcon)

        } finally {
            if ($ownedVhdStage) {
                try { [IO.Directory]::Delete($ownedVhdStage, $false) }
                catch { Write-Warning (Get-AIOString 'deployvhd.temp_kept_warn' $ownedVhdStage) }
            }
            & $StopDeployTime
            $script:isDeploying = $false
            $btnCancel.Enabled = $false
            $btnCancel.Text = Get-AIOString 'deployvhd.btn_cancel'
            $btnDeploy.Enabled  = $true
            $grpSource.Enabled = $true
            $grpTargetMode.Enabled = $true
            $grpDest.Enabled = $true
            $form.Cursor        = [System.Windows.Forms.Cursors]::Default
        }
    })

    # Cierre seguro — bloquear si el despliegue esta en curso
    $form.Add_FormClosing({
        if ($script:isDeploying) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'deployvhd.close_busy_body'),
                (Get-AIOString 'deployvhd.close_busy_title'), 'OK', 'Warning')
            $_.Cancel = $true
        }
    })

    # ------------------------------------------------------------------
    # 5. Tooltips descriptivos para todos los controles
    # ------------------------------------------------------------------
    $toolTip              = New-Object System.Windows.Forms.ToolTip
    $toolTip.AutoPopDelay = 8000
    $toolTip.InitialDelay = 500
    $toolTip.ReshowDelay  = 500
    $toolTip.ShowAlways   = $true
    $toolTip.IsBalloon    = $false

    $toolTip.SetToolTip($btnBrowseWim,    (Get-AIOString 'tips.deploy.btnBrowseWim'))
    $toolTip.SetToolTip($cmbIndex,        (Get-AIOString 'tips.deploy.cmbIndex'))
    $toolTip.SetToolTip($btnBrowseVhd,    (Get-AIOString 'tips.deploy.btnBrowseVhd'))
    $toolTip.SetToolTip($btnRefreshDisks, (Get-AIOString 'tips.deploy.btnRefreshDisks'))
    $toolTip.SetToolTip($numSize,         (Get-AIOString 'tips.deploy.numSize'))
    $toolTip.SetToolTip($chkDynamic,      (Get-AIOString 'tips.deploy.chkDynamic'))
    $toolTip.SetToolTip($chkUEFI,         (Get-AIOString 'tips.deploy.chkUEFI'))
    $toolTip.SetToolTip($chkCompactOS,    (Get-AIOString 'tips.deploy.chkCompactOS'))
    $toolTip.SetToolTip($numEfiSize,      (Get-AIOString 'tips.deploy.numEfiSize'))
    $toolTip.SetToolTip($numMsrSize,      (Get-AIOString 'tips.deploy.numMsrSize'))
    $toolTip.SetToolTip($numRecSize,      (Get-AIOString 'tips.deploy.numRecSize'))
    $toolTip.SetToolTip($btnDeploy,       (Get-AIOString 'tips.deploy.btnDeploy'))
    $toolTip.SetToolTip($btnCancel,       (Get-AIOString 'tips.deploy.btnCancel'))
    $toolTip.SetToolTip($progressDeploy,  (Get-AIOString 'tips.deploy.progressDeploy'))
    $toolTip.SetToolTip($progressDeployFill, (Get-AIOString 'tips.deploy.progressDeployFill'))
    $toolTip.SetToolTip($progressImage,   (Get-AIOString 'tips.deploy.progressImage'))
    $toolTip.SetToolTip($lblDeployProgress, (Get-AIOString 'tips.deploy.lblDeployProgress'))

    $form.Add_FormClosing({
        if ($script:isDeploying -or $_.Cancel) { return }
        $confirm = [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOString 'deployvhd.close_confirm_body'),
            (Get-AIOString 'deployvhd.close_confirm_title'),
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question
        )

        if ($confirm -eq 'No') {
            $_.Cancel = $true
        } else {
        }
    })

    # ------------------------------------------------------------------
    # 6. Mostrar y limpiar
    # ------------------------------------------------------------------
    try {
        if (Get-Command -Name 'Initialize-AIOFormToolTips' -ErrorAction SilentlyContinue) { Initialize-AIOFormToolTips -Form $form -ToolTip $toolTip }
        $form.ShowDialog() | Out-Null
    } finally {
        $deployWatch.Stop()
        $deployTimer.Stop()
        $deployTimer.Dispose()
        $toolTip.Dispose()
        $form.Dispose()
        foreach ($font in $ownedFonts) {
            if ($null -ne $font) { try { $font.Dispose() } catch {} }
        }
    }
}
