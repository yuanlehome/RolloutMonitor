#!/bin/bash
# Start monitoring; default to the newest running Relax Ray experiment.
# Pin an address: SGL_ROUTER_ADDR=IP:PORT bash start_all.sh
# Pin a log: SGL_ROUTER_LOG=/path/to/job.log bash start_all.sh
# Return to automatic mode: SGL_ROUTER_MODE=auto bash start_all.sh
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PIDFILE="$SCRIPT_DIR/.watch_workers.pid"
MONITOR_PYTHON="${MONITOR_PYTHON:-python3}"
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY 2>/dev/null || true
export no_proxy="localhost,127.0.0.1,${no_proxy:-}"
export PYTHONDONTWRITEBYTECODE=1
if [ -z "${SGL_ROUTER_MODE:-}" ]; then
    if { [ -n "${SGL_ROUTER_LOG:-}" ] && [ "$SGL_ROUTER_LOG" != auto ]; } ||
       { [ -n "${SGL_ROUTER_ADDR:-}" ] && [ -z "${SGL_ROUTER_LOG:-}" ]; }; then
        SGL_ROUTER_MODE=pinned
    else
        SGL_ROUTER_MODE=auto
    fi
fi
case "$SGL_ROUTER_MODE" in auto|pinned) ;; *) echo "Invalid SGL_ROUTER_MODE: $SGL_ROUTER_MODE"; exit 1 ;; esac
export SGL_ROUTER_MODE MONITOR_PYTHON
if [ "$SGL_ROUTER_MODE" = auto ]; then
    unset SGL_ROUTER_ADDR SGL_ROUTER_LOG
elif [ -n "${SGL_ROUTER_LOG:-}" ] && [ "$SGL_ROUTER_LOG" != auto ]; then
    bash "$SCRIPT_DIR/set_router.sh" "$SGL_ROUTER_LOG" || exit 1
elif [ -n "${SGL_ROUTER_ADDR:-}" ]; then
    sed -i -E "s|(- targets: \\[')[^']*(')|\\1${SGL_ROUTER_ADDR}\\2|" "$SCRIPT_DIR/prometheus.yml"
fi

echo "===== [1/4] Prometheus ====="
bash "$SCRIPT_DIR/start_prometheus.sh" || exit 1
if [ "$SGL_ROUTER_MODE" = pinned ] && [ -n "${SGL_ROUTER_ADDR:-}" ]; then
    curl -fsS --max-time 6 -X POST "http://localhost:${PROM_PORT:-9090}/-/reload" >/dev/null || exit 1
fi

echo "===== [2/4] router / worker discovery ($SGL_ROUTER_MODE) ====="
if [ "$SGL_ROUTER_MODE" = auto ]; then
    "$MONITOR_PYTHON" "$SCRIPT_DIR/discover_router.py" ||
        echo "[all] discovery failed temporarily; watcher will retry"
else
    bash "$SCRIPT_DIR/discover_workers.sh" ||
        echo "[all] workers not ready; watcher will retry"
fi

echo "===== [3/4] continuous discovery ====="
# Refresh only this monitor's watcher, so changed mode/address takes effect.
if [ -f "$PIDFILE" ]; then
    pid=$(cat "$PIDFILE" 2>/dev/null)
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
        cmdline=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null || true)
        if [[ "$cmdline" != *"$SCRIPT_DIR/watch_workers.sh"* ]]; then
            echo "[all] pidfile does not belong to this monitor watcher: $pid"
            exit 1
        fi
        pgid=$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ')
        if [ "$pgid" = "$pid" ]; then
            kill -TERM -- "-$pid" 2>/dev/null || true
        else
            kill "$pid" 2>/dev/null || true
        fi
        for _ in $(seq 1 50); do
            if ! kill -0 "$pid" 2>/dev/null; then break; fi
            state=$(awk '/^State:/{print $2}' "/proc/$pid/status" 2>/dev/null)
            if [ "$state" = Z ]; then break; fi
            sleep 0.1
        done
        if kill -0 "$pid" 2>/dev/null && [ "${state:-}" != Z ]; then
            echo "[all] watcher has not exited; refusing duplicate start"; exit 1
        fi
    fi
fi
setsid bash "$SCRIPT_DIR/watch_workers.sh" >> "$SCRIPT_DIR/discover_workers.log" 2>&1 < /dev/null &
sleep 1
echo "[all] watcher pid=$(cat "$PIDFILE" 2>/dev/null || echo '?') mode=$SGL_ROUTER_MODE"

echo "===== [4/4] Grafana ====="
bash "$SCRIPT_DIR/start_grafana.sh" || exit 1
NODE_IP=$(hostname -I 2>/dev/null | awk '{print $1}')
echo "Prometheus: http://${NODE_IP:-localhost}:${PROM_PORT:-9090}"
echo "Grafana:    http://${NODE_IP:-localhost}:${GF_PORT:-3000}"
echo "Discovery:  tail -f $SCRIPT_DIR/discover_workers.log"
