#!/bin/bash

################################################################################
# OTS ERP Production Deployment Script
#
# Supports manual deployments (build images locally) and GitHub Actions
# CI/CD (pull pre-built images from GHCR, restart only changed services).
#
# Usage:
#   ./deploy.sh                   Full deploy  (build all + compose up)
#   ./deploy.sh update            Pull code, rebuild/restart only changed paths
#   ./deploy.sh update --force-all  Rebuild everything
#   ./deploy.sh ci-deploy         GitHub Actions entrypoint (registry pull mode)
#   ./deploy.sh status | logs | restart | health | clean | reset-logs
################################################################################

set -euo pipefail

if [[ "${CI:-false}" == "true" ]] || [[ ! -t 1 ]]; then
    RED='' GREEN='' YELLOW='' BLUE='' NC=''
else
    RED='\033[0;31m' GREEN='\033[0;32m' YELLOW='\033[1;33m' BLUE='\033[0;34m' NC='\033[0m'
fi

# ── Paths ─────────────────────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$(dirname "$SCRIPT_DIR")")"
INFRASTRUCTURE_DIR="$PROJECT_ROOT/infrastructure"
COMPOSE_DIR="$INFRASTRUCTURE_DIR/compose"
BACKEND_DIR="$PROJECT_ROOT/back-end"
FRONTEND_DIR="$PROJECT_ROOT/front-end"
ENV_FILE="${ENV_FILE:-$COMPOSE_DIR/.env}"

# compose.production.yaml uses `include:` to pull in base/infra/platform/apps.
# All docker compose commands MUST be run from $COMPOSE_DIR so relative include
# paths resolve correctly.
COMPOSE_PROD_FILE="compose.production.yaml"

# ── Runtime flags ─────────────────────────────────────────────────────────────
CI_MODE="${CI:-false}"
SKIP_PROMPTS="${SKIP_PROMPTS:-$CI_MODE}"

# Changed-path flags (set by detect_changes_since or passed in from CI env)
FORCE_ALL="${FORCE_ALL:-false}"
CHANGED_BACKEND="${CHANGED_BACKEND:-}"
CHANGED_FRONTEND="${CHANGED_FRONTEND:-}"
CHANGED_LISTENER="${CHANGED_LISTENER:-}"
CHANGED_INFRA="${CHANGED_INFRA:-}"
CHANGED_INFRA_COMPOSE="${CHANGED_INFRA_COMPOSE:-}"
CHANGED_INFRA_CONFIG="${CHANGED_INFRA_CONFIG:-}"
CONFIG_SERVICES="${CONFIG_SERVICES:-}"

# Registry pull mode (set to "registry" in ci_deploy to skip local image builds)
DEPLOYMENT_MODE="${DEPLOYMENT_MODE:-local}"

# GHCR credentials (injected by deploy.yml SSH env block in CI)
GHCR_TOKEN="${GHCR_TOKEN:-}"
GHCR_USER="${GHCR_USER:-}"

# Image tags (injected by deploy.yml in CI; fall back to local names for manual)
BACKEND_IMAGE="${BACKEND_IMAGE:-ots-erp-backend:latest}"
FRONTEND_IMAGE="${FRONTEND_IMAGE:-ots-erp-frontend:latest}"

# ── Logging helpers ───────────────────────────────────────────────────────────
log_info()    { echo -e "${BLUE}[INFO]${NC}  $*"; }
log_success() { echo -e "${GREEN}[OK]${NC}    $*"; }
log_error()   { echo -e "${RED}[ERROR]${NC} $*" >&2; }
log_warning() { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error_exit()  { log_error "$1"; exit 1; }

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
    for cmd in docker git; do
        command -v "$cmd" &>/dev/null || error_exit "Required command not found: $cmd"
        log_success "$cmd is installed"
    done
    docker info &>/dev/null || error_exit "Docker daemon is not running or not accessible"
    log_success "Docker daemon is running"
    docker compose version &>/dev/null || error_exit "Docker Compose v2 not available"
    log_success "Docker Compose v2 available"
}

################################################################################
# ENVIRONMENT SETUP
################################################################################

setup_environment() {
    print_header "Setting Up Environment"

    if [[ ! -f "$ENV_FILE" ]]; then
        if [[ -f "$INFRASTRUCTURE_DIR/.env.example" ]]; then
            log_warning ".env not found — copying from .env.example"
            cp "$INFRASTRUCTURE_DIR/.env.example" "$ENV_FILE"
            log_warning "Configure $ENV_FILE before deployment"
            [[ "$SKIP_PROMPTS" != "true" ]] && exit 1
        else
            error_exit ".env file not found at $ENV_FILE"
        fi
    fi
    log_success ".env file found"

    set +u; source "$ENV_FILE"; set -u

    local required_vars=("POSTGRES_PASSWORD" "MINIO_ROOT_PASSWORD")
    for var in "${required_vars[@]}"; do
        [[ -z "${!var:-}" ]] && error_exit "Required variable not set: $var"
    done
    log_success "Environment variables validated"

    # Create app-logs volume with correct permissions for Spring UID 100:101
    local vol_prefix="compose"
    if ! docker volume inspect "${vol_prefix}_app-logs" &>/dev/null; then
        docker volume create "${vol_prefix}_app-logs"
    fi
    docker run --rm -v "${vol_prefix}_app-logs:/logs" alpine \
        sh -c "chown -R 100:101 /logs && chmod 755 /logs" 2>/dev/null || true
    log_success "Docker volumes ready"
}

# Safely upsert a KEY=VALUE line in $ENV_FILE (used to persist image tags)
update_env_var() {
    local key="$1" value="$2"
    if grep -q "^${key}=" "$ENV_FILE" 2>/dev/null; then
        sed -i "s|^${key}=.*|${key}=${value}|" "$ENV_FILE"
    else
        printf '\n%s=%s\n' "$key" "$value" >> "$ENV_FILE"
    fi
}

################################################################################
# GHCR AUTHENTICATION
################################################################################

ghcr_login() {
    if [[ -z "$GHCR_TOKEN" ]]; then
        log_warning "GHCR_TOKEN not set — skipping docker login (image must be public or already authenticated)"
        return 0
    fi
    log_info "Logging in to GitHub Container Registry as ${GHCR_USER:-oauth2}..."
    echo "$GHCR_TOKEN" | docker login ghcr.io -u "${GHCR_USER:-oauth2}" --password-stdin
    log_success "GHCR login successful"
}

################################################################################
# CHANGE DETECTION (used by manual `update` command)
################################################################################

detect_changes_since() {
    local from_ref="${1:-}" to_ref="${2:-HEAD}"
    if [[ -z "$from_ref" ]] || [[ "$from_ref" == "$to_ref" ]]; then
        CHANGED_BACKEND="false"; CHANGED_FRONTEND="false"; CHANGED_LISTENER="false"
        CHANGED_INFRA="false";   CHANGED_INFRA_COMPOSE="false"; CHANGED_INFRA_CONFIG="false"
        CONFIG_SERVICES=""
        return 0
    fi
    local names; names="$(git diff --name-only "$from_ref" "$to_ref" 2>/dev/null || true)"

    CHANGED_BACKEND="false";       echo "$names" | grep -qE '^back-end/'                && CHANGED_BACKEND="true"
    CHANGED_FRONTEND="false";      echo "$names" | grep -qE '^front-end/'               && CHANGED_FRONTEND="true"
    CHANGED_LISTENER="false";      echo "$names" | grep -qE '^keycloak-event-listener/' && CHANGED_LISTENER="true"
    CHANGED_INFRA="false";         echo "$names" | grep -qE '^infrastructure/'           && CHANGED_INFRA="true"
    CHANGED_INFRA_COMPOSE="false"; echo "$names" | grep -qE '^infrastructure/compose/'  && CHANGED_INFRA_COMPOSE="true"
    CHANGED_INFRA_CONFIG="false";  CONFIG_SERVICES=""

    if echo "$names" | grep -qE '^infrastructure/config/'; then
        CHANGED_INFRA_CONFIG="true"
        local cfg_svcs=()
        for svc in traefik prometheus grafana loki alertmanager keycloak postgres; do
            echo "$names" | grep -qE "^infrastructure/config/${svc}/" && cfg_svcs+=("$svc")
        done
        CONFIG_SERVICES="$(IFS=','; echo "${cfg_svcs[*]}")"
    fi
}

apply_force_all_flags() {
    if [[ "${FORCE_ALL:-false}" == "true" ]]; then
        CHANGED_BACKEND="true"; CHANGED_FRONTEND="true"; CHANGED_LISTENER="true"
        CHANGED_INFRA="true";   CHANGED_INFRA_COMPOSE="true"
        CHANGED_INFRA_CONFIG="false"; CONFIG_SERVICES=""
    fi
}

################################################################################
# BUILD IMAGES (local mode — used by manual deploy & update commands)
################################################################################

build_keycloak_listener() {
    [[ "${BUILD_KEYCLOAK_LISTENER:-true}" == "false" ]] && {
        log_info "Keycloak listener unchanged — skipping JAR build."
        return 0
    }
    print_header "Building Keycloak Event Listener"
    local jar_target="$PROJECT_ROOT/keycloak-event-listener/build/libs/ots-keycloak-webhook-listener.jar"
    cd "$PROJECT_ROOT/back-end"
    ./gradlew :keycloak-event-listener:jar --quiet
    [[ -f "$jar_target" ]] || error_exit "JAR not found after build: $jar_target"
    log_success "Keycloak listener JAR ready: $jar_target"
}

build_backend() {
    [[ "${BUILD_BACKEND:-true}" == "false" ]] && {
        log_info "Backend unchanged — skipping image build."
        return 0
    }
    print_header "Building Backend (local)"
    cd "$BACKEND_DIR"
    docker build -t ots-erp-backend:latest .
    BACKEND_IMAGE="ots-erp-backend:latest"
    log_success "Backend image built: ots-erp-backend:latest"
}

build_frontend() {
    [[ "${BUILD_FRONTEND:-true}" == "false" ]] && {
        log_info "Frontend unchanged — skipping image build."
        return 0
    }
    print_header "Building Frontend (local)"
    cd "$FRONTEND_DIR"
    set +u; source "$ENV_FILE"; set -u
    docker build \
        --build-arg VITE_OIDC_AUTHORITY="https://auth.${DOMAIN}/realms/ots-erp" \
        --build-arg VITE_OIDC_CLIENT_ID="${VITE_OIDC_CLIENT_ID:-ots-frontend}" \
        --build-arg VITE_OIDC_REDIRECT_URI="https://${DOMAIN}/callback" \
        --build-arg VITE_OIDC_POST_LOGOUT_REDIRECT_URI="https://${DOMAIN}" \
        --build-arg VITE_APP_TITLE="${VITE_APP_TITLE:-OTS ERP}" \
        --build-arg VITE_APP_VERSION="${VITE_APP_VERSION:-1.0.0}" \
        -t ots-erp-frontend:latest .
    FRONTEND_IMAGE="ots-erp-frontend:latest"
    log_success "Frontend image built: ots-erp-frontend:latest"
}

################################################################################
# KEYCLOAK LISTENER RESTART
################################################################################

keycloak_restart_and_wait() {
    print_header "Restarting Keycloak"
    cd "$COMPOSE_DIR"
    docker compose -f "$COMPOSE_PROD_FILE" restart keycloak
    log_info "Waiting for Keycloak to become healthy..."
    local attempts=0
    while [[ $attempts -lt 24 ]]; do
        local status
        status=$(docker inspect --format='{{.State.Health.Status}}' keycloak 2>/dev/null || echo "unknown")
        [[ "$status" == "healthy" ]] && { log_success "Keycloak is healthy"; return 0; }
        attempts=$((attempts + 1))
        sleep 5
    done
    log_warning "Keycloak did not become healthy within 2 minutes"
}

restart_keycloak() {
    [[ "${BUILD_KEYCLOAK_LISTENER:-true}" == "false" ]] && {
        log_info "Keycloak listener unchanged — skipping restart."
        return 0
    }
    keycloak_restart_and_wait
}

################################################################################
# DEPLOY (docker compose up — only specified services, or all)
################################################################################

deploy() {
    print_header "Deploying Services"
    cd "$COMPOSE_DIR"

    # Expose current image tags to docker compose variable interpolation
    export BACKEND_IMAGE FRONTEND_IMAGE

    local services=("${@}")
    if [[ ${#services[@]} -gt 0 ]]; then
        log_info "Deploying only: ${services[*]}"
        docker compose -f "$COMPOSE_PROD_FILE" up -d --no-deps --remove-orphans "${services[@]}"
    else
        log_info "Pulling base images and starting all services..."
        docker compose -f "$COMPOSE_PROD_FILE" pull --ignore-pull-failures 2>/dev/null || true
        docker compose -f "$COMPOSE_PROD_FILE" up -d --remove-orphans
    fi
    log_success "Services deployed"
}

################################################################################
# HEALTH CHECKS
################################################################################

health_checks() {
    print_header "Running Health Checks"
    cd "$COMPOSE_DIR"

    local max_attempts=30 wait_seconds=10
    local critical_services=("ots-erp-backend" "ots-erp-frontend" "postgres")
    log_info "Waiting up to $((max_attempts * wait_seconds))s for critical services to be healthy..."

    for ((i = 1; i <= max_attempts; i++)); do
        local critical_healthy=0
        for svc in "${critical_services[@]}"; do
            local status
            status=$(docker inspect --format='{{.State.Health.Status}}' "$svc" 2>/dev/null || echo "unknown")
            [[ "$status" == "healthy" ]] && critical_healthy=$((critical_healthy + 1))
        done

        if [[ $critical_healthy -eq ${#critical_services[@]} ]]; then
            log_success "All critical services healthy ($critical_healthy/${#critical_services[@]})"
            return 0
        fi
        log_info "Health check $i/$max_attempts: $critical_healthy/${#critical_services[@]} critical healthy..."
        sleep $wait_seconds
    done

    log_warning "Health check timed out. Current state:"
    docker compose -f "$COMPOSE_PROD_FILE" ps
    [[ "$CI_MODE" == "true" ]] && { log_warning "CI mode: treating as non-critical failure"; return 0; }
    return 1
}

################################################################################
# STATUS / LOGS / RESTART
################################################################################

show_status() {
    cd "$COMPOSE_DIR"
    export BACKEND_IMAGE FRONTEND_IMAGE
    docker compose -f "$COMPOSE_PROD_FILE" ps
}

show_logs() {
    cd "$COMPOSE_DIR"
    export BACKEND_IMAGE FRONTEND_IMAGE
    local service="${1:-}"
    if [[ -n "$service" ]]; then
        docker compose -f "$COMPOSE_PROD_FILE" logs -f "$service"
    else
        docker compose -f "$COMPOSE_PROD_FILE" logs -f --tail=100
    fi
}

restart_service() {
    local service="${1:-}"
    cd "$COMPOSE_DIR"
    export BACKEND_IMAGE FRONTEND_IMAGE
    if [[ -z "$service" ]]; then
        log_info "Restarting application services only (ots-erp-back + ots-erp-front)..."
        docker compose -f "$COMPOSE_PROD_FILE" restart ots-erp-back ots-erp-front
    else
        log_info "Restarting $service..."
        docker compose -f "$COMPOSE_PROD_FILE" restart "$service"
    fi
    log_success "Restart complete"
}

################################################################################
# CLEAN / RESET
################################################################################

clean_all() {
    print_header "Clean Deployment"
    # Double-gate: CI cannot nuke the database without an explicit override.
    if [[ "${FORCE_CLEAN:-false}" != "true" ]]; then
        if [[ "$SKIP_PROMPTS" == "true" ]]; then
            error_exit "clean_all requires FORCE_CLEAN=true. Refusing to run destructively in non-interactive mode."
        fi
    fi
    if [[ "$SKIP_PROMPTS" != "true" ]]; then
        log_warning "This will remove ALL containers and volumes (including postgres, minio, keycloak data)!"
        read -p "Type 'yes' to confirm: " confirm
        [[ "$confirm" != "yes" ]] && { log_info "Cancelled."; exit 0; }
        read -p "Really sure? Type 'DELETE EVERYTHING' to confirm: " confirm2
        [[ "$confirm2" != "DELETE EVERYTHING" ]] && { log_info "Cancelled."; exit 0; }
    fi
    cd "$COMPOSE_DIR"
    export BACKEND_IMAGE FRONTEND_IMAGE
    docker compose -f "$COMPOSE_PROD_FILE" down -v --remove-orphans 2>/dev/null || true
    docker volume rm compose_app-logs 2>/dev/null || true
    log_success "Clean complete"
}

reset_logs() {
    print_header "Resetting Log Volumes"
    cd "$COMPOSE_DIR"
    export BACKEND_IMAGE FRONTEND_IMAGE
    docker compose -f "$COMPOSE_PROD_FILE" stop ots-erp-back promtail 2>/dev/null || true
    docker volume rm compose_app-logs 2>/dev/null || true
    docker volume create compose_app-logs
    docker run --rm -v compose_app-logs:/logs alpine sh -c "chown -R 100:101 /logs && chmod 755 /logs"
    docker compose -f "$COMPOSE_PROD_FILE" up -d ots-erp-back promtail
    log_success "Log volumes reset"
}

################################################################################
# SELECTIVE DEPLOY (shared: manual update + CI ci-deploy)
#
# Deployment modes:
#   local    — build images locally with docker build (default for manual)
#   registry — pull pre-built images from GHCR (used in CI ci-deploy)
################################################################################

selective_deploy_steps() {
    local listener_mode="${LISTENER_JAR_SOURCE:-build}"

    log_info "Mode: deployment=${DEPLOYMENT_MODE} listener_jar=${listener_mode}"
    log_info "Changed: backend=${CHANGED_BACKEND} frontend=${CHANGED_FRONTEND} listener=${CHANGED_LISTENER} infra_compose=${CHANGED_INFRA_COMPOSE} infra_config=${CHANGED_INFRA_CONFIG} force_all=${FORCE_ALL}"

    local deploy_targets=()
    local restart_targets=()

    # ── Keycloak listener ──────────────────────────────────────────────────
    if [[ "${CHANGED_LISTENER:-false}" == "true" ]] || [[ "${FORCE_ALL:-false}" == "true" ]]; then
        if [[ "$listener_mode" == "prebuilt" ]]; then
            log_info "Keycloak JAR already on host — restarting Keycloak only."
            keycloak_restart_and_wait
        else
            BUILD_KEYCLOAK_LISTENER=true build_keycloak_listener
            BUILD_KEYCLOAK_LISTENER=true restart_keycloak
        fi
    else
        log_info "Keycloak listener unchanged — skipping."
    fi

    # ── Backend ───────────────────────────────────────────────────────────
    if [[ "${CHANGED_BACKEND:-false}" == "true" ]] || [[ "${FORCE_ALL:-false}" == "true" ]]; then
        if [[ "$DEPLOYMENT_MODE" == "registry" ]]; then
            log_info "Registry mode: pulling backend image ${BACKEND_IMAGE}..."
            docker pull "$BACKEND_IMAGE"
            # Persist the deployed tag to .env so future compose commands use it
            update_env_var "BACKEND_IMAGE" "$BACKEND_IMAGE"
        else
            BUILD_BACKEND=true build_backend
        fi
        deploy_targets+=("ots-erp-back")
    else
        log_info "Backend unchanged — skipping."
    fi

    # ── Frontend ──────────────────────────────────────────────────────────
    if [[ "${CHANGED_FRONTEND:-false}" == "true" ]] || [[ "${FORCE_ALL:-false}" == "true" ]]; then
        if [[ "$DEPLOYMENT_MODE" == "registry" ]]; then
            log_info "Registry mode: pulling frontend image ${FRONTEND_IMAGE}..."
            docker pull "$FRONTEND_IMAGE"
            update_env_var "FRONTEND_IMAGE" "$FRONTEND_IMAGE"
        else
            BUILD_FRONTEND=true build_frontend
        fi
        deploy_targets+=("ots-erp-front")
    else
        log_info "Frontend unchanged — skipping."
    fi

    # ── Infra compose changed → full stack reconcile ───────────────────────
    # Uses `up -d` (not `down`) so stateful volumes are preserved.
    if [[ "${CHANGED_INFRA_COMPOSE:-false}" == "true" ]] || [[ "${FORCE_ALL:-false}" == "true" ]]; then
        log_warning "Compose files changed — reconciling full stack (stateful volumes preserved)"
        deploy     # no service args → all services
        health_checks
        return 0
    fi

    # ── Infra config-only change → targeted service restart ───────────────
    if [[ "${CHANGED_INFRA_CONFIG:-false}" == "true" ]] && [[ -n "${CONFIG_SERVICES:-}" ]]; then
        IFS=',' read -ra SVC_ARRAY <<< "$CONFIG_SERVICES"
        log_info "Config change in [${SVC_ARRAY[*]}] — restarting affected services."
        cd "$COMPOSE_DIR"
        export BACKEND_IMAGE FRONTEND_IMAGE
        for svc in "${SVC_ARRAY[@]}"; do
            case "$svc" in
                traefik)      restart_targets+=("traefik") ;;
                prometheus)   restart_targets+=("prometheus") ;;
                grafana)      restart_targets+=("grafana") ;;
                loki)         restart_targets+=("loki" "promtail") ;;
                alertmanager) restart_targets+=("alertmanager") ;;
                keycloak)     restart_targets+=("keycloak") ;;
                postgres)     restart_targets+=("postgres") ;;
                *)            log_warning "Unknown config service '$svc' — skipping." ;;
            esac
        done
        if [[ ${#restart_targets[@]} -gt 0 ]]; then
            log_info "Restarting: ${restart_targets[*]}"
            docker compose -f "$COMPOSE_PROD_FILE" restart "${restart_targets[@]}"
        fi
    fi

    # ── Deploy only the changed app services ──────────────────────────────
    if [[ ${#deploy_targets[@]} -gt 0 ]]; then
        deploy "${deploy_targets[@]}"
    elif [[ ${#restart_targets[@]} -eq 0 ]] && [[ "${CHANGED_INFRA_CONFIG:-false}" != "true" ]]; then
        log_info "No changes detected — nothing to deploy."
    fi

    health_checks
}

################################################################################
# MANUAL UPDATE (git pull + rebuild changed paths)
################################################################################

update_deploy() {
    print_header "Update Deployment"
    cd "$PROJECT_ROOT"

    local head_before; head_before="$(git rev-parse HEAD)"
    log_info "Pulling latest code..."
    git fetch origin "$(git rev-parse --abbrev-ref HEAD)" || true
    git pull origin "$(git rev-parse --abbrev-ref HEAD)"

    local head_after; head_after="$(git rev-parse HEAD)"
    detect_changes_since "$head_before" "$head_after"
    apply_force_all_flags

    # Manual update always builds images locally
    DEPLOYMENT_MODE=local selective_deploy_steps
    log_success "Update complete"
}

################################################################################
# CI / GitHub Actions entrypoint
# Env vars injected by deploy.yml:
#   BACKEND_IMAGE, FRONTEND_IMAGE  — GHCR image tags to pull
#   GHCR_TOKEN, GHCR_USER         — authentication
#   CHANGED_*, CONFIG_SERVICES     — what changed
#   FORCE_ALL, CI_DEPLOY_BRANCH    — override flags
################################################################################

ci_deploy() {
    print_header "CI Deployment (GitHub Actions → VPS)"

    check_prerequisites
    cd "$PROJECT_ROOT"

    local branch="${CI_DEPLOY_BRANCH:-main}"
    log_info "Syncing repository to origin/${branch}..."
    git fetch origin "$branch"
    git reset --hard "origin/${branch}"

    setup_environment
    apply_force_all_flags
    ghcr_login

    # In CI, images are pre-built and pushed to GHCR by ci.yml.
    # We pull them here and restart only the changed containers.
    DEPLOYMENT_MODE=registry LISTENER_JAR_SOURCE=prebuilt selective_deploy_steps

    log_success "CI deployment complete"
}

################################################################################
# FULL DEPLOY (initial setup — builds everything locally)
################################################################################

full_deploy() {
    check_prerequisites
    setup_environment
    BUILD_KEYCLOAK_LISTENER=true build_keycloak_listener
    BUILD_BACKEND=true build_backend
    BUILD_FRONTEND=true build_frontend
    deploy   # all services
    BUILD_KEYCLOAK_LISTENER=true restart_keycloak
    health_checks

    print_header "Deployment Complete"
    log_success "OTS ERP is now running!"
    echo ""
    log_info "Access URLs (requires DNS pointing to this server):"
    log_info "  App:         https://\${DOMAIN}"
    log_info "  API:         https://api.\${DOMAIN}"
    log_info "  Auth:        https://auth.\${DOMAIN}"
    log_info "  Grafana:     https://grafana.\${DOMAIN}"
    log_info "  Prometheus:  https://prometheus.\${DOMAIN}"
    echo ""
    log_info "Commands:"
    log_info "  $0 status     — Check service status"
    log_info "  $0 logs       — View logs"
    log_info "  $0 restart    — Restart app services"
    log_info "  $0 update     — Pull & redeploy changed paths"
}

show_help() {
    cat << 'EOF'
OTS ERP Production Deployment Script

Usage: ./deploy.sh [command] [options]

Commands:
  (none)              Full deployment: build all images + compose up + health check
  update              Pull latest code; rebuild/restart only changed paths
  update --force-all  Same but rebuild all images
  ci-deploy           GitHub Actions entrypoint: sync git, pull GHCR images,
                      restart only changed containers (never touches infra)
  deploy-only         Run docker compose up without rebuilding images
  build               Build all images only (no compose up)
  keycloak-listener   Build listener JAR and restart Keycloak
  restart [svc]       Restart app services (or a specific service)
  status              Show docker compose ps
  logs [svc]          Tail logs (all or specific service)
  health              Run health checks
  clean               Remove all containers and volumes (DESTRUCTIVE — requires FORCE_CLEAN=true)
  reset-logs          Recreate log volumes with correct permissions
  help                Show this help

Key environment variables:
  CI=true                  Suppress colours, skip prompts
  FORCE_ALL=true           Rebuild/redeploy everything
  FORCE_CLEAN=true         Required for clean command in non-interactive mode
  ENV_FILE=<path>          Override path to .env (default: infrastructure/compose/.env)
  BACKEND_IMAGE=<tag>      Full image tag for backend (set by CI, e.g. ghcr.io/owner/ots-erp-backend:sha-abc)
  FRONTEND_IMAGE=<tag>     Full image tag for frontend
  GHCR_TOKEN=<token>       GitHub token for docker login ghcr.io (injected by deploy.yml)
  GHCR_USER=<user>         GitHub username for GHCR login

GitHub Secrets required (production environment):
  VPS_HOST, VPS_USER, VPS_SSH_KEY, PROJECT_PATH
  DOMAIN, VITE_OIDC_CLIENT_ID
EOF
}

################################################################################
# MAIN
################################################################################

case "${1:-}" in
    -h|--help|help)  show_help ;;
    update)
        for arg in "${@:2}"; do [[ "$arg" == "--force-all" ]] && FORCE_ALL=true; done
        update_deploy ;;
    ci-deploy)
        export CI="${CI:-true}" SKIP_PROMPTS="${SKIP_PROMPTS:-true}"
        ci_deploy ;;
    deploy-only)
        check_prerequisites; setup_environment; deploy; health_checks ;;
    build)
        check_prerequisites
        BUILD_KEYCLOAK_LISTENER=true build_keycloak_listener
        BUILD_BACKEND=true build_backend
        BUILD_FRONTEND=true build_frontend
        log_success "Build complete" ;;
    keycloak-listener)
        check_prerequisites; build_keycloak_listener; restart_keycloak
        log_success "Keycloak listener deployed" ;;
    restart)  restart_service "${2:-}" ;;
    status)   show_status ;;
    logs)     show_logs "${2:-}" ;;
    health)   health_checks ;;
    clean)    clean_all ;;
    reset-logs) reset_logs ;;
    *)        full_deploy ;;
esac
