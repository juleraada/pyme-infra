#!/usr/bin/env bash
# 03 - Firewall del host.
#   - UFW con politica por defecto: denegar entrada, permitir salida.
#   - Abre solo los puertos del proyecto.
#   - Docker publica puertos saltandose UFW (cadena FORWARD/DOCKER-USER):
#     se anade una allowlist en DOCKER-USER para que solo pasen esos puertos.
# Es idempotente: se puede relanzar tras un reinicio.
set -euo pipefail
cd "$(dirname "$0")"

if [ "$(id -u)" -eq 0 ]; then SUDO=""; else SUDO="sudo"; fi
IFACE="${IFACE:-$(ip -4 route get 1.1.1.1 | awk '{print $5; exit}')}"
PORTS=(22 80 443 2222)

if ! command -v ufw >/dev/null 2>&1; then
  $SUDO apt-get update -qq
  $SUDO apt-get install -y ufw
fi

$SUDO ufw default deny incoming
$SUDO ufw default allow outgoing

# Cierra las reglas de la etapa anterior (puertos 8080/8081/3000/3001).
# Se borra por numero para eliminar tambien las reglas IPv6.
for p in 8080 8081 3000 3001; do
  while $SUDO ufw status numbered | grep -qE "\[[ 0-9]+\] ${p}/tcp"; do
    num=$($SUDO ufw status numbered | grep -E "\[[ 0-9]+\] ${p}/tcp" | head -1 \
      | sed -E 's/^\[[ ]*([0-9]+)\].*/\1/')
    $SUDO ufw --force delete "$num" >/dev/null
  done
done

for p in "${PORTS[@]}"; do
  $SUDO ufw allow "${p}/tcp" comment "pyme-${p}" >/dev/null
done

# Salvaguarda: no activar UFW sin SSH permitido.
if ! $SUDO ufw show added | grep -q '22/tcp'; then
  echo "ERROR: 22/tcp no esta permitido; no se activa UFW." >&2
  exit 1
fi

$SUDO ufw --force enable
$SUDO ufw reload >/dev/null

# Docker escribe sus reglas en FORWARD y se salta UFW. DOCKER-USER se evalua
# antes que las reglas de Docker: permitimos los puertos publicados y el
# trafico establecido, y descartamos el resto de entradas nuevas por $IFACE.
$SUDO iptables -F DOCKER-USER
# OJO: en DOCKER-USER el paquete ya paso por DNAT, asi que --dports veria el
# puerto del contenedor (80, 22...). Filtramos por el puerto original.
for p in 80 443 2222; do
  $SUDO iptables -A DOCKER-USER -i "$IFACE" -p tcp \
    -m conntrack --ctorigdstport "$p" -j RETURN
done
$SUDO iptables -A DOCKER-USER -i "$IFACE" -m conntrack \
  --ctstate ESTABLISHED,RELATED -j RETURN
$SUDO iptables -A DOCKER-USER -i "$IFACE" -j DROP

echo "==> UFW"
$SUDO ufw status verbose
echo "==> DOCKER-USER"
$SUDO iptables -L DOCKER-USER -n -v
