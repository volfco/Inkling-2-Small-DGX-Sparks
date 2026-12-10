#!/usr/bin/env bash
# Wait for PID $1 (another agent's chain) to exit, then for no running chain or run.sh (queue scripts are not
# counted, so two queues cannot wait on each other), then start chain-b142s.sh.
cd "$(dirname "$0")/../.."
while kill -0 "$1" 2>/dev/null; do sleep 60; done
while pgrep -f "^bash runs/[^ ]*/(chain-[^ ]*|run)\.sh" > /dev/null; do sleep 60; done
echo "$(date -u +%FT%TZ) starting chain-b142s"
exec bash runs/sweep-20261204/chain-b142s.sh
