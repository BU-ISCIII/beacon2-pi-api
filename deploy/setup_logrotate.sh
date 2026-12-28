#!/usr/bin/env bash
# Install MongoDB log rotation for the user running rootless Podman.
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${ENV_FILE:-${ROOT_DIR}/.env}"

if [[ "${EUID}" -eq 0 ]]; then
    echo "ERROR: ejecuta este script con el usuario de Podman, sin sudo." >&2
    exit 1
fi

if [[ ! -f "${ENV_FILE}" ]]; then
    echo "ERROR: no existe ${ENV_FILE}" >&2
    exit 1
fi

set -a
# shellcheck disable=SC1090
source "${ENV_FILE}"
set +a

for executable in logrotate podman systemctl loginctl python3; do
    if ! command -v "${executable}" >/dev/null 2>&1; then
        echo "ERROR: falta ${executable}; solicita su instalación a sistemas." >&2
        exit 1
    fi
done

if [[ "${APP_LOG_DIR:-}" != /* ]]; then
    echo "ERROR: APP_LOG_DIR debe ser una ruta absoluta en .env." >&2
    exit 1
fi

if [[ "$(loginctl show-user "$(id -u)" -p Linger --value)" != "yes" ]]; then
    echo "ERROR: solicita a sistemas que habilite lingering: loginctl enable-linger $(id -un)" >&2
    exit 1
fi

# Check user services and the rootless namespace before writing configuration.
systemctl --user show-environment >/dev/null
podman unshare true

export BEACON_LOGROTATE_BIN="$(command -v logrotate)"
export BEACON_PODMAN_BIN="$(command -v podman)"
python3 - <<'PY'
import os
from pathlib import Path

log = str(Path(os.environ['APP_LOG_DIR']) / 'mongodb/mongod.log')
if any(character in log for character in ('\n', '\r', '"', '\\')):
    raise SystemExit('APP_LOG_DIR contains characters unsupported by logrotate')

home = Path.home()
config_dir = home / '.config/logrotate'
unit_dir = home / '.config/systemd/user'

def systemd_quote(value):
    if '\n' in value or '\r' in value:
        raise SystemExit('Invalid executable path')
    return '"' + value.replace('\\', '\\\\').replace('"', '\\"').replace('%', '%%') + '"'

podman = systemd_quote(os.environ['BEACON_PODMAN_BIN'])
logrotate = systemd_quote(os.environ['BEACON_LOGROTATE_BIN'])
files = {
    config_dir / 'beacon-mongo.conf': f'''"{log}" {{
    size 100M
    rotate 7
    compress
    delaycompress
    missingok
    notifempty
    copytruncate
}}
''',
    unit_dir / 'beacon-mongo-logrotate.service': f'''[Unit]
Description=Rotate Beacon MongoDB logs

[Service]
Type=oneshot
ExecStart={podman} unshare {logrotate} -s %h/.config/logrotate/beacon-mongo.state %h/.config/logrotate/beacon-mongo.conf
''',
    unit_dir / 'beacon-mongo-logrotate.timer': '''[Unit]
Description=Check Beacon MongoDB log rotation hourly

[Timer]
OnCalendar=hourly
Persistent=true

[Install]
WantedBy=timers.target
''',
}
for path, content in files.items():
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content)
    print(f'Configurado: {path}')
PY

systemctl --user daemon-reload
systemctl --user enable --now beacon-mongo-logrotate.timer
systemctl --user restart beacon-mongo-logrotate.timer
systemctl --user list-timers beacon-mongo-logrotate.timer
echo "OK: revisión cada hora, rotación a partir de 100 MB y siete históricos."
