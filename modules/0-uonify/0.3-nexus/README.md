# Nexus (0.3) — base de datos

`schema/111_nexus_shipping_provider_enforcement.sql` incorpora referencias opacas de
conexiones acreditadas por NEXUS. No almacena credenciales. La conexión no activa ni
publica: Transporte vincula y activa el transportista; E-commerce publica por tienda.
Una desconexión desactiva y despublica, sin reactivar automáticamente al reconectar.

Correspondencia: `frontend/modules/0-uonify/0.3-nexus`, `backend/modules/0-uonify/0.3-nexus`, `modules/0-uonify/0.3-nexus` (Infrastructure).
