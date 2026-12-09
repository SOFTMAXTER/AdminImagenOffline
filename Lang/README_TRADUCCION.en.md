# Language Packs — AdminImagenOffline

> 🌐 [Español](README_TRADUCCION.md) | **English** · [← Main README](../README.en.md)

AdminImagenOffline automatically detects the host OS language (`[System.Globalization.CultureInfo]::CurrentUICulture`) on startup and loads the matching pack from this `Lang\` folder.

## How detection works

1. **Saved preference (`config.json`):** When `"Language"` is set to `"auto"` (default), the Windows UI language is used. The preference is read early at startup (even before administrator, single-instance, and long-path prompts) and can be switched live under **[C] Settings → [3] Interface Language**, automatically invalidating the Dashboard and edition catalog caches.
2. **Fallback cascade:** If Windows is set to `pt-BR`, it looks for `Lang\pt-BR.json` first; if missing, `Lang\pt.json`; if still missing, it falls back to `Lang\es.json`.
3. **Per-key fallback & fault tolerance:** If a translation is missing any newly added key, the string from `Lang\es.json` is shown automatically. If `Script\I18n.ps1` is missing, the orchestrator activates fallback stubs to display `[key]` without cascading errors.
4. **Technical logs:** Forensic logs (`Logs\Registro.log` and internal logs from `IsoMaker`, `Actualizaciones`, and `Lenguajes`) as well as `DISM /English` parsing intentionally remain in their original technical language to streamline troubleshooting and support.

## How to create a new translation (example: Portuguese `pt.json`)

1. Copy `Lang\en.json` (or `Lang\es.json`) and rename it with the ISO language code, such as `Lang\pt.json` or `Lang\fr.json`.
2. Edit the `_meta` block at the top of the file:
   ```json
   "_meta": {
     "code": "pt",
     "name": "Portuguese",
     "nativeName": "Português",
     "author": "Your Name"
   }
   ```
3. Translate only the **values** (to the right of `:`). Do not change key names or placeholders like `{0}`, `{1}` that inject paths, numbers, or versions.
4. Save the file as **UTF-8**.
5. Launch AdminImagenOffline: the new language will appear automatically under **[C] Settings → [3] Interface Language** and auto-activate on Windows hosts using that locale.

## Usage in new PowerShell modules

```powershell
Write-Host (Get-AIOString 'menu.main.title') -ForegroundColor Cyan
Write-Host (Get-AIOString 'save.commit_start' $Script:MOUNTED_INDEX) -ForegroundColor Yellow

# Error messages with {0}, {1} placeholders: pass via -FormatArgs
throw (Get-AIOString 'errors.e024' -FormatArgs @($partes, $encontradas))

# Console menus (↑/↓, Enter and Backspace); key hints use common.nav_hint_* keys
$items = @(@{ Value = 'A'; Label = (Get-AIOString 'menu.main.opt1') })
$opcion = [string](Show-AIOConsoleMenu -Items $items -AllowBack -BackValue 'V')

# Yes/No validation (supports S/N and Y/N)
if (Test-AIOYesResponse $respuesta) { ... }
```
