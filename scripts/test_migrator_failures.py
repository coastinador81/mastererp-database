"""Local fault injection: fail closed and report which schema commits survived."""
import base64,hashlib,importlib.util,tempfile,unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import MagicMock,patch
spec=importlib.util.spec_from_file_location('migrator',Path(__file__).resolve().parents[1]/'migrations/lambda/handler.py')
module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
class FailureTests(unittest.TestCase):
    def test_operations_batch_includes_order_node_filter(self):
        schema=module.operations_model_schema(module.SCHEMA_FILES)
        self.assertEqual(schema[schema.index('084_operations_orders_node_filter.sql')+1],
                         '085_finance_payment_reference_conflicts.sql')

    def test_rollback_fixture_isolated_with_savepoint(self):
        connection=MagicMock()
        with tempfile.TemporaryDirectory() as directory:
            fixture=Path(directory)/'fixture.sql';fixture.write_text('BEGIN;SELECT 1;ROLLBACK;')
            module.run_rollback_fixture(connection,fixture)
        self.assertEqual([call.args[0] for call in connection.run.call_args_list],[
            'SAVEPOINT rollback_fixture','SELECT 1;','SET CONSTRAINTS ALL IMMEDIATE',
            'ROLLBACK TO SAVEPOINT rollback_fixture','RESET ROLE','RELEASE SAVEPOINT rollback_fixture'])

    def test_rollback_fixture_recovers_before_propagating_failure(self):
        connection=MagicMock();failure=RuntimeError('fixture failed')
        connection.run.side_effect=[None,failure,None,None,None]
        with tempfile.TemporaryDirectory() as directory:
            fixture=Path(directory)/'fixture.sql';fixture.write_text('BEGIN;BROKEN;ROLLBACK;')
            with self.assertRaises(RuntimeError):module.run_rollback_fixture(connection,fixture)
        self.assertEqual([call.args[0] for call in connection.run.call_args_list][-3:],[
            'ROLLBACK TO SAVEPOINT rollback_fixture','RESET ROLE','RELEASE SAVEPOINT rollback_fixture'])

    def test_phase6_accepts_only_exact_reviewed_artifact(self):
        body=b"\\set ON_ERROR_STOP on\nSELECT 1;\n"
        digest=hashlib.sha256(body).hexdigest();connection=MagicMock()
        event={'source_sha256':module.PHASE6_SOURCE_SHA256,
               'artifacts':{'test':base64.b64encode(body).decode()}}
        with patch.object(module,'PHASE6_ARTIFACTS',(('test',digest),)),patch.dict(module.os.environ,{'ENVIRONMENT':'dev','DB_NAME':'mastererp'}):
            result=module._apply_phase6(connection,event,'correlation')
        self.assertEqual(result['status'],'succeeded')
        connection.run.assert_called_once_with('SELECT 1;')

    def test_phase6_rejects_direct_dml_even_with_matching_hash(self):
        body=b"INSERT INTO forbidden VALUES (1);"
        digest=hashlib.sha256(body).hexdigest();connection=MagicMock()
        event={'source_sha256':module.PHASE6_SOURCE_SHA256,
               'artifacts':{'test':base64.b64encode(body).decode()}}
        with patch.object(module,'PHASE6_ARTIFACTS',(('test',digest),)),patch.dict(module.os.environ,{'ENVIRONMENT':'dev','DB_NAME':'mastererp'}):
            with self.assertRaises(RuntimeError):module._apply_phase6(connection,event,'correlation')
        self.assertTrue(any(call.args[0]=='ROLLBACK' for call in connection.run.call_args_list))

    def test_phase6_reports_only_allowlisted_database_reason(self):
        body=b"SELECT 1;";digest=hashlib.sha256(body).hexdigest();connection=MagicMock()
        connection.run.side_effect=RuntimeError({'C':'P0002','M':'Product not found','D':'private','n':'safe_constraint'})
        event={'source_sha256':module.PHASE6_SOURCE_SHA256,
               'artifacts':{'test':base64.b64encode(body).decode()}}
        with patch.object(module,'PHASE6_ARTIFACTS',(('test',digest),)),patch.dict(module.os.environ,{'ENVIRONMENT':'dev','DB_NAME':'mastererp'}):
            with self.assertRaisesRegex(RuntimeError,'reason=Product not found') as failed:
                module._apply_phase6(connection,event,'correlation')
        self.assertNotIn('private',str(failed.exception))
        self.assertIn('constraint=safe_constraint',str(failed.exception))

    def test_failure_is_propagated_for_every_phase(self):
        for threshold,phase,commits in ((1,'preflight',0),(3,'schema',0),(4,'reapply',1),(5,'tests',2)):
            with self.subTest(phase=phase):
                connection=MagicMock();seen=0
                def execute(sql):
                    nonlocal seen
                    if 'PACKAGED_SQL' in sql:
                        seen+=1
                        if seen==threshold:raise RuntimeError({'C':'42501','M':'sentinel_private_value'})
                    if sql.startswith('SELECT to_regclass'):return [[True]]
                    return []
                connection.run.side_effect=execute
                with patch.object(module,'_connection',return_value=connection),patch.object(module,'Path') as source:
                    directory=MagicMock();directory.__truediv__.return_value.read_text.return_value='BEGIN;PACKAGED_SQLROLLBACK;'
                    source.return_value.parent.__truediv__.return_value=directory
                    with self.assertRaises(RuntimeError) as failed:
                        module.lambda_handler({},SimpleNamespace(aws_request_id='synthetic-correlation'))
                message=str(failed.exception)
                self.assertIn('phase='+phase,message);self.assertIn('committed_passes='+str(commits),message)
                self.assertIn('sqlstate=42501',message);self.assertNotIn('sentinel_private_value',message)
                self.assertTrue(any(call.args[0]=='ROLLBACK' for call in connection.run.call_args_list))
                connection.close.assert_called_once()
if __name__=='__main__':unittest.main()
