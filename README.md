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
├── 01-setup-entorno.sh       # Docker + despliegue + fail2ban opcional
├── 02-setup-usuarios.sh      # usuarios, grupos y permisos
├── 03-setup-firewall.sh      # UFW + reglas DOCKER-USER
├── db-init/
│   └── 01-create-dbs.sh      # crea BBDD y usuarios en el primer arranque
└── docs/
    ├── MEMORIA.md
    └── ESTUDIO.md
```

## Requisitos

- Ubuntu Server con Docker Engine y Docker Compose v2.
- 2 GB de RAM y 4 GB de swap (recomendado para Joomla + Nextcloud).
- Acceso SSH por clave con un usuario administrador no root (con `sudo`).
- Salida a Internet (descarga de imágenes y de la app `groupfolders`).
- En el Security Group de AWS deben estar abiertos:
  **22/tcp, 8080/tcp, 8081/tcp, 3000/tcp, 3001/tcp y 2222/tcp**.

## Puesta en marcha desde cero

```bash
git clone <URL_DEL_REPOSITORIO> pyme-infra
cd pyme-infra

# 1. Configurar secretos (NO se versiona)
cp .env.example .env
chmod 600 .env
${EDITOR:-nano} .env

# 2. Levantar el entorno (instala Docker si falta y espera a los servicios)
./01-setup-entorno.sh

# 3. Crear usuarios, grupos, repositorio y carpetas compartidas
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

## Acceso por nombre

Añadir en `/etc/hosts` del equipo cliente (sustituir por la IP pública actual):

```text
54.234.247.236  joomla.local gitea.local nextcloud.local kuma.local
```

En el propio servidor se añade la misma lista apuntando a `127.0.0.1`.

| Servicio | URL | Puerto host | Red |
|---|---|---|---|
| Joomla | http://joomla.local:8080 | 8080 | frontend + backend |
| Gitea web | http://gitea.local:3000 | 3000 | frontend + backend |
| Gitea SSH | ssh://git@gitea.local:2222 | 2222 | frontend + backend |
| Nextcloud | http://nextcloud.local:8081 | 8081 | frontend + backend |
| Uptime Kuma | http://kuma.local:3001 | 3001 | frontend |
| MariaDB | — (sin puerto publicado) | — | backend (internal) |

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

- **Secretos fuera de Git**: `.env`, `*.pem` y `*.key` están en `.gitignore`.
  `.env.example` solo contiene placeholders.
- **Base de datos aislada**: `db` solo está en la red `backend` (`internal: true`)
  y no publica puertos. Las aplicaciones la alcanzan por el nombre `db`.
- **UFW**: política de entrada `deny`, salida `allow`; solo se abren 22, 8080,
  8081, 3000, 3001 y 2222.
- **DOCKER-USER**: Docker publica puertos saltándose UFW; se añade una allowlist
  por puerto original (`--ctorigdstport`) y se descarta el resto del tráfico
  entrante hacia contenedores.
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

# Comprobar el firewall
sudo ufw status verbose
sudo iptables -L DOCKER-USER -n -v
```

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

## Pendiente

- Abrir en el Security Group de AWS los puertos indicados en *Requisitos*.
- Configurar el remoto de Git y hacer `git push`.
- Las copias de seguridad y el reverse proxy quedan fuera del alcance mínimo.
