# Probar XCross Mobile 0.2.0

Esta versión tiene un target SwiftPM propio en `Mobile/Sources`. Se prepara y compila localmente con xtool en Linux/WSL. La prueba completa requiere el SDK de Apple, una cuenta Apple y un iPhone físico; las pruebas del código en Linux no sustituyen ese recorrido.

## 1. Compilar en tu PC

Sigue [BUILD.md](BUILD.md) y [WINDOWS.md](WINDOWS.md). Después de aplicar la integración del CLI desde la carpeta nueva:

```powershell
xcm deps --xcode-xip C:/Descargas/Xcode.xip
xcm mobile build-doctor
xcm build --configuration release
```

Usa la ruta real del `.xip` obtenido de Apple. Si ya importaste un SDK compatible, puedes ejecutar `xcm deps` sin esa opción. WSL puede necesitar una primera apertura para crear tu usuario. El proceso descarga dependencias públicas; no sube tu proyecto ni necesita un repositorio en GitHub.

Un build correcto debe dejar `dist/XCrossMobile.ipa`, `SHA256SUMS` y el manifiesto local del build. Comprueba que el proceso terminó con éxito. Una IPA anterior se conserva cuando falla un intento posterior: su mera existencia no demuestra que el último intento funcionara.

## 2. Instalar y abrir

Conecta el iPhone desbloqueado por USB:

```powershell
xcm mobile doctor --ipa ./dist/XCrossMobile.ipa
xcm mobile setup ./dist/XCrossMobile.ipa
```

El build crea la IPA; `setup` la aprovisiona y firma para tu cuenta, la instala y transfiere el emparejamiento. Son pasos distintos. Si utilizas el backend xtool para instalar, configura antes su autenticación y su acceso al USB según la guía de Windows.

En el iPhone:

1. Acepta la confianza del desarrollador y activa Modo de desarrollador si iOS lo pide.
2. Activa LocalDevVPN, Wi-Fi y el permiso de red local de XCross Mobile.
3. Abre XCross Mobile. Deben aparecer **Inicio, Apps, Actividad y Ajustes**.
4. En Ajustes, inicia sesión con la misma cuenta/equipo que usaste desde el PC. Completa el código 2FA de Apple.
5. Comprueba que Emparejamiento indica **Guardado** y pulsa **Comprobar conexión**.
6. En Apps, comprueba la caducidad real del gestor. No hay apps ni fechas de ejemplo.

Si no conecta, revisa VPN, Wi-Fi y emparejamiento. En iOS 27 sigue Remote Pairing en [WINDOWS.md](WINDOWS.md). Un diagnóstico USB correcto no demuestra por sí solo que el transporte local del iPhone funcione.

## 3. Renovar el gestor

Anota la caducidad y pulsa **Renovar** en la ficha de XCross Mobile.

Primero se intenta obtener e instalar perfiles nuevos compatibles con el certificado que ya firma la app. Este camino puede funcionar aunque la clave privada siga en el PC. Si el certificado dejó de servir, se intenta una firma completa y reinstalación. El motor puede reutilizar una clave del llavero o un `.p12` que importes desde Ajustes; también puede solicitar otro certificado si Apple lo permite. Nunca revoca certificados automáticamente.

Si aparece **Ve a la pantalla de Inicio**, sal de XCross Mobile sin forzar su cierre. iOS debe poder reemplazar la app mientras está en segundo plano. Espera a que su icono quede disponible y ábrela otra vez.

Verifica que:

- La app conserva cuenta, configuración y lista de aplicaciones.
- No aparece otra copia del gestor con una identidad distinta.
- Actividad confirma la instalación y vigencia leyendo los perfiles del dispositivo.
- La caducidad avanza. Se comprueban bundle ID, equipo, UUID del perfil, dispositivo y certificado esperado.

Una renovación justo después de instalar puede recibir el mismo vencimiento. Eso no cuenta como ampliación: repite más tarde sin cambiar el reloj. Tras renovar sólo perfiles, el perfil embebido en el binario sigue antiguo; el estado confirmado se conserva y se comprueba contra los perfiles instalados.

## 4. Importar otra IPA

1. Pulsa **Instalar una IPA** y selecciona una app propia pequeña o compatible con firma de desarrollo.
2. Espera a que termine firma, instalación y comprobación. Se rechazan las IPA cifradas con DRM.
3. Abre esa aplicación desde Inicio y guarda un dato sencillo.
4. Vuelve a XCross Mobile y pulsa Renovar en su ficha.
5. Abre de nuevo la app y comprueba el dato guardado y la caducidad.

XCross conserva una copia privada de la IPA original. La renovación no desinstala la app. Usa el mismo equipo y la misma identidad; cambiar de equipo puede impedir mantener los contenedores. Las extensiones requieren sus propios perfiles y también deben verificarse.

## 5. Recuperación de errores

| Prueba | Resultado esperado |
|---|---|
| VPN desconectada | La conexión falla; no aparece una renovación verificada. |
| Sin Internet | No se inventa una caducidad nueva. |
| Sesión Apple caducada | Se pide iniciar sesión de nuevo; el segundo plano no inventa un código 2FA. |
| Interrupción tras empezar a instalar | El intento persiste como pendiente. Un perfil existente por sí solo no acredita una instalación secundaria. |
| Interrupción de reinstalación propia | Al abrir se comparan certificado y UUID de los perfiles del binario en ejecución. |
| Cambio de emparejamiento | Se valida y guarda; no se reconfigura el transporte durante una operación activa. |
| Intentar automáticamente desactivado | No se renueva al activar la app ni en segundo plano; Renovar sigue disponible. |
| Varias apps por renovar | Se procesan una a una y el gestor queda al final. |
| Perfil sin fecha posterior | No se registra como ampliación verificada. |
| Reinicio tras renovar perfiles | La fecha confirmada no retrocede a la del perfil embebido. |

Si una llamada nativa tarda demasiado, se cancelan los pasos siguientes y se conserva el bloqueo hasta que termine la llamada. No se permite otra instalación simultánea. La tarea de segundo plano se completa en su plazo aunque el transporte tarde más en devolver el control.

## 6. Automatización y varios días

En Ajustes activa **Intentar automáticamente** y **Activar avisos de caducidad**. Se considera pendiente renovar cuando faltan 48 horas o han pasado cinco días desde la comprobación anterior. Los reintentos esperan 15 minutos, una hora, cuatro horas y hasta doce horas, ajustados cerca del vencimiento.

iOS decide cuándo concede ejecución en segundo plano. Las fechas de reintento indican cuándo puede intentarse de nuevo, sin garantizar que el sistema abra la app a esa hora. Los avisos se programan a 24 y 2 horas antes de la caducidad efectiva del perfil y certificado.

Como alternativa manual asistida en Atajos, crea **Cargador → Se conecte → Abrir URL** con:

```text
xcross://refresh
```

Esta URL abre la app y solicita renovación explícita, incluso antes del umbral automático. Este target no incluye una acción App Intent propia. Mantén el iPhone desbloqueado y la VPN activa; comprueba la automatización en tu versión de iOS.

Durante varios días, anota las oportunidades de segundo plano, Actividad y las caducidades. Si el gestor caduca y iOS impide abrirlo, recupéralo desde el PC con la misma cuenta e identidad; evita desinstalarlo antes si quieres conservar sus datos.

## Información para diagnosticar un fallo

Indica versión/build, versión de iOS, comando o fase exacta y el error visible. No adjuntes contraseñas, claves, sesiones, certificados `.p12` ni emparejamientos. El historial nuevo conserva mensajes de estado sin respuestas privadas de Apple. Revisa los logs de dependencias antes de compartirlos.
