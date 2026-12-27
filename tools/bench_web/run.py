#!/usr/bin/env python3
"""Compare onaz:ono with Bun.serve, Hono on Bun and Go net/http on one machine,
grouped by level (bare, library, framework) with the best native servers of
each level next to ours.

Standard library only. Builds the Odin and Go programs into
build/.tmp/bench_web/, then for every server, case, pipeline depth and
connection count starts the server, waits until it answers, samples its
CPU time and memory from /proc, runs the load generator, and stops only
the processes it started. Rounds run in turns (a, b, c, a, b, c) and the
tables and results.json carry medians and ranges.
"""

import argparse
import json
import os
import sys

sys.dont_write_bytecode = True  # keeps __pycache__ out of the repository

from common import (
    ALL_CASES, CONNECTIONS, DEPTHS, LEVELS, OUT, SERVER_LEVEL, SERVER_NAMES, environment,
    split_cpus,
)

from builds import build_all
from servers import check_correctness
from measure import run_sample
from report import print_tables, record_text, summary_lines, winner_lines


def main():
    parser = argparse.ArgumentParser(description="ono and our lower levels against other servers")
    parser.add_argument("--cases", default="", help="comma list of case names or parts")
    parser.add_argument("--servers", default="",
                        help="comma list: " + ",".join(SERVER_NAMES))
    parser.add_argument("--level", default="",
                        help="comma list of levels to run: bare,library,framework")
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

    if args.level.strip():
        wanted_levels = [part.strip() for part in args.level.split(",") if part.strip()]
        bad_levels = [level for level in wanted_levels if level not in LEVELS]
        if bad_levels:
            parser.error("unknown levels: " + ", ".join(bad_levels))
        servers = [s for s in servers if SERVER_LEVEL.get(s) in wanted_levels]
        if not servers:
            parser.error("no server matches --level")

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
        bad = [c["name"] for c in cases
               if correctness[name][c["name"]].get("supported", True)
               and not correctness[name][c["name"]]["ok"]]
        unsupported = [c["name"] for c in cases
                       if not correctness[name][c["name"]].get("supported", True)]
        if unsupported:
            print(name + " does not support: " + ", ".join(unsupported) +
                  " (not measured)", flush=True)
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
                   "levels": {s: SERVER_LEVEL.get(s) for s in servers},
                   "level_filter": args.level,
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
    winners = winner_lines(cases, runnable, samples)
    print("\n### winners by level\n")
    print("\n".join(winners))
    if args.record:
        with open(args.record, "a", encoding="utf-8") as out:
            out.write("\n" + record_text(env, loops, args,
                                         lines + ["", "Winners by level:", ""] + winners))
        print("recorded in " + args.record)
    print()
    print("results: " + str(OUT / "results.json"))

    failed = any(not s.get("ok") for s in samples)
    wrong = [c["name"] for name in runnable
             for c in cases
             if correctness[name][c["name"]].get("supported", True)
             and not correctness[name][c["name"]]["ok"]]
    # A server whose optional compiler or library is missing is skipped with
    # its reason printed, and does not fail the whole run.
    optional_skip = {"hono", "bun-aot", "actix", "drogon", "uws", "h2o", "bare-c"}
    hard_skip = any(name not in optional_skip for name in skipped)
    if failed or wrong or hard_skip or not any(s.get("ok") for s in samples):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
