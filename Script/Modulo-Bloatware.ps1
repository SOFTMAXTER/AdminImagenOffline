# =================================================================
#  Modulo-Bloatware
#
#  CONTENIDO   : Show-Bloatware-GUI
#  DEPENDENCIAS DEL NUCLEO (heredadas via dot-source):
#    - Write-Log              : registro de eventos
#    - $Script:IMAGE_MOUNTED  : estado de montaje (0 = sin imagen)
#    - $Script:MOUNT_DIR      : ruta al punto de montaje activo
#    - Mount-Hives            : montar colmenas offline del registro
#    - Unmount-Hives          : desmontar colmenas offline del registro
#    - Unlock-Single-Key      : tomar propiedad de una clave especifica
#    - $PSScriptRoot          : ruta base para localizar Catalogos\Bloatware.ps1
#  CARGA       : . "$PSScriptRoot\Modulo-Bloatware.ps1"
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

function Show-Bloatware-GUI {
    param()

    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing

    if ($Script:IMAGE_MOUNTED -eq 0) {
        [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOString 'drivers.mount_first'), (Get-AIOString 'common.error_title'), 'OK', 'Error')
        return
    }

    $script:isBloatwareBusy = $false

    # ------------------------------------------------------------------
    # 2. Construccion del formulario
    # ------------------------------------------------------------------
    $form               = New-Object System.Windows.Forms.Form
    $form.Text          = Get-AIOString 'bloatware.form_title' $Script:MOUNT_DIR
    $form.Size          = New-Object System.Drawing.Size(800, 730)
    $form.StartPosition = "CenterScreen"
    $form.BackColor     = [System.Drawing.Color]::FromArgb(30, 30, 30)
    $form.ForeColor     = [System.Drawing.Color]::White

    $lblTitle          = New-Object System.Windows.Forms.Label
    $lblTitle.Text     = Get-AIOString 'bloatware.title'
    $lblTitle.Font     = New-Object System.Drawing.Font("Segoe UI", 12, [System.Drawing.FontStyle]::Bold)
    $lblTitle.Location = "20, 15"
    $lblTitle.AutoSize = $true
    $form.Controls.Add($lblTitle)

    $lblSearch          = New-Object System.Windows.Forms.Label
    $lblSearch.Text     = Get-AIOString 'bloatware.lbl_search'
    $lblSearch.Location = "20, 50"
    $lblSearch.AutoSize = $true
    $form.Controls.Add($lblSearch)

    $txtSearch          = New-Object System.Windows.Forms.TextBox
    $txtSearch.Location = "70, 48"
    $txtSearch.Size     = "400, 23"
    $form.Controls.Add($txtSearch)

    $chkShowSystem           = New-Object System.Windows.Forms.CheckBox
    $chkShowSystem.Text      = Get-AIOString 'bloatware.chk_show_system'
    $chkShowSystem.Location  = "500, 48"
    $chkShowSystem.AutoSize  = $true
    $chkShowSystem.ForeColor = [System.Drawing.Color]::Salmon
    $form.Controls.Add($chkShowSystem)

    $lv               = New-Object System.Windows.Forms.ListView
    $lv.Location      = "20, 80"
    $lv.Size          = "740, 470"
    $lv.View          = "Details"
    $lv.CheckBoxes    = $true
    $lv.FullRowSelect = $true
    $lv.GridLines     = $true
    $lv.BackColor     = [System.Drawing.Color]::FromArgb(45, 45, 48)
    $lv.ForeColor     = [System.Drawing.Color]::White
    $lv.Columns.Add((Get-AIOString 'bloatware.col_app'), 400) | Out-Null
    $lv.Columns.Add((Get-AIOString 'bloatware.col_category'), 150) | Out-Null
    $lv.Columns.Add((Get-AIOString 'bloatware.col_pkg_id'), 150) | Out-Null
    $form.Controls.Add($lv)

    $lblStatus           = New-Object System.Windows.Forms.Label
    $lblStatus.Text      = Get-AIOString 'bloatware.status_loading'
    $lblStatus.Location  = "20, 560"
    $lblStatus.AutoSize  = $true
    $lblStatus.ForeColor = [System.Drawing.Color]::Yellow
    $form.Controls.Add($lblStatus)

    $progressBar          = New-Object System.Windows.Forms.ProgressBar
    $progressBar.Location = "20, 583"
    $progressBar.Size     = "740, 12"
    $progressBar.Style    = "Continuous"
    $progressBar.Visible  = $false
    $form.Controls.Add($progressBar)

    # Opt-in: la limpieza de apps no reemplaza el Menu Inicio sin esta seleccion.
    $chkStartMenu          = New-Object System.Windows.Forms.CheckBox
    $chkStartMenu.Text     = Get-AIOString 'bloatware.chk_start_menu'
    $chkStartMenu.Location = "20, 610"
    $chkStartMenu.AutoSize = $true
    $chkStartMenu.Checked  = $false
    $form.Controls.Add($chkStartMenu)

    $btnSelectRec           = New-Object System.Windows.Forms.Button
    $btnSelectRec.Text      = Get-AIOString 'bloatware.btn_select_rec'
    $btnSelectRec.Location  = "20, 650"
    $btnSelectRec.Size      = "200, 30"
    $btnSelectRec.BackColor = [System.Drawing.Color]::Orange
    $btnSelectRec.ForeColor = [System.Drawing.Color]::Black
    $btnSelectRec.FlatStyle = "Flat"
    $form.Controls.Add($btnSelectRec)

    $btnRemove           = New-Object System.Windows.Forms.Button
    $btnRemove.Text      = Get-AIOString 'bloatware.btn_remove'
    $btnRemove.Location  = "500, 645"
    $btnRemove.Size      = "260, 40"
    $btnRemove.BackColor = [System.Drawing.Color]::Crimson
    $btnRemove.ForeColor = [System.Drawing.Color]::White
    $btnRemove.FlatStyle = "Flat"
    $btnRemove.Font      = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
    $form.Controls.Add($btnRemove)

    # Ayudas compartidas para los controles del gestor.
    $bloatwareTips = New-Object System.Windows.Forms.ToolTip
    $bloatwareTips.InitialDelay = 400
    $bloatwareTips.ReshowDelay  = 100
    $bloatwareTips.AutoPopDelay = 15000
    $bloatwareTips.ShowAlways   = $true
    $bloatwareTips.SetToolTip($txtSearch, (Get-AIOString 'bloatware.tip_search'))
    $bloatwareTips.SetToolTip($chkShowSystem, (Get-AIOString 'bloatware.tip_show_system'))
    $bloatwareTips.SetToolTip($lv, (Get-AIOString 'bloatware.tip_lv'))
    $bloatwareTips.SetToolTip($chkStartMenu, (Get-AIOString 'bloatware.tip_start_menu'))
    $bloatwareTips.SetToolTip($btnSelectRec, (Get-AIOString 'bloatware.tip_select_rec'))
    $bloatwareTips.SetToolTip($btnRemove, (Get-AIOString 'bloatware.tip_remove'))

    # ------------------------------------------------------------------
    # 3. Estado compartido entre eventos
    # ------------------------------------------------------------------
    $script:cachedApps   = @()
    $script:safePattern  = ""
    $script:bloatPattern = ""

    # ------------------------------------------------------------------
    # 4. Helper: poblar ListView con filtro y toggle de sistema
    # ------------------------------------------------------------------
    $PopulateList = {
        $lv.BeginUpdate()
        $lv.Items.Clear()
        $filter  = $txtSearch.Text.Trim()
        $showSys = $chkShowSystem.Checked

        foreach ($app in $script:cachedApps) {
            $displayName = [string]$app.DisplayName
            $packageName = [string]$app.PackageName

            # Busqueda literal, no regex: evita errores con caracteres como [, (, *, ?
            # y permite buscar tambien por PackageName.
            if ($filter.Length -gt 0 -and
                $displayName.IndexOf($filter, [StringComparison]::OrdinalIgnoreCase) -lt 0 -and
                $packageName.IndexOf($filter, [StringComparison]::OrdinalIgnoreCase) -lt 0) {
                continue
            }

            $catCode = 'NORMAL'
            $type    = Get-AIOString 'bloatware.cat_normal'
            $color   = [System.Drawing.Color]::White

            if ($script:safePattern -and
                ($packageName -match $script:safePattern -or
                 $displayName -match $script:safePattern)) {
                if (-not $showSys) { continue }
                $catCode = 'SYSTEM'
                $type    = Get-AIOString 'bloatware.cat_system_vital'
                $color   = [System.Drawing.Color]::LightGreen
            } elseif ($script:bloatPattern -and
                      ($packageName -match $script:bloatPattern -or
                       $displayName -match $script:bloatPattern)) {
                $catCode = 'BLOATWARE'
                $type    = Get-AIOString 'bloatware.cat_bloatware'
                $color   = [System.Drawing.Color]::Orange
            }

            $item = New-Object System.Windows.Forms.ListViewItem($displayName)
            $item.SubItems.Add($type)        | Out-Null
            $item.SubItems.Add($packageName) | Out-Null
            $item.ForeColor = $color
            $pkgFamily = if ($app.PSObject.Properties['PackageFamilyName']) { [string]$app.PackageFamilyName } else { $null }
            $item.Tag = [PSCustomObject]@{
                PackageName       = $packageName
                PackageFamilyName = $pkgFamily
                CategoryCode      = $catCode
            }
            $lv.Items.Add($item) | Out-Null
        }
        $lv.EndUpdate()
        $lblStatus.Text = Get-AIOString 'bloatware.status_showing' $lv.Items.Count
    }

    # 5. Eventos
    # Carga inicial: catalogo externo + cache DISM del WIM
    $form.Add_Shown({
        $form.Refresh()
        $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor

        $safeList  = @()
        $bloatList = @()
        $appsFile  = Join-Path $PSScriptRoot "Catalogos\Bloatware.ps1"
        if (-not (Test-Path $appsFile)) { $appsFile = Join-Path $PSScriptRoot "Bloatware.ps1" }

        if (Test-Path $appsFile) {
            . $appsFile
            if ($script:AppLists) {
                $safeList  = $script:AppLists.Safe
                $bloatList = $script:AppLists.Bloat
            }
        }

        # Guarda vacia cuando no hay catalogo para evitar que regex vacia matchee todo
        $script:safePattern = if ($safeList.Count -gt 0) {
            ($safeList | ForEach-Object { [regex]::Escape($_) }) -join "|"
        } else { "" }
        $script:bloatPattern = if ($bloatList.Count -gt 0) {
            ($bloatList | ForEach-Object { [regex]::Escape($_) }) -join "|"
        } else { "" }

        try {
            $script:cachedApps = Get-AppxProvisionedPackage -Path $Script:MOUNT_DIR | Sort-Object DisplayName
            & $PopulateList
        } catch {
            $lblStatus.Text = Get-AIOString 'bloatware.status_error' $_
        } finally {
            $form.Cursor = [System.Windows.Forms.Cursors]::Default
        }
    })

    $txtSearch.Add_TextChanged({ & $PopulateList })
    $chkShowSystem.Add_CheckedChanged({ & $PopulateList })

    $btnSelectRec.Add_Click({
        foreach ($item in $lv.Items) {
            $item.Checked = ($item.Tag.CategoryCode -eq 'BLOATWARE')
        }
    })

    # Motor de eliminacion principal
    $btnRemove.Add_Click({
        # Copia estatica: $lv.CheckedItems es una coleccion viva y cambia si se desmarca un item.
        $selectedApps = @(
            foreach ($item in @($lv.CheckedItems)) {
                [PSCustomObject]@{
                    Item              = $item
                    DisplayName       = [string]$item.Text
                    Category          = [string]$item.SubItems[1].Text
                    CategoryCode      = [string]$item.Tag.CategoryCode
                    PackageName       = [string]$item.Tag.PackageName
                    PackageFamilyName = [string]$item.Tag.PackageFamilyName
                    Removed           = $false
                    Error             = $null
                }
            }
        )

        if ($selectedApps.Count -eq 0) {
            Write-Log -LogLevel WARN -Message "AppxManager: Intento de ejecucion sin aplicaciones seleccionadas."
            return
        }

        # Capturar la eleccion para que coincida con lo confirmado durante toda la operacion.
        $applyStartMenu = $chkStartMenu.Checked
        $hasSystemApps = $selectedApps | Where-Object { $_.CategoryCode -eq 'SYSTEM' } | Select-Object -First 1

        # Advertencia reforzada cuando la seleccion incluye apps "Sistema (Vital)":
        # implica desbloqueo profundo del registro, no solo una desinstalacion normal.
        $confirmMsg = if ($hasSystemApps) {
            Get-AIOString 'bloatware.confirm_delete_system' $selectedApps.Count
        } else {
            Get-AIOString 'bloatware.confirm_delete_normal' $selectedApps.Count
        }

        if ($applyStartMenu) {
            $confirmMsg += Get-AIOString 'bloatware.confirm_replace_start'
        } else {
            $confirmMsg += Get-AIOString 'bloatware.confirm_keep_start'
        }

        if ([System.Windows.Forms.MessageBox]::Show(
                $confirmMsg, (Get-AIOString 'drivers.confirm_title'), 'YesNo', 'Warning') -ne 'Yes') {
            Write-Log -LogLevel INFO -Message "AppxManager: El usuario cancelo la eliminacion en el cuadro de confirmacion."
            return
        }

        $script:isBloatwareBusy = $true
        $btnRemove.Enabled      = $false
        $btnSelectRec.Enabled   = $false
        $txtSearch.Enabled      = $false
        $chkShowSystem.Enabled  = $false
        $chkStartMenu.Enabled   = $false
        $form.Cursor            = [System.Windows.Forms.Cursors]::WaitCursor
        $errs    = 0
        $success = 0

        $inboxBase   = "OfflineSoftware\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore\InboxApplications"
        $inboxPSPath = "HKLM:\$inboxBase"

        try {
        # ==============================================================
        # FASE 1: Bypass IsInbox (solo apps marcadas como Sistema Vital)
        # ==============================================================
        if ($hasSystemApps) {
            $lblStatus.Text = Get-AIOString 'bloatware.status_unlocking'; $form.Refresh()

            if (Mount-Hives -Hives @('SOFTWARE')) {
                try {
                    if (Test-Path -LiteralPath $inboxPSPath) {
                        Unlock-Single-Key -SubKeyPath $inboxBase
                        foreach ($appInfo in $selectedApps) {
                            if ($appInfo.CategoryCode -ne 'SYSTEM') { continue }
                            $pkg = $appInfo.PackageName
                            foreach ($key in (Get-ChildItem -LiteralPath $inboxPSPath -ErrorAction SilentlyContinue)) {
                                # Igualdad exacta (case-insensitive) contra el PackageName tal cual lo
                                # devuelve Get-AppxProvisionedPackage (tilde incluido si aplica): la
                                # evidencia real en WindowsApps confirma que Windows preserva el "~"
                                # literal en esta convencion de nombres, no lo reemplaza.
                                if ($key.PSChildName -ieq $pkg) {
                                    $kPath = "$inboxBase\$($key.PSChildName)"
                                    Unlock-Single-Key -SubKeyPath $kPath
                                    try {
                                        Remove-Item -LiteralPath "HKLM:\$kPath" -Recurse -Force -ErrorAction Stop
                                        $Script:SDDL_Backups.Remove($kPath)
                                        Write-Log -LogLevel INFO -Message "AppxManager: Bypass IsInbox aplicado a -> $pkg"
                                    } catch {
                                        Write-Log -LogLevel WARN -Message "AppxManager: Fallo al eliminar clave InboxApplications [$kPath] - $($_.Exception.Message)"
                                    }
                                }
                            }
                        }
                    }
                } finally {
                    if ($Script:SDDL_Backups.ContainsKey($inboxBase)) {
                        Restore-KeyOwner -KeyPath $inboxPSPath
                    }
                    # Garantiza el desmontaje aunque Unlock-Single-Key u otra operacion lance una excepcion.
                    Unmount-Hives
                }
            }
        } else {
            Write-Log -LogLevel INFO -Message "AppxManager: No se detectaron apps del sistema. Omitiendo Fase 1."
        }

        # ==============================================================
        # FASE 2: Eliminacion logica (DISM) + limpieza fisica
        # ==============================================================
        $windowsAppsPath = Join-Path $Script:MOUNT_DIR "Program Files\WindowsApps"

        $progressBar.Value   = 0
        $progressBar.Maximum = $selectedApps.Count
        $progressBar.Visible = $true

        foreach ($appInfo in $selectedApps) {
            $item = $appInfo.Item
            $pkg  = $appInfo.PackageName
            $item.EnsureVisible()
            $lblStatus.Text = Get-AIOString 'bloatware.status_purging' $appInfo.DisplayName; $form.Refresh()
            Write-Log -LogLevel INFO -Message "AppxManager: Intentando purgar paquete -> $pkg"

            $appxRmScratch = $null
            try {
                $appxRmScratch = New-AIODismScratchDir -Prefix 'appxrm'
                Remove-AppxProvisionedPackage -Path $Script:MOUNT_DIR -PackageName $pkg -ScratchDirectory $appxRmScratch -ErrorAction Stop | Out-Null

                # Limpieza fisica de residuos en Program Files\WindowsApps.
                # Ambito limitado SOLO a las carpetas de este paquete: nunca se tocan permisos
                # de apps que no se estan eliminando, y no hace falta restaurar nada despues
                # porque la carpeta termina borrada de todas formas.
                if (Test-Path -LiteralPath $windowsAppsPath) {
                    if (-not [string]::IsNullOrWhiteSpace($pkg)) {
                        # Una app real en WindowsApps casi nunca es UNA sola carpeta: ademas del
                        # paquete "neutral" (que es el que coincide con PackageName, tilde incluido),
                        # suele haber una carpeta de arquitectura (x64/x86) con el contenido real y
                        # carpetas de recursos (idioma, escala). El match exacto contra $pkg solo
                        # encontraba el stub "neutral" y dejaba atras el contenido pesado.
                        # Se filtra por nombre base + version (ambos tomados de $pkg) para cubrir
                        # toda la familia de ESA version especifica, sin tocar otra app ni otra version.
                        $pkgParts = $pkg -split '_'
                        $appNameBase = $pkgParts[0]
                        $appVersion  = if ($pkgParts.Count -gt 1) { $pkgParts[1] } else { $null }

                        $folderFilter = if ($appVersion) { "$appNameBase`_$appVersion`_*" } else { "$appNameBase`_*" }

                        # -Force es obligatorio: las carpetas de paquetes en WindowsApps son
                        # Hidden+System por diseño de Windows y Get-ChildItem las omite sin -Force
                        # (Test-Path si las detecta, por eso el bloque llegaba hasta aqui sin fallar).
                        $residueFolders = @(Get-ChildItem -LiteralPath $windowsAppsPath -Directory -Force -ErrorAction SilentlyContinue |
                            Where-Object { $_.Name -like $folderFilter })

                        if ($residueFolders.Count -eq 0) {
                            Write-Log -LogLevel WARN -Message "AppxManager: No se encontro ninguna carpeta fisica en WindowsApps para [$pkg] (filtro [$folderFilter])."
                        }

                        foreach ($folder in $residueFolders) {
                            try {
                                Write-Log -LogLevel INFO -Message "AppxManager: Destruyendo residuos fisicos -> $($folder.FullName)"
                                # SID *S-1-5-32-544 = Administrators/Administradores, 100% independiente del idioma.
                                # /L evita seguir enlaces simbolicos o junctions fuera de WindowsApps.
                                Enable-Privileges
                                $safeFolderPath = $folder.FullName.TrimEnd('\', '/')
                                $pOwner = $null
                                $pGrant = $null
                                try {
                                    $pOwner = Start-Process "icacls.exe" -ArgumentList "`"$safeFolderPath`" /setowner *S-1-5-32-544 /T /C /L /Q" -Wait -PassThru -WindowStyle Hidden
                                    $pGrant = Start-Process "icacls.exe" -ArgumentList "`"$safeFolderPath`" /grant *S-1-5-32-544:F /T /C /L /Q" -Wait -PassThru -WindowStyle Hidden
                                } finally {
                                    if ($null -ne $pOwner) { $pOwner.Dispose() }
                                    if ($null -ne $pGrant) { $pGrant.Dispose() }
                                }
                                Remove-Item -LiteralPath $folder.FullName -Recurse -Force -ErrorAction Stop
                            } catch {
                                Write-Log -LogLevel WARN -Message "AppxManager: No se pudo eliminar residuo fisico [$($folder.FullName)] - $($_.Exception.Message)"
                            }
                        }
                    }
                }

                $appInfo.Removed = $true
                $item.ForeColor  = [System.Drawing.Color]::Gray
                $removedTag = Get-AIOString 'bloatware.tag_removed'
                if (-not $item.Text.EndsWith($removedTag, [System.StringComparison]::Ordinal)) { $item.Text += $removedTag }
                $item.Checked    = $false
                $success++
                Write-Log -LogLevel INFO -Message "AppxManager: Paquete y archivos fisicos destruidos con exito."
            } catch {
                $errs++
                $appInfo.Error  = $_.Exception.Message
                $item.ForeColor = [System.Drawing.Color]::Red
                Write-Log -LogLevel ERROR -Message "AppxManager: Falla al eliminar paquete [$pkg] - $($_.Exception.Message)"
            } finally {
                Remove-AIODismScratchDir -Path $appxRmScratch
                $progressBar.Value = [Math]::Min($progressBar.Value + 1, $progressBar.Maximum)
                $form.Refresh()
                [System.Windows.Forms.Application]::DoEvents()
            }
        }

        # ==============================================================
        # FASE 2.5: Plantilla del Menu Inicio (opcional, solo con seleccion explicita)
        # ==============================================================
        if ($applyStartMenu) {
            $lblStatus.Text = Get-AIOString 'bloatware.status_start_menu'; $form.Refresh()
            Write-Log -LogLevel ACTION -Message "StartMenu: Inyectando plantillas minimalistas W10/W11."

            try {
                $shellPath = Join-Path $Script:MOUNT_DIR "Users\Default\AppData\Local\Microsoft\Windows\Shell"
                if (-not (Test-Path -LiteralPath $shellPath)) { New-Item -Path $shellPath -ItemType Directory -Force | Out-Null }

                # Respaldar y neutralizar la plantilla base de Microsoft si existe
                $defaultLayoutPath = Join-Path $shellPath "DefaultLayouts.xml"
                if (Test-Path -LiteralPath $defaultLayoutPath) {
                    Move-Item -LiteralPath $defaultLayoutPath -Destination (Join-Path $shellPath "DefaultLayouts.xml.bak") -Force -ErrorAction SilentlyContinue
                }

                # Plantilla W10 (XML): panel derecho colapsado, sin tiles
                $xmlContent = @"
<LayoutModificationTemplate xmlns="http://schemas.microsoft.com/Start/2014/LayoutModification" xmlns:defaultlayout="http://schemas.microsoft.com/Start/2014/FullDefaultLayout" xmlns:start="http://schemas.microsoft.com/Start/2014/StartLayout" Version="1">
  <LayoutOptions StartTileGroupCellWidth="6" />
  <DefaultLayoutOverride>
    <StartLayoutCollection>
      <defaultlayout:StartLayout GroupCellWidth="6" />
    </StartLayoutCollection>
  </DefaultLayoutOverride>
</LayoutModificationTemplate>
"@
                $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
                [System.IO.File]::WriteAllText((Join-Path $shellPath "LayoutModification.xml"), $xmlContent, $utf8NoBom)

                # Plantilla W11 (JSON): solo Edge y Configuracion como pines
                $jsonContent = @"
{
  "primaryOEMPins": [
    { "desktopAppLink": "%ALLUSERSPROFILE%\\Microsoft\\Windows\\Start Menu\\Programs\\Microsoft Edge.lnk" },
    { "packagedAppId": "windows.immersivecontrolpanel_cw5n1h2txyewy!microsoft.windows.immersivecontrolpanel" }
  ],
  "secondaryOEMPins": [],
  "firstRunOEMPins": [],
  "pinnedList": [
    { "desktopAppLink": "%ALLUSERSPROFILE%\\Microsoft\\Windows\\Start Menu\\Programs\\Microsoft Edge.lnk" },
    { "packagedAppId": "windows.immersivecontrolpanel_cw5n1h2txyewy!microsoft.windows.immersivecontrolpanel" }
  ]
}
"@
                [System.IO.File]::WriteAllText((Join-Path $shellPath "LayoutModification.json"), $jsonContent, $utf8NoBom)

                Write-Log -LogLevel INFO -Message "StartMenu: Plantillas minimalistas inyectadas con exito."
            } catch {
                Write-Log -LogLevel WARN -Message "StartMenu: Falla al inyectar plantillas - $($_.Exception.Message)"
            }
        } else {
            Write-Log -LogLevel INFO -Message "StartMenu: Plantillas conservadas; la opcion de aplicar plantilla esta desmarcada."
        }

        # ==============================================================
        # FASE 3: Vacunas anti-reinstalacion + GPOs de interfaz
        # Cubre W10 22H2, W11 22H2/23H2/24H2+ y edicion Home
        # ==============================================================
        $lblStatus.Text = Get-AIOString 'bloatware.status_polishing'; $form.Refresh()

        if (Mount-Hives -Hives @('SOFTWARE', 'USER')) {
          try {
            # 3.0 Marcar paquetes eliminados como Deprovisioned usando PackageFamilyName.
            # Un solo handle .NET RegistryKey con fast-path (desbloqueo solo si el kernel niega acceso).
            $deprovSubKey = "OfflineSoftware\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore\Deprovisioned"
            $deprovKey = $null
            $beforeDeprovTracked = @($Script:SDDL_Backups.Keys)
            try {
                $deprovKey = Open-AIOOfflineRegistryKey -SubPath $deprovSubKey -CreateIfMissing
                if ($null -ne $deprovKey) {
                    foreach ($appInfo in ($selectedApps | Where-Object { $_.Removed })) {
                        try {
                            $familyName = $appInfo.PackageFamilyName
                            if ([string]::IsNullOrWhiteSpace($familyName)) {
                                if ($appInfo.PackageName -match '^([^_]+)_[^_]+_[^_]+_[^_]*_([a-z0-9]{13})$') {
                                    $familyName = "$($Matches[1])_$($Matches[2])"
                                } else {
                                    $familyName = $appInfo.PackageName
                                }
                            }
                            $child = $deprovKey.CreateSubKey($familyName)
                            if ($null -ne $child) { $child.Dispose() }
                            Write-Log -LogLevel INFO -Message "AppxManager: Marcado como Deprovisioned -> $familyName"
                        } catch {
                            Write-Log -LogLevel WARN -Message "AppxManager: Fallo al marcar [$($appInfo.PackageName)] como Deprovisioned - $($_.Exception.Message)"
                        }
                    }
                }
            } catch {
                Write-Log -LogLevel WARN -Message "AppxManager: Fallo al preparar clave Deprovisioned - $($_.Exception.Message)"
            } finally {
                if ($null -ne $deprovKey) { $deprovKey.Dispose(); $deprovKey = $null }
                $toRestoreDeprov = @($Script:SDDL_Backups.Keys | Where-Object { $_ -notin $beforeDeprovTracked })
                if ($Script:SDDL_Backups.ContainsKey($deprovSubKey) -and $toRestoreDeprov -notcontains $deprovSubKey) {
                    $toRestoreDeprov += $deprovSubKey
                }
                foreach ($rk in $toRestoreDeprov) {
                    Restore-KeyOwner -KeyPath "HKLM:\$rk"
                }
            }

            # ── Vacuna A: ContentDeliveryManager — NTUSER.DAT (nivel usuario) ──
            # Separada de las GPOs de maquina para que Boot/WinPE no bloquee el resto.
            try {
                $offlineUserCheck = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('OfflineUser', $false)
                $hasOfflineUser = ($null -ne $offlineUserCheck)
                if ($offlineUserCheck) { $offlineUserCheck.Dispose() }

                if ($hasOfflineUser) {
                    Set-AIOOfflineRegistryValues -SubPath 'OfflineUser\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' -DefaultType DWord -Values @{
                        'OemPreInstalledAppsEnabled'     = 0
                        'PreInstalledAppsEnabled'        = 0
                        'SilentInstalledAppsEnabled'     = 0
                        'ContentDeliveryAllowed'         = 0
                        'PreInstalledAppsEverEnabled'    = 1
                        'SubscribedContentEnabled'       = 0
                        'SubscribedContent-338380Enabled'= 0
                        'SubscribedContent-338388Enabled'= 0
                        'SubscribedContent-338389Enabled'= 0
                        'SubscribedContent-353694Enabled'= 0
                        'SubscribedContent-353696Enabled'= 0
                        'SystemPaneSuggestionsEnabled'   = 0
                    }
                    Set-AIOOfflineRegistryValues -SubPath 'OfflineUser\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' -DefaultType DWord -Values @{
                        'ShowSyncProviderNotifications' = 0
                    }
                    Set-AIOOfflineRegistryValues -SubPath 'OfflineUser\Software\Policies\Microsoft\Windows\CloudContent' -DefaultType DWord -Values @{
                        'DisableThirdPartySuggestions'                 = 1
                        'DisableTailoredExperiencesWithDiagnosticData' = 1
                    }
                    Write-Log -LogLevel INFO -Message "AppxManager: Vacunas de usuario aplicadas en OfflineUser."
                } else {
                    Write-Log -LogLevel WARN -Message "AppxManager: OfflineUser no esta montado. Omitiendo vacunas de usuario CDM."
                }
            } catch {
                Write-Log -LogLevel WARN -Message "AppxManager: Fallo parcial en vacunas de usuario CDM - $($_.Exception.Message)"
            }

            # ── Vacunas/GPOs de maquina — SOFTWARE\Policies ──
            try {
                # Escritura directa del valor de politica (en vez de via gpedit.msc): esto ya
                # cubre tambien ediciones Home, donde el editor de GPO no esta disponible pero
                # el registro subyacente si se respeta.
                Set-AIOOfflineRegistryValues -SubPath 'OfflineSoftware\Policies\Microsoft\Windows\CloudContent' -DefaultType DWord -Values @{
                    'DisableWindowsConsumerFeatures'     = 1
                    'DisableConsumerAccountStateContent' = 1
                    'DisableCloudOptimizedContent'       = 1
                }

                # GPOs de barra lateral del Explorador (W10).
                Set-AIOOfflineRegistryValues -SubPath 'OfflineSoftware\Policies\Microsoft\Windows\Explorer' -DefaultType DWord -Values @{
                    'HideDocumentsGroup' = 1
                    'HidePicturesGroup'  = 1
                    'HideMusicGroup'     = 1
                    'HideDownloadsGroup' = 1
                    'HideVideosGroup'    = 1
                }

                Write-Log -LogLevel INFO -Message "AppxManager: GPOs de maquina aplicadas (CloudContent + W11-24H2 + Home + Explorer sidebar)."
            } catch {
                Write-Log -LogLevel WARN -Message "AppxManager: Fallo parcial en GPOs de maquina - $($_.Exception.Message)"
            }

          } finally {
            # Garantiza el desmontaje aunque algo inesperado falle fuera de los try/catch internos.
            $lblStatus.Text = Get-AIOString 'bloatware.status_saving_reg'; $form.Refresh()
            Unmount-Hives
          }
        }

        } catch {
            $errs++
            Write-Log -LogLevel ERROR -Message "AppxManager: Error inesperado durante el proceso de limpieza - $($_.Exception.Message)"
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'bloatware.msg_unexpected_err' $_.Exception.Message),
                (Get-AIOString 'common.error_title'), 'OK', 'Error') | Out-Null
        } finally {
            # ==============================================================
            # Finalizacion y refresco del catalogo visual (siempre se ejecuta)
            # ==============================================================
            $progressBar.Visible    = $false
            $script:isBloatwareBusy = $false
            $btnRemove.Enabled      = $true
            $btnSelectRec.Enabled   = $true
            $txtSearch.Enabled      = $true
            $chkShowSystem.Enabled  = $true
            $chkStartMenu.Enabled   = $true
            $form.Cursor            = [System.Windows.Forms.Cursors]::Default
            $lblStatus.Text         = Get-AIOString 'bloatware.status_done' $success $errs

            Write-Log -LogLevel ACTION -Message "AppxManager: Proceso de limpieza finalizado. Exitos: $success | Errores: $errs"

            if ($errs -gt 0) {
                $failedDetail = ($selectedApps | Where-Object { -not $_.Removed -and $_.Error } |
                    ForEach-Object { " - $($_.DisplayName): $($_.Error)" }) -join "`n"
                if ($failedDetail) {
                    [System.Windows.Forms.MessageBox]::Show(
                        (Get-AIOString 'bloatware.msg_partial_err' $success $errs $failedDetail),
                        (Get-AIOString 'bloatware.msg_partial_err_title'), 'OK', 'Warning') | Out-Null
                }
            }

            try {
                $script:cachedApps = Get-AppxProvisionedPackage -Path $Script:MOUNT_DIR | Sort-Object DisplayName
                & $PopulateList
            } catch {
                Write-Log -LogLevel WARN -Message "AppxManager: Fallo al refrescar el catalogo tras la limpieza - $($_.Exception.Message)"
            }
        }
    })

    $form.Add_FormClosing({ 
        if ($script:isBloatwareBusy) {
            [System.Windows.Forms.MessageBox]::Show(
                (Get-AIOString 'servicios.warn_wait_finish'),
                (Get-AIOString 'drivers.warn_title'), 'OK', 'Warning') | Out-Null
            $_.Cancel = $true
            return
        }

        $confirm = [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOString 'bloatware.confirm_exit'),
            (Get-AIOString 'metadata.confirm_exit_title'), 
            [System.Windows.Forms.MessageBoxButtons]::YesNo, 
            [System.Windows.Forms.MessageBoxIcon]::Question
        )

        if ($confirm -eq 'No') {
            $_.Cancel = $true
        }
    })

    if (Get-Command -Name 'Initialize-AIOFormToolTips' -ErrorAction SilentlyContinue) { Initialize-AIOFormToolTips -Form $form -ToolTip $bloatwareTips }
    $form.ShowDialog() | Out-Null
    if ($null -ne $lv) { $lv.Dispose() }
    $bloatwareTips.Dispose()
    $form.Dispose()
    [GC]::Collect()
    $script:cachedApps = $null
    [GC]::WaitForPendingFinalizers()
}