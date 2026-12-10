
# AdminImagenOffline V1.5.20 by SOFTMAXTER

<p align="center">🌐 <b>Español</b> | <a href="README.en.md">English</a></p>

<p align="center">
  <img width="320" height="250" alt="AdminImagenOffline Logo" src="https://github.com/user-attachments/assets/806cdf93-5a4d-41f1-9d0d-372882c4afcc" />
</p>

**AdminImagenOffline** es un completo script orquestador en PowerShell, diseñado para simplificar la administración y el mantenimiento de imágenes de instalación de Windows (`.wim`, `.esd`, `.vhd`, `.vhdx`). El script encapsula complejas operaciones del sistema en una suite de menús interactivos y GUIs fáciles de usar.

Fue creado para administradores de TI, técnicos de soporte y entusiastas de la personalización de Windows que necesitan modificar, limpiar, reparar, optimizar o convertir imágenes del sistema operativo de manera eficiente, segura y sin conexión.

## 🆕 Novedades en la Versión 1.5.20 (Changelog)

* **OEM Branding: video intro de OOBE (Windows 11)**: Nueva sección para reemplazar el video introductorio de OOBE por un MP4 propio **sin tocar el archivo original de Microsoft** (se instala como `oobe-intro-oem.mp4` más un gancho en `SampleImplementationCollection.js`, y no sobrescribe uno ajeno). Valida que sea un MP4 real y muestra resolución, fotogramas por segundo (FPS), duración, códec (recomendado H.264/AAC), peso y audio, con avisos si supera 50 MB, queda fuera de 24–60 FPS o usa otro códec. Se restaura al original con *Restaurar original*; en Windows 10 o builds de Windows 11 sin un `CloudExperienceHost` OOBE compatible la sección se oculta y compacta automáticamente para mantener la ventana limpia.
* **Resumen previo en OEM Branding**: Antes de aplicar se muestra un cuadro con los cambios (metadatos, fondo, pantalla de bloqueo, tema, foto de perfil, bloqueo corporativo y video OOBE), su destino y las advertencias u omisiones. Nada se modifica hasta confirmar y cancelar deja la imagen intacta.
* **Selector de archivos unificado y *scratch* único por operación**: `Invoke-AIOIsolatedFileDialog` reemplaza los cuadros de diálogo propios de 13 módulos, y `New-AIODismScratchDir`/`Remove-AIODismScratchDir` crean una carpeta `AIO_<prefijo>_<id>` en el Scratch para cada operación de DISM (Limpieza y Reparación, Addons, Appx, Bloatware, Conversión, Drivers, Edición, Features, Idiomas, Guardar y otras), además de aislar `TEMP`/`TMP` en `AIO_sfc_<id>` durante SFC Offline, de modo que operaciones simultáneas o interrumpidas no comparten ni dejan temporales. Actualizaciones e Idiomas conservan el log temporal de DISM en `Logs\` solo si la operación falla.
* **Diagnóstico de Sysprep (Offline)**: Nuevo módulo `Modulo-Sysprep.ps1`, accesible desde *Limpieza y Reparación* (opción 8), que audita la imagen montada (WIM o VHD/VHDX) antes de generalizarla con **10 comprobaciones**: binarios de Sysprep, logs Panther/UnattendGC (errores, códigos y paquetes AppX bloqueadores como `0x80073cf2`), operaciones pendientes de CBS/WinSxS, estado de Setup (`ImageState`, `GeneralizationState`, `SystemSetupInProgress`, marca *Upgrade* y coherencia con `State.ini`), `SkipRearm`, riesgo de BitLocker, auto-actualización de Store/AppX, servicios críticos deshabilitados, validez XML de los `unattend.xml` y perfiles de usuario residuales. Una imagen no desplegable, con la marca *Upgrade* o con `ImageState` COMPLETE pero `SystemSetupInProgress` activo se marca como Bloqueador, y el análisis de Panther solo cuenta errores confirmados (también avisa si el estado indica OOBE pero las banderas de Setup están desactivadas, señal de edición manual o sellado incompleto) para evitar falsos positivos. Cada hallazgo se clasifica como OK, Advertencia o Bloqueador y el resumen entrega un veredicto (**LISTO**, **CON ADVERTENCIAS** o **BLOQUEADO**) con su recomendación. Incluye una **interfaz gráfica** (pestañas *Diagnóstico*, *Logs Panther* y *Reparaciones Seguras*, filtros, copia de extractos, re-escaneo) con exportación de reportes **HTML y JSON** a `Logs\`.
* **Reparaciones seguras**: Solo se ofrecen correcciones offline reversibles y con confirmación (`PreventDeviceEncryption = 1`, políticas de Store, restauración del inicio de servicios críticos, `Setup\Upgrade = 0`, limpieza de `PendingFileRenameOperations` y archivado de `setuperr.log`/`setupact.log` de Panther). Nunca se altera `ImageState` artificialmente ni se borra `pending.xml`.
* **Ayudas emergentes unificadas**: Un sistema central de *tooltips* se inicializa en todas las ventanas (Appx, Addons, Bloatware, Drivers, Unattend, Metadata, Tweaks, Servicios, OEM Branding, Edición, Despliegue, ISO, Arranque, Features, Integrar Índices y Sysprep), también muestra la ayuda sobre controles deshabilitados y lee **139 textos traducidos**.
* **Menús con memoria**: Los menús de consola recuerdan la última opción elegida y colocan el cursor en ella al volver. La confirmación escrita de *Cambiar Edición* sobre un VHD/VHDX acepta `CONFIRMAR` o `CONFIRM`, las preguntas `[S/N]` con recomendación del módulo de *Idiomas* aceptan `Enter` para tomar el valor por defecto al igual que *Actualizaciones*, y los avisos de *Setup y fondos* (`Modulo-BootSetup`) reflejan el flujo actual del menú (*Terminar edición y proceder a Guardar*) en lugar de los atajos anteriores `T y S` / `T y N`.
* **Interfaz y documentación traducidas**: `Lang\es.json` y `Lang\en.json` pasan de 3195 a **4580 textos por idioma** (1385 nuevos; 1839 sobre la 1.5.18): informes y mensajes de Actualizaciones e Idiomas, ISO, Arranque, Conversión, Despliegue, Appx, Integrar Índices, OEM Branding, Bloatware y Servicios, más los textos de Sysprep y las ayudas emergentes. Las características de Windows (*Features*) muestran nombre y descripción desde el catálogo de idiomas, los servicios traducen su tipo de inicio predeterminado y los errores de los componentes C# incrustados (Arranque, Edición, Integrar Índices) y de la validación de cabeceras WIM/SWM de la ISO salen en el idioma activo. Además, las 4 guías del proyecto (`README.md`, `README_Modulo-Actualizaciones.md`, `README_Modulo-Lenguajes.md` y `Lang\README_TRADUCCION.md`) cuentan ahora con su versión bilingüe en inglés (`.en.md`) y selector de idioma en la parte superior.
* **Restauración de permisos SDDL**: Comparación equivalente de descriptores SDDL (`D:P` frente a `D:PAI` añadido por NTFS/`Set-Acl`) en Actualizaciones, Idiomas, Setup (`boot.wim`) y WinRE, evitando falsos fallos al restaurar archivos protegidos como `bootmgr`, `bootmgr.efi` o `winre.wim`.
* **Inyector de Appx**: Se excluyen las extensiones cifradas (`*.eappx`, `*.emsix`, `*.eappxbundle`, `*.emsixbundle`) del filtro del selector de archivos y del escaneo de carpetas para que no aparezcan en la selección, conservando el aviso defensivo si se pasan manualmente.
* **Auditoría integral y compatibilidad PS 5.1 / PS 7**: Endurecimiento transversal de los 32 scripts (compilación C# en PS 7 para *Metadata* y firma UEFI en *Actualizaciones*, corrección de `ApplyUpdate.cmd` en el actualizador eliminando paréntesis dentro de bloques `if (...)` y normalizando CRLF para completar la limpieza y el relanzamiento automático de `AdminImagenOffline.exe`, respaldo/restauración de ACL SDDL con `FileSystemAclExtensions` y `SetSecurityDescriptorSddlForm` acotado, manejo de fechas ISO-8601 en *Preflight*, ordenación CBS `LCU → Enablement`, partición de recuperación MBR en *DeployVHD*, cálculo `Int64` para orígenes de más de 2 GB y ajuste del subtítulo en *ISO Maker*, limpieza segura contra *reparse points* en *Addons*, liberación segura en `finally` de WinRE/colmenas/temporales/fuentes GDI, y corrección de políticas ADMX y comparación `DWORD` sin signo en *Ajustes* y *Bloatware*).

## Características Principales

* **Interfaz Híbrida e Intuitiva**: Combina la fluidez de la consola para la orquestación principal con interfaces gráficas modernas (Windows Forms) para una gestión visual de servicios, aplicaciones, configuraciones y despliegues.
* **Gestión Integral de Imágenes**: Capacidad total para montar, editar, convertir y empaquetar formatos WIM, ESD y SWM. Soporte nativo para manipulación de discos virtuales (VHD/VHDX) con aplicación de cambios en tiempo real.
* **Suite de Personalización Modular**: Organizada en menús dedicados —Contenido (Bloatware, Appx, Addons), Sistema y Comportamiento (Features, Servicios, Tweaks) y OOBE y Marca (Unattend, OEM Branding)— para una gestión más clara del sistema.
* **Inyector de Addons con Soporte DeltaPack**: Integra utilidades sueltas (`.tpk`/`.bpk`/`.reg`) o paquetes completos generados por **DeltaPack Dual-Engine**, respetando el orden de despliegue (WIM → Acciones → Eliminaciones → Registro → Acciones) declarado en su manifiesto.
* **Sistema de Tweaks y Automatización**: Integra un potente motor para aplicar optimizaciones de rendimiento de forma gráfica, importar archivos `.reg` en lote y generar archivos `Unattend.xml` para instalaciones desatendidas (incluyendo la evasión de los requisitos de hardware de Windows 11).
* **Control de Controladores y OSD**: Gestor visual para inyectar carpetas enteras de drivers o desinstalar controladores OEM específicos. Soporte integrado para editar los metadatos de la imagen (Nombres y Descripciones) y gestionar paquetes de idioma (LP) o características bajo demanda (FOD).
* **Herramientas de Arranque y Despliegue**: Creación automatizada de imágenes ISO booteables, modificación directa de los entornos de recuperación (WinRE) y medios de instalación (`boot.wim`), y despliegue rápido del sistema a unidades de almacenamiento físicas o virtuales.
* **Personalización OEM Branding**: Facilidad para inyectar fondos de escritorio predeterminados, imágenes para la pantalla de bloqueo e integrar la información corporativa o de soporte del ensamblador del equipo.
* **Actualizaciones e Idiomas Offline**: Motores dedicados para integrar actualizaciones acumulativas (SSU/LCU/ESU/SetupDU) y paquetes de idioma/LFOD directamente en `install.wim`, `winre.wim` y `boot.wim`, con respaldo *Preflight*, verificación de integridad y reportes detallados por operación.

---

## Requisitos del Sistema

* Sistema Operativo Windows 10 / 11 Pro / Enterprise (Host).
* PowerShell 5.1 o superior.
* Privilegios de Administrador (Elevación UAC).
* Módulo de Hyper-V habilitado (Obligatorio para operaciones de montaje de VHD/VHDX).
* **Dependencia del Motor de Compilación**: La herramienta requiere el binario `oscdimg.exe`. Si no se detecta en las rutas estándar de instalación, el sistema pedirá al usuario que lo localice manualmente mediante un cuadro de diálogo.

  * ⚠️ **Aclaración sobre oscdimg.exe**: El proyecto incluye una copia de `oscdimg.exe` en la carpeta `Tools/` con fines estrictamente prácticos para que puedas probar la herramienta inmediatamente tras descargarla. Sin embargo, se recomienda encarecidamente eliminar este archivo del directorio y utilizar el motor original descargando e instalando el [Windows Assessment and Deployment Kit (ADK)](https://learn.microsoft.com/es-es/windows-hardware/get-started/adk-install) oficial de Microsoft.
* Conexión a internet (Opcional, exclusivamente para el actualizador integrado).

---

## Modo de Uso y Estructura

1. Descarga el repositorio como un archivo `.zip` y extráelo en una ruta corta (ej. `C:\\AdminImagen`).
2. Asegúrate de mantener la integridad de la estructura de directorios para el correcto funcionamiento de la suite:

   ```text
    TuCarpetaPrincipal/
    │
    ├── AdminImagenOffline.exe    <-- Ejecutable Lanzador Principal
    ├── Lang/                      <-- Paquetes de idioma (es.json, en.json) y guía de traducción
    ├── Tools/
    │   ├── oscdimg.exe
    │   ├── SetLockScreen.zip
    │   ├── WiOS-Autounattend-Generator.html
    │   └── wimlib/                <-- wimlib-imagex.exe (verificación e incorporación de winre.wim, integración de índices y ajuste de CREATIONTIME)
    └── Script/
        ├── AdminImagenOffline.ps1
        ├── I18n.ps1
        ├── Metadata-Comun.ps1
        ├── Modulo-Actualizaciones.ps1
        ├── Modulo-Addons.ps1
        ├── Modulo-Appx.ps1
        ├── Modulo-Bloatware.ps1
        ├── Modulo-BootSetup.ps1
        ├── Modulo-Conversion.ps1
        ├── Modulo-Dashboard.ps1
        ├── Modulo-DeployVHD.ps1
        ├── Modulo-Drivers.ps1
        ├── Modulo-Edicion.ps1
        ├── Modulo-EditIndex.ps1
        ├── Modulo-Environments.ps1
        ├── Modulo-Features.ps1
        ├── Modulo-IntegrarIndices.ps1
        ├── Modulo-IsoMaker.ps1
        ├── Modulo-Lenguajes.ps1
        ├── Modulo-Metadata.ps1
        ├── Modulo-Montaje.ps1
        ├── Modulo-OEMBranding.ps1
        ├── Modulo-Save.ps1
        ├── Modulo-ServiciosOffline.ps1
        ├── Modulo-Sysprep.ps1
        ├── Modulo-Tweaks.ps1
        ├── Modulo-UI.ps1
        ├── Modulo-Unattend.ps1
        └── Catalogos/
            ├── Ajustes.ps1
            ├── Bloatware.ps1
            ├── Ediciones.ps1
            └── Servicios.ps1 
    ```

   > 📖 Documentación dedicada para módulos avanzados y traducciones: [README_Modulo-Actualizaciones.md](README_Modulo-Actualizaciones.md), [README_Modulo-Lenguajes.md](README_Modulo-Lenguajes.md) y [Lang/README_TRADUCCION.md](Lang/README_TRADUCCION.md).

3. Haz doble clic en **`AdminImagenOffline.exe`**. El lanzador solicitará permisos de Administrador y preparará el entorno de ejecución de manera automática.

---

## 🚀 Configuración Inicial

Al iniciar el script por primera vez, se te pedirá configurar dos directorios críticos (estas rutas se guardan en `config.json`, junto con el idioma de la interfaz, que por defecto se detecta del sistema y puede cambiarse en **[C] Configuración → [3] Idioma de la Interfaz**):

1. **Directorio de Montaje (`MOUNT\_DIR`):** Carpeta vacía (ej. `C:\\TEMP`) donde se desempaquetará la imagen de Windows para su edición.
2. **Directorio Temporal (`Scratch\_DIR`):** Espacio de trabajo para DISM (ej. `C:\\Scratch`). Se recomienda usar rutas cortas para evitar el límite de 260 caracteres de Windows al extraer paquetes profundos.

---

## 📖 Guía Detallada del Menú Principal y Módulos

A continuación se desglosan las principales opciones del entorno y cómo utilizar los módulos integrados en la suite.

### [ 1 ] Gestión de Imagen
Este es el núcleo de la herramienta. Controla el ciclo de vida del montaje de la imagen.

* **Montar / Guardar / Desmontar Imagen:** Submenú unificado con el ciclo de vida completo del montaje:

  * **Montar Imagen:** Selecciona un archivo `.wim`, `.esd` (solo lectura/exportación) o disco virtual (`.vhd`/`.vhdx`). Incluye la opción **"Extraer desde una ISO"**, que monta la ISO, vacía de forma segura una carpeta de extracción temporal y vuelca el contenido usando `Robocopy` a máxima velocidad. Con discos virtuales (VHD), el script escanea inteligentemente saltándose las particiones EFI/Recovery, localiza la partición de Windows, le asigna una letra de unidad dinámica y la monta. **Importante:** los cambios en un VHD se guardan en tiempo real. La carpeta de extracción debe ser distinta de la raíz, del programa y de la ISO; el contenido se copia a una subcarpeta única con barra de progreso.
  * **Selector de índices:** Al montar o guardar se muestra una lista interactiva con el nombre y el tamaño de cada índice del WIM, precedida de un banner con los datos del archivo.
  * **Recargar WIM:** Desmonta y vuelve a montar un WIM para descartar cambios sin salir del flujo, tras comprobar que la sesión de DISM corresponde a ese WIM. No aplica a los VHD, cuyos cambios son inmediatos.
  * **Guardar Cambios:** Sobrescribir el índice actual, agregarlos como un nuevo índice (*Append*) o exportarlos a un archivo `.wim` completamente nuevo (*Save As*). Al guardar como nuevo WIM, el nombre y la descripción por defecto salen de los metadatos del Dashboard.
  * **Guardar y Desmontar (Commit) / Desmontar sin Guardar:** Si hay bloqueos de registro, el script fuerza un `[GC]::Collect()` (recolección de basura en .NET) para liberar *handles* huérfanos antes de desmontar, evitando corrupciones.
* **Editar Info/Metadatos:** Cambia el nombre interno y la descripción de la imagen (ej. de "Windows 10 Pro" a "Mi Custom OS").
* **Editar Índices:** Permite Exportar uno o varios índices a un único WIM más ligero (nombre automático, sin sobrescribir el origen ni un destino existente) o Eliminar varios índices de forma permanente (se procesan de mayor a menor, nunca el único índice del WIM ni un WIM montado y con **NO** como opción por defecto). Ambas operaciones usan una lista con selección múltiple y se bloquean en VHD/VHDX. También permite **Integrar y ordenar índices** de varias fuentes WIM/ESD en un nuevo WIM mediante una interfaz gráfica, con orden libre, nombres editables, agrupación automática por arquitectura, edición de metadatos por índice y verificación completa del resultado.

### [ 2 ] Convertir Formatos
Herramientas de conversión e ingesta de imágenes.

* **Convertir WIM a ESD / ESD a WIM:** Los archivos `.esd` tienen compresión sólida y no pueden ser modificados directamente. Estas opciones exportan uno o varios índices (uno, una lista como `1,3,5` o todos) entre WIM y ESD (compresión *recovery* hacia ESD, *max* hacia WIM) para su posterior montaje y edición, verificando nombres, orden e índice de arranque de la salida.
* **Dividir WIM/ESD en SWM:** Divide una imagen en partes del tamaño elegido (3800 MB por defecto) y comprueba el límite de 4 GB por archivo cuando el destino es FAT32. Los ESD y las selecciones parciales pasan por un WIM intermedio.
* **Reunir SWM en WIM / ESD:** Valida que el conjunto SWM esté completo y exporta los índices elegidos a un único WIM o ESD.
* **Convertir VHD/VHDX a WIM:** Monta un disco virtual silenciosamente, detecta la partición del sistema operativo, le aplica un *Trim* (Optimización) si es posible, y captura todo el volumen hacia un archivo `.wim` usando compresión máxima. Si el VHD contiene `winre.wim` (dentro de Windows o en sus particiones de recuperación), lo verifica con *wimlib*, lo incorpora a `Windows\System32\Recovery` sin montar el WIM capturado y confirma por SHA-256 que coincide con el origen.

### [ 3 ] Herramientas de Arranque y Medios (Boot Tools)
Diseñado para preparar la distribución y el despliegue final de tu sistema personalizado:

* **Editar boot.wim:** Pregunta qué índice editar (detecta el de instalación por su nombre) y permite inyectar controladores de almacenamiento para que equipos modernos (con tecnologías Intel RST o VMD) reconozcan los discos duros durante la instalación, o inyectar DaRT. En el índice de instalación (Setup) abre además una **GUI de Setup y fondos** con Setup Legacy (`/legacy` en `winpeshl.ini`), estilo Windows 10 (renombra `setupprep.exe` en el índice y en el medio completo), bypass de TPM, Secure Boot y RAM (`LabConfig` offline) y fondo de instalación personalizado con vista previa. Cada cambio conserva un respaldo reversible y se verifica antes del *Commit*: al volver al menú, elige *Terminar edición y proceder a Guardar* para guardar (*Commit*) o descartar todo, incluidos los cambios externos al `boot.wim`.
* **Gestionar WinRE (Entorno de Recuperación):** Localiza `winre.wim` en Windows (y en las particiones *Recovery* si la imagen es un VHD/VHDX), lo copia a una sesión aislada en el *Scratch* verificada por SHA-256, lo monta, permite inyectar Addons o Drivers y, al guardar, hace *Commit*, reexporta con `/Export-Image /Bootable` (recompresión máxima, ahorrando cientos de megabytes de "peso muerto"), verifica la imagen final en solo lectura y la publica en `Windows\System32\Recovery` con respaldo, comprobando contenido, ACL, propietario y atributos, con reversión automática si algo falla.
* **Crear ISO Booteable:** Genera de manera eficiente un archivo ISO listo para ser empleado en herramientas como Rufus o Ventoy, asegurando compatibilidad integral con sistemas UEFI y BIOS Legacy.
* **Despliegue a VHD / Disco Físico:** Aplica directamente tu imagen de Windows (WIM, ESD o conjunto SWM, seleccionando su primera parte) a una unidad de almacenamiento externa o a un disco virtual, particionando y configurando los sectores de arranque de manera totalmente automatizada. Incluye la opción **Compact OS** para reducir el espacio ocupado por Windows 10/11 cliente (a costa de más tiempo de despliegue y uso de CPU). Puedes cancelar el proceso en cualquier momento (se limpia el destino creado) y el tiempo total queda registrado. Antes de borrar revalida el disco destino y comprueba que la imagen de origen no esté en él.

### [ 4 ] Actualizaciones e Idiomas (Servicing)
Menú unificado para los dos motores de servicing offline:

* **Integrar Actualizaciones:** Motor de servicing para medios extraídos (`install.wim`, `winre.wim`, `boot.wim`) que clasifica paquetes CAB/MSU por identidad y contenido interno (sin depender de listas de KB), respeta el orden SSU → ESU → LCU (checkpoint y final) → Enablement → .NET, aplica Setup Dynamic Update y reinyecta `winre.wim` ya actualizado. Crea un respaldo *Preflight* antes de tocar el medio y genera reportes JSON/HTML de cada operación. Incluye verificaciones Pre/Post-Commit opcionales y detiene la integración con un aviso claro si detecta una LCU de la etapa ESU de Windows 10 en una imagen cliente no LTSC (nunca omite comprobaciones de licencia). Guía completa en [README_Modulo-Actualizaciones.md](README_Modulo-Actualizaciones.md).
* **Integrar Idiomas / Crear Medio Multilingüe:** Integra Language Packs, Language Features on Demand y recursos MUI en un medio extraído, con detección automática de ADK/WinPE Add-on y validación de idioma/arquitectura/familia de build antes de modificar nada. Igual que el módulo de Actualizaciones, trabaja de forma transaccional con respaldo *Preflight* y verificación SHA-256. Bloquea ediciones que restringen idiomas adicionales y la mezcla de imágenes Client y Server, y en idiomas de Asia oriental (`ja`, `ko`, `zh`) garantiza las fuentes necesarias en `boot.wim`. Guía completa en [README_Modulo-Lenguajes.md](README_Modulo-Lenguajes.md).

### [ 5 ] Drivers (Inyectar / Eliminar)
Gestión completa de los controladores *offline*.

* **Inyectar Drivers:** Selecciona una carpeta con archivos `.inf`. El motor de DISM inyectará los controladores en el almacén del sistema, con barra de progreso y una casilla para forzar la instalación de drivers sin firmar (`/ForceUnsigned`). Ideal para integrar drivers de red o video antes de instalar.
* **Desinstalar Drivers:** Interfaz gráfica que lista todos los controladores de terceros (OEM) instalados en la imagen montada, permitiendo eliminarlos selectivamente con advertencia reforzada al tocar clases de hardware críticas.

### [ 6 ] Contenido de la Imagen (Apps y Paquetes)
Gestión de todo lo que se ejecuta o se preinstala dentro de la imagen:

* **Eliminar Bloatware (Apps):** Interfaz categorizada para purgar aplicaciones preinstaladas indeseadas, salvaguardando los componentes vitales del sistema operativo. La *Limpieza profunda del menú de Inicio* (plantilla minimalista, sin accesos anclados para los nuevos usuarios) es opcional y viene desmarcada por defecto.
* **Inyector y Actualizador de Apps Modernas (Appx/MSIX):** Motor heurístico de aprovisionamiento offline para paquetes sin cifrar (`.appx`, `.msix`, `.appxbundle` y `.msixbundle`; los paquetes cifrados de la Store quedan excluidos del selector y del escaneo de carpetas). Analiza la identidad y versión reales de paquetes y bundles, detecta lo ya instalado en la imagen y marca cada entrada como **INSTALAR**, **ACTUALIZAR**, **REPARAR** u **OMITIR**. Lee dependencias declaradas en los manifiestos, selecciona versiones y arquitecturas compatibles, valida licencias por familia, procesa frameworks antes que las apps y puede limpiar marcas `Deprovisioned` para reparar paquetes previamente eliminados. Incluye actualización opcional de apps existentes, cancelación segura después del paquete actual y conservación de logs DISM cuando una operación falla.
* **Inyector de Addons (.wim, .tpk, .bpk, .reg):**
  * **Uso:** Integra paquetes de utilidades sueltos (7-Zip, Visual C++, etc.).
  * **Lógica Inteligente:** Si incluyes sufijos en el nombre del archivo (ej. `_x64`, `_x86`), el motor activa el **Escudo de Arquitectura** y omitirá los paquetes que no coincidan con la arquitectura de la imagen montada. Si usas `_main`, les dará prioridad de inyección en la cola. Extrae los empaquetados usando firma binaria para evitar fallos.
  * **Paquetes DeltaPack Dual-Engine:** Al seleccionar un `manifest_*.json`, el motor detecta el paquete como una unidad DeltaPack y ejecuta su `deployment.order` (WIM → Acciones → Eliminaciones → Registro → Acciones) en lugar de tratarlo como un addon suelto.

### [ 7 ] Sistema y Comportamiento (Ajustes del OS)

* **Características de Windows y .NET 3.5:** Activa funciones nativas del sistema como Hyper-V, WSL o añade el soporte clásico de .NET Framework de manera offline.
* **Servicios del Sistema:** Interfaz de fácil lectura para deshabilitar procesos innecesarios de diagnóstico o telemetría, con capacidad de restaurar los valores a su estado original de fábrica.
* **Tweaks y Registro Offline:** Motor visual que aplica configuraciones predefinidas para mejorar la privacidad y el rendimiento. Facilita la inyección inteligente y masiva de archivos `.reg` al sistema.

### [ 8 ] OOBE y Marca (Branding)

* **Automatización OOBE (Unattend.xml):** Genera respuestas XML para instalaciones desatendidas, omitiendo pantallas molestas, configurando redes, cuentas de usuario, contraseñas que nunca expiran y ajustes de la barra de tareas. Incluye un botón para abrir el generador **WiOS** (`Tools\WiOS-Autounattend-Generator.html`) desde la pestaña de importación externa.
* **OEM Branding:** Personaliza fondos de pantalla predeterminados, la pantalla de bloqueo y la información del fabricante (Soporte) en las propiedades del sistema, permite bloquear permanentemente los fondos de pantalla y pantallas de bloqueo aplicados mediante políticas del sistema, junto con un escalado perfecto de las imágenes de perfil para Windows 11. Incluye un video de intro de OOBE personalizable (reversible; se muestra automáticamente solo en imágenes de Windows 11 compatibles y se oculta/compacta en Windows 10 o builds no compatibles) y un resumen de cambios con advertencias que se confirma antes de modificar la imagen.

### [ 9 ] Limpieza y Reparación
Mantenimiento de la integridad de la imagen.

* **CheckHealth / ScanHealth:** Verifica daños en el almacén de componentes. Conserva el código de salida, el diagnóstico y los logs de DISM, y detiene la secuencia si no se confirma un estado.
* **Reparar Imagen (RestoreHealth):** Si la imagen está corrupta, intenta repararla. Si falla, el script despliega un protocolo de emergencia (*Fallback*) que te pedirá un `install.wim` sano para usarlo como fuente de reparación (`/LimitAccess`). Los argumentos se pasan protegidos y el resultado se verifica; si no se confirma, la secuencia se detiene.
* **SFC Offline:** Ejecuta el comprobador de archivos del sistema apuntando a la unidad montada. Muestra el progreso en vivo, traduce los eventos de reparación y finaliza con un resumen del resultado y la ruta del log detallado. Clasifica el resultado de forma conservadora: sin código de salida o con un log incompleto no se considera satisfactorio.
* **Limpiar Componentes (StartComponentCleanup):** Pule el tamaño de la imagen borrando actualizaciones obsoletas. Te preguntará si deseas usar `/ResetBase` (mayor compresión, pero impide desinstalar actualizaciones previas). Tanto en modo manual como en la secuencia completa se verifica el resultado y se informa si DISM pide reiniciar (código 3010).
* **Diagnóstico de Sysprep (Offline):** Revisa la imagen montada antes de generalizar (binarios, Panther, CBS pendiente, estado de Setup, `SkipRearm`, BitLocker, Store/AppX, servicios críticos, `unattend.xml` y perfiles) con veredicto LISTO / CON ADVERTENCIAS / BLOQUEADO, interfaz gráfica, reparaciones seguras opcionales y reportes HTML/JSON en `Logs\`.

### [ 10 ] Cambiar Edición
Permite actualizar la versión de Windows (ej. de `Home` a `Professional` o `Enterprise LTSC`).

Se abre una ventana con tres modos: **Cambio único** (una edición destino), **Escalado automático** (todas las SKU en orden consecutivo) y **Selección personalizada** (solo las SKU marcadas). El resultado puede guardarse en un nuevo WIM multi-edición o anexarse al WIM montado.

* **Nota Técnica:** El script consulta las ediciones de destino viables (`Get-TargetEditions`). Esta operación en archivos WIM es reversible si no se guardan los cambios, pero en un **VHD** es un proceso destructivo e irreversible en tiempo real. El script mostrará una advertencia de seguridad roja si intentas hacer esto sobre un disco virtual.

---

## Notas de Seguridad y Mejores Prácticas

* **ANTIVIRUS / WINDOWS DEFENDER:** Durante las operaciones extensas de guardado o empaquetamiento, las soluciones de seguridad pueden bloquear temporalmente el acceso a los archivos de la imagen. Es recomendable añadir tus carpetas de trabajo a las exclusiones del sistema para prevenir fallos de lectura/escritura.
* **COPIA DE SEGURIDAD:** Es un requisito indispensable mantener un respaldo íntegro de tu archivo original (`.wim` / `.vhdx`) antes de aplicar cambios estructurales, optimizaciones profundas o limpiezas de componentes.
* **DISCOS VIRTUALES (VHD):** Toda modificación efectuada sobre discos virtuales es instantánea e irreversible. A diferencia de las imágenes estáticas, los cambios no se pueden descartar al desmontar el sistema.

---

## ☕ Apoya el Proyecto

AdminImagenOffline es una herramienta concebida para facilitar la ingeniería de sistemas y mejorar los flujos de trabajo en TI. Si esta suite te ha ahorrado horas de configuración, empaquetado y optimización, considera apoyar su desarrollo continuo para asegurar su compatibilidad frente a las constantes actualizaciones de Windows.

* [💳 Donar vía PayPal](https://www.paypal.com/donate/?hosted_button_id=U65G2GXDTUGML)

## Descargo de Responsabilidad

Este software realiza operaciones avanzadas que modifican archivos de imagen base, integran configuraciones y alteran estructuras internas del sistema operativo. El autor, **SOFTMAXTER**, no asume responsabilidad alguna por la pérdida de datos, corrupción de sistemas host o daños colaterales que puedan derivarse del uso inadecuado de la herramienta.

**Utiliza el software bajo tu propio riesgo y evalúa siempre los despliegues en entornos de prueba cerrados antes de su implementación en producción.**

## Autor y Colaboradores

* **Autor Principal**: SOFTMAXTER
* **Colaboradores**: [LatinserverEc](https://github.com/LatinserverEc) (Gracias por el feedback y el testing continuo). Un agradecimiento especial por sus contribuciones, como el **Generador WiOS de Autounattend**, y por sus sugerencias constantes.
* **Análisis y refinamiento de código**: Realizado en colaboración con inteligencia artificial para garantizar máxima calidad, seguridad SDDL, optimización de algoritmos y transición integral a interfaces gráficas nativas de Windows Forms.

---

### Cómo Contribuir

Si tienes ideas o mejoras para este proyecto:

1. Haz un Fork del repositorio principal.
2. Crea una nueva rama (`git checkout -b feature/nueva-funcionalidad`).
3. Aplica y documenta tus cambios asegurando la compatibilidad con el entorno general.
4. Realiza un Push hacia tu rama (`git push origin feature/nueva-funcionalidad`).
5. Abre un Pull Request en el repositorio.

---

## 📝 Licencia y Modelo de Negocio (Dual Licensing)

Este proyecto está amparado bajo derechos de autor y se distribuye utilizando un modelo de **Doble Licencia (Dual Licensing)**:

### 1. Licencia Comunitaria (Open Source)

Distribuida bajo la **Licencia GNU GPLv3**. Eres libre de estudiar, emplear y modificar esta suite en proyectos personales o entornos académicos. Bajo los términos *Copyleft* de esta licencia, cualquier herramienta o software derivado que incorpore fragmentos o módulos completos de AdminImagenOffline **debe ser íntegramente de código abierto** y compartirse obligatoriamente bajo los mismos términos.

### 2. Licencia Comercial Corporativa

En caso de que requieras integrar el motor orquestador, las interfaces o los módulos de esta suite en una solución comercial cerrada (propietaria), o si tu organización demanda Acuerdos de Nivel de Servicio (SLA) y soporte técnico especializado, **debes adquirir una Licencia Comercial**.

Para mayor información o consultas de licenciamiento empresarial, contactar mediante correo electrónico a: `softmaxter@hotmail.com`
