# Métodos de entrega

Propietario de datos: Transporte. `schema/087_transport_delivery_methods.sql`
define métodos por tenant + empresa, asociación a nodos, configuración de precio,
permisos, idempotencia, versión optimista y auditoría.

El candidato no cotiza ni modifica pedidos. Las reglas se almacenan como
configuración declarativa hasta publicar un contrato de cotización validado. No
se aplica en DEV sin workflow y autorización explícita.
