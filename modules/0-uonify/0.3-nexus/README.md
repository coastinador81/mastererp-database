# Nexus (0.3) — base de datos

## Enrutamiento Standard de cuentas Stripe

`schema/199_standard_payment_account_routing.sql` conserva únicamente la propiedad
opaca de una cuenta Stripe por entorno y su destino canónico. Es metadato del
control Uonify. Conexiones, intentos, eventos y pedidos Standard permanecen en
DynamoDB. No almacena claves, tokens ni importes. Las empresas relacionales
conservan sus contratos existentes.

La reserva exige binding Standard activo y el permiso canónico de gestionar
conexiones. Un bloqueo transaccional compartido con el guard de escrituras
relacionales evita apropiaciones entre los dos almacenamientos. La reserva
permanece si falla la transacción DynamoDB y solo puede reutilizarla la misma
empresa y resource set. Los callbacks resuelven propiedad por cuenta y entorno
durante operaciones de webhook autorizadas. Una cuenta Standard cuyo binding
deja de estar disponible no puede volver silenciosamente a pagos relacionales.

La migración pertenece al batch `operations` y debe aplicarse antes de publicar
el nuevo NEXUS: todos los webhooks Stripe consultan ese registro, incluso los
relacionales. No activa instalaciones ni bindings y no cambia secretos.

Prueba optativa con PostgreSQL desechable, sin puertos ni conexión a AWS:
`STANDARD_PAYMENT_SQL_LOCAL=1 python3 -m unittest discover -s scripts -p
test_standard_payment_account_routing_local.py`. La fixture acota dependencias
para comprobar sintaxis, reaplicación, permisos y propiedad; no sustituye la
validación del modelo completo ni una sesión real de DEV.

`schema/111_nexus_shipping_provider_enforcement.sql` incorpora referencias opacas de
conexiones acreditadas por NEXUS. No almacena credenciales. La conexión no activa ni
publica: Transporte vincula y activa el transportista; E-commerce publica por tienda.
Una desconexión desactiva y despublica, sin reactivar automáticamente al reconectar.

`schema/113_nexus_provider_onboarding.sql` registra el inicio y la acción externa de
onboarding por empresa con permiso, idempotencia, versión y auditoría. Solo conserva el
hash del `state` y referencias opacas; códigos OAuth, tokens, secretos y URLs permanecen
fuera de PostgreSQL. El alta no activa Finance ni publica métodos en E-commerce.

`schema/118_nexus_provider_onboarding_completion.sql` finaliza la conexión con versión,
capacidades mínimas y auditoría, y deduplica eventos firmados del proveedor. No persiste
códigos OAuth, access tokens, claves ni cuerpos completos de webhooks.

Correspondencia: `frontend/modules/0-uonify/0.3-nexus`, `backend/modules/0-uonify/0.3-nexus`, `modules/0-uonify/0.3-nexus` (Infrastructure).
