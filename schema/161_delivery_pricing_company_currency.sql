-- Reconcile legacy delivery pricing currencies with each company's canonical
-- base currency. Amounts, distances, method state and historical orders remain
-- unchanged; only pricing_rules[*].currency and optimistic-lock metadata move.
WITH corrected AS (
 SELECT method.id,jsonb_set(method.configuracion,'{pricing_rules}',jsonb_agg(
  CASE WHEN jsonb_typeof(item.value)='object'
   THEN jsonb_set(item.value,'{currency}',to_jsonb(upper(company.base_currency_code::text)),true)
   ELSE item.value END ORDER BY item.ordinality),false) configuration
 FROM transporte.metodos_entrega method
 JOIN organizacion.companies company
  ON (company.tenant_id,company.id)=(method.tenant_id,method.empresa_id)
 CROSS JOIN LATERAL jsonb_array_elements(CASE
  WHEN jsonb_typeof(method.configuracion->'pricing_rules')='array'
  THEN method.configuracion->'pricing_rules' ELSE '[]'::jsonb END)
  WITH ORDINALITY item(value,ordinality)
 WHERE EXISTS(
  SELECT 1 FROM jsonb_array_elements(CASE
   WHEN jsonb_typeof(method.configuracion->'pricing_rules')='array'
   THEN method.configuracion->'pricing_rules' ELSE '[]'::jsonb END) rule(value)
  WHERE jsonb_typeof(rule.value)='object'
   AND upper(COALESCE(rule.value->>'currency','')) IS DISTINCT FROM upper(company.base_currency_code::text))
 GROUP BY method.id,method.configuracion
)
UPDATE transporte.metodos_entrega method
SET configuracion=corrected.configuration,version=method.version+1,
 actualizado_en=transaction_timestamp()
FROM corrected WHERE method.id=corrected.id;

WITH corrected AS (
 SELECT publication.tenant_id,publication.empresa_id,publication.tienda_id,
  publication.metodo_id,publication.nodo_id,
  jsonb_set(publication.configuracion,'{pricing_rules}',jsonb_agg(
   CASE WHEN jsonb_typeof(item.value)='object'
    THEN jsonb_set(item.value,'{currency}',to_jsonb(upper(company.base_currency_code::text)),true)
    ELSE item.value END ORDER BY item.ordinality),false) configuration
 FROM ventas_digitales.tienda_metodos_entrega publication
 JOIN organizacion.companies company
  ON (company.tenant_id,company.id)=(publication.tenant_id,publication.empresa_id)
 CROSS JOIN LATERAL jsonb_array_elements(CASE
  WHEN jsonb_typeof(publication.configuracion->'pricing_rules')='array'
  THEN publication.configuracion->'pricing_rules' ELSE '[]'::jsonb END)
  WITH ORDINALITY item(value,ordinality)
 WHERE EXISTS(
  SELECT 1 FROM jsonb_array_elements(CASE
   WHEN jsonb_typeof(publication.configuracion->'pricing_rules')='array'
   THEN publication.configuracion->'pricing_rules' ELSE '[]'::jsonb END) rule(value)
  WHERE jsonb_typeof(rule.value)='object'
   AND upper(COALESCE(rule.value->>'currency','')) IS DISTINCT FROM upper(company.base_currency_code::text))
 GROUP BY publication.tenant_id,publication.empresa_id,publication.tienda_id,
  publication.metodo_id,publication.nodo_id,publication.configuracion
)
UPDATE ventas_digitales.tienda_metodos_entrega publication
SET configuracion=corrected.configuration,version=publication.version+1,
 actualizado_en=transaction_timestamp()
FROM corrected WHERE (publication.tenant_id,publication.empresa_id,publication.tienda_id,
 publication.metodo_id,publication.nodo_id)=(corrected.tenant_id,corrected.empresa_id,
 corrected.tienda_id,corrected.metodo_id,corrected.nodo_id);
