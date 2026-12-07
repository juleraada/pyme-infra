# PYME — Servicios empresariales virtualizados

Infraestructura de una pequeña empresa desplegada con **Docker Compose** sobre una
instancia **EC2 Ubuntu**. Incluye:

| Servicio | Función | Imagen |
|---|---|---|
| Joomla | Web corporativa | `joomla:5-apache` |
| Gitea | Herramienta de TI (Git) | `gitea/gitea:latest` |
| Nextcloud | Repositorio documental | `nextcloud:apache` |
| MariaDB | Base de datos compartida | `mariadb:11` |
| Uptime Kuma | Monitorización (ya existente) | `louislam/uptime-kuma:1` |
| Nginx | Reverse proxy HTTPS (certificado autofirmado) | `nginx:alpine` |

Cada aplicación usa su propio usuario de base de datos (`joomla_db`, `gitea_db`,
`nextcloud_db`); nunca se usa `root` desde las aplicaciones. La base de datos vive
en una red Docker interna sin puertos publicados.

> Uptime Kuma y fail2ban ya estaban desplegados y se han dejado como estaban.

## Estructura del repositorio

```text
.
├── docker-compose.yml
├── .env.example              # plantilla SIN secretos
├── .gitignore                # excluye .env y claves
├── 01-setup-entorno.sh       # Docker + certificado + despliegue + fail2ban
├── 02-setup-usuarios.sh      # usuarios, grupos, permisos y ajustes del proxy
├── 03-gen-cert.sh            # certificado autofirmado multi-SAN (idempotente)
├── 03-setup-firewall.sh      # UFW + reglas DOCKER-USER
├── nginx/conf.d/pyme.conf    # virtual hosts HTTPS (un server{} por nombre)
├── certs/                    # certificado y clave (NO se versiona)
├── db-init/
│   └── 01-create-dbs.sh      # crea BBDD y usuarios en el primer arranque
└── docs/
    ├── MEMORIA.md
    ├── ESTUDIO.md
    └── EVIDENCIAS.md
```

## Requisitos

- Ubuntu Server con Docker Engine y Docker Compose v2.
- 2 GB de RAM y 4 GB de swap (recomendado para Joomla + Nextcloud).
- Acceso SSH por clave con un usuario administrador no root (con `sudo`).
- Salida a Internet (descarga de imágenes y de la app `groupfolders`).
- En el Security Group de AWS deben estar abiertos:
  **22/tcp, 80/tcp, 443/tcp y 2222/tcp**. Los puertos 8080, 8081, 3000 y 3001
  ya no se publican; deben cerrarse en el Security Group.

## Puesta en marcha desde cero

```bash
git clone <URL_DEL_REPOSITORIO> pyme-infra
cd pyme-infra

# 1. Configurar secretos (NO se versiona)
cp .env.example .env
chmod 600 .env
${EDITOR:-nano} .env

# 2. Levantar el entorno (genera el certificado si falta, instala Docker si
#    falta y espera a los servicios por HTTPS)
./01-setup-entorno.sh

# 3. Crear usuarios, grupos, repositorio, carpetas y ajustes del proxy
./02-setup-usuarios.sh

# 4. Activar firewall y reglas de Docker
sudo ./03-setup-firewall.sh
```

Notas:

- `db-init/01-create-dbs.sh` solo se ejecuta cuando el volumen `pyme_db_data`
  está vacío. Si se modifica `.env` después, hay que alinear las contraseñas
  dentro de MariaDB (ver *Solución de problemas*).
- Joomla 5 exige contraseñas de **12 caracteres o más** para el administrador.
- Nextcloud exige **10 caracteres o más** para los usuarios creados con `occ`.
- Si no se quiere tocar fail2ban, poner `INSTALL_FAIL2BAN="no"` en `.env`.
- `03-gen-cert.sh` crea `certs/server.crt` y `certs/server.key` (365 días, SAN
  para los cuatro nombres). Es idempotente: no regenera si el certificado sigue
  vigente. `certs/` y `*.key` están excluidos de Git.
- El certificado es **autofirmado**: el navegador mostrará un aviso de
  seguridad la primera vez. Es esperado; se acepta la excepción.

## Acceso por nombre

Añadir en `/etc/hosts` del equipo cliente (sustituir por la IP pública actual):

```text
98.94.7.190  joomla.local gitea.local nextcloud.local kuma.local
```

En el propio servidor se añade la misma lista apuntando a `127.0.0.1`.

> La IP pública actual es `98.94.7.190`. Al no haber Elastic IP, cambia si se
> detiene y arranca la instancia; en ese caso hay que actualizar esta línea en el
> cliente. Los nombres, el certificado y la configuración no cambian.

| Servicio | URL | Puerto host | Red |
|---|---|---|---|
| Joomla | https://joomla.local | 443 (nginx) | frontend + backend |
| Gitea web | https://gitea.local | 443 (nginx) | frontend + backend |
| Gitea SSH | ssh://git@gitea.local:2222 | 2222 | frontend + backend |
| Nextcloud | https://nextcloud.local | 443 (nginx) | frontend + backend |
| Uptime Kuma | https://kuma.local | 443 (nginx) | frontend |
| MariaDB | — (sin puerto publicado) | — | backend (internal) |

El puerto 80 solo responde con un `301` hacia `https://`. Los antiguos puertos
8080, 8081, 3000 y 3001 ya no están publicados; solo son accesibles desde la red
Docker `frontend` a través de nginx.

## Usuarios y roles

Las contraseñas se definen en `.env` y no se incluyen en el repositorio.

| Servicio | Usuario | Rol |
|---|---|---|
| Joomla | `joomla_admin` | Super Users |
| Joomla | `joomla_editor` | Editor |
| Joomla | `joomla_lector` | Registered |
| Gitea | `gitea_admin` | Administrador del sitio |
| Gitea | `gitea_editor` | Escritura en `pyme/docs` |
| Gitea | `gitea_lector` | Lectura en `pyme/docs` |
| Nextcloud | `nextcloud_admin` | Administrador |
| Nextcloud | `nextcloud_editor` | Grupo `editores` |
| Nextcloud | `nextcloud_lector` | Grupo `lectores` |

Nextcloud:

- `Documentacion`: `editores` lectura/escritura, `lectores` solo lectura.
- `Edicion`: `editores` lectura/escritura, `lectores` sin acceso.

## Seguridad

- **Secretos fuera de Git**: `.env`, `*.pem`, `*.key`, `certs/` y `*.bak` están
  en `.gitignore`. `.env.example` solo contiene placeholders.
- **Base de datos aislada**: `db` solo está en la red `backend` (`internal: true`)
  y no publica puertos. Las aplicaciones la alcanzan por el nombre `db`.
- **TLS**: nginx termina HTTPS en el 443 con un certificado autofirmado
  multi-SAN; el 80 solo redirige con `301`. Las aplicaciones ya no publican
  puertos al exterior.
- **UFW**: política de entrada `deny`, salida `allow`; solo se abren 22, 80, 443
  y 2222.
- **DOCKER-USER**: Docker publica puertos saltándose UFW; se añade una allowlist
  por puerto original (`--ctorigdstport`) para 80, 443 y 2222, y se descarta el
  resto del tráfico entrante hacia contenedores.
- **SSH**: acceso solo con clave, sin root. `sshd_config` no se modifica.
- **fail2ban**: ya estaba configurado; no se ha modificado.

## Operación

```bash
# Estado y logs
docker compose ps
docker compose logs -f --tail=100 joomla
docker compose logs -f --tail=100 gitea

# Reiniciar un servicio
docker compose restart joomla

# Redesplegar tras un cambio en el repositorio
git pull
docker compose up -d

# Comprobar HTTPS por nombre (sin depender de /etc/hosts)
for h in joomla.local nextcloud.local gitea.local kuma.local; do
  curl -kI --resolve "$h:443:127.0.0.1" "https://$h/"
done

# Comprobar el firewall
sudo ufw status verbose
sudo iptables -L DOCKER-USER -n -v
```

## Tras reiniciar el host

Los contenedores tienen `restart: unless-stopped` y UFW persiste, pero las reglas
de `DOCKER-USER` no son persistentes. Después de un reinicio hay que restaurarlas:

```bash
cd /home/EC2PRO/pyme-infra
sudo ./03-setup-firewall.sh
```

El script es idempotente y vuelve a dejar UFW y `DOCKER-USER` en el estado final
(22, 80, 443 y 2222 permitidos; resto descartado). Si la instancia se detuvo y
arrancó, la IP pública puede haber cambiado: actualizar `/etc/hosts` del cliente.

## Solución de problemas

### `Error 1045 Access denied for user 'joomla_db'/'gitea_db'`

Síntoma: los contenedores reinician en bucle y MariaDB registra
`Access denied for user ... (using password: YES)`.

Causa habitual: el volumen `pyme_db_data` se creó antes de que existiera
`db-init/01-create-dbs.sh`, por lo que los scripts de inicialización nunca se
ejecutaron.

Solución:

```bash
# 1. Comprobar que existen las BBDD/usuarios
docker compose exec db mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" -e "SELECT user,host FROM mysql.user;"

# 2. Relanzar el init de forma idempotente (lee las variables del contenedor)
docker exec -i pyme-db-1 bash -s < db-init/01-create-dbs.sh

# 3. Reiniciar las aplicaciones
docker compose restart gitea joomla
```

### Joomla: `Initialization is incomplete... .joomla-initializing`

Una instalación fallida deja el directorio `.joomla-initializing` en el volumen.
Con la base de datos ya operativa:

```bash
docker compose stop joomla
docker run --rm -v pyme_joomla_data:/var/www/html alpine rm -rf /var/www/html/.joomla-initializing
docker compose start joomla
```

### Contraseña rechazada por longitud

- Joomla: mínimo 12 caracteres (`JOOMLA_PASSWORD`).
- Nextcloud: mínimo 10 caracteres para usuarios creados con `occ`
  (`NEXTCLOUD_PASSWORD`).

### Nextcloud muestra el instalador

Si la base de datos no estaba lista en el primer arranque, la instalación
automática no se completa. Con la BBDD creada:

```bash
docker compose exec -u www-data nextcloud php occ maintenance:install \
  --database mysql --database-name nextcloud --database-user nextcloud_db \
  --database-pass "$NEXTCLOUD_DB_PASSWORD" --database-host db \
  --admin-user nextcloud_admin --admin-pass "$APP_PASSWORD" \
  --data-dir /var/www/html/data
```

### El navegador avisa del certificado

Es normal: el certificado es autofirmado y no lo firma una CA pública. Aceptar
la excepción o usar `curl -k`. En producción se sustituiría por un certificado
de Let's Encrypt.

### `502 Bad Gateway` en nginx

Síntoma: nginx responde 502 en un nombre. Causa: el servicio de destino no está
arrancado o no está en la red `frontend`. Solución:

```bash
docker compose ps
docker compose logs --tail=100 nginx
docker compose logs --tail=100 joomla   # o gitea/nextcloud/kuma
docker compose up -d
```

### Nextcloud redirige en bucle o genera enlaces `http://`

Comprobar los ajustes del proxy:

```bash
docker compose exec -u www-data nextcloud php occ config:system:get trusted_proxies
docker compose exec -u www-data nextcloud php occ config:system:get overwriteprotocol
docker compose exec -u www-data nextcloud php occ config:system:get overwritehost
```

Deben ser la subred de `pyme_frontend`, `https` y `nextcloud.local`. Se
reaplican ejecutando `./02-setup-usuarios.sh`.

### Joomla genera enlaces `http://`

Comprobar `behind_loadbalancer`:

```bash
docker compose exec -u www-data joomla php cli/joomla.php config:get behind_loadbalancer
```

Debe valer `1`. Se aplica al ejecutar `./01-setup-entorno.sh` o con
`config:set behind_loadbalancer=1`.

## Pendiente

- Confirmar en el Security Group de AWS que están abiertos **22, 80, 443 y
  2222** y cerrados **8080, 8081, 3000 y 3001**. El firewall del host y el
  compose ya bloquean los antiguos, pero conviene retirarlos también en AWS.
- Configurar el remoto de Git y hacer `git push` (pendiente del compañero).
- Las copias de seguridad quedan fuera del alcance mínimo.
- Si se necesita una IP fija entre reinicios, asignar una **Elastic IP**.
