#!/bin/bash
# 一键启动 Grafana(数据源已预置指向 Prometheus localhost:9090,看板自动加载)
#
# 用法:
#   bash start_grafana.sh                 # 默认端口 3000
#   GF_PORT=3001 bash start_grafana.sh    # 换端口
#
# 首次登录:admin / admin(会要求改密码,可随意设或跳过)
# 看板位置:左侧 Dashboards -> Relax -> "sgl-router 监控"

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GF_HOME="$SCRIPT_DIR/grafana-13.1.0"
GF_BIN="$GF_HOME/bin/grafana"
# 数据源 + 看板加载器从仓库内的 grafana-provisioning/ 读取,而不是下载来的 grafana 树里,
# 这样 grafana-13.1.0/ 整个目录都是可丢弃的(按 README 自行下载,不入库)。
GF_PROVISIONING="$SCRIPT_DIR/grafana-provisioning"
LOG_FILE="$SCRIPT_DIR/grafana.log"
PORT="${GF_PORT:-3000}"
# DB/日志放本地盘,避免网络挂载盘(/mnt/...)的慢 fsync 拖垮启动与迁移。
# 数据源和看板都是从文件自动 provision 的,即使这个目录被清空也会自动恢复。
GF_DATA="${GF_DATA:-/tmp/relax-grafana}"
# 插件目录放仓库内持久盘:image-renderer 自带 Chromium(~500MB),不能丢在会被清空的 /tmp,
# 否则每次重启都要重下 164MB。DB/日志仍留本地盘(GF_DATA),互不影响。
GF_PLUGINS="${GF_PLUGINS:-$SCRIPT_DIR/grafana-plugins}"

# 本工具运行时只连 localhost + 集群内网,不需要代理;清掉继承来的 http_proxy,避免抓取/请求走代理失败
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY 2>/dev/null || true
export no_proxy="localhost,127.0.0.1,${no_proxy:-}"

# 二进制存在但没有可执行位(拷贝/解压常丢 x 位)时,自动补上再校验,避免误报“找不到”。
if [ ! -x "$GF_BIN" ] && [ -f "$GF_BIN" ]; then
    echo "⚠️  grafana 二进制缺少可执行权限,自动补 chmod +x: $GF_BIN"
    chmod +x "$GF_BIN" 2>/dev/null || true
fi
[ -x "$GF_BIN" ] || { echo "❌ 找不到 grafana 二进制: $GF_BIN"; exit 1; }

# 已有活进程则不重复启动(僵尸不算)
for p in $(pgrep -x grafana 2>/dev/null); do
    state=$(awk '/^State:/{print $2}' "/proc/$p/status" 2>/dev/null)
    if [ "$state" != "Z" ]; then
        echo "⚠️  Grafana 已在运行 (pid=$p)。如需重启,先执行:"
        echo "    bash $SCRIPT_DIR/stop_grafana.sh"
        exit 0
    fi
done

mkdir -p "$GF_DATA/data" "$GF_DATA/logs" "$GF_PLUGINS"

echo "启动 Grafana..."
echo "  home:    $GF_HOME"
echo "  data:    $GF_DATA  (本地盘)"
echo "  plugins: $GF_PLUGINS  (持久盘)"
echo "  log:     $LOG_FILE"
echo "  port:    $PORT"

cd "$GF_HOME"
setsid "$GF_BIN" server --homepath "$GF_HOME" \
    "cfg:server.http_port=${PORT}" \
    "cfg:paths.provisioning=${GF_PROVISIONING}" \
    "cfg:paths.data=${GF_DATA}/data" \
    "cfg:paths.logs=${GF_DATA}/logs" \
    "cfg:paths.plugins=${GF_PLUGINS}" \
    "cfg:auth.anonymous.enabled=true" \
    "cfg:auth.anonymous.org_role=Admin" \
    "cfg:auth.disable_login_form=true" \
    "cfg:plugins.preinstall_disabled=true" \
    "cfg:plugin.grafana-image-renderer.rendering_args=--no-sandbox" \
    "cfg:analytics.check_for_updates=false" \
    "cfg:analytics.check_for_plugin_updates=false" \
    "cfg:analytics.reporting_enabled=false" \
    > "$LOG_FILE" 2>&1 < /dev/null &

echo -n "等待就绪"
for i in $(seq 1 60); do
    sleep 1; echo -n "."
    code=$(curl -s -o /dev/null -w "%{http_code}" "http://localhost:${PORT}/api/health" 2>/dev/null || echo 000)
    if [ "$code" = "200" ]; then
        NODE_IP=$(hostname -I 2>/dev/null | awk '{print $1}')
        echo
        echo "✅ Grafana 已就绪"
        echo "   本地: http://localhost:${PORT}"
        echo "   远程: http://${NODE_IP:-<节点IP>}:${PORT}"
        echo "   免登录:已开启匿名 Admin 访问,打开即用"
        echo "   看板: Dashboards -> Relax -> sgl-router 监控"
        exit 0
    fi
done

echo
echo "⚠️  启动后 60s 内未就绪,查看日志:  tail -60 $LOG_FILE"
exit 1
