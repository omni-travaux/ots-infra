#!/bin/bash

# OTS ERP Restore Script
# Restores PostgreSQL database and MinIO data from backup

set -euo pipefail

# Configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFRA_DIR="$(dirname "$SCRIPT_DIR")"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/ots-erp}"
PROJECT_NAME="${PROJECT_NAME:-compose}"
COMPOSE_DIR="$INFRA_DIR/compose"
ENV_FILE="${ENV_FILE:-$COMPOSE_DIR/.env}"
COMPOSE_FILES=(
    "$COMPOSE_DIR/compose.base.yaml"
    "$COMPOSE_DIR/compose.infra.yaml"
    "$COMPOSE_DIR/compose.platform.yaml"
    "$COMPOSE_DIR/compose.apps.yaml"
)

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

log_info()  { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# Display usage
usage() {
    echo "Usage: $0 <backup_timestamp>"
    echo ""
    echo "Example: $0 20250128_143000"
    echo ""
    echo "Available backups:"
    ls -1 "$BACKUP_DIR"/*.manifest 2>/dev/null | xargs -n 1 basename | sed 's/backup_/  /' | sed 's/.manifest//' || echo "  (none)"
    exit 1
}

# Check if timestamp provided
if [ -z "${1:-}" ]; then
    log_error "Backup timestamp not provided!"
    usage
fi

TIMESTAMP="$1"

# Source .env for DB credentials
if [[ -f "$ENV_FILE" ]]; then
    log_info "Loading environment from $ENV_FILE"
    set +u
    source "$ENV_FILE"
    set -u
else
    log_warn ".env not found at $ENV_FILE — using defaults"
fi

DB_NAME="${POSTGRES_DB:-ots_erp_db}"
DB_USER="${POSTGRES_USER:-ots}"

# Verify backup files exist
POSTGRES_BACKUP="$BACKUP_DIR/postgres_${TIMESTAMP}.sql.gz"
MINIO_BACKUP="$BACKUP_DIR/minio_${TIMESTAMP}.tar.gz"
MANIFEST="$BACKUP_DIR/backup_${TIMESTAMP}.manifest"

if [[ ! -f "$POSTGRES_BACKUP" ]]; then
    # Check encrypted variant
    if [[ -f "$POSTGRES_BACKUP.enc" ]]; then
        log_info "Found encrypted backup — decrypting..."
        if [[ -z "${BACKUP_ENCRYPTION_KEY:-}" ]]; then
            log_error "Encrypted backup requires BACKUP_ENCRYPTION_KEY environment variable!"
            exit 1
        fi
        openssl enc -aes-256-cbc -d -salt -pbkdf2 \
            -in "$POSTGRES_BACKUP.enc" \
            -out "$POSTGRES_BACKUP" \
            -pass pass:"$BACKUP_ENCRYPTION_KEY"
    else
        log_error "PostgreSQL backup not found: $POSTGRES_BACKUP"
        exit 1
    fi
fi

if [[ -f "$MANIFEST" ]]; then
    log_info "Backup manifest:"
    cat "$MANIFEST"
    echo ""
else
    log_warn "Backup manifest not found: $MANIFEST"
fi

# Confirmation prompt
read -p "$(echo -e ${YELLOW}WARNING: This will overwrite the current database. Continue? [y/N]:${NC} )" -n 1 -r
echo
if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    log_info "Restore cancelled."
    exit 0
fi

log_info "Starting restore process at $(date)"

# Stop application services to prevent connections
log_info "Stopping application services..."
docker compose "${COMPOSE_FILES[@]}" -p "$PROJECT_NAME" stop ots-erp-back ots-erp-front 2>/dev/null || true

# Restore PostgreSQL
log_info "Restoring PostgreSQL database..."
POSTGRES_CONTAINER=$(docker compose "${COMPOSE_FILES[@]}" -p "$PROJECT_NAME" ps -q postgres)

if [[ -z "$POSTGRES_CONTAINER" ]]; then
    log_error "PostgreSQL container not found! Is the database service running?"
    exit 1
fi

# Drop and recreate database
log_info "Dropping existing database..."
docker exec "$POSTGRES_CONTAINER" psql -U "$DB_USER" -c "DROP DATABASE IF EXISTS ${DB_NAME};" postgres
log_info "Creating fresh database..."
docker exec "$POSTGRES_CONTAINER" psql -U "$DB_USER" -c "CREATE DATABASE ${DB_NAME};" postgres

# Restore from backup
log_info "Importing backup data..."
gunzip -c "$POSTGRES_BACKUP" | docker exec -i "$POSTGRES_CONTAINER" psql -U "$DB_USER" "$DB_NAME"

if [[ $? -eq 0 ]]; then
    log_info "PostgreSQL restore completed successfully"
else
    log_error "PostgreSQL restore failed!"
    exit 1
fi

# Restore MinIO
if [[ -f "$MINIO_BACKUP" ]] || [[ -f "$MINIO_BACKUP.enc" ]]; then
    MINIO_RESTORE_FILE="$MINIO_BACKUP"
    if [[ -f "$MINIO_BACKUP.enc" ]]; then
        log_info "Decrypting MinIO backup..."
        openssl enc -aes-256-cbc -d -salt -pbkdf2 \
            -in "$MINIO_BACKUP.enc" \
            -out "$MINIO_BACKUP" \
            -pass pass:"${BACKUP_ENCRYPTION_KEY:-}"
        MINIO_RESTORE_FILE="$MINIO_BACKUP"
    fi

    log_info "Restoring MinIO data..."
    MINIO_CONTAINER=$(docker compose "${COMPOSE_FILES[@]}" -p "$PROJECT_NAME" ps -q minio)

    if [[ -z "$MINIO_CONTAINER" ]]; then
        log_warn "MinIO container not found, skipping MinIO restore"
    else
        # Stop MinIO before restoring
        docker compose "${COMPOSE_FILES[@]}" -p "$PROJECT_NAME" stop minio

        # Restore data volume
        docker run --rm \
            --volumes-from "$MINIO_CONTAINER" \
            -v "$BACKUP_DIR":/backup \
            alpine sh -c "rm -rf /data/* && tar xzf /backup/minio_${TIMESTAMP}.tar.gz"

        if [[ $? -eq 0 ]]; then
            log_info "MinIO restore completed successfully"
        else
            log_error "MinIO restore failed!"
            exit 1
        fi

        # Restart MinIO
        docker compose "${COMPOSE_FILES[@]}" -p "$PROJECT_NAME" start minio
    fi
else
    log_warn "MinIO backup not found: $MINIO_BACKUP"
fi

# Restart application
log_info "Restarting application services..."
docker compose "${COMPOSE_FILES[@]}" -p "$PROJECT_NAME" start ots-erp-back ots-erp-front

# Wait for application to be healthy
log_info "Waiting for application to become healthy..."
sleep 10

log_info "Restore completed successfully!"
log_info "Verify application at https://${DOMAIN:-your-domain.com}"

exit 0
