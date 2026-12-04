.ifndef AIGATE_ASM_OPS_INC
.equ AIGATE_ASM_OPS_INC, 1

.include "asmr-reuse/gas-macros/gas_enum.inc"
.include "asmr-reuse/gas-macros/gas_equ.inc"
.include "asmr-reuse/gas-macros/gas_je_any.inc"
.include "asmr-reuse/gas-macros/gas_push.inc"
.include "asmr-reuse/gas-macros/gas_pop.inc"

# Set ZF when the string differs from a static token.
.macro a_eq_literal token, result=%rax
    leaq \token(%rip), %rsi
    call a_equal
    test \result, \result
.endm

.macro a_eq_arg lhs, token, result=%rax
    movq \lhs, %rdi
    a_eq_literal \token, \result
.endm

# Parse a strict unsigned decimal into %rax, or branch on %rdx's error status.
.macro a_require_u64 source, failure
    movq \source, %rdi
    call a_u64
    testq %rdx, %rdx
    jne \failure
.endm

# Decode a digit, guard the u64 accumulation, then advance the cursor.
# %rax holds the accumulator and %r8 holds UINT64_MAX / 10.
.macro a_u64_digit digit, digit64, cursor, failure
    subl $'0', \digit
    cmpl $9, \digit
    ja \failure
    cmpq %r8, %rax
    ja \failure
    jb 1f
    cmpl $5, \digit
    ja \failure
1:
    imulq $10, %rax, %rax
    addq \digit64, %rax
    incq \cursor
.endm

# Call with a value, a RIP-relative address and an immediate length.
.macro a_call_label target, value, label, length, length_reg=%rdx
    movq \value, %rdi
    leaq \label(%rip), %rsi
    mov $\length, \length_reg
    call \target
.endm

.macro a_emit_literal target, text:vararg
    .pushsection .rodata
.La_literal\@:
    .ascii \text
.La_literal_end\@:
    .popsection
    leaq .La_literal\@(%rip), %rdi
    movq $(.La_literal_end\@-.La_literal\@), %rsi
    call \target
.endm

# Format %rdi into a stack buffer, then pass its address and length to the writer.
.macro a_emit_uint target
    subq $24, %rsp
    movq %rsp, %rsi
    call mem_u64_to_dec
    movq %rsp, %rdi
    movq %rax, %rsi
    call \target
    addq $24, %rsp
.endm

.macro a_check_keys target, object, keys, failure
    movq \object, %rdi
    leaq \keys(%rip), %rsi
    call \target
    testq %rax, %rax
    js \failure
.endm

.endif
