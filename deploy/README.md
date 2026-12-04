# Switch fresh deployment (Debian 13 Trixie, amd64)

This is a **new-server** installer for `switch` + `bswitchsub`. It does not import
an old database, change SIP routing, open firewall ports, or replace a running
Kamailio/FreeSWITCH configuration. Test it on a disposable Debian 13 amd64 VM
first. The scripts reject other OS versions/architectures; they do not perform
an in-place Debian or PostgreSQL upgrade.

The dependency installer uses Debian 13 packages for Kamailio 6.0, PostgreSQL
17, Redis, Python 3.13, and PCRE2. It installs FreeSWITCH 1.11+ through
SignalWire `fsget` (package token required), native Homer 11 from a pinned
SHA-256-verified Debian release asset, and official Node.js 22 for Linux x64.
Debian's Node package is not Node 22, so the script does not add NodeSource.
The OS package units and service paths are unchanged on Trixie; Python app
services use their project `.venv/bin/python` rather than a system path.

## 1. Prepare the host

Provide a SignalWire FreeSWITCH package token and SSH deploy key with read
access to both private GitHub repositories. Point DNS at the new host. Run as
root (or with `sudo`) on the **new** server:

```bash
install -d -m 0700 /etc/switch
git clone git@github.com:balatrix-com/switch.git /opt/switch
git clone git@github.com:balatrix-com/bswitchsub.git /opt/bswitchsub
install -m 0600 /opt/switch/deploy/settings.env.example /etc/switch/deploy.env
editor /etc/switch/deploy.env
bash /opt/switch/deploy/install_dependencies.sh --fresh
bash /opt/switch/deploy/setup_host.sh --fresh
bash /opt/switch/deploy/deploy_code.sh --fresh
```

Set **new unique** secrets in `deploy.env`; do not copy tracked `.env.example`
credentials. The script writes local application `.env` files only if absent,
with mode 0600. Re-running `setup_host.sh` does not overwrite them. If a secret
is rotated, update both the root config and affected app `.env` files.
Keep `NODE_VERSION` and `NODE_SHA256` paired when updating Node 22. The pinned
checksum in the example comes from the [official Node.js release](https://nodejs.org/en/blog/release/v22.23.5/).
The installer refuses to replace an unrelated `/usr/local/bin/node`, `npm`,
`npx`, or `corepack` entry; resolve any pre-existing Node installation first.
The installer downloads the pinned Homer 11 Debian release package for this
server's architecture from GitHub and verifies its SHA-256 digest. If the
release API does not supply a digest, set `HOMER_DEB_URL` and
`HOMER_DEB_SHA256` in `deploy.env` using the official release asset.
An already-installed Homer 11 binary is preserved. Existing Homer data/config
are never reinitialized on a repeat run; partial installs stop for inspection.

Check package versions before continuing to host setup:

```bash
cat /etc/os-release | grep -E '^(VERSION_ID|VERSION_CODENAME)='
dpkg --print-architecture
kamailio -V | head -n 2
dpkg-query -W -f='${Version}\n' freeswitch
runuser -u postgres -- psql -X -Atqc 'SHOW server_version;'
redis-server --version
/usr/bin/python3.13 --version
node --version
pm2 --version
/usr/local/homer-core/bin/homer version
```

If the Homer package uses another supported binary path, use the path printed
by `install_homer_native.sh`. After `deploy_code.sh`, verify each Python venv
with `/opt/switch/<service>/.venv/bin/python --version` for
`freeswitch-curl-service`, `cdr-service`, and `billing-engine`.

The fresh database path requires empty `billing_switch` and `bswitchsub`
databases. `setup_host.sh` creates their missing roles/databases and calls
`setup_kamailio_db.sh` to create Kamailio's PostgreSQL role, `kamailio`
database, and standard tables through the packaged `kamdbctl` tool. The
Kamailio step skips an existing complete database and refuses a partial one;
it does not drop or overwrite Kamailio data. It writes protected database-tool
settings to `/etc/kamailio/kamctlrc`, but does not edit `kamailio.cfg`.
`deploy_code.sh --fresh` checks the switch database is empty before `prisma db push`; it adds
CDR tables and custom triggers, then marks the repository's historical
migrations applied. This is necessary because the oldest checked-in migration
starts with `ALTER TABLE customers`, not a CREATE TABLE baseline. Do not run
fresh mode against existing data. Test a customer, DID, call, CDR, wallet
transaction, SIP trace, and invoice on a staging host before moving traffic.

The `20261204120000_fix_customer_sip_trace_timestamps` migration repairs
`customer_sip_traces.started_at` and `ended_at` on installations where fresh
`prisma db push` created timezone-free columns. Those rows came from CDR
timestamps rendered in `America/New_York`; the migration checks linked CDR
instants before converting them and skips columns already using `timestamptz`.
Back up `billing_switch` before an update. A mismatch stops the migration for
manual review rather than guessing another timezone. The Prisma schema now
creates timezone-aware columns on future fresh installs.

## 2. Configure telephony manually

Install scripts install the packages and initialize Kamailio's database, but
**do not configure SIP routing in Kamailio or FreeSWITCH**. Configure and verify:

- Kamailio public SIP `PUBLIC_IP:5060`, local bridge `PRIVATE_IP:5070`,
  and JSON-RPC on `127.0.0.1:8080`. Set `KAM_DBURL` to use the same
  `KAMAILIO_DB_PASSWORD` from `/etc/switch/deploy.env` and make each
  `force_send_socket` match a listening address, port, and transport. Once the
  Kamailio DB and RPC exist, set `KAMAILIO_SYNC_ENABLED=true` in
  `/opt/switch/backend/.env` and restart the backend.
- FreeSWITCH `PRIVATE_IP:5080`, ESL `127.0.0.1:8021` using `ESL_PASSWORD`,
  XML curl `http://127.0.0.1:8000`, CDR delivery to `127.0.0.1:9000`, and
  recordings in `/var/lib/freeswitch/recordings`. Apply SIP/NAT/ACL settings
  and validate BYE routing for both legs.
- Package services are disabled after installation. After configuring them,
  run `systemctl enable --now kamailio freeswitch` and confirm both are healthy
  before `start_services.sh --fresh`.
- Kamailio HEP3 capture destination `127.0.0.1:9060`. Capture only approved
  carrier/customer endpoints and omit OPTIONS/REGISTER. Homer also discards
  OPTIONS/REGISTER/NOTIFY; it is **not** a replacement for Kamailio-side
  authorization/capture filtering.
- Create an auth token in Homer on `PRIVATE_IP:9088` and put it in
  `/opt/switch/backend/.env` as `HOMER_API_TOKEN=...`; restart backend.

Homer 11 is installed **natively**, without Docker, as the `switch-homer`
systemd service under a dedicated `homer` user. Its fresh all-in-one config is
`/etc/homer/homer.json`, generated by the official wizard; its persistent
data is `/data/homer`. The API binds to `PRIVATE_IP:9088`; HEP and FlightSQL
bind to loopback. Inspect `journalctl -u switch-homer` for its one-time
bootstrap password.
Homer has its own storage retention; this deployment does **not** implement
per-customer 100-call deletion inside Parquet. The customer-facing application
limit is separate from Homer storage cleanup.

## 3. Start app services

```bash
bash /opt/switch/deploy/start_services.sh --fresh
pm2 ls
systemctl status recording-cleanup.timer
systemctl status switch-homer
journalctl -u switch-homer -n 100 --no-pager
curl -I http://127.0.0.1:3100/api/v1
curl -I "http://$(grep '^DOMAIN=' /etc/switch/deploy.env | cut -d= -f2)/"
```

The script configures Nginx HTTP and PM2 for nine app workers. Add TLS/HTTPS
before production login. Keep 3100, 5010, 8000, 9000, 9100, 5432, 6379,
8021, 8080, 9060 and 9088 restricted to localhost or trusted private hosts.
Only publish SIP/RTP ports deliberately and protect them with ACLs/firewall.
The scripts do **not** change `iptables`/`nftables`.

## Updating code (after backup)

```bash
bash /opt/switch/deploy/deploy_code.sh --update
bash /opt/switch/deploy/start_services.sh --update
```

Update requires clean Git checkouts and uses `git pull --ff-only`. It never
resets local changes. Review new migrations and back up databases before
updating. Configuration changes to tracked Kamailio/FreeSWITCH files remain
manual. The recording cleanup timer runs daily, independently of PM2.

## Ports/services

| Component | Bind/port |
|---|---|
| Nginx frontend | 80 (add 443 yourself) |
| Nest backend | 127.0.0.1:3100 |
| `bswitchsub` | 127.0.0.1:5010 |
| FreeSWITCH XML curl | 127.0.0.1:8000 |
| CDR ingestion | 127.0.0.1:9000 |
| Billing cache API | 127.0.0.1:9100 |
| PostgreSQL / Redis | 127.0.0.1:5432 / 6379 |
| Homer API / HEP3 / FlightSQL | `PRIVATE_IP`:9088 / 127.0.0.1:9060 / 127.0.0.1:50051 |
| Kamailio / FreeSWITCH / ESL | manual: 5060, 5070, 5080, 8021 |

Homer setup follows its [native release and all-in-one wizard](https://github.com/sipcapture/homer/blob/homer11/README.md).
