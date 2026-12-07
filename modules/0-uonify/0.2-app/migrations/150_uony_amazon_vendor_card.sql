-- 150 · Tarjeta de Amazon Vendor en la conversación con Uony (AMZ-11, revisión del PR 106 del 07-12-2026).
-- Uony ya puede mostrar la tarjeta de Seller ('amazon'); la de Vendor es un proveedor propio,
-- 'amazon-vendor', el mismo id que la entrada de Nexus. Mostrar la tarjeta no conecta, desconecta ni
-- concede permisos: el cliente decide en ella.
--
-- Definición vigente (143) más la tarjeta de Vendor. El tope sube de 6 a 7 con el proveedor nuevo,
-- como en 040 y 143: cada proveedor aparece una sola vez y solo con la acción 'manage'.
CREATE OR REPLACE FUNCTION uony_connection_actions_valid(actions jsonb) RETURNS boolean
LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE WHEN jsonb_typeof(actions) <> 'array' THEN false ELSE
        jsonb_array_length(actions) <= 7
        AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(actions) AS entry
            WHERE entry NOT IN ('{"provider":"amazon","action":"manage"}'::jsonb,
                '{"provider":"amazon-vendor","action":"manage"}'::jsonb,
                '{"provider":"cloud","action":"manage"}'::jsonb,
                '{"provider":"drive","action":"manage"}'::jsonb,
                '{"provider":"blender","action":"manage"}'::jsonb,
                '{"provider":"account","action":"manage"}'::jsonb,
                '{"provider":"erp","action":"manage"}'::jsonb))
        AND jsonb_array_length(actions) = (SELECT count(DISTINCT entry) FROM jsonb_array_elements(actions) AS entry)
    END;
$$;
