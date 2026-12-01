#!/usr/bin/env python3
"""Harden a new Homer 11 all-in-one wizard config for this single host."""
import json
import os
from pathlib import Path

path = Path('/etc/homer/homer.json')
data = json.loads(path.read_text())
private_ip = os.environ['PRIVATE_IP']
static_path = os.environ['HOMER_STATIC_PATH']
memory_limit = os.environ.get('HOMER_MEMORY_LIMIT', '1GB')
data['ingest']['udp'].update(host='127.0.0.1', port=9060)
for transport in ('tcp', 'http', 'https'):
    if transport in data['ingest']:
        data['ingest'][transport]['enable'] = False
data['ingest']['hep']['hepv3_enable'] = True
data['ingest'].setdefault('sip', {})['discard_methods'] = ['OPTIONS', 'REGISTER', 'NOTIFY']
data['ingest']['sip']['aleg_ids'] = ['X-Billing-Trace-ID']
data['ingest']['sip']['custom_headers'] = ['X-Billing-Trace-ID']
data['node']['flight_server'].update(host='127.0.0.1', port=50051)
data['coordinator']['http_server'].update(host=private_ip, port=9088, static_path=static_path)
for node in data['coordinator'].get('nodes', []):
    if node.get('name') == 'local':
        node.update(host='127.0.0.1', port=50051)
for section in ('storage', 'node'):
    data[section]['ducklake'].setdefault('tuning', {}).update(memory_limit=memory_limit, threads=2)
data['coordinator'].setdefault('api_settings', {}).update(
    enable_token_access=True, auth_token_header='Auth-Token'
)
if 'prometheus' in data:
    data['prometheus']['enable'] = False
path.write_text(json.dumps(data, indent=2) + '\n')
print('Configured Homer 11. Create an Auth-Token in its UI for the backend.')
