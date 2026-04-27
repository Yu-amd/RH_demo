#!/bin/bash
# =============================================================================
# TEARDOWN — Stop all demo containers (run after recording)
# =============================================================================
echo "Stopping all demo containers..."
docker stop vllm-primary vllm-replica vllm-llama inference-router prometheus grafana 2>/dev/null || true
docker rm   vllm-primary vllm-replica vllm-llama inference-router prometheus grafana 2>/dev/null || true
echo "Done. Destroy the Droplet in the DO console to stop billing."
