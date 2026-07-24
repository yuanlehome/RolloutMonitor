#!/bin/bash
# 自动发现 SGLang worker,生成 Prometheus file_sd targets 文件。
#
# worker 地址每次重跑都会变、数量也随引擎数变。本脚本从 router 的 /metrics 里读出
# 当前 worker 列表,写入 sglang-workers.json,Prometheus 通过 file_sd 自动热加载
# (改这个文件不需要 curl reload)。
#
# 用法:
#   bash discover_workers.sh                       # 自动从 prometheus.yml 里的 sgl-router target 取 router 地址
#   bash discover_workers.sh 10.144.207.123:5186   # 手动指定 router 的 prometheus 地址
#   SGL_ROUTER_ADDR=10.144.207.123:5186 bash discover_workers.sh
#
# 持续自动发现(worker 变化自动跟上):
#   watch -n30 "bash discover_workers.sh"   # 在本目录下,或用 watch_workers.sh

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="$SCRIPT_DIR/sglang-workers.json"
# 本工具运行时只连 localhost + 集群内网,不需要代理;清掉继承来的 http_proxy,避免 curl 走代理失败
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY 2>/dev/null || true
export no_proxy="localhost,127.0.0.1,${no_proxy:-}"

# 确定 router 的 prometheus 地址:参数 > 环境变量 > 从 prometheus.yml 解析
ROUTER="${1:-${SGL_ROUTER_ADDR:-}}"
if [ -z "$ROUTER" ]; then
    ROUTER=$(grep -oE "targets: \['[0-9.]+:[0-9]+'\]" "$SCRIPT_DIR/prometheus.yml" 2>/dev/null | head -1 | grep -oE "[0-9.]+:[0-9]+")
fi
[ -n "$ROUTER" ] || { echo "❌ 无法确定 router 地址(传参、设 SGL_ROUTER_ADDR、或在 prometheus.yml 配好 sgl-router target)"; exit 1; }

# 从 router 指标里抽取 worker 地址。
# 注意:新版 router 的 worker 标签带 DP rank 后缀,形如 worker="http://IP:PORT@0",
# 所以匹配到端口即可,不能要求端口后紧跟结束引号(否则匹配不到,会误判"没读到 worker")。
workers=$(curl -s --max-time 6 "http://$ROUTER/metrics" 2>/dev/null \
    | grep -oE 'worker="http://[0-9.]+:[0-9]+' | grep -oE '[0-9.]+:[0-9]+' | sort -u)

if [ -z "$workers" ]; then
    echo "⚠️  从 $ROUTER 没读到 worker(router 没在跑 / 还没注册 worker)。保持 $OUT 不变。"
    exit 1
fi

# 生成 file_sd JSON(instance 标签默认就是 IP:PORT,可区分各 worker)
targets=$(echo "$workers" | awk '{printf "%s\"%s\"", (NR>1?", ":""), $0}')
tmp="$OUT.tmp"
printf '[\n  {\n    "targets": [%s],\n    "labels": {"role": "sglang-engine"}\n  }\n]\n' "$targets" > "$tmp"
mv "$tmp" "$OUT"

echo "✅ 发现 $(echo "$workers" | wc -l) 个 worker,已写入 $OUT (router=$ROUTER):"
echo "$workers" | sed 's/^/    /'
