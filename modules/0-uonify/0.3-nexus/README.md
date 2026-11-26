# Nexus (0.3) — base de datos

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
