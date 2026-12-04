-- 149 · Conexión Amazon Vendor (proveedor directo) en Nexus, solo de lectura (AMZ-11, encargo del
-- dueño del 04-12-2026). Misma app de Amazon y mismo retorno OAuth que Seller (016), pero cada
-- autorización emite su propia llave: la de Seller no abre la cuenta Vendor. Por eso la llave Vendor
-- va en su propia tabla y amazon_connections no cambia: el flujo Seller sigue igual.
--
-- Una conexión Vendor por cuenta de Uonify y un grupo Vendor por conexión, como Seller: cambiar de
-- grupo exige desconectar antes. Se guarda solo el refresh cifrado con la encryption-key del servidor;
-- nunca access tokens. El identificador del grupo es el selling_partner_id que Amazon devuelve en el
-- retorno; su formato real se comprueba en la primera autorización (V2).
--
-- partner dice a qué tabla va cada intento OAuth; los intentos que ya existen son de Seller. El inicio
-- desde Amazon (amazon_oauth_intents) sigue siendo solo de Seller hasta verificar el dominio real de
-- Vendor Central. Aditiva y solo hacia delante.

CREATE TABLE IF NOT EXISTS amazon_vendor_connections (
    user_id uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    vendor_group_id text NOT NULL UNIQUE,
    refresh_encrypted text NOT NULL,
    connected_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE amazon_oauth_attempts
    ADD COLUMN IF NOT EXISTS partner text NOT NULL DEFAULT 'seller'
    CONSTRAINT amazon_oauth_attempts_partner_check CHECK (partner IN ('seller', 'vendor'));
