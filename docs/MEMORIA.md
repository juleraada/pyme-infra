# Memoria técnica — Despliegue de servicios empresariales virtualizados

**Nombres:** Julian Felipe Eraso Adarme · Guillermo Laguarda Sanchis · Jhon Mora<br>
**Proyecto:** PYME con Joomla, Gitea y Nextcloud sobre Docker Compose<br>
**Plataforma:** AWS EC2, Ubuntu Server 26.04 LTS<br>
**Fecha:** 7 de diciembre de 2026<br>
**IP pública:** `98.94.7.190` (no elástica; cambia si se detiene y arranca la instancia)<br>
**Repositorio:** [juleraada/pyme-infra](https://github.com/juleraada/pyme-infra)

---

## 1. Resumen ejecutivo

Se ha desplegado una infraestructura para una pequeña empresa con tres servicios
independientes, una base de datos común y un reverse proxy HTTPS:

- **Joomla 5.4.12** como web corporativa.
- **Gitea 28.4.0** como herramienta de TI para alojar repositorios Git.
- **Nextcloud 35.0.3** como repositorio documental, con grupos y carpetas
  compartidas con permisos diferenciados.
- **MariaDB 11.8.10** con una base de datos y un usuario por servicio.
- **Nginx** como reverse proxy HTTPS, con un certificado autofirmado multi-SAN.
- **Uptime Kuma** y **fail2ban** ya estaban desplegados y se han mantenido sin
  cambios (no forman parte del alcance mínimo implementado).

El resultado final publica únicamente **80/tcp, 443/tcp y 2222/tcp**. Joomla,
Nextcloud y Uptime Kuma ya no exponen puertos propios; Gitea conserva el 2222
para SSH de Git. Todo el tráfico web entra por nginx, que termina TLS y redirige
HTTP a HTTPS con un `301`. La base de datos sigue aislada en una red Docker
interna, sin puertos publicados.

Verificación final: los cuatro nombres responden **200** por HTTPS, HTTP devuelve
**301**, los puertos antiguos **8080/8081/3000/3001 no responden** y la base de
datos no es accesible desde el exterior.

## 2. Alcance

Se han cubierto los **requisitos mínimos** del enunciado y se ha añadido el
reverse proxy HTTPS como mejora de seguridad y de presentación:

| Requisito | Estado |
|---|---|
| Tres servicios accesibles por nombre | Cumplido (`joomla.local`, `gitea.local`, `nextcloud.local`) |
| Base de datos en red interna | Cumplido: `backend` con `internal: true`, sin `ports` |
| Tres perfiles con roles distintos por servicio | Cumplido en Joomla, Gitea y Nextcloud |
| Nextcloud con dos grupos y dos carpetas | Cumplido: `editores`/`lectores`, `Documentacion`/`Edicion` |
| Usuario administrador no root con SSH por clave | Cumplido: `EC2PRO`, sin modificar `sshd_config` |
| Firewall activo con denegación por defecto | Cumplido: UFW + `DOCKER-USER` |
| Secretos fuera del repositorio | Cumplido: `.env`, `*.pem`, `*.key`, `certs/`, `*.bak` |
| Sistema actualizado | Cumplido: kernel `7.0.0-1021-aws` en ejecución |
| Despliegue reproducible desde Git | Cumplido en local; falta remoto/push |
| HTTPS por nombre | Ampliación: nginx, certificado multi-SAN y 301 |

Quedan fuera del alcance mínimo: copias de seguridad automatizadas, identidad
centralizada (LDAP/SSO), alta disponibilidad, certificado de una CA pública y
endurecimiento adicional del host.

## 3. Arquitectura

```text
                         Internet
                            │
          ┌─────────────────┼──────────────────┐
          │ 22/tcp          │ 80/443/tcp       │ 2222/tcp
          ▼                 ▼                  ▼
   SSH del host        Nginx (TLS)         Gitea SSH
   (EC2PRO)                 │                  │
                            │                  │
        ┌───────────┬───────┼────────┬─────────┘
        ▼           ▼       ▼        ▼
     Joomla      Gitea  Nextcloud  Kuma        red frontend
        │           │       │
        └───────────┴───────┴──────────► MariaDB
                                          red backend (internal)
```

Decisiones de diseño:

- **Una sola instancia de MariaDB** con tres bases de datos y tres usuarios
  independientes. Reduce el consumo (2 GB de RAM) y mantiene el aislamiento
  lógico.
- **Red `backend` interna**: `internal: true` elimina la puerta de enlace y el
  NAT; la base de datos no es alcanzable desde fuera de Docker. Solo Joomla,
  Gitea y Nextcloud están conectados a ella.
- **Red `frontend`**: salida a Internet para que las aplicaciones puedan
  descargar dependencias (por ejemplo, la app `groupfolders` de Nextcloud) y
  comunicación con nginx por nombre de servicio.
- **Nginx como único punto de entrada web**: publica 80/443 y enruta por
  `server_name`; las aplicaciones usan `expose`, no `ports`.
- **TLS con certificado autofirmado multi-SAN**: válido para los cuatro nombres,
  sin depender de una CA pública. En producción se sustituiría por Let's Encrypt.
- **Resolución por `/etc/hosts`**: no se despliega dnsmasq; los nombres se
  resuelven en el servidor (`127.0.0.1`) y en el equipo cliente (IP pública).
- **Gitea SSH en 2222**: único puerto no web publicado, necesario para `git clone`
  y `git push` por SSH.

## 4. Nombres, IPs y puertos

| Elemento | Contenedor | Puerto interno | Puerto publicado | URL / uso |
|---|---|---|---|---|
| Nginx | `pyme-nginx-1` | 80, 443 | **80, 443** | `https://<nombre>` |
| Joomla | `pyme-joomla-1` | 80 | — | `https://joomla.local` |
| Gitea web | `pyme-gitea-1` | 3000 | — | `https://gitea.local` |
| Gitea SSH | `pyme-gitea-1` | 22 | **2222** | `ssh://git@gitea.local:2222` |
| Nextcloud | `pyme-nextcloud-1` | 80 | — | `https://nextcloud.local` |
| Uptime Kuma | `pyme-kuma-1` | 3001 | — | `https://kuma.local` |
| MariaDB | `pyme-db-1` | 3306 | — | solo red `backend` |
| Host EC2 | — | 22 | **22** | `ssh -i web2026.pem EC2PRO@98.94.7.190` |

Redes Docker:

| Red | Subred | `internal` | Contenedores |
|---|---|---|---|
| `pyme_frontend` | 172.18.0.0/16 | no | Nginx, Joomla, Gitea, Nextcloud, Kuma |
| `pyme_backend` | 172.19.0.0/16 | sí | MariaDB, Joomla, Gitea, Nextcloud |

> La IP pública de una instancia EC2 sin Elastic IP cambia al detenerla y
> arrancarla. En la entrega se usa `98.94.7.190`; si cambia, hay que actualizar
> la línea de `/etc/hosts` del cliente. Los nombres y el certificado no cambian.

## 5. Despliegue

### 5.1 Ficheros

```text
pyme-infra/
├── docker-compose.yml
├── .env                     # secretos, fuera de Git
├── .env.example             # plantilla sin secretos
├── .gitignore
├── 01-setup-entorno.sh      # Docker, certificado, compose y espera HTTPS
├── 02-setup-usuarios.sh     # usuarios, grupos, permisos y ajustes del proxy
├── 03-gen-cert.sh           # certificado autofirmado multi-SAN
├── 03-setup-firewall.sh     # UFW + DOCKER-USER
├── db-init/01-create-dbs.sh
├── nginx/conf.d/pyme.conf   # virtual hosts HTTPS
├── certs/                   # certificado y clave (NO se versiona)
└── docs/{MEMORIA.md,ESTUDIO.md,EVIDENCIAS.md}
```

### 5.2 Docker Compose

Puntos clave del `docker-compose.yml`:

- `name: pyme` fija el nombre del proyecto; los volúmenes se llaman `pyme_*`.
- `db`: solo red `backend`, sin `ports`, `healthcheck` con
  `healthcheck.sh --connect --innodb_initialized` y volumen `db_data`.
- Aplicaciones: `depends_on: db: { condition: service_healthy }`; no arrancan
  hasta que MariaDB acepta conexiones.
- Joomla, Nextcloud y Kuma usan `expose` (80/3001) y ya no publican puertos.
- Gitea publica solo `2222:22`; su web queda en `expose: 3000`.
- `nginx`: imagen `nginx:alpine`, publica `80:80` y `443:443`, monta en solo
  lectura `./nginx/conf.d` y `./certs`, y depende de las cuatro aplicaciones.
- `backend.internal: true`: sin ruta por defecto ni NAT.
- `restart: unless-stopped` en todos los servicios: el stack vuelve a arrancar
  tras un reinicio de la instancia.

### 5.3 Inicialización de la base de datos

`db-init/01-create-dbs.sh` se ejecuta **solo la primera vez** que se inicializa
el volumen. Crea las bases `joomla`, `gitea` y `nextcloud` (utf8mb4), los usuarios
`joomla_db`, `gitea_db` y `nextcloud_db` con acceso desde `%`, y `GRANT ALL`
únicamente sobre la base de datos de cada usuario.

El script es idempotente: usa `CREATE ... IF NOT EXISTS` y `ALTER USER` para
alinear la contraseña con `.env` si el usuario ya existía. Se puede relanzar sin
borrar el volumen:

```bash
docker exec -i pyme-db-1 bash -s < db-init/01-create-dbs.sh
```

### 5.4 Orden de despliegue

1. `./01-setup-entorno.sh` — comprueba/instala Docker, llama a
   `03-gen-cert.sh`, levanta el compose y espera a que los servicios respondan
   por HTTPS. También fija `behind_loadbalancer=1` en Joomla.
2. `./02-setup-usuarios.sh` — crea usuarios, grupos, repositorio y carpetas;
   aplica los ajustes de Nextcloud detrás del proxy con `occ`.
3. `sudo ./03-setup-firewall.sh` — activa UFW y las reglas `DOCKER-USER`.

### 5.5 Reverse proxy y TLS

`nginx/conf.d/pyme.conf` define:

- Un `server` HTTP en 80 que devuelve `301 https://$host$request_uri`.
- Un `server` HTTPS por defecto que devuelve `444` si el nombre no coincide.
- Un `server` por nombre (`joomla.local`, `nextcloud.local`, `gitea.local`,
  `kuma.local`) con su `proxy_pass` y cabeceras `Host`, `X-Real-IP`,
  `X-Forwarded-For`, `X-Forwarded-Proto`, `X-Forwarded-Host` y
  `X-Forwarded-Port`.
- `resolver 127.0.0.11 valid=10s ipv6=off;` y `proxy_pass` con variables para
  que nginx vuelva a resolver los nombres de contenedor y no conserve IPs
  antiguas tras un `docker compose up -d`.
- Soporte de WebSocket para Uptime Kuma (`Upgrade`/`Connection` y
  `proxy_read_timeout 3600s`).
- Límites de subida: 64 MB en Joomla, 512 MB en Gitea y sin límite en Nextcloud.

El certificado se genera con `03-gen-cert.sh`:

```text
subject = C=ES, ST=Lab, L=Lab, O=PYME, CN=pyme.local
SAN     = joomla.local, nextcloud.local, gitea.local, kuma.local
validez = 365 días (hasta 2027-12-06)
clave   = certs/server.key, modo 600
```

El script es idempotente: si el certificado sigue vigente, no lo regenera.
`certs/`, `*.key` y `*.pem` están excluidos de Git. Al ser autofirmado, el
navegador muestra un aviso la primera vez; es el comportamiento esperado en el
laboratorio.

### 5.6 Resolución por nombre

En el servidor, `/etc/hosts` contiene:

```text
127.0.0.1 joomla.local gitea.local nextcloud.local kuma.local
```

En el equipo cliente se añade la IP pública actual:

```text
98.94.7.190 joomla.local gitea.local nextcloud.local kuma.local
```

## 6. Usuarios y permisos

### 6.1 Base de datos

| Base de datos | Usuario | Contraseña |
|---|---|---|
| `joomla` | `joomla_db` | `JOOMLA_DB_PASSWORD` (.env) |
| `gitea` | `gitea_db` | `GITEA_DB_PASSWORD` (.env) |
| `nextcloud` | `nextcloud_db` | `NEXTCLOUD_DB_PASSWORD` (.env) |
| — | `root` | `MARIADB_ROOT_PASSWORD` (.env), solo administración |

Ninguna aplicación usa `root`. Las contraseñas no se reproducen en esta memoria
ni en el repositorio.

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

Las tres contraseñas se validaron con `password_verify()` de PHP y la sesión de
administración se comprobó por HTTPS (`POST 303` a
`/administrator/index.php`).

### 6.3 Gitea

| Usuario | Rol |
|---|---|
| `gitea_admin` | Administrador del sitio |
| `gitea_editor` | Colaborador `write` en `pyme/docs` |
| `gitea_lector` | Colaborador `read` en `pyme/docs` |

Verificación real por API:

```text
gitea_admin login:  gitea_admin
gitea_editor login: gitea_editor
gitea_lector login: gitea_lector
editor permission: {"permission":"write", ...}
lector permission: {"permission":"read", ...}

lector escribe fichero: 403
editor escribe fichero: 201
editor borra fichero:   200
```

### 6.4 Nextcloud

| Usuario | Grupo |
|---|---|
| `nextcloud_admin` | `admin` |
| `nextcloud_editor` | `editores` |
| `nextcloud_lector` | `lectores` |

Carpetas compartidas con `groupfolders`:

| Carpeta | `editores` | `lectores` |
|---|---|---|
| `Documentacion` | lectura + escritura + borrado | solo lectura |
| `Edicion` | lectura + escritura + borrado | sin acceso |

Permisos en base de datos (bits de groupfolders): `editores = 15` (read, write,
create, delete), `lectores = 1` (read). Pruebas DAV a través del proxy HTTPS:

```text
editor PUT Documentacion:    201
editor DELETE Documentacion: 204
lector PUT Documentacion:    403
lector PUT Edicion:          404
```

## 7. Seguridad

### 7.1 Firewall (UFW)

```text
Status: active
Default: deny (incoming), allow (outgoing), deny (routed)

22/tcp    ALLOW IN    # pyme-22
80/tcp    ALLOW IN    # pyme-80
443/tcp   ALLOW IN    # pyme-443
2222/tcp  ALLOW IN    # pyme-2222
```

Antes de activarlo se comprobó que la regla de 22/tcp existía. Tras activarlo se
abrió una **segunda sesión SSH nueva** (sin reutilizar la conexión de control) y
se verificó el acceso como `EC2PRO`.

### 7.2 Docker y UFW (`DOCKER-USER`)

Docker inserta sus reglas en `FORWARD` y se salta las reglas de entrada de UFW.
Para que la política del firewall también cubra los puertos publicados se usa la
cadena `DOCKER-USER`:

```text
RETURN tcp -- ens5 ctorigdstport 80
RETURN tcp -- ens5 ctorigdstport 443
RETURN tcp -- ens5 ctorigdstport 2222
RETURN all -- ens5 ctstate RELATED,ESTABLISHED
DROP   all -- ens5
```

Detalle importante: en `DOCKER-USER` el paquete **ya ha pasado por DNAT**, por lo
que `--dports` vería el puerto del contenedor (80, 3000, 22…) y no el puerto
público. Por eso se filtra con `--ctorigdstport` (puerto original). La primera
versión con `--dports` bloqueó todo el tráfico y se detectó en las pruebas.

Las reglas de `DOCKER-USER` no son persistentes por sí mismas. Tras un reinicio
del host hay que volver a ejecutar `sudo ./03-setup-firewall.sh` (el script es
idempotente) para restaurarlas. UFW sí queda activo y persistente.

### 7.3 Aislamiento de la base de datos

- `docker port pyme-db-1` no devuelve nada.
- `pyme_backend` tiene `internal=true`.
- Desde un contenedor en `frontend`, el nombre `db` no resuelve y
  `frontend -> db:3306` devuelve error.
- Desde un contenedor en `backend` (control positivo), `backend -> db:3306`
  funciona.
- En el host no hay ningún proceso escuchando en 3306.
- Desde Internet, `98.94.7.190:3306` está cerrado/filtrado.

### 7.4 TLS y exposición

- Solo nginx publica 80/443; las aplicaciones usan `expose`.
- HTTP devuelve `301` a HTTPS; no hay contenido mixto en Joomla, Gitea ni
  Nextcloud.
- El `server` HTTPS por defecto devuelve `444` para nombres no configurados.
- Protocolos permitidos: TLS 1.2 y TLS 1.3.
- El certificado es autofirmado y se acepta como excepción en el laboratorio.

### 7.5 Secretos y SSH

- `.env`, `*.pem`, `*.key`, `certs/` y `*.bak` están en `.gitignore`;
  `.env.example` no contiene secretos.
- Las contraseñas de bases de datos no aparecen en `docker-compose.yml`: se
  inyectan desde `.env`.
- El acceso es con clave SSH, usuario `EC2PRO` (no root) y `sudo` con contraseña.
- No se ha modificado `/etc/ssh/sshd_config`.
- fail2ban ya estaba activo; no se ha tocado.

### 7.6 Actualizaciones del sistema

Se aplicaron las actualizaciones disponibles con `apt-get upgrade` (0 paquetes
pendientes al finalizar). El kernel `7.0.0-1021-aws` ya está **en ejecución**
tras el reinicio de la instancia; el paquete `7.0.0-1018-aws` sigue instalado,
pero no está en uso. El reinicio cambió la IP pública, un comportamiento normal
al no haber Elastic IP.

## 8. Incidencias y soluciones

### Incidencia 1 — Error 1045 en Joomla y Gitea (crítica)

**Síntoma.** Joomla y Gitea reiniciaban en bucle:

```text
MySQL Connection Error: (1045) Access denied for user 'joomla_db'@'172.19.0.4'
ORM engine initialization attempt #1/10 failed. Error: 1045 ... 'gitea_db'
```

**Diagnóstico.** El volumen `pyme_db_data` ya existía cuando se añadieron los
scripts de inicialización; `db-init/` estaba vacío en el primer arranque. Por
eso MariaDB solo tenía el usuario `root` y las bases de las aplicaciones no se
habían creado.

**Solución.** Se copió `01-create-dbs.sh` a `db-init/`, se hizo idempotente con
`CREATE ... IF NOT EXISTS` + `ALTER USER`, se recreó el contenedor `db` para que
montara la nueva ruta y se ejecutó el script sobre el volumen existente:

```bash
docker exec -i pyme-db-1 bash -s < db-init/01-create-dbs.sh
```

**Resultado.** Gitea arrancó y ejecutó sus migraciones; Joomla completó la
instalación. Los tres usuarios existen con permisos solo sobre su base.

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

Después se configuraron los dominios de confianza con `occ`.
**Resultado.** `{"installed":true, ...}` y acceso por `https://nextcloud.local`.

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

**Resultado.** Script idempotente; el editor puede crear y borrar, el lector solo
leer.

### Incidencia 6 — UFW/Docker bloqueaba los puertos publicados (etapa HTTP)

**Síntoma.** Tras activar UFW, los puertos 3000/8080/3001 dejaron de responder
desde fuera y `DOCKER-USER` mostraba paquetes en la regla `DROP`.

**Causa.** La regla de allowlist usaba `--dports 8080,8081,...`, pero en
`DOCKER-USER` el destino ya está traducido por DNAT al puerto del contenedor
(80, 3000, 22). Ningún paquete coincidía y todos caían en `DROP`.

**Solución.** Cambiar el match a `-m conntrack --ctorigdstport <puerto>`.
**Resultado.** El tráfico volvió a pasar solo por los puertos permitidos.

### Incidencia 7 — 502 Bad Gateway tras recrear los contenedores

**Síntoma.** Tras `docker compose up -d`, Joomla y Kuma respondían 200 pero Gitea
y Nextcloud devolvían 502. Los logs de nginx mostraban conexiones a IPs antiguas:

```text
connect() failed (111: Connection refused) while connecting to upstream,
upstream: "http://172.18.0.3:3000/" (gitea.local)
connect() failed (111: Connection refused) while connecting to upstream,
upstream: "http://172.18.0.5:80/" (nextcloud.local)
```

**Causa.** `proxy_pass http://gitea:3000` resuelve el nombre al arrancar nginx y
guarda la IP. Al recrear los contenedores, Docker les asignó otras IP y nginx
seguía apuntando a las antiguas.

**Solución.** Se añadió `resolver 127.0.0.11 valid=10s ipv6=off;` y se pasó a
variables (`set $gitea_upstream http://gitea:3000; proxy_pass $gitea_upstream;`)
para que nginx vuelva a resolver. Se reinició nginx.

**Resultado.** Los cuatro nombres devolvieron 200 y el login/API/DAV/WebSocket
siguieron funcionando.

### Incidencia 8 — La imagen de Nextcloud no aplica las variables del proxy

**Síntoma.** El compose declaraba `NEXTCLOUD_TRUSTED_PROXIES`,
`OVERWRITEPROTOCOL`, `OVERWRITEHOST` y `OVERWRITECLIURL`, pero la imagen oficial
no las procesa.

**Causa.** El entrypoint de `nextcloud:apache` solo trata
`NEXTCLOUD_TRUSTED_DOMAINS`; el resto de claves debe fijarse en
`config/config.php` con `occ`.

**Solución.** `02-setup-usuarios.sh` fija con `occ config:system:set`:

```bash
occ config:system:set trusted_domains 0 --value=nextcloud.local
occ config:system:set trusted_proxies 0 --value="$FRONTEND_SUBNET"
occ config:system:set overwriteprotocol --value=https
occ config:system:set overwritehost --value=nextcloud.local
occ config:system:set overwrite.cli.url --value=https://nextcloud.local
```

La subred se lee de `pyme_frontend` para no hardcodearla. En el compose se
mantienen las variables como documentación y se avisa de que la imagen no las
aplica.

### Incidencia 9 — Joomla no tenía `behind_loadbalancer`

**Síntoma.** `configuration.php` solo contenía `force_ssl = 0` y `live_site = ''`;
no existía `behind_loadbalancer`, por lo que Joomla podía generar enlaces
`http://` al estar detrás de TLS.

**Causa.** La instalación automática de la imagen no añade esa opción.

**Solución.**

```bash
docker compose exec -u www-data joomla php cli/joomla.php \
  config:set behind_loadbalancer=1
```

Se añadió la misma orden a `01-setup-entorno.sh`. Resultado:
`public $behind_loadbalancer = '1';`. `force_ssl` se deja en `0` porque nginx ya
fuerza el 301 de HTTP a HTTPS; activarlo añadiría otra redirección sin necesidad.

### Incidencia 10 — Los puertos 80/443 estaban bloqueados por UFW/DOCKER-USER

**Síntoma.** nginx respondía correctamente por `127.0.0.1:443`, pero desde fuera
los puertos 80 y 443 no conectaban.

**Causa.** UFW solo tenía reglas para los puertos antiguos y la cadena
`DOCKER-USER` solo permitía `8080, 8081, 3000, 3001, 2222`; el `DROP` final
descartaba el 80/443.

**Solución.** Se actualizó `03-setup-firewall.sh` para permitir `22, 80, 443,
2222` en UFW y `80, 443, 2222` en `DOCKER-USER`, y se ejecutó.
**Resultado.** HTTPS externo 200, HTTP externo 301 y puertos antiguos cerrados.

### Incidencia 11 — Aviso de certificado autofirmado (esperado)

**Síntoma.** El navegador advierte que el certificado no es de confianza y
`curl` sin `-k` falla.

**Causa.** El certificado está autofirmado; no lo firma una CA pública.

**Solución.** Es el comportamiento esperado en el laboratorio: aceptar la
excepción en el navegador o usar `curl -k`. En producción se sustituiría por un
certificado de Let's Encrypt. No es un fallo del despliegue.

## 9. Pruebas de funcionamiento

### 9.1 Estado de contenedores

```text
NAME               STATUS                   PORTS
pyme-db-1          Up (healthy)             3306/tcp
pyme-gitea-1       Up                       3000/tcp, 0.0.0.0:2222->22/tcp
pyme-joomla-1      Up                       80/tcp
pyme-kuma-1        Up (healthy)             3001/tcp
pyme-nextcloud-1   Up                       80/tcp
pyme-nginx-1       Up                       0.0.0.0:80->80/tcp, 0.0.0.0:443->443/tcp
```

Solo nginx publica 80/443; Gitea publica 2222. El resto usa `expose`.

### 9.2 HTTPS y HTTP desde el servidor

```bash
for h in joomla.local nextcloud.local gitea.local kuma.local; do
  curl -k -s -o /dev/null -L -m 15 \
    --resolve "$h:443:127.0.0.1" -w "$h %{http_code}\n" "https://$h/"
done
```

```text
joomla.local      200
nextcloud.local   200  (redirige a /login)
gitea.local       200
kuma.local        200  (redirige a /dashboard)
```

HTTP solo redirige:

```text
joomla.local       301 https://joomla.local/
nextcloud.local    301 https://nextcloud.local/
gitea.local        301 https://gitea.local/
kuma.local         301 https://kuma.local/
```

### 9.3 Pruebas externas con la IP pública actual

Desde el equipo cliente, usando `--resolve` contra `98.94.7.190`:

```text
joomla.local       final=200 redirects=0
nextcloud.local    final=200 redirects=1
gitea.local        final=200 redirects=0
kuma.local         final=200 redirects=1

HTTP: los cuatro nombres devuelven 301 a https://<nombre>/
```

Puertos:

```text
22    ABIERTO
80    ABIERTO
443   ABIERTO
2222  ABIERTO
8080  cerrado/bloqueado
8081  cerrado/bloqueado
3000  cerrado/bloqueado
3001  cerrado/bloqueado
```

### 9.4 Sesiones, API, DAV y WebSocket

```text
Gitea API /api/v1/user:  gitea_admin 200, gitea_editor 200, gitea_lector 200
Nextcloud PROPFIND DAV:   nextcloud_admin 207, nextcloud_editor 207, nextcloud_lector 207
Joomla administrator:     POST 303 -> /administrator/index.php; sesión autenticada
Kuma WebSocket:           HTTP 101 Switching Protocols
Joomla password_verify:   joomla_admin OK, joomla_editor OK, joomla_lector OK
```

### 9.5 Permisos de Nextcloud a través del proxy

```text
editor PUT Documentacion:    201
editor DELETE Documentacion: 204
lector PUT Documentacion:    403
lector PUT Edicion:          404
editor PUT Edicion:          201
editor DELETE Edicion:       204
```

### 9.6 Aislamiento de la base de datos

```text
docker port pyme-db-1            -> (sin salida)
backend.internal                 -> true
frontend -> db:3306              -> rc=1 (nombre no resuelto)
backend -> db:3306               -> rc=0
host escuchando en 3306          -> no
Internet -> 98.94.7.190:3306     -> cerrado/filtrado
```

### 9.7 Firewall y certificado

```text
UFW: active; 22, 80, 443 y 2222/tcp ALLOW IN
DOCKER-USER: RETURN 80, 443, 2222; RELATED,ESTABLISHED; DROP final
```

Certificado servido con SNI:

```text
subject=C=ES, ST=Lab, L=Lab, O=PYME, CN=pyme.local
X509v3 Subject Alternative Name:
    DNS:joomla.local, DNS:nextcloud.local, DNS:gitea.local, DNS:kuma.local
notAfter=Dec  6 22:11:53 2027 GMT
```

### 9.8 Sintaxis, idempotencia y Security Group

```text
bash -n 01-setup-entorno.sh      OK
bash -n 02-setup-usuarios.sh     OK
bash -n 03-setup-firewall.sh     OK
bash -n 03-gen-cert.sh           OK
docker compose config --quiet    OK
```

`02-setup-usuarios.sh` se ejecutó de nuevo sin errores: los usuarios ya existían,
las carpetas se recuperaron por id y los permisos se reaplicaron. El certificado
no se regeneró al estar vigente.

Security Group de AWS (estado final que debe reflejar):

```text
22/tcp    abierto (SSH)
80/tcp    abierto (HTTP -> 301)
443/tcp   abierto (HTTPS)
2222/tcp  abierto (SSH de Gitea)
8080/8081/3000/3001  cerrados
```

## 10. Reparto de tareas

| Bloque | Julian | Guillermo | Jhon |
|---|---|---|---|
| Infraestructura EC2, SSH y Docker | ✔ | | |
| `docker-compose.yml` y redes | ✔ | | |
| Inicialización de MariaDB y error 1045 | ✔ | | |
| Joomla (instalación y usuarios) | | ✔ | |
| Gitea (instalación, repo y permisos) | | ✔ | |
| Nextcloud (grupos y carpetas) | | | ✔ |
| Reverse proxy, TLS y certificado | ✔ | | |
| UFW y `DOCKER-USER` | ✔ | | |
| Scripts de automatización | ✔ | | |
| README, memoria y estudio | ✔ | ✔ | ✔ |
| Defensa oral | ✔ | ✔ | ✔ |

> Cada miembro debe realizar commits propios en el repositorio. La nota
> individual se ajusta con la defensa y los commits.

## 11. Pendiente

1. **Git:** repositorio publicado en GitHub. Faltan los commits propios de
   Guillermo y Jhon para acreditar la participación individual.
2. **Security Group:** confirmado en AWS: 22, 80, 443 y 2222 abiertos;
   8080/8081/3000/3001 cerrados.
3. **Tras reiniciar el host:** volver a ejecutar `sudo ./03-setup-firewall.sh`
   para restaurar `DOCKER-USER` (UFW ya persiste).
4. **Fuera del alcance mínimo:** copias de seguridad, certificado de una CA
   pública, LDAP/SSO y alta disponibilidad. Si se necesita una IP fija, asignar
   una Elastic IP.

## 12. Conclusiones

El despliegue cumple los requisitos mínimos: tres servicios operativos y
accesibles por nombre, base de datos aislada, tres roles por servicio, dos grupos
y dos carpetas con permisos distintos en Nextcloud, firewall activo y secretos
fuera del repositorio. Además, se ha añadido un reverse proxy HTTPS que reduce la
superficie expuesta a 80/443/2222 y unifica el acceso por nombre.

Las incidencias principales quedaron documentadas con su diagnóstico y solución:
error 1045, bloqueo de Joomla, políticas de contraseñas, instalación de
Nextcloud, interacción UFW/Docker, caché DNS de nginx, variables del proxy
ignoradas por Nextcloud, `behind_loadbalancer` de Joomla y bloqueo de 80/443.
El sistema quedó verificado externamente con la IP `98.94.7.190` y el kernel
`7.0.0-1021-aws` en ejecución.

## Anexo A — Checklist de entrega

```text
[x] Security Group: 22, 80, 443, 2222 abiertos; 8080/8081/3000/3001 cerrados
[x] /etc/hosts del cliente: 98.94.7.190 joomla.local gitea.local nextcloud.local kuma.local
[x] HTTPS: los cuatro nombres devuelven 200
[x] HTTP: los cuatro nombres devuelven 301
[x] Puertos antiguos: sin respuesta
[x] UFW: active; solo 22, 80, 443, 2222
[x] DOCKER-USER: allowlist 80, 443, 2222
[x] Certificado: aviso de autofirmado asumido
[x] Git: repositorio publicado; sin .env, certs/ ni *.key
[ ] Commits de Guillermo y Jhon
```
