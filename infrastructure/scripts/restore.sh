#!/bin/bash

# OTS ERP Restore Script
# This script restores PostgreSQL database and MinIO data from backup

set -e

# Configuration
BACKUP_DIR="${BACKUP_DIR:-/var/backups/ots-erp}"

# Docker compose project
COMPOSE_FILE="${COMPOSE_FILE:-infrastructure/compose/compose.production.yaml}"
PROJECT_NAME="${PROJECT_NAME:-ots-erp}"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# Display usage
usage() {
    echo "Usage: $0 <backup_timestamp>"
    echo ""
    echo "Example: $0 20250128_143000"
    echo ""
    echo "Available backups:"
    ls -1 "$BACKUP_DIR"/*.manifest 2>/dev/null | xargs -n 1 basename | sed 's/backup_/  /' | sed 's/.manifest//'
    exit 1
}

# Check if timestamp provided
if [ -z "$1" ]; then
    log_error "Backup timestamp not provided!"
    usage
fi

TIMESTAMP="$1"

# Verify backup files exist
POSTGRES_BACKUP="$BACKUP_DIR/postgres_${TIMESTAMP}.sql.gz"
MINIO_BACKUP="$BACKUP_DIR/minio_${TIMESTAMP}.tar.gz"
MANIFEST="$BACKUP_DIR/backup_${TIMESTAMP}.manifest"

if [ ! -f "$POSTGRES_BACKUP" ]; then
    log_error "PostgreSQL backup not found: $POSTGRES_BACKUP"
    exit 1
fi

if [ ! -f "$MANIFEST" ]; then
    log_warn "Backup manifest not found: $MANIFEST"
else
    log_info "Backup manifest:"
    cat "$MANIFEST"
    echo ""
fi

# Confirmation prompt
read -p "$(echo -e ${YELLOW}WARNING: This will overwrite the current database. Continue? [y/N]:${NC} )" -n 1 -r
echo
if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    log_info "Restore cancelled."
    exit 0
fi

log_info "Starting restore process at $(date)"

# Get database credentials
DB_NAME="${POSTGRES_DB:-ots_erp_db}"
DB_USER="${POSTGRES_USER:-otsadmin}"

# Stop application to prevent connections
log_info "Stopping OTS ERP application..."
docker compose -f "$COMPOSE_FILE" -p "$PROJECT_NAME" stop ots-erp-app 2>/dev/null || true

# Restore PostgreSQL
log_info "Restoring PostgreSQL database..."
POSTGRES_CONTAINER=$(docker compose -f "$COMPOSE_FILE" -p "$PROJECT_NAME" ps -q postgres)

if [ -z "$POSTGRES_CONTAINER" ]; then
    log_error "PostgreSQL container not found! Is the database service running?"
    exit 1
fi

# Drop and recreate database
docker exec "$POSTGRES_CONTAINER" psql -U "$DB_USER" -c "DROP DATABASE IF EXISTS ${DB_NAME};" postgres
docker exec "$POSTGRES_CONTAINER" psql -U "$DB_USER" -c "CREATE DATABASE ${DB_NAME};" postgres

# Restore from backup
gunzip -c "$POSTGRES_BACKUP" | docker exec -i "$POSTGRES_CONTAINER" psql -U "$DB_USER" "$DB_NAME"

if [ $? -eq 0 ]; then
    log_info "PostgreSQL restore completed successfully"
else
    log_error "PostgreSQL restore failed!"
    exit 1
fi

# Restore MinIO
if [ -f "$MINIO_BACKUP" ]; then
    log_info "Restoring MinIO data..."
    MINIO_CONTAINER=$(docker compose -f "$COMPOSE_FILE" -p "$PROJECT_NAME" ps -q minio)
    
    if [ -z "$MINIO_CONTAINER" ]; then
        log_warn "MinIO container not found, skipping MinIO restore"
    else
        # Stop MinIO before restoring
        docker compose -f "$COMPOSE_FILE" -p "$PROJECT_NAME" stop minio
        
        # Restore data volume
        docker run --rm \
            --volumes-from "$MINIO_CONTAINER" \
            -v "$BACKUP_DIR":/backup \
            alpine sh -c "rm -rf /data/* && tar xzf /backup/minio_${TIMESTAMP}.tar.gz"
        
        if [ $? -eq 0 ]; then
            log_info "MinIO restore completed successfully"
        else
            log_error "MinIO restore failed!"
            exit 1
        fi
        
        # Restart MinIO
        docker compose -f "$COMPOSE_FILE" -p "$PROJECT_NAME" start minio
    fi
else
    log_warn "MinIO backup not found: $MINIO_BACKUP"
fi

# Restart application
log_info "Restarting OTS ERP application..."
docker compose -f "$COMPOSE_FILE" -p "$PROJECT_NAME" start ots-erp-app

# Wait for application to be healthy
log_info "Waiting for application to become healthy..."
sleep 10

log_info "Restore completed successfully!"
log_info "Please verify application functionality at your configured domain."

exit 0
