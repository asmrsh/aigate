.ifndef AIGATE_INC
.equ AIGATE_INC, 1
.include "gas-macros/equ.inc"

# JSON token: kind, raw start, raw end, next token after this subtree.
gas_equ JT_, "SIZE, 32", "KIND, 0", "START, 8", "END, 16", "NEXT, 24"
gas_enum J_, 1, OBJECT, ARRAY, STRING, NUMBER, TRUE, FALSE, NULL

# Per-request accounting. All monetary values are integer micro-USD.
gas_equ AC_, "SIZE, 128", "KEY_ID, 0", "INPUT, 8", "OUTPUT, 16", "CACHE_READ, 24", "CACHE_WRITE, 32"
gas_equ AC_, "REASONING, 40", "INPUT_RATE, 48", "OUTPUT_RATE, 56", "CACHE_READ_RATE, 64"
gas_equ AC_, "CACHE_WRITE_RATE, 72", "FLAT_COST, 80", "COST, 88", "USAGE_KNOWN, 96", "STATUS, 104"
.equ AC_REQUEST_ID, 112
.equ AC_PROVIDER, 120

# Protocol identifiers.
gas_enum PROTO_, 0, PASSTHROUGH, OPENAI, ANTHROPIC, GEMINI, RESPONSES

.endif
