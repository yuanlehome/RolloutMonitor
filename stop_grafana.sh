#!/bin/bash
# 一键停止 Grafana(按精确进程名,避免误杀)

set -uo pipefail
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY 2>/dev/null || true
export no_proxy="localhost,127.0.0.1,${no_proxy:-}"

pids=""
for p in $(pgrep -x grafana 2>/dev/null); do
    state=$(awk '/^State:/{print $2}' "/proc/$p/status" 2>/dev/null)
    [ "$state" = "Z" ] && continue
    pids="$pids $p"
done

if [ -z "${pids// }" ]; then
    echo "没有正在运行的 Grafana 进程。"
    exit 0
fi

echo "停止 Grafana (pid:${pids})..."
kill $pids 2>/dev/null
for i in $(seq 1 6); do
    sleep 1
    still=""
    for p in $pids; do kill -0 "$p" 2>/dev/null && still="$still $p"; done
    [ -z "${still// }" ] && { echo "✅ 已停止。"; exit 0; }
done

echo "仍未退出,强制 kill -9:${still}"
kill -9 $still 2>/dev/null
echo "✅ 已强制停止。"
