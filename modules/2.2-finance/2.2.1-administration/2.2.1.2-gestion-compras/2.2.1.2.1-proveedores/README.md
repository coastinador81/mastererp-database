# Proveedores

Responsabilidad general: Gestionar la relación administrativa de compras con los proveedores del maestro de Catálogo, sin duplicarlo.

Estado: primera capacidad de terceros implementada en DEV; ver evidencia y límites al final.

Propietario funcional: Finanzas → Administración; responsable nominal pendiente de asignación.
Dependencias: contexto autorizado de tenant y contratos del padre; reglas y criterios de aceptación se definirán con el Product Owner al priorizar la tarea.

Maestro compartido por tenant: `catalogo.terceros` + `catalogo.proveedores_catalogo`, administrado por Catálogo de Ecommerce. Finanzas lista el mismo conjunto de proveedores para el tenant y conserva en `administracion.perfiles_tercero` únicamente el vínculo y las condiciones comerciales de cada empresa. Los proveedores de Catálogo aparecen también en Finanzas; cuando se necesiten para compras de una empresa, se vinculan desde su ficha sin duplicar el tercero. Ver [Proveedores de Catálogo](../../../../2.3-ecommerce/2.3.4-catalog/2.3.4.5-suppliers/README.md).

## Cierre funcional de esta entrega

Listar paginado, detalle, crear y actualizar se comprobaron por API Gateway con JWT y persistencia real. Funciones SQL 014 y credenciales mastererp_app; sin escritura general. El historial de diagnóstico anterior no representa el estado actual de esta capacidad. Contratos y evidencia: docs/ADMINISTRATION_PARTIES.md en cada repositorio y docs/ADMINISTRATION_PARTIES_DEV.md en Database.

## Nodos del proveedor (candidato)

Selección obligatoria de uno o varios nodos de la empresa activa, sin duplicar el tercero. Sin asignación automática de datos existentes. Ver [contrato y publicación pendiente](../../../../../docs/SUPPLIER_NODES_DEV.md). No acredita despliegue ni pruebas SQL en DEV.
