-- Dominio comercial solicitado durante el alta asistida. La activación DNS y
-- el certificado se ejecutan después; aquí solo se conserva la intención.
ALTER TABLE admin_customer_intakes
    ADD COLUMN storefront_domain text;

ALTER TABLE admin_customer_intakes
    ADD CONSTRAINT admin_customer_intakes_storefront_domain_format
    CHECK (
        storefront_domain IS NULL OR (
            length(storefront_domain) BETWEEN 4 AND 253
            AND storefront_domain = lower(storefront_domain)
            AND storefront_domain ~ '^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$'
        )
    );

CREATE UNIQUE INDEX admin_customer_intakes_storefront_domain_unique
    ON admin_customer_intakes(storefront_domain)
    WHERE storefront_domain IS NOT NULL AND status <> 'CANCELLED';
