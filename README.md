# XCross Mobile

**Compila la app en tu PC con xtool y WSL; después firma, instala y renueva IPA desde el iPhone.**

La versión de desarrollo **0.2.0** contiene una app nueva de SwiftUI, organizada como paquete SwiftPM, con almacenamiento JSON y los motores reales **SideSign** y **Minimuxer**. El producto local es `XCrossMobile`, con identidad base `com.xcross.mobile`, para iOS **17 o posterior**.

**La compilación es local.** No requiere subir el proyecto, crear un repositorio, instalar GitHub CLI ni utilizar GitHub Actions. Se descargan herramientas y dependencias públicas; tus fuentes se compilan en tu PC.

> **Estado de esta entrega:** código implementado y comprobaciones de scripts, manifiestos y lógica Swift ejecutadas. No se ha completado la compilación y el enlazado para iOS en este entorno, que no tiene un SDK Apple importado. Tampoco se ha firmado ni probado la app en un iPhone. El ZIP contiene código fuente; la IPA se genera en tu equipo si el build completo termina correctamente. El alcance preciso está en [VALIDATION.md](docs/VALIDATION.md).

## Empezar desde Windows

Necesitas XCross CLI **v1.5.4**, una distribución Ubuntu inicializada en WSL y el archivo **Xcode 27.1.xip** descargado personalmente desde [Apple](https://developer.apple.com/download/all/?q=Xcode). xtool importa de ese archivo el SDK de iOS y lo utiliza dentro de WSL. Compilar no requiere iniciar sesión con Apple en xtool; tu cuenta se utiliza después para la firma personal.

### 1. Actualizar la integración

Extrae esta versión y abre PowerShell en la carpeta que contiene `Package.swift`, `xtool.yml` y `xcross-project.json`:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\integration\install-xcm-mobile.ps1
```

Repite este paso si ya utilizabas la integración 0.1.0 o 0.1.1. El instalador reconoce esas versiones, guarda una copia antes de actualizar y rechaza modificaciones locales incompatibles. Si XCross está instalado en otra carpeta, puedes indicarla con `-XcmDirectory`.

### 2. Preparar las herramientas y compilar

Con WSL inicializado y el XIP descargado:

```powershell
xcm deps --xcode-xip "$env:USERPROFILE\Downloads\Xcode_27.1.xip"
xcm mobile build-doctor
xcm build --configuration release
```

Usa la ruta real de tu XIP. `xcm deps` prepara Swift Linux **6.4.3**, xtool **1.24.0** y las herramientas necesarias. Si el SDK compatible ya está instalado, puedes usar `xcm deps` sin repetir `--xcode-xip`. La primera preparación descarga varios componentes grandes y puede pedir la contraseña local de Ubuntu para instalar paquetes.

Cuando la compilación termina correctamente, el helper verifica el resultado y lo guarda en:

- `dist/XCrossMobile.ipa`.
- `dist/SHA256SUMS`.
- `dist/build-manifest.json`.

Las instrucciones para instalar WSL, elegir otra distribución, leer errores o ejecutar directamente desde Linux están en [WINDOWS.md](docs/WINDOWS.md) y [BUILD.md](docs/BUILD.md).

### 3. Firmar e instalar por USB

Prepara el entorno de firma de XCross, conecta el iPhone, desbloquéalo y acepta **Confiar**. Ejecuta:

```powershell
xcm mobile setup .\dist\XCrossMobile.ipa
```

El asistente usa la autenticación de XCross, solicita una nueva firma, instala una copia preparada de la IPA y transfiere el emparejamiento por USB. La IPA original se conserva. En iOS 27 utiliza el flujo de Remote Pairing descrito en [WINDOWS.md](docs/WINDOWS.md).

### 4. Completar la prueba en el iPhone

1. Instala **LocalDevVPN** desde el enlace de la [documentación de SideStore](https://docs.sidestore.io/docs/installation/prerequisites.html) y activa su conexión. Usa Wi-Fi para la primera prueba.
2. Si iOS lo solicita, autoriza el desarrollador y activa el Modo de desarrollador.
3. Abre XCross Mobile y entra en **Ajustes**. Inicia sesión con la misma cuenta Apple y selecciona el mismo equipo usados en Windows. Las sesiones del PC y del iPhone son independientes.
4. Comprueba la conexión local y pulsa **Renovar apps**. Si se reinstala XCross Mobile, sigue la indicación de ir a Inicio y vuelve a abrirla después.
5. Usa **Instalar una IPA** para añadir otra app. Comprueba que se instala y abre.
6. Revisa **Actividad**: un intento permanece pendiente hasta que se comprueban los perfiles instalados. El plan completo está en [TESTING.md](docs/TESTING.md).

## Qué contiene la app local

| Componente | Comportamiento implementado |
|---|---|
| Inicio y Apps | Estado de cuenta, emparejamiento, conexión, apps gestionadas y caducidad registrada. |
| Cuenta Apple | Autenticación y selección de equipo mediante SideSign; sesión y material de firma protegidos con Keychain. |
| Instalación | Importación de IPA, aprovisionamiento, firma y transferencia mediante el motor del dispositivo. |
| Renovación | Una app cada vez; la propia XCross Mobile se procesa al final. |
| Política automática | Revisión con 48 horas de margen o después de cinco días, cuando la app puede ejecutarse. |
| Recuperación | Estado persistido de intentos, esperas de reintento y verificación después de una interrupción. |
| Verificación | Lectura de perfiles instalados; para la propia app también se comprueba el firmante real del ejecutable. |
| Avisos | Recordatorios locales sobre el vencimiento conocido, si autorizas notificaciones. |
| Segundo plano | Registro de una tarea de actualización; iOS decide cuándo concede tiempo para ejecutarla. |
| Atajos | La URL `xcross://refresh` abre la app e inicia una renovación manual. |

Los Storyboards, Core Data, widgets y App Intents de la aplicación heredada no forman parte del nuevo target local. Se conservan fuentes y avisos de la base anterior por trazabilidad; el manifiesto local compila `Mobile/Sources` y las bibliotecas indicadas en él.

## Automatización en el teléfono

Activa la renovación automática en **Ajustes** y mantén LocalDevVPN disponible. La app revisa las firmas al abrirse y cuando iOS le concede ejecución en segundo plano.

Puedes añadir una oportunidad de ejecución con Atajos:

1. Abre **Atajos → Automatización → Cargador → Se conecte**.
2. Añade una acción **URL** con `xcross://refresh` y una acción **Abrir URLs**.
3. Elige ejecución inmediata si tu versión de iOS ofrece esa opción.

Esta automatización abre XCross Mobile. Puede requerir que el teléfono esté desbloqueado y no garantiza una renovación si iOS no permite ejecutarla, falla la conexión o Apple solicita autenticación.

**Las firmas gratuitas siguen caducando.** Si XCross Mobile vence y deja de abrir, vuelve a firmar e instalar su IPA desde Windows con la misma cuenta e identidad. Conserva la instalación existente si quieres mantener sus datos. Consulta la guía antes de cambiar de cuenta, equipo o bundle ID.

## Comandos principales

```powershell
xcm mobile build-doctor
xcm build --configuration release
xcm build --configuration debug
xcm mobile setup .\dist\XCrossMobile.ipa
xcm mobile doctor --ipa .\dist\XCrossMobile.ipa
xcm mobile repair
xcm mobile install .\MiApp.ipa
```

Importa en XCross Mobile las IPA que quieras gestionar desde el teléfono. Una instalación USB independiente no se incorpora automáticamente a su lista local.

## Documentación y atribución

- [Preparación y compilación local](docs/BUILD.md)
- [Windows, instalación, diagnóstico y reparación](docs/WINDOWS.md)
- [Plan de pruebas](docs/TESTING.md)
- [Validación realizada y límites](docs/VALIDATION.md)
- [Avisos y procedencia](NOTICE.md)
- [Licencia AGPL-3.0](LICENSE)

XCross Mobile es un derivado independiente basado en trabajo de **SideStore/AltStore**, **SideSign**, **Minimuxer** y sus dependencias. No es una distribución oficial de esos proyectos. Se conservan sus avisos y el código correspondiente. Las revisiones de origen están en `upstream.lock.json`; el README original está en `docs/UPSTREAM_README.md`.
