#!/usr/bin/env bash
# 02 - Crea usuarios y permisos en Joomla, Gitea y Nextcloud.
# Se puede ejecutar varias veces: si algo ya existe, lo avisa y sigue.
set -uo pipefail
cd "$(dirname "$0")"

say()  { echo -e "\n\033[1;36m==> $*\033[0m"; }
info() { echo "   - $*"; }

if docker info >/dev/null 2>&1; then DOCKER="docker"; else DOCKER="sudo docker"; fi
DC="$DOCKER compose"
set -a; source .env; set +a
P="$APP_PASSWORD"
PJ="${JOOMLA_PASSWORD:-$P}"
PN="${NEXTCLOUD_PASSWORD:-$P}"
MAIL="example.com"

# =====================================================================
# JOOMLA  (admin ya lo crea el contenedor al instalar)
# Roles: joomla_admin = Super Users | editor = Editor | lector = Registered
# =====================================================================
say "Joomla"
info "joomla_admin (Super Users) -> creado en la instalacion"
joomla_user() { # usuario, nombre, grupo
  $DC exec -T -u www-data joomla php cli/joomla.php user:add \
    --username="$1" --name="$2" --password="$PJ" --email="$1@$MAIL" --usergroup="$3" \
    >/dev/null 2>&1 && info "$1 ($3) creado" || info "$1: ya existe o fallo (ver logs)"
}
joomla_user joomla_editor "Editor Joomla" "Editor"
joomla_user joomla_lector "Lector Joomla" "Registered"

# =====================================================================
# GITEA
# Roles: gitea_admin = administrador del sitio
#        gitea_editor = escritura en el repo pyme/docs
#        gitea_lector = solo lectura en pyme/docs
# =====================================================================
say "Gitea"
gitea_user() { # usuario, [--admin]
  $DC exec -T -u git gitea gitea admin user create \
    --username "$1" --password "$P" --email "$1@$MAIL" --must-change-password=false ${2:-} \
    >/dev/null 2>&1 && info "$1 creado" || info "$1: ya existe o fallo"
}
gitea_user gitea_admin --admin
gitea_user gitea_editor
gitea_user gitea_lector

# La API se consulta por HTTPS a traves de nginx. --resolve evita depender de
# /etc/hosts y -k acepta el certificado autofirmado.
API="https://gitea.local/api/v1"
AUTH="gitea_admin:$P"
J='Content-Type: application/json'
gapi() { curl -ksS --resolve gitea.local:443:127.0.0.1 -u "$AUTH" "$@"; }
gapi -H "$J" -X POST "$API/orgs" \
  -d '{"username":"pyme","visibility":"private"}' >/dev/null && info "organizacion pyme"
gapi -H "$J" -X POST "$API/orgs/pyme/repos" \
  -d '{"name":"docs","private":true,"auto_init":true}' >/dev/null && info "repo pyme/docs"
gapi -H "$J" -X PUT "$API/repos/pyme/docs/collaborators/gitea_editor" \
  -d '{"permission":"write"}' >/dev/null && info "gitea_editor -> write"
gapi -H "$J" -X PUT "$API/repos/pyme/docs/collaborators/gitea_lector" \
  -d '{"permission":"read"}' >/dev/null && info "gitea_lector -> read"

# =====================================================================
# NEXTCLOUD
# Grupos: editores, lectores
# Carpetas compartidas (Group folders):
#   Documentacion -> editores: lectura+escritura | lectores: solo lectura
#   Edicion       -> editores: lectura+escritura | lectores: SIN acceso
# =====================================================================
say "Nextcloud"
occ() { $DC exec -T -u www-data nextcloud php occ "$@"; }
occ_pass() { $DC exec -T -u www-data -e OC_PASS="$PN" nextcloud php occ "$@"; }

occ group:add editores >/dev/null 2>&1 && info "grupo editores"
occ group:add lectores >/dev/null 2>&1 && info "grupo lectores"

nc_user() { # usuario, nombre, grupo
  occ_pass user:add --password-from-env --display-name="$2" --group="$3" "$1" \
    >/dev/null 2>&1 && info "$1 creado en $3" || info "$1: ya existe o fallo"
}
nc_user nextcloud_editor "Editor Nextcloud" editores
nc_user nextcloud_lector "Lector Nextcloud" lectores
occ group:adduser admin nextcloud_admin >/dev/null 2>&1
info "nextcloud_admin (grupo admin) -> creado en la instalacion"

occ app:install groupfolders >/dev/null 2>&1 || true
occ app:enable groupfolders  >/dev/null 2>&1 || true

make_folder() { # nombre -> imprime el id (crea si no existe)
  local out id
  out=$(occ groupfolders:create "$1" 2>/dev/null || true)
  id=$(printf '%s\n' "$out" | grep -oE '[0-9]+' | tail -n1)
  if [ -z "$id" ]; then
    id=$(occ groupfolders:list 2>/dev/null | awk -F'|' -v n="$1" '
      { gsub(/^[ \t]+|[ \t]+$/, "", $3); if ($3 == n) { gsub(/[ \t]/, "", $2); print $2 } }')
  fi
  printf '%s' "$id"
}
ID_DOC=$(make_folder Documentacion)
ID_EDI=$(make_folder Edicion)
if [ -n "$ID_DOC" ] && [ -n "$ID_EDI" ]; then
  occ groupfolders:group "$ID_DOC" editores read write delete >/dev/null
  occ groupfolders:group "$ID_DOC" lectores read  >/dev/null
  occ groupfolders:group "$ID_EDI" editores read write delete >/dev/null
  info "Documentacion (id $ID_DOC): editores=escritura, lectores=lectura"
  info "Edicion (id $ID_EDI): editores=escritura, lectores=sin acceso"
else
  info "No se pudieron crear las carpetas (¿app groupfolders no instalada?)."
  info "Revisa: $DC exec -u www-data nextcloud php occ app:list | grep groupfolders"
fi

# --- Reverse proxy HTTPS ----------------------------------------------
# La imagen oficial no aplica NEXTCLOUD_TRUSTED_PROXIES ni OVERWRITE*; se
# fijan aqui con occ para que el ajuste sea reproducible. La subred se lee
# de la red real de Docker para no hardcodearla.
say "Nextcloud detras del proxy HTTPS"
FRONTEND_SUBNET=$($DOCKER network inspect pyme_frontend \
  --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}' 2>/dev/null || true)
occ config:system:set trusted_domains 0 --value=nextcloud.local >/dev/null 2>&1 \
  && info "trusted_domains[0] = nextcloud.local"
if [ -n "$FRONTEND_SUBNET" ]; then
  occ config:system:set trusted_proxies 0 --value="$FRONTEND_SUBNET" >/dev/null 2>&1 \
    && info "trusted_proxies = $FRONTEND_SUBNET"
else
  info "AVISO: no se pudo detectar la subred de pyme_frontend"
fi
occ config:system:set overwriteprotocol --value=https >/dev/null 2>&1
occ config:system:set overwritehost --value=nextcloud.local >/dev/null 2>&1
occ config:system:set overwrite.cli.url --value=https://nextcloud.local >/dev/null 2>&1
info "overwriteprotocol=https, overwritehost=nextcloud.local"

say "Usuarios listos. Contrasenas en .env: APP_PASSWORD (admins), JOOMLA_PASSWORD (Joomla) y NEXTCLOUD_PASSWORD (usuarios Nextcloud)."
