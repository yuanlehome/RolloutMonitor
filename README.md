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
├── set_router.sh                     # 从实验 log 自动解析 router 地址并热 reload
├── discover_workers.sh               # 从 router 读出当前 worker 列表 → sglang-workers.json
├── watch_workers.sh                  # 后台每 30s 自动发现 worker(应对 sleep/wake 变端口)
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

启动依赖 router 地址(每次重跑训练都会变)。三选一:

```bash
# A. 从最新一份实验 log 自动解析 router 地址(推荐)
SGL_ROUTER_LOG=auto bash start_all.sh

# B. 指定实验 log 解析
SGL_ROUTER_LOG=/path/to/exp.log bash start_all.sh

# C. 直接给 router 的 metrics 地址(host:prometheus_port)
SGL_ROUTER_ADDR=10.144.207.123:4386 bash start_all.sh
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
  `watch_workers.sh` 在后台持续刷新,应对 colocate 模式引擎 sleep/wake 后端口/数量变化。
- **看板**:Grafana 从 `grafana-provisioning/` 加载数据源与看板加载器;看板 JSON 在 `grafana-dashboards/`,
  改动 30s 内自动生效。

## 切换实验(router 变了)

```bash
SGL_ROUTER_LOG=auto bash set_router.sh          # 重新解析最新 log 的 router 并热 reload + 发现 worker
# 或手动:
SGL_ROUTER_ADDR=<IP>:<PORT> bash start_prometheus.sh   # 只更新 target 并 reload
```

## 说明与注意

- **端口**:Grafana `GF_PORT`(默认 3000)、Prometheus `PROM_PORT`(默认 9090)可用环境变量覆盖。
- **Grafana 运行时数据**默认放 `/tmp/relax-grafana`(避免网络盘慢 fsync);数据源/看板均自动 provision,清掉也会恢复。
- **代理**:脚本会 unset `http_proxy` 等,避免抓取集群内网/localhost 走代理失败。
- **缓存命中率**:看板用计数器比值 `rate(cached_tokens_total)/rate(prompt_tokens_total)` 计算,
  **不要**用 `sglang:cache_hit_rate` gauge(它会被 decode 路径覆写成 0);`sglang:utilization` 在当前 SGLang 版本未接线、恒为 0,已不在看板中。
- **HiCache(CPU 内存 KV 缓存 / 分层缓存)**:启用 `--sglang-enable-hierarchical-cache` 后,引擎 `/metrics`
  会多出 `sglang:hicache_host_{used,total}_tokens`(host 池占用,gauge)以及给 `sglang:cached_tokens_total`
  加上 `cache_source` 标签(`device`/`host`/`storage_*`)。这些指标 worker 抓取任务已自动覆盖,
  看板对应 **「HiCache · CPU 内存 KV 缓存」** 分区(host 池分解 / 使用率 / 命中来源 / host 命中占比)。
  L3 存储后端(hf3fs/mooncake/nixl 等)才会有 `sglang:prefetched_tokens_total` / `sglang:backuped_tokens_total` /
  `prefetch_*` / `backup_*`,以及给命中来源多出 `storage_<backend>` 一支;这些走同一 worker `/metrics`、同一抓取任务,
  **开 storage 无需改 prometheus.yml**。看板已预置 **「HiCache · L3 存储」** 分区(prefetch/backup 吞吐 / 带宽 / 页数 /
  storage 命中占比),开存储后端后自动亮;仅开 host 层(`--sglang-hicache-size 0` + `io-backend direct`)时该分区为空,属正常。
