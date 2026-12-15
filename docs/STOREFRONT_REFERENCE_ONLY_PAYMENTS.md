# Declaración de pago con solo referencia en DEV

Decisión del propietario: Pago Móvil y Transferencia muestran únicamente el número de referencia después de «Ya pagué». No se inventa un banco, documento ni teléfono. La referencia declara un pago para revisión, nunca prueba que el dinero se recibió.

La API existente acepta un pagador ausente (`_payer(..., None)`), pero `pago_declaracion_registrar` de 057 rechaza el `payer: null` que produce esa API. La migración nueva 195 conserva la firma, autorización por operación, actor/tenant, importes, estado PENDING y métodos permitidos. Únicamente admite pagador desconocido como null/ausente; conserva el rechazo de valores suministrados que no sean objetos. No modifica 057 ni registros existentes, ni marca pagos como validados.

## Publicación y validación

195 está en el manifiesto oficial y pertenece a Operaciones/Ecommerce. Publicar en dev actualiza primero el migrador; el push ejecuta validación con rollback, no una aplicación definitiva. La prueba SQL usa fixtures identificadas `00019500-*`, SET LOCAL ROLE mastererp_app, verificación de current_user, restricciones diferidas forzadas y ROLLBACK.

Para aplicar exclusivamente esta corrección, sin reejecutar modelos anteriores:

1. Invocar la Lambda oficial `mastererp-dev-database-migrator`, us-west-1, con `{"action":"validate_reference_only_payment_candidate"}`. Exigir status=succeeded, tests=passed y committed_passes=0.
2. Si pasa, invocar `{"action":"apply_reference_only_payment_model"}`. Solo se seleccionan 195 y su fixture. El migrador hace preflight, aplicación/reaplicación de 195 y nuevas pruebas con rollback; no borra datos.
3. Comprobar el pedido por la API con sesión real, referencia DEV identificable y la dirección/tarifa revisadas. No declarar probado HTTP por aprobar las pruebas SQL.

Las pruebas cubren Pago Móvil/Transferencia sin pagador, referencia e idempotencia del checkout SQL, pagador suministrado compatible, datos inválidos rechazados, operación y actor incorrectos denegados y estado de pago pendiente. Los datos del banco no se sustituyen por los de la tienda ni se reutilizan como si fueran del comprador.

## Recuperación

La migración cambia solo una función. Si falla el preflight, su DDL y fixtures se revierten. Si ya se aplicó, preparar una nueva migración hacia delante con la validación anterior (conservada en 057); no editar migraciones aplicadas ni eliminar pedidos que ya declaren un pagador desconocido. No ejecutar una restauración completa de RDS para revertir este ajuste.
