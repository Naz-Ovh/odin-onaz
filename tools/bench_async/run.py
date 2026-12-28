#!/usr/bin/env python3
"""Compare onaz:task/async with Go goroutines on the same work in both programs.

Standard library only. Builds the Odin and Go case programs into
build/.tmp/bench_async/, then runs every case with 1 runtime thread and with
all threads, for several rounds in mixed order. Each run is a fresh process.
Wall time is measured here and CPU time comes from the system when the process
ends, so nothing disturbs a running case. The case itself prints its peak memory
(VmHWM) and its live thread count just before it ends. A sample whose checksum or printed sizes do not
match what this file asked for is shown as FAILED, never left out.
"""

import argparse
import json
import os
import shutil
import statistics
import subprocess
import sys
import threading
import time
from pathlib import Path

sys.dont_write_bytecode = True  # keeps __pycache__ out of the repository

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parent.parent
OUT = REPO / "build" / ".tmp" / "bench_async"
ODIN_DIR = ROOT / "odin"
GO_DIR = ROOT / "go"
LANGS = ["odin", "go"]
CONFIGS = [("1", 1), ("all", 0)]
MASK64 = (1 << 64) - 1
# Printed sizes are the argument names with "-" turned into "_".
CASES = [
    {"name": "spawn", "program": "spawn",
     "full": {"n": 1000000, "group": 1000}, "quick": {"n": 2000, "group": 100},
     "timeout_s": 300, "extra": ["n", "group"]},
    {"name": "yield", "program": "yield",
     "full": {"tasks": 1000, "yields": 1000}, "quick": {"tasks": 100, "yields": 100},
     "timeout_s": 300, "extra": ["tasks", "yields"]},
    {"name": "sleep-100k", "program": "sleep",
     "full": {"tasks": 100000, "sleep-ms": 1000}, "quick": {"tasks": 2000, "sleep-ms": 10},
     "timeout_s": 180, "extra": ["tasks", "sleep_ms"]},
    {"name": "sleep-10k", "program": "sleep",
     "full": {"tasks": 10000, "sleep-ms": 1000}, "quick": {"tasks": 200, "sleep-ms": 10},
     "timeout_s": 180, "extra": ["tasks", "sleep_ms"]},
    {"name": "sleep_work-100k", "program": "sleep_work",
     "full": {"tasks": 100000, "sleep-ms": 1000}, "quick": {"tasks": 2000, "sleep-ms": 10},
     "timeout_s": 180, "extra": ["tasks", "sleep_ms"]},
    {"name": "sleep_work-10k", "program": "sleep_work",
     "full": {"tasks": 10000, "sleep-ms": 1000}, "quick": {"tasks": 200, "sleep-ms": 10},
     "timeout_s": 180, "extra": ["tasks", "sleep_ms"]},
    {"name": "fan", "program": "fan",
     "full": {"depth": 18}, "quick": {"depth": 10},
     "timeout_s": 300, "extra": ["depth"]},
    {"name": "compute", "program": "compute",
     "full": {"parts": 64, "iters": 20000000}, "quick": {"parts": 8, "iters": 200000},
     "timeout_s": 300, "extra": ["parts", "iters", "samples", "p50_ns", "p99_ns", "max_ns"]},
    {"name": "stuck", "program": "stuck",
     "full": {"tasks": 1000, "timeout-ms": 5000}, "quick": {"tasks": 100, "timeout-ms": 200},
     "timeout_from_ms": True, "extra": ["finished", "tasks", "timeout_ms"]},
    {"name": "idle", "program": "idle",
     "full": {"timeout-ms": 5000}, "quick": {"timeout-ms": 200},
     "timeout_from_ms": True, "extra": ["timeout_ms"]},
]

_sleep_work_cache = {}


def fan_expected(depth):
    """Sum of leaf values of the fan tree, by level sums."""
    count = 1
    sum_v = 0
    for _ in range(depth):
        sum_v = 4 * sum_v + 3 * count
        count *= 2
    return sum_v + count


def xorshift_step(x):
    """One step of the heavy part's chain."""
    x ^= (x << 13) & MASK64
    x ^= x >> 7
    return x ^ ((x << 17) & MASK64)


def apply_bits(matrix, x):
    """Multiply a 64x64 bit matrix, stored as the images of the single bits, with x."""
    out = 0
    while x:
        low = x & -x
        out ^= matrix[low.bit_length() - 1]
        x ^= low
    return out


def xorshift_power(n):
    """The bit matrix of n steps. Every step is linear over bits, so squaring works."""
    result = [1 << i for i in range(64)]
    base = [xorshift_step(1 << i) for i in range(64)]
    while n > 0:
        if n & 1:
            result = [apply_bits(base, column) for column in result]
        base = [apply_bits(base, column) for column in base]
        n >>= 1
    return result


def compute_expected(parts, iters):
    """Sum of the heavy part results, with wrapping u64 arithmetic."""
    matrix = xorshift_power(iters)
    total = 0
    for i in range(parts):
        seed = ((i + 1) * 0x9E3779B97F4A7C15) & MASK64
        seed ^= 0xA0761D6478BD642F
        total = (total + apply_bits(matrix, seed)) & MASK64
    return total


def sleep_work_expected(tasks):
    """Sum of the formatted texts, formatted exactly as the cases format them."""
    if tasks not in _sleep_work_cache:
        total = 0
        for i in range(tasks):
            text = f"user-{i} score={i * 0.5 + 0.25:.3f}"
            total += sum(text.encode("ascii"))
        _sleep_work_cache[tasks] = total
    return _sleep_work_cache[tasks]


def expected_checksum(case, params):
    """The checksum a correct run of this case prints for these sizes."""
    program = case["program"]
    if program == "spawn":
        return params["n"] * (params["n"] + 1)
    if program == "yield":
        return (params["tasks"] * (params["tasks"] + 1) // 2
                + params["tasks"] * params["yields"] * (params["yields"] - 1) // 2)
    if program == "sleep":
        return params["tasks"] * (params["tasks"] + 1) // 2
    if program == "sleep_work":
        return sleep_work_expected(params["tasks"])
    if program == "fan":
        return fan_expected(params["depth"])
    if program == "compute":
        return compute_expected(params["parts"], params["iters"])
    if program == "stuck":
        return params["tasks"]
    return params["timeout-ms"]  # idle


def case_timeout(case, params):
    if case.get("timeout_from_ms"):
        return params["timeout-ms"] / 1000 + 30
    return case["timeout_s"]


def parse_result(text):
    """The last 'result ...' line as fields, or None when there is none."""
    found = None
    for line in (text or "").splitlines():
        if line.startswith("result "):
            found = line
    if found is None:
        return None
    fields = {}
    for part in found.split()[1:]:
        if "=" in part:
            key, value = part.split("=", 1)
            fields[key] = value
    return fields


def run_one(lang, case, cfg_label, cfg_threads, rnd, quick, params):
    exe = OUT / f"{lang}_{case['program']}"
    args = [str(exe), f"--threads={cfg_threads}"]
    if quick:
        args.append("--quick")
    for key, value in params.items():
        args.append(f"--{key}={value}")
    sample = {"case": case["name"], "program": case["program"], "lang": lang,
              "threads_cfg": cfg_label, "round": rnd, "params": params,
              "ok": False, "error": "", "wall_s": 0.0, "cpu_s": 0.0,
              "peak_kib": -1, "os_threads": -1}
    timeout_s = case_timeout(case, params)
    out_path, err_path = OUT / "case.out", OUT / "case.err"
    with open(out_path, "wb") as out_file, open(err_path, "wb") as err_file:
        started = time.monotonic()
        try:
            proc = subprocess.Popen(args, stdout=out_file, stderr=err_file)
        except OSError as exc:
            sample["error"] = str(exc)
            return sample
        late = threading.Timer(timeout_s, proc.kill)
        late.start()
        _pid, status, usage = os.wait4(proc.pid, 0)
        wall = time.monotonic() - started
        late.cancel()
    proc.returncode = os.waitstatus_to_exitcode(status)
    if wall >= timeout_s:
        sample["error"] = f"timeout after {timeout_s:g} s"
    out = out_path.read_text(errors="replace")
    err = err_path.read_text(errors="replace")
    sample["wall_s"] = round(wall, 6)
    sample["cpu_s"] = round(usage.ru_utime + usage.ru_stime, 6)
    sample["returncode"] = proc.returncode
    fields = parse_result(out)
    if fields is None:
        if not sample["error"]:
            sample["error"] = "no result line: " + (err or "")[-500:]
        return sample
    for key, value in fields.items():
        if key == "case":
            continue
        try:
            sample[key] = int(value)
        except ValueError:
            sample[key] = value
    sample["peak_kib"] = sample.get("vmhwm_kib", -1)
    if sample["error"]:
        return sample
    if proc.returncode != 0:
        sample["error"] = f"exit {proc.returncode}"
        return sample
    expected = expected_checksum(case, params)
    if sample.get("checksum") != expected:
        sample["error"] = f"checksum {sample.get('checksum')} != expected {expected}"
        return sample
    for key, value in params.items():
        printed = fields.get(key.replace("-", "_"))
        if printed is None:
            sample["error"] = f"missing printed size {key}"
            return sample
        try:
            printed_int = int(printed)
        except ValueError:
            printed_int = None
        if printed_int != value:
            sample["error"] = f"printed {key}={printed} != asked {value}"
            return sample
    sample["ok"] = True
    return sample


def run_build(cmd, cwd, label):
    print("build: " + label, flush=True)
    try:
        done = subprocess.run(cmd, cwd=str(cwd), capture_output=True, text=True)
    except OSError as exc:
        print("build failed:", label, exc, file=sys.stderr)
        return False, str(exc)
    if done.returncode != 0:
        print("build failed:", label, file=sys.stderr)
        sys.stderr.write((done.stdout or "")[-4000:])
        sys.stderr.write((done.stderr or "")[-4000:])
        return False, ((done.stdout or "") + (done.stderr or ""))[-2000:]
    return True, ""


def exe_for(lang, program):
    return OUT / f"{lang}_{program}"


def build_all(langs, programs):
    """Builds every needed case program; returns (available, errors) by (lang, program)."""
    OUT.mkdir(parents=True, exist_ok=True)
    available = {}
    errors = {}
    if "odin" in langs:
        if shutil.which("odin") is None:
            for program in programs:
                available[("odin", program)] = False
                errors[("odin", program)] = "odin not found"
        else:
            for program in programs:
                exe = exe_for("odin", program)
                cmd = ["odin", "build", str(ODIN_DIR / program),
                       "-collection:onaz=lib", "-o:speed", "-lto:thin",
                       "-min-link-libs", "-microarch:native", "-out:" + str(exe)]
                ok, err = run_build(cmd, REPO, "odin " + program)
                available[("odin", program)] = ok
                errors[("odin", program)] = err
    if "go" in langs:
        if shutil.which("go") is None:
            for program in programs:
                available[("go", program)] = False
                errors[("go", program)] = "go not found"
        else:
            for program in programs:
                exe = exe_for("go", program)
                cmd = ["go", "build", "-o", str(exe), "./" + program]
                ok, err = run_build(cmd, GO_DIR, "go " + program)
                available[("go", program)] = ok
                errors[("go", program)] = err
    return available, errors


def median_of(samples, key):
    vals = [s[key] for s in samples if isinstance(s.get(key), (int, float))]
    if not vals:
        return None
    return float(statistics.median(vals))


def fmt_median(samples, key, spec="{:.3f}"):
    value = median_of(samples, key)
    if value is None:
        return "-"
    return spec.format(value)


def fmt_int(samples, key):
    value = median_of(samples, key)
    if value is None:
        return "-"
    return str(int(round(value)))


def extra_text(case, samples):
    parts = []
    for key in case["extra"]:
        if key in ("p50_ns", "p99_ns", "max_ns"):
            value = median_of(samples, key)
            if value is None:
                parts.append(key[:-3] + "_us=-")
            else:
                parts.append(key[:-3] + f"_us={value / 1000:.1f}")
        else:
            parts.append(key + "=" + fmt_int(samples, key))
    return ", ".join(parts)


def print_tables(cases, langs, samples, available):
    for case in cases:
        print()
        print("### " + case["name"] + " (" + case["program"] + ")")
        print()
        print("| lang | threads | wall s (median) | wall range s | cpu s | "
              "peak MiB | os threads | extra | status |")
        print("| --- | --- | --- | --- | --- | --- | --- | --- | --- |")
        for lang in langs:
            for cfg_label, _cfg_threads in CONFIGS:
                group = [s for s in samples if s["case"] == case["name"]
                         and s["lang"] == lang and s["threads_cfg"] == cfg_label]
                if not available.get((lang, case["program"]), False):
                    print(f"| {lang} | {cfg_label} | - | - | - | - | - | - | FAILED build |")
                    continue
                good = [s for s in group if s.get("ok")]
                if not good:
                    extra = extra_text(case, group) if group else "-"
                    print(f"| {lang} | {cfg_label} | - | - | - | - | - | {extra} | FAILED |")
                    continue
                walls = [s["wall_s"] for s in good]
                wall_text = f"{statistics.median(walls):.3f}"
                range_text = f"{min(walls):.3f}..{max(walls):.3f}"
                peak = median_of(good, "peak_kib")
                peak_text = "-" if peak is None or peak < 0 else f"{peak / 1024:.1f}"
                status = "-" if len(good) == len(group) else "FAILED"
                print(f"| {lang} | {cfg_label} | {wall_text} | {range_text} | "
                      f"{fmt_median(good, 'cpu_s')} | {peak_text} | "
                      f"{fmt_int(good, 'os_threads')} | {extra_text(case, good)} | {status} |")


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
    return {"cpu_model": cpu_model(), "cpus": os.cpu_count() or 1,
            "load_average": loadavg, "python": sys.version.split()[0],
            "odin": version_line(["odin", "version"]),
            "go": version_line(["go", "version"])}


def main():
    parser = argparse.ArgumentParser(description="odin async against Go goroutines")
    parser.add_argument("--quick", action="store_true", help="small sizes, 1 round by default")
    parser.add_argument("--rounds", type=int, default=None, help="rounds per combination")
    parser.add_argument("--cases", default="", help="comma list of case names or parts")
    parser.add_argument("--langs", default="odin,go", help="comma list: odin,go")
    args = parser.parse_args()

    if args.rounds is not None and args.rounds < 1:
        parser.error("--rounds must be >= 1")
    rounds = args.rounds if args.rounds is not None else (1 if args.quick else 2)

    langs = [part.strip() for part in args.langs.split(",") if part.strip()]
    bad = [lang for lang in langs if lang not in LANGS]
    if bad:
        parser.error("unknown langs: " + ", ".join(bad))
    if not langs:
        parser.error("--langs must name odin, go, or both")
    langs = [lang for lang in LANGS if lang in langs]

    if args.cases.strip():
        wanted = [part.strip() for part in args.cases.split(",") if part.strip()]
        cases = [c for c in CASES if any(w in c["name"] for w in wanted)]
    else:
        cases = list(CASES)
    if not cases:
        parser.error("no case matches --cases")
    programs = []
    for case in cases:
        if case["program"] not in programs:
            programs.append(case["program"])

    env = environment()
    print("cpu: " + env["cpu_model"] + ", " + str(env["cpus"]) + " cores")
    print("versions: odin " + env["odin"] + " | go " + env["go"] +
          " | python " + env["python"])
    print("load average: " + ", ".join(f"{v:.2f}" for v in env["load_average"]))
    print(f"langs={langs} threads configs=1,all rounds={rounds} quick={args.quick}")
    if env["load_average"] and env["load_average"][0] > 1:
        print("WARNING: the 1-minute load average is over 1; results will be "
              "depressed by other work on this machine.", file=sys.stderr)

    available, errors = build_all(langs, programs)
    for lang in langs:
        for program in programs:
            if not available.get((lang, program), False):
                print(lang + " " + program + ": FAILED build (" +
                      errors.get((lang, program), "unknown")[-300:] + ")", flush=True)

    jobs = []
    for rnd in range(rounds):
        round_jobs = []
        for case in cases:
            for lang in langs:
                for cfg_label, cfg_threads in CONFIGS:
                    round_jobs.append((case, lang, cfg_label, cfg_threads, rnd))
        if len(round_jobs) > 1 and rnd > 0:
            shift = (rnd * 7) % len(round_jobs)
            round_jobs = round_jobs[shift:] + round_jobs[:shift]
        jobs.extend(round_jobs)

    samples = []
    for done, (case, lang, cfg_label, cfg_threads, rnd) in enumerate(jobs, 1):
        params = case["quick" if args.quick else "full"]
        print(f"[{done}/{len(jobs)}] {lang} {case['name']} threads={cfg_label} "
              f"round={rnd + 1}", flush=True)
        if not available.get((lang, case["program"]), False):
            sample = {"case": case["name"], "program": case["program"], "lang": lang,
                      "threads_cfg": cfg_label, "round": rnd, "params": params,
                      "ok": False, "error": "build failed", "wall_s": 0.0,
                      "cpu_s": 0.0, "peak_kib": -1, "os_threads": -1}
        else:
            sample = run_one(lang, case, cfg_label, cfg_threads, rnd, args.quick, params)
        samples.append(sample)
        if not sample.get("ok"):
            print("  FAILED: " + str(sample.get("error", "")), file=sys.stderr)

    results = {"environment": env,
               "config": {"quick": args.quick, "rounds": rounds, "langs": langs,
                          "cases": [c["name"] for c in cases]},
               "samples": samples}
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "results.json").write_text(json.dumps(results, indent=2) + "\n")

    print_tables(cases, langs, samples, available)
    print()
    print("results: " + str(OUT / "results.json"))
    failed = [s for s in samples if not s.get("ok")]
    if failed:
        print(f"FAILED: {len(failed)} of {len(samples)} samples failed", file=sys.stderr)
        return 1
    print(f"all {len(samples)} samples ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
