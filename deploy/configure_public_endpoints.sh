#!/usr/bin/env bash
# Synchronize persistent deployment configuration with the trusted .env.
set -Eeuo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${ENV_FILE:-${ROOT_DIR}/.env}"
set -a
source "${ENV_FILE}"
set +a
bash "${ROOT_DIR}/deploy/init_configuration.sh"
python3 - <<'PY'
import ast
import json
import os
from pathlib import Path
import re

root = Path(os.environ['BIND_ROOT']) / 'etc'
scheme = os.environ['PUBLIC_SCHEME']
port = os.environ['PUBLIC_PORT']
hosts = [os.environ['PUBLIC_HOST'], os.environ['API_PUBLIC_HOST']]
if scheme not in ('http', 'https'):
    raise SystemExit('PUBLIC_SCHEME must be http or https')
if not port.isdecimal() or not 1 <= int(port) <= 65535:
    raise SystemExit('PUBLIC_PORT must be between 1 and 65535')
if any(not re.fullmatch(r'[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?', h) for h in hosts):
    raise SystemExit('Public hosts must be DNS names or IPv4 addresses without scheme, port or path')
if hosts[0].lower() == hosts[1].lower():
    raise SystemExit('Use distinct PUBLIC_HOST and API_PUBLIC_HOST for the two Apache virtual hosts')
suffix = '' if (scheme, int(port)) in [('http', 80), ('https', 443)] else f':{port}'
bases = [f'{scheme}://{host}{suffix}' for host in hosts]
allowed = [base + '/api' for base in bases]
# aiohttp sees HTTP on the Apache -> API link, even when the browser uses HTTPS.
# Accept only these exact public authorities on that internal HTTP link.
if scheme == 'https':
    allowed += [f'http://{host}{suffix}/api' for host in hosts]
    if not suffix:
        allowed += [f'http://{host}:{port}/api' for host in hosts]
changes = {}

path = root / 'conf/beacon_apache_reverse_proxy.conf'
text = path.read_text()
if len(re.findall(r'(?m)^\s*ServerName\s+\S+', text)) != 3:
    raise SystemExit('Expected three Apache ServerName directives; review configuration manually')
names = iter([hosts[0], *hosts])
text, count = re.subn(r'(?m)^(\s*ServerName\s+)\S+', lambda m: m[1] + next(names), text)
if count != 3:
    raise SystemExit('Expected three Apache ServerName directives; review configuration manually')
for header, value in [('Proto', scheme), ('Port', port)]:
    text, count = re.subn(rf'(RequestHeader set X-Forwarded-{header} )"[^"]*"', lambda m: m[1] + json.dumps(value), text)
    if count != 2:
        raise SystemExit(f'Expected two X-Forwarded-{header} headers')
# Keep the optional polyfill available for HTTP; disable injection for HTTPS.
text = re.sub(r'(?m)^([ \t]*)(?:# )?(AddOutputFilterByType SUBSTITUTE text/html|Substitute .*randomuuid-polyfill.*)$',
              lambda m: m[1] + ('# ' if scheme == 'https' else '') + m[2], text)
changes[path] = text

path = root / 'beacon/conf/conf.py'
text = path.read_text()
for name, value in [('allowed_uris', list(dict.fromkeys(allowed))),
                    ('cors_urls', list(dict.fromkeys(bases))),
                    ('alternative_url', bases[0])]:
    text, count = re.subn(rf'(?m)^{name}\s*=.*$', f'{name} = {value!r}', text)
    if count != 1:
        raise SystemExit(f'Expected one {name} assignment in {path}')
ast.parse(text)
changes[path] = text

path = root / 'template-ui/config/config.json'
config = json.loads(path.read_text())
config['apiUrl'] = bases[0] + '/api'
links = [link for link in config['ui']['externalNavBarLink'] if link.get('label') == 'Admin UI']
if len(links) != 1:
    raise SystemExit('Expected one Admin UI link in Template UI configuration')
links[0]['url'] = bases[0] + '/admin-ui/'
config['ui']['auth']['oidc']['redirectUri'] = bases[0] + '/'
changes[path] = json.dumps(config, indent=2, ensure_ascii=False) + '\n'

# Validate every transformation before writing. Write in place to preserve ACLs.
for path, text in changes.items():
    if path.read_text() != text:
        with path.open('w') as stream:
            stream.write(text)
        print(f'Updated {path.relative_to(root)}')
    else:
        print(f'Unchanged {path.relative_to(root)}')
print('Persistent endpoints configured. DNS and TLS termination require separate configuration.')
PY
