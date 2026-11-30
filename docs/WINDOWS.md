# Compilar e instalar XCross Mobile desde Windows

La versión **0.2.0** contiene una app de SwiftUI preparada como paquete SwiftPM. `xcm build` compila sus fuentes **en tu PC**, mediante xtool dentro de WSL. No necesitas crear un repositorio, subir el código, instalar GitHub CLI ni iniciar sesión en GitHub. La firma personal y la instalación en el iPhone siguen siendo pasos separados.

La app usa los motores SideSign y Minimuxer para el flujo en el dispositivo. Esta entrega debe comprobarse en un iPhone: las pruebas de scripts no acreditan todavía que compile el proyecto completo, que el transporte funcione en tu versión de iOS o que la autorrenovación termine correctamente.

## Lo que necesitas

Para compilar:

- Windows con **XCross CLI v1.5.4**, [revisión 57f43a6](https://github.com/ameth1208/xcross-cli/commit/57f43a6c400ce042e66f9545c694478eff203601), y esta integración 0.2.0.
- Una distribución Ubuntu inicializada en WSL. También puede ejecutarse el helper directamente en Linux.
- Python 3.10 o posterior. El instalador prepara Python en Windows con `winget` si falta.
- Swift Linux 6.4 o posterior y xtool **1.24.0**. `xcm deps` prepara las herramientas de la distribución; el Swift de Windows no sustituye el compilador Linux.
- **Xcode 27.1.xip**, descargado por ti desde [Apple](https://developer.apple.com/download/all/?q=Xcode). El portal puede pedir tu cuenta Apple y aceptar su licencia. xtool extrae de ese archivo el SDK que utiliza localmente; el proyecto no incluye ni redistribuye Xcode.

Para instalar y probar después:

- iPhone con iOS 17 o posterior, Apple Devices/iTunes y su servicio USB funcionando, teléfono desbloqueado y **Confiar en este computador** aceptado.
- El entorno de firma XCross, una cuenta Apple y `pymobiledevice3` en el Python que utiliza XCross. El comando `setup` conserva la autenticación local existente.
- `pymobiledevice3` debe admitir `apps push`, `apps pull`, `--documents` y `lockdown save-pair-record`; para iOS 27 también necesita `remote pair-host`. El diagnóstico comprueba esos comandos.
- Una **IPA compilada**, con identificador `com.xcross.mobile` y ejecutable `XCrossMobile`. El ZIP de código fuente no es una IPA.

La cuenta Apple gratuita conserva sus límites. No se compran certificados ni se utiliza una cuenta compartida.

## 1. Añadir o actualizar los comandos de xcm

Desde la carpeta extraída de XCross Mobile:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\integration\install-xcm-mobile.ps1
```

El instalador encuentra la ubicación habitual `%LOCALAPPDATA%\Programs\XCrossCLI`. Acepta la revisión exacta compatible de v1.5.4, las integraciones **0.1.0 y 0.1.1 entregadas**, y la versión actual. Comprueba las huellas, conserva una copia antes de modificar y rechaza cambios locales desconocidos, incluidos los de los helpers. Repetir la integración ya actualizada no cambia los archivos.

Si falta Python, prepara Python 3.13 mediante `winget`. Si tampoco existe `winget`, muestra la descarga oficial necesaria. La opción `-Check` comprueba sin instalar herramientas ni modificar el CLI. La opción de PowerShell se aplica a ese proceso y no cambia la política de ejecución del equipo.

Si el CLI está en otra carpeta:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\integration\install-xcm-mobile.ps1 -XcmDirectory C:\repos\xcross-cli
```

El parche legible está en `integration/xcross-v1.5.4.patch`. El instalador también copia `mobile_workflow.py`, `mobile_build.py` y `xcm-mobile.ps1`; aplicar únicamente el `.patch` no copia los helpers.

## 2. Preparar WSL y compilar localmente

Si todavía no has preparado WSL, ejecuta el [comando oficial de instalación](https://learn.microsoft.com/windows/wsl/install):

```powershell
wsl --install -d Ubuntu
```

Completa la autorización de Windows, el reinicio si lo solicita y la creación del usuario al abrir Ubuntu por primera vez. El helper detecta si esta inicialización falta y explica cómo continuar; no la da por terminada automáticamente.

Con WSL listo y el XIP descargado, vuelve a PowerShell, entra en la carpeta de XCross Mobile y ejecuta:

```powershell
xcm deps --xcode-xip "$env:USERPROFILE\Downloads\Xcode_27.1.xip"
xcm mobile build-doctor
xcm build --configuration release
```

Usa la ruta real y el nombre real de tu archivo XIP. Si ya tienes un SDK compatible instalado, basta con `xcm deps`; se reutiliza. Si ejecutas `xcm deps` sin un SDK ni un XIP, puede preparar las herramientas y después detenerse con el comando exacto que falta para importar el SDK. No informa que todo quedó preparado si ese paso sigue pendiente.

### Qué hace `deps`

En Ubuntu/Debian comprueba los paquetes Linux necesarios e instala los que faltan. `sudo` puede pedir **la contraseña local de tu usuario Linux**, introducida directamente en tu terminal. Swift se prepara con [Swiftly oficial](https://www.swift.org/install/linux/), verificando la firma PGP del instalador y de la toolchain. La selección `.swift-version` del proyecto permite usar Swift 6.4.3 sin cambiar la selección de otros proyectos.

Para xtool se usa la [release oficial 1.24.0](https://github.com/xtool-org/xtool/releases/tag/1.24.0) y se comprueban el tamaño y el SHA-256 fijados en el helper. Un xtool existente de esa versión puede reutilizarse. Si hace falta instalarlo, se coloca en `~/.local/share/xcross-mobile/xtool-1.24.0`; se conserva el xtool que utiliza el CLI para firmar e instalar.

El SDK se importa con `xtool sdk install` utilizando tu XIP local. El flujo de build no llama a `xtool setup`, a autenticación Apple ni a comandos USB. Las descargas de herramientas y dependencias públicas pueden utilizar GitHub; **las fuentes de tu proyecto no se suben**.

### Qué hace `build`

El comando comprueba Swift Linux, la versión fijada de xtool y la versión compatible del SDK. Después ejecuta el preparador de dependencias de esta entrega, compila mediante:

```text
xtool dev build --configuration release --ipa
```

Se omite `--sign`; la firma con tu cuenta Apple se solicita más adelante. El preparador comprueba de nuevo las dependencias después del build. Antes de copiar la IPA a `dist`, se validan la estructura ZIP, el bundle ID, el ejecutable, la plataforma iPhoneOS y la cabecera Mach-O arm64. Un fallo de compilación, una IPA ausente o un cambio detectado en los manifiestos impide publicar la nueva salida. No se reutiliza silenciosamente una IPA vieja porque un proceso haya terminado con código cero.

La salida contiene:

- `dist/XCrossMobile.ipa`.
- `dist/SHA256SUMS`.
- `dist/build-manifest.json`, con herramientas, configuración y huellas locales.
- Los archivos de licencia y avisos incluidos en el proyecto.

El registro del build queda en `.xcross-build/logs/`. Si ya había una IPA en `dist`, una compilación fallida la conserva.

Puedes cambiar la configuración, la salida o la distribución de WSL:

```powershell
xcm build --configuration debug --output-dir .\mi-build
xcm deps --distro Ubuntu-24.04 --xcode-xip C:\Descargas\Xcode_27.1.xip
xcm build --distro Ubuntu-24.04
```

`--distro` debe coincidir con un nombre de `wsl --list --quiet`. También puedes seleccionar la distribución con `XCM_WSL_DISTRO`. La ruta completa de preparación queda disponible explícitamente como `xcm mobile deps --install ...`. `xcm mobile deps` sin `--install` solo diagnostica. `xcm init` en la raíz prepara el mismo entorno local; `xcm init ipa` sigue preparando la firma e instalación de IPA.

`xcm mobile build-doctor` revisa la compilación. `xcm mobile doctor` revisa la instalación USB del iPhone. El resto de proyectos Swift, Flutter o xtool del CLI conserva su comportamiento anterior.

### Ejecutarlo directamente en Linux o dentro de WSL

Desde la carpeta del proyecto y usando rutas Linux:

```bash
python3 cli/mobile_build.py deps --install --xcode-xip "$HOME/Downloads/Xcode_27.1.xip"
python3 cli/mobile_build.py doctor
python3 cli/mobile_build.py build --configuration release
```

Los comandos `--repo`, `--ref`, `--resume` y `--allow-private` de la versión remota anterior ya no forman parte de este backend. Consulta [BUILD.md](BUILD.md) para los detalles del nuevo proyecto portable.

Una vez generada la IPA, puedes instalarla desde Windows con:

```powershell
xcm mobile setup .\dist\XCrossMobile.ipa
```

Los ejemplos siguientes usan una IPA que hayas copiado en la carpeta actual.

## 3. Instalar la aplicación

Copia la IPA compilada junto a la carpeta desde la que vas a ejecutar el comando. Conecta el iPhone por USB y mantenlo desbloqueado. Mantén XCross Mobile cerrada hasta que termine la copia.

```powershell
xcm mobile setup .\XCrossMobile.ipa
```

El comando:

1. Comprueba la estructura de la IPA y rechaza rutas inseguras, archivos enlazados o un identificador que no corresponda a esta app.
2. Selecciona un único iPhone USB y obtiene sus datos directamente del dispositivo.
3. Reutiliza el entorno y la identidad de XCross. Si falta el acceso, abre la autenticación interactiva habitual; la integración no captura ni guarda ese intercambio.
4. En iOS 27 o posterior abre el flujo Remote Pairing, muestra el PIN y comprueba que el teléfono emparejado coincide con el seleccionado por USB. En versiones anteriores exporta el emparejamiento Lockdown. Prepara la copia para importar en una carpeta temporal restringida al usuario.
5. Crea una copia de la IPA y añade metadatos del dispositivo. `ALTDeviceID` se conserva como metadato de preparación; el motor actual obtiene el UDID mediante su conexión autenticada.
6. Solicita explícitamente **aprovisionar, volver a firmar e instalar** mediante XCross. La IPA original permanece intacta.
7. Consulta el iPhone y verifica un identificador instalado y un número de build compatibles con la IPA.
8. Envía el emparejamiento a `Documents/XCrossBootstrap-pairing.plist` por USB y comprueba los bytes mediante una lectura de vuelta.
9. Borra los archivos temporales de la integración. La app importa el archivo al abrirse y lo elimina de la ubicación temporal solo cuando la importación termina correctamente. El registro remoto original que guarda `pymobiledevice3` permanece en su caché normal del usuario, como ocurre al usar esa herramienta directamente.

Si una herramienta devuelve un error o no se puede verificar el resultado, el comando falla. No sustituye una firma real por una fecha calculada ni declara completada una renovación por haber copiado un archivo.

### Varios dispositivos

```powershell
xcm mobile setup .\XCrossMobile.ipa --udid TU-UDID
```

El UDID se obtiene con `xcm device` o `pymobiledevice3 usbmux list`. No uses el UDID de otra persona. No subas archivos de emparejamiento al repositorio ni los adjuntes a incidencias.

### En tu iPhone con iOS 27: Remote Pairing guiado

El modo predeterminado `auto` lee la versión real del iPhone. En iOS 27 o posterior ejecuta el comando oficial de Remote Pairing y transfiere su resultado automáticamente. Es necesario completar estos pasos del sistema una vez:

1. Activa **Ajustes → Privacidad y seguridad → Modo de desarrollador** y reinicia si iOS lo pide.
2. Conecta el computador y el iPhone a la misma red Wi-Fi; conserva también el cable USB para verificar y transferir.
3. Cuando `setup` anuncie el emparejamiento, abre **Ajustes → Desarrollador → Macs enlazados / Paired Macs**. El dispositivo solo busca hosts mientras esa pantalla está abierta.
4. En **Otros dispositivos**, toca **XCross Mobile**, selecciona enlazar e introduce en el iPhone el PIN de seis dígitos que aparece en la terminal.
5. Espera a que el comando verifique el dispositivo, firme la IPA y termine la transferencia.

Si Windows muestra un permiso de red para Python/pymobiledevice3, permite la comunicación en tu red privada para que el iPhone pueda descubrirlo. No necesitas abrir puertos públicos ni alquilar un servidor.

Puedes pedir el modo remoto explícitamente y ampliar el tiempo para introducir el PIN:

```powershell
xcm mobile setup .\XCrossMobile.ipa --pairing-mode remote --pair-timeout 240
```

La integración lee únicamente la ruta exacta que devuelve `pymobiledevice3`; no adivina nombres ni busca claves de otros dispositivos. Verifica `peer_udid` contra el iPhone USB y adapta el campo `host_identifier` del archivo oficial al nombre `identifier` que usa Minimuxer, conservando las mismas claves e identidad.

Si repites el proceso y ya no aparece el PIN, elimina la entrada anterior de **XCross Mobile** en **Paired Macs** y vuelve a intentarlo. El comando oficial anuncia una identidad de host estable y iOS puede tratarla como un enlace existente. La integración falla si no puede completar y verificar el enlace; no cambia silenciosamente a Lockdown.

### Obtener y pasar el archivo manualmente

Si prefieres separar el emparejamiento de la instalación, el comando oficial comprobado es:

```powershell
pymobiledevice3 remote pair-host --name "XCross Mobile" --timeout 120
```

Completa los mismos pasos de **Paired Macs**. Al terminar, la herramienta muestra el dispositivo y una línea **Pairing record written to** con la ruta absoluta del archivo creado. Usa esa ruta exacta:

```powershell
$pairingFile = Read-Host 'Pega la ruta mostrada despues de Pairing record written to'
xcm mobile setup .\XCrossMobile.ipa --pairing-file "$pairingFile"
```

Si la app ya está instalada:

```powershell
xcm mobile repair --pairing-file "$pairingFile"
```

También puedes pasar un archivo Remote Pairing exportado por otra herramienta compatible:

```powershell
xcm mobile setup .\XCrossMobile.ipa --pairing-file C:\Privado\iphone-rp.plist
```

La integración reconoce el esquema Remote Pairing usado por el motor, lo valida y lo transfiere sin convertirlo en Lockdown. Las claves las genera la herramienta de emparejamiento, no la integración. La prueba de conexión dentro de la app confirma si funciona realmente. Cuando un archivo externo no incluye `peer_udid`, validar su esquema no acredita por sí solo a qué iPhone pertenece; selecciona el archivo del dispositivo correcto.

En versiones anteriores a iOS 27, `auto` utiliza Lockdown. Puedes elegirlo explícitamente con `--pairing-mode lockdown`, pero esa exportación **no garantiza** que el transporte local de tu versión de iOS lo admita.

## 4. Terminar en el iPhone

1. Abre XCross Mobile. Si iOS lo solicita, autoriza tu desarrollador en **Ajustes → General → VPN y gestión de dispositivos** y activa **Modo de desarrollador** cuando sea necesario.
2. Completa el asistente de conexión/VPN local de la app. La integración de Windows no puede aceptar permisos del sistema por ti.
3. Inicia sesión con tu cuenta Apple dentro de la app. La sesión de XCross en Windows no se exporta al iPhone; son sesiones separadas.
4. Comprueba la conexión y realiza una renovación manual antes de activar o dar por válida la renovación automática.
5. Importa la IPA que quieras gestionar desde el selector de archivos de la app. Espera a que termine su instalación y abre esa app para comprobar que funciona.
6. Prueba la renovación de XCross Mobile siguiendo sus indicaciones de cerrar o salir de la app durante su reinstalación.

Usa la misma cuenta Apple para reducir conflictos entre certificados y aprovisionamiento, sin asumir que las dos herramientas compartirán automáticamente la misma clave privada. Si Apple o el motor proponen revocar un certificado, revisa qué otras apps lo usan antes de continuar.

## Diagnóstico y reparación

```powershell
xcm mobile doctor --ipa .\XCrossMobile.ipa
xcm mobile repair
xcm mobile repair --pairing-file C:\Privado\iphone-rp.plist
```

`doctor` comprueba herramientas, selección USB, entorno de firma, disponibilidad de Remote Pairing cuando corresponde y estructura de la IPA. No autentica de nuevo, instala apps ni copia emparejamientos. No verifica tareas de segundo plano ni el acceso de la app al transporte VPN.

`repair` vuelve a enviar el emparejamiento a la instalación existente. Cierra la app antes de ejecutarlo y ábrela después. No desinstala ni borra sus datos. Si has instalado varias copias, añade `--bundle-id` con el identificador exacto que deseas reparar; no se selecciona una arbitrariamente.

La detección admite los prefijos de identidad que añaden XCross/xtool y el sufijo de equipo Apple de diez caracteres que puede añadir el motor del iPhone al volver a firmar. Las extensiones de widget y SideBackup no se confunden con la aplicación principal.

En modo Lockdown, el comando usa el emparejamiento del computador. Evita operaciones simultáneas de instalación en Windows y desde la app; si el transporte local rechaza esa identidad, en iOS 27 puedes ejecutar `xcm mobile repair --pairing-mode remote` para crear y enviar un enlace remoto mediante el flujo guiado anterior.

## Usar xtool como alternativa

```powershell
xcm mobile setup .\XCrossMobile.ipa --backend xtool
```

Utiliza el backend WSL existente de XCross CLI, que vuelve a aprovisionar y firmar la copia. Requiere xtool, una distribución WSL, su autenticación y el acceso USB configurados. XCross y xtool mantienen sesiones diferentes. Si falta el puente USB:

```powershell
xcm xtool install-tool
xcm xtool auth
xcm xtool connect-usb
xcm xtool devices
```

Si no había otro xtool instalado, la integración reutiliza el binario 1.24.0 que preparó `xcm deps`; no necesita descargarlo de nuevo. Si ya había un xtool en la ubicación del CLI o en `PATH`, conserva esa selección. El comando explícito `xcm xtool install-tool` mantiene el instalador original de la release estable y solo hace falta para preparar o actualizar ese backend por separado.

Para usar la misma distribución en la compilación y la instalación, puedes seleccionarla una vez para la terminal actual:

```powershell
$env:XCM_WSL_DISTRO = 'Ubuntu-24.04'
xcm deps
xcm build --configuration release
xcm mobile setup .\dist\XCrossMobile.ipa --backend xtool
```

Utiliza el nombre real que muestra `wsl --list --quiet`. La firma de una IPA ya compilada no requiere volver a ejecutar Swift ni importar otro SDK. El primer acceso Apple de xtool y la configuración USB siguen siendo necesarios: `setup` utiliza el asistente existente, y Windows puede pedir autorizar el relay mediante UAC. El diagnóstico del build no confirma que el iPhone sea visible por ese enlace.

Este backend de instalación utiliza la sesión Apple propia de xtool. Preparar la compilación local no inicia esa sesión ni configura el acceso USB. Para instalar una IPA sin el bootstrap de XCross Mobile también existe `xcm install .\MiApp.ipa --backend xtool`; para el gestor utiliza `xcm mobile setup` para transferir el emparejamiento y comprobar el resultado.

## Instalar otras IPA desde Windows

```powershell
xcm mobile install .\MiApp.ipa
```

Este comando firma e instala una copia por USB y consulta el resultado. Para que XCross Mobile gestione su renovación, importa también la IPA desde la propia app: una instalación de Windows no inserta registros en la base de datos del gestor móvil.

Si pasas la propia IPA de XCross Mobile a `install`, se usa automáticamente el flujo completo de `setup`. Para actualizar el gestor, vuelve a utilizar una IPA compilada con la misma identidad de proyecto y cuenta. Comprueba tus datos después de la actualización; no se promete conservación entre cambios de equipo o bundle ID.

## Qué prueba esta entrega y qué falta probar

Las pruebas del backend local cubren el rechazo de flags remotos, la selección de Swift Linux/xtool/SDK, la transmisión de rutas como datos, los errores de compilación, la detección de IPA obsoletas y la restauración de la salida anterior. Los procesos de compilación se simulan con fixtures; esos tests no producen una app ejecutable.

Las pruebas de instalación cubren la validación de archivos, la conservación de la IPA original, el rechazo de un emparejamiento de otro teléfono, la identidad/build instalado, el uso explícito de `--resign`, el rechazo de errores de proceso y la aplicación idempotente del parche con restauración ante fallo de copia.

También se instalaron las fuentes de `pymobiledevice3` de la [revisión 8c397617](https://github.com/doronz88/pymobiledevice3/tree/8c397617c7fe0b70ca84c162a52a1e2e62ae751c), que reportaron versión **11.66.1**, y se ejecutaron `version` y las ayudas de `lockdown save-pair-record`, `lockdown set`, `apps push`, `apps pull`, `usbmux list` y `remote pair-host`. Esas comprobaciones confirmaron los argumentos y opciones utilizados; no iniciaron una sesión de emparejamiento ni accedieron a un teléfono.

También se ejecutaron el AppImage oficial xtool 1.24.0 (`--version`, ayudas de build/SDK y `sdk status`) y las ayudas de Swiftly, tras verificar las descargas. Se analizaron los scripts con PowerShell y se probaron sus rutas de dispatch con backends simulados. No se descargó Xcode, no se ejecutó la compilación nativa y no se usaron cuentas Apple para esas comprobaciones.

La ejecución completa en Windows PowerShell 5.1, la firma real con Apple, la instalación USB, la compatibilidad del emparejamiento con iOS 27 y la autorrenovación necesitan tu equipo y dispositivo. No se han ejecutado desde el entorno Linux usado para preparar esta entrega.

```powershell
py -3 -m unittest discover -s .\cli\tests -v
```

Una prueba completa requiere: instalación inicial → importar IPA → instalarla → abrirla → renovar manualmente → autorrenovar el gestor → comprobar una nueva fecha de vencimiento real → probar un ciclo de segundo plano. iOS decide cuándo permite ejecución en segundo plano; configura también los avisos y utiliza Renovar ahora si queda poco tiempo.

Si `xcm update-cli` descarga de nuevo la versión pública original, puede reemplazar la integración. Reaplica este instalador únicamente si los hashes siguen siendo compatibles. Para otra revisión del CLI, hace falta adaptar y comprobar el parche.
