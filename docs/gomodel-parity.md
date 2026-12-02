# GoModel comparison and protocol contract

`aigate` implements protocol conversion, gateway API keys, and durable usage accounting in x86_64 assembly. **Full GoModel parity is not complete.** This document distinguishes gateway behavior that is implemented here from provider behavior that can be reached through native forwarding.

The reference is [ENTERPILOT/GoModel][g-root], pinned to commit [`34635d56ef18177521df41ba4f4b445dab2b9f70`][g-pin]. Findings refer to that revision. GoModel's [registered routes][g-http], [API documentation][g-api], [administrator routes][g-admin], and [roadmap][g-roadmap] are the reference evidence; an unchecked roadmap item is not counted as an already implemented requirement.

## Reading the status

| Status | Meaning |
| --- | --- |
| Implemented | Assembly in this repository performs the behavior, with executable tests. |
| Partial | A stated subset is implemented; limits are part of the contract. |
| Native forwarding | The gateway transports the provider's request and response. The provider implements the endpoint and its semantics. |
| Missing | The corresponding GoModel capability has no implementation here. |

Native forwarding preserves body bytes, including future provider fields. It supports HTTP request/response framing, multipart and binary payloads, SSE, and WebSocket upgrades. Its permission is separate from ordinary inference access because file, batch, conversation, and realtime operations act through the configured shared upstream account. See [`http.s`](../src/http.s), [`routes.s`](../src/routes.s), and the [operating instructions](../README.md).

## 1. Protocol access

| GoModel capability | `aigate` status and behavior | Evidence |
| --- | --- | --- |
| OpenAI Chat and Anthropic Messages ingress | **Partial.** Native access plus bidirectional conversion of the supported messages, tools, images, and streamed events described below. | [Reference API][g-api]; [`protocol.s`](../src/protocol.s), [`protocol_sse.s`](../src/protocol_sse.s), [`sse_anthropic.s`](../src/sse_anthropic.s). |
| OpenAI Responses | **Partial.** Native access and non-streaming conversion of text, function calls/results, and input images. Stateful lifecycle semantics are not recreated by the adapter. | [Reference API][g-api]; [`test_protocol.py`](../tests/test_protocol.py). |
| Gemini provider | **Partial.** Native URI ingress plus non-streaming text, function calls/results, function declarations, and common input images. Gemini ↔ Chat preserves thought signatures and their part boundaries; other destinations reject those signatures. | [`protocol_gemini.inc`](../include/protocol_gemini.inc), [`test_gateway_gemini.py`](../tests/test_gateway_gemini.py). Gemini-native ingress and translation remain unchecked in the pinned GoModel [roadmap][g-roadmap]; they must not be described as a completed GoModel ingress feature. |
| Embeddings, speech, transcription, translation, image generation/editing, token counting | **Native forwarding.** Requests reach a matching upstream. There is no cross-provider media transformation, local tokenizer, audio-duration meter, or image-generation implementation. | [Reference routes][g-http]; [`routes.s`](../src/routes.s), [`test_gateway.py`](../tests/test_gateway.py). |
| Files, batches, conversations, Responses lifecycle | **Native forwarding.** Creation, retrieval, cancellation, deletion, and provider-specific operations remain upstream operations. No persistent cross-provider object-ID mapping or local conversation store exists. | [Reference API][g-api]; [`http.s`](../src/http.s). |
| Realtime and other WebSocket endpoints | **Native forwarding.** A validated upgrade becomes a bidirectional byte tunnel. WebSocket event contents are not translated or metered for token usage. | [Reference routes][g-http]; [`test_http.py`](../tests/test_http.py). |
| Model discovery | **Partial.** `/v1/models` lists configured aliases filtered by the caller's model allowlist. Provider model-catalog discovery and capability metadata are not implemented. | [`routes.s`](../src/routes.s); [reference API][g-api]. |
| Provider-native passthrough | **Implemented transport.** `/p/NAME/...` selects a configured upstream; other resource paths use the configured default. An explicit key permission is required. Provider support still determines whether an endpoint works. | [`routes.s`](../src/routes.s), [`http.s`](../src/http.s). |
| TLS and DNS | **External dependency.** The assembly executable opens numeric IPv4 HTTP sockets. A separate TLS client proxy must verify the upstream certificate and hostname. | [Deployment example](../deploy/stunnel.conf.example); [`config.s`](../src/config.s). |
| MCP proxy, tool catalog, OAuth connection management | **Missing.** A raw HTTP route does not implement an MCP gateway or its management lifecycle. | GoModel [MCP route registration][g-http] and [administrator endpoints][g-admin]. |

### Tested conversion matrix

The table applies to explicit cross-protocol conversion. A same-protocol request uses native forwarding. `T` means non-streaming text requests and responses; `F` means function definitions, calls and results; `I` means supported input images; `S` means streamed text and tool arguments.

| From / to | OpenAI Chat | Anthropic Messages | OpenAI Responses | Gemini |
| --- | --- | --- | --- | --- |
| OpenAI Chat | Native | T, F, I, S | T, F, I | T, F, I |
| Anthropic Messages | T, F, I, S | Native | T, F, I through Chat | T, F, I through Chat |
| OpenAI Responses | T, F, I | T, F, I through Chat | Native | T, F, I through Chat |
| Gemini | T, F, I | T, F, I through Chat | T, F, I through Chat | Native |

[`test_protocol.py`](../tests/test_protocol.py) exercises every source/target pair with text, tool loops and a common input image. These are tested intersections, not permission to discard provider-specific fields: signed Gemini parts and explicit Gemini URI MIME metadata require the Gemini ↔ Chat extension below. [`test_sse.py`](../tests/test_sse.py) exercises both streaming directions, interleaved parallel tools, UTF-8 argument fragments, late usage, first-token delivery before upstream completion, and real HTTP chunk fragmentation. These tests use local provider fixtures; they are not certification against paid production accounts.

Gemini ingress accepts `/v1beta/models/MODEL:generateContent` and `/v1/models/MODEL:generateContent`, with native `:streamGenerateContent` forwarding. The router resolves the public model alias from the URI and injects the selected model only for conversion to another dialect. Native request body bytes stay unchanged. A generated Gemini target body omits `model`; the model is carried in the upstream URI. [`test_gateway_gemini.py`](../tests/test_gateway_gemini.py) covers these routes, alias policy, native streaming, malformed paths, and cross-protocol streaming rejection.

### Conversion boundaries

**Text and options.** Supported requests carry model selection, conversation roles, text strings or supported text blocks, maximum output tokens, temperature and top-p. Stop sequences are mapped for Chat, Anthropic and Gemini. Responses conversion rejects stop sequences. Conversion to Anthropic requires an explicit token limit. Anthropic and Gemini system instructions must precede ordinary messages when supplied through Chat. Unsupported fields return an error instead of being removed.

**Tools.** All four non-streaming adapters preserve function names, call IDs, JSON parameters, argument objects/strings, and basic tool results. Gemini `functionDeclarations`, `functionCall` and `functionResponse` are mapped explicitly. Results with IDs must match an outstanding call's ID and name. Without an ID, a result must match exactly one outstanding call by name; ambiguous same-name parallel calls are rejected. Adjacent Chat tool results become one Gemini response-parts group. Gemini result objects are represented as JSON strings in Chat; ordinary Chat tool text becomes a Gemini `response.result` value.

Basic `auto`, `none`, and required/any selection modes are mapped where the target has the corresponding mode. Standard Chat schemas use Gemini `parametersJsonSchema`. Gemini `parameters` schemas normalize uppercase type enums only at schema nodes, including nested `properties`, `items`, `anyOf` and object-valued `additionalProperties`. The adapter rejects unsupported `nullable`/`propertyOrdering` semantics and string-valued numeric bounds. It does not rewrite user property names or values inside `enum` and `default`. Named tool choices, strict-schema flags, provider-hosted tools, asynchronous Gemini function-response scheduling/media, and Anthropic `tool_result.is_error:true` are unsupported. User messages mixing tool results with ordinary text blocks also require native forwarding.

**Images.** Input-image conversion supports common URLs and base64 data URLs across all four dialects. Gemini `inlineData` retains the image MIME type and base64 bytes; `fileData` retains the file URI and any explicit MIME type. Explicit Gemini file MIME metadata uses the Chat image block's `extra_content.google.mime_type` extension and is rejected by destinations without a corresponding representation. Image detail is retained between Chat and Responses; a detail setting that Anthropic or Gemini cannot represent causes rejection. Document blocks, audio/video blocks, function-result media, and generated-image response conversion are not implemented.

**Gemini thought signatures.** Tool calls use Google's `extra_content.google.thought_signature` container. A missing native call ID receives a synthetic Chat ID and an `id_absent` marker, allowing a Gemini replay to restore the original absence of that ID. Signed request text/image blocks retain their own signature. A signed text response keeps ordinary Chat `message.content` as a string and stores its exact original text parts under `message.extra_content.google.text_parts`; replay verifies that the visible text still matches before restoring those parts. Editing the visible text without updating its signed parts causes rejection. A text part after a function-call part, explicit `thought:true` content, unsupported part metadata, and translation of signatures into Anthropic/Responses are rejected. This preserves signatures without pretending that other protocols understand them. The shape and position requirements follow Google's [Part/FunctionCall definitions][google-content] and [thought-signature guidance][google-thoughts].

**Responses and output metadata.** Response IDs, model names, finish state, text and function calls are mapped into the destination envelope. One ordinary output message and multiple function-call items are supported. Multiple Chat choices, multiple Responses output messages, nonempty text annotations/logprobs, refusal payloads, reasoning output items, and provider-specific signatures are not silently discarded. They require a native route or result in `unsupported_conversion`. Stateful request fields such as `previous_response_id` are not synthesized by the adapter.

**Streaming.** Cross-protocol streaming is limited to Chat ↔ Anthropic. `stream:true` is preserved; Anthropic-bound requests omit Chat's validated `stream_options.include_usage`, while Chat-bound requests request a final usage event. Text deltas and tool argument fragments are delivered incrementally. Tool JSON is accumulated and validated before a successful end marker. Both directions support up to 64 tools with 64 KiB of argument fragments per tool; Anthropic conversion tracks up to 128 content-block indices and supports interleaved open blocks. A missing final event, malformed argument object, unsupported thinking/signature block, or capacity error terminates conversion with an error. Other protocol pairs reject `stream:true`; matching native SSE remains available.

Ordinary same-protocol Chat streams also enable `stream_options.include_usage` before transmission, preserving unrelated fields. Explicit `/p/` and other raw routes keep their original bodies; without requested final usage, their accounting remains pending. Protocol completion is checked separately from HTTP framing, so a clean chunked EOF after partial counters cannot settle a request.

**General bounds.** Inspected JSON is limited to 1 MiB, 32,768 tokens and the JSON parser's nesting limit. Output capacity is explicit. Duplicate recognized members in translated objects are rejected. Unknown semantic fields return `-95`; malformed data returns `-22`; insufficient output capacity returns `-28`. Partial output must be discarded when a conversion call fails.

## 2. API keys and access control

| GoModel capability | `aigate` status and behavior | Evidence |
| --- | --- | --- |
| Managed gateway secrets | **Implemented.** Generate 32 random bytes, show the plaintext secret once, and persist a SHA-256 digest. Key listing excludes secrets and hashes. | GoModel [token generation][g-token]; [`store.s`](../src/store.s), [`test_store.py`](../tests/test_store.py). |
| Creation, expiry and deactivation | **Implemented.** CLI and administrator HTTP API create keys, enforce expiry, and persist revocation. | GoModel [managed-key service][g-keys]; [`routes.s`](../src/routes.s). |
| Passthrough and administrator access | **Partial.** Each client key has a passthrough permission. An independent administrator token protects management operations. There is no per-key dashboard access or delegated administration. | GoModel [administrator routes][g-admin]; [`test_gateway.py`](../tests/test_gateway.py). |
| Per-key rate and spending controls | **Partial.** Per-key fixed-minute RPM and a durable prepaid balance/debt ledger. No per-model token quota, nested user-path policy, or organization budget hierarchy. | [`store.s`](../src/store.s), [`test_store.py`](../tests/test_store.py). |
| Allowed-model lists, labels, users/teams | **Partial.** Per-key model allowlists persist in the journal, check public aliases before rewriting, and filter model listings. Restricted keys cannot use opaque raw passthrough. Labels, delegated users/teams and a tenant hierarchy are not implemented. | GoModel [key policy types][g-keytypes]; [`store.s`](../src/store.s), [`test_gateway.py`](../tests/test_gateway.py), [`test_gateway_gemini.py`](../tests/test_gateway_gemini.py). |
| Multiple upstream keys and rotation | **Implemented with bounded pools.** Up to 16 distinct environment credentials per upstream, per-worker round robin, and deterministic selection from a consistent session/conversation header. Gateway credentials are excluded from the selection seed. There is no distributed session store or dynamic pool reload. | GoModel [key rotation][g-rotation]; [`upstream_keys.s`](../src/upstream_keys.s), [`test_gateway_keys.py`](../tests/test_gateway_keys.py). |
| Dynamic provider/key management and external secret stores | **Missing.** Configuration is loaded at startup; upstream secrets are not edited through a dashboard. | [Reference administrator routes][g-admin] and [commercial roadmap][g-roadmap]. |

## 3. Usage, billing and management

| GoModel capability | `aigate` status and behavior | Evidence |
| --- | --- | --- |
| Usage extraction | **Implemented for four schemas.** Chat, Responses, Anthropic and Gemini counters are normalized, including incremental SSE snapshots. | [`usage_extract` in protocol.s](../src/protocol.s), [`test_protocol.py`](../tests/test_protocol.py). |
| Stream accounting completeness | **Implemented.** Settlement requires normal transport completion, a protocol-specific terminal event, and final usage. Truncated or malformed streams retain partial counters as pending; HTTP EOF alone does not settle them. | [`http.s`](../src/http.s), [`test_http.py`](../tests/test_http.py), [`test_gateway.py`](../tests/test_gateway.py). |
| Ordinary input/output and cache prices | **Implemented with four configurable rates.** Ordinary input, output, cache reads and cache writes have separate integer rates; a flat per-request fee is supported. | [`store.s`](../src/store.s), [billing formula](../README.md#accounting-semantics). |
| Reasoning, audio, images and provider-specific rates | **Partial.** Reasoning is counted once within output. There is no separate reasoning rate, audio token/duration rate, per-image rate, cache-write TTL tier, long-context tier, or provider-reported monetary-cost override. | GoModel [cost engine][g-cost] and [cost documentation][g-costdoc]. |
| Unknown usage/pricing | **Implemented explicit pending state.** Missing usage or prices are recorded for later settlement rather than represented as a known free request. | [`store.s`](../src/store.s), [`test_gateway.py`](../tests/test_gateway.py). |
| Durable ledger and reconciliation | **Implemented.** Locked, checksummed, fsynced journal; an intent is durable before the first upstream request byte; random request IDs; price snapshots; idempotent settlement; conflicting settlement is rejected. Restart retains uncertain requests without replay. | [`store.s`](../src/store.s), [`test_store.py`](../tests/test_store.py), [`test_gateway.py`](../tests/test_gateway.py). |
| Budgets | **Partial.** Credit is checked before an upstream attempt; in-flight requests may overspend and create debt. This is a soft balance limit, not a preauthorization reservation or hard token ceiling. | [`store.s`](../src/store.s), [accounting semantics](../README.md#accounting-semantics). |
| Usage/admin views | **Partial.** CLI, own-key `/v1/usage`, administrator totals, and the latest 64 accounting events are available. Full history remains in the journal. | [`routes.s`](../src/routes.s), [`test_gateway.py`](../tests/test_gateway.py). |
| Markups, invoice exports, customer chargeback and retrospective repricing | **Missing.** Configured rates determine this ledger's charges; separate upstream-cost and customer-billed-cost models are not implemented. | GoModel [billing calculation][g-billing] and [cost documentation][g-costdoc]. |
| Dashboard charts, SQL storage and analytic queries | **Missing.** No browser dashboard or relational analytics store exists. | GoModel [administrator API][g-admindoc]. |

Billing uses the original provider usage before response conversion. OpenAI/Responses cached input is subtracted from ordinary input; Anthropic reports ordinary input separately from cache usage. Gemini ordinary input is `promptTokenCount - cachedContentTokenCount + toolUsePromptTokenCount`; candidate and thought counts are combined into output exactly once. A later counter snapshot replaces the corresponding observed quantity; it is not added as another request. A private, bounded table tracks Gemini tool-prompt snapshots separately for each accounting-record address. Updates commit only after validation, a fresh record resets the auxiliary history, and exhausted state capacity returns an error rather than guessing. Interleaved records, partial snapshots, reset and overflow rollback are tested. On conversion to Chat, Anthropic cache creation contributes to total prompt tokens, while the source accounting record retains its separate cache-write quantity. Chat has no standard field for that cache-write classification.

Native access to a media or resource endpoint does not imply accurate modality-specific metering. Configure prices that match the supported counter model, inspect pending records, and reconcile against provider receipts when token usage or a required pricing dimension is unavailable. WebSocket payloads and compressed provider bodies are transported without token-level interpretation.

## Remaining parity work

GoModel also contains routing workflows, response caches, guardrails/plugins, OpenTelemetry integration, model/provider discovery, and MCP administration. These are not implemented by this release. The only automatic fallback here is a configured backup after a connection failure before any request bytes have been sent; an uncertain already transmitted request is not replayed. This is narrower than GoModel's routing and retry system. See the pinned [README][g-readme] and [roadmap][g-roadmap].

Parity would require more than adding route names: provider resource ownership, policy enforcement, full modality accounting, administration and their failure behavior each need an implementation and acceptance tests. No throughput advantage, complete SDK compatibility, production readiness, or full GoModel feature equivalence is claimed by the current local test results.

## Assembly interface and verification

| Export | System V x86_64 arguments | Return |
| --- | --- | --- |
| `usage_extract` | `rdi` JSON bytes, `rsi` length, `rdx` protocol, `rcx` accounting record | `1` observed counters, `0` absent usage, `-22` invalid. Invalid updates leave accounting unchanged. |
| `proto_request`, `proto_response` | `rdi` body, `rsi` length, `rdx` source protocol, `rcx` target protocol, `r8` output, `r9` capacity | Output length or a negative error. |
| `proto_sse_reset` | `rdi` source protocol, `rsi` target protocol | `0` or a negative unsupported-pair error. |
| `proto_sse` | Same registers as `proto_request`; input is one complete SSE `data` value | Number of output SSE frame bytes, `0` if the event produces none, or a negative error. |
| `proto_sse_finished` | No arguments | `1` after a valid terminal event, otherwise `0`. |

Protocol enum values and the accounting-record layout are defined in [`include/aigate.inc`](../include/aigate.inc). Callee-saved registers are preserved. Protocol conversion uses process-local buffers and must be serialized inside one process; prefork workers provide independent state. `sse_ant_reset`, `sse_ant_event`, and `sse_ant_finished` are the Anthropic-side dispatch helpers.

Run the complete executable test suite from the repository root:

```sh
python3 -m unittest discover -s tests -p 'test_*.py' -v
```

Protocol code and its included fragments are checked separately so `asff`'s per-file symbol-table limit does not hide later functions:

```sh
asff check src
asff check --no-asm include
```

The protocol modules pass without broad rule suppressions. Explicit register-save sequences make the ABI checks visible to the scanner. `protocol_data.inc` and `protocol_gemini.inc` remain part of the same assembly translation unit as `protocol.s`; they add no dynamic dependency or public ABI. The runtime uses assembly and Linux system calls; Python and shared-library loading are test infrastructure only.

[g-root]: https://github.com/ENTERPILOT/GoModel
[g-pin]: https://github.com/ENTERPILOT/GoModel/tree/34635d56ef18177521df41ba4f4b445dab2b9f70
[g-readme]: https://github.com/ENTERPILOT/GoModel/blob/34635d56ef18177521df41ba4f4b445dab2b9f70/README.md
[g-http]: https://github.com/ENTERPILOT/GoModel/blob/34635d56ef18177521df41ba4f4b445dab2b9f70/internal/server/http.go
[g-api]: https://github.com/ENTERPILOT/GoModel/blob/34635d56ef18177521df41ba4f4b445dab2b9f70/docs/advanced/api-endpoints.mdx
[g-admin]: https://github.com/ENTERPILOT/GoModel/blob/34635d56ef18177521df41ba4f4b445dab2b9f70/internal/admin/routes.go
[g-admindoc]: https://github.com/ENTERPILOT/GoModel/blob/34635d56ef18177521df41ba4f4b445dab2b9f70/docs/advanced/admin-endpoints.mdx
[g-token]: https://github.com/ENTERPILOT/GoModel/blob/34635d56ef18177521df41ba4f4b445dab2b9f70/internal/authkeys/token.go
[g-keys]: https://github.com/ENTERPILOT/GoModel/blob/34635d56ef18177521df41ba4f4b445dab2b9f70/internal/authkeys/service.go
[g-keytypes]: https://github.com/ENTERPILOT/GoModel/blob/34635d56ef18177521df41ba4f4b445dab2b9f70/internal/authkeys/types.go
[g-cost]: https://github.com/ENTERPILOT/GoModel/blob/34635d56ef18177521df41ba4f4b445dab2b9f70/internal/usage/cost.go
[g-billing]: https://github.com/ENTERPILOT/GoModel/blob/34635d56ef18177521df41ba4f4b445dab2b9f70/internal/usage/billing.go
[g-costdoc]: https://github.com/ENTERPILOT/GoModel/blob/34635d56ef18177521df41ba4f4b445dab2b9f70/docs/features/cost-tracking.mdx
[g-rotation]: https://github.com/ENTERPILOT/GoModel/blob/34635d56ef18177521df41ba4f4b445dab2b9f70/docs/providers/key-rotation.mdx
[g-roadmap]: https://github.com/ENTERPILOT/GoModel/blob/34635d56ef18177521df41ba4f4b445dab2b9f70/docs/about/roadmap.mdx
[google-content]: https://github.com/googleapis/googleapis/blob/master/google/ai/generativelanguage/v1beta/content.proto
[google-thoughts]: https://ai.google.dev/gemini-api/docs/thought-signatures
