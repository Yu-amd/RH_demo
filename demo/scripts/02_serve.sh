#!/bin/bash
# =============================================================================
# ACT 2 — Deploy Mistral-7B on vLLM (AMD MI300X / ROCm)
# =============================================================================
set -e

RED='\033[0;31m'; GREEN='\033[0;32m'; CYAN='\033[0;36m'; YELLOW='\033[1;33m'; NC='\033[0m'
banner() { echo -e "\n${CYAN}══════════════════════════════════════════${NC}"; echo -e "${CYAN}  $1${NC}"; echo -e "${CYAN}══════════════════════════════════════════${NC}\n"; }
ok()     { echo -e "  ${GREEN}✓${NC}  $1"; }

MODEL="${1:-mistralai/Mistral-7B-Instruct-v0.3}"
PORT="${2:-8000}"
CONTAINER_NAME="vllm-primary"
VLLM_IMAGE="rocm/vllm-dev:20250106"
HF_CACHE="${HF_CACHE:-/root/.cache/huggingface}"

banner "Deploying $MODEL on port $PORT"

if [ -z "$HF_TOKEN" ]; then
  echo -e "${RED}ERROR: HF_TOKEN is not set. Run: export HF_TOKEN=hf_...${NC}"
  exit 1
fi

# Stop any existing container on this port
if docker ps -q --filter "name=$CONTAINER_NAME" | grep -q .; then
  echo "Stopping existing container $CONTAINER_NAME..."
  docker stop "$CONTAINER_NAME" && docker rm "$CONTAINER_NAME"
fi

mkdir -p "$HF_CACHE"

banner "Starting vLLM (first run downloads model ~15GB — subsequent runs are instant)"

docker run -d \
  --name "$CONTAINER_NAME" \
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
    --model "$MODEL" \
    --port "$PORT" \
    --host 0.0.0.0 \
    --dtype float16 \
    --max-model-len 8192 \
    --gpu-memory-utilization 0.85 \
    --enable-chunked-prefill \
    --max-num-batched-tokens 8192 \
    --served-model-name "$(basename $MODEL)" \
    --uvicorn-log-level warning

ok "Container $CONTAINER_NAME started"
echo ""
echo "  Waiting for model to load (watch progress with: docker logs -f $CONTAINER_NAME)"
echo ""

# Poll until ready
MAX_WAIT=300
ELAPSED=0
printf "  Loading"
while ! curl -sf "http://localhost:$PORT/health" &>/dev/null; do
  sleep 5; ELAPSED=$((ELAPSED+5)); printf "."
  if [ $ELAPSED -ge $MAX_WAIT ]; then
    echo ""
    echo -e "${RED}Timeout waiting for vLLM. Check: docker logs $CONTAINER_NAME${NC}"
    exit 1
  fi
done
echo ""

banner "✓ Model Serving — Live Test"

curl -s http://localhost:$PORT/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d "{
    \"model\": \"$(basename $MODEL)\",
    \"messages\": [{\"role\": \"user\", \"content\": \"In one sentence, what is AMD ROCm?\"}],
    \"max_tokens\": 60
  }" | python3 -c "
import sys, json
r = json.load(sys.stdin)
print('  Response:', r['choices'][0]['message']['content'])
print('  Tokens:  ', r['usage'])
"

echo ""
ok "vLLM endpoint: http://localhost:$PORT/v1"
ok "Metrics:       http://localhost:$PORT/metrics  (scraped by Prometheus)"
ok "Models list:   curl http://localhost:$PORT/v1/models"
echo ""
echo -e "  ${GREEN}Next: open Grafana, then run  ./03_loadtest.sh${NC}"
