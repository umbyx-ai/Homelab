# Backups

Copias **semanales** de `~/homelab` y de los archivos de Nextcloud con
[restic](https://restic.net): cifradas, deduplicadas (cada copia solo guarda lo
que ha cambiado) y con retención automática. El repositorio está en el HDD de
1 TB (`/mnt/hdd/restic`).

## Qué se copia

- Todo `~/homelab` (compose, `.env` y datos de cada servicio), excepto:
  - `monitoring/prometheus-data`: histórico de métricas, se regenera solo.
  - `homepage/config/logs`: logs de Homepage.
  - `nextcloud/data/db`: los ficheros en vivo de MariaDB. En su lugar se copia el
    volcado `nextcloud/data/db-dump.sql`, que se genera en cada copia.
  - `.git`: ya está en GitHub.
- Los archivos de Nextcloud en el SSD: `/mnt/ssd/nextcloud`.

## Cómo se hace una copia sin corromper datos

1. **Minecraft**: `save-all flush` vuelca el mundo a disco y `save-off` pausa el
   autoguardado mientras se copia. El servidor sigue encendido.
2. **Uptime Kuma, Grafana, NPM y Portainer** (bases de datos SQLite) se paran
   unos segundos durante la copia. `docker pause` no sirve porque deja colgado el
   healthcheck de Uptime Kuma.
3. **Nextcloud** se pone en modo mantenimiento, se vuelca su base de datos con
   `mariadb-dump --single-transaction` y se copian sus archivos. Los clientes de
   sincronización esperan y siguen solos al terminar.
4. **Pi-hole** no se para, para no cortar el DNS de la red.
5. Al terminar (o si algo falla) todo vuelve a arrancar y se reactiva el guardado.

Si el HDD o el SSD no están montados, el script no hace nada y termina con error.

## Cuándo

El timer `homelab-backup.timer` lanza `backup.sh` cada **domingo a las 04:00** (con
hasta 10 minutos de margen aleatorio). Si la Pi estaba apagada, la copia se hace
al encenderla.

```bash
systemctl list-timers homelab-backup.timer        # próxima ejecución
journalctl -u homelab-backup.service -n 50        # log de la última copia
sudo systemctl start homelab-backup.service       # lanzar una copia ahora
```

## Retención

Se guardan las últimas **8 copias semanales** (2 meses) y **12 mensuales** (1 año).
Después de cada copia se verifica el 5 % de los datos del repositorio al azar.

## Configuración

```bash
cp backups/backup.env.example backups/backup.env   # ajustar el destino
sudo sh -c "umask 077; head -c 32 /dev/urandom | base64 > /root/.restic-password"
sudo restic -r /mnt/hdd/restic --password-file /root/.restic-password init
sudo cp backups/homelab-backup.service backups/homelab-backup.timer /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now homelab-backup.timer
```

> **La contraseña de `/root/.restic-password` es imprescindible para restaurar.**
> Si se pierde junto con la Pi, los backups no se pueden abrir. Guárdala también
> fuera de la Pi (por ejemplo, en un gestor de contraseñas).

## Restaurar

```bash
source backups/backup.env; export RESTIC_REPOSITORY RESTIC_PASSWORD_FILE
sudo -E restic snapshots                                    # ver copias
sudo -E restic restore latest --target /tmp/restore          # restaurar todo aparte
sudo -E restic restore latest --target /tmp/restore \
  --include /home/umbyx/homelab/minecraft/data/world         # solo el mundo
sudo -E restic restore latest --target /tmp/restore \
  --include /mnt/ssd/nextcloud/<usuario>/files/<carpeta>     # una carpeta de Nextcloud
```

Para volver a poner un servicio en marcha: parar su contenedor, copiar sus datos
desde `/tmp/restore` a su carpeta en `~/homelab` y arrancarlo.

**Nextcloud completo**: restaurar `/mnt/ssd/nextcloud` y `nextcloud/data/html`,
arrancar solo `nextcloud-db`, cargar el volcado
(`docker exec -i nextcloud-db sh -c "MYSQL_PWD=\"\$MARIADB_PASSWORD\" mariadb -u\"\$MARIADB_USER\" \"\$MARIADB_DATABASE\"" < nextcloud/data/db-dump.sql`),
arrancar el resto y ejecutar `docker exec -u www-data nextcloud php occ files:scan --all`.
Para recuperar un solo archivo basta con copiarlo a su carpeta y lanzar ese `files:scan`.
