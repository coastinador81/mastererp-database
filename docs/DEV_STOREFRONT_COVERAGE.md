# Cobertura de la tienda DEV

Decisión del propietario, 2026-12-15: retirar temporalmente el máximo de 15 km para probar pedidos reales de `tienda-dev.uonify.com`. Solo tenant Tumandaito y método Delivery publicado; no cambia otros dominios, el método compartido de Transporte, autenticación, stock, importes, referencias ni estados de pago.

La operación administrativa está en el migrador oficial, `dev_storefront_coverage.py`. No es una API pública ni una migración de esquema. Se exige cuenta 277352717693, región us-west-1, función oficial y ambiente DEV. No se instala nada ni se conecta a PostgreSQL desde el equipo local.

## Secuencia

Publicar únicamente el helper, el despachador, el empaquetador y esta documentación en dev. El workflow existente actualiza el migrador; su clasificador debe indicar `Database apply required: false`, pues no cambian schema/, seeds/ ni tests/. No invocar apply_model ni reaplicar migraciones.

Invocar la función existente con `{"action":"dev_storefront_coverage","mode":"inspect"}`. Guardar la respuesta localmente fuera de Git como respaldo de las configuraciones y versiones. No contiene secretos. Usar su `plan_hash` en `{"action":"dev_storefront_coverage","mode":"preflight","expected_hash":"<plan_hash>"}`. Preflight realiza la actualización en una transacción, comprueba las restricciones y ejecuta el calculador como `mastererp_app`; termina con ROLLBACK, incluida la auditoría de prueba.

Solo si pasa, invocar el mismo evento con `mode=apply`. La versión y la huella deben seguir coincidiendo; cualquier cambio concurrente aborta toda la operación. La operación elimina únicamente maximum_km de reglas DISTANCE/MIXED efectivas. Conserva base_fee, included_km, per_extra_km, moneda y el resto de ajustes. La publicación de esta tienda recibe una copia de sus reglas efectivas: futuros cambios del precio padre requieren revisar este override.

La tarifa continúa dependiendo de la distancia; retirar el máximo no significa envío gratis. Un punto incorrecto en otro país seguirá dando una distancia y tarifa incorrectas. El cliente debe revisar el punto y el importe antes de pagar. Las pruebas del calculador no demuestran todavía que un pedido HTTP se haya guardado.

## Recuperación

Inspeccionar otra vez; invocar `mode=restore`, con el plan_hash actual y la propiedad `backup` original. Restaura las configuraciones por publicación, con bloqueo y control de versión; aumenta la versión para no ocultar el cambio. No modifica pedidos existentes ni deshace un pago. No borrar registros ni restaurar toda la RDS para revertir esta configuración.

## Verificación

Confirmar por la API pública que el método conserva sus tarifas y no contiene maximum_km. Comprobar su cotización, el importe y el pedido HTTP con sesión autorizada y referencia identificable de DEV. No afirmar persistencia ni validación bancaria por eliminar un bloqueo del frontend.
