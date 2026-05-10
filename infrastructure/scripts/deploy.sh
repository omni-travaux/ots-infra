#!/bin/bash

################################################################################
# OTS ERP Production Deployment Script
# 
# Supports both manual deployment and GitHub Actions CI/CD
# Can run as root or with docker permissions
################################################################################

set -euo pipefail

# Colors for output (disabled in CI)
if [[ "${CI:-false}" == "true" ]] || [[ ! -t 1 ]]; then
    RED=''
    GREEN=''
    YELLOW=''
    BLUE=''
    NC=''
else
    RED='\033[0;31m'
    GREEN='\033[0;32m'
    YELLOW='\033[1;33m'
    BLUE='\033[0;34m'
    NC='\033[0m'
fi

# Configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$(dirname "$SCRIPT_DIR")")"
INFRASTRUCTURE_DIR="$PROJECT_ROOT/infrastructure"
COMPOSE_DIR="$INFRASTRUCTURE_DIR/compose"
BACKEND_DIR="$PROJECT_ROOT/back-end"
FRONTEND_DIR="$PROJECT_ROOT/front-end"
ENV_FILE="${ENV_FILE:-$INFRASTRUCTURE_DIR/compose/.env}"
COMPOSE_FILE="$COMPOSE_DIR/compose.production.yaml"

# CI mode detection
CI_MODE="${CI:-false}"
SKIP_PROMPTS="${SKIP_PROMPTS:-$CI_MODE}"

# Match .github/workflows/deploy.yml: selective rebuilds (set by detect_changes / manual overrides)
FORCE_ALL="${FORCE_ALL:-false}"
CHANGED_BACKEND="${CHANGED_BACKEND:-}"
CHANGED_FRONTEND="${CHANGED_FRONTEND:-}"
CHANGED_LISTENER="${CHANGED_LISTENER:-}"
CHANGED_INFRA="${CHANGED_INFRA:-}"

# Logging functions
log_info() {
    echo -e "${BLUE}[INFO]${NC} $*"
}

log_success() {
    echo -e "${GREEN}[OK]${NC} $*"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $*" >&2
}

log_warning() {
    echo -e "${YELLOW}[WARN]${NC} $*"
}

error_exit() {
    log_error "$1"
    exit 1
}

print_header() {
    echo ""
    echo -e "${BLUE}═══════════════════════════════════════════════════════════${NC}"
    echo -e "${BLUE} $1${NC}"
    echo -e "${BLUE}═══════════════════════════════════════════════════════════${NC}"
}

################################################################################
# PREREQUISITE CHECKS
################################################################################

check_prerequisites() {
    print_header "Checking Prerequisites"
    
    # Check required commands
    local required_commands=("docker" "git")
    for cmd in "${required_commands[@]}"; do
        if ! command -v "$cmd" &> /dev/null; then
            error_exit "Required command not found: $cmd"
        fi
        log_success "$cmd is installed"
    done
    
    # Check Docker daemon
    if ! docker info &> /dev/null; then
        error_exit "Docker daemon is not running or not accessible"
    fi
    log_success "Docker daemon is running"
    
    # Check docker compose
    if docker compose version &> /dev/null; then
        log_success "Docker Compose v2 available"
    else
        error_exit "Docker Compose v2 not available"
    fi
}

################################################################################
# ENVIRONMENT SETUP
################################################################################

setup_environment() {
    print_header "Setting Up Environment"
    
    # Check .env file
    if [[ ! -f "$ENV_FILE" ]]; then
        if [[ -f "$INFRASTRUCTURE_DIR/.env.example" ]]; then
            log_warning ".env not found, copying from .env.example"
            cp "$INFRASTRUCTURE_DIR/.env.example" "$ENV_FILE"
            log_warning "Please configure $ENV_FILE before deployment"
            [[ "$SKIP_PROMPTS" != "true" ]] && exit 1
        else
            error_exit ".env file not found at $ENV_FILE"
        fi
    fi
    log_success ".env file found"
    
    # Source and validate environment
    set +u
    source "$ENV_FILE"
    set -u
    
    # Validate critical variables
    local required_vars=("POSTGRES_PASSWORD" "MINIO_ROOT_PASSWORD")
    for var in "${required_vars[@]}"; do
        if [[ -z "${!var:-}" ]]; then
            error_exit "Required variable not set: $var"
        fi
    done
    log_success "Environment variables validated"
    
    # Create log volumes with correct permissions
    log_info "Setting up Docker volumes..."
    
    local volume_prefix="compose"
    
    # App logs volume (Spring user UID 100:101)
    if ! docker volume inspect "${volume_prefix}_app-logs" &>/dev/null; then
        docker volume create "${volume_prefix}_app-logs"
    fi
    docker run --rm -v "${volume_prefix}_app-logs:/logs" alpine sh -c "chown -R 100:101 /logs && chmod 755 /logs" 2>/dev/null || true

    log_success "Docker volumes ready"
}

################################################################################
# CHANGE DETECTION (align with deploy.yml paths-filter)
################################################################################

detect_changes_since() {
    local from_ref="${1:-}"
    local to_ref="${2:-HEAD}"

    if [[ -z "$from_ref" ]] || [[ "$from_ref" == "$to_ref" ]]; then
        CHANGED_BACKEND="false"
        CHANGED_FRONTEND="false"
        CHANGED_LISTENER="false"
        CHANGED_INFRA="false"
        return 0
    fi

    local names
    names="$(git diff --name-only "$from_ref" "$to_ref" 2>/dev/null || true)"

    if echo "$names" | grep -qE '^back-end/'; then
        CHANGED_BACKEND="true"
    else
        CHANGED_BACKEND="false"
    fi

    if echo "$names" | grep -qE '^front-end/'; then
        CHANGED_FRONTEND="true"
    else
        CHANGED_FRONTEND="false"
    fi

    if echo "$names" | grep -qE '^keycloak-event-listener/'; then
        CHANGED_LISTENER="true"
    else
        CHANGED_LISTENER="false"
    fi

    if echo "$names" | grep -qE '^infrastructure/'; then
        CHANGED_INFRA="true"
    else
        CHANGED_INFRA="false"
    fi
}

apply_force_all_flags() {
    if [[ "${FORCE_ALL:-false}" == "true" ]]; then
        CHANGED_BACKEND="true"
        CHANGED_FRONTEND="true"
        CHANGED_LISTENER="true"
        CHANGED_INFRA="true"
    fi
}

################################################################################
# BUILD IMAGES
################################################################################

build_keycloak_listener() {
    # Skip if caller signals no changes (CI sets BUILD_KEYCLOAK_LISTENER=false)
    if [[ "${BUILD_KEYCLOAK_LISTENER:-true}" == "false" ]]; then
        log_info "Keycloak listener unchanged — skipping JAR build."
        return 0
    fi

    print_header "Building Keycloak Event Listener"

    local jar_target="$PROJECT_ROOT/keycloak-event-listener/build/libs/ots-keycloak-webhook-listener.jar"

    log_info "Building JAR via Gradle..."
    cd "$PROJECT_ROOT/back-end"
    ./gradlew :keycloak-event-listener:jar --quiet

    if [[ ! -f "$jar_target" ]]; then
        error_exit "JAR not found after build: $jar_target"
    fi
    log_success "Keycloak listener JAR ready: $jar_target"
}

# Restart Keycloak and wait for health (used after a new provider JAR is on disk).
keycloak_restart_and_wait() {
    print_header "Restarting Keycloak"

    cd "$COMPOSE_DIR"
    docker compose -f compose.production.yaml restart keycloak

    log_info "Waiting for Keycloak to become healthy..."
    local attempts=0
    while [[ $attempts -lt 24 ]]; do
        local status
        status=$(docker inspect --format='{{.State.Health.Status}}' keycloak 2>/dev/null || echo "unknown")
        if [[ "$status" == "healthy" ]]; then
            log_success "Keycloak is healthy"
            return 0
        fi
        attempts=$((attempts + 1))
        sleep 5
    done
    log_warning "Keycloak did not become healthy within 2 minutes"
}

restart_keycloak() {
    # Skip if caller signals no listener changes
    if [[ "${BUILD_KEYCLOAK_LISTENER:-true}" == "false" ]]; then
        log_info "Keycloak listener unchanged — skipping restart."
        return 0
    fi

    keycloak_restart_and_wait
}

build_backend() {
    if [[ "${BUILD_BACKEND:-true}" == "false" ]]; then
        log_info "Backend unchanged — skipping image build."
        return 0
    fi

    print_header "Building Backend"

    cd "$BACKEND_DIR"

    log_info "Building backend Docker image..."
    docker build -t ots-erp-backend:latest .

    log_success "Backend image built: ots-erp-backend:latest"
}

build_frontend() {
    if [[ "${BUILD_FRONTEND:-true}" == "false" ]]; then
        log_info "Frontend unchanged — skipping image build."
        return 0
    fi

    print_header "Building Frontend"

    cd "$FRONTEND_DIR"

    set +u
    source "$ENV_FILE"
    set -u

    log_info "Building frontend Docker image with OIDC configuration..."
    docker build \
        --build-arg VITE_OIDC_AUTHORITY="https://auth.${DOMAIN}/realms/ots-erp" \
        --build-arg VITE_OIDC_CLIENT_ID="${VITE_OIDC_CLIENT_ID:-ots-frontend}" \
        --build-arg VITE_OIDC_REDIRECT_URI="https://${DOMAIN}/callback" \
        --build-arg VITE_OIDC_POST_LOGOUT_REDIRECT_URI="https://${DOMAIN}" \
        --build-arg VITE_APP_TITLE="${VITE_APP_TITLE:-OTS ERP}" \
        --build-arg VITE_APP_VERSION="${VITE_APP_VERSION:-1.0.0}" \
        -t ots-erp-frontend:latest .

    log_success "Frontend image built: ots-erp-frontend:latest"
}

################################################################################
# DEPLOYMENT
################################################################################

deploy() {
    print_header "Deploying Services"
    
    cd "$COMPOSE_DIR"
    
    # Copy .env to compose directory if not there
    if [[ ! -f "$COMPOSE_DIR/.env" ]] && [[ -f "$ENV_FILE" ]]; then
        cp "$ENV_FILE" "$COMPOSE_DIR/.env"
    fi
    
    log_info "Pulling latest base images..."
    docker compose -f compose.production.yaml pull --ignore-pull-failures 2>/dev/null || true
    
    log_info "Starting services..."
    docker compose -f compose.production.yaml up -d --remove-orphans
    
    log_success "Services deployed"
}

################################################################################
# HEALTH CHECKS
################################################################################

health_checks() {
    print_header "Running Health Checks"
    
    local max_attempts=30
    local wait_seconds=10
    
    log_info "Waiting for services to be healthy..."
    
    cd "$COMPOSE_DIR"
    
    # Critical services that must be healthy
    local critical_services=("ots-erp-backend" "ots-erp-frontend" "postgres")
    
    for ((i=1; i<=max_attempts; i++)); do
        local healthy=0
        local total=0
        local critical_healthy=0
        
        while IFS= read -r line; do
            total=$((total + 1))
            if echo "$line" | grep -q "healthy"; then
                healthy=$((healthy + 1))
            fi
        done < <(docker compose -f compose.production.yaml ps --format "{{.Status}}" 2>/dev/null || echo "")
        
        # Check critical services (same pattern as .github/workflows/deploy.yml)
        for service in "${critical_services[@]}"; do
            local status
            status=$(docker inspect --format='{{.State.Health.Status}}' "$service" 2>/dev/null || echo "unknown")
            if [[ "$status" == "healthy" ]]; then
                critical_healthy=$((critical_healthy + 1))
            fi
        done
        
        # Success if all critical services are healthy
        if [[ $critical_healthy -eq ${#critical_services[@]} ]]; then
            log_success "Critical services are healthy: $critical_healthy/${#critical_services[@]} ($healthy/$total total)"
            return 0
        fi
        
        log_info "Health check $i/$max_attempts: $critical_healthy/${#critical_services[@]} critical, $healthy/$total total..."
        sleep $wait_seconds
    done
    
    log_warning "Some critical services may not be healthy. Check with: docker compose ps"
    docker compose -f compose.production.yaml ps
    
    # In CI mode, don't fail if services are at least running
    if [[ "$CI_MODE" == "true" ]]; then
        log_warning "CI mode: Treating as non-critical failure"
        return 0
    fi
    
    return 1
}

################################################################################
# STATUS & LOGS
################################################################################

show_status() {
    cd "$COMPOSE_DIR"
    docker compose -f compose.production.yaml ps
}

show_logs() {
    cd "$COMPOSE_DIR"
    local service="${1:-}"
    if [[ -n "$service" ]]; then
        docker compose -f compose.production.yaml logs -f "$service"
    else
        docker compose -f compose.production.yaml logs -f --tail=100
    fi
}

################################################################################
# RESTART SERVICES
################################################################################

restart_service() {
    local service="${1:-}"
    cd "$COMPOSE_DIR"
    
    if [[ -z "$service" ]]; then
        log_info "Restarting all services..."
        docker compose -f compose.production.yaml restart
    else
        log_info "Restarting $service..."
        docker compose -f compose.production.yaml restart "$service"
    fi
    log_success "Restart complete"
}

################################################################################
# CLEAN / RESET
################################################################################

clean_all() {
    print_header "Clean Deployment"
    
    if [[ "$SKIP_PROMPTS" != "true" ]]; then
        log_warning "This will remove ALL containers and volumes!"
        read -p "Are you sure? (yes/no): " confirm
        [[ "$confirm" != "yes" ]] && { log_info "Cancelled."; exit 0; }
    fi
    
    cd "$COMPOSE_DIR"
    
    log_info "Stopping all services..."
    docker compose -f compose.production.yaml down -v --remove-orphans 2>/dev/null || true
    
    log_info "Removing volumes..."
    docker volume rm compose_app-logs 2>/dev/null || true
    
    log_success "Clean complete"
}

reset_logs() {
    print_header "Resetting Log Volumes"

    cd "$COMPOSE_DIR"

    log_info "Stopping services that use logs..."
    docker compose -f compose.production.yaml stop ots-erp-back promtail 2>/dev/null || true

    log_info "Recreating log volumes..."
    docker volume rm compose_app-logs 2>/dev/null || true
    docker volume create compose_app-logs
    docker run --rm -v compose_app-logs:/logs alpine sh -c "chown -R 100:101 /logs && chmod 755 /logs"

    log_info "Starting services..."
    docker compose -f compose.production.yaml up -d ots-erp-back promtail
    
    log_success "Log volumes reset"
}

################################################################################
# SELECTIVE REBUILD + COMPOSE (shared: manual update + ci-deploy)
# LISTENER_JAR_SOURCE=build (default): Gradle JAR on host, then Keycloak restart.
# LISTENER_JAR_SOURCE=prebuilt: JAR already on disk (e.g. CI scp) — Keycloak restart only.
################################################################################

selective_deploy_steps() {
    local listener_mode="${LISTENER_JAR_SOURCE:-build}"

    log_info "Deploy steps: backend=$CHANGED_BACKEND frontend=$CHANGED_FRONTEND listener=$CHANGED_LISTENER infra=$CHANGED_INFRA force_all=${FORCE_ALL:-false} listener_jar=$listener_mode"

    if [[ "$CHANGED_LISTENER" == "true" ]] || [[ "$FORCE_ALL" == "true" ]]; then
        if [[ "$listener_mode" == "prebuilt" ]]; then
            log_info "Listener JAR already on host — restarting Keycloak only."
            keycloak_restart_and_wait
        else
            BUILD_KEYCLOAK_LISTENER=true build_keycloak_listener
            BUILD_KEYCLOAK_LISTENER=true restart_keycloak
        fi
    else
        log_info "Keycloak listener unchanged — skipping JAR build and Keycloak restart."
    fi

    if [[ "$CHANGED_BACKEND" == "true" ]] || [[ "$FORCE_ALL" == "true" ]]; then
        BUILD_BACKEND=true build_backend
    else
        log_info "Backend unchanged — skipping image build."
    fi

    if [[ "$CHANGED_FRONTEND" == "true" ]] || [[ "$FORCE_ALL" == "true" ]]; then
        BUILD_FRONTEND=true build_frontend
    else
        log_info "Frontend unchanged — skipping image build."
    fi

    deploy
    health_checks
}

################################################################################
# UPDATE (PULL & REBUILD)
################################################################################

update_deploy() {
    print_header "Update Deployment"

    cd "$PROJECT_ROOT"

    local head_before
    head_before="$(git rev-parse HEAD)"

    log_info "Pulling latest code..."
    git fetch origin "$(git rev-parse --abbrev-ref HEAD)" || true
    git pull origin "$(git rev-parse --abbrev-ref HEAD)"

    local head_after
    head_after="$(git rev-parse HEAD)"
    detect_changes_since "$head_before" "$head_after"
    apply_force_all_flags

    selective_deploy_steps

    log_success "Update complete"
}

################################################################################
# CI / GitHub Actions (env CHANGED_* + FORCE_ALL from paths-filter; JAR pre-uploaded)
################################################################################

ci_deploy() {
    print_header "CI deployment (GitHub Actions → VPS)"

    check_prerequisites
    cd "$PROJECT_ROOT"

    local branch="${CI_DEPLOY_BRANCH:-main}"
    log_info "Syncing repository to origin/${branch}..."
    git fetch origin "$branch"
    git reset --hard "origin/${branch}"

    setup_environment
    apply_force_all_flags

    LISTENER_JAR_SOURCE=prebuilt selective_deploy_steps

    log_success "CI deployment complete"
}

################################################################################
# MAIN
################################################################################

full_deploy() {
    check_prerequisites
    setup_environment
    # Full run: always rebuild all artifacts (equivalent to deploy.yml force_all on a fresh host)
    BUILD_KEYCLOAK_LISTENER=true build_keycloak_listener
    BUILD_BACKEND=true build_backend
    BUILD_FRONTEND=true build_frontend
    deploy
    BUILD_KEYCLOAK_LISTENER=true restart_keycloak
    health_checks

    print_header "Deployment Complete"
    log_success "OTS ERP is now running!"
    echo ""
    log_info "Access URLs (configure DNS to point to this server):"
    log_info "  Frontend:    https://\${DOMAIN}"
    log_info "  API:         https://api.\${DOMAIN}"
    log_info "  Grafana:     https://grafana.\${DOMAIN}"
    log_info "  Prometheus:  https://prometheus.\${DOMAIN}"
    log_info "  Traefik:     https://traefik.\${DOMAIN}"
    echo ""
    log_info "Commands:"
    log_info "  $0 status     - Check service status"
    log_info "  $0 logs       - View logs"
    log_info "  $0 restart    - Restart services"
}

show_help() {
    cat << EOF
OTS ERP Production Deployment Script

Usage: $0 [command] [options]

Commands:
  (none)              Full deployment (build + deploy + health check)
  update [--force-all]  Pull latest code; rebuild only changed paths (see deploy.yml); optional full rebuild
  ci-deploy             VPS entrypoint for GitHub Actions: reset to origin/main, use env CHANGED_* / FORCE_ALL, prebuilt listener JAR
  deploy-only         Deploy without rebuilding images
  build               Build images only (no deploy)
  keycloak-listener   Build listener JAR and restart Keycloak
  restart [svc]       Restart all services or specific service
  status              Show status of all services
  logs [svc]          Show logs (optionally for specific service)
  health              Run health checks
  clean               Remove all containers and volumes
  reset-logs          Reset log volumes with correct permissions
  help                Show this help message

Environment Variables:
  CI=true         Run in CI mode (no prompts, no colors)
  SKIP_PROMPTS=true  Skip confirmation prompts
  ENV_FILE=path   Path to .env file (default: infrastructure/compose/.env)
  FORCE_ALL=true     Same as update --force-all (rebuild backend, frontend, listener; restart Keycloak)
  CHANGED_*=true|false  Override change detection (CI); matches deploy.yml outputs
  CI_DEPLOY_BRANCH=main  Branch for ci-deploy git reset (default: main)

Examples:
  $0                    # Full deployment
  $0 update             # Pull, rebuild changed components, compose up, health
  $0 update --force-all # Rebuild everything (like deploy.yml workflow_dispatch force_all)
  FORCE_ALL=true $0 update
  $0 restart ots-erp-back  # Restart backend only
  $0 logs ots-erp-back  # View backend logs
  CI=true $0            # CI mode deployment
EOF
}

# Parse command line arguments
case "${1:-}" in
    -h|--help|help)
        show_help
        ;;
    update)
        for arg in "${@:2}"; do
            if [[ "$arg" == "--force-all" ]]; then
                FORCE_ALL=true
            fi
        done
        update_deploy
        ;;
    ci-deploy)
        export CI="${CI:-true}"
        export SKIP_PROMPTS="${SKIP_PROMPTS:-true}"
        ci_deploy
        ;;
    deploy-only)
        check_prerequisites
        setup_environment
        deploy
        health_checks
        ;;
    build)
        check_prerequisites
        BUILD_KEYCLOAK_LISTENER=true build_keycloak_listener
        BUILD_BACKEND=true build_backend
        BUILD_FRONTEND=true build_frontend
        log_success "Build complete (listener JAR + backend + frontend images)"
        ;;
    keycloak-listener)
        check_prerequisites
        build_keycloak_listener
        restart_keycloak
        log_success "Keycloak listener deployed"
        ;;
    restart)
        restart_service "${2:-}"
        ;;
    status)
        show_status
        ;;
    logs)
        show_logs "${2:-}"
        ;;
    health)
        health_checks
        ;;
    clean)
        clean_all
        ;;
    reset-logs)
        reset_logs
        ;;
    *)
        full_deploy
        ;;
esac
