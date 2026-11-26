# Relax 训练监控(sgl-router + SGLang engine)

基于 **Prometheus + Grafana** 的一套开箱即用监控,用于观测 Relax RL 训练中的
**sgl-router** 和 **SGLang 推理引擎(worker)**:请求/队列、吞吐、KV 缓存命中率、
KV 使用率、延迟(TTFT/ITL/E2E)、熔断与健康检查等。

- Prometheus 抓取 router 的 metrics 端点,并通过 file_sd **自动发现** worker。
- Grafana 匿名 Admin 免登录,数据源与看板全部**自动 provision**。

## 目录结构(入库的都是配置/脚本,二进制不入库)

```
monitor/
├── README.md
├── .gitignore
├── prometheus.yml                    # Prometheus 配置(抓 router + file_sd 抓 worker)
├── start_all.sh / stop_all.sh        # 一键启停全套
├── start_prometheus.sh / stop_prometheus.sh
├── start_grafana.sh   / stop_grafana.sh
├── discover_router.py                # 自动跟随最新运行中的 Ray 实验 router
├── set_router.sh                     # 从指定 log 手动切换 router
├── discover_workers.sh               # 从 router 读出当前 worker 列表 → sglang-workers.json
├── watch_workers.sh                  # 后台每 30s 跟随 router + worker
├── grafana-provisioning/             # ★ Grafana 数据源 + 看板加载器(自动 provision)
│   ├── datasources/prometheus.yaml
│   └── dashboards/relax.yaml
├── grafana-dashboards/               # ★ 看板 JSON(改这里即改看板,30s 内自动生效)
│   ├── sgl-router.json
│   └── sglang-engine.json
└── sglang-workers.json.example       # worker 列表模板(运行时由脚本自动生成真实文件)
```

> 二进制与运行时数据(`grafana-13.1.0/`、`prometheus-3.13.1.linux-amd64/`、`*.tar.gz`、
> `prometheus-data/`、`*.log`、`sglang-workers.json`)已在 `.gitignore` 中排除,需按下方步骤自行下载。

## 前置:下载 Prometheus 与 Grafana(一次性)

在本目录下执行,版本务必对齐脚本里写死的目录名:

```bash
# Prometheus 3.13.1(解压出的目录名即 prometheus-3.13.1.linux-amd64,无需改名)
wget https://github.com/prometheus/prometheus/releases/download/v3.13.1/prometheus-3.13.1.linux-amd64.tar.gz
tar -xzf prometheus-3.13.1.linux-amd64.tar.gz

# Grafana OSS 13.1.0(解压出的目录是 grafana-v13.1.0,需重命名为 grafana-13.1.0)
wget https://dl.grafana.com/oss/release/grafana-13.1.0.linux-amd64.tar.gz
tar -xzf grafana-13.1.0.linux-amd64.tar.gz
mv grafana-v13.1.0 grafana-13.1.0    # 若解压目录名不同,统一改成 grafana-13.1.0
```

校验(两者都应存在且可执行):

```bash
test -x grafana-13.1.0/bin/grafana && test -x prometheus-3.13.1.linux-amd64/prometheus && echo OK
```

## 快速开始

默认自动跟随最新运行中的 Relax Ray 训练作业，无需每次重启实验后手动切换:

```bash
bash start_all.sh
```

自动模式每 30 秒查询 Ray Jobs，选择最新的 RUNNING Relax 训练作业，从
`job-driver-<submission_id>.log` 增量读取 router 地址。新 router 的 `/metrics`
就绪后热更新 Prometheus，并自动刷新 worker；相同地址不重复 reload。
Ray 查询失败或新 router 尚未就绪时保留当前目标。新 router 就绪但没有 worker
时清空旧 worker，待注册后自动补齐。

手动固定一个实验（显式地址/日志默认进入 pinned 模式）:

```bash
SGL_ROUTER_ADDR=10.144.207.123:4386 bash start_all.sh
SGL_ROUTER_LOG=/path/to/job.log bash start_all.sh
# 从固定模式恢复自动跟随
SGL_ROUTER_MODE=auto bash start_all.sh
```

可选配置:

- `RAY_DASHBOARD_ADDRESS`：Ray Dashboard，默认 `http://127.0.0.1:8265`。
- `RAY_LOGS_DIR`：driver 日志目录，默认 `/tmp/ray/session_latest/logs`。
- `SGL_ROUTER_JOB_PATTERN`：submission ID 的正则过滤；多实验共用集群时可限定范围。
- `WORKER_DISCOVERY_INTERVAL`：检查间隔秒数，默认 30。
- `MONITOR_PYTHON`：Python 3 解释器。自动发现仅使用标准库，不依赖 Ray SDK。
- `PROMETHEUS_URL`：reload API，默认本机 `PROM_PORT`（缺省 9090）。

只查看发现结果、不修改配置:

```bash
python3 discover_router.py --dry-run
```

就绪后访问(免登录):

- Grafana:`http://<节点IP>:3000` → 左侧 **Dashboards → Relax**
- Prometheus:`http://<节点IP>:9090`(targets 状态见 `/api/v1/targets`)

停止:

```bash
bash stop_all.sh
```

## 工作原理

- **router 地址**:从实验 log 里 `Launch router with args: RouterArgs(... host='IP' ... prometheus_port=PORT ...)`
  解析出 `IP:PORT`,写进 `prometheus.yml` 的 `sgl-router` target。`set_router.sh` 自动做这件事并热 reload。
- **worker 自动发现**:`discover_workers.sh` 从 router 的 `/metrics`(`smg_worker_health{worker="http://IP:PORT"}`)
  读出当前 worker,写入 `sglang-workers.json`;Prometheus 通过 file_sd 每 30s 热加载,**改这个文件无需 reload**。
  `watch_workers.sh` 默认持续发现最新 router 和 worker；pinned 模式仅刷新固定 router 下的 worker。
- **看板**:Grafana 从 `grafana-provisioning/` 加载数据源与看板加载器;看板 JSON 在 `grafana-dashboards/`,
  改动 30s 内自动生效。

## 切换实验(router 变了)

默认自动模式无需操作。运行 `SGL_ROUTER_MODE=auto bash start_all.sh` 可确保自动模式启用，
并刷新本 monitor 自己的 watcher；不会停止 Ray、训练或推理进程。

手动切换入口仍保留:

```bash
bash set_router.sh /path/to/job.log
```

若需持续固定该实验，请按上面的 `SGL_ROUTER_LOG` / `SGL_ROUTER_ADDR` 启动 pinned 模式，
避免自动模式在下个周期跟回最新运行中的训练作业。

## 说明与注意

- **端口**:Grafana `GF_PORT`(默认 3000)、Prometheus `PROM_PORT`(默认 9090)可用环境变量覆盖。
- **Grafana 运行时数据**默认放 `/tmp/relax-grafana`(避免网络盘慢 fsync);数据源/看板均自动 provision,清掉也会恢复。
- **代理**:脚本会 unset `http_proxy` 等,避免抓取集群内网/localhost 走代理失败。
- **缓存命中率**:看板用计数器比值 `rate(cached_tokens_total)/rate(prompt_tokens_total)` 计算,
  **不要**用 `sglang:cache_hit_rate` gauge(它会被 decode 路径覆写成 0);`sglang:utilization` 在当前 SGLang 版本未接线、恒为 0,已不在看板中。

- **HiCache(CPU 内存 KV 缓存 / 分层缓存)**:启用 `--sglang-enable-hierarchical-cache` 后,引擎 `/metrics`
  会多出 `sglang:hicache_host_{used,total}_tokens`(host 池占用,gauge)以及给 `sglang:cached_tokens_total`
  加上 `cache_source` 标签(`device`/`host`/`storage_*`)。这些指标 worker 抓取任务已自动覆盖,
  看板 **「KV 与缓存」** 分类中的 **「HiCache · CPU 内存 KV 缓存」** 分区按 P/D 分开展示(host 池分解 / 使用率 / 命中来源 / host 命中占比)。
  L3 存储后端(hf3fs/mooncake/nixl 等)才会有 `sglang:prefetched_tokens_total` / `sglang:backuped_tokens_total` /
  `prefetch_*` / `backup_*`,以及给命中来源多出 `storage_<backend>` 一支;这些走同一 worker `/metrics`、同一抓取任务,
  **开 storage 无需改 prometheus.yml**。看板已预置 **「HiCache · L3 存储」** 分区(prefetch/backup 吞吐 / 带宽 / 页数 /
  storage 命中占比),开存储后端后自动亮;未启用 L3 时该分区为空,属正常。

### 面板空值与采集状态

五个 SGLang 页面顶部按 P / D 分别显示监控状态；统计卡不再统一显示“未采集”。

| 显示 | 含义 |
| --- | --- |
| 等待引擎注册（橙色） | router 可采集，当前角色尚未注册引擎；新注册或数量变化后的首次发现/抓取留出约 60 秒过渡时间。 |
| 暂无请求样本（蓝色） | 目标采集健康，但对应请求指标尚未产生可计算样本，或所选 rate / 分位数窗口样本不足。顶部状态按该角色是否已有完成请求的输入 Token 计数判断。 |
| 采集异常（红色） | router / 引擎目标 DOWN、核心样本超过 45 秒未更新、注册 DP 与可采集 DP 持续不符，或必需的常驻指标缺失。异常优先于已有数值显示。 |
| 采集正常（绿色） | 采集链路健康且已产生请求样本；各统计指标仍按自己的时间窗口判断。 |

真实的 0 保留为 0。历史曲线保持原始查询，不填造零值；空图结合顶部状态与所选时间范围判断。Grafana 数据源 / Prometheus 查询本身失败时保留原有查询错误提示。
