#!/usr/bin/env python3
"""Exercise the assembly HTTP boundary with real sockets and mock providers."""

from concurrent.futures import ThreadPoolExecutor
import ctypes
import json
from pathlib import Path
import socket
import struct
import subprocess
import tempfile
import threading
import time
import unittest


ROOT = Path(__file__).resolve().parents[1]
RQ = ctypes.c_uint64 * 20
AC = ctypes.c_uint64 * 16


def request(body=b'', headers=(), method='POST', path='/v1/chat/completions'):
    lines = [f'{method} {path} HTTP/1.1', 'Host: gateway.test',
             'Authorization: Bearer gateway-secret', 'Content-Type: application/json']
    lines += list(headers)
    if not any(h.lower().startswith(('content-length:', 'transfer-encoding:')) for h in headers):
        lines.append(f'Content-Length: {len(body)}')
    return ('\r\n'.join(lines) + '\r\n\r\n').encode() + body


def read_request(sock):
    data = bytearray()
    while b'\r\n\r\n' not in data:
        block = sock.recv(65536)
        if not block:
            raise EOFError('upstream request header truncated')
        data += block
    head, body = bytes(data).split(b'\r\n\r\n', 1)
    fields = {}
    for line in head.split(b'\r\n')[1:]:
        key, value = line.split(b':', 1)
        fields.setdefault(key.lower(), []).append(value.strip())
    size = int(fields.get(b'content-length', [b'0'])[0])
    while len(body) < size:
        block = sock.recv(min(65536, size - len(body)))
        if not block:
            raise EOFError('upstream request body truncated')
        body += block
    return head, fields, body


def sse_response(events, *, framing='chunked', status=200):
    payload = b''.join(b'data: ' + (event if isinstance(event, bytes) else
                                  json.dumps(event, separators=(',', ':')).encode())
                       + b'\n\n' for event in events)
    head = f'HTTP/1.1 {status} Response\r\nContent-Type: text/event-stream\r\n'.encode()
    if framing == 'chunked':
        return head + b'Transfer-Encoding: chunked\r\n\r\n' + \
            f'{len(payload):x}\r\n'.encode() + payload + b'\r\n0\r\n\r\n'
    if framing == 'length':
        return head + f'Content-Length: {len(payload)}\r\n\r\n'.encode() + payload
    return head + b'\r\n' + payload


def anthropic_stream():
    return [
        {'type': 'message_start', 'message': {'id': 'msg_test', 'type': 'message',
         'role': 'assistant', 'model': 'm', 'content': [],
         'usage': {'input_tokens': 20, 'output_tokens': 1, 'cache_read_input_tokens': 100}}},
        {'type': 'content_block_start', 'index': 0,
         'content_block': {'type': 'text', 'text': ''}},
        {'type': 'content_block_delta', 'index': 0,
         'delta': {'type': 'text_delta', 'text': 'streamed answer'}},
        {'type': 'content_block_stop', 'index': 0},
        {'type': 'message_delta', 'delta': {'stop_reason': 'end_turn', 'stop_sequence': None},
         'usage': {'output_tokens': 17}},
        {'type': 'message_stop'},
    ]


class HttpAssembly(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(prefix='aigate-http-')
        directory = Path(cls.tmp.name)
        stub = directory / 'settings.s'
        stub.write_text('.section .data\n.globl cfg_timeout\ncfg_timeout: .quad 1,0\n'
                        '.section .note.GNU-stack,"",@progbits\n')
        objects = []
        for source in [ROOT / 'src' / (n + '.s') for n in ('http', 'util', 'json', 'protocol', 'protocol_sse', 'sse_anthropic')] + [stub]:
            obj = directory / (source.stem + '.o')
            subprocess.run(['as', '--fatal-warnings', '-I', str(ROOT / 'include'),
                            '-I', str(ROOT / '.asmr/include'),
                            '-o', str(obj), str(source)], check=True)
            objects.append(str(obj))
        library = directory / 'http.so'
        archive = ROOT / '.asmr/lib/libasmr-reuse.a'
        subprocess.run(['ld', '-shared', '-Bsymbolic', '-o', str(library), *objects, archive], check=True)
        cls.lib = ctypes.CDLL(str(library))
        p = ctypes.c_void_p
        q = ctypes.c_uint64
        cls.lib.http_receive.argtypes = [q, p]
        cls.lib.http_receive.restype = ctypes.c_int64
        cls.lib.http_reply.argtypes = [q, q, p, q]
        cls.lib.http_reply.restype = ctypes.c_int64
        cls.lib.http_proxy.argtypes = [q, p, p, p, q, p]
        cls.lib.http_proxy.restype = ctypes.c_int64
        cls.pool = ThreadPoolExecutor(max_workers=4)

    @classmethod
    def tearDownClass(cls):
        cls.pool.shutdown(wait=True)
        cls.tmp.cleanup()

    def receive(self, raw, fragment=None, close_write=True):
        client, gateway = socket.socketpair()
        client.settimeout(5)
        rq = RQ()
        future = self.pool.submit(self.lib.http_receive, gateway.fileno(), rq)
        try:
            for start in range(0, len(raw), fragment or max(len(raw), 1)):
                try:
                    client.sendall(raw[start:start + (fragment or len(raw))])
                except BrokenPipeError:
                    break
            if close_write:
                client.shutdown(socket.SHUT_WR)
            code = future.result(timeout=5)
            return code, rq, client, gateway
        except BaseException:
            client.close()
            gateway.close()
            raise

    def parse_only(self, raw, fragment=None):
        code, rq, client, gateway = self.receive(raw, fragment)
        try:
            result = dict(code=code)
            if code == 0:
                result.update(method=ctypes.string_at(rq[0]), path=ctypes.string_at(rq[1]),
                              body=ctypes.string_at(rq[2], rq[3]),
                              auth=ctypes.string_at(rq[4], rq[5]) if rq[4] else b'',
                              content_type=ctypes.string_at(rq[6]) if rq[6] else b'')
            return result
        finally:
            client.close()
            gateway.close()

    def test_request_framing_and_fragments(self):
        body = json.dumps({'model': 'm', 'content': 'hello' * 40000}).encode()
        result = self.parse_only(request(body), 937)
        self.assertEqual(result, dict(code=0, method=b'POST', path=b'/v1/chat/completions',
                                     body=body, auth=b'gateway-secret', content_type=b'application/json'))
        raw = request(b'4;test=yes\r\nWiki\r\n5\r\npedia\r\n0\r\nDigest: fine\r\n\r\n',
                      ('Transfer-Encoding: chunked',))
        self.assertEqual(self.parse_only(raw, 1)['body'], b'Wikipedia')
        for key in ('x-api-key', 'x-goog-api-key'):
            raw = f'GET / HTTP/1.1\r\nHost: test\r\n{key}: secret\r\n\r\n'.encode()
            self.assertEqual(self.parse_only(raw)['auth'], b'secret')

    def test_request_rejections(self):
        cases = [
            (request(b'', ('Content-Length: 0', 'Content-Length: 0')), -400),
            (request(b'', ('Content-Length: 0', 'Transfer-Encoding: chunked')), -400),
            (request(b'', ('Transfer-Encoding: gzip, chunked',)), -400),
            (request(b'', ('x-api-key: other-secret',)), -400),
            (request(b'', ('Authorization: Bearer duplicate',)), -400),
            (request(b'', ('Content-Length: 16777217',)), -413),
            (request(b'', ('Content-Length: -1',)), -400),
            (request(b'', ('Content-Length: 18446744073709551616',)), -400),
            (request(b'', ('Expect: extension',)), -417),
            (request(b'', ('Upgrade: websocket',), method='GET'), -400),
            (request(b'body', ('Upgrade: websocket', 'Connection: Upgrade'), method='GET'), -400),
            (b'GET / HTTP/1.1\r\n\r\n', -400),
            (b'GET http://evil.test/ HTTP/1.1\r\nHost: a\r\n\r\n', -400),
            (b'GET / HTTP/1.1\r\nHost: a\r\n folded: x\r\n\r\n', -400),
            (b'GET / HTTP/1.1\r\nHost : a\r\n\r\n', -400),
            (b'GET / HTTP/1.1\r\nHost: a\r\nX: a\x00b\r\n\r\n', -400),
            (b'GET / HTTP/1.1\r\nHost: a\r\nAuthorization: Basic xxx\r\n\r\n', -401),
            (request(b'4\r\nab\r\n0\r\n\r\n', ('Transfer-Encoding: chunked',)), -400),
            (request(b'0\r\nAuthorization: attacker\r\n\r\n', ('Transfer-Encoding: chunked',)), -400),
            (request(b'0\r\nContent-Length: 10\r\n\r\n', ('Transfer-Encoding: chunked',)), -400),
            (b'GET / HTTP/1.1\r\nHost: a\r\nX: ' + b'x' * 65536 + b'\r\n\r\n', -431),
            (request(b'', tuple(f'X-{i}: a' for i in range(257))), -431),
        ]
        for raw, expected in cases:
            with self.subTest(raw=raw[:160]):
                self.assertEqual(self.parse_only(raw)['code'], expected)

    def test_expect_continue_and_reply(self):
        client, gateway = socket.socketpair()
        rq = RQ()
        future = self.pool.submit(self.lib.http_receive, gateway.fileno(), rq)
        try:
            client.sendall(request(b'', ('Content-Length: 2', 'Expect: 100-continue')))
            self.assertEqual(client.recv(128), b'HTTP/1.1 100 Continue\r\n\r\n')
            client.sendall(b'{}')
            self.assertEqual(future.result(timeout=5), 0)
            body = b'{"ok":true}'
            self.assertEqual(self.lib.http_reply(gateway.fileno(), 201, body, len(body)), 0)
            response = client.recv(1024)
            self.assertTrue(response.startswith(b'HTTP/1.1 201 '))
            self.assertIn(b'Content-Length: 11\r\n', response)
            self.assertTrue(response.endswith(body))
        finally:
            client.close()
            gateway.close()

    def upstream(self, port, proto=1):
        up = ctypes.create_string_buffer(512)
        struct.pack_into('=Q', up, 32, proto)
        up[40:56] = struct.pack('=H', socket.AF_INET) + struct.pack('!H', port) + socket.inet_aton('127.0.0.1') + b'\0' * 8
        up[56:56 + len(b'provider.test')] = b'provider.test'
        up[256:261] = b'/base'
        secret = ctypes.create_string_buffer(b'provider-secret')
        struct.pack_into('=Q', up, 248, ctypes.addressof(secret))
        return up, secret

    def proxy(self, response, *, raw_request=None, proto=1, source=1, target=None,
              convert=False, fragment=0):
        listener = socket.socket()
        listener.bind(('127.0.0.1', 0))
        listener.listen(1)
        up, secret = self.upstream(listener.getsockname()[1], proto)
        captured = {}

        def provider():
            with listener:
                conn, _ = listener.accept()
                with conn:
                    conn.settimeout(5)
                    captured['request'] = read_request(conn)
                    for pos in range(0, len(response), fragment or max(len(response), 1)):
                        conn.sendall(response[pos:pos + (fragment or len(response))])

        provider_future = self.pool.submit(provider)
        code, rq, client, gateway = self.receive(raw_request or request(b'{"model":"m"}'), close_write=False)
        self.assertEqual(code, 0)
        rq[9], rq[10], rq[14] = source, proto if target is None else target, int(convert)
        account = AC()

        def run_proxy():
            try:
                return self.lib.http_proxy(gateway.fileno(), rq, up, rq[2], rq[3], account)
            finally:
                gateway.close()

        future = self.pool.submit(run_proxy)
        result = bytearray()
        try:
            while True:
                block = client.recv(65536)
                if not block:
                    break
                result += block
            status = future.result(timeout=5)
            provider_future.result(timeout=5)
            return status, bytes(result), rq, account, captured['request']
        finally:
            client.close()

    def test_forwarding_and_credential_ownership(self):
        body = b'{"usage":{"prompt_tokens":9,"completion_tokens":4},"choices":[]}'
        response = b'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ' + str(len(body)).encode() + b'\r\nX-Upstream: retained\r\n\r\n' + body
        raw = request(b'2\r\n{}\r\n0\r\n\r\n', ('Transfer-Encoding: chunked',
                      'Connection: close, x-remove', 'x-remove: do-not-forward',
                      'Proxy-Authorization: secret-proxy', 'X-User: retained'))
        code, delivered, rq, ac, sent = self.proxy(response, raw_request=raw, fragment=3)
        self.assertEqual(code, 0)
        self.assertEqual(delivered, response)
        head, headers, request_body = sent
        self.assertTrue(head.startswith(b'POST /base/v1/chat/completions HTTP/1.1'))
        self.assertEqual(headers[b'authorization'], [b'Bearer provider-secret'])
        self.assertEqual(headers[b'host'], [b'provider.test'])
        self.assertEqual(headers[b'content-length'], [b'2'])
        self.assertEqual(headers[b'x-user'], [b'retained'])
        for key in [b'x-remove', b'proxy-authorization', b'transfer-encoding']:
            self.assertNotIn(key, headers)
        self.assertNotIn(b'gateway-secret', head)
        self.assertEqual(request_body, b'{}')
        self.assertEqual((rq[15], rq[16], rq[18]), (200, 1, 1))
        self.assertEqual((ac[1], ac[2], ac[12], ac[13]), (9, 4, 1, 200))
        for proto, key in [(2, b'x-api-key'), (3, b'x-goog-api-key')]:
            _, _, _, _, sent = self.proxy(b'HTTP/1.1 204 No Content\r\n\r\n', proto=proto)
            self.assertEqual(sent[1][key], [b'provider-secret'])
            self.assertNotIn(b'authorization', sent[1])

    def test_binary_eof_errors_and_smuggling_rejection(self):
        body = bytes(range(256)) * 1000
        response = b'HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\n\r\n' + body
        code, delivered, _, ac, _ = self.proxy(response, fragment=1307)
        self.assertEqual((code, delivered, ac[12]), (0, response, 0))
        response = b'HTTP/1.1 429 Too Many Requests\r\nContent-Length: 7\r\nRetry-After: 3\r\n\r\nlimited'
        code, delivered, rq, ac, _ = self.proxy(response)
        self.assertEqual((code, delivered, rq[15], ac[13]), (0, response, 429, 429))
        response = b'HTTP/1.1 200 OK\r\nContent-Length: 9\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n'
        code, delivered, rq, _, _ = self.proxy(response)
        self.assertEqual((code, delivered, rq[16]), (-502, b'', 0))
        response = b'HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\npartial'
        code, delivered, rq, ac, _ = self.proxy(response)
        self.assertLess(code, 0)
        self.assertEqual(delivered, response)
        self.assertEqual((rq[16], ac[12]), (1, 0))

    def test_chunked_sse_usage_and_trailers(self):
        events = [b'event: chunk\ndata: {"choices":[]}\n\n',
                  b'data: {"usage":\n', b'data: {"prompt_tokens":13,"completion_tokens":7}}\r\n\r\n',
                  b'data: [DONE]\n\n']
        wire = b''.join(f'{len(part):x};ok=yes\r\n'.encode() + part + b'\r\n' for part in events)
        wire += b'0\r\nDigest: done\r\n\r\n'
        response = b'HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n' + wire
        code, delivered, _, ac, _ = self.proxy(response, fragment=1)
        self.assertEqual((code, delivered), (0, response))
        self.assertEqual((ac[1], ac[2], ac[12]), (13, 7, 1))
        partial = response[:-len(b'0\r\nDigest: done\r\n\r\n')]
        code, delivered, rq, ac, _ = self.proxy(partial)
        self.assertLess(code, 0)
        self.assertEqual(delivered, partial)
        self.assertEqual((rq[16], ac[1], ac[2], ac[12]), (1, 13, 7, 0))

    def test_converted_response_and_native_responses_usage(self):
        body = json.dumps({'id': 'msg_1', 'type': 'message', 'role': 'assistant', 'model': 'm',
                           'content': [{'type': 'text', 'text': '你好'}],
                           'stop_reason': 'end_turn', 'stop_sequence': None,
                           'usage': {'input_tokens': 5, 'output_tokens': 7}}).encode()
        wire = f'{len(body):x}\r\n'.encode() + body + b'\r\n0\r\n\r\n'
        response = b'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n' + wire
        code, delivered, rq, ac, _ = self.proxy(response, proto=2, source=1, convert=True, fragment=3)
        self.assertEqual(code, 0)
        head, converted = delivered.split(b'\r\n\r\n', 1)
        self.assertNotIn(b'Transfer-Encoding', head)
        self.assertIn(f'Content-Length: {len(converted)}'.encode(), head)
        value = json.loads(converted)
        self.assertEqual(value['choices'][0]['message']['content'], '你好')
        self.assertEqual((ac[1], ac[2], ac[12], rq[16]), (5, 7, 1, 1))
        response = b'HTTP/1.1 204 No Content\r\n\r\n'
        code, delivered, _, _, _ = self.proxy(response, proto=2, source=1, convert=True)
        self.assertEqual((code, delivered), (0, response))

    def test_chat_stream_requires_done_and_last_complete_usage(self):
        usage = {'usage': {'prompt_tokens': 13, 'completion_tokens': 7}}
        delta = {'choices': [{'index': 0, 'delta': {'content': 'later'}}]}
        cases = [
            ('complete', [delta, usage, b'[DONE]'], 1),
            ('no done', [delta, usage], 0),
            ('no final usage', [delta, b'[DONE]'], 0),
            ('early usage', [usage, delta, b'[DONE]'], 0),
            ('partial counters', [{'usage': {'prompt_tokens': 13}}, b'[DONE]'], 0),
            ('invalid counters', [usage, {'usage': {'completion_tokens': '7'}}, b'[DONE]'], 0),
            ('error', [usage, {'error': {'message': 'failed'}}, b'[DONE]'], 0),
            ('malformed event', [b'{broken', usage, b'[DONE]'], 0),
            ('data after done', [usage, b'[DONE]', delta], 0),
        ]
        for name, events, known in cases:
            with self.subTest(case=name):
                response = sse_response(events)
                code, delivered, rq, ac, _ = self.proxy(response, fragment=11)
                self.assertEqual((code, delivered, rq[16]), (0, response, 1))
                self.assertEqual(ac[12], known)
                if known:
                    self.assertEqual((ac[1], ac[2]), (13, 7))
        for framing in ('length', 'eof'):
            response = sse_response([usage, b'[DONE]'], framing=framing)
            code, delivered, _, ac, _ = self.proxy(response)
            self.assertEqual((code, delivered, ac[12]), (0, response, 1))

    def test_anthropic_stream_requires_final_delta_and_stop(self):
        complete = anthropic_stream()
        no_output = complete[:4] + [
            {'type': 'message_delta', 'delta': {'stop_reason': 'end_turn'},
             'usage': {'input_tokens': 20}}, complete[-1]]
        no_reason = complete[:4] + [
            {'type': 'message_delta', 'delta': {'stop_reason': None},
             'usage': {'output_tokens': 17}}, complete[-1]]
        cases = [
            ('complete', complete, 1, 17),
            ('clean chunked truncation', complete[:3], 0, 1),
            ('stop without final usage', complete[:4] + complete[-1:], 0, 1),
            ('delta without stop', complete[:-1], 0, 17),
            ('no final output', no_output, 0, 1),
            ('no final reason', no_reason, 0, 17),
            ('error after early usage', complete[:3] + [
                {'type': 'error', 'error': {'type': 'overloaded_error'}}], 0, 1),
            ('missing start', complete[1:], 0, 0),
        ]
        for name, events, known, output in cases:
            with self.subTest(case=name):
                response = sse_response(events)
                code, delivered, rq, ac, _ = self.proxy(response, proto=2, source=2,
                                                       fragment=17)
                self.assertEqual((code, delivered, rq[16]), (0, response, 1))
                self.assertEqual((ac[2], ac[12]), (output, known))
                if name != 'missing start':
                    self.assertEqual((ac[1], ac[3]), (20, 100))

    def test_responses_stream_requires_completed_snapshot(self):
        usage = {'input_tokens': 12, 'output_tokens': 7}
        completed = {'type': 'response.completed', 'response': {
            'status': 'completed', 'usage': usage}}
        cases = [
            ('complete', [completed], 1),
            ('in progress', [{'type': 'response.in_progress', 'response': {
                'status': 'in_progress', 'usage': usage}}], 0),
            ('failed', [{'type': 'response.failed', 'response': {
                'status': 'failed', 'usage': usage}}], 0),
            ('incomplete', [{'type': 'response.incomplete', 'response': {
                'status': 'incomplete', 'usage': usage}}], 0),
            ('missing counter', [{'type': 'response.completed', 'response': {
                'status': 'completed', 'usage': {'input_tokens': 12}}}], 0),
            ('contradictory status', [{'type': 'response.completed', 'response': {
                'status': 'failed', 'usage': usage}}], 0),
            ('shadowing root usage', [dict(completed, usage=usage)], 0),
            ('error in completed', [{'type': 'response.completed', 'response': {
                'status': 'completed', 'usage': usage, 'error': {'code': 'failed'}}}], 0),
            ('data after completed', [completed, {'type': 'response.output_text.delta',
                                                 'delta': 'unexpected'}], 0),
        ]
        for name, events, known in cases:
            with self.subTest(case=name):
                response = sse_response(events)
                # Responses is native on an OpenAI credential/channel. Its
                # accounting discriminator is RQ_TARGET, not UP_PROTO.
                code, delivered, _, ac, _ = self.proxy(response, proto=1, source=4,
                                                     target=4, fragment=7)
                self.assertEqual((code, delivered, ac[12]), (0, response, known))
                if known:
                    self.assertEqual((ac[1], ac[2]), (12, 7))

    def test_gemini_stream_requires_all_finishes_and_final_usage(self):
        usage = {'promptTokenCount': 100, 'candidatesTokenCount': 20,
                 'cachedContentTokenCount': 30, 'thoughtsTokenCount': 10}
        first = {'candidates': [{'index': 0, 'content': {'parts': [{'text': 'early'}]}}]}
        finish = {'candidates': [{'index': 0, 'finishReason': 'STOP'}]}
        final = dict(finish, usageMetadata=usage)
        cases = [
            ('same event', [first, final], 1),
            ('usage only after finish', [first, finish, {'usageMetadata': usage}], 1),
            ('usage before finish', [dict(first, usageMetadata=usage), finish], 0),
            ('missing finish', [dict(first, usageMetadata=usage)], 0),
            ('empty reason', [{'candidates': [{'finishReason': ''}], 'usageMetadata': usage}], 0),
            ('unspecified reason', [{'candidates': [{'finishReason': 'FINISH_REASON_UNSPECIFIED'}],
                                    'usageMetadata': usage}], 0),
            ('partial final usage', [finish, {'usageMetadata': {'promptTokenCount': 100}}], 0),
            ('error after usage', [final, {'error': {'message': 'late failure'}}], 0),
            ('data after candidate finish', [final, first], 0),
            ('multiple completed candidates', [
                {'candidates': [{'index': 0}, {'index': 1}]},
                dict(finish, usageMetadata=usage),
                {'candidates': [{'index': 1, 'finishReason': 'MAX_TOKENS'}],
                 'usageMetadata': usage}], 1),
            ('one candidate unfinished', [{'candidates': [{'index': 0}, {'index': 1}]}, final], 0),
            ('duplicate candidate index', [{'candidates': [{'index': 0, 'finishReason': 'STOP'},
                                                          {'index': 0, 'finishReason': 'STOP'}],
                                           'usageMetadata': usage}], 0),
        ]
        for name, events, known in cases:
            with self.subTest(case=name):
                response = sse_response(events)
                code, delivered, _, ac, _ = self.proxy(response, proto=3, source=3,
                                                     fragment=19)
                self.assertEqual((code, delivered, ac[12]), (0, response, known))
                if known:
                    self.assertEqual((ac[1], ac[2], ac[3], ac[5]), (70, 30, 30, 10))

    def test_stream_errors_and_incomplete_records_never_promote_partial_usage(self):
        usage = {'usage': {'prompt_tokens': 13, 'completion_tokens': 7}}
        completed = sse_response([usage, b'[DONE]'])
        variants = [
            # A terminal JSON event does not repair bad HTTP transfer framing.
            completed[:-5],
            completed[:-2] + b'Content-Length: 1\r\n\r\n',
        ]
        for response in variants:
            code, _, rq, ac, _ = self.proxy(response)
            self.assertLess(code, 0)
            self.assertEqual((rq[16], ac[1], ac[2], ac[12]), (1, 13, 7, 0))
        response = sse_response([usage, b'[DONE]'], framing='eof')
        for tail in (b'data: {"usage":', b'data: {}\n'):
            code, delivered, _, ac, _ = self.proxy(response + tail)
            self.assertEqual((code, delivered, ac[12]), (0, response + tail, 0))
        error_frame = b'event: error\ndata: {}\n\n'
        response = sse_response([usage], framing='eof') + error_frame + b'data: [DONE]\n\n'
        code, delivered, _, ac, _ = self.proxy(response)
        self.assertEqual((code, delivered, ac[12]), (0, response, 0))
        oversized = b'{"padding":"' + b'x' * 1048576 + b'"}'
        response = sse_response([usage, oversized, usage, b'[DONE]'])
        code, delivered, _, ac, _ = self.proxy(response)
        self.assertEqual((code, delivered, ac[12]), (0, response, 0))
        response = sse_response([usage, b'[DONE]'], status=503)
        code, delivered, _, ac, _ = self.proxy(response)
        self.assertEqual((code, delivered, ac[12]), (0, response, 0))

    def test_conversion_failure_clears_provisional_usage(self):
        events = anthropic_stream()
        for stream in (events[:3], events[:-1], events + [{'type': 'unexpected'}]):
            code, delivered, rq, ac, _ = self.proxy(sse_response(stream), proto=2,
                                                   source=1, convert=True)
            self.assertLess(code, 0)
            self.assertEqual((rq[16], ac[1], ac[3], ac[12]), (1, 20, 100, 0))
            self.assertTrue(delivered.startswith(b'HTTP/1.1 200'))
        code, _, _, ac, _ = self.proxy(sse_response(events), proto=2, source=1, convert=True)
        self.assertEqual((code, ac[1], ac[2], ac[3], ac[12]), (0, 20, 17, 100, 1))
        body = json.dumps({'id': 'msg_bad', 'type': 'message', 'role': 'assistant',
                           'model': 'm', 'content': [{'type': 'unsupported-test-block'}],
                           'stop_reason': 'end_turn', 'usage': {'input_tokens': 5,
                                                               'output_tokens': 7}}).encode()
        response = b'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ' \
            + str(len(body)).encode() + b'\r\n\r\n' + body
        code, _, _, ac, _ = self.proxy(response, proto=2, source=1, convert=True)
        self.assertLess(code, 0)
        self.assertEqual((ac[1], ac[2], ac[12]), (5, 7, 0))

    def test_client_disconnect_after_observed_usage_keeps_pending(self):
        listener = socket.socket()
        listener.bind(('127.0.0.1', 0))
        listener.listen(1)
        up, secret = self.upstream(listener.getsockname()[1])
        release = threading.Event()
        payload = b'data: {"usage":{"prompt_tokens":13,"completion_tokens":7}}\n\ndata: [DONE]\n\n'

        def provider():
            with listener:
                conn, _ = listener.accept()
                with conn:
                    conn.settimeout(3)
                    read_request(conn)
                    conn.sendall(b'HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n')
                    conn.sendall(f'{len(payload):x}\r\n'.encode() + payload + b'\r\n')
                    self.assertTrue(release.wait(3))
                    try:
                        conn.sendall(b'd\r\n: keepalive\n\n\r\n0\r\n\r\n')
                    except (BrokenPipeError, ConnectionResetError):
                        pass

        provider_future = self.pool.submit(provider)
        code, rq, client, gateway = self.receive(request(b'{"stream":true}'), close_write=False)
        self.assertEqual(code, 0)
        rq[9] = rq[10] = 1
        ac = AC()
        future = self.pool.submit(self.lib.http_proxy, gateway.fileno(), rq, up, rq[2], rq[3], ac)
        try:
            received = b''
            while payload not in received:
                received += client.recv(4096)
            self.assertEqual((ac[1], ac[2], ac[12]), (13, 7, 1))
            client.close()
            release.set()
            result = future.result(timeout=5)
            provider_future.result(timeout=5)
            self.assertLess(result, 0)
            self.assertEqual((rq[16], ac[1], ac[2], ac[12]), (1, 13, 7, 0))
        finally:
            release.set()
            client.close()
            gateway.close()

    def test_sse_is_delivered_before_upstream_finishes(self):
        listener = socket.socket()
        listener.bind(('127.0.0.1', 0))
        listener.listen(1)
        up, secret = self.upstream(listener.getsockname()[1])
        release = threading.Event()
        first = b'data: {"choices":[{"delta":{"content":"early"}}]}\n\n'
        last = b'data: {"usage":{"prompt_tokens":5,"completion_tokens":2}}\n\ndata: [DONE]\n\n'

        def provider():
            with listener:
                conn, _ = listener.accept()
                with conn:
                    conn.settimeout(5)
                    read_request(conn)
                    conn.sendall(b'HTTP/1.1 200 OK\r\nContent-Type: Text/Event-Stream; charset=utf-8\r\nTransfer-Encoding: chunked\r\n\r\n')
                    conn.sendall(f'{len(first):x}\r\n'.encode() + first + b'\r\n')
                    self.assertTrue(release.wait(3), 'first SSE event was buffered')
                    conn.sendall(f'{len(last):x}\r\n'.encode() + last + b'\r\n0\r\n\r\n')

        provider_future = self.pool.submit(provider)
        code, rq, client, gateway = self.receive(request(b'{"stream":true}'), close_write=False)
        self.assertEqual(code, 0)
        rq[9] = rq[10] = 1
        ac = AC()
        future = self.pool.submit(self.lib.http_proxy, gateway.fileno(), rq, up, rq[2], rq[3], ac)
        try:
            delivered = b''
            while first not in delivered:
                delivered += client.recv(4096)
            self.assertFalse(future.done())
            release.set()
            while b'0\r\n\r\n' not in delivered:
                delivered += client.recv(4096)
            self.assertEqual(future.result(timeout=5), 0)
            provider_future.result(timeout=5)
            self.assertEqual((ac[1], ac[2], ac[12]), (5, 2, 1))
        finally:
            release.set()
            client.close()
            gateway.close()

    def test_read_timeout_and_slow_client_backpressure(self):
        client, gateway = socket.socketpair()
        rq = RQ()
        try:
            client.sendall(b'POST / HTTP/1.1\r\nHost: test\r\nContent-Length: 2\r\n\r\n')
            started = time.monotonic()
            self.assertEqual(self.lib.http_receive(gateway.fileno(), rq), -408)
            self.assertLess(time.monotonic() - started, 3)
        finally:
            client.close()
            gateway.close()
        listener = socket.socket()
        listener.bind(('127.0.0.1', 0))
        listener.listen(1)
        up, secret = self.upstream(listener.getsockname()[1])

        def provider():
            with listener:
                conn, _ = listener.accept()
                with conn:
                    conn.settimeout(3)
                    read_request(conn)
                    try:
                        conn.sendall(b'HTTP/1.1 200 OK\r\nContent-Length: 8388608\r\n\r\n')
                        block = b'x' * 65536
                        for _ in range(128):
                            conn.sendall(block)
                    except (BrokenPipeError, ConnectionResetError, TimeoutError):
                        pass

        provider_future = self.pool.submit(provider)
        code, rq, client, gateway = self.receive(request(b'{}'), close_write=False)
        self.assertEqual(code, 0)
        gateway.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 4096)
        ac = AC()
        started = time.monotonic()
        try:
            result = self.lib.http_proxy(gateway.fileno(), rq, up, rq[2], rq[3], ac)
            elapsed = time.monotonic() - started
            self.assertLess(result, 0)
            self.assertEqual(rq[16], 1)
            self.assertGreater(elapsed, 0.5)
            self.assertLess(elapsed, 4)
        finally:
            client.close()
            gateway.close()
            provider_future.result(timeout=5)

    def test_upstream_connect_failure_keeps_retry_safe(self):
        listener = socket.socket()
        listener.bind(('127.0.0.1', 0))
        port = listener.getsockname()[1]
        listener.close()
        up, secret = self.upstream(port)
        code, rq, client, gateway = self.receive(request(b'{}'))
        try:
            ac = AC()
            result = self.lib.http_proxy(gateway.fileno(), rq, up, rq[2], rq[3], ac)
            self.assertEqual((result, rq[18], rq[16]), (-502, 0, 0))
        finally:
            client.close()
            gateway.close()

    def test_durable_intent_hook_precedes_every_upstream_byte(self):
        callback_type = ctypes.CFUNCTYPE(ctypes.c_int64, ctypes.c_void_p)
        for hook_result in (0, -5):
            with self.subTest(hook_result=hook_result):
                listener = socket.socket()
                listener.bind(('127.0.0.1', 0))
                listener.listen(1)
                up, secret = self.upstream(listener.getsockname()[1])
                entered = threading.Event()
                checked = threading.Event()
                errors = []
                ac = AC()

                @callback_type
                def intent(account_pointer):
                    if account_pointer != ctypes.addressof(ac):
                        errors.append('wrong accounting context')
                    entered.set()
                    if not checked.wait(3):
                        errors.append('upstream check did not complete')
                        return -5
                    return hook_result

                def provider():
                    with listener:
                        conn, _ = listener.accept()
                        with conn:
                            self.assertTrue(entered.wait(3))
                            conn.settimeout(0.05)
                            try:
                                value = conn.recv(1)
                            except TimeoutError:
                                pass
                            else:
                                errors.append(f'upstream bytes arrived before intent: {value!r}')
                            checked.set()
                            conn.settimeout(3)
                            if hook_result == 0:
                                read_request(conn)
                                conn.sendall(b'HTTP/1.1 204 No Content\r\n\r\n')
                            else:
                                self.assertEqual(conn.recv(65536), b'')

                provider_future = self.pool.submit(provider)
                code, rq, client, gateway = self.receive(request(b'{}'))
                self.assertEqual(code, 0)
                rq[19] = ctypes.cast(intent, ctypes.c_void_p).value
                try:
                    result = self.lib.http_proxy(gateway.fileno(), rq, up, rq[2], rq[3], ac)
                    provider_future.result(timeout=5)
                    self.assertFalse(errors, errors)
                    if hook_result == 0:
                        self.assertEqual((result, rq[18], rq[16]), (0, 1, 1))
                    else:
                        self.assertEqual((result, rq[18], rq[16]), (-503, 0, 0))
                finally:
                    checked.set()
                    client.close()
                    gateway.close()

    def test_websocket_bidirectional_tunnel(self):
        listener = socket.socket()
        listener.bind(('127.0.0.1', 0))
        listener.listen(1)
        up, secret = self.upstream(listener.getsockname()[1])
        frame = b'\x81\x85\x01\x02\x03\x04igohn'
        response_frame = b'\x81\x05hello'

        def provider():
            with listener:
                conn, _ = listener.accept()
                with conn:
                    conn.settimeout(5)
                    read_request(conn)
                    conn.sendall(b'HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n')
                    received = b''
                    while len(received) < len(frame) * 2:
                        received += conn.recv(128)
                    self.assertEqual(received, frame * 2)
                    conn.sendall(response_frame)

        provider_future = self.pool.submit(provider)
        code, rq, client, gateway = self.receive(request(b'', ('Upgrade: websocket', 'Connection: Upgrade'), method='GET') + frame, close_write=False)
        self.assertEqual(code, 0)
        ac = AC()
        future = self.pool.submit(self.lib.http_proxy, gateway.fileno(), rq, up, rq[2], rq[3], ac)
        try:
            handshake = b''
            while b'\r\n\r\n' not in handshake:
                handshake += client.recv(1024)
            self.assertIn(b'101 Switching Protocols', handshake)
            client.sendall(frame)
            received = b''
            while len(received) < len(response_frame):
                received += client.recv(128)
            self.assertEqual(received, response_frame)
            self.assertEqual(future.result(timeout=5), 0)
            provider_future.result(timeout=5)
        finally:
            client.close()
            gateway.close()


if __name__ == '__main__':
    unittest.main(verbosity=2)
