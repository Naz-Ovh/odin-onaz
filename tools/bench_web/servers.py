"""Starts and stops servers, and checks every answer before a measurement."""

import base64
import hashlib
import http.client
import os
import socket
import subprocess
import time

from common import (
    ACTIX_EXE, BARE_C_EXE, BARE_ODIN_EXE, BUN_AOT_EXE, BUN_JS, DROGON_EXE, GO_EXE, H2O_EXE,
    HONO_JS, ODIN_HTTP_EXE, ODIN_LOOP_EXE, ONO_EXE, OUT, REPO, UWS_EXE, WS_PAYLOAD,
    free_port, supported_cases, taskset_wrap,
)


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
    if name == "actix":
        return [[str(ACTIX_EXE), "--port", str(port), "--loops", str(loops)]]
    if name == "drogon":
        return [[str(DROGON_EXE), "--port", str(port), "--loops", str(loops)]]
    if name == "uws":
        return [[str(UWS_EXE), "--port", str(port), "--loops", str(loops)]]
    if name == "h2o":
        return [[str(H2O_EXE), "--port", str(port), "--loops", str(loops)]]
    if name == "odin-http":
        return [[str(ODIN_HTTP_EXE), "--port", str(port), "--loops", str(loops)]]
    if name == "bare-c":
        return [[str(BARE_C_EXE), "--port", str(port), "--loops", str(loops)]]
    if name == "bare-odin":
        return [[str(BARE_ODIN_EXE), "--port", str(port), "--loops", str(loops)]]
    if name == "odin-loop":
        return [[str(ODIN_LOOP_EXE), "--port", str(port), "--loops", str(loops)]]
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
    supported = supported_cases(name)
    handle, error = start_server(name, loops, cpus)
    if handle is None:
        for case in cases:
            if case["name"] in supported:
                results[case["name"]] = {"ok": False, "supported": True, "error": error}
            else:
                results[case["name"]] = {"ok": False, "supported": False,
                                         "error": "not supported"}
        return results
    try:
        for case in cases:
            if case["name"] not in supported:
                results[case["name"]] = {"ok": False, "supported": False,
                                         "error": "not supported"}
                continue
            if case["ws"]:
                ok, why = check_ws_case(handle.port)
            else:
                ok, why = check_http_case(handle.port, case)
            results[case["name"]] = {"ok": ok, "supported": True, "error": why}
    finally:
        handle.stop()
    return results
