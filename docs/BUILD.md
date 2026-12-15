# Compilación local con xtool

**XCross Mobile 0.2.0 se prepara y compila en tu PC con SwiftPM, xtool y el SDK de iOS importado en WSL.** No requiere un repositorio remoto, GitHub CLI ni una cuenta de GitHub. Las descargas de dependencias públicas no suben tus fuentes.

Esta ruta compila la aplicación nueva de `Mobile/Sources`: SwiftUI, almacenamiento JSON, autenticación y firma con SideSign, y transporte con Minimuxer. El proyecto heredado `AltStore.xcodeproj` permanece separado; no se envía a xtool ni se presenta como un paquete SwiftPM convertido automáticamente.

## Herramientas y SDK

| Componente | Configuración de esta entrega |
|---|---|
| Host | Linux; en Windows, una distribución Ubuntu inicializada en WSL. |
| Compilador | Swift Linux **6.4.3**, seleccionado por `.swift-version`; el helper exige como mínimo Swift 6.4. |
| Empaquetador | **xtool 1.24.0**, release estable fijada. |
| SDK | Importado localmente desde tu copia de **Xcode 27.1.xip**, obtenida en Apple. |
| Aplicación | Producto automático SwiftPM `XCrossMobile`, target `Mobile/Sources`. |
| Plataforma | iPhone/iPad con **iOS 17 o posterior**, arm64. |
| Identidad antes de firmar | `com.xcross.mobile`; ejecutable `XCrossMobile`. |
| Recursos | Plist y PNG normales; no requieren actool, ibtool ni generación de modelos o Intents. |

Descarga el archivo de Xcode desde [Apple Developer Downloads](https://developer.apple.com/download/all/?q=Xcode) con tu cuenta y sigue las condiciones del portal. El helper importa el SDK desde el archivo que tú indicas; no incluye ni redistribuye Xcode. Reserva espacio para el XIP, su extracción, el SDK, Swift y las dependencias: son descargas de varios GB.

La elección de xtool 1.24.0 y Swift 6.4 es relevante para los binarios nativos: el backend SwiftBuild incorporado en xtool 1.20 mejoró el tratamiento de XCFrameworks. Las [notas oficiales de xtool](https://github.com/xtool-org/xtool/releases/tag/1.20.0) y su [guía de Linux/Windows](https://github.com/xtool-org/xtool/blob/1.24.0/Documentation/xtool.docc/Installation-Linux.md) explican esos requisitos. No se necesita la beta 2.0 para este proyecto.

## Preparación desde Windows

Si WSL no está preparado, sigue la [instalación de Microsoft](https://learn.microsoft.com/windows/wsl/install), abre Ubuntu y completa la creación del usuario. Después abre PowerShell en la raíz extraída de esta entrega:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\integration\install-xcm-mobile.ps1
xcm deps --xcode-xip "$env:USERPROFILE\Downloads\Xcode_27.1.xip"
xcm mobile build-doctor
xcm build --configuration release
```

Reemplaza la ruta del XIP si lo guardaste en otra carpeta. Si ya dispones de las herramientas y de un SDK compatible, `xcm deps` reutiliza esa instalación. Si solo falta el SDK, el helper muestra el paso pendiente y no da por terminada la preparación.

El instalador de la integración admite XCross CLI v1.5.4 en su revisión compatible y las integraciones 0.1.0/0.1.1 reconocidas. Vuelve a aplicarlo desde 0.2.0 para sustituir el backend remoto anterior. `xcm deps` prepara herramientas de compilación local; el entorno de firma de IPA sigue teniendo su preparación independiente, mediante `xcm init ipa` cuando sea necesario.

`build-doctor` revisa las herramientas de WSL, la versión de xtool, el SDK y los archivos del proyecto. No inicia un build. `build` compila y publica la salida local únicamente si las comprobaciones posteriores son correctas.

Más opciones:

```powershell
xcm build --configuration debug
xcm build --distro Ubuntu-24.04 --configuration release
xcm build --output-dir .\mi-build
```

El nombre de distribución debe coincidir con `wsl --list --quiet`. La guía [WINDOWS.md](WINDOWS.md) describe la instalación de paquetes, Swiftly, los permisos locales y el manejo de rutas Windows/WSL. `--repo`, `--ref`, `--resume` y `--allow-private` pertenecían al backend remoto y no se utilizan en esta versión.

## Ejecutar directamente en Linux o WSL

Desde la raíz del proyecto, con Python 3.10 o posterior y rutas Linux:

```bash
python3 cli/mobile_build.py deps --install --xcode-xip "$HOME/Downloads/Xcode_27.1.xip"
python3 cli/mobile_build.py doctor
python3 cli/mobile_build.py build --configuration release
```

Para inspeccionar manualmente el mismo flujo, una vez preparadas las herramientas y el SDK:

```bash
python3 scripts/xcross/prepare-local-build.py --project .
xtool dev build --configuration release --ipa
python3 scripts/xcross/prepare-local-build.py --project . --verify
```

La orden directa de xtool deja `xtool/XCrossMobile.ipa`. El helper `mobile_build.py` añade las comprobaciones del artefacto, el checksum, el manifest y la publicación en `dist/`. No uses `xtool setup` como sustituto del paso de SDK para compilar: ese asistente también incorpora autenticación. La importación que usa esta entrega es `xtool sdk install` con tu archivo local.

## Dependencias fijadas y ajuste para Linux

`Dependencies/SideSign` y `Dependencies/minimuxer` contienen las fuentes incluidas del motor. La procedencia original, sus huellas y las revisiones de SwiftPM se conservan en `upstream.lock.json` y en el lock original del proyecto Xcode.

La aplicación local utiliza ocho paquetes remotos transitivos: AnisetteKit, CodeSignKit, GSACryptoKit, libdeflate, RemotePairingKit, swift-asn1, swift-crypto y ZIPFoundation. Los paquetes de interfaz que solo utilizaba el proyecto heredado no se enlazan con la app nueva.

Antes de compilar, `prepare-local-build.py`:

1. Lee las revisiones originales fijadas y prepara mirrors Git **locales** que contienen únicamente esas revisiones y sus referencias necesarias. Los mirrors conservan la escritura original de los nombres de repositorio para que las dependencias de SideSign se resuelvan correctamente.
2. Configura SwiftPM para resolver esas copias, conservando las fuentes originales incluidas en `Dependencies/`.
3. Crea una copia editable del AnisetteKit fijado mediante `swift package edit` y aplica un ajuste comprobado por SHA-256 a su `Package.swift`.
4. Resuelve el grafo real y comprueba los commits utilizados, las rutas de los paquetes y los cambios de la copia editable.
5. Registra el resultado en `.xcross-local/preparation.json`. Después del build se repiten las comprobaciones antes de aceptar la IPA.

El ajuste de AnisetteKit es necesario porque un manifiesto SwiftPM se ejecuta en el **host**. Su condición original `canImport(Darwin)` es falsa en Linux y selecciona `-lunicorn`, aunque la app se esté compilando para iOS. La copia editada selecciona el **XCFramework de Unicorn para iOS**. Se conserva el commit de origen y se verifica que el único cambio permitido sea ese manifiesto. Las fuentes de autenticación no se sustituyen por una implementación de prueba.

SwiftPM descarga los XCFrameworks publicados y verifica sus checksums declarados. Esta ruta utiliza EMProxy, IDevice, libimobiledevice, OpenSSL y Unicorn. La selección y el enlazado definitivos de sus slices se realizan con el SDK de iOS y SwiftBuild.

`Package.resolved` se mantiene con URLs portables y las revisiones usadas por la app local. Las copias, mirrors y configuración generados se guardan en `.xcross-local/`, `.build/`, `.swiftpm/` y `Packages/`, que quedan fuera del código que se distribuye. Si modificas a mano una dependencia preparada, el verificador se detiene para evitar aceptar esa modificación como si fuera el pin auditado.

## Resultado y firma posterior

Un build correcto mediante `xcm build` produce:

- `dist/XCrossMobile.ipa`.
- `dist/SHA256SUMS`, con la huella SHA-256 de esa IPA.
- `dist/build-manifest.json`, con backend local, herramientas, configuración, versión y huellas.
- Los avisos y licencia del proyecto.

La app tiene un plist estático sin Storyboard ni SceneDelegate heredado. Declara acceso local de red, el servicio Bonjour de emparejamiento, acceso a Documents para el bootstrap USB, el esquema `xcross` y las tareas `com.xcross.mobile.refresh` y `com.xcross.mobile.pairing`. En iOS 26 o posterior, el emparejamiento usa una tarea continua iniciada por el botón para seguir activo al pasar a Ajustes. El código de seis dígitos lo genera el protocolo cuando iOS inicia la conexión; la tarea mantiene el servidor vivo para que ese evento pueda llegar. Su entitlement base es `get-task-allow`; esta app no tiene widget ni necesita un grupo compartido propio.

xtool aplica los entitlements de `Mobile/Resources/XCrossMobile.entitlements` al empaquetar. El comando de build no usa `--sign`: esa salida todavía requiere tu firma personal de Apple. Para instalarla desde Windows:

```powershell
xcm mobile setup .\dist\XCrossMobile.ipa
```

El helper valida ZIP, identidad, ejecutable, plataforma y cabecera Mach-O arm64 antes de publicar la salida. Una firma válida y una instalación correcta requieren las pruebas posteriores con la cuenta y el dispositivo; el checksum no acredita por sí solo esos resultados.

## Diagnóstico y límites de validación

Los logs quedan en `.xcross-build/logs/`. Si el build falla, conserva el error completo y corrige la causa antes de repetir. La salida anterior de `dist/` se conserva, pero no se presenta como una nueva compilación correcta.

| Situación | Siguiente paso |
|---|---|
| El CLI todavía pide GitHub o rechaza el proyecto Xcode | Aplica la integración 0.2.0 desde esta carpeta y comprueba que contiene `xcross-project.json`, `Package.swift` y `xtool.yml`. |
| Swift de Windows o Swift Linux anterior a 6.4 | Ejecuta `xcm deps`; el build necesita la toolchain Linux seleccionada dentro de WSL. |
| SDK ausente o incompatible | Importa tu Xcode 27.1.xip con `xcm deps --xcode-xip RUTA`. |
| Error de resolución o de checksum | Revisa la conexión y el error original; no borres las comprobaciones de integridad ni cambies una revisión en silencio. |
| Cambios en AnisetteKit u otra dependencia preparada | Revisa o conserva esos cambios aparte antes de regenerar la caché. El parche permitido afecta únicamente al manifiesto indicado. |
| Error Swift, C o de enlazado | El proyecto completo todavía necesita validación con el SDK del usuario. El log permite identificar el símbolo o paquete concreto que requiere corrección. |

En el entorno de preparación se pudo ejecutar Swift Linux real y comprobar manifiestos y lógica que no depende de frameworks de iOS. **No hay una compilación completa ni una IPA nativa validada en este entorno porque no se dispone del SDK Apple importado.** Las comprobaciones disponibles y las pruebas pendientes se detallan en [VALIDATION.md](VALIDATION.md) y [TESTING.md](TESTING.md).
