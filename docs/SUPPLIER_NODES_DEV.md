# Proveedores: nodos de la empresa

Decisión: seleccionar al menos un nodo al crear/vincular un proveedor; selección múltiple en Datos básicos y edición. La asignación es por empresa dentro del tenant, independiente de la ficha común de tercero. No modifica Clientes, productos ni Compras. No filtra todavía órdenes o catálogos por estas asignaciones.

## Candidato y contrato

POST /v1/administration/proveedores requiere nodo_ids (1–100 UUID distintos). PATCH de ficha admite nodo_ids junto con nodos_version; si se omite, conserva asignaciones anteriores. La edición de visita conserva su contrato. GET de detalle añade nodo_ids, nodos_version y nodos (id/nombre). Cambiar nodos requiere permisos de escritura de terceros en empresa y nodos; no concede acceso al nodo.

La Lambda existente ejecuta el comando canónico y proveedor_nodos_guardar en la misma transacción: un fallo revierte ambos. La creación mantiene Idempotency-Key: se comprueba también el conjunto de nodos; cambiarlo bajo la misma clave es conflicto. La edición valida nodos_version además de las versiones vigentes de tercero, perfil y Catálogo. No se duplican terceros ni datos del rol cliente.

Database 171 crea administracion.proveedor_nodos, con FKs compuestas a perfil proveedor y nodo, RLS de lectura y sin DML directo para mastererp_app. El perfil incorpora nodos_version. Sin backfill: proveedores existentes sin asignaciones se muestran como tales y no significan todos. No se retiran asignaciones existentes hasta una edición explícita autorizada. No se borran nodos ni proveedores.

El selector reutiliza GET /v1/companies/{id}/nodes (Inventario), X-Tenant-Id, status=ACTIVE. API actual limita a 100 sin cursor; la pantalla advierte si alcanza el límite. Si el directorio deniega permisos, muestra el error y no inventa opciones ni amplía permisos.

## Publicación y recuperación

Candidato local, sin SQL remoto ni despliegue. Antes de publicar: conciliar número 171 con dev y registro RDS, respaldo según procedimiento vigente, revisar el cambio automático que activa el push de Database. Aplicar por migrador oficial (batch operations), verificar restricciones efectivas como mastererp_app, desplegar Lambda Proveedores por su stack propietario y después publicar frontend. No requiere S3, API, IAM o recursos nuevos.

En caso de fallo: volver al artefacto anterior de frontend y Lambda por mecanismos propietarios; conservar la tabla y asociaciones. No borrar datos ni editar una migración aplicada. El backend antiguo conserva las asignaciones porque no escribe en la tabla nueva.

## Validación pendiente en AWS DEV

Crear con uno/varios nodos; vacío/duplicado/ajeno/inactivo denegados. Editar y consultar; versión obsoleta rechazada. Doble rol sin duplicación. Misma clave/mismos nodos no duplica; misma clave/otros nodos devuelve 409 sin efectos parciales. Probar nodos distintos de otra empresa/tenant y permisos revocados con mastererp_app. Dos sesiones actualizan con misma nodos_version: solo una confirma. Forzar SET CONSTRAINTS ALL IMMEDIATE en las pruebas con fixtures identificadas y ROLLBACK. No declarar aprobados estos casos por build o análisis estático.

## Día de visita por nodo

Cada asociación guarda dia_visita (1=lunes a 7=domingo), obligatorio al seleccionar el nodo y editable de forma independiente. POST/PATCH incluyen dias_visita como objeto UUID de nodo → entero 1–7, con claves exactamente iguales a nodo_ids. El día forma parte de la huella de idempotencia y usa nodos_version. No se configura un día por defecto. La frecuencia global antigua y su API se conservan por compatibilidad; la ficha de Finanzas deja de editarlas y no se copian a los nodos. Cambia la migración 171 únicamente porque todavía es un candidato local no aplicado. Pruebas de persistencia y concurrencia pendientes en AWS DEV.
