# Instalación y actualización de Beacon AF ISCIII con Podman rootless

Esta guía describe el despliegue institucional de Beacon v2 AF de ISCIII-CIBER mediante Podman rootless.

Se utiliza tanto para una instalación nueva como para actualizar o recrear los contenedores conservando los datos persistentes existentes.

El stack incluye:

- Beacon API.
- Admin UI.
- MongoDB.
- Mongo Express.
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
│   ├── beacon/          # configuración compartida por API y Admin UI
│   ├── conf/            # configuración de Apache
│   └── template-ui/     # configuración y recursos de Template UI
└── runtime/
    └── admin-ui/
        └── db.sqlite3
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
├── mongodb/
│   └── mongod.log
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
- `SECRET_KEY` de Django;
- UIDs y GIDs internos de los servicios.

El fichero contiene secretos y está excluido mediante `.gitignore`.

No añadas contraseñas reales a `.env.example`.

Cuando se actualice el repositorio, compara la plantilla con el fichero local:

```bash
diff -u .env.example .env
```

No copies directamente `.env.example` sobre una configuración existente.

Sustituye todos los `CHANGE_ME` y revisa estos valores también para una estación de trabajo o preproducción:

| Variables | Acción |
| --- | --- |
| `MONGO_ROOT_PASSWORD` | Sustituir los placeholders por secretos independientes. |
| `SECRET_KEY` | Generar un secreto de Django y conservarlo entre recreaciones. |
| `MONGO_EXPRESS_USERNAME`, `MONGO_EXPRESS_PASSWORD` | Configurar explícitamente; la plantilla los deja vacíos. |
| `MONGO_BIND_ROOT` | Usar un directorio en un disco con al menos 500 GB disponibles; reservar 1 TB o más según el volumen de datos previsto. Puede coincidir con `BIND_ROOT` si ese sistema de archivos dispone de espacio suficiente. |
| `PUBLIC_HOST`, `API_PUBLIC_HOST` | Dos nombres distintos que resuelvan al servidor donde se despliega. Los nombres institucionales de la plantilla no se adaptan automáticamente a preproducción. |
| `PUBLIC_SCHEME`, `PUBLIC_PORT` | Esquema y puerto vistos por el navegador. Actualmente Apache sirve HTTP, incluso en el puerto 8443. Cambiar a `https` no configura TLS. |
| Puertos publicados | Comprobar que no estén ocupados por otras aplicaciones. |

Para generar `SECRET_KEY` sin instalar Django en el host:

```bash
python3 -c 'import secrets; print(secrets.token_urlsafe(64))'
```

Copiar la salida en `SECRET_KEY` de `.env` y conservarla entre recreaciones. No generar una clave nueva en cada arranque.

### Sincronizar Apache, Beacon y Template UI

Después de rellenar `.env`, ejecutar desde el clon de instalación (requiere Python 3):

```bash
bash deploy/configure_public_endpoints.sh
```

El script inicializa `${BIND_ROOT}/etc/` a partir de la configuración del clon si todavía no existe y sincroniza allí nombres, cabeceras, URLs y CORS desde `.env`. No modifica el repositorio ni sustituye otros ajustes existentes. Repetir si cambian los endpoints. La lista CORS se reemplaza: añadir después cualquier origen de desarrollo adicional. En una instalación activa, detener el stack antes y recrearlo después. El script no configura DNS ni el Forti.

## Certificados y TLS

Apache y Beacon sirven HTTP dentro de la VM. El esquema público depende de cómo se accede a cada entorno:

| `.env` | Equipo local: HTTP directo | VM pre/pro: HTTPS terminado en Forti |
| --- | --- | --- |
| `PUBLIC_SCHEME` | `http` | `https` |
| `PUBLIC_PORT` | `8443` | `443` (confirmar con sistemas) |
| `APACHE_PORT` | `8443` | Puerto HTTP de destino en la VM, por ejemplo `8443` |
| `PUBLIC_HOST`, `API_PUBLIC_HOST` | Nombres que resuelvan al equipo | DNS públicos asignados por sistemas |

`PUBLIC_SCHEME` y `PUBLIC_PORT` corresponden a la URL del navegador; `APACHE_PORT` es el puerto HTTP de la VM. En local, usar HTTP y el mismo puerto en ambos. En pre/pro, sistemas configura los certificados y la terminación HTTPS en el Forti, que reenvía por HTTP a Apache conservando el `Host` público. Confirmar con sistemas los puertos de cada VM y restringir el acceso HTTP a los proxies autorizados.

Tras rellenar `.env`, ejecutar `bash deploy/configure_public_endpoints.sh`: sincroniza las URLs y cabeceras necesarias. No se requieren certificados ni cambios manuales de TLS en Beacon o Apache para este esquema.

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
- configura la base SQLite de Admin UI;
- prepara los logs;
- configura los certificados;
- aplica etiquetas SELinux `container_file_t:s0`;
- elimina niveles MCS privados residuales;
- aplica ACL para que Admin UI pueda modificar la configuración de Beacon.

La configuración editable vive en `${BIND_ROOT}/etc/beacon/`, compartida por API (solo lectura) y Admin UI (escritura). Incluye `conf/conf.py`, la conexión MongoDB, datasets, permisos, proveedores de identidad y configuración de entry types. El código del repositorio se monta en Admin UI en modo de solo lectura.

La inicialización conserva las configuraciones existentes. En una instalación previa, ejecutarla con el stack detenido y los ajustes locales todavía presentes en el clon; así se copian también los cambios guardados por Admin UI. No restaurar primero las plantillas de Git. Los arranques posteriores utilizan la copia persistente.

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

Las ACL se aplican sobre la configuración persistente, no sobre Git. Actualizar el código no requiere restaurarlas. Si se sustituyen manualmente ficheros persistentes o se restaura un backup, volver a ejecutar `fix_permissions.sh` con los servicios afectados detenidos. Tras sustituir un fichero montado individualmente, recrear los contenedores para que vean la nueva copia.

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
mongoprod
mongo-express
template-ui
apache-beacon
```

Los nombres concretos se obtienen de `.env`.

## Gestión de usuarios administrativos

Los usuarios administrativos se gestionan de forma independiente en Admin UI y MongoDB.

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

El script comprueba el acceso a Template UI, Beacon API, Admin UI y Mongo Express. Todos los endpoints deben devolver OK.

```text
  OK    Template UI              HTTP 200
  OK    Beacon API (main host)   HTTP 200
  OK    Beacon API (API host)    HTTP 200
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
```

La configuración editable está en `${BIND_ROOT}/etc/` y queda incluida en el siguiente backup, junto con los datos persistentes.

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
  "${BIND_ROOT}/etc/beacon/conf/conf.py"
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
