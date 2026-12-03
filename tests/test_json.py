#!/usr/bin/env python3
"""Behavior tests for the freestanding assembly JSON boundary.

Only this test process uses Python/libffi. The production module has no runtime
imports and is assembled and linked directly by GNU binutils.
"""

import ctypes
import json
import os
from pathlib import Path
import random
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class Token(ctypes.Structure):
    _fields_ = [("kind", ctypes.c_uint64), ("start", ctypes.c_uint64),
                ("end", ctypes.c_uint64), ("next", ctypes.c_uint64)]


class U64Result(ctypes.Structure):
    _fields_ = [("value", ctypes.c_uint64), ("status", ctypes.c_int64)]


class AssemblyJson(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix="aigate-json-")
        obj = Path(cls.temp.name) / "json.o"
        so = Path(cls.temp.name) / "json.so"
        subprocess.run(["as", "--fatal-warnings", "-I", str(ROOT / "include"),
                            "-I", str(ROOT / ".asmr/include"),
                        "-o", str(obj), str(ROOT / "src/json.s")], check=True)
        subprocess.run(["ld", "-shared", "-o", str(so), str(obj)], check=True)
        cls.lib = ctypes.CDLL(str(so))
        ptr = ctypes.c_void_p
        u64 = ctypes.c_uint64
        cls.lib.json_parse.argtypes = [ptr, u64, ptr, u64]
        cls.lib.json_parse.restype = ctypes.c_int64
        cls.lib.json_find.argtypes = [ptr, ptr, u64, ptr, u64]
        cls.lib.json_find.restype = ctypes.c_int64
        cls.lib.json_string.argtypes = [ptr, ptr, ptr, u64]
        cls.lib.json_string.restype = ctypes.c_int64
        cls.lib.json_escape.argtypes = [ptr, u64, ptr, u64]
        cls.lib.json_escape.restype = ctypes.c_int64
        cls.lib.json_u64.argtypes = [ptr, ptr]
        cls.lib.json_u64.restype = U64Result

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def parse(self, raw, capacity=None):
        if isinstance(raw, str):
            raw = raw.encode()
        cap = capacity if capacity is not None else len(raw) + 1
        source = ctypes.create_string_buffer(raw)
        storage = ctypes.create_string_buffer(cap * ctypes.sizeof(Token) + 64)
        ctypes.memset(storage, 0xA5, len(storage))
        tokens = ctypes.cast(storage, ctypes.POINTER(Token))
        result = self.lib.json_parse(source, len(raw), storage, cap)
        self.assertEqual(source.raw[:len(raw)], raw)
        self.assertEqual(storage.raw[cap * ctypes.sizeof(Token):], b"\xa5" * 64)
        return result, source, storage, tokens

    def decode_token(self, source, tokens, index):
        token = tokens[index]
        self.assertGreater(token.next, index)
        self.assertLessEqual(token.start, token.end)
        raw = source.raw[token.start:token.end]
        if token.kind == 1:
            result = {}
            child = index + 1
            while child < token.next:
                self.assertEqual(tokens[child].kind, 3)
                key = self.decode_token(source, tokens, child)
                value_index = tokens[child].next
                result[key] = self.decode_token(source, tokens, value_index)
                child = tokens[value_index].next
            self.assertEqual(child, token.next)
            return result
        if token.kind == 2:
            result = []
            child = index + 1
            while child < token.next:
                result.append(self.decode_token(source, tokens, child))
                child = tokens[child].next
            self.assertEqual(child, token.next)
            return result
        self.assertEqual(token.next, index + 1)
        if token.kind == 3:
            target = ctypes.create_string_buffer(len(raw) + 32)
            ctypes.memset(target, 0xA5, len(target))
            n = self.lib.json_string(source, ctypes.byref(token), target, len(raw))
            self.assertGreaterEqual(n, 0)
            self.assertEqual(target.raw[len(raw):], b"\xa5" * 32)
            decoded = target.raw[:n].decode("utf-8")
            self.assertEqual(decoded, json.loads(raw))
            return decoded
        self.assertIn(token.kind, (4, 5, 6, 7))
        return json.loads(raw)

    def test_basic_values_and_token_spans(self):
        cases = [b'{}', b'[]', b'null', b'true', b'false', b'0', b'-0',
                 b'-17.25e+12', b'""', b'"quote: \\""',
                 b'{"model":"m","messages":[{"role":"user","content":"hi"}],'
                 b'"stream":true,"usage":{"input_tokens":7,"output_tokens":12}}',
                 ' \n\t {"中文":"😀","a":[1,2,{"b":false}]}\r\n'.encode()]
        for raw in cases:
            with self.subTest(raw=raw):
                count, source, storage, tokens = self.parse(raw)
                self.assertGreater(count, 0)
                self.assertEqual(tokens[0].next, count)
                self.assertEqual(self.decode_token(source, tokens, 0), json.loads(raw))

    def test_find_direct_members_and_escaped_keys(self):
        raw = (b'{"nested":{"usage":100},"us\\u0061ge":{"input_tokens":3},'
               b'"":4,"\\ud83d\\ude00":5,"longer":6,"usage":7}')
        count, source, storage, tokens = self.parse(raw)
        self.assertGreater(count, 0)
        for key, expected in [(b"usage", {"input_tokens": 3}), (b"", 4),
                              ("😀".encode(), 5), (b"longer", 6)]:
            index = self.lib.json_find(source, storage, 0, key, len(key))
            self.assertGreaterEqual(index, 0)
            self.assertEqual(self.decode_token(source, tokens, index), expected)
        for key in [b"input_tokens", b"usag", b"usagex", b"long", b"x"]:
            self.assertEqual(self.lib.json_find(source, storage, 0, key, len(key)), -1)
        self.assertEqual(self.lib.json_find(source, storage, 1, b"anything", 8), -1)
        key = "甲" * 3000
        raw = json.dumps({key: 19}, ensure_ascii=True).encode()
        count, source, storage, tokens = self.parse(raw)
        encoded = key.encode()
        index = self.lib.json_find(source, storage, 0, encoded, len(encoded))
        self.assertEqual(self.decode_token(source, tokens, index), 19)

    def test_numbers_and_checked_u64(self):
        for text, expected in [("0", 0), ("1", 1), ("18446744073709551615", 2**64 - 1)]:
            count, source, storage, tokens = self.parse(text)
            self.assertEqual(count, 1)
            result = self.lib.json_u64(source, ctypes.byref(tokens[0]))
            self.assertEqual((result.value, result.status), (expected, 0))
        for text in ["-0", "-1", "1.0", "1e0", "18446744073709551616",
                     "99999999999999999999999999999999999999999", '"2"', "null"]:
            count, source, storage, tokens = self.parse(text)
            self.assertEqual(count, 1)
            result = self.lib.json_u64(source, ctypes.byref(tokens[0]))
            self.assertEqual(result.status, -1, text)

    def test_invalid_json(self):
        cases = [b'', b' ', b'\x00', b'\v0', b'0\f', b'{}{}', b'null x',
                 b'{', b'[', b'}', b']', b'{,}', b'{"a"}', b'{"a":}',
                 b'{"a":1,}', b'{"a":1 "b":2}', b'{1:2}', b'[,]',
                 b'[1,]', b'[1 2]', b'[1,,2]', b'[truefalse]',
                 b'"', b'"abc', b'"a\x00b"', b'"\n"', b'"\\"',
                 b'"\\x"', b'"\\u"', b'"\\u123"', b'"\\uGGGG"',
                 b'"\\ud800"', b'"\\udfff"', b'"\\ud800\\u0041"',
                 b'"\\udbff\\udbff"', b'"\\udc00\\ud800"',
                 b'"\xc0\x80"', b'"\xc1\xbf"', b'"\xc2"',
                 b'"\x80"', b'"\xe0\x80\x80"', b'"\xed\xa0\x80"',
                 b'"\xf0\x80\x80\x80"', b'"\xf4\x90\x80\x80"',
                 b'"\xf5\x80\x80\x80"', b'"\xff"', b'"\xc2A"',
                 b'"\xe1A\x80"', b'"\xe1\x80A"', b'"\xf1A\x80\x80"',
                 b'"\xf1\x80A\x80"', b'"\xf1\x80\x80A"',
                 b'01', b'-01', b'+1', b'.1', b'1.', b'1e', b'1e+', b'1e-',
                 b'--1', b'-', b'0x10', b'NaN', b'Infinity', b'truex',
                 b'falsex', b'nullx', b'TRUE', b'False', b'NULL']
        for raw in cases:
            with self.subTest(raw=raw):
                result, _, _, _ = self.parse(raw)
                self.assertEqual(result, -1)

    def test_unicode_boundaries_and_escape_roundtrip(self):
        scalars = [0, 1, 8, 9, 10, 12, 13, 31, 32, 34, 47, 92, 0x7f, 0x80,
                   0x7ff, 0x800, 0xd7ff, 0xe000, 0xffff, 0x10000, 0x10ffff]
        texts = ["".join(map(chr, scalars)), "中文😀\"\\/\n\t", "", "x" * 100000]
        for text in texts:
            raw = text.encode()
            target = ctypes.create_string_buffer(6 * len(raw) + 34)
            ctypes.memset(target, 0xA5, len(target))
            result = self.lib.json_escape(raw, len(raw), target, len(target) - 32)
            self.assertGreaterEqual(result, 2)
            self.assertEqual(target.raw[len(target) - 32:], b"\xa5" * 32)
            self.assertEqual(json.loads(target.raw[:result]), text)
            count, source, storage, tokens = self.parse(target.raw[:result])
            self.assertEqual(count, 1)
            self.assertEqual(self.decode_token(source, tokens, 0), text)
            for ascii_only in (True, False):
                count, source, storage, tokens = self.parse(json.dumps(text, ensure_ascii=ascii_only))
                self.assertEqual(count, 1)
                self.assertEqual(self.decode_token(source, tokens, 0), text)
        for bad in [b'\xff', b'\xc0\x80', b'\xed\xa0\x80', b'\xf4\x90\x80\x80']:
            target = ctypes.create_string_buffer(64)
            self.assertEqual(self.lib.json_escape(bad, len(bad), target, 64), -1)

    def test_capacities_and_depth(self):
        count, source, storage, tokens = self.parse(b'{"a":[1,2,3]}')
        self.assertEqual(count, 6)
        for capacity in range(6):
            result, _, _, _ = self.parse(b'{"a":[1,2,3]}', capacity)
            self.assertEqual(result, -2)
        result, _, _, _ = self.parse(b'{"a":[1,2,3]}', 6)
        self.assertEqual(result, 6)
        self.assertGreater(self.parse(b'[' * 64 + b'0' + b']' * 64)[0], 0)
        self.assertEqual(self.parse(b'[' * 65 + b'0' + b']' * 65)[0], -1)
        raw = b'"hello\\n\\ud83d\\ude00"'
        count, source, storage, tokens = self.parse(raw)
        decoded = json.loads(raw).encode()
        for capacity in range(len(decoded) + 1):
            target = ctypes.create_string_buffer(capacity + 32)
            ctypes.memset(target, 0xA5, len(target))
            result = self.lib.json_string(source, ctypes.byref(tokens[0]), target, capacity)
            self.assertEqual(result, len(decoded) if capacity == len(decoded) else -2)
            self.assertEqual(target.raw[capacity:], b"\xa5" * 32)
        for raw in [b'', b'a', b'\x00', b'\n', b'"', b'\\', '😀'.encode()]:
            target = ctypes.create_string_buffer(64)
            required = self.lib.json_escape(raw, len(raw), target, 64)
            for capacity in range(required + 1):
                target = ctypes.create_string_buffer(capacity + 32)
                ctypes.memset(target, 0xA5, len(target))
                result = self.lib.json_escape(raw, len(raw), target, capacity)
                self.assertEqual(result, required if capacity == required else -2)
                self.assertEqual(target.raw[capacity:], b"\xa5" * 32)

    def test_randomized_reference_roundtrip(self):
        rng = random.Random(0xA16A7E)
        alphabet = ['a', '"', '\\', '\n', '\x00', '中', '😀', '\U0010ffff', '\t', '/', 'é']

        def value(depth=0):
            kind = rng.randrange(7 if depth < 5 else 5)
            if kind == 0:
                return None
            if kind == 1:
                return bool(rng.randrange(2))
            if kind == 2:
                return rng.randrange(-(2**80), 2**80)
            if kind == 3:
                return rng.uniform(-1e50, 1e50)
            if kind == 4:
                return ''.join(rng.choices(alphabet, k=rng.randrange(15)))
            if kind == 5:
                return [value(depth + 1) for _ in range(rng.randrange(6))]
            return {str(value(5)): value(depth + 1) for _ in range(rng.randrange(6))}

        for _ in range(1500):
            expected = value()
            raw = json.dumps(expected, ensure_ascii=bool(rng.randrange(2)),
                             separators=(',', ':')).encode()
            count, source, storage, tokens = self.parse(raw)
            self.assertGreater(count, 0, raw)
            self.assertEqual(tokens[0].next, count)
            self.assertEqual(self.decode_token(source, tokens, 0), expected)

    @unittest.skipUnless(os.name == 'posix', 'requires mmap guard pages')
    def test_input_boundaries_have_no_overread(self):
        libc = ctypes.CDLL(None, use_errno=True)
        libc.mmap.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int,
                              ctypes.c_int, ctypes.c_int, ctypes.c_long]
        libc.mmap.restype = ctypes.c_void_p
        libc.mprotect.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int]
        libc.munmap.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
        page = os.sysconf('SC_PAGE_SIZE')
        memory = libc.mmap(None, page * 2, 3, 0x22, -1, 0)
        self.assertNotEqual(memory, ctypes.c_void_p(-1).value)
        self.assertEqual(libc.mprotect(memory + page, page, 0), 0)
        try:
            cases = [b't', b'tr', b'tru', b'true', b'f', b'fals', b'false',
                     b'n', b'nul', b'null', b'"\\', b'"\\u', b'"\\u123',
                     b'"\\ud800\\u', b'"\xc2', b'"\xe1\x80', b'"\xf1\x80\x80',
                     b'{}', b'[]', b'0', b'1e', b'1e+', b'"ok"']
            tokens = (Token * 32)()
            for raw in cases:
                start = memory + page - len(raw)
                ctypes.memmove(start, raw, len(raw))
                result = self.lib.json_parse(start, len(raw), tokens, 32)
                try:
                    json.loads(raw)
                except (ValueError, UnicodeError):
                    self.assertEqual(result, -1, raw)
                else:
                    self.assertGreater(result, 0, raw)
        finally:
            libc.munmap(memory, page * 2)


if __name__ == '__main__':
    unittest.main(verbosity=2)
