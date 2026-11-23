BEGIN;
INSERT INTO plataforma.roles(code,name) VALUES('qa-storefront-reclaim','QA Storefront Reclaim');
INSERT INTO plataforma.role_permissions(role_id,permission_code)
 SELECT r.id,p.code FROM plataforma.roles r CROSS JOIN plataforma.permissions p
 WHERE r.code='qa-storefront-reclaim' AND p.code='digital_sales.ecommerce.write';
INSERT INTO plataforma.users(id,email,display_name) VALUES
 ('00008200-0000-0000-0000-000000000001','owner82@example.invalid','Owner 82');
INSERT INTO plataforma.tenants(id,code,slug,name,status) VALUES
 ('00008200-0000-0000-0000-000000000002','qa-reclaim-82','qa-reclaim-82','QA Reclaim 82','active');
SELECT set_config('app.current_user_id','00008200-0000-0000-0000-000000000001',true),
 set_config('app.current_tenant_id','00008200-0000-0000-0000-000000000002',true),
 set_config('app.correlation_id','00008200-0000-0000-0000-000000000099',true);
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
 SELECT '00008200-0000-0000-0000-000000000002','00008200-0000-0000-0000-000000000001',id,'active'
 FROM plataforma.roles WHERE code='qa-storefront-reclaim';
INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status)
 SELECT '00008200-0000-0000-0000-000000000002',id,'active' FROM plataforma.modules
 WHERE code='digital_sales.ecommerce';
INSERT INTO catalogo.monedas(codigo,nombre,decimales) VALUES('QZR','QA Reclaim',2);
INSERT INTO organizacion.companies(id,tenant_id,legal_name,country_code,base_currency_code,timezone)
 VALUES('00008200-0000-0000-0000-000000000003','00008200-0000-0000-0000-000000000002','QA Reclaim','VE','QZR','UTC');
INSERT INTO organizacion.branches(id,tenant_id,company_id,code,name,branch_type,country_code,status)
 VALUES('00008200-0000-0000-0000-000000000004','00008200-0000-0000-0000-000000000002','00008200-0000-0000-0000-000000000003','QA82','QA Node 82','warehouse','VE','active');
INSERT INTO operaciones.nodos(tenant_id,empresa_id,id,creado_por,estado,acepta_pedidos)
 VALUES('00008200-0000-0000-0000-000000000002','00008200-0000-0000-0000-000000000003','00008200-0000-0000-0000-000000000004','00008200-0000-0000-0000-000000000001','ACTIVE',true);
INSERT INTO ventas_digitales.tiendas(id,tenant_id,empresa_id,nodo_id,dominio,nombre,estado,creado_por)
 VALUES('00008200-0000-0000-0000-000000000005','00008200-0000-0000-0000-000000000002','00008200-0000-0000-0000-000000000003','00008200-0000-0000-0000-000000000004','qa82.example.invalid','QA Store 82','ACTIVE','00008200-0000-0000-0000-000000000001');
INSERT INTO catalogo.terceros(id,tenant_id,codigo,nombre) VALUES
 ('00008200-0000-0000-0000-000000000006','00008200-0000-0000-0000-000000000002','HIST-82','Historical Customer 82'),
 ('00008200-0000-0000-0000-000000000007','00008200-0000-0000-0000-000000000002','HIST-82-B','Historical Customer 82 B');
INSERT INTO catalogo.roles_tercero(tenant_id,tercero_id,rol) VALUES
 ('00008200-0000-0000-0000-000000000002','00008200-0000-0000-0000-000000000006','cliente'),
 ('00008200-0000-0000-0000-000000000002','00008200-0000-0000-0000-000000000007','cliente');
INSERT INTO administracion.perfiles_tercero(tenant_id,empresa_id,tercero_id,rol,creado_por) VALUES
 ('00008200-0000-0000-0000-000000000002','00008200-0000-0000-0000-000000000003','00008200-0000-0000-0000-000000000006','cliente','00008200-0000-0000-0000-000000000001'),
 ('00008200-0000-0000-0000-000000000002','00008200-0000-0000-0000-000000000003','00008200-0000-0000-0000-000000000007','cliente','00008200-0000-0000-0000-000000000001');
INSERT INTO catalogo.productos(id,tenant_id,codigo,nombre,precio,estado)
 VALUES('00008200-0000-0000-0000-000000000008','00008200-0000-0000-0000-000000000002','P82','Product 82',5,'ACTIVE');
INSERT INTO catalogo.inventarios(tenant_id,empresa_id,nodo_id,producto_id,existencia,actualizado_por)
 VALUES('00008200-0000-0000-0000-000000000002','00008200-0000-0000-0000-000000000003','00008200-0000-0000-0000-000000000004','00008200-0000-0000-0000-000000000008',10,'00008200-0000-0000-0000-000000000001');
CREATE TEMP TABLE qa82_reclaim(provisional uuid);
GRANT SELECT,INSERT ON qa82_reclaim TO mastererp_app;

SET LOCAL ROLE mastererp_app;
DO $$
DECLARE invitation jsonb;raw_token text:='legacy82-token-0123456789abcdef0123456789';
BEGIN
 PERFORM set_config('app.current_operation','digital_sales.storefront.invitation.create',true);
 invitation:=ventas_digitales.cliente_invitacion_crear('00008200-0000-0000-0000-000000000003','00008200-0000-0000-0000-000000000005',
  '00008200-0000-0000-0000-000000000006',encode(digest(convert_to(raw_token,'UTF8'),'sha256'),'hex'),transaction_timestamp()+interval '1 day');
 PERFORM set_config('app.current_operation','digital_sales.storefront.identity.claim',true);
 PERFORM ventas_digitales.cliente_identidad_reclamar('https://issuer.example.invalid','legacy-sub-82','legacy82@example.invalid','Historical Customer 82',raw_token);
 PERFORM set_config('app.current_operation','digital_sales.storefront.checkout',true);
 PERFORM ventas_digitales.checkout_crear('https://issuer.example.invalid','legacy-sub-82','qa82.example.invalid',
  '[{"product_id":"00008200-0000-0000-0000-000000000008","quantity":1}]','{"address":"QA address","latitude":10.48,"longitude":-66.9}',
  'realtime','{"method":"cash"}','qa-reclaim-historical-order-82','00008200-0000-0000-0000-000000000004');
END $$;
RESET ROLE;
DELETE FROM ventas_digitales.cliente_identidades WHERE tenant_id='00008200-0000-0000-0000-000000000002' AND cliente_id='00008200-0000-0000-0000-000000000006';
DO $$ BEGIN
 IF (SELECT count(*) FROM operaciones.pedidos WHERE tenant_id='00008200-0000-0000-0000-000000000002'
  AND empresa_id='00008200-0000-0000-0000-000000000003' AND cliente_id='00008200-0000-0000-0000-000000000006')<>1 THEN
  RAISE EXCEPTION 'Expected historical customer order missing';END IF;
END $$;

SET LOCAL ROLE mastererp_app;
DO $$
DECLARE registered jsonb;invitation jsonb;claimed jsonb;profile jsonb;orders jsonb;provisional uuid;
 raw_token text:='current82-token-0123456789abcdef01234567';
BEGIN
 PERFORM set_config('app.current_operation','digital_sales.storefront.identity.register',true);
 registered:=ventas_digitales.cliente_identidad_registrar('https://issuer.example.invalid','current-sub-82','current82@example.invalid','Current Customer 82','qa82.example.invalid');
 provisional:=(registered->>'customer_id')::uuid;
 PERFORM set_config('app.current_user_id','00008200-0000-0000-0000-000000000001',true);
 PERFORM set_config('app.current_operation','digital_sales.storefront.invitation.create',true);
 invitation:=ventas_digitales.cliente_invitacion_crear('00008200-0000-0000-0000-000000000003','00008200-0000-0000-0000-000000000005',
  '00008200-0000-0000-0000-000000000006',encode(digest(convert_to(raw_token,'UTF8'),'sha256'),'hex'),transaction_timestamp()+interval '1 day');
 PERFORM set_config('app.current_operation','digital_sales.storefront.identity.claim',true);
 claimed:=ventas_digitales.cliente_identidad_reclamar('https://issuer.example.invalid','current-sub-82','current82@example.invalid','Current Customer 82',raw_token);
 IF claimed->>'customer_id'<>'00008200-0000-0000-0000-000000000006' OR (claimed->>'previous_customer_id')::uuid<>provisional
  OR (claimed->>'relinked')::boolean IS NOT TRUE THEN RAISE EXCEPTION 'Explicit reclaim mismatch';END IF;
 PERFORM set_config('app.current_operation','digital_sales.storefront.customer.read',true);
 profile:=ventas_digitales.cliente_portal_leer('https://issuer.example.invalid','current-sub-82','qa82.example.invalid','profile');
 orders:=ventas_digitales.cliente_portal_leer('https://issuer.example.invalid','current-sub-82','qa82.example.invalid','orders',NULL,100);
 IF profile->>'id'<>'00008200-0000-0000-0000-000000000006' THEN
  RAISE EXCEPTION 'Effective customer profile mismatch';END IF;
 IF jsonb_array_length(orders)<>1 OR orders->0->>'customer_id' IS NOT NULL OR orders->0->>'number' IS NULL THEN
  RAISE EXCEPTION 'Claimed customer orders were not isolated';END IF;
 INSERT INTO qa82_reclaim VALUES(provisional);
END $$;
RESET ROLE;
DO $$
DECLARE provisional uuid:=(SELECT q.provisional FROM qa82_reclaim q);
BEGIN
 IF EXISTS(SELECT 1 FROM ventas_digitales.cliente_identidades WHERE tenant_id='00008200-0000-0000-0000-000000000002'
  AND empresa_id='00008200-0000-0000-0000-000000000003' AND cliente_id=provisional) THEN
  RAISE EXCEPTION 'Provisional identity link remains';END IF;
 IF NOT EXISTS(SELECT 1 FROM auditoria.events WHERE tenant_id='00008200-0000-0000-0000-000000000002'
  AND action='digital_sales.storefront.identity.claim' AND entity_id='00008200-0000-0000-0000-000000000006'
  AND metadata->>'previous_customer_id'=provisional::text AND (metadata->>'relinked')::boolean) THEN
  RAISE EXCEPTION 'Reclaim audit evidence missing';END IF;
END $$;

CREATE TEMP TABLE qa82_values(provisional uuid,raw_token text);
GRANT SELECT,INSERT ON qa82_values TO mastererp_app;
SET LOCAL ROLE mastererp_app;
DO $$
DECLARE registered jsonb;raw_token text:='blocked82-token-0123456789abcdef0123456';
BEGIN
 PERFORM set_config('app.current_operation','digital_sales.storefront.identity.register',true);
 registered:=ventas_digitales.cliente_identidad_registrar('https://issuer.example.invalid','blocked-sub-82','blocked82@example.invalid','Blocked Customer 82','qa82.example.invalid');
 INSERT INTO qa82_values VALUES((registered->>'customer_id')::uuid,raw_token);
END $$;
RESET ROLE;
INSERT INTO ventas_digitales.cliente_metodos_pago(tenant_id,empresa_id,cliente_id,metodo,banco_codigo,documento,telefono)
 SELECT '00008200-0000-0000-0000-000000000002','00008200-0000-0000-0000-000000000003',provisional,'mobile','0102','V12345678','04121234567' FROM qa82_values;
SET LOCAL ROLE mastererp_app;
DO $$
DECLARE raw_token text:=(SELECT q.raw_token FROM qa82_values q);failed boolean:=false;
BEGIN
 PERFORM set_config('app.current_user_id','00008200-0000-0000-0000-000000000001',true);
 PERFORM set_config('app.current_operation','digital_sales.storefront.invitation.create',true);
 PERFORM ventas_digitales.cliente_invitacion_crear('00008200-0000-0000-0000-000000000003','00008200-0000-0000-0000-000000000005',
  '00008200-0000-0000-0000-000000000007',encode(digest(convert_to(raw_token,'UTF8'),'sha256'),'hex'),transaction_timestamp()+interval '1 day');
 PERFORM set_config('app.current_operation','digital_sales.storefront.identity.claim',true);
 BEGIN
  PERFORM ventas_digitales.cliente_identidad_reclamar('https://issuer.example.invalid','blocked-sub-82','blocked82@example.invalid','Blocked Customer 82',raw_token);
 EXCEPTION WHEN unique_violation THEN failed:=true;END;
 IF NOT failed THEN RAISE EXCEPTION 'Reclaim with customer data was accepted';END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM ventas_digitales.cliente_identidades i JOIN qa82_values q ON q.provisional=i.cliente_id
  WHERE i.tenant_id='00008200-0000-0000-0000-000000000002' AND i.empresa_id='00008200-0000-0000-0000-000000000003') THEN
  RAISE EXCEPTION 'Rejected reclaim changed the existing link';END IF;
END $$;
ROLLBACK;
