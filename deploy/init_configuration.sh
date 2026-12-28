#!/usr/bin/env bash
# Seed deployment configuration once, without replacing existing settings.
set -Eeuo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${ENV_FILE:-${ROOT_DIR}/.env}"
set -a
source "${ENV_FILE}"
set +a
python3 - <<'PY'
import os
from pathlib import Path
import shutil
import tempfile

source = Path(os.environ['APP_ROOT']).resolve()
destination = Path(os.environ['BIND_ROOT']).resolve() / 'etc'
# Copy the installation's current configuration, including local Admin UI edits.
paths = [
    'beacon/conf/conf.py',
    'beacon/conf/datasets',
    'beacon/conf/models',
    'beacon/connections/mongo/conf.py',
    'beacon/permissions/datasets',
    'beacon/auth/idp_providers',
    'beacon/models/ga4gh/beacon_v2_default_model/conf/entry_types',
    'conf/beacon_apache_reverse_proxy.conf',
    'template-ui/config',
]
for relative in paths:
    original, target = source / relative, destination / relative
    if not target.exists() and not original.exists():
        raise SystemExit(f'Missing configuration source: {original}')
    if target == original or source in target.parents:
        raise SystemExit('BIND_ROOT must be outside the installation repository')
for relative in paths:
    original, target = source / relative, destination / relative
    if target.exists():
        print(f'Keeping {target}')
        continue
    target.parent.mkdir(parents=True, exist_ok=True)
    # Publish a complete copy so interrupted initialization can safely be retried.
    with tempfile.TemporaryDirectory(dir=target.parent, prefix='.init-') as staging:
        staged = Path(staging) / target.name
        if original.is_dir():
            shutil.copytree(original, staged, ignore=shutil.ignore_patterns('__pycache__', '*.pyc'))
        else:
            shutil.copy2(original, staged)
        staged.rename(target)
    print(f'Initialized {target}')
PY
