# Inventario

Objetivo específico: Consultar y controlar existencias; reglas de movimientos pendientes de contrato.

Responsabilidad: Inventario, dentro de Inventario.
Estado: candidato no aplicado en DEV. `019_catalog_inventory.sql` implementa
stock por nodo, movimientos inmutables y reservas atómicas.


## Contrato y estado de esta capa

Código: 2.1.1. Nombre/ruta: `2.1.1-inventory`. Objetivo y alcance: los descritos arriba; esta carpeta no amplía las responsabilidades de su módulo padre. Propietario funcional: dominio Inventario; responsable nominal pendiente de asignación. Propietario de los datos: módulo que define sus entidades; no copiar datos de otros dominios.

Capa: datos. Dependencias: contexto autenticado, tenant y contratos del padre cuando correspondan; contratos adicionales pendientes de definición. Exclusiones: lógica y recursos de otros módulos; conectores técnicos fuera de Digital Sales. APIs/eventos/MCP: no declarar disponibles por existir esta carpeta; revisar implementación y contrato antes de consumir. Propuestas sin contrato confirmado permanecen pendientes.

Estado verificable: PostgreSQL 17.9 desechable, migración repetible y pruebas rollback-only.

La migración 141 añade la sesión de conteo ciego de una orden de compra y sus
líneas. Guarda número de factura, cantidades esperadas en el servidor y
cantidades capturadas por el operador; antes de guardar no devuelve las
cantidades esperadas ni costos. Al guardar compara cada cantidad recibida con
la orden y muestra diferencias por línea. El operador puede corregirlas tras
verificar físicamente y volver a comparar. Iniciar el conteo requiere
`catalog.inventory.write` en el nodo asociado y mueve la orden de `transito` a
`recepcion`. La factura se adjunta en S3 privado mediante el API de Finanzas. El cierre marca la orden como `completada` si conteo y orden coinciden o `incompleta` si persisten diferencias; no contabiliza existencias ni crea movimientos de stock.

Validaciones: estructura local mediante scripts/validate_structure.py. Pendientes: contratos específicos, responsable nominal y pruebas funcionales antes de habilitar esta capacidad.
