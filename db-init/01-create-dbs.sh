#!/bin/bash
# Se ejecuta UNA sola vez, al crear la BBDD por primera vez.
# Crea 3 bases de datos y 3 usuarios, cada uno solo con permisos sobre la suya.
# Es idempotente: si el volumen ya existia, se puede relanzar a mano con:
#   docker exec -i pyme-db-1 bash -s < db-init/01-create-dbs.sh
set -e
mariadb --protocol=socket -uroot -p"${MARIADB_ROOT_PASSWORD}" <<SQL
CREATE DATABASE IF NOT EXISTS joomla    CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;
CREATE DATABASE IF NOT EXISTS gitea     CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;
CREATE DATABASE IF NOT EXISTS nextcloud CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;

CREATE USER IF NOT EXISTS 'joomla_db'@'%'    IDENTIFIED BY '${JOOMLA_DB_PASSWORD}';
CREATE USER IF NOT EXISTS 'gitea_db'@'%'     IDENTIFIED BY '${GITEA_DB_PASSWORD}';
CREATE USER IF NOT EXISTS 'nextcloud_db'@'%' IDENTIFIED BY '${NEXTCLOUD_DB_PASSWORD}';

-- Si el usuario ya existia con otra contrasena, la alineamos con .env
ALTER USER 'joomla_db'@'%'    IDENTIFIED BY '${JOOMLA_DB_PASSWORD}';
ALTER USER 'gitea_db'@'%'     IDENTIFIED BY '${GITEA_DB_PASSWORD}';
ALTER USER 'nextcloud_db'@'%' IDENTIFIED BY '${NEXTCLOUD_DB_PASSWORD}';

GRANT ALL PRIVILEGES ON joomla.*    TO 'joomla_db'@'%';
GRANT ALL PRIVILEGES ON gitea.*     TO 'gitea_db'@'%';
GRANT ALL PRIVILEGES ON nextcloud.* TO 'nextcloud_db'@'%';
FLUSH PRIVILEGES;
SQL
