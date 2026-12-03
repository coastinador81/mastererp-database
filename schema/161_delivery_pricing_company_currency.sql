-- Reconcile legacy delivery pricing currencies with each company's canonical
-- base currency. Amounts, distances, method state and historical orders remain
-- unchanged; only pricing_rules[*].currency and optimistic-lock metadata move.
UPDATE transporte.metodos_entrega method
SET configuracion=jsonb_set(method.configuracion,'{pricing_rules}',fixed.rules,false),
 version=method.version+1,actualizado_en=transaction_timestamp()
FROM organizacion.companies company
CROSS JOIN LATERAL (
 SELECT jsonb_agg(
  CASE WHEN jsonb_typeof(item.value)='object'
   THEN jsonb_set(item.value,'{currency}',to_jsonb(upper(company.base_currency_code::text)),true)
   ELSE item.value END ORDER BY item.ordinality) rules
 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(method.configuracion->'pricing_rules')='array'
  THEN method.configuracion->'pricing_rules' ELSE '[]'::jsonb END) WITH ORDINALITY item(value,ordinality)
) fixed
WHERE (method.tenant_id,method.empresa_id)=(company.tenant_id,company.id)
 AND jsonb_typeof(method.configuracion->'pricing_rules')='array'
 AND EXISTS(
  SELECT 1 FROM jsonb_array_elements(method.configuracion->'pricing_rules') rule(value)
  WHERE jsonb_typeof(rule.value)='object'
   AND upper(COALESCE(rule.value->>'currency','')) IS DISTINCT FROM upper(company.base_currency_code::text));

UPDATE ventas_digitales.tienda_metodos_entrega publication
SET configuracion=jsonb_set(publication.configuracion,'{pricing_rules}',fixed.rules,false),
 version=publication.version+1,actualizado_en=transaction_timestamp()
FROM organizacion.companies company
CROSS JOIN LATERAL (
 SELECT jsonb_agg(
  CASE WHEN jsonb_typeof(item.value)='object'
   THEN jsonb_set(item.value,'{currency}',to_jsonb(upper(company.base_currency_code::text)),true)
   ELSE item.value END ORDER BY item.ordinality) rules
 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(publication.configuracion->'pricing_rules')='array'
  THEN publication.configuracion->'pricing_rules' ELSE '[]'::jsonb END) WITH ORDINALITY item(value,ordinality)
) fixed
WHERE (publication.tenant_id,publication.empresa_id)=(company.tenant_id,company.id)
 AND jsonb_typeof(publication.configuracion->'pricing_rules')='array'
 AND EXISTS(
  SELECT 1 FROM jsonb_array_elements(publication.configuracion->'pricing_rules') rule(value)
  WHERE jsonb_typeof(rule.value)='object'
   AND upper(COALESCE(rule.value->>'currency','')) IS DISTINCT FROM upper(company.base_currency_code::text));
