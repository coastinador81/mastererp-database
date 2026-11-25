-- Human control-plane mutations are owner-only and remain protected by RLS.
-- Deployment runs are written by the future provisioner role, not this API.
GRANT INSERT,UPDATE ON plataforma.customer_installations,plataforma.capacity_assessments,
 plataforma.resource_sets,plataforma.company_resource_bindings,plataforma.deployment_plans,
 plataforma.deployment_plan_approvals TO mastererp_app;

DO $$ DECLARE n text; BEGIN
 FOREACH n IN ARRAY ARRAY['customer_installations','capacity_assessments','resource_sets',
  'company_resource_bindings','deployment_plans','deployment_plan_approvals'] LOOP
  EXECUTE format('DROP POLICY IF EXISTS %I_owner_insert ON plataforma.%I',n,n);
  EXECUTE format('DROP POLICY IF EXISTS %I_owner_update ON plataforma.%I',n,n);
  EXECUTE format('CREATE POLICY %I_owner_insert ON plataforma.%I FOR INSERT TO mastererp_app WITH CHECK (plataforma.user_owns_current_tenant(tenant_id))',n,n);
  EXECUTE format('CREATE POLICY %I_owner_update ON plataforma.%I FOR UPDATE TO mastererp_app USING (plataforma.user_owns_current_tenant(tenant_id)) WITH CHECK (plataforma.user_owns_current_tenant(tenant_id))',n,n);
 END LOOP;
END $$;
