"""Builds the load generator and every server that this machine can build."""

import os
import shutil
import subprocess
import sys
from pathlib import Path

from common import (
    ACTIX_EXE, ACTIX_TARGET, BARE_C_EXE, BARE_ODIN_EXE, BUN_AOT_EXE, BUN_JS, DROGON_EXE,
    GO_DIR, GO_EXE, H2O_EXE, LOAD_EXE, ODIN_HTTP_EXE, ODIN_LOOP_EXE, ONO_EXE, OUT, REPO,
    ROOT, UWS_EXE, hono_installed,
)


def run_build(cmd, cwd, label, env=None):
    print("build:", label, flush=True)
    try:
        done = subprocess.run(cmd, cwd=str(cwd), capture_output=True, text=True, env=env)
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
            "-lto:thin", "-min-link-libs", "-microarch:native", "-out:" + str(exe)]


def native_root():
    """Where the prebuilt native libraries live (BENCH_NATIVE, else the default)."""
    raw = os.environ.get("BENCH_NATIVE", "")
    if raw:
        path = Path(raw)
        return path if path.is_absolute() else REPO / path
    return REPO / "build" / ".tmp" / "bench_native"


def native_lib(directory, stem):
    return any((directory / (stem + suffix)).is_file() for suffix in (".a", ".so"))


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
    # Native servers: libraries are looked for under BENCH_NATIVE and nothing
    # is downloaded here; a missing compiler or library skips the server.
    native = native_root()
    cc_flags = ["-O3", "-march=native", "-flto", "-pthread"]
    if "bare-c" in selected:
        if shutil.which("gcc") is None:
            available["bare-c"] = False
            reasons["bare-c"] = "gcc not found"
        else:
            ok = run_build(["gcc"] + cc_flags + [str(ROOT / "servers" / "bare_c" / "main.c"),
                                                 "-o", str(BARE_C_EXE)], REPO, "bare-c server")
            available["bare-c"] = ok
            if not ok:
                reasons["bare-c"] = "build failed"
    for name, source in (("bare-odin", "tools/bench_web/servers/bare_odin"),
                         ("odin-loop", "tools/bench_web/servers/odin_loop"),
                         ("odin-http", "tools/bench_web/servers/odin_http")):
        if name in selected:
            exe = {"bare-odin": BARE_ODIN_EXE, "odin-loop": ODIN_LOOP_EXE,
                   "odin-http": ODIN_HTTP_EXE}[name]
            ok = run_build(odin_build(source, exe), REPO, name + " server")
            available[name] = ok
            if not ok:
                reasons[name] = "build failed"
    if "actix" in selected:
        if shutil.which("cargo") is None:
            available["actix"] = False
            reasons["actix"] = "cargo not found"
        else:
            env = dict(os.environ)
            env["CARGO_TARGET_DIR"] = str(ACTIX_TARGET)
            env["RUSTFLAGS"] = "-C target-cpu=native"
            ok = run_build(["cargo", "build", "--release", "--offline",
                            "--manifest-path", str(ROOT / "servers" / "actix" / "Cargo.toml")],
                           REPO, "actix server", env)
            available["actix"] = ok and ACTIX_EXE.is_file()
            if not available["actix"]:
                reasons["actix"] = "build failed"
    if "drogon" in selected:
        inc = native / "include"
        lib = native / "lib"
        stems = ("libdrogon", "libtrantor", "libjsoncpp", "libuuid")
        if shutil.which("g++") is None:
            available["drogon"] = False
            reasons["drogon"] = "g++ not found"
        elif not (inc / "drogon" / "drogon.h").is_file() or not all(
                native_lib(lib, stem) for stem in stems):
            available["drogon"] = False
            reasons["drogon"] = "drogon libraries not found under " + str(native)
            print("drogon: skipped (" + reasons["drogon"] + ")", flush=True)
        else:
            cmd = (["g++"] + cc_flags + ["-std=c++20", "-I" + str(inc),
                                         str(ROOT / "servers" / "drogon" / "main.cc"),
                                         "-L" + str(lib), "-Wl,-rpath," + str(lib),
                                         "-ldrogon", "-ltrantor", "-ljsoncpp", "-luuid",
                                         "-lssl", "-lcrypto", "-lz", "-ldl",
                                         "-o", str(DROGON_EXE)])
            ok = run_build(cmd, REPO, "drogon server")
            available["drogon"] = ok
            if not ok:
                reasons["drogon"] = "build failed"
    if "uws" in selected:
        src = native / "uWebSockets" / "src"
        usock_src = native / "uWebSockets" / "uSockets" / "src"
        usock_lib = native / "uWebSockets" / "uSockets" / "uSockets.a"
        if shutil.which("g++") is None:
            available["uws"] = False
            reasons["uws"] = "g++ not found"
        elif not (src / "App.h").is_file() or not usock_lib.is_file():
            available["uws"] = False
            reasons["uws"] = "uWebSockets not found under " + str(native)
            print("uws: skipped (" + reasons["uws"] + ")", flush=True)
        else:
            cmd = (["g++"] + cc_flags + ["-std=c++20", "-DLIBUS_NO_SSL", "-DUWS_NO_ZLIB",
                                         "-I" + str(src), "-I" + str(usock_src),
                                         str(ROOT / "servers" / "uws" / "main.cpp"),
                                         str(usock_lib), "-ldl", "-o", str(UWS_EXE)])
            ok = run_build(cmd, REPO, "uws server")
            available["uws"] = ok
            if not ok:
                reasons["uws"] = "build failed"
    if "h2o" in selected:
        inc = native / "h2o" / "include"
        deps = native / "h2o" / "deps"
        lib = native / "h2o" / "libh2o-evloop.a"
        if shutil.which("gcc") is None:
            available["h2o"] = False
            reasons["h2o"] = "gcc not found"
        elif not (inc / "h2o.h").is_file() or not lib.is_file():
            available["h2o"] = False
            reasons["h2o"] = "libh2o-evloop not found under " + str(native)
            print("h2o: skipped (" + reasons["h2o"] + ")", flush=True)
        else:
            cmd = (["gcc"] + cc_flags + ["-D_GNU_SOURCE", "-DH2O_USE_LIBUV=0",
                                         "-I" + str(inc),
                                         "-I" + str(deps / "picotls" / "include"),
                                         "-I" + str(deps / "quicly" / "include"),
                                         str(ROOT / "servers" / "h2o" / "main.c"),
                                         str(lib), "-lssl", "-lcrypto", "-lz", "-ldl", "-lm",
                                         "-o", str(H2O_EXE)])
            ok = run_build(cmd, REPO, "h2o server")
            available["h2o"] = ok
            if not ok:
                reasons["h2o"] = "build failed"
    for name in selected:
        available.setdefault(name, False)
    return available, reasons
