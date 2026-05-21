#!/usr/bin/env bash
set -euo pipefail

WORKSPACE="${1:-$(pwd)/..}"
ORG="omni-travaux"

echo "Setting up OTS-ERP workspace at: $WORKSPACE"

for repo in ots-backend ots-frontend ots-mobile ots-infra; do
  if [ ! -d "$WORKSPACE/$repo" ]; then
    echo "Cloning $repo..."
    git clone "https://github.com/${ORG}/${repo}.git" "$WORKSPACE/$repo"
  else
    echo "$repo already exists, pulling latest..."
    git -C "$WORKSPACE/$repo" pull --ff-only
  fi
done

echo ""
echo "Workspace ready at $WORKSPACE"
echo ""
echo "To start local dev:"
echo "  cd $WORKSPACE/ots-infra"
echo "  docker compose -f compose/compose.base.yaml -f compose/compose.local.yaml up -d"
