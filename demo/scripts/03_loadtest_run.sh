#!/bin/bash
# =============================================================================
# ACT 3 — Load Test Runner
# Ramps from 1 → 50 concurrent users over 3 minutes, then sustains
# =============================================================================
set -e

GREEN='\033[0;32m'; CYAN='\033[0;36m'; YELLOW='\033[1;33m'; NC='\033[0m'
banner() { echo -e "\n${CYAN}══════════════════════════════════════════${NC}"; echo -e "${CYAN}  $1${NC}"; echo -e "${CYAN}══════════════════════════════════════════${NC}\n"; }

VLLM_HOST="${1:-http://localhost:8000}"
USERS="${2:-50}"
SPAWN_RATE="${3:-5}"
RUN_TIME="${4:-3m}"
RESULTS_DIR="./loadtest_results"

banner "Load Test — ramping to $USERS users @ $SPAWN_RATE/sec for $RUN_TIME"

# Install locust if needed
if ! command -v locust &>/dev/null; then
  echo "Installing locust..."
  pip install locust --quiet
fi

mkdir -p "$RESULTS_DIR"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)

echo -e "  ${YELLOW}Watch Grafana at: http://$(hostname -I | awk '{print $1}'):3000${NC}"
echo -e "  ${YELLOW}Dashboard: 'vLLM Inference — Live Demo'${NC}"
echo ""
echo "  Starting in 3 seconds..."
sleep 3

locust \
  -f "$(dirname "$0")/../loadtest/03_loadtest.py" \
  --headless \
  --host "$VLLM_HOST" \
  --users "$USERS" \
  --spawn-rate "$SPAWN_RATE" \
  --run-time "$RUN_TIME" \
  --csv "$RESULTS_DIR/load_$TIMESTAMP" \
  --html "$RESULTS_DIR/report_$TIMESTAMP.html" \
  --logfile "$RESULTS_DIR/locust_$TIMESTAMP.log" \
  --only-summary

echo ""
echo -e "  ${GREEN}✓ Load test complete${NC}"
echo -e "  Results: $RESULTS_DIR/report_$TIMESTAMP.html"
echo ""
echo -e "  ${GREEN}Next: run  ./04_scale.sh${NC}"
