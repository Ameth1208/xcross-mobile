# Validación de XCross Mobile 0.2.0

Fecha: **28 de noviembre de 2026**.

## Alcance real

La versión 0.2.0 reemplaza el build remoto predeterminado por un target SwiftPM propio que se prepara localmente para xtool 1.24.0 en Linux/WSL. La app nueva usa SwiftUI, persistencia JSON, SideSign y Minimuxer. No compila el árbol anterior de Storyboards, Core Data, widgets, App Intents ni SideBackup.

El código del build local y de la app está implementado. **No se ha compilado ni enlazado una IPA iOS completa en este entorno: aquí no hay un SDK de Apple importado desde Xcode. Tampoco se ha realizado una autenticación Apple, instalación USB o renovación en un iPhone físico.** La entrega es código fuente para ejecutar el primer build y la prueba real en tu PC y dispositivo.

No se ha subido el proyecto a GitHub ni iniciado una ejecución de GitHub Actions. Las descargas públicas de herramientas y dependencias no requieren publicar el proyecto.

## Comprobaciones

Se utiliza el compilador oficial Swift 6.4.3 para Linux, descargado y verificado con su firma PGP. La sintaxis Swift se analiza con `swiftc -frontend -parse`; comprobar tipos dependientes de UIKit/SwiftUI y enlazar iOS requiere el SDK y sigue pendiente.

`tests/mobile-core/run.sh` compila y ejecuta código real de esta versión:

- **17 comprobaciones de persistencia y evidencias:** caducidad de extensiones, recuperación tras reinicio, instalaciones sin confirmar, opt-out, límite de historial, retención de IPA, rechazo de rutas/enlaces, rollback de escritura y preservación de esquemas desconocidos.
- **25 comprobaciones de política y lectura de perfiles:** umbrales, reintentos, vencimiento, intentos sin resolver, XML del gateway Lockdown, directorios de idevice y rechazo de salidas fuera del directorio permitido.

Las demás pruebas automatizadas cubren build/CLI: backend local, argumentos WSL/Swift/xtool, SDK explícito, artefactos, publicación atómica, migración desde 0.1.0/0.1.1 e instalación/transferencia con procesos controlados. Esos tests no demuestran que Apple acepte una firma ni que se haya instalado una app en iOS.

| Comprobación ejecutada | Resultado |
|---|---|
| Python: CLI, integración y build local | 56 pruebas correctas. |
| Python: empaquetado y preparador de dependencias | 24 pruebas correctas. |
| Swift: persistencia, política y lectura de perfiles | 42 comprobaciones correctas, compiladas y ejecutadas con Swift 6.4.3. |
| Enrutamiento PowerShell | 78 aserciones correctas, con llamadas externas controladas. |
| Sintaxis de PowerShell | Cinco scripts de integración analizados sin errores. |
| Manifiesto y grafo SwiftPM | Resolución real de los paquetes fijados completada en Linux. |
| Fuentes y recursos | Validador local correcto; sintaxis de las fuentes nuevas revisada con el compilador Swift. |

Las migraciones del CLI original y de los ZIP entregados 0.1.0/0.1.1 convergen en los mismos ocho archivos de integración. Una segunda aplicación no introduce cambios y se rechazan helpers modificados cuyo contenido no se reconoce.

Las ayudas del ejecutable real xtool 1.24.0 confirman `dev build --ipa`, la firma como opción separada y la instalación del SDK. Se comprueba el manifiesto con `swift package dump-package` y las dependencias fijadas. El preparador ajusta la selección de Unicorn en una copia local del pin de AnisetteKit y comprueba su procedencia; no sustituye el motor por una simulación.

Los scripts PowerShell se analizan con el programa oficial. El enrutamiento se prueba en PowerShell sobre Linux sustituyendo llamadas externas; falta el recorrido real en Windows/WSL con el USB y la cuenta del usuario.

## Qué falta verificar

1. Preparar WSL, importar el `.xip` real de Apple y compilar/enlazar el target completo con `xcm build`.
2. Instalar la IPA resultante con una cuenta Apple gratuita y un iPhone físico.
3. Confirmar emparejamiento y conexión local en la versión exacta de iOS.
4. Autenticar con Apple, completar 2FA, obtener perfiles y firmar otra app.
5. Verificar renovación sólo de perfiles con el certificado del PC.
6. Verificar reinstalación propia conservando bundle ID, llavero y datos.
7. Probar una IPA con extensiones y sus entitlements/grupos.
8. Observar avisos y oportunidades de segundo plano durante varios días.

[TESTING.md](TESTING.md) describe los resultados esperados. Recibir un perfil de Apple no basta para registrar éxito: se leen los perfiles del teléfono y se comprueban identidad, UUID, dispositivo, certificado y vigencia. Tras una interrupción, una app secundaria sin confirmación del gateway permanece pendiente.

## Repetir las comprobaciones

Desde la raíz:

```bash
python3 scripts/xcross/validate-source.py
python3 -m unittest discover -s cli/tests -v
python3 -m unittest discover -s scripts/xcross/tests -v
bash tests/mobile-core/run.sh
```

Si Swift no está en `PATH`, pasa `SWIFTC=/ruta/a/swiftc` al último comando. Analizar sintaxis no necesita el SDK; el build iOS completo sí. Ejecuta `xcm mobile build-doctor` y después `xcm build --configuration release`. Consulta [BUILD.md](BUILD.md).
