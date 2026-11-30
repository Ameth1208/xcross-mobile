# Ajustes locales de Windows y WSL

Esta copia usa Swift Linux 6.4.3, xtool 1.24.0 y el SDK iPhoneOS 27.0 importado en Ubuntu-24.04. Los cambios de la aplicación son locales; esta carpeta descargada no tiene un remoto Git configurado.

## Fuentes y dependencias

- `XCrossDeviceTransport.swift` importa `MinimuxerCommon`, que declara `PairingFileParser`.
- Los métodos internos del motor que devuelven tipos privados tienen acceso `private` explícito.
- Los gateways de Minimuxer usan productos dinámicos para separar las APIs C de Rust y libimobiledevice. Common y la API del gateway también se declaran como productos dinámicos para que xtool los empaquete.
- `upstream.lock.json` conserva las revisiones originales y registra las huellas y los motivos de los cambios en los manifiestos locales.
- Los verificadores excluyen `.build` del hash de fuentes y ordenan las rutas de forma consistente entre Windows y Linux.

Los originales están en `.xcross-local/source-backup-acfffdf5d5fe41ecbdc4cb705ae72b13/`.

## SDK y cachés

El SDK de xtool representa algunos objetos relocatables como archivos de tipo archive. El puente local de enlace fuerza su inclusión para conservar las exportaciones de los productos dinámicos. También desactiva la generación de stubs TAPI, herramienta que no está incluida en este SDK Linux.

Para volver a aplicar estos ajustes tras reinstalar el SDK, desde WSL:

```bash
python3 scripts/xcross/prepare-sdk-compatibility.py
```

El script conserva los archivos originales como `*.xcross-backup`. Si existe una planificación anterior de SwiftBuild, debe regenerarse después de cambiar el SDK. Los ajustes se han aplicado al SDK instalado, sin redistribuir archivos de Apple.

En este equipo, `.build` y `Packages` apuntan a almacenamiento Linux bajo `~/.local/share/xcross-cli/workspaces/` para evitar colisiones de nombres y problemas de archivos temporales sobre NTFS. Se conservaron las carpetas anteriores dentro de `.xcross-local/`.

El SDK incluye `OpenSSL.framework`, mientras RemotePairingKit usa includes `openssl/...`. La caché de productos de esta copia tiene un enlace `openssl.framework` hacia `OpenSSL.framework`; si se elimina toda la caché, debe recrearse antes de compilar RemotePairingKit.

## Comandos

Usa XCross CLI 1.6.0 actualizado, que conserva el lock y los mirrors en el builder temporal de xtool y proporciona la configuración de zlib del SDK para evitar bibliotecas de Linux:

```powershell
xcm update-cli
cd "$env:USERPROFILE\Downloads\xcross-mobile"
xcm build --configuration release
xcm install .\xtool\XCrossMobile.ipa --backend xtool
```

La salida directa del build está en `xtool/XCrossMobile.ipa`. La firma ad hoc del empaquetado no sustituye al aprovisionamiento personal de Apple. La instalación con xtool realiza ese paso usando su sesión local.
