#!/usr/bin/env bash
# Wait for PID $1 (another agent's chain) to exit and for no runs/sweep chain to run, then start chain-b142p.sh.
cd "$(dirname "$0")/../.."
while kill -0 "$1" 2>/dev/null; do sleep 60; done
while pgrep -f "^bash runs/(sweep|adopt)" | grep -vqx "$$"; do sleep 60; done
echo "$(date -u +%FT%TZ) starting chain-b142p"
exec bash runs/sweep-20261204/chain-b142p.sh
