#!/bin/bash
# =============================================================================
# ACT 1 — Environment Validation
# Run this immediately after SSHing into the MI300X GPU Droplet
# =============================================================================
set -e

RED='\033[0;31m'; GREEN='\033[0;32m'; CYAN='\033[0;36m'; YELLOW='\033[1;33m'; NC='\033[0m'

banner() { echo -e "\n${CYAN}══════════════════════════════════════════${NC}"; echo -e "${CYAN}  $1${NC}"; echo -e "${CYAN}══════════════════════════════════════════${NC}\n"; }
ok()     { echo -e "  ${GREEN}✓${NC}  $1"; }
warn()   { echo -e "  ${YELLOW}⚠${NC}  $1"; }
fail()   { echo -e "  ${RED}✗${NC}  $1"; exit 1; }

banner "AMD MI300X — Environment Check"

# ── GPU ───────────────────────────────────────────────────────────────────────
banner "1/5  ROCm + GPU"
if ! command -v rocm-smi &>/dev/null; then fail "rocm-smi not found — is this a GPU Droplet?"; fi
rocm-smi --showproductname
rocm-smi --showmeminfo vram | grep -E "VRAM|Used|Free"
ok "ROCm detected"

ROCM_VER=$(rocm-smi --version 2>/dev/null | head -1 || echo "unknown")
ok "ROCm version: $ROCM_VER"

# ── Docker ────────────────────────────────────────────────────────────────────
banner "2/5  Docker"
if ! command -v docker &>/dev/null; then
  warn "Docker not found — installing..."
  curl -fsSL https://get.docker.com | sh
  systemctl enable --now docker
fi
docker --version && ok "Docker ready"

# ── vLLM ROCm image ───────────────────────────────────────────────────────────
banner "3/5  vLLM ROCm Docker Image"
VLLM_IMAGE="rocm/vllm-dev:20250106"
if docker image inspect "$VLLM_IMAGE" &>/dev/null; then
  ok "vLLM image already pulled"
else
  echo "Pulling vLLM ROCm image (this takes ~5 min first time)..."
  docker pull "$VLLM_IMAGE"
  ok "vLLM image ready"
fi

# ── HuggingFace token ─────────────────────────────────────────────────────────
banner "4/5  HuggingFace Auth"
if [ -z "$HF_TOKEN" ]; then
  warn "HF_TOKEN not set. Mistral-7B requires it."
  echo -e "  Set it with: ${YELLOW}export HF_TOKEN=hf_your_token_here${NC}"
  echo -e "  Then re-run this script."
  echo ""
  read -p "  Enter HF token now (or press Enter to skip): " token
  if [ -n "$token" ]; then
    export HF_TOKEN="$token"
    echo "export HF_TOKEN=$token" >> ~/.bashrc
    ok "HF_TOKEN saved to ~/.bashrc"
  else
    warn "Skipping — you must set HF_TOKEN before Act 2"
  fi
else
  ok "HF_TOKEN is set"
fi

# ── Monitoring stack ──────────────────────────────────────────────────────────
banner "5/5  Monitoring Stack (Prometheus + Grafana)"
COMPOSE_FILE="/home/claude/demo/grafana/docker-compose.yml"
if [ -f "$COMPOSE_FILE" ]; then
  cd "$(dirname "$COMPOSE_FILE")"
  docker compose up -d
  ok "Prometheus running on :9090"
  ok "Grafana running on :3000  (admin / admin)"
  ok "vLLM metrics will appear after Act 2"
else
  warn "docker-compose.yml not found at $COMPOSE_FILE — copy demo files first"
fi

banner "✓ Environment Ready"
echo -e "  GPU:        AMD Instinct MI300X (192GB HBM3)"
echo -e "  ROCm:       $ROCM_VER"
echo -e "  vLLM image: $VLLM_IMAGE"
echo -e "  Grafana:    http://$(hostname -I | awk '{print $1}'):3000"
echo ""
echo -e "  ${GREEN}Next: run  ./02_serve.sh${NC}"
