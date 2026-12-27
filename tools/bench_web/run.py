#!/usr/bin/env python3
"""Compare onaz:ono with Bun.serve, Hono on Bun and Go net/http on one machine.

Standard library only. Builds the Odin and Go programs into
build/.tmp/bench_web/, then for every server, case, pipeline depth and
connection count starts the server, waits until it answers, samples its
CPU time and memory from /proc, runs the load generator, and stops only
the processes it started. Rounds run in turns (a, b, c, a, b, c) and the
tables and results.json carry medians and ranges.
"""

import argparse
import base64
import hashlib
import http.client
import json
import os
import resource
import shutil
import socket
import statistics
import subprocess
import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parent.parent
OUT = REPO / "build" / ".tmp" / "bench_web"
LOAD_EXE = OUT / "load"
ONO_EXE = OUT / "ono_server"
GO_EXE = OUT / "go_server"
BUN_AOT_EXE = OUT / "bun_aot_server"
BUN_JS = ROOT / "servers" / "bun" / "server.js"
HONO_JS = ROOT / "servers" / "hono" / "server.js"
GO_DIR = ROOT / "servers" / "go"
CLK_TCK = os.sysconf("SC_CLK_TCK") if hasattr(os, "sysconf") else 100

CONNECTIONS = [1, 16, 64]
DEPTHS = [1, 16]
TEXT_CT = "text/plain; charset=utf-8"
JSON_CT = "application/json"
FILE_CT = "application/octet-stream"
FILE_BODY = bytes(97 + (i % 26) for i in range(64 * 1024))
WS_PAYLOAD = bytes(97 + (i % 26) for i in range(125))


def make_cases():
    root = b"Hello, World!"
    user_body = b'{"id":"12345","name":"user"}'
    json_body = b'{"name":"user","age":36}'
    return [
        {"name": "root", "method": "GET", "path": "/", "headers": [],
         "body": None, "ws": False, "expect_status": 200,
         "expect_body": root, "expect_ct": TEXT_CT, "expect_headers": []},
        {"name": "static", "method": "GET", "path": "/static", "headers": [],
         "body": None, "ws": False, "expect_status": 200,
         "expect_body": root, "expect_ct": TEXT_CT, "expect_headers": []},
        {"name": "user", "method": "GET", "path": "/user/12345", "headers": [],
         "body": None, "ws": False, "expect_status": 200,
         "expect_body": user_body, "expect_ct": JSON_CT, "expect_headers": []},
        {"name": "json", "method": "POST", "path": "/json",
         "headers": [("Content-Type", JSON_CT)], "body": json_body, "ws": False,
         "expect_status": 200, "expect_body": json_body, "expect_ct": JSON_CT,
         "expect_headers": []},
        {"name": "file", "method": "GET", "path": "/file", "headers": [],
         "body": None, "ws": False, "expect_status": 200,
         "expect_body": FILE_BODY, "expect_ct": FILE_CT, "expect_headers": []},
        {"name": "mw", "method": "GET", "path": "/mw",
         "headers": [("Origin", "http://bench.local")], "body": None, "ws": False,
         "expect_status": 200, "expect_body": root, "expect_ct": TEXT_CT,
         "expect_headers": [("X-Request-Id", ""), ("Access-Control-Allow-Origin", "*"),
                            ("Server-Timing", "")]},
        {"name": "ws", "method": "GET", "path": "/ws", "headers": [],
         "body": None, "ws": True, "expect_status": 101,
         "expect_body": WS_PAYLOAD, "expect_ct": "", "expect_headers": []},
    ]


ALL_CASES = make_cases()
SERVER_NAMES = ["ono", "bun", "bun-aot", "hono", "go"]


# --------------------------------------------------------------------------
# small helpers

def median_of(values, default=0.0):
    vals = [v for v in values if v is not None]
    if not vals:
        return default
    return float(statistics.median(vals))


def read_stat(pid):
    try:
        text = Path("/proc", str(pid), "stat").read_text()
    except OSError:
        return None
    at = text.rfind(")")
    if at < 0:
        return None
    rest = text[at + 2:].split()
    if len(rest) < 13:
        return None
    try:
        ppid = int(rest[1])
        ticks = int(rest[11]) + int(rest[12])
    except ValueError:
        return None
    return ppid, ticks / CLK_TCK


def tree_pids(roots):
    children = {}
    try:
        names = os.listdir("/proc")
    except OSError:
        return list(roots)
    for name in names:
        if not name.isdigit():
            continue
        got = read_stat(int(name))
        if got is None:
            continue
        children.setdefault(got[0], []).append(int(name))
    seen = []
    stack = list(roots)
    have = set()
    while stack:
        pid = stack.pop()
        if pid in have:
            continue
        have.add(pid)
        seen.append(pid)
        stack.extend(children.get(pid, []))
    return seen


def read_tree(roots):
    """(cpu_seconds, rss_kib) summed over the roots and their children."""
    pids = tree_pids(roots)
    cpu = 0.0
    rss = 0
    for pid in pids:
        got = read_stat(pid)
        if got is not None:
            cpu += got[1]
        try:
            status = Path("/proc", str(pid), "status").read_text()
        except OSError:
            continue
        for line in status.splitlines():
            if line.startswith("VmRSS:"):
                try:
                    rss += int(line.split()[1])
                except (IndexError, ValueError):
                    pass
                break
    return cpu, rss


def free_port():
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def version_line(cmd):
    if shutil.which(cmd[0]) is None:
        return "not found"
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return "unknown"
    text = (out.stdout or out.stderr or "").strip().splitlines()
    return text[0] if text else "unknown"


def cpu_model():
    try:
        for line in Path("/proc/cpuinfo").read_text().splitlines():
            if line.startswith("model name"):
                return line.split(":", 1)[1].strip()
    except OSError:
        pass
    return "unknown"


def environment():
    try:
        loadavg = list(os.getloadavg())
    except OSError:
        loadavg = []
    return {
        "cpu_model": cpu_model(),
        "cpus": os.cpu_count() or 1,
        "load_average": loadavg,
        "python": sys.version.split()[0],
        "odin": version_line(["odin", "version"]),
        "bun": version_line(["bun", "--version"]),
        "go": version_line(["go", "version"]),
        "taskset": shutil.which("taskset") is not None,
    }


def hono_installed():
    for base in (ROOT, ROOT.parent, REPO):
        if (base / "node_modules" / "hono").is_dir():
            return True
    return False


def split_cpus(server_cores):
    """Splits the physical cores: whole cores for the server, the other ones for the client.

    server_cores 0 gives the server half of the cores. Two logical CPUs of one core
    are never shared between server and client, because they slow each other down."""
    cores = {}
    for cpu in sorted(os.sched_getaffinity(0)):
        try:
            key = Path(f"/sys/devices/system/cpu/cpu{cpu}/topology/thread_siblings_list").read_text().strip()
        except OSError:
            key = str(cpu)
        cores.setdefault(key, []).append(cpu)
    groups = list(cores.values())
    if len(groups) < 2:
        return [], []
    count = server_cores if server_cores > 0 else len(groups) // 2
    server = [cpu for group in groups[:count] for cpu in group]
    client = [cpu for group in groups[count:] for cpu in group]
    return server, client


def taskset_wrap(cmd, cpus):
    if cpus and shutil.which("taskset"):
        return ["taskset", "-c", ",".join(str(c) for c in cpus)] + list(cmd)
    return list(cmd)


def median_kib(samples, key):
    return int(median_of([s.get(key) for s in samples], -1))


# --------------------------------------------------------------------------
# builds

def run_build(cmd, cwd, label):
    print("build:", label, flush=True)
    try:
        done = subprocess.run(cmd, cwd=str(cwd), capture_output=True, text=True)
    except OSError as exc:
        print("build failed:", label, exc, file=sys.stderr)
        return False
    if done.returncode != 0:
        print("build failed:", label, file=sys.stderr)
        sys.stderr.write((done.stdout or "")[-4000:])
        sys.stderr.write((done.stderr or "")[-4000:])
        return False
    return True


def odin_build(source, exe):
    return ["odin", "build", source, "-collection:onaz=lib", "-o:speed",
            "-lto:thin", "-min-link-libs", "-out:" + str(exe)]


def build_all(selected):
    OUT.mkdir(parents=True, exist_ok=True)
    available = {}
    reasons = {}
    if not run_build(odin_build("tools/bench_web/load", LOAD_EXE), REPO, "load generator"):
        print("the load generator did not build; nothing to measure", file=sys.stderr)
        sys.exit(1)
    if "ono" in selected:
        ok = run_build(odin_build("tools/bench_web/servers/ono", ONO_EXE), REPO, "ono server")
        available["ono"] = ok
        if not ok:
            reasons["ono"] = "build failed"
    bun_ok = shutil.which("bun") is not None
    if "bun" in selected:
        available["bun"] = bun_ok
        if not bun_ok:
            reasons["bun"] = "bun not found"
    if "bun-aot" in selected:
        # The same server.js, compiled to machine code at build time (experimental in Bun).
        ok = bun_ok and run_build(["bun", "build", "--compile", "--aot", "--production", "--minify",
                                   "--outfile=" + str(BUN_AOT_EXE), str(BUN_JS)], REPO, "bun ahead-of-time server")
        available["bun-aot"] = ok
        if not ok:
            reasons["bun-aot"] = "bun not found, or it cannot build with --aot"
    if "hono" in selected:
        if not bun_ok:
            available["hono"] = False
            reasons["hono"] = "bun not found"
        elif not hono_installed():
            available["hono"] = False
            reasons["hono"] = "skipped: hono is not installed"
            print("hono: skipped (hono is not installed)", flush=True)
        else:
            available["hono"] = True
    if "go" in selected:
        if shutil.which("go") is None:
            available["go"] = False
            reasons["go"] = "go not found"
        else:
            ok = run_build(["go", "build", "-o", str(GO_EXE), "."], GO_DIR, "go server")
            available["go"] = ok
            if not ok:
                reasons["go"] = "build failed"
    for name in selected:
        available.setdefault(name, False)
    return available, reasons


# --------------------------------------------------------------------------
# server lifecycle (only processes started here are ever stopped)

class ServerHandle:
    def __init__(self, name, procs, port, log_handle):
        self.name = name
        self.procs = procs
        self.port = port
        self.log_handle = log_handle

    def pids(self):
        return [proc.pid for proc in self.procs]

    def exited(self):
        return any(proc.poll() is not None for proc in self.procs)

    def stop(self):
        for proc in self.procs:
            if proc.poll() is None:
                try:
                    proc.terminate()
                except OSError:
                    pass
        for proc in self.procs:
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                try:
                    proc.kill()
                except OSError:
                    pass
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    pass
        try:
            self.log_handle.close()
        except OSError:
            pass


def server_commands(name, port, loops):
    if name == "ono":
        return [[str(ONO_EXE), "--port", str(port), "--loops", str(loops)]]
    if name == "go":
        return [[str(GO_EXE), "--port", str(port), "--loops", str(loops)]]
    if name == "bun":
        count = max(1, loops)
        return [["bun", str(BUN_JS), "--port", str(port), "--loops", "1"]
                for _ in range(count)]
    if name == "bun-aot":
        return [[str(BUN_AOT_EXE), "--port", str(port), "--loops", "1"]
                for _ in range(max(1, loops))]
    if name == "hono":
        count = max(1, loops)
        return [["bun", str(HONO_JS), "--port", str(port), "--loops", "1"]
                for _ in range(count)]
    raise ValueError(name)


def http_request(port, method, path, body=None, headers=None, timeout=5):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=timeout)
    try:
        conn.request(method, path, body=body, headers=headers or {})
        resp = conn.getresponse()
        data = resp.read()
        return resp.status, resp.msg, data
    finally:
        conn.close()


def wait_ready(handle, timeout=15):
    deadline = time.time() + timeout
    while time.time() < deadline:
        if handle.exited():
            return False
        try:
            status, _msg, body = http_request(handle.port, "GET", "/", timeout=1)
            if status == 200 and body == b"Hello, World!":
                return True
        except (OSError, http.client.HTTPException):
            pass
        time.sleep(0.05)
    return False


def start_server(name, loops, cpus):
    port = free_port()
    log_handle = open(OUT / ("server-" + name + ".log"), "ab")
    procs = []
    try:
        for cmd in server_commands(name, port, loops):
            proc = subprocess.Popen(taskset_wrap(cmd, cpus), stdout=log_handle,
                                    stderr=subprocess.STDOUT, cwd=str(REPO))
            procs.append(proc)
        handle = ServerHandle(name, procs, port, log_handle)
        if not wait_ready(handle):
            handle.stop()
            return None, "server did not answer on port " + str(port)
        return handle, ""
    except OSError as exc:
        for proc in procs:
            if proc.poll() is None:
                proc.terminate()
        try:
            log_handle.close()
        except OSError:
            pass
        return None, str(exc)


# --------------------------------------------------------------------------
# correctness: the same bytes from every server, checked against constants

def check_http_case(port, case):
    headers = dict(case["headers"])
    body = case["body"]
    try:
        status, msg, data = http_request(port, case["method"], case["path"],
                                         body=body, headers=headers)
    except (OSError, http.client.HTTPException) as exc:
        return False, repr(exc)
    if status != case["expect_status"]:
        return False, "status " + str(status) + " != " + str(case["expect_status"])
    if data != case["expect_body"]:
        return False, "body differs (" + str(len(data)) + " bytes)"
    ctype = msg.get("Content-Type")
    if case["expect_ct"] and ctype != case["expect_ct"]:
        return False, "content-type " + repr(ctype)
    for hname, hvalue in case["expect_headers"]:
        got = msg.get(hname)
        if hvalue:
            if got != hvalue:
                return False, "header " + hname + " is " + repr(got)
        elif not got:
            return False, "header " + hname + " missing"
    return True, ""


def recv_exact(sock, count):
    chunks = []
    got = 0
    while got < count:
        piece = sock.recv(count - got)
        if not piece:
            raise ConnectionError("closed early")
        chunks.append(piece)
        got += len(piece)
    return b"".join(chunks)


def check_ws_case(port):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=5) as sock:
            sock.settimeout(5)
            key = base64.b64encode(os.urandom(16)).decode("ascii")
            request = (
                "GET /ws HTTP/1.1\r\nHost: 127.0.0.1:" + str(port) + "\r\n"
                "Upgrade: websocket\r\nConnection: Upgrade\r\n"
                "Sec-WebSocket-Key: " + key + "\r\nSec-WebSocket-Version: 13\r\n\r\n"
            )
            sock.sendall(request.encode("ascii"))
            head = b""
            while b"\r\n\r\n" not in head:
                piece = sock.recv(1)
                if not piece:
                    return False, "handshake closed"
                head += piece
            if not head.startswith(b"HTTP/1.1 101"):
                return False, "handshake: " + head.split(b"\r\n", 1)[0].decode("latin1")
            accept_src = hashlib.sha1(
                (key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode("ascii")).digest()
            if base64.b64encode(accept_src).decode("ascii") not in head.decode("latin1"):
                return False, "bad Sec-WebSocket-Accept"
            mask = os.urandom(4)
            masked = bytes(b ^ mask[i % 4] for i, b in enumerate(WS_PAYLOAD))
            sock.sendall(bytes([0x81, 0x80 | len(WS_PAYLOAD)]) + mask + masked)
            first = recv_exact(sock, 2)
            if first[0] & 0x0f != 1 or first[1] & 0x80:
                return False, "bad echo frame header"
            length = first[1] & 0x7f
            if length == 126:
                length = int.from_bytes(recv_exact(sock, 2), "big")
            payload = recv_exact(sock, length)
            if payload != WS_PAYLOAD:
                return False, "echo payload differs"
            return True, ""
    except (OSError, ConnectionError) as exc:
        return False, repr(exc)


def check_correctness(name, loops, cpus, cases):
    results = {}
    handle, error = start_server(name, loops, cpus)
    if handle is None:
        for case in cases:
            results[case["name"]] = {"ok": False, "error": error}
        return results
    try:
        for case in cases:
            if case["ws"]:
                ok, why = check_ws_case(handle.port)
            else:
                ok, why = check_http_case(handle.port, case)
            results[case["name"]] = {"ok": ok, "error": why}
    finally:
        handle.stop()
    return results


# --------------------------------------------------------------------------
# one measured sample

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


# --------------------------------------------------------------------------
# tables

def fmt_range(samples, key):
    vals = [s[key] for s in samples if s.get(key) is not None]
    if not vals:
        return "-"
    return f"{min(vals):,.0f}..{max(vals):,.0f}"


def print_tables(cases, servers, samples, skipped):
    for case in cases:
        print()
        print("### " + case["name"] + " (" + case["method"] + " " + case["path"] + ")")
        print()
        print("| depth | conn | server | req/s (median, range) | CPU us/req | "
              "p50 us | p95 us | p99 us | max us | peak KiB | idle KiB | flags |")
        print("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")
        for depth in DEPTHS:
            for connections in CONNECTIONS:
                for name in servers:
                    group = [s for s in samples if s["server"] == name
                             and s["case"] == case["name"] and s["depth"] == depth
                             and s["connections"] == connections]
                    good = [s for s in group if s.get("ok")]
                    label = name
                    if name in skipped:
                        print(f"| {depth} | {connections} | {label} | skipped: "
                              f"{skipped[name]} | - | - | - | - | - | - | - | skipped |")
                        continue
                    if not good:
                        print(f"| {depth} | {connections} | {label} | - | - | - | - | - | - | - | - | FAILED |")
                        continue
                    flags = []
                    if any(s.get("client_busy", 0) > 0.85 for s in group):
                        flags.append("CLIENT-BOUND")
                    if any(not s.get("ok") for s in group):
                        flags.append("FAILED")
                    cpu = median_of([s.get("cpu_us") for s in good], -1)
                    cpu_text = f"{cpu:.3f}" if cpu >= 0 else "n/a"
                    print(f"| {depth} | {connections} | {label} | "
                          f"{median_of([s.get('req_s') for s in good]):,.0f} ({fmt_range(good, 'req_s')}) | "
                          f"{cpu_text} | {median_of([s.get('p50_us') for s in good]):.1f} | "
                          f"{median_of([s.get('p95_us') for s in good]):.1f} | "
                          f"{median_of([s.get('p99_us') for s in good]):.1f} | "
                          f"{max(s.get('max_us', 0) for s in good):.1f} | "
                          f"{median_kib(good, 'peak_kib')} | {median_kib(good, 'idle_kib')} | "
                          f"{' '.join(flags) if flags else '-'} |")


def summary_lines(cases, servers, samples):
    """One Markdown row per case and server, taken where its median req/s was highest."""
    lines = ["| case | server | max req/s | CPU ms per 1000 requests | p99 us | peak MiB | idle MiB | "
             "at depth x connections | flags |",
             "| --- | --- | --- | --- | --- | --- | --- | --- | --- |"]
    for case in cases:
        for name in servers:
            best = None
            for depth in DEPTHS:
                for connections in CONNECTIONS:
                    good = [s for s in samples if s["server"] == name and s.get("ok")
                            and s["case"] == case["name"] and s["depth"] == depth
                            and s["connections"] == connections]
                    rate = median_of([s.get("req_s") for s in good])
                    if good and (best is None or rate > best[0]):
                        best = (rate, depth, connections, good)
            if best is None:
                lines.append(f"| {case['name']} | {name} | - | - | - | - | - | - | NOT MEASURED |")
                continue
            rate, depth, connections, good = best
            # Microseconds for one request are the same number as milliseconds for 1000.
            cpu = median_of([s.get("cpu_us") for s in good], -1)
            peak = max(s.get("peak_kib", 0) for s in samples
                       if s["server"] == name and s["case"] == case["name"]) / 1024
            idle = median_kib(good, "idle_kib") / 1024
            flag = "CLIENT-BOUND" if any(s.get("client_busy", 0) > 0.85 for s in good) else "-"
            lines.append(f"| {case['name']} | {name} | {rate:,.0f} | {cpu:.2f} | "
                         f"{median_of([s.get('p99_us') for s in good]):.0f} | {peak:.1f} | {idle:.1f} | "
                         f"{depth} x {connections} | {flag} |")
    return lines


def record_text(env, loops, args, lines):
    """The Markdown text of one recorded run: the machine, the settings and the summary."""
    load = ", ".join(f"{v:.2f}" for v in env["load_average"])
    head = [f"## {time.strftime('%Y-%m-%d %H:%M')}, {loops} server loop(s)", "",
            f"- CPU: {env['cpu_model']}, {env['cpus']} logical CPUs",
            f"- Versions: odin {env['odin']}, bun {env['bun']}, {env['go']}",
            f"- {args.rounds} rounds of {args.seconds:g} s; load average before the start: {load}", ""]
    return "\n".join(head + lines) + "\n"


# --------------------------------------------------------------------------

def main():
    parser = argparse.ArgumentParser(description="ono vs Bun vs Hono vs Go benchmark")
    parser.add_argument("--cases", default="", help="comma list of case names or parts")
    parser.add_argument("--servers", default="", help="comma list: ono,bun,bun-aot,hono,go")
    parser.add_argument("--seconds", type=float, default=3.0, help="measured seconds per run")
    parser.add_argument("--rounds", type=int, default=3, help="rounds per combination")
    parser.add_argument("--loops", default="all", help="server loops: 1 or all (or a number)")
    parser.add_argument("--record", default="", help="append the summary to this Markdown file")
    args = parser.parse_args()

    if args.seconds <= 0 or args.rounds < 1:
        parser.error("--seconds must be > 0 and --rounds >= 1")

    if args.cases.strip():
        wanted = [part.strip() for part in args.cases.split(",") if part.strip()]
        cases = [c for c in ALL_CASES if any(w in c["name"] for w in wanted)]
    else:
        cases = list(ALL_CASES)
    if not cases:
        parser.error("no case matches --cases")

    if args.servers.strip():
        servers = [part.strip() for part in args.servers.split(",") if part.strip()]
        bad = [s for s in servers if s not in SERVER_NAMES]
        if bad:
            parser.error("unknown servers: " + ", ".join(bad))
    else:
        servers = list(SERVER_NAMES)

    ncpu = os.cpu_count() or 1
    server_cpus, client_cpus = split_cpus(1 if args.loops == "1" else 0)
    if args.loops == "all":
        loops = len(server_cpus) if server_cpus else 1
        load_loops = len(client_cpus) if client_cpus else 1
    else:
        try:
            loops = int(args.loops)
        except ValueError:
            parser.error("--loops must be 1, a number, or all")
        if loops < 1:
            parser.error("--loops must be >= 1")
        load_loops = min(loops, len(client_cpus)) if client_cpus else 1

    env = environment()
    print("cpu: " + env["cpu_model"] + ", " + str(env["cpus"]) + " cores")
    print("versions: odin " + env["odin"] + " | bun " + env["bun"] + " | go " + env["go"])
    print("load average: " + ", ".join(f"{v:.2f}" for v in env["load_average"]))
    print(f"server cpus: {server_cpus} | client cpus: {client_cpus}")
    print(f"loops={loops} load_loops={load_loops} seconds={args.seconds} rounds={args.rounds}")
    if env["load_average"] and env["load_average"][0] > 1:
        print("WARNING: the 1-minute load average is over 1; results will be "
              "depressed by other work on this machine.", file=sys.stderr)
        env["load_warning"] = "load average over 1 at start"
    if not env["taskset"]:
        print("note: taskset not found; server and client are not pinned", file=sys.stderr)

    available, reasons = build_all(servers)
    skipped = {}
    for name in servers:
        if not available.get(name, False):
            skipped[name] = reasons.get(name, "unavailable")
            print(name + ": " + skipped[name], flush=True)

    correctness = {}
    runnable = []
    for name in servers:
        if name in skipped:
            continue
        print("correctness:", name, flush=True)
        correctness[name] = check_correctness(name, loops, server_cpus, cases)
        bad = [c["name"] for c in cases if not correctness[name][c["name"]]["ok"]]
        if bad:
            print(name + " failed correctness for: " + ", ".join(bad), file=sys.stderr)
            for cname in bad:
                print("  " + cname + ": " + correctness[name][cname]["error"], file=sys.stderr)
        runnable.append(name)

    total = args.rounds * len(DEPTHS) * len(CONNECTIONS) * len(cases) * len(runnable)
    done = 0
    samples = []
    for case in cases:
        for depth in DEPTHS:
            for connections in CONNECTIONS:
                for rnd in range(args.rounds):
                    for name in runnable:
                        if not correctness[name][case["name"]]["ok"]:
                            continue
                        done += 1
                        print(f"[{done}/{total}] {name} {case['name']} "
                              f"depth={depth} conn={connections} round={rnd + 1}", flush=True)
                        sample = run_sample(name, case, depth, connections, rnd,
                                            loops, load_loops, args.seconds,
                                            server_cpus, client_cpus)
                        samples.append(sample)
                        if not sample.get("ok"):
                            print("  FAILED: " + str(sample.get("error", "")), file=sys.stderr)

    results = {
        "environment": env,
        "config": {"seconds": args.seconds, "rounds": args.rounds, "loops": loops,
                   "server_cpus": server_cpus, "client_cpus": client_cpus,
                   "load_loops": load_loops, "servers": servers,
                   "cases": [c["name"] for c in cases],
                   "connections": CONNECTIONS, "depths": DEPTHS,
                   "skipped": skipped},
        "correctness": correctness,
        "samples": samples,
    }
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "results.json").write_text(json.dumps(results, indent=2) + "\n")

    print_tables(cases, servers, samples, skipped)
    lines = summary_lines(cases, runnable, samples)
    print("\n### summary: every server at its best\n")
    print("\n".join(lines))
    if args.record:
        with open(args.record, "a", encoding="utf-8") as out:
            out.write("\n" + record_text(env, loops, args, lines))
        print("recorded in " + args.record)
    print()
    print("results: " + str(OUT / "results.json"))

    failed = any(not s.get("ok") for s in samples)
    wrong = [c["name"] for name in runnable
             for c in cases if not correctness[name][c["name"]]["ok"]]
    hard_skip = any(name not in ("hono", "bun-aot") for name in skipped)
    if failed or wrong or hard_skip or not any(s.get("ok") for s in samples):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
