# Métodos de entrega

Propietario de datos: Transporte. `schema/087_transport_delivery_methods.sql`
incorpora el modelo base; `schema/100_delivery_method_restore.sql` oculta
archivados por defecto y restaura únicamente a inactivo, sin republicar.
define métodos por tenant + empresa, asociación a nodos, configuración de precio,
permisos, idempotencia, versión optimista y auditoría.

El candidato no cotiza ni modifica pedidos. Las reglas se almacenan como
configuración declarativa hasta publicar un contrato de cotización validado. No
se aplica en DEV sin workflow y autorización explícita.

`schema/111_nexus_shipping_provider_enforcement.sql` exige una conexión NEXUS
acreditada y un binding explícito antes de activar o publicar `EXTERNAL_CARRIER`.
`PICKUP` y `OWN_DELIVERY` permanecen internos y no dependen de NEXUS.
