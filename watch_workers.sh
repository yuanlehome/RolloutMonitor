#!/bin/bash
# 后台持续自动发现 SGLang worker(默认每 30s 跑一次 discover_workers.sh)。
# 应对 colocate 模式下引擎 sleep/wake 后 worker 端口/数量变化。
#
# 启动(后台,在本目录下):
#   setsid bash watch_workers.sh > discover_workers.log 2>&1 < /dev/null &
# 停止:
#   pkill -f watch_workers.sh
# 调间隔:
#   WORKER_DISCOVERY_INTERVAL=15 setsid bash watch_workers.sh ...

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INTERVAL="${WORKER_DISCOVERY_INTERVAL:-30}"
PIDFILE="$SCRIPT_DIR/.watch_workers.pid"
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY 2>/dev/null || true

echo $$ > "$PIDFILE"
trap 'rm -f "$PIDFILE"' EXIT

echo "[watch_workers] started pid=$$ interval=${INTERVAL}s"
while true; do
    bash "$SCRIPT_DIR/discover_workers.sh" 2>&1 | sed "s/^/[$(date '+%H:%M:%S')] /"
    sleep "$INTERVAL"
done
