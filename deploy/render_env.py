#!/usr/bin/env python3
"""Write fresh, local-only app environments; never copy tracked .env.example secrets."""
import os
from pathlib import Path
from urllib.parse import quote

ROOT = Path('/opt/switch')
SUB = Path('/opt/bswitchsub')


def required(name: str) -> str:
    value = os.environ.get(name, '').strip()
    if not value or value == 'CHANGE_ME' or '\n' in value or '\r' in value:
        raise SystemExit(f'Set a new {name} in /etc/switch/deploy.env')
    return value


def write_once(path: Path, lines: dict[str, str]) -> None:
    if path.exists():
        print(f'Preserving existing {path}; review it against current deployment settings')
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, 'w', encoding='utf-8') as stream:
        for key, value in lines.items():
            if '\n' in value or '\r' in value:
                raise SystemExit(f'Invalid multiline value for {key}')
            stream.write(f'{key}={value}\n')
    print(f'Created {path}')


def main() -> None:
    domain = required('DOMAIN')
    private_ip = required('PRIVATE_IP')
    realm = required('SIP_REALM')
    switch_pw = required('SWITCH_DB_PASSWORD')
    sub_pw = required('SUB_DB_PASSWORD')
    redis_pw = required('REDIS_PASSWORD')
    kam_pw = required('KAMAILIO_DB_PASSWORD')
    esl_pw = required('ESL_PASSWORD')
    cdr_pw = required('CDR_PASSWORD')
    jwt = required('JWT_SECRET')
    token = required('INTERNAL_TOKEN')
    db = f'postgresql://switchuser:{quote(switch_pw, safe="")}@127.0.0.1:5432/billing_switch?schema=public'
    redis = f'redis://:{quote(redis_pw, safe="")}@127.0.0.1:6379/0'
    common = {'DATABASE_URL': db}
    write_once(ROOT / 'backend/.env', {
        **common, 'NODE_ENV': 'production', 'HOST': '127.0.0.1', 'PORT': '3100',
        'JWT_SECRET': jwt, 'SIP_REALM': realm, 'KAMAILIO_BRIDGE_HOST': f'{private_ip}:5070',
        'KAMAILIO_SYNC_ENABLED': 'false',
        'KAMAILIO_DATABASE_URL': f'postgresql://kamailio:{quote(kam_pw, safe="")}@127.0.0.1:5432/kamailio',
        'KAMAILIO_RPC_URL': 'http://127.0.0.1:8080/rpc',
        'XML_OUTPUT_DIR': str(ROOT / 'freeswitch-curl-service/xml'),
        'XML_CURL_SERVICE_URL': 'http://127.0.0.1:8000',
        'XML_CURL_CACHE_TOKEN': token, 'RECORDING_ACCESS_TOKEN': token,
        'FREESWITCH_RECORDINGS_DIR': '/var/lib/freeswitch/recordings',
        'BILLING_CACHE_REFRESH_URL': 'http://127.0.0.1:9100/api/v1/cache/refresh',
        'BILLING_CACHE_REFRESH_TOKEN': token,
        'HOMER_API_BASE_URL': f'http://{private_ip}:9088', 'HOMER_API_TOKEN': '',
        'HOMER_CAPTURE_ID': '61', 'SIP_TRACE_TENANT_HIDDEN_IPS': private_ip,
        'SUBSCRIPTION_SERVICE_URL': 'http://127.0.0.1:5010',
        'SUBSCRIPTION_DID_API_TOKEN': token, 'SWITCH_API_KEY': token,
        'REDIS_URL': redis, 'ZEPTOMAIL_ENABLED': 'false',
        'PORTAL_LOGIN_URL': f'http://{domain}',
    })
    write_once(ROOT / 'freeswitch-curl-service/.env', {
        **common, 'HOST': '127.0.0.1', 'PORT': '8000',
        'XML_DIRECTORY': str(ROOT / 'freeswitch-curl-service/xml'),
        'CACHE_FLUSH_TOKEN': token, 'RECORDING_ACCESS_TOKEN': token,
        'RECORDINGS_DIRECTORY': '/var/lib/freeswitch/recordings',
        'ESL_HOST': '127.0.0.1', 'ESL_PORT': '8021', 'ESL_PASSWORD': esl_pw,
        'MONITOR_SIP_HOST': private_ip, 'MONITOR_SIP_PORT': '5070',
        'KAMAILIO_HOST': f'{private_ip}:5070', 'REDIS_URL': redis,
        'BILLING_ADMISSION_ENABLED': 'true',
    })
    write_once(ROOT / 'cdr-service/.env', {
        **common, 'HOST': '127.0.0.1', 'PORT': '9000',
        'CDR_USERNAME': 'freeswitch', 'CDR_PASSWORD': cdr_pw,
        'AUTO_CREATE_SCHEMA': 'false', 'MERGE_WAIT_SECONDS': '15',
        'MERGE_COMPLETE_WAIT_SECONDS': '5', 'FINALIZER_INTERVAL_SECONDS': '1',
        'CDR_WORKER_POLL_SECONDS': '2', 'HOMER_CAPTURE_ID': '61',
    })
    write_once(ROOT / 'billing-engine/.env', {
        **common, 'BILLING_CACHE_PATH': './cache/billing_cache.json',
        'BILLING_CACHE_REFRESH_TOKEN': token, 'BILLING_API_HOST': '127.0.0.1',
        'BILLING_API_PORT': '9100', 'BILLING_WORKER_POLL_SECONDS': '2',
        'REDIS_URL': redis,
    })
    write_once(ROOT / 'billing-engine/bal_watch/.env', {
        'REDIS_HOST': '127.0.0.1', 'REDIS_PORT': '6379',
        'REDIS_PASSWORD': redis_pw, 'REDIS_DB': '2',
        'BAL_WATCH_INTERVAL_SEC': '10',
    })
    write_once(ROOT / 'frontend/.env', {'VITE_API_BASE_URL': '/api/v1'})
    write_once(SUB / '.env', {
        'NODE_ENV': 'production', 'HOST': '127.0.0.1', 'PORT': '5010',
        'DB_HOST': '127.0.0.1', 'DB_PORT': '5432', 'DB_USER': 'bswitchsub',
        'DB_PASSWORD': sub_pw, 'DB_NAME': 'bswitchsub',
        'SWITCH_API_URL': 'http://127.0.0.1:3100', 'SWITCH_API_KEY': token,
    })


if __name__ == '__main__':
    main()
