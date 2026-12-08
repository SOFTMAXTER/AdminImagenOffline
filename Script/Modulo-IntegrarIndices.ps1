# =================================================================
#  Modulo-IntegrarIndices
#
#  CONTENIDO   : Show-AIOIndexIntegrator (GUI) y sus funciones de apoyo
#                (lectura del catalogo de indices, plan de salida, grupos por
#                arquitectura, metadatos por indice, validacion,
#                compatibilidad y exportacion con wimlib)
#  DEPENDENCIAS DEL NUCLEO (heredadas via dot-source):
#    - $Script:IMAGE_MOUNTED  : estado de montaje (1 = WIM); solo se consulta
#    - $Script:WIM_FILE_PATH  : ruta de la imagen montada; se usa para rechazar
#                               una fuente que este montada en la aplicacion
#  DEPENDENCIAS DEL MODULO:
#    - Metadata-Comun.ps1     : se carga al inicio con dot-source; aporta el
#                               perfil de Windows, las plantillas de edicion,
#                               la validacion y el editor de metadatos
#  DEPENDENCIAS EXTERNAS:
#    - wimlib-imagex.exe      : en Tools\wimlib o en PATH (lectura, exportacion
#                               y verificacion de los WIM)
#  CARGA       : . "$PSScriptRoot\Modulo-IntegrarIndices.ps1"
#
#  NOTA: Esta funcion NO requiere imagen montada ($Script:IMAGE_MOUNTED).
#  Las fuentes WIM/ESD se abren solo para lectura y nunca se modifican; el
#  modulo no cambia el estado de montaje global y es autocontenido (usa su
#  propio registro .log junto al destino en lugar de Write-Log). Carga sin
#  efectos laterales.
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

function Find-AIOIndexWimlib {
    $bundled = Join-Path (Split-Path $PSScriptRoot -Parent) 'Tools\wimlib\wimlib-imagex.exe'
    if (Test-Path -LiteralPath $bundled -PathType Leaf) { return $bundled }
    $command = Get-Command wimlib-imagex.exe -CommandType Application -ErrorAction SilentlyContinue
    if (-not $command) { $command = Get-Command wimlib-imagex -CommandType Application -ErrorAction SilentlyContinue }
    if ($command) { return $command.Source }
    throw (Get-AIOString 'errors.e450')
}

function ConvertTo-AIOIndexArgument {
    param([AllowEmptyString()][string]$Value)
    # Quote cada argumento con reglas de CommandLineToArgvW. No interviene cmd.exe.
    '"' + [regex]::Replace([regex]::Replace($Value, '(\\*)"', '$1$1\"'), '(\\+)$', '$1$1') + '"'
}

function Assert-AIOIndexNotCancelled {
    param([hashtable]$State)
    if ($State -and $State.Cancel) { throw [OperationCanceledException]::new((Get-AIOString 'errors.e536')) }
}

function Write-AIOIndexLog {
    param([string]$Path, [string]$Text)
    if ($Path) { Add-Content -LiteralPath $Path -Value ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Text) -Encoding UTF8 -ErrorAction Stop }
}

function Initialize-AIOIndexNativeReader {
    # Mismo patron que AIODeployNativeReader: callbacks C# a colas concurrentes.
    # Ningun scriptblock PowerShell ni control WinForms se ejecuta en callbacks .NET.
    if (-not ('AIOIndexNativeReaderV1' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Diagnostics;
public sealed class AIOIndexNativeReaderV1 : IDisposable {
    public static string ErrProcessStart = "No se pudo iniciar el proceso.";
    private readonly Process process;
    public readonly ConcurrentQueue<string> Output = new ConcurrentQueue<string>();
    public readonly ConcurrentQueue<string> Error = new ConcurrentQueue<string>();
    public AIOIndexNativeReaderV1(string fileName, string arguments) {
        process = new Process();
        process.StartInfo = new ProcessStartInfo {
            FileName = fileName, Arguments = arguments, UseShellExecute = false,
            CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true
        };
        process.OutputDataReceived += (sender, args) => { if (args.Data != null) Output.Enqueue(args.Data); };
        process.ErrorDataReceived += (sender, args) => { if (args.Data != null) Error.Enqueue(args.Data); };
    }
    public void Start() {
        if (!process.Start()) throw new InvalidOperationException(ErrProcessStart);
        process.BeginOutputReadLine(); process.BeginErrorReadLine();
    }
    public bool HasExited { get { return process.HasExited; } }
    public int ExitCode { get { return process.ExitCode; } }
    public void WaitForExit() { process.WaitForExit(); }
    public void CancelAndWait() {
        try {
            if (!process.HasExited) process.Kill();
        } catch (InvalidOperationException) {
        } catch (System.ComponentModel.Win32Exception) {
        }
        try {
            process.WaitForExit();
        } catch (InvalidOperationException) {
        }
    }
    public void Dispose() { process.Dispose(); }
}
'@
    }
    [AIOIndexNativeReaderV1]::ErrProcessStart = Get-AIOString 'integrar.err_process_start'
}

function Get-AIOIndexPercent {
    param([string]$Text)
    # Variante del parser de DeployVHD: admite punto/coma decimal y descarta signos/rangos invalidos.
    foreach ($match in [regex]::Matches($Text, '(?<![\d.,+\-])(?<percent>\d{1,3}(?:[.,]\d+)?)\s*%')) {
        $percent = [double]::Parse($match.Groups['percent'].Value.Replace(',', '.'), [Globalization.CultureInfo]::InvariantCulture)
        if ($percent -ge 0 -and $percent -le 100) { $percent }
    }
}

function Update-AIOIndexNativeProgress {
    param([hashtable]$State, [string]$Line)
    if (-not $State) { return }
    $phase = ''; $key = ''
    if ($Line -match '^\s*Archiving file data:') { $phase = Get-AIOString 'integrar.phase_archiving'; $key = 'Archive' }
    elseif ($Line -match '^\s*Verifying integrity of "([^"]+)":') { $phase = Get-AIOString 'integrar.phase_verifying_integrity'; $key = 'Integrity:' + $Matches[1] }
    elseif ($Line -match '^\s*Calculating integrity table for WIM:') { $phase = Get-AIOString 'integrar.phase_integrity_table'; $key = 'IntegrityTable' }
    elseif ($Line -match '^\s*Verifying file data:') { $phase = Get-AIOString 'integrar.phase_verifying_data'; $key = 'VerifyData' }
    elseif ($Line -match '^\s*\[.*\d+(?:[.,]\d+)?\s*%.*\]\s*$') { $phase = Get-AIOString 'integrar.phase_engine_progress'; $key = 'DismProgress' }
    else { return }
    $percents = @(Get-AIOIndexPercent $Line)
    if ($percents.Count -eq 0) { return }
    # El ultimo porcentaje evita confundir un '%' en la ruta con el progreso real.
    $percent = $percents[-1]
    if ($State.NativePhaseKey -ne $key) {
        $State.NativePhaseKey = $key
        $State.NativePercent = -1.0
    }
    # --check puede terminar al 100% antes de empezar la exportacion; cada fase tiene su propio avance.
    if ($percent -ge [double]$State.NativePercent) {
        $State.NativePhase = $phase
        $State.NativePercent = $percent
    }
}

function Invoke-AIOIndexNative {
    param([string]$Engine, [string[]]$Arguments, [hashtable]$State, [string]$LogPath)
    Assert-AIOIndexNotCancelled $State
    Initialize-AIOIndexNativeReader
    $argumentText = (@($Arguments | ForEach-Object { ConvertTo-AIOIndexArgument $_ }) -join ' ')
    Write-AIOIndexLog $LogPath ('wimlib ' + $argumentText)
    $reader = New-Object AIOIndexNativeReaderV1($Engine, $argumentText)
    $started = $false; $succeeded = $false; $logWriter = $null
    $tail = New-Object 'Collections.Generic.List[string]'
    if ($State) {
        $State.NativePercent = -1.0; $State.NativePhaseKey = ''; $State.NativeActive = $true
        $State.NativeSucceeded = $false
        $State.NativePhase = switch ($Arguments[0]) { 'export' { Get-AIOString 'integrar.phase_prep_export' } 'verify' { Get-AIOString 'integrar.phase_prep_verify' } default { Get-AIOString 'integrar.phase_read_meta' } }
    }
    try {
        if ($LogPath) { $logWriter = New-Object IO.StreamWriter($LogPath, $true, [Text.Encoding]::UTF8) }
        $reader.Start(); $started = $true
        do {
            Assert-AIOIndexNotCancelled $State
            $exited = $reader.HasExited
            # Esperar las ultimas entregas de stdout/stderr antes de drenar y comprobar el codigo.
            if ($exited) { $reader.WaitForExit() }
            foreach ($queue in @($reader.Output, $reader.Error)) {
                $line = $null
                while ($queue.TryDequeue([ref]$line)) {
                    Assert-AIOIndexNotCancelled $State
                    Update-AIOIndexNativeProgress $State $line
                    if (-not [string]::IsNullOrWhiteSpace($line)) {
                        if ($logWriter) { $logWriter.WriteLine($line) }
                        $tail.Add($line)
                        if ($tail.Count -gt 20) { $tail.RemoveAt(0) }
                    }
                }
            }
            # El runspace trabaja en segundo plano; el Timer es el unico que actualiza la GUI.
            if (-not $exited) { Start-Sleep -Milliseconds 75 }
        } while (-not $exited)
        Assert-AIOIndexNotCancelled $State
        if ($reader.ExitCode -ne 0) { throw (Get-AIOString 'errors.e633' -FormatArgs @(($reader.ExitCode), ($tail -join "`n"))) }
        $succeeded = $true
    } finally {
        try {
            # No se retira el temporal mientras el proceso pueda seguir escribiendo.
            if ($started) { $reader.CancelAndWait() }
        } finally {
            if ($logWriter) { $logWriter.Dispose() }
            $reader.Dispose()
            if ($State) { $State.NativeActive = $false; $State.NativeSucceeded = $succeeded }
        }
    }
}

function Read-AIOIndexCatalog {
    param([string]$Path, [string]$Engine, [hashtable]$State, [string]$LogPath)
    $file = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($file.PSIsContainer -or $file.Extension -notin @('.wim', '.esd')) { throw (Get-AIOString 'errors.e585') }
    $xmlPath = Join-Path ([IO.Path]::GetTempPath()) ('AIO-indices-' + [guid]::NewGuid().ToString('N') + '.xml')
    try {
        Invoke-AIOIndexNative $Engine @('info', $file.FullName, "--extract-xml=$xmlPath") $State $LogPath
        $settings = New-Object Xml.XmlReaderSettings
        $settings.DtdProcessing = [Xml.DtdProcessing]::Prohibit
        $settings.XmlResolver = $null
        $reader = [Xml.XmlReader]::Create($xmlPath, $settings)
        try {
            $xml = New-Object Xml.XmlDocument
            $xml.XmlResolver = $null
            $xml.Load($reader)
        } finally { $reader.Dispose() }
        $nodes = @($xml.SelectNodes('/WIM/IMAGE'))
        if ($nodes.Count -eq 0) { throw (Get-AIOString 'errors.e335') }
        foreach ($node in $nodes) {
            $arch = [string]$node.WINDOWS.ARCH
            $archName = switch ($arch) { '0' { 'x86' } '9' { 'x64' } '12' { 'ARM64' } default { $arch } }
            [pscustomobject]@{
                Source = $file.FullName; Index = [int]$node.GetAttribute('INDEX')
                Name = [string]$node.NAME; Description = [string]$node.DESCRIPTION
                DisplayName = [string]$node.DISPLAYNAME; DisplayDescription = [string]$node.DISPLAYDESCRIPTION
                Architecture = $archName; Edition = [string]$node.WINDOWS.EDITIONID
                Build = [string]$node.WINDOWS.VERSION.BUILD; Flags = [string]$node.FLAGS
                ProductType = [string]$node.WINDOWS.PRODUCTTYPE
                InstallationType = [string]$node.WINDOWS.INSTALLATIONTYPE
                Bytes = [long]$node.TOTALBYTES
                SourceLength = $file.Length; SourceTicks = $file.LastWriteTimeUtc.Ticks
            }
        }
    } finally {
        if ([IO.File]::Exists($xmlPath)) {
            try {
                [IO.File]::Delete($xmlPath)
            } catch {
                if ($LogPath) {
                    try { Write-AIOIndexLog $LogPath ("No se pudo eliminar XML temporal '$xmlPath': $($_.Exception.Message)") } catch {}
                } elseif (Get-Command -Name 'Write-Log' -ErrorAction SilentlyContinue) {
                    try { Write-Log -LogLevel WARN -Message "IntegrarIndices: No se pudo eliminar XML temporal '$xmlPath': $($_.Exception.Message)" } catch {}
                }
            }
        }
    }
}

function Format-AIOIndexOutputName {
    param([string]$Name, [string]$Architecture, [int]$Suffix = 0)
    if ([string]::IsNullOrWhiteSpace($Name)) { return '' }
    $arch = switch ($Architecture.Trim().ToUpperInvariant()) {
        'X86' { 'x86' }; 'X64' { 'x64' }; 'ARM64' { 'ARM64' }
        '' { 'sin arquitectura' }; default { $Architecture.Trim() }
    }
    # La arquitectura se muestra en su columna, no como sufijo del nombre.
    # Aceptar etiquetas anteriores en corchetes o parentesis; conservar el
    # resto del texto personalizado, como (LTSC), (2) o [Empresa].
    $baseName = $Name.Trim()
    $architectures = '(?:x86|x64|ARM64|sin arquitectura|' + [regex]::Escape($arch) + ')'
    $pattern = '\s*(?:\[\s*' + $architectures + '\s*\]|\(\s*' + $architectures + '\s*\))\s*$'
    while ($baseName -match $pattern) { $baseName = [regex]::Replace($baseName, $pattern, '', 'IgnoreCase').Trim() }
    if (-not $baseName) { return '' }
    if ($Suffix -gt 1) { $baseName += ' (' + $Suffix + ')' }
    return $baseName
}

function New-AIOIndexPlanEntry {
    param([object]$Image, [object[]]$Existing = @())
    $baseName = $Image.Name.Trim()
    if (-not $baseName) { $baseName = Get-AIOString 'integrar.image_fallback_fmt' $Image.Index }
    $name = Format-AIOIndexOutputName $baseName $Image.Architecture
    if (-not $name) { $baseName = Get-AIOString 'integrar.image_fallback_fmt' $Image.Index; $name = Format-AIOIndexOutputName $baseName $Image.Architecture }
    $suffix = 2
    while (@($Existing | Where-Object { $_.Name -ieq $name }).Count) {
        $name = Format-AIOIndexOutputName $baseName $Image.Architecture $suffix; $suffix++
    }
    [pscustomobject]@{
        Source = $Image.Source; Index = $Image.Index; Name = $name
        OriginalName = $Image.Name; Description = $Image.Description
        DisplayName = [string]$Image.DisplayName; DisplayDescription = [string]$Image.DisplayDescription
        OriginalEdition = $Image.Edition
        Architecture = $Image.Architecture; Edition = $Image.Edition; Build = $Image.Build
        ProductType = $Image.ProductType; InstallationType = $Image.InstallationType
        Flags = $Image.Flags; Bytes = $Image.Bytes
        SourceLength = $Image.SourceLength; SourceTicks = $Image.SourceTicks; Boot = $false
    }
}

function Get-AIOIndexArchitectureKey {
    param([string]$Architecture)
    return $Architecture.Trim().ToUpperInvariant()
}

function Test-AIOIndexPlanMove {
    param([Collections.IList]$Plan, [int]$Index, [ValidateSet(-1, 1)][int]$Direction)
    $target = $Index + $Direction
    if ($Index -lt 0 -or $Index -ge $Plan.Count -or $target -lt 0 -or $target -ge $Plan.Count) { return $false }
    return (Get-AIOIndexArchitectureKey $Plan[$Index].Architecture) -eq (Get-AIOIndexArchitectureKey $Plan[$target].Architecture)
}

function Move-AIOIndexPlanEntry {
    param([Collections.IList]$Plan, [int]$Index, [ValidateSet(-1, 1)][int]$Direction)
    # La misma regla protege los botones, los atajos y las llamadas sin GUI.
    if (-not (Test-AIOIndexPlanMove $Plan $Index $Direction)) { return $Index }
    $target = $Index + $Direction
    $entry = $Plan[$Index]
    $Plan.RemoveAt($Index)
    $Plan.Insert($target, $entry)
    return $target
}

function Group-AIOIndexPlanByArchitecture {
    param([Collections.IList]$Plan, [int]$SelectedIndex = -1)
    # Indice original como desempate explicito: Sort-Object de PS 5.1 no tiene -Stable.
    $ordered = @(for ($i = 0; $i -lt $Plan.Count; $i++) {
        $arch = Get-AIOIndexArchitectureKey $Plan[$i].Architecture
        $rank = switch ($arch) { 'X86' { 0 }; 'X64' { 1 }; 'ARM64' { 2 }; default { 3 } }
        [pscustomobject]@{ Rank = $rank; Architecture = $arch; Position = $i; Entry = $Plan[$i] }
    })
    $ordered = @($ordered | Sort-Object Rank, Architecture, Position)
    $Plan.Clear()
    $selected = -1
    foreach ($item in $ordered) {
        if ($item.Position -eq $SelectedIndex) { $selected = $Plan.Count }
        [void]$Plan.Add($item.Entry)
    }
    return $selected
}

function Add-AIOIndexPlanImages {
    param([Collections.IList]$Plan, [object[]]$Images, [int]$SelectedIndex = -1)
    $added = 0
    foreach ($image in $Images) {
        # Una misma fuente/indice se agrega una sola vez, incluso entre lotes.
        $exists = @($Plan | Where-Object { $_.Source -ieq $image.Source -and $_.Index -eq $image.Index }).Count -gt 0
        if ($exists) { continue }
        [void]$Plan.Add((New-AIOIndexPlanEntry $image @($Plan)))
        $SelectedIndex = $Plan.Count - 1
        $added++
    }
    # Insertar cada nuevo indice en su grupo, sin alterar el orden manual
    # de los indices que ya estaban dentro de esa arquitectura.
    if ($added -gt 0) { $SelectedIndex = Group-AIOIndexPlanByArchitecture $Plan $SelectedIndex }
    [pscustomobject]@{ Added = $added; SelectedIndex = $SelectedIndex }
}

function Get-AIOIndexArchitectureBreaks {
    param([object[]]$Plan)
    # Indices de filas reales cuyo margen inferior separa dos arquitecturas.
    # No introducir filas ficticias: la fila N siempre corresponde al indice N.
    for ($i = 0; $i -lt ($Plan.Count - 1); $i++) {
        $current = Get-AIOIndexArchitectureKey $Plan[$i].Architecture
        $next = Get-AIOIndexArchitectureKey $Plan[$i + 1].Architecture
        if ($current -ne $next) { $i }
    }
}

function Assert-AIOIndexArchitectureGroups {
    param([object[]]$Plan)
    $seen = @{}
    $previous = $null
    foreach ($entry in $Plan) {
        $key = Get-AIOIndexArchitectureKey $entry.Architecture
        if ($null -ne $previous -and $key -eq $previous) { continue }
        if ($seen.ContainsKey($key)) {
            throw (Get-AIOString 'errors.e378')
        }
        $seen[$key] = $true
        $previous = $key
    }
}

function Test-AIOIndexWindows11 {
    param([object]$Image)
    return (Get-AIOWimImageProfile $Image).IsWindows11
}

function Set-AIOIndexPlanMetadata {
    param([object]$Entry, [object]$Metadata, [object[]]$OtherEntries = @())
    Assert-AIOWimMetadata $Metadata
    $name = Format-AIOIndexOutputName $Metadata.Name $Entry.Architecture
    if (-not $name) { throw (Get-AIOString 'errors.e172') }
    if (@($OtherEntries | Where-Object { $_.Name -ieq $name }).Count) {
        throw (Get-AIOString 'errors.e535' -FormatArgs @($name))
    }
    # Validar antes de modificar la entrada. OriginalName/OriginalEdition conservan
    # la identidad de la fuente para su verificacion y las advertencias de arranque.
    $Entry.Name = $name
    foreach ($field in @('Description', 'DisplayName', 'DisplayDescription', 'Edition')) {
        $Entry.$field = [string]$Metadata.$field
    }
}

function Get-AIOIndexMetadataArguments {
    param([object]$Entry, [object]$Original)
    # NAME ya se asigna al exportar. Escribir solo cambios explicitos en los
    # otros campos; conservar nodos ausentes y FLAGS de la imagen original.
    $properties = [ordered]@{
        Description = 'DESCRIPTION'; DisplayName = 'DISPLAYNAME'
        DisplayDescription = 'DISPLAYDESCRIPTION'; Edition = 'WINDOWS/EDITIONID'
    }
    foreach ($field in $properties.Keys) {
        if ([string]$Entry.$field -cne [string]$Original.$field) {
            '--image-property=' + $properties[$field] + '=' + [string]$Entry.$field
        }
    }
}

function Get-AIOIndexCompatibilityWarnings {
    param([object[]]$Plan)
    $architectures = @($Plan | Select-Object -ExpandProperty Architecture -Unique | Where-Object { $_ })
    if ($architectures.Count -gt 1) {
        [pscustomobject]@{ Code = 'MixedArchitecture'; Message = (Get-AIOString 'integrar.warn_mixed_arch') }
    }
    if ($architectures -icontains 'x86' -and @($Plan | Where-Object { Test-AIOIndexWindows11 $_ }).Count -gt 0) {
        [pscustomobject]@{ Code = 'X86Windows11'; Message = (Get-AIOString 'integrar.warn_x86_win11') }
    }
    if ($architectures -icontains 'ARM64') {
        [pscustomobject]@{ Code = 'ARM64'; Message = (Get-AIOString 'integrar.warn_arm64') }
    }
}

function Assert-AIOIndexPlan {
    param([object[]]$Plan, [string]$Destination)
    if (-not $Plan -or $Plan.Count -eq 0) { throw (Get-AIOString 'errors.e001') }
    Assert-AIOIndexArchitectureGroups $Plan
    if ([string]::IsNullOrWhiteSpace($Destination)) { throw (Get-AIOString 'errors.e580') }
    $dest = [IO.Path]::GetFullPath($Destination)
    if ([IO.Path]::GetExtension($dest) -ine '.wim') { throw (Get-AIOString 'errors.e099') }
    if (-not [IO.Directory]::Exists([IO.Path]::GetDirectoryName($dest))) { throw (Get-AIOString 'errors.e301') }
    if (Test-Path -LiteralPath $dest) { throw (Get-AIOString 'errors.e118') }
    $names = @{}
    $boots = 0
    foreach ($entry in $Plan) {
        if ($entry.Index -lt 1) { throw (Get-AIOString 'errors.e291') }
        Assert-AIOWimMetadata $entry
        if ($names.ContainsKey($entry.Name)) { throw (Get-AIOString 'errors.e534' -FormatArgs @(($entry.Name))) }
        $names[$entry.Name] = $true
        if ($entry.Boot) { $boots++ }
        $source = Get-Item -LiteralPath $entry.Source -Force -ErrorAction Stop
        if ($source.PSIsContainer -or $source.Extension -notin @('.wim', '.esd')) { throw (Get-AIOString 'errors.e592') }
        if ($source.FullName -ieq $dest) { throw (Get-AIOString 'errors.e116') }
        if ($source.Length -ne $entry.SourceLength -or $source.LastWriteTimeUtc.Ticks -ne $entry.SourceTicks) {
            throw (Get-AIOString 'errors.e332' -FormatArgs @(($entry.Source)))
        }
    }
    if ($boots -gt 1) { throw (Get-AIOString 'errors.e593') }
    return $dest
}

function Export-AIOIndexPlan {
    param([object[]]$Plan, [string]$Destination, [string]$Engine,
          [ValidateSet('LZX','XPRESS','none')][string]$Compression = 'LZX', [hashtable]$State)
    $dest = Assert-AIOIndexPlan $Plan $Destination
    Assert-AIOIndexNotCancelled $State
    $sources = @($Plan | Select-Object -ExpandProperty Source -Unique)
    # Consultar montajes externos a esta instancia antes de bloquear las fuentes.
    if ($env:OS -eq 'Windows_NT') {
        $mounted = @(Get-WindowsImage -Mounted -ErrorAction Stop)
        foreach ($mount in $mounted) {
            if ($mount.ImagePath -and $sources -icontains [IO.Path]::GetFullPath($mount.ImagePath)) {
                throw (Get-AIOString 'errors.e334' -FormatArgs @(($mount.ImagePath)))
            }
        }
    }
    $pending = Join-Path ([IO.Path]::GetDirectoryName($dest)) ('.aio-indices-' + [guid]::NewGuid().ToString('N') + '.wim')
    $log = $dest + '.' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.log'
    $locks = New-Object 'Collections.Generic.List[IDisposable]'
    try {
        $State.LogPath = $log
        Write-AIOIndexLog $log 'Inicio de integracion. Las fuentes se abren solo para lectura.'
        foreach ($source in $sources) {
            $locks.Add([IO.File]::Open($source, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read))
        }
        # Revalidar tras adquirir los bloqueos para cerrar la ventana de cambios externos.
        [void](Assert-AIOIndexPlan $Plan $dest)
        $catalogs = @{}
        foreach ($source in $sources) {
            $State.Status = Get-AIOString 'integrar.status_validating_src' ([IO.Path]::GetFileName($source))
            $catalogs[$source] = @(Read-AIOIndexCatalog $source $Engine $State $log)
        }
        foreach ($entry in $Plan) {
            $original = @($catalogs[$entry.Source] | Where-Object { $_.Index -eq $entry.Index })
            if ($original.Count -ne 1 -or $original[0].Name -cne $entry.OriginalName) { throw (Get-AIOString 'errors.e135' -FormatArgs @(($entry.Index), ($entry.Source))) }
        }
        $position = 0
        foreach ($entry in $Plan) {
            Assert-AIOIndexNotCancelled $State
            $position++
            $State.Status = Get-AIOString 'integrar.status_exporting_item' $position $Plan.Count $entry.Name
            $State.Progress = [int](80 * ($position - 1) / $Plan.Count)
            $argsList = @('export', "--compress=$Compression", '--check')
            if ($entry.Boot) { $argsList += '--boot' }
            $argsList += @('--', $entry.Source, [string]$entry.Index, $pending, $entry.Name)
            Invoke-AIOIndexNative $Engine $argsList $State $log
            $original = $catalogs[$entry.Source] | Where-Object { $_.Index -eq $entry.Index } | Select-Object -First 1
            $metadataArgs = @(Get-AIOIndexMetadataArguments $entry $original)
            if ($metadataArgs.Count) {
                Assert-AIOIndexNotCancelled $State
                $State.Status = Get-AIOString 'integrar.status_applying_meta' $position
                Invoke-AIOIndexNative $Engine (@('info') + $metadataArgs + @('--', $pending, [string]$position)) $State $log
            }
        }
        $State.Progress = 85
        $State.Status = Get-AIOString 'integrar.status_verifying_wim'
        Invoke-AIOIndexNative $Engine @('verify', $pending) $State $log
        $result = @(Read-AIOIndexCatalog $pending $Engine $State $log)
        if ($result.Count -ne $Plan.Count) { throw (Get-AIOString 'errors.e297') }
        for ($i = 0; $i -lt $Plan.Count; $i++) {
            $expected = $Plan[$i]; $actual = $result[$i]
            if ($actual.Index -ne ($i + 1) -or $actual.Name -cne $expected.Name -or
                $actual.Description -cne $expected.Description -or $actual.Flags -cne $expected.Flags -or
                $actual.DisplayName -cne $expected.DisplayName -or $actual.DisplayDescription -cne $expected.DisplayDescription -or
                $actual.Architecture -ne $expected.Architecture -or $actual.Edition -cne $expected.Edition -or
                $actual.ProductType -cne $expected.ProductType -or $actual.InstallationType -cne $expected.InstallationType -or
                $actual.Build -ne $expected.Build -or $actual.Bytes -ne $expected.Bytes) {
                throw (Get-AIOString 'errors.e363' -FormatArgs @(($i + 1)))
            }
        }
        Assert-AIOIndexNotCancelled $State
        Write-AIOIndexLog $log 'Verificacion correcta. Publicando el archivo de salida.'
        # File.Move no reemplaza un archivo aparecido durante el trabajo. Mismo volumen.
        [IO.File]::Move($pending, $dest)
        $State.Progress = 100
        $State.Status = Get-AIOString 'integrar.status_wim_verified'
        [pscustomobject]@{ Destination = $dest; Count = $Plan.Count; LogPath = $log }
    } finally {
        foreach ($handle in $locks) { $handle.Dispose() }
        if ([IO.File]::Exists($pending)) {
            try {
                [IO.File]::Delete($pending)
            } catch {
                try { Write-AIOIndexLog $log ("No se pudo eliminar temporal pendiente '$pending': $($_.Exception.Message)") } catch {}
            }
        }
    }
}

function Invoke-AIOIndexWork {
    param([string]$Engine, [string]$Action, [object]$Payload, [hashtable]$State)
    $ErrorActionPreference = 'Stop'
    try {
        if ($Action -eq 'Load') {
            $images = New-Object Collections.ArrayList
            $failures = New-Object Collections.ArrayList
            foreach ($path in $Payload.Paths) {
                Assert-AIOIndexNotCancelled $State
                $State.Status = Get-AIOString 'integrar.status_reading_file' ([IO.Path]::GetFileName($path))
                try { foreach ($item in @(Read-AIOIndexCatalog $path $Engine $State)) { [void]$images.Add($item) } }
                catch [OperationCanceledException] { throw }
                catch { [void]$failures.Add($path + ': ' + $_.Exception.Message) }
            }
            [pscustomobject]@{ Success = $true; Action = $Action; Images = $images.ToArray(); Failures = $failures.ToArray() }
        } else {
            $result = Export-AIOIndexPlan -Plan $Payload.Plan -Destination $Payload.Destination -Engine $Engine -Compression $Payload.Compression -State $State
            [pscustomobject]@{ Success = $true; Action = $Action; Result = $result }
        }
    } catch {
        [pscustomobject]@{ Success = $false; Cancelled = ($_.Exception -is [OperationCanceledException]); Message = $_.Exception.Message; LogPath = $State.LogPath }
    }
}

function Show-AIOIndexIntegrator {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    try { $engine = Find-AIOIndexWimlib } catch { [void][Windows.Forms.MessageBox]::Show($_.Exception.Message, (Get-AIOString 'integrar.title_short')); return }
    $modulePath = Join-Path $PSScriptRoot 'Modulo-IntegrarIndices.ps1'
    $ui = @{
        Catalog = New-Object Collections.ArrayList
        Plan = New-Object Collections.ArrayList
        Worker = $null; Handle = $null; Action = ''; State = $null; Started = $null
        ProgressValue = 0; ProgressBusy = $false; Animation = 0
    }
    $form = New-Object Windows.Forms.Form
    $form.Text = Get-AIOString 'integrar.form_title'
    $form.Size = New-Object Drawing.Size(1220, 820)
    $form.MinimumSize = New-Object Drawing.Size(960, 700)
    $form.StartPosition = 'CenterScreen'
    $formFont = New-Object Drawing.Font('Segoe UI', 9)
    $form.Font = $formFont
    $form.AutoScaleMode = 'Dpi'
    # Paleta compartida visualmente con DeployVHD, Drivers y BootSetup.
    $form.BackColor = [Drawing.Color]::FromArgb(30, 30, 30)
    $form.ForeColor = [Drawing.Color]::White

    $root = New-Object Windows.Forms.TableLayoutPanel
    $root.Dock = 'Fill'; $root.Padding = New-Object Windows.Forms.Padding(16)
    $root.ColumnCount = 1; $root.RowCount = 7
    foreach ($height in @(56, 44, -1, 52, 44, 52, 100)) {
        if ($height -eq -1) { [void]$root.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100))) }
        else { [void]$root.RowStyles.Add((New-Object Windows.Forms.RowStyle('Absolute', $height))) }
    }
    $form.Controls.Add($root)
    $intro = New-Object Windows.Forms.Label
    $intro.Text = Get-AIOString 'integrar.intro'
    $intro.Dock = 'Fill'; $intro.AutoSize = $true
    $intro.ForeColor = [Drawing.Color]::Silver
    $root.Controls.Add($intro, 0, 0)

    function New-AIOIndexButton([string]$Text, [int]$Width = 150) {
        $b = New-Object Windows.Forms.Button
        $b.Text = $Text; $b.Width = $Width; $b.Height = 32
        $b.FlatStyle = 'Flat'; $b.UseVisualStyleBackColor = $false
        $b.BackColor = [Drawing.Color]::FromArgb(60, 60, 60)
        $b.ForeColor = [Drawing.Color]::White
        $b.FlatAppearance.BorderColor = [Drawing.Color]::FromArgb(85, 85, 85)
        $b.FlatAppearance.BorderSize = 1
        $b.Margin = New-Object Windows.Forms.Padding(0, 0, 8, 0)
        return $b
    }
    $sourceBar = New-Object Windows.Forms.FlowLayoutPanel
    $sourceBar.Dock = 'Fill'; $sourceBar.WrapContents = $false
    $addSource = New-AIOIndexButton (Get-AIOString 'integrar.btn_add_sources') 155
    $addSource.BackColor = [Drawing.Color]::RoyalBlue
    $clearSources = New-AIOIndexButton (Get-AIOString 'integrar.btn_clear_sources') 135
    $sourceBar.Controls.AddRange(@($addSource, $clearSources))
    $root.Controls.Add($sourceBar, 0, 1)

    $columns = New-Object Windows.Forms.TableLayoutPanel
    $columns.Dock = 'Fill'; $columns.ColumnCount = 2; $columns.RowCount = 1
    [void]$columns.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 48)))
    [void]$columns.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 52)))
    $root.Controls.Add($columns, 0, 2)
    $sourceGroup = New-Object Windows.Forms.GroupBox
    $sourceGroup.ForeColor = [Drawing.Color]::Cyan
    $sourceGroup.Text = Get-AIOString 'integrar.grp_sources'; $sourceGroup.Dock = 'Fill'
    $planGroup = New-Object Windows.Forms.GroupBox
    $planGroup.ForeColor = [Drawing.Color]::Orange
    $planGroup.Text = Get-AIOString 'integrar.grp_plan'; $planGroup.Dock = 'Fill'
    $columns.Controls.Add($sourceGroup, 0, 0); $columns.Controls.Add($planGroup, 1, 0)

    function New-AIOIndexGrid {
        $grid = New-Object Windows.Forms.DataGridView
        $grid.Dock = 'Fill'; $grid.AllowUserToAddRows = $false; $grid.AllowUserToDeleteRows = $false
        $grid.AllowUserToOrderColumns = $false; $grid.RowHeadersVisible = $false
        $grid.AutoSizeColumnsMode = 'Fill'; $grid.SelectionMode = 'FullRowSelect'
        $grid.BackgroundColor = [Drawing.Color]::FromArgb(45, 45, 48)
        $grid.ForeColor = [Drawing.Color]::White; $grid.BorderStyle = 'None'
        $grid.GridColor = [Drawing.Color]::FromArgb(65, 65, 68)
        $grid.EnableHeadersVisualStyles = $false
        $grid.ColumnHeadersBorderStyle = 'Single'
        $grid.DefaultCellStyle.BackColor = [Drawing.Color]::FromArgb(45, 45, 48)
        $grid.DefaultCellStyle.ForeColor = [Drawing.Color]::White
        $grid.DefaultCellStyle.SelectionBackColor = [Drawing.Color]::FromArgb(0, 92, 155)
        $grid.DefaultCellStyle.SelectionForeColor = [Drawing.Color]::White
        $grid.AlternatingRowsDefaultCellStyle.BackColor = [Drawing.Color]::FromArgb(38, 38, 41)
        $grid.ColumnHeadersDefaultCellStyle.BackColor = [Drawing.Color]::FromArgb(50, 50, 50)
        $grid.ColumnHeadersDefaultCellStyle.ForeColor = [Drawing.Color]::Silver
        $grid.ColumnHeadersDefaultCellStyle.SelectionBackColor = [Drawing.Color]::FromArgb(50, 50, 50)
        $grid.ColumnHeadersDefaultCellStyle.SelectionForeColor = [Drawing.Color]::White
        $grid.RowTemplate.Height = 28; $grid.AllowUserToResizeRows = $false
        return $grid
    }
    function Add-AIOIndexColumn($Grid, [string]$Name, [string]$Title, [int]$Width, [bool]$Editable = $false) {
        $col = New-Object Windows.Forms.DataGridViewTextBoxColumn
        $col.Name = $Name; $col.HeaderText = $Title; $col.FillWeight = $Width
        $col.ReadOnly = -not $Editable; $col.SortMode = 'NotSortable'
        [void]$Grid.Columns.Add($col)
    }
    $sourceGrid = New-AIOIndexGrid
    $sourceGrid.ReadOnly = $true; $sourceGrid.MultiSelect = $true
    Add-AIOIndexColumn $sourceGrid 'Source' (Get-AIOString 'integrar.col_source') 90
    Add-AIOIndexColumn $sourceGrid 'Index' (Get-AIOString 'integrar.col_index') 40
    Add-AIOIndexColumn $sourceGrid 'Name' (Get-AIOString 'integrar.col_name') 170
    Add-AIOIndexColumn $sourceGrid 'Arch' (Get-AIOString 'integrar.col_arch') 45
    Add-AIOIndexColumn $sourceGrid 'Build' 'Build' 55
    $sourceGroup.Controls.Add($sourceGrid)
    $planGrid = New-AIOIndexGrid
    $planGrid.MultiSelect = $false
    Add-AIOIndexColumn $planGrid 'Order' (Get-AIOString 'integrar.col_order') 40
    Add-AIOIndexColumn $planGrid 'Name' (Get-AIOString 'integrar.col_out_name') 165
    Add-AIOIndexColumn $planGrid 'Source' (Get-AIOString 'integrar.col_src_idx') 120
    Add-AIOIndexColumn $planGrid 'Arch' (Get-AIOString 'integrar.col_arch') 45
    $bootColumn = New-Object Windows.Forms.DataGridViewCheckBoxColumn
    $bootColumn.Name = 'Boot'; $bootColumn.HeaderText = 'WinPE'; $bootColumn.FillWeight = 45
    $bootColumn.FlatStyle = 'Flat'
    $bootColumn.SortMode = 'NotSortable'; [void]$planGrid.Columns.Add($bootColumn)
    $planGroup.Controls.Add($planGrid)
    $actions = New-Object Windows.Forms.FlowLayoutPanel
    $actions.Dock = 'Fill'; $actions.Padding = New-Object Windows.Forms.Padding(0, 10, 0, 0)
    $addSelected = New-AIOIndexButton (Get-AIOString 'integrar.btn_add_selected') 160
    $addAll = New-AIOIndexButton (Get-AIOString 'integrar.btn_add_all') 140
    $up = New-AIOIndexButton (Get-AIOString 'integrar.btn_up') 80; $down = New-AIOIndexButton (Get-AIOString 'integrar.btn_down') 80
    $remove = New-AIOIndexButton (Get-AIOString 'integrar.btn_remove') 85; $clearPlan = New-AIOIndexButton (Get-AIOString 'integrar.btn_clear_plan') 115
    $actions.AutoScroll = $true
    $actions.Controls.AddRange(@($addSelected, $addAll, $up, $down, $remove, $clearPlan))
    $root.Controls.Add($actions, 0, 3)

    $outputRow = New-Object Windows.Forms.TableLayoutPanel
    $outputRow.Dock = 'Fill'; $outputRow.ColumnCount = 3; $outputRow.RowCount = 1
    [void]$outputRow.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute', 65)))
    [void]$outputRow.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100)))
    [void]$outputRow.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Absolute', 130)))
    $outputLabel = New-Object Windows.Forms.Label
    $outputLabel.Text = Get-AIOString 'integrar.lbl_output'; $outputLabel.Dock = 'Fill'
    $outputLabel.ForeColor = [Drawing.Color]::Silver
    $destination = New-Object Windows.Forms.TextBox
    $destination.Dock = 'Fill'
    $destination.BackColor = [Drawing.Color]::FromArgb(50, 50, 50)
    $destination.ForeColor = [Drawing.Color]::White
    $destination.BorderStyle = 'FixedSingle'
    $browse = New-AIOIndexButton (Get-AIOString 'integrar.btn_browse') 120
    $outputRow.Controls.Add($outputLabel, 0, 0); $outputRow.Controls.Add($destination, 1, 0); $outputRow.Controls.Add($browse, 2, 0)
    $root.Controls.Add($outputRow, 0, 4)

    $footer = New-Object Windows.Forms.FlowLayoutPanel
    $footer.Dock = 'Fill'; $footer.WrapContents = $false
    $compression = New-Object Windows.Forms.ComboBox
    $compression.DropDownStyle = 'DropDownList'; $compression.Width = 190
    $compression.FlatStyle = 'Flat'
    $compression.BackColor = [Drawing.Color]::FromArgb(50, 50, 50)
    $compression.ForeColor = [Drawing.Color]::White
    [void]$compression.Items.AddRange(@((Get-AIOString 'integrar.comp_lzx'), (Get-AIOString 'integrar.comp_xpress'), (Get-AIOString 'integrar.comp_none')))
    $compression.SelectedIndex = 0
    $build = New-AIOIndexButton (Get-AIOString 'integrar.btn_build') 125
    $build.BackColor = [Drawing.Color]::SeaGreen
    $cancel = New-AIOIndexButton (Get-AIOString 'integrar.btn_cancel_proc') 145; $cancel.Enabled = $false
    $cancel.BackColor = [Drawing.Color]::DarkOrange
    $cancel.ForeColor = [Drawing.Color]::Black
    $close = New-AIOIndexButton (Get-AIOString 'integrar.btn_close') 85
    $footer.Controls.AddRange(@($compression, $build, $cancel, $close))
    $root.Controls.Add($footer, 0, 5)
    $statusBox = New-Object Windows.Forms.TableLayoutPanel
    $statusBox.Dock = 'Fill'; $statusBox.RowCount = 4; $statusBox.ColumnCount = 1
    foreach ($height in @(32, 18, 32, 18)) {
        [void]$statusBox.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', $height)))
    }
    $status = New-Object Windows.Forms.Label
    $status.Text = Get-AIOString 'integrar.status_initial'; $status.Dock = 'Fill'; $status.AutoEllipsis = $true
    $status.ForeColor = [Drawing.Color]::Cyan
    # Igual que DeployVHD: paneles propios para que el progreso respete el tema oscuro.
    $progress = New-Object Windows.Forms.Panel
    $progress.Dock = 'Fill'; $progress.BackColor = [Drawing.Color]::FromArgb(50, 50, 50)
    $progress.AccessibleName = Get-AIOString 'integrar.acc_progress_name'
    $progressFill = New-Object Windows.Forms.Panel
    $progressFill.BackColor = [Drawing.Color]::LightGreen
    $progressFill.Width = 0; $progress.Controls.Add($progressFill)
    $renderProgress = {
        $width = $progress.ClientSize.Width
        if ($width -le 0) { return }
        $progressFill.Height = $progress.ClientSize.Height
        if ($ui.ProgressBusy) {
            $progressFill.Width = [Math]::Min($width, [Math]::Max(30, [int]($width / 5)))
            $travel = [Math]::Max(1, $width - $progressFill.Width)
            $progressFill.Left = [int](($ui.Animation * 15) % $travel)
            $progress.AccessibleDescription = Get-AIOString 'integrar.access_reading'
        } else {
            $progressFill.Left = 0
            $progressFill.Width = [int]($width * [Math]::Min(100, [Math]::Max(0, $ui.ProgressValue)) / 100)
            $progress.AccessibleDescription = Get-AIOString 'integrar.acc_progress_desc' $ui.ProgressValue
        }
    }
    $progress.Add_Resize({ & $renderProgress })
    $nativeStatus = New-Object Windows.Forms.Label
    $nativeStatus.Text = Get-AIOString 'integrar.native_idle'
    $nativeStatus.Dock = 'Fill'; $nativeStatus.AutoEllipsis = $true
    $nativeStatus.ForeColor = [Drawing.Color]::Silver
    $nativeProgress = New-Object Windows.Forms.Panel
    $nativeProgress.Dock = 'Fill'; $nativeProgress.BackColor = [Drawing.Color]::FromArgb(50, 50, 50)
    $nativeProgress.AccessibleName = Get-AIOString 'integrar.acc_native_name'
    $nativeFill = New-Object Windows.Forms.Panel
    $nativeFill.BackColor = [Drawing.Color]::DodgerBlue
    $nativeFill.Width = 0; $nativeProgress.Controls.Add($nativeFill)
    $renderNativeProgress = {
        $width = $nativeProgress.ClientSize.Width
        if ($width -le 0) { return }
        $nativeFill.Height = $nativeProgress.ClientSize.Height
        $value = if ($ui.State) { [double]$ui.State.NativePercent } else { -1.0 }
        if ($value -lt 0 -and $ui.Worker) {
            $nativeFill.Width = [Math]::Min($width, [Math]::Max(30, [int]($width / 5)))
            $travel = [Math]::Max(1, $width - $nativeFill.Width)
            $nativeFill.Left = [int](($ui.Animation * 15) % $travel)
            $nativeProgress.AccessibleDescription = Get-AIOString 'integrar.access_waiting_pct'
        } else {
            $nativeFill.Left = 0
            # Como DeployVHD: el 100% informado no confirma exito hasta comprobar ExitCode.
            $maximum = if ($ui.State -and $ui.State.NativeSucceeded) {100.0} else {99.9}
            $display = [Math]::Max(0, [Math]::Min($maximum, $value))
            $nativeFill.Width = [int][Math]::Floor($width * $display / 100)
            $nativeProgress.AccessibleDescription = Get-AIOString 'integrar.acc_native_desc' ($display.ToString('0.0'))
        }
    }
    $nativeProgress.Add_Resize({ & $renderNativeProgress })
    $statusBox.Controls.Add($status, 0, 0); $statusBox.Controls.Add($progress, 0, 1)
    $statusBox.Controls.Add($nativeStatus, 0, 2); $statusBox.Controls.Add($nativeProgress, 0, 3)
    $root.Controls.Add($statusBox, 0, 6)
    $tips = New-Object Windows.Forms.ToolTip
    $tips.SetToolTip($planGrid, (Get-AIOString 'tips.integrar.planGrid'))
    $tips.SetToolTip($addSource, (Get-AIOString 'tips.integrar.addSource'))
    $tips.SetToolTip($up, (Get-AIOString 'tips.integrar.up'))
    $tips.SetToolTip($down, (Get-AIOString 'tips.integrar.down'))
    $tips.SetToolTip($progress, (Get-AIOString 'tips.integrar.progress'))
    $tips.SetToolTip($nativeProgress, (Get-AIOString 'tips.integrar.nativeProgress'))
    $tips.SetToolTip($clearSources, (Get-AIOString 'tips.integrar.clearSources'))
    $editableControls = @($addSource, $clearSources, $sourceGrid, $planGrid, $addSelected, $addAll, $up, $down, $remove, $clearPlan, $destination, $browse, $compression, $build)

    $updateMoveButtons = {
        $selected = if ($planGrid.SelectedRows.Count) { $planGrid.SelectedRows[0].Index } else { -1 }
        $up.Enabled = (-not $ui.Worker) -and (Test-AIOIndexPlanMove $ui.Plan $selected -1)
        $down.Enabled = (-not $ui.Worker) -and (Test-AIOIndexPlanMove $ui.Plan $selected 1)
    }
    $planGrid.Add_SelectionChanged({ & $updateMoveButtons })
    $syncPlan = {
        [void]$planGrid.EndEdit()
        for ($i = 0; $i -lt $ui.Plan.Count; $i++) {
            $ui.Plan[$i].Boot = [bool]$planGrid.Rows[$i].Cells['Boot'].Value
        }
    }
    $refreshPlan = {
        param([int]$Selected = -1)
        $planGrid.Rows.Clear()
        for ($i = 0; $i -lt $ui.Plan.Count; $i++) {
            $entry = $ui.Plan[$i]
            $row = $planGrid.Rows.Add([object[]]@(($i + 1), $entry.Name, ('{0} / {1}' -f [IO.Path]::GetFileName($entry.Source), $entry.Index), $entry.Architecture, $entry.Boot))
            $planGrid.Rows[$row].Cells['Source'].ToolTipText = $entry.Source
            $planGrid.Rows[$row].Cells['Name'].ToolTipText = Get-AIOString 'integrar.tooltip_edit' $entry.Edition $entry.DisplayName $entry.Description
        }
        $dividerHeight = [Math]::Max(4, [int]($planGrid.Font.Height / 3))
        foreach ($rowIndex in @(Get-AIOIndexArchitectureBreaks @($ui.Plan.ToArray()))) {
            $planGrid.Rows[$rowIndex].Height = $planGrid.RowTemplate.Height + $dividerHeight
            $planGrid.Rows[$rowIndex].DividerHeight = $dividerHeight
        }
        $planGrid.ClearSelection()
        if ($Selected -ge 0 -and $Selected -lt $planGrid.Rows.Count) {
            $planGrid.CurrentCell = $planGrid.Rows[$Selected].Cells['Name']
            $planGrid.Rows[$Selected].Selected = $true
        }
        $planGroup.Text = Get-AIOString 'integrar.grp_plan_count' $ui.Plan.Count
        & $updateMoveButtons
    }
    $refreshSources = {
        $sourceGrid.Rows.Clear()
        foreach ($entry in $ui.Catalog) {
            $row = $sourceGrid.Rows.Add([object[]]@([IO.Path]::GetFileName($entry.Source), $entry.Index, $entry.Name, $entry.Architecture, $entry.Build))
            $sourceGrid.Rows[$row].Tag = $entry
            $sourceGrid.Rows[$row].Cells['Source'].ToolTipText = $entry.Source
        }
        $sourceGrid.ClearSelection()
    }
    $startWork = {
        param([string]$Action, [object]$Payload)
        $ui.State = [hashtable]::Synchronized(@{ Cancel = $false; Progress = 0; Status = (Get-AIOString 'integrar.status_starting'); LogPath = ''; NativePercent = -1.0; NativePhase = ''; NativePhaseKey = ''; NativeActive = $false; NativeSucceeded = $false })
        $ui.Action = $Action; $ui.Started = [Diagnostics.Stopwatch]::StartNew()
        $workerLang = if ($Script:AIOI18nActiveLanguage) { [string]$Script:AIOI18nActiveLanguage } elseif ($Script:UI_LANGUAGE) { [string]$Script:UI_LANGUAGE } else { 'auto' }
        $workerScript = {
            param($ModulePath, $Engine, $Action, $Payload, $State, $Lang)
            $ErrorActionPreference = 'Stop'
            $i18nPath = Join-Path (Split-Path -Parent $ModulePath) 'I18n.ps1'
            if (Test-Path -LiteralPath $i18nPath -PathType Leaf) {
                . $i18nPath
                [void](Initialize-AIOI18n -PreferredLanguage $Lang)
            }
            . $ModulePath
            Invoke-AIOIndexWork $Engine $Action $Payload $State
        }
        try {
            $ui.Worker = [PowerShell]::Create()
            [void]$ui.Worker.AddScript($workerScript.ToString()).AddArgument($modulePath).AddArgument($engine).AddArgument($Action).AddArgument($Payload).AddArgument($ui.State).AddArgument($workerLang)
            $ui.Handle = $ui.Worker.BeginInvoke()
        } catch {
            if ($null -ne $ui.Worker) {
                try { $ui.Worker.Dispose() } catch {}
                $ui.Worker = $null
            }
            $ui.Handle = $null
            if ($null -ne $ui.Started) { $ui.Started.Stop() }
            foreach ($control in $editableControls) { $control.Enabled = $true }
            & $updateMoveButtons
            $cancel.Enabled = $false
            $ui.ProgressBusy = $false
            & $renderProgress; & $renderNativeProgress
            throw
        }
        foreach ($control in $editableControls) { $control.Enabled = $false }
        $cancel.Enabled = $true
        $status.ForeColor = [Drawing.Color]::Yellow
        $nativeStatus.ForeColor = [Drawing.Color]::Silver
        $nativeStatus.Text = Get-AIOString 'integrar.native_waiting_pct'
        $ui.ProgressValue = 0; $ui.ProgressBusy = $true; $ui.Animation = 0
        & $renderProgress; & $renderNativeProgress
    }
    $showError = { param([string]$Message) [void][Windows.Forms.MessageBox]::Show($form, $Message, (Get-AIOString 'integrar.title_short'), 'OK', 'Warning') }
    $timer = New-Object Windows.Forms.Timer
    $timer.Interval = 200
    $timer.Add_Tick({
        if (-not $ui.Worker) { return }
        $status.Text = Get-AIOString 'integrar.status_general_fmt' $ui.State.Status ([string]$ui.State.Progress) ($ui.Started.Elapsed.ToString('hh\:mm\:ss'))
        $ui.ProgressBusy = ($ui.Action -eq 'Load')
        $ui.ProgressValue = [int]$ui.State.Progress; $ui.Animation++
        & $renderProgress; & $renderNativeProgress
        if ([double]$ui.State.NativePercent -ge 0) {
            $maximum = if ($ui.State.NativeSucceeded) {100.0} else {99.9}
            $percent = [Math]::Min($maximum, [double]$ui.State.NativePercent)
            $nativeStatus.Text = $ui.State.NativePhase + ': ' + $percent.ToString('0.0') + '%'
            if ($ui.State.NativePercent -eq 100 -and $ui.State.NativeActive) { $nativeStatus.Text += (Get-AIOString 'integrar.phase_finishing_suffix') }
        } else {
            $nativeStatus.Text = Get-AIOString 'integrar.native_phase_wait' $ui.State.NativePhase
        }
        if (-not $ui.Handle.IsCompleted) { return }
        $worker = $ui.Worker
        $timer.Stop()
        try {
            $answers = @($worker.EndInvoke($ui.Handle))
            if ($worker.HadErrors -or $answers.Count -ne 1) { throw (Get-AIOString 'errors.e_idx_worker_failed' -FormatArgs @(($worker.Streams.Error -join "`r`n"))) }
            $answer = $answers[0]
            if (-not $answer.Success) {
                $status.Text = if ($answer.Cancelled) { Get-AIOString 'integrar.status_cancelled' } else { Get-AIOString 'integrar.status_not_created' }
                $status.ForeColor = if ($answer.Cancelled) { [Drawing.Color]::Gold } else { [Drawing.Color]::Salmon }
                $nativeStatus.ForeColor = $status.ForeColor
                $nativeStatus.Text = if ($answer.Cancelled) { Get-AIOString 'integrar.native_cancelled' } else { Get-AIOString 'integrar.native_stopped_err' }
                $detail = $answer.Message
                if ($answer.LogPath) { $detail += "`r`n`r`n" + (Get-AIOString 'integrar.log_path_prefix') + $answer.LogPath }
                & $showError $detail
            } elseif ($answer.Action -eq 'Load') {
                # Renovar todas las filas de cada fuente leida; puede haber perdido indices.
                # El plan conserva su instantanea y exige volver a agregar una fuente modificada.
                $loadedSources = @($answer.Images | Select-Object -ExpandProperty Source -Unique)
                for ($i = $ui.Catalog.Count - 1; $i -ge 0; $i--) {
                    if ($loadedSources -icontains $ui.Catalog[$i].Source) { $ui.Catalog.RemoveAt($i) }
                }
                foreach ($entry in $answer.Images) { [void]$ui.Catalog.Add($entry) }
                & $refreshSources
                $nativeStatus.Text = Get-AIOString 'integrar.native_read_done'
                $status.ForeColor = if ($answer.Failures.Count) { [Drawing.Color]::Gold } else { [Drawing.Color]::LightGreen }
                $status.Text = Get-AIOString 'integrar.status_catalog_count' $ui.Catalog.Count
                if ($answer.Failures.Count) { & $showError ((Get-AIOString 'integrar.err_read_sources_hdr') + "`r`n`r`n" + ($answer.Failures -join "`r`n`r`n")) }
            } else {
                $ui.ProgressValue = 100
                $ui.State.NativePercent = 100; $ui.State.NativeSucceeded = $true
                $nativeStatus.Text = Get-AIOString 'integrar.native_verified'
                $nativeStatus.ForeColor = [Drawing.Color]::LightGreen
                $status.ForeColor = [Drawing.Color]::LightGreen
                $status.Text = Get-AIOString 'integrar.status_wim_created' $answer.Result.Destination
                [void][Windows.Forms.MessageBox]::Show($form, (Get-AIOString 'integrar.msg_wim_created' $answer.Result.Count $answer.Result.Destination $answer.Result.LogPath), (Get-AIOString 'integrar.msg_wim_created_title'), 'OK', 'Information')
            }
        } catch { $status.Text = Get-AIOString 'integrar.status_process_err'; $status.ForeColor = [Drawing.Color]::Salmon; & $showError $_.Exception.Message }
        finally {
            $ui.Worker = $null; $ui.Handle = $null; $worker.Dispose(); $ui.Started.Stop()
            foreach ($control in $editableControls) { $control.Enabled = $true }
            & $updateMoveButtons
            $cancel.Enabled = $false; $ui.ProgressBusy = $false
            & $renderProgress; & $renderNativeProgress
            $timer.Start()
        }
    })
    $addSource.Add_Click({
        try {
            $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'OpenFile' -Title (Get-AIOString 'integrar.dialog_sources_title') -Filter (Get-AIOString 'integrar.filter_wim_esd') -Multiselect -CheckFileExists $true -Owner $form
            if ($dlgRes.Accepted -and $dlgRes.Paths.Count -gt 0) { & $startWork 'Load' @{ Paths = @($dlgRes.Paths) } }
        } catch { & $showError $_.Exception.Message }
    })
    $clearSources.Add_Click({ $ui.Catalog.Clear(); & $refreshSources })
    $addEntries = {
        param([bool]$All)
        & $syncPlan
        $rows = if ($All) { @($sourceGrid.Rows) } else { @($sourceGrid.SelectedRows | Sort-Object Index) }
        $selected = if ($planGrid.SelectedRows.Count) { $planGrid.SelectedRows[0].Index } else { -1 }
        $images = @($rows | ForEach-Object { $_.Tag })
        $result = Add-AIOIndexPlanImages -Plan $ui.Plan -Images $images -SelectedIndex $selected
        & $refreshPlan $result.SelectedIndex
        if ($result.Added -gt 0) {
            $status.Text = Get-AIOString 'integrar.status_added_group'
        }
    }
    $addSelected.Add_Click({ & $addEntries $false })
    $addAll.Add_Click({ & $addEntries $true })
    $sourceGrid.Add_CellDoubleClick({ param($sender, $e) if ($e.RowIndex -ge 0) { & $addEntries $false } })
    $moveSelection = {
        param([int]$Direction)
        if ($ui.Worker) { return }
        & $syncPlan
        if ($planGrid.SelectedRows.Count) {
            $selected = Move-AIOIndexPlanEntry $ui.Plan $planGrid.SelectedRows[0].Index $Direction
            & $refreshPlan $selected
        }
    }
    $up.Add_Click({ & $moveSelection -1 }); $down.Add_Click({ & $moveSelection 1 })
    $openMetadata = {
        param([int]$Selected)
        try {
            if ($ui.Worker -or $Selected -lt 0 -or $Selected -ge $ui.Plan.Count) { return }
            & $syncPlan
            $entry = $ui.Plan[$Selected]
            $draft = Show-AIOWimMetadataDraftEditor -Image $entry -Owner $form
            if ($null -ne $draft) {
                $others = @(for ($i = 0; $i -lt $ui.Plan.Count; $i++) { if ($i -ne $Selected) { $ui.Plan[$i] } })
                Set-AIOIndexPlanMetadata -Entry $entry -Metadata $draft -OtherEntries $others
                & $refreshPlan $Selected
                $status.Text = Get-AIOString 'integrar.status_meta_saved'
            }
        } catch { & $showError $_.Exception.Message }
    }
    $planGrid.Add_CellMouseDoubleClick({ param($sender, $e)
        # Mantener la casilla WinPE como control de un clic; editar solo desde
        # las celdas de texto, sin entrar antes en un editor de nombre en linea.
        if ($e.Button -eq [Windows.Forms.MouseButtons]::Left -and $e.RowIndex -ge 0 -and
            $e.ColumnIndex -ge 0 -and $e.ColumnIndex -ne $planGrid.Columns['Boot'].Index) {
            & $openMetadata $e.RowIndex
        }
    })
    $planGrid.Add_KeyDown({ param($sender, $e)
        if ($e.Alt -and $e.KeyCode -eq 'Up') { & $moveSelection -1; $e.Handled = $true; $e.SuppressKeyPress = $true }
        elseif ($e.Alt -and $e.KeyCode -eq 'Down') { & $moveSelection 1; $e.Handled = $true; $e.SuppressKeyPress = $true }
        elseif (($e.KeyCode -eq 'Enter' -or $e.KeyCode -eq 'F2') -and $planGrid.SelectedRows.Count) {
            $e.Handled = $true; $e.SuppressKeyPress = $true
            & $openMetadata $planGrid.SelectedRows[0].Index
        }
    })
    $planGrid.Add_CurrentCellDirtyStateChanged({
        if ($planGrid.IsCurrentCellDirty -and $planGrid.CurrentCell.ColumnIndex -eq 4) { [void]$planGrid.CommitEdit([Windows.Forms.DataGridViewDataErrorContexts]::Commit) }
    })
    $planGrid.Add_CellValueChanged({ param($sender, $e)
        if ($e.RowIndex -ge 0 -and $e.ColumnIndex -eq 4 -and [bool]$planGrid.Rows[$e.RowIndex].Cells['Boot'].Value) {
            foreach ($row in $planGrid.Rows) { if ($row.Index -ne $e.RowIndex) { $row.Cells['Boot'].Value = $false } }
        }
    })
    $remove.Add_Click({
        & $syncPlan
        if ($planGrid.SelectedRows.Count) {
            $index = $planGrid.SelectedRows[0].Index
            $ui.Plan.RemoveAt($index); & $refreshPlan ([Math]::Min($index, $ui.Plan.Count - 1))
        }
    })
    $clearPlan.Add_Click({ $ui.Plan.Clear(); & $refreshPlan })
    $browse.Add_Click({
        $dlgRes = Invoke-AIOIsolatedFileDialog -Mode 'SaveFile' -Filter (Get-AIOString 'integrar.wim_filter_short') -DefaultExt 'wim' -AddExtension $true -FileName 'install_integrado.wim' -Title (Get-AIOString 'integrar.dialog_save_title') -Owner $form
        if ($dlgRes.Accepted -and $dlgRes.Path) { $destination.Text = $dlgRes.Path }
    })
    $build.Add_Click({
        try {
            & $syncPlan
            $plan = @($ui.Plan.ToArray())
            $dest = Assert-AIOIndexPlan $plan $destination.Text.Trim()
            if ($Script:IMAGE_MOUNTED -eq 1 -and @($plan | Where-Object { $_.Source -ieq $Script:WIM_FILE_PATH }).Count) {
                throw (Get-AIOString 'errors.e604')
            }
            $summary = Get-AIOString 'integrar.confirm_summary' $plan.Count $dest
            $warnings = @(Get-AIOIndexCompatibilityWarnings $plan)
            foreach ($warning in $warnings) { $summary += "`r`n`r`n" + $warning.Message }
            $summary += Get-AIOString 'integrar.confirm_continue'
            $icon = if ($warnings.Count) { 'Warning' } else { 'Question' }
            if ([Windows.Forms.MessageBox]::Show($form, $summary, (Get-AIOString 'integrar.confirm_create_title'), 'YesNo', $icon, 'Button2') -ne 'Yes') { return }
            & $startWork 'Build' @{ Plan = $plan; Destination = $dest; Compression = @('LZX','XPRESS','none')[$compression.SelectedIndex] }
        } catch { & $showError $_.Exception.Message }
    })
    $cancel.Add_Click({ if ($ui.Worker) { $ui.State.Cancel = $true; $ui.State.Status = if ($ui.Action -eq 'Load') { Get-AIOString 'integrar.status_cancelling_load' } else { Get-AIOString 'integrar.status_cancelling_build' }; $cancel.Enabled = $false } })
    $close.Add_Click({ $form.Close() })
    $form.Add_FormClosing({ param($sender, $e)
        if ($ui.Worker) { $e.Cancel = $true; & $showError (Get-AIOString 'integrar.err_busy_close') }
    })
    try { & $refreshPlan; $timer.Start(); if (Get-Command -Name 'Initialize-AIOFormToolTips' -ErrorAction SilentlyContinue) { Initialize-AIOFormToolTips -Form $form -ToolTip $tips }; [void]$form.ShowDialog() }
    finally { $timer.Stop(); $timer.Dispose(); $tips.Dispose(); $form.Dispose(); if ($null -ne $formFont) { $formFont.Dispose() } }
}
