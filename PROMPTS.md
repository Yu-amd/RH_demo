# Reusable Prompts

## Full monitoring setup from scratch

```text
Starting from scratch on this machine, fully set up and verify the MI300X monitoring stack exactly as documented in `/root/RH_demo/demo/grafana/RUNBOOK.md`.

Please:
1) Read and follow that runbook first.
2) Execute all required commands end-to-end (don’t stop at planning).
3) Ensure Grafana is reachable on port 3000 and Prometheus on 9090.
4) Ensure boot-time auto-start is configured and enabled via systemd.
5) Report final status with pass/fail for ROCm visibility, Docker, Grafana, Prometheus, and auto-start.
6) If anything differs from the runbook, update `demo/grafana/RUNBOOK.md` with the corrected steps.
```

## Podman login + RHAIS image pull

```text
On the droplet, check Podman and make sure the RHAIS ROCm image is available.

Please:
1) Run `podman --version`. If Podman is missing, install with `apt-get update && apt-get install -y podman`.
2) Run `podman login registry.redhat.io`. If login requires credentials, ask me for username/password (or token) and then continue.
3) Pull `registry.redhat.io/rhaiis/vllm-rocm-rhel9:3.2.5` with Podman.
4) Verify with `podman images` and show the output line(s) for that image.
5) Report final status (login, pull, image present) as pass/fail.
```

## RHAIIS server startup with GPU group fix

```text
On the droplet, bring up RHAIIS vLLM on port 8000 from scratch, including the Podman GPU group fix we previously needed.

Please:
1) Read and follow `/root/RH_demo/demo/grafana/RUNBOOK.md` first (especially "RHAIIS Podman Bring-Up (MI300X)").
2) Ensure Podman is installed, logged in to `registry.redhat.io`, and image `registry.redhat.io/rhaiis/vllm-rocm-rhel9:3.2.5` is present.
3) Ensure `HF_TOKEN` is set in the shell (ask me if missing).
4) Prepare `/root/RH_demo/rhaiis-cache`.
5) Add root to `video` and `render`, fetch numeric GIDs via `getent`, remove old `rhaiis-primary`, and validate GPU visibility using:
   - `podman run ... --group-add <video-GID> --group-add <render-GID> ... amd-smi static -a`
6) Confirm `MARKET_NAME` shows MI300X before starting the server.
7) Start `rhaiis-primary` with explicit numeric group IDs, tail logs until ready on port 8000, poll `/health` until HTTP 200, then run:
   - `POST /v1/chat/completions` for model `Mistral-7B-Instruct-v0.3`
8) Show command outputs for `amd-smi`, readiness logs, health status, and full chat completion response.
9) If anything differs from the runbook, update the runbook with corrected steps.
```

## RHAIIS smoke + load test (with locust venv fallback)

```text
On the droplet, validate the live RHAIIS endpoint and run the 3-minute load test.

Please:
1) Read `/root/RH_demo/demo/grafana/RUNBOOK.md` first and follow the "Load test and smoke test results pattern" section.
2) Send this smoke request and show the full JSON response:
   curl -s http://localhost:8000/v1/chat/completions -H 'Content-Type: application/json' -d '{"model":"Mistral-7B-Instruct-v0.3","messages":[{"role":"user","content":"In one sentence, what is AMD ROCm?"}],"max_tokens":60}'
3) Install/use Locust. If system pip/locust is broken, use:
   - `apt-get install -y python3.12-venv`
   - venv at `/root/RH_demo/.venv-locust`
   - install locust in that venv
4) Run:
   /root/RH_demo/.venv-locust/bin/locust -f /root/RH_demo/demo/loadtest/03_loadtest.py --headless --host http://localhost:8000 --users 50 --spawn-rate 5 --run-time 3m --only-summary
5) Show the complete summary table output and call out req count, failure count, and aggregate req/s.
6) If any command path differs from docs, update the runbook and this prompt doc.
```

## Grafana dashboard UID mismatch fix

```text
On the droplet, fix Grafana when a provisioned dashboard loads but panels show no data due to datasource UID mismatch.

Please:
1) Inspect Grafana mounts:
   - `docker inspect grafana | python3 -m json.tool | grep -A3 'Mounts\|Source\|Destination'`
2) Fetch the real Prometheus datasource UID:
   - `curl -s http://admin:admin@localhost:3000/api/datasources | python3 -m json.tool | grep -E 'uid|name|type'`
3) Replace all `"uid": "prometheus"` entries in `/root/RH_demo/demo/grafana/dashboards/vllm_demo.json` with the real UID and write `/tmp/vllm_demo_fixed.json`.
4) Because this dashboard is provisioned, do NOT rely on API import overwrite; replace the file directly:
   - `cp /tmp/vllm_demo_fixed.json /root/RH_demo/demo/grafana/dashboards/vllm_demo.json`
   - `docker restart grafana`
5) Validate metrics and target health:
   - `curl -s http://localhost:8000/metrics | head -20`
   - `curl -s http://localhost:9090/api/v1/targets | python3 -m json.tool | grep -E 'health|lastError|scrapeUrl|job'`
6) Show all command outputs and final pass/fail status.
7) If anything differs from the runbook or this prompt, update docs.
```

## Full scaling sequence (Grafana Last 5m + unattended)

```text
(AI/Copilot: do the Grafana part manually in the browser; I can’t click Grafana UI from the agent runtime.)

1) In Grafana (http://localhost:3000), open the vLLM demo dashboard, set the time range to “Last 5 minutes”, and start your screen recording (OBS/Zoom/etc).
2) On the droplet, save the following as a file (e.g. /root/RH_demo/demo/scripts/full_scale_sequence.sh), chmod +x, and run it.
3) The script must stream all output to the terminal (set -euo pipefail, no silent failures). Show everything it prints, including each Locust summary.

Note: the block below is a corrected version of the “single script” idea:
- valid bash (not `bash#!/bin/bash`)
- nginx is updated by rewriting `/tmp/nginx-inference.conf` (bind-mounted ro into the container) + `nginx -t` + reload (no `docker cp` to `/etc/nginx/nginx.conf` needed)
- Prometheus jobs are only appended if missing (prevents duplicate `job_name` blocks on reruns)
- `HF_TOKEN` is bridged to `HUGGING_FACE_HUB_TOKEN` for the RHAIS image
- each replica is pinned to a different GPU using `CUDA_VISIBLE_DEVICES` to avoid multiple large models piling onto GPU0
- Locust uses `/root/RH_demo/.venv-locust/bin/locust` (system locust is unreliable on this host) and the repo locustfile contains router path fixes for `http://localhost:9000/v1/mistral`

```

```bash
#!/bin/bash
set -euo pipefail

# Bridge HF token to what the RHAIS image expects
if [[ -n "${HF_TOKEN:-}" && -z "${HUGGING_FACE_HUB_TOKEN:-}" ]]; then
  export HUGGING_FACE_HUB_TOKEN="$HF_TOKEN"
fi
if [[ -z "${HUGGING_FACE_HUB_TOKEN:-}" ]]; then
  echo "ERROR: HF_TOKEN / HUGGING_FACE_HUB_TOKEN not set" >&2
  exit 1
fi

VIDEO_GID="$(getent group video | cut -d: -f3)"
RENDER_GID="$(getent group render | cut -d: -f3)"
IMAGE="registry.redhat.io/rhaiis/vllm-rocm-rhel9:3.2.5"
CACHE="/root/RH_demo/rhaiis-cache"
LOCUST="/root/RH_demo/demo/loadtest/03_loadtest.py"
LOCUST_BIN="/root/RH_demo/.venv-locust/bin/locust"
PROMFILE="/root/RH_demo/demo/grafana/prometheus.yml"

replica_gpu_for_port() {
  # Keep primary on GPU0; spread replicas across free GPUs. (Adjust if your host layout differs.)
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
  local name="$1" port="$2"
  local gpu
  gpu="$(replica_gpu_for_port "$port")"

  podman rm -f "$name" >/dev/null 2>&1 || true
  podman run -d --name "$name" \
    --security-opt=label=disable \
    --device=/dev/kfd --device=/dev/dri \
    --group-add "$VIDEO_GID" --group-add "$RENDER_GID" \
    --shm-size=8GB --network=host \
    -e "CUDA_VISIBLE_DEVICES=${gpu}" \
    -e "HUGGING_FACE_HUB_TOKEN=${HUGGING_FACE_HUB_TOKEN}" \
    -e HF_HUB_OFFLINE=0 \
    -v "${CACHE}:/opt/app-root/src/.cache" \
    "$IMAGE" \
    --model mistralai/Mistral-7B-Instruct-v0.3 \
    --port "$port" --host 0.0.0.0 --dtype float16 \
    --max-model-len 8192 --gpu-memory-utilization 0.85 \
    --served-model-name Mistral-7B-Instruct-v0.3
}

wait_healthy() {
  local port="$1"
  printf "  Waiting for :%s" "$port"
  until curl -sf --max-time 2 "http://127.0.0.1:${port}/health" >/dev/null; do
    sleep 5
    printf "."
  done
  echo " UP"
}

update_nginx() {
  local -a ports=("$@")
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
}

prometheus_has_job() {
  local job="$1"
  grep -qE "^[[:space:]]*-[[:space:]]*job_name:[[:space:]]*'${job}'" "$PROMFILE"
}

add_prometheus_job() {
  local name="$1" port="$2" label="$3"
  if prometheus_has_job "$name"; then
    echo "Prometheus: job '$name' already present — skipping append"
  else
    cat >> "$PROMFILE" <<EOF

  - job_name: '$name'
    static_configs:
      - targets: ['host.docker.internal:$port']
    metrics_path: /metrics
    relabel_configs:
      - source_labels: [__address__]
        target_label: instance
        replacement: '$label'
EOF
  fi
  curl -s -S -X POST http://127.0.0.1:9090/-/reload
}

run_load_test() {
  local users="$1"
  local label="$2"
  local sr=$(( users / 10 ))
  if [[ "$sr" -lt 1 ]]; then sr=1; fi

  echo ""
  echo "=============================="
  echo "LOAD TEST — ${label} (users=${users}, spawn-rate=${sr})"
  echo "=============================="
  "$LOCUST_BIN" -f "$LOCUST" --headless \
    --host "http://127.0.0.1:9000/v1/mistral" \
    --users "$users" --spawn-rate "$sr" \
    --run-time 3m --only-summary
}

# ── ACT 1: 1 instance, 50 users ───────────────────────────────────────────
echo ""
echo "=== ACT 1: nginx → primary only; load test 50 users ==="
update_nginx 8000
sleep 10
run_load_test 50 "1 instance / 50 users"

# ── ACT 2: 2 instances, 50 users ───────────────────────────────────────────
echo ""
echo "=== ACT 2: add :8001 replica; Prometheus + nginx; load test 50 users ==="
run_replica rhaiis-replica 8001
wait_healthy 8001
add_prometheus_job vllm-replica 8001 mistral-replica
update_nginx 8000 8001
sleep 10
run_load_test 50 "2 instances / 50 users"

# ── ACT 3: 4 instances, 100 users ─────────────────────────────────────────
echo ""
echo "=== ACT 3: add :8002-:8003; Prometheus + nginx; load test 100 users ==="
run_replica rhaiis-replica2 8002
run_replica rhaiis-replica3 8003
wait_healthy 8002
wait_healthy 8003
add_prometheus_job vllm-replica2 8002 mistral-replica2
add_prometheus_job vllm-replica3 8003 mistral-replica3
update_nginx 8000 8001 8002 8003
sleep 10
run_load_test 100 "4 instances / 100 users"

# ── ACT 4: 8 instances, 200 users ─────────────────────────────────────────
echo ""
echo "=== ACT 4: add :8004-:8007; Prometheus + nginx; load test 200 users ==="
run_replica rhaiis-replica4 8004
run_replica rhaiis-replica5 8005
run_replica rhaiis-replica6 8006
run_replica rhaiis-replica7 8007
wait_healthy 8004
wait_healthy 8005
wait_healthy 8006
wait_healthy 8007
add_prometheus_job vllm-replica4 8004 mistral-replica4
add_prometheus_job vllm-replica5 8005 mistral-replica5
add_prometheus_job vllm-replica6 8006 mistral-replica6
add_prometheus_job vllm-replica7 8007 mistral-replica7
update_nginx 8000 8001 8002 8003 8004 8005 8006 8007
sleep 10
run_load_test 200 "8 instances / 200 users"

echo ""
echo "=============================="
echo "SCALING SEQUENCE COMPLETE"
echo "=============================="
podman ps --format "table {{.Names}}\t{{.Status}}"
```

## Recording workflow prompts (Qwen2-72B)

### 1) Restart monitoring and rebuild Prometheus targets

```text
On the droplet, run the following in order:
Step 1 — Restart Prometheus and Grafana:
cd /root/RH_demo/demo/grafana && docker compose up -d
docker ps --filter name=prometheus --filter name=grafana --format "table {{.Names}}\t{{.Status}}"

Step 2 — Rebuild prometheus.yml from scratch with all 8 instances:
cat > /root/RH_demo/demo/grafana/prometheus.yml << 'EOF'
global:
  scrape_interval: 5s
  evaluation_interval: 5s

scrape_configs:
  - job_name: 'vllm-primary'
    static_configs:
      - targets: ['host.docker.internal:8000']
    metrics_path: /metrics
    relabel_configs:
      - source_labels: [__address__]
        target_label: instance
        replacement: 'qwen-primary'

  - job_name: 'vllm-replica'
    static_configs:
      - targets: ['host.docker.internal:8001']
    metrics_path: /metrics
    relabel_configs:
      - source_labels: [__address__]
        target_label: instance
        replacement: 'qwen-replica'

  - job_name: 'vllm-replica2'
    static_configs:
      - targets: ['host.docker.internal:8002']
    metrics_path: /metrics
    relabel_configs:
      - source_labels: [__address__]
        target_label: instance
        replacement: 'qwen-replica2'

  - job_name: 'vllm-replica3'
    static_configs:
      - targets: ['host.docker.internal:8003']
    metrics_path: /metrics
    relabel_configs:
      - source_labels: [__address__]
        target_label: instance
        replacement: 'qwen-replica3'

  - job_name: 'vllm-replica4'
    static_configs:
      - targets: ['host.docker.internal:8004']
    metrics_path: /metrics
    relabel_configs:
      - source_labels: [__address__]
        target_label: instance
        replacement: 'qwen-replica4'

  - job_name: 'vllm-replica5'
    static_configs:
      - targets: ['host.docker.internal:8005']
    metrics_path: /metrics
    relabel_configs:
      - source_labels: [__address__]
        target_label: instance
        replacement: 'qwen-replica5'

  - job_name: 'vllm-replica6'
    static_configs:
      - targets: ['host.docker.internal:8006']
    metrics_path: /metrics
    relabel_configs:
      - source_labels: [__address__]
        target_label: instance
        replacement: 'qwen-replica6'

  - job_name: 'vllm-replica7'
    static_configs:
      - targets: ['host.docker.internal:8007']
    metrics_path: /metrics
    relabel_configs:
      - source_labels: [__address__]
        target_label: instance
        replacement: 'qwen-replica7'
EOF

Step 3 — Reload Prometheus config:
curl -s -X POST http://localhost:9090/-/reload && echo "Prometheus reloaded"

Step 4 — Verify all 8 targets are up:
sleep 10
curl -s http://localhost:9090/api/v1/targets | python3 -m json.tool | grep -E 'health|instance|job' | grep -v '"__'

Step 5 — Check dashboard UID response:
curl -s http://admin:admin@localhost:3000/api/dashboards/uid/vllm-demo-001 | python3 -m json.tool | grep -E 'title|uid|message'
Show me the output of all 5 steps.
```

### 2) Reset back to one instance (clean recording start)

```text
Reset to single instance for recording:
podman stop rhaiis-replica rhaiis-replica2 rhaiis-replica3 rhaiis-replica4 rhaiis-replica5 rhaiis-replica6 rhaiis-replica7
podman rm rhaiis-replica rhaiis-replica2 rhaiis-replica3 rhaiis-replica4 rhaiis-replica5 rhaiis-replica6 rhaiis-replica7
curl -sf http://localhost:8000/health && echo "primary UP"
```

### 3) Run the full scale demo and stream full output

```text
bash /root/RH_demo/demo/scripts/full_scale_qwen72b.sh
Show me the full output as it runs.
```

### 4) Restart Grafana and verify dashboard before recording

```text
Restart Grafana and confirm dashboard:
cd /root/RH_demo/demo/grafana && docker compose restart grafana
sleep 10
curl -s http://admin:admin@localhost:3000/api/dashboards/uid/vllm-demo-001 | python3 -m json.tool | grep -E 'title|uid|message'
Then open http://<DROPLET_IP>:3000 and confirm the dashboard shows live data from all 8 instances. Set time range to Last 15 minutes.
```
