.ifndef AIGATE_CONFIG_INC
.equ AIGATE_CONFIG_INC, 1
.include "gas-macros/equ.inc"
gas_equ UP_, "SIZE, 512", "NAME, 0", "PROTO, 32", "ADDR, 40", "HOST, 56", "ENV, 184", "KEY, 248"
gas_equ UP_, "PREFIX, 256", "FALLBACK, 384", "RATES, 400", "PRICE_KNOWN, 440"
gas_equ MD_, "SIZE, 256", "NAME, 0", "UP, 64", "REMOTE, 72", "RATES, 136"
.equ MAX_UPSTREAMS, 32
.equ MAX_MODELS, 128
.endif
