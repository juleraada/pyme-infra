#!/usr/bin/env bash
# 03 - Genera un certificado autofirmado multi-SAN para el reverse proxy.
# Idempotente: si ya existe uno valido para los cuatro nombres, no lo regenera.
# Uso: ./03-gen-cert.sh [--force]
set -euo pipefail
cd "$(dirname "$0")"

CERT_DIR="certs"
CRT="$CERT_DIR/server.crt"
KEY="$CERT_DIR/server.key"
DAYS=365
NAMES="joomla.local nextcloud.local gitea.local kuma.local"
FORCE="${1:-}"

mkdir -p "$CERT_DIR"
chmod 700 "$CERT_DIR"

need=1
if [ "$FORCE" != "--force" ] && [ -s "$CRT" ] && [ -s "$KEY" ] \
   && openssl x509 -checkend 86400 -noout -in "$CRT" >/dev/null 2>&1; then
  need=0
  for n in $NAMES; do
    openssl x509 -noout -text -in "$CRT" 2>/dev/null | grep -q "DNS:$n" || need=1
  done
fi

if [ "$need" -eq 1 ]; then
  SAN=""
  for n in $NAMES; do
    SAN="${SAN}DNS:${n},"
  done
  SAN="${SAN%,}"

  openssl req -x509 -nodes -newkey rsa:2048 -sha256 -days "$DAYS" \
    -keyout "$KEY" -out "$CRT" \
    -subj "/C=ES/ST=Lab/L=Lab/O=PYME/CN=pyme.local" \
    -addext "subjectAltName=$SAN" >/dev/null 2>&1

  chmod 600 "$KEY"
  chmod 644 "$CRT"
  echo "Certificado generado en $CRT (valido $DAYS dias)"
else
  echo "Certificado vigente, no se regenera ($CRT)"
fi

echo "--- Certificado ---"
openssl x509 -in "$CRT" -noout -subject -dates -ext subjectAltName
