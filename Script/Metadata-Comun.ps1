# =================================================================
#  Metadata-Comun
#
#  CONTENIDO   : Get-AIOWimImageProfile, Get-AIOWimEditionChoices,
#                Get-AIOWimMetadataTemplate, Assert-AIOWimMetadata y
#                Show-AIOWimMetadataDraftEditor (logica de metadatos
#                compartida por Modulo-Metadata y Modulo-IntegrarIndices)
#  DEPENDENCIAS DEL NUCLEO: ninguna (no usa variables $Script: ni Write-Log)
#  DEPENDENCIAS EXTERNAS:
#    - Catalogo de ediciones (Catalogos\Ediciones.ps1, Modulo-Ediciones.ps1 o
#      Ediciones.ps1, junto a este archivo): provee Get-WindowsEditionMetadata
#      y solo se carga al aplicar una plantilla; sin el, los metadatos se
#      pueden introducir manualmente
#  CARGA       : . (Join-Path $PSScriptRoot 'Metadata-Comun.ps1')
#                (desde Modulo-Metadata.ps1 y Modulo-IntegrarIndices.ps1)
#
#  NOTA: No lleva el prefijo Modulo-, por lo que el nucleo no lo carga por su
#  cuenta; lo cargan los modulos que lo usan. Al cargarse solo declara
#  funciones: no abre ventanas ni modifica imagenes. El editor de borrador
#  solo devuelve datos al aceptar; cancelar nunca modifica la imagen.
#
#  NO modificar las firmas de funcion; los modulos las invocan por nombre.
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

function Get-AIOWimImageProfile {
    param([object]$Image)
    # Usar identidad original cuando se edita un plan: cambiar EDITIONID no
    # convierte Windows ni debe cambiar las advertencias de compatibilidad.
    $edition = if ($Image.PSObject.Properties['OriginalEdition']) { [string]$Image.OriginalEdition } else { [string]$Image.Edition }
    $name = if ($Image.PSObject.Properties['OriginalName']) { [string]$Image.OriginalName } else { [string]$Image.Name }
    $build = 0
    $hasBuild = [int]::TryParse([string]$Image.Build, [ref]$build) -and $build -gt 0
    $family = 'Unknown'
    if ($Image.InstallationType -match '^(WindowsPE|WinPE)' -or
        $edition -match '^(WindowsPE|WinPE)' -or $Image.Flags -match '^(WindowsPE|WinPE)') {
        $family = 'WinPE'
    } elseif ($Image.ProductType -match '^(ServerNT|LanmanNT)$' -or
        $Image.InstallationType -match '^Server' -or
        $edition -match '^Server(?!Rdsh$)' -or $Image.Flags -match '^Server(?!Rdsh$)') {
        $family = 'Server'
    } elseif ($hasBuild -and $build -lt 10240) {
        $family = 'Legacy'
    } else {
        $client = $Image.InstallationType -eq 'Client' -or $Image.ProductType -eq 'WinNT' -or
            $edition -match '^(Core|Professional|Enterprise|Education|IoTEnterprise|Cloud|PPIPro|WNC|ServerRdsh)'
        if ($hasBuild -and ($client -or $name -match '\bWindows\s*(10|11)\b')) {
            $family = if ($build -ge 22000) { 'Windows11' } else { 'Windows10' }
        } elseif (-not $hasBuild -and $name -match '\bWindows\s*(10|11)\b') {
            $family = 'Windows' + $Matches[1]
        }
    }
    [pscustomobject]@{
        Family = $family
        IsWindows11 = ($family -eq 'Windows11')
        IsLTSC = ($edition -match '^(EnterpriseS|EnterpriseSN|IoTEnterpriseS|IoTEnterpriseSK)(Eval)?$')
    }
}

function Get-AIOWimEditionChoices {
    param([object]$Image)
    $profile = Get-AIOWimImageProfile $Image
    if ($profile.Family -eq 'Server') {
        return @('ServerStandard', 'ServerStandardCore', 'ServerDatacenter', 'ServerDatacenterCore', 'ServerAzureCor')
    }
    if ($profile.Family -notin @('Windows10', 'Windows11')) { return }
    if ($profile.IsLTSC) {
        @('EnterpriseS', 'EnterpriseSN', 'IoTEnterpriseS')
        if ($profile.IsWindows11) { 'IoTEnterpriseSK' }
        return
    }
    @('Core', 'CoreN', 'CoreK', 'CoreSingleLanguage', 'CoreCountrySpecific',
      'Professional', 'ProfessionalN', 'ProfessionalEducation', 'ProfessionalEducationN',
      'ProfessionalWorkstation', 'ProfessionalWorkstationN', 'ProfessionalCountrySpecific', 'ProfessionalSingleLanguage',
      'Education', 'EducationN', 'Enterprise', 'EnterpriseN', 'EnterpriseG', 'EnterpriseGN', 'ServerRdsh', 'IoTEnterprise', 'PPIPro')
    if ($profile.IsWindows11) { @('IoTEnterpriseK', 'CloudEdition', 'CloudEditionN') }
    else { @('Cloud', 'CloudN') }
}

function Get-AIOWimMetadataTemplate {
    param([object]$Image, [string]$EditionId)
    if (@(Get-AIOWimEditionChoices $Image) -inotcontains $EditionId) {
        throw (Get-AIOString 'errors.e346')
    }
    $catalogPath = $null
    foreach ($relativePath in @('Catalogos\Ediciones.ps1', 'Modulo-Ediciones.ps1', 'Ediciones.ps1')) {
        $candidate = Join-Path $PSScriptRoot $relativePath
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { $catalogPath = $candidate; break }
    }
    if (-not $catalogPath) { throw (Get-AIOString 'errors.e256') }
    . $catalogPath
    $meta = Get-WindowsEditionMetadata -QueryString $EditionId
    $profile = Get-AIOWimImageProfile $Image
    $name = [string]$meta.Name
    if ($profile.Family -ne 'Server') {
        $prefix = if ($profile.IsWindows11) { 'Windows 11 ' } else { 'Windows 10 ' }
        # Cloud y CloudEdition ya incluyen 10/11: evitar "Windows 11 11 SE".
        $name = $name -replace '^Windows(?:\s+(?:10|11))?\s+', $prefix
    }
    [pscustomobject]@{
        Name = $name; Description = [string]$meta.Description
        DisplayName = $name; DisplayDescription = [string]$meta.Description
        Edition = $EditionId
    }
}

function Assert-AIOWimMetadata {
    param([object]$Metadata)
    if ([string]::IsNullOrWhiteSpace([string]$Metadata.Name) -or $Metadata.Name -match '[\x00-\x1F]') {
        throw (Get-AIOString 'errors.e171')
    }
    foreach ($field in @('Name', 'Description', 'DisplayName', 'DisplayDescription', 'Edition')) {
        try { [void][Xml.XmlConvert]::VerifyXmlChars([string]$Metadata.$field) }
        catch { throw (Get-AIOString 'errors.e105' -FormatArgs @($field)) }
    }
}

function Show-AIOWimMetadataDraftEditor {
    param([object]$Image, [object]$Owner)
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    # Solo devuelve un borrador al aceptar. Cancelar nunca modifica $Image.
    $dialog = New-Object Windows.Forms.Form
    $dialog.Text = Get-AIOString 'metacommon.dialog_title'
    $dialog.Size = New-Object Drawing.Size(800, 530)
    $dialog.MinimumSize = New-Object Drawing.Size(660, 480)
    $dialog.StartPosition = 'CenterParent'
    $dialogFont = New-Object Drawing.Font('Segoe UI', 9)
    $dialog.Font = $dialogFont
    $dialog.AutoScaleMode = 'Dpi'
    $dialog.BackColor = [Drawing.Color]::FromArgb(30, 30, 30)
    $dialog.ForeColor = [Drawing.Color]::White
    $layout = New-Object Windows.Forms.TableLayoutPanel
    $layout.Dock = 'Fill'; $layout.Padding = New-Object Windows.Forms.Padding(14)
    $layout.ColumnCount = 1; $layout.RowCount = 4
    foreach ($height in @(66, 38, -1, 46)) {
        if ($height -eq -1) { [void]$layout.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100))) }
        else { [void]$layout.RowStyles.Add((New-Object Windows.Forms.RowStyle('Absolute', $height))) }
    }
    $dialog.Controls.Add($layout)
    $help = New-Object Windows.Forms.Label
    $help.Dock = 'Fill'
    $help.Text = Get-AIOString 'metacommon.help_text' $Image.Architecture $Image.Build
    $layout.Controls.Add($help, 0, 0)
    $templates = New-Object Windows.Forms.ComboBox
    $templates.Dock = 'Fill'; $templates.DropDownStyle = 'DropDownList'
    $templates.BackColor = [Drawing.Color]::FromArgb(50, 50, 50); $templates.ForeColor = [Drawing.Color]::Yellow
    [void]$templates.Items.Add((Get-AIOString 'metacommon.tpl_placeholder'))
    $choices = @(Get-AIOWimEditionChoices $Image)
    foreach ($choice in $choices) { [void]$templates.Items.Add($choice) }
    $templates.SelectedIndex = 0; $templates.Enabled = $choices.Count -gt 0
    $layout.Controls.Add($templates, 0, 1)
    $grid = New-Object Windows.Forms.DataGridView
    $grid.Dock = 'Fill'; $grid.RowHeadersVisible = $false
    $grid.AllowUserToAddRows = $false; $grid.AllowUserToDeleteRows = $false
    $grid.AutoSizeColumnsMode = 'Fill'; $grid.AutoSizeRowsMode = 'AllCells'
    $grid.DefaultCellStyle.WrapMode = 'True'
    $grid.BackgroundColor = [Drawing.Color]::FromArgb(40, 40, 40)
    $grid.DefaultCellStyle.BackColor = [Drawing.Color]::FromArgb(40, 40, 40)
    $grid.DefaultCellStyle.ForeColor = [Drawing.Color]::White
    $grid.EnableHeadersVisualStyles = $false
    $grid.ColumnHeadersDefaultCellStyle.BackColor = [Drawing.Color]::FromArgb(50, 50, 50)
    $grid.ColumnHeadersDefaultCellStyle.ForeColor = [Drawing.Color]::Silver
    [void]$grid.Columns.Add('Property', (Get-AIOString 'metadata.col_prop')); [void]$grid.Columns.Add('Value', (Get-AIOString 'metadata.col_val'))
    $grid.Columns[0].ReadOnly = $true; $grid.Columns[0].FillWeight = 35
    foreach ($column in $grid.Columns) { $column.SortMode = 'NotSortable' }
    $fields = @('Name', 'Description', 'DisplayName', 'DisplayDescription', 'Edition')
    $labels = @((Get-AIOString 'metadata.prop_name'), (Get-AIOString 'metadata.prop_desc'), (Get-AIOString 'metadata.prop_display_name'), (Get-AIOString 'metadata.prop_display_desc'), (Get-AIOString 'metadata.prop_edition_id'))
    for ($i = 0; $i -lt $fields.Count; $i++) { [void]$grid.Rows.Add($labels[$i], [string]$Image.($fields[$i])) }
    $layout.Controls.Add($grid, 0, 2)
    $buttons = New-Object Windows.Forms.FlowLayoutPanel
    $buttons.Dock = 'Fill'; $buttons.FlowDirection = 'RightToLeft'
    $cancel = New-Object Windows.Forms.Button
    $cancel.Text = Get-AIOString 'tweaks.btn_cancel'; $cancel.Size = New-Object Drawing.Size(115, 32)
    $cancel.DialogResult = 'Cancel'
    $apply = New-Object Windows.Forms.Button
    $apply.Text = Get-AIOString 'metacommon.btn_apply_plan'; $apply.Size = New-Object Drawing.Size(140, 32)
    foreach ($button in @($cancel, $apply)) {
        $button.FlatStyle = 'Flat'; $button.UseVisualStyleBackColor = $false
        $button.BackColor = [Drawing.Color]::FromArgb(60, 60, 60)
        $button.ForeColor = [Drawing.Color]::White
        $button.FlatAppearance.BorderColor = [Drawing.Color]::FromArgb(85, 85, 85)
    }
    $apply.BackColor = [Drawing.Color]::SeaGreen
    $buttons.Controls.AddRange(@($cancel, $apply))
    $layout.Controls.Add($buttons, 0, 3)
    $dialog.CancelButton = $cancel
    $templates.Add_SelectedIndexChanged({
        if ($templates.SelectedIndex -le 0) { return }
        try {
            [void]$grid.EndEdit()
            $meta = Get-AIOWimMetadataTemplate $Image ([string]$templates.SelectedItem)
            for ($i = 0; $i -lt $fields.Count; $i++) { $grid.Rows[$i].Cells[1].Value = $meta.($fields[$i]) }
        } catch { [void][Windows.Forms.MessageBox]::Show($dialog, $_.Exception.Message, (Get-AIOString 'metadata.msg_title'), 'OK', 'Warning') }
    })
    $apply.Add_Click({
        try {
            [void]$grid.EndEdit()
            $values = [ordered]@{}
            for ($i = 0; $i -lt $fields.Count; $i++) { $values[$fields[$i]] = [string]$grid.Rows[$i].Cells[1].Value }
            $draft = [pscustomobject]$values
            Assert-AIOWimMetadata $draft
            $dialog.Tag = $draft
            $dialog.DialogResult = 'OK'
        } catch { [void][Windows.Forms.MessageBox]::Show($dialog, $_.Exception.Message, (Get-AIOString 'metadata.msg_title'), 'OK', 'Warning') }
    })
    try {
        if ($dialog.ShowDialog($Owner) -eq 'OK') { return $dialog.Tag }
    } finally {
        $dialog.Dispose()
        if ($null -ne $dialogFont) { $dialogFont.Dispose() }
    }
}

function ConvertTo-AIOMetadataNativeArg {
    param([AllowEmptyString()][string]$Value = '')
    if ($Value.Length -eq 0) { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $backslashes = 0
    foreach ($ch in $Value.ToCharArray()) {
        if ($ch -eq '\') {
            $backslashes++
        } elseif ($ch -eq '"') {
            if ($backslashes -gt 0) { [void]$sb.Append(('\' * ($backslashes * 2))) }
            [void]$sb.Append('\"')
            $backslashes = 0
        } else {
            if ($backslashes -gt 0) { [void]$sb.Append(('\' * $backslashes)) }
            [void]$sb.Append($ch)
            $backslashes = 0
        }
    }
    if ($backslashes -gt 0) { [void]$sb.Append(('\' * ($backslashes * 2))) }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Invoke-AIOWimApplyMetadataTemplates {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$WimPath,
        [Parameter(Mandatory = $true)][string]$WimlibPath,
        [string]$TempDir = ''
    )

    $appliedIndexes = New-Object 'System.Collections.Generic.List[int]'
    $skippedIndexes = New-Object 'System.Collections.Generic.List[int]'
    $errors = New-Object 'System.Collections.Generic.List[string]'

    if (-not (Test-Path -LiteralPath $WimPath -PathType Leaf)) {
        [void]$errors.Add("Image file not found: $WimPath")
        return [pscustomobject]@{
            Success        = $false
            AppliedCount   = 0
            SkippedCount   = 0
            AppliedIndexes = [int[]]@()
            SkippedIndexes = [int[]]@()
            Errors         = [string[]]$errors.ToArray()
        }
    }

    if (-not (Test-Path -LiteralPath $WimlibPath -PathType Leaf)) {
        [void]$errors.Add("wimlib executable not found: $WimlibPath")
        return [pscustomobject]@{
            Success        = $false
            AppliedCount   = 0
            SkippedCount   = 0
            AppliedIndexes = [int[]]@()
            SkippedIndexes = [int[]]@()
            Errors         = [string[]]$errors.ToArray()
        }
    }

    $workTemp = if (-not [string]::IsNullOrWhiteSpace($TempDir)) { $TempDir } else { [System.IO.Path]::GetTempPath() }
    if (-not (Test-Path -LiteralPath $workTemp -PathType Container)) {
        New-Item -Path $workTemp -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }
    $tmpXml = Join-Path -Path $workTemp -ChildPath ('_aio_meta_' + [Guid]::NewGuid().ToString('N').Substring(0, 8) + '.xml')

    $runWimlib = {
        param([string]$Arguments)
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $WimlibPath
        $psi.Arguments = $Arguments
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
        $proc = New-Object System.Diagnostics.Process
        $proc.StartInfo = $psi
        try {
            if (-not $proc.Start()) {
                throw 'Failed to start wimlib-imagex process.'
            }
            $outTask = $proc.StandardOutput.ReadToEndAsync()
            $errTask = $proc.StandardError.ReadToEndAsync()
            $proc.WaitForExit()
            $stdOut = $outTask.GetAwaiter().GetResult()
            $stdErr = $errTask.GetAwaiter().GetResult()
            return [pscustomobject]@{
                ExitCode = $proc.ExitCode
                StdOut   = [string]$stdOut
                StdErr   = [string]$stdErr
            }
        } finally {
            $proc.Dispose()
        }
    }

    try {
        $extractArgs = ('info {0} --extract-xml {1}' -f (ConvertTo-AIOMetadataNativeArg $WimPath), (ConvertTo-AIOMetadataNativeArg $tmpXml))
        $extractRes = & $runWimlib $extractArgs
        if ($extractRes.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $tmpXml -PathType Leaf)) {
            $detail = (($extractRes.StdErr + ' ' + $extractRes.StdOut) -replace '\s+', ' ').Trim()
            if ($detail.Length -gt 240) { $detail = $detail.Substring(0, 240) }
            [void]$errors.Add("wimlib info --extract-xml failed (exit $($extractRes.ExitCode)): $detail")
            return [pscustomobject]@{
                Success        = $false
                AppliedCount   = 0
                SkippedCount   = 0
                AppliedIndexes = [int[]]@()
                SkippedIndexes = [int[]]@()
                Errors         = [string[]]$errors.ToArray()
            }
        }

        $xmlBytes = [System.IO.File]::ReadAllBytes($tmpXml)
        if ($xmlBytes.Length -ge 2 -and $xmlBytes[0] -eq 0xFF -and $xmlBytes[1] -eq 0xFE) {
            $xmlText = [System.Text.Encoding]::Unicode.GetString($xmlBytes, 2, $xmlBytes.Length - 2)
        } elseif ($xmlBytes.Length -ge 2 -and $xmlBytes[0] -eq 0xFE -and $xmlBytes[1] -eq 0xFF) {
            $xmlText = [System.Text.Encoding]::BigEndianUnicode.GetString($xmlBytes, 2, $xmlBytes.Length - 2)
        } elseif ($xmlBytes.Length -ge 3 -and $xmlBytes[0] -eq 0xEF -and $xmlBytes[1] -eq 0xBB -and $xmlBytes[2] -eq 0xBF) {
            $xmlText = [System.Text.Encoding]::UTF8.GetString($xmlBytes, 3, $xmlBytes.Length - 3)
        } else {
            $xmlText = [System.Text.Encoding]::UTF8.GetString($xmlBytes)
        }
        $xmlText = $xmlText.TrimStart([char]0xFEFF)
        [xml]$xmlDoc = $xmlText

        $imageNodes = @($xmlDoc.WIM.IMAGE)
        foreach ($node in $imageNodes) {
            if ($null -eq $node) { continue }
            $idx = 0
            if (-not [int]::TryParse([string]$node.INDEX, [ref]$idx) -or $idx -le 0) { continue }

            $winNode = $node.WINDOWS
            $editionId = if ($null -ne $winNode) { ([string]$winNode.EDITIONID).Trim() } else { '' }
            $build = if ($null -ne $winNode -and $null -ne $winNode.VERSION) { ([string]$winNode.VERSION.BUILD).Trim() } else { '' }
            $installType = if ($null -ne $winNode) { ([string]$winNode.INSTALLATIONTYPE).Trim() } else { '' }
            $productType = if ($null -ne $winNode) { ([string]$winNode.PRODUCTTYPE).Trim() } else { '' }
            $flags = ([string]$node.FLAGS).Trim()
            $origName = ([string]$node.NAME).Trim()

            if ([string]::IsNullOrWhiteSpace($editionId)) {
                [void]$skippedIndexes.Add($idx)
                continue
            }

            $imgObj = [pscustomobject]@{
                Index            = $idx
                Edition          = $editionId
                Build            = $build
                InstallationType = $installType
                ProductType      = $productType
                Flags            = $flags
                Name             = $origName
                OriginalEdition  = $editionId
                OriginalName     = $origName
            }

            $profile = Get-AIOWimImageProfile -Image $imgObj
            if ($profile.Family -in @('WinPE', 'Legacy', 'Unknown')) {
                [void]$skippedIndexes.Add($idx)
                continue
            }

            $choices = @(Get-AIOWimEditionChoices -Image $imgObj)
            if ($choices -inotcontains $editionId) {
                [void]$skippedIndexes.Add($idx)
                continue
            }

            try {
                $meta = Get-AIOWimMetadataTemplate -Image $imgObj -EditionId $editionId
                Assert-AIOWimMetadata -Metadata $meta

                $setArgs = ('info {0} {1} {2} {3} --image-property {4} --image-property {5}' -f
                    (ConvertTo-AIOMetadataNativeArg $WimPath),
                    $idx,
                    (ConvertTo-AIOMetadataNativeArg ([string]$meta.Name)),
                    (ConvertTo-AIOMetadataNativeArg ([string]$meta.Description)),
                    (ConvertTo-AIOMetadataNativeArg ('DISPLAYNAME=' + [string]$meta.DisplayName)),
                    (ConvertTo-AIOMetadataNativeArg ('DISPLAYDESCRIPTION=' + [string]$meta.DisplayDescription)))

                $setRes = & $runWimlib $setArgs
                if ($setRes.ExitCode -ne 0) {
                    $detail = (($setRes.StdErr + ' ' + $setRes.StdOut) -replace '\s+', ' ').Trim()
                    if ($detail.Length -gt 240) { $detail = $detail.Substring(0, 240) }
                    [void]$errors.Add("Index $idx ($editionId): wimlib info failed (exit $($setRes.ExitCode)): $detail")
                    continue
                }
                [void]$appliedIndexes.Add($idx)
            } catch {
                [void]$errors.Add("Index $idx ($editionId): $($_.Exception.Message)")
            }
        }
    } finally {
        if (Test-Path -LiteralPath $tmpXml -PathType Leaf) {
            Remove-Item -LiteralPath $tmpXml -Force -ErrorAction SilentlyContinue
        }
    }

    return [pscustomobject]@{
        Success        = ($errors.Count -eq 0)
        AppliedCount   = $appliedIndexes.Count
        SkippedCount   = $skippedIndexes.Count
        AppliedIndexes = [int[]]$appliedIndexes.ToArray()
        SkippedIndexes = [int[]]$skippedIndexes.ToArray()
        Errors         = [string[]]$errors.ToArray()
    }
}
