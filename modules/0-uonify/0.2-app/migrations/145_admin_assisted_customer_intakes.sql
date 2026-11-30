-- Alta comercial asistida. La identidad del cliente se crea únicamente cuando
-- la persona acepta el acceso; este registro nunca inventa un google_subject.
CREATE TABLE IF NOT EXISTS admin_customer_intakes (
    id uuid PRIMARY KEY,
    customer_ref text NOT NULL UNIQUE CHECK(customer_ref ~ '^acc_[a-z0-9]{12,40}$'),
    company_name text NOT NULL CHECK(length(company_name) BETWEEN 2 AND 150),
    owner_name text NOT NULL CHECK(length(owner_name) BETWEEN 2 AND 150),
    owner_email text NOT NULL CHECK(length(owner_email) BETWEEN 3 AND 254),
    country_code char(2) NOT NULL CHECK(country_code ~ '^[A-Z]{2}$'),
    base_currency_code char(3) NOT NULL CHECK(base_currency_code ~ '^[A-Z]{3}$'),
    timezone text NOT NULL CHECK(length(timezone) BETWEEN 1 AND 60),
    locale text NOT NULL CHECK(locale ~ '^[a-z]{2}-[A-Z]{2}$'),
    modules jsonb NOT NULL CHECK(jsonb_typeof(modules) = 'array' AND jsonb_array_length(modules) > 0),
    assessment jsonb NOT NULL CHECK(jsonb_typeof(assessment) = 'object'),
    recommended_profile text NOT NULL
        CHECK(recommended_profile IN ('STANDARD_SERVERLESS','SCALE_RELATIONAL')),
    recommendation_reasons jsonb NOT NULL
        CHECK(jsonb_typeof(recommendation_reasons) = 'array' AND jsonb_array_length(recommendation_reasons) > 0),
    status text NOT NULL DEFAULT 'ASSESSMENT_READY'
        CHECK(status IN ('ASSESSMENT_READY','PROVISIONING','ACTION_REQUIRED','READY','CANCELLED')),
    tenant_id uuid,
    company_id uuid,
    installation_id uuid,
    provisioning_error text,
    version integer NOT NULL DEFAULT 1 CHECK(version > 0),
    created_by uuid NOT NULL REFERENCES admin_users(id),
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS admin_customer_intakes_open_email
    ON admin_customer_intakes(lower(owner_email))
    WHERE status IN ('ASSESSMENT_READY','PROVISIONING','ACTION_REQUIRED','READY');
CREATE INDEX IF NOT EXISTS admin_customer_intakes_created
    ON admin_customer_intakes(created_at DESC);
