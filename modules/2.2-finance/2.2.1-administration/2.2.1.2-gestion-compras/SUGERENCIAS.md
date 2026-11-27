# Sugerencias de compras

Propietario: Finanzas → Administración → Gestión de compras.
Estado DEV: 114/115 aplicadas y reaplicadas mediante el migrador oficial;
API y frontend desplegados. Validación SQL, HTTP concurrente y navegador real
completada el 27-11-2026. No se aplicó SQL a QA/PROD ni se conciliaron datos.
El número 113 pertenece a Nexus y se conservó sin reaplicarlo en este lote.

## Modelo

- administracion.sugerencias_compra: cabecera por fecha, tenant, empresa, nodo,
  proveedor, origen, motivo, estado, responsable y enlaces a solicitud/orden.
- administracion.detalles_sugerencia_compra: productos, cantidades originales del
  sistema y del operador, cantidad final, costo/moneda y versión de Catálogo.

Se reutilizan nodos, productos, terceros/proveedores, documentos y detalles
canónicos. No hay fixtures ni backfill en el DDL. El modelo inicial 114 se ajusta
antes de su primera publicación para admitir varios productos por sugerencia.
No existe una tabla financiera duplicada para órdenes: permanecen en documentos
con clase orden_compra y se consultan mediante la vista ordenes_compra.

## Origen y decisión

El origen declarado es jefe_compras u operador_nodo; es metadato, nunca un permiso
ni prueba del rol del emisor. El actor real lo resuelve el backend por issuer+sub.
La API manual solo admite generada_por=manual. Inventario necesitará un ingreso
confiable propio para registrar generada_por=sistema_inventario, su recomendación
original y la propuesta del operador. Ese ingreso no está implementado aquí;
no se aceptan cantidades del sistema arbitrarias desde el navegador.

Las propuestas originales son inmutables; las decisiones editan cantidad_final.
No hay revisión obligatoria del nodo como etapa financiera. El responsable se
registra desde el actor autorizado al aprobar. Eliminar es cancelar lógicamente,
conservando historia; no se borran órdenes ni sugerencias decididas.

## Seguridad y comandos

RLS y FK compuestas delimitan tenant, empresa y nodo. mastererp_app tiene SELECT
con capability administration.purchases.read y escritura solo por comandos
controlados SECURITY DEFINER con search_path fijo. Sin DML general, BYPASSRLS,
credenciales administrativas en la API ni cambios en permisos de otros dominios.

115 prepara sugerencias_compra_leer y sugerencia_compra_comando (create, update,
cancel, approve). Se mantienen los permisos read/write existentes y sus overrides.
El permiso adicional administration.purchases.approve se asigna solo al rol
existente tenant.finance_admin cuando se registra por primera vez; una reaplicación
no restaura revocaciones. No se concede a platform.admin ni a grupos Cognito.

## Aprobar y crear orden

La aprobación comprueba acceso, versión, proveedor y costos/versiones de producto.
Usa bloqueos de idempotencia antes del bloqueo de empresa y después bloquea la
sugerencia y referencias del catálogo. Crea una solicitud interna y su orden a
través de purchase_write, conserva producto y nodo y enlaza ambos documentos en
la misma transacción. Cualquier error revierte todo. Repetir la misma clave y
contenido devuelve el resultado; colisiones y versiones obsoletas dan conflicto.
No se emite la orden ni se generan inventario, deuda, pagos o asientos.

Una orden admite una moneda. No se suman ni convierten divisas automáticamente.
Moneda igual a la base usa factor 1; en otro caso se exige tipo_cambio,
cambio_fecha y cambio_fuente explícitos según el contrato actual de purchase_write.
En la creación del jefe desde Finanzas, 120 obtiene esos metadatos del catálogo
canónico del sistema; no se cargan tasas de ejemplo ni se piden campos de cambio.
El tratamiento adicional del caso nodo queda para el siguiente paso. Se conserva también el requisito de perfil del
proveedor en la empresa que exige el comando actual, sin crearlo automáticamente.

## API y publicación

La Lambda a reutilizar es mastererp-dev-adm-compras. Se preparan:
GET/POST /v1/administration/compras/sugerencias;
GET/PATCH/DELETE /v1/administration/compras/sugerencias/{id};
POST /v1/administration/compras/sugerencias/{id}/aprobar.
Las rutas JWT y permisos pertenecen al YAML de Gestión de compras, sin otra API,
Lambda ni reimportación OpenAPI. Primero Database, luego Lambda y rutas; después
se verifica por HTTP la persistencia, aislamiento y conservación de rutas actuales.

El lote inicial seleccionó 114/115 y su prueba. Tras las ampliaciones 120/121,
el lote vigente selecciona solo 121 y las pruebas de regresión; 120 ya está aplicada. Push ejecuta
preflight con rollback; aplicar requiere el workflow_dispatch existente con
apply_model=true. No se reaplican 039/040/112. La aplicación confirma el esquema
por separado: el ROLLBACK de pruebas no revierte un DDL ya confirmado.

## Validaciones y recuperación

SQL de prueba preparado con fixtures identificadas, SET ROLE mastererp_app,
comprobación del rol efectivo y ROLLBACK: idempotencia, cantidades originales,
aprobación a documentos canónicos, versión obsoleta y tenant ajeno. Ejecutadas realmente en RDS DEV mediante el migrador oficial, antes y después
de aplicar. La concurrencia se comprobó por solicitudes HTTP simultáneas, cada
una con su transacción de aplicación. Los tests del adaptador siguen siendo
pruebas con dobles y no sustituyen esa evidencia.

Antes de aplicar: verificar respaldo conforme al procedimiento vigente, hashes
del paquete, baseline y change sets. Fallos de preflight revierten candidato y
fixtures; fallos de aprobación revierten la transacción completa. Después de una
aplicación confirmada, corregir hacia adelante y deshabilitar nuevas rutas si
fuera necesario; no eliminar tablas con datos ni ampliar privilegios para pasar
pruebas. Conservar el artefacto anterior de Compras para rollback de código.

## Evidencia de cierre DEV (27-11-2026)

- Preflight con rollback: [45907246565](https://github.com/eticayservicios/mastererp-database/actions/runs/45907246565).
- Aplicación/reaplicación exclusiva 114/115 y pruebas: [45907361165](https://github.com/eticayservicios/mastererp-database/actions/runs/45907361165), succeeded/passed.
- HTTP real: sin token 401; tenant ajeno 403; listado y detalle 200; creación 201,
  repetición idempotente 200, mismo contenido concurrente crea una sola sugerencia;
  distinto contenido 409; actualización concurrente produce un 200 y un 409;
  aprobación concurrente devuelve la misma orden; versión obsoleta 409;
  cancelación lógica 200. La orden se leyó por la API canónica de Compras.
- Navegador local y hosting DEV: nodo/proveedor/productos reales del tenant QA,
  guardado, aprobación y recarga de ficha persistida; viewport móvil sin desbordamiento.
- Fixtures: tenant qa-suggestions-http-202611260001, aislado de Tumandaito,
  quedó suspendido tras validar. Se conservan 8 sugerencias, 10 documentos y
  auditoría de prueba para trazabilidad; no se alteraron registros de clientes.
  Acceder al tenant suspendido devuelve 403.
- Regresión: siete health de Administración respondieron 200. Tesorería devuelve
  401 incluso con el token QA; no se modificó su función, ruta ni integración.
  Es un problema ajeno pendiente, no un resultado aprobado.

El primer preflight falló por un nombre incorrecto de operación y el segundo
por una referencia ambigua del test; ambos revirtieron sin commits de esquema.
El primer paquete funcional omitía metadatos de scramp y producía HTTP 500;
se corrigió reutilizando el driver completo de una Lambda vigente y añadiendo
una comprobación de metadatos al empaquetador. No se ampliaron permisos.

La recepción automática desde Inventario no está implementada: el modelo
conserva sus campos, pero no fabrica propuestas del sistema desde el navegador.
El aprobador necesita administration.purchases.approve además de read/write;
no se amplían automáticamente los permisos de los usuarios de Tumandaito.

La acción auxiliar purchase_suggestion_fixture está limitada al migrador DEV,
un run QA explícito y una identidad sintética existente. prepare/inspect/archive
no aceptan SQL arbitrario, no son rutas HTTP y no cambian pertenencias de clientes.
Para repetir la validación usar otro run QA identificado; no reactivar la fixture
archivada como si fuera un espacio de negocio.


## Creación del jefe de compras: 120/121 (27-11-2026)

Decisión del Product Owner: al crear manualmente desde Finanzas, el jefe de
compras no realiza otra aprobación. El comando exige read/write/approve y guarda
sugerencia aprobada, responsable y orden canónica en una sola transacción.
approval_mode=on_create distingue el cliente nuevo; un servidor antiguo rechaza
ese campo antes de insertar. La etiqueta de origen no concede permisos.

El caso procedente del nodo sigue pendiente y requiere aprobación posterior.
No se desarrolla aquí su recepción desde Inventario ni otra revisión del nodo.

Editar permite añadir productos del mismo proveedor y cambiar cantidades.
Conserva productos, costos y propuestas originales; no cambia proveedor, nodo o
identidad. La solicitud interna mantiene la propuesta inicial. La orden enlazada
se actualiza atómicamente mientras siga siendo borrador sin documentos posteriores.
orden_version_sincronizada impide sobrescribir cambios externos. No se rellenó
ese campo en documentos antiguos ni se conciliaron registros existentes.

La conversión, cuando sea necesaria, usa catalogo.tasa_cambio_actual para el par
registrado y captura tasa/fecha/fuente. Sin tasa, revierte toda la creación; nunca
usa 1 entre monedas distintas ni tasas locales o ficticias.

120 añadió el flujo y la edición. 121 conserva 120 intacta y revalida el permiso
del jefe antes de devolver una respuesta idempotente de edición. La implementación
v120 está privada: mastererp_app solo ejecuta el comando público protegido.

Preflight y aplicación/reaplicación por workflow oficial, con SET ROLE
mastererp_app, fixtures identificadas y ROLLBACK:
- [Preflight 120](https://github.com/eticayservicios/mastererp-database/actions/runs/45913869929).
- [Aplicación 120](https://github.com/eticayservicios/mastererp-database/actions/runs/45914018856).
- [Preflight 121](https://github.com/eticayservicios/mastererp-database/actions/runs/45914171159).
- [Aplicación 121](https://github.com/eticayservicios/mastererp-database/actions/runs/45914317048).

Las dos aplicaciones terminaron succeeded/passed. No se reaplicaron 114/115 ni
las migraciones de Proveedores/Nexus. Pruebas SQL: creación aprobada, replay,
agregado de productos y total sincronizado, producto inválido sin efectos
parciales, versiones obsoletas de sugerencia/orden, denegación explícita también
en replay, conversión canónica y regresión del flujo nodo.

HTTP real con sesiones independientes: una sola sugerencia/orden por creación
concurrente; un ganador y un conflicto al editar; replay sin duplicar; total de
orden actualizado; producto inválido revierte todo; tenant ajeno denegado y
creación de operador aún pendiente. La fixture pertenece a un tenant QA nuevo,
no a Tumandaito. Navegador publicado verificado: creación 201 ya aprobada sin llamada a /aprobar,
edición 200 con nuevo producto/cantidades, misma orden y recarga persistida; móvil
sin desbordamiento. El tenant QA qa-suggestions-http-202611270002 quedó suspendido
y devuelve 403. Conserva 3 sugerencias y 4 documentos de prueba con auditoría; no
se modificaron datos de Tumandaito.

Recuperación: conservar datos y corregir hacia adelante. No reejecutar 114/115
sobre estas funciones ni volver a activar edición por relleno masivo de versiones.
Se pueden deshabilitar los controles de creación/edición del frontend mientras
se revisa una incidencia. No hace falta cambiar stacks, rutas, IAM o Lambdas.
