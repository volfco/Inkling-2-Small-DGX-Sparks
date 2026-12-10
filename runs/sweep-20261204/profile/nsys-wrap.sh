#!/bin/sh
# The engine under an idle nsys session ("tf"); capture.sh opens and closes windows with nsys start/stop.
# Same options as the DSV4.1 recipe's round B2 (runs/sched-20261122/b2/img), which captured on this pair's GB10s.
exec nsys launch --session-new=tf --trace=cuda,nvtx,osrt --cuda-graph-trace=node --wait=all "$@"
