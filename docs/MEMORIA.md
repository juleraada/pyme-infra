# Memoria técnica — Despliegue de servicios empresariales virtualizados

**Proyecto:** PYME con Joomla, Gitea y Nextcloud sobre Docker Compose
**Plataforma:** AWS EC2, Ubuntu Server 26.04 LTS
**Fecha:** 6 de diciembre de 2026
**Repositorio:** `pyme-infra` (Git local; remoto pendiente)

---

## 1. Resumen ejecutivo

Se ha desplegado una infraestructura para una pequeña empresa con tres servicios
independientes y una base de datos común:

- **Joomla 5.4.12** como web corporativa.
- **Gitea 28.4.0** como herramienta de TI para alojar repositorios Git.
- **Nextcloud 35.0.3** como repositorio documental, con grupos y carpetas
  compartidas con permisos diferenciados.
- **MariaDB 11.8.10** con una base de datos y un usuario por servicio.
- **Uptime Kuma** y **fail2ban** ya estaban desplegados y se han mantenido sin
  cambios (no forman parte del alcance mínimo implementado).

Todo el despliegue es reproducible con Docker Compose, un fichero `.env` para
secretos, scripts de inicialización y un firewall UFW con allowlist para Docker.

## 2. Alcance

Se han cubierto únicamente los **requisitos mínimos** del enunciado:

- Tres servicios accesibles por nombre y en puertos distintos.
- Base de datos en red interna, sin acceso desde fuera.
- Tres perfiles con roles distintos en cada servicio.
- Nextcloud con dos grupos y dos carpetas compartidas con permisos distintos.
- Usuario administrador no root con SSH por clave.
- Firewall activo con denegación por defecto.
- Secretos fuera del repositorio.
- Sistema actualizado.
- Despliegue reproducible desde Git.

No se han realizado ampliaciones: no hay reverse proxy, HTTPS, copias de
seguridad ni identidad centralizada. Uptime Kuma y fail2ban son preexistentes.

## 3. Arquitectura

```mermaid
flowchart TB
    U["Usuario / navegador"] -->|"22/tcp"| SSH["SSH (EC2PRO)"]
    U -->|"8080/tcp"| J["Joomla 5"]
    U -->|"3000/tcp + 2222/tcp"| G["Gitea"]
    U -->|"8081/tcp"| N["Nextcloud"]
    U -->|"3001/tcp"| K["Uptime Kuma"]

    subgraph EC2["EC2 Ubuntu · 54.234.247.236"]
        subgraph FE["red frontend (bridge)"]
            J
            G
            N
            K
        end
        subgraph BE["red backend (internal: true)"]
            DB[("MariaDB 11")]
        end
        J --- DB
        G --- DB
        N --- DB
    end
```

Decisiones de diseño:

- **Una sola instancia de MariaDB** con tres bases de datos y tres usuarios
  independientes, en lugar de tres contenedores de base de datos. Reduce consumo
  (2 GB de RAM) y cumple el aislamiento lógico.
- **Red `backend` interna**: `internal: true` elimina la puerta de enlace y el
  NAT; la base de datos no es alcanzable desde fuera de Docker. Solo Joomla,
  Gitea y Nextcloud están conectados a ella.
- **Red `frontend`**: salida a Internet para que las aplicaciones puedan
  descargar dependencias (por ejemplo, la app `groupfolders` de Nextcloud).
- **Sin reverse proxy**: cada servicio publica su propio puerto, como permite el
  enunciado.

## 4. Nombres, IPs y puertos

| Elemento | Nombre / contenedor | IP interna | Puerto host | URL |
|---|---|---|---|---|
| Joomla | `pyme-joomla-1` | 172.19.0.4 (backend) / 172.18.0.4 (frontend) | 8080 | http://joomla.local:8080 |
| Gitea web | `pyme-gitea-1` | 172.19.0.5 / 172.18.0.5 | 3000 | http://gitea.local:3000 |
| Gitea SSH | `pyme-gitea-1` | 172.19.0.5 / 172.18.0.5 | 2222 | ssh://git@gitea.local:2222 |
| Nextcloud | `pyme-nextcloud-1` | 172.19.0.3 / 172.18.0.3 | 8081 | http://nextcloud.local:8081 |
| Uptime Kuma | `pyme-kuma-1` | 172.18.0.2 (frontend) | 3001 | http://kuma.local:3001 |
| MariaDB | `pyme-db-1` | 172.19.0.2 (backend) | — | solo red interna |
| Host EC2 | — | 172.31.26.14 (privada) | 22 | 54.234.247.236 (pública) |

Redes Docker:

| Red | Subred | `internal` | Contenedores |
|---|---|---|---|
| `pyme_frontend` | 172.18.0.0/16 | no | Joomla, Gitea, Nextcloud, Kuma |
| `pyme_backend` | 172.19.0.0/16 | sí | MariaDB, Joomla, Gitea, Nextcloud |

Resolución por nombre: entradas en `/etc/hosts` del servidor y de los clientes
(ver README). No se ha desplegado dnsmasq.

## 5. Despliegue

### 5.1 Ficheros

```text
pyme-infra/
├── docker-compose.yml
├── .env                 # secretos, fuera de Git
├── .env.example         # plantilla sin secretos
├── .gitignore
├── 01-setup-entorno.sh
├── 02-setup-usuarios.sh
├── 03-setup-firewall.sh
├── db-init/01-create-dbs.sh
└── docs/{MEMORIA.md,ESTUDIO.md}
```

### 5.2 Docker Compose

Puntos clave del `docker-compose.yml`:

- `name: pyme`: fija el nombre del proyecto. Los volúmenes se llaman
  `pyme_*`, por lo que mover el directorio del proyecto no los recrea.
- `db`:
  - Solo red `backend` y **sin `ports`**: no hay puerto publicado.
  - `healthcheck` con `healthcheck.sh --connect --innodb_initialized`.
  - Volumen `db_data` y montaje de solo lectura `./db-init`.
- Aplicaciones:
  - `depends_on: db: { condition: service_healthy }`: no arrancan hasta que
    MariaDB acepta conexiones.
  - Joomla y Nextcloud publican el puerto 80 interno como 8080/8081.
  - Gitea publica 3000 (web) y 2222 (SSH).
- `backend.internal: true`: sin ruta por defecto ni NAT.

### 5.3 Inicialización de la base de datos

`db-init/01-create-dbs.sh` se ejecuta **solo la primera vez** que se inicializa
el volumen. Crea:

- Bases de datos `joomla`, `gitea`, `nextcloud` (utf8mb4).
- Usuarios `joomla_db`, `gitea_db`, `nextcloud_db` con acceso desde `%`.
- `GRANT ALL` únicamente sobre la base de datos de cada usuario.

El script es idempotente: usa `CREATE ... IF NOT EXISTS` y `ALTER USER` para
alinear la contraseña con `.env` si el usuario ya existía. Así se puede relanzar
manualmente sin borrar el volumen:

```bash
docker exec -i pyme-db-1 bash -s < db-init/01-create-dbs.sh
```

### 5.4 Orden de despliegue

1. `./01-setup-entorno.sh` — comprueba/instala Docker, levanta el compose y
   espera a que los servicios respondan.
2. `./02-setup-usuarios.sh` — crea usuarios, grupos, repositorio y carpetas.
3. `sudo ./03-setup-firewall.sh` — activa UFW y las reglas `DOCKER-USER`.

## 6. Usuarios y permisos

### 6.1 Base de datos

| Base de datos | Usuario | Contraseña |
|---|---|---|
| `joomla` | `joomla_db` | `JOOMLA_DB_PASSWORD` (.env) |
| `gitea` | `gitea_db` | `GITEA_DB_PASSWORD` (.env) |
| `nextcloud` | `nextcloud_db` | `NEXTCLOUD_DB_PASSWORD` (.env) |
| — | `root` | `MARIADB_ROOT_PASSWORD` (.env), solo administración |

Ninguna aplicación usa `root`.

### 6.2 Joomla

| Usuario | Grupo | Permisos |
|---|---|---|
| `joomla_admin` | Super Users | Administración total |
| `joomla_editor` | Editor | Crear/editar contenido |
| `joomla_lector` | Registered | Acceso básico registrado |

Verificación real:

```text
username        grupo
joomla_admin    Super Users
joomla_editor   Editor
joomla_lector   Registered
```

Las tres contraseñas se validaron con `password_verify()` de PHP: `bool(true)`.

### 6.3 Gitea

| Usuario | Rol |
|---|---|
| `gitea_admin` | Administrador del sitio |
| `gitea_editor` | Colaborador `write` en `pyme/docs` |
| `gitea_lector` | Colaborador `read` en `pyme/docs` |

Verificación real:

```text
gitea_admin login:  gitea_admin
gitea_editor login: gitea_editor
gitea_lector login: gitea_lector
editor permission: {"permission":"write", ...}
lector permission: {"permission":"read", ...}
```

Prueba de escritura real contra la API de contenidos:

```text
lector escribe fichero: 403  (user should have a permission to write to the target branch)
editor escribe fichero: 201
editor borra fichero:   200
```

### 6.4 Nextcloud

| Usuario | Grupo |
|---|---|
| `nextcloud_admin` | `admin` |
| `nextcloud_editor` | `editores` |
| `nextcloud_lector` | `lectores` |

Carpetas compartidas (`groupfolders`):

| Carpeta | `editores` | `lectores` |
|---|---|---|
| `Documentacion` | lectura + escritura + borrado | solo lectura |
| `Edicion` | lectura + escritura + borrado | sin acceso |

Permisos en base de datos (bits de groupfolders): `editores = 15` (read, write,
create, delete), `lectores = 1` (read).

Pruebas DAV reales:

```text
editor put Documentacion:    201
editor delete Documentacion: 204
lector put Documentacion:    403
lector put Edicion:          404
```

El listado DAV del editor muestra `Documentacion/` y `Edicion/`; el del lector
solo muestra `Documentacion/`.

## 7. Seguridad

### 7.1 Firewall (UFW)

```text
Status: active
Default: deny (incoming), allow (outgoing), deny (routed)
22/tcp    ALLOW IN
8080/tcp  ALLOW IN
8081/tcp  ALLOW IN
3000/tcp  ALLOW IN
3001/tcp  ALLOW IN
2222/tcp  ALLOW IN
```

Antes de activarlo se comprobó que la regla de 22/tcp existía. Tras activarlo se
abrió una **segunda sesión SSH nueva** (sin reutilizar la conexión de control) y
se verificó el acceso como `EC2PRO`.

### 7.2 Docker y UFW (`DOCKER-USER`)

Docker inserta sus reglas en `FORWARD` y se salta las reglas de entrada de UFW.
Para que la política del firewall también cubra los puertos publicados se usa la
cadena `DOCKER-USER`:

```bash
iptables -F DOCKER-USER
for p in 8080 8081 3000 3001 2222; do
  iptables -A DOCKER-USER -i ens5 -p tcp -m conntrack --ctorigdstport "$p" -j RETURN
done
iptables -A DOCKER-USER -i ens5 -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
iptables -A DOCKER-USER -i ens5 -j DROP
```

Detalle importante: en `DOCKER-USER` el paquete **ya ha pasado por DNAT**, por lo
que `--dports` vería el puerto del contenedor (80, 3000, 22…) y no el puerto
público. Por eso se filtra con `--ctorigdstport` (puerto original). La primera
versión con `--dports` bloqueó todo el tráfico y se detectó en las pruebas.

### 7.3 Aislamiento de la base de datos

- `docker port pyme-db-1` no devuelve nada.
- `pyme_backend` tiene `internal=true`.
- Desde un contenedor en `frontend`:

```text
nc: bad address 'db'
frontend -> db:3306 rc=1
```

- Desde un contenedor en `backend` (control positivo):

```text
backend -> db:3306 rc=0
```

- En el host no hay ningún proceso escuchando en 3306.
- Desde Internet, `54.234.247.236:3306` está cerrado/filtrado.

### 7.4 Secretos y SSH

- `.env`, `*.pem` y `*.key` están en `.gitignore`; `.env.example` no contiene
  secretos.
- Las contraseñas de bases de datos no aparecen en `docker-compose.yml`: se
  inyectan desde `.env`.
- El acceso es con clave SSH, usuario `EC2PRO` (no root) y `sudo` con contraseña.
- No se ha modificado `/etc/ssh/sshd_config`.
- fail2ban ya estaba activo; no se ha tocado.

### 7.5 Actualizaciones del sistema

Se aplicaron las actualizaciones disponibles con `apt-get upgrade` (0 paquetes
pendientes al finalizar). Se instaló el kernel `7.0.0-1021-aws`; el sistema
sigue ejecutando `7.0.0-1018-aws` hasta el próximo reinicio, que se hará en una
ventana de mantenimiento para no cambiar la IP pública sin coordinación.

## 8. Incidencias y soluciones

### Incidencia 1 — Error 1045 en Joomla y Gitea (crítica)

**Síntoma.** Joomla y Gitea reiniciaban en bucle:

```text
MySQL Connection Error: (1045) Access denied for user 'joomla_db'@'172.19.0.4' (using password: YES)
ORM engine initialization attempt #1/10 failed. Error: 1045 ... 'gitea_db'@'172.19.0.5'
```

**Diagnóstico.** El volumen `pyme_db_data` ya existía cuando se añadieron los
scripts de inicialización; `db-init/` estaba vacío en el primer arranque. Por
eso MariaDB solo tenía el usuario `root` y las bases de datos de las aplicaciones
no se habían creado.

**Solución.**

1. Se copió `01-create-dbs.sh` a `db-init/` y se hizo idempotente con
   `CREATE ... IF NOT EXISTS` + `ALTER USER`.
2. Se recreó el contenedor `db` para que montara la nueva ruta.
3. Se ejecutó el script sobre el volumen existente:
   `docker exec -i pyme-db-1 bash -s < db-init/01-create-dbs.sh`.
4. Se reiniciaron Joomla y Gitea.

**Resultado.** Gitea arrancó y ejecutó sus migraciones; Joomla completó la
instalación. Los usuarios `joomla_db`, `gitea_db` y `nextcloud_db` existen con
permisos solo sobre su base de datos.

### Incidencia 2 — Joomla en bucle por `.joomla-initializing`

**Síntoma.**

```text
[ERROR] Initialization is incomplete or another initializer is active.
Inspect the logs and repair the site before removing /var/www/html/.joomla-initializing.
```

**Causa.** La instalación fallida por el error 1045 dejó el directorio de bloqueo
`.joomla-initializing` en el volumen. La imagen se niega a reinstalar mientras
exista.

**Solución.** Con la base de datos ya operativa se paró Joomla, se eliminó solo
ese directorio de bloqueo y se arrancó de nuevo:

```bash
docker compose stop joomla
docker run --rm -v pyme_joomla_data:/var/www/html alpine \
  rm -rf /var/www/html/.joomla-initializing
docker compose start joomla
```

**Resultado.** Instalación completa: `[OK] Joomla has been installed`.

### Incidencia 3 — Contraseñas rechazadas por longitud

**Síntoma.** Joomla 5 rechaza la contraseña de 9 caracteres del laboratorio
(mínimo 12); Nextcloud rechaza con `Password needs to be at least 10 characters
long` al crear usuarios con `occ`.

**Solución.** Se separaron las contraseñas en `.env`:

- `JOOMLA_PASSWORD` (13 caracteres) para Joomla.
- `NEXTCLOUD_PASSWORD` (13 caracteres) para los usuarios de Nextcloud.
- `APP_PASSWORD` se mantiene para Gitea y para los administradores creados en la
  instalación.

Se actualizaron `02-setup-usuarios.sh` y el compose (`JOOMLA_ADMIN_PASSWORD`).
**Resultado.** Los tres usuarios de Joomla y los dos de Nextcloud se crean
correctamente y validan sus credenciales.

### Incidencia 4 — Nextcloud no estaba instalado

**Síntoma.** `status.php` devolvía `{"installed":false}` y el navegador mostraba
el asistente de instalación, aunque el contenedor estuviera `Up`.

**Causa.** En el primer arranque la base de datos `nextcloud` no existía, por lo
que la instalación automática no se completó.

**Solución.** Tras crear la base de datos, se lanzó la instalación por CLI sin
borrar el volumen:

```bash
docker compose exec -u www-data nextcloud php occ maintenance:install \
  --database mysql --database-name nextcloud --database-user nextcloud_db \
  --database-pass "$NEXTCLOUD_DB_PASSWORD" --database-host db \
  --admin-user nextcloud_admin --admin-pass "$APP_PASSWORD" \
  --data-dir /var/www/html/data
```

Después se configuraron los dominios de confianza:

```bash
occ config:system:set trusted_domains 0 --value=nextcloud.local
occ config:system:set trusted_domains 1 --value=localhost
```

**Resultado.** `{"installed":true, ...}` y acceso por `http://nextcloud.local:8081`.

### Incidencia 5 — Script de usuarios: `$2: unbound variable` y permisos de groupfolders

**Síntoma.** `02-setup-usuarios.sh` abortaba en Gitea por `set -u` al llamar a
`gitea_user` sin segundo argumento. Además, `groupfolders:create` no admite el
token `create` y `write` solo concedía lectura/escritura/creación, sin borrado
(PUT funcionaba pero DELETE devolvía 403).

**Solución.**

- `$2` → `${2:-}`.
- Permisos de `editores`: `read write delete` (bits 15), que incluye
  `PERMISSION_UPDATE | PERMISSION_CREATE | PERMISSION_DELETE`.
- `make_folder` tolera que la carpeta ya exista y recupera su id.

**Resultado.** Script idempotente; editor puede crear y borrar, lector solo leer.

### Incidencia 6 — UFW/Docker bloqueaba los puertos publicados

**Síntoma.** Tras activar UFW, los puertos 3000/8080/3001 dejaron de responder
desde fuera y `DOCKER-USER` mostraba paquetes en la regla `DROP`.

**Causa.** La regla de allowlist usaba `--dports 8080,8081,...`, pero en
`DOCKER-USER` el destino ya está traducido por DNAT al puerto del contenedor
(80, 3000, 22). Ningún paquete coincidía y todos caían en `DROP`.

**Solución.** Cambiar el match a `-m conntrack --ctorigdstport <puerto>`.
**Resultado.** El tráfico vuelve a pasar solo por los puertos permitidos; se
verificó con una nueva sesión SSH y con `curl` externo a 8081.

## 9. Pruebas de funcionamiento

### 9.1 Servicios por HTTP (desde el servidor)

```bash
curl -s -o /dev/null -w "%{http_code}" http://joomla.local:8080/
curl -s -o /dev/null -w "%{http_code}" http://gitea.local:3000/
curl -s -o /dev/null -w "%{http_code}" http://nextcloud.local:8081/status.php
curl -s -o /dev/null -w "%{http_code}" http://kuma.local:3001/
```

Resultados:

```text
Joomla       200
Gitea        200
Nextcloud    200  {"installed":true, ...}
Kuma         302  (redirección a /dashboard)
```

### 9.2 Estado de contenedores

```text
NAME               STATUS
pyme-db-1          Up (healthy)
pyme-gitea-1       Up
pyme-joomla-1      Up
pyme-kuma-1        Up (healthy)
pyme-nextcloud-1   Up
```

### 9.3 Base de datos inaccesible desde fuera

```text
docker port pyme-db-1            -> (sin salida)
backend.internal                 -> true
frontend -> db:3306              -> rc=1 (nombre no resuelto)
backend -> db:3306               -> rc=0
host escuchando en 3306          -> no
Internet -> 54.234.247.236:3306  -> cerrado/filtrado
```

### 9.4 Firewall

```text
Status: active
Default: deny (incoming), allow (outgoing), deny (routed)
22, 8080, 8081, 3000, 3001, 2222/tcp ALLOW IN
```

Segunda sesión SSH tras activar UFW:

```text
SSH NUEVA OK: EC2PRO
```

### 9.5 Pruebas externas y Security Group

Desde el equipo de desarrollo, tras activar UFW:

- `8081` respondió `400` (Nextcloud rechaza el dominio IP; es esperado, la URL
  válida es `nextcloud.local`). Esto demuestra conectividad.
- `3000`, `8080`, `3001` y `2222` no recibieron tráfico en el servidor porque el
  **Security Group de AWS** aún no los permite desde esa IP. No es un fallo del
  despliegue: las pruebas locales y el `nat DOCKER` confirman que los servicios
  escuchan.

Pendiente por parte del administrador de AWS: abrir 8080, 8081, 3000, 3001 y
2222/tcp (además de 22) en el Security Group.

## 10. Reparto de tareas

Plantilla para completar por la pareja:

| Bloque | Miembro A | Miembro B |
|---|---|---|
| Infraestructura EC2, SSH y Docker | | |
| `docker-compose.yml` y redes | | |
| Inicialización de MariaDB y error 1045 | | |
| Joomla (instalación y usuarios) | | |
| Gitea (instalación, repo y permisos) | | |
| Nextcloud (grupos y carpetas) | | |
| UFW y `DOCKER-USER` | | |
| Scripts de automatización | | |
| README, memoria y estudio | | |
| Defensa oral | | |

> Cada miembro debe realizar commits propios en el repositorio. La nota
> individual se ajusta con la defensa y los commits.

## 11. Pendiente

1. **Security Group:** abrir 8080, 8081, 3000, 3001 y 2222/tcp (22 ya está).
2. **Git:** configurar el remoto y hacer `push`; el repositorio local ya tiene
   commits descriptivos. Falta que el segundo miembro aporte sus commits.
3. **Fuera de alcance:** copias de seguridad, reverse proxy/HTTPS, LDAP y
   plataforma intermedia.

## 12. Conclusiones

El despliegue cumple los requisitos mínimos: tres servicios operativos y
accesibles por nombre, base de datos aislada, tres roles por servicio, dos
grupos y dos carpetas con permisos distintos en Nextcloud, firewall activo y
secretos fuera del repositorio. Las incidencias principales (error 1045,
bloqueo de Joomla, políticas de contraseñas, instalación de Nextcloud y la
interacción UFW/Docker) quedaron documentadas con su diagnóstico y solución.
