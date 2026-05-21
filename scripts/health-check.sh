#!/bin/bash

# OTS ERP Health Check Script
# This script checks the health status of all services

set -e

# Configuration
COMPOSE_FILE="${COMPOSE_FILE:-infrastructure/compose/compose.production.yaml}"
PROJECT_NAME="${PROJECT_NAME:-ots-erp}"
APP_URL="${APP_URL:-http://localhost:8080}"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

log_info() {
    echo -e "${GREEN}✓${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}⚠${NC} $1"
}

log_error() {
    echo -e "${RED}✗${NC} $1"
}

log_section() {
    echo -e "\n${BLUE}=== $1 ===${NC}"
}

# Function to check service health
check_service() {
    local service=$1
    local container=$(docker compose -f "$COMPOSE_FILE" -p "$PROJECT_NAME" ps -q "$service" 2>/dev/null)
    
    if [ -z "$container" ]; then
        log_error "$service: Container not found"
        return 1
    fi
    
    local status=$(docker inspect --format='{{.State.Status}}' "$container")
    local health=$(docker inspect --format='{{if .State.Health}}{{.State.Health.Status}}{{else}}no healthcheck{{end}}' "$container")
    
    if [ "$status" = "running" ]; then
        if [ "$health" = "healthy" ] || [ "$health" = "no healthcheck" ]; then
            log_info "$service: Running (${health})"
            return 0
        else
            log_warn "$service: Running but $health"
            return 1
        fi
    else
        log_error "$service: Not running (status: $status)"
        return 1
    fi
}

# Function to check HTTP endpoint
check_http() {
    local name=$1
    local url=$2
    local expected_code=${3:-200}
    
    local response=$(curl -s -o /dev/null -w "%{http_code}" "$url" 2>/dev/null || echo "000")
    
    if [ "$response" = "$expected_code" ]; then
        log_info "$name: HTTP $response"
        return 0
    else
        log_error "$name: HTTP $response (expected $expected_code)"
        return 1
    fi
}

# Main health check
log_section "OTS ERP Health Check - $(date)"

overall_status=0

# Check Docker services
log_section "Docker Services"

services=("postgres" "minio" "ots-erp-app" "spring-boot-admin" "prometheus" "grafana" "loki" "promtail")

for service in "${services[@]}"; do
    check_service "$service" || overall_status=1
done

# Check HTTP endpoints
log_section "HTTP Endpoints"

# Main application
check_http "Application Health" "${APP_URL}/actuator/health" 200 || overall_status=1

# Spring Boot Admin
check_http "Spring Boot Admin" "http://localhost:9090/actuator/health" 200 || overall_status=1

# Prometheus
check_http "Prometheus" "http://localhost:9090/-/healthy" 200 || overall_status=1

# Grafana
check_http "Grafana" "http://localhost:3000/api/health" 200 || overall_status=1

# Loki
check_http "Loki" "http://localhost:3100/ready" 200 || overall_status=1

# MinIO
check_http "MinIO" "http://localhost:9000/minio/health/live" 200 || overall_status=1

# Check database connectivity
log_section "Database Connectivity"

POSTGRES_CONTAINER=$(docker compose -f "$COMPOSE_FILE" -p "$PROJECT_NAME" ps -q postgres)
if [ -n "$POSTGRES_CONTAINER" ]; then
    DB_USER="${POSTGRES_USER:-otsadmin}"
    if docker exec "$POSTGRES_CONTAINER" pg_isready -U "$DB_USER" > /dev/null 2>&1; then
        log_info "PostgreSQL: Accepting connections"
    else
        log_error "PostgreSQL: Not accepting connections"
        overall_status=1
    fi
fi

# Check disk usage
log_section "System Resources"

# Docker volumes
volumes=$(docker volume ls --filter "name=${PROJECT_NAME}" --format "{{.Name}}")
for volume in $volumes; do
    size=$(docker system df -v | grep "$volume" | awk '{print $3}' || echo "unknown")
    log_info "Volume $volume: $size"
done

# Container stats
log_section "Container Resource Usage"
docker stats --no-stream --format "table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}" \
    $(docker compose -f "$COMPOSE_FILE" -p "$PROJECT_NAME" ps -q) 2>/dev/null || log_warn "Unable to retrieve container stats"

# Summary
log_section "Summary"

if [ $overall_status -eq 0 ]; then
    echo -e "${GREEN}All services are healthy!${NC}"
    exit 0
else
    echo -e "${RED}Some services are not healthy. Please check the logs.${NC}"
    echo ""
    echo "To view logs for a specific service:"
    echo "  docker compose -f $COMPOSE_FILE -p $PROJECT_NAME logs [service_name]"
    exit 1
fi
