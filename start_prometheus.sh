#!/bin/bash
# 一键启动 Prometheus 监控服务(Ray + sgl-router)
#
# 用法:
#   bash start_prometheus.sh                         # 直接启动(用 prometheus.yml 里现有的 router 地址)
#   SGL_ROUTER_ADDR=10.144.207.123:4721 bash start_prometheus.sh   # 启动前自动把 sgl-router target 更新成该地址
#   PROM_PORT=9091 bash start_prometheus.sh          # 换监听端口(默认 9090)
#
# router 地址每次重跑训练都会变,取当次地址:
#   grep -oE "host='[0-9.]+'.*prometheus_port=[0-9]+" logs/<本次实验>.log | head -1
# 然后 host=<IP>、prometheus_port=<PORT> 组成 <IP>:<PORT> 传给 SGL_ROUTER_ADDR 即可。

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROM_BIN="$SCRIPT_DIR/prometheus-3.13.1.linux-amd64/prometheus"
CONFIG="$SCRIPT_DIR/prometheus.yml"
DATA_DIR="$SCRIPT_DIR/prometheus-data"
LOG_FILE="$SCRIPT_DIR/prometheus.log"
PORT="${PROM_PORT:-9090}"

# 本地健康检查不走代理
# 本工具运行时只连 localhost + 集群内网,不需要代理;清掉继承来的 http_proxy,避免抓取/请求走代理失败
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY 2>/dev/null || true
export no_proxy="localhost,127.0.0.1,${no_proxy:-}"

# --- 前置校验 ---
# 二进制存在但没有可执行位(拷贝/解压常丢 x 位)时,自动补上再校验,避免误报“找不到”。
if [ ! -x "$PROM_BIN" ] && [ -f "$PROM_BIN" ]; then
    echo "⚠️  prometheus 二进制缺少可执行权限,自动补 chmod +x: $PROM_BIN"
    chmod +x "$PROM_BIN" "$(dirname "$PROM_BIN")/promtool" 2>/dev/null || true
fi
[ -x "$PROM_BIN" ] || { echo "❌ 找不到 prometheus 二进制: $PROM_BIN"; exit 1; }
[ -f "$CONFIG" ]   || { echo "❌ 找不到配置文件: $CONFIG"; exit 1; }

# --- 已有活进程则不重复启动(僵尸不算) ---
for p in $(pgrep -x prometheus 2>/dev/null); do
    state=$(awk '/^State:/{print $2}' "/proc/$p/status" 2>/dev/null)
    if [ "$state" != "Z" ]; then
        echo "⚠️  Prometheus 已在运行 (pid=$p)。如需重启,先执行:"
        echo "    bash $SCRIPT_DIR/stop_prometheus.sh"
        exit 0
    fi
done

# --- 可选:自动更新 sgl-router target ---
if [ -n "${SGL_ROUTER_ADDR:-}" ]; then
    echo "更新 sgl-router target -> ${SGL_ROUTER_ADDR}"
    # 只替换引号内的地址,分隔符用 | 避免与注释里的 # 冲突
    sed -i -E "s|(- targets: \[')[^']*(')|\1${SGL_ROUTER_ADDR}\2|" "$CONFIG"
    grep -n "targets:" "$CONFIG" | sed 's/^/    /'
fi

mkdir -p "$DATA_DIR"

echo "启动 Prometheus..."
echo "  bin:    $PROM_BIN"
echo "  config: $CONFIG"
echo "  data:   $DATA_DIR"
echo "  log:    $LOG_FILE"
echo "  port:   $PORT"

# 切到本目录,让 prometheus.yml 里 file_sd 的相对路径(sglang-workers.json)能正确解析
cd "$SCRIPT_DIR"
setsid "$PROM_BIN" \
    --config.file "$CONFIG" \
    --storage.tsdb.path "$DATA_DIR" \
    --web.listen-address="0.0.0.0:${PORT}" \
    --web.enable-lifecycle \
    > "$LOG_FILE" 2>&1 < /dev/null &

# --- 健康检查 ---
echo -n "等待就绪"
for i in $(seq 1 15); do
    sleep 1; echo -n "."
    code=$(curl -s -o /dev/null -w "%{http_code}" "http://localhost:${PORT}/-/ready" 2>/dev/null || echo 000)
    if [ "$code" = "200" ]; then
        NODE_IP=$(hostname -I 2>/dev/null | awk '{print $1}')
        echo
        echo "✅ Prometheus 已就绪"
        echo "   本地:    http://localhost:${PORT}"
        echo "   远程:    http://${NODE_IP:-<节点IP>}:${PORT}"
        echo "   targets: http://localhost:${PORT}/api/v1/targets"
        exit 0
    fi
done

echo
echo "⚠️  启动后 15s 内未就绪,查看日志:  tail -50 $LOG_FILE"
exit 1
