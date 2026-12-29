# Módulo de Actualizaciones — AdminImagenOffline

> 🌐 **Español** | [English](README_Modulo-Actualizaciones.en.md) · [← README principal](README.md)

Integra actualizaciones offline en medios extraídos de Windows 10 y Windows 11.

El módulo clasifica paquetes CAB y MSU mediante identidades y contenido interno, crea un respaldo **Preflight** antes de modificar el medio, mantiene un orden de servicio verificable y genera reportes estructurados de cada operación.

## Contenido

- [Funciones principales](#funciones-principales)
- [Requisitos](#requisitos)
- [Ubicación del módulo](#ubicación-del-módulo)
- [Estructura del repositorio](#estructura-del-repositorio)
- [Categorías reconocidas](#categorías-reconocidas)
- [Uso](#uso)
- [Opciones del asistente](#opciones-del-asistente)
- [Orden y reaplicación CBS](#orden-y-reaplicación-cbs)
- [Preservación de idiomas](#preservación-de-idiomas)
- [Respaldo y restauración](#respaldo-y-restauración)
- [Verificaciones](#verificaciones)
- [Reportes y registros](#reportes-y-registros)
- [Mensajes finales](#mensajes-finales)
- [Solución de problemas](#solución-de-problemas)
- [Advertencias](#advertencias)

## Funciones principales

- Detecta medios con `install.wim` y `boot.wim`.
- Clasifica CAB y MSU por metadatos e identidades internas, sin depender de una lista fija de KB.
- Extrae metadatos de MSU modernos basados en WIM de forma selectiva por lotes (`wimlib-imagex.exe` en bloques de 40 rutas con tiempo límite y respaldo de apertura única con `wimgapi.dll`), excluyendo CAB de cargas IA/Copilot (`*.msix.rif.cab`, `WindowsWorkload.*.cab`) durante la inspección (incluido el modo de respaldo).
- Admite repositorio plano o subcarpetas por categoría.
- Detecta paquetes auxiliares UUP/CompDB y evita enviarlos directamente a `/Add-Package`.
- Procesa cadenas LCU con checkpoint MSU cuando corresponde.
- Actualiza `winre.wim` por separado y lo reinyecta dentro de `install.wim`.
- Puede actualizar todos los índices de `boot.wim`.
- Puede aplicar Setup Dynamic Update al medio y al índice Setup de `boot.wim`.
- Reaplica automáticamente paquetes CBS ya presentes sin desinstalarlos.
- Mantiene el orden planeado y registra el orden realmente ejecutado.
- Tolera consolidación y supersedencia normales de CBS.
- Maneja WinPE-Rejuv en compilaciones modernas.
- Sincroniza archivos de Setup y arranque sin degradar versiones existentes.
- Preserva `lang.ini`, carpetas de idioma y recursos MUI de los TrustedLocales, y purga de forma controlada carpetas de culturas reales de Windows no declaradas en `sources\lang.ini` sobre `sources\`, `boot\` y `efi\microsoft\boot\`.
- Puede exportar una sola edición cuando se selecciona un único índice.
- Puede reconstruir y optimizar todos los WIM.
- Puede usar `wimlib-imagex.exe` para ajustar la fecha interna de creación.
- Puede omitir las verificaciones completas Pre/Post-Commit conservando siempre la verificación estructural final.
- Detecta LCU de la etapa ESU de Windows 10 en imágenes cliente no LTSC y ofrece una preparación ESU offline experimental; si no la aceptas, detiene la integración con una explicación.
- Verifica la integridad de `winre.wim` con `wimlib-imagex.exe` antes de reinyectarlo.
- Genera reportes JSON y HTML (en el idioma activo de la interfaz `es`/`en` con etiquetas de estado localizadas), registro DISM y diagnóstico ZIP.
- Admite ejecución delegada no interactiva desde la GUI mediante `Invoke-AIOUpdateMediaIntegration` (`-SkipPreflightBackup` con índice ligero de rutas/idiomas en memoria sin respaldo físico para carpetas *staging* efímeras, `-NonInteractive` sin avisos ni pausas, `-SilentConsole` ocultando la salida de consola y ejecutando `dism.exe` sin ventana mientras conserva `Registro.log` y `DISM_Consola.log`, y `-ProgressCallback` transmitiendo porcentajes reales de DISM en vivo por fase: WinRE, `install.wim`, `boot.wim`, SetupDU y optimización), utilizada por `Modulo-MotorUUP.ps1` sin alterar el modo interactivo de `[ 1 ] Actualizaciones`.

## Requisitos

- Windows 10 o Windows 11.
- Windows PowerShell 5.1.
- Ejecución como **Administrador**.
- Medio de Windows extraído a una carpeta local escribible.
- `sources\install.wim`.
- Espacio libre suficiente para respaldo, montajes, staging de MSU y reconstrucción.
- No debe existir otra imagen montada.

### install.esd

Este módulo requiere `install.wim`. Si el medio contiene `install.esd`, conviértelo antes de ejecutar Actualizaciones. El módulo de Idiomas puede realizar esa conversión como parte de su flujo.

### ADK

El módulo detecta Windows ADK y utiliza la versión más reciente de DISM disponible. Si no encuentra ADK, puede utilizar DISM del sistema cuando resulte adecuado.

### wimlib

`wimlib-imagex.exe` verifica `winre.wim` antes de reinyectarlo, acelera la extracción selectiva de metadatos en MSU modernos basados en WIM (en lotes de 40 rutas por invocación con tiempo límite y respaldo de apertura única con `wimgapi.dll`) y ajusta el `CREATIONTIME` interno. Debe existir:

```text
TuCarpetaPrincipal\Tools\wimlib\wimlib-imagex.exe
```

o una instalación accesible desde `PATH`.

Sin `wimlib-imagex.exe` no se puede verificar ni reinyectar `winre.wim` y también se omite el ajuste de fecha interna (`CREATIONTIME`); el resto de la integración continúa (utilizando el respaldo nativo `wimgapi.dll` para inspeccionar MSU basados en WIM).

## Ubicación del módulo

Estructura esperada:

```text
TuCarpetaPrincipal\
├── Script\
│   └── Modulo-Actualizaciones.ps1
├── Actualizaciones\
├── Reportes\
├── Logs\
├── Tools\
│   └── wimlib\
│       └── wimlib-imagex.exe
└── config.json
```

Punto de entrada utilizado por AdminImagenOffline:

```powershell
WindowsUpdate-Menu
```

El módulo está diseñado para ejecutarse dentro de AdminImagenOffline.

## Estructura del repositorio

Repositorio predeterminado:

```text
TuCarpetaPrincipal\Actualizaciones
```

Estructura opcional recomendada:

```text
Actualizaciones\
├── SSU\
├── LCU\
├── SafeOS\
├── SecureBoot\
├── SetupDU\
├── ESU\
├── Enablement\
├── OS\
├── DotNet\
├── WinPE\
└── Defender\
```

También se admite una carpeta plana. Las subcarpetas ayudan a expresar una categoría, pero la clasificación final utiliza metadatos internos siempre que están disponibles.

## Categorías reconocidas

### SSU

Servicing Stack Update independiente o extraíble de una LCU cuando el formato lo permite.

### LCU

Latest Cumulative Update. El módulo puede reconocer una cadena con checkpoint MSU y aplicar los paquetes en el orden correspondiente.

### SafeOS

Actualización para Windows Recovery Environment. Se procesa dentro de `winre.wim`.

### SecureBoot

Contenido asociado al mantenimiento de arranque seguro y archivos UEFI admitidos por el módulo.

### SetupDU

Setup Dynamic Update. Se fusiona en la superficie `sources` del medio y, cuando se actualiza `boot.wim`, también en el índice de Windows Setup.

### ESU

Paquetes Extended Security Updates. El módulo no instala ni activa licencias ESU.

Si la LCU pertenece a la etapa ESU de Windows 10 y la imagen es cliente no LTSC (compilaciones 19041 a 19045), el módulo pregunta *Preparar integración ESU offline* (por defecto *No*). Si la aceptas, aplica un método offline experimental y no oficial: diagnostica el estado antes de escribir, usa un perfil fijo por arquitectura (x64, x86 o arm64), modifica el componente de comprobación ESU en `install.wim` y registra un manifiesto. *Preflight* permite restaurar el medio.

Un estado parcial, distinto o más reciente bloquea la preparación automática. Los paquetes de preparación o licenciamiento se integran por separado y no acreditan activación ESU. Las coincidencias con una prueba offline no garantizan el arranque ni las actualizaciones futuras.

Si no aceptas la preparación, el módulo se detiene antes de modificar el medio. Despliega la imagen, activa ESU por el método autorizado y aplica la LCU en el sistema en línea, o usa un medio LTSC compatible.

### Enablement

Paquetes de habilitación que relacionan familias de servicio, por ejemplo 26100 y 26200.

### OS

CAB generales del sistema operativo. Los casos ambiguos se muestran para revisión.

### DotNet

Acumulativos de .NET Framework identificados por metadatos internos.

### WinPE

Paquetes específicos de Windows PE cuando son compatibles.

### Defender

Se procesan como plataforma o firmas de Defender, no como un paquete CBS genérico.

### Auxiliary

Archivos UUP o CompDB usados como apoyo para reconstrucción o clasificación. No se envían directamente a DISM `/Add-Package`.

## Uso

Desde el menú principal de AdminImagenOffline abre el módulo de Actualizaciones.

Menú interno (se navega con **↑/↓**, **Enter** para elegir y **Retroceso** para volver):

```text
Integrar actualizaciones
Restaurar un respaldo Preflight
```

### Flujo de integración

1. Selecciona la carpeta raíz del medio extraído.
2. Confirma o selecciona el repositorio de actualizaciones.
3. Revisa herramientas, categorías y clasificación detectada.
4. Selecciona uno, varios o todos los índices de `install.wim`.
5. Configura WinRE, `boot.wim`, SetupDU, limpieza y optimización.
6. Revisa el plan de ejecución.
7. Selecciona **Iniciar integración** y pulsa `ENTER` (con `Retroceso` se cancela sin cambios).
8. Espera la verificación final.
9. Revisa el resumen y presiona `ENTER` para volver al menú.

## Opciones del asistente

### Actualizar y reinyectar winre.wim

Extrae `winre.wim` desde el índice correspondiente de `install.wim`, aplica SafeOS y los paquetes determinados por la política automática, verifica, optimiza y reinyecta el resultado.

La política LCU de WinRE es automática y depende de la compilación y de la disponibilidad de SafeOS.

### Actualizar boot.wim

Procesa todos los índices de `boot.wim`, preserva la estructura y sincroniza archivos de arranque.

### Aplicar Setup Dynamic Update

Actualiza la superficie `sources` del medio. Cuando `boot.wim` también se procesa, SetupDU se integra en el índice Setup.

### Reaplicación automática

Los paquetes con estado `Installed`, `InstallPending` o `Superseded` pueden enviarse nuevamente a DISM sin desinstalarlos.

CBS decide si:

- acepta la reaplicación;
- considera que no es necesaria;
- determina que no es aplicable.

### Verificaciones completas Pre/Post-Commit

Opción *"Ejecutar verificaciones completas Pre/Post-Commit"* (activada por defecto). Genera informes completos antes y después del commit en `winre.wim`, `install.wim` y `boot.wim`. Si la desactivas, el resumen final lo indica y se conserva la verificación estructural final.

### StartComponentCleanup

Ejecuta limpieza de componentes en `install.wim` y en las superficies configuradas por el flujo.

### ResetBase

Consolida componentes y evita su desinstalación posterior.

### Reconstruir y optimizar WIM

Exporta los índices con compresión máxima y verifica el reemplazo.

### CREATIONTIME

Cuando `wimlib-imagex.exe` está disponible, puede igualar el tiempo interno de creación con `LASTMODIFICATIONTIME`.

## Orden y reaplicación CBS

El módulo construye un plan por contexto y registra:

- posición planeada;
- posición ejecutada;
- categoría;
- paquete;
- dependencias CBS detectadas;
- restricciones;
- estado final (`Applied`, `Reapplied`, etc.).

Un orden habitual puede incluir:

```text
SSU → ESU → LCU checkpoint → LCU final → Enablement → DotNet
```

El orden exacto depende de las identidades y relaciones detectadas. El módulo no usa una lista fija de KB para decidir la secuencia.

En `install.wim` y `boot.wim`, un paquete *Enablement* se coloca siempre después de la cadena LCU que aporta su nivel CBS requerido (política de orden explícita). La misma identidad de familia gobierna la selección y el *staging* de los paquetes.

### Supersedencia

Después de una LCU, CBS puede retirar, consolidar o marcar paquetes anteriores como superseded. Esto no se trata automáticamente como error. La verificación compara operaciones, identidades esperadas, inventario activo y evidencias semánticas.

## Preservación de idiomas

Antes de modificar el medio, el respaldo Preflight registra una política de idiomas basada en `sources\lang.ini`.

Ejemplo:

```json
"LocalePolicy": "LangIni",
"TrustedLocales": [
  "en-us",
  "es-mx"
]
```

Los idiomas declarados en `sources\lang.ini` definen los `TrustedLocales` permitidos en `sources\`, `boot\` y `efi\microsoft\boot\`. Durante el mantenimiento del medio, cualquier carpeta que corresponda a una cultura real de Windows no declarada en `sources\lang.ini` dentro de esas tres superficies se purga de forma controlada, mientras que las carpetas personalizadas o auxiliares que no corresponden a un código de cultura real se conservan intactas.

Después de SetupDU y del mantenimiento de `boot.wim`, el módulo verifica por separado:

- TrustedLocales esperados en `sources\`, `boot\` y `efi\microsoft\boot\`;
- contenido de `sources\lang.ini`;
- carpetas localizadas (sin culturas ajenas a `lang.ini`);
- cantidad de archivos MUI;
- recursos esenciales de Windows Setup.

Esta validación es estructural. No se mezcla con el inventario de paquetes CBS.

## Respaldo y restauración

Antes del primer montaje se crea un respaldo, guardado fuera de la raíz del medio para que una creación posterior de ISO no incorpore las copias por accidente, similar a:

```text
C:\AdminImagenOffline_Backup\WIN11\AAAAMMdd_HHmmss\Preflight
```

El manifiesto Schema 3 contiene:

- raíz del medio;
- cobertura `AllFiles`;
- TrustedLocales;
- SHA-256 por archivo;
- hash índice del conjunto;
- número de archivos;
- tamaño total.

### Salida compacta

Todos los archivos se copian y verifican, pero la consola muestra de forma permanente principalmente `boot.wim`, `install.wim` y el resumen.

### Restauración manual

Selecciona **Restaurar un respaldo Preflight** en el menú interno.

Ámbitos disponibles (menú con **↑/↓** y **Enter**):

```text
Restaurar todo el medio respaldado
Restaurar solamente install.wim
Restaurar solamente boot.wim
Restaurar Setup, sources y archivos de arranque
```

Para confirmar se debe escribir exactamente:

```text
RESTAURAR
```

### Restauración automática después de un fallo

Si el error ocurre después de iniciar cambios, el módulo ofrece restaurar el medio desde Preflight. La restauración se verifica antes de continuar.

## Verificaciones

El módulo comprueba, según el contexto:

- código de salida de DISM;
- operaciones planeadas y ejecutadas;
- identidades esperadas;
- inventario CBS antes y después;
- familia CBS observada;
- paquetes nuevos;
- paquetes retirados o consolidados;
- persistencia después del commit;
- integridad de `winre.wim` con wimlib antes de reinyectarlo;
- hash de `winre.wim` reinyectado;
- estructura final de `install.wim`;
- estructura final de `boot.wim`;
- versiones y arquitectura;
- preservación de TrustedLocales, `lang.ini` y MUI;
- aplicación de SetupDU;
- sincronización de archivos de arranque.

El reporte distingue entre:

- versión final de la imagen;
- familia CBS observada.

No deben interpretarse como el mismo dato.

## Reportes y registros

Salidas habituales:

```text
TuCarpetaPrincipal\
├── Reportes\
│   └── Actualizaciones\
│       ├── Resultado_AIOU_AAAAMMDD_HHMMSS.json
│       └── Resultado_AIOU_AAAAMMDD_HHMMSS.html
└── Logs\
    └── Actualizaciones_AAAAMMDD_HHMMSS.log
```

Diagnósticos:

```text
TuCarpetaPrincipal\Reportes\Diagnosticos\Actualizaciones\
└── Diagnostico_AIOU_AAAAMMDD_HHMMSS.zip
```

El informe HTML (`Resultado_AIOU_AAAAMMDD_HHMMSS.html`) se genera en el idioma activo de la interfaz (`es`/`en`), con atributo `lang`, títulos, columnas de tablas, estados de firma y etiquetas de estado localizadas y precisas para cada resultado de ejecución y verificación.

El ZIP se genera ante errores e incluye `Error.txt`, el informe de fallo JSON/HTML, `DISM_MountedImageInfo.txt`, el manifiesto `Preflight_manifest.json` (si existe respaldo) y la carpeta `Logs` con los logs DISM de la sesión, `DISM_Consola.log` y `AdminImagenOffline.log`. Si no se puede comprimir, se conserva la carpeta `Diagnostico_AIOU_*`.

Los logs temporales por operación de DISM se eliminan automáticamente al finalizar con éxito y se conservan en `Logs\` si una operación de DISM falla. Asimismo, al restaurar archivos protegidos de arranque o sistema (`bootmgr`, `bootmgr.efi`, etc.), la verificación compara descriptores SDDL equivalentes (`D:P` frente a `D:PAI` añadido por NTFS/`Set-Acl`) para evitar falsos fallos y reversiones innecesarias.

Los reportes incluyen:

- estado;
- duración;
- inventario de paquetes;
- imágenes finales;
- orden CBS;
- verificaciones;
- operaciones completadas;
- respaldo utilizado;
- error y fase, cuando corresponde.

## Mensajes finales

El módulo muestra una pantalla final obligatoria en:

- éxito;
- error;
- cancelación;
- restauración.

La pantalla puede mostrar:

- mensaje;
- fase;
- medio;
- respaldo;
- estado de restauración;
- diagnóstico;
- reportes;
- registro DISM;
- línea de error;
- operaciones completadas.

El módulo espera `ENTER` antes de regresar al menú principal.

## Solución de problemas

### El repositorio contiene CAB auxiliares

Los archivos UUP/CompDB clasificados como `Auxiliary` no son errores. Se usan como apoyo y no se envían directamente a `/Add-Package`.

### Se reaplica un paquete ya presente

Es el comportamiento configurado. El módulo lo envía de nuevo a DISM sin desinstalarlo y registra el resultado.

### El WIM mantiene una versión de imagen distinta de la familia CBS

Puede ser normal en una relación de mantenimiento, por ejemplo una imagen 26200 con familia CBS 26100. El reporte muestra ambos valores por separado.

### WinPE-Rejuv vuelve a aparecer

CBS puede conservar o restablecer una identidad neutral durante el mantenimiento. El módulo verifica identidades exactas y consolida los avisos. Revisa el reporte final antes de considerar esto un fallo.

### No aparece la opción de CREATIONTIME

Instala `wimlib-imagex.exe` en `Tools\wimlib` o agrégalo a `PATH`. Esta herramienta es obligatoria para verificar `winre.wim` antes de reinyectarlo: sin `wimlib-imagex.exe` no se puede verificar ni reinyectar `winre.wim` y además se omite el ajuste de `CREATIONTIME` (mientras el resto de la integración continúa).

### install.esd no es aceptado

Convierte el medio a `install.wim` antes de usar este módulo.

### El proceso tarda mucho

Las fases más lentas suelen ser:

- LCU grandes;
- commit de `install.wim`;
- verificación de montaje;
- reconstrucción con compresión máxima;
- respaldo SHA-256 completo.

No cierres la consola mientras DISM esté trabajando.

### El módulo regresó al menú después de un error

La versión actual muestra un resumen final y espera `ENTER`. Verifica que `Modulo-Actualizaciones.ps1` sea la versión más reciente.

### Se detuvo por una LCU de la etapa ESU

Es una protección, no un fallo. Consulta la sección *ESU* de las categorías reconocidas para ver las alternativas.

## Advertencias

- Conserva el respaldo Preflight hasta probar el medio.
- No interrumpas DISM durante montaje, commit, exportación o restauración.
- `ResetBase` impide desinstalar actualizaciones consolidadas.
- Los paquetes ESU siguen sujetos a sus requisitos de licencia y activación.
- No mezcles paquetes de arquitecturas o familias incompatibles sin revisar la clasificación.
- Prueba el medio final en una máquina virtual antes de desplegarlo.
