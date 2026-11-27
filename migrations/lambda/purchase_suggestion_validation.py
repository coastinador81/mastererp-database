"""Bounded DEV HTTP fixture; reuses a synthetic QA identity, never customer data."""
import re
from pathlib import Path
from uuid import uuid4, uuid5, NAMESPACE_URL
from dev_validation import _dev_guard


def execute(c, event, context):
    _dev_guard(context)
    run, identity, operation = event.get('run',''), event.get('identity_run',''), event.get('operation')
    if not re.fullmatch(r'qa-suggestions-http-[0-9a-f]{12}',run) or not re.fullmatch(r'qa-identity-[0-9a-f]{12}',identity):
        raise ValueError('Identified synthetic fixture required')
    if operation not in ('prepare','inspect','archive'):
        raise ValueError('Unsupported fixture operation')
    rows=c.run("SELECT id::text FROM plataforma.users WHERE email=:email AND status='active'",email=identity+'-admin-a@example.invalid')
    if len(rows)!=1: raise ValueError('Existing synthetic actor required')
    actor=rows[0][0]
    ids={suffix:str(uuid5(NAMESPACE_URL,run+suffix)) for suffix in ('tenant','company','node','supplier','product','second_product','role')}
    text=(Path(__file__).parent/'sql/finance_purchase_suggestions_test.sql').read_text()
    setup=text[text.index('INSERT INTO plataforma.roles'):text.index('CREATE FUNCTION pg_temp.suggestion_reject')]
    setup=re.sub(r'INSERT INTO plataforma.users.*?;\s*','',setup,count=1,flags=re.S)
    for old,new in [('00011401',actor),('00011402',ids['tenant']),('00011403',ids['company']),('00011404',ids['node']),('00011405',ids['supplier']),('00011406',ids['product'])]:
        setup=setup.replace(old+'-0000-0000-0000-000000000001',new)
    setup=setup.replace('qa-purchase-suggestions-114',run).replace('qa-suggestions-114',run)
    setup=setup.replace("'administration.purchases.approve')", "'administration.purchases.approve','catalog.products.read','catalog.suppliers.read','catalog.master.read','operations.nodes.read')")
    c.run('BEGIN')
    try:
        c.run('SELECT pg_advisory_xact_lock(hashtextextended(:run,0))',run=run)
        found=c.run('SELECT code FROM plataforma.tenants WHERE id=:id',id=ids['tenant'])
        if found and found[0][0]!=run: raise ValueError('Fixture ownership mismatch')
        if operation=='prepare' and not found:
            c.run(setup)
            c.run("""INSERT INTO catalogo.productos(id,tenant_id,codigo,nombre,precio,atributos,creado_por)
                VALUES(:id,:tenant,'QA-SUG-P2','QA second suggestion product',99,
                '{"cost_price":"5","pricing_currency":"USD"}',:actor)""",
                id=ids['second_product'],tenant=ids['tenant'],actor=actor)
            c.run("""INSERT INTO catalogo.producto_proveedores(tenant_id,producto_id,tercero_id)
                VALUES(:tenant,:product,:supplier)""",tenant=ids['tenant'],product=ids['second_product'],supplier=ids['supplier'])
            c.run("INSERT INTO plataforma.tenant_modules(tenant_id,module_id,status) SELECT :tenant,id,'active' FROM plataforma.modules WHERE code IN ('erp.catalog','erp.operations') ON CONFLICT DO NOTHING",tenant=ids['tenant'])
        if not c.run('SELECT 1 FROM plataforma.tenants WHERE id=:id AND code=:code',id=ids['tenant'],code=run):
            raise ValueError('Fixture absent')
        if operation=='archive':
            c.run("UPDATE plataforma.tenants SET status='suspended' WHERE id=:id AND code=:code",id=ids['tenant'],code=run)
        counts={}
        for table in ('sugerencias_compra','documentos'):
            counts[table]=c.run('SELECT count(*) FROM administracion.'+table+' WHERE tenant_id=:tenant',tenant=ids['tenant'])[0][0]
        counts['audit']=c.run('SELECT count(*) FROM auditoria.events WHERE tenant_id=:tenant AND correlation_id IS NOT NULL',tenant=ids['tenant'])[0][0]
        c.run('SET CONSTRAINTS ALL IMMEDIATE');c.run('COMMIT')
        return {'status':'succeeded','operation':operation,**ids,'counts':counts,'fixture_only':True}
    except Exception:
        c.run('ROLLBACK');raise
