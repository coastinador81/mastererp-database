BEGIN;
DO $$
BEGIN
 IF EXISTS(
  SELECT 1 FROM transporte.metodos_entrega method
  JOIN organizacion.companies company
   ON (company.tenant_id,company.id)=(method.tenant_id,method.empresa_id)
  CROSS JOIN LATERAL jsonb_array_elements(
   CASE WHEN jsonb_typeof(method.configuracion->'pricing_rules')='array'
    THEN method.configuracion->'pricing_rules' ELSE '[]'::jsonb END) rule(value)
  WHERE jsonb_typeof(rule.value)='object'
   AND upper(COALESCE(rule.value->>'currency','')) IS DISTINCT FROM upper(company.base_currency_code::text)
 ) THEN RAISE EXCEPTION 'Delivery method pricing currency differs from company base currency';END IF;
 IF EXISTS(
  SELECT 1 FROM ventas_digitales.tienda_metodos_entrega publication
  JOIN organizacion.companies company
   ON (company.tenant_id,company.id)=(publication.tenant_id,publication.empresa_id)
  CROSS JOIN LATERAL jsonb_array_elements(
   CASE WHEN jsonb_typeof(publication.configuracion->'pricing_rules')='array'
    THEN publication.configuracion->'pricing_rules' ELSE '[]'::jsonb END) rule(value)
  WHERE jsonb_typeof(rule.value)='object'
   AND upper(COALESCE(rule.value->>'currency','')) IS DISTINCT FROM upper(company.base_currency_code::text)
 ) THEN RAISE EXCEPTION 'Store delivery override currency differs from company base currency';END IF;
END $$;
ROLLBACK;
