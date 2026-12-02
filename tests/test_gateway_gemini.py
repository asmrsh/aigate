#!/usr/bin/env python3
"""Gemini URI routing and protocol conversion through the static gateway."""

import contextlib
import json
import unittest

import test_gateway


class GeminiHandler(test_gateway.ProviderHandler):
    def handle_request(self):
        if ":streamGenerateContent" not in self.path:
            return super().handle_request()
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        record = {"method": self.command, "path": self.path,
                  "headers": {k.lower(): v for k, v in self.headers.items()},
                  "body": body, "json": json.loads(body)}
        with self.server.lock:
            self.server.records.append(record)
        events = [
            {"candidates": [{"index": 0, "content": {"role": "model", "parts": [{"text": "stream "}]}}]},
            {"candidates": [{"index": 0, "content": {"role": "model", "parts": [{"text": "中文"}]}, "finishReason": "STOP"}],
             "usageMetadata": {"promptTokenCount": 100, "candidatesTokenCount": 20,
                               "cachedContentTokenCount": 30, "thoughtsTokenCount": 10}},
        ]
        payload = b"".join(("data: " + json.dumps(event, ensure_ascii=False, separators=(",", ":")) + "\n\n").encode() for event in events)
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Transfer-Encoding", "chunked")
        self.send_header("Connection", "close")
        self.end_headers()
        with contextlib.suppress(BrokenPipeError, ConnectionResetError):
            for offset in range(0, len(payload), 11):
                chunk = payload[offset:offset + 11]
                self.wfile.write(f"{len(chunk):x}\r\n".encode() + chunk + b"\r\n")
                self.wfile.flush()
            self.wfile.write(b"0\r\n\r\n")
        self.close_connection = True


class GatewayGeminiTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        test_gateway.GatewayTests.setUpClass.__func__(cls)
        cls.providers["gem"].RequestHandlerClass = GeminiHandler

    @classmethod
    def tearDownClass(cls):
        test_gateway.GatewayTests.tearDownClass.__func__(cls)

    cli = test_gateway.GatewayTests.cli
    request = test_gateway.GatewayTests.request
    start_gateway = test_gateway.GatewayTests.start_gateway
    stop_gateway = test_gateway.GatewayTests.stop_gateway
    api = test_gateway.GatewayTests.api
    admin = test_gateway.GatewayTests.admin
    usage = test_gateway.GatewayTests.usage
    wait_usage = test_gateway.GatewayTests.wait_usage
    wait_log = test_gateway.GatewayTests.wait_log

    def setUp(self):
        test_gateway.GatewayTests.setUp(self)
        self.stop_gateway()
        with self.config.open("a") as config:
            config.write("model alias-gem gem remote-gem 1000000 2000000 500000 3000000 7\n")
        self.start_gateway()

    def body(self):
        return {"contents": [{"role": "user", "parts": [{"text": "hello 中文"}]}],
                "generationConfig": {"maxOutputTokens": 32}}

    def test_native_url_alias_preserves_body_and_version(self):
        body = b' \n{ "contents" : [{"parts":[{"text":"native"}]}], "safetySettings": [] }\n'
        for version in ("v1beta", "v1"):
            status, _, raw = self.request("POST", f"/{version}/models/alias-gem:generateContent", body,
                                          headers={"Content-Type": "application/json"})
            self.assertEqual(status, 200, raw)
            self.assertEqual(json.loads(raw)["candidates"][0]["content"]["parts"][0]["text"], "mock answer")
            record = self.providers["gem"].snapshot()[-1]
            self.assertEqual(record["path"], f"/{version}/models/remote-gem:generateContent")
            self.assertEqual(record["body"], body)
            self.assertEqual(record["headers"]["x-goog-api-key"], test_gateway.GEM_KEY)
            self.assertNotIn("authorization", record["headers"])
        self.wait_usage(lambda value: value["charged_micro_usd"] == 304)

    def test_gemini_ingress_converts_to_chat_and_anthropic(self):
        for alias, provider, path, remote in (
            ("alias-open", "open", "/v1/chat/completions", "remote-open"),
            ("alias-ant", "ant", "/v1/messages", "remote-ant"),
        ):
            reply = self.api("POST", f"/v1beta/models/{alias}:generateContent", self.body())
            self.assertEqual(reply["candidates"][0]["content"]["parts"][0]["text"], "mock answer")
            record = self.providers[provider].snapshot()[-1]
            self.assertEqual(record["path"], path)
            self.assertEqual(record["json"]["model"], remote)
            self.assertEqual(record["json"]["max_tokens"], 32)
            self.assertNotIn("contents", record["json"])
        self.wait_usage(lambda value: value["charged_micro_usd"] == 424)

    def test_uri_policy_uses_public_alias_and_rejects_ambiguous_body(self):
        self.admin("POST", f"/admin/keys/{self.keyid}/models", {"allowed_models": ["alias-gem"]})
        self.api("POST", "/v1beta/models/alias-gem:generateContent", self.body())
        for model in ("remote-gem", "alias-open", "alias-gem-more"):
            self.api("POST", f"/v1beta/models/{model}:generateContent", self.body(), expected=403)
        for field, value in (("model", "alias-open"), ("stream", False), ("stream", True)):
            self.api("POST", "/v1beta/models/alias-gem:generateContent", {**self.body(), field: value}, expected=400)
        self.assertEqual(len(self.providers["gem"].snapshot()), 1)
        self.assertEqual(self.providers["open"].snapshot(), [])

    def test_native_gemini_sse_preserves_events_and_bills_final_usage(self):
        status, headers, raw = self.request("POST", "/v1beta/models/alias-gem:streamGenerateContent?alt=sse", self.body())
        self.assertEqual(status, 200, raw)
        self.assertIn("text/event-stream", headers["content-type"])
        events = [json.loads(line[6:]) for line in raw.splitlines() if line.startswith(b"data: ")]
        self.assertEqual(len(events), 2)
        self.assertEqual(events[1]["candidates"][0]["finishReason"], "STOP")
        self.assertEqual(self.providers["gem"].snapshot()[-1]["path"], "/v1beta/models/remote-gem:streamGenerateContent?alt=sse")
        self.wait_usage(lambda value: value["charged_micro_usd"] == 152 and value["pending"] == 0)

    def test_cross_gemini_stream_is_rejected_before_send(self):
        self.api("POST", "/v1beta/models/alias-open:streamGenerateContent?alt=sse", self.body(), expected=400)
        self.assertEqual(self.providers["open"].snapshot(), [])
        self.assertEqual(self.usage()["charged_micro_usd"], 0)

    def test_only_explicit_valid_gemini_operations_have_default_permission(self):
        for path in (
            "/v1beta/models/alias-gem:delete",
            "/v1beta/models/alias-gem:generateContent?key=must-not-forward",
            "/v1beta/models/alias-gem:generateContent/extra",
        ):
            self.api("POST", path, self.body(), expected=403)
        for model in ("", "x/y", "x%2Fy", "x" * 256):
            self.api("POST", f"/v1beta/models/{model}:generateContent", self.body(), expected=400)
        self.api("GET", "/v1beta/models/alias-gem:generateContent", expected=403)
        for body in (b"{} extra", b"[]", b"", b'{"model":"alias-gem"}'):
            status, _, raw = self.request("POST", "/v1beta/models/alias-gem:generateContent", body,
                                          headers={"Content-Type": "application/json"})
            self.assertEqual(status, 400, raw)
        for provider in self.providers.values():
            self.assertEqual(provider.snapshot(), [])


if __name__ == "__main__":
    unittest.main()
