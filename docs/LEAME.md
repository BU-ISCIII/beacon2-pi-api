# Instalación y actualización de Beacon AF ISCIII con Podman rootless

Esta guía describe el despliegue institucional de Beacon v2 AF de ISCIII-CIBER mediante Podman rootless.

Se utiliza tanto para una instalación nueva como para actualizar o recrear los contenedores conservando los datos persistentes existentes.

El stack incluye:

- Beacon API.
- Admin UI.
- MongoDB.
- Mongo Express.
- Keycloak.
- PostgreSQL para Keycloak.
- Template UI.
- Apache HTTP Server como reverse proxy.

La ingesta de datasets y variantes se realiza mediante [`impact-tools`](https://github.com/BU-ISCIII/impact-tools), instalado fuera de este stack. El despliegue no incluye un contenedor `ri-tools`.

## Índice

- [Requisitos](#requisitos)
- [Estructura de la instalación](#estructura-de-la-instalación)
- [Preparar directorios del host](#preparar-directorios-del-host)
- [Obtener o actualizar el código](#obtener-o-actualizar-el-código)
- [Configurar `.env`](#configurar-env)
- [Certificados y TLS](#certificados-y-tls)
- [Backup antes de actualizar](#backup-antes-de-actualizar)
- [Preparar permisos y SELinux](#preparar-permisos-y-selinux)
- [Construir y arrancar el stack](#construir-y-arrancar-el-stack)
- [Gestión de usuarios administrativos](#gestión-de-usuarios-administrativos)
- [Comprobaciones posteriores](#comprobaciones-posteriores)
- [Rotación de logs de MongoDB](#rotación-de-logs-de-MongoDB)
- [Backup antes de actualizar](#backup-antes-de-actualizar)
- [Actualizar el despliegue](#actualizar-el-despliegue)
- [Rollback](#rollback)
- [Reparar permisos](#reparar-permisos)
- [Operaciones útiles](#operaciones-útiles)
- [Troubleshooting](#troubleshooting)

## Requisitos

El despliegue utiliza:

- Podman rootless ejecutado por un usuario normal.
- `podman compose` o `podman-compose`.
- Git.
- `curl`.
- `setfacl`.
- `fuse-overlayfs`.
- SELinux configurado por el sistema.
- Rangos `subuid` y `subgid` asignados al usuario que ejecuta Podman.
- Acceso a los registros de imágenes definidos en `.env`.

Comprueba que Podman funciona sin privilegios:

```bash
podman info
podman ps
```

El usuario que ejecuta Podman debe ser siempre el mismo usuario que gestiona la instalación.

Los ejemplos de esta guía utilizan:

```text
/opt/containers_apps/beacon/beacon2-pi-api
```

Las rutas reales se configuran en `.env`.

## Estructura de la instalación

El código se mantiene separado de los datos persistentes, certificados y logs.

```text
${APP_ROOT}/
├── adminui/
├── beacon/
├── conf/
├── deploy/
├── docs/
│   └── LEAME.md
├── template-ui/
├── docker-compose.yml
├── .env
└── .env.example
```

Los datos persistentes se almacenan fuera del repositorio:

```text
${BIND_ROOT}/
├── etc/
│   └── certs/
└── runtime/
    ├── admin-ui/
    │   └── db.sqlite3
    └── postgres/
        └── data/
```

Los datos de MongoDB van en `${MONGO_BIND_ROOT}`, que puede ser igual que `${BIND_ROOT}` o apuntar a otro disco:

```text
${MONGO_BIND_ROOT}/
└── runtime/
    └── mongo/
        ├── db/
        ├── configdb/
        └── caseLevelData/
```

Los logs se almacenan en:

```text
${APP_LOG_DIR}/
├── beacon/
│   └── beacon.log      # la API lo rota a medianoche y conserva 7 ficheros
├── mongo/
│   └── mongod.log
├── postgres/
└── apache/
```

En la instalación validada:

```dotenv
APP_ROOT=/opt/containers_apps/beacon/beacon2-pi-api
BIND_ROOT=/srv/containers/bind/beacon
MONGO_BIND_ROOT=/impact_data/raw_data/beacon
APP_LOG_DIR=/var/log/local/beacon/apps
```

Los datos persistentes, certificados, logs y secretos no deben añadirse a Git.

## Preparar directorios del host

Los directorios padre deben existir y ser accesibles por el usuario que ejecuta Podman.

Si el usuario no puede crear rutas en `/srv/containers` o `/var/log/local`, deben ser creadas previamente por sistemas:

```bash
sudo mkdir -p /srv/containers/bind/beacon
sudo mkdir -p /var/log/local/beacon/apps

sudo chown -R _USER-RUNNING-PODMAN_:_USER-RUNNING-PODMAN_ \
  /srv/containers/bind/beacon \
  /var/log/local/beacon

```

Si `MONGO_BIND_ROOT` es distinto de `BIND_ROOT`, ese directorio también debe existir y pertenecer al usuario que ejecuta Podman.

No es necesario crear manualmente todos los subdirectorios internos. Más adelante, `deploy/fix_permissions.sh` creará las rutas necesarias y aplica los UIDs, GIDs y etiquetas correspondientes.

Comprueba el almacenamiento rootless utilizado por Podman:

```bash
podman info --format '{{.Store.GraphRoot}}'
```

En `dcontainers00` se utiliza:

```text
/srv/containers/storage/bioinfo
```

## Obtener o actualizar el código

### Instalación nueva

```bash
cd /opt/containers_apps/beacon

git clone \
  https://gitlab.isciii.es/bu-isciii/beacon2-pi-api.git

cd beacon2-pi-api
```

### Instalación existente

Entra en el repositorio con el mismo usuario que ejecuta Podman:

```bash
cd /opt/containers_apps/beacon/beacon2-pi-api

git status
git remote get-url origin
```

No actualices el código mientras existan cambios locales sin revisar. Comprueba que `origin` apunta al repositorio institucional de GitLab antes de continuar.

Para actualizar una rama ya configurada:

```bash
git fetch origin --prune
git checkout master
git pull --ff-only origin master
```

## Configurar `.env`

Si `.env` no existe, créalo a partir de la plantilla:

```bash
cp .env.example .env
chmod 0600 .env
```

Edita el fichero:

```bash
nano .env
```

`.env` contiene:

- rutas del despliegue;
- nombres de contenedores;
- imágenes y versiones;
- puertos publicados;
- hostnames públicos;
- credenciales de MongoDB;
- credenciales de PostgreSQL;
- credenciales administrativas de Keycloak;
- `SECRET_KEY` de Django;
- UIDs y GIDs internos de los servicios.

El fichero contiene secretos y está excluido mediante `.gitignore`.

No añadas contraseñas reales a `.env.example`.

Cuando se actualice el repositorio, compara la plantilla con el fichero local:

```bash
diff -u .env.example .env
```

No copies directamente `.env.example` sobre una configuración existente.

## Certificados y TLS

En este despliegue **el tráfico interno entre contenedores va en claro**:

- Beacon API sirve HTTP en el puerto 5050. Esta versión del código no implementa TLS: `beacon/__main__.py` levanta el `TCPSite` sin `ssl_context`, y las variables `beacon_server_crt` y `beacon_server_key` de `beacon/conf/conf.py` no las lee nadie.
- MongoDB no utiliza TLS. La sección `net.tls` de `mongod.conf` está comentada.
- Apache habla con Beacon mediante `ProxyPass http://beaconprod:5050/api`.

Por eso `beaconprod` ya no monta `${BIND_ROOT}/etc/certs/beacon_server.crt` ni `beacon_server.key`.

### `uri` y `allowed_uris`

La API compara la URL de cada petición con `uri` + `uri_subpath` de `beacon/conf/conf.py`. Apache usa `ProxyPreserveHost On`, así que la API recibe las peticiones con el nombre público (`beaconaf-isciiiciber.isciiides.es:8443` o `apibeacon-isciiiciber.isciiides.es:8443`), no con `beaconprod:5050`.

Desde la v2.3.x, si la URL no coincide con `uri`, la API solo la acepta si está en `allowed_uris`; si no, responde **HTTP 400** (antes solo dejaba un warning en el log). Por eso `conf.py` debe tener las dos URLs públicas, con el `/api` final:

```python
uri = 'http://beaconprod:5050'
uri_subpath = '/api'
allowed_uris = ['http://beaconaf-isciiiciber.isciiides.es:8443/api', 'http://apibeacon-isciiiciber.isciiides.es:8443/api']
```

- Si se añade otro nombre público o se pasa a HTTPS, hay que añadirlo aquí con el esquema y el puerto exactos.

### Polyfill de `crypto.randomUUID` en Template UI (temporal)

Los botones **AF** y **Details** de Template UI llaman a `crypto.randomUUID()`. El navegador solo ofrece esa función en un contexto seguro (HTTPS o `localhost`). Con la UI servida por `http://` en el puerto 8443, los botones fallan.

Mientras no haya HTTPS, se resuelve con dos piezas:

- `template-ui/config/randomuuid-polyfill.js`: define `crypto.randomUUID()` con `crypto.getRandomValues()` cuando el navegador no la ofrece. Si la función ya existe, no hace nada.
- Dos líneas en el vhost de la UI de `conf/beacon_apache_reverse_proxy.conf`, que insertan el script en el `<head>` de cada página HTML (usa `mod_substitute`):

```apache
AddOutputFilterByType SUBSTITUTE text/html
Substitute "s#<head>#<head><script src='/config/randomuuid-polyfill.js'></script>#i"
```

Comprobar que Apache inserta el script:

```bash
curl -s http://beaconaf-isciiiciber.isciiides.es:8443/ | grep -o "randomuuid-polyfill"
```

**Cuando se active HTTPS**, hay que quitar las dos líneas del vhost y el fichero `randomuuid-polyfill.js`, y recrear `apache-beacon`.

**Pendiente:** certificados institucionales y terminación TLS en Apache para acceso exterior.

## Preparar permisos y SELinux

Los contenedores ejecutan procesos con distintos UIDs dentro del namespace rootless.

No se depende de los modificadores automáticos `:Z`, `:z` o `:U` para gestionar los bind mounts.

La preparación se realiza mediante:

```text
deploy/fix_permissions.sh
```

El script:

- lee `.env`;
- comprueba que los contenedores estén detenidos;
- crea las rutas persistentes necesarias;
- configura los datos de MongoDB;
- configura los datos de PostgreSQL;
- configura la base SQLite de Admin UI;
- prepara los logs;
- configura los certificados;
- aplica etiquetas SELinux `container_file_t:s0`;
- elimina niveles MCS privados residuales;
- aplica ACL para que Admin UI pueda modificar la configuración de Beacon.

Admin UI necesita acceso de escritura sobre:

```text
beacon/conf/conf.py
beacon/conf/datasets/
beacon/connections/mongo/conf.py
beacon/permissions/datasets/
beacon/auth/idp_providers/
beacon/models/ga4gh/beacon_v2_default_model/conf/entry_types/
```

El ownership del código se mantiene en el usuario del host. El acceso del UID interno de Admin UI se concede mediante ACL.

Ejecuta, con el stack bajado (`podman compose down`):

```bash
set -a
source .env
set +a

chmod +x deploy/fix_permissions.sh
./deploy/fix_permissions.sh
```

El script se detendrá si detecta algún contenedor del stack activo.

Al finalizar muestra los modos y propietarios efectivos de las rutas principales.

**Importante:** las ACL se pierden al reemplazar un fichero. `sed -i`, `git checkout`, `git switch` y la mayoría de editores no modifican el fichero en su sitio: escriben uno nuevo y lo renombran encima, y la ACL se va con el original. Tras editar a mano cualquiera de las rutas anteriores, reejecuta el script o restaura la ACL del fichero concreto:

```bash
set -a
source .env
set +a

podman unshare setfacl -m "u:${ADMIN_UI_UID}:rw" \
  "${APP_ROOT}/beacon/conf/conf.py"
```

## Construir y arrancar el stack

Valida primero la configuración de Compose:

```bash
podman compose config >/dev/null \
  && echo "Compose OK"
```

Comprueba también posibles errores de formato:

```bash
git diff --check
```

Construye las imágenes locales:

```bash
podman compose build
```

También pueden construirse individualmente:

```bash
podman compose build beaconprod
podman compose build admin-ui
podman compose build template-ui
```

Arranca el stack:

```bash
podman compose up -d
```

Comprueba los contenedores:

```bash
podman ps -a --format \
  "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
```

Deben aparecer:

```text
beaconprod
admin-ui
idp
idp-db
mongoprod
mongo-express
template-ui
apache-beacon
```

Los nombres concretos se obtienen de `.env`.

## Gestión de usuarios administrativos

Los usuarios administrativos se gestionan de forma independiente en Admin UI, Keycloak y MongoDB.

Antes de utilizar los comandos de esta sección, carga las variables del despliegue:

```bash
set -a
source .env
set +a
```

### Admin UI

Antes de usar el Admin UI, genera una `SECRET_KEY` propia para esta instalación:

```bash
openssl rand -base64 48
```

Copia el resultado en `.env`, sin comillas ni espacios:

```dotenv
SECRET_KEY=<clave-generada>
SQL_DATABASE=/data/db.sqlite3
```

Django usa esta clave para firmar sesiones y formularios. No está asociada a ningún usuario ni hay que introducirla al iniciar sesión. Si se deja vacía, el contenedor arranca, pero el inicio de sesión desde el navegador falla con un error 500.

Tras editar `.env`, recrea el contenedor para que reciba la variable:

```bash
set -a
source .env
set +a

podman stop "${ADMIN_UI_CONTAINER}"
podman rm "${ADMIN_UI_CONTAINER}"
podman-compose up -d "${ADMIN_UI_CONTAINER}"
```

Para comprobar que la clave ha llegado al contenedor sin mostrar su valor (debe devolver un número mayor que 0):

```bash
podman exec "${ADMIN_UI_CONTAINER}" \
  python -c 'import os; print(len(os.getenv("SECRET_KEY") or ""))'
```

Para crear un superusuario de Django:

```bash
podman exec -it "${ADMIN_UI_CONTAINER}" \
  python manage.py createsuperuser --skip-checks
```

El comando solicita de forma interactiva el nombre de usuario, el correo electrónico y la contraseña.

Los usuarios existentes pueden consultarse desde el panel de administración:

```text
${PUBLIC_SCHEME}://${PUBLIC_HOST}:${PUBLIC_PORT}/admin-ui/admin/
```

### Keycloak

El administrador inicial de Keycloak se define en `.env` antes del primer arranque:

```.env
KEYCLOAK_ADMIN=admin
KEYCLOAK_ADMIN_PASSWORD=<contraseña-segura>
```

Estas variables crean el administrador únicamente durante la inicialización. Si PostgreSQL ya contiene una instalación de Keycloak, modificar sus valores en `.env` no cambia automáticamente la contraseña del usuario existente.

Los usuarios adicionales, sus contraseñas y sus roles deben gestionarse desde la consola de administración:

```text
${PUBLIC_SCHEME}://${PUBLIC_HOST}:${PUBLIC_PORT}${KEYCLOAK_RELATIVE_PATH}/admin/
```

Para conceder permisos administrativos, asigna al usuario los roles correspondientes desde la sección **Role mapping** de Keycloak.

### MongoDB

El usuario administrador inicial de MongoDB se configura en `.env`:

```dotenv
MONGO_ROOT_USERNAME=root
MONGO_ROOT_PASSWORD=<contraseña-segura>
```

Estas variables solo crean el usuario cuando se inicializa una base de datos vacía. Modificarlas después no actualiza las credenciales almacenadas en una instalación existente.

Para acceder a la consola administrativa:

```bash
podman exec -it "${MONGO_CONTAINER}" \
  mongosh \
  -u "${MONGO_ROOT_USERNAME}" \
  -p \  
  --authenticationDatabase "${MONGO_AUTH_SOURCE}"
```

El parámetro `-p` solicita la contraseña de forma interactiva y evita incluirla directamente en el historial de la terminal.

Para cambiar la contraseña para que coincida con `MONGO_ROOT_PASSWORD` definida en `.env`, ejecutar:

```mongosh
use admin
db.changeUserPassword("root", passwordPrompt())
```

`passwordPrompt()` pide la nueva contraseña de forma interactiva. Así no queda escrita en el historial de `mongosh`, que se guarda dentro del contenedor.

El cambio se aplica automáticamente sin reiniciar el contenedor.

### Mongo Express

Mongo Express no mantiene usuarios propios. Su acceso web utiliza autenticación básica configurada mediante variables de entorno.

```dotenv
MONGO_EXPRESS_USERNAME=<usuario>
MONGO_EXPRESS_PASSWORD=<contraseña-segura>
```

Para comprobar el acceso:

```bash
curl -s -u "${MONGO_EXPRESS_USERNAME}:${MONGO_EXPRESS_PASSWORD}" \
  -o /dev/null -w "HTTP %{http_code}\n" \
  "${PUBLIC_SCHEME}://${PUBLIC_HOST}:${PUBLIC_PORT}/mongo-express/"
```

No deben utilizarse las credenciales predeterminadas.

## Comprobaciones posteriores

### Estado de los contenedores

```bash
podman compose ps
```

Ningún contenedor debe permanecer en estado `Restarting` o `Exited`.

### Comprobar que todos los endpoints funcionan

Desde la raíz del repositorio, ejecuta:

```bash
chmod +x deploy/check_endpoints.sh
./deploy/check_endpoints.sh
```

El script comprueba el acceso a Template UI, Beacon API, Keycloak, Admin UI y Mongo Express. Todos los endpoints deben devolver OK.

```text
  OK    Template UI              HTTP 200
  OK    Beacon API (main host)   HTTP 200
  OK    Beacon API (API host)    HTTP 200
  OK    Keycloak                 HTTP 200
  OK    Admin UI                 HTTP 302
  OK    Mongo Express            HTTP 200
```

### Template UI

```bash
curl -s -o /dev/null -w "HTTP %{http_code}\n" \
  http://beaconaf-isciiiciber.isciiides.es:8443/
```

Resultado esperado:

```text
HTTP 200
```

### Beacon API

```bash
curl -s -o /dev/null -w "HTTP %{http_code}\n" \
  http://apibeacon-isciiiciber.isciiides.es:8443/api/info
```

Resultado esperado:

```text
HTTP 200
```

También debe responder desde el hostname principal:

```bash
curl -s -o /dev/null -w "HTTP %{http_code}\n" \
  http://beaconaf-isciiiciber.isciiides.es:8443/api/info
```

### Keycloak

```bash
curl -s -o /dev/null -w "HTTP %{http_code}\n" \
  http://beaconaf-isciiiciber.isciiides.es:8443/auth/
```

Resultado esperado:

```text
HTTP 200
```

### Admin UI

```bash
curl -s -o /dev/null -w "HTTP %{http_code}\n" \
  http://beaconaf-isciiiciber.isciiides.es:8443/admin-ui/
```

Puede devolver:

```text
HTTP 302
```

si redirige al login.

Comprueba también desde la interfaz que es posible guardar una configuración.

### Mongo Express

Sin autenticación:

```bash
curl -s -o /dev/null -w "HTTP %{http_code}\n" \
  http://beaconaf-isciiiciber.isciiides.es:8443/mongo-express/
```

Resultado esperado:

```text
HTTP 401
```

Con las credenciales configuradas debe devolver:

```text
HTTP 200
```

### Migraciones de Admin UI

Las migraciones se ejecutan automáticamente al arrancar.

Para comprobarlas manualmente:

```bash
podman exec admin-ui \
  python manage.py migrate --skip-checks
```

No ejecutes `manage.py` desde el host salvo que exista un entorno Python local con Django y todas las dependencias.

### Datos de MongoDB

Comprueba que MongoDB responde:

```bash
podman exec mongoprod \
  mongosh --quiet \
  -u "${MONGO_ROOT_USERNAME}" \
  -p "${MONGO_ROOT_PASSWORD}" \
  --authenticationDatabase "${MONGO_AUTH_SOURCE}" \
  --eval 'db.adminCommand({ping: 1})'
```

## Rotación de logs de MongoDB

MongoDB escribe su log dentro del contenedor `mongoprod` en `/var/log/mongodb/mongod.log` (definido en `beacon/connections/mongo/mongod.conf`). Ese fichero está montado como bind mount, por lo que en el host corresponde a:

```text
${APP_LOG_DIR}/mongodb/mongod.log
# p. ej. /var/log/local/beacon/apps/mongodb/mongod.log
```

Sin rotación, `mongod.log` crece de forma indefinida y puede llegar a llenar la partición `/var/log`. La rotación se gestiona con `logrotate` ejecutado por `systemd --user`, sin privilegios de administrador, en coherencia con el despliegue rootless.

### Requisito: lingering

Para que los timers de usuario se ejecuten aunque no haya una sesión iniciada, el usuario que ejecuta Podman debe tener habilitado *lingering*:

```bash
loginctl show-user "$USER" -p Linger
```

Debe devolver `Linger=yes`. Si devuelve `Linger=no`, solicita a sistemas que lo habilite (requiere privilegios):

```bash
loginctl enable-linger <usuario>
```

### Configuración de logrotate

Se almacena en el directorio de configuración del usuario, en `~/.config/logrotate/beacon-mongo.conf`:

```text
/var/log/local/beacon/apps/mongo/mongod.log {
    size 100M
    rotate 7
    compress
    delaycompress
    missingok
    notifempty
    dateext
    dateformat -%Y%m%d-%H%M
    postrotate
        /usr/bin/podman container exists mongoprod && /usr/bin/podman kill --signal SIGUSR1 mongoprod || true
    endscript
}
```

- `size 100M`: rota cuando el fichero alcanza 100 MB.
- `rotate 7`: conserva las 7 últimas rotaciones.
- `compress` + `delaycompress`: comprime los históricos, dejando el último rotado sin comprimir hasta la siguiente vuelta.
- `missingok` + `notifempty`: no falla si el log no existe o está vacío.
- `dateext` + `dateformat`: añade fecha/hora al nombre del fichero rotado para trazabilidad (por ejemplo, `mongod.log-20260821-1200`).
- `postrotate`: envía `SIGUSR1` al contenedor `mongoprod` tras rotar (ver más abajo).

El fichero de estado lo genera el propio `logrotate` junto a la configuración: `~/.config/logrotate/beacon-mongo.state`.

### Servicio y timer de usuario

`~/.config/systemd/user/beacon-mongo-logrotate.service`:

```ini
[Unit]
Description=Rotate Beacon MongoDB logs

[Service]
Type=oneshot
ExecStart=/usr/sbin/logrotate -s %h/.config/logrotate/beacon-mongo.state %h/.config/logrotate/beacon-mongo.conf
```

Es `oneshot` porque `logrotate` se ejecuta, comprueba/rota y termina.

`~/.config/systemd/user/beacon-mongo-logrotate.timer`:

```ini
[Unit]
Description=Check Beacon MongoDB log rotation hourly

[Timer]
OnCalendar=hourly
Persistent=true
Unit=beacon-mongo-logrotate.service

[Install]
WantedBy=timers.target
```

El timer comprueba **cada hora** el estado del log; solo se rota cuando supera los 100 MB (`size 100M`). `Persistent=true` permite recuperar ejecuciones perdidas mientras el user manager no estuvo disponible.

### Activación

```bash
systemctl --user daemon-reload
systemctl --user enable --now beacon-mongo-logrotate.timer

systemctl --user status beacon-mongo-logrotate.timer
systemctl --user list-timers beacon-mongo-logrotate.timer
```

El timer debe quedar `enabled` y `active (waiting)`, con una próxima ejecución programada sobre `beacon-mongo-logrotate.service`.

### Por qué se envía `SIGUSR1` tras la rotación

`logrotate` renombra el fichero, pero el proceso `mongod` mantiene abierto el descriptor del fichero antiguo y seguiría escribiendo en él. Para que reabra el log recién creado, `postrotate` le envía `SIGUSR1`. MongoDB reabre su fichero al recibir esa señal porque `mongod.conf` declara:

```yaml
systemLog:
  destination: file
  path: /var/log/mongodb/mongod.log
  logAppend: true
  logRotate: reopen
```

Con `logRotate: reopen`, MongoDB no crea un fichero nuevo por su cuenta: reabre la ruta configurada, que es la que `logrotate` acaba de dejar disponible tras rotar.

### Comprobar la rotación

```bash
# Validar la configuración sin realizar cambios
/usr/sbin/logrotate -d \
  -s ~/.config/logrotate/beacon-mongo.state \
  ~/.config/logrotate/beacon-mongo.conf

# Consultar logs rotados
ls -lh /var/log/local/beacon/apps/mongo/mongod.log*

# Ver ejecuciones del servicio
journalctl --user -u beacon-mongo-logrotate.service
```

## Backup antes de actualizar

Haz backup antes de cambiar de versión, reconstruir el stack o modificar la configuración persistente.

Carga las variables del despliegue:

```bash
set -a
source .env
set +a
```

Crea el directorio de backup:

```bash
BACKUP_DIR="${HOME}/beacon_backup_$(date +%Y%m%d_%H%M%S)"
mkdir -p "${BACKUP_DIR}"
```

Detén el stack para obtener una copia consistente:

```bash
podman compose down
```

Guarda la configuración local:

```bash
cp .env "${BACKUP_DIR}/env"
cp conf/beacon_apache_reverse_proxy.conf \
  "${BACKUP_DIR}/beacon_apache_reverse_proxy.conf"
cp beacon/conf/conf.py "${BACKUP_DIR}/conf.py"
cp beacon/connections/mongo/conf.py \
  "${BACKUP_DIR}/mongo_conf.py"
```

`beacon/conf/conf.py` es configuración local editable desde Admin UI: cada guardado reescribe el fichero.

Guarda los datos persistentes:

```bash
tar -C "${BIND_ROOT}" \
  -cpf "${BACKUP_DIR}/beacon_bind_data.tar" .
```

Si `MONGO_BIND_ROOT` es distinto de `BIND_ROOT`, el `tar` anterior no incluye MongoDB. Guárdalo aparte:

```bash
tar -C "${MONGO_BIND_ROOT}" \
  -cpf "${BACKUP_DIR}/beacon_mongo_data.tar" runtime/mongo
```

Opcionalmente, guarda los logs:

```bash
tar -C "$(dirname "${APP_LOG_DIR}")" \
  -cpf "${BACKUP_DIR}/beacon_logs.tar" \
  "$(basename "${APP_LOG_DIR}")"
```

Guarda la revisión del código:

```bash
git rev-parse HEAD > "${BACKUP_DIR}/git_commit.txt"
git status --short > "${BACKUP_DIR}/git_status.txt"
```

Comprueba el backup:

```bash
ls -lh "${BACKUP_DIR}"
```

## Actualizar el despliegue

Guarda primero un backup siguiendo la sección anterior.

Actualiza el código:

```bash
cd /opt/containers_apps/beacon/beacon2-pi-api

git fetch --all --prune
git checkout main
git pull --ff-only
```

Revisa si existen variables nuevas:

```bash
diff -u .env.example .env
```

Con los contenedores detenidos, reaplica permisos:

```bash
./deploy/fix_permissions.sh
```

Reconstruye las imágenes:

```bash
podman compose build
```

Arranca:

```bash
podman compose up -d
```

Repite las comprobaciones posteriores.

## Rollback

Si la actualización falla, utiliza el backup realizado previamente.

Detén el stack:

```bash
podman compose down
```

Recupera el commit anterior:

```bash
PREVIOUS_COMMIT="$(cat "${BACKUP_DIR}/git_commit.txt")"
git checkout --detach "${PREVIOUS_COMMIT}"
```

Restaura `.env`:

```bash
cp "${BACKUP_DIR}/env" .env
chmod 0600 .env
```

Si es necesario restaurar también los datos persistentes:

```bash
set -a
source .env
set +a

rm -rf "${BIND_ROOT:?}/"*
tar -C "${BIND_ROOT}" \
  -xpf "${BACKUP_DIR}/beacon_bind_data.tar"
```

Si MongoDB está en un `MONGO_BIND_ROOT` distinto:

```bash
rm -rf "${MONGO_BIND_ROOT:?}/runtime/mongo"
tar -C "${MONGO_BIND_ROOT}" \
  -xpf "${BACKUP_DIR}/beacon_mongo_data.tar"
```

Repara permisos:

```bash
./deploy/fix_permissions.sh
```

Reconstruye y arranca:

```bash
podman compose build
podman compose up -d
```

Comprueba contenedores y endpoints.

Mantén la instalación en este commit mientras se investiga el problema. Una vez resuelta la causa del fallo y cuando quieras volver a la versión actual:

```bash
git checkout main
git pull --ff-only
```

## Reparar permisos

Ejecuta `fix_permissions.sh` cuando:

- se haya recreado o migrado el almacenamiento persistente;
- se hayan restaurado datos desde un backup;
- hayan cambiado propietarios en el host;
- hayan cambiado los UIDs o GIDs definidos en `.env`;
- Admin UI no pueda guardar configuraciones (error en botón "save");
- un contenedor falle con `Permission denied`;
- se hayan perdido o modificado las etiquetas SELinux;
- se haya movido la instalación a otra ruta.

Procedimiento:

```bash
podman compose down
./deploy/fix_permissions.sh
podman compose up -d
```

Comprueba una ruta dentro del namespace:

```bash
podman unshare stat -c '%a %u:%g %n' <ruta>
```

Comprueba su etiqueta SELinux:

```bash
ls -ldZ <ruta>
```

La etiqueta esperada en los bind mounts es:

```text
container_file_t:s0
```

No deben conservar niveles privados como:

```text
s0:c123,c456
```

Comprueba la ACL de Admin UI:

```bash
set -a
source .env
set +a

podman unshare getfacl \
  "${APP_ROOT}/beacon/conf/conf.py"
```

## Operaciones útiles

### Ver estado

```bash
podman compose ps
podman ps -a
```

### Ver logs del stack

```bash
podman compose logs --tail 200
```

### Ver logs de un servicio

```bash
podman compose logs --tail 200 beaconprod
podman compose logs --tail 200 admin-ui
podman compose logs --tail 200 db
podman compose logs --tail 200 idp
podman compose logs --tail 200 apache-beacon
```

### Seguir logs en tiempo real

```bash
podman logs -f beaconprod
```

### Reiniciar un servicio

```bash
podman compose restart <servicio>
```

### Detener el stack conservando los datos

```bash
podman compose down
```

### Arrancar el stack

```bash
podman compose up -d
```

### Reconstruir una imagen

```bash
podman compose build <servicio>
podman compose up -d <servicio>
```

### Consultar uso de almacenamiento

```bash
podman system df
podman info --format '{{.Store.GraphRoot}}'
```

### Restablecer permisos de un servicio concreto

Detén el servicio, repara sus permisos y vuelve a arrancarlo:

```bash
podman compose stop <servicio>
./deploy/fix_permissions.sh <servicio>
podman compose up -d <servicio>
```

Servicios admitidos:

- `db`(mongodb)
- `idp-db` (postgresql)
- `admin-ui`
- `beaconprod`
- `apache-beacon`
- `template-ui`

Para reparar todo el despliegue:

```bash
podman compose down
./deploy/fix_permissions.sh
podman compose up -d
```

## Troubleshooting

### `Permission denied` en un bind mount

Detén el stack y reaplica:

```bash
podman compose down
./deploy/fix_permissions.sh
podman compose up -d
```

### Gestionar usuarios administrativos

Consulta la sección [Gestión de usuarios administrativos](#7-gestión-de-usuarios-administrativos).

### Admin UI no puede guardar cambios

Un error como:

```text
PermissionError: [Errno 13] Permission denied
```

sobre un fichero en `/home/app/web/beacon/` indica que falta la ACL del UID interno de Admin UI.

Repara los permisos:

```bash
podman compose stop admin-ui
./deploy/fix_permissions.sh admin-ui
podman compose up -d admin-ui
```

### MongoDB no arranca por ownership

```bash
podman compose down
./deploy/fix_permissions.sh
podman compose up -d db

podman logs mongoprod 2>&1 | tail -100
```

### PostgreSQL no puede modificar sus datos

El servicio `idp-db` no debe declarar:

```yaml
user: "999:999"
```

Su entrypoint necesita arrancar como root del namespace.

Después de corregir Compose:

```bash
podman compose down
./deploy/fix_permissions.sh
podman compose up -d idp-db idp
```

### Apache devuelve `502 Bad Gateway`

Comprueba los servicios de destino:

```bash
podman ps -a

podman logs beaconprod 2>&1 | tail -100
podman logs template-ui 2>&1 | tail -100
podman logs admin-ui 2>&1 | tail -100
podman logs apache-beacon 2>&1 | tail -100
```

### El Compose contiene una variable sin definir

```bash
podman compose config
```

Revisa `.env` y compáralo con:

```bash
diff -u .env.example .env
```

### Ingesta de datasets y variantes

La ingesta no se ejecuta desde este Compose.

Se utiliza la instalación independiente de `impact-tools`:

```bash
impact-tools beacon ingest dataset ...
impact-tools beacon ingest variants ...
```

La documentación específica de los formatos de entrada y comandos se mantiene en el repositorio de `impact-tools`.
