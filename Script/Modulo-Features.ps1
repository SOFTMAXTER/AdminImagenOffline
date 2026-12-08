# =================================================================
#  Modulo-Features
#
#  CONTENIDO   : Show-Features-GUI
#  DEPENDENCIAS DEL NUCLEO (heredadas via dot-source):
#    - Write-Log              : registro de eventos
#    - $Script:IMAGE_MOUNTED  : estado de montaje (0 = sin imagen)
#    - $Script:MOUNT_DIR      : ruta al punto de montaje activo
#    - $Script:Scratch_DIR    : directorio temporal para staging NetFx3
#  CARGA       : . "$PSScriptRoot\Modulo-Features.ps1"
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

function Show-Features-GUI {
    param()

    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing

    # ------------------------------------------------------------------
    # 1. Validacion de imagen montada
    # ------------------------------------------------------------------
    if ($Script:IMAGE_MOUNTED -eq 0) {
        [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'drivers.mount_first'), (Get-AIOString 'common.error_title'), 'OK', 'Error')
        return
    }

    $script:isFeaturesBusy = $false

    # ------------------------------------------------------------------
    # 2. Construccion del formulario
    # ------------------------------------------------------------------
    $form                 = New-Object System.Windows.Forms.Form
    $form.Text            = Get-AIOString 'features.form_title' $Script:MOUNT_DIR
    $form.Size            = New-Object System.Drawing.Size(900, 700)
    $form.StartPosition   = "CenterScreen"
    $form.BackColor       = [System.Drawing.Color]::FromArgb(30, 30, 30)
    $form.ForeColor       = [System.Drawing.Color]::White
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox     = $false

    # Tooltip para descripciones largas de cada feature
    $toolTip              = New-Object System.Windows.Forms.ToolTip
    $toolTip.AutoPopDelay = 10000
    $toolTip.InitialDelay = 500
    $toolTip.ReshowDelay  = 500

    $lblTitle          = New-Object System.Windows.Forms.Label
    $lblTitle.Text     = Get-AIOString 'features.title'
    $lblTitle.Font     = New-Object System.Drawing.Font("Segoe UI", 12, [System.Drawing.FontStyle]::Bold)
    $lblTitle.Location = "20, 10"
    $lblTitle.AutoSize = $true
    $form.Controls.Add($lblTitle)

    # Barra de busqueda
    $lblSearch          = New-Object System.Windows.Forms.Label
    $lblSearch.Text     = Get-AIOString 'features.lbl_search'
    $lblSearch.Location = "20, 45"
    $lblSearch.AutoSize = $true
    $form.Controls.Add($lblSearch)

    $txtSearch           = New-Object System.Windows.Forms.TextBox
    $txtSearch.Location  = "70, 42"
    $txtSearch.Size      = "600, 23"
    $txtSearch.BackColor = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $txtSearch.ForeColor = [System.Drawing.Color]::White
    $form.Controls.Add($txtSearch)

    # ListView principal
    $lv                  = New-Object System.Windows.Forms.ListView
    $lv.Location         = "20, 80"
    $lv.Size             = "840, 480"
    $lv.View             = "Details"
    $lv.CheckBoxes       = $true
    $lv.FullRowSelect    = $true
    $lv.GridLines        = $true
    $lv.BackColor        = [System.Drawing.Color]::FromArgb(45, 45, 48)
    $lv.ForeColor        = [System.Drawing.Color]::White
    $lv.ShowItemToolTips = $true
    $toolTip.SetToolTip($lv, (Get-AIOString 'tips.features.lv'))
    $lv.Columns.Add((Get-AIOString 'features.col_feature'), 350) | Out-Null
    $lv.Columns.Add((Get-AIOString 'features.col_state'), 150) | Out-Null
    $lv.Columns.Add((Get-AIOString 'features.col_internal_name'), 300) | Out-Null
    $form.Controls.Add($lv)

    # Etiqueta de estado
    $lblStatus           = New-Object System.Windows.Forms.Label
    $lblStatus.Text      = Get-AIOString 'features.status_loading'
    $lblStatus.Location  = "20, 570"
    $lblStatus.AutoSize  = $true
    $lblStatus.ForeColor = [System.Drawing.Color]::Yellow
    $form.Controls.Add($lblStatus)

    # Boton .NET 3.5 SXS
    $btnNetFx3           = New-Object System.Windows.Forms.Button
    $btnNetFx3.Text      = Get-AIOString 'features.btn_netfx3'
    $btnNetFx3.Location  = "400, 600"
    $btnNetFx3.Size      = "220, 40"
    $btnNetFx3.BackColor = [System.Drawing.Color]::DodgerBlue
    $btnNetFx3.ForeColor = [System.Drawing.Color]::White
    $btnNetFx3.FlatStyle = "Flat"
    $btnNetFx3.Enabled   = $false
    $toolTip.SetToolTip($btnNetFx3, (Get-AIOString 'tips.features.btnNetFx3'))
    $form.Controls.Add($btnNetFx3)

    # Boton aplicar cambios
    $btnApply           = New-Object System.Windows.Forms.Button
    $btnApply.Text      = Get-AIOString 'features.btn_apply'
    $btnApply.Location  = "640, 600"
    $btnApply.Size      = "220, 40"
    $btnApply.BackColor = [System.Drawing.Color]::SeaGreen
    $btnApply.ForeColor = [System.Drawing.Color]::White
    $btnApply.FlatStyle = "Flat"
    $btnApply.Enabled   = $false
    $toolTip.SetToolTip($btnApply, (Get-AIOString 'tips.features.btnApply'))
    $form.Controls.Add($btnApply)

    # ------------------------------------------------------------------
    # 3. Catalogo de nombres amigables y descripciones (i18n)
    #    Fuente: documentacion oficial Microsoft + descripcion funcional
    #    Claves: catalog.features.<FeatureName>.n y .d
    # ------------------------------------------------------------------
    $knownFeatureIds = @(
        # .NET y Frameworks
        "NetFx3", "NetFx4-AdvSrvs", "NetFx4Extended-ASPNET45",
        "WCF-Services45", "WCF-TCP-PortSharing45", "WCF-HTTP-Activation45",
        "WCF-TCP-Activation45", "WCF-MSMQ-Activation45", "WCF-Pipe-Activation45",
        "Windows-Identity-Foundation",

        # Internet Information Services (IIS)
        "IIS-WebServerRole", "IIS-WebServer", "IIS-CommonHttpFeatures",
        "IIS-HttpErrors", "IIS-HttpRedirect", "IIS-DefaultDocument",
        "IIS-DirectoryBrowsing", "IIS-StaticContent", "IIS-WebSockets",
        "IIS-ApplicationInit", "IIS-ISAPIExtensions", "IIS-ISAPIFilter",
        "IIS-ASPNET", "IIS-ASPNET45", "IIS-ASP", "IIS-CGI",
        "IIS-ServerSideIncludes", "IIS-FTP", "IIS-ManagementConsole",
        "IIS-ManagementService", "IIS-HealthAndDiagnostics", "IIS-HttpLogging",
        "IIS-RequestMonitor", "IIS-HttpTracing", "IIS-Security",
        "IIS-BasicAuthentication", "IIS-WindowsAuthentication", "IIS-DigestAuthentication",
        "IIS-ClientCertificateMappingAuthentication", "IIS-IISCertificateMappingAuthentication",
        "IIS-URLAuthorization", "IIS-RequestFiltering", "IIS-IPSecurity",
        "IIS-Performance", "IIS-HttpCompressionStatic", "IIS-HttpCompressionDynamic",

        # Hyper-V y Virtualizacion
        "Microsoft-Hyper-V-All", "Microsoft-Hyper-V", "Microsoft-Hyper-V-Tools-All",
        "Microsoft-Hyper-V-Management-Clients", "Microsoft-Hyper-V-Management-PowerShell",
        "HypervisorPlatform", "VirtualMachinePlatform",
        "Containers-DisposableClientVM", "Containers", "HostGuardian", "IsolatedUserMode",

        # WSL
        "Microsoft-Windows-Subsystem-Linux",

        # Red y Comunicaciones
        "SMB1Protocol", "SMB1Protocol-Server", "SMB1Protocol-Client",
        "SMBDirect", "TelnetClient", "TelnetServer", "TFTP",
        "SimpleTCP", "RIP", "SNMP", "DataCenterBridging", "MultiPath-IO",

        # Almacenamiento y NFS
        "ServicesForNFS-ClientOnly", "ClientForNFS-Infrastructure",
        "NFS-Administration", "ServicesForNFS-ServerAndClient",
        "WindowsStorageManagementService", "EnhancedStorage",

        # Impresion y documentos
        "Printing-PrintToPDFServices-Features", "Printing-XPSServices-Features",
        "Printing-Foundation-Features", "Printing-Foundation-InternetPrinting-Client",
        "FaxServicesClientPackage", "Xps-Foundation-Xps-Viewer",
        "TIFFIFilter", "ScanManagementConsole",

        # Multimedia
        "WindowsMediaPlayer", "MediaPlayback", "LegacyComponents", "DirectPlay",

        # Seguridad y cifrado
        "BitLocker", "BitLockerNetworkUnlock",

        # Escritorio Remoto y Acceso Remoto
        "MSRDC-Infrastructure", "RasCMAK", "WorkFolders-Client", "MultiPoint-Connector",

        # Cola de mensajes (MSMQ)
        "MSMQ-Server", "MSMQ-Services", "MSMQ-Triggers",
        "MSMQ-ADIntegration", "MSMQ-HTTP", "MSMQ-Multicast",

        # PowerShell
        "MicrosoftWindowsPowerShellV2Root", "MicrosoftWindowsPowerShellV2",

        # Busqueda
        "SearchEngine-Client-Package",

        # Administracion Remota (RSAT)
        "RSAT", "RSAT-Role-Tools",

        # WAS (Windows Activation Services)
        "WAS-ProcessModel", "WAS-NetFxEnvironment", "WAS-ConfigurationAPI"
    )

    $featureCatalog = @{}
    foreach ($fid in $knownFeatureIds) {
        $nKey = "catalog.features.$fid.n"
        $dKey = "catalog.features.$fid.d"
        $nVal = Get-AIOString $nKey
        $dVal = Get-AIOString $dKey
        if ($nVal -ne $nKey -or $dVal -ne $dKey) {
            $featureCatalog[$fid] = @{
                N = if ($nVal -ne $nKey) { $nVal } else { $null }
                D = if ($dVal -ne $dKey) { $dVal } else { $null }
            }
        }
    }

    # Cache de features para filtrado rapido sin volver a llamar a DISM
    $script:cachedFeatures = @()

    # ------------------------------------------------------------------
    # 4. Helper: poblar el ListView aplicando el filtro de busqueda
    # ------------------------------------------------------------------
    $PopulateList = {
        param($FilterText)
        $lv.BeginUpdate()
        try {
            $lv.Items.Clear()
            $escapedFilter = if (-not [string]::IsNullOrWhiteSpace($FilterText)) { [regex]::Escape($FilterText) } else { $null }

            foreach ($feat in $script:cachedFeatures) {

                # Buscar en catalogo local primero; si no, usar DisplayName de DISM; si vacio, FeatureName
                $catalog     = $featureCatalog[$feat.FeatureName]
                $displayName = if ($catalog -and -not [string]::IsNullOrWhiteSpace($catalog.N)) {
                    $catalog.N
                } elseif (-not [string]::IsNullOrWhiteSpace($feat.DisplayName)) {
                    $feat.DisplayName
                } else {
                    $feat.FeatureName
                }

                # Aplicar filtro — omitir si no coincide en nombre visible ni en nombre interno
                if ($null -ne $escapedFilter) {
                    if ($displayName -notmatch $escapedFilter -and $feat.FeatureName -notmatch $escapedFilter) {
                        continue
                    }
                }

                $item = New-Object System.Windows.Forms.ListViewItem($displayName)

                # Forzar a string para evitar errores con el enum de DISM en WinForms
                $stateString  = $feat.State.ToString()
                $stateDisplay = $stateString
                $color        = [System.Drawing.Color]::White

                switch ($stateString) {
                    "Enabled" {
                        $stateDisplay  = Get-AIOString 'features.lv_state_enabled'
                        $color         = [System.Drawing.Color]::Cyan
                        $item.Checked  = $true
                    }
                    "Disabled" {
                        $stateDisplay  = Get-AIOString 'features.lv_state_disabled'
                        $item.Checked  = $false
                    }
                    "DisabledWithPayloadRemoved" {
                        $stateDisplay  = Get-AIOString 'features.lv_state_removed_src'
                        $color         = [System.Drawing.Color]::Salmon
                        $item.Checked  = $false
                    }
                    "EnablePending" {
                        $stateDisplay  = Get-AIOString 'features.lv_state_enable_pending'
                        $color         = [System.Drawing.Color]::Yellow
                        $item.Checked  = $true
                    }
                    "DisablePending" {
                        $stateDisplay  = Get-AIOString 'features.lv_state_disable_pending'
                        $color         = [System.Drawing.Color]::Orange
                        $item.Checked  = $false
                    }
                    Default {
                        $stateDisplay = $stateString
                    }
                }

                $item.SubItems.Add([string]$stateDisplay)     | Out-Null
                $item.SubItems.Add([string]$feat.FeatureName) | Out-Null
                $item.ForeColor   = $color

                # Tooltip: catalogo local > descripcion de DISM > aviso de ausencia
                $item.ToolTipText = if ($catalog -and -not [string]::IsNullOrWhiteSpace($catalog.D)) {
                    $catalog.D
                } elseif (-not [string]::IsNullOrWhiteSpace($feat.Description)) {
                    $feat.Description
                } else {
                    Get-AIOString 'features.no_desc'
                }

                $item.Tag = $feat
                $lv.Items.Add($item) | Out-Null
            }
        } finally {
            $lv.EndUpdate()
        }
    }

    # ------------------------------------------------------------------
    # 5. Eventos
    # ------------------------------------------------------------------

    # Carga inicial: obtener lista de features del WIM montado
    $form.Add_Shown({
        $form.Refresh()
        $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor

        try {
            $script:cachedFeatures = Get-WindowsOptionalFeature -Path $Script:MOUNT_DIR
            & $PopulateList -FilterText ""

            $lblStatus.Text      = Get-AIOString 'features.status_total' $script:cachedFeatures.Count
            $lblStatus.ForeColor = [System.Drawing.Color]::LightGreen
            $btnApply.Enabled    = $true
            $btnNetFx3.Enabled   = $true
        } catch {
            $lblStatus.Text      = Get-AIOString 'features.status_read_error' $_
            $lblStatus.ForeColor = [System.Drawing.Color]::Red
            Write-Log -LogLevel ERROR -Message "FEATURES_GUI: Error carga inicial: $_"
        } finally {
            $form.Cursor = [System.Windows.Forms.Cursors]::Default
        }
    })

    # Filtro de busqueda en tiempo real
    $txtSearch.Add_TextChanged({ & $PopulateList -FilterText $txtSearch.Text })

    # Boton INTEGRAR .NET 3.5 (SXS) con staging inteligente por arquitectura
    $btnNetFx3.Add_Click({
        $sxsPath = $null

        # 1. Busqueda automatica en la carpeta del script
        $pathLocal = Join-Path $PSScriptRoot "sxs"
        if (Test-Path -LiteralPath $pathLocal) {
            $sxsPath = $pathLocal
        } else {
            # 2. Busqueda interactiva si no se encontro automaticamente
            $res = [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'features.sxs_not_found_body'),
                (Get-AIOString 'features.sxs_not_found_title'),
                'YesNo',
                'Question'
            )
            if ($res -eq 'Yes') {
                $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'Folder' -Description (Get-AIOString 'features.sxs_folder_desc') -Owner $form
                if ($dlgRes.Accepted -and $dlgRes.Path) { $sxsPath = $dlgRes.Path } else { return }
            } else { return }
        }

        if ($sxsPath) {
            # 3. Filtro inteligente de paquetes CAB
            $cabFiles = Get-ChildItem -LiteralPath $sxsPath -Filter "*netfx3*.cab" -ErrorAction SilentlyContinue

            if (-not $cabFiles -or $cabFiles.Count -eq 0) {
                [System.Windows.Forms.MessageBox]::Show(
                    (Get-AIOString 'features.sxs_invalid_body'),
                    (Get-AIOString 'features.sxs_invalid_title'), 'OK', 'Warning')
                return
            }

            $script:isFeaturesBusy = $true
            $form.Cursor           = [System.Windows.Forms.Cursors]::WaitCursor
            $btnNetFx3.Enabled     = $false
            $btnApply.Enabled      = $false
            $txtSearch.Enabled     = $false
            $lblStatus.Text        = Get-AIOString 'features.status_isolating_netfx3'
            $lblStatus.ForeColor   = [System.Drawing.Color]::Cyan
            $form.Refresh()

            $isolatedSxs = $null
            try {
                # Auto-deteccion de arquitectura de la imagen montada
                $imgArch = "amd64"
                if     (Test-Path -LiteralPath (Join-Path $Script:MOUNT_DIR "Windows\SysArm32"))  { $imgArch = "arm64" }
                elseif (-not (Test-Path -LiteralPath (Join-Path $Script:MOUNT_DIR "Windows\SysWOW64"))) { $imgArch = "x86" }

                # A. Entorno esteril de staging en Scratch_DIR
                $isolatedSxs = Join-Path $Script:Scratch_DIR "NetFx3_Staging"
                if (Test-Path -LiteralPath $isolatedSxs) { Remove-Item -LiteralPath $isolatedSxs -Recurse -Force -ErrorAction SilentlyContinue }
                New-Item -Path $isolatedSxs -ItemType Directory -Force | Out-Null

                # B. Copiar solo los paquetes compatibles con la arquitectura destino
                $neutralCount = 0
                $langCount    = 0
                $skippedCount = 0

                foreach ($cab in $cabFiles) {
                    $cabName = $cab.Name.ToLower()
                    $include = $true

                    if ($cabName -match "~amd64~|~x86~|~arm64~") {
                        switch ($imgArch) {
                            "amd64" {
                                if ($cabName -notmatch "~amd64~|~x86~") { $include = $false }
                            }
                            "x86" {
                                if ($cabName -notmatch "~x86~") { $include = $false }
                            }
                            "arm64" {
                                if ($cabName -notmatch "~arm64~") { $include = $false }
                            }
                        }
                    }

                    if (-not $include) {
                        $skippedCount++
                    } else {
                        Copy-Item -LiteralPath $cab.FullName -Destination $isolatedSxs -Force
                        if ($cab.Name -match "~~\.cab$") { $neutralCount++ } else { $langCount++ }
                    }
                }

                if ($neutralCount -eq 0) {
                    throw (Get-AIOString 'errors.e570' -FormatArgs @($imgArch))
                }

                Write-Log -LogLevel ACTION -Message "Smart SXS: Aislados $neutralCount neutros, $langCount idioma. Omitidos $skippedCount incompatibles."

                # C. Ejecutar DISM apuntando solo al directorio de staging
                $lblStatus.Text      = Get-AIOString 'features.status_installing_netfx3' $imgArch
                $lblStatus.ForeColor = [System.Drawing.Color]::Yellow
                $form.Refresh()

                $safeMountDir = if ($Script:MOUNT_DIR -match '^[A-Za-z]:[\\/]*$') { $Script:MOUNT_DIR.Substring(0, 2) + '\' } else { $Script:MOUNT_DIR.TrimEnd('\', '/') }
                $safeIsolatedSxs = $isolatedSxs.TrimEnd('\', '/')
                $netfxScratch = $null
                try {
                    $netfxScratch = New-AIODismScratchDir -Prefix 'netfx3'
                    $dismRes = Invoke-AIOConsoleSystemTool -Tool dism.exe -Arguments @("/Image:$safeMountDir", '/Enable-Feature', '/FeatureName:NetFx3', '/All', '/LimitAccess', "/Source:$safeIsolatedSxs", "/ScratchDir:$netfxScratch")
                } finally {
                    Remove-AIODismScratchDir -Path $netfxScratch
                }

                if ($dismRes.ExitCode -eq 0) {
                    $lblStatus.Text      = Get-AIOString 'features.status_netfx3_ok'
                    $lblStatus.ForeColor = [System.Drawing.Color]::LightGreen

                    $msg = Get-AIOString 'features.msg_netfx3_ok' $neutralCount $langCount
                    [System.Windows.Forms.MessageBox]::Show($msg, (Get-AIOString 'features.success_title'), 'OK', 'Information')

                    $script:cachedFeatures = Get-WindowsOptionalFeature -Path $Script:MOUNT_DIR
                    & $PopulateList -FilterText $txtSearch.Text
                } else {
                    $lblStatus.Text      = Get-AIOString 'features.status_netfx3_err' $dismRes.ExitCode
                    $lblStatus.ForeColor = [System.Drawing.Color]::Red
                    [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'features.msg_netfx3_err' $dismRes.ExitCode), (Get-AIOString 'common.error_title'), 'OK', 'Error')
                }
            } catch {
                [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'features.msg_unexpected' $_), (Get-AIOString 'common.error_title'), 'OK', 'Error')
            } finally {
                # D. Limpiar siempre el entorno de staging
                if ($null -ne $isolatedSxs -and (Test-Path -LiteralPath $isolatedSxs)) { Remove-Item -LiteralPath $isolatedSxs -Recurse -Force -ErrorAction SilentlyContinue }
                $script:isFeaturesBusy = $false
                $form.Cursor           = [System.Windows.Forms.Cursors]::Default
                $btnNetFx3.Enabled     = $true
                $btnApply.Enabled      = $true
                $txtSearch.Enabled     = $true
            }
        }
    })

    # Boton APLICAR CAMBIOS
    $btnApply.Add_Click({
        if ($txtSearch.Text.Length -gt 0) {
            $res = [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'features.filter_active_warn'),
                (Get-AIOString 'drivers.warn_title'), 'YesNo', 'Warning')
            if ($res -ne 'Yes') { return }
        }

        $changes = 0
        $errors  = 0

        $script:isFeaturesBusy = $true
        $form.Cursor           = [System.Windows.Forms.Cursors]::WaitCursor
        $btnApply.Enabled      = $false
        $btnNetFx3.Enabled     = $false
        $txtSearch.Enabled     = $false

        try {
            foreach ($item in $lv.Items) {
                [System.Windows.Forms.Application]::DoEvents()

                $feat                = $item.Tag
                $originalState       = $feat.State.ToString()
                $isNowChecked        = $item.Checked
                $isOriginallyEnabled = ($originalState -eq "Enabled" -or $originalState -eq "EnablePending")

                $shouldEnable  = (-not $isOriginallyEnabled -and $isNowChecked)
                $shouldDisable = ($isOriginallyEnabled -and -not $isNowChecked)

                if ($shouldEnable -or $shouldDisable) {

                    # GUARDIA: Prevenir Error 0x800f081f para features sin payload
                    if ($shouldEnable -and $originalState -eq "DisabledWithPayloadRemoved") {
                        if ($feat.FeatureName -eq "NetFx3") {
                            [System.Windows.Forms.MessageBox]::Show(
                                (Get-AIOString 'features.msg_use_netfx3_btn'),
                                (Get-AIOString 'servicios.notice_title'), 'OK', 'Information')
                        } else {
                            [System.Windows.Forms.MessageBox]::Show(
                                (Get-AIOString 'features.msg_payload_removed' $feat.FeatureName),
                                (Get-AIOString 'features.msg_payload_title'), 'OK', 'Warning')
                        }
                        $item.Checked = $false
                        continue
                    }

                    $action        = if ($shouldEnable) { "Enable" } else { "Disable" }
                    $actionDisplay = if ($shouldEnable) { Get-AIOString 'features.action_enable' } else { Get-AIOString 'features.action_disable' }

                    $lblStatus.Text        = Get-AIOString 'features.status_processing' $actionDisplay $feat.FeatureName
                    $item.SubItems[1].Text = Get-AIOString 'features.state_processing'
                    $item.ForeColor        = [System.Drawing.Color]::Yellow
                    $item.EnsureVisible()
                    $form.Refresh()
                    [System.Windows.Forms.Application]::DoEvents()

                    $featScratch = $null
                    try {
                        Write-Log -LogLevel ACTION -Message "FEATURES: $action $($feat.FeatureName)"
                        $featScratch = New-AIODismScratchDir -Prefix 'feat'

                        if ($shouldEnable) {
                            Enable-WindowsOptionalFeature -Path $Script:MOUNT_DIR -FeatureName $feat.FeatureName -All -NoRestart -ScratchDirectory $featScratch -ErrorAction Stop | Out-Null
                            $item.SubItems[1].Text = Get-AIOString 'features.state_enabled'
                            $item.ForeColor        = [System.Drawing.Color]::Cyan
                            $feat.State            = "Enabled"
                        } else {
                            Disable-WindowsOptionalFeature -Path $Script:MOUNT_DIR -FeatureName $feat.FeatureName -NoRestart -ScratchDirectory $featScratch -ErrorAction Stop | Out-Null
                            $item.SubItems[1].Text = Get-AIOString 'features.state_disabled'
                            $item.ForeColor        = [System.Drawing.Color]::White
                            $feat.State            = "Disabled"
                        }
                        $changes++
                    } catch {
                        $errors++
                        Write-Log -LogLevel ERROR -Message "Fallo $action feature $($feat.FeatureName): $($_.Exception.Message)"
                        $item.ForeColor        = [System.Drawing.Color]::Red
                        $item.SubItems[1].Text = Get-AIOString 'features.state_error'
                    } finally {
                        Remove-AIODismScratchDir -Path $featScratch
                    }
                }
            }

            # Sincronizar cache si hubo cambios (flag -All puede haber habilitado dependencias)
            if ($changes -gt 0) {
                $lblStatus.Text = Get-AIOString 'features.status_syncing'
                $form.Refresh()
                try {
                    $script:cachedFeatures = Get-WindowsOptionalFeature -Path $Script:MOUNT_DIR
                    & $PopulateList -FilterText $txtSearch.Text
                } catch {
                    Write-Log -LogLevel WARN -Message "FEATURES: Fallo al recargar la cache post-aplicacion."
                }
            }

            $lblStatus.Text = Get-AIOString 'features.status_done'
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'features.msg_completed' $changes $errors),
                (Get-AIOString 'servicios.report_title'), 'OK', 'Information')
        } finally {
            $script:isFeaturesBusy = $false
            $form.Cursor           = [System.Windows.Forms.Cursors]::Default
            $btnApply.Enabled      = $true
            $btnNetFx3.Enabled     = $true
            $txtSearch.Enabled     = $true
        }
    })

    $form.Add_FormClosing({
        if ($script:isFeaturesBusy) {
            [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'servicios.warn_wait_finish'), (Get-AIOString 'drivers.warn_title'), 'OK', 'Warning')
            $_.Cancel = $true
            return
        }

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

    # ------------------------------------------------------------------
    # 6. Mostrar y limpiar
    # ------------------------------------------------------------------
    if (Get-Command -Name 'Initialize-AIOFormToolTips' -ErrorAction SilentlyContinue) { Initialize-AIOFormToolTips -Form $form -ToolTip $toolTip }
    $form.ShowDialog() | Out-Null
    if ($null -ne $toolTip) { $toolTip.Dispose() }
    $form.Dispose()
    $script:cachedFeatures = $null
    [GC]::Collect()
}