# Evidencias — Reverse proxy HTTPS

Fecha: 2026-12-06. Servidor: EC2 Ubuntu, IP pública `54.234.247.236`.
Proyecto: `/home/EC2PRO/pyme-infra` (`name: pyme`).

> **Nota de IP (2026-12-07).** Las pruebas de este documento se hicieron con la
> IP `54.234.247.236`. Al detener y arrancar la instancia, la IP cambió a
> `98.94.7.190`; el certificado y la configuración no cambian. Las pruebas
> finales se repitieron con la IP nueva y se añaden al final del documento.

> Las contraseñas reales están en `.env` y no se reproducen aquí. En los
> comandos se usan `$APP_PASSWORD`, `$JOOMLA_PASSWORD` y
> `$NEXTCLOUD_PASSWORD`, cargadas con `set -a; . ./.env; set +a`.

## Etapa 0 — Copias de seguridad

```bash
cd /home/EC2PRO/pyme-infra
for f in docker-compose.yml 01-setup-entorno.sh 02-setup-usuarios.sh \
         03-setup-firewall.sh README.md; do
  cp -p "$f" "$f.bak"
done
ls -1 *.bak
```

```text
01-setup-entorno.sh.bak
02-setup-usuarios.sh.bak
03-setup-firewall.sh.bak
README.md.bak
docker-compose.yml.bak
```

También se añadieron a `.gitignore` (sin commit): `certs/`, `*.key` y `*.bak`.

## Etapa 1 — Certificado autofirmado

```bash
./03-gen-cert.sh
openssl x509 -in certs/server.crt -noout -subject -dates -ext subjectAltName
```

```text
Certificado generado en certs/server.crt (valido 365 dias)
subject=C=ES, ST=Lab, L=Lab, O=PYME, CN=pyme.local
notBefore=Dec  6 22:11:53 2026 GMT
notAfter=Dec  6 22:11:53 2027 GMT
X509v3 Subject Alternative Name:
    DNS:joomla.local, DNS:nextcloud.local, DNS:gitea.local, DNS:kuma.local
```

Idempotencia (segunda ejecución):

```text
Certificado vigente, no se regenera (certs/server.crt)
```

El script usa `openssl req -x509 -nodes -newkey rsa:2048 -sha256 -days 365` y
un solo certificado multi-SAN. La clave queda en `certs/server.key` con modo
`600`; `certs/` está excluido de Git.

## Etapa 2 — Proxy en paralelo (puertos antiguos aún publicados)

```bash
docker compose up -d
docker compose ps
```

```text
NAME               STATUS                    PORTS
pyme-db-1          Up (healthy)              3306/tcp
pyme-gitea-1       Up                        0.0.0.0:3000->3000/tcp, 0.0.0.0:2222->22/tcp
pyme-joomla-1      Up                        0.0.0.0:8080->80/tcp
pyme-kuma-1        Up (healthy)              0.0.0.0:3001->3001/tcp
pyme-nextcloud-1   Up                        0.0.0.0:8081->80/tcp
pyme-nginx-1       Up                        0.0.0.0:80->80/tcp, 0.0.0.0:443->443/tcp
```

HTTPS por nombre, sin tocar `/etc/hosts`:

```bash
for h in joomla.local nextcloud.local gitea.local kuma.local; do
  curl -k -s -o /dev/null -L -m 20 \
    -w "$h final=%{http_code} redirects=%{num_redirects}\n" \
    --resolve "$h:443:127.0.0.1" "https://$h/"
done
```

```text
joomla.local       final=200 redirects=0
nextcloud.local    final=200 redirects=1   (-> /login)
gitea.local        final=200 redirects=0
kuma.local         final=200 redirects=1   (-> /dashboard)
```

HTTP solo redirige:

```text
joomla.local       301 https://joomla.local/
nextcloud.local    301 https://nextcloud.local/
gitea.local        301 https://gitea.local/
kuma.local         301 https://kuma.local/
```

Certificado servido con SNI:

```bash
openssl s_client -connect 127.0.0.1:443 -servername gitea.local </dev/null 2>/dev/null \
  | openssl x509 -noout -subject -ext subjectAltName
```

```text
subject=C=ES, ST=Lab, L=Lab, O=PYME, CN=pyme.local
X509v3 Subject Alternative Name:
    DNS:joomla.local, DNS:nextcloud.local, DNS:gitea.local, DNS:kuma.local
```

Contenido mixto (se excluye el namespace SVG `http://www.w3.org/2000/svg`):

```text
joomla.local       0 enlaces http absolutos
nextcloud.local    0 enlaces http absolutos
gitea.local        0 enlaces http absolutos
```

Login y sesión por HTTPS:

```text
Gitea API /api/v1/user:  gitea_admin 200, gitea_editor 200, gitea_lector 200
Nextcloud PROPFIND DAV:   nextcloud_admin 207, nextcloud_editor 207, nextcloud_lector 207
Joomla administrator:     POST 303 -> /administrator/index.php; sesión autenticada
Kuma WebSocket:           HTTP 101 Switching Protocols
Joomla password_verify:   joomla_admin OK, joomla_editor OK, joomla_lector OK
```

Permisos de las carpetas de Nextcloud a través del proxy HTTPS:

```text
editor PUT Documentacion:    201
editor DELETE Documentacion: 204
lector PUT Documentacion:    403
lector PUT Edicion:          404
editor PUT Edicion:          201
editor DELETE Edicion:       204
```

## Etapa 3 — Cierre de los puertos antiguos

Cambios en `docker-compose.yml`: se quitaron `8080:80`, `8081:80`, `3000:3000`
y `3001:3001`; se dejaron `expose` internos y solo se publican `80:80`, `443:443`
(nginx) y `2222:22` (SSH de Gitea).

```bash
docker compose up -d
docker compose ps
```

```text
NAME               STATUS                    PORTS
pyme-db-1          Up (healthy)              3306/tcp
pyme-gitea-1       Up                        3000/tcp, 0.0.0.0:2222->22/tcp
pyme-joomla-1      Up                        80/tcp
pyme-kuma-1        Up (healthy)              3001/tcp
pyme-nextcloud-1   Up                        80/tcp
pyme-nginx-1       Up                        0.0.0.0:80->80/tcp, 0.0.0.0:443->443/tcp
```

```bash
docker port pyme-joomla-1      # vacío
docker port pyme-nextcloud-1   # vacío
docker port pyme-kuma-1        # vacío
docker port pyme-gitea-1       # solo 22/tcp -> 0.0.0.0:2222
docker port pyme-db-1          # vacío
```

```bash
sudo ss -tlnp | grep -E ':(22|80|443|2222|3000|3001|8080|8081)\b'
```

```text
LISTEN 0.0.0.0:443    docker-proxy
LISTEN 0.0.0.0:2222   docker-proxy
LISTEN 0.0.0.0:22     sshd
LISTEN 0.0.0.0:80     docker-proxy
```

UFW final:

```text
Status: active
22/tcp    ALLOW
2222/tcp  ALLOW
80/tcp    ALLOW
443/tcp   ALLOW
```

`DOCKER-USER` final:

```text
1 RETURN tcp -- ens5 ctorigdstport 80
2 RETURN tcp -- ens5 ctorigdstport 443
3 RETURN tcp -- ens5 ctorigdstport 2222
4 RETURN all -- ens5 ctstate RELATED,ESTABLISHED
5 DROP   all -- ens5
```

Segunda sesión SSH tras los cambios (sin reutilizar `ControlMaster`):

```text
SSH nueva sesion OK: EC2PRO
ufw: Status: active
```

Pruebas desde el equipo cliente (fuera del servidor):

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

HTTPS y HTTP externos por nombre (`--resolve` contra la IP pública):

```text
joomla.local       final=200 redirects=0
nextcloud.local    final=200 redirects=1
gitea.local        final=200 redirects=0
kuma.local         final=200 redirects=1

joomla.local       301 https://joomla.local/
nextcloud.local    301 https://nextcloud.local/
gitea.local        301 https://gitea.local/
kuma.local         301 https://kuma.local/

http://54.234.247.236:8080/ -> 000 (sin respuesta)
http://54.234.247.236:8081/ -> 000 (sin respuesta)
http://54.234.247.236:3000/ -> 000 (sin respuesta)
http://54.234.247.236:3001/ -> 000 (sin respuesta)
```

Ajustes finales comprobados:

```text
Gitea app.ini: DOMAIN=gitea.local, ROOT_URL=https://gitea.local/, SSH_PORT=2222
Joomla configuration.php: behind_loadbalancer = '1', force_ssl = 0
Nextcloud: trusted_domains = nextcloud.local localhost 54.234.247.236
           trusted_proxies = 172.18.0.0/16
           overwriteprotocol = https
           overwritehost = nextcloud.local
           overwrite.cli.url = https://nextcloud.local
```

## Etapa 4 — Scripts y README

```bash
bash -n 01-setup-entorno.sh
bash -n 02-setup-usuarios.sh
bash -n 03-setup-firewall.sh
bash -n 03-gen-cert.sh
docker compose config --quiet
```

```text
sintaxis OK
compose OK
```

`./02-setup-usuarios.sh` ejecutado de nuevo (idempotente) y ya usando
`https://gitea.local` con `curl -k --resolve` para la API:

```text
==> Joomla
   - joomla_editor: ya existe o fallo (ver logs)
   - joomla_lector: ya existe o fallo (ver logs)
==> Gitea
   - gitea_admin: ya existe o fallo
   - gitea_editor: ya existe o fallo
   - gitea_lector: ya existe o fallo
   - organizacion pyme
   - repo pyme/docs
   - gitea_editor -> write
   - gitea_lector -> read
==> Nextcloud
   - nextcloud_editor: ya existe o fallo
   - nextcloud_lector: ya existe o fallo
   - Documentacion (id 1): editores=escritura, lectores=lectura
   - Edicion (id 2): editores=escritura, lectores=sin acceso
==> Nextcloud detras del proxy HTTPS
   - trusted_domains[0] = nextcloud.local
   - trusted_proxies = 172.18.0.0/16
   - overwriteprotocol=https, overwritehost=nextcloud.local
```

`01-setup-entorno.sh` se actualizó para llamar a `./03-gen-cert.sh` antes de
`docker compose up -d`, esperar por HTTPS con `--resolve` y fijar
`behind_loadbalancer=1`. Se validó su sintaxis y se ejecutaron por separado sus
comprobaciones HTTPS; no se reejecutó completo para no lanzar otro
`docker compose pull` sobre imágenes `latest`.

README actualizado: tabla de acceso `https://<nombre>`, línea de `/etc/hosts`,
aviso de certificado autofirmado, UFW/DOCKER-USER nuevos y solución de
problemas del proxy.

---

# Incidencias

## 1. 502 Bad Gateway tras recrear los contenedores

**Síntoma.** En la etapa 3, tras `docker compose up -d`, Joomla y Kuma
respondían 200 pero Gitea y Nextcloud devolvían 502. Los logs de nginx mostraban
conexiones a las IP antiguas:

```text
connect() failed (111: Connection refused) while connecting to upstream,
upstream: "http://172.18.0.3:3000/" (gitea.local)
connect() failed (111: Connection refused) while connecting to upstream,
upstream: "http://172.18.0.5:80/" (nextcloud.local)
```

**Causa.** `proxy_pass http://gitea:3000` resuelve el nombre al arrancar nginx y
guarda la IP. Al recrear los contenedores, Docker les asignó otras IP y nginx
seguía apuntando a las antiguas. Un `reload` no bastó en ese momento; fue
necesario reiniciar el contenedor de nginx.

**Solución.** Se añadió `resolver 127.0.0.11 valid=10s ipv6=off;` y se pasó a
variables (`set $gitea_upstream http://gitea:3000; proxy_pass $gitea_upstream;`)
para que nginx vuelva a resolver. Se reinició nginx:

```bash
docker restart pyme-nginx-1
```

Resultado: los cuatro nombres devolvieron 200 y el login/API/DAV/WebSocket
siguieron funcionando.

## 2. La imagen de Nextcloud no aplica las variables del proxy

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
mantienen las variables como documentación, con un comentario que avisa de que
la imagen no las aplica.

## 3. Joomla no tenía `behind_loadbalancer`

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

```text
public $behind_loadbalancer = '1';
```

`force_ssl` se deja en `0` porque nginx ya fuerza el 301 de HTTP a HTTPS;
activarlo añadiría otra redirección sin necesidad. Se comprobó que no hay
contenido mixto ni bucles.

## 4. Los puertos 80/443 estaban bloqueados por UFW/DOCKER-USER

**Síntoma.** nginx respondía correctamente por `127.0.0.1:443`, pero desde fuera
los puertos 80 y 443 no conectaban.

**Causa.** UFW solo tenía reglas para los puertos antiguos y la cadena
`DOCKER-USER` solo permitía `8080, 8081, 3000, 3001, 2222`; el `DROP` final
descartaba el 80/443.

**Solución.** Se actualizó `03-setup-firewall.sh` para permitir
`22, 80, 443, 2222` en UFW y `80, 443, 2222` en `DOCKER-USER`, y se ejecutó.
Resultado: HTTPS externo 200, HTTP externo 301 y puertos antiguos cerrados.

## 5. Aviso de certificado autofirmado (esperado)

**Síntoma.** El navegador advierte que el certificado no es de confianza y
`curl` sin `-k` falla.

**Causa.** El certificado está autofirmado; no lo firma una CA pública.

**Solución.** Es el comportamiento esperado en el laboratorio: aceptar la
excepción en el navegador o usar `curl -k`. En producción se sustituiría por un
certificado de Let's Encrypt. No es un fallo del despliegue.

---

# Verificación final con la IP nueva (2026-12-07)

La instancia se detuvo y arrancó de nuevo; la IP pública pasó a
`98.94.7.190`. El kernel `7.0.0-1021-aws` quedó en ejecución y los contenedores
arrancaron con `restart: unless-stopped`. Se volvió a ejecutar el firewall para
restaurar `DOCKER-USER`, que no persiste tras el reinicio.

```text
uname -r
7.0.0-1021-aws

docker compose ps
pyme-db-1          Up (healthy)   3306/tcp
pyme-gitea-1       Up             3000/tcp, 0.0.0.0:2222->22/tcp
pyme-joomla-1      Up             80/tcp
pyme-kuma-1        Up (healthy)   3001/tcp
pyme-nextcloud-1   Up             80/tcp
pyme-nginx-1       Up             0.0.0.0:80->80/tcp, 0.0.0.0:443->443/tcp
```

HTTPS y HTTP externos con `--resolve` contra `98.94.7.190`:

```text
joomla.local       final=200 redirects=0
nextcloud.local    final=200 redirects=1
gitea.local        final=200 redirects=0
kuma.local         final=200 redirects=1

HTTP: los cuatro nombres devuelven 301 a https://<nombre>/
```

Puertos desde el equipo cliente:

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

Firewall tras relanzar `03-setup-firewall.sh`:

```text
UFW: active; 22, 80, 443 y 2222/tcp ALLOW IN
DOCKER-USER:
  RETURN tcp -- ens5 ctorigdstport 80
  RETURN tcp -- ens5 ctorigdstport 443
  RETURN tcp -- ens5 ctorigdstport 2222
  RETURN all -- ens5 ctstate RELATED,ESTABLISHED
  DROP   all -- ens5
```

Certificado sin cambios (sigue vigente y con los cuatro SAN):

```text
subject=C=ES, ST=Lab, L=Lab, O=PYME, CN=pyme.local
X509v3 Subject Alternative Name:
    DNS:joomla.local, DNS:nextcloud.local, DNS:gitea.local, DNS:kuma.local
notAfter=Dec  6 22:11:53 2027 GMT
```

Ajuste adicional tras el cambio de IP:

```text
occ config:system:set trusted_domains 2 --value=98.94.7.190
trusted_domains = nextcloud.local, localhost, 98.94.7.190
```

Así Nextcloud acepta tanto el nombre como la IP pública actual, y se retira la
IP antigua de la lista de confianza.
