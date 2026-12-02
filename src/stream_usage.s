.include "include/aigate.inc"

# Ensure final usage is requested for native OpenAI Chat streaming. The caller
# decides whether the request is a non-raw Chat stream. Everything outside the
# required insertion/replacement is copied byte-for-byte, including whitespace,
# escaped keys and unknown future option values. Static scratch is worker-local.
.equ SU_BODY_MAX, 1048576
.equ SU_TOKEN_MAX, 32768

.section .text

# in: bytes, key token pointer, expected bytes, expected length
# ret: boolean; a decoded key longer than the scratch cannot match these names.
.type su_key_equals, @function
su_key_equals:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    movq %rdx, %rbx
    movq %rcx, %r12
    leaq su_key_text(%rip), %rdx
    movl $32, %ecx
    call json_string
    cmpq %r12, %rax
    jne .SUkey_no
    leaq su_key_text(%rip), %rsi
    movq %rbx, %rdi
    movq %r12, %rcx
    repe cmpsb
    jne .SUkey_no
    movl $1, %eax
    jmp .SUkey_done
.SUkey_no:
    xorl %eax, %eax
.SUkey_done:
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret
.size su_key_equals, .-su_key_equals

# in: rdi body, rsi length, rdx output, rcx capacity
# ret: output length; -22 malformed/ambiguous/invalid option; -28 size/capacity.
# Callee-saved: rbx, rbp, r12-r15 preserved. Caller output is untouched on
# failure. A staging buffer permits overlapping input/output, including inplace.
.globl openai_stream_usage
.type openai_stream_usage, @function
openai_stream_usage:
    pushq %rbx
    pushq %rbp
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $72, %rsp
    movq %rdx, 0(%rsp)
    movq %rcx, 8(%rsp)
    movq $-1, 16(%rsp)             # stream_options value token
    movq $-1, 24(%rsp)             # include_usage value token
    movq $0, 32(%rsp)              # replacement start
    movq $0, 40(%rsp)              # replacement end
    movq $0, 48(%rsp)              # replacement bytes
    movq $0, 56(%rsp)              # replacement length
    testq %rdi, %rdi
    jz .SUinvalid
    testq %rdx, %rdx
    jz .SUinvalid
    cmpq $SU_BODY_MAX, %rsi
    ja .SUcapacity
    movq %rdi, %r12
    movq %rsi, %r13
    leaq su_tokens(%rip), %r14
    movq %r14, %rdx
    movl $SU_TOKEN_MAX, %ecx
    call json_parse
    cmpq $-2, %rax
    je .SUcapacity
    testq %rax, %rax
    js .SUinvalid
    cmpq $J_OBJECT, JT_KIND(%r14)
    jne .SUinvalid
    movq JT_NEXT(%r14), %rbp
    movl $1, %r15d
.SUroot_member:
    cmpq %rbp, %r15
    jae .SUroot_scanned
    movq %r15, %rax
    shlq $5, %rax
    leaq (%r14,%rax), %rsi
    movq JT_NEXT(%rsi), %rbx
    movq %r12, %rdi
    leaq su_options_key(%rip), %rdx
    movl $14, %ecx
    call su_key_equals
    testq %rax, %rax
    jz .SUroot_next
    cmpq $-1, 16(%rsp)
    jne .SUinvalid
    movq %rbx, 16(%rsp)
.SUroot_next:
    movq %rbx, %rax
    shlq $5, %rax
    movq JT_NEXT(%r14,%rax), %r15
    jmp .SUroot_member
.SUroot_scanned:
    movq 16(%rsp), %rax
    testq %rax, %rax
    js .SUinsert_options
    shlq $5, %rax
    addq %r14, %rax
    cmpq $J_NULL, JT_KIND(%rax)
    je .SUreplace_null
    cmpq $J_OBJECT, JT_KIND(%rax)
    jne .SUinvalid
    movq JT_NEXT(%rax), %rbp
    movq 16(%rsp), %r15
    incq %r15
.SUoption_member:
    cmpq %rbp, %r15
    jae .SUoptions_scanned
    movq %r15, %rax
    shlq $5, %rax
    leaq (%r14,%rax), %rsi
    movq JT_NEXT(%rsi), %rbx
    movq %r12, %rdi
    leaq su_include_key(%rip), %rdx
    movl $13, %ecx
    call su_key_equals
    testq %rax, %rax
    jz .SUoption_next
    cmpq $-1, 24(%rsp)
    jne .SUinvalid
    movq %rbx, 24(%rsp)
.SUoption_next:
    movq %rbx, %rax
    shlq $5, %rax
    movq JT_NEXT(%r14,%rax), %r15
    jmp .SUoption_member
.SUoptions_scanned:
    movq 24(%rsp), %rax
    testq %rax, %rax
    js .SUinsert_include
    shlq $5, %rax
    addq %r14, %rax
    cmpq $J_TRUE, JT_KIND(%rax)
    je .SUprepare_copy
    cmpq $J_FALSE, JT_KIND(%rax)
    jne .SUinvalid
    movq JT_START(%rax), %rcx
    movq %rcx, 32(%rsp)
    movq JT_END(%rax), %rcx
    movq %rcx, 40(%rsp)
    leaq su_true(%rip), %rax
    movq %rax, 48(%rsp)
    movq $su_true_end-su_true, 56(%rsp)
    jmp .SUprepare_copy
.SUreplace_null:
    movq JT_START(%rax), %rcx
    movq %rcx, 32(%rsp)
    movq JT_END(%rax), %rcx
    movq %rcx, 40(%rsp)
    leaq su_object(%rip), %rax
    movq %rax, 48(%rsp)
    movq $su_object_end-su_object, 56(%rsp)
    jmp .SUprepare_copy
.SUinsert_options:
    movq JT_END(%r14), %rcx
    decq %rcx
    movq %rcx, 32(%rsp)
    movq %rcx, 40(%rsp)
    cmpq $1, JT_NEXT(%r14)
    je .SUinsert_options_empty
    leaq su_root_comma(%rip), %rax
    movq $su_root_end-su_root_comma, 56(%rsp)
    jmp .SUinsert_options_ready
.SUinsert_options_empty:
    leaq su_root(%rip), %rax
    movq $su_root_end-su_root, 56(%rsp)
.SUinsert_options_ready:
    movq %rax, 48(%rsp)
    jmp .SUprepare_copy
.SUinsert_include:
    movq 16(%rsp), %rax
    movq %rax, %rdx
    incq %rdx
    shlq $5, %rax
    addq %r14, %rax
    movq JT_END(%rax), %rcx
    decq %rcx
    movq %rcx, 32(%rsp)
    movq %rcx, 40(%rsp)
    cmpq %rdx, JT_NEXT(%rax)
    je .SUinsert_include_empty
    leaq su_field_comma(%rip), %rax
    movq $su_field_end-su_field_comma, 56(%rsp)
    jmp .SUinsert_include_ready
.SUinsert_include_empty:
    leaq su_field(%rip), %rax
    movq $su_field_end-su_field, 56(%rsp)
.SUinsert_include_ready:
    movq %rax, 48(%rsp)
.SUprepare_copy:
    movq 40(%rsp), %rcx
    subq 32(%rsp), %rcx
    jc .SUinvalid
    movq %r13, %rax
    subq %rcx, %rax
    jc .SUinvalid
    addq 56(%rsp), %rax
    jc .SUcapacity
    cmpq 8(%rsp), %rax
    ja .SUcapacity
    cmpq $(SU_BODY_MAX+64), %rax
    ja .SUcapacity
    movq %rax, 64(%rsp)
    leaq su_output(%rip), %rdi
    movq %r12, %rsi
    movq 32(%rsp), %rcx
    rep movsb
    movq 48(%rsp), %rsi
    movq 56(%rsp), %rcx
    rep movsb
    movq %r12, %rsi
    addq 40(%rsp), %rsi
    movq %r13, %rcx
    subq 40(%rsp), %rcx
    rep movsb
    movq 0(%rsp), %rdi
    leaq su_output(%rip), %rsi
    movq 64(%rsp), %rcx
    rep movsb
    movq 64(%rsp), %rax
    jmp .SUdone
.SUinvalid:
    movq $-22, %rax
    jmp .SUdone
.SUcapacity:
    movq $-28, %rax
.SUdone:
    addq $72, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbp
    popq %rbx
    ret
.size openai_stream_usage, .-openai_stream_usage

.section .rodata
su_options_key: .ascii "stream_options"
su_include_key: .ascii "include_usage"
su_true: .ascii "true"
su_true_end:
su_object: .ascii "{\"include_usage\":true}"
su_object_end:
su_root_comma: .ascii ","
su_root: .ascii "\"stream_options\":{\"include_usage\":true}"
su_root_end:
su_field_comma: .ascii ","
su_field: .ascii "\"include_usage\":true"
su_field_end:

.section .bss
.balign 16
su_key_text: .skip 32
su_tokens: .skip SU_TOKEN_MAX*JT_SIZE
su_output: .skip SU_BODY_MAX+64
.section .note.GNU-stack,"",@progbits
