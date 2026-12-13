# =================================================================
#  Modulo-Unattend
#
#  CONTENIDO   : Show-Unattend-GUI
#  DEPENDENCIAS COMPARTIDAS: Set-AIOTabControlStyle (Modulo-UI.ps1)
#  DEPENDENCIAS DEL NUCLEO (heredadas via dot-source):
#    - Write-Log              : registro de eventos
#    - $Script:IMAGE_MOUNTED  : estado de montaje (0 = sin imagen)
#    - $Script:MOUNT_DIR      : ruta al punto de montaje activo
#  CARGA       : . "$PSScriptRoot\Modulo-Unattend.ps1"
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

function Test-AIOUnattendHasCopyProfile {
    <#
    .SYNOPSIS
        Comprueba si un documento unattend.xml ya incluye CopyProfile=true en specialize.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [System.Xml.XmlDocument]$XmlDocument
    )

    if ($null -eq $XmlDocument -or $null -eq $XmlDocument.DocumentElement) { return $false }
    $nsUri = if ($XmlDocument.DocumentElement.NamespaceURI) { $XmlDocument.DocumentElement.NamespaceURI } else { 'urn:schemas-microsoft-com:unattend' }
    $ns = New-Object System.Xml.XmlNamespaceManager($XmlDocument.NameTable)
    $ns.AddNamespace('u', $nsUri)
    $nodes = $XmlDocument.SelectNodes("/u:unattend/u:settings[@pass='specialize']/u:component[@name='Microsoft-Windows-Shell-Setup']/u:CopyProfile", $ns)
    if ($null -eq $nodes) { return $false }
    foreach ($n in $nodes) {
        if ($n.InnerText.Trim().Equals('true', [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}

function Set-AIOUnattendCopyProfile {
    <#
    .SYNOPSIS
        Agrega o elimina CopyProfile=true en specialize (Microsoft-Windows-Shell-Setup) preservando UTF-8.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$XmlContent,
        [Parameter(Mandatory = $true)]
        [bool]$Enable,
        [string]$DefaultArchitecture = 'amd64'
    )

    $xmlSettings = New-Object System.Xml.XmlReaderSettings
    $xmlSettings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $xmlSettings.XmlResolver   = $null
    $sr = New-Object System.IO.StringReader($XmlContent)
    $xr = $null
    $doc = New-Object System.Xml.XmlDocument
    $doc.XmlResolver = $null
    try {
        $xr = [System.Xml.XmlReader]::Create($sr, $xmlSettings)
        $doc.Load($xr)
    } finally {
        if ($null -ne $xr) { $xr.Dispose() }
        if ($null -ne $sr) { $sr.Dispose() }
    }

    if ($null -eq $doc.DocumentElement -or $doc.DocumentElement.LocalName -ne 'unattend') {
        $errMsg = if (Get-Command -Name 'Get-AIOString' -ErrorAction SilentlyContinue) { Get-AIOString 'errors.e530' } else { 'Invalid unattend XML.' }
        throw $errMsg
    }

    $nsUri = if ($doc.DocumentElement.NamespaceURI) { $doc.DocumentElement.NamespaceURI } else { 'urn:schemas-microsoft-com:unattend' }
    $ns = New-Object System.Xml.XmlNamespaceManager($doc.NameTable)
    $ns.AddNamespace('u', $nsUri)

    $specNode = $doc.SelectSingleNode("/u:unattend/u:settings[@pass='specialize']", $ns)
    if ($Enable) {
        if ($null -eq $specNode) {
            $specNode = $doc.CreateElement('settings', $nsUri)
            $passAttr = $doc.CreateAttribute('pass')
            $passAttr.Value = 'specialize'
            [void]$specNode.Attributes.Append($passAttr)
            $oobeNode = $doc.SelectSingleNode("/u:unattend/u:settings[@pass='oobeSystem']", $ns)
            if ($null -ne $oobeNode) {
                [void]$doc.DocumentElement.InsertBefore($specNode, $oobeNode)
            } else {
                [void]$doc.DocumentElement.AppendChild($specNode)
            }
        }

        $shellNodes = $specNode.SelectNodes("u:component[@name='Microsoft-Windows-Shell-Setup']", $ns)
        if ($null -eq $shellNodes -or $shellNodes.Count -eq 0) {
            $archList = @()
            $existingComps = $doc.SelectNodes("//u:component[@processorArchitecture]", $ns)
            if ($null -ne $existingComps) {
                $archList = @($existingComps | ForEach-Object { $_.GetAttribute('processorArchitecture') } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
            }
            if ($archList.Count -eq 0) {
                $archList = @(if (-not [string]::IsNullOrWhiteSpace($DefaultArchitecture)) { $DefaultArchitecture } else { 'amd64' })
            }
            foreach ($arch in $archList) {
                $compEl = $doc.CreateElement('component', $nsUri)
                foreach ($attrPair in @(
                    @('name', 'Microsoft-Windows-Shell-Setup'),
                    @('processorArchitecture', $arch),
                    @('publicKeyToken', '31bf3856ad364e35'),
                    @('language', 'neutral'),
                    @('versionScope', 'nonSxS')
                )) {
                    $at = $doc.CreateAttribute($attrPair[0])
                    $at.Value = $attrPair[1]
                    [void]$compEl.Attributes.Append($at)
                }
                [void]$specNode.AppendChild($compEl)
            }
            $shellNodes = $specNode.SelectNodes("u:component[@name='Microsoft-Windows-Shell-Setup']", $ns)
        }

        foreach ($shellNode in $shellNodes) {
            $existingCp = $shellNode.SelectSingleNode("u:CopyProfile", $ns)
            if ($null -ne $existingCp) {
                $existingCp.InnerText = 'true'
            } else {
                $cpEl = $doc.CreateElement('CopyProfile', $nsUri)
                $cpEl.InnerText = 'true'
                $compNameNode = $shellNode.SelectSingleNode("u:ComputerName", $ns)
                if ($null -ne $compNameNode) {
                    [void]$shellNode.InsertAfter($cpEl, $compNameNode)
                } else {
                    [void]$shellNode.PrependChild($cpEl)
                }
            }
        }
    } else {
        if ($null -ne $specNode) {
            $cpNodes = $specNode.SelectNodes("u:component[@name='Microsoft-Windows-Shell-Setup']/u:CopyProfile", $ns)
            if ($null -ne $cpNodes) {
                foreach ($n in @($cpNodes)) {
                    [void]$n.ParentNode.RemoveChild($n)
                }
            }
        }
    }

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $ms = New-Object System.IO.MemoryStream
    $ws = New-Object System.Xml.XmlWriterSettings
    $ws.Encoding = $utf8NoBom
    $ws.Indent = $true
    $ws.IndentChars = '    '
    $ws.NewLineChars = "`r`n"
    $ws.OmitXmlDeclaration = $false
    $xw = $null
    try {
        $xw = [System.Xml.XmlWriter]::Create($ms, $ws)
        $doc.Save($xw)
        $xw.Flush()
    } finally {
        if ($null -ne $xw) { $xw.Dispose() }
    }
    $result = $utf8NoBom.GetString($ms.ToArray())
    $ms.Dispose()
    return $result
}

function Show-Unattend-GUI {
    param()

    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing

    # ------------------------------------------------------------------
    # 1. Validacion de imagen montada
    # ------------------------------------------------------------------
    if ($Script:IMAGE_MOUNTED -eq 0) {
        [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOString 'drivers.mount_first'), (Get-AIOString 'unattend.mount_error_title'), 'OK', 'Error')
        return
    }

    # ------------------------------------------------------------------
    # 2. Deteccion de arquitectura de la imagen montada
    # ------------------------------------------------------------------
    $detectedArch = "amd64" # Valor por defecto
    try {
        $sysDir = Join-Path $Script:MOUNT_DIR "Windows"
        
        # Detección infalible por estructura de carpetas nativa
        if (Test-Path -LiteralPath (Join-Path $sysDir "SysArm32")) {
            $detectedArch = "arm64"
        } elseif (Test-Path -LiteralPath (Join-Path $sysDir "SysWOW64")) {
            $detectedArch = "amd64"
        } elseif (Test-Path -LiteralPath (Join-Path $sysDir "System32")) {
            $detectedArch = "x86"
        }
        Write-Log -LogLevel INFO -Message "Unattend-GUI: Arquitectura detectada para XML -> $detectedArch"
    } catch {
        Write-Log -LogLevel WARN -Message "Unattend-GUI: Excepcion al detectar arquitectura. Usando amd64 por defecto."
    }

    # ------------------------------------------------------------------
    # 3. Construccion del formulario
    # ------------------------------------------------------------------
    $script:UnattendCompletedClose = $false
    $form                 = New-Object System.Windows.Forms.Form
    $form.Text            = Get-AIOString 'unattend.form_title' $detectedArch
    $form.Size            = New-Object System.Drawing.Size(980, 650)
    $form.StartPosition   = "CenterScreen"
    $form.BackColor       = [System.Drawing.Color]::FromArgb(30, 30, 30)
    $form.ForeColor       = [System.Drawing.Color]::White
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox     = $false

    $tabControl          = New-Object System.Windows.Forms.TabControl
    $tabControl.Location = "10, 10"
    $tabControl.Size     = "940, 580"
    Set-AIOTabControlStyle -TabControl $tabControl
    $form.Controls.Add($tabControl)

    # ==================================================================
    # PESTANA 1: GENERADOR AVANZADO
    # ==================================================================
    $tabBasic           = New-Object System.Windows.Forms.TabPage
    $tabBasic.Text      = Get-AIOString 'unattend.tab_basic'
    $tabBasic.BackColor = [System.Drawing.Color]::FromArgb(45, 45, 48)
    $tabControl.TabPages.Add($tabBasic)

    # ── Grupo: Usuario Admin Local y Nombre de Equipo ─────────────────
    $grpUser           = New-Object System.Windows.Forms.GroupBox
    $grpUser.Text      = Get-AIOString 'unattend.grp_user'
    $grpUser.Location  = "20, 15"
    $grpUser.Size      = "440, 200"
    $grpUser.ForeColor = [System.Drawing.Color]::White
    $tabBasic.Controls.Add($grpUser)

    $chkInteractiveUser           = New-Object System.Windows.Forms.CheckBox
    $chkInteractiveUser.Text      = Get-AIOString 'unattend.chk_interactive_user'
    $chkInteractiveUser.Location  = "20, 25"
    $chkInteractiveUser.AutoSize  = $true
    $chkInteractiveUser.Checked   = $true
    $chkInteractiveUser.ForeColor = [System.Drawing.Color]::Yellow
    $grpUser.Controls.Add($chkInteractiveUser)

    $lblUser          = New-Object System.Windows.Forms.Label
    $lblUser.Text     = Get-AIOString 'unattend.lbl_user'
    $lblUser.Location = "20, 65"
    $lblUser.AutoSize = $true
    $grpUser.Controls.Add($lblUser)

    $txtUser          = New-Object System.Windows.Forms.TextBox
    $txtUser.Location = "75, 63"
    $txtUser.Text     = "Admin"
    $txtUser.Enabled  = $false
    $grpUser.Controls.Add($txtUser)

    $lblPass          = New-Object System.Windows.Forms.Label
    $lblPass.Text     = Get-AIOString 'unattend.lbl_pass'
    $lblPass.Location = "220, 65"
    $lblPass.AutoSize = $true
    $grpUser.Controls.Add($lblPass)

    $txtPass              = New-Object System.Windows.Forms.TextBox
    $txtPass.Location     = "265, 63"
    $txtPass.Text         = ""
    $txtPass.PasswordChar = "*"
    $txtPass.Enabled      = $false
    $grpUser.Controls.Add($txtPass)

    $lblPCName           = New-Object System.Windows.Forms.Label
    $lblPCName.Text      = Get-AIOString 'unattend.lbl_pcname'
    $lblPCName.Location  = "20, 105"
    $lblPCName.AutoSize  = $true
    $lblPCName.ForeColor = [System.Drawing.Color]::LightGreen
    $grpUser.Controls.Add($lblPCName)

    $txtPCName           = New-Object System.Windows.Forms.TextBox
    $txtPCName.Location  = "95, 102"
    $txtPCName.Size      = "160, 23"
    $txtPCName.Text      = ""
    $txtPCName.BackColor = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $txtPCName.ForeColor = [System.Drawing.Color]::White
    $grpUser.Controls.Add($txtPCName)

    $lblPCNameHint           = New-Object System.Windows.Forms.Label
    $lblPCNameHint.Text      = Get-AIOString 'unattend.lbl_pcname_hint'
    $lblPCNameHint.Location  = "265, 105"
    $lblPCNameHint.AutoSize  = $true
    $lblPCNameHint.ForeColor = [System.Drawing.Color]::DarkGray
    $grpUser.Controls.Add($lblPCNameHint)

	$chkPassExpire          = New-Object System.Windows.Forms.CheckBox
    $chkPassExpire.Text     = Get-AIOString 'unattend.chk_pass_expire'
    $chkPassExpire.Location = "20, 135"
    $chkPassExpire.AutoSize = $true
    $chkPassExpire.Checked  = $true
    $chkPassExpire.ForeColor = [System.Drawing.Color]::Cyan
    $chkPassExpire.Enabled  = -not $chkInteractiveUser.Checked
    $grpUser.Controls.Add($chkPassExpire)

    $chkCopyProfile           = New-Object System.Windows.Forms.CheckBox
    $chkCopyProfile.Text      = Get-AIOString 'unattend.chk_copy_profile'
    $chkCopyProfile.Location  = "20, 165"
    $chkCopyProfile.AutoSize  = $true
    $chkCopyProfile.Checked   = $false
    $chkCopyProfile.ForeColor = [System.Drawing.Color]::LightGreen
    $grpUser.Controls.Add($chkCopyProfile)

    $chkInteractiveUser.Add_CheckedChanged({
        $enabled = -not $chkInteractiveUser.Checked
        $txtUser.Enabled = $enabled
        $txtPass.Enabled = $enabled
        $chkPassExpire.Enabled = $enabled
    })

    # ── Grupo: Preferencias de idioma y teclado ───────────────────────
    $grpLang           = New-Object System.Windows.Forms.GroupBox
    $grpLang.Text      = Get-AIOString 'unattend.grp_lang'
    $grpLang.Location  = "20, 225"
    $grpLang.Size      = "440, 275"
    $grpLang.ForeColor = [System.Drawing.Color]::PaleGoldenrod
    $tabBasic.Controls.Add($grpLang)

    $chkInteractiveLang           = New-Object System.Windows.Forms.CheckBox
    $chkInteractiveLang.Text      = Get-AIOString 'unattend.chk_interactive_lang'
    $chkInteractiveLang.Location  = "20, 25"
    $chkInteractiveLang.AutoSize  = $true
    $chkInteractiveLang.Checked   = $true
    $chkInteractiveLang.ForeColor = [System.Drawing.Color]::Yellow
    $grpLang.Controls.Add($chkInteractiveLang)

    $lblLangH1          = New-Object System.Windows.Forms.Label
    $lblLangH1.Text     = Get-AIOString 'unattend.lbl_lang_h1'
    $lblLangH1.Location = "20, 60"
    $lblLangH1.AutoSize = $true
    $lblLangH1.Font     = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
    $grpLang.Controls.Add($lblLangH1)

    $lblSetupLang          = New-Object System.Windows.Forms.Label
    $lblSetupLang.Text     = Get-AIOString 'unattend.lbl_setup_lang'
    $lblSetupLang.Location = "20, 85"
    $lblSetupLang.AutoSize = $true
    $grpLang.Controls.Add($lblSetupLang)

    $cmbSetupLang               = New-Object System.Windows.Forms.ComboBox
    $cmbSetupLang.Location      = "20, 105"
    $cmbSetupLang.Size          = "400, 23"
    $cmbSetupLang.DropDownStyle = "DropDownList"
    $cmbSetupLang.Items.AddRange(@(
        "en-US (English - United States)",
        "es-ES (Spanish - Spain)",
        "es-MX (Spanish - Mexico)"
    ))
    $cmbSetupLang.SelectedIndex = 0
    $cmbSetupLang.Enabled       = $false
    $grpLang.Controls.Add($cmbSetupLang)

    $lblLangH2          = New-Object System.Windows.Forms.Label
    $lblLangH2.Text     = Get-AIOString 'unattend.lbl_lang_h2'
    $lblLangH2.Location = "20, 140"
    $lblLangH2.AutoSize = $true
    $lblLangH2.Font     = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
    $grpLang.Controls.Add($lblLangH2)

    $lblSysLang          = New-Object System.Windows.Forms.Label
    $lblSysLang.Text     = Get-AIOString 'unattend.lbl_sys_lang'
    $lblSysLang.Location = "20, 165"
    $lblSysLang.AutoSize = $true
    $grpLang.Controls.Add($lblSysLang)

    $cmbSysLang               = New-Object System.Windows.Forms.ComboBox
    $cmbSysLang.Location      = "20, 185"
    $cmbSysLang.Size          = "400, 23"
    $cmbSysLang.DropDownStyle = "DropDownList"
    $cmbSysLang.Items.AddRange(@(
        "en-US (English - United States)",
        "es-ES (Spanish - Spain)",
        "es-MX (Spanish - Mexico)"
    ))
    $cmbSysLang.SelectedIndex = 0
    $cmbSysLang.Enabled       = $false
    $grpLang.Controls.Add($cmbSysLang)

    $lblKeyboard          = New-Object System.Windows.Forms.Label
    $lblKeyboard.Text     = Get-AIOString 'unattend.lbl_keyboard'
    $lblKeyboard.Location = "20, 220"
    $lblKeyboard.AutoSize = $true
    $grpLang.Controls.Add($lblKeyboard)

    $cmbKeyboard               = New-Object System.Windows.Forms.ComboBox
    $cmbKeyboard.Location      = "20, 240"
    $cmbKeyboard.Size          = "400, 23"
    $cmbKeyboard.DropDownStyle = "DropDownList"
    $cmbKeyboard.Items.AddRange(@(
        "0409:00000409 (US)",
        "0409:00020409 (United States-International)",
        "040A:0000040A (Spanish)",
        "080A:0000080A (Latin America)"
    ))
    $cmbKeyboard.SelectedIndex = 1
    $cmbKeyboard.Enabled       = $false
    $grpLang.Controls.Add($cmbKeyboard)

    $chkInteractiveLang.Add_CheckedChanged({
        $enabled = -not $chkInteractiveLang.Checked
        $cmbSetupLang.Enabled = $enabled
        $cmbSysLang.Enabled   = $enabled
        $cmbKeyboard.Enabled  = $enabled
    })

    # ── Grupo: Hacks y Bypass ─────────────────────────────────────────
    $grpHacks           = New-Object System.Windows.Forms.GroupBox
    $grpHacks.Text      = Get-AIOString 'unattend.grp_hacks'
    $grpHacks.Location  = "480, 15"
    $grpHacks.Size      = "440, 145"
    $grpHacks.ForeColor = [System.Drawing.Color]::Cyan
    $tabBasic.Controls.Add($grpHacks)

    $chkBypass          = New-Object System.Windows.Forms.CheckBox
    $chkBypass.Text     = Get-AIOString 'unattend.chk_bypass'
    $chkBypass.Location = "20, 25"
    $chkBypass.AutoSize = $true
    $chkBypass.Checked  = $false
    $grpHacks.Controls.Add($chkBypass)

    $chkNet          = New-Object System.Windows.Forms.CheckBox
    $chkNet.Text     = Get-AIOString 'unattend.chk_net'
    $chkNet.Location = "20, 55"
    $chkNet.AutoSize = $true
    $chkNet.Checked  = $true
    $grpHacks.Controls.Add($chkNet)

    $chkNRO           = New-Object System.Windows.Forms.CheckBox
    $chkNRO.Text      = Get-AIOString 'unattend.chk_nro'
    $chkNRO.Location  = "20, 85"
    $chkNRO.AutoSize  = $true
    $chkNRO.Checked   = $true
    $chkNRO.ForeColor = [System.Drawing.Color]::LightGreen
    $grpHacks.Controls.Add($chkNRO)

    $chkHideWifi           = New-Object System.Windows.Forms.CheckBox
    $chkHideWifi.Text      = Get-AIOString 'unattend.chk_hide_wifi'
    $chkHideWifi.Location  = "20, 115"
    $chkHideWifi.AutoSize  = $true
    $chkHideWifi.Checked   = $true
    $chkHideWifi.ForeColor = [System.Drawing.Color]::LightGreen
    $grpHacks.Controls.Add($chkHideWifi)

    # ── Grupo: Optimizacion, Visual y Privacidad ──────────────────────
    $grpTweaks           = New-Object System.Windows.Forms.GroupBox
    $grpTweaks.Text      = Get-AIOString 'unattend.grp_tweaks'
    $grpTweaks.Location  = "480, 170"
    $grpTweaks.Size      = "440, 330"
    $grpTweaks.ForeColor = [System.Drawing.Color]::Orange
    $tabBasic.Controls.Add($grpTweaks)

    $chkVisuals          = New-Object System.Windows.Forms.CheckBox
    $chkVisuals.Text     = Get-AIOString 'unattend.chk_visuals'
    $chkVisuals.Location = "20, 30"
    $chkVisuals.AutoSize = $true
    $chkVisuals.Checked  = $false
    $grpTweaks.Controls.Add($chkVisuals)

    $chkExt          = New-Object System.Windows.Forms.CheckBox
    $chkExt.Text     = Get-AIOString 'unattend.chk_ext'
    $chkExt.Location = "20, 60"
    $chkExt.AutoSize = $true
    $chkExt.Checked  = $true
    $grpTweaks.Controls.Add($chkExt)

    $chkBloat          = New-Object System.Windows.Forms.CheckBox
    $chkBloat.Text     = Get-AIOString 'unattend.chk_bloat'
    $chkBloat.Location = "20, 90"
    $chkBloat.AutoSize = $true
    $chkBloat.Checked  = $true
    $grpTweaks.Controls.Add($chkBloat)

    $chkHidePS          = New-Object System.Windows.Forms.CheckBox
    $chkHidePS.Text     = Get-AIOString 'unattend.chk_hide_ps'
    $chkHidePS.Location = "20, 120"
    $chkHidePS.AutoSize = $true
    $chkHidePS.Checked  = $true
    $grpTweaks.Controls.Add($chkHidePS)

    $chkBitlocker           = New-Object System.Windows.Forms.CheckBox
    $chkBitlocker.Text      = Get-AIOString 'unattend.chk_bitlocker'
    $chkBitlocker.Location  = "20, 150"
    $chkBitlocker.AutoSize  = $true
    $chkBitlocker.Checked   = $true
    $chkBitlocker.ForeColor = [System.Drawing.Color]::LightCoral
    $grpTweaks.Controls.Add($chkBitlocker)

    $chkTelemetry           = New-Object System.Windows.Forms.CheckBox
    $chkTelemetry.Text      = Get-AIOString 'unattend.chk_telemetry'
    $chkTelemetry.Location  = "20, 180"
    $chkTelemetry.AutoSize  = $true
    $chkTelemetry.Checked   = $true
    $chkTelemetry.ForeColor = [System.Drawing.Color]::LightCoral
    $grpTweaks.Controls.Add($chkTelemetry)

    $chkCortana           = New-Object System.Windows.Forms.CheckBox
    $chkCortana.Text      = Get-AIOString 'unattend.chk_cortana'
    $chkCortana.Location  = "20, 210"
    $chkCortana.AutoSize  = $true
    $chkCortana.Checked   = $true
    $chkCortana.ForeColor = [System.Drawing.Color]::LightCoral
    $grpTweaks.Controls.Add($chkCortana)

    $chkPowerPlan           = New-Object System.Windows.Forms.CheckBox
    $chkPowerPlan.Text      = Get-AIOString 'unattend.chk_powerplan'
    $chkPowerPlan.Location  = "20, 240"
    $chkPowerPlan.AutoSize  = $true
    $chkPowerPlan.Checked   = $true
    $chkPowerPlan.ForeColor = [System.Drawing.Color]::LightGreen
    $grpTweaks.Controls.Add($chkPowerPlan)

    $chkFastBoot          = New-Object System.Windows.Forms.CheckBox
    $chkFastBoot.Text     = Get-AIOString 'unattend.chk_fastboot'
    $chkFastBoot.Location = "20, 270"
    $chkFastBoot.AutoSize = $true
    $chkFastBoot.Checked  = $true
    $grpTweaks.Controls.Add($chkFastBoot)

    # NUEVO: Ajustes de la Barra de Tareas
    $chkTaskbar          = New-Object System.Windows.Forms.CheckBox
    $chkTaskbar.Text      = Get-AIOString 'unattend.chk_taskbar'
    $chkTaskbar.Location = "20, 300"
    $chkTaskbar.AutoSize = $true
    $chkTaskbar.Checked  = $true
    $chkTaskbar.ForeColor = [System.Drawing.Color]::Cyan
    $grpTweaks.Controls.Add($chkTaskbar)

    # Boton Generar
    $btnGen           = New-Object System.Windows.Forms.Button
    $btnGen.Text      = Get-AIOString 'unattend.btn_generate'
    $btnGen.Location  = "320, 505"
    $btnGen.Size      = "300, 45"
    $btnGen.BackColor = [System.Drawing.Color]::SeaGreen
    $btnGen.ForeColor = [System.Drawing.Color]::White
    $btnGen.FlatStyle = "Flat"
    $btnGen.Font      = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
    $tabBasic.Controls.Add($btnGen)

    # ==================================================================
    # PESTANA 2: IMPORTAR
    # ==================================================================
    $tabImport           = New-Object System.Windows.Forms.TabPage
    $tabImport.Text      = Get-AIOString 'unattend.tab_import'
    $tabImport.BackColor = [System.Drawing.Color]::FromArgb(45, 45, 48)
    $tabControl.TabPages.Add($tabImport)

    $grpImport           = New-Object System.Windows.Forms.GroupBox
    $grpImport.Text      = Get-AIOString 'unattend.grp_import'
    $grpImport.Size      = "700, 340"
    $grpImport.Location  = "115, 65"
    $grpImport.ForeColor = [System.Drawing.Color]::Cyan
    $tabImport.Controls.Add($grpImport)

    $lblImp           = New-Object System.Windows.Forms.Label
    $lblImp.Text      = Get-AIOString 'unattend.lbl_imp'
    $lblImp.Location  = "40, 45"
    $lblImp.AutoSize  = $true
    $lblImp.ForeColor = [System.Drawing.Color]::White
    $grpImport.Controls.Add($lblImp)

    $txtImpPath          = New-Object System.Windows.Forms.TextBox
    $txtImpPath.Location = "40, 75"
    $txtImpPath.Size     = "560, 23"
    $grpImport.Controls.Add($txtImpPath)

    $btnBrowse           = New-Object System.Windows.Forms.Button
    $btnBrowse.Text      = "..."
    $btnBrowse.Location  = "610, 73"
    $btnBrowse.Size      = "45, 25"
    $btnBrowse.BackColor = [System.Drawing.Color]::Gray
    $btnBrowse.ForeColor = [System.Drawing.Color]::White
    $btnBrowse.FlatStyle = "Flat"
    $grpImport.Controls.Add($btnBrowse)

    $lnkWeb           = New-Object System.Windows.Forms.LinkLabel
    $lnkWeb.Text      = Get-AIOString 'unattend.lnk_web'
    $lnkWeb.Location  = "40, 110"
    $lnkWeb.AutoSize  = $true
    $lnkWeb.LinkColor = [System.Drawing.Color]::Yellow
    $grpImport.Controls.Add($lnkWeb)

    $btnWiOS           = New-Object System.Windows.Forms.Button
    $btnWiOS.Text      = Get-AIOString 'unattend.btn_wios'
    $btnWiOS.Location  = "395, 103"
    $btnWiOS.Size      = "260, 32"
    $btnWiOS.BackColor = [System.Drawing.Color]::SteelBlue
    $btnWiOS.ForeColor = [System.Drawing.Color]::White
    $btnWiOS.FlatStyle = "Flat"
    $grpImport.Controls.Add($btnWiOS)

    $lblValid           = New-Object System.Windows.Forms.Label
    $lblValid.Text      = Get-AIOString 'unattend.lbl_valid_wait'
    $lblValid.Location  = "40, 152"
    $lblValid.AutoSize  = $true
    $lblValid.ForeColor = [System.Drawing.Color]::Silver
    $grpImport.Controls.Add($lblValid)

    $chkImpCopyProfile           = New-Object System.Windows.Forms.CheckBox
    $chkImpCopyProfile.Text      = Get-AIOString 'unattend.chk_copy_profile'
    $chkImpCopyProfile.Location  = "40, 184"
    $chkImpCopyProfile.AutoSize  = $true
    $chkImpCopyProfile.Checked   = $false
    $chkImpCopyProfile.Enabled   = $false
    $chkImpCopyProfile.ForeColor = [System.Drawing.Color]::LightGreen
    $grpImport.Controls.Add($chkImpCopyProfile)

    $btnInjectImp           = New-Object System.Windows.Forms.Button
    $btnInjectImp.Text      = Get-AIOString 'unattend.btn_inject_imp'
    $btnInjectImp.Location  = "200, 235"
    $btnInjectImp.Size      = "300, 45"
    $btnInjectImp.BackColor = [System.Drawing.Color]::Orange
    $btnInjectImp.ForeColor = [System.Drawing.Color]::Black
    $btnInjectImp.FlatStyle = "Flat"
    $btnInjectImp.Font      = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
    $btnInjectImp.Enabled   = $false
    $grpImport.Controls.Add($btnInjectImp)

    # ==================================================================
    # LOGICA COMPARTIDA: Inyectar XML en Windows\Panther\unattend.xml
    # ==================================================================
    $InjectXmlLogic = {
        param($Content, $Desc)

        $pantherDir = Join-Path $Script:MOUNT_DIR "Windows\Panther"
        if (-not (Test-Path -LiteralPath $pantherDir)) {
            New-Item -Path $pantherDir -ItemType Directory -Force | Out-Null
        }
        $destFile = Join-Path $pantherDir "unattend.xml"

        try {
            $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
            [System.IO.File]::WriteAllText($destFile, $Content, $utf8NoBom)

            $msg  = Get-AIOString 'unattend.inject_ok_body'

            $res = [System.Windows.Forms.MessageBox]::Show($msg, (Get-AIOString 'unattend.inject_ok_title'), 'YesNo', 'Information')

            if ($res -eq 'Yes') {
                $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'SaveFile' -Filter (Get-AIOString 'unattend.xml_filter') -FileName 'autounattend.xml' -Title (Get-AIOString 'unattend.sfd_title') -Owner $form
                if ($dlgRes.Accepted -and $dlgRes.Path) {
                    [System.IO.File]::WriteAllText($dlgRes.Path, $Content, $utf8NoBom)
                    [System.Windows.Forms.MessageBox]::Show(
                        (Get-AIOString 'unattend.copy_saved' $dlgRes.Path),
                        (Get-AIOString 'features.success_title'), 'OK', 'Information')
                }
            }
            $script:UnattendCompletedClose = $true
            $form.Close()
        } catch {
            [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'metadata.msg_error' $_), (Get-AIOString 'common.error_title'), 'OK', 'Error')
        }
    }

    # ==================================================================
    # LOGICA DE GENERACION — boton "GENERAR E INYECTAR XML"
    # ==================================================================
    $btnGen.Add_Click({

        # --- FIX DE SEGURIDAD: Escapar caracteres especiales para XML y PowerShell ---
        $rawUser    = $txtUser.Text.Trim()
        $safeUser   = [System.Security.SecurityElement]::Escape($rawUser)
        $safePsUser = [System.Security.SecurityElement]::Escape(($rawUser -replace "'", "''"))
        $safePass   = [System.Security.SecurityElement]::Escape($txtPass.Text)
        $rawPCName = $txtPCName.Text.Trim()
        if (-not [string]::IsNullOrWhiteSpace($rawPCName) -and $rawPCName -ne '*') {
            if ($rawPCName -notmatch '^[A-Za-z0-9-]{1,15}$' -or $rawPCName -match '^\d+$') {
                [System.Windows.Forms.MessageBox]::Show(
                    $form,
                    (Get-AIOString 'unattend.err_invalid_computer_name'),
                    (Get-AIOString 'servicios.notice_title'),
                    'OK',
                    'Warning') | Out-Null
                return
            }
        }
        $safePCName = [System.Security.SecurityElement]::Escape($rawPCName)

        $isInteractive = $chkInteractiveUser.Checked -or [string]::IsNullOrWhiteSpace($safeUser)

        # Nombre de equipo (se inyecta en specialize\Microsoft-Windows-Shell-Setup)
        if ([string]::IsNullOrWhiteSpace($safePCName)) { $safePCName = "*" }
        $computerNameBlock = "<ComputerName>$safePCName</ComputerName>"
		
		# ── Fase windowsPE: Bypass de requisitos e idioma ─────────────
        $wpeRunSync = New-Object System.Collections.Generic.List[string]
        $wpeOrder   = 1

        if ($chkBypass.Checked) {
            $wpeRunSync.Add("<RunSynchronousCommand wcm:action=""add""><Order>$wpeOrder</Order><Path>reg.exe add ""HKLM\SYSTEM\Setup\LabConfig"" /v BypassTPMCheck /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>")
            $wpeOrder++
            $wpeRunSync.Add("<RunSynchronousCommand wcm:action=""add""><Order>$wpeOrder</Order><Path>reg.exe add ""HKLM\SYSTEM\Setup\LabConfig"" /v BypassSecureBootCheck /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>")
            $wpeOrder++
            $wpeRunSync.Add("<RunSynchronousCommand wcm:action=""add""><Order>$wpeOrder</Order><Path>reg.exe add ""HKLM\SYSTEM\Setup\LabConfig"" /v BypassRAMCheck /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>")
            $wpeOrder++
        }

        $wpeSetupBlock = ""
        if ($wpeRunSync.Count -gt 0) {
            $wpeSetupBlock = @"
        <component name="Microsoft-Windows-Setup" processorArchitecture="$detectedArch" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
            <RunSynchronous>
                $($wpeRunSync -join "`n                ")
            </RunSynchronous>
            <UserData>
                <ProductKey><Key></Key><WillShowUI>OnError</WillShowUI></ProductKey>
                <AcceptEula>true</AcceptEula>
            </UserData>
        </component>
"@
        }

        $wpeIntlBlock = ""
        if (-not $chkInteractiveLang.Checked) {
            $sLang = ($cmbSetupLang.Text -split ' ')[0]
            $sysL  = ($cmbSysLang.Text   -split ' ')[0]
            $kL    = ($cmbKeyboard.Text   -split ' ')[0]

            $wpeIntlBlock = @"
        <component name="Microsoft-Windows-International-Core-WinPE" processorArchitecture="$detectedArch" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
            <SetupUILanguage>
                <UILanguage>$sLang</UILanguage>
            </SetupUILanguage>
            <InputLocale>$kL</InputLocale>
            <SystemLocale>$sysL</SystemLocale>
            <UILanguage>$sysL</UILanguage>
            <UserLocale>$sysL</UserLocale>
        </component>
"@
        }

        $wpeBlock = ""
        if ($wpeSetupBlock -ne "" -or $wpeIntlBlock -ne "") {
            $wpeBlock = @"
    <settings pass="windowsPE">
$wpeIntlBlock
$wpeSetupBlock
    </settings>
"@
        }

        # ── Fase specialize: ComputerName (Shell-Setup) y BypassNRO ───
        $specializeDeployBlock = ""
        if ($chkNRO.Checked) {
            $specializeDeployBlock = @"
        <component name="Microsoft-Windows-Deployment" processorArchitecture="$detectedArch" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
            <RunSynchronous>
                <RunSynchronousCommand wcm:action="add">
                    <Order>1</Order>
                    <Path>reg.exe add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\OOBE" /v BypassNRO /t REG_DWORD /d 1 /f</Path>
                </RunSynchronousCommand>
            </RunSynchronous>
        </component>
"@
        }
        $copyProfileLine = if ($chkCopyProfile.Checked) { "`n            <CopyProfile>true</CopyProfile>" } else { "" }
        $specializeBlock = @"
    <settings pass="specialize">
        <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="$detectedArch" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
            $computerNameBlock$copyProfileLine
        </component>
$specializeDeployBlock
    </settings>
"@

        # ── Fase oobeSystem: FirstLogonCommands ───────────────────────
        $cmds     = New-Object System.Collections.Generic.List[string]
        $order    = 1
        $psPrefix = if ($chkHidePS.Checked) {
            "powershell.exe -WindowStyle Hidden -NoProfile -Command"
        } else {
            "powershell.exe -NoProfile -Command"
        }

        # Telemetria
        if ($chkTelemetry.Checked) {
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKLM\SOFTWARE\Policies\Microsoft\Windows\DataCollection"" /v AllowTelemetry /t REG_DWORD /d 0 /f</CommandLine></SynchronousCommand>")
            $order++
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKLM\SYSTEM\CurrentControlSet\Services\DiagTrack"" /v Start /t REG_DWORD /d 4 /f</CommandLine></SynchronousCommand>")
            $order++
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKLM\SYSTEM\CurrentControlSet\Services\dmwappushservice"" /v Start /t REG_DWORD /d 4 /f</CommandLine></SynchronousCommand>")
            $order++
        }

        # BitLocker
        if ($chkBitlocker.Checked) {
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>$psPrefix `"Get-BitLockerVolume | Where-Object { `$_.ProtectionStatus -eq 'On' } | ForEach-Object { Disable-BitLocker -MountPoint `$_.MountPoint }`"</CommandLine></SynchronousCommand>")
            $order++
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKLM\SYSTEM\CurrentControlSet\Services\BDESVC"" /v Start /t REG_DWORD /d 4 /f</CommandLine></SynchronousCommand>")
            $order++
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKLM\SOFTWARE\Policies\Microsoft\FVE"" /v EnableBDEWithNoTPM /t REG_DWORD /d 0 /f</CommandLine></SynchronousCommand>")
            $order++
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKLM\SYSTEM\CurrentControlSet\Control\BitLocker"" /v PreventDeviceEncryption /t REG_DWORD /d 1 /f</CommandLine></SynchronousCommand>")
            $order++
        }

        # Cortana y Personalizacion de Entrada
        if ($chkCortana.Checked) {
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Search"" /v AllowCortana /t REG_DWORD /d 0 /f</CommandLine></SynchronousCommand>")
            $order++
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKLM\SOFTWARE\Policies\Microsoft\InputPersonalization"" /v AllowInputPersonalization /t REG_DWORD /d 0 /f</CommandLine></SynchronousCommand>")
            $order++
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKLM\SOFTWARE\Policies\Microsoft\InputPersonalization"" /v RestrictImplicitInkCollection /t REG_DWORD /d 1 /f</CommandLine></SynchronousCommand>")
            $order++
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKLM\SOFTWARE\Policies\Microsoft\InputPersonalization"" /v RestrictImplicitTextCollection /t REG_DWORD /d 1 /f</CommandLine></SynchronousCommand>")
            $order++
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKCU\Software\Microsoft\Windows\CurrentVersion\Search"" /v CortanaEnabled /t REG_DWORD /d 0 /f</CommandLine></SynchronousCommand>")
            $order++
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKCU\Software\Microsoft\Windows\CurrentVersion\Search"" /v CanCortanaBeEnabled /t REG_DWORD /d 0 /f</CommandLine></SynchronousCommand>")
            $order++
            # Bing Search en el menu inicio (W11 24H2)
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKCU\Software\Microsoft\Windows\CurrentVersion\Search"" /v BingSearchEnabled /t REG_DWORD /d 0 /f</CommandLine></SynchronousCommand>")
            $order++
        }

        # Plan de energia: Alto Rendimiento
        if ($chkPowerPlan.Checked) {
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>powercfg.exe /setactive 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c</CommandLine></SynchronousCommand>")
            $order++
        }

        # Deshabilitar Fast Startup
        if ($chkFastBoot.Checked) {
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Power"" /v HiberbootEnabled /t REG_DWORD /d 0 /f</CommandLine></SynchronousCommand>")
            $order++
        }

        # Visuals: barra izquierda + menu clasico
        if ($chkVisuals.Checked) {
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"" /v TaskbarAl /t REG_DWORD /d 0 /f</CommandLine></SynchronousCommand>")
            $order++
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKCU\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32"" /ve /f</CommandLine></SynchronousCommand>")
            $order++
        }

        # Extensiones y rutas largas
        if ($chkExt.Checked) {
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"" /v HideFileExt /t REG_DWORD /d 0 /f</CommandLine></SynchronousCommand>")
            $order++
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKLM\SYSTEM\CurrentControlSet\Control\FileSystem"" /v LongPathsEnabled /t REG_DWORD /d 1 /f</CommandLine></SynchronousCommand>")
            $order++
        }

        if ($chkTaskbar.Checked) {
            # Búsqueda solo como icono (W10/W11)
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\Search"" /v SearchboxTaskbarMode /t REG_DWORD /d 1 /f</CommandLine></SynchronousCommand>")
            $order++
            # W10 — Desconectar Noticias e intereses: preferencia de usuario
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\Feeds"" /v ShellFeedsTaskbarViewMode /t REG_DWORD /d 2 /f</CommandLine></SynchronousCommand>")
            $order++
			# W10 — Desconectar Noticias e intereses: directiva de máquina (Group Policy W10) [FIX U2]
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds"" /v EnableFeeds /t REG_DWORD /d 0 /f</CommandLine></SynchronousCommand>")
            $order++
            # W11 — Ocultar Widgets y Chat
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced"" /v TaskbarDa /t REG_DWORD /d 0 /f</CommandLine></SynchronousCommand>")
            $order++
			# W11 — Ocultar Widgets (Dashboard panel)
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKLM\SOFTWARE\Policies\Microsoft\Dsh"" /v AllowNewsAndInterests /t REG_DWORD /d 0 /f</CommandLine></SynchronousCommand>")
            $order++
        }

        # Bloatware: Copilot, Sugerencias
        if ($chkBloat.Checked) {
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKCU\Software\Policies\Microsoft\Windows\WindowsCopilot"" /v TurnOffWindowsCopilot /t REG_DWORD /d 1 /f</CommandLine></SynchronousCommand>")
            $order++
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>reg.exe add ""HKLM\SOFTWARE\Policies\Microsoft\Windows\CloudContent"" /v DisableWindowsConsumerFeatures /t REG_DWORD /d 1 /f</CommandLine></SynchronousCommand>")
            $order++
        }

        # Rehabilitar WinRE al finalizar (siempre)
        $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>cmd.exe /c reagentc /enable</CommandLine></SynchronousCommand>")
        $order++

        # Deshabilitar caducidad de contraseña (Doble capa: Global + Usuario específico)
        if (-not $isInteractive -and $chkPassExpire.Checked) {
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>net accounts /maxpwage:unlimited</CommandLine></SynchronousCommand>")
            $order++
            $cmds.Add("<SynchronousCommand wcm:action=""add""><Order>$order</Order><CommandLine>$psPrefix `"Set-LocalUser -Name '$safePsUser' -PasswordNeverExpires `$true`"</CommandLine></SynchronousCommand>")
            $order++
        }

        $logonCommandsBlock = ""
        if ($cmds.Count -gt 0) {
            $logonCommandsBlock = "<FirstLogonCommands>`n" + ($cmds -join "`n") + "`n            </FirstLogonCommands>"
        }

        # Cuentas de usuario
        $userAccountsBlock = ""
        $hideWifiXmlVal    = if ($chkHideWifi.Checked) { "true" } else { "false" }
        $hideNetXmlVal     = if ($chkNet.Checked) { "true" } else { "false" }

        if ($isInteractive) {
            $hideLocal = "false"
        } else {
            $hideLocal = "true"

            $userAccountsBlock = @"
            <UserAccounts>
                <LocalAccounts>
                    <LocalAccount wcm:action="add">
                        <Password>
                            <Value>$safePass</Value>
                            <PlainText>true</PlainText>
                        </Password>
                        <Description>Admin Local</Description>
                        <DisplayName>$safeUser</DisplayName>
                        <Group>Administrators</Group>
                        <Name>$safeUser</Name>
                    </LocalAccount>
                </LocalAccounts>
            </UserAccounts>
            <AutoLogon>
                <Password>
                    <Value>$safePass</Value>
                    <PlainText>true</PlainText>
                </Password>
                <Enabled>true</Enabled>
                <LogonCount>1</LogonCount>
                <Username>$safeUser</Username>
            </AutoLogon>
"@
        }

        # Bloque Internacional OOBE
        $oobeIntlBlock = ""
        if (-not $chkInteractiveLang.Checked) {
            $oobeIntlBlock = @"
        <component name="Microsoft-Windows-International-Core" processorArchitecture="$detectedArch" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
            <InputLocale>$kL</InputLocale>
            <SystemLocale>$sysL</SystemLocale>
            <UILanguage>$sysL</UILanguage>
            <UserLocale>$sysL</UserLocale>
        </component>
"@
        }

        # ── Ensamblado XML final ──────────────────────────────────────
        $xmlContent = @"
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
    $wpeBlock
    $specializeBlock
    <settings pass="oobeSystem">
        $oobeIntlBlock
        <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="$detectedArch" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
            $userAccountsBlock
            <OOBE>
                <HideEULAPage>$hideNetXmlVal</HideEULAPage>
                <HideLocalAccountScreen>$hideLocal</HideLocalAccountScreen>
                <HideOnlineAccountScreens>$hideNetXmlVal</HideOnlineAccountScreens>
                <HideWirelessSetupInOOBE>$hideWifiXmlVal</HideWirelessSetupInOOBE>
                <ProtectYourPC>3</ProtectYourPC>
            </OOBE>
            $logonCommandsBlock
        </component>
    </settings>
</unattend>
"@
        if (Get-Command -Name 'Write-Log' -ErrorAction SilentlyContinue) {
            Write-Log -LogLevel INFO -Message "Unattend-GUI: Generando unattend.xml (Arch=$detectedArch | Interactive=$isInteractive | CopyProfile=$($chkCopyProfile.Checked))."
        }
        & $InjectXmlLogic -Content $xmlContent -Desc "XML Generado Localmente"
    })

    # ==================================================================
    # EVENTOS DE LA PESTANA IMPORTAR
    # ==================================================================
    $impState = @{ OriginalCopyProfile = $false }

    $txtImpPath.Add_TextChanged({
        $btnInjectImp.Enabled = $false
        $chkImpCopyProfile.Enabled = $false
        $chkImpCopyProfile.Checked = $false
        $impState.OriginalCopyProfile = $false
        $lblValid.Text        = Get-AIOString 'unattend.lbl_valid_wait'
        $lblValid.ForeColor   = [System.Drawing.Color]::Silver
    })

    $lnkWeb.Add_Click({
        Start-Process "https://schneegans.de/windows/unattend-generator/"
    })

    $wiosGeneratorPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Tools\WiOS-Autounattend-Generator.html'
    $btnWiOS.Add_Click({
        try {
            if (-not (Test-Path -LiteralPath $wiosGeneratorPath -PathType Leaf)) {
                throw (Get-AIOString 'unattend.wios_not_found' $wiosGeneratorPath)
            }
            Start-Process -FilePath $wiosGeneratorPath -ErrorAction Stop
        } catch {
            Write-Log -LogLevel WARN -Message "Unattend-GUI: No se pudo abrir WiOS. $($_.Exception.Message)"
            [void][System.Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, (Get-AIOString 'unattend.wios_title'), 'OK', 'Warning')
        }
    })

    $btnBrowse.Add_Click({
        $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'OpenFile' -Filter (Get-AIOString 'unattend.xml_filter') -Owner $form
        if ($dlgRes.Accepted -and $dlgRes.Path) {
            $txtImpPath.Text = $dlgRes.Path
            try {
                $xmlText = [System.IO.File]::ReadAllText($dlgRes.Path, [System.Text.Encoding]::UTF8)
                $xmlSettings = New-Object System.Xml.XmlReaderSettings
                $xmlSettings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
                $xmlSettings.XmlResolver   = $null
                $sr = New-Object System.IO.StringReader($xmlText)
                $xr = $null
                try {
                    $xr = [System.Xml.XmlReader]::Create($sr, $xmlSettings)
                    $check = New-Object System.Xml.XmlDocument
                    $check.XmlResolver = $null
                    $check.Load($xr)
                } finally {
                    if ($null -ne $xr) { $xr.Dispose() }
                    if ($null -ne $sr) { $sr.Dispose() }
                }

                if ($check.DocumentElement -and $check.DocumentElement.LocalName -eq 'unattend') {
                    $hasCopyProfile = Test-AIOUnattendHasCopyProfile -XmlDocument $check
                    $impState.OriginalCopyProfile = $hasCopyProfile
                    $chkImpCopyProfile.Checked = $hasCopyProfile
                    $chkImpCopyProfile.Enabled = $true
                    $lblValid.Text        = if ($hasCopyProfile) { Get-AIOString 'unattend.xml_valid_copyprofile' } else { Get-AIOString 'unattend.xml_valid' }
                    $lblValid.ForeColor   = [System.Drawing.Color]::LightGreen
                    $btnInjectImp.Enabled = $true
                } else { throw (Get-AIOString 'errors.e530') }
            } catch {
                $impState.OriginalCopyProfile = $false
                $chkImpCopyProfile.Checked = $false
                $chkImpCopyProfile.Enabled = $false
                $lblValid.Text        = Get-AIOString 'unattend.xml_invalid'
                $lblValid.ForeColor   = [System.Drawing.Color]::Salmon
                $btnInjectImp.Enabled = $false
            }
        }
    })

    $btnInjectImp.Add_Click({
        $impPath = $txtImpPath.Text
        if (-not [string]::IsNullOrWhiteSpace($impPath) -and (Test-Path -LiteralPath $impPath -PathType Leaf)) {
            $rawContent = [System.IO.File]::ReadAllText($impPath, [System.Text.Encoding]::UTF8)
            $finalContent = if ($chkImpCopyProfile.Checked -ne $impState.OriginalCopyProfile) {
                $updated = Set-AIOUnattendCopyProfile -XmlContent $rawContent -Enable:$chkImpCopyProfile.Checked -DefaultArchitecture $detectedArch
                if (Get-Command -Name 'Write-Log' -ErrorAction SilentlyContinue) {
                    Write-Log -LogLevel INFO -Message "Unattend-GUI: XML importado ajustado con CopyProfile=$($chkImpCopyProfile.Checked)."
                }
                $updated
            } else {
                $rawContent
            }
            & $InjectXmlLogic -Content $finalContent -Desc "XML Importado"
        }
    })

    $form.Add_FormClosing({
        if ($script:UnattendCompletedClose) { return }
        $confirm = [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOString 'metadata.confirm_exit_body'),
            (Get-AIOString 'metadata.confirm_exit_title'), 
            [System.Windows.Forms.MessageBoxButtons]::YesNo, 
            [System.Windows.Forms.MessageBoxIcon]::Question
        )

        if ($confirm -eq 'No') {
            $_.Cancel = $true
        }
    })

    $toolTip = if (Get-Command -Name 'New-AIOToolTip' -ErrorAction SilentlyContinue) { New-AIOToolTip } else { New-Object System.Windows.Forms.ToolTip }
    $toolTip.SetToolTip($chkInteractiveUser, (Get-AIOString 'tips.unattend.chkInteractiveUser'))
    $toolTip.SetToolTip($chkPassExpire, (Get-AIOString 'tips.unattend.chkPassExpire'))
    $toolTip.SetToolTip($chkCopyProfile, (Get-AIOString 'tips.unattend.chkCopyProfile'))
    $toolTip.SetToolTip($chkInteractiveLang, (Get-AIOString 'tips.unattend.chkInteractiveLang'))
    $toolTip.SetToolTip($cmbSetupLang, (Get-AIOString 'tips.unattend.cmbSetupLang'))
    $toolTip.SetToolTip($cmbSysLang, (Get-AIOString 'tips.unattend.cmbSysLang'))
    $toolTip.SetToolTip($cmbKeyboard, (Get-AIOString 'tips.unattend.cmbKeyboard'))
    $toolTip.SetToolTip($chkBypass, (Get-AIOString 'tips.unattend.chkBypass'))
    $toolTip.SetToolTip($chkNet, (Get-AIOString 'tips.unattend.chkNet'))
    $toolTip.SetToolTip($chkNRO, (Get-AIOString 'tips.unattend.chkNRO'))
    $toolTip.SetToolTip($chkHideWifi, (Get-AIOString 'tips.unattend.chkHideWifi'))
    $toolTip.SetToolTip($chkVisuals, (Get-AIOString 'tips.unattend.chkVisuals'))
    $toolTip.SetToolTip($chkExt, (Get-AIOString 'tips.unattend.chkExt'))
    $toolTip.SetToolTip($chkBloat, (Get-AIOString 'tips.unattend.chkBloat'))
    $toolTip.SetToolTip($chkHidePS, (Get-AIOString 'tips.unattend.chkHidePS'))
    $toolTip.SetToolTip($chkBitlocker, (Get-AIOString 'tips.unattend.chkBitlocker'))
    $toolTip.SetToolTip($chkTelemetry, (Get-AIOString 'tips.unattend.chkTelemetry'))
    $toolTip.SetToolTip($chkCortana, (Get-AIOString 'tips.unattend.chkCortana'))
    $toolTip.SetToolTip($chkPowerPlan, (Get-AIOString 'tips.unattend.chkPowerPlan'))
    $toolTip.SetToolTip($chkFastBoot, (Get-AIOString 'tips.unattend.chkFastBoot'))
    $toolTip.SetToolTip($chkTaskbar, (Get-AIOString 'tips.unattend.chkTaskbar'))
    $toolTip.SetToolTip($btnGen, (Get-AIOString 'tips.unattend.btnGen'))
    $toolTip.SetToolTip($btnBrowse, (Get-AIOString 'tips.unattend.btnBrowse'))
    $toolTip.SetToolTip($btnWiOS, (Get-AIOString 'tips.unattend.btnWiOS'))
    $toolTip.SetToolTip($chkImpCopyProfile, (Get-AIOString 'tips.unattend.chkImpCopyProfile'))
    $toolTip.SetToolTip($btnInjectImp, (Get-AIOString 'tips.unattend.btnInjectImp'))
    if (Get-Command -Name 'Initialize-AIOFormToolTips' -ErrorAction SilentlyContinue) { Initialize-AIOFormToolTips -Form $form -ToolTip $toolTip }

    # ------------------------------------------------------------------
    # Mostrar y limpiar
    # ------------------------------------------------------------------
    $form.ShowDialog() | Out-Null
    if ($null -ne $toolTip) { $toolTip.Dispose() }
    $script:UnattendCompletedClose = $false
    $form.Dispose()
}