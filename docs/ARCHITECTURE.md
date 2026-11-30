# Arquitectura de XCross Mobile

## Base de implementación

XCross Mobile es un derivado del código fijado de SideStore. Se conservan los flujos reales de Apple Auth, SideSign, CodeSignKit, Minimuxer, certificados, perfiles, caché de aplicaciones, actualización e instalación. No se introducen adaptadores vacíos ni endpoints de firma ficticios.

La nueva capa vive en `SideStore/XCross/`:

- `UI`: panel SwiftUI, modelo con datos de Core Data, actividad, avisos y textos principales.
- `Bootstrap`: consume el emparejamiento enviado por USB, valida su contenido y protege su almacenamiento.
- `Refresh`: política, coordinador, diario persistente, verificación de perfiles, barrera de inicialización del transporte y acción de Atajos.

`Shared/XCrossSigningIdentity.swift` contiene las reglas comunes de identidad. La integración de Windows está en `cli/` e `integration/`, y el empaquetado en `scripts/xcross/`.

## Instalación inicial y primera renovación

El instalador modifica una copia de la IPA, solicita firma explícita al motor existente de XCross o xtool, comprueba la instalación y envía el emparejamiento por USB. Las credenciales Apple siguen administradas por cada herramienta; no se exportan a una cuenta central.

La identidad base del proyecto es `com.xcross.mobile`. XCross y xtool pueden añadir prefijos de equipo al instalar. La app reconoce los identificadores y grupos realmente firmados, y conserva el grupo compartido que contiene su base de datos durante la autorrenovación. Si la cuenta autenticada no coincide con el equipo del perfil que ejecuta el gestor, se rechaza la transición en lugar de registrar silenciosamente otra identidad.

La app se administra como una aplicación local, desligada del feed remoto de SideStore. La detección de reinstalación propia usa la identidad del binario ejecutado, no la presencia de una entrada de tienda. Así se mantienen la suspensión y recuperación especiales del motor sin permitir que una actualización del proyecto original reemplace el fork.

## Política de renovación

Una aplicación es candidata cuando su vencimiento está a 48 horas o menos, o han pasado cinco días desde la renovación registrada. Los errores pendientes también pueden volver a intentarse aunque el motor haya escrito una fecha optimista; se restaura el último estado confirmado cuando una operación no se verifica.

La política de espera usa 15 minutos, una hora, cuatro horas y hasta doce horas. Se reduce el intervalo cerca del vencimiento. La fecha guardada significa «no volver a intentar antes de», no una tarea garantizada del sistema operativo.

Las aplicaciones se procesan una a una. El gestor va al final; el orden de un array no bastaba porque el motor original puede ejecutar grupos de operaciones en paralelo.

## Resultado verificado

Antes de empezar se persisten el identificador, las fechas anteriores y el estado pendiente. Después del resultado del motor se consultan los perfiles realmente instalados mediante el servicio del dispositivo.

La verificación comprueba:

- Identificador de la aplicación y extensiones, con la identidad efectivamente instalada.
- Certificado compatible.
- Fecha posterior a la anterior y todavía válida.
- Un vencimiento conservador para el conjunto de perfiles.

El backend puede devolver archivos o un plist XML. Ambos formatos pasan por un lector concreto con comprobaciones. Un perfil descargado de Apple o una fecha guardada en Core Data no se consideran por sí solos prueba de que el dispositivo recibió la renovación.

Si una reinstalación termina el proceso, el siguiente arranque verifica la identidad que está ejecutándose y los perfiles del dispositivo. No se registra éxito solo por comenzar la instalación.

## Ejecución y transporte

Las rutas de arranque, Atajos, comprobación de conexión y renovación comparten una barrera de inicialización. Usa una huella del emparejamiento en memoria para reconocer cambios y evita reiniciar el transporte durante una operación activa.

Se solicitan oportunidades normales de background fetch. La acción de Atajos abre la app para tener una oportunidad de ejecución en primer plano. La base incluye modos avanzados de ejecución en segundo plano, pero el audio silencioso y la localización continua están desactivados por defecto en esta entrega.

El proyecto no puede obligar a iOS a ejecutar una tarea a una hora fija. Tampoco puede abrirse ni autorrenovarse cuando ya caducó y el sistema bloquea su ejecución.

## Datos y seguridad de la integración

- El CI compila sin Apple ID, certificados personales ni emparejamientos.
- Las sesiones y claves del motor móvil utilizan su almacenamiento nativo existente.
- El bootstrap usa un nombre fijo, un tamaño máximo, un parser real y archivos protegidos. Se borra la copia temporal después de importarla correctamente.
- El diario contiene nombres/identificadores de apps, fechas y mensajes controlados; no guarda contraseñas, certificados o contenido de perfiles.
- Los deep links de exportación de emparejamiento y certificados están deshabilitados en XCross. Se conservan los flujos manuales explícitos de Ajustes cuando se necesitan.
- La integración del CLI está vinculada a hashes exactos de v1.5.4, es idempotente y conserva respaldos.
- La preparación de IPA rechaza rutas inseguras y preserva el archivo original.

## Frontera de validación

Los tests de reglas y empaquetado prueban comportamiento determinista. La compilación con SDK de iOS, los protocolos de Apple, el transporte real y la conservación de datos necesitan la ejecución del workflow y pruebas físicas. La entrega incluye esas rutas, pero no inventa una validación que no se ejecutó.

Las fuentes, versiones y hashes están documentados en `upstream.lock.json` y `NOTICE.md`.
