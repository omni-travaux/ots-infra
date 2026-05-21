#!/usr/bin/env bash
set -euo pipefail

SERVICE="${1:?Usage: deploy.sh <backend|frontend|all|infra|config|keycloak-spi> [tag]}"
TAG="${2:-latest}"

if [ -f .env ]; then
  set -a; source .env; set +a
fi

COMPOSE_FILES="-f compose/compose.base.yaml -f compose/compose.infra.yaml -f compose/compose.platform.yaml -f compose/compose.apps.yaml -f compose/compose.production.yaml"

login_ghcr() {
  echo "${GHCR_TOKEN}" | docker login ghcr.io -u "${GHCR_USER}" --password-stdin
}

case "$SERVICE" in
  backend)
    login_ghcr
    docker compose $COMPOSE_FILES pull ots-backend
    docker compose $COMPOSE_FILES up -d --no-deps ots-backend
    ;;
  frontend)
    login_ghcr
    docker compose $COMPOSE_FILES pull ots-frontend
    docker compose $COMPOSE_FILES up -d --no-deps ots-frontend
    ;;
  all)
    login_ghcr
    docker compose $COMPOSE_FILES pull ots-backend ots-frontend
    docker compose $COMPOSE_FILES up -d --no-deps ots-backend ots-frontend
    ;;
  infra)
    docker compose $COMPOSE_FILES up -d
    ;;
  config)
    IFS=',' read -ra SERVICES <<< "${CONFIG_SERVICES:-}"
    for svc in "${SERVICES[@]}"; do
      [ -n "$svc" ] && docker compose $COMPOSE_FILES restart "$svc"
    done
    ;;
  keycloak-spi)
    cd keycloak-spi
    ./gradlew jar
    cd ..
    docker compose $COMPOSE_FILES restart keycloak
    ;;
  *)
    echo "Unknown service: $SERVICE"
    echo "Usage: deploy.sh <backend|frontend|all|infra|config|keycloak-spi> [tag]"
    exit 1
    ;;
esac

echo "Deploy complete: $SERVICE (tag: $TAG)"
