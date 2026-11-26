#!/usr/bin/env python3
"""Follow the newest running Relax Ray job and update Prometheus targets."""
from __future__ import annotations

import argparse
import ast
import datetime
import fcntl
import json
import os
import re
import stat
import tempfile
import urllib.parse
import urllib.request
from pathlib import Path

OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def request(url, *, method="GET"):
    req = urllib.request.Request(url, method=method)
    with OPENER.open(req, timeout=6) as response:
        return response.read().decode("utf-8")


def atomic_write(path, data):
    mode = stat.S_IMODE(path.stat().st_mode) if path.exists() else 0o644
    name = None
    try:
        with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent,
                                         prefix="." + path.name + ".", delete=False) as stream:
            name = Path(stream.name)
            stream.write(data)
        os.chmod(name, mode)
        name.replace(path)
    finally:
        if name is not None and name.exists():
            name.unlink()


def read_json(path):
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return {}


def save_json(path, value):
    if path.exists():
        try:
            if json.loads(path.read_text()) == value:
                return False
        except (OSError, ValueError):
            pass
    atomic_write(path, json.dumps(value, ensure_ascii=False, indent=2) + "\n")
    return True


def latest_job(jobs, pattern):
    values = jobs.values() if isinstance(jobs, dict) else jobs
    candidates = []
    for job in values:
        if not isinstance(job, dict) or job.get("status") != "RUNNING":
            continue
        submission = job.get("submission_id")
        if not submission or not re.search(r"relax[./]entrypoints[./]train", job.get("entrypoint", "")):
            continue
        if pattern and not re.search(pattern, submission):
            continue
        if not re.fullmatch(r"[A-Za-z0-9_.-]+", submission):
            continue
        candidates.append(job)
    return max(candidates, key=lambda j: (j.get("start_time") or 0, j["submission_id"]), default=None)


def router_from_log(path, job_id, cache, dashboard):
    info = path.stat()
    same_log = (cache.get("job_id") == job_id
                and cache.get("log_inode") == [info.st_dev, info.st_ino]
                and 0 <= cache.get("log_offset", 0) <= info.st_size)
    offset = cache.get("log_offset", 0) if same_log else 0
    address = cache.get("router") if same_log else None
    with path.open(encoding="utf-8", errors="replace") as stream:
        stream.seek(offset)
        while True:
            begin = stream.tell()
            line = stream.readline()
            if not line:
                break
            if not line.endswith("\n"):
                stream.seek(begin)
                break
            if "Launch router with args" not in line:
                continue
            host = re.search(r"(?<!\w)host=['\"]([A-Za-z0-9_.:-]+)['\"]", line)
            port = re.search(r"\bprometheus_port=(\d+)\b", line)
            if host and port and 0 < int(port.group(1)) < 65536:
                host = host.group(1)
                if host in ("0.0.0.0", "::"):
                    host = urllib.parse.urlsplit(dashboard).hostname
                if ":" in host:
                    host = "[" + host + "]"
                address = host + ":" + port.group(1)
        offset = stream.tell()
    return address, {"job_id": job_id, "log_inode": [info.st_dev, info.st_ino],
                     "log_offset": offset, "router": address}


def router_config(text, address):
    lines = text.splitlines(keepends=True)
    job_re = re.compile(r"^(\s*)-\s*job_name:\s*['\"]?([^'\"\s#]+)['\"]?\s*(?:#.*)?$")
    jobs = [(i, match.group(2)) for i, line in enumerate(lines)
            if (match := job_re.match(line.rstrip("\n")))]
    starts = [(n, i) for n, (i, name) in enumerate(jobs) if name == "sgl-router"]
    if len(starts) != 1:
        raise ValueError("Expected exactly one sgl-router scrape job")
    n, start = starts[0]
    end = jobs[n + 1][0] if n + 1 < len(jobs) else len(lines)
    target_re = re.compile(r"^(\s*-\s*targets:\s*)(\[[^\n]*\])(\s*(?:#.*)?)$")
    matches = [(i, match) for i in range(start + 1, end)
               if (match := target_re.match(lines[i].rstrip("\n")))]
    if len(matches) != 1:
        raise ValueError("sgl-router must have exactly one inline static target list")
    i, match = matches[0]
    if ast.literal_eval(match.group(2)) == [address]:
        return text, False
    lines[i] = match.group(1) + "['" + address + "']" + match.group(3) + "\n"
    return "".join(lines), True


def workers_from_metrics(metrics):
    workers = set()
    for authority in re.findall(r'\bworker="https?://([^"/\s]+)', metrics):
        authority = authority.split("@", 1)[0]
        url = urllib.parse.urlsplit("http://" + authority)
        if url.hostname and url.port and 0 < url.port < 65536:
            workers.add(authority)
    return sorted(workers)


def cycle(args):
    directory = args.monitor_dir
    state_path = directory / ".router-discovery.json"
    state = read_json(state_path)
    jobs = json.loads(request(args.ray_dashboard.rstrip("/") + "/api/jobs/"))
    job = latest_job(jobs, args.job_pattern)
    if job is None:
        return {"status": "waiting", "reason": "no running Relax training job"}
    job_id = job["submission_id"]
    path = args.ray_logs_dir / ("job-driver-" + job_id + ".log")
    try:
        address, cache = router_from_log(path, job_id, state.get("candidate", {}), args.ray_dashboard)
    except FileNotFoundError:
        return {"status": "waiting", "job_id": job_id, "reason": "driver log not available yet"}
    state["candidate"] = cache
    state["checked_at"] = datetime.datetime.now(datetime.timezone.utc).isoformat()
    if not address:
        if not args.dry_run:
            save_json(state_path, state)
        return {"status": "waiting", "job_id": job_id, "reason": "router not logged yet"}
    try:
        metrics = request("http://" + address + "/metrics")
        if not re.search(r"(?m)^(?:# (?:HELP|TYPE) )?smg_", metrics):
            raise ValueError("endpoint does not expose router metrics")
    except Exception as error:
        if not args.dry_run:
            save_json(state_path, state)
        return {"status": "waiting", "job_id": job_id, "router": address,
                "reason": "router metrics not ready", "detail": str(error)[:200]}
    workers = workers_from_metrics(metrics)
    config_path = directory / "prometheus.yml"
    before = config_path.read_text()
    after, changed = router_config(before, address)
    if args.dry_run:
        return {"status": "dry-run", "job_id": job_id, "router": address,
                "workers": workers, "would_reload": changed}
    if changed:
        atomic_write(config_path, after)
        try:
            request(args.prometheus_url.rstrip("/") + "/-/reload", method="POST")
        except Exception:
            # Prometheus retains the old active config on reload failure.
            atomic_write(config_path, before)
            save_json(state_path, state)
            raise
    targets = [{"targets": workers, "labels": {"role": "sglang-engine"}}] if workers else []
    worker_changed = save_json(directory / "sglang-workers.json", targets)
    state.update(active_job_id=job_id, active_router=address, worker_count=len(workers))
    save_json(state_path, state)
    return {"status": "following", "job_id": job_id, "router": address,
            "workers": len(workers), "reloaded": changed, "workers_changed": worker_changed}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--monitor-dir", type=Path, default=Path(__file__).resolve().parent)
    parser.add_argument("--ray-dashboard", default=os.environ.get("RAY_DASHBOARD_ADDRESS", "http://127.0.0.1:8265"))
    parser.add_argument("--ray-logs-dir", type=Path, default=os.environ.get("RAY_LOGS_DIR", "/tmp/ray/session_latest/logs"))
    parser.add_argument("--prometheus-url", default=os.environ.get("PROMETHEUS_URL", "http://127.0.0.1:" + os.environ.get("PROM_PORT", "9090")))
    parser.add_argument("--job-pattern", default=os.environ.get("SGL_ROUTER_JOB_PATTERN", ""))
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    if "://" not in args.ray_dashboard:
        args.ray_dashboard = "http://" + args.ray_dashboard
    if args.job_pattern:
        re.compile(args.job_pattern)
    # Coordinate concurrent watcher/start_all invocations without serializing training.
    lock = None
    try:
        if not args.dry_run:
            lock = (args.monitor_dir / ".router-discovery.lock").open("a")
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return
        result = cycle(args)
        print("[auto-router] " + json.dumps(result, ensure_ascii=False), flush=True)
    except Exception as error:
        print("[auto-router] " + json.dumps({"status": "error", "detail": str(error)[:300]}), flush=True)
        raise SystemExit(1) from error
    finally:
        if lock is not None:
            lock.close()


if __name__ == "__main__":
    main()
