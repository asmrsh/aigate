.section .text
.globl a_strlen
.type a_strlen,@function
# in: rdi | clobber: rax | ret: rax
a_strlen:
    xorl %eax, %eax
.Lstrlen_loop:
    cmpb $0, (%rdi,%rax)
    je .Lstrlen_done
    incq %rax
    jmp .Lstrlen_loop
.Lstrlen_done:
    ret
.size a_strlen,.-a_strlen

.globl a_equal
.type a_equal,@function
# in: rdi, rsi | clobber: rax, rcx, rdx | ret: rax
a_equal:
    xorl %ecx, %ecx
.Lequal_loop:
    movzbl (%rdi,%rcx), %eax
    movzbl (%rsi,%rcx), %edx
    cmpb %dl, %al
    jne .Lequal_no
    testb %al, %al
    je .Lequal_yes
    incq %rcx
    jmp .Lequal_loop
.Lequal_yes:
    movl $1, %eax
    ret
.Lequal_no:
    xorl %eax, %eax
    ret
.size a_equal,.-a_equal

.globl a_iequal
.type a_iequal,@function
# Case-insensitive ASCII NUL strings. in: rdi,rsi | ret: rax
a_iequal:
    xorl %ecx, %ecx
.Liequal_loop:
    movzbl (%rdi,%rcx), %eax
    movzbl (%rsi,%rcx), %edx
    cmpb $65, %al
    jb .Liequal_a
    cmpb $90, %al
    ja .Liequal_a
    addb $32, %al
.Liequal_a:
    cmpb $65, %dl
    jb .Liequal_b
    cmpb $90, %dl
    ja .Liequal_b
    addb $32, %dl
.Liequal_b:
    cmpb %dl, %al
    jne .Lequal_no
    testb %al, %al
    je .Lequal_yes
    incq %rcx
    jmp .Liequal_loop
.size a_iequal,.-a_iequal

.globl a_prefix
.type a_prefix,@function
# in: rdi string, rsi prefix | ret: rax length or -1
a_prefix:
    xorl %eax, %eax
.Lprefix_loop:
    movzbl (%rsi,%rax), %edx
    testb %dl, %dl
    je .Lprefix_done
    cmpb %dl, (%rdi,%rax)
    jne .Lprefix_no
    incq %rax
    jmp .Lprefix_loop
.Lprefix_no:
    movq $-1, %rax
.Lprefix_done:
    ret
.size a_prefix,.-a_prefix

.globl a_copy
.type a_copy,@function
# in: rdi destination, rsi source, rdx size | ret: rax end
a_copy:
    movq %rdx, %rcx
    rep movsb
    movq %rdi, %rax
    ret
.size a_copy,.-a_copy

.globl a_copy_z
.type a_copy_z,@function
# in: rdi destination, rsi NUL source, rdx capacity | ret: length or -1
a_copy_z:
    xorl %eax, %eax
    testq %rdx, %rdx
    je .Lcopy_z_bad
.Lcopy_z_loop:
    movb (%rsi,%rax), %cl
    movb %cl, (%rdi,%rax)
    testb %cl, %cl
    je .Lcopy_z_done
    incq %rax
    cmpq %rdx, %rax
    jb .Lcopy_z_loop
.Lcopy_z_bad:
    movq $-1, %rax
.Lcopy_z_done:
    ret
.size a_copy_z,.-a_copy_z

.globl a_u64
.type a_u64,@function
# Strict decimal. in: rdi | ret: rax value, rdx 0/-1
a_u64:
    xorl %eax, %eax
    xorl %ecx, %ecx
    movabsq $1844674407370955161, %r8
.Lu64_loop:
    movzbl (%rdi,%rcx), %edx
    testb %dl, %dl
    je .Lu64_end
    subl $48, %edx
    cmpl $9, %edx
    ja .Lu64_bad
    cmpq %r8, %rax
    ja .Lu64_bad
    jb .Lu64_add
    cmpl $5, %edx
    ja .Lu64_bad
.Lu64_add:
    imulq $10, %rax, %rax
    addq %rdx, %rax
    incq %rcx
    jmp .Lu64_loop
.Lu64_end:
    testq %rcx, %rcx
    je .Lu64_bad
    xorl %edx, %edx
    ret
.Lu64_bad:
    movq $-1, %rdx
    xorl %eax, %eax
    ret
.size a_u64,.-a_u64

.globl a_utoa
.type a_utoa,@function
# in: rdi value, rsi out>=21 bytes | ret: rax length
a_utoa:
    subq $40, %rsp
    movq %rdi, %rax
    xorl %ecx, %ecx
    movl $10, %r8d
.Lutoa_digits:
    xorl %edx, %edx
    divq %r8
    addb $48, %dl
    movb %dl, (%rsp,%rcx)
    incq %rcx
    testq %rax, %rax
    jne .Lutoa_digits
    movq %rcx, %rax
    xorl %edx, %edx
.Lutoa_copy:
    decq %rcx
    movb (%rsp,%rcx), %r8b
    movb %r8b, (%rsi,%rdx)
    incq %rdx
    testq %rcx, %rcx
    jne .Lutoa_copy
    movb $0, (%rsi,%rdx)
    addq $40, %rsp
    ret
.size a_utoa,.-a_utoa

.globl a_write
.type a_write,@function
# Complete bounded write with EINTR/partial handling. in: fd,buf,len
a_write:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq %rdi, %rbx
    movq %rsi, %r12
    movq %rdx, %r13
.Lwrite_loop:
    testq %r13, %r13
    je .Lwrite_done
    movl $1, %eax
    movq %rbx, %rdi
    movq %r12, %rsi
    movq %r13, %rdx
    syscall
    cmpq $-4, %rax
    je .Lwrite_loop
    testq %rax, %rax
    jle .Lwrite_return
    addq %rax, %r12
    subq %rax, %r13
    jmp .Lwrite_loop
.Lwrite_done:
    xorl %eax, %eax
.Lwrite_return:
    popq %r13
    popq %r12
    popq %rbx
    ret
.size a_write,.-a_write

.globl a_getenv
.type a_getenv,@function
# in: rdi name | ret: rax value pointer or 0
a_getenv:
    movq a_environ(%rip), %r8
.Lenv_next:
    movq (%r8), %r9
    testq %r9, %r9
    je .Lenv_none
    xorl %ecx, %ecx
.Lenv_cmp:
    movb (%rdi,%rcx), %dl
    testb %dl, %dl
    je .Lenv_equal
    cmpb %dl, (%r9,%rcx)
    jne .Lenv_advance
    incq %rcx
    jmp .Lenv_cmp
.Lenv_equal:
    cmpb $61, (%r9,%rcx)
    jne .Lenv_advance
    leaq 1(%r9,%rcx), %rax
    ret
.Lenv_advance:
    addq $8, %r8
    jmp .Lenv_next
.Lenv_none:
    xorl %eax, %eax
    ret
.size a_getenv,.-a_getenv

.globl a_ipv4
.type a_ipv4,@function
# in: rdi numeric IPv4, rsi out4 | ret: 0/-1
a_ipv4:
    xorl %ecx, %ecx
.Lip_octet:
    xorl %eax, %eax
    xorl %r8d, %r8d
.Lip_digit:
    movzbl (%rdi), %edx
    subl $48, %edx
    cmpl $9, %edx
    ja .Lip_stop
    imull $10, %eax, %eax
    addl %edx, %eax
    cmpl $255, %eax
    ja .Lip_bad
    incq %rdi
    incl %r8d
    cmpl $3, %r8d
    ja .Lip_bad
    jmp .Lip_digit
.Lip_stop:
    testl %r8d, %r8d
    je .Lip_bad
    movb %al, (%rsi,%rcx)
    incq %rcx
    cmpq $4, %rcx
    je .Lip_end
    cmpb $46, (%rdi)
    jne .Lip_bad
    incq %rdi
    jmp .Lip_octet
.Lip_end:
    cmpb $0, (%rdi)
    jne .Lip_bad
    xorl %eax, %eax
    ret
.Lip_bad:
    movq $-1, %rax
    ret
.size a_ipv4,.-a_ipv4

.globl a_random_id
.type a_random_id,@function
# in: rdi pointer to8 | ret: 0/-errno
a_random_id:
    movl $318, %eax
    movl $8, %esi
    xorl %edx, %edx
    syscall
    cmpq $-4, %rax
    je a_random_id
    cmpq $8, %rax
    jne .Lrandom_bad
    xorl %eax, %eax
    ret
.Lrandom_bad:
    movq $-5, %rax
    ret
.size a_random_id,.-a_random_id

.globl a_environ
.section .bss
.balign 8
a_environ: .skip 8
.section .note.GNU-stack,"",@progbits
