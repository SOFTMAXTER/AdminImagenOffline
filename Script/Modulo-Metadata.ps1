# =================================================================
#  Modulo-Metadata
#
#  CONTENIDO   : Show-WimMetadata-GUI
#  DEPENDENCIAS: Write-Log (provista por el nucleo via dot-source)
#  CARGA       : . "$PSScriptRoot\Modulo-Metadata.ps1"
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

. (Join-Path $PSScriptRoot 'Metadata-Comun.ps1')

function Show-WimMetadata-GUI {

    # 2. Cargar dependencias de UI y XML
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    Add-Type -AssemblyName System.Xml
    Add-Type -AssemblyName System.Xml.Linq

    # 3. Motor C# — P/Invoke sobre wimgapi.dll
    $wimEngineSource = @"
using System;
using System.Text;
using System.Runtime.InteropServices;
using System.ComponentModel;
using System.Xml.Linq;
using System.Linq;
using System.IO;

public class WimMasterEngine
{
    private const uint WIM_GENERIC_READ  = 0x80000000;
    private const uint WIM_GENERIC_WRITE = 0x40000000;
    private const uint WIM_OPEN_EXISTING = 3;

    [DllImport("wimgapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr WIMCreateFile(string pszWimPath, uint dwDesiredAccess, uint dwCreationDisposition, uint dwFlagsAndAttributes, uint dwCompressionType, out uint pdwCreationResult);

    [DllImport("wimgapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool WIMSetTemporaryPath(IntPtr hWim, string pszPath);

    [DllImport("wimgapi.dll", SetLastError = true)]
    private static extern IntPtr WIMLoadImage(IntPtr hWim, uint dwImageIndex);

    [DllImport("wimgapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool WIMGetImageInformation(IntPtr hImage, out IntPtr pInfoHdr, out uint dwcbInfoHdr);

    [DllImport("wimgapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool WIMSetImageInformation(IntPtr hImage, IntPtr pInfoHdr, uint cbInfoHdr);

    [DllImport("wimgapi.dll", SetLastError = true)]
    private static extern bool WIMCloseHandle(IntPtr hObject);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr LocalFree(IntPtr hMem);

    private static void SetElementValue(XElement parent, string elementName, string value)
    {
        XElement el = parent.Element(elementName);
        if (el == null) {
            if (!string.IsNullOrEmpty(value)) parent.Add(new XElement(elementName, value));
        } else {
            el.Value = value ?? "";
        }
    }

    private static void ForceSafeTempPath(IntPtr hWim)
    {
        try {
            string sysTemp = Path.GetTempPath();
            WIMSetTemporaryPath(hWim, sysTemp);
        } catch { }
    }

    public static string GetImageXml(string wimPath, int index)
    {
        GC.Collect(); GC.WaitForPendingFinalizers();
        IntPtr hWim = IntPtr.Zero; IntPtr hImg = IntPtr.Zero; IntPtr pInfo = IntPtr.Zero;

        try {
            uint res;
            hWim = WIMCreateFile(wimPath, WIM_GENERIC_READ, WIM_OPEN_EXISTING, 0, 0, out res);
            if (hWim == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
            ForceSafeTempPath(hWim);

            hImg = WIMLoadImage(hWim, (uint)index);
            if (hImg == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());

            uint size;
            if (!WIMGetImageInformation(hImg, out pInfo, out size))
                throw new Win32Exception(Marshal.GetLastWin32Error());

            string xmlRaw = (size >= 2) ? Marshal.PtrToStringUni(pInfo, (int)(size / 2)).TrimEnd('\0') : string.Empty;
            if (xmlRaw.StartsWith("\uFEFF")) xmlRaw = xmlRaw.Substring(1);
            return xmlRaw;
        }
        finally {
            if (pInfo != IntPtr.Zero) LocalFree(pInfo);
            if (hImg != IntPtr.Zero) WIMCloseHandle(hImg);
            if (hWim != IntPtr.Zero) WIMCloseHandle(hWim);
        }
    }

    public static void WriteImageMetadata(string wimPath, int index, string name, string desc, string dispName, string dispDesc, string editionId)
    {
        GC.Collect(); GC.WaitForPendingFinalizers();
        IntPtr hWim = IntPtr.Zero; IntPtr hImg = IntPtr.Zero; IntPtr pInfo = IntPtr.Zero; IntPtr pXmlBuffer = IntPtr.Zero;

        try {
            uint res;
            hWim = WIMCreateFile(wimPath, WIM_GENERIC_WRITE | WIM_GENERIC_READ, WIM_OPEN_EXISTING, 0, 0, out res);
            if (hWim == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
            ForceSafeTempPath(hWim);

            hImg = WIMLoadImage(hWim, (uint)index);
            if (hImg == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());

            // 1. Leer XML actual acotado por el tamano devuelto por WIMGAPI
            uint size;
            if (!WIMGetImageInformation(hImg, out pInfo, out size)) throw new Win32Exception(Marshal.GetLastWin32Error());
            string currentXml = (size >= 2) ? Marshal.PtrToStringUni(pInfo, (int)(size / 2)).TrimEnd('\0') : string.Empty;
            LocalFree(pInfo);
            pInfo = IntPtr.Zero;
            bool hadBom = currentXml.StartsWith("\uFEFF");
            if (hadBom) currentXml = currentXml.Substring(1);

            // 2. Modificar XML en memoria
            XDocument doc = XDocument.Parse(currentXml);
            XElement root = doc.Root;
            SetElementValue(root, "NAME", name);
            SetElementValue(root, "DESCRIPTION", desc);
            SetElementValue(root, "DISPLAYNAME", dispName);
            SetElementValue(root, "DISPLAYDESCRIPTION", dispDesc);

            XElement windowsNode = root.Element("WINDOWS");
            if (windowsNode == null && !string.IsNullOrEmpty(editionId)) {
                windowsNode = new XElement("WINDOWS");
                root.Add(windowsNode);
            }
            if (windowsNode != null) {
                SetElementValue(windowsNode, "EDITIONID", editionId);
            }

            // Omitir cabecera XML con encoding inconsistente y conservar BOM UTF-16 esperado por WIMGAPI
            string newXmlString = "\uFEFF" + doc.ToString(SaveOptions.None);

            // 3. Escribir XML nuevo (incluir terminador nulo UTF-16 en el conteo de bytes)
            pXmlBuffer = Marshal.StringToHGlobalUni(newXmlString);
            if (!WIMSetImageInformation(hImg, pXmlBuffer, (uint)((newXmlString.Length + 1) * 2)))
                throw new Win32Exception(Marshal.GetLastWin32Error());
        }
        finally {
            if (pInfo != IntPtr.Zero) LocalFree(pInfo);
            if (pXmlBuffer != IntPtr.Zero) Marshal.FreeHGlobal(pXmlBuffer);
            if (hImg != IntPtr.Zero) WIMCloseHandle(hImg);
            if (hWim != IntPtr.Zero) WIMCloseHandle(hWim);
            GC.Collect();
        }
    }

    public static int GetImageCount(string wimPath)
    {
        GC.Collect(); IntPtr hWim = IntPtr.Zero;
        try {
            uint res;
            hWim = WIMCreateFile(wimPath, WIM_GENERIC_READ, WIM_OPEN_EXISTING, 0, 0, out res);
            if (hWim == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
            ForceSafeTempPath(hWim);
            return GetImageCountNative(hWim);
        }
        finally { if (hWim != IntPtr.Zero) WIMCloseHandle(hWim); }
    }

    [DllImport("wimgapi.dll", EntryPoint="WIMGetImageCount")]
    private static extern int GetImageCountNative(IntPtr hWim);
}
"@

    # 4. Compilacion — guarda en el tipo solo una vez por sesion de PS
    try {
        if (-not ([System.Management.Automation.PSTypeName]'WimMasterEngine').Type) {
            if ($PSVersionTable.PSEdition -eq 'Core') {
                Add-Type -TypeDefinition $wimEngineSource -Language CSharp
            } else {
                $refs = @("System.Xml", "System.Xml.Linq", "System.Core")
                Add-Type -TypeDefinition $wimEngineSource -Language CSharp -ReferencedAssemblies $refs
            }
        }
    } catch {
        [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOString 'metadata.compile_error' $_.Exception.Message),
            (Get-AIOString 'metadata.critical_error_title'), 'OK', 'Error'
        )
        return
    }

    # 5. Construccion del formulario
    $form = New-Object System.Windows.Forms.Form
    $form.Text            = Get-AIOString 'metadata.form_title'
    $form.Size            = New-Object System.Drawing.Size(850, 660)
    $form.StartPosition   = "CenterScreen"
    $form.BackColor       = [System.Drawing.Color]::FromArgb(30, 30, 30)
    $form.ForeColor       = [System.Drawing.Color]::White
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox     = $false

    # -- Selector de archivo --
    $lblFile          = New-Object System.Windows.Forms.Label
    $lblFile.Text     = Get-AIOString 'metadata.lbl_file'
    $lblFile.Location = "20, 20"
    $lblFile.AutoSize = $true
    $form.Controls.Add($lblFile)

    $txtPath           = New-Object System.Windows.Forms.TextBox
    $txtPath.Location  = "80, 18"
    $txtPath.Size      = "600, 23"
    $txtPath.ReadOnly  = $true
    $txtPath.BackColor = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $txtPath.ForeColor = [System.Drawing.Color]::White
    $form.Controls.Add($txtPath)

    $btnBrowse           = New-Object System.Windows.Forms.Button
    $btnBrowse.Text      = "..."
    $btnBrowse.Location  = "690, 17"
    $btnBrowse.Size      = "40, 25"
    $btnBrowse.BackColor = [System.Drawing.Color]::Gray
    $btnBrowse.FlatStyle = "Flat"
    $form.Controls.Add($btnBrowse)

    # -- Selector de indice --
    $lblIdx          = New-Object System.Windows.Forms.Label
    $lblIdx.Text     = Get-AIOString 'metadata.lbl_index'
    $lblIdx.Location = "20, 60"
    $lblIdx.AutoSize = $true
    $form.Controls.Add($lblIdx)

    $cmbIndex               = New-Object System.Windows.Forms.ComboBox
    $cmbIndex.Location      = "80, 58"
    $cmbIndex.Size          = "600, 25"
    $cmbIndex.DropDownStyle = "DropDownList"
    $cmbIndex.BackColor     = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $cmbIndex.ForeColor     = [System.Drawing.Color]::White
    $form.Controls.Add($cmbIndex)

    # -- Auto-completador de Edición --
    $lblAutoEd          = New-Object System.Windows.Forms.Label
    $lblAutoEd.Text     = Get-AIOString 'metadata.lbl_templates'
    $lblAutoEd.Location = "20, 100"
    $lblAutoEd.AutoSize = $true
    $form.Controls.Add($lblAutoEd)

    $cmbEditionAuto               = New-Object System.Windows.Forms.ComboBox
    $cmbEditionAuto.Location      = "110, 98"
    $cmbEditionAuto.Size          = "570, 25"
    $cmbEditionAuto.DropDownStyle = "DropDownList"
    $cmbEditionAuto.BackColor     = [System.Drawing.Color]::FromArgb(50, 50, 50)
    $cmbEditionAuto.ForeColor     = [System.Drawing.Color]::Yellow
    $cmbEditionAuto.Enabled       = $false
    $form.Controls.Add($cmbEditionAuto)

    # -- Grid de metadatos --
    $dgv                             = New-Object System.Windows.Forms.DataGridView
    $dgv.Location                    = "20, 140"
    $dgv.Size                        = "790, 390"
    $dgv.AllowUserToAddRows          = $false
    $dgv.AllowUserToDeleteRows       = $false
    $dgv.RowHeadersVisible           = $false
    $dgv.AutoSizeColumnsMode         = "Fill"
    $dgv.BackgroundColor             = [System.Drawing.Color]::FromArgb(40, 40, 40)
    $dgv.GridColor                   = [System.Drawing.Color]::Gray
    $dgv.DefaultCellStyle.BackColor  = [System.Drawing.Color]::FromArgb(40, 40, 40)
    $dgv.DefaultCellStyle.ForeColor  = [System.Drawing.Color]::White
    $dgv.DefaultCellStyle.SelectionBackColor = [System.Drawing.Color]::SteelBlue
    $dgv.Columns.Add("Prop", (Get-AIOString 'metadata.col_prop')) | Out-Null
    $dgv.Columns.Add("Val",  (Get-AIOString 'metadata.col_val'))  | Out-Null
    $dgv.Columns[0].ReadOnly   = $true
    $dgv.Columns[0].FillWeight = 30
    foreach ($column in $dgv.Columns) { $column.SortMode = 'NotSortable' }
    $form.Controls.Add($dgv)

    # -- Boton guardar y etiqueta de estado --
    $btnSave           = New-Object System.Windows.Forms.Button
    $btnSave.Text      = Get-AIOString 'metadata.btn_save'
    $btnSave.Location  = "550, 550"
    $btnSave.Size      = "260, 40"
    $btnSave.BackColor = [System.Drawing.Color]::SeaGreen
    $btnSave.ForeColor = [System.Drawing.Color]::White
    $btnSave.FlatStyle = "Flat"
    $btnSave.Enabled   = $false
    $form.Controls.Add($btnSave)

    $lblStatus          = New-Object System.Windows.Forms.Label
    $lblStatus.Location = "20, 560"
    $lblStatus.Size     = "500, 25"
    $lblStatus.ForeColor = [System.Drawing.Color]::Yellow
    $lblStatus.Text     = Get-AIOString 'metadata.status_ready'
    $form.Controls.Add($lblStatus)

    # Helper local para detectar si el WIM objetivo esta actualmente montado
    $testWimMounted = {
        param([string]$WimPath)
        if ([string]::IsNullOrWhiteSpace($WimPath)) { return $false }
        $normTarget = if (Get-Command ConvertTo-AIOMountPath -ErrorAction SilentlyContinue) {
            ConvertTo-AIOMountPath -Path $WimPath
        } else {
            try { [IO.Path]::GetFullPath($WimPath).TrimEnd('\') } catch { $WimPath.Trim() }
        }
        if ($Script:IMAGE_MOUNTED -eq 1 -and -not [string]::IsNullOrWhiteSpace($Script:WIM_FILE_PATH)) {
            $normActive = if (Get-Command ConvertTo-AIOMountPath -ErrorAction SilentlyContinue) {
                ConvertTo-AIOMountPath -Path $Script:WIM_FILE_PATH
            } else {
                try { [IO.Path]::GetFullPath($Script:WIM_FILE_PATH).TrimEnd('\') } catch { $Script:WIM_FILE_PATH.Trim() }
            }
            if ([string]::Equals($normTarget, $normActive, [StringComparison]::OrdinalIgnoreCase)) { return $true }
        }
        if (Get-Command Get-AIOMountedImages -ErrorAction SilentlyContinue) {
            foreach ($mnt in @(Get-AIOMountedImages)) {
                if ([string]::IsNullOrWhiteSpace($mnt.ImageFile)) { continue }
                $normMnt = if (Get-Command ConvertTo-AIOMountPath -ErrorAction SilentlyContinue) {
                    ConvertTo-AIOMountPath -Path $mnt.ImageFile
                } else {
                    try { [IO.Path]::GetFullPath($mnt.ImageFile).TrimEnd('\') } catch { $mnt.ImageFile.Trim() }
                }
                if ([string]::Equals($normTarget, $normMnt, [StringComparison]::OrdinalIgnoreCase)) { return $true }
            }
        }
        return $false
    }

    # ---------------------------------------------------------------
    # EVENTO: Boton "..." — abrir archivo WIM y poblar el ComboBox
    # ---------------------------------------------------------------
    $btnBrowse.Add_Click({
        $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'OpenFile' -Filter "WIM|*.wim" -Owner $form
        if ($dlgRes.Accepted -and $dlgRes.Path) {
            $txtPath.Text = $dlgRes.Path
            $cmbIndex.Items.Clear()
            $cmbEditionAuto.Items.Clear()
            $cmbEditionAuto.Enabled = $false
            $dgv.Rows.Clear()
            $btnSave.Enabled  = $false
            $lblStatus.Text   = Get-AIOString 'metadata.status_scanning'
            $form.Refresh()

            try {
                $count = [WimMasterEngine]::GetImageCount($dlgRes.Path)
                if ($count -gt 0) {
                    for ($i = 1; $i -le $count; $i++) {
                        $name = Get-AIOString 'common.unknown'
                        try {
                            $xmlRaw = [WimMasterEngine]::GetImageXml($dlgRes.Path, $i)
                            $xml    = [System.Xml.Linq.XDocument]::Parse($xmlRaw)
                            $nameEl = $xml.Root.Element("NAME")
                            if ($null -ne $nameEl) { $name = $nameEl.Value }
                        } catch {}
                        $cmbIndex.Items.Add("[$i] $name")
                    }
                    $cmbIndex.SelectedIndex = 0
                    $lblStatus.Text = Get-AIOString 'metadata.status_loaded'
                } else {
                    $lblStatus.Text = Get-AIOString 'metadata.status_read_error'
                    [System.Windows.Forms.MessageBox]::Show(
                        (Get-AIOString 'errors.e335'),
                        (Get-AIOString 'common.error_title'), 'OK', 'Warning'
                    )
                }
            } catch {
                $lblStatus.Text = Get-AIOString 'metadata.status_read_error'
                [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'metadata.msg_error' $_.Exception.Message))
            }
        }
    })

    # ---------------------------------------------------------------
    # EVENTO: Cambio de indice — mostrar metadatos y poblar desplegable
    # ---------------------------------------------------------------
    $cmbIndex.Add_SelectedIndexChanged({
        if ($txtPath.Text -and $cmbIndex.SelectedIndex -ge 0) {
            $idx = $cmbIndex.SelectedIndex + 1
            $dgv.Rows.Clear()
            $btnSave.Enabled = $false
            $cmbEditionAuto.Enabled = $false
            try {
                $xml = [System.Xml.Linq.XDocument]::Parse(
                    [WimMasterEngine]::GetImageXml($txtPath.Text, $idx)
                )
                $img = $xml.Root

                # Helper inline para leer nodos de forma segura
                function Get-NodeVal($el, $name) {
                    $x = $el.Element($name)
                    if ($null -ne $x) { return $x.Value } else { return "" }
                }

                # Filas editables (0 a 4)
                $r0 = $dgv.Rows.Add((Get-AIOString 'metadata.prop_name'),         (Get-NodeVal $img "NAME"));               $dgv.Rows[$r0].Tag = "Nombre"
                $r1 = $dgv.Rows.Add((Get-AIOString 'metadata.prop_desc'),         (Get-NodeVal $img "DESCRIPTION"));        $dgv.Rows[$r1].Tag = "Descripcion"
                $r2 = $dgv.Rows.Add((Get-AIOString 'metadata.prop_display_name'), (Get-NodeVal $img "DISPLAYNAME"));        $dgv.Rows[$r2].Tag = "Nombre Mostrado"
                $r3 = $dgv.Rows.Add((Get-AIOString 'metadata.prop_display_desc'), (Get-NodeVal $img "DISPLAYDESCRIPTION")); $dgv.Rows[$r3].Tag = "Descripcion Mostrada"

                $winNode   = $img.Element("WINDOWS")
                $editionId = ""
                if ($null -ne $winNode) { $editionId = Get-NodeVal $winNode "EDITIONID" }
                $r4 = $dgv.Rows.Add((Get-AIOString 'metadata.prop_edition_id'), $editionId); $dgv.Rows[$r4].Tag = "ID de Edicion"

                # Filas de solo lectura
                # A) Arquitectura
                $archVal = if ($null -ne $winNode) { Get-NodeVal $winNode "ARCH" } else { "" }
                $archStr = switch ($archVal) { "0" {"x86"} "9" {"x64"} "12" {"ARM64"} default {$archVal} }
                $rowArch = $dgv.Rows.Add((Get-AIOString 'metadata.prop_arch'), $archStr)

                # B) Version (Logica crucial para detectar Win10 vs Win11)
                $verStr   = ""
                $buildNum = 0
                if ($null -ne $winNode) {
                    $vNode = $winNode.Element("VERSION")
                    if ($null -ne $vNode) {
                        [void][int]::TryParse((Get-NodeVal $vNode 'BUILD'), [ref]$buildNum)
                        $verStr = "$(Get-NodeVal $vNode 'MAJOR').$(Get-NodeVal $vNode 'MINOR').$buildNum.$(Get-NodeVal $vNode 'SPBUILD')"
                    }
                }
                $rowVer = $dgv.Rows.Add((Get-AIOString 'metadata.prop_version'), $verStr)

                # Las mismas reglas se usan al preparar indices en el integrador.
                $metadataImage = [pscustomobject]@{
                    Name = Get-NodeVal $img 'NAME'
                    Edition = $editionId; Build = $buildNum
                    Flags = Get-NodeVal $img 'FLAGS'
                    ProductType = if ($null -ne $winNode) { Get-NodeVal $winNode 'PRODUCTTYPE' } else { '' }
                    InstallationType = if ($null -ne $winNode) { Get-NodeVal $winNode 'INSTALLATIONTYPE' } else { '' }
                }
                $cmbEditionAuto.Items.Clear()
                [void]$cmbEditionAuto.Items.Add((Get-AIOString 'metadata.tpl_placeholder'))
                $choices = @(Get-AIOWimEditionChoices $metadataImage)
                foreach ($ed in $choices) { [void]$cmbEditionAuto.Items.Add($ed) }
                $cmbEditionAuto.Tag = $metadataImage
                $cmbEditionAuto.SelectedIndex = 0
                $cmbEditionAuto.Enabled = $choices.Count -gt 0

                # C) Tamaño en GB
                $bytesStr    = Get-NodeVal $img "TOTALBYTES"
                $sizeDisplay = ""
                if ($bytesStr -match "^\d+$") {
                    $sizeDisplay = "$([math]::Round([long]$bytesStr / 1GB, 2)) GB"
                }
                $rowSize = $dgv.Rows.Add((Get-AIOString 'metadata.prop_size'), $sizeDisplay)

                # D) Fecha de creacion
                $dateStr = ""
                $cTime   = $img.Element("CREATIONTIME")
                if ($null -ne $cTime) {
                    try {
                        $high     = [long](Get-NodeVal $cTime "HIGHPART")
                        $low      = [long](Get-NodeVal $cTime "LOWPART")
                        $combined = ($high -shl 32) -bor ($low -band 0xFFFFFFFFL)
                        $dateStr  = [DateTime]::FromFileTime($combined).ToString("yyyy-MM-dd HH:mm")
                    } catch { $dateStr = Get-AIOString 'metadata.unknown_date' }
                }
                $rowDate = $dgv.Rows.Add((Get-AIOString 'metadata.prop_created'), $dateStr)

                # E) Idiomas
                $langStr = Get-AIOString 'common.unknown'
                if ($null -ne $winNode) {
                    $langsNode = $winNode.Element("LANGUAGES")
                    if ($null -ne $langsNode) {
                        $langList = @()
                        foreach ($lNode in $langsNode.Elements("LANGUAGE")) { $langList += $lNode.Value }
                        $defaultLang = Get-NodeVal $langsNode "DEFAULT"
                        if ($langList.Count -gt 0) {
                            $langStr = $langList -join ", "
                            if (-not [string]::IsNullOrWhiteSpace($defaultLang)) {
                                $langStr += (Get-AIOString 'metadata.default_lang_suffix' $defaultLang)
                            }
                        }
                    }
                }
                $rowLang = $dgv.Rows.Add((Get-AIOString 'metadata.prop_langs'), $langStr)

                # Aplicar estilo de solo lectura
                foreach ($rIndex in @($rowArch, $rowVer, $rowSize, $rowDate, $rowLang)) {
                    $dgv.Rows[$rIndex].ReadOnly = $true
                    $dgv.Rows[$rIndex].DefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(60, 60, 60)
                    $dgv.Rows[$rIndex].DefaultCellStyle.ForeColor = [System.Drawing.Color]::Silver
                }

                $btnSave.Enabled = $true

            } catch {
                $lblStatus.Text = Get-AIOString 'metadata.status_read_error'
                [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'metadata.msg_error' $_))
            }
        }
    })

    # ---------------------------------------------------------------
    # EVENTO: Seleccionar Edición en ComboBox — Autocompletar DGV
    # ---------------------------------------------------------------
    $cmbEditionAuto.Add_SelectedIndexChanged({
        if ($cmbEditionAuto.SelectedIndex -gt 0) {
            $selectedEd = $cmbEditionAuto.SelectedItem.ToString()
            try {
                [void]$dgv.EndEdit()
                $meta = Get-AIOWimMetadataTemplate $cmbEditionAuto.Tag $selectedEd
                $dgv.Rows[0].Cells[1].Value = $meta.Name
                $dgv.Rows[1].Cells[1].Value = $meta.Description
                $dgv.Rows[2].Cells[1].Value = $meta.DisplayName
                $dgv.Rows[3].Cells[1].Value = $meta.DisplayDescription
                $dgv.Rows[4].Cells[1].Value = $meta.Edition
                $lblStatus.Text = Get-AIOString 'metadata.status_autofilled' $meta.Name
            } catch {
                Write-Log -LogLevel ERROR -Message "WimMetadataManager: Fallo al autocompletar: $($_.Exception.Message)"
                [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message, (Get-AIOString 'metadata.msg_title'), 'OK', 'Warning')
            }
        }
    })

    # ---------------------------------------------------------------
    # EVENTO: Boton GUARDAR — commit de metadatos via WimMasterEngine
    # ---------------------------------------------------------------
    $btnSave.Add_Click({
        [void]$dgv.EndEdit()
        $path = $txtPath.Text
        $idx  = $cmbIndex.SelectedIndex + 1

        $d = @{}
        foreach ($r in $dgv.Rows) { $k = if ($r.Tag) { $r.Tag } else { $r.Cells[0].Value }; $d[$k] = $r.Cells[1].Value }

        Write-Log -LogLevel ACTION -Message "WimMetadataManager: Iniciando reescritura de metadatos XML para el WIM [$path] (Indice: $idx)."
        Write-Log -LogLevel INFO   -Message "WimMetadataManager: Valores a inyectar -> Nombre: [$($d['Nombre'])] | Edicion: [$($d['ID de Edicion'])]"

        $form.Cursor     = [System.Windows.Forms.Cursors]::WaitCursor
        $lblStatus.Text  = Get-AIOString 'metadata.status_saving'
        $form.Refresh()
        $btnSave.Enabled = $false
        $success         = $false

        try {
            if (& $testWimMounted $path) {
                throw (Get-AIOString 'errors.e334' -FormatArgs @($path))
            }
            Assert-AIOWimMetadata ([pscustomobject]@{
                Name = $d['Nombre']; Description = $d['Descripcion']
                DisplayName = $d['Nombre Mostrado']; DisplayDescription = $d['Descripcion Mostrada']
                Edition = $d['ID de Edicion']
            })
            [WimMasterEngine]::WriteImageMetadata(
                $path,
                $idx,
                $d["Nombre"],
                $d["Descripcion"],
                $d["Nombre Mostrado"],
                $d["Descripcion Mostrada"],
                $d["ID de Edicion"]
            )

            $success        = $true
            $Script:AIODashboardCache = $null
            $Script:ForceMenuRefresh  = $true
            $lblStatus.Text = Get-AIOString 'metadata.status_ok'
            Write-Log -LogLevel INFO -Message "WimMetadataManager: Metadatos guardados exitosamente. El archivo WIM ha sido actualizado."
            [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'metadata.msg_saved_ok'), (Get-AIOString 'common.ok_title'), 'OK', 'Information')

        } catch {
            if (-not $success) {
                $lblStatus.Text = Get-AIOString 'metadata.status_error'
                $errMsg = $_.Exception.Message
                Write-Log -LogLevel ERROR -Message "WimMetadataManager: Falla critica al escribir metadatos usando la API .NET - $errMsg"
                [System.Windows.Forms.MessageBox]::Show((Get-AIOString 'metadata.msg_save_error' $errMsg), (Get-AIOString 'common.error_title'), 'OK', 'Error')
            }
        } finally {
            $form.Cursor     = [System.Windows.Forms.Cursors]::Default
            $btnSave.Enabled = $true
            if ($success) {
                $cmbIndex.Items[$idx - 1] = "[$idx] " + $d["Nombre"]
                Write-Log -LogLevel INFO -Message "WimMetadataManager: UI y lista de indices actualizados con el nuevo nombre."
            }
        }
    })

    $form.Add_FormClosing({ 
        $confirm = [System.Windows.Forms.MessageBox]::Show(
            (Get-AIOString 'metadata.confirm_exit_body'),
            (Get-AIOString 'metadata.confirm_exit_title'), 
            [System.Windows.Forms.MessageBoxButtons]::YesNo, 
            [System.Windows.Forms.MessageBoxIcon]::Question
        )

        if ($confirm -eq 'No') {
            $_.Cancel = $true
        } else {
        }
    })

    $toolTip = if (Get-Command -Name 'New-AIOToolTip' -ErrorAction SilentlyContinue) { New-AIOToolTip } else { New-Object System.Windows.Forms.ToolTip }
    $toolTip.SetToolTip($btnBrowse, (Get-AIOString 'tips.metadata.btnBrowse'))
    $toolTip.SetToolTip($cmbIndex, (Get-AIOString 'tips.metadata.cmbIndex'))
    $toolTip.SetToolTip($cmbEditionAuto, (Get-AIOString 'tips.metadata.cmbEditionAuto'))
    $toolTip.SetToolTip($dgv, (Get-AIOString 'tips.metadata.dgv'))
    $toolTip.SetToolTip($btnSave, (Get-AIOString 'tips.metadata.btnSave'))
    # 5. Mostrar y limpiar
    try {
        if (Get-Command -Name 'Initialize-AIOFormToolTips' -ErrorAction SilentlyContinue) { Initialize-AIOFormToolTips -Form $form -ToolTip $toolTip }
        $form.ShowDialog() | Out-Null
    } finally {
        if ($null -ne $toolTip) { $toolTip.Dispose() }
        if ($null -ne $form) { $form.Dispose() }
        $form = $null
    }
    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    Start-Sleep -Milliseconds 500
}