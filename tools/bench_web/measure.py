"""Runs the load generator against one server and samples its CPU time and memory."""

import json
import resource
import statistics
import subprocess
import threading
import time

from common import LOAD_EXE, read_tree, taskset_wrap
from servers import start_server


class PeakSampler(threading.Thread):
    def __init__(self, roots):
        super().__init__(daemon=True)
        self.roots = roots
        self.stop_event = threading.Event()
        self.peak_kib = 0

    def run(self):
        while not self.stop_event.wait(0.05):
            _cpu, rss = read_tree(self.roots)
            if rss > self.peak_kib:
                self.peak_kib = rss


def idle_kib(roots):
    values = []
    for _ in range(3):
        _cpu, rss = read_tree(roots)
        values.append(rss)
        time.sleep(0.05)
    return int(statistics.median(values)) if values else 0


def load_command(port, case, depth, connections, load_loops, seconds):
    cmd = [str(LOAD_EXE), "--host", "127.0.0.1", "--port", str(port),
           "--connections", str(connections), "--depth", str(depth),
           "--loops", str(load_loops), "--seconds", str(seconds),
           "--warmup-seconds", "1"]
    if case["ws"]:
        cmd += ["--ws", "--path", "/ws", "--ws-payload-length", "125",
                "--expect-body-length", "125"]
        return cmd
    cmd += ["--method", case["method"], "--path", case["path"],
            "--expect-status", str(case["expect_status"]),
            "--expect-body-length", str(len(case["expect_body"])),
            "--expect-content-type", case["expect_ct"]]
    for hname, hvalue in case["headers"]:
        cmd += ["--header", hname + ": " + hvalue]
    for hname, hvalue in case["expect_headers"]:
        cmd += ["--expect-header", hname + ":" + (" " + hvalue if hvalue else "")]
    if case["body"] is not None:
        cmd += ["--body", case["body"].decode("ascii")]
    if case["name"] != "file":
        cmd += ["--expect-body", case["expect_body"].decode("ascii")]
    return cmd


def children_cpu():
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return usage.ru_utime + usage.ru_stime


def run_sample(name, case, depth, connections, rnd, loops, load_loops,
               seconds, server_cpus, client_cpus):
    sample = {"server": name, "case": case["name"], "depth": depth,
              "connections": connections, "round": rnd, "loops": loops,
              "ok": False, "error": ""}
    handle, error = start_server(name, loops, server_cpus)
    if handle is None:
        sample["error"] = error
        return sample
    try:
        time.sleep(0.2)
        idle = idle_kib(handle.pids())
        cpu_before, _rss = read_tree(handle.pids())
        client_before = children_cpu()
        sampler = PeakSampler(handle.pids())
        sampler.start()
        cmd = taskset_wrap(load_command(handle.port, case, depth, connections,
                                        load_loops, seconds), client_cpus)
        result = None
        try:
            result = subprocess.run(cmd, capture_output=True, text=True,
                                    timeout=seconds + 30)
        except subprocess.TimeoutExpired:
            sample["error"] = "load generator timed out"
        sampler.stop_event.set()
        sampler.join(timeout=5)
        cpu_after, _rss = read_tree(handle.pids())
        client_cpu = children_cpu() - client_before
        sample["idle_kib"] = idle
        sample["peak_kib"] = int(sampler.peak_kib)
        sample["client_cpu_s"] = round(client_cpu, 6)
        denom = max(1, len(client_cpus)) if client_cpus else 1
        sample["client_busy"] = (client_cpu / seconds) / denom if seconds > 0 else 0.0
        if result is not None:
            sample["returncode"] = result.returncode
            lines = [ln for ln in (result.stdout or "").splitlines() if ln.strip()]
            parsed = None
            if lines:
                try:
                    parsed = json.loads(lines[-1])
                except ValueError:
                    parsed = None
            if parsed is None:
                sample["error"] = "no JSON from the load generator: " + (result.stderr or "")[-500:]
            else:
                for key in ("requests", "answered", "errors", "wrong", "missing", "seconds",
                            "req_s", "p50_us", "p95_us", "p99_us", "max_us"):
                    if key in parsed:
                        sample[key] = parsed[key]
                cpu_s = cpu_after - cpu_before
                requests = int(parsed.get("requests", 0))
                # The CPU time covers the warm-up too, so it is divided by every answer.
                answered = int(parsed.get("answered", 0))
                sample["cpu_us"] = (cpu_s / answered * 1e6) if answered > 0 and cpu_s >= 0 else -1
                sample["ok"] = (result.returncode == 0 and int(parsed.get("errors", 1)) == 0
                                and requests > 0)
    finally:
        handle.stop()
    return sample
