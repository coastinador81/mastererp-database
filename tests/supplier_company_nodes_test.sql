BEGIN;
INSERT INTO plataforma.roles(code,name) VALUES('qa-supplier-nodes-sql','Parties SQL fixture');
INSERT INTO plataforma.role_permissions(role_id,permission_code) SELECT r.id,p.code FROM plataforma.roles r CROSS JOIN plataforma.permissions p WHERE r.code='qa-supplier-nodes-sql' AND p.code IN ('administration.parties.read','administration.parties.write');
INSERT INTO plataforma.users(id,email,display_name) VALUES('00009101-0000-0000-0000-000000000001','qa-supplier-nodes-local@example.invalid','Supplier nodes test');
INSERT INTO plataforma.tenants(id,code,slug,name,status) VALUES('00009102-0000-0000-0000-000000000001','qa-supplier-nodes-local','qa-supplier-nodes-local','Supplier nodes test','active');
INSERT INTO plataforma.user_tenants(tenant_id,user_id,role_id,status)
 SELECT '00009102-0000-0000-0000-000000000001','00009101-0000-0000-0000-000000000001',id,'active' FROM plataforma.roles WHERE code='qa-supplier-nodes-sql';
INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status)
 SELECT '00009102-0000-0000-0000-000000000001',id,'active' FROM plataforma.modules WHERE code='erp.finance';
INSERT INTO organizacion.companies(id,tenant_id,legal_name,country_code,base_currency_code,timezone)
 VALUES('00009103-0000-0000-0000-000000000001','00009102-0000-0000-0000-000000000001','Supplier nodes test','US','USD','UTC');
SELECT set_config('app.current_user_id','00009101-0000-0000-0000-000000000001',true),
 set_config('app.current_tenant_id','00009102-0000-0000-0000-000000000001',true),
 set_config('app.current_operation','administration.cliente.create',true),
 set_config('app.correlation_id','00009104-0000-0000-0000-000000000001',true);

SELECT set_config('app.current_company_id','00009103-0000-0000-0000-000000000001',true);
INSERT INTO organizacion.branches(id,tenant_id,company_id,code,name,branch_type,country_code)
SELECT ('00009105-0000-0000-0000-'||lpad(n::text,12,'0'))::uuid,
 '00009102-0000-0000-0000-000000000001','00009103-0000-0000-0000-000000000001',
 'qa-node-'||n,'QA supplier node '||n,'store','US' FROM generate_series(1,3) n;
INSERT INTO operaciones.nodos(id,tenant_id,empresa_id,estado,creado_por)
SELECT id,tenant_id,company_id,CASE WHEN code='qa-node-3' THEN 'PAUSED' ELSE 'ACTIVE' END,
 '00009101-0000-0000-0000-000000000001' FROM organizacion.branches
 WHERE tenant_id='00009102-0000-0000-0000-000000000001';
SET LOCAL ROLE mastererp_app;
DO $$
DECLARE supplier uuid; data jsonb; revision bigint; denied boolean;
 company uuid:='00009103-0000-0000-0000-000000000001';
 a jsonb:='["00009105-0000-0000-0000-000000000001"]';
 selected_nodes jsonb:='["00009105-0000-0000-0000-000000000001","00009105-0000-0000-0000-000000000002"]';
BEGIN
 IF current_user<>'mastererp_app' THEN RAISE EXCEPTION 'Wrong effective role'; END IF;
 PERFORM set_config('app.current_operation','administration.proveedor.create',true);
 data:=administracion.party_write(company,'proveedor','create',NULL,'QA-NODES','QA supplier nodes',NULL,'qa-provider');
 supplier:=(data->>'id')::uuid;
 data:=administracion.proveedor_nodos_guardar(company,supplier,a,NULL,'qa-nodes','{"00009105-0000-0000-0000-000000000001":1}');
 IF jsonb_array_length(data->'nodo_ids')<>1 THEN RAISE EXCEPTION 'Single node not saved'; END IF;
 IF administracion.proveedor_nodos_guardar(company,supplier,a,NULL,'qa-nodes','{"00009105-0000-0000-0000-000000000001":1}')<>data THEN RAISE EXCEPTION 'Replay changed nodes'; END IF;
 denied:=false;
 BEGIN PERFORM administracion.proveedor_nodos_guardar(company,supplier,selected_nodes,NULL,'qa-nodes','{"00009105-0000-0000-0000-000000000001":1,"00009105-0000-0000-0000-000000000002":4}');
 EXCEPTION WHEN unique_violation THEN denied:=true; END;
 IF NOT denied THEN RAISE EXCEPTION 'Changed replay accepted'; END IF;
 revision:=(data->>'nodos_version')::bigint;
 PERFORM set_config('app.current_operation','administration.proveedor.update',true);
 denied:=false;
 BEGIN PERFORM administracion.proveedor_nodos_guardar(company,supplier,'[]',revision,NULL);
 EXCEPTION WHEN invalid_parameter_value THEN denied:=true; END;
 IF NOT denied THEN RAISE EXCEPTION 'Empty nodes accepted'; END IF;
 denied:=false;
 BEGIN PERFORM administracion.proveedor_nodos_guardar(company,supplier,'["00009105-0000-0000-0000-000000000003"]',revision,NULL,'{"00009105-0000-0000-0000-000000000003":2}');
 EXCEPTION WHEN insufficient_privilege THEN denied:=true; END;
 IF NOT denied THEN RAISE EXCEPTION 'Inactive node accepted'; END IF;
 data:=administracion.proveedor_nodos_guardar(company,supplier,selected_nodes,revision,NULL,'{"00009105-0000-0000-0000-000000000001":1,"00009105-0000-0000-0000-000000000002":4}');
 IF jsonb_array_length(data->'nodo_ids')<>2 THEN RAISE EXCEPTION 'Multiple nodes not saved'; END IF;
 denied:=false;
 BEGIN PERFORM administracion.proveedor_nodos_guardar(company,supplier,a,revision,NULL,'{"00009105-0000-0000-0000-000000000001":1}');
 EXCEPTION WHEN serialization_failure THEN denied:=true; END;
 IF NOT denied THEN RAISE EXCEPTION 'Stale node update accepted'; END IF;
 IF jsonb_array_length(administracion.proveedor_nodos_leer(company,supplier)->'nodo_ids')<>2 THEN RAISE EXCEPTION 'Failed update changed assignments'; END IF;
 PERFORM set_config('app.current_company_id','',true);
 denied:=false;
 BEGIN PERFORM administracion.proveedor_nodos_leer(company,supplier);
 EXCEPTION WHEN insufficient_privilege THEN denied:=true; END;
 IF NOT denied THEN RAISE EXCEPTION 'Missing company context accepted'; END IF;
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
