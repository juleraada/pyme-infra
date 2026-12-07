#!/usr/bin/env bash
# 01 - Crea el entorno: Docker, contenedores, y fail2ban (opcional).
# NO toca UFW ni el Security Group.
set -euo pipefail
cd "$(dirname "$0")"

say() { echo -e "\n\033[1;36m==> $*\033[0m"; }

# --- 1. Docker ---------------------------------------------------------
say "Comprobando Docker"
if ! command -v docker >/dev/null 2>&1; then
  echo "Docker no esta instalado, instalando..."
  curl -fsSL https://get.docker.com | sudo sh
  sudo usermod -aG docker "$USER"
fi
if docker info >/dev/null 2>&1; then DOCKER="docker"; else DOCKER="sudo docker"; fi
DC="$DOCKER compose"
echo "Usando: $DC"

# --- 2. Fichero .env ---------------------------------------------------
say "Comprobando .env"
if [ ! -f .env ]; then
  echo "Falta .env. Copia .env.example a .env y rellena las contraseñas."; exit 1
fi
set -a; source .env; set +a

# --- 3. Certificado autofirmado ---------------------------------------
say "Generando certificado autofirmado (si falta o caduca)"
./03-gen-cert.sh

# --- 4. Levantar contenedores -----------------------------------------
say "Levantando contenedores (la primera vez descarga imagenes, tarda)"
$DC pull
$DC up -d

# --- 5. Esperar a que respondan por HTTPS -----------------------------
# Se usa --resolve para no depender de /etc/hosts y -k por el certificado
# autofirmado. Todo el trafico web entra por nginx en el 443.
wait_for() {   # nombre, host, ruta, texto a buscar (opcional)
  local name="$1" host="$2" path="${3:-/}" pat="${4:-}"
  echo -n "Esperando a $name"
  for _ in $(seq 1 120); do
    if [ -n "$pat" ]; then
      curl -kfsS -m 5 --resolve "$host:443:127.0.0.1" "https://$host$path" 2>/dev/null \
        | grep -q "$pat" && { echo " OK"; return 0; }
    else
      code=$(curl -ks -o /dev/null -m 5 -w '%{http_code}' \
        --resolve "$host:443:127.0.0.1" "https://$host$path" || true)
      [[ "$code" =~ ^(200|301|302|303)$ ]] && { echo " OK"; return 0; }
    fi
    echo -n "."; sleep 5
  done
  echo " TIMEOUT. Mira: $DC logs $name"; return 1
}
say "Esperando a los servicios (Joomla y Nextcloud se instalan solos, 2-5 min)"
wait_for gitea     gitea.local     /
wait_for joomla    joomla.local    /
wait_for nextcloud nextcloud.local /status.php 'installed":true'
wait_for kuma      kuma.local      /

# --- 6. Ajustes de las aplicaciones para HTTPS ------------------------
# Joomla debe saber que hay un proxy delante para generar enlaces https.
say "Ajustando Joomla para HTTPS tras el proxy"
for _ in $(seq 1 60); do
  $DC exec -T joomla test -f /var/www/html/configuration.php >/dev/null 2>&1 && break
  sleep 5
done
if $DC exec -T joomla test -f /var/www/html/configuration.php >/dev/null 2>&1; then
  $DC exec -T -u www-data joomla php /var/www/html/cli/joomla.php \
    config:set behind_loadbalancer=1 >/dev/null
  echo "behind_loadbalancer=1 (enlaces https; nginx fuerza el 301)"
else
  echo "AVISO: configuration.php no existe aun; revisa la instalacion de Joomla."
fi

# --- 7. fail2ban (opcional) -------------------------------------------
if [ "${INSTALL_FAIL2BAN:-no}" = "yes" ]; then
  say "Instalando fail2ban (proteccion de SSH)"
  sudo apt-get update -qq
  sudo apt-get install -y fail2ban
  sudo tee /etc/fail2ban/jail.d/sshd.local >/dev/null <<JAIL
[sshd]
enabled  = true
backend  = systemd
maxretry = 5
findtime = 10m
bantime  = 1h
JAIL
  sudo systemctl enable --now fail2ban
  sudo systemctl restart fail2ban
  sudo fail2ban-client status sshd || true
fi

say "Entorno listo. Siguiente paso: ./02-setup-usuarios.sh"
$DC ps
