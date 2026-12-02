#!/usr/bin/env python3
"""Exercise the real zero-libc assembly store through a temporary shared object.

The production SHA-256 source remains an asmr dependency. This test uses an
installed header when present, otherwise downloads the pinned upstream source
into its disposable build directory. No crypto implementation is vendored.
"""
import ctypes
import hashlib
import json
import multiprocessing
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import time
import unittest
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
SHA256_REV = "d505b86d4a0e33eaf9f3df738c5500822fae2e19"
I64 = ctypes.c_int64
AC = I64 * 16
KEY, INPUT, OUTPUT, CACHE_READ, CACHE_WRITE, REASONING = range(6)
IN_RATE, OUT_RATE, READ_RATE, WRITE_RATE, FLAT, COST, KNOWN, STATUS, REQUEST, PROVIDER = range(6, 16)


def bind(path):
    lib = ctypes.CDLL(str(path))
    signatures = {
        "store_init": [ctypes.c_char_p],
        "store_key_create": [ctypes.c_char_p, I64, I64, I64, ctypes.c_void_p],
        "store_key_revoke": [I64],
        "store_set_permissions": [I64, I64],
        "store_permissions": [I64],
        "store_set_models": [I64, ctypes.c_char_p],
        "store_check_model": [I64, ctypes.c_char_p],
        "store_models_restricted": [I64],
        "store_credit": [I64, I64],
        "store_auth": [ctypes.c_void_p, ctypes.c_size_t],
        "store_identify": [ctypes.c_void_p, ctypes.c_size_t],
        "store_charge": [ctypes.POINTER(AC)],
        "store_intent": [ctypes.POINTER(AC)],
        "store_list": [ctypes.c_void_p, ctypes.c_size_t],
        "store_usage": [ctypes.c_void_p, ctypes.c_size_t],
        "store_log": [ctypes.c_void_p, ctypes.c_size_t],
        "store_usage_key": [I64, ctypes.c_void_p, ctypes.c_size_t],
    }
    for name, args in signatures.items():
        fn = getattr(lib, name)
        fn.argtypes = args
        fn.restype = I64
    return lib


def worker(libpath, state, keyid, worker_id, count, errors):
    try:
        lib = bind(libpath)
        assert lib.store_init(os.fsencode(state)) == 0
        for n in range(count):
            assert lib.store_credit(keyid, 3) == 0
            ac = AC()
            ac[KEY], ac[FLAT], ac[KNOWN] = keyid, 1, 1
            ac[REQUEST] = 10000 + worker_id * 100 + n
            assert lib.store_charge(ctypes.byref(ac)) == 0
        errors.put(None)
    except BaseException as exc:
        errors.put(repr(exc))


def model_policy_worker(libpath, state, keyid, errors):
    try:
        lib = bind(libpath)
        assert lib.store_init(os.fsencode(state)) == 0
        assert lib.store_check_model(keyid, b"alpha") == 0
        assert lib.store_set_models(keyid, b"provider/model,namespace:model") == 0
        assert lib.store_check_model(keyid, b"alpha") == -13
        assert lib.store_credit(keyid, 7) == 0
        errors.put(None)
    except BaseException as exc:
        errors.put(repr(exc))


class StoreTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.build = tempfile.TemporaryDirectory(prefix="aigate-store-build-")
        build = Path(cls.build.name)
        dep = ROOT / ".asmr/include/sha256/sha256.inc"
        if dep.exists():
            include = ROOT / ".asmr/include"
        else:
            include = build / "include"
            dep = include / "sha256/sha256.inc"
            dep.parent.mkdir(parents=True)
            url = f"https://raw.githubusercontent.com/asmrsh/sha256/{SHA256_REV}/include/sha256/sha256.inc"
            with urllib.request.urlopen(url, timeout=30) as reply:
                dep.write_bytes(reply.read())
        obj = build / "store.o"
        cls.libpath = build / "store.so"
        subprocess.run(["as", "--fatal-warnings", "-I", str(ROOT / "include"), "-I", str(include), str(ROOT / "src/store.s"), "-o", str(obj)], check=True)
        subprocess.run(["ld", "-shared", "-Bsymbolic", "--no-undefined", "-z", "noexecstack", "-o", str(cls.libpath), str(obj)], check=True)
        dynamic = subprocess.check_output(["readelf", "-d", str(cls.libpath)], text=True)
        assert "(NEEDED)" not in dynamic, dynamic
        cls.lib = bind(cls.libpath)

    @classmethod
    def tearDownClass(cls):
        cls.build.cleanup()

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="aigate-store-state-")
        self.state = Path(self.tmp.name) / "state"
        self.assertEqual(self.lib.store_init(os.fsencode(self.state)), 0)

    def tearDown(self):
        self.tmp.cleanup()

    def create(self, name="client", credit=1000000, rpm=0, expiry=0):
        out = ctypes.create_string_buffer(80)
        result = self.lib.store_key_create(name.encode(), credit, rpm, expiry, out)
        self.assertGreater(result, 0)
        return result, out.value

    def output(self, name="store_list", keyid=None):
        buf = ctypes.create_string_buffer(200000)
        args = (buf, len(buf)) if keyid is None else (keyid, buf, len(buf))
        size = getattr(self.lib, name)(*args)
        self.assertGreaterEqual(size, 0)
        return json.loads(buf.raw[:size])

    def usage(self, keyid):
        return self.output("store_usage_key", keyid)

    def charge(self, keyid, request=1, known=1, tokens=(0, 0, 0, 0), rates=(0, 0, 0, 0), flat=0):
        ac = AC()
        ac[KEY], ac[KNOWN], ac[REQUEST] = keyid, known, request
        ac[FLAT] = flat
        for i in range(4):
            ac[INPUT + i], ac[IN_RATE + i] = tokens[i], rates[i]
        self.assertEqual(self.lib.store_charge(ctypes.byref(ac)), 0)
        return ac

    def test_key_secrecy_permissions_and_utf8_json(self):
        name = '测试"\\\nname'
        keyid, key = self.create(name)
        self.assertEqual(len(key), 67)
        self.assertTrue(key.startswith(b"ag_"))
        self.assertEqual(self.lib.store_auth(key, len(key)), keyid)
        raw = (self.state / "journal.bin").read_bytes()
        self.assertNotIn(key, raw)
        self.assertIn(hashlib.sha256(key).digest(), raw)
        self.assertEqual(stat.S_IMODE(self.state.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE((self.state / "journal.bin").stat().st_mode), 0o600)
        listed = self.output()
        self.assertEqual(listed[0]["name"], name)
        self.assertNotIn("hash", listed[0])
        self.assertEqual(self.usage(keyid)["requests"], 1)

    def test_revocation_expiry_rpm_and_credit(self):
        keyid, key = self.create(rpm=1)
        self.assertEqual(self.lib.store_auth(key, len(key)), keyid)
        self.assertEqual(self.lib.store_auth(key, len(key)), -11)
        self.assertEqual(self.lib.store_key_revoke(keyid), 0)
        self.assertEqual(self.lib.store_auth(key, len(key)), -13)
        self.assertEqual(self.lib.store_key_revoke(keyid), 0)
        _, expired = self.create("expired", expiry=int(time.time()) - 1)
        self.assertEqual(self.lib.store_auth(expired, len(expired)), -13)
        self.assertEqual(self.lib.store_credit(keyid, 7), 0)
        self.assertEqual(self.usage(keyid)["balance_micro_usd"], 1000007)

    def test_four_token_classes_single_ceiling_and_idempotency(self):
        keyid, _ = self.create()
        ac = self.charge(keyid, tokens=(3, 5, 7, 11), rates=(1300000, 2400000, 3500000, 4600000), flat=17)
        expected = (3 * 1300000 + 5 * 2400000 + 7 * 3500000 + 11 * 4600000 + 999999) // 1000000 + 17
        self.assertEqual(ac[COST], expected)
        self.assertEqual(self.lib.store_charge(ctypes.byref(ac)), 0)
        usage = self.usage(keyid)
        self.assertEqual(usage["charged_micro_usd"], expected)
        self.assertEqual([usage[k] for k in ("input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens")], [3, 5, 7, 11])
        ac[INPUT] += 1
        self.assertEqual(self.lib.store_charge(ctypes.byref(ac)), -17)
        fractional = self.charge(keyid, request=2, tokens=(1, 1, 1, 1), rates=(1, 1, 1, 1))
        self.assertEqual(fractional[COST], 1)
        wide = self.charge(keyid, request=3, tokens=(10**12, 0, 0, 0), rates=(10**9, 0, 0, 0))
        self.assertEqual(wide[COST], 10**15)

    def test_unknown_usage_pending_then_settlement(self):
        keyid, _ = self.create()
        ac = self.charge(keyid, request=55, known=0)
        self.assertEqual(ac[COST], -1)
        self.assertEqual(self.lib.store_charge(ctypes.byref(ac)), 0)
        usage = self.usage(keyid)
        self.assertEqual(usage["pending"], 1)
        self.assertEqual(usage["charged_micro_usd"], 0)
        ac[KNOWN], ac[INPUT], ac[IN_RATE] = 1, 100, 2000000
        self.assertEqual(self.lib.store_charge(ctypes.byref(ac)), 0)
        self.assertEqual(ac[COST], 200)
        usage = self.usage(keyid)
        self.assertEqual(usage["pending"], 0)
        self.assertEqual(usage["charged_micro_usd"], 200)

    def test_soft_budget_records_debt_and_blocks_auth(self):
        keyid, key = self.create(credit=5)
        self.charge(keyid, flat=9)
        self.assertEqual(self.usage(keyid)["balance_micro_usd"], -4)
        self.assertEqual(self.lib.store_auth(key, len(key)), -122)
        self.assertEqual(self.lib.store_credit(keyid, 10), 0)
        self.assertEqual(self.lib.store_auth(key, len(key)), keyid)

    def test_identify_preserves_journal_and_ignores_balance_and_rpm(self):
        keyid, key = self.create(credit=5, rpm=1)
        journal = self.state / "journal.bin"
        before = journal.read_bytes()
        for _ in range(5):
            self.assertEqual(self.lib.store_identify(key, len(key)), keyid)
        self.assertEqual(journal.read_bytes(), before)
        self.assertEqual(self.usage(keyid)["requests"], 0)
        self.assertEqual(self.lib.store_auth(key, len(key)), keyid)
        before = journal.read_bytes()
        self.assertEqual(self.lib.store_identify(key, len(key)), keyid)
        self.assertEqual(journal.read_bytes(), before)
        self.assertEqual(self.usage(keyid)["requests"], 1)
        self.charge(keyid, flat=9)
        self.assertEqual(self.lib.store_auth(key, len(key)), -122)
        before = journal.read_bytes()
        self.assertEqual(self.lib.store_identify(key, len(key)), keyid)
        self.assertEqual(journal.read_bytes(), before)
        self.assertEqual(self.usage(keyid)["balance_micro_usd"], -4)
        self.assertEqual(self.lib.store_identify(key, len(key) - 1), -13)
        self.assertEqual(self.lib.store_identify(b"ag_" + b"0" * 64, 67), -13)
        _, expired = self.create("expired", expiry=int(time.time()) - 1)
        self.assertEqual(self.lib.store_identify(expired, len(expired)), -13)
        self.assertEqual(self.lib.store_key_revoke(keyid), 0)
        self.assertEqual(self.lib.store_identify(key, len(key)), -13)

    def test_log_preserves_pending_settlement_details_and_restart(self):
        keyid, key = self.create()
        before_time = int(time.time())
        ac = AC()
        ac[KEY], ac[REQUEST], ac[PROVIDER], ac[STATUS] = keyid, -1, 3, 503
        ac[INPUT], ac[OUTPUT], ac[CACHE_READ], ac[CACHE_WRITE], ac[REASONING] = 3, 5, 7, 11, 2
        ac[IN_RATE], ac[OUT_RATE], ac[READ_RATE], ac[WRITE_RATE], ac[FLAT] = 1300000, 2400000, 3500000, 4600000, 17
        self.assertEqual(self.lib.store_charge(ctypes.byref(ac)), 0)
        pending = self.output("store_log")
        self.assertEqual(len(pending), 1)
        event = pending[0]
        self.assertEqual(event, {
            "type": "pending", "request_id": str((1 << 64) - 1), "key_id": keyid,
            "provider": 3, "status": 503, "usage_known": False,
            "input_tokens": 3, "output_tokens": 5, "cache_read_tokens": 7,
            "cache_write_tokens": 11, "reasoning_tokens": 2,
            "input_rate": 1300000, "output_rate": 2400000,
            "cache_read_rate": 3500000, "cache_write_rate": 4600000,
            "flat_cost_micro_usd": 17, "cost_micro_usd": -1,
            "timestamp": event["timestamp"],
        })
        self.assertGreaterEqual(event["timestamp"], before_time)
        self.assertLessEqual(event["timestamp"], int(time.time()))
        self.assertEqual(self.lib.store_init(os.fsencode(self.state)), 0)
        self.assertEqual(self.output("store_log"), pending)
        ac[KNOWN], ac[STATUS] = 1, 200
        self.assertEqual(self.lib.store_charge(ctypes.byref(ac)), 0)
        self.assertEqual(ac[COST], 108)
        self.assertEqual(self.lib.store_charge(ctypes.byref(ac)), 0)
        events = self.output("store_log")
        self.assertEqual(len(events), 2)
        self.assertEqual(events[0], pending[0])
        settled = dict(pending[0], type="settled", status=200, usage_known=True, cost_micro_usd=108, timestamp=events[1]["timestamp"])
        self.assertEqual(events[1], settled)
        self.assertEqual(self.usage(keyid)["pending"], 0)
        self.assertEqual(self.usage(keyid)["charged_micro_usd"], 108)
        self.assertEqual(self.lib.store_init(os.fsencode(self.state)), 0)
        self.assertEqual(self.output("store_log"), events)
        serialized = json.dumps(events)
        self.assertNotIn(key.decode(), serialized)
        self.assertNotIn(hashlib.sha256(key).hexdigest(), serialized)
        self.assertNotIn("hash", serialized)
        small = ctypes.create_string_buffer(8)
        self.assertEqual(self.lib.store_log(small, 4), -28)
        self.assertEqual(small.raw[4:], b"\0" * 4)

    def test_log_is_empty_or_last_64_billing_events_only(self):
        self.assertEqual(self.output("store_log"), [])
        keyid, key = self.create()
        self.assertEqual(self.lib.store_auth(key, len(key)), keyid)
        self.assertEqual(self.lib.store_credit(keyid, 1), 0)
        self.assertEqual(self.lib.store_set_permissions(keyid, 1), 0)
        self.assertEqual(self.output("store_log"), [])
        for request in range(1, 71):
            self.charge(keyid, request=request, known=request % 2, flat=1)
            if request % 10 == 0:
                self.assertEqual(self.lib.store_credit(keyid, 1), 0)
        events = self.output("store_log")
        self.assertEqual(len(events), 64)
        self.assertEqual([e["request_id"] for e in events], [str(n) for n in range(7, 71)])
        self.assertEqual([e["type"] for e in events], ["settled" if n % 2 else "pending" for n in range(7, 71)])
        self.assertEqual(self.lib.store_init(os.fsencode(self.state)), 0)
        self.assertEqual(self.output("store_log"), events)
        self.assertEqual(self.usage(keyid)["pending"], 35)
        self.assertEqual(self.usage(keyid)["charged_micro_usd"], 35)

    def test_durable_intent_recovery_and_direct_settlement(self):
        keyid, _ = self.create()
        ac = AC()
        ac[KEY], ac[REQUEST], ac[PROVIDER], ac[IN_RATE] = keyid, 7001, 2, 2000000
        self.assertEqual(self.lib.store_intent(ctypes.byref(ac)), 0)
        self.assertEqual(ac[COST], -1)
        before = (self.state / "journal.bin").read_bytes()
        self.assertEqual(self.lib.store_intent(ctypes.byref(ac)), 0)
        self.assertEqual((self.state / "journal.bin").read_bytes(), before)
        self.assertEqual(self.usage(keyid)["pending"], 1)
        self.assertEqual(self.lib.store_init(os.fsencode(self.state)), 0)
        events = self.output("store_log")
        self.assertEqual(len(events), 1)
        self.assertEqual((events[0]["type"], events[0]["usage_known"], events[0]["cost_micro_usd"]), ("intent", False, -1))
        ac[KNOWN], ac[INPUT], ac[STATUS] = 1, 100, 200
        self.assertEqual(self.lib.store_charge(ctypes.byref(ac)), 0)
        self.assertEqual(ac[COST], 200)
        self.assertEqual(self.lib.store_charge(ctypes.byref(ac)), 0)
        self.assertEqual([e["type"] for e in self.output("store_log")], ["intent", "settled"])
        self.assertEqual((self.usage(keyid)["pending"], self.usage(keyid)["charged_micro_usd"]), (0, 200))
        self.assertEqual(self.lib.store_init(os.fsencode(self.state)), 0)
        self.assertEqual((self.usage(keyid)["pending"], self.usage(keyid)["charged_micro_usd"]), (0, 200))

    def test_intent_unknown_completion_does_not_double_count_pending(self):
        keyid, _ = self.create()
        ac = AC()
        ac[KEY], ac[REQUEST], ac[PROVIDER], ac[FLAT] = keyid, 7002, 1, 19
        self.assertEqual(self.lib.store_intent(ctypes.byref(ac)), 0)
        ac[STATUS] = 502
        self.assertEqual(self.lib.store_charge(ctypes.byref(ac)), 0)
        self.assertEqual(self.lib.store_charge(ctypes.byref(ac)), 0)
        events = self.output("store_log")
        self.assertEqual([e["type"] for e in events], ["intent", "pending"])
        self.assertEqual([e["status"] for e in events], [0, 502])
        self.assertEqual(self.usage(keyid)["pending"], 1)
        self.assertEqual(self.lib.store_init(os.fsencode(self.state)), 0)
        self.assertEqual(self.usage(keyid)["pending"], 1)
        ac[KNOWN] = 1
        self.assertEqual(self.lib.store_charge(ctypes.byref(ac)), 0)
        self.assertEqual([e["type"] for e in self.output("store_log")], ["intent", "pending", "settled"])
        self.assertEqual((self.usage(keyid)["pending"], self.usage(keyid)["charged_micro_usd"]), (0, 19))
        ac[KNOWN] = 0
        self.assertEqual(self.lib.store_intent(ctypes.byref(ac)), -17)
        self.assertEqual(self.lib.store_charge(ctypes.byref(ac)), -17)

    def test_intent_rejects_identity_conflicts_and_invalid_metadata(self):
        keyid, _ = self.create()
        other, _ = self.create("other")
        ac = AC()
        ac[KEY], ac[REQUEST], ac[PROVIDER] = keyid, 7003, 2
        self.assertEqual(self.lib.store_intent(ctypes.byref(ac)), 0)
        before = (self.state / "journal.bin").read_bytes()
        for index, value in [(KEY, other), (PROVIDER, 3)]:
            changed = AC.from_buffer_copy(ac)
            changed[index] = value
            self.assertEqual(self.lib.store_intent(ctypes.byref(changed)), -17)
            self.assertEqual(self.lib.store_charge(ctypes.byref(changed)), -17)
            changed[KNOWN] = 1
            self.assertEqual(self.lib.store_charge(ctypes.byref(changed)), -17)
        for index, value in [(REQUEST, 0), (PROVIDER, 0), (PROVIDER, -1), (KNOWN, 1), (INPUT, -1), (IN_RATE, -1), (FLAT, -1)]:
            changed = AC.from_buffer_copy(ac)
            changed[index] = value
            self.assertEqual(self.lib.store_intent(ctypes.byref(changed)), -22)
        self.assertEqual((self.state / "journal.bin").read_bytes(), before)

    def test_passthrough_permissions_persist_and_revoke(self):
        keyid, key = self.create()
        self.assertEqual(self.lib.store_permissions(keyid), 0)
        self.assertFalse(self.usage(keyid)["passthrough_access"])
        before = (self.state / "journal.bin").read_bytes()
        for flags in (-1, 2, 3, 1 << 62):
            self.assertEqual(self.lib.store_set_permissions(keyid, flags), -22)
        self.assertEqual((self.state / "journal.bin").read_bytes(), before)
        self.assertEqual(self.lib.store_set_permissions(keyid, 1), 0)
        self.assertEqual(self.lib.store_permissions(keyid), 1)
        self.assertTrue(self.usage(keyid)["passthrough_access"])
        self.assertEqual(self.lib.store_auth(key, len(key)), keyid)
        self.assertEqual(self.lib.store_init(os.fsencode(self.state)), 0)
        self.assertEqual(self.lib.store_permissions(keyid), 1)
        self.assertTrue(self.output()[0]["passthrough_access"])
        self.assertEqual(self.lib.store_set_permissions(keyid, 0), 0)
        self.assertEqual(self.lib.store_permissions(keyid), 0)
        self.assertEqual(self.lib.store_set_permissions(keyid, 1), 0)
        self.assertEqual(self.lib.store_key_revoke(keyid), 0)
        self.assertEqual(self.lib.store_permissions(keyid), -13)
        self.assertEqual(self.lib.store_set_permissions(keyid, 1), -13)
        self.assertEqual(self.lib.store_auth(key, len(key)), -13)
        self.assertEqual(self.lib.store_init(os.fsencode(self.state)), 0)
        self.assertEqual(self.lib.store_permissions(keyid), -13)
        self.assertFalse(self.usage(keyid)["passthrough_access"])
        self.assertEqual(self.lib.store_permissions(999), -2)
        self.assertEqual(self.lib.store_set_permissions(999, 0), -2)

    def test_model_policy_default_persistence_clear_and_revocation(self):
        keyid, _ = self.create()
        self.assertEqual(self.lib.store_models_restricted(keyid), 0)
        self.assertEqual(self.lib.store_check_model(keyid, None), 0)
        self.assertEqual(self.lib.store_check_model(keyid, b"anything"), 0)
        self.assertEqual(self.usage(keyid)["allowed_models"], [])
        self.charge(keyid, tokens=(3, 5, 7, 11), rates=(1300000, 2400000, 3500000, 4600000), flat=17)
        money = self.usage(keyid)
        names = ["alias-open", "provider/model", "namespace:model", 'quote"model', "back\\slash"]
        models = ",".join(names).encode()
        self.assertEqual(self.lib.store_set_models(keyid, models), 0)
        before = (self.state / "journal.bin").read_bytes()
        self.assertEqual(self.lib.store_set_models(keyid, models), 0)
        self.assertEqual((self.state / "journal.bin").read_bytes(), before)
        self.assertEqual(self.lib.store_models_restricted(keyid), 1)
        for model in names:
            self.assertEqual(self.lib.store_check_model(keyid, model.encode()), 0)
        for model in (None, b"", b"alias", b"ALIAS-OPEN", b"alias-open-extra", b"unlisted", b"a" * 64, "中文".encode()):
            self.assertEqual(self.lib.store_check_model(keyid, model), -13)
        self.assertEqual(self.usage(keyid)["allowed_models"], names)
        self.assertEqual(self.lib.store_init(os.fsencode(self.state)), 0)
        self.assertEqual(self.output()[0]["allowed_models"], names)
        after = self.usage(keyid)
        self.assertEqual({k: v for k, v in after.items() if k != "allowed_models"}, {k: v for k, v in money.items() if k != "allowed_models"})
        self.assertEqual(self.lib.store_set_models(keyid, b""), 0)
        self.assertEqual(self.lib.store_models_restricted(keyid), 0)
        self.assertEqual(self.lib.store_check_model(keyid, None), 0)
        self.assertEqual(self.usage(keyid)["allowed_models"], [])
        self.assertEqual(self.lib.store_init(os.fsencode(self.state)), 0)
        self.assertEqual(self.lib.store_models_restricted(keyid), 0)
        self.assertEqual(self.lib.store_key_revoke(keyid), 0)
        self.assertEqual(self.lib.store_set_models(keyid, b"alpha"), -13)
        self.assertEqual(self.lib.store_models_restricted(keyid), -13)
        self.assertEqual(self.lib.store_check_model(keyid, None), -13)
        self.assertEqual(self.lib.store_set_models(999, b"alpha"), -2)
        self.assertEqual(self.lib.store_models_restricted(999), -2)
        self.assertEqual(self.lib.store_check_model(999, b"alpha"), -2)

    def test_model_policy_boundaries_duplicates_and_invalid_ascii(self):
        keyid, _ = self.create()
        boundary = b"a" * 63 + b"," + b"b" * 63 + b"," + b"c" * 31
        self.assertEqual(len(boundary), 159)
        self.assertEqual(self.lib.store_set_models(keyid, boundary), 0)
        self.assertEqual(self.usage(keyid)["allowed_models"], boundary.decode().split(","))
        before = (self.state / "journal.bin").read_bytes()
        for invalid in (boundary + b"c", b"a" * 64, b",a", b"a,", b"a,,b", b"a,a", b"a,b,a", b"a b", b"a\tb", b"a\nb", b"a\x7fb", b"\xff", "模型".encode()):
            self.assertEqual(self.lib.store_set_models(keyid, invalid), -22, invalid)
        self.assertEqual((self.state / "journal.bin").read_bytes(), before)
        self.assertEqual(self.lib.store_set_models(keyid, b"A,a"), 0)
        self.assertEqual(self.usage(keyid)["allowed_models"], ["A", "a"])

    def test_model_policy_changes_are_visible_across_processes(self):
        keyid, _ = self.create(credit=1000)
        self.charge(keyid, flat=5)
        self.assertEqual(self.lib.store_set_models(keyid, b"alpha,beta"), 0)
        ctx = multiprocessing.get_context("fork")
        errors = ctx.Queue()
        child = ctx.Process(target=model_policy_worker, args=(str(self.libpath), str(self.state), keyid, errors))
        child.start()
        child.join(10)
        if child.is_alive():
            child.terminate()
            child.join()
            self.fail("model policy process timed out")
        self.assertEqual(child.exitcode, 0)
        self.assertIsNone(errors.get(timeout=2))
        self.assertEqual(self.lib.store_check_model(keyid, b"alpha"), -13)
        self.assertEqual(self.lib.store_check_model(keyid, b"provider/model"), 0)
        usage = self.usage(keyid)
        self.assertEqual(usage["allowed_models"], ["provider/model", "namespace:model"])
        self.assertEqual((usage["balance_micro_usd"], usage["charged_micro_usd"]), (1002, 5))

    def test_restart_and_partial_tail_recovery(self):
        keyid, key = self.create()
        self.charge(keyid, flat=19)
        journal = self.state / "journal.bin"
        before = journal.read_bytes()
        with journal.open("ab") as handle:
            handle.write(b"partial record" * 3)
        self.assertEqual(self.lib.store_init(os.fsencode(self.state)), 0)
        self.assertEqual(journal.read_bytes(), before)
        self.assertEqual(self.usage(keyid)["charged_micro_usd"], 19)
        self.assertEqual(self.lib.store_auth(key, len(key)), keyid)

    def test_complete_corruption_fails_closed(self):
        self.create()
        journal = self.state / "journal.bin"
        raw = bytearray(journal.read_bytes())
        raw[100] ^= 1
        journal.write_bytes(raw)
        self.assertEqual(self.lib.store_init(os.fsencode(self.state)), -84)
        self.assertEqual(self.lib.store_credit(1, 3), -84)
        self.assertEqual(journal.read_bytes(), raw)

    def test_concurrent_processes_preserve_all_credits_and_charges(self):
        keyid, _ = self.create()
        ctx = multiprocessing.get_context("fork")
        errors = ctx.Queue()
        workers = [ctx.Process(target=worker, args=(str(self.libpath), str(self.state), keyid, n, 10, errors)) for n in range(4)]
        for proc in workers:
            proc.start()
        for proc in workers:
            proc.join(30)
            if proc.is_alive():
                proc.terminate()
                proc.join()
                self.fail("concurrent store transaction timed out")
            self.assertEqual(proc.exitcode, 0)
        self.assertEqual([errors.get(timeout=2) for _ in workers], [None] * 4)
        usage = self.usage(keyid)
        self.assertEqual(usage["charged_micro_usd"], 40)
        self.assertEqual(usage["balance_micro_usd"], 1000080)

    def test_overflow_and_invalid_inputs_do_not_change_journal(self):
        keyid, _ = self.create(credit=(1 << 63) - 1)
        before = (self.state / "journal.bin").read_bytes()
        self.assertEqual(self.lib.store_credit(keyid, 1), -75)
        self.assertEqual(self.lib.store_credit(keyid, -1), -22)
        ac = AC()
        ac[KEY], ac[KNOWN], ac[REQUEST] = keyid, 1, 900
        ac[INPUT], ac[IN_RATE] = (1 << 63) - 1, (1 << 63) - 1
        self.assertEqual(self.lib.store_charge(ctypes.byref(ac)), -75)
        ac[INPUT] = -1
        self.assertEqual(self.lib.store_charge(ctypes.byref(ac)), -22)
        self.assertEqual((self.state / "journal.bin").read_bytes(), before)
        small = ctypes.create_string_buffer(4)
        self.assertEqual(self.lib.store_list(small, len(small)), -28)
        out = ctypes.create_string_buffer(80)
        self.assertEqual(self.lib.store_key_create(b"bad", 0, 0, 0, out), -22)
        self.assertEqual(self.lib.store_key_create(b"\xc0\xaf", 1, 0, 0, out), -22)

    def test_capacity_is_explicit_and_usage_is_scoped(self):
        for n in range(256):
            keyid, _ = self.create(f"key-{n}", credit=1)
            self.assertEqual(keyid, n + 1)
        out = ctypes.create_string_buffer(80)
        self.assertEqual(self.lib.store_key_create(b"full", 1, 0, 0, out), -28)
        self.assertEqual(self.output("store_usage")["keys"], 256)
        usage = self.usage(128)
        self.assertEqual(usage["id"], 128)
        self.assertEqual(usage["name"], "key-127")


if __name__ == "__main__":
    unittest.main(verbosity=2)
