.ifndef AIGATE_PROTOCOL_OPS_INC
.equ AIGATE_PROTOCOL_OPS_INC, 1

# Branch unless the current JSON kind in %rax is J_<kind>.
.macro p_expect_kind kind, mismatch
    cmpq $J_\kind, %rax
    jne \mismatch
.endm

# Read the current token's kind and branch on a mismatch.
.macro p_require_kind kind, mismatch
    call p_kind
    cmpq $J_\kind, %rax
    jne \mismatch
.endm

.endif
