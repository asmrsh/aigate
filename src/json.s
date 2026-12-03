.include "include/aigate.inc"

.section .text

# Strict RFC 8259 tokenization. Private parser registers: r12=input,
# r13=length, r14=tokens, r15=capacity, rbx=cursor, rbp=token count.
# in: rdi, rsi, rdx, rcx | clobber: caller-saved | ret: rax count / -1 / -2
.globl json_parse
.type json_parse, @function
json_parse:
    pushq %rbx
    pushq %rbp
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq %rdi, %r12
    movq %rsi, %r13
    movq %rdx, %r14
    movq %rcx, %r15
    testq %rdi, %rdi
    jz .Lparse_public_bad
    movq %rdi, %rax
    addq %rsi, %rax
    jc .Lparse_public_bad
    testq %rcx, %rcx
    jz .Lparse_capacity_unchecked
    testq %rdx, %rdx
    jz .Lparse_public_bad
    movq %rcx, %rax
    shrq $59, %rax
    jnz .Lparse_public_bad
    movq %rcx, %rax
    shlq $5, %rax
    addq %rdx, %rax
    jc .Lparse_public_bad
.Lparse_capacity_unchecked:
    xorq %rbx, %rbx
    xorq %rbp, %rbp
    xorl %edi, %edi
    call j_parse_value
    movq %rdx, %rbx
    movq %rcx, %rbp
    testq %rax, %rax
    js .Lparse_public_done
    call j_skip_ws
    movq %rax, %rbx
    cmpq %r13, %rbx
    jne .Lparse_public_bad
    movq %rbp, %rax
    jmp .Lparse_public_done
.Lparse_public_bad:
    movq $-1, %rax
.Lparse_public_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbp
    popq %rbx
    ret
.size json_parse, .-json_parse

.type j_skip_ws, @function
j_skip_ws:
    movq %rbx, %rdx
.Lskip_ws_loop:
    cmpq %r13, %rdx
    jae .Lskip_ws_done
    movzbl (%r12,%rdx), %eax
    cmpb $32, %al
    je .Lskip_ws_advance
    cmpb $9, %al
    je .Lskip_ws_advance
    cmpb $10, %al
    je .Lskip_ws_advance
    cmpb $13, %al
    jne .Lskip_ws_done
.Lskip_ws_advance:
    incq %rdx
    jmp .Lskip_ws_loop
.Lskip_ws_done:
    movq %rdx, %rax
    ret
.size j_skip_ws, .-j_skip_ws

# Private recursive descent. Stack: depth, token index, start, kind, unused.
# Containers consume one depth level; up to 64 nested containers are accepted.
.type j_parse_value, @function
j_parse_value:
    pushq %rbx
    pushq %rbp
    subq $40, %rsp
    movq %rdi, 0(%rsp)
    call j_skip_ws
    movq %rax, %rbx
    cmpq %r13, %rbx
    jae .Lvalue_bad
    cmpq %r15, %rbp
    jae .Lvalue_capacity
    movq %rbp, 8(%rsp)
    movq %rbx, 16(%rsp)
    incq %rbp
    movzbl (%r12,%rbx), %eax
    cmpb $123, %al
    je .Lvalue_object
    cmpb $91, %al
    je .Lvalue_array
    cmpb $34, %al
    je .Lvalue_string
    cmpb $116, %al
    je .Lvalue_true
    cmpb $102, %al
    je .Lvalue_false
    cmpb $110, %al
    je .Lvalue_null
    cmpb $45, %al
    je .Lvalue_number
    cmpb $48, %al
    jb .Lvalue_bad
    cmpb $57, %al
    ja .Lvalue_bad
    jmp .Lvalue_number

.Lvalue_object:
    cmpq $64, 0(%rsp)
    jae .Lvalue_bad
    movq $J_OBJECT, 24(%rsp)
    incq %rbx
    call j_skip_ws
    movq %rax, %rbx
    cmpq %r13, %rbx
    jae .Lvalue_bad
    cmpb $125, (%r12,%rbx)
    je .Lcontainer_close
.Lobject_key:
    cmpq %r13, %rbx
    jae .Lvalue_bad
    cmpb $34, (%r12,%rbx)
    jne .Lvalue_bad
    movq 0(%rsp), %rdi
    incq %rdi
    call j_parse_value
    movq %rdx, %rbx
    movq %rcx, %rbp
    testq %rax, %rax
    js .Lvalue_done
    call j_skip_ws
    movq %rax, %rbx
    cmpq %r13, %rbx
    jae .Lvalue_bad
    cmpb $58, (%r12,%rbx)
    jne .Lvalue_bad
    incq %rbx
    movq 0(%rsp), %rdi
    incq %rdi
    call j_parse_value
    movq %rdx, %rbx
    movq %rcx, %rbp
    testq %rax, %rax
    js .Lvalue_done
    call j_skip_ws
    movq %rax, %rbx
    cmpq %r13, %rbx
    jae .Lvalue_bad
    movzbl (%r12,%rbx), %eax
    cmpb $125, %al
    je .Lcontainer_close
    cmpb $44, %al
    jne .Lvalue_bad
    incq %rbx
    call j_skip_ws
    movq %rax, %rbx
    jmp .Lobject_key

.Lvalue_array:
    cmpq $64, 0(%rsp)
    jae .Lvalue_bad
    movq $J_ARRAY, 24(%rsp)
    incq %rbx
    call j_skip_ws
    movq %rax, %rbx
    cmpq %r13, %rbx
    jae .Lvalue_bad
    cmpb $93, (%r12,%rbx)
    je .Lcontainer_close
.Larray_element:
    movq 0(%rsp), %rdi
    incq %rdi
    call j_parse_value
    movq %rdx, %rbx
    movq %rcx, %rbp
    testq %rax, %rax
    js .Lvalue_done
    call j_skip_ws
    movq %rax, %rbx
    cmpq %r13, %rbx
    jae .Lvalue_bad
    movzbl (%r12,%rbx), %eax
    cmpb $93, %al
    je .Lcontainer_close
    cmpb $44, %al
    jne .Lvalue_bad
    incq %rbx
    jmp .Larray_element
.Lcontainer_close:
    incq %rbx
    jmp .Lvalue_finish

.Lvalue_string:
    movq $J_STRING, 24(%rsp)
    incq %rbx
.Lstring_scan:
    cmpq %r13, %rbx
    jae .Lvalue_bad
    cmpb $34, (%r12,%rbx)
    je .Lstring_close
    leaq (%r12,%rbx), %rdi
    leaq (%r12,%r13), %rsi
    call j_decode_unit
    testq %rax, %rax
    js .Lvalue_bad
    movq %rdx, %rbx
    subq %r12, %rbx
    jmp .Lstring_scan
.Lstring_close:
    incq %rbx
    jmp .Lvalue_finish

.Lvalue_true:
    leaq 4(%rbx), %rax
    cmpq %r13, %rax
    ja .Lvalue_bad
    cmpl $0x65757274, (%r12,%rbx)
    jne .Lvalue_bad
    movq %rax, %rbx
    movq $J_TRUE, 24(%rsp)
    jmp .Lvalue_finish
.Lvalue_false:
    leaq 5(%rbx), %rax
    cmpq %r13, %rax
    ja .Lvalue_bad
    cmpl $0x736c6166, (%r12,%rbx)
    jne .Lvalue_bad
    cmpb $101, 4(%r12,%rbx)
    jne .Lvalue_bad
    movq %rax, %rbx
    movq $J_FALSE, 24(%rsp)
    jmp .Lvalue_finish
.Lvalue_null:
    leaq 4(%rbx), %rax
    cmpq %r13, %rax
    ja .Lvalue_bad
    cmpl $0x6c6c756e, (%r12,%rbx)
    jne .Lvalue_bad
    movq %rax, %rbx
    movq $J_NULL, 24(%rsp)
    jmp .Lvalue_finish

.Lvalue_number:
    movq $J_NUMBER, 24(%rsp)
    cmpb $45, (%r12,%rbx)
    jne .Lnumber_integer
    incq %rbx
    cmpq %r13, %rbx
    jae .Lvalue_bad
.Lnumber_integer:
    movzbl (%r12,%rbx), %eax
    cmpb $48, %al
    je .Lnumber_zero
    cmpb $49, %al
    jb .Lvalue_bad
    cmpb $57, %al
    ja .Lvalue_bad
.Lnumber_int_digits:
    incq %rbx
    cmpq %r13, %rbx
    jae .Lvalue_finish
    movzbl (%r12,%rbx), %eax
    subl $48, %eax
    cmpl $9, %eax
    jbe .Lnumber_int_digits
    jmp .Lnumber_fraction
.Lnumber_zero:
    incq %rbx
    cmpq %r13, %rbx
    jae .Lvalue_finish
.Lnumber_fraction:
    cmpb $46, (%r12,%rbx)
    jne .Lnumber_exponent
    incq %rbx
    cmpq %r13, %rbx
    jae .Lvalue_bad
    movzbl (%r12,%rbx), %eax
    subl $48, %eax
    cmpl $9, %eax
    ja .Lvalue_bad
.Lnumber_fraction_digits:
    incq %rbx
    cmpq %r13, %rbx
    jae .Lvalue_finish
    movzbl (%r12,%rbx), %eax
    subl $48, %eax
    cmpl $9, %eax
    jbe .Lnumber_fraction_digits
.Lnumber_exponent:
    movzbl (%r12,%rbx), %eax
    orb $32, %al
    cmpb $101, %al
    jne .Lvalue_finish
    incq %rbx
    cmpq %r13, %rbx
    jae .Lvalue_bad
    movzbl (%r12,%rbx), %eax
    cmpb $43, %al
    je .Lnumber_exponent_sign
    cmpb $45, %al
    jne .Lnumber_exponent_first
.Lnumber_exponent_sign:
    incq %rbx
    cmpq %r13, %rbx
    jae .Lvalue_bad
.Lnumber_exponent_first:
    movzbl (%r12,%rbx), %eax
    subl $48, %eax
    cmpl $9, %eax
    ja .Lvalue_bad
.Lnumber_exponent_digits:
    incq %rbx
    cmpq %r13, %rbx
    jae .Lvalue_finish
    movzbl (%r12,%rbx), %eax
    subl $48, %eax
    cmpl $9, %eax
    jbe .Lnumber_exponent_digits

.Lvalue_finish:
    movq 8(%rsp), %rax
    shlq $5, %rax
    addq %r14, %rax
    movq 24(%rsp), %rdx
    movq %rdx, JT_KIND(%rax)
    movq 16(%rsp), %rdx
    movq %rdx, JT_START(%rax)
    movq %rbx, JT_END(%rax)
    movq %rbp, JT_NEXT(%rax)
    xorl %eax, %eax
    jmp .Lvalue_done
.Lvalue_capacity:
    movq $-2, %rax
    jmp .Lvalue_done
.Lvalue_bad:
    movq $-1, %rax
.Lvalue_done:
    movq %rbx, %rdx
    movq %rbp, %rcx
    addq $40, %rsp
    popq %rbp
    popq %rbx
    ret
.size j_parse_value, .-j_parse_value

# Decode one JSON string unit. Cursor and exclusive end in rdi/rsi.
# Returns Unicode scalar in rax, next cursor in rdx; -1 rejects invalid input.
# No callee-saved registers are changed.
.type j_decode_unit, @function
j_decode_unit:
    cmpq %rsi, %rdi
    jae .Lunit_bad
    movzbl (%rdi), %eax
    cmpb $32, %al
    jb .Lunit_bad
    cmpb $34, %al
    je .Lunit_bad
    cmpb $92, %al
    je .Lunit_escape
    testb %al, %al
    js .Lunit_utf8
    leaq 1(%rdi), %rdx
    ret
.Lunit_escape:
    leaq 2(%rdi), %rdx
    cmpq %rsi, %rdx
    ja .Lunit_bad
    movzbl 1(%rdi), %eax
    cmpb $34, %al
    je .Lunit_simple
    cmpb $92, %al
    je .Lunit_simple
    cmpb $47, %al
    je .Lunit_simple
    cmpb $98, %al
    je .Lunit_backspace
    cmpb $102, %al
    je .Lunit_formfeed
    cmpb $110, %al
    je .Lunit_newline
    cmpb $114, %al
    je .Lunit_return
    cmpb $116, %al
    je .Lunit_tab
    cmpb $117, %al
    je .Lunit_unicode
    jmp .Lunit_bad
.Lunit_backspace:
    movl $8, %eax
    ret
.Lunit_formfeed:
    movl $12, %eax
    ret
.Lunit_newline:
    movl $10, %eax
    ret
.Lunit_return:
    movl $13, %eax
    ret
.Lunit_tab:
    movl $9, %eax
.Lunit_simple:
    ret
.Lunit_unicode:
    leaq 6(%rdi), %rdx
    cmpq %rsi, %rdx
    ja .Lunit_bad
    jmp j_decode_unicode

.Lunit_utf8:
    cmpb $0xc2, %al
    jb .Lunit_bad
    cmpb $0xdf, %al
    jbe .Lunit_utf8_two
    cmpb $0xef, %al
    jbe .Lunit_utf8_three
    cmpb $0xf4, %al
    jbe .Lunit_utf8_four
    jmp .Lunit_bad
.Lunit_utf8_two:
    leaq 2(%rdi), %rdx
    cmpq %rsi, %rdx
    ja .Lunit_bad
    movzbl 1(%rdi), %ecx
    movl %ecx, %r8d
    andl $0xc0, %r8d
    cmpl $0x80, %r8d
    jne .Lunit_bad
    andl $0x1f, %eax
    shll $6, %eax
    andl $0x3f, %ecx
    orl %ecx, %eax
    ret
.Lunit_utf8_three:
    leaq 3(%rdi), %rdx
    cmpq %rsi, %rdx
    ja .Lunit_bad
    movzbl 1(%rdi), %ecx
    movzbl 2(%rdi), %r8d
    movl %ecx, %r9d
    andl $0xc0, %r9d
    cmpl $0x80, %r9d
    jne .Lunit_bad
    movl %r8d, %r9d
    andl $0xc0, %r9d
    cmpl $0x80, %r9d
    jne .Lunit_bad
    andl $0x0f, %eax
    shll $12, %eax
    andl $0x3f, %ecx
    shll $6, %ecx
    orl %ecx, %eax
    andl $0x3f, %r8d
    orl %r8d, %eax
    cmpl $0x800, %eax
    jb .Lunit_bad
    cmpl $0xd800, %eax
    jb .Lunit_valid
    cmpl $0xdfff, %eax
    jbe .Lunit_bad
.Lunit_valid:
    ret
.Lunit_utf8_four:
    leaq 4(%rdi), %rdx
    cmpq %rsi, %rdx
    ja .Lunit_bad
    movzbl 1(%rdi), %ecx
    movzbl 2(%rdi), %r8d
    movzbl 3(%rdi), %r9d
    movl %ecx, %r10d
    andl $0xc0, %r10d
    cmpl $0x80, %r10d
    jne .Lunit_bad
    movl %r8d, %r10d
    andl $0xc0, %r10d
    cmpl $0x80, %r10d
    jne .Lunit_bad
    movl %r9d, %r10d
    andl $0xc0, %r10d
    cmpl $0x80, %r10d
    jne .Lunit_bad
    andl $7, %eax
    shll $18, %eax
    andl $0x3f, %ecx
    shll $12, %ecx
    orl %ecx, %eax
    andl $0x3f, %r8d
    shll $6, %r8d
    orl %r8d, %eax
    andl $0x3f, %r9d
    orl %r9d, %eax
    cmpl $0x10000, %eax
    jb .Lunit_bad
    cmpl $0x10ffff, %eax
    ja .Lunit_bad
    ret
.Lunit_bad:
    movq $-1, %rax
    ret
.size j_decode_unit, .-j_decode_unit

.type j_decode_unicode, @function
j_decode_unicode:
    subq $24, %rsp
    movq %rdi, 0(%rsp)
    movq %rsi, 8(%rsp)
    addq $2, %rdi
    call j_hex4
    testl %eax, %eax
    js .Lunicode_bad
    cmpl $0xd800, %eax
    jb .Lunicode_bmp
    cmpl $0xdfff, %eax
    ja .Lunicode_bmp
    cmpl $0xdbff, %eax
    ja .Lunicode_bad
    movl %eax, 16(%rsp)
    movq 0(%rsp), %rdi
    leaq 12(%rdi), %rdx
    cmpq 8(%rsp), %rdx
    ja .Lunicode_bad
    cmpb $92, 6(%rdi)
    jne .Lunicode_bad
    cmpb $117, 7(%rdi)
    jne .Lunicode_bad
    addq $8, %rdi
    call j_hex4
    cmpl $0xdc00, %eax
    jb .Lunicode_bad
    cmpl $0xdfff, %eax
    ja .Lunicode_bad
    subl $0xdc00, %eax
    movl 16(%rsp), %ecx
    subl $0xd800, %ecx
    shll $10, %ecx
    addl %ecx, %eax
    addl $0x10000, %eax
    movq 0(%rsp), %rdx
    addq $12, %rdx
    jmp .Lunicode_return
.Lunicode_bmp:
    movq 0(%rsp), %rdx
    addq $6, %rdx
    jmp .Lunicode_return
.Lunicode_bad:
    movq $-1, %rax
.Lunicode_return:
    addq $24, %rsp
    ret

.size j_decode_unicode, .-j_decode_unicode

# Read exactly four already-bounded hexadecimal characters.
.type j_hex4, @function
j_hex4:
    xorl %eax, %eax
    movl $4, %ecx
.Lhex4_loop:
    movzbl (%rdi), %edx
    subl $48, %edx
    cmpl $9, %edx
    jbe .Lhex4_digit
    movzbl (%rdi), %edx
    orl $32, %edx
    subl $97, %edx
    cmpl $5, %edx
    ja .Lhex4_bad
    addl $10, %edx
.Lhex4_digit:
    shll $4, %eax
    orl %edx, %eax
    incq %rdi
    decl %ecx
    jnz .Lhex4_loop
    ret
.Lhex4_bad:
    movl $-1, %eax
    ret
.size j_hex4, .-j_hex4

# Decode unescaped UTF-8 (control bytes are allowed for the JSON encoder).
.type j_raw_unit, @function
j_raw_unit:
    cmpq %rsi, %rdi
    jae .Lunit_bad
    movzbl (%rdi), %eax
    testb %al, %al
    js .Lunit_utf8
    leaq 1(%rdi), %rdx
    ret
.size j_raw_unit, .-j_raw_unit

# Pack a Unicode scalar as 1..4 little-endian UTF-8 bytes.
# in: edi | clobber: rax, rcx, rdx, r8 | ret: eax bytes, edx length
.type j_utf8_pack, @function
j_utf8_pack:
    movl %edi, %eax
    movl $1, %edx
    cmpl $0x7f, %edi
    jbe .Lpack_done
    cmpl $0x7ff, %edi
    ja .Lpack_three_or_four
    movl %edi, %eax
    shrl $6, %eax
    orl $0xc0, %eax
    movl %edi, %ecx
    andl $0x3f, %ecx
    orl $0x80, %ecx
    shll $8, %ecx
    orl %ecx, %eax
    movl $2, %edx
    ret
.Lpack_three_or_four:
    cmpl $0xffff, %edi
    ja .Lpack_four
    movl %edi, %eax
    shrl $12, %eax
    orl $0xe0, %eax
    movl %edi, %ecx
    shrl $6, %ecx
    andl $0x3f, %ecx
    orl $0x80, %ecx
    shll $8, %ecx
    orl %ecx, %eax
    movl %edi, %ecx
    andl $0x3f, %ecx
    orl $0x80, %ecx
    shll $16, %ecx
    orl %ecx, %eax
    movl $3, %edx
    ret
.Lpack_four:
    movl %edi, %eax
    shrl $18, %eax
    orl $0xf0, %eax
    movl %edi, %ecx
    shrl $12, %ecx
    andl $0x3f, %ecx
    orl $0x80, %ecx
    shll $8, %ecx
    orl %ecx, %eax
    movl %edi, %ecx
    shrl $6, %ecx
    andl $0x3f, %ecx
    orl $0x80, %ecx
    shll $16, %ecx
    orl %ecx, %eax
    movl %edi, %ecx
    andl $0x3f, %ecx
    orl $0x80, %ecx
    shll $24, %ecx
    orl %ecx, %eax
    movl $4, %edx
.Lpack_done:
    ret
.size j_utf8_pack, .-j_utf8_pack

# Decode a validated string token, without a trailing NUL. A failure never
# returns a truncated success; callers must discard output when rax is negative.
# in: rdi bytes, rsi token, rdx out, rcx capacity | ret: rax length / -1 / -2
.globl json_string
.type json_string, @function
json_string:
    pushq %rbx
    pushq %rbp
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq %rdx, %r14
    movq %rcx, %r15
    xorq %rbx, %rbx
    cmpq $J_STRING, JT_KIND(%rsi)
    jne .Ldecode_public_bad
    movq JT_START(%rsi), %rax
    movq JT_END(%rsi), %rdx
    cmpq %rax, %rdx
    jbe .Ldecode_public_bad
    subq %rax, %rdx
    cmpq $2, %rdx
    jb .Ldecode_public_bad
    leaq (%rdi,%rax), %r12
    movq JT_END(%rsi), %rbp
    addq %rdi, %rbp
    decq %rbp
    cmpb $34, (%r12)
    jne .Ldecode_public_bad
    cmpb $34, (%rbp)
    jne .Ldecode_public_bad
    incq %r12
.Ldecode_public_loop:
    cmpq %rbp, %r12
    je .Ldecode_public_success
    ja .Ldecode_public_bad
    movq %r12, %rdi
    movq %rbp, %rsi
    call j_decode_unit
    testq %rax, %rax
    js .Ldecode_public_bad
    movq %rdx, %r12
    movl %eax, %edi
    call j_utf8_pack
    leaq (%rbx,%rdx), %rcx
    cmpq %r15, %rcx
    ja .Ldecode_public_capacity
.Ldecode_public_write:
    movb %al, (%r14,%rbx)
    incq %rbx
    shrl $8, %eax
    decl %edx
    jnz .Ldecode_public_write
    jmp .Ldecode_public_loop
.Ldecode_public_success:
    movq %rbx, %rax
    jmp .Ldecode_public_done
.Ldecode_public_capacity:
    movq $-2, %rax
    jmp .Ldecode_public_done
.Ldecode_public_bad:
    movq $-1, %rax
.Ldecode_public_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbp
    popq %rbx
    ret
.size json_string, .-json_string

# Find a direct object member by decoded UTF-8 key; nested keys are skipped.
# in: rdi bytes, rsi tokens, rdx object index, rcx key, r8 key len
# ret: rax value token index / -1 (first matching member wins)
.globl json_find
.type json_find, @function
json_find:
    pushq %rbx
    pushq %rbp
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $40, %rsp
    movq %rdi, %r12
    movq %rsi, %r13
    movq %rcx, %r14
    movq %r8, %r15
    movq %rdx, %rax
    shlq $5, %rax
    addq %r13, %rax
    cmpq $J_OBJECT, JT_KIND(%rax)
    jne .Lfind_bad
    movq JT_NEXT(%rax), %rbp
    leaq 1(%rdx), %rbx
.Lfind_member:
    cmpq %rbp, %rbx
    jae .Lfind_bad
    movq %rbx, %rax
    shlq $5, %rax
    addq %r13, %rax
    cmpq $J_STRING, JT_KIND(%rax)
    jne .Lfind_bad
    movq JT_NEXT(%rax), %rcx
    cmpq %rbx, %rcx
    jbe .Lfind_bad
    cmpq %rbp, %rcx
    jae .Lfind_bad
    movq %rcx, 0(%rsp)
    movq JT_START(%rax), %rcx
    leaq 1(%r12,%rcx), %rcx
    movq %rcx, 8(%rsp)
    movq JT_END(%rax), %rcx
    leaq -1(%r12,%rcx), %rcx
    movq %rcx, 16(%rsp)
    movq $0, 24(%rsp)
.Lfind_unit:
    movq 8(%rsp), %rdi
    cmpq 16(%rsp), %rdi
    je .Lfind_key_end
    ja .Lfind_bad
    movq 16(%rsp), %rsi
    call j_decode_unit
    testq %rax, %rax
    js .Lfind_bad
    movq %rdx, 8(%rsp)
    movl %eax, %edi
    call j_utf8_pack
    movq 24(%rsp), %r9
.Lfind_bytes:
    cmpq %r15, %r9
    jae .Lfind_skip
    cmpb (%r14,%r9), %al
    jne .Lfind_skip
    incq %r9
    shrl $8, %eax
    decl %edx
    jnz .Lfind_bytes
    movq %r9, 24(%rsp)
    jmp .Lfind_unit
.Lfind_key_end:
    movq 24(%rsp), %rax
    cmpq %r15, %rax
    jne .Lfind_skip
    movq 0(%rsp), %rax
    jmp .Lfind_done
.Lfind_skip:
    movq 0(%rsp), %rax
    movq %rax, %rdx
    shlq $5, %rax
    addq %r13, %rax
    movq JT_NEXT(%rax), %rbx
    cmpq %rdx, %rbx
    jbe .Lfind_bad
    jmp .Lfind_member
.Lfind_bad:
    movq $-1, %rax
.Lfind_done:
    addq $40, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbp
    popq %rbx
    ret
.size json_find, .-json_find

# Checked unsigned decimal integer, rejecting fractional/exponent/negative forms.
# in: rdi bytes, rsi token | ret: rax value, rdx 0 / -1
.globl json_u64
.type json_u64, @function
json_u64:
    cmpq $J_NUMBER, JT_KIND(%rsi)
    jne .Lu64_bad
    movq JT_START(%rsi), %r10
    movq JT_END(%rsi), %r11
    cmpq %r11, %r10
    jae .Lu64_bad
    movabsq $1844674407370955161, %r8
    xorl %eax, %eax
.Lu64_loop:
    movzbl (%rdi,%r10), %ecx
    subl $48, %ecx
    cmpl $9, %ecx
    ja .Lu64_bad
    cmpq %r8, %rax
    ja .Lu64_bad
    jb .Lu64_accumulate
    cmpl $5, %ecx
    ja .Lu64_bad
.Lu64_accumulate:
    imulq $10, %rax, %rax
    addq %rcx, %rax
    incq %r10
    cmpq %r11, %r10
    jb .Lu64_loop
    xorl %edx, %edx
    ret
.Lu64_bad:
    movq $-1, %rdx
    xorl %eax, %eax
    ret
.size json_u64, .-json_u64

# Encode valid UTF-8 as a quoted JSON string, without a trailing NUL.
# in: rdi bytes, rsi len, rdx out, rcx capacity | ret: rax length / -1 / -2
.globl json_escape
.type json_escape, @function
json_escape:
    pushq %rbx
    pushq %rbp
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq %rdi, %r12
    movq %rdi, %rbp
    addq %rsi, %rbp
    jc .Lescape_bad
    movq %rdx, %r14
    movq %rcx, %r15
    cmpq $2, %r15
    jb .Lescape_capacity
    movb $34, (%r14)
    movq $1, %rbx
.Lescape_loop:
    cmpq %rbp, %r12
    je .Lescape_close
    movq %r12, %rdi
    movq %rbp, %rsi
    call j_raw_unit
    testq %rax, %rax
    js .Lescape_bad
    movq %rdx, %r12
    cmpl $34, %eax
    je .Lescape_slash
    cmpl $92, %eax
    je .Lescape_slash
    cmpl $32, %eax
    jb .Lescape_control
    movl %eax, %edi
    call j_utf8_pack
    jmp .Lescape_write_packed
.Lescape_slash:
    shll $8, %eax
    orl $92, %eax
    movl $2, %edx
    jmp .Lescape_write_packed
.Lescape_control:
    cmpl $8, %eax
    je .Lescape_b
    cmpl $9, %eax
    je .Lescape_t
    cmpl $10, %eax
    je .Lescape_n
    cmpl $12, %eax
    je .Lescape_f
    cmpl $13, %eax
    je .Lescape_r
    leaq 7(%rbx), %rcx
    cmpq %r15, %rcx
    ja .Lescape_capacity
    movl $0x3030755c, (%r14,%rbx)
    movl %eax, %ecx
    shrl $4, %ecx
    addb $48, %cl
    movb %cl, 4(%r14,%rbx)
    andl $15, %eax
    cmpl $10, %eax
    jb .Lescape_hex_digit
    addl $39, %eax
.Lescape_hex_digit:
    addb $48, %al
    movb %al, 5(%r14,%rbx)
    addq $6, %rbx
    jmp .Lescape_loop
.Lescape_b:
    movl $0x625c, %eax
    jmp .Lescape_short
.Lescape_t:
    movl $0x745c, %eax
    jmp .Lescape_short
.Lescape_n:
    movl $0x6e5c, %eax
    jmp .Lescape_short
.Lescape_f:
    movl $0x665c, %eax
    jmp .Lescape_short
.Lescape_r:
    movl $0x725c, %eax
.Lescape_short:
    movl $2, %edx
.Lescape_write_packed:
    leaq 1(%rbx,%rdx), %rcx
    cmpq %r15, %rcx
    ja .Lescape_capacity
.Lescape_write_byte:
    movb %al, (%r14,%rbx)
    incq %rbx
    shrl $8, %eax
    decl %edx
    jnz .Lescape_write_byte
    jmp .Lescape_loop
.Lescape_close:
    movb $34, (%r14,%rbx)
    leaq 1(%rbx), %rax
    jmp .Lescape_done
.Lescape_capacity:
    movq $-2, %rax
    jmp .Lescape_done
.Lescape_bad:
    movq $-1, %rax
.Lescape_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbp
    popq %rbx
    ret
.size json_escape, .-json_escape

# Bounded output buffer: destination, capacity, written count, sticky error.
# rdi=source, rsi=length, rdx=buffer -> rax=0 or a negative error.
.globl json_emit
.type json_emit,@function
json_emit:
    movq 24(%rdx), %rax
    testq %rax, %rax
    jnz .Lemit_done
    movq 16(%rdx), %rax
    movq 8(%rdx), %rcx
    subq %rax, %rcx
    jc .Lemit_full
    cmpq %rcx, %rsi
    ja .Lemit_full
    movq %rsi, %rcx
    movq %rdi, %rsi
    movq (%rdx), %rdi
    addq %rax, %rdi
    addq %rcx, 16(%rdx)
    rep movsb
    xorl %eax, %eax
.Lemit_done:
    ret
.Lemit_full:
    movq $-28, %rax
    movq %rax, 24(%rdx)
    ret
.size json_emit,.-json_emit

# Compare a decoded token to bytes. rdi=index, rsi=expected, rdx=expected length,
# rcx=JSON text, r8=tokens -> rax=0/1.
.globl json_string_equals
.type json_string_equals,@function
json_string_equals:
    pushq %rbx
    pushq %r12
    subq $264, %rsp
    movq %rsi, %rbx
    movq %rdx, %r12
    testq %rdi, %rdi
    js .Lstring_equals_no
    shlq $5, %rdi
    leaq (%r8,%rdi), %rsi
    movq %rcx, %rdi
    movq %rsp, %rdx
    movl $256, %ecx
    call json_string
    cmpq %r12, %rax
    jne .Lstring_equals_no
    movq %rsp, %rdi
    movq %rbx, %rsi
    movq %r12, %rcx
    repe cmpsb
    sete %al
    movzbl %al, %eax
    jmp .Lstring_equals_done
.Lstring_equals_no:
    xorl %eax, %eax
.Lstring_equals_done:
    addq $264, %rsp
    popq %r12
    popq %rbx
    ret
.size json_string_equals,.-json_string_equals

# Check an object's direct keys against a NUL-separated, double-NUL-terminated list.
# rdi=object index, rsi=allowed keys, rdx=JSON text, rcx=tokens -> rax=0/-95.
.globl json_check_keys
.type json_check_keys,@function
json_check_keys:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    subq $16, %rsp
    movq %rdi, 0(%rsp)
    movq %rdi, %rbx
    movq %rsi, %r13
    movq %rdx, %rbp
    movq %rcx, %r12
    testq %rdi, %rdi
    js .Lkeys_bad
    shlq $5, %rdi
    cmpq $J_OBJECT, JT_KIND(%r12,%rdi)
    jne .Lkeys_bad
    movq JT_NEXT(%r12,%rdi), %r14
    incq %rbx
.Lkeys_next:
    cmpq %r14, %rbx
    jae .Lkeys_ok
    movq %r13, %rsi
.Lkeys_scan:
    cmpb $0, (%rsi)
    je .Lkeys_bad
    xorl %edx, %edx
.Lkeys_len:
    cmpb $0, (%rsi,%rdx)
    je .Lkeys_compare
    incq %rdx
    jmp .Lkeys_len
.Lkeys_compare:
    pushq %rsi
    pushq %rdx
    movq %rbx, %rdi
    movq %rbp, %rcx
    movq %r12, %r8
    call json_string_equals
    popq %rdx
    popq %rsi
    testq %rax, %rax
    jnz .Lkeys_match
    leaq 1(%rsi,%rdx), %rsi
    jmp .Lkeys_scan
.Lkeys_match:
    movq %rdx, %r8
    movq %rsi, %rcx
    movq 0(%rsp), %rdx
    movq %r12, %rsi
    movq %rbp, %rdi
    call json_find
    leaq 1(%rbx), %rdx
    cmpq %rdx, %rax
    jne .Lkeys_bad
    shlq $5, %rdx
    movq JT_NEXT(%r12,%rdx), %rbx
    jmp .Lkeys_next
.Lkeys_ok:
    xorl %eax, %eax
    jmp .Lkeys_done
.Lkeys_bad:
    movq $-95, %rax
.Lkeys_done:
    addq $16, %rsp
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size json_check_keys,.-json_check_keys

.section .note.GNU-stack,"",@progbits
