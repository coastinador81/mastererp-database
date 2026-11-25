BEGIN;
DO $$
DECLARE
 c jsonb := '{"variants":[{"key":"yellow","active":true},{"key":"hidden","active":false}],"original_presentation":{"key":"white","sku":"WHITE","price_delta":2}}';
BEGIN
 ASSERT ventas_digitales.checkout_variante(c,NULL)->>'key'='white';
 ASSERT ventas_digitales.checkout_variante(c,'white')->>'price_delta'='0';
 ASSERT ventas_digitales.checkout_variante(c,'yellow')->>'key'='yellow';
 ASSERT ventas_digitales.checkout_variante(c,'hidden') IS NULL;
 ASSERT ventas_digitales.checkout_variante(c,'unknown') IS NULL;
 ASSERT ventas_digitales.checkout_variante(c-'original_presentation',NULL) IS NULL;
END $$;

ROLLBACK;
