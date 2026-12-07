# Guía de estudio y defensa

Documento de apoyo para entender el despliegue y preparar la defensa oral.
Recoge qué se hizo en cada tarea, por qué, los comandos clave y las preguntas
probables.

> Las contraseñas reales están en `.env` y no se incluyen aquí. En los ejemplos
> se usa `$APP_PASSWORD`, `$JOOMLA_PASSWORD`, etc. para no filtrar secretos.

---

## 1. Tarea 0 — Localizar y ordenar el proyecto

**Qué se hizo.** Los ficheros estaban sueltos en `/home/EC2PRO`. Se creó
`/home/EC2PRO/pyme-infra` y se movieron allí el compose, `.env`, `.gitignore`,
los scripts y `db-init/`.

**Por qué.** El repositorio debe tener una raíz única y el compose debe
ejecutarse siempre desde ella (`name: pyme` mantiene los nombres de volúmenes).

**Comandos clave.**

```bash
find /home/EC2PRO -name docker-compose.yml -not -path "*/.cache/*"
mkdir -p /home/EC2PRO/pyme-infra
mv docker-compose.yml .env .gitignore 0*.sh db-init /home/EC2PRO/pyme-infra/
cd /home/EC2PRO/pyme-infra
docker compose config --quiet
```

**Detalle.** `name: pyme` fija el proyecto Compose. Los volúmenes se llaman
`pyme_db_data`, `pyme_joomla_data`, etc. Mover el directorio no los renombra ni
los borra.

---

## 2. Tarea 1 — Error 1045 (Access denied)

### 2.1 Diagnóstico

```bash
docker compose ps
docker compose logs --tail=50 joomla
docker compose logs --tail=50 gitea
docker compose logs --tail=50 db
```

Salida típica:

```text
MySQL Connection Error: (1045) Access denied for user 'joomla_db'@'172.19.0.4' (using password: YES)
ORM engine initialization attempt #1/10 failed. Error: 1045 ... 'gitea_db'@'172.19.0.5'
```

Comprobar usuarios y bases de datos:

```bash
set -a; . ./.env; set +a
docker exec -e MYSQL_PWD="$MARIADB_ROOT_PASSWORD" pyme-db-1 \
  mariadb -uroot -e "SELECT user,host FROM mysql.user; SHOW DATABASES;"
```

En el fallo solo aparecía `root` y las bases del sistema.

### 2.2 Causa

MariaDB ejecuta los scripts de `/docker-entrypoint-initdb.d` **solo cuando el
volumen está vacío** (primer arranque). El volumen `pyme_db_data` se había creado
antes de que existiera `db-init/01-create-dbs.sh`, así que el directorio estaba
vacío y nunca se crearon las bases ni los usuarios.

### 2.3 Solución

1. Colocar el script en `db-init/` y hacerlo idempotente:

```sql
CREATE DATABASE IF NOT EXISTS joomla CHARACTER SET utf8mb4 ...;
CREATE USER IF NOT EXISTS 'joomla_db'@'%' IDENTIFIED BY '${JOOMLA_DB_PASSWORD}';
ALTER USER 'joomla_db'@'%' IDENTIFIED BY '${JOOMLA_DB_PASSWORD}';
GRANT ALL PRIVILEGES ON joomla.* TO 'joomla_db'@'%';
FLUSH PRIVILEGES;
```

- `CREATE ... IF NOT EXISTS`: no falla si ya existe.
- `ALTER USER`: alinea la contraseña con `.env` si el usuario ya existía con otra.
- `GRANT ... ON joomla.*`: el usuario solo puede tocar su base.
- `FLUSH PRIVILEGES`: recarga la tabla de permisos.

2. Recrear el contenedor `db` para que monte la nueva ruta:

```bash
docker compose up -d db
```

3. Ejecutar el init sobre el volumen existente:

```bash
docker exec -i pyme-db-1 bash -s < db-init/01-create-dbs.sh
```

4. Reiniciar las aplicaciones:

```bash
docker compose restart gitea joomla
```

### 2.4 Joomla: `.joomla-initializing`

La instalación fallida de Joomla deja un directorio de bloqueo. La imagen se
niega a reinstalar mientras exista:

```bash
docker compose stop joomla
docker run --rm -v pyme_joomla_data:/var/www/html alpine \
  rm -rf /var/www/html/.joomla-initializing
docker compose start joomla
```

Solo se borra el bloqueo, **no** el volumen.

### 2.5 Contraseñas por política

- Joomla 5: mínimo 12 caracteres → `JOOMLA_PASSWORD` (13).
- Nextcloud: mínimo 10 para `occ user:add` → `NEXTCLOUD_PASSWORD` (13).
- Gitea y administradores creados en la instalación → `APP_PASSWORD`.

En el compose, Joomla usa:

```yaml
JOOMLA_ADMIN_PASSWORD: ${JOOMLA_PASSWORD}
```

y Nextcloud:

```yaml
NEXTCLOUD_ADMIN_PASSWORD: ${APP_PASSWORD}
```

---

## 3. Tarea 2 — Verificación HTTP

```bash
for u in "Joomla http://localhost:8080/" \
         "Gitea http://localhost:3000/" \
         "Nextcloud http://localhost:8081/status.php" \
         "Kuma http://localhost:3001/"; do
  set -- $u
  printf "%-10s " "$1"
  curl -s -o /dev/null -m 10 -w "%{http_code}\n" "$2"
done
```

Resultado:

```text
Joomla     200
Gitea      200
Nextcloud  200  ({"installed":true,...})
Kuma       302  (redirige a /dashboard)
```

Por nombre (tras añadir `/etc/hosts`):

```text
joomla.local:8080            200
gitea.local:3000             200
nextcloud.local:8081/status  200
kuma.local:3001              302
```

---

## 4. Tarea 3 — Usuarios, roles y permisos

### 4.1 Joomla

Creación (CLI oficial de Joomla):

```bash
docker compose exec -u www-data joomla php cli/joomla.php user:add \
  --username=joomla_editor --name="Editor Joomla" \
  --password="$JOOMLA_PASSWORD" --email=joomla_editor@example.com \
  --usergroup=Editor
```

Verificación:

```sql
SELECT u.username, g.title
FROM joomla.joom_users u
JOIN joomla.joom_user_usergroup_map m ON m.user_id = u.id
JOIN joomla.joom_usergroups g ON g.id = m.group_id;
```

```text
joomla_admin   Super Users
joomla_editor  Editor
joomla_lector  Registered
```

Prueba de contraseña real (bcrypt):

```bash
h=$(docker exec ... mariadb -uroot -N -e \
  "SELECT password FROM joomla.joom_users WHERE username='joomla_editor'")
docker exec pyme-joomla-1 php -r \
  'var_dump(password_verify($argv[1], $argv[2]));' "$JOOMLA_PASSWORD" "$h"
# bool(true)
```

### 4.2 Gitea

```bash
docker compose exec -u git gitea gitea admin user create \
  --username gitea_editor --password "$APP_PASSWORD" \
  --email gitea_editor@example.com --must-change-password=false

docker compose exec -u git gitea gitea admin user create \
  --username gitea_lector --password "$APP_PASSWORD" \
  --email gitea_lector@example.com --must-change-password=false
```

Repositorio y permisos vía API:

```bash
API=http://localhost:3000/api/v1
AUTH="gitea_admin:$APP_PASSWORD"

curl -u "$AUTH" -H "Content-Type: application/json" -X POST "$API/orgs" \
  -d '{"username":"pyme"}'
curl -u "$AUTH" -H "Content-Type: application/json" -X POST "$API/orgs/pyme/repos" \
  -d '{"name":"docs","private":true,"auto_init":true}'
curl -u "$AUTH" -H "Content-Type: application/json" -X PUT \
  "$API/repos/pyme/docs/collaborators/gitea_editor" -d '{"permission":"write"}'
curl -u "$AUTH" -H "Content-Type: application/json" -X PUT \
  "$API/repos/pyme/docs/collaborators/gitea_lector" -d '{"permission":"read"}'
```

Verificación real:

```text
gitea_editor -> write
gitea_lector -> read
lector escribe fichero: 403
editor escribe fichero: 201
```

### 4.3 Nextcloud

Instalación (si no se hizo automáticamente):

```bash
docker compose exec -u www-data nextcloud php occ maintenance:install \
  --database mysql --database-name nextcloud --database-user nextcloud_db \
  --database-pass "$NEXTCLOUD_DB_PASSWORD" --database-host db \
  --admin-user nextcloud_admin --admin-pass "$APP_PASSWORD" \
  --data-dir /var/www/html/data
```

Grupos y usuarios:

```bash
occ group:add editores
occ group:add lectores
OC_PASS="$NEXTCLOUD_PASSWORD" occ user:add --password-from-env \
  --display-name="Editor Nextcloud" --group=editores nextcloud_editor
OC_PASS="$NEXTCLOUD_PASSWORD" occ user:add --password-from-env \
  --display-name="Lector Nextcloud" --group=lectores nextcloud_lector
```

Carpetas compartidas (app `groupfolders`):

```bash
occ app:install groupfolders
ID_DOC=$(occ groupfolders:create Documentacion | tail -1)
ID_EDI=$(occ groupfolders:create Edicion | tail -1)
occ groupfolders:group "$ID_DOC" editores read write delete
occ groupfolders:group "$ID_DOC" lectores read
occ groupfolders:group "$ID_EDI" editores read write delete
```

Permisos de groupfolders (bits):

| Token CLI | Bits |
|---|---|
| `read` | 1 |
| `write` | UPDATE + CREATE (2 + 4) |
| `delete` | 8 |
| `share` | 16 |

`read write delete` = 1 + 6 + 8 = **15**. `read` = **1**.

Verificación DAV:

```bash
curl -u nextcloud_editor:"$NEXTCLOUD_PASSWORD" -X PROPFIND -H "Depth: 1" \
  http://localhost:8081/remote.php/dav/files/nextcloud_editor/
```

Resultados:

```text
editor ve Documentacion/ y Edicion/
lector ve solo Documentacion/
editor PUT:    201
editor DELETE: 204
lector PUT Documentacion: 403
lector PUT Edicion:       404
```

### 4.4 Por qué `$2: unbound variable`

El script usa `set -u`. La función `gitea_user` se llamaba sin segundo argumento
y `$2` no existía. Solución: `${2:-}` (valor vacío si no se pasa).

---

## 5. Tarea 4 — Aislamiento de MariaDB

```bash
docker port pyme-db-1
# (sin salida: no hay puertos publicados)

docker network inspect pyme_backend --format '{{.Internal}}'
# true

docker network inspect pyme_frontend --format '{{range .Containers}}{{.Name}} {{end}}'
# pyme-nextcloud-1 pyme-joomla-1 pyme-gitea-1 pyme-kuma-1

docker run --rm --network pyme_frontend alpine \
  sh -c 'nc -z -w 3 db 3306; echo "frontend rc=$?"'
# nc: bad address 'db'  /  rc=1

docker run --rm --network pyme_backend alpine \
  sh -c 'nc -z -w 3 db 3306; echo "backend rc=$?"'
# backend rc=0

ss -lnt | grep 3306 || echo "nada escuchando en 3306"
```

Explicación: `internal: true` crea una red sin puerta de enlace ni NAT. El
contenedor `db` solo está en `backend`; `kuma` solo en `frontend`, por eso ni
siquiera resuelve el nombre `db`.

---

## 6. Tarea 5 — UFW y DOCKER-USER

> **Estado final tras la ampliación:** UFW solo abre 22, 80, 443 y 2222, y
> `DOCKER-USER` permite 80, 443 y 2222. Los puertos 8080/8081/3000/3001 que
> aparecen en esta sección eran el despliegue inicial y ya no se publican.
> Ver la sección 12.

### 6.1 Reglas UFW

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 22/tcp
sudo ufw allow 8080/tcp
sudo ufw allow 8081/tcp
sudo ufw allow 3000/tcp
sudo ufw allow 3001/tcp
sudo ufw allow 2222/tcp
sudo ufw show added | grep 22/tcp   # salvaguarda antes de activar
sudo ufw --force enable
```

Verificación:

```bash
sudo ufw status verbose
```

```text
Status: active
Default: deny (incoming), allow (outgoing), deny (routed)
22, 8080, 8081, 3000, 3001, 2222/tcp  ALLOW IN
```

Prueba tras activar (sesión nueva, sin reutilizar ControlMaster):

```bash
ssh -o ControlPath=none -i clave.pem EC2PRO@98.94.7.190 'whoami'
# EC2PRO
```

### 6.2 Por qué hace falta DOCKER-USER

Docker inserta reglas propias en `FORWARD` y **se salta UFW** para los puertos
publicados. Además, en `DOCKER-USER` el paquete ya pasó por DNAT:

```text
Internet:98.94.7.190:8080  --DNAT-->  contenedor:80
```

Por eso `--dports 8080` no coincide (el paquete ya lleva destino :80). Hay que
usar el puerto original con `conntrack`:

```bash
sudo iptables -F DOCKER-USER
for p in 8080 8081 3000 3001 2222; do
  sudo iptables -A DOCKER-USER -i ens5 -p tcp \
    -m conntrack --ctorigdstport "$p" -j RETURN
done
sudo iptables -A DOCKER-USER -i ens5 -m conntrack \
  --ctstate ESTABLISHED,RELATED -j RETURN
sudo iptables -A DOCKER-USER -i ens5 -j DROP
```

- `RETURN` deja que Docker aplique sus reglas de aceptación.
- El `DROP` final bloquea cualquier otro puerto publicado que se añada en el
  futuro.
- El tráfico de salida de los contenedores no entra por `ens5` (entra por
  `br-...`), así que no se ve afectado.

---

## 7. Tarea 6 — Git

```bash
cd /home/EC2PRO/pyme-infra
git init -b main
git config user.name "EC2PRO"
git config user.email "ec2pro@example.com"
```

`.gitignore`:

```gitignore
.env
*.pem
*.key
```

`.env.example` contiene placeholders, nunca contraseñas reales.

Commits realizados:

```text
chore: plantilla de entorno y exclusiones de Git
feat: compose de Joomla, Gitea, Nextcloud y MariaDB
fix: creacion idempotente de bases de datos y usuarios
feat: scripts de despliegue y de usuarios/permisos
feat: firewall UFW con allowlist DOCKER-USER
docs: README de puesta en marcha
docs: memoria tecnica del proyecto
```

Comprobaciones:

```bash
git ls-files | grep -E '^\.env$'      # vacío
git status --ignored                  # !! .env
git log --all -- .env                 # vacío
```

No se ha hecho `push` (remoto pendiente).

---

## 8. Configuración explicada línea a línea

### 8.1 `docker-compose.yml`

| Línea | Qué hace |
|---|---|
| `name: pyme` | Nombre del proyecto; prefijo de contenedores/volúmenes |
| `restart: unless-stopped` | Reinicia tras fallo o reboot, salvo parada manual |
| `--transaction-isolation=READ-COMMITTED` | Aislamiento recomendado por Nextcloud |
| `--innodb-buffer-pool-size=128M` | Limita memoria en una instancia de 2 GB |
| `--performance-schema=OFF` | Ahorra RAM |
| `MARIADB_ROOT_PASSWORD` | Password de root, solo desde `.env` |
| `./db-init:/docker-entrypoint-initdb.d:ro` | Scripts de primer arranque, solo lectura |
| `networks: [backend]` en `db` | Aísla la BBDD; sin `ports` |
| `healthcheck.sh --connect --innodb_initialized` | `db` está sano cuando acepta conexiones |
| `depends_on: db: {condition: service_healthy}` | Las apps esperan a la BBDD |
| `ports: "8080:80"` | Puerto host 8080 → puerto 80 del contenedor |
| `GITEA__security__INSTALL_LOCK: "true"` | Evita el asistente web de instalación |
| `GITEA__service__DISABLE_REGISTRATION: "true"` | Solo el admin crea usuarios |
| `NEXTCLOUD_TRUSTED_DOMAINS` | Dominios aceptados por Nextcloud |
| `backend.internal: true` | Red sin salida/NAT |
| `volumes:` | Datos persistentes aunque se recree el contenedor |

### 8.2 `db-init/01-create-dbs.sh`

| Línea | Qué hace |
|---|---|
| `mariadb --protocol=socket -uroot -p"$MARIADB_ROOT_PASSWORD"` | Conexión local como root |
| `CREATE DATABASE IF NOT EXISTS ... utf8mb4` | Crea cada BBDD una sola vez |
| `CREATE USER IF NOT EXISTS ... IDENTIFIED BY ...` | Usuario propio por servicio |
| `ALTER USER ... IDENTIFIED BY ...` | Corrige contraseña si ya existía |
| `GRANT ALL PRIVILEGES ON <db>.*` | Permisos solo sobre su base |
| `FLUSH PRIVILEGES` | Recarga permisos |

### 8.3 `03-setup-firewall.sh`

| Línea | Qué hace |
|---|---|
| `ufw default deny incoming` | Política por defecto del enunciado |
| `ufw default allow outgoing` | Permite actualizaciones y salida |
| `ufw allow <puerto>/tcp` | Abre solo los puertos del proyecto |
| `ufw show added \| grep 22/tcp` | No activa si SSH no está permitido |
| `ufw --force enable` | Activa sin pregunta interactiva |
| `iptables -F DOCKER-USER` | Limpia reglas previas (idempotencia) |
| `--ctorigdstport` | Puerto original antes de DNAT |
| `ESTABLISHED,RELATED -j RETURN` | Respuestas de conexiones ya establecidas |
| `-j DROP` final | Bloquea el resto de tráfico entrante a contenedores |

---

## 9. Demostraciones en vivo para la defensa

### 9.1 Parar un servicio y diagnosticarlo

```bash
docker compose stop gitea
docker compose ps                       # gitea aparece "Exited"
curl -k -s -o /dev/null -w '%{http_code}\n' -m 3 \
  --resolve gitea.local:443:127.0.0.1 https://gitea.local/
# 502 (nginx no encuentra el upstream)
docker compose logs --tail=30 gitea     # último arranque, sin errores
docker compose start gitea
curl -k -s -o /dev/null -w '%{http_code}\n' -m 10 \
  --resolve gitea.local:443:127.0.0.1 https://gitea.local/
# 200
```

Si se quiere reproducir el 1045: cambiar temporalmente la contraseña en `.env`,
`docker compose up -d gitea`, ver el log, corregir y reiniciar. **No** hacer
`down -v`.

### 9.2 Crear un usuario con permisos

Joomla:

```bash
docker compose exec -u www-data joomla php cli/joomla.php user:add \
  --username=demo_editor --name="Demo Editor" \
  --password="$JOOMLA_PASSWORD" --email=demo@example.com --usergroup=Editor
```

Gitea:

```bash
docker compose exec -u git gitea gitea admin user create \
  --username demo_lector --password "$APP_PASSWORD" \
  --email demo@example.com --must-change-password=false
curl -k --resolve gitea.local:443:127.0.0.1 \
  -u "gitea_admin:$APP_PASSWORD" -H "Content-Type: application/json" \
  -X PUT https://gitea.local/api/v1/repos/pyme/docs/collaborators/demo_lector \
  -d '{"permission":"read"}'
```

Nextcloud:

```bash
docker compose exec -u www-data -e OC_PASS="$NEXTCLOUD_PASSWORD" nextcloud \
  php occ user:add --password-from-env --group=lectores demo_lector
```

Limpieza (opcional):

```bash
docker compose exec -u git gitea gitea admin user delete --username demo_lector
docker compose exec -u www-data nextcloud php occ user:delete demo_lector
```

### 9.3 Redesplegar desde el repositorio

Con remoto configurado:

```bash
git pull
docker compose up -d
docker compose ps
```

Sin remoto (estado actual):

```bash
git status
git log --oneline
docker compose config --quiet
docker compose up -d
```

### 9.4 Explicar una línea de configuración

Elegir, por ejemplo:

```yaml
depends_on:
  db: { condition: service_healthy }
```

Respuesta: Compose espera a que el healthcheck de `db` pase antes de arrancar la
aplicación. Evita el error 1045 por arrancar antes de que MariaDB acepte
conexiones.

### 9.5 Demostrar aislamiento de la BBDD

```bash
docker port pyme-db-1
docker network inspect pyme_backend -f '{{.Internal}}'
docker run --rm --network pyme_frontend alpine sh -c 'nc -z -w 3 db 3306; echo $?'
docker run --rm --network pyme_backend alpine sh -c 'nc -z -w 3 db 3306; echo $?'
```

### 9.6 Demostrar el firewall

```bash
sudo ufw status verbose
sudo iptables -L DOCKER-USER -n -v
curl -k -s -o /dev/null -w '%{http_code}\n' \
  --resolve joomla.local:443:127.0.0.1 https://joomla.local/
curl -k -s -o /dev/null -w '%{http_code}\n' \
  --resolve joomla.local:443:98.94.7.190 https://joomla.local/
```

---

## 10. Glosario

| Término | Significado |
|---|---|
| **Red internal** | Red Docker sin puerta de enlace ni NAT; sus contenedores no salen a Internet ni reciben conexiones externas. |
| **Bridge** | Red virtual de Docker que conecta contenedores y los publica al host. |
| **Volumen** | Almacenamiento persistente gestionado por Docker (`pyme_db_data`). |
| **Bind mount** | Montaje de una ruta del host en el contenedor (`./db-init`). |
| **Healthcheck** | Comando periódico que marca un contenedor como `healthy` o `unhealthy`. |
| **`depends_on` con `condition`** | Ordena el arranque según el estado del otro servicio. |
| **DNAT** | Traducción de la IP/puerto de destino (Docker: host:8080 → contenedor:80). |
| **DOCKER-USER** | Cadena de iptables que se evalúa antes que las reglas de Docker. |
| **UFW** | Frontend de iptables; por defecto no filtra el tráfico de Docker. |
| **`--ctorigdstport`** | Puerto de destino original antes de DNAT. |
| **Groupfolders** | App de Nextcloud que monta carpetas compartidas por grupo con permisos. |
| **`occ`** | CLI de administración de Nextcloud. |
| **`INSTALL_LOCK`** | Impide que Gitea muestre el asistente de instalación por web. |
| **Idempotente** | Se puede ejecutar varias veces sin cambiar el resultado. |
| **Reverse proxy** | Servidor que recibe todo el tráfico y lo reparte por nombre; en este proyecto, nginx con HTTPS. |
| **Security Group** | Firewall virtual de AWS, externo al servidor. |

---

## 11. Preguntas probables de defensa

**¿Por qué una sola base de datos para tres servicios?**
Por recursos (2 GB de RAM). Cada servicio tiene su propia base y su propio
usuario, con permisos solo sobre la suya; el aislamiento es lógico, no físico.

**¿Por qué la red `backend` es interna?**
Para que MariaDB no tenga salida a Internet ni reciba conexiones desde fuera.
Solo los contenedores conectados a esa red pueden resolver `db`.

**¿Cómo se crean las bases de datos la primera vez?**
MariaDB ejecuta los `.sh` de `/docker-entrypoint-initdb.d` cuando el volumen
está vacío. Después ya no se ejecutan; por eso el script es idempotente y se
puede relanzar a mano.

**¿Qué pasó con el error 1045?**
El volumen se creó antes de que existiera el script de init, así que no se
crearon usuarios. Se añadió el script, se relanzó sobre el volumen existente y
se reiniciaron las apps.

**¿Por qué no se borró el volumen?**
Porque `down -v` es destructivo y no era necesario: el script se puede relanzar
y `ALTER USER` corrige las contraseñas.

**¿Dónde están las contraseñas?**
En `.env`, excluido por `.gitignore`. El compose solo referencia variables. En
Git está `.env.example` con placeholders.

**¿Por qué Joomla usa una contraseña distinta?**
Joomla 5 exige mínimo 12 caracteres; la del laboratorio tiene 9. Se usa
`JOOMLA_PASSWORD` solo para Joomla. Nextcloud exige 10 para usuarios `occ`, así
que tiene su propia variable.

**¿Cómo se verifica que un lector no puede escribir en Gitea?**
Con la API de contenidos: `POST /repos/pyme/docs/contents/...` como
`gitea_lector` devuelve 403; como `gitea_editor`, 201. El endpoint de permisos
devuelve `read` y `write` respectivamente.

**¿Y en Nextcloud?**
El lector ve solo `Documentacion` (permiso `read`), un PUT devuelve 403 y
`Edicion` ni siquiera aparece (404). El editor ve ambas y puede crear/borrar.

**¿Por qué UFW no basta con Docker?**
Docker crea sus propias reglas en `FORWARD` y sus DNAT, que se evalúan antes o
al margen de las reglas de entrada de UFW. Por eso se añade la allowlist en
`DOCKER-USER`.

**¿Por qué `--ctorigdstport` y no `--dports`?**
Porque en `DOCKER-USER` el paquete ya pasó por DNAT: el puerto de destino es el
del contenedor (80, 3000, 22). `--ctorigdstport` mira el puerto original.

**¿Qué pasa si se reinicia el servidor?**
UFW conserva sus reglas. Las reglas de `DOCKER-USER` se pueden reaplicar con
`sudo ./03-setup-firewall.sh`. Aunque se perdieran, Docker solo publica 80, 443
y 2222, así que no habría puertos web extra expuestos. Los contenedores tienen
`restart: unless-stopped`.

**¿Por qué el puerto 2222?**
Gitea usa SSH para Git. El 22 del host es el SSH de administración; el 2222 se
mapea al 22 del contenedor de Gitea.

**¿Cómo se resuelven los nombres?**
Con entradas en `/etc/hosts` en servidor y clientes. El enunciado permite
`/etc/hosts` o dnsmasq; no se desplegó DNS.

**¿Qué hace `name: pyme`?**
Fija el nombre del proyecto Compose y el prefijo de contenedores, redes y
volúmenes. Evita que al mover el directorio se creen volúmenes nuevos.

**¿Qué pasa si se cambia una contraseña en `.env`?**
Hay que alinear la contraseña en MariaDB. El script `db-init` con `ALTER USER`
lo hace al relanzarlo. Las apps deben recrearse para leer el nuevo `.env`.

**¿Cómo se comprueba que la BBDD no es accesible desde fuera?**
`docker port` vacío, red `internal=true`, fallo de resolución/conexión desde un
contenedor `frontend`, y prueba externa al puerto 3306 cerrada.

**¿Qué reverse proxy se ha añadido?**
Nginx en contenedor, con un `server{}` por nombre, certificado autofirmado
multi-SAN y todo el tráfico web por 443; el 80 solo redirige con 301. Los
servicios ya no publican sus puertos. Se explica en la sección 12.

**¿Cómo se haría una copia de seguridad?**
`docker compose exec db mariadb-dump ...` y copia de volúmenes. No se ha
implementado porque las copias son una ampliación y el enunciado pide solo el
bloque obligatorio.

**¿Qué pasa si un servicio entra en bucle?**
`docker compose ps` y `docker compose logs <servicio>`. En Joomla, revisar
`.joomla-initializing`; en Gitea/Joomla, revisar el 1045; en Nextcloud,
`status.php` y `config.php`.

**¿Cómo se añade un cuarto servicio?**
Añadir el servicio al compose con su usuario/base en `db-init`, su red, su
puerto, y abrirlo en UFW, DOCKER-USER y el Security Group.

**¿Por qué `restart: unless-stopped`?**
Para recuperarse de fallos y reinicios sin resucitar servicios parados a mano.

**¿Qué evidencia hay de que las contraseñas de Joomla son correctas?**
`password_verify()` de PHP devuelve `bool(true)` para los tres usuarios.

---

## 12. Reverse proxy HTTPS (ampliación)

> Esta sección describe el estado final. Las URLs `http://...:8080/8081/3000/3001`
> de las secciones 2-5 eran el despliegue inicial; ahora todo el tráfico web
> entra por `https://<nombre>` y UFW solo abre 22, 80, 443 y 2222.

### 12.1 Arquitectura

```text
cliente --443--> nginx (contenedor) --frontend--> joomla:80
                                          ├──────> nextcloud:80
                                          ├──────> gitea:3000
                                          └──────> kuma:3001

cliente --80---> nginx --301--> https://<nombre>
MariaDB: solo red backend (internal), sin puertos publicados
Gitea SSH: 2222 -> 22 del contenedor (no es HTTP)
```

Nginx y las cuatro aplicaciones comparten la red `frontend`; por eso nginx
puede resolver `joomla`, `nextcloud`, `gitea` y `kuma` por nombre. MariaDB no
está en `frontend`.

### 12.2 Certificado autofirmado

`03-gen-cert.sh` genera un único certificado multi-SAN válido 365 días:

```bash
openssl req -x509 -nodes -newkey rsa:2048 -sha256 -days 365 \
  -keyout certs/server.key -out certs/server.crt \
  -subj "/C=ES/ST=Lab/L=Lab/O=PYME/CN=pyme.local" \
  -addext "subjectAltName=DNS:joomla.local,DNS:nextcloud.local,DNS:gitea.local,DNS:kuma.local"
```

- `-x509`: certificado autofirmado (no hay CA).
- `-nodes`: clave sin passphrase, para que nginx arranque solo.
- `rsa:2048` y `sha256`: tamaño y firma estándar.
- `-days 365`: vigencia.
- `subjectAltName` (SAN): los cuatro nombres. El `CN` ya no basta en los
  navegadores modernos; miran las SAN.
- `chmod 600 server.key`: la clave solo la lee el propietario/root.
- `certs/` está en `.gitignore`: la clave privada nunca va a Git.

El script es idempotente: si el certificado existe, le quedan más de 24 horas y
contiene las cuatro SAN, no lo regenera. Para renovarlo:

```bash
./03-gen-cert.sh --force
```

El navegador avisará porque no lo firma una CA pública. Es esperado; se acepta
la excepción o se usa `curl -k`. En producción se usaría Let's Encrypt.

### 12.3 Directivas de `nginx/conf.d/pyme.conf`

| Directiva | Qué hace | Por qué |
|---|---|---|
| `map $http_upgrade $connection_upgrade` | Traduce `Upgrade` a `upgrade` o `close`. | WebSocket de Kuma. |
| `resolver 127.0.0.11 valid=10s ipv6=off;` | Usa el DNS interno de Docker y reintenta cada 10 s. | Evita quedarse con la IP antigua de un contenedor recreado. |
| `set $gitea_upstream http://gitea:3000;` + `proxy_pass $gitea_upstream;` | Resuelve el nombre en tiempo de petición. | Docker cambia IPs al recrear; con variable nginx vuelve a preguntar al DNS. |
| `listen 80 default_server;` + `return 301 https://$host$request_uri;` | Todo HTTP se redirige a HTTPS conservando host y ruta. | Requisito: el 80 solo redirige, no sirve contenido. |
| `listen 443 ssl default_server;` + `return 444;` | Cierra la conexión si el `Host`/SNI no coincide con ningún vhost. | No se sirve una aplicación “por defecto” a una IP o nombre desconocido. |
| `listen 443 ssl;` | Escucha HTTPS en el 443. | Todo el tráfico web va cifrado. |
| `server_name joomla.local;` | Selecciona el virtual host por el nombre solicitado. | Un `server{}` por aplicación. |
| `ssl_certificate` / `ssl_certificate_key` | Cargan el certificado y la clave. | TLS. Se montan desde `./certs` en solo lectura. |
| `ssl_protocols TLSv1.2 TLSv1.3;` | Solo versiones modernas de TLS. | Evita protocolos obsoletos. |
| `proxy_pass http://joomla:80;` | Envía la petición al contenedor y puerto interno. | Nginx es el único punto de entrada; las apps no publican puertos. |
| `proxy_http_version 1.1;` | Usa HTTP/1.1 hacia la app. | Necesario para WebSocket y conexiones persistentes. |
| `proxy_set_header Host $host;` | Conserva el nombre original. | La app genera enlaces y cookies para el vhost correcto. |
| `proxy_set_header X-Real-IP $remote_addr;` | Pasa la IP del cliente. | Logs y controles de acceso de la app. |
| `proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;` | Añade la IP a la cadena de proxies. | La app puede ver el cliente original. |
| `proxy_set_header X-Forwarded-Proto $scheme;` | Indica que el cliente usó HTTPS. | Joomla y Nextcloud generan enlaces `https://`; sin esto, `http://`. |
| `proxy_set_header X-Forwarded-Host $host;` | Conserva el host original. | Aplicaciones que construyen URLs absolutas. |
| `proxy_set_header X-Forwarded-Port $server_port;` | Conserva el puerto original (443). | URLs absolutas correctas. |
| `client_max_body_size 0;` (Nextcloud) | Sin límite de subida en nginx. | Nextcloud ya controla sus límites; no cortar subidas grandes. |
| `client_max_body_size 512m;` (Gitea) | Permite adjuntos/repos grandes. | Evita 413 en pushes/adjuntos. |
| `client_max_body_size 64m;` (Joomla) | Límite razonable para medios. | Protege memoria del servidor. |
| `location = /.well-known/carddav` / `caldav` | Redirige a `/remote.php/dav/`. | Descubrimiento de CalDAV/CardDAV de Nextcloud. |
| `proxy_set_header Upgrade $http_upgrade;` | Pasa la cabecera de cambio de protocolo. | WebSocket de Kuma. |
| `proxy_set_header Connection $connection_upgrade;` | Pasa `upgrade` o `close` según el mapa. | Completa el handshake WebSocket. |
| `proxy_read_timeout 3600s;` (Kuma) | Mantiene la conexión hasta 1 hora. | Evita cortar WebSockets inactivos. |

La cabecera `X-Forwarded-Proto` es la clave para que las aplicaciones sepan que
el cliente habla HTTPS aunque nginx les hable por HTTP dentro de la red Docker.
Joomla la usa en `libraries/src/Uri/Uri.php`; Nextcloud la usa junto con
`trusted_proxies`.

### 12.4 Ajustes de cada aplicación

**Gitea.** En el compose:

```yaml
GITEA__server__DOMAIN: gitea.local
GITEA__server__ROOT_URL: https://gitea.local/
GITEA__server__SSH_PORT: 2222
```

`ROOT_URL` hace que los enlaces y la API usen HTTPS; `SSH_PORT` mantiene el
clonado por `ssh://git@gitea.local:2222`. El SSH no pasa por nginx.

**Nextcloud.** Ajustes aplicados con `occ` (y scriptados en
`02-setup-usuarios.sh`):

```bash
occ config:system:set trusted_domains 0 --value=nextcloud.local
occ config:system:set trusted_proxies 0 --value=172.18.0.0/16
occ config:system:set overwriteprotocol --value=https
occ config:system:set overwritehost --value=nextcloud.local
occ config:system:set overwrite.cli.url --value=https://nextcloud.local
```

- `trusted_domains`: acepta el nombre `nextcloud.local`.
- `trusted_proxies`: solo confía en `X-Forwarded-*` si vienen de la subred de
  `pyme_frontend`; evita que un cliente falsifique su IP o el protocolo.
- `overwriteprotocol=https`: genera enlaces HTTPS.
- `overwritehost`: fuerza el host público.
- `overwrite.cli.url`: URL base para `occ` y tareas de fondo.

La imagen oficial **no** lee `NEXTCLOUD_TRUSTED_PROXIES` ni `OVERWRITE*`; por eso
se fijan con `occ` y el compose solo los documenta.

**Joomla.** En `configuration.php`:

```php
public $behind_loadbalancer = '1';
public $force_ssl = 0;
```

`behind_loadbalancer=1` hace que Joomla confíe en `X-Forwarded-Proto` y genere
enlaces HTTPS. `force_ssl` se deja en `0` porque nginx ya redirige el 80 con
301; activarlo añadiría otra redirección y podría provocar bucles si faltara la
cabecera. Se aplica con:

```bash
docker compose exec -u www-data joomla php cli/joomla.php \
  config:set behind_loadbalancer=1
```

y queda integrado en `01-setup-entorno.sh`.

**Kuma.** No necesita cambios de configuración; solo las cabeceras WebSocket y
el `proxy_read_timeout` de nginx.

### 12.5 Puertos y firewall

En el compose solo se publican:

```yaml
nginx:  "80:80", "443:443"
gitea:  "2222:22"
```

Joomla, Nextcloud, Gitea web y Kuma usan `expose` (visible solo en la red
Docker). Los puertos antiguos 8080, 8081, 3000 y 3001 ya no se publican.

UFW final: `22`, `80`, `443`, `2222`. `DOCKER-USER` permite 80, 443 y 2222 por
`--ctorigdstport`, deja pasar `ESTABLISHED,RELATED` y hace `DROP` del resto.
Docker se salta UFW al publicar; la forma real de cerrar un puerto es no
publicarlo. El Security Group de AWS es otra capa externa.

### 12.6 Verificación

```bash
# HTTPS por nombre sin tocar /etc/hosts
for h in joomla.local nextcloud.local gitea.local kuma.local; do
  curl -kI --resolve "$h:443:127.0.0.1" "https://$h/"
done

# Redirección y ausencia de bucles
curl -kIL --resolve joomla.local:443:127.0.0.1 https://joomla.local/

# Certificado y SAN por SNI
openssl s_client -connect 127.0.0.1:443 -servername gitea.local </dev/null 2>/dev/null \
  | openssl x509 -noout -subject -ext subjectAltName

# Logins
curl -k --resolve gitea.local:443:127.0.0.1 -u "gitea_admin:$APP_PASSWORD" \
  https://gitea.local/api/v1/user
curl -k --resolve nextcloud.local:443:127.0.0.1 -u "nextcloud_editor:$NEXTCLOUD_PASSWORD" \
  -X PROPFIND -H "Depth: 0" https://nextcloud.local/remote.php/dav/files/nextcloud_editor/

# WebSocket de Kuma (debe devolver 101)
curl -k -i --http1.1 --resolve kuma.local:443:127.0.0.1 \
  -H "Upgrade: websocket" -H "Connection: Upgrade" \
  -H "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==" -H "Sec-WebSocket-Version: 13" \
  "https://kuma.local/socket.io/?EIO=4&transport=websocket"
```

Resultados reales en `docs/EVIDENCIAS.md`.

### 12.7 Incidencias reales

| Incidencia | Causa | Solución |
|---|---|---|
| 502 en Gitea/Nextcloud tras recrear contenedores | nginx cacheaba la IP antigua de `proxy_pass` | `resolver` + variables + reiniciar nginx |
| Nextcloud ignoraba `OVERWRITE*` del compose | la imagen solo procesa `NEXTCLOUD_TRUSTED_DOMAINS` | fijarlo con `occ` en `02` |
| Joomla generaba enlaces HTTP | faltaba `behind_loadbalancer` | `config:set behind_loadbalancer=1` en `01` |
| 80/443 no conectaban desde fuera | UFW y `DOCKER-USER` solo permitían los puertos antiguos | actualizar `03` a 22/80/443/2222 |

Detalle completo en `docs/EVIDENCIAS.md`.

### 12.8 Preguntas probables (reverse proxy)

**¿Por qué el certificado es autofirmado?**
Porque el laboratorio no tiene una CA pública ni un dominio real. El
certificado cumple TLS y SAN, pero el navegador avisa. En producción se usaría
Let's Encrypt.

**¿Por qué un solo certificado para cuatro nombres?**
Porque lleva las cuatro SAN y se reutiliza en los cuatro `server{}`. Es más
simple que cuatro certificados y demuestra el uso de SNI.

**¿Por qué el 80 solo devuelve 301?**
Porque el requisito es que todo el tráfico web vaya por 443. El 301 conserva
host y ruta, y el navegador repite la petición por HTTPS.

**¿Por qué hay un `server` por defecto en 443 que devuelve 444?**
Para no servir una aplicación a un `Host` o SNI desconocido (por ejemplo, la IP
pelada). Cierra la conexión sin contenido.

**¿Por qué `--resolve` en las pruebas?**
Para probar los nombres contra `127.0.0.1` sin editar `/etc/hosts` y sin
depender de DNS.

**¿Por qué `resolver` y variables en `proxy_pass`?**
Porque Docker asigna IPs nuevas al recrear contenedores. Con
`proxy_pass http://gitea:3000` nginx resuelve al arrancar y puede quedarse con
la IP vieja; con variable + `resolver` vuelve a preguntar al DNS de Docker.

**¿Por qué `X-Forwarded-Proto`?**
Porque TLS termina en nginx y la app recibe HTTP dentro de la red. Esa cabecera
le dice que el cliente original usó HTTPS; sin ella genera enlaces `http://` y
puede entrar en bucles de redirección.

**¿Por qué `trusted_proxies` en Nextcloud?**
Para confiar en `X-Forwarded-For`/`X-Forwarded-Proto` solo si vienen de la
subred de nginx. Si se confiara en cualquier origen, un cliente podría
falsificar su IP o el protocolo.

**¿Por qué `behind_loadbalancer` en Joomla?**
Porque Joomla necesita saber que hay un proxy delante para usar
`X-Forwarded-Proto` y generar enlaces HTTPS. Sin esa opción, el sitio puede
seguir generando `http://`.

**¿Por qué `force_ssl` está a 0?**
Porque nginx ya fuerza el 301. Activar además `force_ssl` añade otra capa de
redirección y aumenta el riesgo de bucles si falta la cabecera. La seguridad la
da nginx.

**¿Por qué el 2222 sigue abierto?**
Es el SSH de Git de Gitea, no tráfico HTTP. El 22 del host es el SSH de
administración; el 2222 se mapea al 22 del contenedor. El enunciado pide
mantenerlo.

**¿Qué pasa si caduca el certificado?**
`./03-gen-cert.sh --force` lo regenera. El script normal no lo toca mientras
queden más de 24 horas y las SAN sean correctas. Tras regenerarlo, nginx recarga
la configuración (`docker compose restart nginx` o `nginx -s reload`).

**¿Por qué `certs/` no está en Git?**
Porque contiene `server.key`, la clave privada. `.gitignore` excluye `certs/`,
`*.key` y `*.bak`; el script `03-gen-cert.sh` sí se versiona.

**¿Cómo se añade un quinto servicio?**
Añadirlo al compose en `frontend`, con `expose` (sin `ports`), crear su
`server{}` con `proxy_pass`, añadir el nombre a `/etc/hosts` y abrir el puerto
solo si es imprescindible. Para HTTP no hay que abrir nada nuevo: entra por 443
y se enruta por `server_name`.

**¿Qué pasa si nginx cae?**
Los servicios siguen vivos en la red Docker, pero no son accesibles desde
fuera. Se recupera con `docker compose up -d nginx` o
`docker compose restart nginx`. Los datos están en volúmenes y no se pierden.
