.ifndef AIGATE_INC
.equ AIGATE_INC, 1

# JSON token: kind, raw start, raw end, next token after this subtree.
.equ JT_SIZE, 32
.equ JT_KIND, 0
.equ JT_START, 8
.equ JT_END, 16
.equ JT_NEXT, 24
.equ J_OBJECT, 1
.equ J_ARRAY, 2
.equ J_STRING, 3
.equ J_NUMBER, 4
.equ J_TRUE, 5
.equ J_FALSE, 6
.equ J_NULL, 7

# Per-request accounting. All monetary values are integer micro-USD.
.equ AC_SIZE, 128
.equ AC_KEY_ID, 0
.equ AC_INPUT, 8
.equ AC_OUTPUT, 16
.equ AC_CACHE_READ, 24
.equ AC_CACHE_WRITE, 32
.equ AC_REASONING, 40
.equ AC_INPUT_RATE, 48
.equ AC_OUTPUT_RATE, 56
.equ AC_CACHE_READ_RATE, 64
.equ AC_CACHE_WRITE_RATE, 72
.equ AC_FLAT_COST, 80
.equ AC_COST, 88
.equ AC_USAGE_KNOWN, 96
.equ AC_STATUS, 104
.equ AC_REQUEST_ID, 112
.equ AC_PROVIDER, 120

# Protocol identifiers.
.equ PROTO_PASSTHROUGH, 0
.equ PROTO_OPENAI, 1
.equ PROTO_ANTHROPIC, 2
.equ PROTO_GEMINI, 3
.equ PROTO_RESPONSES, 4

.endif
