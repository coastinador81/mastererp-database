import copy
import unittest
from import_standard_snapshot import canonical, import_items, key_of

TENANT = 'tenant'
COMPANY = 'company'
PK = 'TENANT#tenant#COMPANY#company'
MANIFEST = {'tenant_id': TENANT, 'company_id': COMPANY, 'sha256': 'snapshot'}
ORIGIN = {'sha256': 'source'}


def items(count=2):
    return [{'PK': {'S': PK}, 'SK': {'S': f'SNAPSHOT#test#{index}'}, 'record': {'M': {'price': {'N': '2.00'}}}} for index in range(count)]


class DynamoDouble:
    def __init__(self):
        self.data, self.writes, self.transactions = {}, 0, 0
        self.fail_transaction = None

    def scan(self, **kwargs):
        assert kwargs['ConsistentRead'] is True
        return {'Items': list(copy.deepcopy(self.data).values())}

    def put_item(self, **kwargs):
        assert 'attribute_not_exists' in kwargs['ConditionExpression']
        key = key_of(kwargs['Item'])
        if key in self.data: raise ValueError('Conditional write rejected')
        self.data[key] = canonical(copy.deepcopy(kwargs['Item']))
        self.writes += 1

    def transact_write_items(self, **kwargs):
        self.transactions += 1
        if self.transactions == self.fail_transaction: raise RuntimeError('Interrupted import')
        assert len(kwargs['TransactItems']) <= 25
        for request in kwargs['TransactItems']:
            assert key_of(request['Put']['Item']) not in self.data
        for request in kwargs['TransactItems']:
            self.put_item(**request['Put'])

    def update_item(self, **kwargs):
        assert 'snapshot_sha256=:sha' in kwargs['ConditionExpression']
        key = key_of(kwargs['Key'])
        self.data[key]['status'] = kwargs['ExpressionAttributeValues'][':verified']
        self.writes += 1


class ImportTests(unittest.TestCase):
    def test_default_dry_run_never_writes(self):
        client = DynamoDouble()
        report = import_items(client, 'table', MANIFEST, ORIGIN, items())
        self.assertEqual(report['missing'], 2)
        self.assertEqual(client.writes, 0)

    def test_full_reconciliation_handles_number_normalization(self):
        client = DynamoDouble()
        report = import_items(client, 'table', MANIFEST, ORIGIN, items(60), True)
        self.assertEqual(report['reconciled'], 60)
        self.assertEqual(client.transactions, 3)
        self.assertFalse(report['live_ready'])
        self.assertEqual(len(client.data), 61)

    def test_resume_after_interruption_does_not_overwrite_committed_rows(self):
        client = DynamoDouble()
        client.fail_transaction = 2
        with self.assertRaises(RuntimeError): import_items(client, 'table', MANIFEST, ORIGIN, items(60), True)
        self.assertEqual(len(client.data), 26)
        client.fail_transaction = None
        report = import_items(client, 'table', MANIFEST, ORIGIN, items(60), True)
        self.assertEqual(report['inserted'], 35)
        self.assertEqual(report['reconciled'], 60)

    def test_repeated_verified_import_inserts_no_records(self):
        client = DynamoDouble()
        import_items(client, 'table', MANIFEST, ORIGIN, items(), True)
        report = import_items(client, 'table', MANIFEST, ORIGIN, items(), True)
        self.assertEqual(report['inserted'], 0)

    def test_foreign_or_unmarked_data_rejected_without_writes(self):
        for existing in [{'PK': {'S': 'other'}, 'SK': {'S': 'record'}}, items()[0]]:
            client = DynamoDouble()
            client.data[key_of(existing)] = existing
            with self.assertRaises(ValueError): import_items(client, 'table', MANIFEST, ORIGIN, items(), True)
            self.assertEqual(client.writes, 0)

    def test_changed_snapshot_or_source_rejected(self):
        client = DynamoDouble()
        import_items(client, 'table', MANIFEST, ORIGIN, items(), True)
        for manifest, origin in [({**MANIFEST, 'sha256': 'other'}, ORIGIN), (MANIFEST, {'sha256': 'other'})]:
            writes = client.writes
            with self.assertRaises(ValueError): import_items(client, 'table', manifest, origin, items(), True)
            self.assertEqual(client.writes, writes)

    def test_conflicting_existing_record_is_not_overwritten(self):
        client = DynamoDouble()
        import_items(client, 'table', MANIFEST, ORIGIN, items(), True)
        client.data[key_of(items()[0])]['record'] = {'S': 'changed'}
        writes = client.writes
        with self.assertRaises(ValueError): import_items(client, 'table', MANIFEST, ORIGIN, items(), True)
        self.assertEqual(client.writes, writes)


if __name__ == '__main__': unittest.main()
