# Immutable provider-key pools are populated during configuration, before fork.
# Only credential pointers are retained; the owner keeps their strings alive.
# Round-robin cursors are process-local. Session routing never inspects auth.
.equ UK_UPSTREAMS, 32
.equ UK_KEYS, 16
.equ UK_KEY_MAX, 8192
.equ UK_SESSION_MAX, 4096
.equ UK_HEADERS_MAX, 256

.section .text

# in: rdi upstream index, rsi NUL credential pointer
# ret: 0 (added/already present), -22 invalid, -28 pool full
.globl upkey_add
.type upkey_add, @function
upkey_add:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    cmpq $UK_UPSTREAMS, %rdi
    jae .UKadd_invalid
    testq %rsi, %rsi
    jz .UKadd_invalid
    movq %rdi, %r12
    movq %rsi, %r13
    xorl %ecx, %ecx
.UKadd_validate:
    movzbl (%r13,%rcx), %eax
    testb %al, %al
    jz .UKadd_length
    cmpb $32, %al
    jb .UKadd_invalid
    cmpb $126, %al
    ja .UKadd_invalid
    incq %rcx
    cmpq $UK_KEY_MAX, %rcx
    jbe .UKadd_validate
    jmp .UKadd_invalid
.UKadd_length:
    testq %rcx, %rcx
    jz .UKadd_invalid
    leaq uk_counts(%rip), %rax
    movq (%rax,%r12,8), %r14
    movq %r12, %rax
    shlq $7, %rax
    leaq uk_pools(%rip), %r15
    addq %rax, %r15
    xorl %ebx, %ebx
.UKadd_existing:
    cmpq %r14, %rbx
    jae .UKadd_insert
    movq (%r15,%rbx,8), %r8
    xorl %ecx, %ecx
.UKadd_compare:
    movzbl (%r13,%rcx), %eax
    cmpb (%r8,%rcx), %al
    jne .UKadd_next
    testb %al, %al
    jz .UKadd_ok
    incq %rcx
    jmp .UKadd_compare
.UKadd_next:
    incq %rbx
    jmp .UKadd_existing
.UKadd_insert:
    cmpq $UK_KEYS, %r14
    jae .UKadd_full
    movq %r13, (%r15,%r14,8)
    incq %r14
    leaq uk_counts(%rip), %rax
    movq %r14, (%rax,%r12,8)
.UKadd_ok:
    xorl %eax, %eax
    jmp .UKadd_done
.UKadd_full:
    movq $-28, %rax
    jmp .UKadd_done
.UKadd_invalid:
    movq $-22, %rax
.UKadd_done:
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    ret
.size upkey_add, .-upkey_add

# Bounded exact case-insensitive ASCII header-name comparison.
# in: rdi name, rsi lowercase expected, rdx length; ret: eax boolean
.type uk_header_equal, @function
uk_header_equal:
    testq %rdi, %rdi
    jz .UKheader_no
    xorl %ecx, %ecx
.UKheader_loop:
    cmpq %rdx, %rcx
    jae .UKheader_end
    movzbl (%rdi,%rcx), %eax
    cmpb $65, %al
    jb .UKheader_lowered
    cmpb $90, %al
    ja .UKheader_lowered
    addb $32, %al
.UKheader_lowered:
    cmpb (%rsi,%rcx), %al
    jne .UKheader_no
    incq %rcx
    jmp .UKheader_loop
.UKheader_end:
    cmpb $0, (%rdi,%rdx)
    jne .UKheader_no
    movl $1, %eax
    ret
.UKheader_no:
    xorl %eax, %eax
    ret
.size uk_header_equal, .-uk_header_equal

# Stable FNV-1a over 1..4096 session bytes. The wrapping multiplication is the
# hash definition, not monetary arithmetic. Control bytes and DEL are invalid.
# in: rdi NUL value; ret: rax hash, rdx byte length, rcx 0/-1
.type uk_session_hash, @function
uk_session_hash:
    testq %rdi, %rdi
    jz .UKhash_bad
    movabsq $14695981039346656037, %rax
    movabsq $1099511628211, %r8
    xorl %edx, %edx
.UKhash_loop:
    movzbl (%rdi,%rdx), %r9d
    testb %r9b, %r9b
    jz .UKhash_end
    cmpq $UK_SESSION_MAX, %rdx
    jae .UKhash_bad
    cmpb $32, %r9b
    jb .UKhash_bad
    cmpb $127, %r9b
    je .UKhash_bad
    xorq %r9, %rax
    imulq %r8, %rax
    incq %rdx
    jmp .UKhash_loop
.UKhash_end:
    testq %rdx, %rdx
    jz .UKhash_bad
    xorl %ecx, %ecx
    ret
.UKhash_bad:
    xorl %eax, %eax
    movq $-1, %rcx
    ret
.size uk_session_hash, .-uk_session_hash

# in: rdi upstream index, rsi header pairs [name*,value*], rdx pair count
# ret: key pointer, 0 only for an empty valid pool, -22 invalid upstream index.
# Repeated matching session headers must have identical values. Conflicts,
# empty/oversized/invalid session values or an invalid header count fall back
# to RR; they do not change request authentication.
# Sticky selection does not advance the RR cursor.
.globl upkey_select
.type upkey_select, @function
upkey_select:
    pushq %rbx
    pushq %rbp
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $24, %rsp
    cmpq $UK_UPSTREAMS, %rdi
    jae .UKselect_invalid
    movq %rdi, %r12
    movq %rsi, %r13
    movq %rdx, %r14
    leaq uk_counts(%rip), %rax
    movq (%rax,%r12,8), %r15
    testq %r15, %r15
    jz .UKselect_empty
    cmpq $UK_HEADERS_MAX, %r14
    ja .UKselect_round
    testq %r13, %r13
    jz .UKselect_round
    xorl %ebx, %ebx
    xorl %ebp, %ebp
.UKselect_header:
    cmpq %r14, %rbx
    jae .UKselect_headers_done
    movq %rbx, %rax
    shlq $4, %rax
    movq (%r13,%rax), %rdi
    leaq uk_session_name(%rip), %rsi
    movl $12, %edx
    call uk_header_equal
    testl %eax, %eax
    jnz .UKselect_session
    movq %rbx, %rax
    shlq $4, %rax
    movq (%r13,%rax), %rdi
    leaq uk_conversation_name(%rip), %rsi
    movl $17, %edx
    call uk_header_equal
    testl %eax, %eax
    jz .UKselect_next
.UKselect_session:
    movq %rbx, %rax
    shlq $4, %rax
    movq 8(%r13,%rax), %rdi
    movq %rdi, 16(%rsp)
    call uk_session_hash
    testq %rcx, %rcx
    jnz .UKselect_round
    testq %rbp, %rbp
    jnz .UKselect_duplicate
    movq 16(%rsp), %rbp
    movq %rax, 0(%rsp)
    movq %rdx, 8(%rsp)
    jmp .UKselect_next
.UKselect_duplicate:
    cmpq 0(%rsp), %rax
    jne .UKselect_round
    cmpq 8(%rsp), %rdx
    jne .UKselect_round
    movq 16(%rsp), %r8
    xorl %ecx, %ecx
.UKselect_compare:
    cmpq %rdx, %rcx
    jae .UKselect_next
    movzbl (%rbp,%rcx), %eax
    cmpb (%r8,%rcx), %al
    jne .UKselect_round
    incq %rcx
    jmp .UKselect_compare
.UKselect_next:
    incq %rbx
    jmp .UKselect_header
.UKselect_headers_done:
    testq %rbp, %rbp
    jz .UKselect_round
    movq 0(%rsp), %rax
    xorl %edx, %edx
    divq %r15
    jmp .UKselect_pointer
.UKselect_round:
    leaq uk_round(%rip), %rdi
    movq (%rdi,%r12,8), %rax
    cmpq %r15, %rax
    jb .UKround_valid
    xorl %eax, %eax
.UKround_valid:
    movq %rax, %rdx
    incq %rax
    cmpq %r15, %rax
    jb .UKround_store
    xorl %eax, %eax
.UKround_store:
    movq %rax, (%rdi,%r12,8)
.UKselect_pointer:
    movq %r12, %rcx
    shlq $7, %rcx
    leaq uk_pools(%rip), %rax
    addq %rcx, %rax
    movq (%rax,%rdx,8), %rax
    jmp .UKselect_done
.UKselect_empty:
    xorl %eax, %eax
    jmp .UKselect_done
.UKselect_invalid:
    movq $-22, %rax
.UKselect_done:
    addq $24, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbp
    popq %rbx
    ret
.size upkey_select, .-upkey_select

.section .rodata
uk_session_name: .asciz "x-session-id"
uk_conversation_name: .asciz "x-conversation-id"

.section .bss
.balign 16
uk_counts: .skip UK_UPSTREAMS*8
uk_round: .skip UK_UPSTREAMS*8
uk_pools: .skip UK_UPSTREAMS*UK_KEYS*8
.section .note.GNU-stack,"",@progbits
