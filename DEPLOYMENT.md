# OTS ERP Deployment Guide

Comprehensive guide for deploying OTS ERP to production environments.

## Prerequisites

### System Requirements

**Minimum:**
- 2 CPU cores
- 4 GB RAM
- 20 GB disk space
- Ubuntu 20.04 LTS or later / RHEL 8+ / Debian 11+

**Recommended:**
- 4 CPU cores
- 8 GB RAM
- 50 GB SSD storage
- Ubuntu 22.04 LTS

### Software Requirements

- Docker 24.0+
- Docker Compose 2.20+
- Git
- OpenSSL
- curl
- htpasswd (apache2-utils)

### Network Requirements

- Public IP address or domain name
- Ports 80 and 443 accessible from internet
- DNS A records configured for:
  - `your-domain.com` → Application
  - `admin.your-domain.com` → Spring Boot Admin
  - `grafana.your-domain.com` → Grafana
  - `prometheus.your-domain.com` → Prometheus
  - `minio.your-domain.com` → MinIO API
  - `minio-console.your-domain.com` → MinIO Console
  - `traefik.your-domain.com` → Traefik Dashboard

## Pre-Deployment

### 1. Server Setup

```bash
# Update system
sudo apt update && sudo apt upgrade -y

# Install dependencies
sudo apt install -y curl git apache2-utils

# Install Docker
curl -fsSL https://get.docker.com -o get-docker.sh
sudo sh get-docker.sh

# Add user to docker group
sudo usermod -aG docker $USER
newgrp docker

# Install Docker Compose
sudo apt install -y docker-compose-plugin

# Verify installation
docker --version
docker compose version
```

### 2. Clone Repository

```bash
cd /opt
sudo git clone https://github.com/your-org/ots-erp.git
sudo chown -R $USER:$USER ots-erp
cd ots-erp
```

### 3. Configure Firewall

```bash
# Using UFW (Ubuntu)
sudo ufw allow 22/tcp    # SSH
sudo ufw allow 80/tcp    # HTTP
sudo ufw allow 443/tcp   # HTTPS
sudo ufw enable

# Using firewalld (RHEL/CentOS)
sudo firewall-cmd --permanent --add-service=ssh
sudo firewall-cmd --permanent --add-service=http
sudo firewall-cmd --permanent --add-service=https
sudo firewall-cmd --reload
```

## Configuration

### 1. Environment Setup

```bash
# Copy environment template
cp infrastructure/.env.example infrastructure/.env

# Edit configuration
nano infrastructure/.env
```

### 2. Required Configuration

Update the following in `.env`:

```bash
# Domain Configuration
DOMAIN=your-domain.com
ACME_EMAIL=admin@your-domain.com

# Database Configuration
POSTGRES_DB=ots_erp_db
POSTGRES_USER=otsadmin
POSTGRES_PASSWORD=$(openssl rand -base64 32)

# MinIO Configuration
MINIO_ROOT_USER=minioadmin
MINIO_ROOT_PASSWORD=$(openssl rand -base64 32)
MINIO_BUCKET_NAME=ots-erp

# Application Credentials
ADMIN_USER=admin
ADMIN_PASSWORD=$(openssl rand -base64 32)

# Grafana Configuration
GRAFANA_USER=admin
GRAFANA_PASSWORD=$(openssl rand -base64 32)

# Traefik Dashboard
TRAEFIK_DASHBOARD_AUTH=$(htpasswd -nb admin "$(openssl rand -base64 16)")
```

### 3. Generate Secure Passwords

```bash
# Generate and save all credentials
cat > /opt/ots-erp/credentials.txt <<EOF
PostgreSQL Password: $(openssl rand -base64 32)
MinIO Password: $(openssl rand -base64 32)
Admin Password: $(openssl rand -base64 32)
Grafana Password: $(openssl rand -base64 32)
Traefik Auth: $(htpasswd -nb admin "$(openssl rand -base64 16)")
EOF

chmod 600 /opt/ots-erp/credentials.txt

# Update .env with these values
```

### 4. Build Application

```bash
# Build backend JAR
cd back-end
./gradlew clean bootJar
cd ..

# Build Docker image
docker build -t ots-erp:latest -f back-end/Dockerfile back-end/

# Build frontend (if serving separately)
cd front-end
npm install
npm run build
cd ..
```

## Deployment

### 1. Initial Deployment

```bash
cd /opt/ots-erp/infrastructure

# Start all services
docker compose -f compose/compose.production.yaml up -d

# Monitor startup
docker compose -f compose/compose.production.yaml logs -f
```

### 2. Verify Deployment

```bash
# Run health check
../scripts/health-check.sh

# Check individual services
docker compose -f compose/compose.production.yaml ps

# Test application endpoint
curl -k https://your-domain.com/actuator/health
```

### 3. Access Services

- **Application**: https://your-domain.com
- **Spring Boot Admin**: https://admin.your-domain.com
- **Grafana**: https://grafana.your-domain.com
- **Prometheus**: https://prometheus.your-domain.com
- **MinIO Console**: https://minio-console.your-domain.com
- **Traefik Dashboard**: https://traefik.your-domain.com

## Post-Deployment

### 1. Configure MinIO

```bash
# Access MinIO console at https://minio-console.your-domain.com
# Login with MINIO_ROOT_USER and MINIO_ROOT_PASSWORD

# Verify bucket creation
# The application should auto-create the 'ots-erp' bucket
```

### 2. Setup Grafana Dashboards

```bash
# Login to Grafana at https://grafana.your-domain.com
# Default credentials: admin / (from GRAFANA_PASSWORD)

# Import dashboards:
# - Dashboard ID 4701 (JVM Micrometer)
# - Dashboard ID 11159 (Spring Boot Statistics)
# - Dashboard ID 12633 (Spring Boot APM)
```

### 3. Configure Monitoring Alerts

Set up alerts in Grafana for:
- High CPU usage (>80%)
- High memory usage (>90%)
- Database connection pool exhaustion
- Application errors (>10/min)
- Disk space low (<10%)

### 4. Setup Automated Backups

```bash
# Create backup directory
sudo mkdir -p /var/backups/ots-erp
sudo chown $USER:$USER /var/backups/ots-erp

# Add cron job for daily backups at 2 AM
crontab -e

# Add this line:
0 2 * * * cd /opt/ots-erp && BACKUP_DIR=/var/backups/ots-erp ./infrastructure/scripts/backup.sh >> /var/log/ots-erp-backup.log 2>&1
```

### 5. Test Backup and Restore

```bash
# Create initial backup
./infrastructure/scripts/backup.sh

# Verify backup files
ls -lh /var/backups/ots-erp/

# Test restore (on test environment only!)
./infrastructure/scripts/restore.sh <timestamp>
```

## Maintenance

### Regular Updates

```bash
cd /opt/ots-erp

# Pull latest code
git pull origin main

# Rebuild application
cd back-end
./gradlew clean bootJar
cd ..
docker build -t ots-erp:latest -f back-end/Dockerfile back-end/

# Pull latest infrastructure images
cd infrastructure
docker compose -f compose/compose.production.yaml pull

# Recreate containers (zero-downtime with proper health checks)
docker compose -f compose/compose.production.yaml up -d

# Verify deployment
../scripts/health-check.sh
```

### Database Migrations

```bash
# Flyway migrations run automatically on application startup
# Check migration status in logs:
docker compose -f compose/compose.production.yaml logs ots-erp-app | grep Flyway
```

### Monitoring Logs

```bash
# Application logs
docker compose -f compose/compose.production.yaml logs -f ots-erp-app

# All services
docker compose -f compose/compose.production.yaml logs -f

# Specific timeframe
docker compose -f compose/compose.production.yaml logs --since 1h ots-erp-app

# Or view in Grafana using Loki datasource
```

### Certificate Renewal

Traefik automatically renews Let's Encrypt certificates. Verify renewal:

```bash
# Check certificate expiration
docker compose -f compose/compose.production.yaml logs traefik | grep certificate

# Force renewal (if needed)
docker compose -f compose/compose.production.yaml restart traefik
```

## Scaling

### Horizontal Scaling (Multiple Application Instances)

```yaml
# In compose.production.yaml
services:
  ots-erp-app:
    deploy:
      replicas: 3  # Run 3 instances
      # ... other config
```

Traefik will automatically load balance between instances.

### Database Replication

For high availability, set up PostgreSQL replication:

```yaml
# Add replica service
services:
  postgres-replica:
    image: postgres:17
    environment:
      - POSTGRES_MASTER_SERVICE_HOST=postgres
      # ... replication config
```

## Troubleshooting

### Service Won't Start

```bash
# Check logs
docker compose -f compose/compose.production.yaml logs [service]

# Check container status
docker compose -f compose/compose.production.yaml ps

# Restart service
docker compose -f compose/compose.production.yaml restart [service]
```

### Application Not Accessible

```bash
# Check Traefik routing
docker compose -f compose/compose.production.yaml logs traefik

# Verify DNS resolution
nslookup your-domain.com

# Check SSL certificate
curl -vI https://your-domain.com

# Test internal connectivity
docker exec $(docker compose ps -q ots-erp-app) curl -f http://localhost:8080/actuator/health
```

### Database Connection Issues

```bash
# Check PostgreSQL logs
docker compose -f compose/compose.production.yaml logs postgres

# Verify database is ready
docker exec $(docker compose ps -q postgres) pg_isready -U otsadmin

# Check connection from app container
docker exec $(docker compose ps -q ots-erp-app) nc -zv postgres 5432
```

### Out of Memory

```bash
# Check memory usage
docker stats

# Increase Java heap size
# In compose.production.yaml, add to ots-erp-app environment:
JAVA_OPTS=-Xmx2g -Xms1g
```

### Disk Space Issues

```bash
# Check disk usage
df -h
docker system df

# Clean up
docker system prune -a --volumes

# Keep only recent backups
find /var/backups/ots-erp -mtime +30 -delete
```

## Rollback

### Application Rollback

```bash
# List images
docker images | grep ots-erp

# Tag previous version
docker tag ots-erp:latest ots-erp:backup
docker tag ots-erp:previous ots-erp:latest

# Restart with previous version
cd infrastructure
docker compose -f compose/compose.production.yaml up -d ots-erp-app

# Verify
../scripts/health-check.sh
```

### Database Rollback

```bash
# Restore from backup
./infrastructure/scripts/restore.sh <previous_timestamp>

# Verify data integrity
docker exec $(docker compose ps -q postgres) psql -U otsadmin -d ots_erp_db -c "SELECT COUNT(*) FROM clients;"
```

## Security Best Practices

### 1. Regular Security Updates

```bash
# Update system packages
sudo apt update && sudo apt upgrade -y

# Update Docker images weekly
docker compose -f compose/compose.production.yaml pull
docker compose -f compose/compose.production.yaml up -d
```

### 2. Access Control

```bash
# Limit SSH access
sudo nano /etc/ssh/sshd_config
# Set: PermitRootLogin no
# Set: PasswordAuthentication no

# Use SSH keys only
ssh-copy-id user@server

# Restart SSH
sudo systemctl restart sshd
```

### 3. Audit Logs

```bash
# Enable audit logging in PostgreSQL
# Add to postgresql.conf:
log_connections = on
log_disconnections = on
log_line_prefix = '%t [%p]: user=%u,db=%d,app=%a,client=%h '
```

### 4. Backup Encryption

```bash
# Encrypt backups before storing
gpg --symmetric --cipher-algo AES256 backup.tar.gz
```

## Disaster Recovery

### Complete System Failure

1. **Provision new server** following Prerequisites
2. **Install Docker and Docker Compose**
3. **Clone repository** and configure `.env`
4. **Restore from backup**:
```bash
./infrastructure/scripts/restore.sh <latest_timestamp>
```
5. **Start all services**:
```bash
docker compose -f compose/compose.production.yaml up -d
```
6. **Update DNS** if IP changed
7. **Verify all services** are healthy

### Data Corruption

1. **Stop application**:
```bash
docker compose -f compose/compose.production.yaml stop ots-erp-app
```
2. **Analyze issue** in database
3. **Restore from most recent good backup**
4. **Replay transaction logs** if available
5. **Restart application**
6. **Verify data integrity**

## Monitoring and Alerting

### Key Metrics to Monitor

- **Application**: Response time, error rate, throughput
- **Database**: Connection pool, query performance, replication lag
- **Storage**: Disk usage, I/O operations
- **Network**: Request rate, bandwidth usage
- **System**: CPU, memory, disk I/O

### Setting Up Alerts

Configure Grafana alerts for:
- Application down (health check fails)
- High error rate (>5% of requests)
- Database connection failures
- Disk space below 20%
- Memory usage above 85%
- Certificate expiration within 7 days

## Support and Documentation

- **Application Logs**: `/app/logs` in container, viewable in Grafana
- **Infrastructure Logs**: `docker compose logs`
- **Health Checks**: `./scripts/health-check.sh`
- **Project README**: [../README.md](../README.md)
- **Infrastructure README**: [README.md](./README.md)

## Appendix

### A. Environment Variable Reference

See `.env.example` for complete list with descriptions.

### B. Port Reference

| Port | Service | Purpose |
|------|---------|---------|
| 80 | Traefik | HTTP (redirects to HTTPS) |
| 443 | Traefik | HTTPS |
| 5432 | PostgreSQL | Database |
| 8080 | OTS ERP | Application |
| 9000 | MinIO | Object storage API |
| 9001 | MinIO | Web console |
| 9090 | Spring Boot Admin | Application monitoring |
| 9090 | Prometheus | Metrics |
| 3000 | Grafana | Dashboards |
| 3100 | Loki | Log aggregation |

### C. Useful Commands

```bash
# View all containers
docker compose -f compose/compose.production.yaml ps

# Restart all services
docker compose -f compose/compose.production.yaml restart

# Update single service
docker compose -f compose/compose.production.yaml up -d ots-erp-app

# View resource usage
docker stats

# Clean up everything (DANGEROUS!)
docker compose -f compose/compose.production.yaml down -v

# Export logs
docker compose -f compose/compose.production.yaml logs > logs.txt
```

### D. Performance Tuning

**PostgreSQL:**
```sql
-- Add indexes for frequently queried columns
CREATE INDEX idx_clients_email ON clients(email);
CREATE INDEX idx_clients_created_at ON clients(created_at);
```

**Application:**
```yaml
# Increase connection pool
spring.datasource.hikari.maximum-pool-size: 30
spring.datasource.hikari.minimum-idle: 10
```

**MinIO:**
```bash
# Enable server-side caching
docker compose up -d minio --force-recreate
```

---

**Last Updated**: November 2025  
**Version**: 1.0  
**Maintained by**: OTS Development Team
