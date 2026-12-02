# aigate 0.1.0 verification

The final integrated source passed **143 executable tests, with no failures, errors or skipped tests**, on Linux x86_64. The run completed on **2026-12-02 at 20:48 UTC+08:00**. Tests use local HTTP providers and synthetic credentials. They do not call paid model APIs.

The same 143-test suite also passed on the development workstation at **20:52 UTC+08:00**, with GNU Binutils 2.47. Its normal build passed the automatic assembler safety gate, and its executable passed the same interpreter, dynamic-dependency, unresolved-symbol and stack checks.

## Build and runtime boundary

The normal `asmr build` completed successfully with asmr 0.7.2. Source and include checks passed with asff 0.3.0, followed by format checks for both directories. The resulting executable measured **156,856 bytes**.

This size identifies the sandbox build. The workstation build is **156,944 bytes**; toolchain differences produce a different artifact, so the complete test suite was rerun there instead of assuming binary equivalence.

```text
SHA-256
06d081bb74523dd63314308f2e6ae5474b89339e72a76c842e034810ba8619eb
```

```text
Workstation SHA-256
b574671af5201d3cdc5d1e46029c8ff47b67a3ebe1dee7e2455795564875cc7b
```

`readelf` found no ELF interpreter and no required dynamic libraries. `nm -u` returned no unresolved symbols. The GNU stack segment is not executable. Runtime implementation and its SHA-256 dependency are assembly; Python and the shared objects created by module tests are verification infrastructure.

## Executed coverage

| Module | Tests | Main behavior verified |
| --- | ---: | --- |
| Complete gateway | 26 | Authentication, management, model policies, usage, concurrency, restart, safe fallback, crash intent, audit and streaming billing. |
| Gemini gateway routes | 6 | URI aliases, model authorization, native body preservation, cross-protocol conversion and native SSE. |
| Gateway credential pools | 6 | Real provider authentication, round robin, session selection, credential isolation and configuration limits. |
| HTTP | 19 | Framing, chunked transfer, header ambiguity, short writes, timeouts, WebSocket upgrades and final stream usage. |
| JSON | 8 | Strict parsing, Unicode, nesting, random differential cases and guard-page bounds. |
| Protocol adapters | 27 | Four-dialect text/tools/images, signature round trips, schema checks, usage normalization and overflow rollback. |
| SSE conversion | 10 | Bidirectional Chat/Anthropic text and tool fragments, interleaving, late usage and first-token delivery. |
| Durable store | 20 | Hashed secrets, balances, integer arithmetic, model policies, locking, replay, corruption handling and reconciliation. |
| Chat usage request | 10 | Required final-usage option, byte preservation, duplicate selectors, capacity, overlaps and ABI. |
| Upstream key pool | 11 | Deduplication, bounds, deterministic selection, fork isolation, ABI and guard pages. |
| **Total** | **143** | **All passed; zero skipped.** |

The integrated test run took 4.990 seconds in the test environment. This is test-suite execution time, not gateway throughput or latency evidence. Individual test methods include multiple cases: the JSON suite includes 1,500 randomized differential cases, and the Chat option suite includes 200 JSON renderings.

## Failure behavior exercised

The crash-recovery test waits until the upstream has received a request, confirms that its intent is already durable, and kills the gateway worker with `SIGKILL`. Restart preserves the pending request ID. The upstream receives the request once, and an administrator can settle the retained intent without resending it.

The truncated Anthropic tests send initial input/output counters and partial content, then finish HTTP chunking without the final protocol events. Both native forwarding and cross-protocol conversion retain pending accounting. Neither settles the initial, incomplete token counts. The HTTP suite extends this check to malformed events, incomplete tails, failed conversions, client disconnects, Responses completion and parallel Gemini candidates.

The OpenAI fixture sends final stream usage only when the request includes `stream_options.include_usage: true`, matching the documented API behavior. Ordinary Chat requests enable that option even when it was absent, false, null or empty; unrelated fields are preserved. Raw `/p/` requests keep the original bytes, and a stream without final usage remains pending.

Money uses checked integer arithmetic: 128-bit products and summation, one rounding operation, and checked int64 costs and balances. Tests verify idempotent settlement, conflicting repeats, cache partitions, reasoning tokens, Gemini tool-prompt tokens and debt after an in-flight request exceeds the remaining balance.

## Reproduce

From the project root, after installing the documented build tools:

```sh
asmr sync
asmr build
asff check src
asff check --no-asm include
asff format --check src
asff format --check include
python3 -m unittest discover -s tests -p 'test_*.py' -v
readelf -W -l build/aigate
readelf -W -d build/aigate
nm -u build/aigate
```

Source includes use project-relative paths so the automatic `asmr build` safety gate and standalone `asff check src` can both assemble them. Include fragments use `--no-asm` because they form part of the containing translation unit rather than standalone objects. Executable tests assemble every source with the required dependency search path, use `--fatal-warnings`, and link with `--no-undefined`. Protocol include fragments are scanned separately to stay within the checker's per-file symbol-table capacity. No broad rule suppressions are used. Generated `asmr api` inference is a local diagnostic, excluded from version control because tail-dispatch entry points can have incomplete inferred register contracts; source annotations and executable ABI tests define the interfaces.

## What these results establish

The tests establish the implemented behavior against controlled local providers and the assembly/runtime boundary. They do not establish paid-provider certification, full SDK compatibility, production capacity, real-certificate TLS deployment, or complete GoModel feature parity. Cross-protocol streaming currently covers Chat ↔ Anthropic; other supported protocols have native streaming. Budgets are soft, the journal is replayed for each transaction, and worker replacement requires a service supervisor. Exact protocol and feature boundaries are in [the comparison document](gomodel-parity.md) and [the operating guide](../README.md).
