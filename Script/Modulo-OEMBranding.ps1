# =================================================================
#  Modulo-OEMBranding
#
#  CONTENIDO   : Test-AIOOobeIntroMp4File, Get-AIOOobeIntroVideoStatus,
#                Set-AIOOobeIntroVideo, Restore-AIOOobeIntroVideo,
#                Get-AIOOemSlideshowIntervalPresets, Get-AIOOemSlideshowImages,
#                Build-AIOOemThemeContent, Invoke-AIOOemApplySlideshow,
#                Get-AIOOemPendingChangesSummary, Show-AIOOemApplySummaryDialog,
#                Show-OEMBranding-GUI
#  DEPENDENCIAS DEL NUCLEO (heredadas via dot-source):
#    - Write-Log              : registro de eventos
#    - $Script:IMAGE_MOUNTED  : estado de montaje (0 = sin imagen)
#    - $Script:MOUNT_DIR      : ruta al punto de montaje activo
#    - Mount-Hives            : montar colmenas offline del registro
#    - Unmount-Hives          : desmontar colmenas offline del registro
#    - Enable-Privileges      : elevar privilegios de token para reg offline
#    - Unlock-OfflineKey      : tomar propiedad de clave de registro offline
#    - Restore-KeyOwner       : restaurar propietario de clave de registro offline
#  CARGA       : . "$PSScriptRoot\Modulo-OEMBranding.ps1"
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

function Test-AIOOobeIntroMp4File {
    <#
    .SYNOPSIS
        Valida estructura MP4 (ftyp), codec H.264/HEVC/AV1/VP9, pista de audio y tamano.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return [PSCustomObject]@{
            IsValid          = $false
            IsH264           = $false
            CodecName        = ''
            UnsupportedCodec = ''
            HasAudio         = $false
            Width            = 0
            Height           = 0
            DurationSec      = [double]0
            Fps              = [double]0
            FrameCount       = [int64]0
            FileSizeKB       = 0
            FileSizeMB       = 0
            ErrorKey         = 'oem.oobe_video_err_invalid_mp4'
        }
    }

    $ext = [System.IO.Path]::GetExtension($Path)
    if (-not [string]::Equals($ext, '.mp4', [System.StringComparison]::OrdinalIgnoreCase)) {
        return [PSCustomObject]@{
            IsValid          = $false
            IsH264           = $false
            CodecName        = ''
            UnsupportedCodec = ''
            HasAudio         = $false
            Width            = 0
            Height           = 0
            DurationSec      = [double]0
            Fps              = [double]0
            FrameCount       = [int64]0
            FileSizeKB       = 0
            FileSizeMB       = 0
            ErrorKey         = 'oem.oobe_video_err_invalid_mp4'
        }
    }

    $fi = Get-Item -LiteralPath $Path -ErrorAction Stop
    $len = [int64]$fi.Length
    $sizeKB = [Math]::Round($len / 1KB, 1)
    $sizeMB = [Math]::Round($len / 1MB, 2)

    if ($len -lt 64) {
        return [PSCustomObject]@{
            IsValid          = $false
            IsH264           = $false
            CodecName        = ''
            UnsupportedCodec = ''
            HasAudio         = $false
            Width            = 0
            Height           = 0
            DurationSec      = [double]0
            Fps              = [double]0
            FrameCount       = [int64]0
            FileSizeKB       = $sizeKB
            FileSizeMB       = $sizeMB
            ErrorKey         = 'oem.oobe_video_err_invalid_mp4'
        }
    }

    $chunkSize = 65536
    $headCount = [int][Math]::Min([int64]$chunkSize, $len)
    $headBuf = New-Object byte[] $headCount
    $headRead = 0
    $tailRead = 0
    $tailBuf = $null
    $moovBuf = $null

    function Read-AIOOobeMp4U32([byte[]]$Buffer, [int]$Offset) {
        return (([uint32]$Buffer[$Offset] -shl 24) -bor ([uint32]$Buffer[$Offset + 1] -shl 16) -bor ([uint32]$Buffer[$Offset + 2] -shl 8) -bor [uint32]$Buffer[$Offset + 3])
    }

    function Get-AIOOobeMp4ChildBoxes([byte[]]$Buffer, [int]$Start, [int]$End) {
        $boxes = @()
        $p = $Start
        while (($p + 8) -le $End) {
            [int64]$sz = Read-AIOOobeMp4U32 $Buffer $p
            $t = [System.Text.Encoding]::ASCII.GetString($Buffer, $p + 4, 4)
            $hl = 8
            if ($sz -eq 1 -and ($p + 16) -le $End) {
                $sz = ([int64](Read-AIOOobeMp4U32 $Buffer ($p + 8)) -shl 32) -bor [int64](Read-AIOOobeMp4U32 $Buffer ($p + 12))
                $hl = 16
            } elseif ($sz -eq 0) {
                $sz = $End - $p
            }
            if ($sz -lt $hl -or ($p + $sz) -gt $End) { break }
            $boxes += [PSCustomObject]@{ Type = $t; BodyStart = [int]($p + $hl); End = [int]($p + $sz) }
            $p = [int]($p + $sz)
        }
        return $boxes
    }

    $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        $headRead = $fs.Read($headBuf, 0, $headCount)
        if ($len -gt $chunkSize) {
            $tailOffset = [Math]::Max([int64]$chunkSize, $len - $chunkSize)
            $tailCount = [int]($len - $tailOffset)
            if ($tailCount -gt 0) {
                $tailBuf = New-Object byte[] $tailCount
                [void]$fs.Seek($tailOffset, [System.IO.SeekOrigin]::Begin)
                $tailRead = $fs.Read($tailBuf, 0, $tailCount)
            }
        }
        if ($headRead -ge 12 -and [System.Text.Encoding]::ASCII.GetString($headBuf, 4, 4) -eq 'ftyp') {
            try {
                [int64]$pos = 0
                $boxHdr = New-Object byte[] 16
                while (($pos + 8) -le $len) {
                    [void]$fs.Seek($pos, [System.IO.SeekOrigin]::Begin)
                    if ($fs.Read($boxHdr, 0, 8) -lt 8) { break }
                    [int64]$bSz = Read-AIOOobeMp4U32 $boxHdr 0
                    $bType = [System.Text.Encoding]::ASCII.GetString($boxHdr, 4, 4)
                    $bHdrLen = 8
                    if ($bSz -eq 1 -and ($pos + 16) -le $len) {
                        if ($fs.Read($boxHdr, 8, 8) -lt 8) { break }
                        $bSz = ([int64](Read-AIOOobeMp4U32 $boxHdr 8) -shl 32) -bor [int64](Read-AIOOobeMp4U32 $boxHdr 12)
                        $bHdrLen = 16
                    } elseif ($bSz -eq 0) {
                        $bSz = $len - $pos
                    }
                    if ($bSz -lt $bHdrLen -or ($pos + $bSz) -gt $len) { break }
                    if ($bType -eq 'moov' -and ($bSz - $bHdrLen) -le 16MB) {
                        $bodyLen = [int]($bSz - $bHdrLen)
                        if ($bodyLen -gt 0) {
                            $moovBuf = New-Object byte[] $bodyLen
                            [void]$fs.Seek($pos + $bHdrLen, [System.IO.SeekOrigin]::Begin)
                            $moovRead = $fs.Read($moovBuf, 0, $bodyLen)
                            if ($moovRead -lt $bodyLen) { $moovBuf = $null }
                        }
                        break
                    }
                    $pos += $bSz
                }
            } catch {
                $moovBuf = $null
            }
        }
    } finally {
        $fs.Dispose()
    }

    if ($headRead -lt 12 -or [System.Text.Encoding]::ASCII.GetString($headBuf, 4, 4) -ne 'ftyp') {
        return [PSCustomObject]@{
            IsValid          = $false
            IsH264           = $false
            CodecName        = ''
            UnsupportedCodec = ''
            HasAudio         = $false
            Width            = 0
            Height           = 0
            DurationSec      = [double]0
            Fps              = [double]0
            FrameCount       = [int64]0
            FileSizeKB       = $sizeKB
            FileSizeMB       = $sizeMB
            ErrorKey         = 'oem.oobe_video_err_invalid_mp4'
        }
    }

    $headAscii = [System.Text.Encoding]::ASCII.GetString($headBuf, 0, $headRead)
    $tailAscii = if ($tailRead -gt 0 -and $null -ne $tailBuf) {
        [System.Text.Encoding]::ASCII.GetString($tailBuf, 0, $tailRead)
    } else {
        ''
    }
    $scanAscii = if ($tailAscii.Length -gt 0) { $headAscii + ' ' + $tailAscii } else { $headAscii }

    $isH264 = $scanAscii.Contains('avc1') -or $scanAscii.Contains('avc3')
    $unsupportedCodec = ''
    if (-not $isH264) {
        if ($scanAscii.Contains('hev1') -or $scanAscii.Contains('hvc1')) {
            $unsupportedCodec = 'HEVC (H.265)'
        } elseif ($scanAscii.Contains('av01')) {
            $unsupportedCodec = 'AV1'
        } elseif ($scanAscii.Contains('vp09')) {
            $unsupportedCodec = 'VP9'
        }
    }

    $codecName = if ($isH264) { 'H.264' } else { $unsupportedCodec }
    $hasAudio = $scanAscii.Contains('mp4a') -or $scanAscii.Contains('soun')
    $width = 0
    $height = 0
    $durationSec = [double]0
    $fps = [double]0
    $frameCount = [int64]0

    if ($null -ne $moovBuf -and $moovBuf.Length -ge 8) {
        try {
            foreach ($trak in @(Get-AIOOobeMp4ChildBoxes $moovBuf 0 $moovBuf.Length | Where-Object { $_.Type -eq 'trak' })) {
                $mdia = Get-AIOOobeMp4ChildBoxes $moovBuf $trak.BodyStart $trak.End | Where-Object { $_.Type -eq 'mdia' } | Select-Object -First 1
                if (-not $mdia) { continue }
                $mdiaKids = @(Get-AIOOobeMp4ChildBoxes $moovBuf $mdia.BodyStart $mdia.End)
                $hdlr = $mdiaKids | Where-Object { $_.Type -eq 'hdlr' } | Select-Object -First 1
                if (-not $hdlr -or ($hdlr.BodyStart + 12) -gt $hdlr.End) { continue }
                $handlerType = [System.Text.Encoding]::ASCII.GetString($moovBuf, $hdlr.BodyStart + 8, 4)
                if ($handlerType -ne 'vide') { continue }

                $mdhd = $mdiaKids | Where-Object { $_.Type -eq 'mdhd' } | Select-Object -First 1
                [uint32]$timescale = 0
                [uint64]$mdDur = 0
                if ($mdhd -and $mdhd.BodyStart -lt $mdhd.End) {
                    $mVer = [int]$moovBuf[$mdhd.BodyStart]
                    if ($mVer -eq 0 -and ($mdhd.BodyStart + 20) -le $mdhd.End) {
                        $timescale = Read-AIOOobeMp4U32 $moovBuf ($mdhd.BodyStart + 12)
                        $mdDur = [uint64](Read-AIOOobeMp4U32 $moovBuf ($mdhd.BodyStart + 16))
                    } elseif ($mVer -eq 1 -and ($mdhd.BodyStart + 32) -le $mdhd.End) {
                        $timescale = Read-AIOOobeMp4U32 $moovBuf ($mdhd.BodyStart + 20)
                        $mdDur = ([uint64](Read-AIOOobeMp4U32 $moovBuf ($mdhd.BodyStart + 24)) -shl 32) -bor [uint64](Read-AIOOobeMp4U32 $moovBuf ($mdhd.BodyStart + 28))
                    }
                }

                $minf = $mdiaKids | Where-Object { $_.Type -eq 'minf' } | Select-Object -First 1
                $stbl = if ($minf) { Get-AIOOobeMp4ChildBoxes $moovBuf $minf.BodyStart $minf.End | Where-Object { $_.Type -eq 'stbl' } | Select-Object -First 1 } else { $null }
                $stts = if ($stbl) { Get-AIOOobeMp4ChildBoxes $moovBuf $stbl.BodyStart $stbl.End | Where-Object { $_.Type -eq 'stts' } | Select-Object -First 1 } else { $null }
                if ($stts -and $timescale -gt 0 -and ($stts.BodyStart + 8) -le $stts.End) {
                    [uint32]$entryCount = Read-AIOOobeMp4U32 $moovBuf ($stts.BodyStart + 4)
                    [int64]$samples = 0
                    [int64]$totalDelta = 0
                    $ep = $stts.BodyStart + 8
                    for ($ei = [uint32]0; $ei -lt $entryCount -and ($ep + 8) -le $stts.End; $ei++) {
                        $sc = [int64](Read-AIOOobeMp4U32 $moovBuf $ep)
                        $sd = [int64](Read-AIOOobeMp4U32 $moovBuf ($ep + 4))
                        $samples += $sc
                        $totalDelta += ($sc * $sd)
                        $ep += 8
                    }
                    $candFps = [double]0
                    if ($samples -gt 0 -and $totalDelta -gt 0) {
                        $candFps = [Math]::Round(([double]$samples * [double]$timescale / [double]$totalDelta), 2)
                    } elseif ($samples -gt 0 -and $mdDur -gt 0) {
                        $candFps = [Math]::Round(([double]$samples * [double]$timescale / [double]$mdDur), 2)
                    }
                    if ($candFps -gt 0 -and $candFps -le 1000) {
                        $fps = $candFps
                        $frameCount = $samples
                    }
                }
                break
            }
        } catch {
            $fps = [double]0
            $frameCount = [int64]0
        }
    }

    $bufList = @(@{ Buf = $headBuf; Len = $headRead; Ascii = $headAscii })
    if ($tailAscii.Length -gt 0) {
        $bufList += @{ Buf = $tailBuf; Len = $tailRead; Ascii = $tailAscii }
    }

    foreach ($chunk in $bufList) {
        $cb = [byte[]]$chunk.Buf
        $cl = [int]$chunk.Len
        $ca = [string]$chunk.Ascii

        if ($durationSec -le 0) {
            $mi = $ca.IndexOf('mvhd')
            while ($mi -ge 0 -and ($mi + 24) -le $cl) {
                $ver = [int]$cb[$mi + 4]
                if ($ver -eq 0 -and ($mi + 24) -le $cl) {
                    $ts = ([uint32]$cb[$mi + 16] -shl 24) -bor ([uint32]$cb[$mi + 17] -shl 16) -bor ([uint32]$cb[$mi + 18] -shl 8) -bor [uint32]$cb[$mi + 19]
                    $dr = ([uint32]$cb[$mi + 20] -shl 24) -bor ([uint32]$cb[$mi + 21] -shl 16) -bor ([uint32]$cb[$mi + 22] -shl 8) -bor [uint32]$cb[$mi + 23]
                    if ($ts -gt 0) {
                        $cand = [Math]::Round(([double]$dr / [double]$ts), 1)
                        if ($cand -gt 0 -and $cand -lt 86400) { $durationSec = $cand; break }
                    }
                } elseif ($ver -eq 1 -and ($mi + 36) -le $cl) {
                    $ts = ([uint32]$cb[$mi + 24] -shl 24) -bor ([uint32]$cb[$mi + 25] -shl 16) -bor ([uint32]$cb[$mi + 26] -shl 8) -bor [uint32]$cb[$mi + 27]
                    $dHi = ([uint32]$cb[$mi + 28] -shl 24) -bor ([uint32]$cb[$mi + 29] -shl 16) -bor ([uint32]$cb[$mi + 30] -shl 8) -bor [uint32]$cb[$mi + 31]
                    $dLo = ([uint32]$cb[$mi + 32] -shl 24) -bor ([uint32]$cb[$mi + 33] -shl 16) -bor ([uint32]$cb[$mi + 34] -shl 8) -bor [uint32]$cb[$mi + 35]
                    $dr64 = ([uint64]$dHi -shl 32) -bor [uint64]$dLo
                    if ($ts -gt 0) {
                        $cand = [Math]::Round(([double]$dr64 / [double]$ts), 1)
                        if ($cand -gt 0 -and $cand -lt 86400) { $durationSec = $cand; break }
                    }
                }
                $mi = $ca.IndexOf('mvhd', $mi + 4)
            }
        }

        if ($width -le 0 -or $height -le 0) {
            foreach ($cc in @('avc1', 'avc3', 'hvc1', 'hev1', 'av01', 'vp09')) {
                $ci = $ca.IndexOf($cc)
                while ($ci -ge 0 -and ($ci + 32) -le $cl) {
                    $wCand = ([int]$cb[$ci + 28] -shl 8) -bor [int]$cb[$ci + 29]
                    $hCand = ([int]$cb[$ci + 30] -shl 8) -bor [int]$cb[$ci + 31]
                    if ($wCand -ge 64 -and $wCand -le 16384 -and $hCand -ge 64 -and $hCand -le 16384) {
                        $width = $wCand
                        $height = $hCand
                        break
                    }
                    $ci = $ca.IndexOf($cc, $ci + 4)
                }
                if ($width -gt 0 -and $height -gt 0) { break }
            }
        }
    }

    return [PSCustomObject]@{
        IsValid          = $true
        IsH264           = $isH264
        CodecName        = $codecName
        UnsupportedCodec = $unsupportedCodec
        HasAudio         = $hasAudio
        Width            = $width
        Height           = $height
        DurationSec      = $durationSec
        Fps              = $fps
        FrameCount       = $frameCount
        FileSizeKB       = $sizeKB
        FileSizeMB       = $sizeMB
        ErrorKey         = ''
    }
}

function Get-AIOOobeIntroVideoStatus {
    <#
    .SYNOPSIS
        Consulta si la imagen offline soporta personalizacion SFC-safe del video intro OOBE y su estado actual.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$MountDir
    )

    $cehDir = Join-Path $MountDir 'Windows\SystemApps\Microsoft.Windows.CloudExperienceHost_cw5n1h2txyewy'
    $origVideo = Join-Path $cehDir 'media\oobe-intro.mp4'
    $defaultJs = Join-Path $cehDir 'js\default.js'
    $optionalJs = Join-Path $cehDir 'lib\optional.js'
    $customVideo = Join-Path $cehDir 'media\oobe-intro-oem.mp4'
    $samplesDir = Join-Path $cehDir 'samples'
    $hookPath = Join-Path $samplesDir 'SampleImplementationCollection.js'

    $origExists = Test-Path -LiteralPath $origVideo -PathType Leaf
    $supported = (Test-Path -LiteralPath $cehDir -PathType Container) -and
                 $origExists -and
                 (Test-Path -LiteralPath $defaultJs -PathType Leaf) -and
                 (Test-Path -LiteralPath $optionalJs -PathType Leaf)

    $customVideoExists = Test-Path -LiteralPath $customVideo -PathType Leaf
    $customVideoSizeKB = 0
    if ($customVideoExists) {
        try {
            $customVideoSizeKB = [Math]::Round((Get-Item -LiteralPath $customVideo -ErrorAction Stop).Length / 1KB, 1)
        } catch {
            $customVideoSizeKB = 0
        }
    }

    $hookExists = Test-Path -LiteralPath $hookPath -PathType Leaf
    $hookOwnedByAIO = $false
    if ($hookExists) {
        try {
            $hookRaw = [System.IO.File]::ReadAllText($hookPath)
            if ($hookRaw -match 'AIO_OOBE_INTRO_HOOK') {
                $hookOwnedByAIO = $true
            }
        } catch {
            $hookOwnedByAIO = $false
        }
    }

    $isCustomized = $customVideoExists -or $hookOwnedByAIO

    return [PSCustomObject]@{
        Supported           = $supported
        PackageDir          = $cehDir
        OriginalVideoPath   = $origVideo
        OriginalVideoExists = $origExists
        CustomVideoPath     = $customVideo
        CustomVideoExists   = $customVideoExists
        CustomVideoSizeKB   = $customVideoSizeKB
        SamplesDir          = $samplesDir
        HookPath            = $hookPath
        HookExists          = $hookExists
        HookOwnedByAIO      = $hookOwnedByAIO
        IsCustomized        = $isCustomized
    }
}

function Set-AIOOobeIntroVideo {
    <#
    .SYNOPSIS
        Instala un video intro OOBE personalizado sin modificar archivos protegidos por SFC/WinSxS.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$MountDir,
        [Parameter(Mandatory = $true)]
        [string]$VideoSourcePath
    )

    $hasAioString = [bool](Get-Command -Name 'Get-AIOString' -ErrorAction SilentlyContinue)
    $hasWriteLog = [bool](Get-Command -Name 'Write-Log' -ErrorAction SilentlyContinue)

    $st = Get-AIOOobeIntroVideoStatus -MountDir $MountDir
    if (-not $st.Supported) {
        $msg = if ($hasAioString) { Get-AIOString 'oem.oobe_video_err_not_supported' } else { 'oem.oobe_video_err_not_supported' }
        throw $msg
    }
    if ($st.HookExists -and -not $st.HookOwnedByAIO) {
        $msg = if ($hasAioString) { Get-AIOString 'oem.oobe_video_err_foreign_hook' } else { 'oem.oobe_video_err_foreign_hook' }
        throw $msg
    }

    $mp4 = Test-AIOOobeIntroMp4File -Path $VideoSourcePath
    if (-not $mp4.IsValid) {
        $msg = if ($hasAioString) { Get-AIOString $mp4.ErrorKey } else { $mp4.ErrorKey }
        throw $msg
    }

    $origSizeBefore = (Get-Item -LiteralPath $st.OriginalVideoPath -ErrorAction Stop).Length

    if (-not (Test-Path -LiteralPath $st.SamplesDir -PathType Container)) {
        New-Item -Path $st.SamplesDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    Copy-Item -LiteralPath $VideoSourcePath -Destination $st.CustomVideoPath -Force -ErrorAction Stop

    $hookJs = @'
// AIO_OOBE_INTRO_HOOK v1 - AdminImagenOffline (Custom OEM OOBE intro video)
define([], function () {
    "use strict";
    try {
        if (typeof window !== "undefined" &&
            window.CloudExperienceHost &&
            CloudExperienceHost.Discovery &&
            typeof CloudExperienceHost.Discovery.getNavMesh === "function" &&
            !CloudExperienceHost.Discovery.__aioIntroHooked) {

            CloudExperienceHost.Discovery.__aioIntroHooked = true;
            var origGetNavMesh = CloudExperienceHost.Discovery.getNavMesh.bind(CloudExperienceHost.Discovery);

            CloudExperienceHost.Discovery.getNavMesh = function (experience) {
                return origGetNavMesh(experience).then(function (navMesh) {
                    try {
                        if (navMesh && typeof navMesh.getIntroVideoPath === "function") {
                            var origPath = navMesh.getIntroVideoPath();
                            if (origPath && typeof origPath === "string" && origPath.length > 0 &&
                                typeof Windows !== "undefined" &&
                                Windows.ApplicationModel &&
                                Windows.ApplicationModel.Package &&
                                Windows.ApplicationModel.Package.current &&
                                Windows.ApplicationModel.Package.current.installedLocation) {

                                return Windows.ApplicationModel.Package.current.installedLocation
                                    .getFileAsync("media\\oobe-intro-oem.mp4")
                                    .then(function (file) {
                                        return file.openReadAsync().then(function (stream) {
                                            var resolvedUrl = "../media/oobe-intro-oem.mp4";
                                            try {
                                                if (typeof MSApp !== "undefined" &&
                                                    typeof MSApp.createBlobFromRandomAccessStream === "function" &&
                                                    typeof URL !== "undefined" &&
                                                    typeof URL.createObjectURL === "function") {
                                                    var blob = MSApp.createBlobFromRandomAccessStream("video/mp4", stream);
                                                    resolvedUrl = URL.createObjectURL(blob);
                                                }
                                            } catch (e) {
                                                resolvedUrl = "../media/oobe-intro-oem.mp4";
                                            }
                                            navMesh.getIntroVideoPath = function () { return resolvedUrl; };
                                            return navMesh;
                                        }, function () {
                                            return navMesh;
                                        });
                                    }, function () {
                                        return navMesh;
                                    });
                            }
                        }
                    } catch (e) { }
                    return navMesh;
                });
            };
        }
    } catch (e) { }
    return "";
});
'@

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($st.HookPath, $hookJs, $utf8NoBom)

    if (-not (Test-Path -LiteralPath $st.CustomVideoPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $st.HookPath -PathType Leaf)) {
        $msg = if ($hasAioString) { Get-AIOString 'oem.err_oobe_video_missing' } else { 'oem.err_oobe_video_missing' }
        throw $msg
    }

    $origSizeAfter = (Get-Item -LiteralPath $st.OriginalVideoPath -ErrorAction Stop).Length
    if ($origSizeAfter -ne $origSizeBefore) {
        $msg = if ($hasAioString) { Get-AIOString 'oem.err_oobe_video_invalid' } else { 'oem.err_oobe_video_invalid' }
        throw $msg
    }

    if ($hasWriteLog) {
        Write-Log -LogLevel ACTION -Message "OEM_Branding: Video intro OOBE personalizado instalado -> $($st.CustomVideoPath) ($($mp4.FileSizeKB) KB)."
    }

    return (Get-AIOOobeIntroVideoStatus -MountDir $MountDir)
}

function Restore-AIOOobeIntroVideo {
    <#
    .SYNOPSIS
        Elimina el hook y el video intro OOBE personalizado dejando la imagen exactamente con el video original de Microsoft.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$MountDir
    )

    $hasWriteLog = [bool](Get-Command -Name 'Write-Log' -ErrorAction SilentlyContinue)
    $st = Get-AIOOobeIntroVideoStatus -MountDir $MountDir

    if ($st.CustomVideoExists) {
        Remove-Item -LiteralPath $st.CustomVideoPath -Force -ErrorAction Stop
    }

    if ($st.HookExists -and $st.HookOwnedByAIO) {
        Remove-Item -LiteralPath $st.HookPath -Force -ErrorAction Stop
    }

    if (Test-Path -LiteralPath $st.SamplesDir -PathType Container) {
        $remaining = @(Get-ChildItem -LiteralPath $st.SamplesDir -Force -ErrorAction SilentlyContinue)
        if ($remaining.Count -eq 0) {
            Remove-Item -LiteralPath $st.SamplesDir -Force -ErrorAction SilentlyContinue
        }
    }

    if ($hasWriteLog) {
        Write-Log -LogLevel ACTION -Message "OEM_Branding: Personalizacion de video intro OOBE restaurada al original de Windows."
    }

    return (Get-AIOOobeIntroVideoStatus -MountDir $MountDir)
}

function Get-AIOOemSlideshowIntervalPresets {
    <#
    .SYNOPSIS
        Devuelve los presets ordenados de intervalo para el slideshow de fondo de escritorio.
    #>
    [CmdletBinding()]
    param()

    return @(
        [PSCustomObject]@{ LabelKey = 'oem.slide_int_1m';  IntervalMs = [int]60000 }
        [PSCustomObject]@{ LabelKey = 'oem.slide_int_10m'; IntervalMs = [int]600000 }
        [PSCustomObject]@{ LabelKey = 'oem.slide_int_30m'; IntervalMs = [int]1800000 }
        [PSCustomObject]@{ LabelKey = 'oem.slide_int_1h';  IntervalMs = [int]3600000 }
        [PSCustomObject]@{ LabelKey = 'oem.slide_int_6h';  IntervalMs = [int]21600000 }
        [PSCustomObject]@{ LabelKey = 'oem.slide_int_1d';  IntervalMs = [int]86400000 }
    )
}

function Get-AIOOemSlideshowImages {
    <#
    .SYNOPSIS
        Enumera las imagenes validas (.jpg, .jpeg, .png, .bmp) de nivel superior en una carpeta,
        omitiendo archivos vacios y puntos de reanalisis (reparse points), ordenadas con OrdinalIgnoreCase.
    #>
    [CmdletBinding()]
    param(
        [string]$FolderPath = ''
    )

    if ([string]::IsNullOrWhiteSpace($FolderPath) -or
        -not (Test-Path -LiteralPath $FolderPath -PathType Container)) {
        return @()
    }

    $allowedExt = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    [void]$allowedExt.Add('.jpg')
    [void]$allowedExt.Add('.jpeg')
    [void]$allowedExt.Add('.png')
    [void]$allowedExt.Add('.bmp')

    $files = @(Get-ChildItem -LiteralPath $FolderPath -File -ErrorAction SilentlyContinue | Where-Object {
        (($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) -and
        ($_.Length -gt 0) -and
        ($allowedExt.Contains([System.IO.Path]::GetExtension($_.Name)))
    })

    if ($files.Count -gt 1) {
        $typed = [System.IO.FileInfo[]]$files
        $keys = New-Object string[] $typed.Length
        for ($i = 0; $i -lt $typed.Length; $i++) {
            $keys[$i] = $typed[$i].Name
        }
        [System.Array]::Sort($keys, $typed, [System.StringComparer]::OrdinalIgnoreCase)
        $files = $typed
    }

    return @($files)
}

function Get-AIOOemThemeEncoding {
    param([AllowEmptyString()][string]$Content = '')
    foreach ($ch in $Content.ToCharArray()) {
        if ([int]$ch -gt 127) {
            return [System.Text.Encoding]::Unicode
        }
    }
    return [System.Text.Encoding]::ASCII
}

function Get-AIOOemCursorsSectionFromRegistry {
    <#
    .SYNOPSIS
        Lee un esquema de punteros personalizado desde OfflineUser\Control Panel\Cursors sin expandir %SystemRoot%.
        Devuelve $null si la colmena no esta montada o si solo tiene los valores predeterminados de Aero.
    #>
    [CmdletBinding()]
    param(
        [string]$UserSubKey = 'OfflineUser\Control Panel\Cursors',
        [Microsoft.Win32.RegistryKey]$BaseKey = $null
    )

    $stdAeroDefaults = @{
        'AppStarting' = '%SystemRoot%\cursors\aero_working.ani'
        'Arrow'       = '%SystemRoot%\cursors\aero_arrow.cur'
        'Crosshair'   = ''
        'Hand'        = '%SystemRoot%\cursors\aero_link.cur'
        'Help'        = '%SystemRoot%\cursors\aero_helpsel.cur'
        'IBeam'       = ''
        'No'          = '%SystemRoot%\cursors\aero_unavail.cur'
        'NWPen'       = '%SystemRoot%\cursors\aero_pen.cur'
        'Person'      = '%SystemRoot%\cursors\aero_person.cur'
        'Pin'         = '%SystemRoot%\cursors\aero_pin.cur'
        'SizeAll'     = '%SystemRoot%\cursors\aero_move.cur'
        'SizeNESW'    = '%SystemRoot%\cursors\aero_nesw.cur'
        'SizeNS'      = '%SystemRoot%\cursors\aero_ns.cur'
        'SizeNWSE'    = '%SystemRoot%\cursors\aero_nwse.cur'
        'SizeWE'      = '%SystemRoot%\cursors\aero_ew.cur'
        'UpArrow'     = '%SystemRoot%\cursors\aero_up.cur'
        'Wait'        = '%SystemRoot%\cursors\aero_busy.ani'
    }
    $roleOrder = @('AppStarting','Arrow','Crosshair','Hand','Help','IBeam','No','NWPen','Person','Pin','SizeAll','SizeNESW','SizeNS','SizeNWSE','SizeWE','UpArrow','Wait')

    $root = if ($null -ne $BaseKey) { $BaseKey } else { [Microsoft.Win32.Registry]::LocalMachine }
    $k = $null
    try {
        $k = $root.OpenSubKey($UserSubKey, $false)
        if ($null -eq $k) { return $null }

        $schemeName = [string]$k.GetValue('', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $schemeName = $schemeName.Trim()
        $roleMap = @{}
        $isCustom = ($schemeName.Length -gt 0 -and -not [string]::Equals($schemeName, 'Windows Default', [System.StringComparison]::OrdinalIgnoreCase))

        foreach ($rn in $roleOrder) {
            $rawVal = $k.GetValue($rn, '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $strVal = if ($null -ne $rawVal) { ([string]$rawVal).Trim() } else { '' }
            $roleMap[$rn] = $strVal
            if (-not $isCustom) {
                $defVal = [string]$stdAeroDefaults[$rn]
                if ($rn -in @('Pin', 'Person') -and [string]::IsNullOrEmpty($strVal)) {
                    continue
                }
                if (-not [string]::Equals($strVal, $defVal, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $isCustom = $true
                }
            }
        }

        if (-not $isCustom) { return $null }
        return [PSCustomObject]@{
            SchemeName = if ([string]::IsNullOrWhiteSpace($schemeName)) { 'CustomCursors' } else { $schemeName }
            RoleMap    = $roleMap
        }
    } catch {
        return $null
    } finally {
        if ($null -ne $k) { try { $k.Dispose() } catch {} }
    }
}

function Build-AIOOemThemeContent {
    <#
    .SYNOPSIS
        Construye el contenido INI de oem.theme para fondo unico o slideshow rotativo.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$WallpaperPath,
        [ValidateSet('Dark', 'Light')][string]$ThemeMode = 'Light',
        [string]$SlideshowRootPath = '',
        [int]$SlideshowIntervalMs = 600000,
        [bool]$SlideshowShuffle = $true,
        [switch]$OmitCursorsSection,
        [hashtable]$CursorsOverride = $null,
        [string]$CursorsSchemeName = '',
        [string]$WallpaperStyle = '10'
    )

    $roleOrder = @('AppStarting','Arrow','Crosshair','Hand','Help','IBeam','No','NWPen','Person','Pin','SizeAll','SizeNESW','SizeNS','SizeNWSE','SizeWE','UpArrow','Wait')
    $cursorsBlock = if ($null -ne $CursorsOverride) {
        $sbCur = New-Object System.Text.StringBuilder
        [void]$sbCur.Append("`r`n[Control Panel\Cursors]`r`n")
        foreach ($rn in $roleOrder) {
            $cv = if ($CursorsOverride.ContainsKey($rn) -and $null -ne $CursorsOverride[$rn]) { [string]$CursorsOverride[$rn] } else { '' }
            [void]$sbCur.Append("$rn=$cv`r`n")
        }
        $defName = if (-not [string]::IsNullOrWhiteSpace($CursorsSchemeName)) { $CursorsSchemeName.Trim() } else { 'CustomCursors' }
        [void]$sbCur.Append("DefaultValue=$defName")
        $sbCur.ToString()
    } elseif ($OmitCursorsSection) {
        ''
    } else {
        @"

[Control Panel\Cursors]
AppStarting=%SystemRoot%\cursors\aero_working.ani
Arrow=%SystemRoot%\cursors\aero_arrow.cur
Crosshair=
Hand=%SystemRoot%\cursors\aero_link.cur
Help=%SystemRoot%\cursors\aero_helpsel.cur
IBeam=
No=%SystemRoot%\cursors\aero_unavail.cur
NWPen=%SystemRoot%\cursors\aero_pen.cur
SizeAll=%SystemRoot%\cursors\aero_move.cur
SizeNESW=%SystemRoot%\cursors\aero_nesw.cur
SizeNS=%SystemRoot%\cursors\aero_ns.cur
SizeNWSE=%SystemRoot%\cursors\aero_nwse.cur
SizeWE=%SystemRoot%\cursors\aero_ew.cur
UpArrow=%SystemRoot%\cursors\aero_up.cur
Wait=%SystemRoot%\cursors\aero_busy.ani
DefaultValue=Windows Default
DefaultValue.MUI=@main.cpl,-1020
"@
    }

    $desktopSep = if ($null -eq $CursorsOverride -and $OmitCursorsSection) { "`r`n" } else { "`r`n`r`n" }

    $slideshowBlock = ''
    if (-not [string]::IsNullOrWhiteSpace($SlideshowRootPath)) {
        $shuffleVal = if ($SlideshowShuffle) { 1 } else { 0 }
        $slideshowBlock = @"


[Slideshow]
Interval=$SlideshowIntervalMs
Shuffle=$shuffleVal
ImagesRootPath=$SlideshowRootPath
"@
    }

    $content = @"
[Theme]
DisplayName=OEM Theme
SetLogonBackground=0

; Computer - SHIDI_SERVER
[CLSID\{20D04FE0-3AEA-1069-A2D8-08002B30309D}\DefaultIcon]
DefaultValue=%SystemRoot%\System32\imageres.dll,-109

; UsersFiles - SHIDI_USERFILES
[CLSID\{59031A47-3F72-44A7-89C5-5595FE6B30EE}\DefaultIcon]
DefaultValue=%SystemRoot%\System32\imageres.dll,-123

; Recycle Bin - SHIDI_RECYCLERFULL SHIDI_RECYCLER
[CLSID\{645FF040-5081-101B-9F08-00AA002F954E}\DefaultIcon]
Full=%SystemRoot%\System32\imageres.dll,-54
Empty=%SystemRoot%\System32\imageres.dll,-55
$cursorsBlock$desktopSep[Control Panel\Desktop]
Wallpaper=$WallpaperPath
TileWallpaper=0
WallpaperStyle=$WallpaperStyle
Pattern=

[VisualStyles]
Path=%ResourceDir%\Themes\Aero\Aero.msstyles
ColorStyle=NormalColor
Size=NormalSize
AutoColorization=1
ColorizationColor=0XC40078D4
SystemMode=$ThemeMode
AppMode=$ThemeMode

[boot]
SCRNSAVE.EXE=

[MasterThemeSelector]
MTSM=RJSPBS

[Sounds]
SchemeName=@%SystemRoot%\System32\mmres.dll,-800$slideshowBlock
"@

    return $content
}

function Invoke-AIOOemApplySlideshow {
    <#
    .SYNOPSIS
        Inyecta una carpeta de fondos rotativos (Slideshow), escribe oem.theme en Themes y perfil Default,
        y configura las claves offline de registro correspondientes.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$MountDir,
        [Parameter(Mandatory = $true)][string]$SourceFolder,
        [int]$IntervalMs = 600000,
        [bool]$Shuffle = $true,
        [ValidateSet('Dark', 'Light')][string]$ThemeMode = 'Light',
        [scriptblock]$SetOfflineKeyCallback = $null,
        [hashtable]$CursorsOverride = $null,
        [string]$CursorsSchemeName = '',
        [string]$CursorsRegistrySubKey = 'OfflineUser\Control Panel\Cursors'
    )

    $hasAioString = [bool](Get-Command -Name 'Get-AIOString' -ErrorAction SilentlyContinue)
    $hasWriteLog  = [bool](Get-Command -Name 'Write-Log' -ErrorAction SilentlyContinue)

    $images = @(Get-AIOOemSlideshowImages -FolderPath $SourceFolder)
    if ($images.Count -eq 0) {
        $errMsg = if ($hasAioString) { Get-AIOString 'oem.err_wall_folder_empty' } else { 'oem.err_wall_folder_empty' }
        throw $errMsg
    }

    $destDir = Join-Path $MountDir 'Windows\Web\Wallpaper\Corporate\Slideshow'
    if (-not (Test-Path -LiteralPath $destDir -PathType Container)) {
        New-Item -Path $destDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    Get-ChildItem -LiteralPath $destDir -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
        Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop
    }

    $copiedFiles = New-Object 'System.Collections.Generic.List[string]'
    $index = 1
    foreach ($img in $images) {
        $ext = [System.IO.Path]::GetExtension($img.Name).ToLowerInvariant()
        $destName = [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, 'slide_{0:D3}{1}', $index, $ext)
        $destPath = Join-Path $destDir $destName
        Copy-Item -LiteralPath $img.FullName -Destination $destPath -Force -ErrorAction Stop
        [void]$copiedFiles.Add($destPath)
        $index++
    }

    $firstExt          = [System.IO.Path]::GetExtension($images[0].Name).ToLowerInvariant()
    $firstFileName     = "slide_001$firstExt"
    $firstWallInternal = "C:\Windows\Web\Wallpaper\Corporate\Slideshow\$firstFileName"
    $firstWallTheme    = "%SystemRoot%\Web\Wallpaper\Corporate\Slideshow\$firstFileName"
    $slideRootTheme    = '%SystemRoot%\Web\Wallpaper\Corporate\Slideshow'

    $effectiveCursors = $CursorsOverride
    $effectiveCursorScheme = $CursorsSchemeName
    if ($null -eq $effectiveCursors) {
        $regCursors = Get-AIOOemCursorsSectionFromRegistry -UserSubKey $CursorsRegistrySubKey
        if ($null -ne $regCursors) {
            $effectiveCursors = $regCursors.RoleMap
            $effectiveCursorScheme = $regCursors.SchemeName
        }
    }

    $themeParams = @{
        WallpaperPath       = $firstWallTheme
        ThemeMode           = $ThemeMode
        SlideshowRootPath   = $slideRootTheme
        SlideshowIntervalMs = $IntervalMs
        SlideshowShuffle    = $Shuffle
    }
    if ($null -ne $effectiveCursors) {
        $themeParams['CursorsOverride'] = $effectiveCursors
        $themeParams['CursorsSchemeName'] = $effectiveCursorScheme
    } else {
        $themeParams['OmitCursorsSection'] = $true
    }
    $oemThemeContent = Build-AIOOemThemeContent @themeParams
    $oemThemeEncoding = Get-AIOOemThemeEncoding -Content $oemThemeContent

    $sysThemeDir = Join-Path $MountDir 'Windows\Resources\Themes'
    if (-not (Test-Path -LiteralPath $sysThemeDir -PathType Container)) {
        New-Item -Path $sysThemeDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }
    $sysThemePath = Join-Path $sysThemeDir 'oem.theme'
    [System.IO.File]::WriteAllText($sysThemePath, $oemThemeContent, $oemThemeEncoding)

    $userThemeDir = Join-Path $MountDir 'Users\Default\AppData\Local\Microsoft\Windows\Themes'
    if (-not (Test-Path -LiteralPath $userThemeDir -PathType Container)) {
        New-Item -Path $userThemeDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }
    $userThemePath = Join-Path $userThemeDir 'oem.theme'
    [System.IO.File]::WriteAllText($userThemePath, $oemThemeContent, $oemThemeEncoding)

    $writeKey = {
        param([string]$SubPath, [hashtable]$Values)
        if ($null -ne $SetOfflineKeyCallback) {
            & $SetOfflineKeyCallback $SubPath $Values
        } else {
            Set-OfflineKey -SubPath $SubPath -Values $Values
        }
    }

    $shuffleDword = if ($Shuffle) { 1 } else { 0 }

    & $writeKey 'OfflineUser\Control Panel\Desktop' @{
        'Wallpaper'      = @{ Value = $firstWallInternal; Type = 'String' }
        'WallpaperStyle' = @{ Value = '10';               Type = 'String' }
        'TileWallpaper'  = @{ Value = '0';                Type = 'String' }
    }
    & $writeKey 'OfflineUser\Control Panel\Personalization\Desktop Slideshow' @{
        'Interval'          = @{ Value = [int]$IntervalMs;   Type = 'DWord' }
        'Shuffle'           = @{ Value = [int]$shuffleDword; Type = 'DWord' }
        'AnimationDuration' = @{ Value = 1000;               Type = 'DWord' }
    }
    & $writeKey 'OfflineUser\Software\Microsoft\Windows\CurrentVersion\Themes' @{
        'CurrentTheme' = @{ Value = 'C:\Windows\Resources\Themes\oem.theme'; Type = 'String' }
    }
    & $writeKey 'OfflineSoftware\Microsoft\Windows\CurrentVersion\Themes' @{
        'InstallTheme'      = @{ Value = '%SystemRoot%\Resources\Themes\oem.theme'; Type = 'String' }
        'InstallThemeLight' = @{ Value = '%SystemRoot%\Resources\Themes\oem.theme'; Type = 'String' }
    }
    if (Test-Path -LiteralPath (Join-Path $MountDir 'Windows\SysWOW64')) {
        & $writeKey 'OfflineSoftware\WOW6432Node\Microsoft\Windows\CurrentVersion\Themes' @{
            'InstallTheme'      = @{ Value = '%SystemRoot%\Resources\Themes\oem.theme'; Type = 'String' }
            'InstallThemeLight' = @{ Value = '%SystemRoot%\Resources\Themes\oem.theme'; Type = 'String' }
        }
    }

    $cursorLogNote = if ($null -ne $effectiveCursors) { ", Cursores: '$effectiveCursorScheme'" } else { '' }
    if ($hasWriteLog) {
        Write-Log -LogLevel INFO -Message "OEM_Branding: Slideshow aplicado -> $($copiedFiles.Count) imagen(es) en $destDir (Intervalo: ${IntervalMs}ms, Shuffle: $Shuffle, Tema: $ThemeMode$cursorLogNote)."
    }

    return [PSCustomObject]@{
        ImageCount             = $copiedFiles.Count
        DestinationDir         = $destDir
        FirstWallpaperPath     = $firstWallInternal
        ThemePath              = $sysThemePath
        IntervalMs             = [int]$IntervalMs
        Shuffle                = [bool]$Shuffle
        CopiedFiles            = @($copiedFiles.ToArray())
        CustomCursorsPreserved = ($null -ne $effectiveCursors)
        CustomCursorsScheme    = if ($null -ne $effectiveCursors) { $effectiveCursorScheme } else { '' }
    }
}

function Get-AIOOemPendingChangesSummary {
    <#
    .SYNOPSIS
        Construye el resumen estructurado de cambios pendientes y advertencias antes de aplicar OEM Branding.
    #>
    [CmdletBinding()]
    param(
        [string]$MountDir = '',
        [string]$OsName = '',
        [string]$Edition = '',
        [string]$EditionCategory = '',
        [int]$Build = 0,
        [string]$WallpaperPath = '',
        [ValidateSet('Single', 'Folder')][string]$WallpaperMode = 'Single',
        [int]$SlideshowIntervalMs = 600000,
        [bool]$SlideshowShuffle = $true,
        [string]$LockScreenPath = '',
        [string]$AvatarPath = '',
        [ValidateSet('None', 'Dark', 'Light')][string]$ThemeMode = 'None',
        [bool]$ForcePolicy = $false,
        [string]$Manufacturer = '',
        [string]$Model = '',
        [string]$SupportUrl = '',
        [string]$SupportPhone = '',
        [string]$SupportHours = '',
        [string]$OobeVideoPath = '',
        [string]$ToolsDir = ''
    )

    $resolvedToolsDir = $ToolsDir
    if ([string]::IsNullOrWhiteSpace($resolvedToolsDir)) {
        $parentDir = Split-Path -Path $PSScriptRoot -Parent
        $resolvedToolsDir = Join-Path $parentDir 'Tools'
    }

    $items = New-Object 'System.Collections.Generic.List[object]'
    $warnings = New-Object 'System.Collections.Generic.List[string]'

    $gpoLockOk = ($EditionCategory -match 'Enterprise|Education|Server|LTSC') -or
                 ($EditionCategory -eq 'Pro' -and $Build -ge 22621)

    $wallWillApply = $false
    $wallSlideshowWillApply = $false
    if (-not [string]::IsNullOrWhiteSpace($WallpaperPath)) {
        if ($WallpaperMode -eq 'Folder') {
            $imgs = @(Get-AIOOemSlideshowImages -FolderPath $WallpaperPath)
            if ($imgs.Count -gt 0) {
                $wallSlideshowWillApply = $true
                $presets = @(Get-AIOOemSlideshowIntervalPresets)
                $matchedPreset = $presets | Where-Object { $_.IntervalMs -eq $SlideshowIntervalMs } | Select-Object -First 1
                $intLabel = if ($null -ne $matchedPreset) {
                    Get-AIOString $matchedPreset.LabelKey
                } else {
                    "$([Math]::Max(1, [int][Math]::Round($SlideshowIntervalMs / 60000.0))) min"
                }
                $shuffleTag = if ($SlideshowShuffle) { Get-AIOString 'oem.slide_shuffle_tag' } else { '' }
                $folderLeaf = [System.IO.Path]::GetFileName($WallpaperPath.TrimEnd('\', '/'))
                if ([string]::IsNullOrWhiteSpace($folderLeaf)) { $folderLeaf = $WallpaperPath }
                [void]$items.Add([PSCustomObject]@{
                    Label  = Get-AIOString 'oem.sum_lbl_wall_slideshow'
                    Method = (Get-AIOString 'oem.method_wall_slideshow' $imgs.Count $intLabel $shuffleTag)
                    Detail = "$($imgs.Count) img — $folderLeaf"
                    Target = 'Windows\Web\Wallpaper\Corporate\Slideshow + Windows\Resources\Themes\oem.theme + Default User'
                })
                if ($ForcePolicy) {
                    [void]$warnings.Add((Get-AIOString 'oem.sum_warn_slideshow_policy'))
                }
            } else {
                [void]$warnings.Add((Get-AIOString 'oem.sum_warn_wall_folder_empty' $WallpaperPath))
            }
        } else {
            if (Test-Path -LiteralPath $WallpaperPath -PathType Leaf) {
                $wallWillApply = $true
                $wallExt = [System.IO.Path]::GetExtension($WallpaperPath)
                $wallMethod = if ($ForcePolicy) { Get-AIOString 'oem.method_wall_csp' } else { Get-AIOString 'oem.method_wall_theme' }
                [void]$items.Add([PSCustomObject]@{
                    Label  = Get-AIOString 'oem.sum_lbl_wall'
                    Method = $wallMethod
                    Detail = [System.IO.Path]::GetFileName($WallpaperPath)
                    Target = "Windows\Web\Wallpaper\Corporate\background$wallExt + oem.theme + Default User"
                })
            } else {
                [void]$warnings.Add((Get-AIOString 'oem.sum_warn_file_missing' (Get-AIOString 'oem.sum_lbl_wall') $WallpaperPath))
            }
        }
    }

    $lockWillApply = $false
    if (-not [string]::IsNullOrWhiteSpace($LockScreenPath)) {
        if (Test-Path -LiteralPath $LockScreenPath -PathType Leaf) {
            $lockExt = [System.IO.Path]::GetExtension($LockScreenPath)
            $lockFile = [System.IO.Path]::GetFileName($LockScreenPath)
            if ($ForcePolicy) {
                $lockWillApply = $true
                $lockMethod = if ($gpoLockOk) { Get-AIOString 'oem.method_lock_csp_gpo' } else { Get-AIOString 'oem.method_lock_csp_nogpo' }
                $lockTarget = if ($gpoLockOk) {
                    "Windows\Web\Screen\Corporate\lockscreen$lockExt + PersonalizationCSP + Policies\Personalization"
                } else {
                    "Windows\Web\Screen\Corporate\lockscreen$lockExt + PersonalizationCSP"
                }
                [void]$items.Add([PSCustomObject]@{
                    Label  = Get-AIOString 'oem.sum_lbl_lock'
                    Method = $lockMethod
                    Detail = $lockFile
                    Target = $lockTarget
                })
                if (-not $gpoLockOk) {
                    [void]$warnings.Add((Get-AIOString 'oem.sum_warn_gpo_unsupported' $Edition $Build))
                }
            } else {
                $zipSource = Join-Path $resolvedToolsDir 'SetLockScreen.zip'
                if (Test-Path -LiteralPath $zipSource -PathType Leaf) {
                    $lockWillApply = $true
                    [void]$items.Add([PSCustomObject]@{
                        Label  = Get-AIOString 'oem.sum_lbl_lock'
                        Method = Get-AIOString 'oem.method_lock_active_setup'
                        Detail = $lockFile
                        Target = "Windows\Web\Screen\Corporate\lockscreen$lockExt + Program Files\CorporateIT\SetLockScreen.exe + Active Setup"
                    })
                } else {
                    $lockWillApply = $true
                    [void]$items.Add([PSCustomObject]@{
                        Label  = Get-AIOString 'oem.sum_lbl_lock'
                        Method = Get-AIOString 'oem.method_lock_active_setup'
                        Detail = $lockFile
                        Target = "Windows\Web\Screen\Corporate\lockscreen$lockExt + Spotlight Off"
                    })
                    [void]$warnings.Add((Get-AIOString 'oem.sum_warn_lockzip_missing'))
                }
            }
        } else {
            [void]$warnings.Add((Get-AIOString 'oem.sum_warn_file_missing' (Get-AIOString 'oem.sum_lbl_lock') $LockScreenPath))
        }
    }

    if ($ThemeMode -ne 'None') {
        $themeLabel = if ($ThemeMode -eq 'Dark') { Get-AIOString 'oem.rad_theme_dark' } else { Get-AIOString 'oem.rad_theme_light' }
        [void]$items.Add([PSCustomObject]@{
            Label  = Get-AIOString 'oem.sum_lbl_theme'
            Method = Get-AIOString 'oem.method_theme' $themeLabel
            Detail = $themeLabel
            Target = 'OfflineUser + OfflineSoftware (Personalize)'
        })
    }

    $metaPairs = New-Object 'System.Collections.Generic.List[string]'
    if (-not [string]::IsNullOrWhiteSpace($Manufacturer)) { [void]$metaPairs.Add("$(Get-AIOString 'oem.sum_meta_fab'): $Manufacturer") }
    if (-not [string]::IsNullOrWhiteSpace($Model))        { [void]$metaPairs.Add("$(Get-AIOString 'oem.sum_meta_model'): $Model") }
    if (-not [string]::IsNullOrWhiteSpace($SupportUrl))   { [void]$metaPairs.Add("$(Get-AIOString 'oem.sum_meta_url'): $SupportUrl") }
    if (-not [string]::IsNullOrWhiteSpace($SupportPhone)) { [void]$metaPairs.Add("$(Get-AIOString 'oem.sum_meta_phone'): $SupportPhone") }
    if (-not [string]::IsNullOrWhiteSpace($SupportHours)) { [void]$metaPairs.Add("$(Get-AIOString 'oem.sum_meta_hours'): $SupportHours") }
    if ($metaPairs.Count -gt 0) {
        [void]$items.Add([PSCustomObject]@{
            Label  = Get-AIOString 'oem.sum_lbl_oem_meta'
            Method = Get-AIOString 'oem.method_oem_meta'
            Detail = ($metaPairs -join ' | ')
            Target = 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\OEMInformation'
        })
    }

    if (-not [string]::IsNullOrWhiteSpace($AvatarPath)) {
        if (Test-Path -LiteralPath $AvatarPath -PathType Leaf) {
            [void]$items.Add([PSCustomObject]@{
                Label  = Get-AIOString 'oem.sum_lbl_avatar'
                Method = Get-AIOString 'oem.method_avatar'
                Detail = [System.IO.Path]::GetFileName($AvatarPath)
                Target = 'ProgramData\Microsoft\User Account Pictures (32/40/48/192/448 px)'
            })
        } else {
            [void]$warnings.Add((Get-AIOString 'oem.sum_warn_file_missing' (Get-AIOString 'oem.sum_lbl_avatar') $AvatarPath))
        }
    }

    if ($ForcePolicy) {
        if ($wallWillApply -or $lockWillApply) {
            $permMethod = if ($gpoLockOk) { Get-AIOString 'oem.method_perm_lock_ok' } else { Get-AIOString 'oem.method_perm_lock_partial' }
            $permTarget = if ($lockWillApply -and $gpoLockOk) { 'PersonalizationCSP + Policies\Personalization' } else { 'PersonalizationCSP' }
            [void]$items.Add([PSCustomObject]@{
                Label  = Get-AIOString 'oem.sum_lbl_policy'
                Method = $permMethod
                Detail = $permMethod
                Target = $permTarget
            })
        } elseif (-not $wallSlideshowWillApply) {
            [void]$warnings.Add((Get-AIOString 'oem.sum_warn_policy_noop'))
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($OobeVideoPath)) {
        if (Test-Path -LiteralPath $OobeVideoPath -PathType Leaf) {
            $mp4 = Test-AIOOobeIntroMp4File -Path $OobeVideoPath
            $ovSt = $null
            if (-not [string]::IsNullOrWhiteSpace($MountDir)) {
                $ovSt = Get-AIOOobeIntroVideoStatus -MountDir $MountDir
            }

            if (-not $mp4.IsValid) {
                [void]$warnings.Add((Get-AIOString $mp4.ErrorKey))
            } elseif ($null -ne $ovSt -and -not $ovSt.Supported) {
                [void]$warnings.Add((Get-AIOString 'oem.oobe_video_err_not_supported'))
            } elseif ($null -ne $ovSt -and $ovSt.HookExists -and -not $ovSt.HookOwnedByAIO) {
                [void]$warnings.Add((Get-AIOString 'oem.oobe_video_err_foreign_hook'))
            } else {
                $oobeDetails = New-Object 'System.Collections.Generic.List[string]'
                [void]$oobeDetails.Add([System.IO.Path]::GetFileName($OobeVideoPath))
                if (-not [string]::IsNullOrWhiteSpace($mp4.CodecName)) { [void]$oobeDetails.Add($mp4.CodecName) }
                if ($mp4.Width -gt 0 -and $mp4.Height -gt 0) { [void]$oobeDetails.Add("$($mp4.Width)x$($mp4.Height)") }
                if ($mp4.Fps -gt 0) {
                    $fpsTxt = [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0:0.##} FPS', $mp4.Fps)
                    [void]$oobeDetails.Add($fpsTxt)
                }
                if ($mp4.DurationSec -gt 0) {
                    $durTxt = [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0:0.0}s', $mp4.DurationSec)
                    [void]$oobeDetails.Add($durTxt)
                }
                $sizeTxt = [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0:0.00} MB', $mp4.FileSizeMB)
                [void]$oobeDetails.Add($sizeTxt)

                [void]$items.Add([PSCustomObject]@{
                    Label  = Get-AIOString 'oem.sum_lbl_oobe_video'
                    Method = Get-AIOString 'oem.method_oobe_video'
                    Detail = ($oobeDetails -join ' | ')
                    Target = 'CloudExperienceHost\media\oobe-intro-oem.mp4 + samples\SampleImplementationCollection.js'
                })

                if (-not [string]::IsNullOrWhiteSpace($mp4.UnsupportedCodec)) {
                    [void]$warnings.Add((Get-AIOString 'oem.sum_warn_oobe_codec' $mp4.UnsupportedCodec))
                }
                if ($mp4.Fps -gt 0 -and ($mp4.Fps -lt 23.0 -or $mp4.Fps -gt 60.5)) {
                    $warnFpsTxt = [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0:0.##}', $mp4.Fps)
                    [void]$warnings.Add((Get-AIOString 'oem.sum_warn_oobe_fps' $warnFpsTxt))
                }
                if ($mp4.FileSizeMB -gt 50) {
                    $warnSizeTxt = [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0:0.00}', $mp4.FileSizeMB)
                    [void]$warnings.Add((Get-AIOString 'oem.sum_warn_oobe_size' $warnSizeTxt))
                }
            }
        } else {
            [void]$warnings.Add((Get-AIOString 'oem.sum_warn_file_missing' (Get-AIOString 'oem.sum_lbl_oobe_video') $OobeVideoPath))
        }
    }

    $headerText = Get-AIOString 'oem.os_detected' $OsName $Edition $EditionCategory $Build
    $targetPrefix = Get-AIOString 'oem.sum_target_prefix'

    $plainLines = New-Object 'System.Collections.Generic.List[string]'
    [void]$plainLines.Add((Get-AIOString 'oem.sum_sec_actions'))
    if ($items.Count -eq 0) {
        [void]$plainLines.Add("  - $(Get-AIOString 'oem.sum_no_actions')")
    } else {
        foreach ($it in $items) {
            [void]$plainLines.Add("  - [$($it.Label)] $($it.Detail)")
            [void]$plainLines.Add("    $($targetPrefix): $($it.Target)")
        }
    }
    if ($warnings.Count -gt 0) {
        [void]$plainLines.Add('')
        [void]$plainLines.Add((Get-AIOString 'oem.sum_sec_warnings'))
        foreach ($w in $warnings) {
            [void]$plainLines.Add("  ! $w")
        }
    }

    return [PSCustomObject]@{
        HasExecutableChanges = ($items.Count -gt 0)
        ActionCount          = $items.Count
        WarningCount         = $warnings.Count
        HeaderText           = $headerText
        Items                = @($items.ToArray())
        Warnings             = @($warnings.ToArray())
        PlainText            = ($plainLines -join [Environment]::NewLine)
    }
}

function Show-AIOOemApplySummaryDialog {
    <#
    .SYNOPSIS
        Muestra un cuadro de dialogo modal con el resumen de cambios OEM Branding antes de escribir en la imagen.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][psobject]$Summary,
        [System.Windows.Forms.IWin32Window]$Owner = $null,
        [switch]$PassThruForm
    )

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text            = Get-AIOString 'oem.sum_dialog_title'
    $dlg.Size            = New-Object System.Drawing.Size(640, 480)
    $dlg.BackColor       = [System.Drawing.Color]::FromArgb(30, 30, 30)
    $dlg.ForeColor       = [System.Drawing.Color]::White
    $dlg.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $dlg.MaximizeBox     = $false
    $dlg.MinimizeBox     = $false
    $dlg.ShowInTaskbar   = $false
    $dlg.StartPosition   = if ($null -ne $Owner) {
        [System.Windows.Forms.FormStartPosition]::CenterParent
    } else {
        [System.Windows.Forms.FormStartPosition]::CenterScreen
    }

    $lblHdr           = New-Object System.Windows.Forms.Label
    $lblHdr.Text      = Get-AIOString 'oem.sum_dialog_header'
    $lblHdr.Font      = New-Object System.Drawing.Font('Segoe UI', 10.5, [System.Drawing.FontStyle]::Bold)
    $lblHdr.ForeColor = [System.Drawing.Color]::Cyan
    $lblHdr.Location  = New-Object System.Drawing.Point(16, 14)
    $lblHdr.Size      = New-Object System.Drawing.Size(592, 22)
    $dlg.Controls.Add($lblHdr)

    $lblSub           = New-Object System.Windows.Forms.Label
    $lblSub.Text      = [string]$Summary.HeaderText
    $lblSub.Font      = New-Object System.Drawing.Font('Segoe UI', 8.5)
    $lblSub.ForeColor = [System.Drawing.Color]::Silver
    $lblSub.Location  = New-Object System.Drawing.Point(16, 38)
    $lblSub.Size      = New-Object System.Drawing.Size(592, 18)
    $dlg.Controls.Add($lblSub)

    $lblCounts           = New-Object System.Windows.Forms.Label
    $lblCounts.Font      = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $lblCounts.Location  = New-Object System.Drawing.Point(16, 60)
    $lblCounts.Size      = New-Object System.Drawing.Size(592, 20)
    if ($Summary.WarningCount -gt 0) {
        $lblCounts.Text      = Get-AIOString 'oem.sum_counts_warn' $Summary.ActionCount $Summary.WarningCount
        $lblCounts.ForeColor = [System.Drawing.Color]::Gold
    } else {
        $lblCounts.Text      = Get-AIOString 'oem.sum_counts' $Summary.ActionCount
        $lblCounts.ForeColor = [System.Drawing.Color]::LightGreen
    }
    $dlg.Controls.Add($lblCounts)

    $rtbSummary             = New-Object System.Windows.Forms.RichTextBox
    $rtbSummary.Name        = 'rtbSummary'
    $rtbSummary.Location    = New-Object System.Drawing.Point(16, 86)
    $rtbSummary.Size        = New-Object System.Drawing.Size(592, 286)
    $rtbSummary.BackColor   = [System.Drawing.Color]::FromArgb(22, 22, 26)
    $rtbSummary.ForeColor   = [System.Drawing.Color]::White
    $rtbSummary.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $rtbSummary.Font        = New-Object System.Drawing.Font('Segoe UI', 9)
    $rtbSummary.ReadOnly    = $true
    $rtbSummary.DetectUrls  = $false
    $rtbSummary.WordWrap    = $true
    $rtbSummary.ScrollBars  = [System.Windows.Forms.RichTextBoxScrollBars]::Vertical
    $dlg.Controls.Add($rtbSummary)

    $boldFont   = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $normFont   = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Regular)
    $targetFont = New-Object System.Drawing.Font('Segoe UI', 8.5, [System.Drawing.FontStyle]::Regular)

    $appendColored = {
        param([string]$Text, [System.Drawing.Color]$Color, [System.Drawing.Font]$Font)
        $rtbSummary.SelectionStart  = $rtbSummary.TextLength
        $rtbSummary.SelectionLength = 0
        $rtbSummary.SelectionFont   = $Font
        $rtbSummary.SelectionColor  = $Color
        $rtbSummary.AppendText($Text)
    }

    & $appendColored ((Get-AIOString 'oem.sum_sec_actions') + [Environment]::NewLine) ([System.Drawing.Color]::Cyan) $boldFont
    if (-not $Summary.HasExecutableChanges -or @($Summary.Items).Count -eq 0) {
        & $appendColored ("  • " + (Get-AIOString 'oem.sum_no_actions') + [Environment]::NewLine) ([System.Drawing.Color]::Salmon) $normFont
    } else {
        $targetPrefix = Get-AIOString 'oem.sum_target_prefix'
        foreach ($it in @($Summary.Items)) {
            & $appendColored ("  • $($it.Label): ") ([System.Drawing.Color]::White) $boldFont
            & $appendColored ("$($it.Method)" + [Environment]::NewLine) ([System.Drawing.Color]::LightGreen) $normFont
            if (-not [string]::IsNullOrWhiteSpace($it.Detail) -and $it.Detail -ne $it.Method) {
                & $appendColored ("     $($it.Detail)" + [Environment]::NewLine) ([System.Drawing.Color]::Gainsboro) $targetFont
            }
            if (-not [string]::IsNullOrWhiteSpace($it.Target)) {
                & $appendColored ("     $($targetPrefix): $($it.Target)" + [Environment]::NewLine) ([System.Drawing.Color]::Silver) $targetFont
            }
        }
    }

    if (@($Summary.Warnings).Count -gt 0) {
        & $appendColored ([Environment]::NewLine + (Get-AIOString 'oem.sum_sec_warnings') + [Environment]::NewLine) ([System.Drawing.Color]::Gold) $boldFont
        foreach ($w in @($Summary.Warnings)) {
            & $appendColored ("  ! $w" + [Environment]::NewLine) ([System.Drawing.Color]::Khaki) $normFont
        }
    }
    $rtbSummary.SelectionStart  = 0
    $rtbSummary.SelectionLength = 0

    $lblPrompt           = New-Object System.Windows.Forms.Label
    $lblPrompt.Text      = Get-AIOString 'oem.sum_confirm_prompt'
    $lblPrompt.Font      = New-Object System.Drawing.Font('Segoe UI', 8.5)
    $lblPrompt.ForeColor = [System.Drawing.Color]::Silver
    $lblPrompt.Location  = New-Object System.Drawing.Point(16, 378)
    $lblPrompt.Size      = New-Object System.Drawing.Size(592, 20)
    $dlg.Controls.Add($lblPrompt)

    $btnCancel              = New-Object System.Windows.Forms.Button
    $btnCancel.Name         = 'btnCancel'
    $btnCancel.Text         = Get-AIOString 'oem.sum_btn_cancel'
    $btnCancel.Location     = New-Object System.Drawing.Point(338, 404)
    $btnCancel.Size         = New-Object System.Drawing.Size(125, 32)
    $btnCancel.BackColor    = [System.Drawing.Color]::FromArgb(72, 72, 78)
    $btnCancel.ForeColor    = [System.Drawing.Color]::White
    $btnCancel.FlatStyle    = [System.Windows.Forms.FlatStyle]::Flat
    $btnCancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.Controls.Add($btnCancel)

    $btnConfirm              = New-Object System.Windows.Forms.Button
    $btnConfirm.Name         = 'btnConfirm'
    $btnConfirm.Text         = Get-AIOString 'oem.sum_btn_confirm'
    $btnConfirm.Location     = New-Object System.Drawing.Point(473, 404)
    $btnConfirm.Size         = New-Object System.Drawing.Size(135, 32)
    $btnConfirm.FlatStyle    = [System.Windows.Forms.FlatStyle]::Flat
    $btnConfirm.Font         = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $btnConfirm.DialogResult = [System.Windows.Forms.DialogResult]::OK
    if ($Summary.HasExecutableChanges) {
        $btnConfirm.Enabled   = $true
        $btnConfirm.BackColor = [System.Drawing.Color]::SeaGreen
        $btnConfirm.ForeColor = [System.Drawing.Color]::White
    } else {
        $btnConfirm.Enabled   = $false
        $btnConfirm.BackColor = [System.Drawing.Color]::FromArgb(52, 52, 56)
        $btnConfirm.ForeColor = [System.Drawing.Color]::FromArgb(140, 140, 140)
    }
    $dlg.Controls.Add($btnConfirm)

    $dlg.CancelButton = $btnCancel
    if ($btnConfirm.Enabled) { $dlg.AcceptButton = $btnConfirm }

    if ($PassThruForm) {
        return $dlg
    }

    try {
        $res = if ($null -ne $Owner) { $dlg.ShowDialog($Owner) } else { $dlg.ShowDialog() }
        return [bool]($res -eq [System.Windows.Forms.DialogResult]::OK)
    } finally {
        $dlg.Dispose()
        if ($null -ne $boldFont)   { $boldFont.Dispose() }
        if ($null -ne $normFont)   { $normFont.Dispose() }
        if ($null -ne $targetFont) { $targetFont.Dispose() }
    }
}

function Show-OEMBranding-GUI {

    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing

    # ------------------------------------------------------------------
    # 1. Validacion de imagen montada y montaje de hives
    # ------------------------------------------------------------------
    if ($Script:IMAGE_MOUNTED -eq 0) {
        [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOString 'drivers.mount_first'), (Get-AIOString 'common.error_title'), 'OK', 'Error')
        return
    }

    Write-Log -LogLevel INFO -Message "OEM_Branding: Solicitando montaje de colmenas de registro..."
    if (-not (Mount-Hives -Hives @('SOFTWARE', 'USER'))) { return }

    $script:isOemApplying     = $false
    $script:OemHivesUnmounted = $false
    $form      = $null
    $picWall   = $null
    $picLock   = $null
    $picAvatar = $null
    $badgeFont = $null

    try {
    # ------------------------------------------------------------------
    # Helper del Modulo: Escritura atomica en clave de registro offline (fast-path .NET)
    # ------------------------------------------------------------------
    function Set-OfflineKey {
        param(
            [string]$SubPath,
            [hashtable]$Values
        )
        if ($SubPath -match '^OfflineUser(\\|$)') {
            $userCheck = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('OfflineUser', $false)
            if ($null -eq $userCheck) {
                Write-Log -LogLevel WARN -Message "OEM_Branding: Colmena OfflineUser no esta montada (imagen WinPE/Boot). Se omite $SubPath."
                return
            }
            $userCheck.Dispose()
        }
        Set-AIOOfflineRegistryValues -SubPath $SubPath -Values $Values
    }

    # ------------------------------------------------------------------
    # Funcion de clasificacion de ediciones
    # ------------------------------------------------------------------
    function Get-EditionCategory {
        param([string]$EditionId)
        
        $baseEdition = $EditionId -replace 'N$|KN$|SingleLanguage$|China$|GNE$'
        
        switch -Regex ($baseEdition) {
            '^Core$|^Home$|^Starter$|^CoreCountrySpecific$' { return "Home" }
            '^Professional$|^Pro$|^ProfessionalWorkstation$|^ProfessionalEducation$|^ProEducation$' { return "Pro" }
            '^Enterprise$|^EnterpriseG$|^EnterpriseS$|^EnterpriseLTSC$' { return "Enterprise" }
            '^Education$|^EnterpriseEval$' { return "Education" }
            '^LTSC$|^IoTEnterprise$|^IoTEnterpriseS$' { return "LTSC" }
            '^Server' { return "Server" }
            default { return "Pro" }
        }
    }

    function Get-OemImageMetadata {
        $build   = 0
        $edition = ""
        $dispVer = ""
        $osName  = ""
        $fromDashboard = $false
        $fromRegistry  = $false

        if ($null -ne $Script:AIODashboardCache -and $null -ne $Script:AIODashboardCache.Data) {
            $dash = $Script:AIODashboardCache.Data
            $rawVer = if ($null -ne $dash.Version) { ([string]$dash.Version).Trim() } else { '' }
            if ($rawVer -match '^\d+\.\d+\.(\d+)') {
                $build = [int]$Matches[1]
                $fromDashboard = $true
            }
            $rawEd = if ($null -ne $dash.Edition) { ([string]$dash.Edition).Trim() } else { '' }
            if ($rawEd -and -not (Test-AIODashboardValueUnavailable $rawEd)) {
                $edition = $rawEd
                $fromDashboard = $true
            }
            $rawDisp = if ($null -ne $dash.DisplayVersion) { ([string]$dash.DisplayVersion).Trim() } else { '' }
            if ($rawDisp -and -not (Test-AIODashboardValueUnavailable $rawDisp)) {
                $dispVer = $rawDisp
                $fromDashboard = $true
            }
            $rawName = if ($null -ne $dash.Name) { ([string]$dash.Name).Trim() } else { '' }
            if ($rawName -and -not (Test-AIODashboardValueUnavailable $rawName)) {
                if ($dispVer -and $rawName -notlike "*$dispVer*") {
                    $osName = "$rawName ($dispVer)"
                } else {
                    $osName = $rawName
                }
                $fromDashboard = $true
            }
        }

        if ($build -le 0 -or [string]::IsNullOrWhiteSpace($edition) -or [string]::IsNullOrWhiteSpace($dispVer)) {
            $regCurrentVer = "HKLM:\OfflineSoftware\Microsoft\Windows NT\CurrentVersion"
            $verData       = Get-ItemProperty -Path $regCurrentVer -ErrorAction SilentlyContinue
            if ($verData) {
                if ($build -le 0 -and $null -ne $verData.CurrentBuildNumber) {
                    $build = [int]$verData.CurrentBuildNumber
                    $fromRegistry = $true
                }
                if ([string]::IsNullOrWhiteSpace($edition) -and $null -ne $verData.EditionID) {
                    $edition = [string]$verData.EditionID
                    $fromRegistry = $true
                }
                if ([string]::IsNullOrWhiteSpace($dispVer) -and $null -ne $verData.DisplayVersion) {
                    $dispVer = [string]$verData.DisplayVersion
                    $fromRegistry = $true
                }
            }
        }

        $editionRaw = $edition
        if ([string]::IsNullOrWhiteSpace($edition)) { $edition = Get-AIOString 'common.unknown' }

        if ([string]::IsNullOrWhiteSpace($osName)) {
            $osName = if     ($build -ge 26100) { "Windows 11 24H2+" }
                      elseif ($build -ge 22621) { "Windows 11 22H2/23H2" }
                      elseif ($build -ge 22000) { "Windows 11 21H2" }
                      elseif ($build -ge 19041) { if ($dispVer) { "Windows 10 ($dispVer)" } else { "Windows 10 (Build $build)" } }
                      else                      { "Build $build" }
        }

        $source = if ($fromDashboard -and $fromRegistry) { "Dashboard + Registro offline" }
                  elseif ($fromDashboard)                { "Dashboard" }
                  else                                   { "Registro offline" }

        return [pscustomobject]@{
            Build          = $build
            Edition        = $edition
            EditionRaw     = $editionRaw
            DisplayVersion = $dispVer
            OsName         = $osName
            Source         = $source
        }
    }

    # ------------------------------------------------------------------
    # 2. Construccion del formulario
    # ------------------------------------------------------------------
    $form                 = New-Object System.Windows.Forms.Form
    $form.Text            = Get-AIOString 'oem.form_title'
    $form.Size            = New-Object System.Drawing.Size(980, 758)
    $form.StartPosition   = "CenterScreen"
    $form.BackColor       = [System.Drawing.Color]::FromArgb(30, 30, 30)
    $form.ForeColor       = [System.Drawing.Color]::White
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox     = $false

    $lblTitle             = New-Object System.Windows.Forms.Label
    $lblTitle.Text        = Get-AIOString 'oem.title'
    $lblTitle.UseMnemonic = $false
    $lblTitle.Font     = New-Object System.Drawing.Font("Segoe UI", 12, [System.Drawing.FontStyle]::Bold)
    $lblTitle.Location = "20, 15"
    $lblTitle.AutoSize = $true
    $form.Controls.Add($lblTitle)

    $lblOsInfo           = New-Object System.Windows.Forms.Label
    $lblOsInfo.Text      = Get-AIOString 'appx.analyzing_img'
    $lblOsInfo.Font      = New-Object System.Drawing.Font("Segoe UI", 8)
    $lblOsInfo.ForeColor = [System.Drawing.Color]::LightGreen
    $lblOsInfo.Location  = "20, 42"
    $lblOsInfo.AutoSize  = $true
    $form.Controls.Add($lblOsInfo)

    # ==================================================================
    # COLUMNA IZQUIERDA: Grupo 1 - Imagenes y Tema
    # ==================================================================
    $grpImages           = New-Object System.Windows.Forms.GroupBox
    $grpImages.Text      = Get-AIOString 'oem.grp_images'
    $grpImages.Location  = "20, 70"
    $grpImages.Size      = "520, 438"
    $grpImages.ForeColor = [System.Drawing.Color]::Cyan
    $form.Controls.Add($grpImages)

    # --- FONDO DE ESCRITORIO ---
    $slideIntervalPresets = @(Get-AIOOemSlideshowIntervalPresets)

    $lblWall           = New-Object System.Windows.Forms.Label
    $lblWall.Text      = Get-AIOString 'oem.lbl_wall'
    $lblWall.Location  = "15, 20"
    $lblWall.AutoSize  = $true
    $lblWall.ForeColor = [System.Drawing.Color]::White
    $grpImages.Controls.Add($lblWall)

    $lblWallHint           = New-Object System.Windows.Forms.Label
    $lblWallHint.Text      = Get-AIOString 'oem.lbl_wall_hint'
    $lblWallHint.Location  = "145, 20"
    $lblWallHint.AutoSize  = $true
    $lblWallHint.ForeColor = [System.Drawing.Color]::Silver
    $grpImages.Controls.Add($lblWallHint)

    $pnlWallMode           = New-Object System.Windows.Forms.Panel
    $pnlWallMode.Location  = "15, 42"
    $pnlWallMode.Size      = "330, 24"
    $pnlWallMode.BackColor = $form.BackColor
    $grpImages.Controls.Add($pnlWallMode)

    $radWallSingle           = New-Object System.Windows.Forms.RadioButton
    $radWallSingle.Text      = Get-AIOString 'oem.wall_mode_single'
    $radWallSingle.Location  = "0, 1"
    $radWallSingle.AutoSize  = $true
    $radWallSingle.Checked   = $true
    $radWallSingle.ForeColor = [System.Drawing.Color]::White
    $pnlWallMode.Controls.Add($radWallSingle)

    $radWallFolder           = New-Object System.Windows.Forms.RadioButton
    $radWallFolder.Text      = Get-AIOString 'oem.wall_mode_folder'
    $radWallFolder.Location  = "120, 1"
    $radWallFolder.AutoSize  = $true
    $radWallFolder.ForeColor = [System.Drawing.Color]::White
    $pnlWallMode.Controls.Add($radWallFolder)

    $txtWall           = New-Object System.Windows.Forms.TextBox
    $txtWall.Location  = "15, 68"
    $txtWall.Size      = "235, 23"
    $txtWall.BackColor = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $txtWall.ForeColor = [System.Drawing.Color]::White
    $txtWall.ReadOnly  = $true
    $grpImages.Controls.Add($txtWall)

    $btnWall           = New-Object System.Windows.Forms.Button
    $btnWall.Text      = Get-AIOString 'oem.btn_browse'
    $btnWall.Location  = "260, 66"
    $btnWall.Size      = "80, 26"
    $btnWall.BackColor = [System.Drawing.Color]::Gray
    $btnWall.FlatStyle = "Flat"
    $grpImages.Controls.Add($btnWall)

    $pnlSlideshow           = New-Object System.Windows.Forms.Panel
    $pnlSlideshow.Location  = "15, 96"
    $pnlSlideshow.Size      = "485, 58"
    $pnlSlideshow.BackColor = $form.BackColor
    $pnlSlideshow.Visible   = $false
    $grpImages.Controls.Add($pnlSlideshow)

    $lblSlideInterval           = New-Object System.Windows.Forms.Label
    $lblSlideInterval.Text      = Get-AIOString 'oem.lbl_slide_interval'
    $lblSlideInterval.Location  = "0, 4"
    $lblSlideInterval.AutoSize  = $true
    $lblSlideInterval.ForeColor = [System.Drawing.Color]::White
    $pnlSlideshow.Controls.Add($lblSlideInterval)

    $cmbSlideInterval               = New-Object System.Windows.Forms.ComboBox
    $cmbSlideInterval.Location      = "92, 1"
    $cmbSlideInterval.Size          = "125, 23"
    $cmbSlideInterval.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $cmbSlideInterval.BackColor     = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $cmbSlideInterval.ForeColor     = [System.Drawing.Color]::White
    $cmbSlideInterval.FlatStyle     = [System.Windows.Forms.FlatStyle]::Flat
    foreach ($preset in $slideIntervalPresets) {
        [void]$cmbSlideInterval.Items.Add((Get-AIOString $preset.LabelKey))
    }
    if ($cmbSlideInterval.Items.Count -gt 1) {
        $cmbSlideInterval.SelectedIndex = 1
    }
    $pnlSlideshow.Controls.Add($cmbSlideInterval)

    $chkSlideShuffle           = New-Object System.Windows.Forms.CheckBox
    $chkSlideShuffle.Text      = Get-AIOString 'oem.chk_slide_shuffle'
    $chkSlideShuffle.Location  = "0, 32"
    $chkSlideShuffle.AutoSize  = $true
    $chkSlideShuffle.Checked   = $true
    $chkSlideShuffle.ForeColor = [System.Drawing.Color]::White
    $pnlSlideshow.Controls.Add($chkSlideShuffle)

    $lblSlideCount           = New-Object System.Windows.Forms.Label
    $lblSlideCount.Text      = Get-AIOString 'oem.slide_count_idle'
    $lblSlideCount.Location  = "128, 34"
    $lblSlideCount.Size      = "352, 20"
    $lblSlideCount.ForeColor = [System.Drawing.Color]::Silver
    $pnlSlideshow.Controls.Add($lblSlideCount)

    $picWall                = New-Object System.Windows.Forms.PictureBox
    $picWall.Location       = "355, 42"
    $picWall.Size           = "144, 81"
    $picWall.SizeMode       = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
    $picWall.BackColor      = [System.Drawing.Color]::FromArgb(60, 60, 60)
    $picWall.BorderStyle    = [System.Windows.Forms.BorderStyle]::FixedSingle
    $grpImages.Controls.Add($picWall)
    $picWall.BringToFront()

    # --- PANTALLA DE BLOQUEO ---
    $lblLock           = New-Object System.Windows.Forms.Label
    $lblLock.Text      = Get-AIOString 'oem.lbl_lock'
    $lblLock.Location  = "15, 164"
    $lblLock.AutoSize  = $true
    $lblLock.ForeColor = [System.Drawing.Color]::White
    $grpImages.Controls.Add($lblLock)

    $lblLockHint           = New-Object System.Windows.Forms.Label
    $lblLockHint.Text      = Get-AIOString 'oem.lbl_wall_hint'
    $lblLockHint.Location  = "165, 164"
    $lblLockHint.AutoSize  = $true
    $lblLockHint.ForeColor = [System.Drawing.Color]::Silver
    $grpImages.Controls.Add($lblLockHint)

    $txtLock           = New-Object System.Windows.Forms.TextBox
    $txtLock.Location  = "15, 190"
    $txtLock.Size      = "235, 23"
    $txtLock.BackColor = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $txtLock.ForeColor = [System.Drawing.Color]::White
    $txtLock.ReadOnly  = $true
    $grpImages.Controls.Add($txtLock)

    $btnLock           = New-Object System.Windows.Forms.Button
    $btnLock.Text      = Get-AIOString 'oem.btn_browse'
    $btnLock.Location  = "260, 188"
    $btnLock.Size      = "80, 26"
    $btnLock.BackColor = [System.Drawing.Color]::Gray
    $btnLock.FlatStyle = "Flat"
    $grpImages.Controls.Add($btnLock)

    $picLock                = New-Object System.Windows.Forms.PictureBox
    $picLock.Location       = "355, 164"
    $picLock.Size           = "144, 81"
    $picLock.SizeMode       = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
    $picLock.BackColor      = [System.Drawing.Color]::FromArgb(60, 60, 60)
    $picLock.BorderStyle    = [System.Windows.Forms.BorderStyle]::FixedSingle
    $grpImages.Controls.Add($picLock)

    # --- FOTO DE PERFIL ---
    $lblAvatar           = New-Object System.Windows.Forms.Label
    $lblAvatar.Text      = Get-AIOString 'oem.lbl_avatar'
    $lblAvatar.Location  = "15, 258"
    $lblAvatar.AutoSize  = $true
    $lblAvatar.ForeColor = [System.Drawing.Color]::White
    $grpImages.Controls.Add($lblAvatar)

    $lblAvatarHint           = New-Object System.Windows.Forms.Label
    $lblAvatarHint.Text      = Get-AIOString 'oem.lbl_avatar_hint'
    $lblAvatarHint.Location  = "165, 258"
    $lblAvatarHint.AutoSize  = $true
    $lblAvatarHint.ForeColor = [System.Drawing.Color]::Silver
    $grpImages.Controls.Add($lblAvatarHint)

    $txtAvatar           = New-Object System.Windows.Forms.TextBox
    $txtAvatar.Location  = "15, 284"
    $txtAvatar.Size      = "235, 23"
    $txtAvatar.BackColor = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $txtAvatar.ForeColor = [System.Drawing.Color]::White
    $txtAvatar.ReadOnly  = $true
    $grpImages.Controls.Add($txtAvatar)

    $btnAvatar           = New-Object System.Windows.Forms.Button
    $btnAvatar.Text      = Get-AIOString 'oem.btn_browse'
    $btnAvatar.Location  = "260, 282"
    $btnAvatar.Size      = "80, 26"
    $btnAvatar.BackColor = [System.Drawing.Color]::Gray
    $btnAvatar.FlatStyle = "Flat"
    $grpImages.Controls.Add($btnAvatar)

    $picAvatar                = New-Object System.Windows.Forms.PictureBox
    $picAvatar.Location       = "382, 258"
    $picAvatar.Size           = "90, 90"
    $picAvatar.SizeMode       = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
    $picAvatar.BackColor      = [System.Drawing.Color]::FromArgb(60, 60, 60)
    $picAvatar.BorderStyle    = [System.Windows.Forms.BorderStyle]::FixedSingle
    $grpImages.Controls.Add($picAvatar)

    # --- TEMA ---
    $lblTheme          = New-Object System.Windows.Forms.Label
    $lblTheme.Text     = Get-AIOString 'oem.lbl_theme'
    $lblTheme.Location = "15, 364"
    $lblTheme.AutoSize = $true
    $lblTheme.ForeColor = [System.Drawing.Color]::White
    $grpImages.Controls.Add($lblTheme)

    $radThemeNone          = New-Object System.Windows.Forms.RadioButton
    $radThemeNone.Text     = Get-AIOString 'oem.rad_theme_none'
    $radThemeNone.Location = "120, 362"
    $radThemeNone.AutoSize = $true
    $radThemeNone.Checked  = $true
    $grpImages.Controls.Add($radThemeNone)

    $radThemeDark          = New-Object System.Windows.Forms.RadioButton
    $radThemeDark.Text     = Get-AIOString 'oem.rad_theme_dark'
    $radThemeDark.Location = "236, 362"
    $radThemeDark.AutoSize = $true
    $grpImages.Controls.Add($radThemeDark)

    $radThemeLight          = New-Object System.Windows.Forms.RadioButton
    $radThemeLight.Text     = Get-AIOString 'oem.rad_theme_light'
    $radThemeLight.Location = "328, 362"
    $radThemeLight.AutoSize = $true
    $grpImages.Controls.Add($radThemeLight)
	
	# --- CHECKBOX DE BLOQUEO PERMANENTE CORPORATIVO ---
    $chkForcePolicy          = New-Object System.Windows.Forms.CheckBox
    $chkForcePolicy.Text     = Get-AIOString 'oem.chk_force_policy'
    $chkForcePolicy.Location = "15, 400"
    $chkForcePolicy.Size     = "450, 23"
    $chkForcePolicy.Font     = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
    $chkForcePolicy.ForeColor = [System.Drawing.Color]::OrangeRed
    $chkForcePolicy.FlatStyle = "Flat"
    $grpImages.Controls.Add($chkForcePolicy)

    # ==================================================================
    # COLUMNA DERECHA: Grupo 2 - Informacion OEM
    # ==================================================================
    $grpOem           = New-Object System.Windows.Forms.GroupBox
    $grpOem.Text      = Get-AIOString 'oem.grp_oem'
    $grpOem.Location  = "560, 70"
    $grpOem.Size      = "380, 438"
    $grpOem.ForeColor = [System.Drawing.Color]::Orange
    $form.Controls.Add($grpOem)

    $lblFab           = New-Object System.Windows.Forms.Label
    $lblFab.Text      = Get-AIOString 'oem.lbl_fab'
    $lblFab.Location  = "20, 35"
    $lblFab.AutoSize  = $true
    $lblFab.ForeColor = [System.Drawing.Color]::White
    $grpOem.Controls.Add($lblFab)

    $txtFab           = New-Object System.Windows.Forms.TextBox
    $txtFab.Location  = "20, 55"
    $txtFab.Size      = "340, 23"
    $txtFab.BackColor = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $txtFab.ForeColor = [System.Drawing.Color]::White
    $grpOem.Controls.Add($txtFab)

    $lblMod           = New-Object System.Windows.Forms.Label
    $lblMod.Text      = Get-AIOString 'oem.lbl_model'
    $lblMod.Location  = "20, 100"
    $lblMod.AutoSize  = $true
    $lblMod.ForeColor = [System.Drawing.Color]::White
    $grpOem.Controls.Add($lblMod)

    $txtMod           = New-Object System.Windows.Forms.TextBox
    $txtMod.Location  = "20, 120"
    $txtMod.Size      = "340, 23"
    $txtMod.BackColor = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $txtMod.ForeColor = [System.Drawing.Color]::White
    $grpOem.Controls.Add($txtMod)

    $lblUrl           = New-Object System.Windows.Forms.Label
    $lblUrl.Text      = Get-AIOString 'oem.lbl_url'
    $lblUrl.Location  = "20, 165"
    $lblUrl.AutoSize  = $true
    $lblUrl.ForeColor = [System.Drawing.Color]::White
    $grpOem.Controls.Add($lblUrl)

    $txtUrl           = New-Object System.Windows.Forms.TextBox
    $txtUrl.Location  = "20, 185"
    $txtUrl.Size      = "340, 23"
    $txtUrl.BackColor = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $txtUrl.ForeColor = [System.Drawing.Color]::White
    $grpOem.Controls.Add($txtUrl)

    $lblPhone           = New-Object System.Windows.Forms.Label
    $lblPhone.Text      = Get-AIOString 'oem.lbl_phone'
    $lblPhone.Location  = "20, 230"
    $lblPhone.AutoSize  = $true
    $lblPhone.ForeColor = [System.Drawing.Color]::White
    $grpOem.Controls.Add($lblPhone)

    $txtPhone           = New-Object System.Windows.Forms.TextBox
    $txtPhone.Location  = "20, 250"
    $txtPhone.Size      = "340, 23"
    $txtPhone.BackColor = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $txtPhone.ForeColor = [System.Drawing.Color]::White
    $grpOem.Controls.Add($txtPhone)

    $lblHours           = New-Object System.Windows.Forms.Label
    $lblHours.Text      = Get-AIOString 'oem.lbl_hours'
    $lblHours.Location  = "20, 295"
    $lblHours.AutoSize  = $true
    $lblHours.ForeColor = [System.Drawing.Color]::White
    $grpOem.Controls.Add($lblHours)

    $txtHours           = New-Object System.Windows.Forms.TextBox
    $txtHours.Location  = "20, 315"
    $txtHours.Size      = "340, 23"
    $txtHours.BackColor = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $txtHours.ForeColor = [System.Drawing.Color]::White
    $grpOem.Controls.Add($txtHours)

    # ==================================================================
    # SECCION INFERIOR: Video de Intro OOBE
    # ==================================================================
    $grpOobeVideo           = New-Object System.Windows.Forms.GroupBox
    $grpOobeVideo.Text      = Get-AIOString 'oem.grp_oobe_video'
    $grpOobeVideo.Location  = "20, 518"
    $grpOobeVideo.Size      = "920, 128"
    $grpOobeVideo.ForeColor = [System.Drawing.Color]::MediumSpringGreen
    $form.Controls.Add($grpOobeVideo)

    $lblOobeVideo           = New-Object System.Windows.Forms.Label
    $lblOobeVideo.Text      = Get-AIOString 'oem.lbl_oobe_video'
    $lblOobeVideo.Location  = "15, 24"
    $lblOobeVideo.AutoSize  = $true
    $lblOobeVideo.ForeColor = [System.Drawing.Color]::White
    $grpOobeVideo.Controls.Add($lblOobeVideo)

    $lblOobeVideoHint           = New-Object System.Windows.Forms.Label
    $lblOobeVideoHint.Text      = Get-AIOString 'oem.lbl_oobe_video_hint'
    $lblOobeVideoHint.Location  = "210, 24"
    $lblOobeVideoHint.AutoSize  = $true
    $lblOobeVideoHint.ForeColor = [System.Drawing.Color]::Silver
    $grpOobeVideo.Controls.Add($lblOobeVideoHint)

    $txtOobeVideo           = New-Object System.Windows.Forms.TextBox
    $txtOobeVideo.Location  = "15, 46"
    $txtOobeVideo.Size      = "615, 23"
    $txtOobeVideo.BackColor = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $txtOobeVideo.ForeColor = [System.Drawing.Color]::White
    $txtOobeVideo.ReadOnly  = $true
    $grpOobeVideo.Controls.Add($txtOobeVideo)

    $btnOobeVideo           = New-Object System.Windows.Forms.Button
    $btnOobeVideo.Text      = Get-AIOString 'oem.btn_browse'
    $btnOobeVideo.Location  = "640, 44"
    $btnOobeVideo.Size      = "110, 26"
    $btnOobeVideo.BackColor = [System.Drawing.Color]::Gray
    $btnOobeVideo.ForeColor = [System.Drawing.Color]::White
    $btnOobeVideo.FlatStyle = "Flat"
    $grpOobeVideo.Controls.Add($btnOobeVideo)

    $btnOobeVideoRestore           = New-Object System.Windows.Forms.Button
    $btnOobeVideoRestore.Text      = Get-AIOString 'oem.btn_oobe_video_restore'
    $btnOobeVideoRestore.Location  = "760, 44"
    $btnOobeVideoRestore.Size      = "145, 26"
    $btnOobeVideoRestore.BackColor = [System.Drawing.Color]::FromArgb(52, 52, 56)
    $btnOobeVideoRestore.ForeColor = [System.Drawing.Color]::FromArgb(130, 130, 130)
    $btnOobeVideoRestore.FlatStyle = "Flat"
    $btnOobeVideoRestore.Enabled   = $false
    $grpOobeVideo.Controls.Add($btnOobeVideoRestore)

    $badgeFont = New-Object System.Drawing.Font("Segoe UI", 8.2, [System.Drawing.FontStyle]::Bold)

    $badgeOobeMp4             = New-Object System.Windows.Forms.Label
    $badgeOobeMp4.Location    = "15, 74"
    $badgeOobeMp4.Size        = "124, 24"
    $badgeOobeMp4.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $badgeOobeMp4.TextAlign   = [System.Drawing.ContentAlignment]::MiddleCenter
    $badgeOobeMp4.Font        = $badgeFont
    $grpOobeVideo.Controls.Add($badgeOobeMp4)

    $badgeOobeCodec             = New-Object System.Windows.Forms.Label
    $badgeOobeCodec.Location    = "147, 74"
    $badgeOobeCodec.Size        = "146, 24"
    $badgeOobeCodec.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $badgeOobeCodec.TextAlign   = [System.Drawing.ContentAlignment]::MiddleCenter
    $badgeOobeCodec.Font        = $badgeFont
    $grpOobeVideo.Controls.Add($badgeOobeCodec)

    $badgeOobeRes             = New-Object System.Windows.Forms.Label
    $badgeOobeRes.Location    = "301, 74"
    $badgeOobeRes.Size        = "154, 24"
    $badgeOobeRes.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $badgeOobeRes.TextAlign   = [System.Drawing.ContentAlignment]::MiddleCenter
    $badgeOobeRes.Font        = $badgeFont
    $grpOobeVideo.Controls.Add($badgeOobeRes)

    $badgeOobeFps             = New-Object System.Windows.Forms.Label
    $badgeOobeFps.Location    = "463, 74"
    $badgeOobeFps.Size        = "122, 24"
    $badgeOobeFps.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $badgeOobeFps.TextAlign   = [System.Drawing.ContentAlignment]::MiddleCenter
    $badgeOobeFps.Font        = $badgeFont
    $grpOobeVideo.Controls.Add($badgeOobeFps)

    $badgeOobeDur             = New-Object System.Windows.Forms.Label
    $badgeOobeDur.Location    = "593, 74"
    $badgeOobeDur.Size        = "142, 24"
    $badgeOobeDur.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $badgeOobeDur.TextAlign   = [System.Drawing.ContentAlignment]::MiddleCenter
    $badgeOobeDur.Font        = $badgeFont
    $grpOobeVideo.Controls.Add($badgeOobeDur)

    $badgeOobeSize             = New-Object System.Windows.Forms.Label
    $badgeOobeSize.Location    = "743, 74"
    $badgeOobeSize.Size        = "162, 24"
    $badgeOobeSize.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $badgeOobeSize.TextAlign   = [System.Drawing.ContentAlignment]::MiddleCenter
    $badgeOobeSize.Font        = $badgeFont
    $grpOobeVideo.Controls.Add($badgeOobeSize)

    $lblOobeVideoStatus           = New-Object System.Windows.Forms.Label
    $lblOobeVideoStatus.Text      = ''
    $lblOobeVideoStatus.Location  = "15, 104"
    $lblOobeVideoStatus.Size      = "890, 18"
    $lblOobeVideoStatus.Font      = New-Object System.Drawing.Font("Segoe UI", 8.5)
    $lblOobeVideoStatus.ForeColor = [System.Drawing.Color]::Silver
    $grpOobeVideo.Controls.Add($lblOobeVideoStatus)

    # ==================================================================
    # BARRA DE ESTADO Y BOTON APLICAR
    # ==================================================================
    $lblStatus           = New-Object System.Windows.Forms.Label
    $lblStatus.Text      = Get-AIOString 'drivers.status_ready'
    $lblStatus.Location  = "20, 670"
    $lblStatus.Size      = "520, 20"
    $lblStatus.ForeColor = [System.Drawing.Color]::Silver
    $form.Controls.Add($lblStatus)

    $btnApply           = New-Object System.Windows.Forms.Button
    $btnApply.Text      = Get-AIOString 'oem.btn_apply'
    $btnApply.Location  = "560, 656"
    $btnApply.Size      = "380, 40"
    $btnApply.BackColor = [System.Drawing.Color]::SeaGreen
    $btnApply.FlatStyle = "Flat"
    $btnApply.Font      = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
    $form.Controls.Add($btnApply)

    # Colapso dinamico de la seccion OOBE Intro Video cuando la imagen no es compatible
    $oobeLayoutState = @{
        Collapsed = $false
        Delta     = 138
    }

    $setOobeSectionCollapsed = {
        param([bool]$Collapse)
        if ($Collapse -and -not $oobeLayoutState.Collapsed) {
            $delta = if ($form.IsHandleCreated -and $grpOobeVideo.Visible) { $btnApply.Top - $grpOobeVideo.Top } else { $oobeLayoutState.Delta }
            $oobeLayoutState.Delta = $delta
            $grpOobeVideo.Visible  = $false
            $grpOobeVideo.Enabled  = $false
            $lblStatus.Top         = $lblStatus.Top - $delta
            $btnApply.Top          = $btnApply.Top - $delta
            $form.Height           = $form.Height - $delta
            $oobeLayoutState.Collapsed = $true
        } elseif (-not $Collapse -and $oobeLayoutState.Collapsed) {
            $delta = $oobeLayoutState.Delta
            $grpOobeVideo.Visible  = $true
            $grpOobeVideo.Enabled  = $true
            $lblStatus.Top         = $lblStatus.Top + $delta
            $btnApply.Top          = $btnApply.Top + $delta
            $form.Height           = $form.Height + $delta
            $oobeLayoutState.Collapsed = $false
        }
    }

    $initialOobeStatus = Get-AIOOobeIntroVideoStatus -MountDir $Script:MOUNT_DIR
    if (-not $initialOobeStatus.Supported) {
        & $setOobeSectionCollapsed $true
        if (Get-Command -Name 'Write-Log' -ErrorAction SilentlyContinue) {
            Write-Log -LogLevel INFO -Message "OEM_Branding: Seccion Video Intro OOBE ocultada automaticamente (imagen sin CloudExperienceHost OOBE compatible)."
        }
    }

    # ------------------------------------------------------------------
    # 3. Eventos
    # ------------------------------------------------------------------

    $setValidatorBadge = {
        param([System.Windows.Forms.Label]$Badge, [string]$State, [string]$Text)
        $Badge.Text = $Text
        switch ($State) {
            'OK' {
                $Badge.BackColor = [System.Drawing.Color]::FromArgb(22, 68, 42)
                $Badge.ForeColor = [System.Drawing.Color]::FromArgb(144, 238, 144)
            }
            'Warn' {
                $Badge.BackColor = [System.Drawing.Color]::FromArgb(78, 56, 18)
                $Badge.ForeColor = [System.Drawing.Color]::FromArgb(255, 214, 102)
            }
            'Error' {
                $Badge.BackColor = [System.Drawing.Color]::FromArgb(88, 26, 26)
                $Badge.ForeColor = [System.Drawing.Color]::FromArgb(255, 160, 160)
            }
            default {
                $Badge.BackColor = [System.Drawing.Color]::FromArgb(44, 44, 48)
                $Badge.ForeColor = [System.Drawing.Color]::FromArgb(155, 155, 165)
            }
        }
    }

    $updateOobeVideoBadges = {
        param($Mp4Info)

        if ($null -eq $Mp4Info) {
            & $setValidatorBadge $badgeOobeMp4   'Neutral' (Get-AIOString 'oem.oobe_val_mp4_idle')
            & $setValidatorBadge $badgeOobeCodec 'Neutral' (Get-AIOString 'oem.oobe_val_codec_idle')
            & $setValidatorBadge $badgeOobeRes   'Neutral' (Get-AIOString 'oem.oobe_val_res_idle')
            & $setValidatorBadge $badgeOobeFps   'Neutral' (Get-AIOString 'oem.oobe_val_fps_idle')
            & $setValidatorBadge $badgeOobeDur   'Neutral' (Get-AIOString 'oem.oobe_val_dur_idle')
            & $setValidatorBadge $badgeOobeSize  'Neutral' (Get-AIOString 'oem.oobe_val_size_idle')
            return
        }

        if (-not $Mp4Info.IsValid) {
            & $setValidatorBadge $badgeOobeMp4   'Error'   (Get-AIOString 'oem.oobe_val_mp4_err')
            & $setValidatorBadge $badgeOobeCodec 'Neutral' (Get-AIOString 'oem.oobe_val_codec_idle')
            & $setValidatorBadge $badgeOobeRes   'Neutral' (Get-AIOString 'oem.oobe_val_res_idle')
            & $setValidatorBadge $badgeOobeFps   'Neutral' (Get-AIOString 'oem.oobe_val_fps_idle')
            & $setValidatorBadge $badgeOobeDur   'Neutral' (Get-AIOString 'oem.oobe_val_dur_idle')
            & $setValidatorBadge $badgeOobeSize  'Neutral' (Get-AIOString 'oem.oobe_val_size_idle')
            return
        }

        & $setValidatorBadge $badgeOobeMp4 'OK' (Get-AIOString 'oem.oobe_val_mp4_ok')

        if ($Mp4Info.IsH264) {
            & $setValidatorBadge $badgeOobeCodec 'OK' (Get-AIOString 'oem.oobe_val_codec_ok' $Mp4Info.CodecName)
        } elseif (-not [string]::IsNullOrWhiteSpace($Mp4Info.UnsupportedCodec)) {
            & $setValidatorBadge $badgeOobeCodec 'Warn' (Get-AIOString 'oem.oobe_val_codec_warn' $Mp4Info.UnsupportedCodec)
        } else {
            & $setValidatorBadge $badgeOobeCodec 'Warn' (Get-AIOString 'oem.oobe_val_codec_unknown')
        }

        if ($Mp4Info.Width -gt 0 -and $Mp4Info.Height -gt 0) {
            if ($Mp4Info.Width -ge 640 -and $Mp4Info.Height -ge 360 -and $Mp4Info.Width -ge $Mp4Info.Height) {
                & $setValidatorBadge $badgeOobeRes 'OK' (Get-AIOString 'oem.oobe_val_res_ok' $Mp4Info.Width $Mp4Info.Height)
            } else {
                & $setValidatorBadge $badgeOobeRes 'Warn' (Get-AIOString 'oem.oobe_val_res_warn' $Mp4Info.Width $Mp4Info.Height)
            }
        } else {
            & $setValidatorBadge $badgeOobeRes 'Neutral' (Get-AIOString 'oem.oobe_val_res_idle')
        }

        if ($Mp4Info.Fps -gt 0) {
            $fpsFmt = [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0:0.##}', $Mp4Info.Fps)
            if ($Mp4Info.Fps -ge 23.0 -and $Mp4Info.Fps -le 60.5) {
                & $setValidatorBadge $badgeOobeFps 'OK' (Get-AIOString 'oem.oobe_val_fps_ok' $fpsFmt)
            } else {
                & $setValidatorBadge $badgeOobeFps 'Warn' (Get-AIOString 'oem.oobe_val_fps_warn' $fpsFmt)
            }
        } else {
            & $setValidatorBadge $badgeOobeFps 'Neutral' (Get-AIOString 'oem.oobe_val_fps_idle')
        }

        if ($Mp4Info.DurationSec -gt 0) {
            $durFmt = [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0:0.0}', $Mp4Info.DurationSec)
            if ($Mp4Info.DurationSec -le 15.0) {
                & $setValidatorBadge $badgeOobeDur 'OK' (Get-AIOString 'oem.oobe_val_dur_ok' $durFmt)
            } else {
                & $setValidatorBadge $badgeOobeDur 'Warn' (Get-AIOString 'oem.oobe_val_dur_warn' $durFmt)
            }
        } else {
            & $setValidatorBadge $badgeOobeDur 'Neutral' (Get-AIOString 'oem.oobe_val_dur_idle')
        }

        $audioTag = if ($Mp4Info.HasAudio) { Get-AIOString 'oem.oobe_val_audio_aac' } else { Get-AIOString 'oem.oobe_val_audio_none' }
        $sizeFmt = [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0:0.00}', $Mp4Info.FileSizeMB)
        if ($Mp4Info.FileSizeMB -le 50.0) {
            & $setValidatorBadge $badgeOobeSize 'OK' (Get-AIOString 'oem.oobe_val_size_ok' $sizeFmt $audioTag)
        } else {
            & $setValidatorBadge $badgeOobeSize 'Warn' (Get-AIOString 'oem.oobe_val_size_warn' $sizeFmt $audioTag)
        }
    }

    $updateOobeVideoUI = {
        $ovStatus = Get-AIOOobeIntroVideoStatus -MountDir $Script:MOUNT_DIR
        if (-not $ovStatus.Supported) {
            $txtOobeVideo.Text = ''
            $btnOobeVideo.Enabled = $false
            $btnOobeVideo.BackColor = [System.Drawing.Color]::FromArgb(52, 52, 56)
            $btnOobeVideo.ForeColor = [System.Drawing.Color]::FromArgb(130, 130, 130)
            $btnOobeVideoRestore.Enabled = $false
            $btnOobeVideoRestore.BackColor = [System.Drawing.Color]::FromArgb(52, 52, 56)
            $btnOobeVideoRestore.ForeColor = [System.Drawing.Color]::FromArgb(130, 130, 130)
            $lblOobeVideoStatus.Text = Get-AIOString 'oem.oobe_video_state_unsupported'
            $lblOobeVideoStatus.ForeColor = [System.Drawing.Color]::Gray
            & $updateOobeVideoBadges $null
            & $setOobeSectionCollapsed $true
        } elseif ($ovStatus.IsCustomized) {
            & $setOobeSectionCollapsed $false
            $btnOobeVideo.Enabled = $true
            $btnOobeVideo.BackColor = [System.Drawing.Color]::Gray
            $btnOobeVideo.ForeColor = [System.Drawing.Color]::White
            $btnOobeVideoRestore.Enabled = $true
            $btnOobeVideoRestore.BackColor = [System.Drawing.Color]::FromArgb(145, 52, 52)
            $btnOobeVideoRestore.ForeColor = [System.Drawing.Color]::White
            $lblOobeVideoStatus.Text = Get-AIOString 'oem.oobe_video_state_custom' $ovStatus.CustomVideoSizeKB
            $lblOobeVideoStatus.ForeColor = [System.Drawing.Color]::LightGreen
            if ($ovStatus.CustomVideoExists -and [string]::IsNullOrWhiteSpace($txtOobeVideo.Text)) {
                $curMp4 = Test-AIOOobeIntroMp4File -Path $ovStatus.CustomVideoPath
                & $updateOobeVideoBadges $curMp4
            }
        } else {
            & $setOobeSectionCollapsed $false
            $btnOobeVideo.Enabled = $true
            $btnOobeVideo.BackColor = [System.Drawing.Color]::Gray
            $btnOobeVideo.ForeColor = [System.Drawing.Color]::White
            $btnOobeVideoRestore.Enabled = $false
            $btnOobeVideoRestore.BackColor = [System.Drawing.Color]::FromArgb(52, 52, 56)
            $btnOobeVideoRestore.ForeColor = [System.Drawing.Color]::FromArgb(130, 130, 130)
            $lblOobeVideoStatus.Text = Get-AIOString 'oem.oobe_video_state_stock'
            $lblOobeVideoStatus.ForeColor = [System.Drawing.Color]::Silver
            if ([string]::IsNullOrWhiteSpace($txtOobeVideo.Text)) {
                & $updateOobeVideoBadges $null
            }
        }
    }

    # Precarga de datos existentes y deteccion de OS en el registro offline
    $form.Add_Shown({
        $form.Refresh()
        Write-Log -LogLevel INFO -Message "OEM_Branding: Precargando datos y analizando imagen (Motor Nativo)..."

        & $updateOobeVideoUI

        $imgMeta = Get-OemImageMetadata
        if ($imgMeta.Build -gt 0 -or -not [string]::IsNullOrWhiteSpace($imgMeta.EditionRaw)) {
            $editionCategory = Get-EditionCategory -EditionId $imgMeta.EditionRaw
            $lblOsInfo.Text  = Get-AIOString 'oem.os_detected' $imgMeta.OsName $imgMeta.Edition $editionCategory $imgMeta.Build
            Write-Log -LogLevel INFO -Message "OEM_Branding: Metadatos de imagen obtenidos desde $($imgMeta.Source) ($($imgMeta.OsName) | Edicion: $($imgMeta.Edition) | Build: $($imgMeta.Build))."
        }

        # Precargar OEMInformation
        $oemPath = "HKLM:\OfflineSoftware\Microsoft\Windows\CurrentVersion\OEMInformation"
        if (Test-Path $oemPath) {
            try {
                $oemData = Get-ItemProperty -Path $oemPath -ErrorAction SilentlyContinue
                if ($oemData) {
                    if ($null -ne $oemData.Manufacturer) { $txtFab.Text   = $oemData.Manufacturer }
                    if ($null -ne $oemData.Model)        { $txtMod.Text   = $oemData.Model }
                    if ($null -ne $oemData.SupportURL)   { $txtUrl.Text   = $oemData.SupportURL }
                    if ($null -ne $oemData.SupportPhone) { $txtPhone.Text = $oemData.SupportPhone }
                    if ($null -ne $oemData.SupportHours) { $txtHours.Text = $oemData.SupportHours }
                }
            } catch {}
        }

        # Precargar tema actual del perfil Default
        $themePath = "HKLM:\OfflineUser\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"
        if (Test-Path $themePath) {
            try {
                $themeData = Get-ItemProperty -Path $themePath -ErrorAction SilentlyContinue
                if ($null -ne $themeData.AppsUseLightTheme) {
                    if     ($themeData.AppsUseLightTheme -eq 0) { $radThemeDark.Checked  = $true }
                    elseif ($themeData.AppsUseLightTheme -eq 1) { $radThemeLight.Checked = $true }
                }
            } catch {}
        }
    })

    $setWallPreview = {
        param([string]$ImagePath)
        try {
            if ($null -ne $picWall.Image) { $oldImg = $picWall.Image; $picWall.Image = $null; $oldImg.Dispose() }
            $bytes = [System.IO.File]::ReadAllBytes($ImagePath)
            $ms = [System.IO.MemoryStream]::new($bytes)
            $tmpImg = $null
            try {
                $tmpImg = [System.Drawing.Image]::FromStream($ms)
                $picWall.Image = New-Object System.Drawing.Bitmap($tmpImg)
            } finally {
                if ($null -ne $tmpImg) { $tmpImg.Dispose() }
                $ms.Dispose()
            }
        } catch {}
    }

    $updateWallModeUI = {
        $isFolder = [bool]$radWallFolder.Checked
        $txtWall.Text = ''
        if ($null -ne $picWall.Image) { $oldImg = $picWall.Image; $picWall.Image = $null; $oldImg.Dispose() }
        $lblWallHint.Visible  = $true
        $lblWallHint.Text     = if ($isFolder) { Get-AIOString 'oem.lbl_wall_folder_hint' } else { Get-AIOString 'oem.lbl_wall_hint' }
        $pnlSlideshow.Visible = $isFolder
        $btnWall.Text         = if ($isFolder) { Get-AIOString 'oem.btn_browse_folder' } else { Get-AIOString 'oem.btn_browse' }
        $lblSlideCount.Text      = Get-AIOString 'oem.slide_count_idle'
        $lblSlideCount.ForeColor = [System.Drawing.Color]::Silver
    }

    $radWallSingle.Add_CheckedChanged({
        if (-not $this.Checked) { return }
        & $updateWallModeUI
    })

    $radWallFolder.Add_CheckedChanged({
        if (-not $this.Checked) { return }
        & $updateWallModeUI
    })

    $setControlToolTip = {
        param([System.Windows.Forms.Control]$Ctrl, [string]$Text)
        if ($null -eq $toolTip -or $null -eq $Ctrl) { return }
        if (Get-Command -Name 'Set-AIOToolTip' -ErrorAction SilentlyContinue) {
            Set-AIOToolTip -ToolTip $toolTip -Control $Ctrl -Text $Text
        } else {
            $toolTip.SetToolTip($Ctrl, $Text)
        }
    }

    $updateForcePolicyWallpaperUI = {
        $lockedByPolicy = [bool]$chkForcePolicy.Checked
        if ($lockedByPolicy) {
            if ($radWallFolder.Checked) {
                $radWallSingle.Checked = $true
            }
            $radWallFolder.Enabled = $false
            & $setControlToolTip $radWallFolder (Get-AIOString 'tips.oem.radWallFolderDisabledPolicy')
        } else {
            $radWallFolder.Enabled = $true
            & $setControlToolTip $radWallFolder (Get-AIOString 'tips.oem.radWallFolder')
        }
    }

    $chkForcePolicy.Add_CheckedChanged({
        & $updateForcePolicyWallpaperUI
    })

    $btnWall.Add_Click({
        if ($radWallFolder.Checked) {
            $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'Folder' -Description (Get-AIOString 'oem.dlg_wall_folder_desc') -Owner $form
            if ($dlgRes.Accepted -and $dlgRes.Path) {
                $imgs = @(Get-AIOOemSlideshowImages -FolderPath $dlgRes.Path)
                if ($imgs.Count -eq 0) {
                    [System.Windows.Forms.MessageBox]::Show(
                        (Get-AIOString 'oem.err_wall_folder_empty'),
                        (Get-AIOString 'servicios.notice_title'), 'OK', 'Warning')
                    $lblSlideCount.Text      = Get-AIOString 'oem.slide_count_empty'
                    $lblSlideCount.ForeColor = [System.Drawing.Color]::Orange
                    $txtWall.Text            = ''
                    if ($null -ne $picWall.Image) { $oldImg = $picWall.Image; $picWall.Image = $null; $oldImg.Dispose() }
                } else {
                    $txtWall.Text            = $dlgRes.Path
                    $lblSlideCount.Text      = Get-AIOString 'oem.slide_count_ok' $imgs.Count
                    $lblSlideCount.ForeColor = [System.Drawing.Color]::LightGreen
                    & $setWallPreview $imgs[0].FullName
                }
            }
            return
        }

        $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'OpenFile' -Filter (Get-AIOString 'oem.filter_images') -Owner $form
        if ($dlgRes.Accepted -and $dlgRes.Path) {
            $txtWall.Text = $dlgRes.Path
            & $setWallPreview $dlgRes.Path
        }
    })

    $btnLock.Add_Click({
        $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'OpenFile' -Filter (Get-AIOString 'oem.filter_images') -Owner $form
        if ($dlgRes.Accepted -and $dlgRes.Path) {
            $txtLock.Text = $dlgRes.Path
            try {
                if ($null -ne $picLock.Image) { $oldImg = $picLock.Image; $picLock.Image = $null; $oldImg.Dispose() }
                $bytes = [System.IO.File]::ReadAllBytes($dlgRes.Path)
                $ms = [System.IO.MemoryStream]::new($bytes)
                $tmpImg = $null
                try {
                    $tmpImg = [System.Drawing.Image]::FromStream($ms)
                    $picLock.Image = New-Object System.Drawing.Bitmap($tmpImg)
                } finally {
                    if ($null -ne $tmpImg) { $tmpImg.Dispose() }
                    $ms.Dispose()
                }
            } catch {}
        }
    })

    $btnAvatar.Add_Click({
        $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'OpenFile' -Filter (Get-AIOString 'oem.filter_images') -Owner $form
        if ($dlgRes.Accepted -and $dlgRes.Path) {
            $txtAvatar.Text = $dlgRes.Path
            try {
                if ($null -ne $picAvatar.Image) { $oldImg = $picAvatar.Image; $picAvatar.Image = $null; $oldImg.Dispose() }
                $bytes = [System.IO.File]::ReadAllBytes($dlgRes.Path)
                $ms = [System.IO.MemoryStream]::new($bytes)
                $tmpImg = $null
                try {
                    $tmpImg = [System.Drawing.Image]::FromStream($ms)
                    $picAvatar.Image = New-Object System.Drawing.Bitmap($tmpImg)
                } finally {
                    if ($null -ne $tmpImg) { $tmpImg.Dispose() }
                    $ms.Dispose()
                }
            } catch {}
        }
    })

    $btnOobeVideo.Add_Click({
        $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'OpenFile' -Filter (Get-AIOString 'oem.filter_mp4') -Owner $form
        if ($dlgRes.Accepted -and $dlgRes.Path) {
            $mp4 = Test-AIOOobeIntroMp4File -Path $dlgRes.Path
            & $updateOobeVideoBadges $mp4
            if (-not $mp4.IsValid) {
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString $mp4.ErrorKey),
                    (Get-AIOString 'common.error_title'), 'OK', 'Error')
                return
            }
            $txtOobeVideo.Text = $dlgRes.Path
            $lblOobeVideoStatus.Text = Get-AIOString 'oem.oobe_video_state_pending' ([System.IO.Path]::GetFileName($dlgRes.Path))
            $lblOobeVideoStatus.ForeColor = [System.Drawing.Color]::LightSkyBlue
            if (-not [string]::IsNullOrWhiteSpace($mp4.UnsupportedCodec)) {
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'oem.oobe_video_warn_codec' $mp4.UnsupportedCodec),
                    (Get-AIOString 'servicios.notice_title'), 'OK', 'Warning')
            } elseif ($mp4.Fps -gt 0 -and ($mp4.Fps -lt 23.0 -or $mp4.Fps -gt 60.5)) {
                $fpsWarnFmt = [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0:0.##}', $mp4.Fps)
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'oem.oobe_video_warn_fps' $fpsWarnFmt),
                    (Get-AIOString 'servicios.notice_title'), 'OK', 'Warning')
            } elseif ($mp4.FileSizeMB -gt 50) {
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'oem.oobe_video_warn_size' $mp4.FileSizeMB),
                    (Get-AIOString 'servicios.notice_title'), 'OK', 'Warning')
            }
        }
    })

    $btnOobeVideoRestore.Add_Click({
        $confirmRestore = [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOString 'oem.oobe_video_confirm_restore'),
            (Get-AIOString 'servicios.notice_title'),
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question)
        if ($confirmRestore -ne 'Yes') { return }

        try {
            Restore-AIOOobeIntroVideo -MountDir $Script:MOUNT_DIR | Out-Null
            $txtOobeVideo.Text = ''
            & $updateOobeVideoUI
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'oem.oobe_video_restored_ok'),
                (Get-AIOString 'features.success_title'), 'OK', 'Information')
        } catch {
            Write-Log -LogLevel ERROR -Message "OEM_Branding: Error al restaurar video intro OOBE - $($_.Exception.Message)"
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'oem.oobe_video_err_restore' $_.Exception.Message),
                (Get-AIOString 'common.error_title'), 'OK', 'Error')
        }
    })

    # ==================================================================
    # MOTOR DE APLICACION PRINCIPAL (Zero-GPO & Active Setup)
    # ==================================================================
    $btnApply.Add_Click({

        if (-not $txtWall.Text  -and -not $txtLock.Text  -and $radThemeNone.Checked -and
            -not $txtFab.Text   -and -not $txtMod.Text   -and -not $txtUrl.Text -and
            -not $txtPhone.Text -and -not $txtHours.Text -and -not $txtAvatar.Text -and
            -not $txtOobeVideo.Text) {
            [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'oem.select_one_param'), (Get-AIOString 'servicios.notice_title'), 'OK', 'Warning')
            return
        }

        $preMeta            = Get-OemImageMetadata
        $preCategory        = Get-EditionCategory -EditionId $preMeta.Edition
        $selectedThemeMode  = if ($radThemeDark.Checked) { 'Dark' } elseif ($radThemeLight.Checked) { 'Light' } else { 'None' }
        $wallMode           = if ($radWallFolder.Checked) { 'Folder' } else { 'Single' }
        $selectedIntervalMs = if ($cmbSlideInterval.SelectedIndex -ge 0 -and $cmbSlideInterval.SelectedIndex -lt $slideIntervalPresets.Count) {
            [int]$slideIntervalPresets[$cmbSlideInterval.SelectedIndex].IntervalMs
        } else {
            600000
        }
        $selectedShuffle    = [bool]$chkSlideShuffle.Checked
        $pendingSummary     = Get-AIOOemPendingChangesSummary `
            -MountDir $Script:MOUNT_DIR `
            -OsName $preMeta.OsName `
            -Edition $preMeta.Edition `
            -EditionCategory $preCategory `
            -Build $preMeta.Build `
            -WallpaperPath $txtWall.Text `
            -WallpaperMode $wallMode `
            -SlideshowIntervalMs $selectedIntervalMs `
            -SlideshowShuffle $selectedShuffle `
            -LockScreenPath $txtLock.Text `
            -AvatarPath $txtAvatar.Text `
            -ThemeMode $selectedThemeMode `
            -ForcePolicy $chkForcePolicy.Checked `
            -Manufacturer $txtFab.Text `
            -Model $txtMod.Text `
            -SupportUrl $txtUrl.Text `
            -SupportPhone $txtPhone.Text `
            -SupportHours $txtHours.Text `
            -OobeVideoPath $txtOobeVideo.Text

        if (-not (Show-AIOOemApplySummaryDialog -Summary $pendingSummary -Owner $form)) {
            Write-Log -LogLevel INFO -Message "OEM_Branding: Aplicacion cancelada por el usuario tras revisar el resumen previo."
            $lblStatus.Text      = Get-AIOString 'oem.status_cancelled'
            $lblStatus.ForeColor = [System.Drawing.Color]::Silver
            return
        }

        $script:isOemApplying    = $true
        $form.Cursor             = [System.Windows.Forms.Cursors]::WaitCursor
        $btnApply.Enabled        = $false
        $lblStatus.Text          = Get-AIOString 'oem.status_analyzing'
        $lblStatus.ForeColor     = [System.Drawing.Color]::Yellow
        $form.Refresh()

        Write-Log -LogLevel ACTION -Message "OEM_Branding: Iniciando motor de inyeccion nativo Zero-GPO."

        try {
            $imgMeta       = Get-OemImageMetadata
            $editionId     = $imgMeta.Edition
            $buildNumber   = $imgMeta.Build
            $dispVerEngine = $imgMeta.DisplayVersion

            $isW11        = $buildNumber -ge 22000
            $isW11_22H2p  = $buildNumber -ge 22621
            $isW11_24H2p  = $buildNumber -ge 26100

            $editionCategory = Get-EditionCategory -EditionId $editionId
            $osLabel         = $imgMeta.OsName

            $lblStatus.Text = Get-AIOString 'oem.status_applying_for' $osLabel $editionId
            $form.Refresh()

            Enable-Privileges

            # ── CREACION DE DIRECTORIOS AISLADOS (WRP Bypass) ───────────────
            $corpDir = Join-Path $Script:MOUNT_DIR "Windows\Web\Wallpaper\Corporate"
            if (-not (Test-Path -LiteralPath $corpDir)) { New-Item -Path $corpDir -ItemType Directory -Force | Out-Null }

            $setupScriptsDir = Join-Path $Script:MOUNT_DIR "Windows\Setup\Scripts"
            if (-not (Test-Path -LiteralPath $setupScriptsDir)) { New-Item -Path $setupScriptsDir -ItemType Directory -Force | Out-Null }

            $wallInternal        = $null
            $wallSlideshowResult = $null
            $lockInternal        = $null
            $avatarInternal      = $null
            $lockZipMissing      = $false

            # ── Bloque 1: Fondo de escritorio (Inyeccion Zero-GPO via OEM.Theme o Slideshow) ──────
            if ($wallMode -eq 'Folder') {
                if ($txtWall.Text) {
                    $wallImgs = @(Get-AIOOemSlideshowImages -FolderPath $txtWall.Text)
                    if ($wallImgs.Count -eq 0) {
                        Write-Log -LogLevel WARN -Message "OEM_Branding: Carpeta de fondos rotativos ya no existe o no contiene imagenes validas ($($txtWall.Text)). Se omite."
                    } else {
                        $lblStatus.Text = Get-AIOString 'oem.status_oem_slideshow'
                        $form.Refresh()

                        $oemThemeMode = if ($radThemeDark.Checked) { 'Dark' } else { 'Light' }
                        $wallSlideshowResult = Invoke-AIOOemApplySlideshow `
                            -MountDir $Script:MOUNT_DIR `
                            -SourceFolder $txtWall.Text `
                            -IntervalMs $selectedIntervalMs `
                            -Shuffle $selectedShuffle `
                            -ThemeMode $oemThemeMode
                    }
                }
            } else {
                if ($txtWall.Text -and -not (Test-Path -LiteralPath $txtWall.Text)) {
                    Write-Log -LogLevel WARN -Message "OEM_Branding: Wallpaper seleccionado ya no existe en disco ($($txtWall.Text)). Se omite."
                }
                if ($txtWall.Text -and (Test-Path -LiteralPath $txtWall.Text)) {
                    $lblStatus.Text = Get-AIOString 'oem.status_oem_theme'
                    $form.Refresh()

                    $wallExt      = [System.IO.Path]::GetExtension($txtWall.Text)
                    $wallName     = "background$wallExt"
                    $wallInternal = "C:\Windows\Web\Wallpaper\Corporate\$wallName"

                    Copy-Item -LiteralPath $txtWall.Text -Destination (Join-Path $corpDir $wallName) -Force -ErrorAction Stop

                    # Perfil Default: claves directas de escritorio (garantia independiente de oem.theme)
                    # oem.theme necesita que CurrentTheme apunte a el para auto-aplicarse;
                    # estas claves cubren el caso en que el shell no lo cargue automaticamente.
                    Set-OfflineKey `
                        -SubPath "OfflineUser\Control Panel\Desktop" `
                        -Values @{
                            "Wallpaper"      = @{ Value = $wallInternal; Type = "String" }
                            "WallpaperStyle" = @{ Value = "10";          Type = "String" }
                            "TileWallpaper"  = @{ Value = "0";           Type = "String" }
                        }
                    Write-Log -LogLevel INFO -Message "OEM_Branding: Wallpaper -> Control Panel\Desktop (perfil Default) OK"

                    # ── Crear oem.theme en el perfil Default ──────────────────────
                    $themeDir = Join-Path $Script:MOUNT_DIR "Users\Default\AppData\Local\Microsoft\Windows\Themes"
                    if (-not (Test-Path -LiteralPath $themeDir)) {
                        New-Item -Path $themeDir -ItemType Directory -Force | Out-Null
                    }

                    # Determinar modo claro/oscuro desde los radio buttons del UI.
                    # Bloque 3 (Themes) los usa mas tarde para los DWORDs del registro, pero
                    # oem.theme necesita SystemMode= y AppMode= en esta misma etapa.
                    # Si el usuario no selecciono ninguno se asume Light (comportamiento nativo).
                    $oemThemeMode = if ($radThemeDark.Checked) { "Dark" } else { "Light" }

                    $existingCursors = Get-AIOOemCursorsSectionFromRegistry
                    if ($null -ne $existingCursors) {
                        $oemThemeContent = Build-AIOOemThemeContent `
                            -WallpaperPath $wallInternal `
                            -ThemeMode $oemThemeMode `
                            -CursorsOverride $existingCursors.RoleMap `
                            -CursorsSchemeName $existingCursors.SchemeName
                        Write-Log -LogLevel INFO -Message "OEM_Branding: Preservando esquema de cursores personalizado '$($existingCursors.SchemeName)' en oem.theme."
                    } else {
                        $oemThemeContent = Build-AIOOemThemeContent -WallpaperPath $wallInternal -ThemeMode $oemThemeMode
                    }
                    [System.IO.File]::WriteAllText(
                        (Join-Path $themeDir "oem.theme"),
                        $oemThemeContent,
                        (Get-AIOOemThemeEncoding -Content $oemThemeContent)
                    )
                    Write-Log -LogLevel INFO -Message "OEM_Branding: oem.theme completo ($oemThemeMode) creado en perfil Default -> $themeDir"
                    Set-OfflineKey `
                        -SubPath "OfflineSoftware\Microsoft\Windows\CurrentVersion\Themes" `
                        -Values @{
                            "InstallTheme"      = @{ Value = ""; Type = "String" }
                            "InstallThemeLight" = @{ Value = ""; Type = "String" }
                        }
                    if (Test-Path -LiteralPath (Join-Path $Script:MOUNT_DIR "Windows\SysWOW64")) {
                        Set-OfflineKey `
                            -SubPath "OfflineSoftware\WOW6432Node\Microsoft\Windows\CurrentVersion\Themes" `
                            -Values @{
                                "InstallTheme" = @{ Value = ""; Type = "String" }
                            }
                    }
                    Write-Log -LogLevel INFO -Message "OEM_Branding: InstallTheme/InstallThemeLight suprimidos en SOFTWARE (y WOW6432Node si es 64-bit)"
                }
            }

            # ── Bloque 2: Pantalla de bloqueo (Motor C# Nativo via Active Setup o Preparación CSP) ──────
            if ($txtLock.Text -and -not (Test-Path -LiteralPath $txtLock.Text)) {
                Write-Log -LogLevel WARN -Message "OEM_Branding: Lock Screen seleccionada ya no existe en disco ($($txtLock.Text)). Se omite."
            }
            if ($txtLock.Text -and (Test-Path -LiteralPath $txtLock.Text)) {
                
                $lockExt      = [System.IO.Path]::GetExtension($txtLock.Text)
                $lockName     = "lockscreen$lockExt"

                $screenDir = Join-Path $Script:MOUNT_DIR "Windows\Web\Screen\Corporate"
                if (-not (Test-Path -LiteralPath $screenDir)) { New-Item -Path $screenDir -ItemType Directory -Force | Out-Null }

                $lockTarget = "C:\Windows\Web\Screen\Corporate\$lockName"

                # Copia aislada del recurso visual en su directorio correcto (Bypass WRP)
                Copy-Item -LiteralPath $txtLock.Text -Destination (Join-Path $screenDir $lockName) -Force -ErrorAction Stop

                # Desactivar Windows Spotlight preventivamente
                Set-OfflineKey `
                    -SubPath "OfflineUser\SOFTWARE\Microsoft\Windows\CurrentVersion\ContentDeliveryManager" `
                    -Values @{
                        "RotatingLockScreenEnabled"        = @{ Value = 0; Type = "DWord" }
                        "RotatingLockScreenOverlayEnabled" = @{ Value = 0; Type = "DWord" }
                        "SubscribedContent-338388Enabled"  = @{ Value = 0; Type = "DWord" }
                    }

                # CONDICIÓN AÑADIDA: Saltar el motor Active Setup si se usa Bloqueo Corporativo (CSP/GPO)
                if ($chkForcePolicy.Checked) {
                    $lockInternal = $lockTarget
                    $lblStatus.Text = Get-AIOString 'oem.status_lock_csp'
                    $form.Refresh()
                    Write-Log -LogLevel INFO -Message "OEM_Branding: Bloque 2 (Active Setup) saltado por directiva GPO/CSP. Imagen copiada a $lockInternal."
                } 
                else {
                    # VALIDACION DE SEGURIDAD PARA ACTIVE SETUP
                    $parentDir = Split-Path -Path $PSScriptRoot -Parent
                    $toolsDir  = Join-Path $parentDir "Tools"
                    $zipSource = Join-Path $toolsDir "SetLockScreen.zip"

                    if (-not (Test-Path -LiteralPath $zipSource)) {
                        $lockZipMissing = $true
                        Write-Log -LogLevel ERROR -Message "OEM_Branding: SetLockScreen.zip no encontrado. Se omite LockScreen."
                    } else {
                        $lblStatus.Text = Get-AIOString 'oem.status_lock_active'
                        $form.Refresh()

                        $corpITDir = Join-Path $Script:MOUNT_DIR "Program Files\CorporateIT"
                        if (-not (Test-Path -LiteralPath $corpITDir)) { New-Item -Path $corpITDir -ItemType Directory -Force | Out-Null }
                        
                        Write-Log -LogLevel INFO -Message "OEM_Branding: Descomprimiendo SetLockScreen.zip en $corpITDir"
                        Expand-Archive -LiteralPath $zipSource -DestinationPath $corpITDir -Force -ErrorAction Stop

                        $guid = "{C2A53B10-8CFC-4D99-8D1F-C04B0B4C4B5C}"
                        $stubPathValue = '"C:\Program Files\CorporateIT\SetLockScreen.exe"'

                        Set-OfflineKey `
                            -SubPath "OfflineSoftware\Microsoft\Active Setup\Installed Components\$guid" `
                            -Values @{
                                "StubPath"    = @{ Value = $stubPathValue; Type = "String" }
                                "IsInstalled" = @{ Value = 1; Type = "DWord" }
                                "Version"     = @{ Value = "1,0,0,0"; Type = "String" }
                            }
                            
                        $lockInternal = $lockTarget
                        Write-Log -LogLevel INFO -Message "OEM_Branding: Active Setup configurado."
                    }
                }
            }

             # ── Bloque 3: Tema visual (Modos Claro/Oscuro) ──────────────────────────────────
            $themeVal   = $null
            $themeLabel = $null
            if (-not $radThemeNone.Checked) {
                $lblStatus.Text = Get-AIOString 'oem.status_color'
                $form.Refresh()

                $themeVal   = if ($radThemeDark.Checked) { 0 } else { 1 }
                $themeLabel = if ($radThemeDark.Checked) { Get-AIOString 'oem.rad_theme_dark' } else { Get-AIOString 'oem.rad_theme_light' }

                $themeValues = @{
                    "AppsUseLightTheme"    = @{ Value = $themeVal; Type = "DWord" }
                    "SystemUsesLightTheme" = @{ Value = $themeVal; Type = "DWord" }
                    "EnableTransparency"   = @{ Value = 1;         Type = "DWord" }
                }

                Set-OfflineKey -SubPath "OfflineUser\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize" -Values $themeValues
                Set-OfflineKey -SubPath "OfflineSoftware\Microsoft\Windows\CurrentVersion\Themes\Personalize" -Values $themeValues
            }

            # ── Bloque 4: Metadatos OEM ───────────────────────────────────────────────
            $oemApplied = $false
            if ($txtFab.Text -or $txtMod.Text -or $txtPhone.Text -or $txtHours.Text -or $txtUrl.Text) {
                $lblStatus.Text = Get-AIOString 'oem.status_meta'
                $form.Refresh()

                $oemValues = @{}
                if ($txtFab.Text)   { $oemValues["Manufacturer"] = @{ Value = $txtFab.Text;   Type = "String" } }
                if ($txtMod.Text)   { $oemValues["Model"]        = @{ Value = $txtMod.Text;   Type = "String" } }
                if ($txtUrl.Text)   { $oemValues["SupportURL"]   = @{ Value = $txtUrl.Text;   Type = "String" } }
                if ($txtPhone.Text) { $oemValues["SupportPhone"] = @{ Value = $txtPhone.Text; Type = "String" } }
                if ($txtHours.Text) { $oemValues["SupportHours"] = @{ Value = $txtHours.Text; Type = "String" } }

                Set-OfflineKey -SubPath "OfflineSoftware\Microsoft\Windows\CurrentVersion\OEMInformation" -Values $oemValues
                $oemApplied = $true
            }

            # ── Bloque 5: Foto de perfil de usuario (Escalado GDI+ Parcheado) ─────────
            if ($txtAvatar.Text -and -not (Test-Path -LiteralPath $txtAvatar.Text)) {
                Write-Log -LogLevel WARN -Message "OEM_Branding: Foto de perfil seleccionada ya no existe en disco ($($txtAvatar.Text)). Se omite."
            }
            if ($txtAvatar.Text -and (Test-Path -LiteralPath $txtAvatar.Text)) {
                $lblStatus.Text = Get-AIOString 'oem.status_avatar'
                $form.Refresh()

                $avatarDestDir = Join-Path $Script:MOUNT_DIR "ProgramData\Microsoft\User Account Pictures"
                if (-not (Test-Path -LiteralPath $avatarDestDir)) { New-Item -Path $avatarDestDir -ItemType Directory -Force | Out-Null }

                Add-Type -AssemblyName System.Drawing
                $srcBmp = $null

                try {
                    $srcBmp = [System.Drawing.Bitmap]::new($txtAvatar.Text)

                    # Recorte centrado a cuadrado antes de escalar: las dos ramas W10/W11
                    # generaban exactamente los mismos tamanos y archivos, asi que se
                    # unifican en un unico camino. El recorte evita deformar fotos que no
                    # llegan en proporcion 1:1 (antes se estiraban directo al cuadrado).
                    $side = [Math]::Min($srcBmp.Width, $srcBmp.Height)
                    $srcRect = New-Object System.Drawing.Rectangle(
                        [int](($srcBmp.Width  - $side) / 2),
                        [int](($srcBmp.Height - $side) / 2),
                        $side, $side)

                    Write-Log -LogLevel INFO -Message "OEM_Branding: Generando avatares ($osLabel) desde recorte cuadrado ${side}x${side}px."

                    $tamanos = @(32, 40, 48, 192)
                    foreach ($sz in $tamanos) {
                        $dst = $null
                        $g   = $null
                        try {
                            $dst = [System.Drawing.Bitmap]::new($sz, $sz)
                            $g   = [System.Drawing.Graphics]::FromImage($dst)
                            $g.Clear([System.Drawing.Color]::White)
                            $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                            $g.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
                            $g.PixelOffsetMode   = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
                            $destRect = New-Object System.Drawing.Rectangle(0, 0, $sz, $sz)
                            $g.DrawImage($srcBmp, $destRect, $srcRect, [System.Drawing.GraphicsUnit]::Pixel)
                            $g.Dispose(); $g = $null
                            $dst.Save((Join-Path $avatarDestDir "user-$sz.png"), [System.Drawing.Imaging.ImageFormat]::Png)
                        } finally {
                            if ($null -ne $g)   { $g.Dispose() }
                            if ($null -ne $dst) { $dst.Dispose() }
                        }
                    }

                    $dstBase = $null
                    $gBase   = $null
                    try {
                        $dstBase = [System.Drawing.Bitmap]::new(448, 448)
                        $gBase   = [System.Drawing.Graphics]::FromImage($dstBase)
                        $gBase.Clear([System.Drawing.Color]::White)
                        $gBase.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                        $gBase.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
                        $gBase.PixelOffsetMode   = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
                        $destRectBase = New-Object System.Drawing.Rectangle(0, 0, 448, 448)
                        $gBase.DrawImage($srcBmp, $destRectBase, $srcRect, [System.Drawing.GraphicsUnit]::Pixel)
                        $gBase.Dispose(); $gBase = $null

                        $dstBase.Save((Join-Path $avatarDestDir "user.png"), [System.Drawing.Imaging.ImageFormat]::Png)
                        $dstBase.Save((Join-Path $avatarDestDir "user.bmp"), [System.Drawing.Imaging.ImageFormat]::Bmp)
                        $dstBase.Save((Join-Path $avatarDestDir "guest.png"), [System.Drawing.Imaging.ImageFormat]::Png)
                        $dstBase.Save((Join-Path $avatarDestDir "guest.bmp"), [System.Drawing.Imaging.ImageFormat]::Bmp)
                        $avatarInternal = "OK"
                    } finally {
                        if ($null -ne $gBase)   { $gBase.Dispose() }
                        if ($null -ne $dstBase) { $dstBase.Dispose() }
                    }
                } finally {
                    if ($null -ne $srcBmp) { $srcBmp.Dispose() }
                }
            }

			# ── Bloque 6: Politicas de Bloqueo Corporativo (CSP y GPO) ──────────────────────
            if ($chkForcePolicy.Checked) {
                $lblStatus.Text = Get-AIOString 'oem.status_policies'
                $form.Refresh()

                # --- EVALUACIÓN DINÁMICA DE SOPORTE GPO/CSP ---
                $hasCSP = $true
                $gpoLockOk = $false

                if ($editionCategory -match 'Enterprise|Education|Server|LTSC') {
                    # Soportado en todas las builds de Windows 10 y 11
                    $gpoLockOk = $true
                } elseif ($editionCategory -eq 'Pro' -and $isW11_22H2p) {
                    # Soportado en Windows 11 22H2 (Build 22621) o superior
                    $gpoLockOk = $true
                }

                if (-not $gpoLockOk) {
                    Write-Log -LogLevel WARN -Message "OEM_Branding: La GPO de bloqueo de LockScreen no esta soportada oficialmente en $editionId (Build $buildNumber). El sistema la ignorara."
                }

                # 1. Inyeccion de CSP (las claves directas de Control Panel\Desktop ya
                #    quedaron escritas de forma incondicional en el Bloque 1; repetirlas
                #    aqui solo duplicaria ciclos de Unlock/Restore sobre la misma clave)
                if ($null -ne $wallInternal -and $hasCSP) {
                    Set-OfflineKey -SubPath "OfflineSoftware\Microsoft\Windows\CurrentVersion\PersonalizationCSP" -Values @{
                        "DesktopImagePath"   = @{ Value = $wallInternal; Type = "String" }
                        "DesktopImageUrl"    = @{ Value = $wallInternal; Type = "String" }
                        "DesktopImageStatus" = @{ Value = 1;             Type = "DWord"  }
                    }
                }

                # 2. Inyeccion de CSP y GPO para LockScreen
                if ($null -ne $lockInternal) {
                    if ($hasCSP) {
                        Set-OfflineKey -SubPath "OfflineSoftware\Microsoft\Windows\CurrentVersion\PersonalizationCSP" -Values @{
                            "LockScreenImagePath"   = @{ Value = $lockInternal; Type = "String" }
                            "LockScreenImageUrl"    = @{ Value = $lockInternal; Type = "String" }
                            "LockScreenImageStatus" = @{ Value = 1;             Type = "DWord"  }
                        }
                    }

                    if ($gpoLockOk) {
                        Set-OfflineKey -SubPath "OfflineSoftware\Policies\Microsoft\Windows\Personalization" -Values @{
                            "LockScreenImage"      = @{ Value = $lockInternal; Type = "String" }
                            "NoChangingLockScreen" = @{ Value = 1;             Type = "DWord" }
                        }
                    }
                }

                Write-Log -LogLevel ACTION -Message "OEM_Branding: Politicas de bloqueo corporativo (CSP y GPO) evaluadas e inyectadas."
            }

            # ── Bloque 7: Video de Intro OOBE (SFC-Safe) ──────────────────────
            $oobeVideoApplied = $false
            if ($txtOobeVideo.Text -and -not (Test-Path -LiteralPath $txtOobeVideo.Text -PathType Leaf)) {
                Write-Log -LogLevel WARN -Message "OEM_Branding: Video intro OOBE seleccionado ya no existe en disco ($($txtOobeVideo.Text)). Se omite."
            }
            if ($txtOobeVideo.Text -and (Test-Path -LiteralPath $txtOobeVideo.Text -PathType Leaf)) {
                $lblStatus.Text = Get-AIOString 'oem.status_oobe_video'
                $form.Refresh()

                Set-AIOOobeIntroVideo -MountDir $Script:MOUNT_DIR -VideoSourcePath $txtOobeVideo.Text | Out-Null
                $oobeVideoApplied = $true
                $txtOobeVideo.Text = ''
                & $updateOobeVideoUI
            }

            $methodsUsed = @()
            
            if ($null -ne $wallSlideshowResult) {
                $matchedPreset = $slideIntervalPresets | Where-Object { $_.IntervalMs -eq $wallSlideshowResult.IntervalMs } | Select-Object -First 1
                $intLabel = if ($null -ne $matchedPreset) {
                    Get-AIOString $matchedPreset.LabelKey
                } else {
                    "$([Math]::Max(1, [int][Math]::Round($wallSlideshowResult.IntervalMs / 60000.0))) min"
                }
                $shuffleTag = if ($wallSlideshowResult.Shuffle) { Get-AIOString 'oem.slide_shuffle_tag' } else { '' }
                $methodsUsed += Get-AIOString 'oem.method_wall_slideshow' $wallSlideshowResult.ImageCount $intLabel $shuffleTag
            } elseif ($null -ne $wallInternal) { 
                if ($chkForcePolicy.Checked) {
                    $methodsUsed += Get-AIOString 'oem.method_wall_csp'
                } else {
                    $methodsUsed += Get-AIOString 'oem.method_wall_theme'
                }
            }
            
            if ($null -ne $lockInternal) { 
                if ($chkForcePolicy.Checked) {
                    if ($gpoLockOk) {
                        $methodsUsed += Get-AIOString 'oem.method_lock_csp_gpo'
                    } else {
                        $methodsUsed += Get-AIOString 'oem.method_lock_csp_nogpo'
                    }
                } else {
                    $methodsUsed += Get-AIOString 'oem.method_lock_active_setup'
                }
            }
            
            if ($null -ne $themeVal)       { $methodsUsed += Get-AIOString 'oem.method_theme' $themeLabel }
            if ($oemApplied)               { $methodsUsed += Get-AIOString 'oem.method_oem_meta' }
            if ($null -ne $avatarInternal) { $methodsUsed += Get-AIOString 'oem.method_avatar' }
            if ($oobeVideoApplied)         { $methodsUsed += Get-AIOString 'oem.method_oobe_video' }
            
            if ($chkForcePolicy.Checked -and ($null -ne $wallInternal -or $null -ne $lockInternal)) { 
                if ($gpoLockOk) {
                    $methodsUsed += Get-AIOString 'oem.method_perm_lock_ok'
                } else {
                    $methodsUsed += Get-AIOString 'oem.method_perm_lock_partial'
                }
            }

            $msg = Get-AIOString 'oem.msg_success_summary' $osLabel $editionId $editionCategory ($methodsUsed -join "`n  - ")
            $msgIcon = 'Information'
            if ($lockZipMissing) {
                $msg += "`n`n" + (Get-AIOString 'oem.warn_lockscreen_zip_missing')
                $msgIcon = 'Warning'
            }

            Write-Log -LogLevel ACTION -Message "OEM_Branding: Proceso Zero-GPO completado. $($methodsUsed -join ' | ')"
            $lblStatus.Text      = Get-AIOString 'oem.status_done'
            $lblStatus.ForeColor = [System.Drawing.Color]::LightGreen
            [System.Windows.Forms.MessageBox]::Show($msg, (Get-AIOString 'features.success_title'), 'OK', $msgIcon)

        } catch {
            Write-Log -LogLevel ERROR -Message "OEM_Branding: Fallo critico - $($_.Exception.Message)"
            $lblStatus.Text      = Get-AIOString 'oem.status_err'
            $lblStatus.ForeColor = [System.Drawing.Color]::Salmon
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'oem.err_applying' $_.Exception.Message),
                (Get-AIOString 'common.error_title'), 'OK', 'Error')
        } finally {
            $script:isOemApplying = $false
            $form.Cursor          = [System.Windows.Forms.Cursors]::Default
            $btnApply.Enabled     = $true
        }
    })

    # Cierre seguro (confirmacion + Desmontar Hives de registro)
    $form.Add_FormClosing({
        if ($script:isOemApplying) {
            [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'oem.busy_warn'), (Get-AIOString 'servicios.notice_title'), 'OK', 'Warning')
            $_.Cancel = $true
            return
        }

        $confirm = [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOString 'metadata.confirm_exit_body'),
            (Get-AIOString 'metadata.confirm_exit_title'),
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question)

        if ($confirm -eq 'No') {
            $_.Cancel = $true
            return
        }

        Write-Log -LogLevel INFO -Message "OEM_Branding: Cerrando. Desmontando Hives..."
        $lblStatus.Text = Get-AIOString 'servicios.status_unloading_hives'
        $form.Refresh()
        if (-not $script:OemHivesUnmounted) {
            $script:OemHivesUnmounted = $true
            Unmount-Hives
        }
    })

    $toolTip = if (Get-Command -Name 'New-AIOToolTip' -ErrorAction SilentlyContinue) { New-AIOToolTip } else { New-Object System.Windows.Forms.ToolTip }
    $toolTip.SetToolTip($radWallSingle, (Get-AIOString 'tips.oem.radWallSingle'))
    $toolTip.SetToolTip($radWallFolder, (Get-AIOString 'tips.oem.radWallFolder'))
    $toolTip.SetToolTip($cmbSlideInterval, (Get-AIOString 'tips.oem.cmbSlideInterval'))
    $toolTip.SetToolTip($chkSlideShuffle, (Get-AIOString 'tips.oem.chkSlideShuffle'))
    $toolTip.SetToolTip($btnWall, (Get-AIOString 'tips.oem.btnWall'))
    $toolTip.SetToolTip($btnLock, (Get-AIOString 'tips.oem.btnLock'))
    $toolTip.SetToolTip($btnAvatar, (Get-AIOString 'tips.oem.btnAvatar'))
    $toolTip.SetToolTip($radThemeNone, (Get-AIOString 'tips.oem.radThemeNone'))
    $toolTip.SetToolTip($radThemeDark, (Get-AIOString 'tips.oem.radThemeDark'))
    $toolTip.SetToolTip($radThemeLight, (Get-AIOString 'tips.oem.radThemeLight'))
    $toolTip.SetToolTip($chkForcePolicy, (Get-AIOString 'tips.oem.chkForcePolicy'))
    $toolTip.SetToolTip($btnOobeVideo, (Get-AIOString 'tips.oem.btnOobeVideo'))
    $toolTip.SetToolTip($btnOobeVideoRestore, (Get-AIOString 'tips.oem.btnOobeVideoRestore'))
    $toolTip.SetToolTip($badgeOobeMp4, (Get-AIOString 'tips.oem.badgeOobeMp4'))
    $toolTip.SetToolTip($badgeOobeCodec, (Get-AIOString 'tips.oem.badgeOobeCodec'))
    $toolTip.SetToolTip($badgeOobeRes, (Get-AIOString 'tips.oem.badgeOobeRes'))
    $toolTip.SetToolTip($badgeOobeFps, (Get-AIOString 'tips.oem.badgeOobeFps'))
    $toolTip.SetToolTip($badgeOobeDur, (Get-AIOString 'tips.oem.badgeOobeDur'))
    $toolTip.SetToolTip($badgeOobeSize, (Get-AIOString 'tips.oem.badgeOobeSize'))
    $toolTip.SetToolTip($btnApply, (Get-AIOString 'tips.oem.btnApply'))
    if (Get-Command -Name 'Initialize-AIOFormToolTips' -ErrorAction SilentlyContinue) { Initialize-AIOFormToolTips -Form $form -ToolTip $toolTip }
    & $updateForcePolicyWallpaperUI

    # ------------------------------------------------------------------
    # 4. Mostrar y limpiar
    # ------------------------------------------------------------------
    $form.ShowDialog() | Out-Null
    } finally {
        try {
            if (-not $script:OemHivesUnmounted) {
                $script:OemHivesUnmounted = $true
                Unmount-Hives
            }
        } finally {
            foreach ($pb in @($picWall, $picLock, $picAvatar)) {
                if ($null -ne $pb -and $null -ne $pb.Image) {
                    $img = $pb.Image
                    $pb.Image = $null
                    $img.Dispose()
                }
            }
            if ($null -ne $toolTip)   { $toolTip.Dispose() }
            if ($null -ne $form)      { $form.Dispose() }
            if ($null -ne $badgeFont) { $badgeFont.Dispose() }
            [GC]::Collect()
        }
    }
}