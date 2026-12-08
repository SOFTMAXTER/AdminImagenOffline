# =================================================================
#  Modulo-Indices
#
#  CONTENIDO   : Export-Index, Delete-Index
#  DEPENDENCIAS DEL NUCLEO (heredadas via dot-source):
#    - Write-Log              : registro de eventos
#    - $Script:IMAGE_MOUNTED  : estado de montaje (0 = sin imagen, 1 = WIM, 2 = VHD)
#    - $Script:WIM_FILE_PATH  : ruta del archivo de imagen base
#    - $Script:Scratch_DIR    : ruta al directorio temporal
#    - Select-PathDialog      : ui para seleccion de rutas de lectura
#    - Select-SavePathDialog  : ui para guardar nuevos archivos WIM
#    - Show-AIOConsoleMenu    : navegacion interactiva en consola (Modulo-UI.ps1)
#  CARGA       : . "$PSScriptRoot\Modulo-EditIndex.ps1"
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
#  HELPERS VISUALES Y DE LECTURA DE INDICES
# =============================================
function Format-AIOEditIndexBytes {
    param([int64]$Bytes)
    if ($Bytes -lt 0) { return '' }
    $ci = [System.Globalization.CultureInfo]::InvariantCulture
    if ($Bytes -ge 1GB) { return ([string]::Format($ci, '{0:0.00} GB', ($Bytes / 1GB))) }
    if ($Bytes -ge 1MB) { return ([string]::Format($ci, '{0:0.0} MB', ($Bytes / 1MB))) }
    if ($Bytes -ge 1KB) { return ([string]::Format($ci, '{0:0.0} KB', ($Bytes / 1KB))) }
    return "$Bytes B"
}

function Write-AIOEditIndexBanner {
    param(
        [Parameter(Mandatory = $true)][string]$Title,
        [string]$Subtitle = '',
        [ConsoleColor]$BorderColor = [ConsoleColor]::Cyan,
        [ConsoleColor]$TitleColor = [ConsoleColor]::Cyan,
        [int]$Width = 76
    )
    $sep = '=' * $Width
    Write-Host $sep -ForegroundColor $BorderColor
    $titlePad = [Math]::Max(0, [int][Math]::Floor(($Width - $Title.Length) / 2))
    Write-Host ((' ' * $titlePad) + $Title) -ForegroundColor $TitleColor
    if (-not [string]::IsNullOrWhiteSpace($Subtitle)) {
        $subPad = [Math]::Max(0, [int][Math]::Floor(($Width - $Subtitle.Length) / 2))
        Write-Host ((' ' * $subPad) + $Subtitle) -ForegroundColor Gray
    }
    Write-Host $sep -ForegroundColor $BorderColor
}

function Write-AIOEditIndexField {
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

function Write-AIOEditIndexList {
    param(
        [Parameter(Mandatory = $true)][string]$Label,
        [Parameter(Mandatory = $true)][object[]]$Entries,
        [ConsoleColor]$ItemColor = [ConsoleColor]::Cyan,
        [int]$LabelWidth = 18
    )
    for ($i = 0; $i -lt $Entries.Count; $i++) {
        $e = $Entries[$i]
        $summary = if ($e.SizeText) { "#$($e.Index) - $($e.Name) ($($e.SizeText))" } else { "#$($e.Index) - $($e.Name)" }
        if ($i -eq 0) {
            Write-AIOEditIndexField -Label $Label -Value $summary -ValueColor $ItemColor -LabelWidth $LabelWidth
        } else {
            Write-Host ("  " + (' ' * $LabelWidth) + "   ") -NoNewline
            Write-Host $summary -ForegroundColor $ItemColor
        }
    }
}

function Show-AIOEditIndexVhdBlocked {
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Export', 'Delete')]
        [string]$Operation
    )
    Clear-Host
    Write-AIOEditIndexBanner -Title (Get-AIOString 'editindex.vhd_not_allowed_title').Trim() -BorderColor Red -TitleColor Yellow
    Write-Host ""
    if ($Operation -eq 'Export') {
        Write-AIOWrappedHost ("  " + (Get-AIOString 'editindex.vhd_export_attempted')) -ForegroundColor White
        Write-Host ""
        Write-AIOWrappedHost ("  " + (Get-AIOString 'editindex.tech_header')) -ForegroundColor Cyan
        Write-AIOWrappedHost ("  - " + (Get-AIOString 'editindex.vhd_export_tech1')) -ForegroundColor Gray
        Write-AIOWrappedHost ("  - " + (Get-AIOString 'editindex.vhd_export_tech2')) -ForegroundColor Gray
    } else {
        Write-AIOWrappedHost ("  " + (Get-AIOString 'editindex.vhd_delete_attempted')) -ForegroundColor White
        Write-Host ""
        Write-AIOWrappedHost ("  " + (Get-AIOString 'editindex.tech_header')) -ForegroundColor Cyan
        Write-AIOWrappedHost ("  - " + (Get-AIOString 'editindex.vhd_delete_tech1')) -ForegroundColor Gray
        Write-AIOWrappedHost ("  - " + (Get-AIOString 'editindex.vhd_delete_tech2')) -ForegroundColor Gray
    }
    Write-Host ""
    Pause
}

function ConvertFrom-AIOEditIndexDismOutput {
    param([string[]]$Lines)

    $entries = New-Object 'System.Collections.Generic.List[object]'
    $current = $null

    foreach ($line in @($Lines)) {
        if ($null -eq $line) { continue }
        if ($line -match '^\s*Index\s*:\s*(\d+)\s*$') {
            if ($null -ne $current) { [void]$entries.Add($current) }
            $idx = [int]$matches[1]
            $current = [pscustomobject]@{
                Index       = $idx
                Name        = ''
                Description = ''
                SizeBytes   = -1L
                SizeText    = ''
            }
            continue
        }
        if ($null -eq $current) { continue }

        if ($line -match '^\s*Name\s*:\s*(.*)$') {
            $current.Name = $matches[1].Trim()
        } elseif ($line -match '^\s*Description\s*:\s*(.*)$') {
            $current.Description = $matches[1].Trim()
        } elseif ($line -match '^\s*Size\s*:\s*([\d,\.\s]+)\s*bytes\s*$') {
            $digits = $matches[1] -replace '[^\d]', ''
            [int64]$parsedBytes = 0
            if ([int64]::TryParse($digits, [ref]$parsedBytes)) {
                $current.SizeBytes = $parsedBytes
                $current.SizeText = Format-AIOEditIndexBytes -Bytes $parsedBytes
            }
        }
    }
    if ($null -ne $current) { [void]$entries.Add($current) }

    foreach ($entry in $entries) {
        if ([string]::IsNullOrWhiteSpace($entry.Name)) {
            $entry.Name = Get-AIOString 'editindex.index_unnamed' $entry.Index
        }
    }
    return @($entries | Sort-Object Index)
}

function Get-AIOEditIndexEntries {
    param([Parameter(Mandatory = $true)][string]$ImagePath)

    if (-not (Test-Path -LiteralPath $ImagePath -PathType Leaf)) {
        throw (Get-AIOString 'errors.e393' -FormatArgs @($ImagePath))
    }

    $query = Invoke-AIOMountDismQuery -Arguments @('/Get-WimInfo', "/WimFile:$ImagePath")
    if ($query.ExitCode -ne 0) {
        throw (Get-AIOString 'errors.e051' -FormatArgs @(($query.ExitCode)))
    }

    $entries = @(ConvertFrom-AIOEditIndexDismOutput -Lines $query.Lines)
    if ($entries.Count -eq 0) {
        throw (Get-AIOString 'errors.e043')
    }
    return $entries
}

function Resolve-AIOEditIndexExportFileName {
    param(
        [Parameter(Mandatory = $true)][string]$BaseName,
        [Parameter(Mandatory = $true)][object[]]$SelectedEntries
    )
    $sorted = @($SelectedEntries | Sort-Object Index)
    if ($sorted.Count -eq 1) {
        return "${BaseName}_indice_$($sorted[0].Index).wim"
    }
    if ($sorted.Count -le 4) {
        $nums = @($sorted | ForEach-Object { [string]$_.Index }) -join '-'
        return "${BaseName}_indices_${nums}.wim"
    }
    return "${BaseName}_$($sorted.Count)_indices.wim"
}

function Get-AIOEditIndexDeleteOrder {
    param([Parameter(Mandatory = $true)][object[]]$SelectedEntries)
    # DISM renumera los indices superiores al borrar un indice menor:
    # borrar siempre en orden descendente evita desplazar los indices restantes.
    return @($SelectedEntries | Sort-Object Index -Descending)
}

function Resolve-AIOEditIndexSelectionInput {
    param(
        [AllowEmptyString()][string]$InputText,
        [Parameter(Mandatory = $true)][object[]]$Entries,
        [int]$MaxSelectable = 0
    )
    if ([string]::IsNullOrWhiteSpace($InputText)) { return @() }
    $trimmed = $InputText.Trim()
    if ($trimmed.ToUpperInvariant() -eq 'V') { return @() }

    $validByIdx = @{}
    foreach ($e in $Entries) { $validByIdx[$e.Index] = $e }

    $chosen = New-Object 'System.Collections.Generic.List[object]'
    $seen = New-Object 'System.Collections.Generic.HashSet[int]'
    foreach ($tok in ($trimmed -split '[,\s;]+')) {
        if ([string]::IsNullOrWhiteSpace($tok)) { continue }
        [int]$n = 0
        if (-not [int]::TryParse($tok, [ref]$n) -or -not $validByIdx.ContainsKey($n)) {
            throw (Get-AIOString 'errors.e131')
        }
        if ($seen.Add($n)) { [void]$chosen.Add($validByIdx[$n]) }
    }
    if ($chosen.Count -eq 0) {
        throw (Get-AIOString 'errors.e131')
    }
    if ($MaxSelectable -gt 0 -and $chosen.Count -gt $MaxSelectable) {
        throw (Get-AIOString 'editindex.delete_keep_one_warn' $MaxSelectable)
    }
    return @($chosen | Sort-Object Index)
}

function Select-AIOEditIndexMultiInteractive {
    param(
        [Parameter(Mandatory = $true)][object[]]$Entries,
        [Parameter(Mandatory = $true)][string]$SectionHeader,
        [ConsoleColor]$HeaderColor = [ConsoleColor]::Yellow,
        [ConsoleColor]$OptionColor = [ConsoleColor]::White,
        [int]$MaxSelectable = 0,
        [string]$MaxSelectableWarning = ''
    )

    $count = $Entries.Count
    if ($count -eq 0) { return @() }

    # Detectar consola interactiva real; en entrada/salida redirigida usar fallback texto.
    $interactive = $true
    try {
        if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) { $interactive = $false }
    } catch { $interactive = $false }

    $winWidth = 80
    try {
        $w = [Console]::WindowWidth
        if ($w -gt 20) { $winWidth = $w }
    } catch { }
    $lineLimit = [Math]::Max(40, $winWidth - 1)

    if (-not $interactive) {
        Write-Host "  $SectionHeader" -ForegroundColor $HeaderColor
        foreach ($e in $Entries) {
            $sz = if ($e.SizeText) { " ($($e.SizeText))" } else { '' }
            Write-Host "    [$($e.Index)] $($e.Name)$sz" -ForegroundColor $OptionColor
        }
        Write-Host ""
        $raw = Read-Host (Get-AIOString 'editindex.multi_fallback_prompt')
        return @(Resolve-AIOEditIndexSelectionInput -InputText $raw -Entries $Entries -MaxSelectable $MaxSelectable)
    }

    $maxNameLen = 0
    foreach ($e in $Entries) {
        $len = ("[$($e.Index)] $($e.Name)").Length
        if ($len -gt $maxNameLen) { $maxNameLen = $len }
    }
    $padTarget = [Math]::Min([Math]::Max(24, ($lineLimit - 24)), ($maxNameLen + 2))

    $origBg = [System.ConsoleColor]::Black
    try { $origBg = [Console]::BackgroundColor } catch { }

    $selGlyph = [string][char]0x00BB
    $useAnsiBold = if (Get-Command Enable-AIOConsoleVT -ErrorAction SilentlyContinue) { Enable-AIOConsoleVT } else { $false }
    $boldOn = if ($useAnsiBold) { "$([char]27)[1m" } else { '' }
    $boldOff = if ($useAnsiBold) { "$([char]27)[22m" } else { '' }

    $checked = New-Object 'System.Collections.Generic.HashSet[int]'
    $cursor = 0
    $statusWarning = ''
    $sepLine = '-' * [Math]::Min(76, $lineLimit)
    $footerText = Get-AIOString 'editindex.multi_nav_hint'

    $setCursorSafe = {
        param([int]$RowY)
        try {
            $bufH = [Console]::BufferHeight
            if ($RowY -ge 0 -and $RowY -lt $bufH) {
                [Console]::SetCursorPosition(0, $RowY)
            }
        } catch { }
    }

    $renderHeader = {
        param([int]$RowY)
        & $setCursorSafe $RowY
        $countLabel = Get-AIOString 'editindex.multi_selected_count' $checked.Count $count
        $hdrLeft = "  $SectionHeader"
        $hdrRight = "  ($countLabel)"
        $availLeft = $lineLimit - $hdrRight.Length
        if ($availLeft -le 0) {
            $hdrLeft = ''
            if ($hdrRight.Length -gt $lineLimit) {
                $hdrRight = $hdrRight.Substring(0, [Math]::Max(0, $lineLimit))
            }
        } elseif ($hdrLeft.Length -gt $availLeft) {
            $hdrLeft = $hdrLeft.Substring(0, $availLeft)
        }
        $pad = ' ' * [Math]::Max(0, ($lineLimit - ($hdrLeft.Length + $hdrRight.Length)))
        if ($hdrLeft.Length -gt 0) {
            Write-Host $hdrLeft -ForegroundColor $HeaderColor -BackgroundColor $origBg -NoNewline
        }
        $cntColor = if ($checked.Count -gt 0) { [ConsoleColor]::Green } else { [ConsoleColor]::DarkGray }
        Write-Host ($hdrRight + $pad) -ForegroundColor $cntColor -BackgroundColor $origBg -NoNewline
    }

    $renderRow = {
        param([int]$Idx, [int]$RowY, [bool]$IsFocused)
        & $setCursorSafe $RowY
        $e = $Entries[$Idx]
        $isChecked = $checked.Contains($Idx)
        $box = if ($isChecked) { '[x]' } else { '[ ]' }
        $lead = if ($IsFocused) { " $selGlyph " } else { '   ' }
        $labelText = "[$($e.Index)] $($e.Name)"
        $suffixText = ''
        if (-not [string]::IsNullOrWhiteSpace($e.SizeText)) {
            $spaces = [Math]::Max(2, ($padTarget - $labelText.Length))
            $suffixText = (' ' * $spaces) + "($($e.SizeText))"
        }
        $prefix = "$lead$box "
        $textMain = "$prefix$labelText"
        $fullText = $textMain + $suffixText
        if ($fullText.Length -gt ($lineLimit - 1)) {
            $maxMain = [Math]::Max(($prefix.Length + 5), ($lineLimit - 5))
            if ($maxMain -gt ($lineLimit - 1)) { $maxMain = [Math]::Max(($prefix.Length + 4), ($lineLimit - 1)) }
            if ($textMain.Length -gt $maxMain) {
                $maxLabel = [Math]::Max(4, ($maxMain - $prefix.Length))
                if ($labelText.Length -gt $maxLabel) {
                    $labelText = $labelText.Substring(0, $maxLabel - 3) + '...'
                }
                $textMain = "$prefix$labelText"
                $suffixText = ''
            } else {
                $rem = $lineLimit - 1 - $textMain.Length
                if ($rem -gt 3) { $suffixText = $suffixText.Substring(0, $rem - 3) + '...' } else { $suffixText = '' }
            }
            $fullText = $textMain + $suffixText
        }

        if ($IsFocused) {
            $trailPad = ' '
            $afterPad = ' ' * [Math]::Max(0, ($lineLimit - $fullText.Length - $trailPad.Length))
            Write-Host ($boldOn + $fullText.ToUpper() + $trailPad + $boldOff) -ForegroundColor Black -BackgroundColor Cyan -NoNewline
            if ($afterPad.Length -gt 0) {
                Write-Host $afterPad -ForegroundColor White -BackgroundColor $origBg -NoNewline
            }
        } else {
            $afterPad = ' ' * [Math]::Max(0, ($lineLimit - $fullText.Length))
            $boxColor = if ($isChecked) { [ConsoleColor]::Green } else { [ConsoleColor]::DarkGray }
            $txtColor = if ($isChecked) { [ConsoleColor]::Cyan } else { $OptionColor }
            Write-Host $lead -ForegroundColor $OptionColor -BackgroundColor $origBg -NoNewline
            Write-Host $box -ForegroundColor $boxColor -BackgroundColor $origBg -NoNewline
            Write-Host " $labelText" -ForegroundColor $txtColor -BackgroundColor $origBg -NoNewline
            if ($suffixText.Length -gt 0) {
                Write-Host $suffixText -ForegroundColor DarkGray -BackgroundColor $origBg -NoNewline
            }
            if ($afterPad.Length -gt 0) {
                Write-Host $afterPad -ForegroundColor $OptionColor -BackgroundColor $origBg -NoNewline
            }
        }
    }

    $renderStatus = {
        param([int]$RowY)
        & $setCursorSafe $RowY
        $msg = if ([string]::IsNullOrWhiteSpace($statusWarning)) { '' } else { "  $statusWarning" }
        if ($msg.Length -gt $lineLimit) { $msg = $msg.Substring(0, $lineLimit) }
        $pad = ' ' * [Math]::Max(0, ($lineLimit - $msg.Length))
        Write-Host ($msg + $pad) -ForegroundColor Red -BackgroundColor $origBg -NoNewline
    }

    # Reservar las filas iniciales en pantalla (1 header + N filas + 1 vacia + 1 separador + 1 footer + 1 status)
    $totalRows = $count + 5
    for ($r = 0; $r -lt $totalRows; $r++) { Write-Host '' }
    $endRow = [Console]::CursorTop
    $baseTop = [Math]::Max(0, ($endRow - $totalRows))

    $headerRow = $baseTop
    $firstItemRow = $baseTop + 1
    $sepRow = $firstItemRow + $count + 1
    $footerRow = $sepRow + 1
    $statusRow = $footerRow + 1

    $prevCursorVisible = $true
    try { $prevCursorVisible = [Console]::CursorVisible; [Console]::CursorVisible = $false } catch { }

    try {
        & $renderHeader $headerRow
        for ($i = 0; $i -lt $count; $i++) {
            & $renderRow $i ($firstItemRow + $i) ($i -eq $cursor)
        }
        & $setCursorSafe $sepRow
        Write-Host $sepLine -ForegroundColor DarkGray -BackgroundColor $origBg -NoNewline
        & $setCursorSafe $footerRow
        $footerShown = if ($footerText.Length -gt $lineLimit) { $footerText.Substring(0, $lineLimit) } else { $footerText }
        Write-Host $footerShown -ForegroundColor DarkGray -BackgroundColor $origBg -NoNewline
        & $renderStatus $statusRow

        while ($true) {
            $key = [Console]::ReadKey($true)
            $hadWarning = (-not [string]::IsNullOrWhiteSpace($statusWarning))
            if ($hadWarning) {
                $statusWarning = ''
                & $renderStatus $statusRow
            }

            switch ($key.Key) {
                'UpArrow' {
                    $prev = $cursor
                    $cursor = if ($cursor -gt 0) { $cursor - 1 } else { $count - 1 }
                    & $renderRow $prev ($firstItemRow + $prev) $false
                    & $renderRow $cursor ($firstItemRow + $cursor) $true
                }
                'DownArrow' {
                    $prev = $cursor
                    $cursor = if ($cursor -lt ($count - 1)) { $cursor + 1 } else { 0 }
                    & $renderRow $prev ($firstItemRow + $prev) $false
                    & $renderRow $cursor ($firstItemRow + $cursor) $true
                }
                'Home' {
                    if ($cursor -ne 0) {
                        $prev = $cursor; $cursor = 0
                        & $renderRow $prev ($firstItemRow + $prev) $false
                        & $renderRow $cursor ($firstItemRow + $cursor) $true
                    }
                }
                'End' {
                    if ($cursor -ne ($count - 1)) {
                        $prev = $cursor; $cursor = $count - 1
                        & $renderRow $prev ($firstItemRow + $prev) $false
                        & $renderRow $cursor ($firstItemRow + $cursor) $true
                    }
                }
                'Spacebar' {
                    if ($checked.Contains($cursor)) {
                        [void]$checked.Remove($cursor)
                    } else {
                        if ($MaxSelectable -gt 0 -and $checked.Count -ge $MaxSelectable) {
                            $statusWarning = if ($MaxSelectableWarning) { $MaxSelectableWarning } else { Get-AIOString 'editindex.delete_keep_one_warn' $MaxSelectable }
                            & $renderStatus $statusRow
                            try { [Console]::Beep(450, 120) } catch {}
                        } else {
                            [void]$checked.Add($cursor)
                        }
                    }
                    & $renderHeader $headerRow
                    & $renderRow $cursor ($firstItemRow + $cursor) $true
                }
                'A' {
                    if ($MaxSelectable -gt 0) {
                        # En modo eliminacion: si no hay nada marcado, marca todos EXCEPTO el indice bajo el cursor
                        # (permite conservar 1 edicion y marcar el resto con una sola tecla); si ya hay marcados, desmarca todo.
                        if ($checked.Count -gt 0) {
                            $checked.Clear()
                        } else {
                            for ($i = 0; $i -lt $count; $i++) {
                                if ($i -ne $cursor -and $checked.Count -lt $MaxSelectable) {
                                    [void]$checked.Add($i)
                                }
                            }
                        }
                    } else {
                        if ($checked.Count -eq $count) {
                            $checked.Clear()
                        } else {
                            for ($i = 0; $i -lt $count; $i++) { [void]$checked.Add($i) }
                        }
                    }
                    & $renderHeader $headerRow
                    for ($i = 0; $i -lt $count; $i++) {
                        & $renderRow $i ($firstItemRow + $i) ($i -eq $cursor)
                    }
                }
                'Enter' {
                    if ($checked.Count -eq 0) {
                        # Atajo comodo: si no marco ninguno con Espacio, toma el indice resaltado actual.
                        if ($MaxSelectable -gt 0 -and $MaxSelectable -lt 1) {
                            $statusWarning = if ($MaxSelectableWarning) { $MaxSelectableWarning } else { Get-AIOString 'editindex.delete_keep_one_warn' $MaxSelectable }
                            & $renderStatus $statusRow
                            continue
                        }
                        [void]$checked.Add($cursor)
                    }
                    if ($MaxSelectable -gt 0 -and $checked.Count -gt $MaxSelectable) {
                        $statusWarning = if ($MaxSelectableWarning) { $MaxSelectableWarning } else { Get-AIOString 'editindex.delete_keep_one_warn' $MaxSelectable }
                        & $renderStatus $statusRow
                        continue
                    }
                    $result = @($checked | Sort-Object | ForEach-Object { $Entries[$_] })
                    return $result
                }
                'Backspace' { return @() }
                'Escape'    { return @() }
            }
        }
    } finally {
        & $setCursorSafe $endRow
        try { [Console]::CursorVisible = $prevCursorVisible } catch { }
    }
}

function Read-AIOExistingIndex {
    param([string]$ImagePath)
    $entries = @(Get-AIOEditIndexEntries -ImagePath $ImagePath)
    $picked = @(Select-AIOEditIndexMultiInteractive -Entries $entries -SectionHeader (Get-AIOString 'editindex.select_index_prompt') -MaxSelectable 1)
    if ($picked.Count -eq 0) {
        throw (Get-AIOString 'common.operation_cancelled')
    }
    return $picked[0].Index
}

# =============================================
#  FUNCIONES DE ACCION (Edicion de indices)
# =============================================
function Export-Index {
    Clear-Host
    Write-Log -LogLevel INFO -Message "IndexManager: Iniciando modulo de exportacion de indices WIM."

    if ($Script:IMAGE_MOUNTED -eq 2) {
        Write-Log -LogLevel WARN -Message "IndexManager: Bloqueo activado. Intento de exportar indices desde un disco virtual."
        Show-AIOEditIndexVhdBlocked -Operation 'Export'
        return
    }

    Write-AIOEditIndexBanner -Title (Get-AIOString 'editindex.export_title') -Subtitle (Get-AIOString 'editindex.export_subtitle') -BorderColor Cyan -TitleColor Cyan
    Write-Host ""

    $sourceWimPath = $Script:WIM_FILE_PATH
    if (-not $sourceWimPath) {
        Write-Log -LogLevel INFO -Message "IndexManager: No hay un WIM global cargado. Solicitando archivo origen al usuario."
        $path = Select-PathDialog -DialogType File -Title (Get-AIOString 'editindex.dialog_source_wim') -Filter (Get-AIOString 'editindex.wim_filter_all')
        if (-not $path) {
            Write-Log -LogLevel INFO -Message "IndexManager: El usuario cancelo la seleccion del archivo WIM de origen."
            Write-Warning (Get-AIOString 'common.operation_cancelled')
            Pause
            return
        }
        $sourceWimPath = $path
        Write-Log -LogLevel INFO -Message "IndexManager: Archivo WIM de origen seleccionado -> $sourceWimPath"
    } else {
        Write-Log -LogLevel INFO -Message "IndexManager: Usando archivo WIM global pre-cargado -> $sourceWimPath"
    }

    if ($sourceWimPath -match '\.vhdx?$') {
        Write-Log -LogLevel WARN -Message "IndexManager: Bloqueo activado. Intento de exportar indices desde un disco virtual."
        Show-AIOEditIndexVhdBlocked -Operation 'Export'
        return
    }

    try {
        $wimFileObject = Get-Item -LiteralPath $sourceWimPath -ErrorAction Stop
    } catch {
        Write-Log -LogLevel ERROR -Message "IndexManager: No se pudo acceder al archivo WIM '$sourceWimPath': $($_.Exception.Message)"
        Write-AIOWrappedWarning $_.Exception.Message
        Pause
        return
    }
    Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_source') -Value $sourceWimPath -ValueColor White
    Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_file_size') -Value (Format-AIOEditIndexBytes -Bytes $wimFileObject.Length) -ValueColor Yellow
    Write-Host ""
    Write-AIOWrappedHost ("  " + (Get-AIOString 'editindex.reading_structure')) -ForegroundColor Cyan
    Write-Log -LogLevel INFO -Message "IndexManager: Consultando a DISM la estructura de indices del archivo origen."

    try {
        $entries = @(Get-AIOEditIndexEntries -ImagePath $sourceWimPath)
    } catch {
        Write-AIOWrappedWarning $_.Exception.Message
        Pause
        return
    }

    Clear-Host
    Write-AIOEditIndexBanner -Title (Get-AIOString 'editindex.export_title') -Subtitle (Get-AIOString 'editindex.export_subtitle') -BorderColor Cyan -TitleColor Cyan
    Write-Host ""
    Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_source') -Value $sourceWimPath -ValueColor White
    Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_file_size') -Value (Format-AIOEditIndexBytes -Bytes $wimFileObject.Length) -ValueColor Yellow
    Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_total_indexes') -Value ([string]$entries.Count) -ValueColor Cyan
    Write-Host ""

    try {
        $selectedEntries = @(Select-AIOEditIndexMultiInteractive -Entries $entries -SectionHeader (Get-AIOString 'editindex.sec_select_export') -HeaderColor Yellow -OptionColor White)
    } catch {
        Write-AIOWrappedWarning $_.Exception.Message
        Pause
        return
    }

    if ($selectedEntries.Count -eq 0) {
        Write-Log -LogLevel INFO -Message "IndexManager: El usuario cancelo la seleccion de indices para exportar."
        return
    }

    $selectedEntries = @($selectedEntries | Sort-Object Index)
    $selectedNumsText = (@($selectedEntries | ForEach-Object { "#$($_.Index)" }) -join ', ')
    Write-Log -LogLevel INFO -Message "IndexManager: Indices seleccionados para exportar ($($selectedEntries.Count)) -> $selectedNumsText"

    $defaultLeafName = Resolve-AIOEditIndexExportFileName -BaseName $wimFileObject.BaseName -SelectedEntries $selectedEntries
    $DEFAULT_DEST_PATH = Join-Path $wimFileObject.DirectoryName $defaultLeafName

    $DEST_WIM_PATH = Select-SavePathDialog -Title (Get-AIOString 'editindex.dialog_export_as') -Filter (Get-AIOString 'editindex.wim_filter') -DefaultFileName $DEFAULT_DEST_PATH
    if (-not $DEST_WIM_PATH) {
        Write-Log -LogLevel INFO -Message "IndexManager: El usuario cancelo la seleccion de la ruta de destino."
        Write-Warning (Get-AIOString 'common.operation_cancelled')
        Pause
        return
    }

    $sourceFullPath = [IO.Path]::GetFullPath($sourceWimPath)
    $destFullPath = [IO.Path]::GetFullPath($DEST_WIM_PATH)
    if ([string]::Equals($sourceFullPath, $destFullPath, [StringComparison]::OrdinalIgnoreCase)) {
        Write-Warning (Get-AIOString 'errors.e116')
        Write-Log -LogLevel WARN -Message "IndexManager: Bloqueado intento de exportar indice sobre el mismo archivo origen '$sourceFullPath'."
        Pause
        return
    }
    if (Test-Path -LiteralPath $destFullPath) {
        Write-AIOWrappedWarning (Get-AIOString 'errors.e118')
        Write-Log -LogLevel WARN -Message "IndexManager: Bloqueada exportacion porque el destino ya existe '$destFullPath'."
        Pause
        return
    }
    Write-Log -LogLevel INFO -Message "IndexManager: Ruta de destino establecida -> $DEST_WIM_PATH"

    $idxFieldLabel = if ($selectedEntries.Count -eq 1) { Get-AIOString 'editindex.lbl_selected_index' } else { Get-AIOString 'editindex.lbl_selected_indexes' }

    Clear-Host
    Write-AIOEditIndexBanner -Title (Get-AIOString 'editindex.export_title') -Subtitle (Get-AIOString 'editindex.export_subtitle') -BorderColor Cyan -TitleColor Cyan
    Write-Host ""
    Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_source') -Value $sourceWimPath -ValueColor White
    Write-AIOEditIndexList -Label $idxFieldLabel -Entries $selectedEntries -ItemColor Cyan
    Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_destination') -Value $DEST_WIM_PATH -ValueColor Green
    Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_compression') -Value (Get-AIOString 'editindex.val_compression_max') -ValueColor Gray
    Write-Host ""
    Write-Host ('-' * 76) -ForegroundColor DarkGray
    Write-AIOWrappedHost (Get-AIOString 'editindex.export_wait') -ForegroundColor Cyan
    Write-Host ""

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $failedCode = $null
    $exportedCount = 0
    $exportScratch = $null

    try {
        $exportScratch = New-AIODismScratchDir -Prefix 'export'
        for ($i = 0; $i -lt $selectedEntries.Count; $i++) {
            $entry = $selectedEntries[$i]
            $stepNum = $i + 1
            if ($selectedEntries.Count -eq 1) {
                Write-AIOWrappedHost (Get-AIOString 'editindex.export_start' $entry.Index $DEST_WIM_PATH) -ForegroundColor Yellow
            } else {
                Write-AIOWrappedHost (Get-AIOString 'editindex.export_step_progress' $stepNum $selectedEntries.Count $entry.Index $entry.Name) -ForegroundColor Yellow
            }
            Write-Log -LogLevel ACTION -Message "IndexManager: [$stepNum/$($selectedEntries.Count)] Ejecutando DISM /Export-Image para Indice $($entry.Index) ('$($entry.Name)') de '$sourceWimPath' hacia '$DEST_WIM_PATH'."

            $exportResult = Invoke-AIOConsoleSystemTool -Tool dism.exe -Arguments @(
                '/Export-Image',
                "/SourceImageFile:$sourceWimPath",
                "/SourceIndex:$($entry.Index)",
                "/DestinationImageFile:$DEST_WIM_PATH",
                '/Compress:max',
                '/CheckIntegrity',
                "/ScratchDir:$exportScratch"
            )

            if ($exportResult.ExitCode -ne 0) {
                $failedCode = $exportResult.ExitCode
                Write-Log -LogLevel ERROR -Message "IndexManager: Fallo exportacion del Indice $($entry.Index) en DISM. Codigo: $failedCode"
                break
            }
            $exportedCount++
        }
    } finally {
        Remove-AIODismScratchDir -Path $exportScratch
        $sw.Stop()
    }

    Write-Host ""
    if ($null -eq $failedCode) {
        $destFileObj = Get-Item -LiteralPath $DEST_WIM_PATH -ErrorAction SilentlyContinue
        $destSizeText = if ($destFileObj) { Format-AIOEditIndexBytes -Bytes $destFileObj.Length } else { (Get-AIOString 'common.not_available') }
        $okMsg = if ($exportedCount -eq 1) { Get-AIOString 'editindex.export_ok' } else { Get-AIOString 'editindex.export_ok_multi' $exportedCount }

        Write-AIOEditIndexBanner -Title (Get-AIOString 'editindex.export_done_title') -BorderColor Green -TitleColor Green
        Write-Host ""
        Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_status') -Value $okMsg -ValueColor Green
        Write-AIOEditIndexList -Label $idxFieldLabel -Entries $selectedEntries -ItemColor Cyan
        Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_output_file') -Value $DEST_WIM_PATH -ValueColor White
        Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_final_size') -Value $destSizeText -ValueColor Yellow
        Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_elapsed') -Value $sw.Elapsed.ToString('hh\:mm\:ss') -ValueColor Gray
        Write-Host ""
        Write-Log -LogLevel INFO -Message "IndexManager: Exportacion completada ($exportedCount/$($selectedEntries.Count) indices -> '$DEST_WIM_PATH', $destSizeText, $($sw.Elapsed.ToString('hh\:mm\:ss')))."
    } else {
        $partialCleaned = $false
        if (Test-Path -LiteralPath $DEST_WIM_PATH -PathType Leaf) {
            try {
                Remove-Item -LiteralPath $DEST_WIM_PATH -Force -ErrorAction Stop
                $partialCleaned = $true
            } catch {
                Write-Log -LogLevel WARN -Message "IndexManager: No se pudo eliminar el archivo parcial '$DEST_WIM_PATH': $($_.Exception.Message)"
            }
        }
        Write-AIOEditIndexBanner -Title (Get-AIOString 'editindex.export_fail_title') -BorderColor Red -TitleColor Red
        Write-Host ""
        Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_status') -Value (Get-AIOString 'editindex.export_error' $failedCode) -ValueColor Red
        Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_elapsed') -Value $sw.Elapsed.ToString('hh\:mm\:ss') -ValueColor Gray
        if ($partialCleaned) {
            Write-AIOWrappedHost ("  " + (Get-AIOString 'editindex.export_partial_cleaned')) -ForegroundColor Yellow
        }
        Write-Host ""
    }
    Pause
}

function Delete-Index {
    Clear-Host
    Write-Log -LogLevel INFO -Message "IndexManager: Iniciando modulo de eliminacion de indices WIM."

    if ($Script:IMAGE_MOUNTED -eq 2) {
        Write-Log -LogLevel WARN -Message "IndexManager: Bloqueo activado. Intento de eliminar indices en un disco virtual."
        Show-AIOEditIndexVhdBlocked -Operation 'Delete'
        return
    }

    if ($Script:IMAGE_MOUNTED -eq 1) {
        Write-Log -LogLevel WARN -Message "IndexManager: Bloqueo activado. No se puede eliminar indices mientras existe una imagen WIM montada ('$Script:WIM_FILE_PATH')."
        Write-AIOWrappedWarning (Get-AIOString 'errors.e334' -FormatArgs @($Script:WIM_FILE_PATH))
        Pause
        return
    }

    Write-AIOEditIndexBanner -Title (Get-AIOString 'editindex.delete_title') -Subtitle (Get-AIOString 'editindex.delete_subtitle') -BorderColor Red -TitleColor Yellow
    Write-Host ""

    $targetWimPath = $Script:WIM_FILE_PATH
    if (-not $targetWimPath) {
        Write-Log -LogLevel INFO -Message "IndexManager: No hay un WIM global cargado. Solicitando archivo al usuario."
        $path = Select-PathDialog -DialogType File -Title (Get-AIOString 'editindex.dialog_delete_wim') -Filter (Get-AIOString 'editindex.wim_filter_all')
        if (-not $path) {
            Write-Log -LogLevel INFO -Message "IndexManager: El usuario cancelo la seleccion del archivo WIM."
            Write-Warning (Get-AIOString 'common.operation_cancelled')
            Pause
            return
        }
        $targetWimPath = $path
        Write-Log -LogLevel INFO -Message "IndexManager: Archivo WIM seleccionado -> $targetWimPath"
    } else {
        Write-Log -LogLevel INFO -Message "IndexManager: Usando archivo WIM global pre-cargado -> $targetWimPath"
    }

    if ($targetWimPath -match '\.vhdx?$') {
        Write-Log -LogLevel WARN -Message "IndexManager: Bloqueo activado. Intento de eliminar indices en un disco virtual."
        Show-AIOEditIndexVhdBlocked -Operation 'Delete'
        return
    }

    if (Get-Command Get-AIOMountedImages -ErrorAction SilentlyContinue) {
        try {
            $hasMountPathNorm = [bool](Get-Command ConvertTo-AIOMountPath -ErrorAction SilentlyContinue)
            $targetNorm = if ($hasMountPathNorm) {
                ConvertTo-AIOMountPath -Path $targetWimPath
            } else {
                [IO.Path]::GetFullPath($targetWimPath).TrimEnd('\')
            }
            $mountedMatch = @(Get-AIOMountedImages | Where-Object {
                if (-not $_.ImageFile) { return $false }
                $imgNorm = if ($hasMountPathNorm) {
                    ConvertTo-AIOMountPath -Path $_.ImageFile
                } else {
                    [IO.Path]::GetFullPath($_.ImageFile).TrimEnd('\')
                }
                return ($imgNorm -ieq $targetNorm)
            })
            if ($mountedMatch.Count -gt 0) {
                Write-Log -LogLevel WARN -Message "IndexManager: Bloqueo activado. El archivo WIM '$targetWimPath' se encuentra montado en el sistema."
                Write-AIOWrappedWarning (Get-AIOString 'errors.e334' -FormatArgs @($targetWimPath))
                Pause
                return
            }
        } catch {
            Write-Log -LogLevel WARN -Message "IndexManager: No se pudo verificar montajes activos antes de eliminar indice: $($_.Exception.Message)"
        }
    }

    try {
        $wimFileBefore = Get-Item -LiteralPath $targetWimPath -ErrorAction Stop
    } catch {
        Write-Log -LogLevel ERROR -Message "IndexManager: No se pudo acceder al archivo WIM '$targetWimPath': $($_.Exception.Message)"
        Write-AIOWrappedWarning $_.Exception.Message
        Pause
        return
    }
    $sizeBeforeBytes = $wimFileBefore.Length
    $sizeBeforeText = Format-AIOEditIndexBytes -Bytes $sizeBeforeBytes

    Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_wim_file') -Value $targetWimPath -ValueColor White
    Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_file_size') -Value $sizeBeforeText -ValueColor Yellow
    Write-Host ""
    Write-AIOWrappedHost ("  " + (Get-AIOString 'editindex.reading_structure')) -ForegroundColor Cyan
    Write-Log -LogLevel INFO -Message "IndexManager: Consultando a DISM la estructura de indices del archivo."

    try {
        $entries = @(Get-AIOEditIndexEntries -ImagePath $targetWimPath)
    } catch {
        Write-AIOWrappedWarning $_.Exception.Message
        Pause
        return
    }

    if ($entries.Count -le 1) {
        Write-Host ""
        Write-AIOWrappedWarning (Get-AIOString 'editindex.delete_single_index_warn' $entries[0].Index)
        Write-Log -LogLevel WARN -Message "IndexManager: Eliminacion bloqueada porque '$targetWimPath' solo tiene 1 indice (#$($entries[0].Index))."
        Pause
        return
    }

    $maxDeletable = $entries.Count - 1
    $keepOneWarning = Get-AIOString 'editindex.delete_keep_one_warn' $maxDeletable

    Clear-Host
    Write-AIOEditIndexBanner -Title (Get-AIOString 'editindex.delete_title') -Subtitle (Get-AIOString 'editindex.delete_subtitle') -BorderColor Red -TitleColor Yellow
    Write-Host ""
    Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_wim_file') -Value $targetWimPath -ValueColor White
    Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_file_size') -Value $sizeBeforeText -ValueColor Yellow
    Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_total_indexes') -Value ([string]$entries.Count) -ValueColor Cyan
    Write-Host ""

    try {
        $selectedEntries = @(Select-AIOEditIndexMultiInteractive -Entries $entries `
            -SectionHeader (Get-AIOString 'editindex.sec_select_delete') `
            -HeaderColor Yellow -OptionColor White `
            -MaxSelectable $maxDeletable -MaxSelectableWarning $keepOneWarning)
    } catch {
        Write-AIOWrappedWarning $_.Exception.Message
        Pause
        return
    }

    if ($selectedEntries.Count -eq 0) {
        Write-Log -LogLevel INFO -Message "IndexManager: El usuario cancelo la seleccion de indices a eliminar."
        return
    }

    $selectedAscending = @($selectedEntries | Sort-Object Index)
    $deleteOrder = @(Get-AIOEditIndexDeleteOrder -SelectedEntries $selectedAscending)
    $remainingCount = $entries.Count - $selectedAscending.Count
    $selectedNumsText = (@($selectedAscending | ForEach-Object { "#$($_.Index)" }) -join ', ')
    Write-Log -LogLevel INFO -Message "IndexManager: Indices seleccionados para eliminar ($($selectedAscending.Count)) -> $selectedNumsText (orden DISM descendente: $(@($deleteOrder | ForEach-Object { $_.Index }) -join ', '))"

    $delFieldLabel = if ($selectedAscending.Count -eq 1) { Get-AIOString 'editindex.lbl_index_to_delete' } else { Get-AIOString 'editindex.lbl_indexes_to_delete' }
    $yesLabel = if ($selectedAscending.Count -eq 1) {
        Get-AIOString 'editindex.delete_opt_yes' $selectedAscending[0].Index
    } else {
        Get-AIOString 'editindex.delete_opt_yes_multi' $selectedAscending.Count
    }

    Clear-Host
    Write-AIOEditIndexBanner -Title (Get-AIOString 'editindex.delete_confirm_title') -BorderColor Red -TitleColor Yellow
    Write-Host ""
    Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_wim_file') -Value $targetWimPath -ValueColor White
    Write-AIOEditIndexList -Label $delFieldLabel -Entries $selectedAscending -ItemColor Red
    Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_remaining_indexes') -Value ([string]$remainingCount) -ValueColor Yellow
    Write-Host ""
    Write-AIOWrappedHost ("  " + (Get-AIOString 'editindex.delete_confirm_warn')) -ForegroundColor Red
    Write-Host ""

    $confirmItems = @(
        @{ Type = 'Header'; Text = (Get-AIOString 'editindex.delete_confirm_header'); Color = 'Yellow' }
        @{ Value = 'YES'; Label = $yesLabel; Color = 'Red' }
        @{ Value = 'NO';  Label = (Get-AIOString 'editindex.delete_opt_no'); Color = 'Green'; SpaceAfter = $true }
    )
    # Seleccionar 'NO' por defecto (indice 1) para evitar borrados accidentales por doble Enter.
    $confirmChoice = [string](Show-AIOConsoleMenu -Items $confirmItems -DefaultIndex 1 -AllowBack -BackValue 'NO' -SeparatorText ('-' * 76))

    if ($confirmChoice -eq 'YES') {
        Write-Host ""
        Write-AIOWrappedHost (Get-AIOString 'editindex.delete_wait') -ForegroundColor Cyan
        Write-Host ""

        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $deletedCount = 0
        $failedEntry = $null
        $failedCode = $null

        for ($i = 0; $i -lt $deleteOrder.Count; $i++) {
            $entry = $deleteOrder[$i]
            $stepNum = $i + 1
            if ($deleteOrder.Count -eq 1) {
                Write-AIOWrappedHost (Get-AIOString 'editindex.delete_start' $entry.Index) -ForegroundColor Yellow
            } else {
                Write-AIOWrappedHost (Get-AIOString 'editindex.delete_step_progress' $stepNum $deleteOrder.Count $entry.Index $entry.Name) -ForegroundColor Yellow
            }
            Write-Log -LogLevel ACTION -Message "IndexManager: [$stepNum/$($deleteOrder.Count)] Ejecutando DISM /Delete-Image para Indice $($entry.Index) ('$($entry.Name)') en '$targetWimPath'."

            $deleteResult = Invoke-AIOConsoleSystemTool -Tool dism.exe -Arguments @(
                '/Delete-Image',
                "/ImageFile:$targetWimPath",
                "/Index:$($entry.Index)"
            )

            if ($deleteResult.ExitCode -ne 0) {
                $failedEntry = $entry
                $failedCode = $deleteResult.ExitCode
                Write-Log -LogLevel ERROR -Message "IndexManager: Fallo eliminacion del Indice $($entry.Index) en DISM. Codigo: $failedCode ($deletedCount/$($deleteOrder.Count) eliminados)."
                break
            }
            $deletedCount++
        }
        $sw.Stop()

        Write-Host ""
        $wimFileAfter = Get-Item -LiteralPath $targetWimPath -ErrorAction SilentlyContinue
        $sizeChangeText = if ($wimFileAfter) {
            "$sizeBeforeText -> $(Format-AIOEditIndexBytes -Bytes $wimFileAfter.Length)"
        } else {
            $sizeBeforeText
        }

        if ($null -eq $failedCode) {
            $okMsg = if ($deletedCount -eq 1) { Get-AIOString 'editindex.delete_ok' } else { Get-AIOString 'editindex.delete_ok_multi' $deletedCount }
            Write-AIOEditIndexBanner -Title (Get-AIOString 'editindex.delete_done_title') -BorderColor Green -TitleColor Green
            Write-Host ""
            Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_status') -Value $okMsg -ValueColor Green
            Write-AIOEditIndexList -Label $delFieldLabel -Entries $selectedAscending -ItemColor Yellow
            Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_remaining_indexes') -Value ([string]$remainingCount) -ValueColor Cyan
            Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_size_change') -Value $sizeChangeText -ValueColor White
            Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_elapsed') -Value $sw.Elapsed.ToString('hh\:mm\:ss') -ValueColor Gray
            Write-Host ""
            Write-Log -LogLevel INFO -Message "IndexManager: Eliminacion completada ($deletedCount indices purgados, $sizeChangeText, $($sw.Elapsed.ToString('hh\:mm\:ss')))."
        } else {
            $errMsg = if ($deleteOrder.Count -eq 1) {
                Get-AIOString 'editindex.delete_error' $failedCode
            } else {
                Get-AIOString 'editindex.delete_partial_error' $failedEntry.Index $failedCode $deletedCount $deleteOrder.Count
            }
            Write-AIOEditIndexBanner -Title (Get-AIOString 'editindex.delete_fail_title') -BorderColor Red -TitleColor Red
            Write-Host ""
            Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_status') -Value $errMsg -ValueColor Red
            Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_remaining_indexes') -Value ([string]($entries.Count - $deletedCount)) -ValueColor Yellow
            Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_size_change') -Value $sizeChangeText -ValueColor White
            Write-AIOEditIndexField -Label (Get-AIOString 'editindex.lbl_elapsed') -Value $sw.Elapsed.ToString('hh\:mm\:ss') -ValueColor Gray
            Write-Host ""
        }
        Pause
    } else {
        Write-Log -LogLevel INFO -Message "IndexManager: El usuario cancelo la eliminacion en la confirmacion de seguridad."
        Write-Warning (Get-AIOString 'common.operation_cancelled')
        Pause
    }
}
