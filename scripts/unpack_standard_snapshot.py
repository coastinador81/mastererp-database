"""Verify a Lambda source export and save it privately, without printing records."""
import argparse
import hashlib
import json
import os
from pathlib import Path


def unpack(response, directory, tenant, company):
    if response.get('status') != 'succeeded' or response.get('read_only') is not True or response.get('live_ready') is not False:
        raise ValueError('No successful read-only staged export')
    manifest, body = response.get('manifest', {}), response.get('jsonl')
    if (manifest.get('tenant_id'), manifest.get('company_id')) != (tenant, company) or not isinstance(body, str):
        raise ValueError('Snapshot scope mismatch')
    encoded = body.encode()
    if (hashlib.sha256(encoded).hexdigest() != manifest.get('sha256')
            or len(encoded) != manifest.get('bytes') or len(body.splitlines()) != manifest.get('rows')):
        raise ValueError('Snapshot integrity mismatch')
    directory.mkdir(mode=0o700, parents=True, exist_ok=False)
    for name, content in [('source.jsonl', body), ('source.manifest.json', json.dumps(manifest, indent=2) + '\n')]:
        with os.fdopen(os.open(directory / name, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'w', encoding='utf-8') as target:
            target.write(content)
    return {'rows': manifest['rows'], 'sha256': manifest['sha256'], 'live_ready': False}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--response', required=True, type=Path)
    parser.add_argument('--directory', required=True, type=Path)
    parser.add_argument('--tenant-id', required=True)
    parser.add_argument('--company-id', required=True)
    args = parser.parse_args()
    response = json.loads(args.response.read_text())
    print(json.dumps(unpack(response, args.directory, args.tenant_id, args.company_id)))
