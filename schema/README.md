190_phone_country_reference.sql incorpora 245 países y territorios con indicativo,
nombres ES/PT y versión de referencia. La función de solo lectura se autoriza a
mastererp_app sin acceso de escritura a la tabla. No contiene datos de clientes.
Prueba rollback-only: tests/phone_country_reference_test.sql, pendiente de ejecutar.

`189_storefront_profile_international_phone.sql` amplía únicamente el teléfono
de contacto del cliente a formato internacional (+ y 7–15 dígitos). Conserva
identidad, alcance por tenant/empresa, autorización y formatos bancarios.
Aplicar antes de la API y formulario internacionales. Regresión rollback-only
en `tests/storefront_customer_identity_test.sql`, pendiente de ejecución.

Modelo SQL idempotente de Plataforma, Organización, Catálogo, Administración y
Operaciones. Pedidos se incorpora en `016_operations_orders.sql`; las pruebas
rollback-only viven en `tests/operations_orders_test.sql`.
Productos se amplía en `017_catalog_products.sql`; sus pruebas rollback-only
viven en `tests/catalog_products_test.sql`.
Nodos e Inventario se incorporan en `018_operations_nodes.sql` y
`019_catalog_inventory.sql`, con prueba integrada rollback-only.
Repartidores se incorpora en `020_transport_drivers.sql`; su prueba autorizada
rollback-only vive en `tests/transport_drivers_test.sql`.
Categorías se incorpora en `021_catalog_categories.sql`; conserva slugs estables
y jerarquía, con prueba rollback-only en `tests/catalog_categories_test.sql`.
Atributos se incorpora en `022_catalog_attributes.sql`; define tipos, opciones y
alcance por categoría, con prueba en `tests/catalog_attributes_test.sql`.
Marcas y Proveedores se incorporan en `023_catalog_brands.sql` y
`024_catalog_suppliers.sql`; reutilizan Productos y Terceros canónicos.
`112_finance_suppliers_tenant_catalog.sql` hace que Finanzas liste el mismo
maestro de proveedores del tenant que Ecommerce. El perfil por empresa conserva
solo el vínculo y las condiciones comerciales; no duplica la ficha canónica.
`028_catalog_migration_lookup.sql` añade resolución autorizada y acotada de la
referencia externa de Producto para loaders e integraciones; no concede DML.
`029_administration_migration_lookup.sql` resuelve el Cliente canónico por
referencia externa y empresa autorizada; tampoco concede DML directo.
`030_operations_migration_lookup.sql` resuelve Pedidos por referencia externa
dentro de tenant y empresa para Rutas e integraciones de migración autorizadas.
`031_transport_migration_lookup.sql` resuelve Repartidores por referencia
externa bajo el permiso y alcance de Transporte.
`074_storefront_nodes_variants.sql` permite elegir únicamente nodos activos de
la empresa de la tienda, publica existencias del nodo seleccionado y conserva
la variante comercial elegida en cada línea del pedido.
`075_canonical_exchange_rates.sql` conserva la tasa diaria USD/VES por fecha y
fuente, actualiza idempotentemente una segunda captura del mismo día y expone
funciones acotadas de escritura programada y lectura compartida. La tabla no
concede acceso directo a `mastererp_app`.
`081_storefront_zero_inventory_visibility.sql` publica productos activos aunque
Inventario aún no tenga existencias para el nodo, proyectándolos con
`available = 0`. No crea stock ni modifica la validación de reservas/checkout.
`175_storefront_catalog_pagination.sql` permite que la tienda pública recupere
el catálogo completo con páginas estables de hasta 200 productos.
`083_storefront_customer_identity_reclaim.sql` permite que una invitación
explícita sustituya un autorregistro `WEB-*` únicamente cuando permanece vacío.
Rechaza pedidos, direcciones, métodos de pago, perfil modificado o referencias
administrativas; valida el tenant de la invitación y audita ambos clientes.
`133_purchase_order_manual_status.sql` permite fijar manualmente el estado de
una orden de compra (borrador, enviada, recibida, aprobada, transito, recepcion,
completada) mediante `administracion.purchase_order_status_set`, sin reglas de
transición. El estado vive en `estados_orden_compra` (sin alterar la versión
del documento) y cada cambio queda en `historial_estados_orden_compra`;
`purchase_read` expone el estado manual o, si no existe, el calculado.
`134_purchase_order_status_listing.sql` permite a Compras listar las órdenes por
estado efectivo (p. ej. `completada`) con `administracion.purchase_order_list_by_status`,
bajo el mismo permiso de lectura que `purchase_read`, que conserva su firma como envoltorio.
`135_unify_purchase_order_status.sql` unifica el estado de Finanzas e Inventario en
`estados_orden_compra`: `administracion.purchase_order_status_change` acepta cualquier
transición con control optimista de versión (40001) y registra `origen_modulo`
(finanzas, inventario, migracion) en el historial. Inventario escribe con
`administration.purchases.write` o `catalog.inventory.write`. Migra la tabla heredada
`operaciones.orden_compra_recepcion_estado` (si existe), la renombra a `*_legacy` y deja
una vista de compatibilidad; `operaciones.recepcion_orden_estado_leer/actualizar`
conservan su firma y valores masculinos. `purchase_read` expone `estado_version`.
`136_purchase_order_status_open_write.sql` (temporal) deja que cualquier usuario autenticado de la empresa cambie el estado de una orden: omite `administration.purchases.write` y `catalog.inventory.write` (empresa y nodo). Siguen exigidos el JWT, el tenant, la empresa y `administration.purchases.read`.
`137_purchase_suggestion_open_write.sql` (temporal) deja que cualquier usuario autenticado de la empresa, con `administration.purchases.read`, cree, edite, anule o apruebe una sugerencia de compra: omite `administration.purchases.write` y `administration.purchases.approve` (empresa y nodo).
`141_inventory_purchase_receipt_count.sql` inicia el conteo ciego de una orden en tránsito, guarda su número de factura y las cantidades contadas por línea, conserva las cantidades esperadas solo en la base de datos y pasa la orden a `recepcion`. Tras guardar el conteo, compara cantidades por línea y permite guardar correcciones después de la verificación física. Adjuntar facturas y modificar existencias siguen pendientes.
`143_inventory_receipt_close.sql` cierra la recepción como `completada` solo si todas las cantidades coinciden, o como `incompleta` si persisten diferencias. Finanzas llama esta función después de que la interfaz seleccione un objeto del listado privado de facturas; la función valida conteo, estado y permiso de nodo. Completar también cambia el estado unificado de la orden.
`172_inventory_receipt_posts_stock_and_purchase_cost.sql` agrega el registro de costo y stock al cierre de recepción. `176_purchase_completion_posts_inventory_and_cost.sql` centraliza el registro idempotente para el cierre de recepción y la confirmación final desde Compras. El movimiento de inventario de la recepción evita sumar stock o registrar costos dos veces.
`177_inventory_receipt_uses_supplier_invoice_cost.sql` actualiza el costo de Ecommerce con el precio unitario de la factura de proveedor registrada y validada. Relaciona cada precio con el producto por la posición de línea de la orden y exige que las cantidades coincidan. Si las líneas o cantidades no cuadran, la transacción falla sin completar la recepción ni publicar stock/costo. Conserva la conversión de moneda y el historial de costos existentes.
`178_storefront_delivery_currency_diagnostic.sql` conserva la protección de moneda de la cotización y añade al error los códigos comparados (cotización y pedido) para diagnosticar conflictos de checkout.
`179_storefront_pickup_checkout_contract.sql` restaura el checkout dedicado de retiro, que valida y convierte las coordenadas del nodo antes de invocar el checkout compartido, y evita la ruta recursiva del wrapper de métodos de entrega.
`180_storefront_pickup_coordinate_normalization.sql` acepta coordenadas de retiro guardadas como números JSON o como cadenas numéricas y las convierte a número antes de validar el checkout compartido.


`191_storefront_checkout_currency_precision.sql` normaliza el subtotal agregado
según `catalogo.monedas.decimales` antes de crear nuevos pedidos Storefront.
Conserva precios unitarios y validación estricta de unidades en NEXUS.
La tarifa final de Delivery usa la misma precisión; Pickup conserva tarifa cero.
Caso observado: EUR 2.933333 → 2.93 → Stripe 293 céntimos. Dos unidades se suman
antes de redondear (5.866666 → 5.87); no se redondea cada unidad por separado.
No actualiza pedidos/intentos existentes ni respuestas de idempotencia. Los
pendientes afectados requieren revisión/cancelación por el flujo existente y
una nueva compra después del despliegue, sin editar importes históricos.
Prueba preparada: `tests/storefront_checkout_currency_precision_test.sql`.
Pendientes: SQL en base desechable, integración pickup/delivery, idempotencia y
Stripe/PayPal en sandbox. No se ha aplicado SQL ni desplegado aquí.

La suite completa local quedó bloqueada en ecommerce_purchase_cost_review_test.sql:
el fixture completa una compra sin recibo de Inventario, rechazado por la regla
canónica de purchase_order_status_set. No se deshabilita la regla ni el test.
El validador admite --sql-tests para comprobar explícitamente un subconjunto
sobre el modelo completo aplicado dos veces. El informe marca que la suite y
las pruebas de concurrencia completas no se ejecutaron; no equivale a QA total.

La migración 190 de países telefónicos queda como historial publicado y
compatibilidad de clientes anteriores. El nuevo storefront consume una referencia
versionada en frontend/shared/phone, sin consultar esta tabla. No borrar ni editar
la migración publicada. La 189 conserva su función para persistir contactos E.164.

La 189 está registrada en el lote aislado customer_phone del migrador; es necesaria para aceptar
contactos internacionales E.164. Publicar el frontend con selector local no
sustituye aplicar la 189 y desplegar la Lambda Ecommerce con phonenumbers.
El error antiguo «teléfono venezolano válido» confirma una API anterior a ese
cambio; el nuevo normalizador admite formato nacional con phoneCountry=VE.

No aplicar catalog para publicar teléfonos: ese lote repone funciones antiguas
compartidas y podría perder correcciones del checkout. customer_phone aplica
únicamente 189 y comprueba que la precisión 191 previamente desplegada persiste.
Pruebas de composición preparadas en scripts/test_customer_phone_manifest.py.
No se ha ejecutado esta validación ni aplicado el lote desde esta sesión.

Correccion del preflight customer_phone: el clasificador acepta el lote aislado
y las pruebas verifican el comando workflow_dispatch y el rechazo de lotes
desconocidos. No cambia SQL ni el contenido del lote; ejecutar las pruebas
locales antes de publicar esta correccion.

`192_storefront_manual_payment_fields.sql` amplía los métodos manuales existentes con referencia textual opcional y hasta cinco campos declarados por el comprador. Valida contra la configuración de la tienda y conserva PENDING_VERIFICATION. No acredita cobros ni modifica Pago Móvil/transferencia venezolanos. Aplicar el lote operations y ejecutar `tests/storefront_manual_payment_fields_test.sql` antes de publicar API/frontend.

La migración 192 cubre tanto la firma histórica de ocho argumentos de `checkout_crear` como la firma de nueve usada por la API. La prueba de métodos verifica ambas, además del reintento idempotente y el rechazo de datos requeridos ausentes.

193: transferencia bancaria internacional en el método existente, con pedido pendiente. 194: revisión autorizada desde Ecommerce sin Finanzas, reutilizando revisiones y auditoría. Aplicar operations antes de actualizar las APIs Ecommerce/Pedidos y los frontends. No se introduce caducidad automática de reservas.
