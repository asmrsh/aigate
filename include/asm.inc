.ifndef AIGATE_ASM_OPS_INC
.equ AIGATE_ASM_OPS_INC, 1

.include "asmr-reuse/gas-macros/gas_enum.inc"
.include "asmr-reuse/gas-macros/gas_equ.inc"
.include "asmr-reuse/gas-macros/gas_je_any.inc"
.include "asmr-reuse/gas-macros/gas_push.inc"
.include "asmr-reuse/gas-macros/gas_pop.inc"

# Set ZF when the string differs from a static token.
.macro a_eq_literal token
    leaq \token(%rip), %rsi
    call a_equal
    testq %rax, %rax
.endm

.macro a_eq_arg lhs, token
    movq \lhs, %rdi
    a_eq_literal \token
.endm

.endif
