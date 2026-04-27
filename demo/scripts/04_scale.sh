#!/bin/bash
# =============================================================================
# ACT 4 — Scale-Out + Multi-Model Routing
# Adds a second vLLM instance (Llama-3-8B) and an nginx router
# Shows inference server routing by model capability
# =============================================================================
set -e

RED='\033[0;31m'; GREEN='\033[0;32m'; CYAN='\033[0;36m'; YELLOW='\033[1;33m'; NC='\033[0m'
banner() { echo -e "\n${CYAN}══════════════════════════════════════════${NC}"; echo -e "${CYAN}  $1${NC}"; echo -e "${CYAN}══════════════════════════════════════════${NC}\n"; }
ok()     { echo -e "  ${GREEN}✓${NC}  $1"; }

VLLM_IMAGE="rocm/vllm-dev:20250106"
HF_CACHE="${HF_CACHE:-/root/.cache/huggingface}"
DEMO_DIR="$(cd "$(dirname "$0")/.." && pwd)"

banner "ACT 4 — Scale-Out + Multi-Model Routing"

# ── Step 1: Second vLLM replica (same model, different port = horizontal scale) ──
banner "Step 1/3: Adding Mistral-7B replica on port 8001"

if docker ps -q --filter "name=vllm-replica" | grep -q .; then
  echo "  Replica already running"
else
  docker run -d \
    --name vllm-replica \
    --device /dev/kfd \
    --device /dev/dri \
    --group-add video \
    --group-add render \
    --ipc=host \
    --network=host \
    --shm-size=16g \
    -v "$HF_CACHE":/root/.cache/huggingface \
    -e HF_TOKEN="$HF_TOKEN" \
    -e HUGGING_FACE_HUB_TOKEN="$HF_TOKEN" \
    -e VLLM_ROCM_USE_AITER=1 \
    -e VLLM_USE_AITER_UNIFIED_ATTENTION=1 \
    -e VLLM_ROCM_USE_AITER_MHA=0 \
    "$VLLM_IMAGE" \
    python -m vllm.entrypoints.openai.api_server \
      --model mistralai/Mistral-7B-Instruct-v0.3 \
      --port 8001 \
      --host 0.0.0.0 \
      --dtype float16 \
      --max-model-len 8192 \
      --gpu-memory-utilization 0.85 \
      --enable-chunked-prefill \
      --served-model-name "Mistral-7B-Instruct-v0.3" \
      --uvicorn-log-level warning
  ok "Replica container started (loading in background)"
fi

# ── Step 2: Second model — Llama-3-8B on port 8002 ───────────────────────────
banner "Step 2/3: Adding Llama-3-8B on port 8002"

if docker ps -q --filter "name=vllm-llama" | grep -q .; then
  echo "  Llama instance already running"
else
  docker run -d \
    --name vllm-llama \
    --device /dev/kfd \
    --device /dev/dri \
    --group-add video \
    --group-add render \
    --ipc=host \
    --network=host \
    --shm-size=16g \
    -v "$HF_CACHE":/root/.cache/huggingface \
    -e HF_TOKEN="$HF_TOKEN" \
    -e HUGGING_FACE_HUB_TOKEN="$HF_TOKEN" \
    -e VLLM_ROCM_USE_AITER=1 \
    -e VLLM_USE_AITER_UNIFIED_ATTENTION=1 \
    -e VLLM_ROCM_USE_AITER_MHA=0 \
    "$VLLM_IMAGE" \
    python -m vllm.entrypoints.openai.api_server \
      --model meta-llama/Meta-Llama-3-8B-Instruct \
      --port 8002 \
      --host 0.0.0.0 \
      --dtype float16 \
      --max-model-len 8192 \
      --gpu-memory-utilization 0.85 \
      --enable-chunked-prefill \
      --served-model-name "Meta-Llama-3-8B-Instruct" \
      --uvicorn-log-level warning
  ok "Llama-3-8B container started (loading in background)"
fi

# ── Step 3: nginx router ──────────────────────────────────────────────────────
banner "Step 3/3: Starting inference router (nginx)"

cat > /tmp/nginx-inference.conf << 'NGINX'
events { worker_connections 1024; }

http {
  # Upstream: Mistral replicas (load-balanced round-robin)
  upstream mistral_backend {
    least_conn;
    server 127.0.0.1:8000;
    server 127.0.0.1:8001;
  }

  # Upstream: Llama-3
  upstream llama_backend {
    server 127.0.0.1:8002;
  }

  # Unified inference gateway on port 9000
  server {
    listen 9000;

    # Route by model name in URL or body
    # /v1/models/Mistral* → mistral_backend
    # /v1/models/Llama*   → llama_backend
    # Default             → mistral_backend (primary)

    location /v1/mistral/ {
      proxy_pass http://mistral_backend/v1/;
      proxy_set_header Host $host;
      proxy_read_timeout 120s;
    }

    location /v1/llama/ {
      proxy_pass http://llama_backend/v1/;
      proxy_set_header Host $host;
      proxy_read_timeout 120s;
    }

    # Default route → load-balanced Mistral
    location / {
      proxy_pass http://mistral_backend;
      proxy_set_header Host $host;
      proxy_read_timeout 120s;
    }
  }
}
NGINX

if docker ps -q --filter "name=inference-router" | grep -q .; then
  docker stop inference-router && docker rm inference-router
fi

docker run -d \
  --name inference-router \
  --network=host \
  -v /tmp/nginx-inference.conf:/etc/nginx/nginx.conf:ro \
  nginx:alpine

ok "Inference router live on port 9000"

# ── Wait and verify ───────────────────────────────────────────────────────────
banner "Waiting for all instances to be healthy..."

wait_for() {
  local name=$1; local port=$2; local max=300; local elapsed=0
  printf "  $name (port $port)"
  while ! curl -sf "http://localhost:$port/health" &>/dev/null; do
    sleep 5; elapsed=$((elapsed+5)); printf "."
    if [ $elapsed -ge $max ]; then echo " TIMEOUT"; return 1; fi
  done
  echo " ✓"
}

wait_for "vllm-primary" 8000
wait_for "vllm-replica" 8001
wait_for "vllm-llama"   8002

banner "✓ Multi-Model Stack — Live"

echo "  ┌─────────────────────────────────────────────────────┐"
echo "  │  Inference Router  :9000  (nginx round-robin)        │"
echo "  │   ├── Mistral-7B   :8000  (primary replica)          │"
echo "  │   ├── Mistral-7B   :8001  (scale-out replica)        │"
echo "  │   └── Llama-3-8B   :8002  (second model)             │"
echo "  └─────────────────────────────────────────────────────┘"
echo ""

# Demo curl — route to Mistral via router
echo -e "${CYAN}Testing router → Mistral:${NC}"
curl -s http://localhost:9000/v1/mistral/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model":"Mistral-7B-Instruct-v0.3","messages":[{"role":"user","content":"Name one benefit of multi-model inference routing."}],"max_tokens":60}' \
  | python3 -c "import sys,json; r=json.load(sys.stdin); print(' ', r['choices'][0]['message']['content'])"

echo ""
echo -e "${CYAN}Testing router → Llama-3:${NC}"
curl -s http://localhost:9000/v1/llama/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model":"Meta-Llama-3-8B-Instruct","messages":[{"role":"user","content":"Name one benefit of AMD ROCm over proprietary GPU stacks."}],"max_tokens":60}' \
  | python3 -c "import sys,json; r=json.load(sys.stdin); print(' ', r['choices'][0]['message']['content'])"

echo ""
ok "Scale-out complete. All SLOs should be restored in Grafana."
echo -e "  Grafana: http://$(hostname -I | awk '{print $1}'):3000"
