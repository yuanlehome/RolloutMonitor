#!/bin/bash
# 一键停止全套监控:worker 发现循环 + Grafana + Prometheus

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PIDFILE="$SCRIPT_DIR/.watch_workers.pid"
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY 2>/dev/null || true
export no_proxy="localhost,127.0.0.1,${no_proxy:-}"

echo "===== [1/3] worker 自动发现循环 ====="
stopped=0
if [ -f "$PIDFILE" ]; then
    pid=$(cat "$PIDFILE" 2>/dev/null)
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
        kill "$pid" 2>/dev/null && echo "  已停止 watcher (pid=$pid)"; stopped=1
    fi
    rm -f "$PIDFILE"
fi
# 兜底:本脚本 cmdline 不含 watch_workers.sh,pkill 不会误杀自己
pkill -f "watch_workers.sh" 2>/dev/null && stopped=1
[ "$stopped" = "1" ] || echo "  没有运行中的 watcher"

echo "===== [2/3] Grafana ====="
bash "$SCRIPT_DIR/stop_grafana.sh"

echo "===== [3/3] Prometheus ====="
bash "$SCRIPT_DIR/stop_prometheus.sh"

echo
echo "✅ 全套监控已停止。"
