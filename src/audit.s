.include "include/aigate.inc"
.section .text
.globl audit_request
.type audit_request,@function
# in: rdi AC, rsi model, rdx settlement result | ret: 0/-errno
# One compact JSON line, without request bodies, prompts or credentials.
audit_request:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    movq %rdi, %rbx
    movq %rsi, %r13
    movq %rdx, %r14
    leaq audit_buffer(%rip), %r12
    leaq audit_start(%rip), %rsi
    call audit_z
    movq %rax, %r12
    movq AC_REQUEST_ID(%rbx), %rdi
    movq %r12, %rsi
    call a_utoa
    addq %rax, %r12
    leaq audit_key(%rip), %rsi
    call audit_z
    movq %rax, %r12
    movq AC_KEY_ID(%rbx), %rdi
    movq %r12, %rsi
    call a_utoa
    addq %rax, %r12
    leaq audit_model(%rip), %rsi
    call audit_z
    movq %rax, %r12
    movq %r13, %rdi
    call a_strlen
    movq %rax, %rsi
    movq %r13, %rdi
    movq %r12, %rdx
    movl $1600, %ecx
    call json_escape
    testq %rax, %rax
    js .Laudit_bad_model
    addq %rax, %r12
    jmp .Laudit_after_model
.Laudit_bad_model:
    leaq audit_null(%rip), %rsi
    call audit_z
    movq %rax, %r12
.Laudit_after_model:
    leaq audit_provider(%rip), %rsi
    call audit_z
    movq %rax, %r12
    movq AC_PROVIDER(%rbx), %rdi
    movq %r12, %rsi
    call a_utoa
    addq %rax, %r12
    leaq audit_status(%rip), %rsi
    call audit_z
    movq %rax, %r12
    movq AC_STATUS(%rbx), %rdi
    movq %r12, %rsi
    call a_utoa
    addq %rax, %r12
    leaq audit_cost(%rip), %rsi
    call audit_z
    movq %rax, %r12
    testq %r14, %r14
    js .Laudit_unknown
    cmpq $0, AC_USAGE_KNOWN(%rbx)
    je .Laudit_unknown
    movq AC_COST(%rbx), %rdi
    movq %r12, %rsi
    call a_utoa
    addq %rax, %r12
    jmp .Laudit_result
.Laudit_unknown:
    leaq audit_null(%rip), %rsi
    call audit_z
    movq %rax, %r12
.Laudit_result:
    leaq audit_result_key(%rip), %rsi
    call audit_z
    movq %rax, %r12
    leaq audit_settled(%rip), %rsi
    testq %r14, %r14
    js .Laudit_error
    cmpq $0, AC_USAGE_KNOWN(%rbx)
    jne .Laudit_result_value
    leaq audit_pending(%rip), %rsi
    jmp .Laudit_result_value
.Laudit_error:
    leaq audit_failed(%rip), %rsi
.Laudit_result_value:
    call audit_z
    movq %rax, %r12
    movb $125, (%r12)
    movb $10, 1(%r12)
    addq $2, %r12
    leaq audit_buffer(%rip), %rsi
    movq %r12, %rdx
    subq %rsi, %rdx
    movl $2, %edi
    call a_write
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    ret
.size audit_request,.-audit_request

.type audit_z,@function
# Internal bounded literal append; all callers together fit the 4096-byte buffer.
audit_z:
    subq $8, %rsp
    movq %r12, %rdi
    movl $256, %edx
    call a_copy_z
    addq %r12, %rax
    addq $8, %rsp
    ret
.size audit_z,.-audit_z
.section .rodata
audit_start: .asciz "{\"request_id\":\""
audit_key: .asciz "\",\"key_id\":"
audit_model: .asciz ",\"model\":"
audit_provider: .asciz ",\"provider\":"
audit_status: .asciz ",\"status\":"
audit_cost: .asciz ",\"cost_micro_usd\":"
audit_result_key: .asciz ",\"accounting\":"
audit_null: .asciz "null"
audit_settled: .asciz "\"settled\""
audit_pending: .asciz "\"pending\""
audit_failed: .asciz "\"failed\""
.section .bss
audit_buffer: .skip 4096
.section .note.GNU-stack,"",@progbits
