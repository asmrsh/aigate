#!/usr/bin/env python3
"""Cross-protocol streaming, including fragmented tool JSON and final usage."""

import ctypes
import json
import socket
import threading
import unittest

import test_http
from test_http import AC, request, read_request


def event_data(frames):
    records = []
    for frame in frames.decode().split('\n\n'):
        if not frame:
            continue
        named = None
        data = []
        for line in frame.splitlines():
            if line.startswith('event: '):
                named = line[7:]
            elif line.startswith('data: '):
                data.append(line[6:])
        if not data:
            continue
        raw = '\n'.join(data)
        value = '[DONE]' if raw == '[DONE]' else json.loads(raw)
        if named is not None:
            assert value['type'] == named
        records.append(value)
    return records


def chat(delta=None, finish=None, **extra):
    return dict(id='chat_1', object='chat.completion.chunk', model='model_1',
                choices=[dict(index=0, delta=delta or {}, finish_reason=finish)], **extra)


def chat_sequence():
    return [chat({'role': 'assistant', 'content': ''}),
            chat({'content': '你好 "world"\n'}),
            chat({'tool_calls': [{'index': 0, 'id': 'call_1', 'type': 'function',
                                  'function': {'name': 'weather', 'arguments': '{"city":'}}]}),
            chat({'tool_calls': [{'index': 1, 'id': 'call_2', 'type': 'function',
                                  'function': {'name': 'clock', 'arguments': ''}}]}),
            chat({'tool_calls': [{'index': 0, 'function': {'arguments': '"台'}}]}),
            chat({'tool_calls': [{'index': 1, 'function': {'arguments': '{"zone":"UTC"}'}}]}),
            chat({'tool_calls': [{'index': 0, 'function': {'arguments': '北"}'}}]}),
            chat({}, 'tool_calls'),
            dict(id='chat_1', model='model_1', choices=[],
                 usage=dict(prompt_tokens=21, completion_tokens=9,
                            prompt_tokens_details=dict(cached_tokens=5))),
            '[DONE]']


class AssemblySSE(unittest.TestCase):
    receive = test_http.HttpAssembly.receive
    upstream = test_http.HttpAssembly.upstream
    proxy = test_http.HttpAssembly.proxy

    @classmethod
    def setUpClass(cls):
        test_http.HttpAssembly.setUpClass()
        cls.lib, cls.pool = test_http.HttpAssembly.lib, test_http.HttpAssembly.pool
        cls.lib.proto_sse_reset.argtypes = [ctypes.c_uint64, ctypes.c_uint64]
        cls.lib.proto_sse_reset.restype = ctypes.c_int64
        cls.lib.proto_sse.argtypes = [ctypes.c_void_p, ctypes.c_uint64, ctypes.c_uint64,
                                     ctypes.c_uint64, ctypes.c_void_p, ctypes.c_uint64]
        cls.lib.proto_sse.restype = ctypes.c_int64
        cls.lib.proto_sse_finished.argtypes = []
        cls.lib.proto_sse_finished.restype = ctypes.c_int64

    @classmethod
    def tearDownClass(cls):
        test_http.HttpAssembly.tearDownClass()

    def convert(self, value, source=1, target=2, capacity=1048576):
        raw = value.encode() if isinstance(value, str) else json.dumps(value, ensure_ascii=False).encode()
        out = ctypes.create_string_buffer(capacity + 32)
        ctypes.memset(out, 0xA5, capacity + 32)
        n = self.lib.proto_sse(raw, len(raw), source, target, out, capacity)
        self.assertEqual(out.raw[capacity:], b'\xa5' * 32)
        return n, out.raw[:n] if n >= 0 else b''

    def test_chat_to_anthropic_text_tools_and_late_usage(self):
        self.assertEqual(self.lib.proto_sse_reset(1, 2), 0)
        all_frames = b''
        for value in chat_sequence():
            n, frames = self.convert(value)
            self.assertGreaterEqual(n, 0, value)
            if value != '[DONE]':
                self.assertNotIn(b'event: message_stop', frames)
            all_frames += frames
        records = event_data(all_frames)
        self.assertEqual(records[0]['type'], 'message_start')
        self.assertEqual(records[0]['message']['id'], 'chat_1')
        self.assertEqual(records[0]['message']['model'], 'model_1')
        text = ''.join(x['delta']['text'] for x in records if x['type'] == 'content_block_delta' and x['delta']['type'] == 'text_delta')
        self.assertEqual(text, '你好 "world"\n')
        blocks = {}
        opened = set()
        for value in records:
            if value['type'] == 'content_block_start':
                self.assertEqual(value['index'], len(blocks))
                blocks[value['index']] = [value['content_block'], '']
                opened.add(value['index'])
            elif value['type'] == 'content_block_delta' and value['delta']['type'] == 'input_json_delta':
                blocks[value['index']][1] += value['delta']['partial_json']
            elif value['type'] == 'content_block_stop':
                opened.remove(value['index'])
        self.assertFalse(opened)
        tools = [(b['name'], json.loads(args)) for b, args in blocks.values() if b['type'] == 'tool_use']
        self.assertEqual(tools, [('weather', {'city': '台北'}), ('clock', {'zone': 'UTC'})])
        final = records[-2]
        self.assertEqual(final['delta']['stop_reason'], 'tool_use')
        self.assertEqual(final['usage'], dict(input_tokens=16, output_tokens=9,
                                             cache_read_input_tokens=5, cache_creation_input_tokens=0))
        self.assertEqual(records[-1]['type'], 'message_stop')
        self.assertEqual(self.lib.proto_sse_finished(), 1)

    def test_parallel_tools_roundtrip_and_usage(self):
        self.assertEqual(self.lib.proto_sse_reset(1, 2), 0)
        anthropic = []
        for value in chat_sequence():
            n, frames = self.convert(value)
            self.assertGreaterEqual(n, 0)
            anthropic += event_data(frames)
        self.assertEqual(self.lib.proto_sse_reset(2, 1), 0)
        restored = []
        for value in anthropic:
            n, frames = self.convert(value, 2, 1)
            self.assertGreaterEqual(n, 0, value)
            restored += event_data(frames)
        self.assertEqual(restored[-1], '[DONE]')
        text = ''
        tools = {}
        final_usage = None
        finish = None
        for value in restored[:-1]:
            if value.get('usage'):
                final_usage = value['usage']
            for choice in value['choices']:
                delta = choice['delta']
                text += delta.get('content', '') or ''
                for tool in delta.get('tool_calls', []):
                    entry = tools.setdefault(tool['index'], {'id': None, 'name': '', 'arguments': ''})
                    if 'id' in tool:
                        entry['id'] = tool['id']
                    function = tool.get('function', {})
                    entry['name'] += function.get('name', '')
                    entry['arguments'] += function.get('arguments', '')
                if choice.get('finish_reason'):
                    finish = choice['finish_reason']
        self.assertEqual(text, '你好 "world"\n')
        self.assertEqual(tools[0]['id'], 'call_1')
        self.assertEqual(json.loads(tools[0]['arguments']), {'city': '台北'})
        self.assertEqual(json.loads(tools[1]['arguments']), {'zone': 'UTC'})
        self.assertEqual(finish, 'tool_calls')
        self.assertEqual((final_usage['prompt_tokens'], final_usage['completion_tokens'],
                          final_usage['total_tokens']), (21, 9, 30))
        self.assertEqual(final_usage['prompt_tokens_details']['cached_tokens'], 5)
        self.assertEqual(self.lib.proto_sse_finished(), 1)

    def test_empty_tool_input_and_finish_reasons(self):
        for finish, expected in [('stop', 'end_turn'), ('length', 'max_tokens'), ('content_filter', 'refusal')]:
            self.assertEqual(self.lib.proto_sse_reset(1, 2), 0)
            self.assertGreaterEqual(self.convert(chat({'content': 'x'}))[0], 0)
            self.assertGreaterEqual(self.convert(chat({}, finish))[0], 0)
            n, frames = self.convert('[DONE]')
            self.assertGreater(n, 0)
            self.assertEqual(event_data(frames)[-2]['delta']['stop_reason'], expected)
        self.assertEqual(self.lib.proto_sse_reset(1, 2), 0)
        self.convert(chat({'tool_calls': [{'index': 0, 'id': 'c', 'type': 'function',
                                          'function': {'name': 'nop', 'arguments': ''}}]}))
        n, frames = self.convert('[DONE]')
        self.assertGreater(n, 0)
        deltas = [v['delta']['partial_json'] for v in event_data(frames) if v['type'] == 'content_block_delta']
        self.assertEqual(deltas, ['{}'])

    def test_invalid_unsupported_capacity_and_reset(self):
        self.assertEqual(self.lib.proto_sse_reset(1, 2), 0)
        self.assertEqual(self.convert('[DONE]')[0], -22)
        self.assertEqual(self.lib.proto_sse_reset(1, 2), 0)
        self.assertEqual(self.convert(chat({'reasoning_content': 'hidden reasoning'}))[0], -95)
        self.assertEqual(self.lib.proto_sse_reset(1, 2), 0)
        self.assertEqual(self.convert(chat({'content': 'hello'}), capacity=8)[0], -28)
        self.assertEqual(self.lib.proto_sse_reset(1, 2), 0)
        self.assertGreaterEqual(self.convert(chat({'tool_calls': [{'index': 0, 'id': 'c', 'type': 'function',
                                          'function': {'name': 'bad', 'arguments': '{"bad":'}}]}))[0], 0)
        self.assertEqual(self.convert('[DONE]')[0], -22)
        self.assertEqual(self.lib.proto_sse_reset(1, 2), 0)
        n, frames = self.convert({'error': {'type': 'overloaded', 'message': 'busy'}})
        self.assertGreater(n, 0)
        self.assertEqual(event_data(frames)[0]['type'], 'error')
        self.assertEqual(self.convert('[DONE]')[0], 0)
        self.assertEqual(self.lib.proto_sse_reset(1, 4), -95)

    def test_anthropic_state_unknown_usage_errors_and_capacity(self):
        start = dict(type='message_start', message=dict(type='message', id='msg_a', model='m', role='assistant', content=[]))
        text_start = dict(type='content_block_start', index=0, content_block=dict(type='text', text=''))
        text_delta = dict(type='content_block_delta', index=0, delta=dict(type='text_delta', text='hello'))
        self.assertEqual(self.lib.proto_sse_reset(2, 1), 0)
        self.assertEqual(self.convert(text_delta, 2, 1)[0], -22)
        self.assertEqual(self.lib.proto_sse_reset(2, 1), 0)
        self.assertGreaterEqual(self.convert(start, 2, 1)[0], 0)
        self.assertEqual(self.convert(dict(type='content_block_start', index=0,
                                         content_block=dict(type='thinking', thinking='', signature='')), 2, 1)[0], -95)
        self.assertEqual(self.lib.proto_sse_reset(2, 1), 0)
        self.assertEqual(self.convert(start, 2, 1, capacity=8)[0], -28)
        self.assertEqual(self.lib.proto_sse_reset(2, 1), 0)
        records = []
        for value in [start, text_start, text_delta, dict(type='content_block_stop', index=0),
                      dict(type='message_delta', delta=dict(stop_reason='end_turn', stop_sequence=None)),
                      dict(type='message_stop')]:
            n, frames = self.convert(value, 2, 1)
            self.assertGreaterEqual(n, 0, value)
            records += event_data(frames)
        self.assertEqual(records[-1], '[DONE]')
        self.assertFalse(any(isinstance(v, dict) and 'usage' in v for v in records))
        self.assertEqual(self.lib.proto_sse_reset(2, 1), 0)
        n, frames = self.convert(dict(type='error', error=dict(type='overloaded_error', message='busy')), 2, 1)
        self.assertGreater(n, 0)
        records = event_data(frames)
        self.assertEqual(records[0]['error']['message'], 'busy')
        self.assertEqual(records[-1], '[DONE]')
        self.assertEqual(self.lib.proto_sse_finished(), 1)

    def test_anthropic_complete_tool_inputs_and_cache_write_usage(self):
        start = dict(type='message_start', message=dict(type='message', id='msg_a', model='m', role='assistant', content=[],
                     usage=dict(input_tokens=20, output_tokens=1, cache_read_input_tokens=30,
                                cache_creation_input_tokens=10)))
        tool_start = dict(type='content_block_start', index=0,
                          content_block=dict(type='tool_use', id='call_a', name='lookup', input={'city': '台北'}))
        self.assertEqual(self.lib.proto_sse_reset(2, 1), 0)
        self.assertGreaterEqual(self.convert(start, 2, 1)[0], 0)
        n, frames = self.convert(tool_start, 2, 1)
        self.assertGreater(n, 0)
        tool = event_data(frames)[0]['choices'][0]['delta']['tool_calls'][0]
        self.assertEqual(json.loads(tool['function']['arguments']), {'city': '台北'})
        self.assertLess(self.convert(dict(type='content_block_delta', index=0,
                                         delta=dict(type='input_json_delta', partial_json='{}')), 2, 1)[0], 0)
        self.assertEqual(self.lib.proto_sse_reset(2, 1), 0)
        records = []
        tool_start['content_block']['input'] = {}
        for value in [start, tool_start, dict(type='content_block_stop', index=0),
                      dict(type='message_delta', delta=dict(stop_reason='tool_use'), usage=dict(output_tokens=4)),
                      dict(type='message_stop')]:
            n, frames = self.convert(value, 2, 1)
            self.assertGreaterEqual(n, 0, value)
            records += event_data(frames)
        args = ''.join(tool['function'].get('arguments', '') for value in records if isinstance(value, dict)
                       for choice in value.get('choices', []) for tool in choice['delta'].get('tool_calls', []))
        self.assertEqual(json.loads(args), {})
        usage = next(v['usage'] for v in records if isinstance(v, dict) and 'usage' in v)
        self.assertEqual((usage['prompt_tokens'], usage['completion_tokens'], usage['total_tokens']), (60, 4, 64))
        self.assertEqual(usage['prompt_tokens_details']['cached_tokens'], 30)

    def test_anthropic_block_and_tool_limits_fail_explicitly(self):
        start = dict(type='message_start', message=dict(type='message', id='msg_a', model='m', role='assistant', content=[]))
        self.assertEqual(self.lib.proto_sse_reset(2, 1), 0)
        self.convert(start, 2, 1)
        for i in range(128):
            self.assertGreaterEqual(self.convert(dict(type='content_block_start', index=i,
                                                     content_block=dict(type='text', text='')), 2, 1)[0], 0)
            self.assertGreaterEqual(self.convert(dict(type='content_block_stop', index=i), 2, 1)[0], 0)
        self.assertLess(self.convert(dict(type='content_block_start', index=128,
                                         content_block=dict(type='text', text='')), 2, 1)[0], 0)
        self.assertEqual(self.lib.proto_sse_reset(2, 1), 0)
        self.convert(start, 2, 1)
        for i in range(64):
            self.assertGreaterEqual(self.convert(dict(type='content_block_start', index=i,
                               content_block=dict(type='tool_use', id=f'call_{i}', name='nop', input={})), 2, 1)[0], 0)
            self.assertGreaterEqual(self.convert(dict(type='content_block_stop', index=i), 2, 1)[0], 0)
        self.assertLess(self.convert(dict(type='content_block_start', index=64,
                                        content_block=dict(type='tool_use', id='extra', name='nop', input={})), 2, 1)[0], 0)

    def test_http_chunked_chat_to_anthropic(self):
        data = b''.join(b'data: ' + (x.encode() if isinstance(x, str) else json.dumps(x, ensure_ascii=False).encode()) + b'\r\n\r\n' for x in chat_sequence())
        chunks = [data[i:i + 17] for i in range(0, len(data), 17)]
        wire = b''.join(f'{len(part):x}\r\n'.encode() + part + b'\r\n' for part in chunks) + b'0\r\n\r\n'
        response = b'HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n' + wire
        code, delivered, rq, account, _ = self.proxy(response, proto=1, source=2, convert=True, fragment=1)
        self.assertEqual(code, 0)
        head, body = delivered.split(b'\r\n\r\n', 1)
        self.assertIn(b'Content-Type: text/event-stream', head)
        self.assertNotIn(b'Transfer-Encoding:', head)
        self.assertNotIn(b'Content-Length:', head)
        self.assertEqual(event_data(body)[-1]['type'], 'message_stop')
        self.assertEqual((account[1], account[2], account[3], account[12]), (16, 9, 5, 1))

    def test_http_anthropic_to_chat_and_incomplete_error(self):
        self.assertEqual(self.lib.proto_sse_reset(1, 2), 0)
        data = b''.join(self.convert(value)[1] for value in chat_sequence())
        response = b'HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: ' + str(len(data)).encode() + b'\r\n\r\n' + data
        code, delivered, _, account, _ = self.proxy(response, proto=2, source=1, convert=True, fragment=2)
        self.assertEqual(code, 0)
        records = event_data(delivered.split(b'\r\n\r\n', 1)[1])
        self.assertEqual(records[-1], '[DONE]')
        self.assertEqual((account[1], account[2], account[3], account[12]), (16, 9, 5, 1))
        partial = b'data: ' + json.dumps(chat({'content': 'partial'})).encode() + b'\n\n'
        response = b'HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: ' + str(len(partial)).encode() + b'\r\n\r\n' + partial
        code, delivered, rq, _, _ = self.proxy(response, proto=1, source=2, convert=True)
        self.assertLess(code, 0)
        self.assertEqual(rq[16], 1)
        records = event_data(delivered.split(b'\r\n\r\n', 1)[1])
        self.assertEqual(records[-1]['type'], 'error')
        self.assertFalse(any(v['type'] == 'message_stop' for v in records))

    def test_converted_first_token_precedes_upstream_completion(self):
        listener = socket.socket()
        listener.bind(('127.0.0.1', 0))
        listener.listen(1)
        up, secret = self.upstream(listener.getsockname()[1])
        release = threading.Event()
        first = b'data: ' + json.dumps(chat({'content': 'early'})).encode() + b'\r\r'
        last = b'data: ' + json.dumps(chat({}, 'stop')).encode() + b'\r\rdata: [DONE]\r\r'

        def provider():
            with listener:
                conn, _ = listener.accept()
                with conn:
                    conn.settimeout(5)
                    read_request(conn)
                    conn.sendall(b'HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n')
                    conn.sendall(f'{len(first):x}\r\n'.encode() + first + b'\r\n')
                    self.assertTrue(release.wait(3))
                    conn.sendall(f'{len(last):x}\r\n'.encode() + last + b'\r\n0\r\n\r\n')

        provider_future = self.pool.submit(provider)
        code, rq, client, gateway = self.receive(request(b'{"stream":true}'), close_write=False)
        self.assertEqual(code, 0)
        rq[9], rq[10], rq[14] = 2, 1, 1
        account = AC()
        future = self.pool.submit(self.lib.http_proxy, gateway.fileno(), rq, up, rq[2], rq[3], account)
        try:
            delivered = b''
            while b'"text":"early"' not in delivered:
                delivered += client.recv(4096)
            self.assertFalse(future.done())
            release.set()
            while b'event: message_stop' not in delivered:
                delivered += client.recv(4096)
            self.assertEqual(future.result(timeout=5), 0)
            provider_future.result(timeout=5)
        finally:
            release.set()
            client.close()
            gateway.close()


if __name__ == '__main__':
    unittest.main(verbosity=2)
