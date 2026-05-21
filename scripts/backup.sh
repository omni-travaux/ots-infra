#!/bin/bash
# Enhanced OTS ERP Backup Script with Encryption
set -euo pipefail

# Configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFRA_DIR="$(dirname "$SCRIPT_DIR")"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/ots-erp}"
TIMESTAMP=$(date +"%Y%m%d_%H%M%S")
RETENTION_DAYS="${RETENTION_DAYS:-30}"
ENCRYPTION_KEY="${BACKUP_ENCRYPTION_KEY:-}"  # Set in environment
PROJECT_NAME="${PROJECT_NAME:-compose}"
COMPOSE_DIR="$INFRA_DIR/compose"
ENV_FILE="${ENV_FILE:-$COMPOSE_DIR/.env}"
COMPOSE_FILES=(
    "$COMPOSE_DIR/compose.base.yaml"
    "$COMPOSE_DIR/compose.infra.yaml"
    "$COMPOSE_DIR/compose.platform.yaml"
    "$COMPOSE_DIR/compose.apps.yaml"
)

# Source .env for DB credentials
if [[ -f "$ENV_FILE" ]]; then
    set +u
    source "$ENV_FILE"
    set -u
fi

# Remote backup configuration (optional)
REMOTE_BACKUP="${REMOTE_BACKUP:-false}"
S3_BUCKET="${S3_BUCKET:-}"
S3_ENDPOINT="${S3_ENDPOINT:-}"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# Create backup directory
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"  # Restrict access

log_info "Starting encrypted backup process at $(date)"

# Backup PostgreSQL
log_info "Backing up PostgreSQL database..."
POSTGRES_CONTAINER=$(docker compose "${COMPOSE_FILES[@]}" -p "$PROJECT_NAME" ps -q postgres)
if [ -z "$POSTGRES_CONTAINER" ]; then
    log_error "PostgreSQL container not found!"
    exit 1
fi

DB_NAME="${POSTGRES_DB:-ots_erp_db}"
DB_USER="${POSTGRES_USER:-ots}"

# Create compressed backup
docker exec "$POSTGRES_CONTAINER" pg_dump -U "$DB_USER" "$DB_NAME" | gzip > "$BACKUP_DIR/postgres_${TIMESTAMP}.sql.gz"

# Encrypt if key provided
if [ -n "$ENCRYPTION_KEY" ]; then
    log_info "Encrypting PostgreSQL backup..."
    openssl enc -aes-256-cbc -salt -pbkdf2 \
        -in "$BACKUP_DIR/postgres_${TIMESTAMP}.sql.gz" \
        -out "$BACKUP_DIR/postgres_${TIMESTAMP}.sql.gz.enc" \
        -pass pass:"$ENCRYPTION_KEY"
    rm "$BACKUP_DIR/postgres_${TIMESTAMP}.sql.gz"
    log_info "PostgreSQL backup encrypted: postgres_${TIMESTAMP}.sql.gz.enc"
else
    log_warn "No encryption key provided. Backup is unencrypted!"
fi

# Backup MinIO data
log_info "Backing up MinIO data..."
MINIO_CONTAINER=$(docker compose "${COMPOSE_FILES[@]}" -p "$PROJECT_NAME" ps -q minio)
if [ -n "$MINIO_CONTAINER" ]; then
    docker run --rm \
        --volumes-from "$MINIO_CONTAINER" \
        -v "$BACKUP_DIR":/backup \
        alpine tar czf "/backup/minio_${TIMESTAMP}.tar.gz" /data

    # Encrypt MinIO backup
    if [ -n "$ENCRYPTION_KEY" ]; then
        openssl enc -aes-256-cbc -salt -pbkdf2 \
            -in "$BACKUP_DIR/minio_${TIMESTAMP}.tar.gz" \
            -out "$BACKUP_DIR/minio_${TIMESTAMP}.tar.gz.enc" \
            -pass pass:"$ENCRYPTION_KEY"
        rm "$BACKUP_DIR/minio_${TIMESTAMP}.tar.gz"
    fi
fi

# Backup Traefik certificates
log_info "Backing up Traefik certificates..."
docker run --rm \
    -v traefik-certificates:/certs:ro \
    -v "$BACKUP_DIR":/backup \
    alpine tar czf "/backup/traefik-certs_${TIMESTAMP}.tar.gz" /certs

# Create manifest
cat > "$BACKUP_DIR/backup_${TIMESTAMP}.manifest" <<EOF
Backup Date: $(date)
Database: $DB_NAME
Encrypted: $([ -n "$ENCRYPTION_KEY" ] && echo "Yes" || echo "No")
EOF

# Clean old backups
log_info "Removing backups older than $RETENTION_DAYS days..."
find "$BACKUP_DIR" -type f -mtime +$RETENTION_DAYS -delete

# Calculate backup size
BACKUP_SIZE=$(du -sh "$BACKUP_DIR" | cut -f1)
BACKUP_COUNT=$(ls -1 "$BACKUP_DIR"/*.manifest 2>/dev/null | wc -l)

log_info "Backup completed successfully!"
log_info "Total backups: $BACKUP_COUNT"
log_info "Backup directory size: $BACKUP_SIZE"

exit 0
