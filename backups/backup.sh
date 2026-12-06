#!/usr/bin/env bash
# Backup diario de ~/homelab y de los archivos de Nextcloud con restic.
# Uso: sudo backups/backup.sh   (lee la configuración de backups/backup.env)
# Lo lanza cada noche el timer homelab-backup.timer (ver backups/README.md).
set -euo pipefail
umask 077

HERE="$(cd "$(dirname "$0")" && pwd)"
HOMELAB="$(dirname "$HERE")"
source "$HERE/backup.env"
export RESTIC_REPOSITORY RESTIC_PASSWORD_FILE
NEXTCLOUD_FILES="${NEXTCLOUD_FILES:-/mnt/ssd/nextcloud}"
NC_DUMP="$HOMELAB/nextcloud/data/db-dump.sql"

log() { echo "[$(date "+%F %T")] $*"; }

# El repositorio vive en el HDD: si no está montado no existe la carpeta y no
# se hace nada (así nunca se llena la microSD por error).
[[ -d $RESTIC_REPOSITORY ]] || { log "ERROR: no encuentro $RESTIC_REPOSITORY (¿está montado el disco?)"; exit 1; }
[[ -d $NEXTCLOUD_FILES ]] || { log "ERROR: no encuentro $NEXTCLOUD_FILES (¿está montado el SSD?)"; exit 1; }

# Contenedores con bases de datos SQLite: se paran durante la copia para que
# no escriban a medias. Pi-hole no se para para no cortar el DNS.
# (docker pause no sirve: deja colgado el healthcheck de Uptime Kuma.)
STOP=(uptime-kuma grafana npm portainer)

occ() { docker exec -u www-data nextcloud php occ "$@"; }

resume() {
  log "Reanudando servicios"
  occ maintenance:mode --off >/dev/null 2>&1 || true
  docker start "${STOP[@]}" >/dev/null 2>&1 || true
  docker exec minecraft rcon-cli save-on >/dev/null 2>&1 || true
}
trap resume EXIT

log "Minecraft: guardando el mundo y pausando el autoguardado"
docker exec minecraft rcon-cli save-all flush >/dev/null
docker exec minecraft rcon-cli save-off >/dev/null
sleep 5

log "Parando: ${STOP[*]}"
docker stop "${STOP[@]}" >/dev/null

# Nextcloud en mantenimiento: los clientes esperan y no se cambia nada mientras
# se vuelca la base de datos y se copian los archivos del SSD.
log "Nextcloud: modo mantenimiento y volcado de la base de datos"
occ maintenance:mode --on >/dev/null
docker exec nextcloud-db sh -c "MYSQL_PWD=\"\$MARIADB_PASSWORD\" exec mariadb-dump --single-transaction --default-character-set=utf8mb4 -u\"\$MARIADB_USER\" \"\$MARIADB_DATABASE\"" > "$NC_DUMP"

log "Copiando $HOMELAB y $NEXTCLOUD_FILES"
restic backup "$HOMELAB" "$NEXTCLOUD_FILES" \
  --tag homelab \
  --exclude "$HOMELAB/monitoring/prometheus-data" \
  --exclude "$HOMELAB/homepage/config/logs" \
  --exclude "$HOMELAB/nextcloud/data/db" \
  --exclude "$HOMELAB/.git"

resume
trap - EXIT

log "Aplicando retención: 7 diarias, 8 semanales, 12 mensuales"
restic forget --tag homelab --keep-daily 7 --keep-weekly 8 --keep-monthly 12 --prune

log "Verificando el repositorio (5% de los datos)"
restic check --read-data-subset 5%

log "Backup terminado"
