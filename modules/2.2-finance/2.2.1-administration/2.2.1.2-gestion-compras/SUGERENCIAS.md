# Sugerencias de compras

Propietario: Finanzas → Administración → Gestión de compras.
Estado: candidato local sin aplicar en RDS, sin commit ni despliegue. Los cambios
114/115 no han sido publicados por esta entrega; se debe contrastar su numeración
con dev remoto y el registro de DEV antes de publicar. No modificar SQL aplicado.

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
El frontend solicita esos metadatos si la moneda difiere de la base y bloquea
la aprobación si faltan; no se cargan tasas de ejemplo. Se conserva también el requisito de perfil del
proveedor en la empresa que exige el comando actual, sin crearlo automáticamente.

## API y publicación futura

La Lambda a reutilizar es mastererp-dev-adm-compras. Se preparan:
GET/POST /v1/administration/compras/sugerencias;
GET/PATCH/DELETE /v1/administration/compras/sugerencias/{id};
POST /v1/administration/compras/sugerencias/{id}/aprobar.
Las rutas JWT y permisos pertenecen al YAML de Gestión de compras, sin otra API,
Lambda ni reimportación OpenAPI. Primero Database, luego Lambda y rutas; después
se verifica por HTTP la persistencia, aislamiento y conservación de rutas actuales.

El lote purchase_suggestions solo selecciona 114/115 y su prueba. Push ejecuta
preflight con rollback; aplicar requiere el workflow_dispatch existente con
apply_model=true. No se reaplican 039/040/112. La aplicación confirma el esquema
por separado: el ROLLBACK de pruebas no revierte un DDL ya confirmado.

## Validaciones y recuperación

SQL de prueba preparado con fixtures identificadas, SET ROLE mastererp_app,
comprobación del rol efectivo y ROLLBACK: idempotencia, cantidades originales,
aprobación a documentos canónicos, versión obsoleta y tenant ajeno. No se ha
ejecutado en PostgreSQL: faltan preflight en AWS DEV, concurrencia en sesiones
independientes y regresiones SQL/HTTP antes de aplicar. Tests de adaptador y
paquete son pruebas locales con dobles, no evidencia RDS.

Antes de aplicar: verificar respaldo conforme al procedimiento vigente, hashes
del paquete, baseline y change sets. Fallos de preflight revierten candidato y
fixtures; fallos de aprobación revierten la transacción completa. Después de una
aplicación confirmada, corregir hacia adelante y deshabilitar nuevas rutas si
fuera necesario; no eliminar tablas con datos ni ampliar privilegios para pasar
pruebas. Conservar el artefacto anterior de Compras para rollback de código.
