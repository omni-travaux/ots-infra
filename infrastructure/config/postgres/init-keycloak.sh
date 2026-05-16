#!/bin/bash
set -e

# Create keycloak database and user
# Uses KC_DB_USERNAME and KC_DB_PASSWORD from environment variables
KC_USER="${KC_DB_USERNAME:-keycloak}"
KC_PASS="${KC_DB_PASSWORD:-keycloak}"

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" <<-EOSQL
    CREATE DATABASE keycloak;
    CREATE USER $KC_USER WITH ENCRYPTED PASSWORD '$KC_PASS';
    GRANT ALL PRIVILEGES ON DATABASE keycloak TO $KC_USER;
EOSQL

# Connect to keycloak database and set up schema permissions
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "keycloak" <<-EOSQL
    GRANT ALL ON SCHEMA public TO $KC_USER;
    ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO $KC_USER;
    ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON SEQUENCES TO $KC_USER;
EOSQL

echo "Keycloak database and user '$KC_USER' created successfully!"
