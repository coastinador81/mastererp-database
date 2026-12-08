-- A received unit may be damaged and restore no sellable stock.
ALTER TABLE operaciones.devolucion_pedido_lineas
 ALTER COLUMN cantidad_recibida TYPE numeric,
 ALTER COLUMN cantidad_reintegrada TYPE numeric;

ALTER TABLE operaciones.devolucion_pedido_lineas
 DROP CONSTRAINT IF EXISTS devolucion_pedido_lineas_recepcion_no_negativa,
 ADD CONSTRAINT devolucion_pedido_lineas_recepcion_no_negativa CHECK (
  (cantidad_recibida IS NULL OR
   (cantidad_recibida>=0 AND cantidad_recibida<1000000000000000000 AND scale(cantidad_recibida)<=6))
  AND (cantidad_reintegrada IS NULL OR
   (cantidad_reintegrada>=0 AND cantidad_reintegrada<1000000000000000000 AND scale(cantidad_reintegrada)<=6))
 );
