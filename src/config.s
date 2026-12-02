.include "include/config.inc"
.section .text
.globl config_load
.type config_load,@function
# in: rdi config path | ret: 0/-1. Environment names, never inline secrets.
config_load:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    movl $2, %eax
    movl $524288, %esi
    xorl %edx, %edx
    syscall
    testq %rax, %rax
    js .Lcfg_bad
    movq %rax, %r12
    xorl %r13d, %r13d
.Lcfg_read:
    xorl %eax, %eax
    movq %r12, %rdi
    leaq cfg_file(%rip), %rsi
    addq %r13, %rsi
    movl $262144, %edx
    subq %r13, %rdx
    syscall
    cmpq $-4, %rax
    je .Lcfg_read
    testq %rax, %rax
    js .Lcfg_close_bad
    je .Lcfg_read_done
    addq %rax, %r13
    cmpq $262144, %r13
    jb .Lcfg_read
.Lcfg_close_bad:
    movl $3, %eax
    movq %r12, %rdi
    syscall
    jmp .Lcfg_bad
.Lcfg_read_done:
    movl $3, %eax
    movq %r12, %rdi
    syscall
    leaq cfg_file(%rip), %rbx
    movb $0, (%rbx,%r13)
    leaq (%rbx,%r13), %r14
.Lcfg_line:
    cmpq %r14, %rbx
    jae .Lcfg_finish
    movq %rbx, %r15
.Lcfg_line_end:
    cmpq %r14, %r15
    jae .Lcfg_line_found
    cmpb $10, (%r15)
    je .Lcfg_line_found
    incq %r15
    jmp .Lcfg_line_end
.Lcfg_line_found:
    movb $0, (%r15)
    movq %rbx, %rdi
    call config_line
    testq %rax, %rax
    js .Lcfg_bad
    leaq 1(%r15), %rbx
    jmp .Lcfg_line
.Lcfg_finish:
    cmpq $0, cfg_up_count(%rip)
    je .Lcfg_bad
    xorl %eax, %eax
    jmp .Lcfg_return
.Lcfg_bad:
    movq $-1, %rax
.Lcfg_return:
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    ret
.size config_load,.-config_load

.type config_line,@function
config_line:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    xorl %r12d, %r12d
    leaq cfg_tokens(%rip), %r13
.Ltok_space:
    movzbl (%rdi), %eax
    testb %al, %al
    je .Ltok_done
    cmpb $35, %al
    je .Ltok_done
    cmpb $32, %al
    je .Ltok_skip
    cmpb $9, %al
    je .Ltok_skip
    cmpb $13, %al
    je .Ltok_skip
    cmpq $12, %r12
    jae .Lline_bad
    movq %rdi, (%r13,%r12,8)
    incq %r12
.Ltok_word:
    movzbl (%rdi), %eax
    testb %al, %al
    je .Ltok_done
    cmpb $32, %al
    je .Ltok_null
    cmpb $9, %al
    je .Ltok_null
    cmpb $13, %al
    je .Ltok_null
    cmpb $33, %al
    jb .Lline_bad
    cmpb $126, %al
    ja .Lline_bad
    incq %rdi
    jmp .Ltok_word
.Ltok_null:
    movb $0, (%rdi)
.Ltok_skip:
    incq %rdi
    jmp .Ltok_space
.Ltok_done:
    testq %r12, %r12
    je .Lline_ok
    movq (%r13), %rdi
    leaq word_listen(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lline_listen
    movq (%r13), %rdi
    leaq word_state(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lline_state
    movq (%r13), %rdi
    leaq word_admin(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lline_admin
    movq (%r13), %rdi
    leaq word_workers(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lline_workers
    movq (%r13), %rdi
    leaq word_timeout(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lline_timeout
    movq (%r13), %rdi
    leaq word_upstream(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lline_upstream
    movq (%r13), %rdi
    leaq word_default(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lline_default
    movq (%r13), %rdi
    leaq word_price(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lline_price
    movq (%r13), %rdi
    leaq word_model(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lline_model
    movq (%r13), %rdi
    leaq word_fallback(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lline_fallback
    movq (%r13), %rdi
    leaq word_credential(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lline_credential
    jmp .Lline_bad
.Lline_listen:
    cmpq $3, %r12
    jne .Lline_bad
    movq 8(%r13), %rdi
    leaq cfg_listen+4(%rip), %rsi
    call a_ipv4
    testq %rax, %rax
    js .Lline_bad
    movq 16(%r13), %rdi
    call a_u64
    testq %rdx, %rdx
    jne .Lline_bad
    testq %rax, %rax
    je .Lline_bad
    cmpq $65535, %rax
    ja .Lline_bad
    rolw $8, %ax
    movw %ax, cfg_listen+2(%rip)
    jmp .Lline_ok
.Lline_state:
    cmpq $2, %r12
    jne .Lline_bad
    leaq cfg_state(%rip), %rdi
    movq 8(%r13), %rsi
    movl $512, %edx
    call a_copy_z
    testq %rax, %rax
    js .Lline_bad
    jmp .Lline_ok
.Lline_admin:
    cmpq $2, %r12
    jne .Lline_bad
    movq 8(%r13), %rdi
    call a_getenv
    testq %rax, %rax
    je .Lline_bad
    movq %rax, %rbx
    movq %rax, %rdi
    call a_strlen
    cmpq $32, %rax
    jb .Lline_bad
    leaq cfg_admin(%rip), %rdi
    movq %rbx, %rsi
    movl $256, %edx
    call a_copy_z
    testq %rax, %rax
    js .Lline_bad
    jmp .Lline_ok
.Lline_workers:
    cmpq $2, %r12
    jne .Lline_bad
    movq 8(%r13), %rdi
    call a_u64
    testq %rdx, %rdx
    jne .Lline_bad
    cmpq $1, %rax
    jb .Lline_bad
    cmpq $64, %rax
    ja .Lline_bad
    movq %rax, cfg_workers(%rip)
    jmp .Lline_ok
.Lline_timeout:
    cmpq $2, %r12
    jne .Lline_bad
    movq 8(%r13), %rdi
    call a_u64
    testq %rdx, %rdx
    jne .Lline_bad
    cmpq $1, %rax
    jb .Lline_bad
    cmpq $3600, %rax
    ja .Lline_bad
    movq %rax, cfg_timeout(%rip)
    jmp .Lline_ok
.Lline_upstream:
    cmpq $8, %r12
    jne .Lline_bad
    movq cfg_up_count(%rip), %rax
    cmpq $MAX_UPSTREAMS, %rax
    jae .Lline_bad
    shlq $9, %rax
    leaq cfg_upstreams(%rip), %rbx
    addq %rax, %rbx
    movq $-1, UP_FALLBACK(%rbx)
    movq 8(%r13), %rdi
    call config_find_up
    testq %rax, %rax
    jns .Lline_bad
    leaq UP_NAME(%rbx), %rdi
    movq 8(%r13), %rsi
    movl $32, %edx
    call a_copy_z
    testq %rax, %rax
    js .Lline_bad
    movq 16(%r13), %rdi
    call config_protocol
    testq %rax, %rax
    js .Lline_bad
    movq %rax, UP_PROTO(%rbx)
    movw $2, UP_ADDR(%rbx)
    movq 24(%r13), %rdi
    leaq UP_ADDR+4(%rbx), %rsi
    call a_ipv4
    testq %rax, %rax
    js .Lline_bad
    movq 32(%r13), %rdi
    call a_u64
    testq %rdx, %rdx
    jne .Lline_bad
    testq %rax, %rax
    je .Lline_bad
    cmpq $65535, %rax
    ja .Lline_bad
    rolw $8, %ax
    movw %ax, UP_ADDR+2(%rbx)
    leaq UP_HOST(%rbx), %rdi
    movq 40(%r13), %rsi
    movl $128, %edx
    call a_copy_z
    testq %rax, %rax
    js .Lline_bad
    leaq UP_ENV(%rbx), %rdi
    movq 48(%r13), %rsi
    movl $64, %edx
    call a_copy_z
    testq %rax, %rax
    js .Lline_bad
    cmpb $45, UP_ENV(%rbx)
    jne .Lline_up_key_env
    cmpb $0, UP_ENV+1(%rbx)
    jne .Lline_bad
    jmp .Lline_up_no_key
.Lline_up_key_env:
    leaq UP_ENV(%rbx), %rdi
    call a_getenv
    testq %rax, %rax
    je .Lline_bad
    movq %rax, UP_KEY(%rbx)
    movq %rax, %rdi
    call a_strlen
    testq %rax, %rax
    je .Lline_bad
    cmpq $8192, %rax
    ja .Lline_bad
    movq UP_KEY(%rbx), %rdi
.Lline_key_clean:
    movzbl (%rdi), %eax
    testb %al, %al
    je .Lline_up_no_key
    cmpb $33, %al
    jb .Lline_bad
    cmpb $126, %al
    ja .Lline_bad
    incq %rdi
    jmp .Lline_key_clean
.Lline_up_no_key:
    movq 56(%r13), %rsi
    cmpb $45, (%rsi)
    jne .Lline_up_prefix
    cmpb $0, 1(%rsi)
    jne .Lline_bad
    jmp .Lline_up_ready
.Lline_up_prefix:
    cmpb $47, (%rsi)
    jne .Lline_bad
    leaq UP_PREFIX(%rbx), %rdi
    movl $128, %edx
    call a_copy_z
    testq %rax, %rax
    js .Lline_bad
.Lline_up_ready:
    movq UP_KEY(%rbx), %rsi
    testq %rsi, %rsi
    je .Lline_up_count
    movq cfg_up_count(%rip), %rdi
    call upkey_add
    testq %rax, %rax
    js .Lline_bad
.Lline_up_count:
    incq cfg_up_count(%rip)
    jmp .Lline_ok
.Lline_default:
    cmpq $2, %r12
    jne .Lline_bad
    movq 8(%r13), %rdi
    call config_find_up
    testq %rax, %rax
    js .Lline_bad
    movq %rax, cfg_default(%rip)
    jmp .Lline_ok
.Lline_price:
    cmpq $7, %r12
    jne .Lline_bad
    movq 8(%r13), %rdi
    call config_find_up
    testq %rax, %rax
    js .Lline_bad
    shlq $9, %rax
    leaq cfg_upstreams(%rip), %rbx
    addq %rax, %rbx
    leaq UP_RATES(%rbx), %r14
    movl $2, %r15d
.Lline_price_loop:
    movq (%r13,%r15,8), %rdi
    call a_u64
    testq %rdx, %rdx
    jne .Lline_bad
    testq %rax, %rax
    js .Lline_bad
    movq %rax, (%r14)
    addq $8, %r14
    incq %r15
    cmpq $7, %r15
    jb .Lline_price_loop
    movq $1, UP_PRICE_KNOWN(%rbx)
    jmp .Lline_ok
.Lline_model:
    cmpq $9, %r12
    jne .Lline_bad
    movq cfg_model_count(%rip), %rax
    cmpq $MAX_MODELS, %rax
    jae .Lline_bad
    shlq $8, %rax
    leaq cfg_models(%rip), %rbx
    addq %rax, %rbx
    movq %rbx, %rdi
    movq 8(%r13), %rsi
    movl $64, %edx
    call a_copy_z
    testq %rax, %rax
    js .Lline_bad
    movq 16(%r13), %rdi
    call config_find_up
    testq %rax, %rax
    js .Lline_bad
    movq %rax, MD_UP(%rbx)
    leaq MD_REMOTE(%rbx), %rdi
    movq 24(%r13), %rsi
    movl $64, %edx
    call a_copy_z
    testq %rax, %rax
    js .Lline_bad
    leaq MD_RATES(%rbx), %r14
    movl $4, %r15d
.Lline_model_rates:
    movq (%r13,%r15,8), %rdi
    call a_u64
    testq %rdx, %rdx
    jne .Lline_bad
    testq %rax, %rax
    js .Lline_bad
    movq %rax, (%r14)
    addq $8, %r14
    incq %r15
    cmpq $9, %r15
    jb .Lline_model_rates
    incq cfg_model_count(%rip)
    jmp .Lline_ok
.Lline_fallback:
    cmpq $3, %r12
    jne .Lline_bad
    movq 8(%r13), %rdi
    call config_find_up
    testq %rax, %rax
    js .Lline_bad
    shlq $9, %rax
    leaq cfg_upstreams(%rip), %rbx
    addq %rax, %rbx
    movq 16(%r13), %rdi
    call config_find_up
    testq %rax, %rax
    js .Lline_bad
    movq %rax, UP_FALLBACK(%rbx)
    jmp .Lline_ok
.Lline_credential:
    cmpq $3, %r12
    jne .Lline_bad
    movq 8(%r13), %rdi
    call config_find_up
    testq %rax, %rax
    js .Lline_bad
    movq %rax, %r14
    movq 16(%r13), %rdi
    call a_getenv
    testq %rax, %rax
    je .Lline_bad
    movq %rax, %rsi
    movq %r14, %rdi
    call upkey_add
    testq %rax, %rax
    js .Lline_bad
.Lline_ok:
    xorl %eax, %eax
    jmp .Lline_return
.Lline_bad:
    movq $-1, %rax
.Lline_return:
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    ret
.size config_line,.-config_line

.globl config_find_up
.type config_find_up,@function
# in: rdi name | ret: index/-1
config_find_up:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq %rdi, %r12
    xorl %ebx, %ebx
    leaq cfg_upstreams(%rip), %r13
.Lfind_up:
    cmpq cfg_up_count(%rip), %rbx
    jae .Lfind_up_no
    movq %r12, %rdi
    movq %r13, %rsi
    call a_equal
    testq %rax, %rax
    jne .Lfind_up_yes
    incq %rbx
    addq $UP_SIZE, %r13
    jmp .Lfind_up
.Lfind_up_yes:
    movq %rbx, %rax
    jmp .Lfind_up_ret
.Lfind_up_no:
    movq $-1, %rax
.Lfind_up_ret:
    popq %r13
    popq %r12
    popq %rbx
    ret
.size config_find_up,.-config_find_up

.type config_protocol,@function
config_protocol:
    pushq %rbx
    movq %rdi, %rbx
    leaq protocol_openai(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lproto_openai
    movq %rbx, %rdi
    leaq protocol_anthropic(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lproto_anthropic
    movq %rbx, %rdi
    leaq protocol_gemini(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lproto_gemini
    movq %rbx, %rdi
    leaq protocol_responses(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lproto_responses
    movq $-1, %rax
    jmp .Lproto_ret
.Lproto_openai:
    movl $1, %eax
    jmp .Lproto_ret
.Lproto_anthropic:
    movl $2, %eax
    jmp .Lproto_ret
.Lproto_gemini:
    movl $3, %eax
    jmp .Lproto_ret
.Lproto_responses:
    movl $4, %eax
.Lproto_ret:
    popq %rbx
    ret
.size config_protocol,.-config_protocol

.section .rodata
word_listen: .asciz "listen"
word_state: .asciz "state"
word_admin: .asciz "admin_env"
word_workers: .asciz "workers"
word_timeout: .asciz "timeout"
word_upstream: .asciz "upstream"
word_default: .asciz "default"
word_price: .asciz "price"
word_model: .asciz "model"
word_fallback: .asciz "fallback"
word_credential: .asciz "credential"
protocol_openai: .asciz "openai"
protocol_anthropic: .asciz "anthropic"
protocol_gemini: .asciz "gemini"
protocol_responses: .asciz "responses"

.section .data
.globl cfg_listen,cfg_workers,cfg_timeout,cfg_state
cfg_listen: .byte 2,0,31,144,127,0,0,1,0,0,0,0,0,0,0,0
cfg_workers: .quad 4
cfg_timeout: .quad 60,0
cfg_state: .asciz "state"
    .zero 506
.section .bss
.balign 8
.globl cfg_up_count,cfg_upstreams,cfg_model_count,cfg_models,cfg_default,cfg_admin
cfg_up_count: .skip 8
cfg_model_count: .skip 8
cfg_default: .skip 8
cfg_admin: .skip 256
cfg_upstreams: .skip MAX_UPSTREAMS*UP_SIZE
cfg_models: .skip MAX_MODELS*MD_SIZE
cfg_tokens: .skip 96
cfg_file: .skip 262145
.section .note.GNU-stack,"",@progbits
