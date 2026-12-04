"""Black-box protocol/accounting tests against the freestanding assembly ABI."""
import json
import pathlib
import struct
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


class ProtocolTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        subprocess.run(["asmr", "sync"], cwd=ROOT, check=True)
        archive = ROOT / ".asmr/lib/libasmr-reuse.a"
        cls.temp = tempfile.TemporaryDirectory(prefix="aigate-protocol-")
        build = pathlib.Path(cls.temp.name)
        objects = []
        for source in [ROOT / "src/json.s", ROOT / "src/protocol.s", ROOT / "tests/protocol_driver.s"]:
            obj = build / (source.stem + ".o")
            subprocess.run(["as", "--fatal-warnings", "-I", str(ROOT / "include"),
                            "-I", str(ROOT / ".asmr/include"), "-o", str(obj), str(source)], check=True)
            objects.append(str(obj))
        cls.binary = build / "protocol-test"
        subprocess.run(["ld", "-z", "noexecstack", "-o", str(cls.binary), *objects, str(archive)], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def run_api(self, mode, source, target, data, cap=1048576):
        if not isinstance(data, bytes):
            data = json.dumps(data, ensure_ascii=False, separators=(",", ":")).encode()
        return subprocess.run([str(self.binary), str(mode), str(source), str(target), str(cap)], input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True).stdout

    def usage(self, source, value):
        result = self.run_api(0, source, 0, value)
        self.assertEqual(len(result), 136)
        status = struct.unpack_from("<q", result)[0]
        values = struct.unpack_from("<16Q", result, 8)
        return status, values

    def translate(self, source, target, value, response=False):
        raw = self.run_api(2 if response else 1, source, target, value)
        status = struct.unpack_from("<q", raw)[0]
        self.assertGreaterEqual(status, 0, (status, value))
        self.assertEqual(status, len(raw) - 8)
        return json.loads(raw[8:])

    def test_chat_anthropic_text_and_tools(self):
        chat = {
            "model": "test", "max_tokens": 64, "temperature": 0.2,
            "messages": [
                {"role": "system", "content": "说中文 \"引号\""},
                {"role": "user", "content": "天气?"},
                {"role": "assistant", "content": None, "tool_calls": [{"id": "call_1", "type": "function", "function": {"name": "weather", "arguments": '{"city":"台北"}'}}]},
                {"role": "tool", "tool_call_id": "call_1", "content": "晴天"},
            ],
            "tools": [{"type": "function", "function": {"name": "weather", "description": "天气", "parameters": {"type": "object", "properties": {"city": {"type": "string"}}}}}],
            "tool_choice": "auto", "stop": "END",
        }
        ant = self.translate(1, 2, chat)
        self.assertEqual(ant["system"][0]["text"], '说中文 "引号"')
        self.assertEqual(ant["messages"][1]["content"][0]["input"], {"city": "台北"})
        self.assertEqual(ant["messages"][2]["content"][0]["tool_use_id"], "call_1")
        self.assertEqual(ant["stop_sequences"], ["END"])
        restored = self.translate(2, 1, ant)
        self.assertEqual(json.loads(restored["messages"][2]["tool_calls"][0]["function"]["arguments"]), {"city": "台北"})
        self.assertEqual(restored["messages"][3]["role"], "tool")
        self.assertEqual(restored["tools"], chat["tools"])

    def test_semantic_fields_are_not_dropped(self):
        base = {"model": "x", "max_tokens": 20, "messages": [{"role": "user", "content": "hi"}]}
        for changed in [dict(base, metadata={"important": True}), dict(base, n=2), dict(base, reasoning_effort="high")]:
            raw = self.run_api(1, 1, 2, changed)
            self.assertEqual(struct.unpack_from("<q", raw)[0], -95)
        invalid = dict(base, messages=[{"role": "assistant", "content": None, "tool_calls": [{"id": "x", "type": "function", "function": {"name": "f", "arguments": "not JSON"}}]}])
        raw = self.run_api(1, 1, 2, invalid)
        self.assertEqual(struct.unpack_from("<q", raw)[0], -22)

    def test_chat_anthropic_responses(self):
        chat = {"id": "reply_1", "object": "chat.completion", "created": 100, "model": "test", "choices": [{"index": 0, "message": {"role": "assistant", "content": "完成\n", "tool_calls": [{"id": "call_1", "type": "function", "function": {"name": "weather", "arguments": '{"city":"台北"}'}}]}, "finish_reason": "tool_calls"}], "usage": {"prompt_tokens": 100, "completion_tokens": 40, "prompt_tokens_details": {"cached_tokens": 20}}}
        ant = self.translate(1, 2, chat, response=True)
        self.assertEqual(ant["content"][0], {"type": "text", "text": "完成\n"})
        self.assertEqual(ant["content"][1]["input"], {"city": "台北"})
        self.assertEqual(ant["usage"]["input_tokens"], 80)
        self.assertEqual(ant["stop_reason"], "tool_use")
        restored = self.translate(2, 1, ant, response=True)
        self.assertEqual(restored["choices"][0]["message"]["content"], "完成\n")
        self.assertEqual(restored["choices"][0]["finish_reason"], "tool_calls")
        self.assertEqual(restored["usage"]["prompt_tokens"], 100)
        self.assertEqual(restored["usage"]["completion_tokens"], 40)

    def test_url_and_base64_image_round_trip(self):
        for url in ["https://example.test/a.png?x=1&y=中文", "data:image/png;base64,aGVsbG8="]:
            chat = {"model": "x", "max_tokens": 32, "messages": [{"role": "user", "content": [{"type": "text", "text": "describe"}, {"type": "image_url", "image_url": {"url": url}}]}]}
            ant = self.translate(1, 2, chat)
            restored = self.translate(2, 1, ant)
            self.assertEqual(restored["messages"][1]["content"] if restored["messages"][0]["role"] == "system" else restored["messages"][0]["content"], chat["messages"][0]["content"])

    def test_responses_request_text_and_tool_loop(self):
        chat = {"model": "x", "max_tokens": 40, "messages": [{"role": "system", "content": "Be concise"}, {"role": "user", "content": "天气"}, {"role": "assistant", "content": None, "tool_calls": [{"id": "call_1", "type": "function", "function": {"name": "weather", "arguments": '{"city":"台北"}'}}]}, {"role": "tool", "tool_call_id": "call_1", "content": "sunny"}], "tools": [{"type": "function", "function": {"name": "weather", "parameters": {"type": "object"}}}], "tool_choice": "auto"}
        response_request = self.translate(1, 4, chat)
        self.assertEqual(response_request["max_output_tokens"], 40)
        self.assertEqual(response_request["input"][2]["type"], "function_call")
        self.assertEqual(response_request["input"][3]["type"], "function_call_output")
        restored = self.translate(4, 1, response_request)
        self.assertEqual(restored["messages"][2]["tool_calls"][0]["function"]["name"], "weather")
        self.assertEqual(restored["messages"][3]["tool_call_id"], "call_1")
        self.assertEqual(restored["tools"], chat["tools"])
        simple = self.translate(4, 1, {"model": "x", "input": "hello", "instructions": "short"})
        self.assertEqual(simple["messages"], [{"role": "system", "content": "short"}, {"role": "user", "content": "hello"}])

    def test_responses_reply_text_and_tools(self):
        body = {"id": "resp_1", "object": "response", "created_at": 20, "model": "x", "status": "completed", "output": [{"type": "message", "role": "assistant", "id": "msg_1", "status": "completed", "content": [{"type": "output_text", "text": "One", "annotations": []}, {"type": "output_text", "text": "Two", "annotations": []}]}, {"type": "function_call", "id": "fc_1", "call_id": "call_1", "name": "weather", "arguments": '{"city":"台北"}', "status": "completed"}], "usage": {"input_tokens": 100, "output_tokens": 30, "input_tokens_details": {"cached_tokens": 20}, "output_tokens_details": {"reasoning_tokens": 10}}}
        chat = self.translate(4, 1, body, response=True)
        self.assertEqual(chat["choices"][0]["message"]["content"], "OneTwo")
        self.assertEqual(chat["choices"][0]["message"]["tool_calls"][0]["id"], "call_1")
        restored = self.translate(1, 4, chat, response=True)
        self.assertEqual(restored["model"], "x")
        self.assertEqual(restored["status"], "completed")
        self.assertEqual(restored["output"][0]["content"][0]["text"], "OneTwo")
        self.assertEqual(restored["output"][1]["call_id"], "call_1")
        self.assertEqual(restored["usage"]["output_tokens"], 30)

    def test_gemini_text_request_round_trip(self):
        chat = {"model": "x", "messages": [{"role": "system", "content": "中文"}, {"role": "user", "content": "你好"}, {"role": "assistant", "content": "你好!"}], "max_tokens": 40, "temperature": 0.2, "top_p": 0.9, "stop": "END"}
        gem = self.translate(1, 3, chat)
        self.assertNotIn("model", gem)
        self.assertEqual(gem["contents"][1]["role"], "model")
        self.assertEqual(gem["generationConfig"]["maxOutputTokens"], 40)
        gem["model"] = "x"  # The router extracts the model from Gemini's path.
        restored = self.translate(3, 1, gem)
        self.assertEqual([x["role"] for x in restored["messages"]], ["system", "user", "assistant"])
        self.assertEqual(restored["messages"][1]["content"][0]["text"], "你好")
        self.assertEqual(restored["max_tokens"], 40)

    def test_gemini_tools_parallel_ids_and_schema_normalization(self):
        gem = {"model": "x", "contents": [
            {"role": "user", "parts": [{"text": "weather"}]},
            {"role": "model", "parts": [{"text": "checking"}, {"functionCall": {"id": "c1", "name": "weather", "args": {"city": "台北"}}, "thoughtSignature": "AQID"}, {"functionCall": {"id": "c2", "name": "weather", "args": {"city": "東京"}}}]},
            {"role": "user", "parts": [{"functionResponse": {"id": "c2", "name": "weather", "response": {"temp": 20}}}, {"functionResponse": {"id": "c1", "name": "weather", "response": {"temp": 25}}}]},
        ], "tools": [{"functionDeclarations": [{"name": "weather", "description": "lookup", "parameters": {"type": "OBJECT", "properties": {"city": {"type": "STRING"}, "type": {"type": "STRING", "enum": ["OBJECT"]}}, "required": ["city"]}}]}], "toolConfig": {"functionCallingConfig": {"mode": "ANY"}}}
        chat = self.translate(3, 1, gem)
        self.assertEqual(chat["tools"][0]["function"]["parameters"], {"type": "object", "properties": {"city": {"type": "string"}, "type": {"type": "string", "enum": ["OBJECT"]}}, "required": ["city"]})
        self.assertEqual(chat["messages"][1]["tool_calls"][0]["extra_content"]["google"]["thought_signature"], "AQID")
        self.assertEqual([m["tool_call_id"] for m in chat["messages"] if m["role"] == "tool"], ["c2", "c1"])
        restored = self.translate(1, 3, chat)
        self.assertEqual(restored["contents"], gem["contents"])
        self.assertEqual(restored["tools"][0]["functionDeclarations"][0]["parametersJsonSchema"], chat["tools"][0]["function"]["parameters"])
        self.assertEqual(restored["toolConfig"], gem["toolConfig"])

    def test_gemini_missing_ids_and_ambiguous_results(self):
        model = {"role": "model", "parts": [{"functionCall": {"name": "f", "args": {}}, "thoughtSignature": "sig"}]}
        result = {"role": "user", "parts": [{"functionResponse": {"name": "f", "response": {"value": 1}}}]}
        native = {"model": "x", "contents": [model, result]}
        chat = self.translate(3, 1, native)
        self.assertEqual(chat["messages"][0]["tool_calls"][0]["id"], "call_gem_0")
        self.assertTrue(chat["messages"][0]["tool_calls"][0]["extra_content"]["google"]["id_absent"])
        restored = self.translate(1, 3, chat)
        self.assertEqual(restored["contents"], native["contents"])
        ambiguous = {"model": "x", "contents": [{"role": "model", "parts": [{"functionCall": {"name": "f", "args": {"n": 1}}}, {"functionCall": {"name": "f", "args": {"n": 2}}}]}, result]}
        raw = self.run_api(1, 3, 1, ambiguous)
        self.assertEqual(struct.unpack_from("<q", raw)[0], -95)
        orphan = {"model": "x", "contents": [result]}
        self.assertEqual(struct.unpack_from("<q", self.run_api(1, 3, 1, orphan))[0], -22)

    def test_gemini_images_preserve_mime_uri_and_signatures(self):
        parts = [{"text": "see"}, {"inlineData": {"mimeType": "image/png", "data": "aGVsbG8="}}, {"fileData": {"mimeType": "image/jpeg", "fileUri": "gs://bucket/picture.jpg"}, "thoughtSignature": "file-sig"}]
        gem = {"model": "x", "contents": [{"role": "user", "parts": parts}]}
        chat = self.translate(3, 1, gem)
        self.assertEqual(chat["messages"][0]["content"][1]["image_url"]["url"], "data:image/png;base64,aGVsbG8=")
        self.assertEqual(chat["messages"][0]["content"][2]["extra_content"]["google"]["mime_type"], "image/jpeg")
        restored = self.translate(1, 3, chat)
        self.assertEqual(restored["contents"][0]["parts"], parts)
        for url in ["https://example.test/image.png", "data:image/png;base64,aGVsbG8="]:
            source = {"model": "x", "messages": [{"role": "user", "content": [{"type": "image_url", "image_url": {"url": url}}]}]}
            native = self.translate(1, 3, source)
            native["model"] = "x"
            round_trip = self.translate(3, 1, native)
            user = [m for m in round_trip["messages"] if m["role"] == "user"][0]
            self.assertEqual(user["content"], source["messages"][0]["content"])

    def test_gemini_response_signatures_keep_part_boundaries(self):
        parts = [{"text": "A"}, {"text": "B", "thoughtSignature": "text-sig"}, {"functionCall": {"name": "f", "args": {"n": 1}}, "thoughtSignature": "call-sig"}]
        reply = {"responseId": "g", "modelVersion": "x", "candidates": [{"content": {"role": "model", "parts": parts}, "finishReason": "STOP"}]}
        chat = self.translate(3, 1, reply, response=True)
        message = chat["choices"][0]["message"]
        self.assertEqual(message["content"], "AB")
        self.assertEqual(message["extra_content"]["google"]["text_parts"], parts[:2])
        self.assertEqual(chat["choices"][0]["finish_reason"], "tool_calls")
        restored = self.translate(1, 3, chat, response=True)
        self.assertEqual(restored["candidates"][0]["content"]["parts"], parts)
        request = {"model": "x", "messages": [message, {"role": "tool", "tool_call_id": "call_gem_0", "content": '{"value":2}'}]}
        replay = self.translate(1, 3, request)
        self.assertEqual(replay["contents"][0]["parts"], parts)
        edited = dict(request, messages=[dict(message, content="edited")])
        self.assertEqual(struct.unpack_from("<q", self.run_api(1, 1, 3, edited))[0], -95)
        for target in [2, 4]:
            self.assertEqual(struct.unpack_from("<q", self.run_api(2, 3, target, reply))[0], -95)

    def test_gemini_unrepresentable_features_fail_explicitly(self):
        bad_parts = [{"text": "x", "inlineData": {"mimeType": "image/png", "data": "x"}}, {"inlineData": {"mimeType": "audio/wav", "data": "x"}}, {"text": "thinking", "thought": True}]
        for part in bad_parts:
            data = {"model": "x", "contents": [{"role": "user", "parts": [part]}]}
            self.assertEqual(struct.unpack_from("<q", self.run_api(1, 3, 1, data))[0], -95)
        for extra in [{"nullable": True}, {"propertyOrdering": ["x"]}, {"minItems": "2"}]:
            data = {"model": "x", "contents": [{"role": "user", "parts": [{"text": "x"}]}], "tools": [{"functionDeclarations": [{"name": "f", "parameters": dict({"type": "OBJECT"}, **extra)}]}]}
            self.assertEqual(struct.unpack_from("<q", self.run_api(1, 3, 1, data))[0], -95)

    def test_responses_images_preserve_detail(self):
        image = {"type": "image_url", "image_url": {"url": "data:image/png;base64,aGVsbG8=", "detail": "high"}}
        chat = {"model": "x", "messages": [{"role": "user", "content": [image]}]}
        request = self.translate(1, 4, chat)
        self.assertEqual(request["input"][0]["content"][0], {"type": "input_image", "image_url": image["image_url"]["url"], "detail": "high"})
        restored = self.translate(4, 1, request)
        self.assertEqual(restored["messages"][0]["content"][0], image)
        raw = self.run_api(1, 4, 2, dict(request, max_output_tokens=50))
        self.assertEqual(struct.unpack_from("<q", raw)[0], -95)

    def test_gemini_response_round_trip(self):
        gem = {"responseId": "g1", "modelVersion": "gemini-test", "candidates": [{"index": 0, "content": {"role": "model", "parts": [{"text": "你"}, {"text": "好"}]}, "finishReason": "STOP"}], "usageMetadata": {"promptTokenCount": 50, "candidatesTokenCount": 10, "thoughtsTokenCount": 5, "cachedContentTokenCount": 20}}
        chat = self.translate(3, 1, gem, response=True)
        self.assertEqual(chat["model"], "gemini-test")
        self.assertEqual(chat["choices"][0]["message"]["content"], "你好")
        self.assertEqual(chat["usage"]["completion_tokens"], 15)
        restored = self.translate(1, 3, chat, response=True)
        self.assertEqual(restored["candidates"][0]["content"]["parts"], [{"text": "你好"}])
        self.assertEqual(restored["usageMetadata"]["candidatesTokenCount"], 10)
        self.assertEqual(restored["usageMetadata"]["thoughtsTokenCount"], 5)

    def test_protocol_pairs_compose_for_text(self):
        chat_request = {"model": "x", "max_tokens": 20, "messages": [{"role": "user", "content": "hello"}]}
        chat_response = {"id": "c", "model": "x", "choices": [{"index": 0, "message": {"role": "assistant", "content": "ok"}, "finish_reason": "stop"}], "usage": {"prompt_tokens": 10, "completion_tokens": 2}}
        requests = {1: chat_request}
        responses = {1: chat_response}
        for proto in [2, 3, 4]:
            requests[proto] = self.translate(1, proto, chat_request)
            if proto == 3:
                requests[proto]["model"] = "x"
            responses[proto] = self.translate(1, proto, chat_response, response=True)
        for source in [1, 2, 3, 4]:
            for target in [1, 2, 3, 4]:
                with self.subTest(source=source, target=target):
                    self.translate(source, target, requests[source])
                    self.translate(source, target, responses[source], response=True)

    def test_all_protocol_tools_and_images_compose(self):
        call = {"id": "call_1", "type": "function", "function": {"name": "lookup", "arguments": '{"term":"中文"}'}}
        image = {"type": "image_url", "image_url": {"url": "https://example.test/image.png"}}
        base = {"model": "x", "max_tokens": 30, "messages": [{"role": "user", "content": [{"type": "text", "text": "look"}, image]}, {"role": "assistant", "content": None, "tool_calls": [call]}, {"role": "tool", "tool_call_id": "call_1", "content": "result"}], "tools": [{"type": "function", "function": {"name": "lookup", "parameters": {"type": "object"}}}]}
        reply = {"id": "c", "model": "x", "choices": [{"index": 0, "message": {"role": "assistant", "content": "text", "tool_calls": [call]}, "finish_reason": "tool_calls"}]}
        requests = {p: self.translate(1, p, base) for p in [1, 2, 3, 4]}
        responses = {p: self.translate(1, p, reply, response=True) for p in [1, 2, 3, 4]}
        requests[3]["model"] = "x"
        for source in [1, 2, 3, 4]:
            for target in [1, 2, 3, 4]:
                with self.subTest(source=source, target=target):
                    translated = self.translate(source, target, requests[source])
                    if target == 3:
                        translated["model"] = "x"
                    chat = self.translate(target, 1, translated)
                    users = [m for m in chat["messages"] if m["role"] == "user"]
                    self.assertEqual(users[0]["content"][1], image)
                    calls = [m["tool_calls"][0] for m in chat["messages"] if "tool_calls" in m]
                    self.assertEqual(calls[0]["id"], "call_1")
                    self.assertEqual(json.loads(calls[0]["function"]["arguments"]), {"term": "中文"})
                    self.assertTrue(any(m["role"] == "tool" and m["tool_call_id"] == "call_1" for m in chat["messages"]))
                    self.assertEqual(chat["tools"], base["tools"])
                    translated_reply = self.translate(source, target, responses[source], response=True)
                    chat_reply = self.translate(target, 1, translated_reply, response=True)
                    self.assertEqual(chat_reply["choices"][0]["message"]["tool_calls"][0]["id"], "call_1")

    def test_unknown_usage_stays_absent_in_converted_reply(self):
        ant = {"id": "m", "type": "message", "role": "assistant", "model": "x", "content": [{"type": "text", "text": "ok"}], "stop_reason": "end_turn"}
        converted = self.translate(2, 1, ant, response=True)
        self.assertNotIn("usage", converted)

    def test_usage_four_protocols(self):
        fixtures = [
            (1, {"usage": {"prompt_tokens": 100, "completion_tokens": 40, "prompt_tokens_details": {"cached_tokens": 30}, "completion_tokens_details": {"reasoning_tokens": 12}}}, (70, 40, 30, 0, 12)),
            (4, {"response": {"usage": {"input_tokens": 120, "output_tokens": 70, "input_tokens_details": {"cached_tokens": 20}, "output_tokens_details": {"reasoning_tokens": 45}}}}, (100, 70, 20, 0, 45)),
            (2, {"usage": {"input_tokens": 100, "output_tokens": 30, "cache_read_input_tokens": 50, "cache_creation_input_tokens": 20}}, (100, 30, 50, 20, 0)),
            (3, {"usageMetadata": {"promptTokenCount": 100, "candidatesTokenCount": 20, "cachedContentTokenCount": 30, "thoughtsTokenCount": 10}}, (70, 30, 30, 0, 10)),
        ]
        for proto, body, expected in fixtures:
            with self.subTest(proto=proto):
                status, values = self.usage(proto, body)
                self.assertEqual(status, 1)
                self.assertEqual(values[1:6], expected)
                self.assertEqual(values[12], 1)

    def test_missing_is_unknown_zero_is_known(self):
        for body in [{}, {"usage": None}, {"usage": {}}]:
            status, values = self.usage(1, body)
            self.assertEqual((status, values[12]), (0, 0))
        status, values = self.usage(1, {"usage": {"prompt_tokens": 0, "completion_tokens": 0}})
        self.assertEqual((status, values[12]), (1, 1))

    def test_invalid_usage_is_transactional(self):
        for body in [{"usage": {"prompt_tokens": -1}}, {"usage": {"prompt_tokens": "12"}}, {"usage": {"prompt_tokens": 4, "prompt_tokens_details": {"cached_tokens": 5}}}, {"usage": {"prompt_tokens": 20, "prompt_tokens_details": []}}, {"usage": {"completion_tokens": 20, "completion_tokens_details": 7}}, {"usage": []}, b'{"usage":']:
            status, values = self.usage(1, body)
            self.assertEqual(status, -22)
            self.assertEqual(values, (0,) * 16)

    def test_anthropic_stream_usage_is_cumulative(self):
        events = [
            {"type": "message_start", "message": {"usage": {"input_tokens": 20, "output_tokens": 1, "cache_read_input_tokens": 100}}},
            {"type": "content_block_delta", "delta": {"type": "text_delta", "text": "hello"}},
            {"type": "message_delta", "usage": {"output_tokens": 15}},
            {"type": "message_delta", "usage": {"output_tokens": -1}},
        ]
        encoded = [json.dumps(x).encode() for x in events]
        payload = b"".join(struct.pack("<Q", len(x)) + x for x in encoded)
        raw = self.run_api(3, 2, 0, payload)
        results = [(struct.unpack_from("<q", raw, i)[0], struct.unpack_from("<16Q", raw, i + 8)) for i in range(0, len(raw), 136)]
        self.assertEqual([s for s, _ in results], [1, 0, 1, -22])
        self.assertEqual(results[-1][1][1:4], (20, 15, 100))

    def test_partial_usage_updates_preserve_partition_and_do_not_double_count(self):
        fixtures = [
            (1, [
                {"usage": {"prompt_tokens": 100, "completion_tokens": 30, "prompt_tokens_details": {"cached_tokens": 20}}},
                {"usage": {"prompt_tokens_details": {"cached_tokens": 40}}},
                {"usage": {"completion_tokens_details": {"reasoning_tokens": 10}}},
            ], (60, 30, 40, 0, 10)),
            (3, [
                {"usageMetadata": {"promptTokenCount": 100, "candidatesTokenCount": 10, "thoughtsTokenCount": 5, "cachedContentTokenCount": 20}},
                {"usageMetadata": {"thoughtsTokenCount": 8, "cachedContentTokenCount": 40}},
                {"usageMetadata": {"candidatesTokenCount": 12}},
                {"usageMetadata": {"candidatesTokenCount": 12, "thoughtsTokenCount": 8}},
            ], (60, 20, 40, 0, 8)),
        ]
        for proto, events, expected in fixtures:
            encoded = [json.dumps(x).encode() for x in events]
            payload = b"".join(struct.pack("<Q", len(x)) + x for x in encoded)
            raw = self.run_api(3, proto, 0, payload)
            results = [(struct.unpack_from("<q", raw, i)[0], struct.unpack_from("<16Q", raw, i + 8)) for i in range(0, len(raw), 136)]
            self.assertEqual([status for status, _ in results], [1] * len(events))
            self.assertEqual(results[-1][1][1:6], expected)

    def test_gemini_tool_prompt_counts_are_transactional_per_account(self):
        cases = [
            (0, {"promptTokenCount": 100, "cachedContentTokenCount": 20, "toolUsePromptTokenCount": 7, "candidatesTokenCount": 3}),
            (1, {"promptTokenCount": 30, "toolUsePromptTokenCount": 2, "candidatesTokenCount": 1}),
            (0, {"toolUsePromptTokenCount": 10}),
            (1, {"promptTokenCount": 40}),
            (0, {"promptTokenCount": 2**64 - 1, "toolUsePromptTokenCount": 25}),
            (0, {"toolUsePromptTokenCount": 11}),
            (2, {"promptTokenCount": 50, "candidatesTokenCount": 2}),
            (1, {"toolUsePromptTokenCount": 4}),
        ]
        payload = b""
        for selector, metadata in cases:
            data = json.dumps({"usageMetadata": metadata}).encode()
            payload += struct.pack("<QQ", selector, len(data)) + data
        raw = self.run_api(5, 3, 0, payload)
        results = [(struct.unpack_from("<q", raw, i)[0], struct.unpack_from("<16Q", raw, i + 8)) for i in range(0, len(raw), 136)]
        self.assertEqual([status for status, _ in results], [1, 1, 1, 1, -22, 1, 1, 1])
        self.assertEqual([values[1] for _, values in results], [87, 32, 90, 42, 90, 91, 50, 44])
        self.assertEqual(results[4][1], results[2][1])

    def test_empty_system_arrays_do_not_add_separator_bytes(self):
        body = {"model": "x", "max_tokens": 20, "messages": [{"role": "system", "content": "A"}, {"role": "system", "content": []}, {"role": "system", "content": "B"}, {"role": "user", "content": "hello"}]}
        ant = self.translate(1, 2, body)
        self.assertEqual(ant["system"], [{"type": "text", "text": "A"}, {"type": "text", "text": "B"}])
        gem = self.translate(1, 3, body)
        self.assertEqual(gem["systemInstruction"]["parts"], [{"text": "A"}, {"text": "B"}])

    def test_same_protocol_preserves_bytes_and_capacity(self):
        body = b'{ "model" : "test", "new_future_field" : {"x":1} }'
        for mode in [1, 2]:
            result = self.run_api(mode, 1, 1, body)
            self.assertEqual(struct.unpack_from("<q", result)[0], len(body))
            self.assertEqual(result[8:], body)
            result = self.run_api(mode, 1, 1, body, len(body) - 1)
            self.assertEqual(struct.unpack_from("<q", result)[0], -28)

    def test_cross_stream_requires_adapter(self):
        body = {"model": "x", "messages": [{"role": "user", "content": "hi"}], "stream": True, "max_tokens": 20}
        self.assertTrue(self.translate(1, 2, body)["stream"])
        body["stream_options"] = {"include_usage": True}
        ant = self.translate(1, 2, body)
        self.assertNotIn("stream_options", ant)
        chat = self.translate(2, 1, ant)
        self.assertTrue(chat["stream_options"]["include_usage"])
        for target in [3, 4]:
            result = self.run_api(1, 1, target, body)
            self.assertEqual(struct.unpack_from("<q", result)[0], -95)

    def test_duplicate_semantic_keys_are_rejected_cross_protocol(self):
        value = b'{"model":"cheap","model":"expensive","max_tokens":10,"messages":[{"role":"user","content":"hi"}]}'
        raw = self.run_api(1, 1, 2, value)
        self.assertEqual(struct.unpack_from("<q", raw)[0], -95)


if __name__ == "__main__":
    unittest.main()
