#!/bin/bash
# Default: follow the newest running Relax job and its router/worker targets.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INTERVAL="${WORKER_DISCOVERY_INTERVAL:-30}"
MODE="${SGL_ROUTER_MODE:-auto}"
MONITOR_PYTHON="${MONITOR_PYTHON:-python3}"
PIDFILE="$SCRIPT_DIR/.watch_workers.pid"
CHILD_PID=""
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY 2>/dev/null || true
export PYTHONDONTWRITEBYTECODE=1
case "$MODE" in auto|pinned) ;; *) echo "Invalid SGL_ROUTER_MODE: $MODE"; exit 1 ;; esac
if ! [[ "$INTERVAL" =~ ^[1-9][0-9]*$ ]]; then echo "Invalid WORKER_DISCOVERY_INTERVAL: $INTERVAL"; exit 1; fi
if [ "$MODE" = auto ]; then unset SGL_ROUTER_ADDR SGL_ROUTER_LOG; fi
cleanup() {
    if [ -n "$CHILD_PID" ]; then
        kill "$CHILD_PID" 2>/dev/null || true
        wait "$CHILD_PID" 2>/dev/null || true
    fi
    if [ "$(cat "$PIDFILE" 2>/dev/null)" = "$$" ]; then rm -f "$PIDFILE"; fi
}
trap cleanup EXIT
trap 'exit 0' TERM INT
echo $$ > "$PIDFILE"
echo "[watch_workers] started pid=$$ mode=$MODE interval=${INTERVAL}s"
while true; do
    if [ "$MODE" = auto ]; then
        "$MONITOR_PYTHON" "$SCRIPT_DIR/discover_router.py" &
    else
        bash "$SCRIPT_DIR/discover_workers.sh" &
    fi
    CHILD_PID=$!
    wait "$CHILD_PID" || true
    CHILD_PID=""
    sleep "$INTERVAL" &
    CHILD_PID=$!
    wait "$CHILD_PID" || true
    CHILD_PID=""
done
