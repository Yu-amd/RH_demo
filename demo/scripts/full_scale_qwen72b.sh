#!/bin/bash
# =============================================================================
# Full Scaling Sequence — Qwen2-72B-Instruct-FP8
# 1 instance → 2 → 4 → 8, with load tests between each act
# Run this after rhaiis-primary is already healthy on port 8000
# =============================================================================
set -euo pipefail

MODEL="RedHatAI/Qwen2-72B-Instruct-FP8"
SERVED_NAME="Qwen2-72B-Instruct-FP8"
IMAGE="registry.redhat.io/rhaiis/vllm-rocm-rhel9:3.2.5"
CACHE="/root/RH_demo/rhaiis-cache"
LOCUST="/root/RH_demo/demo/loadtest/03_loadtest.py"
LOCUST_BIN="/root/RH_demo/.venv-locust/bin/locust"
VIDEO_GID=$(getent group video | cut -d: -f3)
RENDER_GID=$(getent group render | cut -d: -f3)

# Ensure HF_TOKEN is set
if [ -z "${HF_TOKEN:-}" ] && [ -n "${HUGGING_FACE_HUB_TOKEN:-}" ]; then
  export HF_TOKEN="$HUGGING_FACE_HUB_TOKEN"
fi
if [ -z "${HF_TOKEN:-}" ]; then echo "ERROR: HF_TOKEN not set" >&2; exit 1; fi

# ── Helpers ──────────────────────────────────────────────────────────────────

replica_gpu_for_port() {
  # Primary is expected on GPU0; spread replicas across GPUs 1-7.
  case "$1" in
    8001) echo 1 ;;
    8002) echo 2 ;;
    8003) echo 3 ;;
    8004) echo 4 ;;
    8005) echo 5 ;;
    8006) echo 6 ;;
    8007) echo 7 ;;
    *) echo "ERROR: no GPU mapping for port $1" >&2; exit 1 ;;
  esac
}

run_replica() {
  local name=$1 port=$2
  echo "  Starting $name on port $port..."
  podman rm -f "$name" >/dev/null 2>&1 || true
  podman run -d --name "$name" \
    --security-opt=label=disable \
    --device=/dev/kfd --device=/dev/dri \
    --group-add "$VIDEO_GID" --group-add "$RENDER_GID" \
    --shm-size=8GB --network=host \
    -e "CUDA_VISIBLE_DEVICES=$(replica_gpu_for_port "$port")" \
    -e HUGGING_FACE_HUB_TOKEN="$HF_TOKEN" \
    -e HF_HUB_OFFLINE=0 \
    -v "$CACHE":/opt/app-root/src/.cache \
    "$IMAGE" \
    --model "$MODEL" \
    --port "$port" --host 0.0.0.0 \
    --dtype auto \
    --max-model-len 8192 \
    --gpu-memory-utilization 0.85 \
    --served-model-name "$SERVED_NAME"
}

ensure_inference_router() {
  if docker ps -q --filter "name=inference-router" | grep -q .; then
    return 0
  fi

  echo "  inference-router not running — creating it (host network + bind-mounted nginx.conf)"
  # Start with a minimal single-backend config; update_nginx will rewrite /tmp/nginx-inference.conf later.
  cat > /tmp/nginx-inference.conf <<'NGINX'
events { worker_connections 1024; }

http {
  upstream mistral_backend {
    least_conn;
    server 127.0.0.1:8000;
  }

  server {
    listen 9000;

    location /v1/mistral/ {
      proxy_pass http://mistral_backend/v1/;
      proxy_set_header Host $host;
      proxy_read_timeout 120s;
    }

    location / {
      proxy_pass http://mistral_backend;
      proxy_set_header Host $host;
      proxy_read_timeout 120s;
    }
  }
}
NGINX

  docker rm -f inference-router >/dev/null 2>&1 || true
  docker run -d \
    --name inference-router \
    --network=host \
    -v /tmp/nginx-inference.conf:/etc/nginx/nginx.conf:ro \
    nginx:alpine
}

wait_healthy() {
  local port=$1
  printf "  Waiting for port $port"
  for i in $(seq 1 120); do
    code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/health" || true)
    if [ "$code" = "200" ]; then echo " UP"; return 0; fi
    sleep 5; printf "."
  done
  echo " TIMEOUT" >&2; return 1
}

update_nginx() {
  local ports=("$@")
  ensure_inference_router

  {
    echo "events { worker_connections 1024; }"
    echo
    echo "http {"
    echo "  upstream mistral_backend {"
    echo "    least_conn;"
    for p in "${ports[@]}"; do
      echo "    server 127.0.0.1:${p};"
    done
    echo "  }"
    echo
    echo "  server {"
    echo "    listen 9000;"
    echo "    location /v1/mistral/ {"
    echo "      proxy_pass http://mistral_backend/v1/;"
    echo "      proxy_set_header Host \$host;"
    echo "      proxy_read_timeout 120s;"
    echo "    }"
    echo "    location / {"
    echo "      proxy_pass http://mistral_backend;"
    echo "      proxy_set_header Host \$host;"
    echo "      proxy_read_timeout 120s;"
    echo "    }"
    echo "  }"
    echo "}"
  } > /tmp/nginx-inference.conf

  docker exec inference-router nginx -t
  docker exec inference-router nginx -s reload
  echo "  nginx updated with ${#ports[@]} backend(s): ${ports[*]}"
}

add_prometheus_job() {
  local name=$1 port=$2 label=$3
  local cfg="/root/RH_demo/demo/grafana/prometheus.yml"
  if ! docker ps -q --filter "name=prometheus" | grep -q .; then
    echo "  WARNING: prometheus container not running — skipping reload for job '$name'" >&2
    return 0
  fi
  if grep -q "job_name: '$name'" "$cfg" 2>/dev/null; then
    echo "  Prometheus: job '$name' already present — skipping"
  else
    cat >> "$cfg" << EOF

  - job_name: '$name'
    static_configs:
      - targets: ['host.docker.internal:$port']
    metrics_path: /metrics
    relabel_configs:
      - source_labels: [__address__]
        target_label: instance
        replacement: '$label'
EOF
    echo "  Prometheus: added job '$name'"
  fi
  curl -s -S -X POST http://127.0.0.1:9090/-/reload
}

run_load_test() {
  local users=$1 label=$2
  local spawn_rate=$(( users / 10 ))
  if [ "$spawn_rate" -lt 1 ]; then spawn_rate=1; fi
  echo ""
  echo "=============================="
  echo " LOAD TEST — $label"
  echo " users=$users spawn-rate=$spawn_rate run-time=3m"
  echo "=============================="
  # Locust reads model name from LOCUST_MODEL (see demo/loadtest/03_loadtest.py).
  LOCUST_MODEL="$SERVED_NAME" "$LOCUST_BIN" -f "$LOCUST" --headless \
    --host http://localhost:9000/v1/mistral \
    --users "$users" \
    --spawn-rate "$spawn_rate" \
    --run-time 3m \
    --only-summary \
    2>&1
}

# ── Pre-flight: confirm primary is healthy ────────────────────────────────────
echo ""
echo "=== PRE-FLIGHT: confirming rhaiis-primary healthy ==="
code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8000/health || true)
if [ "$code" != "200" ]; then
  echo "ERROR: rhaiis-primary is not healthy (http=$code). Aborting." >&2
  exit 1
fi
echo "  Port 8000: UP"

# ── ACT 1: 1 instance, 50 users ──────────────────────────────────────────────
echo ""
echo "=== ACT 1: 1 instance ==="
update_nginx 8000
sleep 10
run_load_test 50 "1 instance / 50 users"

# ── ACT 2: 2 instances, 50 users ─────────────────────────────────────────────
echo ""
echo "=== ACT 2: Adding replica → 2 instances ==="
run_replica rhaiis-replica 8001
wait_healthy 8001
add_prometheus_job vllm-replica 8001 qwen-replica
update_nginx 8000 8001
sleep 10
run_load_test 50 "2 instances / 50 users"

# ── ACT 3: 4 instances, 100 users ────────────────────────────────────────────
echo ""
echo "=== ACT 3: Adding 2 more → 4 instances ==="
run_replica rhaiis-replica2 8002
run_replica rhaiis-replica3 8003
wait_healthy 8002
wait_healthy 8003
add_prometheus_job vllm-replica2 8002 qwen-replica2
add_prometheus_job vllm-replica3 8003 qwen-replica3
update_nginx 8000 8001 8002 8003
sleep 10
run_load_test 100 "4 instances / 100 users"

# ── ACT 4: 8 instances, 200 users ────────────────────────────────────────────
echo ""
echo "=== ACT 4: Adding 4 more → 8 instances ==="
run_replica rhaiis-replica4 8004
run_replica rhaiis-replica5 8005
run_replica rhaiis-replica6 8006
run_replica rhaiis-replica7 8007
wait_healthy 8004
wait_healthy 8005
wait_healthy 8006
wait_healthy 8007
add_prometheus_job vllm-replica4 8004 qwen-replica4
add_prometheus_job vllm-replica5 8005 qwen-replica5
add_prometheus_job vllm-replica6 8006 qwen-replica6
add_prometheus_job vllm-replica7 8007 qwen-replica7
update_nginx 8000 8001 8002 8003 8004 8005 8006 8007
sleep 10
run_load_test 200 "8 instances / 200 users"

# ── Summary ───────────────────────────────────────────────────────────────────
echo ""
echo "=============================="
echo " SCALING SEQUENCE COMPLETE"
echo "=============================="
echo ""
echo "--- podman ps ---"
podman ps --format "table {{.Names}}\t{{.Status}}"
echo ""
echo "--- health check all ports ---"
for port in 8000 8001 8002 8003 8004 8005 8006 8007; do
  code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/health" || true)
  echo "  Port $port: $code"
done
