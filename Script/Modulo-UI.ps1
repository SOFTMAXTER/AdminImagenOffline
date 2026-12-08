# =================================================================
# Estilo compartido de los controles graficos de AdminImagenOffline.
# Extension de AdminImagenOffline. Copyright (C) 2026 SOFTMAXTER.
# Distribuido bajo la licencia del proyecto (ver LICENSE).
# El nucleo carga este archivo junto con los demas Modulo-*.ps1.
# =================================================================

function Set-AIOTabControlStyle {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [System.Windows.Forms.TabControl]$TabControl
    )

    # No registrar los eventos dos veces ni ocupar Tag (reservado al modulo).
    if ($null -ne $TabControl.PSObject.Properties['AIOTabStyleApplied']) { return }

    $TabControl.DrawMode = [System.Windows.Forms.TabDrawMode]::OwnerDrawFixed
    # Mantener anchos automaticos; dejar espacio para la fuente en negrita.
    $TabControl.Padding = New-Object System.Drawing.Point(14, 5)

    # Los eventos usan su emisor, sin depender de variables locales del helper.
    $TabControl.Add_DrawItem({
        param($sender, $e)

        if ($e.Index -lt 0 -or $e.Index -ge $sender.TabPages.Count) { return }
        $bounds = $e.Bounds
        if ($bounds.Width -le 0 -or $bounds.Height -le 0) { return }

        # SelectedIndex conserva el resaltado al pasar el foco al contenido.
        $selected = ($e.Index -eq $sender.SelectedIndex)
        if ([System.Windows.Forms.SystemInformation]::HighContrast) {
            $background = if ($selected) { [System.Drawing.SystemColors]::Highlight } else { [System.Drawing.SystemColors]::Control }
            $foreground = if ($selected) { [System.Drawing.SystemColors]::HighlightText } else { [System.Drawing.SystemColors]::ControlText }
            $accent = $foreground
        } else {
            $background = if ($selected) { [System.Drawing.Color]::FromArgb(0, 90, 158) } else { [System.Drawing.Color]::FromArgb(58, 58, 64) }
            $foreground = if ($selected) { [System.Drawing.Color]::White } else { [System.Drawing.Color]::FromArgb(220, 220, 228) }
            $accent = [System.Drawing.Color]::FromArgb(100, 210, 255)
        }

        $backgroundBrush = $null
        $accentBrush = $null
        $selectedFont = $null
        try {
            $backgroundBrush = New-Object System.Drawing.SolidBrush($background)
            $e.Graphics.FillRectangle($backgroundBrush, $bounds)

            $textFont = $sender.Font
            if ($selected) {
                $selectedFont = New-Object System.Drawing.Font($sender.Font, [System.Drawing.FontStyle]::Bold)
                $textFont = $selectedFont
            }

            # Reservar la misma franja en todas las cabeceras evita mover el texto.
            $accentHeight = [Math]::Max(2, [int][Math]::Round(3 * $e.Graphics.DpiY / 96))
            $textBounds = New-Object System.Drawing.Rectangle(
                ($bounds.X + 4), $bounds.Y,
                ([Math]::Max(1, $bounds.Width - 8)),
                ([Math]::Max(1, $bounds.Height - $accentHeight)))
            $flags = [System.Windows.Forms.TextFormatFlags]::HorizontalCenter -bor
                     [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor
                     [System.Windows.Forms.TextFormatFlags]::SingleLine -bor
                     [System.Windows.Forms.TextFormatFlags]::EndEllipsis -bor
                     [System.Windows.Forms.TextFormatFlags]::NoPrefix
            [System.Windows.Forms.TextRenderer]::DrawText(
                $e.Graphics, $sender.TabPages[$e.Index].Text.Trim(),
                $textFont, $textBounds, $foreground, $flags)

            if ($selected) {
                $accentBrush = New-Object System.Drawing.SolidBrush($accent)
                $e.Graphics.FillRectangle(
                    $accentBrush, $bounds.X, ($bounds.Bottom - $accentHeight),
                    $bounds.Width, $accentHeight)

                # Mantener una indicacion de foco para navegacion con teclado.
                if ($sender.Focused) {
                    $focusBounds = [System.Drawing.Rectangle]::Inflate($bounds, -2, -2)
                    [System.Windows.Forms.ControlPaint]::DrawFocusRectangle(
                        $e.Graphics, $focusBounds, $foreground, $background)
                }
            }
        } finally {
            # DrawItem puede dispararse muchas veces: liberar recursos GDI propios.
            if ($null -ne $selectedFont) { $selectedFont.Dispose() }
            if ($null -ne $accentBrush) { $accentBrush.Dispose() }
            if ($null -ne $backgroundBrush) { $backgroundBrush.Dispose() }
        }
    })

    # Repintar ambas cabeceras al cambiar de pestaña, por raton o por teclado.
    $TabControl.Add_SelectedIndexChanged({ param($sender, $e) $sender.Invalidate() })
    $TabControl.Add_GotFocus({ param($sender, $e) $sender.Invalidate() })
    $TabControl.Add_LostFocus({ param($sender, $e) $sender.Invalidate() })

    Add-Member -InputObject $TabControl -MemberType NoteProperty -Name AIOTabStyleApplied -Value $true
    $TabControl.Invalidate()
}

# =================================================================
# Motor centralizado de ToolTips WinForms (PS 5.1 y PS 7).
# =================================================================

function Format-AIOToolTipText {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Text = '')
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    return (($Text -replace "`r`n", "`n" -replace "`r", "`n") -replace "`n", "`r`n")
}

function Get-AIOToolTipState {
    param([Parameter(Mandatory = $true)][System.Windows.Forms.ToolTip]$ToolTip)
    $prop = $ToolTip.PSObject.Properties['AIOToolTipState']
    if ($null -ne $prop -and $null -ne $prop.Value) { return $prop.Value }
    $state = @{
        DisabledTips          = (New-Object System.Collections.Hashtable)
        HookedParents         = (New-Object 'System.Collections.Generic.List[object]')
        HookedControls        = (New-Object 'System.Collections.Generic.List[object]')
        CurrentDisabledTarget = $null
        CurrentDisabledParent = $null
    }
    Add-Member -InputObject $ToolTip -MemberType NoteProperty -Name AIOToolTipState -Value $state -Force
    return $state
}

function Hide-AIODisabledToolTip {
    param([Parameter(Mandatory = $true)]$State, [Parameter(Mandatory = $true)][System.Windows.Forms.ToolTip]$ToolTip)
    if ($null -ne $State.CurrentDisabledParent) {
        try {
            if (-not $State.CurrentDisabledParent.IsDisposed) {
                $ToolTip.Hide($State.CurrentDisabledParent)
            }
        } catch {}
    }
    $State.CurrentDisabledTarget = $null
    $State.CurrentDisabledParent = $null
}

function Register-AIOToolTipParentHook {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][System.Windows.Forms.ToolTip]$ToolTip,
        [Parameter(Mandatory = $true)][System.Windows.Forms.Control]$Parent
    )
    if ($null -eq $Parent -or $Parent.IsDisposed) { return }
    $st = Get-AIOToolTipState -ToolTip $ToolTip
    if ($st.HookedParents.Contains($Parent)) { return }
    [void]$st.HookedParents.Add($Parent)

    Add-Member -InputObject $Parent -MemberType NoteProperty -Name AIOToolTipHost -Value @{ ToolTip = $ToolTip } -Force

    $Parent.Add_MouseMove({
        param($sender, $e)
        try {
            if ($null -eq $sender -or $sender.IsDisposed) { return }
            $hostProp = $sender.PSObject.Properties['AIOToolTipHost']
            if ($null -eq $hostProp -or $null -eq $hostProp.Value) { return }
            $tt = $hostProp.Value.ToolTip
            if ($null -eq $tt) { return }
            $stProp = $tt.PSObject.Properties['AIOToolTipState']
            if ($null -eq $stProp -or $null -eq $stProp.Value) { return }
            $st = $stProp.Value

            $child = $sender.GetChildAtPoint($e.Location, [System.Windows.Forms.GetChildAtPointSkip]::Invisible)
            if ($null -ne $child -and (-not $child.Enabled) -and $st.DisabledTips.ContainsKey($child)) {
                $tipText = [string]$st.DisabledTips[$child]
                if (-not [string]::IsNullOrWhiteSpace($tipText)) {
                    if (-not [object]::ReferenceEquals($st.CurrentDisabledTarget, $child)) {
                        Hide-AIODisabledToolTip -State $st -ToolTip $tt
                        $st.CurrentDisabledTarget = $child
                        $st.CurrentDisabledParent = $sender
                        $tt.Show($tipText, $sender, ($e.X + 12), ($e.Y + 18), $tt.AutoPopDelay)
                    }
                    return
                }
            }
            if ($null -ne $st.CurrentDisabledTarget) {
                Hide-AIODisabledToolTip -State $st -ToolTip $tt
            }
        } catch {}
    })

    $Parent.Add_MouseLeave({
        param($sender, $e)
        try {
            if ($null -eq $sender -or $sender.IsDisposed) { return }
            $hostProp = $sender.PSObject.Properties['AIOToolTipHost']
            if ($null -eq $hostProp -or $null -eq $hostProp.Value) { return }
            $tt = $hostProp.Value.ToolTip
            if ($null -eq $tt) { return }
            $stProp = $tt.PSObject.Properties['AIOToolTipState']
            if ($null -eq $stProp -or $null -eq $stProp.Value) { return }
            $st = $stProp.Value
            if ([object]::ReferenceEquals($st.CurrentDisabledParent, $sender)) {
                Hide-AIODisabledToolTip -State $st -ToolTip $tt
            }
        } catch {}
    })
}

function Set-AIOToolTip {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][System.Windows.Forms.ToolTip]$ToolTip,
        [Parameter(Mandatory = $true)][System.Windows.Forms.Control]$Control,
        [AllowEmptyString()][string]$Text = ''
    )
    if ($null -eq $ToolTip -or $null -eq $Control -or $Control.IsDisposed) { return }
    $st = Get-AIOToolTipState -ToolTip $ToolTip
    $normText = Format-AIOToolTipText -Text $Text
    $ToolTip.SetToolTip($Control, $normText)

    if ([string]::IsNullOrWhiteSpace($normText)) {
        if ($st.DisabledTips.ContainsKey($Control)) { $st.DisabledTips.Remove($Control) }
        return
    }

    $st.DisabledTips[$Control] = $normText
    if ($null -ne $Control.Parent) {
        Register-AIOToolTipParentHook -ToolTip $ToolTip -Parent $Control.Parent
    }

    if (-not $st.HookedControls.Contains($Control)) {
        [void]$st.HookedControls.Add($Control)
        Add-Member -InputObject $Control -MemberType NoteProperty -Name AIOToolTipOwner -Value @{ ToolTip = $ToolTip } -Force

        $Control.Add_ParentChanged({
            param($sender, $e)
            try {
                if ($null -eq $sender -or $sender.IsDisposed -or $null -eq $sender.Parent) { return }
                $ownProp = $sender.PSObject.Properties['AIOToolTipOwner']
                if ($null -eq $ownProp -or $null -eq $ownProp.Value) { return }
                $tt = $ownProp.Value.ToolTip
                if ($null -ne $tt) {
                    Register-AIOToolTipParentHook -ToolTip $tt -Parent $sender.Parent
                }
            } catch {}
        })

        $Control.Add_MouseEnter({
            param($sender, $e)
            try {
                if ($null -eq $sender -or $sender.IsDisposed) { return }
                $ownProp = $sender.PSObject.Properties['AIOToolTipOwner']
                if ($null -eq $ownProp -or $null -eq $ownProp.Value) { return }
                $tt = $ownProp.Value.ToolTip
                if ($null -eq $tt) { return }
                $stProp = $tt.PSObject.Properties['AIOToolTipState']
                if ($null -ne $stProp -and $null -ne $stProp.Value -and $null -ne $stProp.Value.CurrentDisabledTarget) {
                    Hide-AIODisabledToolTip -State $stProp.Value -ToolTip $tt
                }
            } catch {}
        })
    }
}

function Initialize-AIOFormToolTips {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][System.Windows.Forms.Form]$Form,
        [Parameter(Mandatory = $true)][System.Windows.Forms.ToolTip]$ToolTip
    )
    if ($null -eq $Form -or $Form.IsDisposed -or $null -eq $ToolTip) { return }

    try { [System.Windows.Forms.Application]::EnableVisualStyles() } catch {}
    $ToolTip.ShowAlways   = $true
    $ToolTip.IsBalloon    = $false
    $ToolTip.UseFading    = $false
    $ToolTip.UseAnimation = $false
    $ToolTip.Active       = $true
    if ($ToolTip.InitialDelay -lt 100 -or $ToolTip.InitialDelay -gt 600) { $ToolTip.InitialDelay = 350 }
    if ($ToolTip.AutoPopDelay -lt 8000) { $ToolTip.AutoPopDelay = 12000 }
    if ($ToolTip.ReshowDelay -lt 50) { $ToolTip.ReshowDelay = 100 }

    [void](Get-AIOToolTipState -ToolTip $ToolTip)

    $queue = New-Object 'System.Collections.Generic.Queue[System.Windows.Forms.Control]'
    $queue.Enqueue($Form)
    while ($queue.Count -gt 0) {
        $curr = $queue.Dequeue()
        if ($null -eq $curr -or $curr.IsDisposed) { continue }
        $existingTip = ''
        try { $existingTip = [string]($ToolTip.GetToolTip($curr)) } catch {}
        if (-not [string]::IsNullOrWhiteSpace($existingTip)) {
            Set-AIOToolTip -ToolTip $ToolTip -Control $curr -Text $existingTip
        }
        foreach ($child in $curr.Controls) {
            if ($null -ne $child) { $queue.Enqueue($child) }
        }
    }

    Add-Member -InputObject $Form -MemberType NoteProperty -Name AIOToolTipInstance -Value $ToolTip -Force
    $hookedProp = $Form.PSObject.Properties['AIOToolTipFormHooked']
    if ($null -eq $hookedProp -or $hookedProp.Value -ne $true) {
        Add-Member -InputObject $Form -MemberType NoteProperty -Name AIOToolTipFormHooked -Value $true -Force
        $Form.Add_Shown({
            param($sender, $e)
            try {
                if ($null -eq $sender -or $sender.IsDisposed) { return }
                $sender.Activate()
                $ttProp = $sender.PSObject.Properties['AIOToolTipInstance']
                if ($null -ne $ttProp -and $null -ne $ttProp.Value) {
                    $ttProp.Value.Active = $false
                    $ttProp.Value.Active = $true
                }
            } catch {}
        })
        $Form.Add_Deactivate({
            param($sender, $e)
            try {
                if ($null -eq $sender -or $sender.IsDisposed) { return }
                $ttProp = $sender.PSObject.Properties['AIOToolTipInstance']
                if ($null -ne $ttProp -and $null -ne $ttProp.Value) {
                    $stProp = $ttProp.Value.PSObject.Properties['AIOToolTipState']
                    if ($null -ne $stProp -and $null -ne $stProp.Value) {
                        Hide-AIODisabledToolTip -State $stProp.Value -ToolTip $ttProp.Value
                    }
                }
            } catch {}
        })
        $Form.Add_FormClosed({
            param($sender, $e)
            try {
                if ($null -eq $sender) { return }
                $ttProp = $sender.PSObject.Properties['AIOToolTipInstance']
                if ($null -ne $ttProp -and $null -ne $ttProp.Value) {
                    $stProp = $ttProp.Value.PSObject.Properties['AIOToolTipState']
                    if ($null -ne $stProp -and $null -ne $stProp.Value) {
                        Hide-AIODisabledToolTip -State $stProp.Value -ToolTip $ttProp.Value
                    }
                }
            } catch {}
        })
    }
}

function New-AIOToolTip {
    [CmdletBinding()]
    param(
        [System.Windows.Forms.Form]$Form = $null,
        [int]$AutoPopDelay = 12000,
        [int]$InitialDelay = 350,
        [int]$ReshowDelay = 100
    )
    try { [System.Windows.Forms.Application]::EnableVisualStyles() } catch {}
    $tt = New-Object System.Windows.Forms.ToolTip
    $tt.AutoPopDelay = $AutoPopDelay
    $tt.InitialDelay = $InitialDelay
    $tt.ReshowDelay  = $ReshowDelay
    $tt.ShowAlways   = $true
    $tt.IsBalloon    = $false
    $tt.UseFading    = $false
    $tt.UseAnimation = $false
    $tt.Active       = $true
    [void](Get-AIOToolTipState -ToolTip $tt)
    if ($null -ne $Form -and -not $Form.IsDisposed) {
        Initialize-AIOFormToolTips -Form $Form -ToolTip $tt
    }
    return $tt
}


# =================================================================
# Motor de navegacion interactiva en consola (flechas, Enter, Retroceso).
# =================================================================

function Enable-AIOConsoleVT {
    if ($null -ne $Script:AIOConsoleVTEnabled) { return [bool]$Script:AIOConsoleVTEnabled }
    $enabled = $false
    try {
        if (-not ('AIOConsoleVTNative' -as [type])) {
            Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class AIOConsoleVTNative {
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern IntPtr GetStdHandle(int nStdHandle);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool GetConsoleMode(IntPtr hConsoleHandle, out uint lpMode);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool SetConsoleMode(IntPtr hConsoleHandle, uint dwMode);
}
"@ -ErrorAction Stop
        }
        $handle = [AIOConsoleVTNative]::GetStdHandle(-11)
        if ($handle -ne [IntPtr]::Zero -and $handle -ne ([IntPtr](-1))) {
            [uint32]$mode = 0
            if ([AIOConsoleVTNative]::GetConsoleMode($handle, [ref]$mode)) {
                if (($mode -band 0x0004) -ne 0) {
                    $enabled = $true
                } else {
                    $enabled = [bool][AIOConsoleVTNative]::SetConsoleMode($handle, ($mode -bor 0x0004))
                }
            }
        }
    } catch {
        $enabled = $false
    }
    $Script:AIOConsoleVTEnabled = $enabled
    return $enabled
}

function ConvertTo-AIOMenuItemHashtable {
    param([AllowNull()]$Item)
    if ($null -eq $Item) { return @{} }
    if ($Item -is [hashtable]) { return $Item }
    $map = @{}
    if ($Item -is [System.Collections.IDictionary]) {
        foreach ($key in $Item.Keys) { $map[[string]$key] = $Item[$key] }
        return $map
    }
    foreach ($prop in $Item.PSObject.Properties) {
        if ($prop -and -not [string]::IsNullOrWhiteSpace($prop.Name)) {
            $map[$prop.Name] = $prop.Value
        }
    }
    return $map
}

function Measure-AIOConsoleWrappedRows {
    param(
        [AllowNull()][string]$Text,
        [int]$WindowWidth = 0
    )
    if ($WindowWidth -lt 1) {
        $WindowWidth = 80
        try {
            $bw = [Console]::BufferWidth
            if ($bw -gt 0) {
                $WindowWidth = $bw
            } else {
                $ww = [Console]::WindowWidth
                if ($ww -gt 0) { $WindowWidth = $ww }
            }
        } catch { }
    }
    if ([string]::IsNullOrEmpty($Text)) { return 1 }
    $isLegacyConhost = ($PSVersionTable.PSVersion.Major -lt 6 -and [string]::IsNullOrEmpty($env:WT_SESSION))
    $lines = $Text -split '\r?\n'
    $rows = 0
    foreach ($line in $lines) {
        if ([string]::IsNullOrEmpty($line)) {
            $rows += 1
        } else {
            $wrapped = [Math]::Max(1, [int][Math]::Ceiling([double]$line.Length / [double]$WindowWidth))
            if ($isLegacyConhost -and ($line.Length % $WindowWidth) -eq 0) {
                $wrapped += 1
            }
            $rows += $wrapped
        }
    }
    return [Math]::Max(1, $rows)
}

function Format-AIOMenuWrappedLines {
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Text,
        [int]$MaxWidth = 79,
        [string]$FirstPrefix = '',
        [string]$NextPrefix = '',
        [switch]$AutoHangingIndent
    )
    $safeWidth = [Math]::Max(20, $MaxWidth)
    $rawText = if ($null -eq $Text) { '' } else { [string]$Text }

    if (Get-Command -Name Format-WrappedText -ErrorAction SilentlyContinue) {
        $fmtParams = @{
            Text     = $rawText
            MaxWidth = $safeWidth
        }
        if ($PSBoundParameters.ContainsKey('FirstPrefix')) { $fmtParams['FirstPrefix'] = $FirstPrefix }
        if ($PSBoundParameters.ContainsKey('NextPrefix'))  { $fmtParams['NextPrefix']  = $NextPrefix }
        if ($AutoHangingIndent)                            { $fmtParams['AutoHangingIndent'] = $true }
        return [string[]]@(Format-WrappedText @fmtParams)
    }

    # Respaldo autocontenido si Modulo-UI.ps1 se carga de forma aislada en pruebas.
    $hasExplicitFirst = $PSBoundParameters.ContainsKey('FirstPrefix')
    $hasExplicitNext  = $PSBoundParameters.ContainsKey('NextPrefix')
    if ($rawText.Length -eq 0) {
        if ($hasExplicitFirst) { return [string[]]@($FirstPrefix) }
        return [string[]]@('')
    }

    $paragraphs = @($rawText -split '\r\n|\n|\r')
    $out = New-Object System.Collections.Generic.List[string]
    $isFirstPara = $true
    foreach ($para in $paragraphs) {
        if ([string]::IsNullOrWhiteSpace($para)) {
            if ($paragraphs.Count -eq 1 -and $hasExplicitFirst) { $out.Add($FirstPrefix) } else { $out.Add('') }
            continue
        }
        $pFirst = ''
        $pNext  = ''
        $body   = $para.Trim()
        if ($hasExplicitFirst -or $hasExplicitNext) {
            $pFirst = if ($isFirstPara -and $hasExplicitFirst) { $FirstPrefix } elseif ($hasExplicitNext) { $NextPrefix } else { ' ' * $FirstPrefix.Length }
            $pNext  = if ($hasExplicitNext) { $NextPrefix } elseif ($hasExplicitFirst) { ' ' * $FirstPrefix.Length } else { '' }
        } elseif ($AutoHangingIndent) {
            $lead = ''
            if ($para -match '^([ ]+)') { $lead = $Matches[1] }
            $pFirst = $lead
            $pNext  = if ($lead.Length -le ($safeWidth - 16)) { $lead } else { ' ' * [Math]::Max(0, $safeWidth - 20) }
            $body   = $para.Substring($lead.Length).TrimEnd()
        }
        $availFirst = [Math]::Max(1, $safeWidth - $pFirst.Length)
        $availNext  = [Math]::Max(1, $safeWidth - $pNext.Length)
        $cur = ''
        $avail = $availFirst
        $paraLines = New-Object System.Collections.Generic.List[string]
        foreach ($word in @($body -split '\s+' | Where-Object { $_ -ne '' })) {
            if ($cur.Length -eq 0) {
                while ($word.Length -gt $avail) {
                    $paraLines.Add($word.Substring(0, $avail))
                    $word = $word.Substring($avail)
                    $avail = $availNext
                }
                $cur = $word
            } elseif (($cur.Length + 1 + $word.Length) -le $avail) {
                $cur += ' ' + $word
            } else {
                $paraLines.Add($cur)
                $cur = ''
                $avail = $availNext
                while ($word.Length -gt $avail) {
                    $paraLines.Add($word.Substring(0, $avail))
                    $word = $word.Substring($avail)
                }
                $cur = $word
            }
        }
        if ($cur.Length -gt 0) { $paraLines.Add($cur) }
        for ($li = 0; $li -lt $paraLines.Count; $li++) {
            $pfx = if ($li -eq 0) { $pFirst } else { $pNext }
            $out.Add("$pfx$($paraLines[$li])")
        }
        $isFirstPara = $false
    }
    return [string[]]$out.ToArray()
}

if ($null -eq $Script:AIOMenuLastSelections -or -not ($Script:AIOMenuLastSelections -is [System.Collections.IDictionary])) {
    $Script:AIOMenuLastSelections = New-Object System.Collections.Hashtable([System.StringComparer]::OrdinalIgnoreCase)
}

function Get-AIOMenuLastSelection {
    [CmdletBinding()]
    param([string]$MenuId = '')
    if ([string]::IsNullOrWhiteSpace($MenuId)) { return $null }
    if ($null -eq $Script:AIOMenuLastSelections) { return $null }
    $key = $MenuId.Trim()
    if ($Script:AIOMenuLastSelections.ContainsKey($key)) {
        return [string]$Script:AIOMenuLastSelections[$key]
    }
    return $null
}

function Set-AIOMenuLastSelection {
    [CmdletBinding()]
    param(
        [string]$MenuId = '',
        [string]$Value = ''
    )
    if ([string]::IsNullOrWhiteSpace($MenuId) -or [string]::IsNullOrWhiteSpace($Value)) { return }
    if ($null -eq $Script:AIOMenuLastSelections -or -not ($Script:AIOMenuLastSelections -is [System.Collections.IDictionary])) {
        $Script:AIOMenuLastSelections = New-Object System.Collections.Hashtable([System.StringComparer]::OrdinalIgnoreCase)
    }
    $Script:AIOMenuLastSelections[$MenuId.Trim()] = $Value.Trim()
}

function Clear-AIOMenuLastSelections {
    [CmdletBinding()]
    param([string]$MenuId = '')
    if ($null -eq $Script:AIOMenuLastSelections) { return }
    if ([string]::IsNullOrWhiteSpace($MenuId)) {
        $Script:AIOMenuLastSelections.Clear()
        return
    }
    $key = $MenuId.Trim()
    if ($Script:AIOMenuLastSelections.ContainsKey($key)) {
        $Script:AIOMenuLastSelections.Remove($key)
    }
}

function Save-AIOMenuSelectionIfEligible {
    [CmdletBinding()]
    param(
        [string]$MenuId = '',
        [object]$Value = $null,
        [bool]$AllowBack = $false,
        [string]$BackValue = 'BACK',
        [string[]]$DoNotRememberValues = @()
    )
    if ([string]::IsNullOrWhiteSpace($MenuId) -or $null -eq $Value) { return $false }
    $valStr = ([string]$Value).Trim()
    if ([string]::IsNullOrWhiteSpace($valStr)) { return $false }
    if ($AllowBack -and -not [string]::IsNullOrWhiteSpace($BackValue)) {
        if ([string]::Equals($valStr, $BackValue.Trim(), [System.StringComparison]::OrdinalIgnoreCase)) {
            return $false
        }
    }
    foreach ($skipVal in @($DoNotRememberValues)) {
        if (-not [string]::IsNullOrWhiteSpace($skipVal) -and [string]::Equals($valStr, $skipVal.Trim(), [System.StringComparison]::OrdinalIgnoreCase)) {
            return $false
        }
    }
    Set-AIOMenuLastSelection -MenuId $MenuId -Value $valStr
    return $true
}

function Resolve-AIOMenuInitialPos {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object[]]$Entries,
        [Parameter(Mandatory = $true)][int[]]$EnabledIndices,
        [int]$DefaultIndex = 0,
        [string]$MenuId = '',
        [string]$DefaultValue = ''
    )
    $fallbackPos = if ($DefaultIndex -ge 0 -and $DefaultIndex -lt $EnabledIndices.Count) { $DefaultIndex } else { 0 }
    if ($EnabledIndices.Count -eq 0) { return 0 }

    $targetValue = ''
    if (-not [string]::IsNullOrWhiteSpace($MenuId)) {
        $remembered = Get-AIOMenuLastSelection -MenuId $MenuId
        if (-not [string]::IsNullOrWhiteSpace($remembered)) {
            $targetValue = $remembered.Trim()
        }
    }
    if ([string]::IsNullOrWhiteSpace($targetValue) -and -not [string]::IsNullOrWhiteSpace($DefaultValue)) {
        $targetValue = $DefaultValue.Trim()
    }
    if ([string]::IsNullOrWhiteSpace($targetValue)) { return $fallbackPos }

    for ($p = 0; $p -lt $EnabledIndices.Count; $p++) {
        $entryIdx = [int]$EnabledIndices[$p]
        if ($entryIdx -ge 0 -and $entryIdx -lt $Entries.Count) {
            $vStr = if ($null -ne $Entries[$entryIdx].Value) { ([string]$Entries[$entryIdx].Value).Trim() } else { '' }
            if ([string]::Equals($vStr, $targetValue, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $p
            }
        }
    }
    return $fallbackPos
}

function Show-AIOConsoleMenu {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [object[]]$Items,
        [switch]$AllowBack,
        [string]$BackValue = 'BACK',
        [int]$DefaultIndex = 0,
        [string]$FooterText = '',
        [string]$SeparatorText = '-------------------------------------------------------',
        [switch]$NoSeparator,
        [int]$Columns = 1,
        [string]$MenuId = '',
        [string]$DefaultValue = '',
        [string[]]$DoNotRememberValues = @()
    )

    $winWidth = 80
    try {
        $w = [Console]::WindowWidth
        if ($w -gt 20) { $winWidth = $w }
    } catch { }
    $bufW = $winWidth
    try {
        $bw = [Console]::BufferWidth
        if ($bw -gt 20) { $bufW = $bw }
    } catch { }

    # Normalizar entradas e identificar opciones seleccionables habilitadas.
    $entries = New-Object System.Collections.ArrayList
    $enabledIndices = New-Object System.Collections.ArrayList

    for ($i = 0; $i -lt $Items.Count; $i++) {
        $item = ConvertTo-AIOMenuItemHashtable -Item $Items[$i]
        $type = 'Option'
        if ($item.ContainsKey('Type') -and $item['Type']) {
            $type = [string]$item['Type']
        }

        $entry = @{
            Type        = $type
            Value       = $null
            Label       = ''
            Color       = [System.ConsoleColor]::White
            Suffix      = ''
            SuffixColor = [System.ConsoleColor]::Gray
            Details     = @()
            Disabled    = $false
            SpaceAfter  = $false
            LineOffset  = -1
            ColX        = 0
        }

        if ($type -eq 'Option') {
            $entry.Value = $item['Value']
            $entry.Label = if ($item.ContainsKey('Label') -and $null -ne $item['Label']) { ([string]$item['Label']).TrimStart() } else { '' }
            if ($item.ContainsKey('Color') -and $null -ne $item['Color']) {
                $entry.Color = [System.ConsoleColor]$item['Color']
            }
            if ($item.ContainsKey('Suffix') -and $null -ne $item['Suffix']) {
                $entry.Suffix = [string]$item['Suffix']
            }
            if ($item.ContainsKey('SuffixColor') -and $null -ne $item['SuffixColor']) {
                $entry.SuffixColor = [System.ConsoleColor]$item['SuffixColor']
            }
            if ($item.ContainsKey('Details') -and $null -ne $item['Details']) {
                $entry.Details = @($item['Details'])
            }
            if ($item.ContainsKey('Disabled')) {
                $entry.Disabled = [bool]$item['Disabled']
            }
            if ($item.ContainsKey('SpaceAfter')) {
                $entry.SpaceAfter = [bool]$item['SpaceAfter']
            }
            if (-not $entry.Disabled) {
                [void]$enabledIndices.Add($entries.Count)
            }
        } else {
            if ($item.ContainsKey('Text') -and $null -ne $item['Text']) {
                $entry.Label = [string]$item['Text']
            }
            if ($item.ContainsKey('Color') -and $null -ne $item['Color']) {
                $entry.Color = [System.ConsoleColor]$item['Color']
            }
        }

        [void]$entries.Add($entry)
    }

    if ($enabledIndices.Count -eq 0) {
        if ($AllowBack) { return $BackValue }
        return $null
    }

    $enabledIdxArr = [int[]]@($enabledIndices.ToArray())
    $selectedPos = Resolve-AIOMenuInitialPos -Entries $entries.ToArray() -EnabledIndices $enabledIdxArr -DefaultIndex $DefaultIndex -MenuId $MenuId -DefaultValue $DefaultValue
    $selectedEntryIdx = [int]$enabledIndices[$selectedPos]

    $allSimpleOptions = ($entries.Count -eq $enabledIndices.Count)
    if ($allSimpleOptions) {
        foreach ($ent in $entries) {
            if ($ent.Details.Count -gt 0 -or $ent.SpaceAfter) {
                $allSimpleOptions = $false
                break
            }
        }
    }
    $useGrid = ($Columns -gt 1 -and $allSimpleOptions -and $enabledIndices.Count -gt 1 -and $winWidth -ge 64)
    $colCount = if ($useGrid) { [Math]::Min($Columns, $enabledIndices.Count) } else { 1 }
    $gridRowCount = if ($useGrid) { [int][Math]::Ceiling([double]$enabledIndices.Count / [double]$colCount) } else { $entries.Count }
    $colGap = 4
    if ($useGrid) {
        $longestText = 0
        foreach ($ent in $entries) {
            $len = $ent.Label.Length + $ent.Suffix.Length
            if ($len -gt $longestText) { $longestText = $len }
        }
        $availPerCol = [int][Math]::Floor(($winWidth - 2 - ($colGap * ($colCount - 1))) / $colCount)
        $desiredCell = [Math]::Max(26, $longestText + 4)
        $maxOptionWidth = [Math]::Max(18, [Math]::Min($availPerCol, $desiredCell))
        $colStride = $maxOptionWidth + $colGap
    } else {
        $maxOptionWidth = [Math]::Max(20, [Math]::Min($winWidth, $bufW) - 1)
        $colStride = $maxOptionWidth
    }

    if ([string]::IsNullOrWhiteSpace($FooterText)) {
        if ($useGrid) {
            if ($AllowBack) {
                $FooterText = Get-AIOString 'common.nav_hint_grid_back'
            } else {
                $FooterText = Get-AIOString 'common.nav_hint_grid_noback'
            }
        } else {
            if ($AllowBack) {
                $FooterText = Get-AIOString 'common.nav_hint_back'
            } else {
                $FooterText = Get-AIOString 'common.nav_hint_noback'
            }
        }
    }

    $origBg = [System.ConsoleColor]::Black
    try { $origBg = [Console]::BackgroundColor } catch { }

    $selGlyph = [string][char]0x00BB
    $useAnsiBold = Enable-AIOConsoleVT
    $boldOn = if ($useAnsiBold) { "$([char]27)[1m" } else { '' }
    $boldOff = if ($useAnsiBold) { "$([char]27)[22m" } else { '' }

    $formatOptionParts = {
        param($Entry, [bool]$IsSelected)
        $leadMargin = if ($IsSelected) { ' ' } else { '' }
        $prefix = if ($IsSelected) { ($selGlyph + ' ') } else { '   ' }
        $trailPad = if ($IsSelected) { ' ' } else { '' }
        $labelText = if ($IsSelected) { $Entry.Label.ToUpper() } else { $Entry.Label }
        $suffixText = if ($IsSelected) { $Entry.Suffix.ToUpper() } else { $Entry.Suffix }
        $limit = $maxOptionWidth - $leadMargin.Length - $trailPad.Length
        $innerLen = $prefix.Length + $labelText.Length + $suffixText.Length
        if ($innerLen -gt $limit) {
            if (($prefix.Length + $labelText.Length) -ge $limit) {
                $cutLen = [Math]::Max(1, $limit - $prefix.Length - 3)
                $labelText = $labelText.Substring(0, [Math]::Min($labelText.Length, $cutLen)) + '...'
                $suffixText = ''
            } else {
                $rem = $limit - $prefix.Length - $labelText.Length
                if ($rem -gt 3) {
                    $suffixText = $suffixText.Substring(0, $rem - 3) + '...'
                } else {
                    $suffixText = ''
                }
            }
        }
        $totalLen = $leadMargin.Length + $prefix.Length + $labelText.Length + $suffixText.Length + $trailPad.Length
        return @{
            LeadMargin = $leadMargin
            Prefix     = $prefix
            Label      = $labelText
            Suffix     = $suffixText
            TrailPad   = $trailPad
            Length     = $totalLen
        }
    }

    $writeOptionAt = {
        param([int]$ColX, [int]$RowY, $Entry, [bool]$IsSelected)
        $parts = & $formatOptionParts $Entry $IsSelected
        $padLen = [Math]::Max(0, $maxOptionWidth - $parts.Length)
        $pad = if ($padLen -gt 0) { ' ' * $padLen } else { '' }

        if ($RowY -ge 0) {
            try {
                $bufW = [Console]::BufferWidth
                $bufH = [Console]::BufferHeight
                if ($ColX -ge 0 -and $ColX -lt $bufW -and $RowY -lt $bufH) {
                    [Console]::SetCursorPosition($ColX, $RowY)
                }
            } catch { }
        }

        if ($IsSelected) {
            if ($parts.LeadMargin.Length -gt 0) {
                Write-Host $parts.LeadMargin -ForegroundColor White -BackgroundColor $origBg -NoNewline
            }
            Write-Host ($boldOn + $parts.Prefix + $parts.Label + $parts.Suffix + $parts.TrailPad + $boldOff) -ForegroundColor Black -BackgroundColor Cyan -NoNewline
            if ($pad.Length -gt 0) {
                Write-Host $pad -ForegroundColor White -BackgroundColor $origBg -NoNewline
            }
        } elseif ($Entry.Disabled) {
            Write-Host ($parts.Prefix + $parts.Label + $parts.Suffix + $pad) -ForegroundColor DarkGray -BackgroundColor $origBg -NoNewline
        } else {
            Write-Host ($parts.Prefix + $parts.Label) -ForegroundColor $Entry.Color -BackgroundColor $origBg -NoNewline
            if ($parts.Suffix.Length -gt 0) {
                Write-Host $parts.Suffix -ForegroundColor $Entry.SuffixColor -BackgroundColor $origBg -NoNewline
            }
            if ($pad.Length -gt 0) {
                Write-Host $pad -ForegroundColor $Entry.Color -BackgroundColor $origBg -NoNewline
            }
        }
    }

    $menuWrapWidth = [Math]::Max(20, [Math]::Min($winWidth, $bufW) - 1)
    $measureWrappedRows = {
        param([string]$Text)
        return (Measure-AIOConsoleWrappedRows -Text $Text -WindowWidth $bufW)
    }

    # Verificar si la consola soporta posicionamiento interactivo y ReadKey.
    $interactiveOk = $true
    try {
        [void][Console]::KeyAvailable
        [void][Console]::CursorTop
    } catch {
        $interactiveOk = $false
    }

    if (-not $interactiveOk) {
        # Respaldo minimo si la entrada/salida esta redirigida.
        for ($i = 0; $i -lt $entries.Count; $i++) {
            $e = $entries[$i]
            if ($e.Type -eq 'Option') {
                $col = if ($e.Disabled) { [System.ConsoleColor]::DarkGray } else { $e.Color }
                Write-Host ("   " + $e.Label + $e.Suffix) -ForegroundColor $col
                if ($e.SpaceAfter) { Write-Host '' }
            } elseif ($e.Type -eq 'Blank') {
                Write-Host ''
            } else {
                Write-Host $e.Label -ForegroundColor $e.Color
            }
        }
        if ($AllowBack) { return $BackValue }
        return $entries[$selectedEntryIdx].Value
    }

    $prevCursorVisible = $true
    try { $prevCursorVisible = [Console]::CursorVisible } catch { }

    try {
        try { [Console]::CursorVisible = $false } catch { }

        # Renderizado inicial registrando el desplazamiento vertical relativo.
        $totalRows = 0
        if ($useGrid) {
            for ($r = 0; $r -lt $gridRowCount; $r++) {
                for ($c = 0; $c -lt $colCount; $c++) {
                    $idx = ($c * $gridRowCount) + $r
                    if ($idx -lt $entries.Count) {
                        $e = $entries[$idx]
                        $e.LineOffset = $totalRows
                        $e.ColX = $c * $colStride
                        $isSel = ($idx -eq $selectedEntryIdx)
                        $parts = & $formatOptionParts $e $isSel
                        $padLen = [Math]::Max(0, $maxOptionWidth - $parts.Length)
                        $pad = if ($padLen -gt 0) { ' ' * $padLen } else { '' }
                        $gap = if ($c -lt ($colCount - 1)) { (' ' * $colGap) } else { '' }

                        if ($isSel) {
                            if ($parts.LeadMargin.Length -gt 0) {
                                Write-Host $parts.LeadMargin -ForegroundColor White -BackgroundColor $origBg -NoNewline
                            }
                            Write-Host ($boldOn + $parts.Prefix + $parts.Label + $parts.Suffix + $parts.TrailPad + $boldOff) -ForegroundColor Black -BackgroundColor Cyan -NoNewline
                            Write-Host ($pad + $gap) -ForegroundColor White -BackgroundColor $origBg -NoNewline
                        } else {
                            Write-Host ($parts.Prefix + $parts.Label) -ForegroundColor $e.Color -BackgroundColor $origBg -NoNewline
                            if ($parts.Suffix.Length -gt 0) {
                                Write-Host $parts.Suffix -ForegroundColor $e.SuffixColor -BackgroundColor $origBg -NoNewline
                            }
                            Write-Host ($pad + $gap) -ForegroundColor $e.Color -BackgroundColor $origBg -NoNewline
                        }
                    }
                }
                Write-Host ''
                $totalRows += 1
            }
            Write-Host ''
            $totalRows += 1
        } else {
        for ($i = 0; $i -lt $entries.Count; $i++) {
            $e = $entries[$i]
            switch ($e.Type) {
                'Blank' {
                    Write-Host ''
                    $totalRows += 1
                }
                'Header' {
                    $wrappedHdr = @(Format-AIOMenuWrappedLines -Text $e.Label -MaxWidth $menuWrapWidth -AutoHangingIndent)
                    foreach ($wl in $wrappedHdr) {
                        Write-Host $wl -ForegroundColor $e.Color
                        $totalRows += (& $measureWrappedRows $wl)
                    }
                }
                'Separator' {
                    $sepLine = if ($e.Label.Length -ge $bufW) { $e.Label.Substring(0, [Math]::Max(1, $bufW - 1)) } else { $e.Label }
                    Write-Host $sepLine -ForegroundColor $e.Color
                    $totalRows += (& $measureWrappedRows $sepLine)
                }
                'Text' {
                    $wrappedTxt = @(Format-AIOMenuWrappedLines -Text $e.Label -MaxWidth $menuWrapWidth -AutoHangingIndent)
                    foreach ($wl in $wrappedTxt) {
                        Write-Host $wl -ForegroundColor $e.Color
                        $totalRows += (& $measureWrappedRows $wl)
                    }
                }
                'Option' {
                    $e.LineOffset = $totalRows
                    $isSel = ($i -eq $selectedEntryIdx)
                    $parts = & $formatOptionParts $e $isSel
                    $padLen = [Math]::Max(0, $maxOptionWidth - $parts.Length)
                    $pad = if ($padLen -gt 0) { ' ' * $padLen } else { '' }
                    if ($isSel) {
                        if ($parts.LeadMargin.Length -gt 0) {
                            Write-Host $parts.LeadMargin -ForegroundColor White -BackgroundColor $origBg -NoNewline
                        }
                        Write-Host ($boldOn + $parts.Prefix + $parts.Label + $parts.Suffix + $parts.TrailPad + $boldOff) -ForegroundColor Black -BackgroundColor Cyan -NoNewline
                        Write-Host $pad -ForegroundColor White -BackgroundColor $origBg
                    } elseif ($e.Disabled) {
                        Write-Host ($parts.Prefix + $parts.Label + $parts.Suffix + $pad) -ForegroundColor DarkGray -BackgroundColor $origBg
                    } else {
                        Write-Host ($parts.Prefix + $parts.Label) -ForegroundColor $e.Color -BackgroundColor $origBg -NoNewline
                        if ($parts.Suffix.Length -gt 0) {
                            Write-Host $parts.Suffix -ForegroundColor $e.SuffixColor -BackgroundColor $origBg -NoNewline
                        }
                        Write-Host $pad -ForegroundColor $e.Color -BackgroundColor $origBg
                    }
                    $totalRows += 1

                    foreach ($det in $e.Details) {
                        $detMap = if ($det -is [string]) { $null } else { ConvertTo-AIOMenuItemHashtable -Item $det }
                        if ($null -ne $detMap -and $detMap.ContainsKey('Prefix') -and $detMap['Prefix']) {
                            $pText = [string]$detMap['Prefix']
                            $pCol = if ($detMap.ContainsKey('PrefixColor') -and $null -ne $detMap['PrefixColor']) { [System.ConsoleColor]$detMap['PrefixColor'] } else { [System.ConsoleColor]::White }
                            $tText = if ($detMap.ContainsKey('Text') -and $null -ne $detMap['Text']) { [string]$detMap['Text'] } else { '' }
                            $tCol = if ($detMap.ContainsKey('Color') -and $null -ne $detMap['Color']) { [System.ConsoleColor]$detMap['Color'] } else { [System.ConsoleColor]::Gray }
                            $contPfx = if ($pText.Length -le ($menuWrapWidth - 18)) { ' ' * $pText.Length } else { ' ' * [Math]::Min($pText.Length, 7) }
                            $wrappedDet = @(Format-AIOMenuWrappedLines -Text $tText -MaxWidth $menuWrapWidth -FirstPrefix $pText -NextPrefix $contPfx)
                            for ($wi = 0; $wi -lt $wrappedDet.Count; $wi++) {
                                $wl = $wrappedDet[$wi]
                                if ($wi -eq 0 -and $wl.StartsWith($pText)) {
                                    Write-Host $pText -ForegroundColor $pCol -NoNewline
                                    Write-Host $wl.Substring($pText.Length) -ForegroundColor $tCol
                                } else {
                                    Write-Host $wl -ForegroundColor $tCol
                                }
                                $totalRows += (& $measureWrappedRows $wl)
                            }
                        } elseif ($null -ne $detMap -and ($detMap.ContainsKey('Text') -or $detMap.ContainsKey('Color'))) {
                            $tText = if ($detMap.ContainsKey('Text') -and $null -ne $detMap['Text']) { [string]$detMap['Text'] } else { '' }
                            $tCol = if ($detMap.ContainsKey('Color') -and $null -ne $detMap['Color']) { [System.ConsoleColor]$detMap['Color'] } else { [System.ConsoleColor]::Gray }
                            $wrappedDet = @(Format-AIOMenuWrappedLines -Text $tText -MaxWidth $menuWrapWidth -AutoHangingIndent)
                            foreach ($wl in $wrappedDet) {
                                Write-Host $wl -ForegroundColor $tCol
                                $totalRows += (& $measureWrappedRows $wl)
                            }
                        } else {
                            $tText = [string]$det
                            $wrappedDet = @(Format-AIOMenuWrappedLines -Text $tText -MaxWidth $menuWrapWidth -AutoHangingIndent)
                            foreach ($wl in $wrappedDet) {
                                Write-Host $wl -ForegroundColor Gray
                                $totalRows += (& $measureWrappedRows $wl)
                            }
                        }
                    }

                    if ($e.SpaceAfter) {
                        Write-Host ''
                        $totalRows += 1
                    }
                }
            }
        }
        }

        if (-not $NoSeparator) {
            $maxSepWidth = [Math]::Max(1, $bufW - 1)
            $effectiveSep = $SeparatorText
            if ($useGrid -and -not $PSBoundParameters.ContainsKey('SeparatorText')) {
                $gridWidth = [Math]::Min($maxSepWidth, [Math]::Max(55, ($colStride * $colCount) - $colGap))
                $effectiveSep = '-' * $gridWidth
            } elseif ($effectiveSep.Length -ge $bufW) {
                $effectiveSep = $effectiveSep.Substring(0, $maxSepWidth)
            }
            Write-Host $effectiveSep -ForegroundColor DarkGray
            $totalRows += (& $measureWrappedRows $effectiveSep)
        }
        $wrappedFooter = @(Format-AIOMenuWrappedLines -Text $FooterText -MaxWidth $menuWrapWidth -AutoHangingIndent)
        foreach ($wl in $wrappedFooter) {
            Write-Host $wl -ForegroundColor DarkGray
            $totalRows += (& $measureWrappedRows $wl)
        }
        Write-Host ''
        $totalRows += 1

        $afterTop = 0
        try { $afterTop = [Console]::CursorTop } catch { }
        $baseTop = [Math]::Max(0, $afterTop - $totalRows)

        # Limpiar cualquier tecla rezagada en el buffer antes de leer.
        while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) }

        while ($true) {
            $keyInfo = [Console]::ReadKey($true)
            $oldPos = $selectedPos

            switch ($keyInfo.Key) {
                'UpArrow' {
                    $selectedPos = if ($selectedPos -le 0) { $enabledIndices.Count - 1 } else { $selectedPos - 1 }
                }
                'DownArrow' {
                    $selectedPos = if ($selectedPos -ge ($enabledIndices.Count - 1)) { 0 } else { $selectedPos + 1 }
                }
                'LeftArrow' {
                    if ($useGrid -and $selectedPos -ge $gridRowCount) {
                        $selectedPos = $selectedPos - $gridRowCount
                    }
                }
                'RightArrow' {
                    if ($useGrid -and $selectedPos -lt (($colCount - 1) * $gridRowCount)) {
                        $nextPos = $selectedPos + $gridRowCount
                        if ($nextPos -lt $enabledIndices.Count) {
                            $selectedPos = $nextPos
                        } else {
                            $selectedPos = $enabledIndices.Count - 1
                        }
                    }
                }
                'Home' {
                    $selectedPos = 0
                }
                'End' {
                    $selectedPos = $enabledIndices.Count - 1
                }
                'Enter' {
                    try { [Console]::SetCursorPosition(0, $afterTop) } catch { }
                    $chosenValue = $entries[$selectedEntryIdx].Value
                    [void](Save-AIOMenuSelectionIfEligible -MenuId $MenuId -Value $chosenValue -AllowBack ([bool]$AllowBack) -BackValue $BackValue -DoNotRememberValues $DoNotRememberValues)
                    return $chosenValue
                }
                'Backspace' {
                    if ($AllowBack) {
                        try { [Console]::SetCursorPosition(0, $afterTop) } catch { }
                        return $BackValue
                    }
                }
                default { }
            }

            if ($selectedPos -ne $oldPos) {
                $oldEntryIdx = $selectedEntryIdx
                $selectedEntryIdx = [int]$enabledIndices[$selectedPos]

                $oldY = $baseTop + $entries[$oldEntryIdx].LineOffset
                $newY = $baseTop + $entries[$selectedEntryIdx].LineOffset

                $bufH = 0
                $bufW = 0
                try { $bufH = [Console]::BufferHeight; $bufW = [Console]::BufferWidth } catch { }
                if ($oldY -ge 0 -and $oldY -lt $bufH -and $entries[$oldEntryIdx].ColX -ge 0 -and $entries[$oldEntryIdx].ColX -lt $bufW) {
                    & $writeOptionAt $entries[$oldEntryIdx].ColX $oldY $entries[$oldEntryIdx] $false
                }
                if ($newY -ge 0 -and $newY -lt $bufH -and $entries[$selectedEntryIdx].ColX -ge 0 -and $entries[$selectedEntryIdx].ColX -lt $bufW) {
                    & $writeOptionAt $entries[$selectedEntryIdx].ColX $newY $entries[$selectedEntryIdx] $true
                }
            }
        }
    } finally {
        try { [Console]::CursorVisible = $prevCursorVisible } catch { }
    }
}

# =================================================================
# Selector unificado de archivos/carpetas WinForms en proceso.
# =================================================================
function Invoke-AIOIsolatedFileDialog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('OpenFile', 'SaveFile', 'Folder')]
        [string]$Mode,

        [string]$Title = '',
        [string]$Filter = '',
        [string]$FileName = '',
        [string]$DefaultExt = '',
        [string]$Description = '',
        [string]$InitialDirectory = '',
        [switch]$Multiselect,
        [bool]$CheckFileExists = $true,
        [bool]$CheckPathExists = $true,
        [bool]$OverwritePrompt = $true,
        [bool]$AddExtension = $true,
        [bool]$RestoreDirectory = $true,
        $Owner = $null
    )

    if (-not ('System.Windows.Forms.OpenFileDialog' -as [type])) {
        Add-Type -AssemblyName System.Windows.Forms
    }

    $dlg = $null
    $accepted = $false
    $selPath = ''
    $selPaths = @()
    $useOwner = ($null -ne $Owner)
    if ($useOwner) {
        try {
            if ($Owner.IsDisposed) { $useOwner = $false }
        } catch {
            $useOwner = $false
        }
    }

    try {
        if ($Mode -eq 'Folder') {
            $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
            if (-not [string]::IsNullOrWhiteSpace($Description)) { $dlg.Description = $Description }
            if (-not [string]::IsNullOrWhiteSpace($InitialDirectory)) { $dlg.SelectedPath = $InitialDirectory }
            $res = if ($useOwner) { $dlg.ShowDialog($Owner) } else { $dlg.ShowDialog() }
            if ($res -eq [System.Windows.Forms.DialogResult]::OK) {
                $accepted = $true
                $selPath = [string]$dlg.SelectedPath
                if (-not [string]::IsNullOrWhiteSpace($selPath)) { $selPaths = @($selPath) }
            }
        } elseif ($Mode -eq 'SaveFile') {
            $dlg = New-Object System.Windows.Forms.SaveFileDialog
            if (-not [string]::IsNullOrWhiteSpace($Title)) { $dlg.Title = $Title }
            if (-not [string]::IsNullOrWhiteSpace($Filter)) { $dlg.Filter = $Filter }
            if (-not [string]::IsNullOrWhiteSpace($FileName)) { $dlg.FileName = $FileName }
            if (-not [string]::IsNullOrWhiteSpace($DefaultExt)) { $dlg.DefaultExt = $DefaultExt }
            if (-not [string]::IsNullOrWhiteSpace($InitialDirectory)) { $dlg.InitialDirectory = $InitialDirectory }
            $dlg.CheckPathExists = $CheckPathExists
            $dlg.OverwritePrompt = $OverwritePrompt
            $dlg.AddExtension = $AddExtension
            $dlg.RestoreDirectory = $RestoreDirectory
            $res = if ($useOwner) { $dlg.ShowDialog($Owner) } else { $dlg.ShowDialog() }
            if ($res -eq [System.Windows.Forms.DialogResult]::OK) {
                $accepted = $true
                $selPath = [string]$dlg.FileName
                if (-not [string]::IsNullOrWhiteSpace($selPath)) { $selPaths = @($selPath) }
            }
        } else {
            $dlg = New-Object System.Windows.Forms.OpenFileDialog
            if (-not [string]::IsNullOrWhiteSpace($Title)) { $dlg.Title = $Title }
            if (-not [string]::IsNullOrWhiteSpace($Filter)) { $dlg.Filter = $Filter }
            if (-not [string]::IsNullOrWhiteSpace($FileName)) { $dlg.FileName = $FileName }
            if (-not [string]::IsNullOrWhiteSpace($InitialDirectory)) { $dlg.InitialDirectory = $InitialDirectory }
            $dlg.Multiselect = [bool]$Multiselect
            $dlg.CheckFileExists = $CheckFileExists
            $dlg.CheckPathExists = $CheckPathExists
            $dlg.RestoreDirectory = $RestoreDirectory
            $res = if ($useOwner) { $dlg.ShowDialog($Owner) } else { $dlg.ShowDialog() }
            if ($res -eq [System.Windows.Forms.DialogResult]::OK) {
                $accepted = $true
                if ($Multiselect) {
                    $selPaths = @($dlg.FileNames | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                    $selPath = if ($selPaths.Count -gt 0) { $selPaths[0] } else { [string]$dlg.FileName }
                } else {
                    $selPath = [string]$dlg.FileName
                    if (-not [string]::IsNullOrWhiteSpace($selPath)) { $selPaths = @($selPath) }
                }
            }
        }
    } finally {
        if ($null -ne $dlg) {
            try { $dlg.Dispose() } catch {}
        }
    }

    return [PSCustomObject]@{
        Accepted = $accepted
        Path     = $selPath
        Paths    = $selPaths
    }
}
