# Keycloak Configuration for OTS ERP

## Overview

This directory contains Keycloak realm configuration files for the OTS ERP application.

### User-delete webhook SPI (no custom Keycloak image)

Compose bind-mounts the pre-built JAR into the official Keycloak image:

`../../keycloak-event-listener/build/libs/ots-keycloak-webhook-listener.jar` → `/opt/keycloak/providers/ots-keycloak-webhook-listener.jar`

Build once from the repo (paths are relative to `infrastructure/compose/`):

```bash
cd back-end && ./gradlew :keycloak-event-listener:jar
```

Set **`KEYCLOAK_WEBHOOK_SECRET`** in `.env` to the same value as the Spring app (`KEYCLOAK_WEBHOOK_SECRET` / `keycloak.webhook.secret`). Compose wires Keycloak `KC_SPI_EVENTS_LISTENER_OTS_WEBHOOK_*` for you.

## Files

- **realm-export.json**: Development configuration with test users (for local development)
- **realm-production.json**: Production configuration (without users, clean config only)

## Production Setup

### Prerequisites

1. Keycloak runs behind Traefik reverse proxy at `auth.${DOMAIN}`
2. PostgreSQL database `keycloak` is automatically created by the init script
3. SSL/TLS is terminated at Traefik level

### Environment Variables

Add these to your `.env` file:

```bash
# Keycloak Admin Credentials
KEYCLOAK_ADMIN=admin
KEYCLOAK_ADMIN_PASSWORD=your-very-secure-password

# SMTP for email verification (optional but recommended)
SMTP_HOST=smtp.your-provider.com
SMTP_PORT=587
SMTP_USER=your-smtp-user
SMTP_PASSWORD=your-smtp-password
SMTP_FROM=noreply@your-domain.com
SMTP_FROM_NAME=OTS ERP

# Must match Spring `keycloak.webhook.secret` and Keycloak listener SPI
KEYCLOAK_WEBHOOK_SECRET=your-long-random-secret
```

### First Run

1. Start the services:
   ```bash
   docker compose -f compose.production.yaml up -d
   ```

2. Wait for Keycloak to be healthy (may take 1-2 minutes on first run):
   ```bash
   docker compose -f compose.production.yaml logs -f keycloak
   ```

3. Access Keycloak admin console:
   - URL: `https://auth.your-domain.com`
   - Login with `KEYCLOAK_ADMIN` / `KEYCLOAK_ADMIN_PASSWORD`

### Creating Users

Production users must be created manually:

1. Go to Keycloak Admin Console → `ots-erp` realm → Users
2. Click "Add user"
3. Fill in:
   - Username (required)
   - Email (required)
   - First Name / Last Name
   - Email Verified: ON
4. Save, then go to Credentials tab
5. Set password (temporary or permanent)
6. Go to Role Mapping → Client Roles → ots-frontend
7. Assign appropriate role(s): `admin`, `manager`, `accountant`, `sales`, or `viewer`

### Roles

| Role | Description |
|------|-------------|
| `admin` | Full access to all ERP features |
| `manager` | View and edit most features, limited settings |
| `accountant` | Access to invoices, finance, and reports |
| `sales` | Access to quotes, clients, and projects |
| `viewer` | Read-only access |

### Security Recommendations

1. **Strong Passwords**: Enforce minimum 12 characters with complexity
2. **MFA**: Enable 2FA for all users (especially admins)
3. **Session Limits**: Default session timeout is 30 minutes
4. **Brute Force Protection**: Already enabled with 5 attempts lockout
5. **Regular Updates**: Keep Keycloak image updated

### Proxy Configuration

Keycloak is configured for running behind Traefik:

- `KC_PROXY_HEADERS=xforwarded` - Trust X-Forwarded-* headers
- `KC_HOSTNAME=auth.${DOMAIN}` - Public hostname
- `KC_HOSTNAME_STRICT=true` - Enforce hostname matching
- `KC_HTTP_ENABLED=true` - HTTP enabled (TLS at proxy)

### Health Checks

- Health endpoint: `http://localhost:9000/health/ready`
- Metrics endpoint: `http://localhost:9000/metrics` (Prometheus format)

### Backup

Keycloak data is stored in PostgreSQL. Include the `keycloak` database in your backup strategy:

```bash
pg_dump -U $POSTGRES_USER -h localhost keycloak > keycloak_backup.sql
```

### Troubleshooting

**Keycloak won't start:**
```bash
docker compose -f compose.production.yaml logs keycloak
```

**Database connection issues:**
```bash
# Check if keycloak database exists
docker exec -it postgres psql -U $POSTGRES_USER -c "\\l"
```

**Reset admin password:**
```bash
docker exec -it keycloak /opt/keycloak/bin/kcadm.sh \
  set-password --server http://localhost:8080 \
  --realm master --user admin --password new-password
```

## Development Setup

For local development, use `realm-export.json` which includes test users:

| Username | Password | Role |
|----------|----------|------|
| admin | admin123 | admin |
| manager | manager123 | manager |
| accountant | accountant123 | accountant |
| sales | sales123 | sales |
| viewer | viewer123 | viewer |

⚠️ **Never use test credentials in production!**
