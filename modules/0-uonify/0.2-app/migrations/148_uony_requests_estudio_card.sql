-- 148 · La tarjeta del Estudio se guarda con su turno (paso del dueño del 28-11-2026: el vídeo desde
-- texto en el chat escrito de Uony). Como product_proposal en la 068: una columna jsonb de
-- uony_requests, nula por defecto, que la API devuelve como estudioCard en la respuesta del turno y en
-- el historial, para que la tarjeta «Para crear» siga en el chat al recargar. La escribe el servidor
-- con la cotización del propio turno; el modelo no la escribe. El gasto solo lo abre el clic del
-- cliente en «Crear» (authorize y su confirmación client_explicit), que no pasa por esta columna.
--
-- Lo que se guarda llega tal cual al navegador (D-PROTECCIÓN): solo la tarjeta card-safe en español.
-- Por eso la columna admite solo la forma de la tarjeta plan del contrato del Estudio
-- (creative_estudio_card.py y estudioCard.ts de platform, con los topes de estudioCard.ts): ninguna
-- clave fuera de la lista en ningún nivel; el precio solo como importe en euros (maxEur) o null;
-- quoteId como uuid o null, y los dos juntos; y ningún sha256 (64 hex) ni ruta gs://, como _leak de
-- creative_estudio_agent_tools.py. La tarjeta va atada al hilo de su turno: threadId es ese hilo o su
-- hilo Estudio dedicado (estudio-clip: más el hilo). Las otras tarjetas del contrato (creating,
-- result, images y publish) no se guardan con el turno: su estado se lee por la cotización. Si un
-- turno tuviera que guardar otra, se amplía la función en una migración nueva, con su revisión.
-- Aditiva y solo hacia delante.

CREATE FUNCTION uony_estudio_card_valid(tarjeta jsonb, hilo text) RETURNS boolean
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
    clave text;
    nodo jsonb;
    elemento jsonb;
    etiqueta jsonb;
BEGIN
    IF tarjeta IS NULL THEN
        RETURN true;
    END IF;
    -- Un objeto con kind, threadId y title, y solo las claves de la tarjeta plan.
    IF jsonb_typeof(tarjeta) IS DISTINCT FROM 'object' THEN
        RETURN false;
    END IF;
    IF NOT tarjeta ?& ARRAY['kind', 'threadId', 'title']
       OR tarjeta - ARRAY['kind', 'threadId', 'title', 'version', 'meta', 'scenes', 'items',
                          'maxEur', 'payer', 'quoteId'] <> '{}'::jsonb THEN
        RETURN false;
    END IF;
    -- Ningún sha256 ni ruta gs://, ni en las claves ni en los valores.
    IF tarjeta::text ~ '[0-9A-Fa-f]{64}' OR strpos(lower(tarjeta::text), 'gs://') > 0 THEN
        RETURN false;
    END IF;
    IF tarjeta->>'kind' IS DISTINCT FROM 'plan' THEN
        RETURN false;
    END IF;
    IF (jsonb_typeof(tarjeta->'threadId') = 'string'
        AND tarjeta->>'threadId' IN (hilo, 'estudio-clip:' || hilo)
        AND tarjeta->>'threadId' ~ '^(estudio-clip:)?[A-Za-z0-9_-]{1,80}$') IS NOT TRUE THEN
        RETURN false;
    END IF;
    IF (jsonb_typeof(tarjeta->'title') = 'string'
        AND char_length(tarjeta->>'title') <= 160
        AND tarjeta->>'title' ~ '[^[:space:]]') IS NOT TRUE THEN
        RETURN false;
    END IF;
    IF tarjeta ? 'version'
       AND (jsonb_typeof(tarjeta->'version') = 'number'
            AND tarjeta->>'version' ~ '^(0|[1-9][0-9]{0,2})$') IS NOT TRUE THEN
        RETURN false;
    END IF;
    -- El precio, en euros como importe (el formato que pinta estudioCard.ts), y su cotización van
    -- juntos: sin precio, los dos son null o faltan, y «Crear» no se activa.
    IF tarjeta ? 'maxEur' AND tarjeta->'maxEur' <> 'null'::jsonb
       AND (jsonb_typeof(tarjeta->'maxEur') = 'string'
            AND tarjeta->>'maxEur' ~ '^[0-9]{1,6}([.,][0-9]{1,2})?$') IS NOT TRUE THEN
        RETURN false;
    END IF;
    IF tarjeta ? 'quoteId' AND tarjeta->'quoteId' <> 'null'::jsonb
       AND (jsonb_typeof(tarjeta->'quoteId') = 'string'
            AND tarjeta->>'quoteId' ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
           IS NOT TRUE THEN
        RETURN false;
    END IF;
    IF (COALESCE(tarjeta->'maxEur', 'null'::jsonb) = 'null'::jsonb)
       <> (COALESCE(tarjeta->'quoteId', 'null'::jsonb) = 'null'::jsonb) THEN
        RETURN false;
    END IF;
    IF tarjeta ? 'payer' AND tarjeta->'payer' <> '"customer_google_project"'::jsonb THEN
        RETURN false;
    END IF;
    -- meta: formato, escenas, duración, proporción, resolución y la etiqueta del motor, nunca su id.
    IF tarjeta ? 'meta' THEN
        nodo := tarjeta->'meta';
        IF jsonb_typeof(nodo) IS DISTINCT FROM 'object' THEN
            RETURN false;
        END IF;
        IF (nodo - ARRAY['format', 'scenes', 'durationSec', 'aspect', 'resolution', 'engineLabel']
                = '{}'::jsonb
            AND jsonb_typeof(nodo->'engineLabel') = 'string'
            AND char_length(nodo->>'engineLabel') <= 80
            AND nodo->>'engineLabel' ~ '[^[:space:]]') IS NOT TRUE THEN
            RETURN false;
        END IF;
        FOREACH clave IN ARRAY ARRAY['format', 'aspect', 'resolution'] LOOP
            IF nodo ? clave
               AND (jsonb_typeof(nodo->clave) = 'string'
                    AND char_length(nodo->>clave) <= 40
                    AND nodo->>clave ~ '[^[:space:]]') IS NOT TRUE THEN
                RETURN false;
            END IF;
        END LOOP;
        IF nodo ? 'scenes'
           AND (jsonb_typeof(nodo->'scenes') = 'number'
                AND nodo->>'scenes' ~ '^(0|[1-9][0-9]{0,2})$') IS NOT TRUE THEN
            RETURN false;
        END IF;
        IF nodo ? 'durationSec' THEN
            IF (jsonb_typeof(nodo->'durationSec') = 'number'
                AND nodo->>'durationSec' ~ '^[0-9]{1,4}([.][0-9]+)?$') IS NOT TRUE THEN
                RETURN false;
            END IF;
            IF (nodo->>'durationSec')::numeric > 3600 THEN
                RETURN false;
            END IF;
        END IF;
    END IF;
    -- scenes: hasta 20; en el vídeo desde texto, una con el resumen en español.
    IF tarjeta ? 'scenes' THEN
        IF jsonb_typeof(tarjeta->'scenes') IS DISTINCT FROM 'array' THEN
            RETURN false;
        END IF;
        IF jsonb_array_length(tarjeta->'scenes') > 20 THEN
            RETURN false;
        END IF;
        FOR elemento IN SELECT value FROM jsonb_array_elements(tarjeta->'scenes') LOOP
            IF jsonb_typeof(elemento) IS DISTINCT FROM 'object' THEN
                RETURN false;
            END IF;
            IF (elemento ?& ARRAY['index', 'title']
                AND elemento - ARRAY['index', 'title', 'subtitle', 'tags'] = '{}'::jsonb
                AND jsonb_typeof(elemento->'index') = 'number'
                AND elemento->>'index' ~ '^(0|[1-9][0-9]{0,2})$'
                AND jsonb_typeof(elemento->'title') = 'string'
                AND char_length(elemento->>'title') <= 120
                AND elemento->>'title' ~ '[^[:space:]]') IS NOT TRUE THEN
                RETURN false;
            END IF;
            IF elemento ? 'subtitle'
               AND (jsonb_typeof(elemento->'subtitle') = 'string'
                    AND char_length(elemento->>'subtitle') <= 200
                    AND elemento->>'subtitle' ~ '[^[:space:]]') IS NOT TRUE THEN
                RETURN false;
            END IF;
            IF elemento ? 'tags' THEN
                IF jsonb_typeof(elemento->'tags') IS DISTINCT FROM 'array' THEN
                    RETURN false;
                END IF;
                IF jsonb_array_length(elemento->'tags') > 8 THEN
                    RETURN false;
                END IF;
                FOR etiqueta IN SELECT value FROM jsonb_array_elements(elemento->'tags') LOOP
                    IF jsonb_typeof(etiqueta) IS DISTINCT FROM 'object' THEN
                        RETURN false;
                    END IF;
                    IF (etiqueta ?& ARRAY['type', 'label']
                        AND etiqueta - ARRAY['type', 'label'] = '{}'::jsonb
                        AND etiqueta->>'type' IN ('persona', 'producto', 'lugar', 'estilo')
                        AND jsonb_typeof(etiqueta->'label') = 'string'
                        AND char_length(etiqueta->>'label') <= 80
                        AND etiqueta->>'label' ~ '[^[:space:]]') IS NOT TRUE THEN
                        RETURN false;
                    END IF;
                END LOOP;
            END IF;
        END LOOP;
    END IF;
    -- items: el estado de cada clip; en el vídeo desde texto, uno en cola.
    IF tarjeta ? 'items' THEN
        IF jsonb_typeof(tarjeta->'items') IS DISTINCT FROM 'array' THEN
            RETURN false;
        END IF;
        IF jsonb_array_length(tarjeta->'items') > 20 THEN
            RETURN false;
        END IF;
        FOR elemento IN SELECT value FROM jsonb_array_elements(tarjeta->'items') LOOP
            IF jsonb_typeof(elemento) IS DISTINCT FROM 'object' THEN
                RETURN false;
            END IF;
            IF (elemento ?& ARRAY['index', 'title', 'state']
                AND elemento - ARRAY['index', 'title', 'subtitle', 'state', 'durationSec',
                                     'posterUrl', 'playUrl'] = '{}'::jsonb
                AND jsonb_typeof(elemento->'index') = 'number'
                AND elemento->>'index' ~ '^(0|[1-9][0-9]{0,2})$'
                AND jsonb_typeof(elemento->'title') = 'string'
                AND char_length(elemento->>'title') <= 120
                AND elemento->>'title' ~ '[^[:space:]]'
                AND elemento->>'state' IN ('enCola', 'creandose', 'lista', 'fallida', 'incierta',
                                           'entregando', 'entregaPendiente')) IS NOT TRUE THEN
                RETURN false;
            END IF;
            IF elemento ? 'subtitle'
               AND (jsonb_typeof(elemento->'subtitle') = 'string'
                    AND char_length(elemento->>'subtitle') <= 200
                    AND elemento->>'subtitle' ~ '[^[:space:]]') IS NOT TRUE THEN
                RETURN false;
            END IF;
            IF elemento ? 'durationSec' THEN
                IF (jsonb_typeof(elemento->'durationSec') = 'number'
                    AND elemento->>'durationSec' ~ '^[0-9]{1,4}([.][0-9]+)?$') IS NOT TRUE THEN
                    RETURN false;
                END IF;
                IF (elemento->>'durationSec')::numeric > 3600 THEN
                    RETURN false;
                END IF;
            END IF;
            FOREACH clave IN ARRAY ARRAY['posterUrl', 'playUrl'] LOOP
                IF elemento ? clave
                   AND (jsonb_typeof(elemento->clave) = 'string'
                        AND char_length(elemento->>clave) <= 2048
                        AND elemento->>clave ~ '^https://[^[:space:]]+$') IS NOT TRUE THEN
                    RETURN false;
                END IF;
            END LOOP;
        END LOOP;
    END IF;
    RETURN true;
END;
$$;

ALTER TABLE uony_requests ADD COLUMN estudio_card jsonb;
ALTER TABLE uony_requests ADD CONSTRAINT uony_estudio_card_allowed
    CHECK (estudio_card IS NULL OR uony_estudio_card_valid(estudio_card, thread_id) IS TRUE);

-- Comprobación al aplicar, que la cadena del puente ejecuta en cada PR: la función admite la tarjeta
-- del vídeo desde texto (con precio, sin precio y sin items) y una plan con todos los campos del
-- contrato, y rechaza fugas y formas fuera de él. Solo llama a la función: no escribe nada.
DO $comprobacion$
DECLARE
    hilo constant text := 'hilo-de-prueba';
    buena jsonb;
    completa jsonb;
    mala jsonb;
BEGIN
    buena := jsonb_build_object(
        'kind', 'plan', 'threadId', 'estudio-clip:' || hilo, 'title', 'Zorro en la nieve',
        'meta', jsonb_build_object('format', 'Vídeo rápido', 'scenes', 1, 'durationSec', 8,
                                   'aspect', '16:9', 'resolution', '720p',
                                   'engineLabel', 'Vídeo con IA de Google'),
        'scenes', jsonb_build_array(jsonb_build_object('index', 1, 'title',
            'Un zorro rojo cruza un bosque nevado al amanecer y se para a mirar a cámara.')),
        'items', jsonb_build_array(jsonb_build_object('index', 1, 'title', 'Clip', 'state', 'enCola')),
        'maxEur', '0.82', 'payer', 'customer_google_project',
        'quoteId', gen_random_uuid()::text);
    completa := buena || jsonb_build_object(
        'version', 2,
        'scenes', jsonb_build_array(jsonb_build_object(
            'index', 0, 'title', 'El bosque', 'subtitle', 'Al amanecer',
            'tags', jsonb_build_array(jsonb_build_object('type', 'lugar', 'label', 'Bosque nevado')))),
        'items', jsonb_build_array(jsonb_build_object(
            'index', 0, 'title', 'Clip', 'subtitle', 'Plano general', 'state', 'enCola',
            'durationSec', 7.5, 'posterUrl', 'https://drive.google.com/portada',
            'playUrl', 'https://drive.google.com/clip')));
    IF uony_estudio_card_valid(buena, hilo) IS NOT TRUE
       OR uony_estudio_card_valid(buena || '{"maxEur": null, "quoteId": null}'::jsonb, hilo) IS NOT TRUE
       OR uony_estudio_card_valid(buena - 'items'::text, hilo) IS NOT TRUE
       OR uony_estudio_card_valid(buena || jsonb_build_object('threadId', hilo), hilo) IS NOT TRUE
       OR uony_estudio_card_valid(completa, hilo) IS NOT TRUE
       OR uony_estudio_card_valid(NULL, hilo) IS NOT TRUE THEN
        RAISE EXCEPTION '148: la tarjeta del vídeo desde texto no pasa la comprobación de estudio_card';
    END IF;
    FOREACH mala IN ARRAY ARRAY[
        buena || '{"prompt": "A red fox trots across the snow"}'::jsonb,
        buena || '{"maxUsd": "0.80"}'::jsonb,
        buena || '{"maxEur": "0.80 USD"}'::jsonb,
        buena || '{"quoteId": null}'::jsonb,
        buena || '{"quoteId": "cotizacion-1"}'::jsonb,
        buena || '{"payer": "uonify"}'::jsonb,
        buena || '{"kind": "result"}'::jsonb,
        buena || '{"threadId": "estudio-clip:otro-hilo"}'::jsonb,
        buena || jsonb_build_object('title', repeat('ab12', 16)),
        buena || '{"title": "   "}'::jsonb,
        buena - 'title'::text,
        jsonb_set(buena, '{meta,model}', '"modelo-interno"'::jsonb),
        jsonb_set(buena, '{scenes,0,title}', '"gs://cubo/clip.mp4"'::jsonb),
        jsonb_set(buena, '{scenes,0,index}', '1.5'::jsonb),
        jsonb_set(buena, '{items,0,state}', '"creada"'::jsonb),
        jsonb_set(completa, '{scenes,0,tags,0,type}', '"marca"'::jsonb),
        jsonb_set(completa, '{items,0,playUrl}', '"http://drive.google.com/clip"'::jsonb),
        jsonb_set(completa, '{items,0,durationSec}', '3601'::jsonb),
        jsonb_build_array(buena)
    ] LOOP
        IF uony_estudio_card_valid(mala, hilo) IS NOT FALSE THEN
            RAISE EXCEPTION '148: la comprobación de estudio_card admite una tarjeta fuera del contrato';
        END IF;
    END LOOP;
END $comprobacion$;
