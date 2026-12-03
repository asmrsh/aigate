#!/usr/bin/env python3
"""Byte-preserving OpenAI streaming usage injection, assembled without libc."""

import ctypes
import json
import os
from pathlib import Path
import random
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
MAX_BODY = 1048576


def abi_probe():
    registers = ('rbx', 'rbp', 'r12', 'r13', 'r14', 'r15')
    values = [0x123456789ABCDEF0 + index for index in range(len(registers))]
    lines = ['.text', '.globl su_test_abi', '.type su_test_abi,@function',
             'su_test_abi:']
    lines += [f'pushq %{register}' for register in registers]
    lines += ['subq $24, %rsp', 'movq %rdi, 0(%rsp)',
              'movq %rsi, %rdi', 'movq %rdx, %rsi',
              'movq %rcx, %rdx', 'movq %r8, %rcx']
    lines += [f'movabsq ${value}, %{register}'
              for register, value in zip(registers, values)]
    lines += ['call *0(%rsp)', 'xorl %eax, %eax']
    for index, (register, value) in enumerate(zip(registers, values)):
        lines += [f'movabsq ${value}, %r10', f'cmpq %r10, %{register}',
                  f'je .Labi_{index}', f'orq ${1 << index}, %rax', f'.Labi_{index}:']
    lines += ['addq $24, %rsp']
    lines += [f'popq %{register}' for register in reversed(registers)]
    lines += ['ret', '.size su_test_abi,.-su_test_abi',
              '.section .note.GNU-stack,"",@progbits', '']
    return '\n'.join(lines)


class StreamUsage(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix='aigate-stream-usage-')
        directory = Path(cls.temp.name)
        probe = directory / 'abi.s'
        probe.write_text(abi_probe())
        objects = []
        for source in (ROOT / 'src/json.s', ROOT / 'src/stream_usage.s', probe):
            obj = directory / (source.stem + '.o')
            subprocess.run(['as', '--fatal-warnings', '-I', str(ROOT / 'include'),
                            '-I', str(ROOT / '.asmr/include'),
                            '-o', str(obj), str(source)], check=True)
            objects.append(str(obj))
        cls.library = directory / 'stream_usage.so'
        subprocess.run(['ld', '-shared', '-Bsymbolic', '-z', 'noexecstack',
                        '-o', str(cls.library), *objects], check=True)
        cls.lib = ctypes.CDLL(str(cls.library))
        ptr, u64 = ctypes.c_void_p, ctypes.c_uint64
        cls.lib.openai_stream_usage.argtypes = [ptr, u64, ptr, u64]
        cls.lib.openai_stream_usage.restype = ctypes.c_int64
        cls.lib.su_test_abi.argtypes = [ptr, ptr, u64, ptr, u64]
        cls.lib.su_test_abi.restype = u64

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def rewrite(self, raw, capacity=None, expected_error=None):
        if isinstance(raw, str):
            raw = raw.encode()
        if capacity is None:
            capacity = len(raw) + 64
        source = ctypes.create_string_buffer(raw)
        output = ctypes.create_string_buffer(capacity + 32)
        ctypes.memset(output, 0xA5, len(output))
        result = self.lib.openai_stream_usage(source, len(raw), output, capacity)
        self.assertEqual(source.raw[:len(raw)], raw)
        self.assertEqual(output.raw[capacity:], b'\xa5' * 32)
        if expected_error is not None:
            self.assertEqual(result, expected_error)
        if result < 0:
            self.assertEqual(output.raw, b'\xa5' * len(output))
            return result
        self.assertLessEqual(result, capacity)
        self.assertEqual(output.raw[result:], b'\xa5' * (len(output) - result))
        return output.raw[:result]

    def test_required_insertions_and_minimal_replacements(self):
        cases = [
            (b'{}', b'{"stream_options":{"include_usage":true}}'),
            (b' { \n}\t', b' { \n"stream_options":{"include_usage":true}}\t'),
            (b'{"stream":true}',
             b'{"stream":true,"stream_options":{"include_usage":true}}'),
            (b'{"stream":true, "stream_options" : null, "tail": [1, 2]}\n',
             b'{"stream":true, "stream_options" : {"include_usage":true}, "tail": [1, 2]}\n'),
            (b'{"stream_options": { \n },"stream":true}',
             b'{"stream_options": { \n "include_usage":true},"stream":true}'),
            (b'{"stream_options":{"include_obfuscation":false  }, "stream":true}',
             b'{"stream_options":{"include_obfuscation":false  ,"include_usage":true}, "stream":true}'),
            (b'{"stream_options": {"include_usage" : false, "future":[1, {"x":false}]}}',
             b'{"stream_options": {"include_usage" : true, "future":[1, {"x":false}]}}'),
        ]
        for raw, expected in cases:
            with self.subTest(raw=raw):
                self.assertEqual(self.rewrite(raw), expected)

    def test_true_preserves_every_byte_and_unrelated_fields(self):
        cases = [
            b'\r\n {"stream":true, "stream_options" : { "include_usage" : true }} \t',
            b'{"stream_options":{"include_usage":true,"include_obfuscation":false,'
            b'"future":{"include_usage":false,"stream_options":null}},"model":"future-model"}',
            b'{"other":{"include_usage":true,"include_usage":false},'
            b'"stream_options":{"include_usage":true}, "other":123}',
            '{"stream_options":{"include_usage":true,"未知":"😀\\n"},"x":1e+10}'.encode(),
        ]
        for raw in cases:
            self.assertEqual(self.rewrite(raw), raw)

    def test_escaped_keys_are_recognized_without_rewriting_keys(self):
        raw = b'{"stream_\\u006fptions":{"include_\\u0075sage":false,"future":"keep"}}'
        expected = b'{"stream_\\u006fptions":{"include_\\u0075sage":true,"future":"keep"}}'
        self.assertEqual(self.rewrite(raw), expected)
        raw = b'{"\\u0073tream_options":null}'
        self.assertEqual(self.rewrite(raw),
                         b'{"\\u0073tream_options":{"include_usage":true}}')
        # JSON field names remain case-sensitive and nested lookalikes do not
        # supply the top-level stream option.
        raw = b'{"Stream_Options":false,"nested":{"stream_options":null}}'
        self.assertEqual(self.rewrite(raw), raw[:-1] +
                         b',"stream_options":{"include_usage":true}}')

    def test_duplicate_keys_and_invalid_option_values_are_rejected(self):
        invalid = [
            b'{"stream_options":null,"stream_options":{}}',
            b'{"stream_options":{"include_usage":true},"stream_\\u006fptions":null}',
            b'{"stream_options":{"include_usage":true,"include_usage":true}}',
            b'{"stream_options":{"include_usage":false,"include_\\u0075sage":true}}',
            b'{"stream_options":{"include_\\u0075sage":true,"include_usage":false}}',
        ]
        for value in (b'false', b'true', b'0', b'1.5', b'[]', b'"options"'):
            invalid.append(b'{"stream_options":' + value + b'}')
        for value in (b'null', b'0', b'1', b'[]', b'{}', b'"true"'):
            invalid.append(b'{"stream_options":{"include_usage":' + value + b'}}')
        invalid += [b'', b' ', b'[]', b'null', b'"object"', b'{', b'{}{}',
                    b'{"stream_options":{},}', b'{"bad":"\\ud800"}']
        for raw in invalid:
            with self.subTest(raw=raw):
                self.rewrite(raw, expected_error=-22)
        # Failure does not leave a match, count or patch offset in the next call.
        self.assertEqual(self.rewrite(b'{}'), b'{"stream_options":{"include_usage":true}}')

    def test_output_capacity_and_exact_size_bounds(self):
        for raw in (b'{}', b'{"stream_options":null}',
                    b'{"stream_options":{"include_usage":false}}',
                    b'{"stream_options":{"include_usage":true}}'):
            expected = self.rewrite(raw)
            self.rewrite(raw, capacity=len(expected) - 1, expected_error=-28)
            self.assertEqual(self.rewrite(raw, capacity=len(expected)), expected)
        self.rewrite(b'{}', capacity=0, expected_error=-28)
        prefix = b'{"stream_options":{"include_usage":true},"padding":"'
        raw = prefix + b'x' * (MAX_BODY - len(prefix) - 2) + b'"}'
        self.assertEqual(len(raw), MAX_BODY)
        self.assertEqual(self.rewrite(raw, capacity=MAX_BODY), raw)
        self.rewrite(raw + b' ', capacity=32, expected_error=-28)
        prefix = b'{"padding":"'
        raw = prefix + b'x' * (MAX_BODY - len(prefix) - 2) + b'"}'
        self.rewrite(raw, capacity=MAX_BODY, expected_error=-28)
        result = self.rewrite(raw)
        self.assertGreater(len(result), MAX_BODY)
        self.assertTrue(json.loads(result)['stream_options']['include_usage'])
        source = ctypes.create_string_buffer(b'{}')
        output = ctypes.create_string_buffer(128)
        self.assertEqual(self.lib.openai_stream_usage(source, (1 << 64) - 1,
                                                      output, 128), -28)
        self.assertEqual(self.lib.openai_stream_usage(None, 0, output, 128), -22)
        self.assertEqual(self.lib.openai_stream_usage(source, 2, None, 128), -22)

    def test_token_capacity_and_long_unrelated_keys(self):
        raw = b'{"stream":true,"padding":[' + b','.join([b'0'] * 32763) + b']}'
        self.assertTrue(json.loads(self.rewrite(raw))['stream_options']['include_usage'])
        raw = b'{"stream":true,"padding":[' + b','.join([b'0'] * 32764) + b']}'
        self.rewrite(raw, expected_error=-28)
        raw = b'{"' + b'x' * 10000 + b'":false,"stream_options":{"include_usage":true}}'
        self.assertEqual(self.rewrite(raw), raw)
        raw = json.dumps({'界' * 1000: 1, 'stream_options': {'include_usage': False}},
                         ensure_ascii=True).encode()
        result = self.rewrite(raw)
        self.assertTrue(json.loads(result)['stream_options']['include_usage'])

    def test_input_output_overlap_and_inplace_growth_or_shrink(self):
        for raw in (b'{}', b'{"stream_options":null}',
                    b'{"stream_options":{"include_usage":false},"tail":1}'):
            expected = self.rewrite(raw)
            for source_offset, output_offset in ((0, 0), (0, 16), (32, 0)):
                buffer = ctypes.create_string_buffer(len(raw) + len(expected) + 128)
                ctypes.memset(buffer, 0xA5, len(buffer))
                ctypes.memmove(ctypes.addressof(buffer) + source_offset, raw, len(raw))
                result = self.lib.openai_stream_usage(
                    ctypes.addressof(buffer) + source_offset, len(raw),
                    ctypes.addressof(buffer) + output_offset, len(expected))
                self.assertEqual(result, len(expected))
                self.assertEqual(buffer.raw[output_offset:output_offset + result], expected)

    def test_varied_json_renderings_preserve_unrelated_values(self):
        rng = random.Random(0xA16A7E)
        for index in range(200):
            value = {'stream': True, 'model': f'model-{index}',
                     'messages': [{'role': 'user', 'content': '界 😀 " \\ \n'}],
                     'future': {'nested': [None, False, {'include_usage': False}]}}
            state = rng.randrange(5)
            if state == 1:
                value['stream_options'] = None
            elif state > 1:
                value['stream_options'] = {'include_obfuscation': False,
                                           'future_option': [1, {'arbitrary': '界'}]}
                if state > 2:
                    value['stream_options']['include_usage'] = state == 4
            raw = json.dumps(value, ensure_ascii=bool(rng.randrange(2)),
                             indent=rng.choice([None, 1, 2])).encode()
            result = self.rewrite(raw)
            expected = json.loads(raw)
            expected['stream_options'] = expected.get('stream_options') or {}
            expected['stream_options']['include_usage'] = True
            self.assertEqual(json.loads(result), expected)
            if state == 4:
                self.assertEqual(result, raw)

    def test_sysv_abi_and_no_runtime_imports(self):
        function = ctypes.cast(self.lib.openai_stream_usage, ctypes.c_void_p)
        for raw, capacity in ((b'{}', 128), (b'{"stream_options":null}', 128),
                              (b'{"stream_options":{"include_usage":true}}', 128),
                              (b'{"stream_options":{"include_usage":false}}', 128),
                              (b'{broken', 128), (b'{}', 1)):
            source = ctypes.create_string_buffer(raw)
            output = ctypes.create_string_buffer(128)
            self.assertEqual(self.lib.su_test_abi(function, source, len(raw), output,
                                                  capacity), 0)
        self.assertEqual(subprocess.check_output(['nm', '-u', str(self.library)],
                                                  text=True).strip(), '')

    def test_asff(self):
        candidates = [os.environ.get('ASFF'), shutil.which('asff'),
                      ROOT.parent / 'toolchain/asff']
        analyzer = next((str(path) for path in candidates
                         if path and Path(path).is_file()), None)
        if analyzer is None:
            self.skipTest('asff is not installed; GNU assembly and ABI checks ran')
        result = subprocess.run([analyzer, 'check', '--no-asm', 'src/stream_usage.s'],
                                cwd=ROOT, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == '__main__':
    unittest.main(verbosity=2)
