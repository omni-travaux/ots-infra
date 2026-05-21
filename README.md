# OTS ERP Infrastructure

Infrastructure configuration and deployment for OTS ERP system using Docker Compose.

## Overview

This directory contains all infrastructure-related configurations for deploying and managing the OTS ERP system in both development and production environments.

## Services

### Core Services
- **PostgreSQL 17**: Primary database with persistent storage
- **MinIO**: S3-compatible object storage for files and media
- **OTS ERP Application**: Main Spring Boot application

### Monitoring Stack
- **Spring Boot Admin**: Application monitoring dashboard
- **Prometheus**: Metrics collection and storage
- **Grafana**: Metrics visualization and dashboards
- **Loki**: Log aggregation system
- **Promtail**: Log shipping agent

### Production Infrastructure
- **Traefik**: Reverse proxy with automatic HTTPS (Let's Encrypt)

## Directory Structure

```
infrastructure/
├── compose/
│   ├── compose.yaml              # Development environment
│   └── compose.production.yaml   # Production environment with Traefik
├── monitoring/
│   ├── prometheus.yml            # Prometheus configuration
│   ├── loki-config.yaml          # Loki configuration
│   ├── promtail-config.yaml      # Promtail configuration
│   ├── traefik.yml               # Traefik configuration
│   └── grafana/
│       └── provisioning/         # Grafana datasources and dashboards
├── scripts/
│   ├── backup.sh                 # Automated backup script
│   ├── restore.sh                # Restore from backup
│   └── health-check.sh           # Health check for all services
├── .env.example                  # Environment variables template
├── README.md                     # This file
└── DEPLOYMENT.md                 # Deployment guide
```

## Quick Start

### Development Environment

```bash
# Start all services
docker compose -f infrastructure/compose/compose.local.yaml up -d

# Start specific services
docker compose -f infrastructure/compose/compose.local.yaml up -d postgres minio

# View logs
docker compose -f infrastructure/compose/compose.local.yaml logs -f

# Stop all services
docker compose -f infrastructure/compose/compose.local.yaml down
```

**Access Points:**
- PostgreSQL: `localhost:5432`
- MinIO API: `http://localhost:9000`
- MinIO Console: `http://localhost:9001`
- Spring Boot Admin: `http://localhost:9090`
- Prometheus: `http://localhost:9091`
- Grafana: `http://localhost:3000` (admin/admin)

### Production Environment

1. **Configure Environment:**
```bash
cp infrastructure/.env.example infrastructure/.env
# Edit .env with your production values
```

2. **Generate Traefik Auth:**
```bash
htpasswd -nb admin your_password
# Add output to TRAEFIK_DASHBOARD_AUTH in .env
```

3. **Deploy:**
```bash
cd infrastructure
docker compose -f compose/compose.production.yaml up -d
```

**Access Points:**
- Main Application: `https://your-domain.com`
- Spring Boot Admin: `https://admin.your-domain.com`
- Grafana: `https://grafana.your-domain.com`
- Prometheus: `https://prometheus.your-domain.com`
- MinIO API: `https://minio.your-domain.com`
- MinIO Console: `https://minio-console.your-domain.com`
- Traefik Dashboard: `https://traefik.your-domain.com`

## Management Scripts

### Health Check
```bash
./infrastructure/scripts/health-check.sh
```
Checks the health status of all services including:
- Container status and health checks
- HTTP endpoint availability
- Database connectivity
- Resource usage statistics

### Backup
```bash
# Using defaults
./infrastructure/scripts/backup.sh

# Custom backup directory and retention
BACKUP_DIR=/custom/path RETENTION_DAYS=60 ./infrastructure/scripts/backup.sh
```
Creates timestamped backups of:
- PostgreSQL database (compressed SQL dump)
- MinIO data volume (tar.gz archive)
- Backup manifest with metadata

### Restore
```bash
# List available backups
./infrastructure/scripts/restore.sh

# Restore from specific backup
./infrastructure/scripts/restore.sh 20250128_143000
```
Restores database and file storage from backup timestamp.

**⚠️ Warning:** Restore will overwrite current data. Always backup before restoring!

## Configuration

### Environment Variables

Key environment variables for production (see `.env.example` for complete list):

| Variable | Description | Default |
|----------|-------------|---------|
| `DOMAIN` | Your domain name | `localhost` |
| `ACME_EMAIL` | Email for Let's Encrypt | - |
| `POSTGRES_DB` | Database name | `ots_erp_db` |
| `POSTGRES_USER` | Database user | `otsadmin` |
| `POSTGRES_PASSWORD` | Database password | `changeme` |
| `MINIO_ROOT_USER` | MinIO admin user | `minioadmin` |
| `MINIO_ROOT_PASSWORD` | MinIO admin password | `minioadmin` |
| `MINIO_BUCKET_NAME` | Default bucket name | `ots-erp` |
| `GRAFANA_USER` | Grafana admin user | `admin` |
| `GRAFANA_PASSWORD` | Grafana admin password | `changeme` |
| `BACKUP_DIR` | Backup directory path | `/var/backups/ots-erp` |
| `RETENTION_DAYS` | Backup retention period | `30` |

### Network Configuration

All services communicate through the `ots-network` bridge network, allowing service discovery by name.

### Volume Management

Persistent data is stored in named volumes:
- `postgres-data`: Database files
- `minio-data`: Object storage files
- `prometheus-data`: Metrics data
- `grafana-data`: Grafana configuration and dashboards
- `loki-data`: Log data
- `traefik-certificates`: Let's Encrypt certificates

## Monitoring

### Accessing Dashboards

**Development:**
- Grafana: `http://localhost:3000`
- Prometheus: `http://localhost:9091`
- Spring Boot Admin: `http://localhost:9090`

**Production:**
- All dashboards available via subdomains with HTTPS

### Metrics Available

- JVM metrics (heap, threads, GC)
- HTTP request metrics (count, duration, status)
- Database connection pool metrics
- Custom application metrics
- System metrics (CPU, memory, disk)

### Log Aggregation

Logs are collected by Promtail and sent to Loki:
- Application logs from `/app/logs`
- Docker container logs
- Searchable and filterable in Grafana

## Security

### Production Checklist

- [ ] Change all default passwords in `.env`
- [ ] Generate strong Traefik dashboard credentials
- [ ] Configure firewall rules (only expose ports 80, 443)
- [ ] Set up automated backups
- [ ] Configure log retention policies
- [ ] Enable MinIO encryption at rest
- [ ] Review and update Traefik security headers
- [ ] Set up monitoring alerts in Grafana
- [ ] Configure database connection limits
- [ ] Enable PostgreSQL SSL connections

### Network Security

Production setup uses Traefik with:
- Automatic HTTPS with Let's Encrypt
- HTTP to HTTPS redirection
- Security headers (HSTS, CSP, etc.)
- Rate limiting capabilities

## Troubleshooting

### Common Issues

**Services not starting:**
```bash
# Check container logs
docker compose -f compose/compose.production.yaml logs [service_name]

# Check service health
./scripts/health-check.sh
```

**Database connection issues:**
```bash
# Verify PostgreSQL is accepting connections
docker exec $(docker compose ps -q postgres) pg_isready -U otsadmin

# Check database logs
docker compose logs postgres
```

**MinIO connection issues:**
```bash
# Check MinIO logs
docker compose logs minio

# Verify bucket exists
docker exec $(docker compose ps -q minio) mc ls local/
```

**Disk space issues:**
```bash
# Check volume sizes
docker system df -v

# Clean up old data
docker system prune -a --volumes
```

### Performance Tuning

**PostgreSQL:**
- Adjust `hikari` connection pool settings in `application-production.yml`
- Monitor query performance via Spring Boot Admin
- Consider indexing frequently queried columns

**MinIO:**
- Use lifecycle policies for old objects
- Configure erasure coding for large deployments
- Enable browser compression

**Grafana/Prometheus:**
- Adjust retention period based on disk space
- Use recording rules for expensive queries
- Configure alerting thresholds

## Maintenance

### Regular Tasks

**Daily:**
- Monitor service health (`health-check.sh`)
- Check error logs in Grafana
- Review backup status

**Weekly:**
- Review disk usage
- Check for security updates
- Verify backup restoration (test restore)

**Monthly:**
- Update container images
- Review and rotate logs
- Audit access logs
- Update SSL certificates (automatic with Let's Encrypt)

### Updating Services

```bash
# Pull latest images
docker compose -f compose/compose.production.yaml pull

# Recreate containers with new images
docker compose -f compose/compose.production.yaml up -d

# Remove old images
docker image prune -a
```

## Scaling

### Horizontal Scaling

For high-availability deployments:

1. **Database:** Set up PostgreSQL replication (primary-replica)
2. **Application:** Deploy multiple OTS ERP instances behind Traefik
3. **MinIO:** Configure MinIO in distributed mode
4. **Monitoring:** Use Prometheus federation for multi-region

### Vertical Scaling

Adjust resource limits in compose files:
```yaml
services:
  ots-erp-app:
    deploy:
      resources:
        limits:
          cpus: '2'
          memory: 2G
        reservations:
          cpus: '1'
          memory: 1G
```

## Support

For detailed deployment instructions, see [DEPLOYMENT.md](./DEPLOYMENT.md)

For application-specific documentation, see [../README.md](../README.md)

## License

This project is licensed under the MIT License - see [../LICENSE](../LICENSE) for details.
