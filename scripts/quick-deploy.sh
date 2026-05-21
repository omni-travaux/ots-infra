#!/bin/bash

################################################################################
# OTS ERP Quick Deploy Script
# 
# Simplified deployment script for users who want sensible defaults
# Use this if you don't need detailed control over the deployment process
################################################################################

set -euo pipefail

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$(dirname "$SCRIPT_DIR")")"

# Check if running as root
if [[ $EUID -ne 0 ]]; then
   echo -e "${RED}This script must be run as root${NC}"
   exit 1
fi

echo -e "${BLUE}"
echo "╔════════════════════════════════════════════════════════════╗"
echo "║  OTS ERP Quick Deployment                                 ║"
echo "║  This script will deploy OTS ERP to production             ║"
echo "╚════════════════════════════════════════════════════════════╝"
echo -e "${NC}"

# Check if .env exists
ENV_FILE="$PROJECT_ROOT/infrastructure/compose/.env"
if [[ ! -f "$ENV_FILE" ]]; then
    echo -e "${RED}Error: .env file not found at $ENV_FILE${NC}"
    echo -e "${YELLOW}Please create .env file first with required configuration${NC}"
    exit 1
fi

# Confirm deployment
echo -e "${YELLOW}This will deploy OTS ERP to production.${NC}"
echo ""
read -p "Continue? (yes/no): " confirm

if [[ "$confirm" != "yes" ]]; then
    echo "Deployment cancelled"
    exit 0
fi

# Run the full deployment script
echo -e "${BLUE}Starting deployment...${NC}"
exec "$SCRIPT_DIR/deploy.sh"
