.include "include/aigate.inc"
.include "include/http.inc"
.section .text
.globl _start
.type _start,@function
_start:
    movq (%rsp), %r12
    leaq 8(%rsp), %r13
    leaq 16(%rsp,%r12,8), %rax
    movq %rax, a_environ(%rip)
    andq $-16, %rsp
    movl $95, %eax
    movl $63, %edi
    syscall
    movl $13, %eax
    movl $13, %edi
    leaq ignore_signal(%rip), %rsi
    xorl %edx, %edx
    movl $8, %r10d
    syscall
    movl $13, %eax
    movl $17, %edi
    leaq ignore_signal(%rip), %rsi
    xorl %edx, %edx
    movl $8, %r10d
    syscall
    cmpq $2, %r12
    jb .Lmain_help
    movq 8(%r13), %rdi
    leaq arg_version(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lmain_version
    movq 8(%r13), %rdi
    leaq arg_help(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lmain_help
    movq 8(%r13), %rdi
    leaq arg_serve(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lmain_serve
    movq 8(%r13), %rdi
    leaq arg_key(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lmain_key
    movq 8(%r13), %rdi
    leaq arg_usage(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lmain_usage
    jmp .Lmain_bad_args
.Lmain_version:
    leaq version_text(%rip), %rsi
    movl $version_len, %edx
    jmp .Lmain_print
.Lmain_help:
    leaq help_text(%rip), %rsi
    movl $help_len, %edx
.Lmain_print:
    movl $1, %edi
    call a_write
    xorl %edi, %edi
    jmp main_exit
.Lmain_serve:
    cmpq $3, %r12
    ja .Lmain_bad_args
    leaq default_config(%rip), %rdi
    cmpq $3, %r12
    jb .Lmain_config
    movq 16(%r13), %rdi
.Lmain_config:
    call config_load
    testq %rax, %rax
    js .Lmain_config_error
    call gateway_serve
    jmp .Lmain_storage_error
.Lmain_key:
    cmpq $4, %r12
    jb .Lmain_bad_args
    movq 24(%r13), %rdi
    call store_init
    testq %rax, %rax
    js .Lmain_storage_error
    movq 16(%r13), %rdi
    leaq arg_create(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lmain_create
    movq 16(%r13), %rdi
    leaq arg_list(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lmain_list
    movq 16(%r13), %rdi
    leaq arg_revoke(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lmain_revoke
    movq 16(%r13), %rdi
    leaq arg_credit(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lmain_credit
    movq 16(%r13), %rdi
    leaq arg_permissions(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lmain_permissions
    movq 16(%r13), %rdi
    leaq arg_models(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lmain_models
    jmp .Lmain_bad_args
.Lmain_create:
    cmpq $6, %r12
    jb .Lmain_bad_args
    cmpq $8, %r12
    ja .Lmain_bad_args
    movq 40(%r13), %rdi
    call a_u64
    testq %rdx, %rdx
    jne .Lmain_bad_args
    movq %rax, %r14
    xorl %r15d, %r15d
    xorl %ebx, %ebx
    cmpq $7, %r12
    jb .Lmain_create_do
    movq 48(%r13), %rdi
    call a_u64
    testq %rdx, %rdx
    jne .Lmain_bad_args
    movq %rax, %r15
    cmpq $8, %r12
    jb .Lmain_create_do
    movq 56(%r13), %rdi
    call a_u64
    testq %rdx, %rdx
    jne .Lmain_bad_args
    movq %rax, %rbx
.Lmain_create_do:
    movq 32(%r13), %rdi
    movq %r14, %rsi
    movq %r15, %rdx
    movq %rbx, %rcx
    leaq main_key_plain(%rip), %r8
    call store_key_create
    testq %rax, %rax
    js .Lmain_storage_error
    movq %rax, %rdi
    leaq main_key_plain(%rip), %rsi
    leaq main_output(%rip), %rdx
    call format_key_created
    movq %rax, %rdx
    leaq main_output(%rip), %rsi
    jmp .Lmain_print
.Lmain_list:
    cmpq $4, %r12
    jne .Lmain_bad_args
    leaq main_output(%rip), %rdi
    movl $524288, %esi
    call store_list
    jmp .Lmain_json_result
.Lmain_revoke:
    cmpq $5, %r12
    jne .Lmain_bad_args
    movq 32(%r13), %rdi
    call a_u64
    testq %rdx, %rdx
    jne .Lmain_bad_args
    movq %rax, %rdi
    call store_key_revoke
    jmp .Lmain_mutation_result
.Lmain_credit:
    cmpq $6, %r12
    jne .Lmain_bad_args
    movq 32(%r13), %rdi
    call a_u64
    testq %rdx, %rdx
    jne .Lmain_bad_args
    movq %rax, %r14
    movq 40(%r13), %rdi
    call a_u64
    testq %rdx, %rdx
    jne .Lmain_bad_args
    movq %rax, %rsi
    movq %r14, %rdi
    call store_credit
    jmp .Lmain_mutation_result
.Lmain_permissions:
    cmpq $6, %r12
    jne .Lmain_bad_args
    movq 32(%r13), %rdi
    call a_u64
    testq %rdx, %rdx
    jne .Lmain_bad_args
    movq %rax, %r14
    movq 40(%r13), %rdi
    call a_u64
    testq %rdx, %rdx
    jne .Lmain_bad_args
    movq %rax, %rsi
    movq %r14, %rdi
    call store_set_permissions
    jmp .Lmain_mutation_result
.Lmain_models:
    cmpq $6, %r12
    jne .Lmain_bad_args
    movq 32(%r13), %rdi
    call a_u64
    testq %rdx, %rdx
    jne .Lmain_bad_args
    movq %rax, %rdi
    movq 40(%r13), %rsi
    call store_set_models
.Lmain_mutation_result:
    testq %rax, %rax
    js .Lmain_storage_error
    leaq ok_text(%rip), %rsi
    movl $ok_len, %edx
    jmp .Lmain_print
.Lmain_usage:
    cmpq $3, %r12
    jne .Lmain_bad_args
    movq 16(%r13), %rdi
    call store_init
    testq %rax, %rax
    js .Lmain_storage_error
    leaq main_output(%rip), %rdi
    movl $524288, %esi
    call store_usage
.Lmain_json_result:
    testq %rax, %rax
    js .Lmain_storage_error
    leaq main_output(%rip), %rsi
    movb $10, (%rsi,%rax)
    leaq 1(%rax), %rdx
    jmp .Lmain_print
.Lmain_bad_args:
    leaq bad_args(%rip), %rsi
    movl $bad_args_len, %edx
    jmp .Lmain_error
.Lmain_config_error:
    leaq config_error(%rip), %rsi
    movl $config_error_len, %edx
    jmp .Lmain_error
.Lmain_storage_error:
    leaq storage_error(%rip), %rsi
    movl $storage_error_len, %edx
.Lmain_error:
    movl $2, %edi
    call a_write
    movl $1, %edi
main_exit:
    movl $231, %eax
    syscall
.size _start,.-_start

.globl gateway_serve
.type gateway_serve,@function
gateway_serve:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    movl $41, %eax
    movl $2, %edi
    movl $524289, %esi
    xorl %edx, %edx
    syscall
    testq %rax, %rax
    js .Lserve_error
    movq %rax, %r12
    movl $54, %eax
    movq %r12, %rdi
    movl $1, %esi
    movl $2, %edx
    leaq socket_one(%rip), %r10
    movl $4, %r8d
    syscall
    movl $49, %eax
    movq %r12, %rdi
    leaq cfg_listen(%rip), %rsi
    movl $16, %edx
    syscall
    testq %rax, %rax
    js .Lserve_close_error
    movl $50, %eax
    movq %r12, %rdi
    movl $128, %esi
    syscall
    testq %rax, %rax
    js .Lserve_close_error
    movq cfg_workers(%rip), %r13
    decq %r13
.Lserve_fork:
    testq %r13, %r13
    je .Lserve_worker
    movl $57, %eax
    syscall
    testq %rax, %rax
    js .Lserve_close_error
    je .Lserve_child
    decq %r13
    jmp .Lserve_fork
.Lserve_child:
    movl $157, %eax
    movl $1, %edi
    movl $15, %esi
    xorl %edx, %edx
    xorl %r10d, %r10d
    xorl %r8d, %r8d
    syscall
.Lserve_worker:
    leaq cfg_state(%rip), %rdi
    call store_init
    testq %rax, %rax
    js .Lserve_close_error
.Lserve_accept:
    movl $288, %eax
    movq %r12, %rdi
    xorl %esi, %esi
    xorl %edx, %edx
    movl $524288, %r10d
    syscall
    cmpq $-4, %rax
    je .Lserve_accept
    testq %rax, %rax
    js .Lserve_close_error
    movq %rax, %r14
    movl $54, %eax
    movq %r14, %rdi
    movl $1, %esi
    movl $20, %edx
    leaq cfg_timeout(%rip), %r10
    movl $16, %r8d
    syscall
    movl $54, %eax
    movq %r14, %rdi
    movl $1, %esi
    movl $21, %edx
    leaq cfg_timeout(%rip), %r10
    movl $16, %r8d
    syscall
    movq %r14, %rdi
    call gateway_handle
    movl $3, %eax
    movq %r14, %rdi
    syscall
    jmp .Lserve_accept
.Lserve_close_error:
    movl $3, %eax
    movq %r12, %rdi
    syscall
.Lserve_error:
    movq $-1, %rax
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    ret
.size gateway_serve,.-gateway_serve

.globl format_key_created
.type format_key_created,@function
# in: rdi id, rsi key, rdx out>=160 | ret: byte count
format_key_created:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq %rdx, %rbx
    movq %rsi, %r12
    movq %rdi, %r13
    movq %rbx, %rdi
    leaq key_prefix(%rip), %rsi
    movl $6, %edx
    call a_copy
    movq %r13, %rdi
    movq %rax, %rsi
    call a_utoa
    leaq 6(%rbx,%rax), %r13
    movq %r13, %rdi
    leaq key_middle(%rip), %rsi
    movl $8, %edx
    call a_copy
    movq %rax, %rdi
    movq %r12, %rsi
    movl $67, %edx
    call a_copy
    movb $34, (%rax)
    movb $125, 1(%rax)
    movb $10, 2(%rax)
    addq $3, %rax
    subq %rbx, %rax
    popq %r13
    popq %r12
    popq %rbx
    ret
.size format_key_created,.-format_key_created

.section .rodata
arg_version: .asciz "--version"
arg_help: .asciz "--help"
arg_serve: .asciz "serve"
arg_key: .asciz "key"
arg_usage: .asciz "usage"
arg_create: .asciz "create"
arg_list: .asciz "list"
arg_revoke: .asciz "revoke"
arg_credit: .asciz "credit"
arg_permissions: .asciz "permissions"
arg_models: .asciz "models"
default_config: .asciz "aigate.conf"
version_text: .ascii "aigate 0.1.0 (Linux x86_64, zero libc)\n"
.equ version_len,.-version_text
help_text: .ascii "aigate — pure assembly AI gateway\n\n  aigate serve [aigate.conf]\n  aigate key create STATE NAME CREDIT_MICRO_USD [RPM] [EXPIRY_UNIX]\n  aigate key list STATE\n  aigate key revoke STATE ID\n  aigate key credit STATE ID MICRO_USD\n  aigate key permissions STATE ID FLAGS\n  aigate key models STATE ID COMMA_SEPARATED_MODELS\n  aigate usage STATE\n\nFLAGS: 0 normal inference; 1 also allows /p/provider/ native passthrough.\nEmpty model list removes model restrictions. Restricted keys cannot use raw passthrough.\n1 USD = 1000000 micro-USD. HTTPS is provided by a separate TLS proxy.\n"
.equ help_len,.-help_text
bad_args: .ascii "aigate: invalid arguments; run --help\n"
.equ bad_args_len,.-bad_args
config_error: .ascii "aigate: invalid configuration or missing credential environment variable\n"
.equ config_error_len,.-config_error
storage_error: .ascii "aigate: operation failed; check state permissions, journal integrity, identifiers and numeric limits\n"
.equ storage_error_len,.-storage_error
ok_text: .ascii "{\"ok\":true}\n"
.equ ok_len,.-ok_text
key_prefix: .ascii "{\"id\":"
key_middle: .ascii ",\"key\":\""
socket_one: .long 1
.balign 8
ignore_signal: .quad 1,0,0,0
.section .bss
main_key_plain: .skip 80
main_output: .skip 524289
.section .note.GNU-stack,"",@progbits
