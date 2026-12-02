#!/usr/bin/env python3
"""End-to-end tests of the static assembly gateway, using local mock providers.

No real model endpoint or paid API is contacted. The only optional network fetch
is the pinned asmr SHA-256 source when the build dependency is not installed.
"""
import concurrent.futures
import contextlib
import http.client
import http.server
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import tempfile
import threading
import time
import unittest
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
ADMIN = "local-admin-test-secret-with-at-least-32-bytes"
OPEN_KEY = "upstream-open-secret-not-a-gateway-key"
ANT_KEY = "upstream-anthropic-secret-not-a-gateway-key"
GEM_KEY = "upstream-gemini-secret-not-a-gateway-key"
BACKUP_KEY = "upstream-backup-secret-not-a-gateway-key"
DEFAULT_AUTH = object()
OPEN_USAGE = {"prompt_tokens": 100, "completion_tokens": 40, "prompt_tokens_details": {"cached_tokens": 30}}


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


class Provider(http.server.ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, protocol):
        super().__init__(("127.0.0.1", 0), ProviderHandler)
        self.protocol = protocol
        self.records = []
        self.lock = threading.Lock()
        self.hold_seen = threading.Event()
        self.hold_release = threading.Event()
        self.thread = threading.Thread(target=self.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
        self.thread.start()

    def reset(self):
        with self.lock:
            self.hold_release.set()
            self.hold_seen = threading.Event()
            self.hold_release = threading.Event()
            self.records.clear()

    def snapshot(self):
        with self.lock:
            return list(self.records)

    def stop(self):
        self.hold_release.set()
        self.shutdown()
        self.server_close()
        self.thread.join(2)


class ProviderHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_GET(self):
        self.handle_request()

    do_POST = do_GET
    do_PUT = do_GET
    do_DELETE = do_GET
    do_PATCH = do_GET
    do_OPTIONS = do_GET

    def handle_request(self):
        if self.headers.get("Transfer-Encoding", "").lower() == "chunked":
            chunks = []
            while True:
                size = int(self.rfile.readline().split(b";", 1)[0], 16)
                if not size:
                    while self.rfile.readline() != b"\r\n":
                        pass
                    break
                chunks.append(self.rfile.read(size))
                if self.rfile.read(2) != b"\r\n":
                    raise ValueError("invalid mock request chunk")
            body = b"".join(chunks)
        else:
            body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        try:
            value = json.loads(body)
        except (ValueError, UnicodeDecodeError):
            value = None
        record = {"method": self.command, "path": self.path, "headers": {k.lower(): v for k, v in self.headers.items()}, "body": body, "json": value}
        with self.server.lock:
            self.server.records.append(record)
            hold_seen = self.server.hold_seen
            hold_release = self.server.hold_release
        if self.path.startswith("/block-after-request"):
            hold_seen.set()
            hold_release.wait(10)
            self.close_connection = True
            return
        if self.path.startswith("/drop-after-request"):
            self.close_connection = True
            with contextlib.suppress(OSError):
                self.connection.shutdown(socket.SHUT_RDWR)
            return
        if self.path.startswith("/fail-status"):
            self.reply(503, b'{"error":{"message":"mock unavailable"}}')
            return
        if self.path.startswith("/media"):
            self.reply(200, body, "application/octet-stream")
            return
        if self.path.startswith("/capture"):
            self.reply(200, body, self.headers.get("Content-Type", "application/octet-stream"))
            return
        if self.path.startswith("/no-usage"):
            self.reply(200, b'{"id":"unknown","result":"accepted"}')
            return
        model = value.get("model", "mock-model") if isinstance(value, dict) else "mock-model"
        if isinstance(value, dict) and value.get("stream"):
            options = value.get("stream_options")
            include_usage = isinstance(options, dict) and options.get("include_usage") is True
            self.reply_stream(model, include_usage)
            return
        if self.server.protocol == "anthropic":
            result = {"id": "msg_mock", "type": "message", "role": "assistant", "model": model, "content": [{"type": "text", "text": "mock answer"}], "stop_reason": "end_turn", "stop_sequence": None, "usage": {"input_tokens": 100, "output_tokens": 30, "cache_read_input_tokens": 50, "cache_creation_input_tokens": 20}}
        elif self.server.protocol == "gemini":
            result = {"candidates": [{"content": {"role": "model", "parts": [{"text": "mock answer"}]}, "finishReason": "STOP"}], "usageMetadata": {"promptTokenCount": 100, "candidatesTokenCount": 20, "cachedContentTokenCount": 30, "thoughtsTokenCount": 10}}
        elif self.path.endswith("/responses"):
            result = {"id": "resp_mock", "object": "response", "status": "completed", "model": model, "output": [{"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": "mock answer"}]}], "usage": {"input_tokens": 120, "output_tokens": 70, "input_tokens_details": {"cached_tokens": 20}}}
        else:
            result = {"id": "chat_mock", "object": "chat.completion", "created": 1, "model": model, "choices": [{"index": 0, "message": {"role": "assistant", "content": "mock answer"}, "finish_reason": "stop"}], "usage": OPEN_USAGE}
        self.reply(200, json.dumps(result, ensure_ascii=False, separators=(",", ":")).encode())

    def reply(self, status, body, content_type="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        with contextlib.suppress(BrokenPipeError, ConnectionResetError):
            self.wfile.write(body)
        self.close_connection = True

    def reply_stream(self, model, include_usage=False):
        if self.server.protocol == "anthropic":
            events = [
                {"type": "message_start", "message": {"id": "stream_ant", "type": "message", "role": "assistant", "model": model, "content": [], "usage": {"input_tokens": 20, "output_tokens": 1, "cache_read_input_tokens": 100}}},
                {"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}},
                {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "stream 中文"}},
                {"type": "content_block_stop", "index": 0},
                {"type": "message_delta", "delta": {"stop_reason": "end_turn", "stop_sequence": None}, "usage": {"output_tokens": 15}},
                {"type": "message_stop"},
            ]
            if self.path.endswith("/truncated-sse") or model == "remote-ant-truncated":
                # Well-formed HTTP framing, but no final usage or stream stop.
                events = events[:3]
            payload = b"".join(("event: " + e["type"] + "\ndata: " + json.dumps(e, ensure_ascii=False, separators=(",", ":")) + "\n\n").encode() for e in events)
        else:
            events = [
                {"id": "stream_open", "object": "chat.completion.chunk", "model": model, "choices": [{"index": 0, "delta": {"role": "assistant", "content": ""}}]},
                {"id": "stream_open", "object": "chat.completion.chunk", "model": model, "choices": [{"index": 0, "delta": {"content": "stream 中文"}}]},
                {"id": "stream_open", "object": "chat.completion.chunk", "model": model, "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]},
            ]
            if include_usage:
                events.append({"id": "stream_open", "object": "chat.completion.chunk", "model": model, "choices": [], "usage": OPEN_USAGE})
            payload = b"".join(("data: " + json.dumps(e, ensure_ascii=False, separators=(",", ":")) + "\n\n").encode() for e in events) + b"data: [DONE]\n\n"
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Transfer-Encoding", "chunked")
        self.send_header("Connection", "close")
        self.end_headers()
        with contextlib.suppress(BrokenPipeError, ConnectionResetError):
            for offset in range(0, len(payload), 13):
                part = payload[offset:offset + 13]
                self.wfile.write(f"{len(part):x}\r\n".encode() + part + b"\r\n")
                self.wfile.flush()
            self.wfile.write(b"0\r\n\r\n")
        self.close_connection = True


class GatewayTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.build = tempfile.TemporaryDirectory(prefix="aigate-e2e-build-")
        build = Path(cls.build.name)
        includes = ROOT / ".asmr/include"
        if not (includes / "sha256/sha256.inc").exists():
            includes = build / "include"
            dependency = includes / "sha256/sha256.inc"
            dependency.parent.mkdir(parents=True)
            url = "https://raw.githubusercontent.com/asmrsh/sha256/d505b86d4a0e33eaf9f3df738c5500822fae2e19/include/sha256/sha256.inc"
            with urllib.request.urlopen(url, timeout=30) as reply:
                dependency.write_bytes(reply.read())
        objects = []
        for source in sorted((ROOT / "src").glob("*.s")):
            obj = build / (source.stem + ".o")
            subprocess.run(["as", "--fatal-warnings", "-I", str(ROOT / "include"), "-I", str(includes), "-o", str(obj), str(source)], check=True)
            objects.append(str(obj))
        cls.binary = build / "aigate"
        subprocess.run(["ld", "-nostdlib", "-static", "-z", "noexecstack", "--no-undefined", "-o", str(cls.binary), *objects], check=True)
        headers = subprocess.check_output(["readelf", "-l", str(cls.binary)], text=True)
        assert "INTERP" not in headers, headers
        cls.providers = {name: Provider(proto) for name, proto in [("open", "openai"), ("ant", "anthropic"), ("backup", "openai"), ("gem", "gemini")]}

    @classmethod
    def tearDownClass(cls):
        for provider in cls.providers.values():
            provider.stop()
        cls.build.cleanup()

    def setUp(self):
        for provider in self.providers.values():
            provider.reset()
        self.tmp = tempfile.TemporaryDirectory(prefix="aigate-e2e-state-")
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.state = self.root / "state"
        # Reserve a bound, non-listening port so the refused-connect fallback
        # fixture cannot accidentally be reused by another server.
        self.dead_socket = socket.socket()
        self.dead_socket.bind(("127.0.0.1", 0))
        self.addCleanup(self.dead_socket.close)
        self.dead_port = self.dead_socket.getsockname()[1]
        self.port = free_port()
        self.process = None
        self.stderr = None
        self.addCleanup(self.stop_gateway)
        self.env = dict(os.environ, TEST_ADMIN_KEY=ADMIN, OPENAI_UPSTREAM_KEY=OPEN_KEY, ANTHROPIC_UPSTREAM_KEY=ANT_KEY, GEMINI_UPSTREAM_KEY=GEM_KEY, BACKUP_UPSTREAM_KEY=BACKUP_KEY)
        self.config = self.root / "aigate.conf"
        p = {name: server.server_port for name, server in self.providers.items()}
        lines = [f"listen 127.0.0.1 {self.port}", f"state {self.state}", "admin_env TEST_ADMIN_KEY", "workers 3", "timeout 3",
                 f"upstream open openai 127.0.0.1 {p['open']} open.mock OPENAI_UPSTREAM_KEY -",
                 f"upstream ant anthropic 127.0.0.1 {p['ant']} ant.mock ANTHROPIC_UPSTREAM_KEY -",
                 f"upstream gem gemini 127.0.0.1 {p['gem']} gem.mock GEMINI_UPSTREAM_KEY -",
                 f"upstream noprice openai 127.0.0.1 {p['open']} open.mock OPENAI_UPSTREAM_KEY -",
                 f"upstream dead openai 127.0.0.1 {self.dead_port} dead.mock OPENAI_UPSTREAM_KEY -",
                 f"upstream backup openai 127.0.0.1 {p['backup']} backup.mock BACKUP_UPSTREAM_KEY -",
                 f"upstream drop openai 127.0.0.1 {p['open']} open.mock OPENAI_UPSTREAM_KEY /drop-after-request",
                 f"upstream status openai 127.0.0.1 {p['open']} open.mock OPENAI_UPSTREAM_KEY /fail-status", "default open"]
        for name in ("open", "ant", "gem", "dead", "backup", "drop", "status"):
            lines.append(f"price {name} 1000000 2000000 500000 3000000 7")
        lines += ["model alias-open open remote-open 1000000 2000000 500000 3000000 7", "model alias-ant ant remote-ant 1000000 2000000 500000 3000000 7", "fallback dead backup", "fallback drop backup", "fallback status backup"]
        self.config.write_text("\n".join(lines) + "\n")
        created = self.cli("key", "create", self.state, "initial", "1000000")
        self.keyid, self.key = created["id"], created["key"]
        self.start_gateway()

    def cli(self, *args):
        result = subprocess.run([str(self.binary), *(str(x) for x in args)], env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace"))
        return json.loads(result.stdout)

    def start_gateway(self):
        self.stderr = tempfile.TemporaryFile()
        self.process = subprocess.Popen([str(self.binary), "serve", str(self.config)], env=self.env, stdout=subprocess.DEVNULL, stderr=self.stderr, start_new_session=True)
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            if self.process.poll() is not None:
                self.stderr.seek(0)
                self.fail(f"gateway exited during startup: {self.stderr.read().decode(errors='replace')}")
            try:
                status, _, data = self.request("GET", "/healthz", key=None, timeout=0.25)
                if status == 200 and json.loads(data)["status"] == "ok":
                    return
            except (OSError, http.client.HTTPException, ValueError):
                pass
            time.sleep(0.02)
        self.fail("gateway did not become healthy")

    def stop_gateway(self):
        if self.process is not None:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(self.process.pid, signal.SIGTERM)
            try:
                self.process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                with contextlib.suppress(ProcessLookupError):
                    os.killpg(self.process.pid, signal.SIGKILL)
                self.process.wait(timeout=3)
            # The leader can exit before its prefork workers have closed the
            # inherited listener. Wait for group teardown before reusing port.
            deadline = time.monotonic() + 1
            while time.monotonic() < deadline:
                try:
                    os.killpg(self.process.pid, 0)
                except ProcessLookupError:
                    break
                time.sleep(0.005)
            else:
                with contextlib.suppress(ProcessLookupError):
                    os.killpg(self.process.pid, signal.SIGKILL)
            self.process = None
        if self.stderr is not None:
            self.stderr.close()
            self.stderr = None

    def request(self, method, path, body=None, key=DEFAULT_AUTH, headers=None, timeout=6):
        headers = dict(headers or {})
        if key is DEFAULT_AUTH:
            key = self.key
        if key is not None:
            headers["Authorization"] = "Bearer " + key
        if isinstance(body, (dict, list)):
            body = json.dumps(body, ensure_ascii=False, separators=(",", ":")).encode()
            headers.setdefault("Content-Type", "application/json")
        headers.setdefault("Connection", "close")
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=timeout)
        try:
            conn.request(method, path, body=body, headers=headers)
            reply = conn.getresponse()
            return reply.status, {k.lower(): v for k, v in reply.getheaders()}, reply.read()
        finally:
            conn.close()

    def api(self, method, path, body=None, key=DEFAULT_AUTH, expected=200):
        status, _, data = self.request(method, path, body, key=key)
        self.assertEqual(status, expected, (path, data.decode(errors="replace")))
        return json.loads(data)

    def admin(self, method, path, body=None, expected=200):
        return self.api(method, path, body, key=ADMIN, expected=expected)

    def usage(self, keyid=None):
        keyid = self.keyid if keyid is None else keyid
        keys = self.admin("GET", "/admin/keys")
        return next(item for item in keys if item["id"] == keyid)

    def wait_usage(self, predicate, keyid=None):
        deadline = time.monotonic() + 3
        value = None
        while time.monotonic() < deadline:
            value = self.usage(keyid)
            if predicate(value):
                return value
            time.sleep(0.01)
        self.fail(f"accounting did not reach expected state: {value}")

    def wait_log(self, predicate):
        deadline = time.monotonic() + 3
        events = None
        while time.monotonic() < deadline:
            events = self.admin("GET", "/admin/usage/log")
            if predicate(events):
                return events
            time.sleep(0.01)
        self.fail(f"billing log did not reach expected state: {events}")

    def permit_native(self, keyid=None):
        keyid = self.keyid if keyid is None else keyid
        self.admin("POST", f"/admin/keys/{keyid}/permissions", {"flags": 1})

    def chat(self, model="alias-open", **extra):
        return {"model": model, "messages": [{"role": "user", "content": "hello"}], "max_tokens": 32, **extra}

    def test_cli_health_and_scoped_usage(self):
        version = subprocess.check_output([str(self.binary), "--version"], text=True)
        self.assertIn("zero libc", version)
        self.api("GET", "/healthz", key=None)
        second = self.cli("key", "create", self.state, "other", "100")
        listed = self.cli("key", "list", self.state)
        self.assertEqual(len(listed), 2)
        self.assertNotIn(self.key, json.dumps(listed))
        self.assertEqual(self.api("GET", "/v1/usage")["id"], self.keyid)
        self.assertEqual(self.api("GET", "/v1/usage", key=second["key"])["id"], second["id"])
        self.cli("key", "permissions", self.state, self.keyid, "1")
        self.assertTrue(self.usage()["passthrough_access"])
        self.cli("key", "permissions", self.state, self.keyid, "0")
        self.assertFalse(self.usage()["passthrough_access"])

    def test_admin_key_lifecycle_and_isolation(self):
        self.api("GET", "/admin/keys", expected=401)
        created = self.admin("POST", "/admin/keys", {"name": '用户"\\name', "credit_micro_usd": 100, "rpm_limit": 0, "expires_at": 0}, expected=201)
        keyid, key = created["id"], created["key"]
        self.assertFalse(self.usage(keyid)["passthrough_access"])
        self.api("POST", "/p/open/capture", {"hello": "world"}, key=key, expected=403)
        self.permit_native(keyid)
        self.api("POST", "/p/open/capture", {"hello": "world"}, key=key)
        self.admin("POST", f"/admin/keys/{keyid}/credit", {"amount_micro_usd": 7})
        self.assertEqual(self.usage(keyid)["balance_micro_usd"], 107)
        self.admin("POST", f"/admin/keys/{keyid}/permissions", {"flags": 2}, expected=400)
        self.admin("POST", f"/admin/keys/{keyid}/revoke")
        self.api("GET", "/v1/models", key=key, expected=401)
        self.assertFalse(self.usage(keyid)["active"])
        self.admin("POST", f"/admin/keys/{keyid}/permissions", {"flags": 1}, expected=403)
        self.admin("POST", f"/admin/keys/{keyid}/models", {"allowed_models": "alias-open"}, expected=403)

    def test_key_model_policy_checks_external_alias_and_blocks_native_bypasses(self):
        path = f"/admin/keys/{self.keyid}/models"
        self.assertEqual(self.usage()["allowed_models"], [])
        self.api("POST", path, {"allowed_models": "alias-open"}, expected=401)
        for invalid in ("a" * 64, "a,a", "a b", "模型"):
            self.admin("POST", path, {"allowed_models": invalid}, expected=400)
        self.admin("POST", path, {"allowed_models": "alias-open"})
        self.assertEqual(self.api("GET", "/v1/usage")["allowed_models"], ["alias-open"])
        self.assertEqual([entry["id"] for entry in self.api("GET", "/v1/models")["data"]], ["alias-open"])
        self.api("POST", "/v1/chat/completions", self.chat("alias-open"))
        self.wait_usage(lambda v: v["charged_micro_usd"] == 172)
        self.assertEqual(self.providers["open"].snapshot()[-1]["json"]["model"], "remote-open")
        for model in ("alias-ant", "remote-open", "alias-open-extra"):
            self.api("POST", "/v1/chat/completions", self.chat(model), expected=403)
        self.api("POST", "/v1/chat/completions", {"messages": [{"role": "user", "content": "missing model"}]}, expected=403)
        for headers in ({"Content-Type": "text/plain"}, {}):
            status, _, body = self.request("POST", "/v1/chat/completions", b'{"model":"alias-open","messages":[]}', headers=headers)
            self.assertEqual(status, 403, body)
        self.permit_native()
        for passthrough in ("/p/open/capture", "/capture/admin-sensitive"):
            self.api("POST", passthrough, {"model": "alias-open"}, expected=403)
        self.assertEqual(len(self.providers["open"].snapshot()), 1)
        self.assertEqual(self.providers["ant"].snapshot(), [])
        self.assertEqual(self.usage()["charged_micro_usd"], 172)

    def test_key_model_policy_cli_persists_and_empty_list_restores_access(self):
        self.cli("key", "models", self.state, self.keyid, "alias-ant")
        self.assertEqual(self.usage()["allowed_models"], ["alias-ant"])
        self.api("POST", "/v1/chat/completions", self.chat("alias-ant"))
        self.wait_usage(lambda v: v["charged_micro_usd"] == 252)
        self.stop_gateway()
        self.start_gateway()
        self.assertEqual(self.api("GET", "/v1/usage")["allowed_models"], ["alias-ant"])
        self.api("POST", "/v1/chat/completions", self.chat("alias-open"), expected=403)
        self.cli("key", "models", self.state, self.keyid, "")
        self.assertEqual(self.usage()["allowed_models"], [])
        self.api("POST", "/v1/chat/completions", self.chat("alias-open"))
        self.wait_usage(lambda v: v["charged_micro_usd"] == 424)
        self.admin("POST", f"/admin/keys/{self.keyid}/models", {"allowed_models": "alias-open"})
        self.admin("POST", f"/admin/keys/{self.keyid}/models", {"allowed_models": ""})
        self.assertEqual(self.usage()["allowed_models"], [])
        self.admin("POST", f"/admin/keys/{self.keyid}/models", {"allowed_models": ["alias-open", "alias-ant"]})
        self.assertEqual(self.usage()["allowed_models"], ["alias-open", "alias-ant"])
        self.admin("POST", f"/admin/keys/{self.keyid}/models", {"allowed_models": []})
        self.assertEqual(self.usage()["allowed_models"], [])
        self.permit_native()
        self.api("POST", "/p/open/capture", {"model": "anything"})
        self.wait_usage(lambda v: v["pending"] == 1)

    def test_401_402_429_and_expiry(self):
        self.api("GET", "/v1/models", key=None, expected=401)
        self.api("GET", "/v1/models", key="ag_" + "0" * 64, expected=401)
        tiny = self.admin("POST", "/admin/keys", {"name": "tiny", "credit_micro_usd": 1}, expected=201)
        self.api("POST", "/v1/chat/completions", self.chat(), key=tiny["key"])
        self.wait_usage(lambda v: v["balance_micro_usd"] < 0, tiny["id"])
        self.api("GET", "/v1/models", key=tiny["key"], expected=402)
        limited = self.admin("POST", "/admin/keys", {"name": "limited", "credit_micro_usd": 1000, "rpm_limit": 1}, expected=201)
        minute = int(time.time()) // 60
        self.api("GET", "/v1/models", key=limited["key"])
        status, _, _ = self.request("GET", "/v1/models", key=limited["key"])
        if status == 200 and int(time.time()) // 60 != minute:
            status, _, _ = self.request("GET", "/v1/models", key=limited["key"])
        self.assertEqual(status, 429)
        expired = self.admin("POST", "/admin/keys", {"name": "expired", "credit_micro_usd": 1000, "expires_at": int(time.time()) - 1}, expected=201)
        self.api("GET", "/v1/models", key=expired["key"], expected=401)

    def test_usage_remains_readable_after_debt_without_consuming_rpm(self):
        tiny = self.admin("POST", "/admin/keys", {"name": "readable-debt", "credit_micro_usd": 1, "rpm_limit": 1}, expected=201)
        for _ in range(5):
            usage = self.api("GET", "/v1/usage", key=tiny["key"])
            self.assertEqual((usage["requests"], usage["balance_micro_usd"]), (0, 1))
        self.api("POST", "/v1/chat/completions", self.chat(), key=tiny["key"])
        self.wait_usage(lambda v: v["balance_micro_usd"] == -171, tiny["id"])
        for _ in range(5):
            usage = self.api("GET", "/v1/usage", key=tiny["key"])
            self.assertEqual((usage["requests"], usage["balance_micro_usd"]), (1, -171))
        self.api("GET", "/v1/models", key=tiny["key"], expected=402)
        limited = self.admin("POST", "/admin/keys", {"name": "readable-rpm", "credit_micro_usd": 1000, "rpm_limit": 1}, expected=201)
        self.api("GET", "/v1/models", key=limited["key"])
        before = self.usage(limited["id"])
        for _ in range(5):
            self.assertEqual(self.api("GET", "/v1/usage", key=limited["key"])["requests"], before["requests"])
        self.assertEqual(self.usage(limited["id"])["requests"], before["requests"])

    def test_admin_log_settlement_is_idempotent_computed_and_private(self):
        self.assertEqual(self.admin("GET", "/admin/usage/log"), [])
        for method, path, body in [("GET", "/admin/usage/log", None), ("POST", "/admin/usage/settle", {"key_id": self.keyid, "request_id": "1"})]:
            for credential in (None, self.key):
                status, _, data = self.request(method, path, body, key=credential)
                self.assertIn(status, (401, 403), data)
        self.permit_native()
        self.api("POST", "/p/open/no-usage", {"model": "custom"})
        self.wait_usage(lambda v: v["pending"] == 1)
        pending = self.wait_log(lambda events: len(events) == 2 and events[-1]["type"] == "pending")
        self.assertEqual([e["type"] for e in pending], ["intent", "pending"])
        self.assertFalse(pending[-1]["usage_known"])
        self.assertEqual(pending[-1]["cost_micro_usd"], -1)
        request_id = pending[-1]["request_id"]
        self.assertIsInstance(request_id, str)
        self.assertGreater(int(request_id), 0)
        settlement = {
            "key_id": self.keyid, "request_id": request_id,
            "provider": pending[-1]["provider"], "status": pending[-1]["status"],
            "input_tokens": 3, "output_tokens": 5, "cache_read_tokens": 7,
            "cache_write_tokens": 11, "reasoning_tokens": 2,
            "input_rate": 1300000, "output_rate": 2400000,
            "cache_read_rate": 3500000, "cache_write_rate": 4600000,
            "flat_cost_micro_usd": 17, "cost_micro_usd": 0,
        }
        self.admin("POST", "/admin/usage/settle", settlement)
        usage = self.usage()
        self.assertEqual((usage["pending"], usage["charged_micro_usd"], usage["balance_micro_usd"]), (0, 108, 999892))
        events = self.admin("GET", "/admin/usage/log")
        self.assertEqual(len(events), 3)
        self.assertEqual(events[:2], pending)
        self.assertEqual(events[-1]["type"], "settled")
        self.assertTrue(events[-1]["usage_known"])
        self.assertEqual(events[-1]["cost_micro_usd"], 108)
        self.assertEqual(events[-1]["request_id"], request_id)
        self.admin("POST", "/admin/usage/settle", settlement)
        self.assertEqual(self.admin("GET", "/admin/usage/log"), events)
        self.assertEqual(self.usage()["charged_micro_usd"], 108)
        self.admin("POST", "/admin/usage/settle", dict(settlement, input_tokens=4), expected=409)
        self.admin("POST", "/admin/usage/settle", dict(settlement, request_id="18446744073709551616"), expected=400)
        self.assertEqual(self.admin("GET", "/admin/usage/log"), events)
        self.assertEqual(self.usage()["charged_micro_usd"], 108)
        self.stop_gateway()
        self.start_gateway()
        self.assertEqual(self.admin("GET", "/admin/usage/log"), events)

    def test_audit_is_valid_json_and_contains_no_credentials_or_prompts(self):
        self.permit_native()
        prompt = "private-prompt-must-never-appear-in-audit"
        request = self.chat(messages=[{"role": "user", "content": prompt}])
        with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
            responses = list(pool.map(lambda _: self.request("POST", "/v1/chat/completions", request)[0], range(6)))
        self.assertEqual(responses, [200] * 6)
        self.api("POST", "/v1/chat/completions", self.chat("alias-ant"))
        self.api("POST", "/p/gem/v1beta/models/test:generateContent", {"contents": [{"role": "user", "parts": [{"text": prompt}]}]})
        self.api("POST", "/p/open/no-usage", {"input": prompt})
        unusual_model = 'future-"model\\name\n中文'
        self.api("POST", "/v1/chat/completions", self.chat(unusual_model))
        self.wait_usage(lambda v: v["charged_micro_usd"] == 1608 and v["pending"] == 1)
        deadline = time.monotonic() + 3
        records = []
        raw = b""
        while time.monotonic() < deadline:
            # pread does not move the shared file description's write offset.
            raw = os.pread(self.stderr.fileno(), 1048576, 0)
            if raw.endswith(b"\n"):
                records = [json.loads(line) for line in raw.splitlines()]
                if len(records) == 10:
                    break
            time.sleep(0.01)
        self.assertEqual(len(records), 10, raw.decode(errors="replace"))
        self.assertEqual(len({record["request_id"] for record in records}), 10)
        self.assertIn(unusual_model, {record["model"] for record in records})
        journal_events = {record["request_id"]: record for record in self.admin("GET", "/admin/usage/log")}
        for record in records:
            self.assertEqual(set(record), {"request_id", "key_id", "model", "provider", "status", "cost_micro_usd", "accounting"})
            event = journal_events[record["request_id"]]
            self.assertIsInstance(record["request_id"], str)
            self.assertEqual((record["key_id"], record["provider"], record["status"]), (self.keyid, event["provider"], event["status"]))
            self.assertEqual(record["accounting"], event["type"])
            self.assertEqual(record["cost_micro_usd"], event["cost_micro_usd"] if event["usage_known"] else None)
        for secret in (self.key, ADMIN, OPEN_KEY, ANT_KEY, GEM_KEY, BACKUP_KEY, prompt):
            self.assertNotIn(secret.encode(), raw)

    def test_models_alias_rename_and_exact_billing(self):
        models = self.api("GET", "/v1/models")
        self.assertEqual({x["id"] for x in models["data"]}, {"alias-open", "alias-ant"})
        result = self.api("POST", "/v1/chat/completions", self.chat(future_field={"keep": True}))
        self.assertEqual(result["choices"][0]["message"]["content"], "mock answer")
        sent = self.providers["open"].snapshot()[-1]
        self.assertEqual(sent["path"], "/v1/chat/completions")
        self.assertEqual(sent["json"]["model"], "remote-open")
        self.assertEqual(sent["json"]["future_field"], {"keep": True})
        usage = self.wait_usage(lambda v: v["charged_micro_usd"] == 172)
        self.assertEqual([usage[k] for k in ("input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens")], [70, 40, 30, 0])
        self.assertEqual(usage["pending"], 0)

    def test_native_json_arrays_and_multimedia_preserve_bytes(self):
        self.permit_native()
        examples = [b'{ "model":"alias-ant", "model":"future", "nested": { "unknown": [1,2,3] } }', b'[ {"model":"alias-open"}, 42, "future protocol" ]']
        for body in examples:
            status, _, result = self.request("POST", "/p/open/capture/v99?future=1", body, headers={"Content-Type": "application/json"})
            self.assertEqual(status, 200, result)
            self.assertEqual(result, body)
            sent = self.providers["open"].snapshot()[-1]
            self.assertEqual(sent["path"], "/capture/v99?future=1")
            self.assertEqual(sent["body"], body)
        body = b"--abc\r\nContent-Disposition: form-data; name=audio\r\n\r\n\x00\xff\x80binary\r\n--abc--\r\n"
        status, headers, result = self.request("POST", "/p/open/media/audio", body, headers={"Content-Type": "multipart/form-data; boundary=abc"})
        self.assertEqual((status, result), (200, body))
        self.assertEqual(headers["content-type"], "application/octet-stream")
        self.assertEqual(self.providers["open"].snapshot()[-1]["body"], body)

    def test_unrecognized_default_upstream_paths_require_passthrough_permission(self):
        body = b'{ "operation": "sensitive-account-operation" }'
        status, _, data = self.request("POST", "/capture/admin-sensitive", body, headers={"Content-Type": "application/json"})
        self.assertEqual(status, 403, data)
        self.assertEqual(self.providers["open"].snapshot(), [])
        self.permit_native()
        status, _, data = self.request("POST", "/capture/admin-sensitive", body, headers={"Content-Type": "application/json"})
        self.assertEqual((status, data), (200, body))
        sent = self.providers["open"].snapshot()[-1]
        self.assertEqual(sent["path"], "/capture/admin-sensitive")
        self.assertEqual(sent["body"], body)

    def test_gateway_credentials_never_reach_provider(self):
        self.permit_native()
        self.request("POST", "/p/open/capture", b"{}", headers={"Content-Type": "application/json", "Proxy-Authorization": "Bearer client-proxy-secret", "X-Request-Id": "request-preserved"})
        sent = self.providers["open"].snapshot()[-1]
        self.assertEqual(sent["headers"]["authorization"], "Bearer " + OPEN_KEY)
        self.assertEqual(sent["headers"]["host"], "open.mock")
        self.assertNotIn("proxy-authorization", sent["headers"])
        self.assertNotIn(self.key, json.dumps(sent["headers"]))
        self.assertEqual(sent["headers"]["x-request-id"], "request-preserved")
        status, _, _ = self.request("POST", "/p/ant/capture", b"{}", key=None, headers={"x-api-key": self.key, "Content-Type": "application/json"})
        self.assertEqual(status, 200)
        ant = self.providers["ant"].snapshot()[-1]["headers"]
        self.assertEqual(ant["x-api-key"], ANT_KEY)
        self.assertNotIn("authorization", ant)
        status, _, _ = self.request("POST", "/p/gem/capture", b"{}", key=None, headers={"x-goog-api-key": self.key, "Content-Type": "application/json"})
        self.assertEqual(status, 200)
        gem = self.providers["gem"].snapshot()[-1]["headers"]
        self.assertEqual(gem["x-goog-api-key"], GEM_KEY)
        self.assertNotIn(self.key, json.dumps(gem))

    def test_unknown_usage_and_missing_price_stay_pending(self):
        self.permit_native()
        self.api("POST", "/p/open/no-usage", {"model": "custom"})
        self.api("POST", "/p/noprice/v1/chat/completions", self.chat("native"))
        usage = self.wait_usage(lambda v: v["pending"] == 2)
        self.assertEqual(usage["charged_micro_usd"], 0)
        self.assertEqual(usage["balance_micro_usd"], 1000000)

    def test_openai_and_anthropic_stream_usage(self):
        status, headers, body = self.request("POST", "/v1/chat/completions", self.chat(stream=True))
        self.assertEqual(status, 200, body)
        self.assertIn("text/event-stream", headers["content-type"])
        self.assertIn("stream 中文".encode(), body)
        self.assertIn(b"data: [DONE]", body)
        self.wait_usage(lambda v: v["charged_micro_usd"] == 172)
        status, _, body = self.request("POST", "/v1/messages", self.chat("alias-ant", stream=True))
        self.assertEqual(status, 200, body)
        self.assertIn(b"event: message_stop", body)
        usage = self.wait_usage(lambda v: v["charged_micro_usd"] == 279)
        self.assertEqual(usage["pending"], 0)

    def test_openai_stream_requests_usage_and_preserves_client_options(self):
        variants = [
            ("missing", {}),
            ("false", {"stream_options": {"include_usage": False, "include_obfuscation": False, "future": {"keep": [1, 2]}}}),
            ("null", {"stream_options": None}),
            ("empty", {"stream_options": {}}),
            ("true", {"stream_options": {"include_usage": True}}),
        ]
        for index, (name, extra) in enumerate(variants, 1):
            with self.subTest(options=name):
                status, _, body = self.request("POST", "/v1/chat/completions", self.chat(stream=True, future_field={"keep": [1, True]}, **extra))
                self.assertEqual(status, 200, body)
                sent = self.providers["open"].snapshot()[-1]["json"]
                self.assertIs(sent["stream_options"]["include_usage"], True)
                self.assertEqual(sent["model"], "remote-open")
                self.assertEqual(sent["future_field"], {"keep": [1, True]})
                for key, value in (extra.get("stream_options") or {}).items():
                    if key != "include_usage":
                        self.assertEqual(sent["stream_options"][key], value)
                self.assertIn(b'"prompt_tokens":100', body)
                usage = self.wait_usage(lambda value: value["charged_micro_usd"] == 172 * index)
                self.assertEqual(usage["pending"], 0)

    def test_raw_openai_stream_preserves_bytes_and_missing_usage_stays_pending(self):
        self.permit_native()
        bodies = [
            b'{ "model" : "alias-ant", "stream": true, "messages": [{"role":"user","content":"native"}] }',
            b'{ "model":"alias-ant", "stream":true, "stream_options":{"include_usage":false,"future":1} }',
        ]
        for index, raw in enumerate(bodies, 1):
            with self.subTest(raw=raw):
                status, _, body = self.request("POST", "/p/open/v1/chat/completions", raw, headers={"Content-Type": "application/json"})
                self.assertEqual(status, 200, body)
                self.assertIn(b"data: [DONE]", body)
                self.assertNotIn(b'"usage":', body)
                sent = self.providers["open"].snapshot()[-1]
                self.assertEqual(sent["body"], raw)
                self.assertEqual(sent["json"]["model"], "alias-ant")
                events = self.wait_log(lambda value: len(value) == index * 2)
                self.assertEqual(events[-1]["type"], "pending")
                self.assertFalse(events[-1]["usage_known"])
                usage = self.usage()
                self.assertEqual((usage["pending"], usage["charged_micro_usd"]), (index, 0))

    def test_chat_anthropic_stream_conversion_both_directions(self):
        status, headers, body = self.request("POST", "/v1/chat/completions", self.chat("alias-ant", stream=True))
        self.assertEqual(status, 200, body)
        self.assertIn("text/event-stream", headers["content-type"])
        self.assertEqual(body.count(b"data: [DONE]"), 1)
        data = [json.loads(line[6:]) for line in body.splitlines() if line.startswith(b"data: ") and line != b"data: [DONE]"]
        text = "".join(choice.get("delta", {}).get("content", "") for event in data for choice in event.get("choices", []))
        self.assertEqual(text, "stream 中文")
        self.assertTrue(any(choice.get("finish_reason") == "stop" for event in data for choice in event.get("choices", [])))
        self.wait_usage(lambda v: v["charged_micro_usd"] == 107)
        status, headers, body = self.request("POST", "/v1/messages", self.chat("alias-open", stream=True))
        self.assertEqual(status, 200, body)
        self.assertIn("text/event-stream", headers["content-type"])
        data = [json.loads(line[6:]) for line in body.splitlines() if line.startswith(b"data: ")]
        self.assertEqual(data[0]["type"], "message_start")
        self.assertEqual(data[-1]["type"], "message_stop")
        text = "".join(event["delta"].get("text", "") for event in data if event["type"] == "content_block_delta")
        self.assertEqual(text, "stream 中文")
        self.assertTrue(any(event.get("delta", {}).get("stop_reason") == "end_turn" for event in data))
        usage = self.wait_usage(lambda v: v["charged_micro_usd"] == 279)
        self.assertEqual(usage["pending"], 0)

    def test_truncated_anthropic_stream_keeps_partial_usage_pending(self):
        self.stop_gateway()
        self.config.write_text(self.config.read_text() + "model alias-ant-truncated ant remote-ant-truncated 1000000 2000000 500000 3000000 7\n")
        self.start_gateway()
        self.permit_native()
        for index, (path, model) in enumerate((("/p/ant/truncated-sse", "native"), ("/v1/chat/completions", "alias-ant-truncated")), 1):
            with self.subTest(path=path):
                status, _, body = self.request("POST", path, self.chat(model, stream=True))
                self.assertEqual(status, 200, body)
                self.assertIn("stream 中文".encode(), body)
                self.assertNotIn(b"event: message_stop", body)
                events = self.wait_log(lambda value: len(value) == index * 2)
                self.assertEqual(events[-1]["type"], "pending", events[-1])
                self.assertFalse(events[-1]["usage_known"])
                self.assertEqual((self.usage()["pending"], self.usage()["charged_micro_usd"]), (index, 0))

    def test_chat_anthropic_conversion_both_directions(self):
        chat_result = self.api("POST", "/v1/chat/completions", self.chat("alias-ant"))
        self.assertEqual(chat_result["choices"][0]["message"]["content"], "mock answer")
        ant_sent = self.providers["ant"].snapshot()[-1]
        self.assertEqual(ant_sent["path"], "/v1/messages")
        self.assertEqual(ant_sent["json"]["model"], "remote-ant")
        self.assertEqual(ant_sent["headers"]["x-api-key"], ANT_KEY)
        self.assertEqual(ant_sent["json"]["messages"][0]["content"][0]["text"], "hello")
        self.wait_usage(lambda v: v["charged_micro_usd"] == 252)
        ant_result = self.api("POST", "/v1/messages", {"model": "alias-open", "max_tokens": 32, "messages": [{"role": "user", "content": [{"type": "text", "text": "hello"}]}]})
        self.assertEqual(ant_result["content"][0]["text"], "mock answer")
        open_sent = self.providers["open"].snapshot()[-1]
        self.assertEqual(open_sent["path"], "/v1/chat/completions")
        self.assertEqual(open_sent["json"]["model"], "remote-open")
        self.wait_usage(lambda v: v["charged_micro_usd"] == 424)

    def test_responses_and_gemini_usage(self):
        self.api("POST", "/v1/responses", {"model": "native-response", "input": "hello"})
        self.wait_usage(lambda v: v["charged_micro_usd"] == 257)
        self.permit_native()
        self.api("POST", "/p/gem/v1beta/models/test:generateContent", {"contents": [{"role": "user", "parts": [{"text": "hello"}]}]})
        self.wait_usage(lambda v: v["charged_micro_usd"] == 409)

    def test_duplicate_sensitive_fields_are_rejected(self):
        for body in [b'{"model":"alias-open","model":"alias-ant","messages":[]}', b'{"model":"alias-open","messages":[],"stream":true,"stream":false}']:
            status, _, data = self.request("POST", "/v1/chat/completions", body, headers={"Content-Type": "application/json"})
            self.assertEqual(status, 400, data)
        self.assertEqual(self.providers["open"].snapshot(), [])
        self.assertEqual(self.providers["ant"].snapshot(), [])

    def test_fallback_only_before_any_upstream_request(self):
        self.permit_native()
        self.api("POST", "/p/dead/v1/chat/completions", self.chat("native"))
        self.assertEqual(len(self.providers["backup"].snapshot()), 1)
        self.wait_usage(lambda v: v["charged_micro_usd"] == 172)
        self.api("POST", "/p/drop/v1/chat/completions", self.chat("native"), expected=502)
        self.api("POST", "/p/status/v1/chat/completions", self.chat("native"), expected=503)
        self.assertEqual(len(self.providers["backup"].snapshot()), 1)
        usage = self.wait_usage(lambda v: v["pending"] == 2)
        self.assertEqual(usage["charged_micro_usd"], 172)

    def test_multiple_workers_restart_and_durable_state(self):
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            responses = list(pool.map(lambda _: self.request("POST", "/v1/chat/completions", self.chat())[0], range(12)))
        self.assertEqual(responses, [200] * 12)
        before = self.wait_usage(lambda v: v["charged_micro_usd"] == 12 * 172)
        self.stop_gateway()
        self.start_gateway()
        self.assertEqual(self.usage()["balance_micro_usd"], before["balance_micro_usd"])
        self.assertEqual(self.usage()["charged_micro_usd"], 12 * 172)
        self.api("GET", "/v1/models")

    def test_sigkill_after_upstream_acceptance_preserves_intent_without_replay(self):
        # One worker makes the process serving the blocked request unambiguous.
        self.stop_gateway()
        self.config.write_text(self.config.read_text().replace("workers 3\n", "workers 1\n"))
        self.start_gateway()
        self.permit_native()
        provider = self.providers["open"]
        with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
            future = pool.submit(self.request, "POST", "/p/open/block-after-request", self.chat("native"))
            try:
                self.assertTrue(provider.hold_seen.wait(2), "mock never received the upstream request")
                self.assertEqual(len(provider.snapshot()), 1)
                # Independent CLI replays the journal while the HTTP worker is
                # still blocked: intent must exist before a response arrives.
                self.assertEqual(self.cli("usage", self.state)["pending"], 1)
                os.kill(self.process.pid, signal.SIGKILL)
                self.process.wait(timeout=2)
                with self.assertRaises((OSError, http.client.HTTPException)):
                    future.result(timeout=2)
            finally:
                provider.hold_release.set()
        self.stop_gateway()
        self.start_gateway()
        events = self.admin("GET", "/admin/usage/log")
        self.assertEqual([e["type"] for e in events], ["intent"])
        self.assertFalse(events[0]["usage_known"])
        self.assertEqual(events[0]["cost_micro_usd"], -1)
        self.assertEqual((self.usage()["pending"], self.usage()["charged_micro_usd"]), (1, 0))
        self.api("GET", "/v1/usage")
        self.assertEqual(len(provider.snapshot()), 1, "an unknown-result request was replayed")
        settlement = dict(events[0], input_tokens=10, output_tokens=5, status=200)
        self.admin("POST", "/admin/usage/settle", settlement)
        self.assertEqual((self.usage()["pending"], self.usage()["charged_micro_usd"]), (0, 27))
        self.assertEqual([e["type"] for e in self.admin("GET", "/admin/usage/log")], ["intent", "settled"])
        self.assertEqual(len(provider.snapshot()), 1)

    def test_child_exit_is_reaped(self):
        def child_pids():
            # /proc/PID/task/PID/children is optional (CONFIG_CHECKPOINT_RESTORE).
            # Status PPid is available in the sandbox as well as normal Linux.
            found = []
            for status in Path("/proc").glob("[0-9]*/status"):
                try:
                    fields = dict(line.split(":", 1) for line in status.read_text().splitlines())
                except (FileNotFoundError, ProcessLookupError):
                    continue
                if int(fields["PPid"].strip()) == self.process.pid:
                    found.append(int(fields["Pid"].strip()))
            return found

        deadline = time.monotonic() + 2
        children = []
        while time.monotonic() < deadline:
            children = child_pids()
            if len(children) >= 2:
                break
            time.sleep(0.01)
        self.assertEqual(len(children), 2)
        pid = int(children[0])
        os.kill(pid, signal.SIGTERM)
        deadline = time.monotonic() + 2
        while time.monotonic() < deadline and Path(f"/proc/{pid}").exists():
            time.sleep(0.01)
        self.assertFalse(Path(f"/proc/{pid}").exists(), "exited worker remains a zombie")
        self.api("GET", "/healthz", key=None)

    def test_invalid_empty_credential_and_sentinels(self):
        base = self.config.read_text()
        cases = [
            (base, dict(self.env, OPENAI_UPSTREAM_KEY="")),
            (base.replace("open.mock OPENAI_UPSTREAM_KEY -", "open.mock -invalid -"), self.env),
            (base.replace("open.mock OPENAI_UPSTREAM_KEY -", "open.mock OPENAI_UPSTREAM_KEY -invalid"), self.env),
        ]
        for index, (text, env) in enumerate(cases):
            path = self.root / f"invalid-{index}.conf"
            path.write_text(text)
            proc = subprocess.Popen([str(self.binary), "serve", str(path)], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True)
            try:
                _, errors = proc.communicate(timeout=2)
            except subprocess.TimeoutExpired:
                os.killpg(proc.pid, signal.SIGKILL)
                proc.communicate()
                self.fail("invalid configuration unexpectedly started a server")
            self.assertEqual(proc.returncode, 1)
            self.assertIn(b"invalid configuration", errors)


if __name__ == "__main__":
    unittest.main(verbosity=2)
