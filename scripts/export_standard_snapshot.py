"""Invoke the reviewed source export and save private staging files under /tmp.
No DynamoDB writes, SQL writes, new network rules or traffic changes.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import boto3
from botocore.config import Config
from prepare_standard_snapshot import encode_snapshot
from unpack_standard_snapshot import unpack


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--profile', required=True)
    parser.add_argument('--output-dir', type=Path, required=True)
    args = parser.parse_args()
    directory = args.output_dir.resolve()
    if not directory.is_relative_to(Path('/tmp')) or directory == Path('/tmp') or directory.exists():
        parser.error('Use a new private directory under /tmp')
    root = Path(__file__).resolve().parents[1]
    raw_plan = (root / 'migrations/lambda/salas_snapshot_plan.json').read_bytes()
    plan = json.loads(raw_plan)
    session = boto3.Session(profile_name=args.profile, region_name='us-west-1')
    if session.client('sts').get_caller_identity()['Account'] != '277352717693':
        raise ValueError('AWS account guard rejected')
    response = session.client('lambda', config=Config(read_timeout=180, retries={'max_attempts': 0})).invoke(
        FunctionName='mastererp-dev-database-migrator', InvocationType='RequestResponse',
        Payload=json.dumps({'action': 'export_storefront_snapshot', 'domain': plan['domain'],
                            'expected_tenant_id': plan['tenant_id'],
                            'plan_sha256': hashlib.sha256(raw_plan).hexdigest()}).encode())
    payload = json.loads(response['Payload'].read())
    if response.get('FunctionError') or response.get('StatusCode') != 200:
        raise RuntimeError('Export Lambda failed; no records printed or saved')
    # Validate scope/decimals/size before writing the private source files.
    if (payload.get('status') != 'succeeded' or not isinstance(payload.get('jsonl'), str)
            or payload.get('manifest', {}).get('plan_sha256') != hashlib.sha256(raw_plan).hexdigest()
            or payload.get('manifest', {}).get('domain') != plan['domain']):
        raise RuntimeError('No successful snapshot returned')
    body, manifest = encode_snapshot(payload['jsonl'].splitlines(), plan['tenant_id'], plan['company_id'])
    summary = unpack(payload, directory, plan['tenant_id'], plan['company_id'])
    for name, content in [('staging.jsonl', body), ('staging.manifest.json', json.dumps(manifest, indent=2) + '\n')]:
        with os.fdopen(os.open(directory / name, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'w', encoding='utf-8') as target:
            target.write(content)
    print(json.dumps({**summary, 'staging_sha256': manifest['sha256'], 'table_count': len(payload['manifest']['tables']),
                      'directory': str(directory), 'dynamodb_written': False}))


if __name__ == '__main__':
    main()
