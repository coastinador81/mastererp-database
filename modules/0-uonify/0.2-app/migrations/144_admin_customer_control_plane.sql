-- Binding comercial Uonify -> contexto MasterERP. No contiene credenciales AWS:
-- NEXUS conserva la conexión y aquí solo se guarda su referencia opaca.
CREATE TABLE IF NOT EXISTS admin_customer_control_bindings (
    customer_id text PRIMARY KEY CHECK(length(customer_id) BETWEEN 1 AND 128),
    tenant_id uuid NOT NULL,
    company_id uuid NOT NULL,
    status text NOT NULL DEFAULT 'active' CHECK(status IN ('active','suspended')),
    created_by uuid NOT NULL REFERENCES admin_users(id),
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE(tenant_id, company_id)
);

CREATE TABLE IF NOT EXISTS admin_customer_modules (
    customer_id text NOT NULL REFERENCES admin_customer_control_bindings(customer_id) ON DELETE CASCADE,
    module_code text NOT NULL CHECK(length(module_code) BETWEEN 1 AND 100),
    module_name text NOT NULL CHECK(length(module_name) BETWEEN 1 AND 150),
    contract_version integer NOT NULL DEFAULT 1 CHECK(contract_version > 0),
    status text NOT NULL CHECK(status IN ('CONTRACTED','ENTITLED','ACTIVE','SUSPENDED')),
    required boolean NOT NULL DEFAULT false,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY(customer_id, module_code)
);

CREATE TABLE IF NOT EXISTS admin_customer_installations (
    customer_id text NOT NULL REFERENCES admin_customer_control_bindings(customer_id) ON DELETE CASCADE,
    installation_id uuid NOT NULL,
    nexus_connection_ref text CHECK(nexus_connection_ref IS NULL OR length(nexus_connection_ref) BETWEEN 1 AND 300),
    account_label text CHECK(account_label IS NULL OR length(account_label) BETWEEN 1 AND 150),
    region text NOT NULL CHECK(region ~ '^[a-z]{2}(-gov)?-[a-z]+-[0-9]+$'),
    connection_status text NOT NULL DEFAULT 'ACTION_REQUIRED'
        CHECK(connection_status IN ('CONNECTED','ACTION_REQUIRED','DISCONNECTED')),
    checked_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY(customer_id, installation_id)
);
CREATE INDEX IF NOT EXISTS admin_customer_installations_customer
    ON admin_customer_installations(customer_id, created_at DESC);
