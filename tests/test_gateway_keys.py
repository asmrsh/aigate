#!/usr/bin/env python3
"""End-to-end provider credential pools, using only local mock HTTP servers."""

import contextlib
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import unittest

import test_gateway


KEYS = {
    "open": ("pool-open-primary-synthetic", "pool-open-secondary-synthetic"),
    "ant": ("pool-ant-primary-synthetic", "pool-ant-secondary-synthetic"),
    "gem": ("pool-gem-primary-synthetic", "pool-gem-secondary-synthetic"),
}


def session_slot(value, size=2):
    result = 14695981039346656037
    for byte in value.encode():
        result = ((result ^ byte) * 1099511628211) & ((1 << 64) - 1)
    return result % size


class GatewayKeyTests(unittest.TestCase):
    # Reuse the build, provider, process and request helpers without inheriting
    # the original test class: unittest must not rerun its unrelated test cases.
    @classmethod
    def setUpClass(cls):
        test_gateway.GatewayTests.setUpClass.__func__(cls)

    @classmethod
    def tearDownClass(cls):
        test_gateway.GatewayTests.tearDownClass.__func__(cls)

    cli = test_gateway.GatewayTests.cli
    request = test_gateway.GatewayTests.request
    start_gateway = test_gateway.GatewayTests.start_gateway
    stop_gateway = test_gateway.GatewayTests.stop_gateway

    def setUp(self):
        for provider in self.providers.values():
            provider.reset()
        self.tmp = tempfile.TemporaryDirectory(prefix="aigate-key-pool-e2e-")
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.state = self.root / "state"
        self.config = self.root / "aigate.conf"
        self.port = test_gateway.free_port()
        self.process = None
        self.stderr = None
        self.addCleanup(self.stop_gateway)
        self.env = dict(os.environ, POOL_TEST_ADMIN=test_gateway.ADMIN)
        self.lines = [f"listen 127.0.0.1 {self.port}", f"state {self.state}",
                      "admin_env POOL_TEST_ADMIN", "workers 1", "timeout 2"]
        protocols = {"open": "openai", "ant": "anthropic", "gem": "gemini"}
        for name, protocol in protocols.items():
            primary = f"POOL_{name.upper()}_PRIMARY"
            secondary = f"POOL_{name.upper()}_SECONDARY"
            duplicate = f"POOL_{name.upper()}_PRIMARY_ALIAS"
            self.env[primary], self.env[secondary] = KEYS[name]
            self.env[duplicate] = KEYS[name][0]
            self.lines += [
                f"upstream {name} {protocol} 127.0.0.1 "
                f"{self.providers[name].server_port} {name}.mock {primary} -",
                f"credential {name} {secondary}",
                f"credential {name} {duplicate}",
                f"price {name} 0 0 0 0 0",
            ]
        self.lines.append("default open")
        self.write_config()
        created = self.cli("key", "create", self.state, "pool-client", "1000000")
        self.keyid, self.key = created["id"], created["key"]
        self.cli("key", "permissions", self.state, self.keyid, "1")
        self.start_gateway()

    def write_config(self, extra=()):
        self.config.write_text("\n".join([*self.lines, *extra]) + "\n")

    def provider_request(self, provider="open", headers=None, auth="bearer",
                         client_key=None):
        headers = dict(headers or {})
        key = self.key if client_key is None else client_key
        if auth == "bearer":
            headers["Authorization"] = "Bearer " + key
        else:
            headers[auth] = key
        if provider == "open":
            path = "/v1/chat/completions"
            body = {"model": "pool-model", "messages": [
                {"role": "user", "content": "local credential pool fixture"}]}
        elif provider == "ant":
            path = "/p/ant/v1/messages"
            body = {"model": "pool-model", "max_tokens": 16, "messages": [
                {"role": "user", "content": "local credential pool fixture"}]}
        else:
            path = "/p/gem/v1beta/models/pool-model:generateContent"
            body = {"contents": [{"role": "user", "parts": [
                {"text": "local credential pool fixture"}]}]}
        status, _, response = self.request("POST", path, body, key=None,
                                           headers=headers)
        self.assertEqual(status, 200, response.decode(errors="replace"))
        record = self.providers[provider].snapshot()[-1]
        self.assertNotIn(key, json.dumps(record["headers"]))
        return record["headers"]

    def assert_upstream_credential(self, headers, provider, expected):
        if provider == "open":
            self.assertEqual(headers.get("authorization"), "Bearer " + expected)
            self.assertNotIn("x-api-key", headers)
            self.assertNotIn("x-goog-api-key", headers)
        elif provider == "ant":
            self.assertEqual(headers.get("x-api-key"), expected)
            self.assertEqual(headers.get("anthropic-version"), "2023-06-01")
            self.assertNotIn("authorization", headers)
            self.assertNotIn("x-goog-api-key", headers)
        else:
            self.assertEqual(headers.get("x-goog-api-key"), expected)
            self.assertNotIn("authorization", headers)
            self.assertNotIn("x-api-key", headers)

    def assert_startup_rejected(self):
        process = subprocess.Popen([str(self.binary), "serve", str(self.config)],
                                   env=self.env, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, start_new_session=True)
        try:
            stdout, stderr = process.communicate(timeout=3)
        except subprocess.TimeoutExpired:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(process.pid, signal.SIGKILL)
            process.communicate(timeout=3)
            self.fail("invalid credential configuration started a live server")
        self.assertNotEqual(process.returncode, 0)
        self.assertIn(b"invalid configuration", stderr)
        self.assertEqual(stdout, b"")
        for value in (self.key, *(key for pool in KEYS.values() for key in pool)):
            self.assertNotIn(value.encode(), stderr)

    def test_primary_and_credentials_register_deduplicate_and_rotate(self):
        # Each upstream declaration registers its primary key; the credential
        # alias has equal content and must not create a third selection slot.
        for index in range(8):
            headers = self.provider_request()
            self.assert_upstream_credential(headers, "open", KEYS["open"][index % 2])
        self.assertEqual(len(self.providers["open"].snapshot()), 8)

    def test_session_and_conversation_headers_share_stable_hash(self):
        for value in ("conversation-one", "conversation-two", "CaseSensitive"):
            expected = KEYS["open"][session_slot(value)]
            for name in ("x-session-id", "X-SESSION-ID", "x-conversation-id",
                         "X-ConVersation-ID", "x-session-id"):
                headers = self.provider_request(headers={name: value})
                self.assert_upstream_credential(headers, "open", expected)
        # Sticky requests never advance the single worker's RR cursor.
        self.assert_upstream_credential(self.provider_request(), "open", KEYS["open"][0])
        self.assert_upstream_credential(self.provider_request(), "open", KEYS["open"][1])

    def test_conflicting_headers_use_rr_and_identical_duplicates_stay_sticky(self):
        conflicts = [
            {"x-session-id": "a", "x-conversation-id": "b"},
            {"x-session-id": "a", "X-SESSION-ID": "b"},
            {"x-conversation-id": "first", "X-Conversation-ID": "second"},
            {"x-session-id": "b", "x-conversation-id": "a"},
        ]
        for index, headers in enumerate(conflicts):
            self.assert_upstream_credential(self.provider_request(headers=headers),
                                            "open", KEYS["open"][index % 2])
        value = "same-session-in-both-aliases"
        expected = KEYS["open"][session_slot(value)]
        for _ in range(4):
            headers = self.provider_request(headers={"x-session-id": value,
                                                     "x-conversation-id": value})
            self.assert_upstream_credential(headers, "open", expected)
        self.assert_upstream_credential(self.provider_request(), "open", KEYS["open"][0])

    def test_gateway_auth_is_stripped_for_all_provider_header_styles(self):
        other = self.cli("key", "create", self.state, "other-pool-client", "1000000")
        self.cli("key", "permissions", self.state, other["id"], "1")
        for provider in ("open", "ant", "gem"):
            for index, auth in enumerate(("bearer", "x-api-key", "x-goog-api-key", "bearer")):
                client_key = self.key if index % 2 == 0 else other["key"]
                headers = self.provider_request(provider, auth=auth,
                                                client_key=client_key)
                self.assert_upstream_credential(headers, provider, KEYS[provider][index % 2])
                for unrelated in (self.key, other["key"], test_gateway.ADMIN):
                    self.assertNotIn(unrelated, json.dumps(headers))
        # Credential values also remain absent from the gateway's audit stream.
        audit = os.pread(self.stderr.fileno(), 1048576, 0)
        for value in (self.key, other["key"], *(key for pool in KEYS.values() for key in pool)):
            self.assertNotIn(value.encode(), audit)

    def test_missing_primary_or_additional_environment_fails_startup(self):
        self.stop_gateway()
        for name in ("POOL_OPEN_PRIMARY", "POOL_OPEN_SECONDARY"):
            value = self.env.pop(name)
            try:
                self.assert_startup_rejected()
            finally:
                self.env[name] = value
        self.env["POOL_OPEN_SECONDARY"] = ""
        self.assert_startup_rejected()

    def test_sixteen_unique_keys_start_but_seventeenth_fails(self):
        self.stop_gateway()
        extra = []
        expected = list(KEYS["open"])
        for index in range(14):
            env_name = f"POOL_OPEN_EXTRA_{index}"
            value = f"pool-capacity-synthetic-{index}"
            self.env[env_name] = value
            extra.append(f"credential open {env_name}")
            expected.append(value)
        self.write_config(extra)
        self.start_gateway()
        for value in expected + expected[:1]:
            self.assert_upstream_credential(self.provider_request(), "open", value)
        self.stop_gateway()
        self.env["POOL_OPEN_OVER_CAPACITY"] = "pool-seventeenth-unique-synthetic"
        self.write_config([*extra, "credential open POOL_OPEN_OVER_CAPACITY"])
        self.assert_startup_rejected()


if __name__ == "__main__":
    unittest.main(verbosity=2)
