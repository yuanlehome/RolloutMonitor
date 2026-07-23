#!/bin/bash
# 一键启动全套监控:Prometheus + worker 自动发现 + Grafana
#
# 用法:
#   bash start_all.sh                                       # 默认即 auto:自动取 logs 目录下最新 log 解析 router 地址
#   SGL_ROUTER_ADDR=10.144.207.123:5186 bash start_all.sh   # 直接指定 router 地址
#   SGL_ROUTER_LOG=/path/to/exp.log     bash start_all.sh   # 从指定实验 log 解析 router 地址
#   SGL_ROUTER_LOG=auto                 bash start_all.sh   # 显式 auto(与默认一致)
#
# 访问:Grafana http://<节点IP>:3000 (Dashboards -> Relax),免登录。

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PIDFILE="$SCRIPT_DIR/.watch_workers.pid"
# 本工具运行时只连 localhost + 集群内网,不需要代理;清掉继承来的 http_proxy,避免抓取/请求走代理失败
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY 2>/dev/null || true
export no_proxy="localhost,127.0.0.1,${no_proxy:-}"

# 默认模式即 auto:未显式指定 SGL_ROUTER_LOG / SGL_ROUTER_ADDR 时,自动取最新 log 解析 router 地址
if [ -z "${SGL_ROUTER_LOG:-}" ] && [ -z "${SGL_ROUTER_ADDR:-}" ]; then
    SGL_ROUTER_LOG=auto
fi

# 换实验:确定 / 更新 router target
if [ -n "${SGL_ROUTER_LOG:-}" ]; then
    echo "[all] 从 log 自动解析 router 地址..."
    if [ "$SGL_ROUTER_LOG" = "auto" ]; then
        bash "$SCRIPT_DIR/set_router.sh"
    else
        bash "$SCRIPT_DIR/set_router.sh" "$SGL_ROUTER_LOG"
    fi
elif [ -n "${SGL_ROUTER_ADDR:-}" ]; then
    echo "[all] 更新 router target -> ${SGL_ROUTER_ADDR}"
    sed -i -E "s|(- targets: \[')[^']*(')|\1${SGL_ROUTER_ADDR}\2|" "$SCRIPT_DIR/prometheus.yml"
fi

echo "===== [1/4] Prometheus ====="
bash "$SCRIPT_DIR/start_prometheus.sh"
# 若 prometheus 本就在跑、我们改了 target,则热 reload 应用
if [ -n "${SGL_ROUTER_ADDR:-}" ]; then
    curl -s -X POST http://localhost:9090/-/reload >/dev/null 2>&1 && echo "[all] prometheus 已 reload"
fi

echo "===== [2/4] 初始发现 worker ====="
bash "$SCRIPT_DIR/discover_workers.sh" || echo "[all] (worker 暂不可用,watcher 会持续重试)"

echo "===== [3/4] worker 自动发现循环 ====="
if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE" 2>/dev/null)" 2>/dev/null; then
    echo "[all] watcher 已在运行 (pid=$(cat "$PIDFILE"))"
else
    setsid bash "$SCRIPT_DIR/watch_workers.sh" > "$SCRIPT_DIR/discover_workers.log" 2>&1 < /dev/null &
    sleep 2
    echo "[all] watcher 已启动 (pid=$(cat "$PIDFILE" 2>/dev/null || echo '?'))"
fi

echo "===== [4/4] Grafana ====="
bash "$SCRIPT_DIR/start_grafana.sh"

echo
NODE_IP=$(hostname -I 2>/dev/null | awk '{print $1}')
echo "✅ 全套监控已就绪:"
echo "   Prometheus: http://${NODE_IP:-<节点IP>}:9090"
echo "   Grafana:    http://${NODE_IP:-<节点IP>}:3000   (免登录,Dashboards -> Relax)"
echo "   发现日志:   tail -f $SCRIPT_DIR/discover_workers.log"
