"""Tables, summary and winners of a comparison."""

import time

from common import (
    CONNECTIONS, DEPTHS, LEVELS, OUR_SERVER, SERVER_LEVEL, median_kib, median_of,
    supported_cases,
)


def fmt_range(samples, key):
    vals = [s[key] for s in samples if s.get(key) is not None]
    if not vals:
        return "-"
    return f"{min(vals):,.0f}..{max(vals):,.0f}"


def server_label(name):
    """The server name, in bold for our own program of its level."""
    if OUR_SERVER.get(SERVER_LEVEL.get(name)) == name:
        return "**" + name + "**"
    return name


def print_tables(cases, servers, samples, skipped):
    for case in cases:
        print()
        print("### " + case["name"] + " (" + case["method"] + " " + case["path"] + ")")
        for level in LEVELS:
            level_servers = [n for n in servers if SERVER_LEVEL.get(n) == level]
            if not level_servers:
                continue
            print()
            print("**" + level + "**")
            print()
            print("| depth | conn | server | req/s (median, range) | CPU us/req | "
                  "p50 us | p95 us | p99 us | max us | peak KiB | idle KiB | flags |")
            print("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")
            for depth in DEPTHS:
                for connections in CONNECTIONS:
                    for name in level_servers:
                        group = [s for s in samples if s["server"] == name
                                 and s["case"] == case["name"] and s["depth"] == depth
                                 and s["connections"] == connections]
                        good = [s for s in group if s.get("ok")]
                        label = server_label(name)
                        if name in skipped:
                            print(f"| {depth} | {connections} | {label} | skipped: "
                                  f"{skipped[name]} | - | - | - | - | - | - | - | skipped |")
                            continue
                        if case["name"] not in supported_cases(name):
                            print(f"| {depth} | {connections} | {label} | not supported | "
                                  f"- | - | - | - | - | - | - | not supported |")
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


def best_for(name, case_name, samples):
    """(rate, depth, connections, good samples) where the median req/s was highest."""
    best = None
    for depth in DEPTHS:
        for connections in CONNECTIONS:
            good = [s for s in samples if s["server"] == name and s.get("ok")
                    and s["case"] == case_name and s["depth"] == depth
                    and s["connections"] == connections]
            rate = median_of([s.get("req_s") for s in good])
            if good and (best is None or rate > best[0]):
                best = (rate, depth, connections, good)
    return best


def summary_lines(cases, servers, samples):
    """One Markdown row per case and server, grouped by level, at its best."""
    lines = ["| case | server | max req/s | CPU ms per 1000 requests | p99 us | peak MiB | idle MiB | "
             "at depth x connections | flags |",
             "| --- | --- | --- | --- | --- | --- | --- | --- | --- |"]
    for level in LEVELS:
        level_servers = [n for n in servers if SERVER_LEVEL.get(n) == level]
        if not level_servers:
            continue
        lines.append(f"| **{level}** | | | | | | | | | |")
        for case in cases:
            for name in level_servers:
                label = server_label(name)
                if case["name"] not in supported_cases(name):
                    lines.append(f"| {case['name']} | {label} | not supported | - | - | - | - | - | not supported |")
                    continue
                best = best_for(name, case["name"], samples)
                if best is None:
                    lines.append(f"| {case['name']} | {label} | - | - | - | - | - | - | NOT MEASURED |")
                    continue
                rate, depth, connections, good = best
                # Microseconds for one request are the same number as milliseconds for 1000.
                cpu = median_of([s.get("cpu_us") for s in good], -1)
                peak = max(s.get("peak_kib", 0) for s in samples
                           if s["server"] == name and s["case"] == case["name"]) / 1024
                idle = median_kib(good, "idle_kib") / 1024
                flag = "CLIENT-BOUND" if any(s.get("client_busy", 0) > 0.85 for s in good) else "-"
                lines.append(f"| {case['name']} | {label} | {rate:,.0f} | {cpu:.2f} | "
                             f"{median_of([s.get('p99_us') for s in good]):.0f} | {peak:.1f} | {idle:.1f} | "
                             f"{depth} x {connections} | {flag} |")
    return lines


def winner_lines(cases, servers, samples):
    """One line per case: the winner of each level and of the case overall."""
    lines = []
    for case in cases:
        parts = []
        overall_name = ""
        overall_rate = 0.0
        for level in LEVELS:
            best_name = ""
            best_rate = 0.0
            for name in servers:
                if SERVER_LEVEL.get(name) != level:
                    continue
                if case["name"] not in supported_cases(name):
                    continue
                best = best_for(name, case["name"], samples)
                if best is not None and best[0] > best_rate:
                    best_name = name
                    best_rate = best[0]
            if best_name:
                parts.append(level + ": " + best_name + f" ({best_rate:,.0f} req/s)")
                if best_rate > overall_rate:
                    overall_name = best_name
                    overall_rate = best_rate
        line = "- " + case["name"] + ": " + ("; ".join(parts) if parts else "no winner")
        if overall_name:
            line += "; overall: " + overall_name
        lines.append(line)
    return lines


def record_text(env, loops, args, lines):
    """The Markdown text of one recorded run: the machine, the settings and the summary."""
    load = ", ".join(f"{v:.2f}" for v in env["load_average"])
    head = [f"## {time.strftime('%Y-%m-%d %H:%M')}, {loops} server loop(s)", "",
            f"- CPU: {env['cpu_model']}, {env['cpus']} logical CPUs",
            f"- Versions: odin {env['odin']}, bun {env['bun']}, {env['go']}, "
            f"gcc {env.get('gcc', 'unknown')}, g++ {env.get('g++', 'unknown')}, "
            f"cargo {env.get('cargo', 'unknown')}",
            f"- {args.rounds} rounds of {args.seconds:g} s; load average before the start: {load}", ""]
    return "\n".join(head + lines) + "\n"
