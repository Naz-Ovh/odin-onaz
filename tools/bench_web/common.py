"""Cases, servers, levels and small helpers of the comparison."""

import os
import shutil
import socket
import statistics
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parent.parent
OUT = REPO / "build" / ".tmp" / "bench_web"
LOAD_EXE = OUT / "load"
ONO_EXE = OUT / "ono_server"
GO_EXE = OUT / "go_server"
BUN_AOT_EXE = OUT / "bun_aot_server"
BARE_C_EXE = OUT / "bare_c_server"
BARE_ODIN_EXE = OUT / "bare_odin_server"
ODIN_LOOP_EXE = OUT / "odin_loop_server"
ODIN_HTTP_EXE = OUT / "odin_http_server"
DROGON_EXE = OUT / "drogon_server"
UWS_EXE = OUT / "uws_server"
H2O_EXE = OUT / "h2o_server"
ACTIX_TARGET = OUT / "cargo"
ACTIX_EXE = ACTIX_TARGET / "release" / "actix_bench"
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
SERVER_NAMES = ["ono", "bun", "bun-aot", "hono", "go", "actix", "drogon",
                "uws", "h2o", "odin-http", "bare-c", "bare-odin", "odin-loop"]
LEVELS = ["bare", "library", "framework"]
SERVER_LEVEL = {
    "ono": "framework", "bun": "framework", "bun-aot": "framework",
    "hono": "framework", "actix": "framework", "drogon": "framework",
    "go": "library", "uws": "library", "h2o": "library", "odin-http": "library",
    "bare-c": "bare", "bare-odin": "bare", "odin-loop": "bare",
}
# Our own program of each level, shown in bold in the tables and summary.
OUR_SERVER = {"framework": "ono", "library": "odin-http", "bare": "odin-loop"}
ALL_CASE_NAMES = {c["name"] for c in ALL_CASES}


def supported_cases(name):
    """The cases a server answers; the rest are reported as not supported."""
    if name in ("bare-c", "bare-odin", "odin-loop"):
        return {"root", "static"}
    if name == "h2o":
        return ALL_CASE_NAMES - {"ws"}
    return set(ALL_CASE_NAMES)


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
        "gcc": version_line(["gcc", "--version"]),
        "g++": version_line(["g++", "--version"]),
        "cargo": version_line(["cargo", "--version"]),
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
