# Grafana + Prometheus Bring-Up Runbook

This runbook captures the exact steps used to get Grafana working on port `3000` on this host.

## What happened in this setup

- The expected script path `/root/RH_demo/scripts/01_provision_check.sh` did not exist.
- The actual script path was `/root/RH_demo/demo/scripts/01_provision_check.sh`.
- That script can pause at the Hugging Face token prompt before it reaches the monitoring stack section.
- Starting the monitoring stack directly from the compose file worked reliably.

## From-scratch steps

1) Validate ROCm and Docker quickly

```bash
rocm-smi --showproductname
docker info
```

2) Start monitoring stack

```bash
docker compose -f /root/RH_demo/demo/grafana/docker-compose.yml up -d
docker compose -f /root/RH_demo/demo/grafana/docker-compose.yml ps
```

3) Verify Grafana is reachable

```bash
curl -sS -o /tmp/grafana_body.txt -w "%{http_code}\n" http://127.0.0.1:3000/login
ss -ltn '( sport = :3000 )'
```

Expected:

- HTTP status `200` from `/login`
- listener on `0.0.0.0:3000` (and/or `[::]:3000`)

## Boot-time auto-start (systemd)

The stack was wired to start at boot with a host-level unit:

- `/etc/systemd/system/grafana-monitoring-stack.service`

Unit behavior:

- `ExecStart=/usr/bin/docker compose up -d` in `/root/RH_demo/demo/grafana`
- `ExecStop=/usr/bin/docker compose down`
- `WantedBy=multi-user.target`

Enable/verify commands:

```bash
systemctl daemon-reload
systemctl enable --now grafana-monitoring-stack.service
systemctl is-enabled grafana-monitoring-stack.service
systemctl is-active grafana-monitoring-stack.service
systemctl status --no-pager grafana-monitoring-stack.service
```

## Notes / gotchas

- Compose may warn that `version:` is obsolete; this is non-blocking.
- Services in compose also use `restart: unless-stopped`.
- If Grafana does not answer immediately after `up -d`, wait a few seconds and retry the `curl`.

## RHAIIS Podman Bring-Up (MI300X)

This section captures the successful recovery flow used to make the RHAIIS container see MI300X GPUs under Podman.

### 1) Ensure Podman and image are ready

```bash
podman --version
podman login registry.redhat.io
podman pull registry.redhat.io/rhaiis/vllm-rocm-rhel9:3.2.5
podman images | awk 'NR==1 || /rhaiis|vllm-rocm-rhel9|registry.redhat.io/'
```

### 2) Ensure HF token is set

```bash
echo "$HF_TOKEN"
export HF_TOKEN=hf_<your_token_here>
echo 'export HF_TOKEN=hf_<your_token_here>' >> ~/.bashrc
```

### 3) Prepare cache directory

```bash
mkdir -p /root/RH_demo/rhaiis-cache
chmod g+rwX /root/RH_demo/rhaiis-cache
```

### 4) Critical fix: run with numeric group IDs

`--group-add keep-groups` was not sufficient on this host.  
Explicit numeric `video` and `render` GIDs fixed GPU visibility.

```bash
usermod -aG video root
usermod -aG render root
id root
getent group video
getent group render
```

On this host:

- `video` GID = `44`
- `render` GID = `992`

Remove old failed container before retry:

```bash
podman rm -f rhaiis-primary
```

Validate GPU visibility in-container:

```bash
podman run --rm \
  --security-opt=label=disable \
  --device=/dev/kfd \
  --device=/dev/dri \
  --group-add 44 \
  --group-add 992 \
  --entrypoint="" \
  registry.redhat.io/rhaiis/vllm-rocm-rhel9:3.2.5 \
  amd-smi static -a
```

Expected: `MARKET_NAME` populated as `AMD Instinct MI300X VF` for GPUs.

### 5) Start server (after amd-smi confirms MI300X)

```bash
podman run -d \
  --name rhaiis-primary \
  --security-opt=label=disable \
  --device=/dev/kfd \
  --device=/dev/dri \
  --group-add 44 \
  --group-add 992 \
  --shm-size=8GB \
  --network=host \
  -e HUGGING_FACE_HUB_TOKEN=$HF_TOKEN \
  -e HF_HUB_OFFLINE=0 \
  -v /root/RH_demo/rhaiis-cache:/opt/app-root/src/.cache \
  registry.redhat.io/rhaiis/vllm-rocm-rhel9:3.2.5 \
  --model mistralai/Mistral-7B-Instruct-v0.3 \
  --port 8000 \
  --host 0.0.0.0 \
  --dtype float16 \
  --max-model-len 8192 \
  --gpu-memory-utilization 0.85 \
  --served-model-name Mistral-7B-Instruct-v0.3
```

Watch startup:

```bash
podman logs -f rhaiis-primary
```

Then validate health and test:

```bash
curl -sS -o /tmp/rhaiis_health.txt -w "%{http_code}\n" http://localhost:8000/health
curl -s http://localhost:8000/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"Mistral-7B-Instruct-v0.3","messages":[{"role":"user","content":"In one sentence, what is AMD ROCm?"}],"max_tokens":60}'
```

### Known failure signature

If logs show `RuntimeError: No HIP GPUs are available`, re-check:

- `amd-smi static -a` inside container with explicit numeric group IDs
- `/dev/kfd` and `/dev/dri` passed in `podman run`
- `HF_TOKEN` is set (needed for model access, separate from GPU access)

### Load test and smoke test results pattern

Once `rhaiis-primary` is running and healthy, use this sequence:

```bash
curl -s http://localhost:8000/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"Mistral-7B-Instruct-v0.3","messages":[{"role":"user","content":"In one sentence, what is AMD ROCm?"}],"max_tokens":60}'
```

If `locust` is not available or fails due system Python packaging conflicts, use a dedicated virtualenv:

```bash
apt-get update
apt-get install -y python3.12-venv
python3 -m venv /root/RH_demo/.venv-locust
/root/RH_demo/.venv-locust/bin/pip install locust --quiet
/root/RH_demo/.venv-locust/bin/locust --version
```

Run load test (note the correct locustfile path in this repo):

```bash
/root/RH_demo/.venv-locust/bin/locust \
  -f /root/RH_demo/demo/loadtest/03_loadtest.py \
  --headless \
  --host http://localhost:8000 \
  --users 50 \
  --spawn-rate 5 \
  --run-time 3m \
  --only-summary
```

Observed successful run characteristics:

- `3830` total requests
- `0` failures
- aggregated throughput about `21 req/s`
- long completion median about `2.9s`
- short completion median about `740ms`
