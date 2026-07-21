#!/bin/bash
# 从实验 log 自动解析 router 地址(host:prometheus_port),更新 prometheus.yml 并热 reload,
# 再顺带发现一次 worker。省去手动填 SGL_ROUTER_ADDR。
#
# 用法:
#   bash set_router.sh                       # 自动用 logs 目录下最新的 .log
#   bash set_router.sh <log 文件路径>        # 指定某个 log
#   bash set_router.sh '<glob>'              # 指定 glob(取匹配到的最新一个)
#   RELAX_LOGS_DIR=/path/to/logs bash set_router.sh   # 换 logs 目录
#
# 默认 logs 目录:<monitor>/../../Relax/logs(即 tools 与 Relax 同级时)

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# 本工具运行时只连 localhost + 集群内网,不需要代理;清掉继承来的 http_proxy,避免 curl 走代理失败
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY 2>/dev/null || true
export no_proxy="localhost,127.0.0.1,${no_proxy:-}"
RELAX_LOGS_DIR="${RELAX_LOGS_DIR:-$SCRIPT_DIR/../../Relax/logs}"

# 1. 确定 log 文件
arg="${1:-}"
if [ -n "$arg" ] && [ -f "$arg" ]; then
    LOG="$arg"
else
    pattern="${arg:-$RELAX_LOGS_DIR/*.log}"
    # shellcheck disable=SC2086
    LOG=$(ls -t $pattern 2>/dev/null | head -1)
fi
[ -n "${LOG:-}" ] && [ -f "$LOG" ] || { echo "❌ 找不到 log(arg='$arg', RELAX_LOGS_DIR='$RELAX_LOGS_DIR')"; exit 1; }
echo "使用 log: $LOG"

# 2. 解析最后一次 "Launch router with args: RouterArgs(...)" 的 host + prometheus_port
routerline=$(grep -a "Launch router with args" "$LOG" | tail -1)
[ -n "$routerline" ] || { echo "❌ log 里没有 'Launch router with args' 行(router 还没启动?)"; exit 1; }
ip=$(echo "$routerline" | grep -oE "host='[0-9.]+'" | head -1 | grep -oE "[0-9.]+")
pport=$(echo "$routerline" | grep -oE "prometheus_port=[0-9]+" | head -1 | grep -oE "[0-9]+")
[ -n "$ip" ] && [ -n "$pport" ] || { echo "❌ 解析失败 (ip='$ip' prometheus_port='$pport')"; exit 1; }
ADDR="$ip:$pport"
echo "解析到 router metrics 地址: $ADDR"

# 3. 更新 prometheus.yml 的 sgl-router target
sed -i -E "s|(- targets: \[')[^']*(')|\1${ADDR}\2|" "$SCRIPT_DIR/prometheus.yml"
echo "已更新 prometheus.yml -> $ADDR"

# 4. prometheus 在跑则热 reload
if curl -s -o /dev/null --max-time 3 "http://localhost:9090/-/ready" 2>/dev/null; then
    curl -s -X POST http://localhost:9090/-/reload >/dev/null 2>&1 && echo "prometheus 已 reload"
else
    echo "(prometheus 未运行,改动将在下次启动时生效)"
fi

# 5. 顺带发现一次 worker
echo "--- 发现 worker ---"
bash "$SCRIPT_DIR/discover_workers.sh" "$ADDR" || true
