#!/usr/bin/env python3
# =============================================================================
# ACT 3 — Load Test (locust)
# Usage:  pip install locust  &&  locust -f 03_loadtest.py --headless \
#           -u 50 -r 5 --run-time 3m --host http://localhost:8000
# Or with web UI:  locust -f 03_loadtest.py --host http://localhost:8000
# =============================================================================
import os
import random
from urllib.parse import urlparse
from locust import HttpUser, task, between

PROMPTS = [
    "Explain what a Kubernetes Operator is in two sentences.",
    "What is the difference between latency and throughput in LLM inference?",
    "Summarize the benefits of AMD ROCm for enterprise AI workloads.",
    "What does vLLM's PagedAttention algorithm do?",
    "How does continuous batching improve GPU utilization?",
    "Describe what an InferenceService CRD does in OpenShift AI.",
    "What is tensor parallelism and when should you use it?",
    "Compare HBM3 memory bandwidth to GDDR6 for inference workloads.",
    "What metrics should you monitor in a production LLM serving cluster?",
    "Explain how horizontal pod autoscaling works with GPU workloads.",
]

MODEL = os.environ.get("LOCUST_MODEL", "Qwen2-72B-Instruct-FP8")

class InferenceUser(HttpUser):
    wait_time = between(0.5, 2.0)
    _path_prefix = ""
    _chat_path = "v1/chat/completions"

    def on_start(self):
        # If `--host` includes a path prefix (e.g. http://localhost:9000/v1/mistral),
        # strip it from the HTTP client base URL and apply it to request paths.
        parsed = urlparse(self.host)
        self._path_prefix = (parsed.path or "").rstrip("/")
        if self._path_prefix:
            root = f"{parsed.scheme}://{parsed.netloc}" if parsed.scheme and parsed.netloc else self.host
            self.client.base_url = root.rstrip("/") + "/"

            # nginx model routes in this demo expose OpenAI-style paths as:
            #   /v1/mistral/chat/completions
            #   /v1/llama/chat/completions
            if self._path_prefix.startswith(("/v1/mistral", "/v1/llama")):
                self._chat_path = f"{self._path_prefix.lstrip('/')}/chat/completions"
            else:
                self._chat_path = f"{self._path_prefix.lstrip('/')}/v1/chat/completions"
        else:
            self._chat_path = "v1/chat/completions"

    @task(8)
    def chat_short(self):
        """Short completion — simulates typical API user, high frequency."""
        self.client.post(
            self._chat_path,
            json={
                "model": MODEL,
                "messages": [{"role": "user", "content": random.choice(PROMPTS)}],
                "max_tokens": 100,
                "temperature": 0.7,
            },
            name="/v1/chat/completions [short]",
        )

    @task(2)
    def chat_long(self):
        """Longer completion — simulates batch/analytics workload."""
        self.client.post(
            self._chat_path,
            json={
                "model": MODEL,
                "messages": [
                    {"role": "system", "content": "You are a senior infrastructure engineer."},
                    {"role": "user", "content": "Write a detailed explanation of how vLLM handles memory management for large language models, including PagedAttention and KV cache eviction strategies."},
                ],
                "max_tokens": 400,
                "temperature": 0.5,
            },
            name="/v1/chat/completions [long]",
        )

    @task(1)
    def health_check(self):
        """Simulates upstream health probes."""
        self.client.get("/health", name="/health")
