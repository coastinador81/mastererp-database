# Resource set STANDARD_SERVERLESS

Preparación del almacenamiento operativo DynamoDB, reutilizable por empresa.
Primer destino solicitado: Salas Correia, cuenta Eticayservicios 277352717693;
DEV/us-west-1 corresponde a la región actual observada, pendiente de corte.
Uonify conserva identidad y plano de control. No hay frontend nuevo para este
recurso; la separación visual de Salas no duplica reglas de negocio.

Infraestructura propietaria: Infrastructure en esta ruta, resources.yml.
Datos/contrato de snapshot: Database en esta ruta. Backend canónico en Platform;
los adaptadores operativos y la activación de routing siguen pendientes.
La plantilla NO habilita una instalación ni cambia un binding por existir.
No copiar datos reales hasta validar exportación consistente, adaptadores,
reconciliación, backup/restore, autorización e idempotencia de pedidos/pagos.
Conservar el origen; nada en esta preparación lo elimina.

Guías oficiales: docs/FRONTEND_ARCHITECTURE.md, docs/UX_UI_STANDARD.md y
product/SALAS_DYNAMODB_MIGRATION_READINESS_2026-12-16.md (Documentation).


## Preparación offline del snapshot

`python3 scripts/prepare_standard_snapshot.py --input <export.jsonl> --output
<staging.jsonl> --tenant-id <uuid> --company-id <uuid>` no abre AWS ni PostgreSQL.
Acepta solo envelopes tenant_id/company_id/table/key/record de un exportador
ya autorizado. Conserva filas completas, null, listas y decimales; rechaza scopes
ajenos, tablas de identidad del plano de control, claves inconsistentes, duplicados
y filas grandes. Datos de PII solo en archivos privados fuera de Git. El manifiesto
contiene conteos y SHA-256, nunca filas. live_ready=false siempre: staging no es un
adaptador operativo y no permite activar tráfico. La selección de pertenencia y
la consistencia transaccional deben resolverse en el exportador de origen.
Pruebas: python3 -m unittest discover -s scripts -p test_prepare_standard_snapshot.py.

## Inventario privado desde el migrador oficial

La acción `inspect_storefront_migration` se ejecuta en la VPC existente del
migrador DEV, sin reglas de entrada nuevas. Evento: action, domain exacto
salascorreia.pt y expected_tenant_id explícito. Verifica región, cuenta, función,
entorno y base mediante la guarda DEV existente. Abre REPEATABLE READ READ ONLY,
compara dominio/tenant y devuelve solo metadatos/conteos, nunca filas personales.
Siempre ejecuta ROLLBACK y cierra conexión. No exporta ni activa DynamoDB.
No admite SQL, identificadores ni credenciales en el evento. Requiere publicar
migrations/lambda/storefront_migration_inventory.py en el paquete del migrador.
El inventario tiene scope_complete=false: tablas fuera de los esquemas listados
y pertenencia de registros tenant-only todavía requieren revisión específica.


Segunda revisión del inventario: distingue tablas base de vistas/materializadas,
informa PK y FK para planificar referencias; cuenta tablas solo-empresa mediante
company_id validado. Añade metadatos/conteos de integraciones, auditoría e
idempotencia por request_tenant_id. Esto no exporta registros: scope_complete sigue
false, y la idempotencia heredada sin request_tenant_id exige resolver dependencias.


## Exportación candidata revisada para Salas

Plan empaquetado `migrations/lambda/salas_snapshot_plan.json`: 94 tablas base del
inventario recibido, sin vistas. Usa pertenencia tenant/empresa (exige una sola
empresa para tablas tenant-only), eventos de pago por su intento, idempotencia
operativa y referencias directas desde tablas de negocio. Usuarios, tenants y
permisos del control plane conservan referencias externas; no se exportan.
Las monedas y tasas se seleccionan según monedas de empresa, tienda y documentos.

La acción `export_storefront_snapshot` exige SHA-256 del plan y abre REPEATABLE READ
READ ONLY. Rechaza diferencias en columnas, scope cambiado, más de 10000 filas o
más de 2 MiB de JSONL (antes del escapado de la respuesta Lambda). No imprime datos.
Devuelve una copia consistente para staging, no un adaptador operativo.

Tras publicar el migrador: `python3 scripts/export_standard_snapshot.py --profile
andrea_madriz_mastererp --output-dir /tmp/salas-snapshot-<referencia-nueva>`.
Requiere boto3 disponible. Guarda source/staging JSONL y manifiestos en directorio
0700 con archivos 0600. No imprime registros, no permite sobrescribir y NO escribe
DynamoDB. No compartir los JSONL ni subirlos a Git; compartir solo el resumen.
Se conserva el origen y sus escrituras; antes de cualquier corte habrá que volver
a capturar/reconciliar los cambios y validar adaptadores, stock, pagos y rollback.

## Carga candidata en staging DynamoDB

`scripts/import_standard_snapshot.py` ensaya por defecto. Solo admite la cuenta
277352717693/us-west-1, tabla mastererp-dev-salascorreia-staging-20261216-operations
propiedad del stack mastererp-dev-salascorreia-standard-staging. Verifica tags de
scope, TrafficState=UNBOUND, PITR, cifrado y protección de borrado. El argumento
--expected-sha256 debe coincidir con la copia revisada; verifica source → staging
antes de abrir AWS. Con --apply inserta con condiciones de no existencia en
transacciones de hasta 25 registros. Marca de snapshot permite reanudar el mismo
import; rechaza otra copia o registros conflictivos sin sobrescribirlos. Relee la
tabla completa de staging con consistencia fuerte y compara todos los registros,
normalizando únicamente la representación numérica equivalente de DynamoDB.
Guarda informe privado al verificar; live_ready=false permanece. No concede
permisos, cambia bindings, elimina datos ni habilita APIs DynamoDB.
Pruebas: python3 -m unittest discover -s scripts -p test_import_standard_snapshot.py.
