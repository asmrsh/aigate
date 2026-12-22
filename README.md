# aigate

<!-- readmeter:views -->
![README](https://github.com/LIghtJUNction/gh-readmeter/releases/download/portfolio-readmeters/repo-1480744419.gif)![README views (estimated)](https://img.shields.io/github/downloads/LIghtJUNction/gh-readmeter/portfolio-readmeters/repo-1480744419.gif.svg?label=README+%E6%9F%A5%E7%9C%8B%E6%AC%A1%E6%95%B0%EF%BC%88%E4%BC%B0%E7%AE%97%EF%BC%89&style=flat-square&labelColor=24292f&color=087f70&displayAssetName=false)
<!-- /readmeter:views -->

An AI gateway written in x86_64 GNU assembly: protocol adapters, API keys, and durable billing. The executable uses Linux system calls directly and has no libc, interpreter, dynamic-library dependency, or subprocess transport.

HTTPS is an explicit deployment boundary. A separate TLS proxy handles certificate verification and encryption; `aigate` connects to its local HTTP listeners. The gateway itself handles authentication, routing, protocol conversion, streaming, usage extraction, and accounting.

## Arch Linux (AUR)

[`aigate-bin`](https://aur.archlinux.org/packages/aigate-bin) installs the published x86_64 release on Arch Linux:

```sh
yay -S aigate-bin
# or
paru -S aigate-bin
```

## Build and run

Requirements: Linux x86_64, GNU binutils, Python 3.11 or later, and [ASMR](https://github.com/asmrsh/asmr) 0.10 or later.

```sh
asmr sync
asmr build
./build/aigate --version
./build/aigate key create state demo 10000000 60
```

The last command creates a key with **10 USD** credit and **60 requests per minute**. It prints the secret once. Keep that result private; the state directory contains only the key's SHA-256 digest.

Copy `aigate.conf.example` to `aigate.conf`, configure the upstreams you use, and set their credential environment variables. Remove unused upstream lines: a declared credential environment variable must exist and must be nonempty. The administrator token must be at least 32 bytes; omit `admin_env` to disable the HTTP management API.

```sh
./build/aigate serve aigate.conf
```

The default listen address is `127.0.0.1:8080`. `GET /healthz` reports readiness. The sample [outbound stunnel configuration](deploy/stunnel.conf.example) creates local TLS client listeners for OpenAI, Anthropic, and Gemini. The separate [ingress configuration](deploy/stunnel-ingress.conf.example) terminates client HTTPS on port 8443; supply your own certificate and private key before starting it. The system CA bundle path in the outbound example is distribution-specific. These are deployment templates; the repository does not start or install a TLS service for you.

## Protocols and routing

The gateway routes requests as follows:

| Path | Behavior |
| --- | --- |
| Explicit inference APIs, such as `/v1/chat/completions` | Authenticate, find a configured model alias, choose its upstream, rewrite the model name if configured, adapt the protocol when needed, and bill the observed usage. |
| `/p/NAME/...` | Select the named upstream and preserve the HTTP body bytes. Requires the key's explicit passthrough permission. |
| Other provider/resource paths | Use the default upstream with the same passthrough permission requirement and preserve the body. |

The default inference capability covers POST requests to Chat, Messages, Responses, Gemini generation, embeddings, token-counting, audio speech/transcriptions/translations, and image generations/edits. Resource-management and lifecycle operations, including files, batches, conversations and realtime, use the explicitly authorized passthrough path. This permission grants access through a shared upstream credential: enable it only for clients allowed to use that upstream's resource APIs.

Native HTTP forwarding supports JSON, multipart/binary bodies, chunked transfer coding, SSE, and WebSocket upgrades. It preserves provider-specific payload fields. It does not synthesize support that an upstream provider lacks.

Non-streaming text request/response conversion covers OpenAI Chat, Anthropic Messages, OpenAI Responses, and Gemini, including function definitions/calls/results and common input images across all four dialects. Gemini ↔ Chat also preserves supported thought signatures and their original part boundaries through explicit metadata. Other destinations reject signed content they cannot represent. See [the protocol matrix](docs/gomodel-parity.md) for exact tested intersections, streaming directions, and rejected features. Unsupported cross-protocol semantics return a structured `unsupported_conversion` error; a matching native provider can retain provider-specific semantics.

An OpenAI upstream natively accepts both Chat and Responses paths. A channel configured with protocol `responses` requests conversion to its Responses interface. Gemini outbound paths include the selected model name, while the Gemini request body omits the `model` field.

Gemini clients can use `POST /v1beta/models/ALIAS:generateContent` or the `/v1/models/` equivalent. The URI alias selects the upstream and is checked against the caller's model allowlist. A matching Gemini upstream receives the original body bytes and a rewritten model URI; another protocol receives a translated request. Native `:streamGenerateContent` and `:streamGenerateContent?alt=sse` are supported. Cross-protocol Gemini streaming is rejected before sending a request. These explicit routes reject body-level `model` or `stream` fields because the URI already specifies both choices. Authenticate with a header, such as `x-goog-api-key`; query-string credentials are not accepted by these routes.

The gateway never forwards the caller's gateway Bearer token, `x-api-key`, or `x-goog-api-key` as an upstream credential. It injects the selected provider credential and removes hop-by-hop and proxy-authentication headers.

For an ordinary OpenAI Chat streaming request, the gateway enables `stream_options.include_usage` so the provider returns the final counters needed for billing. It retains unrelated stream options and rejects duplicate or malformed option selectors. The final usage chunk is forwarded to the client and can have `choices: []`; stream consumers must handle that standard event. Explicit raw passthrough remains byte-preserving; clients using that path must request final usage themselves or reconcile pending accounting.

## Configuration

Configuration consists of whitespace-separated directives. Blank lines and lines starting with `#` are ignored. Values cannot contain spaces. Declare an upstream before referring to it from another directive.

| Directive | Meaning |
| --- | --- |
| `listen IPV4 PORT` | Listen address; default `127.0.0.1 8080`. |
| `state DIRECTORY` | Persistent key and accounting directory; relative to the process working directory. |
| `workers N` | Fixed prefork workers, 1–64; default 4. |
| `timeout SECONDS` | Socket read/write timeout, 1–3600; default 60. |
| `admin_env ENV_NAME` | Administrator token environment variable; omitted means no HTTP management API. |
| `upstream NAME PROTOCOL IPV4 PORT HTTP_HOST KEY_ENV PREFIX` | Provider endpoint. Protocol is `openai`, `anthropic`, `gemini`, or `responses`. The address is normally a local TLS proxy. Use exactly `-` for no key or no prefix. |
| `credential NAME ENV_NAME` | Append another environment credential to that upstream's key pool. Up to 16 distinct secrets; duplicate values are ignored. |
| `default NAME` | Default upstream. |
| `price NAME INPUT OUTPUT CACHE_READ CACHE_WRITE FLAT` | Default prices for one upstream. |
| `model ALIAS UPSTREAM REMOTE_MODEL INPUT OUTPUT CACHE_READ CACHE_WRITE FLAT` | Model alias, provider selection, and model-specific prices. |
| `fallback PRIMARY BACKUP` | Attempt the backup only if no request bytes were sent to the primary. |

The HTTP Host value is separate from the numeric socket address. For example, a local listener at `127.0.0.1:18081` can establish TLS to `api.openai.com:443` while forwarding `Host: api.openai.com`.

Each upstream can have a credential pool. Requests without a session identifier use round-robin selection within each worker. A consistent `x-session-id` or `x-conversation-id` selects a stable key within the current pool, which helps preserve provider prompt-cache locality. Conflicting, empty, or oversized session headers fall back to round robin. Gateway API keys are not used as routing seeds. Changing the pool can change the selected key; this is not a cross-deployment session store.

All token rates are **integer micro-USD per one million tokens**. Flat fees and balances are **integer micro-USD**, with `1 USD = 1,000,000 micro-USD`. Configure prices from the provider's current API documentation; this repository does not ship a claim of current vendor prices.

For a local test provider only, a complete illustrative model line is:

```text
model demo local demo-upstream-model 1000000 2000000 100000 1250000 0
```

Here ordinary input is 1 USD per million tokens, output 2 USD, cache reads 0.10 USD, and cache writes 1.25 USD. These are test values. A model-specific price takes precedence over the upstream default. Native passthrough deliberately does not inspect or rewrite the model field and uses the upstream default price.

## API key management

The CLI works with the same durable state as the server:

```sh
./build/aigate key list state
./build/aigate key credit state 1 5000000
./build/aigate key permissions state 1 1
./build/aigate key models state 1 'demo,another-model'
./build/aigate key revoke state 1
./build/aigate usage state
```

`permissions ... 1` enables raw provider passthrough; `0` disables it. `models` sets a comma-separated model allowlist; an empty string removes the restriction. The allowlist matches the public model name before alias rewriting and filters `/v1/models`. A restricted key cannot use raw passthrough or a request without a model, so an opaque body or provider-specific path cannot bypass the policy. `key create` optionally accepts an expiry as a Unix timestamp after the RPM argument. RPM `0` and expiry `0` mean no limit and no expiry respectively. Revocation and model policies are persistent.

The HTTP management API requires `Authorization: Bearer` with the independent administrator token:

| Method | Path | Body/result |
| --- | --- | --- |
| GET | `/admin/keys` | Key metadata, balances and permissions; no plaintext secrets or hashes. |
| POST | `/admin/keys` | `name`, `credit_micro_usd`, optional `rpm_limit` and `expires_at`; returns `id` and the one-time plaintext `key`. |
| POST | `/admin/keys/ID/credit` | `amount_micro_usd`. |
| POST | `/admin/keys/ID/revoke` | Revokes the key. |
| POST | `/admin/keys/ID/permissions` | `flags`: `0` or `1`. |
| POST | `/admin/keys/ID/models` | `allowed_models`: an array of model names, or a comma-separated string. An empty array/string removes the restriction. |
| GET | `/admin/usage` | Accounting totals for all keys. |
| GET | `/admin/usage/log` | Latest 64 accounting events, including pending and settled records. |
| POST | `/admin/usage/settle` | Complete a pending request using verified usage and prices. |

`GET /v1/usage` uses the caller's gateway key and returns only that key's usage. An exhausted key may still read its usage. This read does not consume RPM or create an authentication event. Revoked and expired keys remain invalid.

## Accounting semantics

For each upstream attempt, the gateway assigns a random request ID and records the gateway key, provider, HTTP status, normalized usage, price snapshot and cost. JSON request metadata is written as a compact JSON line to stderr with request ID, key ID, model, provider, status and accounting outcome. Prompts, request bodies and credentials are excluded.

The token charge is:

```text
ceil((input × input_rate + output × output_rate
    + cache_read × cache_read_rate + cache_write × cache_write_rate) / 1_000_000)
+ flat_cost
```

Products and their sum use 128-bit integer arithmetic. Rounding occurs once after summation. Final costs, balances and totals have checked int64 bounds. OpenAI cached input is removed from ordinary input before charging; Anthropic's ordinary input is already separate from its cache usage. Reasoning is retained as a detail of output, so it is not charged a second time. Gemini thought tokens are merged into normalized output, and its separately reported tool-use prompt tokens are added to ordinary input.

Budgets are soft: an inference request checks the current durable balance before contacting the upstream. Concurrent or already running requests can incur more than the remaining credit. Their actual known costs are recorded as debt, and subsequent inference is blocked with HTTP 402. RPM uses a per-key Unix-minute fixed window shared by all workers through the journal lock.

Missing usage or missing pricing creates a **pending** accounting event. Pending is not reported as a zero-cost completion and does not invent token counts. Pending alone does not freeze the key. Inspect the event log and reconcile it against the provider's receipt.

Streaming usage is settled only after both the HTTP transfer and the protocol's completion checks pass. The checks require Chat's `[DONE]` and final usage, Anthropic's final usage and `message_stop`, a completed Responses event with usage, or completed Gemini candidates with final usage. Interrupted streams, missing final counters, malformed events and failed conversions keep their partial counters for reconciliation but remain pending. A clean HTTP chunk terminator alone does not prove that generation completed.

To settle a pending event, send its `key_id`, string `request_id`, `provider`, `status`, token counts, four rate fields, and `flat_cost_micro_usd` to `/admin/usage/settle`. The field names are the same as those returned by `/admin/usage/log`; a supplied `cost_micro_usd` is ignored because the gateway calculates the amount. Use decimal strings for 64-bit request IDs to preserve precision in JavaScript clients. Repeating the same settlement is idempotent. Changing an already settled request's accounting returns HTTP 409.

Each journal transaction opens a separate file description, acquires `flock`, validates and replays the log, appends one record, and calls `fsync` before reporting success. After connecting to an upstream, the gateway durably writes an `intent` before sending the first request byte. Completion changes that intent to pending or settled accounting. A worker crash after upstream acceptance therefore leaves a request ID that can be reconciled, and recovery never resends the request. The directory and journal use `0700` and `0600`. Records have a SHA-256 corruption checksum. A short trailing record is truncated under the lock; a complete invalid record stops authentication and accounting. Checksums detect accidental corruption; file ownership and permissions protect access.

The latest 64-event JSON view does not delete older history. The complete history remains in `journal.bin`. Intent, pending and settlement are separate audit events and can occupy multiple positions for one request ID. Back up the state directory while the gateway is stopped, or use a filesystem snapshot that preserves a consistent journal.

## Verification

```sh
python3 -m unittest discover -s tests -p 'test_*.py' -v
```

Tests compile and execute the assembly. They use local mock upstreams and do not spend provider credits. Coverage includes JSON differential and guard-page tests, credential secrecy, integer billing, crash-tail recovery, concurrent processes, native payload preservation, header/framing ambiguity, chunked and SSE streams, WebSockets, protocol adapters and complete gateway requests.

The build is also inspected with `readelf` for an absent ELF interpreter and absent dynamic-library dependencies. A Python test driver or shared object used to exercise one module is a test fixture; the deployed gateway is a standalone static assembly executable.

The [0.1.0 verification record](docs/verification.md) reports 143 passing tests, the measured executable hash, exercised failure cases and the limits of those results.

## Current operating limits

| Resource | Limit/behavior |
| --- | --- |
| Platform | Linux x86_64, System V ABI. |
| Keys | 256 historical key IDs; revoked IDs are retained. |
| Model policy | 159 bytes total comma-separated names; each name 1–63 printable ASCII bytes. Empty entries, whitespace and duplicate names are rejected. |
| Upstreams / model aliases | 32 / 128. |
| Credentials | 16 distinct environment secrets per upstream; selection counters are local to each worker. |
| Request headers / body | 64 KiB / 16 MiB. |
| Inspected or converted JSON | 1 MiB, 32,768 tokens, nesting depth 64. Native bodies bypass JSON inspection. |
| Accounting | Full journal replay for each transaction; cost increases with history length. |
| Concurrency | Fixed prefork workers, one active connection per worker, bounded socket waits. |
| Worker failures | Exited children are reaped; the process does not replenish the worker count. A service supervisor can restart the service. |
| Retry | Safe connection fallback before request transmission. An uncertain transmitted request is not replayed. |
| TLS / DNS | Separate TLS proxy; gateway socket addresses are numeric IPv4. |

This version has not been validated against paid production provider accounts or subjected to a production load benchmark. The complete feature-by-feature GoModel comparison is maintained in [docs/gomodel-parity.md](docs/gomodel-parity.md).

## Source references

- [asmr](https://github.com/asmrsh/asmr): assembly build/package tooling.
- [asmrsh/sha256](https://github.com/asmrsh/sha256) provides `sha256_hash`. ASMR 0.10 or later restores the linked object from `asmr.reuse.lock`.
- [GoModel](https://github.com/ENTERPILOT/GoModel): functional reference; comparison uses the pinned revision recorded in the parity document.
- [stunnel authentication](https://www.stunnel.org/auth.html): TLS chain and hostname verification in client mode.
- [stunnel manual](https://www.stunnel.org/manual.html): deployment options and CA locations.

MIT license. GoModel is a functional reference; the gateway's runtime implementation is assembly source in this repository.
