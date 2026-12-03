.include "gas-macros/branch.inc"
.include "aigate.inc"
.section .bss
.balign 16
input: .skip 1048576
output: .skip 1048576
account: .skip AC_SIZE
account2: .skip AC_SIZE
selected_account: .quad 0
status: .quad 0
.section .data
out_cap: .quad 1048576

.section .text
.globl _start
.type _start,@function
_start:
    cmpq $4, (%rsp)
    jb .Lexit_bad
    movq 16(%rsp), %rax
    movzbl (%rax), %r13d
    subq $48, %r13
    movq 24(%rsp), %rax
    movzbl (%rax), %r14d
    subq $48, %r14
    movq 32(%rsp), %rax
    movzbl (%rax), %r15d
    subq $48, %r15
    cmpq $5, (%rsp)
    jb .Lread_start
    movq 40(%rsp), %rsi
    xorq %rax, %rax
.Lcap_next:
    movzbl (%rsi), %edx
    testb %dl, %dl
    jz .Lcap_done
    subq $48, %rdx
    cmpq $9, %rdx
    ja .Lexit_bad
    imulq $10, %rax, %rax
    addq %rdx, %rax
    incq %rsi
    jmp .Lcap_next
.Lcap_done:
    movq %rax, out_cap(%rip)
.Lread_start:
    xorq %r12, %r12
.Lread:
    xorq %rax, %rax
    xorq %rdi, %rdi
    leaq input(%rip), %rsi
    addq %r12, %rsi
    movq $1048576, %rdx
    subq %r12, %rdx
    syscall
    testq %rax, %rax
    js .Lexit_bad
    jz .Ldispatch
    addq %rax, %r12
    cmpq $1048576, %r12
    jb .Lread
.Ldispatch:
    leaq account(%rip), %rax
    movq %rax, selected_account(%rip)
    cmpq $0, %r13
    je .Lusage
    gas_je_any q, %r13, .Lsequence, $3, $5
    leaq input(%rip), %rdi
    movq %r12, %rsi
    movq %r14, %rdx
    movq %r15, %rcx
    leaq output(%rip), %r8
    movq out_cap(%rip), %r9
    cmpq $2, %r13
    je .Lresponse
    call proto_request
    jmp .Ltranslated
.Lresponse:
    call proto_response
    jmp .Ltranslated
.Ltranslated:
    movq %rax, status(%rip)
    movq %rax, %rbp
    leaq status(%rip), %rsi
    movq $8, %rdx
    call write_all
    testq %rbp, %rbp
    js .Lexit_ok
    leaq output(%rip), %rsi
    movq %rbp, %rdx
    call write_all
    jmp .Lexit_ok
.Lusage:
    leaq input(%rip), %rdi
    movq %r12, %rsi
    movq %r14, %rdx
    leaq account(%rip), %rcx
    call usage_extract
    call write_account
    jmp .Lexit_ok
.Lsequence:
    xorq %rbx, %rbx
.Lsequence_next:
    cmpq %r12, %rbx
    jae .Lexit_ok
    leaq input(%rip), %rbp
    cmpq $5, %r13
    jne .Lsequence_body
    movq (%rbp,%rbx), %rax
    addq $8, %rbx
    cmpq $3, %rax
    ja .Lexit_bad
    leaq account(%rip), %rdi
    testq $1, %rax
    jz .Lsequence_select
    leaq account2(%rip), %rdi
.Lsequence_select:
    movq %rdi, selected_account(%rip)
    testq $2, %rax
    jz .Lsequence_body
    xorq %rax, %rax
    movq $(AC_SIZE/8), %rcx
    rep stosq
.Lsequence_body:
    movq (%rbp,%rbx), %rsi
    addq $8, %rbx
    leaq (%rbp,%rbx), %rdi
    addq %rsi, %rbx
    cmpq %r12, %rbx
    ja .Lexit_bad
    movq %r14, %rdx
    movq selected_account(%rip), %rcx
    call usage_extract
    call write_account
    jmp .Lsequence_next
.Lexit_ok:
    xorq %rdi, %rdi
    movq $60, %rax
    syscall
.Lexit_bad:
    movq $2, %rdi
    movq $60, %rax
    syscall
.size _start,.-_start

.type write_account,@function
write_account:
    subq $8, %rsp
    movq %rax, status(%rip)
    leaq status(%rip), %rsi
    movq $8, %rdx
    call write_all
    movq selected_account(%rip), %rsi
    movq $AC_SIZE, %rdx
    call write_all
    addq $8, %rsp
    ret
.size write_account,.-write_account

.type write_all,@function
write_all:
    testq %rdx, %rdx
    jz .Lwrite_done
.Lwrite_next:
    movq $1, %rax
    movq $1, %rdi
    syscall
    cmpq $-4, %rax
    je .Lwrite_next
    testq %rax, %rax
    jle .Lexit_bad
    addq %rax, %rsi
    subq %rax, %rdx
    jnz .Lwrite_next
.Lwrite_done:
    ret
.size write_all,.-write_all
.section .note.GNU-stack,"",@progbits
