#!/usr/bin/env python3
"""Provider-key pool tests. Only this harness uses Python/libffi/libc.

Each test loads a separate copy of the assembled module so configuration state
starts empty. All credentials below are synthetic, and no environment is read.
"""

import ctypes
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
MASK64 = (1 << 64) - 1


def session_hash(value):
    result = 14695981039346656037
    for byte in value:
        result = ((result ^ byte) * 1099511628211) & MASK64
    return result


ABI_PROBE = r"""
.text
.globl uk_test_abi
.type uk_test_abi, @function
# fn, upstream index, pointer, count -> preserved-register failure bitmask
uk_test_abi:
    pushq %rbx
    pushq %rbp
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $24, %rsp
    movq %rdi, 0(%rsp)
    movq %rsi, %rdi
    movq %rdx, %rsi
    movq %rcx, %rdx
    movabsq $0x123456789abcdef0, %rbx
    movabsq $0x23456789abcdef01, %rbp
    movabsq $0x3456789abcdef012, %r12
    movabsq $0x456789abcdef0123, %r13
    movabsq $0x56789abcdef01234, %r14
    movabsq $0x6789abcdef012345, %r15
    call *0(%rsp)
    xorl %eax, %eax
    movabsq $0x123456789abcdef0, %r10
    cmpq %r10, %rbx
    je 1f
    orq $1, %rax
1:  movabsq $0x23456789abcdef01, %r10
    cmpq %r10, %rbp
    je 2f
    orq $2, %rax
2:  movabsq $0x3456789abcdef012, %r10
    cmpq %r10, %r12
    je 3f
    orq $4, %rax
3:  movabsq $0x456789abcdef0123, %r10
    cmpq %r10, %r13
    je 4f
    orq $8, %rax
4:  movabsq $0x56789abcdef01234, %r10
    cmpq %r10, %r14
    je 5f
    orq $16, %rax
5:  movabsq $0x6789abcdef012345, %r10
    cmpq %r10, %r15
    je 6f
    orq $32, %rax
6:  addq $24, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbp
    popq %rbx
    ret
.size uk_test_abi, .-uk_test_abi
.section .note.GNU-stack,"",@progbits
"""


class UpstreamKeys(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix="aigate-upkeys-")
        cls.directory = Path(cls.temp.name)
        probe = cls.directory / "abi.s"
        probe.write_text(ABI_PROBE)
        objects = []
        for source in (ROOT / "src/upstream_keys.s", probe):
            obj = cls.directory / (source.stem + ".o")
            subprocess.run(["as", "--fatal-warnings", "-I", str(ROOT / ".asmr/include"),
                            "-o", str(obj), str(source)], check=True)
            objects.append(str(obj))
        cls.template = cls.directory / "pool.so"
        subprocess.run(["ld", "-shared", "-Bsymbolic", "-z", "noexecstack",
                        "-o", str(cls.template), *objects], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def setUp(self):
        library = self.directory / (self._testMethodName + ".so")
        shutil.copyfile(self.template, library)
        self.lib = ctypes.CDLL(str(library))
        ptr, u64 = ctypes.c_void_p, ctypes.c_uint64
        self.lib.upkey_add.argtypes = [u64, ptr]
        self.lib.upkey_add.restype = ctypes.c_int64
        self.lib.upkey_select.argtypes = [u64, ptr, u64]
        self.lib.upkey_select.restype = ctypes.c_int64
        self.lib.uk_test_abi.argtypes = [ptr, u64, ptr, u64]
        self.lib.uk_test_abi.restype = u64
        self.retained = []

    def string(self, value):
        if value is None:
            return None
        if isinstance(value, str):
            value = value.encode()
        buffer = ctypes.create_string_buffer(value)
        self.retained.append(buffer)
        return ctypes.addressof(buffer)

    def add(self, value, index=0):
        pointer = self.string(value)
        return self.lib.upkey_add(index, pointer), pointer

    def pool(self, size=3, index=0):
        keys = []
        for number in range(size):
            result, pointer = self.add(f"provider-{index}-key-{number}", index)
            self.assertEqual(result, 0)
            keys.append(pointer)
        return keys

    def headers(self, pairs):
        result = (ctypes.c_void_p * (2 * len(pairs)))()
        for index, (name, value) in enumerate(pairs):
            result[2 * index] = self.string(name)
            result[2 * index + 1] = self.string(value)
        self.retained.append(result)
        return result

    def select(self, pairs=(), index=0, count=None):
        headers = self.headers(pairs)
        if count is None:
            count = len(pairs)
        return self.lib.upkey_select(index, headers, count)

    def test_validation_and_empty_pool(self):
        self.assertEqual(self.lib.upkey_select(0, None, 0), 0)
        self.assertEqual(self.lib.upkey_select(31, None, MASK64), 0)
        for index in (32, 33, MASK64):
            self.assertEqual(self.lib.upkey_select(index, None, 0), -22)
            self.assertEqual(self.add("unused", index)[0], -22)
        for value in (None, b"", b"a\t", b"a\n", b"a\r", b"\x1f",
                      b"\x7f", b"\x80", b"\xff", b"x" * 8193):
            self.assertEqual(self.add(value)[0], -22)
            self.assertEqual(self.select(), 0)
        result, printable = self.add(bytes(range(32, 127)))
        self.assertEqual(result, 0)
        result, maximum = self.add(b"x" * 8192)
        self.assertEqual(result, 0)
        self.assertEqual([self.select() for _ in range(3)],
                         [printable, maximum, printable])

    def test_deduplication_capacity_and_original_pointer(self):
        keys = self.pool(16)
        self.assertEqual(self.lib.upkey_add(0, keys[3]), 0)
        duplicate_result, duplicate = self.add("provider-0-key-3")
        self.assertEqual(duplicate_result, 0)
        self.assertNotEqual(duplicate, keys[3])
        self.assertEqual(self.add("seventeenth-distinct-key")[0], -28)
        self.assertEqual([self.select() for _ in range(32)], keys + keys)
        # Deduplication happens before the full-pool check.
        self.assertEqual(self.add("provider-0-key-15")[0], 0)

    def test_round_robin_is_independent_and_sticky_does_not_advance(self):
        first = self.pool(3, 0)
        second = self.pool(2, 1)
        last = self.pool(2, 31)
        self.assertEqual(self.select(index=0), first[0])
        self.assertEqual(self.select(index=1), second[0])
        session = b"persistent-conversation"
        for _ in range(7):
            self.assertEqual(self.select([(b"x-session-id", session)]),
                             first[session_hash(session) % 3])
        self.assertEqual(self.select(index=0), first[1])
        self.assertEqual(self.select(index=1), second[1])
        self.assertEqual([self.select(index=31) for _ in range(3)],
                         [last[0], last[1], last[0]])
        self.assertEqual([self.select() for _ in range(4)],
                         [first[2], first[0], first[1], first[2]])

    def test_stable_hash_for_session_bytes_and_boundary(self):
        keys = self.pool(16)
        values = [b"a", b"b", b"room-123", b"session " * 400,
                  b"z" * 4096, "会话-🙂".encode()]
        values += [f"conversation-{n}".encode() for n in range(200)]
        for value in values:
            expected = keys[session_hash(value) % len(keys)]
            for header in (b"x-session-id", b"x-conversation-id"):
                self.assertEqual(self.select([(header, value)]), expected)
        self.assertEqual(self.select(), keys[0])

    def test_header_names_are_exact_and_case_insensitive(self):
        keys = self.pool(5)
        value = next(f"room-{i}".encode() for i in range(100)
                     if session_hash(f"room-{i}".encode()) % 5 == 4)
        for name in (b"x-session-id", b"X-SESSION-ID", b"x-Session-Id",
                     b"x-conversation-id", b"X-ConVersation-ID"):
            self.assertEqual(self.select([(name, value)]), keys[4])
        names = (b"x-session", b"x-session-id-more", b"x-session-id ",
                 b"x-conversation-ids", b"x_conversation_id", None)
        for index, name in enumerate(names):
            self.assertEqual(self.select([(name, value)]), keys[index % 5])

    def test_conflicting_or_invalid_session_values_fall_back_to_rr(self):
        keys = self.pool(5)
        value = next(f"session-{i}".encode() for i in range(100)
                     if session_hash(f"session-{i}".encode()) % 5 == 4)
        duplicate = [(b"x-session-id", value), (b"X-SESSION-ID", value),
                     (b"x-conversation-id", value)]
        self.assertEqual(self.select(duplicate), keys[4])
        cases = [
            [(b"x-session-id", value), (b"x-session-id", b"different")],
            [(b"x-session-id", value), (b"x-conversation-id", b"different")],
            [(b"x-session-id", b"")],
            [(b"x-session-id", None)],
            [(b"x-session-id", b"a" * 4097)],
            [(b"x-session-id", b"with\tcontrol")],
            [(b"x-session-id", b"with\x7fdel")],
            [(b"x-conversation-id", b"\x1f")],
            [(b"x-conversation-id", value), (b"x-session-id", b"")],
        ]
        for index, pairs in enumerate(cases):
            self.assertEqual(self.select(pairs), keys[index % 5])
        # Invalid counts are rejected before dereferencing the pair array.
        cursor = len(cases)
        for headers, count in ((None, 1), (None, 256),
                               (self.headers([(b"x-session-id", value)]), 257),
                               (None, MASK64), (None, 0)):
            self.assertEqual(self.lib.upkey_select(0, headers, count),
                             keys[cursor % 5])
            cursor += 1

    def test_authentication_is_never_a_routing_seed(self):
        keys = self.pool(3)
        for index in range(12):
            pairs = [(b"Authorization", f"Bearer client-{index}"),
                     (b"X-API-Key", f"gateway-{index}"),
                     (b"x-goog-api-key", f"gateway-google-{index}")]
            self.assertEqual(self.select(pairs), keys[index % 3])
        value = b"independent-session"
        expected = keys[session_hash(value) % 3]
        for index in range(5):
            self.assertEqual(self.select([
                (b"authorization", f"Bearer other-client-{index}"),
                (b"x-session-id", value)]), expected)

    def test_worker_round_robin_is_process_local(self):
        keys = self.pool(3)
        self.assertEqual(self.select(), keys[0])
        read_fd, write_fd = os.pipe()
        pid = os.fork()
        if pid == 0:
            try:
                os.close(read_fd)
                chosen = bytes(keys.index(self.select()) for _ in range(2))
                os.write(write_fd, chosen)
                os._exit(0)
            except BaseException:
                os._exit(1)
        os.close(write_fd)
        try:
            chosen = os.read(read_fd, 16)
        finally:
            os.close(read_fd)
        _, status = os.waitpid(pid, 0)
        self.assertEqual(status, 0)
        self.assertEqual(chosen, b"\x01\x02")
        self.assertEqual(self.select(), keys[1])

    def test_bounded_scans_stop_before_guard_pages(self):
        keys = self.pool(2)
        pid = os.fork()
        if pid == 0:
            try:
                libc = ctypes.CDLL(None)
                libc.mmap.argtypes = [ctypes.c_void_p, ctypes.c_size_t,
                                      ctypes.c_int, ctypes.c_int,
                                      ctypes.c_int, ctypes.c_long]
                libc.mmap.restype = ctypes.c_void_p
                libc.mprotect.argtypes = [ctypes.c_void_p, ctypes.c_size_t,
                                          ctypes.c_int]
                page = os.sysconf("SC_PAGE_SIZE")

                def guarded_unterminated(size):
                    pages = (size + page - 1) // page
                    base = libc.mmap(None, (pages + 1) * page, 3, 0x22, -1, 0)
                    assert base not in (None, MASK64)
                    boundary = base + pages * page
                    assert libc.mprotect(boundary, page, 0) == 0
                    pointer = boundary - size
                    ctypes.memset(pointer, ord("a"), size)
                    return pointer

                # At most MAX+1 bytes are touched, even without a terminator.
                pointer = guarded_unterminated(8193)
                assert self.lib.upkey_add(1, pointer) == -22
                value = guarded_unterminated(4097)
                pairs = (ctypes.c_void_p * 2)(self.string(b"x-session-id"), value)
                assert self.lib.upkey_select(0, pairs, 1) == keys[0]
                assert self.lib.upkey_select(0, pairs, 1) == keys[1]
                os._exit(0)
            except BaseException:
                os._exit(1)
        _, status = os.waitpid(pid, 0)
        self.assertEqual(status, 0, "bounded parse read beyond its maximum")

    def test_sysv_callee_saved_registers_on_success_and_error_paths(self):
        key = self.string(b"abi-synthetic-key")
        add_fn = ctypes.cast(self.lib.upkey_add, ctypes.c_void_p)
        select_fn = ctypes.cast(self.lib.upkey_select, ctypes.c_void_p)
        for index, pointer in ((0, key), (0, key), (32, key), (0, None)):
            self.assertEqual(self.lib.uk_test_abi(add_fn, index, pointer, 0), 0)
        sticky = self.headers([(b"X-Session-Id", b"abi-session")])
        conflict = self.headers([(b"x-session-id", b"a"),
                                 (b"x-conversation-id", b"b")])
        for index, pointer, count in ((0, None, 0), (0, sticky, 1),
                                      (0, conflict, 2), (0, None, 257),
                                      (1, None, 0), (32, None, 0)):
            self.assertEqual(self.lib.uk_test_abi(select_fn, index, pointer,
                                                count), 0)

    def test_no_runtime_imports_and_asff(self):
        undefined = subprocess.check_output(["nm", "-u", str(self.template)],
                                            text=True).strip()
        self.assertEqual(undefined, "")
        candidates = [os.environ.get("ASFF"), shutil.which("asff"),
                      ROOT.parent / "toolchain/asff"]
        analyzer = next((str(path) for path in candidates
                         if path and Path(path).is_file()), None)
        if analyzer is None:
            self.skipTest("asff is not installed; binutils and ABI checks ran")
        result = subprocess.run([analyzer, "check", "src/upstream_keys.s"],
                                cwd=ROOT, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
