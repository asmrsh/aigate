.include "include/aigate.inc"
.include "include/http.inc"
.include "include/config.inc"

.equ H_HEAD_MAX, 65536
.equ H_BODY_MAX, 16777216
.equ H_CAPTURE_MAX, 1048576
.equ H_OUT_MAX, 131072

.section .text

# Blocking sockets have bounded kernel timeouts. MSG_NOSIGNAL prevents a
# disconnected peer from terminating a worker. EAGAIN is a timeout, not a loop.
.type h_send, @function
h_send:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq %rdi, %rbx
    movq %rsi, %r12
    movq %rdx, %r13
.Hsend_loop:
    testq %r13, %r13
    jz .Hsend_ok
    movl $44, %eax
    movq %rbx, %rdi
    movq %r12, %rsi
    movq %r13, %rdx
    movl $0x4000, %r10d
    xorl %r8d, %r8d
    xorl %r9d, %r9d
    syscall
    cmpq $-4, %rax
    je .Hsend_loop
    testq %rax, %rax
    jle .Hsend_bad
    addq %rax, %r12
    subq %rax, %r13
    jmp .Hsend_loop
.Hsend_ok:
    xorl %eax, %eax
    jmp .Hsend_done
.Hsend_bad:
    testq %rax, %rax
    js .Hsend_done
    movq $-5, %rax
.Hsend_done:
    popq %r13
    popq %r12
    popq %rbx
    ret
.size h_send, .-h_send

.type h_timeout, @function
h_timeout:
    pushq %rbx
    movq %rdi, %rbx
    movl $54, %eax
    movl $1, %esi
    movl $20, %edx
    leaq cfg_timeout(%rip), %r10
    movl $16, %r8d
    syscall
    testq %rax, %rax
    js .Htimeout_done
    movl $54, %eax
    movq %rbx, %rdi
    movl $1, %esi
    movl $21, %edx
    leaq cfg_timeout(%rip), %r10
    movl $16, %r8d
    syscall
.Htimeout_done:
    popq %rbx
    ret
.size h_timeout, .-h_timeout

# Reader is private to one worker request. Fill preserves bytes read beyond a
# header or chunk boundary, so TCP packet boundaries never become HTTP framing.
.type h_fill, @function
h_fill:
    movq h_read_pos(%rip), %rax
    cmpq h_read_len(%rip), %rax
    jb .Hfill_ready
.Hfill_again:
    movq $0, h_io_errno(%rip)
    xorl %eax, %eax
    movq h_read_fd(%rip), %rdi
    leaq h_read_buf(%rip), %rsi
    movl $65536, %edx
    syscall
    cmpq $-4, %rax
    je .Hfill_again
    testq %rax, %rax
    js .Hfill_error
    jz .Hfill_done
    movq %rax, h_read_len(%rip)
    movq $0, h_read_pos(%rip)
.Hfill_ready:
    movq $1, %rax
.Hfill_done:
    ret
.Hfill_error:
    movq %rax, h_io_errno(%rip)
    ret
.size h_fill, .-h_fill

.type h_byte, @function
h_byte:
    subq $8, %rsp
    call h_fill
    testq %rax, %rax
    jle .Hbyte_bad
    movq h_read_pos(%rip), %rdx
    leaq h_read_buf(%rip), %rcx
    movzbl (%rcx,%rdx), %eax
    incq %rdx
    movq %rdx, h_read_pos(%rip)
    addq $8, %rsp
    ret
.Hbyte_bad:
    movq $-1, %rax
    addq $8, %rsp
    ret
.size h_byte, .-h_byte

# Read exactly rsi bytes to rdi, consuming the reader's residual buffer first.
.type h_exact, @function
h_exact:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq %rdi, %r12
    movq %rsi, %r13
.Hexact_loop:
    testq %r13, %r13
    jz .Hexact_ok
    call h_fill
    testq %rax, %rax
    jle .Hexact_bad
    movq h_read_pos(%rip), %rbx
    movq h_read_len(%rip), %rdx
    subq %rbx, %rdx
    cmpq %r13, %rdx
    cmovaq %r13, %rdx
    movq %r12, %rdi
    leaq h_read_buf(%rip), %rsi
    addq %rbx, %rsi
    movq %rdx, %rbx
    call a_copy
    addq %rbx, %r12
    subq %rbx, %r13
    addq %rbx, h_read_pos(%rip)
    jmp .Hexact_loop
.Hexact_ok:
    xorl %eax, %eax
    jmp .Hexact_done
.Hexact_bad:
    movq $-1, %rax
.Hexact_done:
    popq %r13
    popq %r12
    popq %rbx
    ret
.size h_exact, .-h_exact

# Read a complete CRLF-delimited header block. rdi=destination (65537 bytes).
.type h_head, @function
h_head:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    movq %rdi, %r12
    xorl %ebx, %ebx
.Hhead_loop:
    cmpq $H_HEAD_MAX, %rbx
    jae .Hhead_large
    call h_byte
    testq %rax, %rax
    js .Hhead_error
    testb %al, %al
    jz .Hhead_error
    movb %al, (%r12,%rbx)
    incq %rbx
    cmpq $4, %rbx
    jb .Hhead_loop
    cmpl $0x0a0d0a0d, -4(%r12,%rbx)
    jne .Hhead_loop
    movb $0, (%r12,%rbx)
    movq %rbx, %rax
    jmp .Hhead_done
.Hhead_large:
    movq $-431, %rax
    jmp .Hhead_done
.Hhead_error:
    movq $-400, %rax
.Hhead_done:
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret
.size h_head, .-h_head

# NUL-terminate one bounded CRLF line; rax=next line or 0.
.type h_split_line, @function
h_split_line:
    movq %rdi, %rax
.Hsplit_loop:
    leaq 1(%rax), %rdx
    cmpq %rsi, %rdx
    jae .Hsplit_bad
    movzbl (%rax), %ecx
    testb %cl, %cl
    jz .Hsplit_bad
    cmpb $13, %cl
    je .Hsplit_cr
    cmpb $10, %cl
    je .Hsplit_bad
    incq %rax
    jmp .Hsplit_loop
.Hsplit_cr:
    cmpb $10, 1(%rax)
    jne .Hsplit_bad
    movb $0, (%rax)
    addq $2, %rax
    ret
.Hsplit_bad:
    xorl %eax, %eax
    ret
.size h_split_line, .-h_split_line

# RFC 9110 token byte. in: edi; ret: eax boolean.
.type h_tchar, @function
h_tchar:
    leal -48(%rdi), %eax
    cmpl $9, %eax
    jbe .Htchar_yes
    movl %edi, %eax
    orl $32, %eax
    subl $97, %eax
    cmpl $25, %eax
    jbe .Htchar_yes
    leaq h_token_chars(%rip), %rcx
.Htchar_symbol:
    movzbl (%rcx), %eax
    testl %eax, %eax
    jz .Htchar_no
    cmpl %edi, %eax
    je .Htchar_yes
    incq %rcx
    jmp .Htchar_symbol
.Htchar_yes:
    movl $1, %eax
    ret
.Htchar_no:
    xorl %eax, %eax
    ret
.size h_tchar, .-h_tchar

# Parse headers in place. rdi=first header, rsi=end, rdx=pairs,
# rcx=0 request / 1 response. Framing metadata is worker-local.
.type h_headers, @function
h_headers:
    pushq %rbx
    pushq %rbp
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $24, %rsp
    movq %rdi, %r12
    movq %rsi, %r13
    movq %rdx, %r14
    movq %rcx, 0(%rsp)
    xorl %r15d, %r15d
    movq $-1, h_cl(%rip)
    movq $0, h_te(%rip)
    movq $0, h_type(%rip)
    movq $0, h_auth(%rip)
    movq $0, h_auth_len(%rip)
    movq $0, h_expect(%rip)
    movq $0, h_upgrade(%rip)
    movq $0, h_connection(%rip)
    movq $0, h_host(%rip)
.Hheaders_line:
    movq %r12, %rdi
    movq %r13, %rsi
    call h_split_line
    testq %rax, %rax
    jz .Hheaders_bad
    movq %rax, 8(%rsp)
    cmpb $0, (%r12)
    je .Hheaders_finish
    cmpq $256, %r15
    jae .Hheaders_large
    movq %r12, %rbx
.Hheader_name:
    movzbl (%rbx), %edi
    cmpb $58, %dil
    je .Hheader_colon
    call h_tchar
    testl %eax, %eax
    jz .Hheaders_bad
    movzbl (%rbx), %eax
    cmpb $65, %al
    jb .Hheader_name_next
    cmpb $90, %al
    ja .Hheader_name_next
    addb $32, (%rbx)
.Hheader_name_next:
    incq %rbx
    jmp .Hheader_name
.Hheader_colon:
    cmpq %r12, %rbx
    je .Hheaders_bad
    movb $0, (%rbx)
    incq %rbx
.Hheader_leading:
    cmpb $32, (%rbx)
    je .Hheader_leading_advance
    cmpb $9, (%rbx)
    jne .Hheader_value
.Hheader_leading_advance:
    incq %rbx
    jmp .Hheader_leading
.Hheader_value:
    movq %rbx, %rbp
.Hheader_value_scan:
    movzbl (%rbp), %eax
    testb %al, %al
    jz .Hheader_trim
    cmpb $127, %al
    je .Hheaders_bad
    cmpb $32, %al
    jae .Hheader_value_next
    cmpb $9, %al
    jne .Hheaders_bad
.Hheader_value_next:
    incq %rbp
    jmp .Hheader_value_scan
.Hheader_trim:
    cmpq %rbx, %rbp
    jbe .Hheader_record
    cmpb $32, -1(%rbp)
    je .Hheader_trim_byte
    cmpb $9, -1(%rbp)
    jne .Hheader_record
.Hheader_trim_byte:
    decq %rbp
    movb $0, (%rbp)
    jmp .Hheader_trim
.Hheader_record:
    movq %r15, %rax
    shlq $4, %rax
    movq %r12, (%r14,%rax)
    movq %rbx, 8(%r14,%rax)
    incq %r15
    movq %r12, %rdi
    leaq h_content_length(%rip), %rsi
    call a_equal
    testl %eax, %eax
    jnz .Hheader_cl
    movq %r12, %rdi
    leaq h_transfer_encoding(%rip), %rsi
    call a_equal
    testl %eax, %eax
    jnz .Hheader_te
    movq %r12, %rdi
    leaq h_content_type(%rip), %rsi
    call a_equal
    testl %eax, %eax
    jnz .Hheader_type
    movq %r12, %rdi
    leaq h_connection_name(%rip), %rsi
    call a_equal
    testl %eax, %eax
    jnz .Hheader_connection
    movq %r12, %rdi
    leaq h_upgrade_name(%rip), %rsi
    call a_equal
    testl %eax, %eax
    jnz .Hheader_upgrade
    cmpq $0, 0(%rsp)
    jne .Hheader_next
    movq %r12, %rdi
    leaq h_host_name(%rip), %rsi
    call a_equal
    testl %eax, %eax
    jnz .Hheader_host
    movq %r12, %rdi
    leaq h_expect_name(%rip), %rsi
    call a_equal
    testl %eax, %eax
    jnz .Hheader_expect
    movq %r12, %rdi
    leaq h_authorization(%rip), %rsi
    call a_equal
    testl %eax, %eax
    jnz .Hheader_bearer
    movq %r12, %rdi
    leaq h_x_api_key(%rip), %rsi
    call a_equal
    testl %eax, %eax
    jnz .Hheader_auth
    movq %r12, %rdi
    leaq h_x_goog_api_key(%rip), %rsi
    call a_equal
    testl %eax, %eax
    jnz .Hheader_auth
    jmp .Hheader_next
.Hheader_cl:
    cmpq $-1, h_cl(%rip)
    jne .Hheaders_bad
    movq %rbx, %rdi
    call a_u64
    testq %rdx, %rdx
    jnz .Hheaders_bad
    testq %rax, %rax
    js .Hheaders_bad
    movq %rax, h_cl(%rip)
    jmp .Hheader_next
.Hheader_te:
    cmpq $0, h_te(%rip)
    jne .Hheaders_bad
    movq %rbx, %rdi
    leaq h_chunked(%rip), %rsi
    call a_iequal
    testl %eax, %eax
    jz .Hheaders_bad
    movq $1, h_te(%rip)
    jmp .Hheader_next
.Hheader_type:
    movq %rbx, h_type(%rip)
    jmp .Hheader_next
.Hheader_connection:
    cmpq $0, h_connection(%rip)
    jne .Hheaders_bad
    movq %rbx, h_connection(%rip)
    jmp .Hheader_next
.Hheader_upgrade:
    movq %rbx, %rdi
    leaq h_websocket(%rip), %rsi
    call a_iequal
    testl %eax, %eax
    jz .Hheaders_bad
    movq $1, h_upgrade(%rip)
    jmp .Hheader_next
.Hheader_host:
    cmpq $0, h_host(%rip)
    jne .Hheaders_bad
    cmpb $0, (%rbx)
    je .Hheaders_bad
    movq %rbx, h_host(%rip)
    jmp .Hheader_next
.Hheader_expect:
    movq %rbx, %rdi
    leaq h_continue_value(%rip), %rsi
    call a_iequal
    testl %eax, %eax
    jz .Hheaders_expect_bad
    movq $1, h_expect(%rip)
    jmp .Hheader_next
.Hheader_bearer:
    movq %rbx, %rdi
    call a_strlen
    cmpq $7, %rax
    jbe .Hheaders_auth_bad
    movq %rbx, %rdi
    leaq h_bearer(%rip), %rsi
    movl $6, %ecx
.Hbearer_prefix:
    movzbl (%rdi), %eax
    orl $32, %eax
    cmpb (%rsi), %al
    jne .Hheaders_auth_bad
    incq %rdi
    incq %rsi
    decl %ecx
    jnz .Hbearer_prefix
    cmpb $32, (%rdi)
    jne .Hheaders_auth_bad
    leaq 7(%rbx), %rbx
.Hheader_auth:
    cmpq $0, h_auth(%rip)
    jne .Hheaders_bad
    movq %rbx, %rdi
    call a_strlen
    testq %rax, %rax
    jz .Hheaders_auth_bad
    movq %rbx, h_auth(%rip)
    movq %rax, h_auth_len(%rip)
.Hheader_next:
    movq 8(%rsp), %r12
    jmp .Hheaders_line
.Hheaders_finish:
    cmpq $0, h_te(%rip)
    je .Hheaders_ok
    cmpq $-1, h_cl(%rip)
    jne .Hheaders_bad
.Hheaders_ok:
    movq %r15, h_header_count(%rip)
    xorl %eax, %eax
    jmp .Hheaders_done
.Hheaders_large:
    movq $-431, %rax
    jmp .Hheaders_done
.Hheaders_expect_bad:
    movq $-417, %rax
    jmp .Hheaders_done
.Hheaders_auth_bad:
    movq $-401, %rax
    jmp .Hheaders_done
.Hheaders_bad:
    movq $-400, %rax
.Hheaders_done:
    addq $24, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbp
    popq %rbx
    ret
.size h_headers, .-h_headers

# Read a chunk-size/trailer line into h_line (max 8192, no CRLF in returned len).
.type h_read_line, @function
h_read_line:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    leaq h_line(%rip), %r12
    xorl %ebx, %ebx
.Hline_loop:
    cmpq $8192, %rbx
    jae .Hline_bad
    call h_byte
    testq %rax, %rax
    js .Hline_bad
    cmpb $13, %al
    je .Hline_cr
    cmpb $10, %al
    je .Hline_bad
    testb %al, %al
    jz .Hline_bad
    movb %al, (%r12,%rbx)
    incq %rbx
    jmp .Hline_loop
.Hline_cr:
    call h_byte
    cmpb $10, %al
    jne .Hline_bad
    movb $0, (%r12,%rbx)
    movq %rbx, h_line_len(%rip)
    movq %rbx, %rax
    jmp .Hline_done
.Hline_bad:
    movq $-1, %rax
.Hline_done:
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret
.size h_read_line, .-h_read_line

.type h_chunk_size, @function
h_chunk_size:
    leaq h_line(%rip), %rdi
    xorl %eax, %eax
    xorl %ecx, %ecx
.Hchunk_digit:
    movzbl (%rdi,%rcx), %edx
    testb %dl, %dl
    jz .Hchunk_number_end
    cmpb $59, %dl
    je .Hchunk_extension
    subl $48, %edx
    cmpl $9, %edx
    jbe .Hchunk_accumulate
    movzbl (%rdi,%rcx), %edx
    orl $32, %edx
    subl $97, %edx
    cmpl $5, %edx
    ja .Hchunk_size_bad
    addl $10, %edx
.Hchunk_accumulate:
    movq %rax, %r8
    shrq $59, %r8
    jnz .Hchunk_size_bad
    shlq $4, %rax
    addq %rdx, %rax
    testq %rax, %rax
    js .Hchunk_size_bad
    incq %rcx
    jmp .Hchunk_digit
.Hchunk_extension:
    testq %rcx, %rcx
    jz .Hchunk_size_bad
.Hchunk_extension_scan:
    incq %rcx
    movzbl (%rdi,%rcx), %edx
    testb %dl, %dl
    jz .Hchunk_size_done
    cmpb $32, %dl
    jb .Hchunk_size_bad
    cmpb $127, %dl
    jae .Hchunk_size_bad
    jmp .Hchunk_extension_scan
.Hchunk_number_end:
    testq %rcx, %rcx
    jz .Hchunk_size_bad
.Hchunk_size_done:
    ret
.Hchunk_size_bad:
    movq $-1, %rax
    ret
.size h_chunk_size, .-h_chunk_size

.type h_chunk_crlf, @function
h_chunk_crlf:
    subq $8, %rsp
    call h_byte
    cmpq $13, %rax
    jne .Hcrlf_bad
    call h_byte
    cmpq $10, %rax
    jne .Hcrlf_bad
    xorl %eax, %eax
    addq $8, %rsp
    ret
.Hcrlf_bad:
    movq $-1, %rax
    addq $8, %rsp
    ret
.size h_chunk_crlf, .-h_chunk_crlf

# Validate a trailer line before dropping/forwarding it. Framing, routing and
# authentication fields are forbidden in trailers.
.type h_trailer, @function
h_trailer:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    leaq h_line(%rip), %rbx
    movq %rbx, %r12
.Htrailer_name:
    movzbl (%r12), %edi
    cmpb $58, %dil
    je .Htrailer_colon
    call h_tchar
    testl %eax, %eax
    jz .Htrailer_bad
    incq %r12
    jmp .Htrailer_name
.Htrailer_colon:
    cmpq %rbx, %r12
    je .Htrailer_bad
    movb $0, (%r12)
    leaq h_forbidden_trailers(%rip), %rbx
.Htrailer_forbidden:
    movq (%rbx), %rsi
    testq %rsi, %rsi
    jz .Htrailer_value
    leaq h_line(%rip), %rdi
    call a_iequal
    testl %eax, %eax
    jnz .Htrailer_restore_bad
    addq $8, %rbx
    jmp .Htrailer_forbidden
.Htrailer_value:
    movb $58, (%r12)
    incq %r12
.Htrailer_value_loop:
    movzbl (%r12), %eax
    testl %eax, %eax
    jz .Htrailer_ok
    cmpb $127, %al
    je .Htrailer_bad
    cmpb $32, %al
    jae .Htrailer_value_next
    cmpb $9, %al
    jne .Htrailer_bad
.Htrailer_value_next:
    incq %r12
    jmp .Htrailer_value_loop
.Htrailer_ok:
    xorl %eax, %eax
    jmp .Htrailer_done
.Htrailer_restore_bad:
    movb $58, (%r12)
.Htrailer_bad:
    movq $-1, %rax
.Htrailer_done:
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret
.size h_trailer, .-h_trailer

# Public request receiver. Pointers remain valid for this worker's request.
# in: rdi client fd, rsi RQ* | ret: 0 / negative HTTP status
.globl http_receive
.type http_receive, @function
http_receive:
    pushq %rbx
    pushq %rbp
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $24, %rsp
    movq %rdi, %r12
    movq %rsi, %r13
    movq %rsi, %rdi
    movl $RQ_SIZE/8, %ecx
    xorl %eax, %eax
    rep stosq
    movq %r12, RQ_CLIENT(%r13)
    movq %r12, h_read_fd(%rip)
    movq $0, h_read_pos(%rip)
    movq $0, h_read_len(%rip)
    movq $0, h_ws_early_len(%rip)
    movq $0, h_io_errno(%rip)
    movq %r12, %rdi
    call h_timeout
    testq %rax, %rax
    js .Hreceive_io
    leaq h_request_head(%rip), %rdi
    call h_head
    testq %rax, %rax
    js .Hreceive_done
    leaq h_request_head(%rip), %r14
    leaq (%r14,%rax), %r15
    movq %r14, %rdi
    movq %r15, %rsi
    call h_split_line
    testq %rax, %rax
    jz .Hreceive_bad
    movq %rax, 0(%rsp)
    movq %r14, RQ_METHOD(%r13)
    movq %r14, %rbx
.Hrequest_method:
    movzbl (%rbx), %edi
    cmpb $32, %dil
    je .Hrequest_method_end
    call h_tchar
    testl %eax, %eax
    jz .Hreceive_bad
    incq %rbx
    movq %rbx, %rax
    subq %r14, %rax
    cmpq $32, %rax
    ja .Hreceive_bad
    jmp .Hrequest_method
.Hrequest_method_end:
    cmpq %rbx, %r14
    je .Hreceive_bad
    movb $0, (%rbx)
    incq %rbx
    movq %rbx, RQ_PATH(%r13)
    cmpb $47, (%rbx)
    jne .Hreceive_bad
    movq %rbx, %rbp
.Hrequest_path:
    movzbl (%rbx), %eax
    cmpb $32, %al
    je .Hrequest_path_end
    cmpb $33, %al
    jb .Hreceive_bad
    cmpb $127, %al
    jae .Hreceive_bad
    incq %rbx
    movq %rbx, %rax
    subq %rbp, %rax
    cmpq $8192, %rax
    ja .Hreceive_uri_large
    jmp .Hrequest_path
.Hrequest_path_end:
    movb $0, (%rbx)
    incq %rbx
    movq %rbx, %rdi
    leaq h_http11(%rip), %rsi
    call a_equal
    movq %rax, 8(%rsp)
    testl %eax, %eax
    jnz .Hrequest_headers
    movq %rbx, %rdi
    leaq h_http10(%rip), %rsi
    call a_equal
    testl %eax, %eax
    jz .Hreceive_bad
.Hrequest_headers:
    movq 0(%rsp), %rdi
    movq %r15, %rsi
    leaq h_request_pairs(%rip), %rdx
    xorl %ecx, %ecx
    call h_headers
    testq %rax, %rax
    js .Hreceive_done
    cmpq $0, 8(%rsp)
    je .Hrequest_host_ok
    cmpq $0, h_host(%rip)
    je .Hreceive_bad
.Hrequest_host_ok:
    movq h_auth(%rip), %rax
    movq %rax, RQ_AUTH(%r13)
    movq h_auth_len(%rip), %rax
    movq %rax, RQ_AUTH_LEN(%r13)
    movq h_type(%rip), %rax
    movq %rax, RQ_CONTENT_TYPE(%r13)
    movq h_header_count(%rip), %rax
    movq %rax, RQ_HEADERS_COUNT(%r13)
    leaq h_request_pairs(%rip), %rax
    movq %rax, RQ_HEADERS(%r13)
    movq h_upgrade(%rip), %rax
    movq %rax, RQ_UPGRADE(%r13)
    movq h_connection(%rip), %rax
    movq %rax, h_request_connection(%rip)
    cmpq $0, RQ_UPGRADE(%r13)
    je .Hrequest_upgrade_ok
    leaq h_upgrade_name(%rip), %rdi
    call h_nominated
    testq %rax, %rax
    jz .Hreceive_bad
    cmpq $0, h_te(%rip)
    jne .Hreceive_bad
    cmpq $0, h_cl(%rip)
    jg .Hreceive_bad
    movq RQ_METHOD(%r13), %rdi
    leaq h_get_method(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jz .Hreceive_bad
.Hrequest_upgrade_ok:
    leaq h_request_body(%rip), %rax
    movq %rax, RQ_BODY(%r13)
    cmpq $H_BODY_MAX, h_cl(%rip)
    jg .Hreceive_body_large
    cmpq $0, h_expect(%rip)
    je .Hrequest_body
    movq %r12, %rdi
    leaq h_continue_response(%rip), %rsi
    movl $25, %edx
    call h_send
    testq %rax, %rax
    js .Hreceive_io
.Hrequest_body:
    cmpq $0, h_te(%rip)
    jne .Hrequest_chunked
    movq h_cl(%rip), %rbx
    testq %rbx, %rbx
    js .Hrequest_no_body
    movq %rbx, RQ_BODY_LEN(%r13)
    leaq h_request_body(%rip), %rdi
    movq %rbx, %rsi
    call h_exact
    testq %rax, %rax
    js .Hreceive_bad
    jmp .Hreceive_ok
.Hrequest_no_body:
    jmp .Hreceive_ok
.Hrequest_chunked:
    xorl %ebx, %ebx
.Hrequest_chunk:
    call h_read_line
    testq %rax, %rax
    js .Hreceive_bad
    call h_chunk_size
    testq %rax, %rax
    js .Hreceive_bad
    jz .Hrequest_trailers
    movq %rax, %rbp
    addq %rbx, %rax
    jc .Hreceive_body_large
    cmpq $H_BODY_MAX, %rax
    ja .Hreceive_body_large
    leaq h_request_body(%rip), %rdi
    addq %rbx, %rdi
    movq %rbp, %rsi
    call h_exact
    testq %rax, %rax
    js .Hreceive_bad
    addq %rbp, %rbx
    call h_chunk_crlf
    testq %rax, %rax
    js .Hreceive_bad
    jmp .Hrequest_chunk
.Hrequest_trailers:
    movq %rbx, RQ_BODY_LEN(%r13)
    xorl %ebp, %ebp
.Hrequest_trailer:
    call h_read_line
    testq %rax, %rax
    js .Hreceive_bad
    jz .Hreceive_ok
    addq %rax, %rbp
    cmpq $8192, %rbp
    ja .Hreceive_bad
    call h_trailer
    testq %rax, %rax
    js .Hreceive_bad
    jmp .Hrequest_trailer
.Hreceive_ok:
    cmpq $0, RQ_UPGRADE(%r13)
    je .Hreceive_success
    movq h_read_len(%rip), %rdx
    movq h_read_pos(%rip), %rax
    subq %rax, %rdx
    movq %rdx, h_ws_early_len(%rip)
    leaq h_read_buf(%rip), %rsi
    addq %rax, %rsi
    leaq h_ws_early(%rip), %rdi
    call a_copy
.Hreceive_success:
    xorl %eax, %eax
    jmp .Hreceive_done
.Hreceive_body_large:
    movq $-413, %rax
    jmp .Hreceive_done
.Hreceive_uri_large:
    movq $-414, %rax
    jmp .Hreceive_done
.Hreceive_bad:
    movq $-400, %rax
    jmp .Hreceive_done
.Hreceive_io:
    movq $-1, %rax
.Hreceive_done:
    cmpq $-400, %rax
    jne .Hreceive_return
    cmpq $-11, h_io_errno(%rip)
    jne .Hreceive_return
    movq $-408, %rax
.Hreceive_return:
    addq $24, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbp
    popq %rbx
    ret
.size http_receive, .-http_receive

# Bounded output builder shared by reply and outgoing request construction.
.type h_append, @function
h_append:
    movq h_out_len(%rip), %rax
    movq %rax, %rcx
    addq %rsi, %rcx
    jc .Happend_bad
    cmpq $H_OUT_MAX, %rcx
    ja .Happend_bad
    movq %rcx, h_out_len(%rip)
    movq %rsi, %rdx
    movq %rdi, %rsi
    leaq h_out(%rip), %rdi
    addq %rax, %rdi
    jmp a_copy
.Happend_bad:
    movq $-1, %rax
    ret
.size h_append, .-h_append

.type h_append_z, @function
h_append_z:
    pushq %rbx
    movq %rdi, %rbx
    call a_strlen
    movq %rax, %rsi
    movq %rbx, %rdi
    call h_append
    popq %rbx
    ret
.size h_append_z, .-h_append_z

.macro HAPP label, failure
    leaq \label(%rip), %rdi
    call h_append_z
    testq %rax, %rax
    js \failure
.endm

# in: rdi fd, rsi status, rdx JSON body, rcx length | ret: 0/<0
.globl http_reply
.type http_reply, @function
http_reply:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    subq $8, %rsp
    movq %rdi, %rbx
    movq %rsi, %r14
    movq %rdx, %r12
    movq %rcx, %r13
    cmpq $100, %r14
    jb .Hreply_bad
    cmpq $599, %r14
    ja .Hreply_bad
    movq $0, h_out_len(%rip)
    HAPP h_response_prefix, .Hreply_bad
    movq %r14, %rdi
    leaq h_number(%rip), %rsi
    call a_utoa
    HAPP h_number, .Hreply_bad
    HAPP h_response_middle, .Hreply_bad
    movq %r13, %rdi
    leaq h_number(%rip), %rsi
    call a_utoa
    HAPP h_number, .Hreply_bad
    HAPP h_headers_end, .Hreply_bad
    movq %rbx, %rdi
    leaq h_out(%rip), %rsi
    movq h_out_len(%rip), %rdx
    call h_send
    testq %rax, %rax
    js .Hreply_done
    movq %rbx, %rdi
    movq %r12, %rsi
    movq %r13, %rdx
    call h_send
    jmp .Hreply_done
.Hreply_bad:
    movq $-1, %rax
.Hreply_done:
    addq $8, %rsp
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    ret
.size http_reply, .-http_reply

# Is a request header named by a Connection token? Case-insensitive, with OWS.
.type h_nominated, @function
h_nominated:
    movq h_request_connection(%rip), %rsi
.Hnominated_from:
    testq %rsi, %rsi
    jz .Hnominated_no
.Hnom_next:
    movzbl (%rsi), %eax
    testb %al, %al
    jz .Hnominated_no
    cmpb $44, %al
    je .Hnom_skip
    cmpb $32, %al
    je .Hnom_skip
    cmpb $9, %al
    jne .Hnom_start
.Hnom_skip:
    incq %rsi
    jmp .Hnom_next
.Hnom_start:
    movq %rsi, %r8
.Hnom_end:
    movzbl (%rsi), %eax
    testb %al, %al
    jz .Hnom_trim_start
    cmpb $44, %al
    je .Hnom_trim_start
    incq %rsi
    jmp .Hnom_end
.Hnom_trim_start:
    movq %rsi, %r9
.Hnom_trim:
    cmpq %r8, %r9
    jbe .Hnom_next
    cmpb $32, -1(%r9)
    je .Hnom_trim_byte
    cmpb $9, -1(%r9)
    jne .Hnom_compare
.Hnom_trim_byte:
    decq %r9
    jmp .Hnom_trim
.Hnom_compare:
    xorl %ecx, %ecx
.Hnom_char:
    leaq (%r8,%rcx), %rdx
    cmpq %r9, %rdx
    je .Hnom_key_end
    movzbl (%rdx), %eax
    movzbl (%rdi,%rcx), %edx
    testb %dl, %dl
    jz .Hnom_next
    cmpb $65, %al
    jb .Hnom_lower_done
    cmpb $90, %al
    ja .Hnom_lower_done
    addb $32, %al
.Hnom_lower_done:
    cmpb %dl, %al
    jne .Hnom_next
    incq %rcx
    jmp .Hnom_char
.Hnom_key_end:
    cmpb $0, (%rdi,%rcx)
    jne .Hnom_next
    movl $1, %eax
    ret
.Hnominated_no:
    xorl %eax, %eax
    ret
.size h_nominated, .-h_nominated

# rdi header name -> eax=1 when gateway-owned or hop-by-hop.
.type h_drop, @function
h_drop:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    movq %rdi, %r12
    leaq h_drop_headers(%rip), %rbx
.Hdrop_next:
    movq (%rbx), %rsi
    testq %rsi, %rsi
    jz .Hdrop_connection
    movq %r12, %rdi
    call a_equal
    testl %eax, %eax
    jnz .Hdrop_done
    addq $8, %rbx
    jmp .Hdrop_next
.Hdrop_connection:
    movq %r12, %rdi
    call h_nominated
.Hdrop_done:
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret
.size h_drop, .-h_drop

# Build the upstream request without forwarding caller credentials or framing.
.type h_build_request, @function
h_build_request:
    pushq %rbx
    pushq %rbp
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq h_proxy_rq(%rip), %r12
    movq h_proxy_up(%rip), %r13
    movq $0, h_out_len(%rip)
    movq RQ_METHOD(%r12), %rdi
    call h_append_z
    testq %rax, %rax
    js .Hbuild_bad
    HAPP h_space, .Hbuild_bad
    leaq UP_PREFIX(%r13), %rdi
    call h_append_z
    testq %rax, %rax
    js .Hbuild_bad
    movq RQ_FORWARD_PATH(%r12), %rdi
    testq %rdi, %rdi
    jnz .Hbuild_path
    movq RQ_PATH(%r12), %rdi
.Hbuild_path:
    call h_append_z
    testq %rax, %rax
    js .Hbuild_bad
    HAPP h_request_protocol, .Hbuild_bad
    leaq UP_HOST(%r13), %rdi
    call h_append_z
    testq %rax, %rax
    js .Hbuild_bad
    cmpq $0, RQ_UPGRADE(%r12)
    jne .Hbuild_upgrade
    HAPP h_close_header, .Hbuild_bad
    jmp .Hbuild_length
.Hbuild_upgrade:
    HAPP h_upgrade_header, .Hbuild_bad
.Hbuild_length:
    HAPP h_length_header, .Hbuild_bad
    movq h_proxy_body_len(%rip), %rdi
    leaq h_number(%rip), %rsi
    call a_utoa
    HAPP h_number, .Hbuild_bad
    HAPP h_crlf, .Hbuild_bad
    movq UP_KEY(%r13), %r14
    testq %r14, %r14
    jz .Hbuild_auth_done
    cmpb $0, (%r14)
    je .Hbuild_auth_done
    cmpq $PROTO_ANTHROPIC, UP_PROTO(%r13)
    je .Hbuild_anthropic_auth
    cmpq $PROTO_GEMINI, UP_PROTO(%r13)
    je .Hbuild_google_auth
    HAPP h_authorization_header, .Hbuild_bad
    jmp .Hbuild_key
.Hbuild_anthropic_auth:
    HAPP h_anthropic_key_header, .Hbuild_bad
    jmp .Hbuild_key
.Hbuild_google_auth:
    HAPP h_google_key_header, .Hbuild_bad
.Hbuild_key:
    movq %r14, %rdi
    call h_append_z
    testq %rax, %rax
    js .Hbuild_bad
    HAPP h_crlf, .Hbuild_bad
.Hbuild_auth_done:
    cmpq $PROTO_ANTHROPIC, UP_PROTO(%r13)
    jne .Hbuild_headers
    HAPP h_anthropic_version_header, .Hbuild_bad
.Hbuild_headers:
    movq RQ_HEADERS(%r12), %r14
    movq RQ_HEADERS_COUNT(%r12), %r15
    xorl %ebx, %ebx
.Hbuild_header_loop:
    cmpq %r15, %rbx
    jae .Hbuild_end
    movq %rbx, %rbp
    shlq $4, %rbp
    movq (%r14,%rbp), %rdi
    call h_drop
    testl %eax, %eax
    jnz .Hbuild_header_next
    movq (%r14,%rbp), %rdi
    call h_append_z
    testq %rax, %rax
    js .Hbuild_bad
    HAPP h_colon_space, .Hbuild_bad
    movq 8(%r14,%rbp), %rdi
    call h_append_z
    testq %rax, %rax
    js .Hbuild_bad
    HAPP h_crlf, .Hbuild_bad
.Hbuild_header_next:
    incq %rbx
    jmp .Hbuild_header_loop
.Hbuild_end:
    HAPP h_crlf, .Hbuild_bad
    xorl %eax, %eax
    jmp .Hbuild_done
.Hbuild_bad:
    movq $-502, %rax
.Hbuild_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbp
    popq %rbx
    ret
.size h_build_request, .-h_build_request

# The counters accumulated by usage_extract are provisional while an SSE
# response is open. Only protocol completion plus a final complete snapshot
# may become billable. This observer is independent of the conversion parser:
# native streams keep their exact bytes even when accounting is uncertain.
# in: object index, key, key length; ret: value token index / -1
.type h_sse_find, @function
h_sse_find:
    testq %rdi, %rdi
    js .Hsse_find_absent
    movq %rdx, %r8
    movq %rsi, %rcx
    movq %rdi, %rdx
    leaq h_sse_data(%rip), %rdi
    leaq h_sse_tokens(%rip), %rsi
    jmp json_find
.Hsse_find_absent:
    movq $-1, %rax
    ret
.size h_sse_find, .-h_sse_find

# in: token index; ret: unsigned value, rdx 0/-1
.type h_sse_uint, @function
h_sse_uint:
    testq %rdi, %rdi
    js .Hsse_uint_bad
    shlq $5, %rdi
    leaq h_sse_tokens(%rip), %rsi
    addq %rdi, %rsi
    leaq h_sse_data(%rip), %rdi
    jmp json_u64
.Hsse_uint_bad:
    xorl %eax, %eax
    movq $-1, %rdx
    ret
.size h_sse_uint, .-h_sse_uint

# in: object index, key, key length; ret: unsigned value, rdx 0/-1
.type h_sse_number, @function
h_sse_number:
    subq $8, %rsp
    call h_sse_find
    movq %rax, %rdi
    call h_sse_uint
    addq $8, %rsp
    ret
.size h_sse_number, .-h_sse_number

# in: token index; ret: kind (zero for absent token)
.type h_sse_kind, @function
h_sse_kind:
    xorl %eax, %eax
    testq %rdi, %rdi
    js .Hsse_kind_done
    shlq $5, %rdi
    leaq h_sse_tokens(%rip), %rax
    movq JT_KIND(%rax,%rdi), %rax
.Hsse_kind_done:
    ret
.size h_sse_kind, .-h_sse_kind

# in: token index, expected decoded string, expected length; ret: boolean
.type h_sse_equals, @function
h_sse_equals:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    movq %rsi, %rbx
    movq %rdx, %r12
    testq %rdi, %rdi
    js .Hsse_equals_no
    shlq $5, %rdi
    leaq h_sse_tokens(%rip), %rsi
    addq %rdi, %rsi
    leaq h_sse_data(%rip), %rdi
    leaq h_sse_text(%rip), %rdx
    movl $128, %ecx
    call json_string
    cmpq %r12, %rax
    jne .Hsse_equals_no
    leaq h_sse_text(%rip), %rdi
    movq %rbx, %rsi
    movq %r12, %rcx
    repe cmpsb
    jne .Hsse_equals_no
    movl $1, %eax
    jmp .Hsse_equals_done
.Hsse_equals_no:
    xorl %eax, %eax
.Hsse_equals_done:
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret
.size h_sse_equals, .-h_sse_equals

# A parsed JSON string with a nonempty raw payload also has nonempty decoded
# content. Surrogate/escape validity was already checked by json_parse.
# in: token index; ret: boolean
.type h_sse_nonempty, @function
h_sse_nonempty:
    xorl %eax, %eax
    testq %rdi, %rdi
    js .Hsse_nonempty_done
    shlq $5, %rdi
    leaq h_sse_tokens(%rip), %rdx
    addq %rdi, %rdx
    cmpq $J_STRING, JT_KIND(%rdx)
    jne .Hsse_nonempty_done
    movq JT_END(%rdx), %rcx
    subq JT_START(%rdx), %rcx
    cmpq $2, %rcx
    jbe .Hsse_nonempty_done
    movl $1, %eax
.Hsse_nonempty_done:
    ret
.size h_sse_nonempty, .-h_sse_nonempty

.macro HSF object, key, length
    movq \object, %rdi
    leaq \key(%rip), %rsi
    movl $\length, %edx
    call h_sse_find
.endm
.macro HSN object, key, length
    movq \object, %rdi
    leaq \key(%rip), %rsi
    movl $\length, %edx
    call h_sse_number
.endm
.macro HSE token, text, length
    movq \token, %rdi
    leaq \text(%rip), %rsi
    movl $\length, %edx
    call h_sse_equals
.endm

# Uses the current complete data event. All callee-saved registers survive.
# Observation failures poison accounting for this response but never abort a
# native relay. AC_USAGE_KNOWN remains provisional until h_sse_account_finish;
# usage_extract needs it to preserve cumulative cache/tool token semantics.
.type h_sse_account_event, @function
h_sse_account_event:
    pushq %rbx
    pushq %rbp
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $24, %rsp
    cmpq $0, h_sse_untrusted(%rip)
    jne .Hsse_account_return
    movq h_proxy_rq(%rip), %rax
    movq RQ_TARGET(%rax), %rbx
    cmpq $PROTO_OPENAI, %rbx
    jb .Hsse_account_bad
    cmpq $PROTO_RESPONSES, %rbx
    ja .Hsse_account_bad
    # Gemini has a separate usage-only final event, so its done bit is soft.
    cmpq $PROTO_GEMINI, %rbx
    je .Hsse_account_json
    cmpq $0, h_sse_done(%rip)
    jne .Hsse_account_bad
    cmpq $PROTO_OPENAI, %rbx
    jne .Hsse_account_json
    cmpq $7, h_sse_data_len(%rip)
    jne .Hsse_account_json
    leaq h_sse_data(%rip), %rax
    cmpl $0x4e4f445b, (%rax)
    jne .Hsse_account_json
    cmpw $0x5d45, 4(%rax)
    jne .Hsse_account_json
    movq $1, h_sse_done(%rip)
    jmp .Hsse_account_return
.Hsse_account_json:
    leaq h_sse_tokens(%rip), %r12
    leaq h_sse_data(%rip), %rdi
    movq h_sse_data_len(%rip), %rsi
    decq %rsi
    movq %r12, %rdx
    movl $32768, %ecx
    call json_parse
    testq %rax, %rax
    jle .Hsse_account_bad
    cmpq $J_OBJECT, JT_KIND(%r12)
    jne .Hsse_account_bad
    HSF $0, h_sse_k_error, 5
    movq %rax, %rdi
    call h_sse_kind
    testq %rax, %rax
    jz .Hsse_account_usage
    cmpq $J_NULL, %rax
    jne .Hsse_account_bad
.Hsse_account_usage:
    leaq h_sse_data(%rip), %rdi
    movq h_sse_data_len(%rip), %rsi
    decq %rsi
    movq %rbx, %rdx
    movq h_proxy_ac(%rip), %rcx
    call usage_extract
    movq %rax, %r14
    testq %rax, %rax
    js .Hsse_account_bad
    HSF $0, h_sse_k_type, 4
    movq %rax, %r13
    HSE %r13, h_sse_k_error, 5
    testq %rax, %rax
    jnz .Hsse_account_bad
    cmpq $PROTO_ANTHROPIC, %rbx
    je .Hsse_account_ant
    movq $0, h_sse_final_usage(%rip)
    cmpq $PROTO_RESPONSES, %rbx
    je .Hsse_account_responses
    cmpq $PROTO_GEMINI, %rbx
    je .Hsse_account_gemini
    # Chat's last JSON event before [DONE] must contain both total counters.
    cmpq $1, %r14
    jne .Hsse_account_return
    HSF $0, h_sse_k_usage, 5
    movq %rax, %r15
    HSN %r15, h_sse_k_prompt, 13
    testq %rdx, %rdx
    jnz .Hsse_account_return
    HSN %r15, h_sse_k_completion, 17
    testq %rdx, %rdx
    jnz .Hsse_account_return
    movq $1, h_sse_final_usage(%rip)
    jmp .Hsse_account_return

.Hsse_account_ant:
    HSE %r13, h_sse_message_start, 13
    testq %rax, %rax
    jnz .Hsse_account_ant_start
    HSE %r13, h_sse_message_delta, 13
    testq %rax, %rax
    jnz .Hsse_account_ant_delta
    HSE %r13, h_sse_message_stop, 12
    testq %rax, %rax
    jnz .Hsse_account_ant_stop
    HSE %r13, h_sse_ping, 4
    testq %rax, %rax
    jnz .Hsse_account_ant_no_usage
    cmpq $1, h_sse_started(%rip)
    jne .Hsse_account_bad
    cmpq $0, h_sse_final_usage(%rip)
    jne .Hsse_account_bad
    HSE %r13, h_sse_block_start, 19
    testq %rax, %rax
    jnz .Hsse_account_ant_no_usage
    HSE %r13, h_sse_block_delta, 19
    testq %rax, %rax
    jnz .Hsse_account_ant_no_usage
    HSE %r13, h_sse_block_stop, 18
    testq %rax, %rax
    jnz .Hsse_account_ant_no_usage
    jmp .Hsse_account_bad
.Hsse_account_ant_no_usage:
    testq %r14, %r14
    jnz .Hsse_account_bad
    jmp .Hsse_account_return
.Hsse_account_ant_start:
    cmpq $0, h_sse_started(%rip)
    jne .Hsse_account_bad
    cmpq $1, %r14
    jne .Hsse_account_bad
    # Prevent a root usage object from shadowing message.usage.
    HSF $0, h_sse_k_usage, 5
    testq %rax, %rax
    jns .Hsse_account_bad
    HSF $0, h_sse_k_message, 7
    movq %rax, %r15
    HSF %r15, h_sse_k_usage, 5
    movq %rax, %r15
    HSN %r15, h_sse_k_input, 12
    testq %rdx, %rdx
    jnz .Hsse_account_bad
    movq $1, h_sse_started(%rip)
    movq $0, h_sse_final_usage(%rip)
    jmp .Hsse_account_return
.Hsse_account_ant_delta:
    cmpq $1, h_sse_started(%rip)
    jne .Hsse_account_bad
    movq $0, h_sse_final_usage(%rip)
    cmpq $1, %r14
    jne .Hsse_account_return
    HSF $0, h_sse_k_usage, 5
    movq %rax, %r15
    HSN %r15, h_sse_k_output, 13
    testq %rdx, %rdx
    jnz .Hsse_account_return
    HSF $0, h_sse_k_delta, 5
    movq %rax, %r15
    HSF %r15, h_sse_k_stop_reason, 11
    movq %rax, %rdi
    call h_sse_nonempty
    testq %rax, %rax
    jz .Hsse_account_return
    movq $1, h_sse_final_usage(%rip)
    jmp .Hsse_account_return
.Hsse_account_ant_stop:
    cmpq $1, h_sse_started(%rip)
    jne .Hsse_account_bad
    cmpq $1, h_sse_final_usage(%rip)
    jne .Hsse_account_bad
    testq %r14, %r14
    jnz .Hsse_account_bad
    movq $1, h_sse_done(%rip)
    jmp .Hsse_account_return

.Hsse_account_responses:
    HSE %r13, h_sse_response_failed, 15
    testq %rax, %rax
    jnz .Hsse_account_bad
    HSE %r13, h_sse_response_incomplete, 19
    testq %rax, %rax
    jnz .Hsse_account_bad
    HSE %r13, h_sse_response_completed, 18
    testq %rax, %rax
    jz .Hsse_account_return
    cmpq $1, %r14
    jne .Hsse_account_bad
    HSF $0, h_sse_k_usage, 5
    testq %rax, %rax
    jns .Hsse_account_bad
    HSF $0, h_sse_k_response, 8
    movq %rax, %r15
    HSF %r15, h_sse_k_status, 6
    HSE %rax, h_sse_completed, 9
    testq %rax, %rax
    jz .Hsse_account_bad
    HSF %r15, h_sse_k_error, 5
    movq %rax, %rdi
    call h_sse_kind
    testq %rax, %rax
    jz .Hsse_account_response_usage
    cmpq $J_NULL, %rax
    jne .Hsse_account_bad
.Hsse_account_response_usage:
    HSF %r15, h_sse_k_usage, 5
    movq %rax, %r15
    HSN %r15, h_sse_k_input, 12
    testq %rdx, %rdx
    jnz .Hsse_account_bad
    HSN %r15, h_sse_k_output, 13
    testq %rdx, %rdx
    jnz .Hsse_account_bad
    movq $1, h_sse_final_usage(%rip)
    movq $1, h_sse_done(%rip)
    jmp .Hsse_account_return

.Hsse_account_gemini:
    # Track every observed candidate index, including interleaved candidates.
    # Unknown/excessive indices and data after a candidate finish stay pending.
    HSF $0, h_sse_k_candidates, 10
    testq %rax, %rax
    js .Hsse_account_gemini_usage
    movq %rax, %r13
    movq %rax, %rdi
    call h_sse_kind
    cmpq $J_ARRAY, %rax
    jne .Hsse_account_bad
    movq %r13, %rax
    shlq $5, %rax
    movq JT_NEXT(%r12,%rax), %r15
    incq %r13
    movq $0, 0(%rsp)
.Hsse_account_candidate:
    cmpq %r15, %r13
    jae .Hsse_account_gemini_usage
    movq %r13, %rdi
    call h_sse_kind
    cmpq $J_OBJECT, %rax
    jne .Hsse_account_bad
    HSF %r13, h_sse_k_index, 5
    testq %rax, %rax
    js .Hsse_account_candidate_zero
    movq %rax, %rdi
    call h_sse_uint
    testq %rdx, %rdx
    jnz .Hsse_account_bad
    jmp .Hsse_account_candidate_index
.Hsse_account_candidate_zero:
    xorl %eax, %eax
.Hsse_account_candidate_index:
    cmpq $64, %rax
    jae .Hsse_account_bad
    movq %rax, %rcx
    movl $1, %eax
    shlq %cl, %rax
    testq %rax, 0(%rsp)
    jnz .Hsse_account_bad
    testq %rax, h_sse_candidates_finished(%rip)
    jnz .Hsse_account_bad
    orq %rax, 0(%rsp)
    orq %rax, h_sse_candidates_seen(%rip)
    movq %rax, 8(%rsp)
    HSF %r13, h_sse_k_finish_reason, 12
    movq %rax, %rbp
    movq %rax, %rdi
    call h_sse_nonempty
    testq %rax, %rax
    jz .Hsse_account_candidate_next
    HSE %rbp, h_sse_unspecified, 25
    testq %rax, %rax
    jnz .Hsse_account_candidate_next
    movq 8(%rsp), %rax
    orq %rax, h_sse_candidates_finished(%rip)
.Hsse_account_candidate_next:
    movq %r13, %rax
    shlq $5, %rax
    movq JT_NEXT(%r12,%rax), %r13
    jmp .Hsse_account_candidate
.Hsse_account_gemini_usage:
    movq $0, h_sse_done(%rip)
    movq h_sse_candidates_seen(%rip), %rax
    testq %rax, %rax
    jz .Hsse_account_return
    cmpq h_sse_candidates_finished(%rip), %rax
    jne .Hsse_account_return
    movq $1, h_sse_done(%rip)
    cmpq $1, %r14
    jne .Hsse_account_return
    HSF $0, h_sse_k_metadata, 13
    movq %rax, %r15
    HSN %r15, h_sse_k_g_prompt, 16
    testq %rdx, %rdx
    jnz .Hsse_account_return
    HSN %r15, h_sse_k_g_candidates, 20
    testq %rdx, %rdx
    jnz .Hsse_account_return
    movq $1, h_sse_final_usage(%rip)
    jmp .Hsse_account_return
.Hsse_account_bad:
    movq $1, h_sse_untrusted(%rip)
.Hsse_account_return:
    addq $24, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbp
    popq %rbx
    ret
.size h_sse_account_event, .-h_sse_account_event

# Called only after successful HTTP framing and, when applicable, conversion.
# An incomplete SSE record cannot be promoted by EOF, including clean chunked
# EOF. Keep any partial counters as reconciliation evidence but clear known.
.type h_sse_account_finish, @function
h_sse_account_finish:
    cmpq $0, h_sse_untrusted(%rip)
    jne .Hsse_finish_unknown
    cmpq $1, h_sse_done(%rip)
    jne .Hsse_finish_unknown
    cmpq $1, h_sse_final_usage(%rip)
    jne .Hsse_finish_unknown
    cmpq $0, h_sse_line_len(%rip)
    jne .Hsse_finish_unknown
    cmpq $0, h_sse_data_len(%rip)
    jne .Hsse_finish_unknown
    movq h_proxy_ac(%rip), %rax
    cmpq $200, AC_STATUS(%rax)
    jb .Hsse_finish_unknown
    cmpq $300, AC_STATUS(%rax)
    jb .Hsse_finish_done
.Hsse_finish_unknown:
    movq h_proxy_ac(%rip), %rax
    movq $0, AC_USAGE_KNOWN(%rax)
.Hsse_finish_done:
    ret
.size h_sse_account_finish, .-h_sse_account_finish

# SSE observation never buffers the delivered stream. Individual bounded data
# events are decoded for usage; oversized/malformed events remain unpriced.
.type h_process_sse_line, @function
h_process_sse_line:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    movq h_sse_line_len(%rip), %rbx
    leaq h_sse_line(%rip), %r12
    testq %rbx, %rbx
    jz .Hsse_blank
    cmpb $13, -1(%r12,%rbx)
    jne .Hsse_length_ready
    decq %rbx
.Hsse_length_ready:
    testq %rbx, %rbx
    jz .Hsse_blank
    cmpq $0, h_sse_bad(%rip)
    jne .Hsse_line_done
    # An explicit SSE error event cannot be turned into final usage by data
    # that happens to contain counters or a later [DONE] marker.
    cmpq $11, %rbx
    jb .Hsse_check_data
    cmpl $0x6e657665, (%r12)
    jne .Hsse_check_data
    cmpw $0x3a74, 4(%r12)
    jne .Hsse_check_data
    leaq 6(%r12), %rax
    movq %rbx, %rcx
    subq $6, %rcx
    cmpb $32, (%rax)
    jne .Hsse_event_value
    incq %rax
    decq %rcx
.Hsse_event_value:
    cmpq $5, %rcx
    jne .Hsse_line_done
    cmpl $0x6f727265, (%rax)
    jne .Hsse_line_done
    cmpb $114, 4(%rax)
    jne .Hsse_line_done
    movq $1, h_sse_untrusted(%rip)
    jmp .Hsse_line_done
.Hsse_check_data:
    cmpq $5, %rbx
    jb .Hsse_line_done
    cmpl $0x61746164, (%r12)
    jne .Hsse_line_done
    cmpb $58, 4(%r12)
    jne .Hsse_line_done
    addq $5, %r12
    subq $5, %rbx
    testq %rbx, %rbx
    jz .Hsse_append
    cmpb $32, (%r12)
    jne .Hsse_append
    incq %r12
    decq %rbx
.Hsse_append:
    movq h_sse_data_len(%rip), %rax
    leaq 1(%rax,%rbx), %rcx
    cmpq $H_CAPTURE_MAX, %rcx
    ja .Hsse_overflow
    leaq h_sse_data(%rip), %rdi
    addq %rax, %rdi
    movq %r12, %rsi
    movq %rbx, %rdx
    call a_copy
    movb $10, (%rax)
    movq %rbx, %rax
    incq %rax
    addq %rax, h_sse_data_len(%rip)
    jmp .Hsse_line_done
.Hsse_overflow:
    movq $1, h_sse_bad(%rip)
    movq $1, h_sse_untrusted(%rip)
    cmpq $0, h_stream_convert(%rip)
    je .Hsse_line_done
    movq $-28, h_sse_error(%rip)
    jmp .Hsse_line_done
.Hsse_blank:
    cmpq $0, h_sse_bad(%rip)
    jne .Hsse_reset
    movq h_sse_data_len(%rip), %rsi
    testq %rsi, %rsi
    jz .Hsse_reset
    call h_sse_account_event
    cmpq $0, h_stream_convert(%rip)
    je .Hsse_reset
    leaq h_sse_data(%rip), %rdi
    movq h_sse_data_len(%rip), %rsi
    decq %rsi
    movq h_proxy_rq(%rip), %rax
    movq RQ_TARGET(%rax), %rdx
    movq RQ_SOURCE(%rax), %rcx
    leaq h_sse_converted(%rip), %r8
    movl $H_CAPTURE_MAX, %r9d
    call proto_sse
    testq %rax, %rax
    js .Hsse_convert_failed
    jz .Hsse_reset
    movq %rax, %rdx
    movq h_proxy_client(%rip), %rdi
    leaq h_sse_converted(%rip), %rsi
    call h_send
    testq %rax, %rax
    jns .Hsse_reset
.Hsse_convert_failed:
    movq %rax, h_sse_error(%rip)
.Hsse_reset:
    movq $0, h_sse_data_len(%rip)
    movq $0, h_sse_bad(%rip)
.Hsse_line_done:
    movq $0, h_sse_line_len(%rip)
    movq h_sse_error(%rip), %rax
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret
.size h_process_sse_line, .-h_process_sse_line

# in: rdi decoded transfer payload, rsi bytes; ret 0/-502 when conversion cap hit.
.type h_observe, @function
h_observe:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq %rdi, %r12
    movq %rsi, %r13
    cmpq $0, h_is_sse(%rip)
    jne .Hobserve_sse
    cmpq $0, h_capture_bad(%rip)
    jne .Hobserve_ok
    movq h_capture_len(%rip), %rax
    addq %r13, %rax
    jc .Hobserve_overflow
    cmpq $H_CAPTURE_MAX, %rax
    ja .Hobserve_overflow
    movq h_capture_len(%rip), %rbx
    movq %rax, h_capture_len(%rip)
    leaq h_capture(%rip), %rdi
    addq %rbx, %rdi
    movq %r12, %rsi
    movq %r13, %rdx
    call a_copy
    jmp .Hobserve_ok
.Hobserve_overflow:
    movq $1, h_capture_bad(%rip)
    cmpq $0, h_do_convert(%rip)
    je .Hobserve_ok
    movq $-502, %rax
    jmp .Hobserve_done
.Hobserve_sse:
    xorl %ebx, %ebx
.Hobserve_sse_byte:
    cmpq %r13, %rbx
    jae .Hobserve_ok
    movzbl (%r12,%rbx), %eax
    incq %rbx
    cmpb $10, %al
    je .Hobserve_sse_lf
    cmpb $13, %al
    je .Hobserve_sse_cr
    movq $0, h_sse_after_cr(%rip)
    movq h_sse_line_len(%rip), %rcx
    cmpq $H_CAPTURE_MAX, %rcx
    jae .Hobserve_sse_overflow
    leaq h_sse_line(%rip), %rdx
    movb %al, (%rdx,%rcx)
    incq %rcx
    movq %rcx, h_sse_line_len(%rip)
    jmp .Hobserve_sse_byte
.Hobserve_sse_overflow:
    movq $1, h_sse_bad(%rip)
    movq $1, h_sse_untrusted(%rip)
    cmpq $0, h_stream_convert(%rip)
    je .Hobserve_sse_byte
    movq $-28, %rax
    jmp .Hobserve_done
.Hobserve_sse_lf:
    cmpq $0, h_sse_after_cr(%rip)
    je .Hobserve_sse_newline
    movq $0, h_sse_after_cr(%rip)
    jmp .Hobserve_sse_byte
.Hobserve_sse_cr:
    movq $1, h_sse_after_cr(%rip)
.Hobserve_sse_newline:
    call h_process_sse_line
    testq %rax, %rax
    js .Hobserve_done
    jmp .Hobserve_sse_byte
.Hobserve_ok:
    xorl %eax, %eax
.Hobserve_done:
    popq %r13
    popq %r12
    popq %rbx
    ret
.size h_observe, .-h_observe

.type h_relay, @function
h_relay:
    pushq %r12
    pushq %r13
    subq $8, %rsp
    movq %rdi, %r12
    movq %rsi, %r13
    call h_observe
    testq %rax, %rax
    js .Hrelay_done
    cmpq $0, h_do_convert(%rip)
    jne .Hrelay_done
    movq h_proxy_client(%rip), %rdi
    movq %r12, %rsi
    movq %r13, %rdx
    call h_send
.Hrelay_done:
    addq $8, %rsp
    popq %r13
    popq %r12
    ret
.size h_relay, .-h_relay

# Stream exactly h_remaining bytes, observing only transfer-decoded payload.
.type h_relay_exact, @function
h_relay_exact:
    pushq %rbx
.Hrelay_exact_loop:
    cmpq $0, h_remaining(%rip)
    je .Hrelay_exact_ok
    call h_fill
    testq %rax, %rax
    jle .Hrelay_exact_bad
    movq h_read_pos(%rip), %rcx
    movq h_read_len(%rip), %rbx
    subq %rcx, %rbx
    cmpq h_remaining(%rip), %rbx
    cmovaq h_remaining(%rip), %rbx
    leaq h_read_buf(%rip), %rdi
    addq %rcx, %rdi
    movq %rbx, %rsi
    call h_relay
    testq %rax, %rax
    js .Hrelay_exact_done
    addq %rbx, h_read_pos(%rip)
    subq %rbx, h_remaining(%rip)
    jmp .Hrelay_exact_loop
.Hrelay_exact_ok:
    xorl %eax, %eax
    jmp .Hrelay_exact_done
.Hrelay_exact_bad:
    movq $-502, %rax
.Hrelay_exact_done:
    popq %rbx
    ret
.size h_relay_exact, .-h_relay_exact

.type h_forward_line, @function
h_forward_line:
    cmpq $0, h_do_convert(%rip)
    jne .Hforward_line_noop
    subq $8, %rsp
    movq h_proxy_client(%rip), %rdi
    leaq h_line(%rip), %rsi
    movq h_line_len(%rip), %rdx
    call h_send
    testq %rax, %rax
    js .Hforward_line_done
    movq h_proxy_client(%rip), %rdi
    leaq h_crlf(%rip), %rsi
    movl $2, %edx
    call h_send
.Hforward_line_done:
    addq $8, %rsp
    ret
.Hforward_line_noop:
    xorl %eax, %eax
    ret
.size h_forward_line, .-h_forward_line

# A converted stream owns its framing; upstream chunk markers are not forwarded.
.type h_stream_headers, @function
h_stream_headers:
    subq $8, %rsp
    movq $0, h_out_len(%rip)
    HAPP h_response_prefix, .Hstream_header_bad
    movq h_proxy_rq(%rip), %rax
    movq RQ_STATUS(%rax), %rdi
    leaq h_number(%rip), %rsi
    call a_utoa
    HAPP h_number, .Hstream_header_bad
    HAPP h_sse_response_middle, .Hstream_header_bad
    movq h_proxy_rq(%rip), %rax
    movq $1, RQ_RESP_STARTED(%rax)
    movq h_proxy_client(%rip), %rdi
    leaq h_out(%rip), %rsi
    movq h_out_len(%rip), %rdx
    call h_send
    jmp .Hstream_header_done
.Hstream_header_bad:
    movq $-502, %rax
.Hstream_header_done:
    addq $8, %rsp
    ret
.size h_stream_headers, .-h_stream_headers

.type h_stream_error, @function
h_stream_error:
    subq $8, %rsp
    cmpq $0, h_stream_error_sent(%rip)
    jne .Hstream_error_done
    call proto_sse_finished
    testq %rax, %rax
    jnz .Hstream_error_done
    movq $1, h_stream_error_sent(%rip)
    leaq h_sse_error_chat(%rip), %rsi
    movl $h_sse_error_chat_end-h_sse_error_chat, %edx
    movq h_proxy_rq(%rip), %rax
    cmpq $PROTO_ANTHROPIC, RQ_SOURCE(%rax)
    jne .Hstream_error_send
    leaq h_sse_error_ant(%rip), %rsi
    movl $h_sse_error_ant_end-h_sse_error_ant, %edx
.Hstream_error_send:
    movq h_proxy_client(%rip), %rdi
    call h_send
.Hstream_error_done:
    addq $8, %rsp
    ret
.size h_stream_error, .-h_stream_error

# Raw WebSocket tunnel after a verified 101 response. poll waits for input;
# kernel timeouts bound each blocking write. Frames are never interpreted.
.type h_tunnel, @function
h_tunnel:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    subq $24, %rsp
    movq h_proxy_client(%rip), %r12
    movq h_up_fd(%rip), %r13
    movq h_ws_early_len(%rip), %rdx
    movq %r13, %rdi
    leaq h_ws_early(%rip), %rsi
    call h_send
    testq %rax, %rax
    js .Htunnel_done
    movq h_read_pos(%rip), %rcx
    movq h_read_len(%rip), %rdx
    subq %rcx, %rdx
    movq %r12, %rdi
    leaq h_read_buf(%rip), %rsi
    addq %rcx, %rsi
    call h_send
    testq %rax, %rax
    js .Htunnel_done
    movl %r12d, 0(%rsp)
    movw $1, 4(%rsp)
    movw $0, 6(%rsp)
    movl %r13d, 8(%rsp)
    movw $1, 12(%rsp)
    movw $0, 14(%rsp)
.Htunnel_poll:
    movl $7, %eax
    movq %rsp, %rdi
    movl $2, %esi
    movq cfg_timeout(%rip), %rdx
    imulq $1000, %rdx, %rdx
    syscall
    cmpq $-4, %rax
    je .Htunnel_poll
    testq %rax, %rax
    jle .Htunnel_timeout
    xorl %ebx, %ebx
.Htunnel_each:
    cmpq $2, %rbx
    jae .Htunnel_poll
    movzwl 6(%rsp,%rbx,8), %eax
    testl $0x39, %eax
    jz .Htunnel_next
    movslq 0(%rsp,%rbx,8), %rdi
.Htunnel_read:
    xorl %eax, %eax
    leaq h_tunnel_buf(%rip), %rsi
    movl $65536, %edx
    syscall
    cmpq $-4, %rax
    je .Htunnel_read
    testq %rax, %rax
    js .Htunnel_timeout
    jz .Htunnel_ok
    movq %rax, %rdx
    movq %r13, %rdi
    testq %rbx, %rbx
    jz .Htunnel_send
    movq %r12, %rdi
.Htunnel_send:
    leaq h_tunnel_buf(%rip), %rsi
    call h_send
    testq %rax, %rax
    js .Htunnel_done
.Htunnel_next:
    incq %rbx
    jmp .Htunnel_each
.Htunnel_ok:
    xorl %eax, %eax
    jmp .Htunnel_done
.Htunnel_timeout:
    movq $-504, %rax
.Htunnel_done:
    addq $24, %rsp
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    ret
.size h_tunnel, .-h_tunnel

# in: client fd, RQ*, UP*, body, length, AC*. Returns after complete response
# framing or failure. Upstream send/start flags make unsafe automatic replay
# impossible for the caller. A failed started stream remains a partial result.
.globl http_proxy
.type http_proxy, @function
http_proxy:
    pushq %rbx
    pushq %rbp
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $24, %rsp
    movq %rdi, h_proxy_client(%rip)
    movq %rsi, h_proxy_rq(%rip)
    movq %rdx, h_proxy_up(%rip)
    movq %rcx, h_proxy_body(%rip)
    movq %r8, h_proxy_body_len(%rip)
    movq %r9, h_proxy_ac(%rip)
    movq %rsi, %r12
    movq %rdx, %r13
    movq %r9, %r14
    movq $0, AC_USAGE_KNOWN(%r14)
    movq $0, RQ_UPSTREAM_SENT(%r12)
    movq $0, RQ_RESP_STARTED(%r12)
    movq $0, RQ_STATUS(%r12)
    movq $-1, h_up_fd(%rip)
    movq $0, h_capture_len(%rip)
    movq $0, h_capture_bad(%rip)
    movq $0, h_is_sse(%rip)
    movq $0, h_sse_line_len(%rip)
    movq $0, h_sse_data_len(%rip)
    movq $0, h_sse_bad(%rip)
    movq $0, h_sse_error(%rip)
    movq $0, h_sse_after_cr(%rip)
    movq $0, h_sse_untrusted(%rip)
    movq $0, h_sse_done(%rip)
    movq $0, h_sse_final_usage(%rip)
    movq $0, h_sse_started(%rip)
    movq $0, h_sse_candidates_seen(%rip)
    movq $0, h_sse_candidates_finished(%rip)
    movq $0, h_do_convert(%rip)
    movq $0, h_stream_convert(%rip)
    movq $0, h_stream_error_sent(%rip)
    movq $0, h_io_errno(%rip)
    call h_build_request
    testq %rax, %rax
    js .Hproxy_done
    movl $41, %eax
    movl $2, %edi
    movl $0x80001, %esi
    xorl %edx, %edx
    syscall
    testq %rax, %rax
    js .Hproxy_gateway
    movq %rax, %r15
    movq %rax, h_up_fd(%rip)
    movq %rax, %rdi
    call h_timeout
    testq %rax, %rax
    js .Hproxy_gateway
    movl $42, %eax
    movq %r15, %rdi
    leaq UP_ADDR(%r13), %rsi
    movl $16, %edx
    syscall
    testq %rax, %rax
    js .Hproxy_gateway
    movq RQ_PRE_SEND(%r12), %rax
    testq %rax, %rax
    jz .Hproxy_send_ready
    movq %r14, %rdi
    call *%rax
    testq %rax, %rax
    js .Hproxy_storage
.Hproxy_send_ready:
    movq $1, RQ_UPSTREAM_SENT(%r12)
    movq %r15, %rdi
    leaq h_out(%rip), %rsi
    movq h_out_len(%rip), %rdx
    call h_send
    testq %rax, %rax
    js .Hproxy_timeout
    movq %r15, %rdi
    movq h_proxy_body(%rip), %rsi
    movq h_proxy_body_len(%rip), %rdx
    call h_send
    testq %rax, %rax
    js .Hproxy_timeout
    movq %r15, h_read_fd(%rip)
    movq $0, h_read_pos(%rip)
    movq $0, h_read_len(%rip)
    movq $0, 0(%rsp)
.Hresponse_head:
    incq 0(%rsp)
    cmpq $8, 0(%rsp)
    ja .Hproxy_gateway
    leaq h_response_head(%rip), %rdi
    call h_head
    testq %rax, %rax
    js .Hproxy_gateway
    movq %rax, h_response_head_len(%rip)
    movq %rax, %rdx
    incq %rdx
    leaq h_response_head(%rip), %rsi
    leaq h_response_copy(%rip), %rdi
    call a_copy
    leaq h_response_copy(%rip), %rbx
    movq %rbx, %rdi
    movq h_response_head_len(%rip), %rsi
    addq %rbx, %rsi
    call h_split_line
    testq %rax, %rax
    jz .Hproxy_gateway
    movq %rax, 8(%rsp)
    movq %rbx, %rdi
    call a_strlen
    cmpq $12, %rax
    jb .Hproxy_gateway
    cmpb $32, 8(%rbx)
    jne .Hproxy_gateway
    movb $0, 8(%rbx)
    movq %rbx, %rdi
    leaq h_http11(%rip), %rsi
    call a_equal
    testl %eax, %eax
    jnz .Hresponse_code
    movq %rbx, %rdi
    leaq h_http10(%rip), %rsi
    call a_equal
    testl %eax, %eax
    jz .Hproxy_gateway
.Hresponse_code:
    xorl %ebp, %ebp
    movl $9, %ecx
.Hresponse_digit:
    movzbl (%rbx,%rcx), %eax
    subl $48, %eax
    cmpl $9, %eax
    ja .Hproxy_gateway
    imull $10, %ebp, %ebp
    addl %eax, %ebp
    incq %rcx
    cmpq $12, %rcx
    jb .Hresponse_digit
    cmpb $0, 12(%rbx)
    je .Hresponse_code_end
    cmpb $32, 12(%rbx)
    jne .Hproxy_gateway
.Hresponse_code_end:
    cmpl $100, %ebp
    jb .Hproxy_gateway
    cmpl $599, %ebp
    ja .Hproxy_gateway
    movq 8(%rsp), %rdi
    leaq h_response_copy(%rip), %rsi
    addq h_response_head_len(%rip), %rsi
    leaq h_response_pairs(%rip), %rdx
    movl $1, %ecx
    call h_headers
    testq %rax, %rax
    js .Hproxy_gateway
    cmpl $200, %ebp
    jae .Hresponse_final
    cmpl $101, %ebp
    jne .Hresponse_head
.Hresponse_final:
    movq %rbp, RQ_STATUS(%r12)
    movq %rbp, AC_STATUS(%r14)
    cmpl $101, %ebp
    jne .Hresponse_upgrade_valid
    cmpq $1, RQ_UPGRADE(%r12)
    jne .Hproxy_gateway
    cmpq $1, h_upgrade(%rip)
    jne .Hproxy_gateway
    leaq h_upgrade_name(%rip), %rdi
    movq h_connection(%rip), %rsi
    call .Hnominated_from
    testq %rax, %rax
    jz .Hproxy_gateway
.Hresponse_upgrade_valid:
    movq h_type(%rip), %rdi
    testq %rdi, %rdi
    jz .Hresponse_media_done
    leaq h_event_stream(%rip), %rsi
    xorl %ecx, %ecx
.Hresponse_media_char:
    movzbl (%rdi,%rcx), %eax
    cmpb $65, %al
    jb .Hresponse_media_lower
    cmpb $90, %al
    ja .Hresponse_media_lower
    addb $32, %al
.Hresponse_media_lower:
    cmpb (%rsi,%rcx), %al
    jne .Hresponse_media_done
    incq %rcx
    cmpq $17, %rcx
    jb .Hresponse_media_char
    movzbl 17(%rdi), %eax
    testb %al, %al
    jz .Hresponse_media_sse
    cmpb $59, %al
    je .Hresponse_media_sse
    cmpb $32, %al
    je .Hresponse_media_sse
    cmpb $9, %al
    jne .Hresponse_media_done
.Hresponse_media_sse:
    movq $1, h_is_sse(%rip)
.Hresponse_media_done:
    cmpq $0, RQ_CONVERT(%r12)
    je .Hresponse_headers_out
    cmpl $200, %ebp
    jb .Hresponse_headers_out
    cmpl $300, %ebp
    jae .Hresponse_headers_out
    cmpl $204, %ebp
    je .Hresponse_headers_out
    movq RQ_METHOD(%r12), %rdi
    leaq h_head_method(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jnz .Hresponse_headers_out
    cmpq $0, h_is_sse(%rip)
    jne .Hresponse_convert_stream
    movq $1, h_do_convert(%rip)
    jmp .Hresponse_body
.Hresponse_convert_stream:
    movq RQ_TARGET(%r12), %rdi
    movq RQ_SOURCE(%r12), %rsi
    call proto_sse_reset
    testq %rax, %rax
    js .Hproxy_gateway
    movq $1, h_do_convert(%rip)
    movq $1, h_stream_convert(%rip)
    call h_stream_headers
    testq %rax, %rax
    js .Hproxy_io
    jmp .Hresponse_body
.Hresponse_headers_out:
    movq $1, RQ_RESP_STARTED(%r12)
    movq h_proxy_client(%rip), %rdi
    leaq h_response_head(%rip), %rsi
    movq h_response_head_len(%rip), %rdx
    call h_send
    testq %rax, %rax
    js .Hproxy_io
.Hresponse_body:
    cmpl $101, %ebp
    jne .Hresponse_no_upgrade
    cmpq $1, RQ_UPGRADE(%r12)
    jne .Hproxy_gateway
    cmpq $1, h_upgrade(%rip)
    jne .Hproxy_gateway
    call h_tunnel
    jmp .Hproxy_close
.Hresponse_no_upgrade:
    movq RQ_METHOD(%r12), %rdi
    leaq h_head_method(%rip), %rsi
    call a_equal
    testl %eax, %eax
    jnz .Hresponse_complete
    cmpl $204, %ebp
    je .Hresponse_complete
    cmpl $304, %ebp
    je .Hresponse_complete
    cmpq $0, h_te(%rip)
    jne .Hresponse_chunked
    movq h_cl(%rip), %rax
    testq %rax, %rax
    js .Hresponse_until_eof
    movq %rax, h_remaining(%rip)
    call h_relay_exact
    testq %rax, %rax
    js .Hproxy_close
    jmp .Hresponse_complete
.Hresponse_chunked:
    call h_read_line
    testq %rax, %rax
    js .Hproxy_gateway
    call h_chunk_size
    testq %rax, %rax
    js .Hproxy_gateway
    movq %rax, h_remaining(%rip)
    call h_forward_line
    testq %rax, %rax
    js .Hproxy_close
    cmpq $0, h_remaining(%rip)
    je .Hresponse_trailers
    call h_relay_exact
    testq %rax, %rax
    js .Hproxy_close
    call h_chunk_crlf
    testq %rax, %rax
    js .Hproxy_gateway
    cmpq $0, h_do_convert(%rip)
    jne .Hresponse_chunked
    movq h_proxy_client(%rip), %rdi
    leaq h_crlf(%rip), %rsi
    movl $2, %edx
    call h_send
    testq %rax, %rax
    js .Hproxy_close
    jmp .Hresponse_chunked
.Hresponse_trailers:
    movq $0, 16(%rsp)
.Hresponse_trailer:
    call h_read_line
    testq %rax, %rax
    js .Hproxy_gateway
    movq %rax, %rbx
    addq %rax, 16(%rsp)
    cmpq $8192, 16(%rsp)
    ja .Hproxy_gateway
    testq %rax, %rax
    jz .Hresponse_trailer_forward
    call h_trailer
    testq %rax, %rax
    js .Hproxy_gateway
.Hresponse_trailer_forward:
    call h_forward_line
    testq %rax, %rax
    js .Hproxy_close
    testq %rbx, %rbx
    jnz .Hresponse_trailer
    jmp .Hresponse_complete
.Hresponse_until_eof:
    call h_fill
    testq %rax, %rax
    js .Hproxy_timeout
    jz .Hresponse_complete
    movq h_read_pos(%rip), %rcx
    movq h_read_len(%rip), %rbx
    subq %rcx, %rbx
    leaq h_read_buf(%rip), %rdi
    addq %rcx, %rdi
    movq %rbx, %rsi
    call h_relay
    testq %rax, %rax
    js .Hproxy_close
    addq %rbx, h_read_pos(%rip)
    jmp .Hresponse_until_eof
.Hresponse_complete:
    cmpq $0, h_is_sse(%rip)
    je .Hresponse_json_complete
    cmpq $0, h_stream_convert(%rip)
    je .Hresponse_stream_account
    call proto_sse_finished
    testq %rax, %rax
    jz .Hproxy_gateway
.Hresponse_stream_account:
    call h_sse_account_finish
    jmp .Hproxy_success
.Hresponse_json_complete:
    cmpq $0, h_capture_bad(%rip)
    jne .Hproxy_success
    movq h_capture_len(%rip), %rsi
    testq %rsi, %rsi
    jnz .Hresponse_usage
    cmpq $0, h_do_convert(%rip)
    jne .Hproxy_gateway
    jmp .Hproxy_success
.Hresponse_usage:
    leaq h_capture(%rip), %rdi
    movq RQ_TARGET(%r12), %rdx
    movq %r14, %rcx
    call usage_extract
    cmpq $0, h_do_convert(%rip)
    je .Hproxy_success
    leaq h_capture(%rip), %rdi
    movq h_capture_len(%rip), %rsi
    movq RQ_TARGET(%r12), %rdx
    movq RQ_SOURCE(%r12), %rcx
    leaq h_converted(%rip), %r8
    movl $H_CAPTURE_MAX, %r9d
    call proto_response
    testq %rax, %rax
    js .Hproxy_gateway
    movq %rax, %rcx
    leaq h_converted(%rip), %rdx
    movq RQ_STATUS(%r12), %rsi
    movq h_proxy_client(%rip), %rdi
    movq $1, RQ_RESP_STARTED(%r12)
    call http_reply
    testq %rax, %rax
    js .Hproxy_close
.Hproxy_success:
    xorl %eax, %eax
    jmp .Hproxy_close
.Hproxy_io:
    movq $-1, %rax
    jmp .Hproxy_close
.Hproxy_storage:
    movq $-503, %rax
    jmp .Hproxy_close
.Hproxy_timeout:
    cmpq $-11, %rax
    jne .Hproxy_gateway
    movq $-504, %rax
    jmp .Hproxy_close
.Hproxy_gateway:
    movq $-502, %rax
    cmpq $-11, h_io_errno(%rip)
    jne .Hproxy_close
    movq $-504, %rax
.Hproxy_close:
    movq %rax, %rbx
    testq %rax, %rax
    jns .Hproxy_close_socket
    # This also covers conversion failure after a complete JSON snapshot and
    # downstream EPIPE/timeouts after observing stream usage or a terminator.
    movq $0, AC_USAGE_KNOWN(%r14)
    cmpq $0, h_stream_convert(%rip)
    je .Hproxy_close_socket
    cmpq $0, RQ_RESP_STARTED(%r12)
    je .Hproxy_close_socket
    call h_stream_error
.Hproxy_close_socket:
    movq h_up_fd(%rip), %rdi
    testq %rdi, %rdi
    js .Hproxy_closed
    movl $3, %eax
    syscall
    movq $-1, h_up_fd(%rip)
.Hproxy_closed:
    movq %rbx, %rax
.Hproxy_done:
    addq $24, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbp
    popq %rbx
    ret
.size http_proxy, .-http_proxy

.section .rodata
h_sse_k_error: .asciz "error"
h_sse_k_type: .asciz "type"
h_sse_k_usage: .asciz "usage"
h_sse_k_message: .asciz "message"
h_sse_k_response: .asciz "response"
h_sse_k_status: .asciz "status"
h_sse_k_delta: .asciz "delta"
h_sse_k_stop_reason: .asciz "stop_reason"
h_sse_k_prompt: .asciz "prompt_tokens"
h_sse_k_completion: .asciz "completion_tokens"
h_sse_k_input: .asciz "input_tokens"
h_sse_k_output: .asciz "output_tokens"
h_sse_k_candidates: .asciz "candidates"
h_sse_k_index: .asciz "index"
h_sse_k_finish_reason: .asciz "finishReason"
h_sse_k_metadata: .asciz "usageMetadata"
h_sse_k_g_prompt: .asciz "promptTokenCount"
h_sse_k_g_candidates: .asciz "candidatesTokenCount"
h_sse_message_start: .asciz "message_start"
h_sse_message_delta: .asciz "message_delta"
h_sse_message_stop: .asciz "message_stop"
h_sse_ping: .asciz "ping"
h_sse_block_start: .asciz "content_block_start"
h_sse_block_delta: .asciz "content_block_delta"
h_sse_block_stop: .asciz "content_block_stop"
h_sse_response_failed: .asciz "response.failed"
h_sse_response_incomplete: .asciz "response.incomplete"
h_sse_response_completed: .asciz "response.completed"
h_sse_completed: .asciz "completed"
h_sse_unspecified: .asciz "FINISH_REASON_UNSPECIFIED"
h_token_chars: .asciz "!#$%&'*+-.^_`|~"
h_http11: .asciz "HTTP/1.1"
h_http10: .asciz "HTTP/1.0"
h_content_length: .asciz "content-length"
h_transfer_encoding: .asciz "transfer-encoding"
h_content_type: .asciz "content-type"
h_connection_name: .asciz "connection"
h_upgrade_name: .asciz "upgrade"
h_host_name: .asciz "host"
h_expect_name: .asciz "expect"
h_authorization: .asciz "authorization"
h_x_api_key: .asciz "x-api-key"
h_x_goog_api_key: .asciz "x-goog-api-key"
h_proxy_authorization: .asciz "proxy-authorization"
h_keep_alive: .asciz "keep-alive"
h_proxy_connection: .asciz "proxy-connection"
h_te_name: .asciz "te"
h_trailer_name: .asciz "trailer"
h_anthropic_version: .asciz "anthropic-version"
h_chunked: .asciz "chunked"
h_websocket: .asciz "websocket"
h_continue_value: .asciz "100-continue"
h_bearer: .asciz "bearer"
h_continue_response: .ascii "HTTP/1.1 100 Continue\r\n\r\n"
h_response_prefix: .asciz "HTTP/1.1 "
h_response_middle: .asciz " Response\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: "
h_sse_response_middle: .asciz " Response\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n"
h_sse_error_chat: .ascii "data: {\"error\":{\"type\":\"gateway_error\",\"message\":\"upstream stream conversion failed\"}}\n\ndata: [DONE]\n\n"
h_sse_error_chat_end:
h_sse_error_ant: .ascii "event: error\ndata: {\"type\":\"error\",\"error\":{\"type\":\"api_error\",\"message\":\"upstream stream conversion failed\"}}\n\n"
h_sse_error_ant_end:
h_headers_end: .asciz "\r\n\r\n"
h_crlf: .asciz "\r\n"
h_space: .asciz " "
h_colon_space: .asciz ": "
h_request_protocol: .asciz " HTTP/1.1\r\nHost: "
h_close_header: .asciz "\r\nConnection: close\r\n"
h_upgrade_header: .asciz "\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n"
h_length_header: .asciz "Content-Length: "
h_authorization_header: .asciz "Authorization: Bearer "
h_anthropic_key_header: .asciz "x-api-key: "
h_google_key_header: .asciz "x-goog-api-key: "
h_anthropic_version_header: .asciz "anthropic-version: 2023-06-01\r\n"
h_event_stream: .asciz "text/event-stream"
h_head_method: .asciz "HEAD"
h_get_method: .asciz "GET"
.section .data.rel.ro
.balign 8
h_forbidden_trailers:
    .quad h_content_length, h_transfer_encoding, h_host_name
    .quad h_authorization, h_x_api_key, h_x_goog_api_key
    .quad h_connection_name, h_upgrade_name, 0
h_drop_headers:
    .quad h_content_length, h_transfer_encoding, h_host_name
    .quad h_authorization, h_x_api_key, h_x_goog_api_key
    .quad h_proxy_authorization, h_connection_name, h_upgrade_name
    .quad h_keep_alive, h_proxy_connection, h_te_name, h_trailer_name
    .quad h_expect_name, h_anthropic_version, 0

.section .bss
.balign 16
h_read_fd: .skip 8
h_read_pos: .skip 8
h_read_len: .skip 8
h_io_errno: .skip 8
h_read_buf: .skip 65536
h_request_head: .skip 65537
.balign 16
h_request_pairs: .skip 4096
h_request_body: .skip H_BODY_MAX
h_response_head: .skip 65537
h_response_copy: .skip 65537
.balign 16
h_response_pairs: .skip 4096
h_cl: .skip 8
h_te: .skip 8
h_type: .skip 8
h_auth: .skip 8
h_auth_len: .skip 8
h_expect: .skip 8
h_upgrade: .skip 8
h_connection: .skip 8
h_request_connection: .skip 8
h_host: .skip 8
h_header_count: .skip 8
h_line_len: .skip 8
h_line: .skip 8193
.balign 16
h_out_len: .skip 8
h_out: .skip H_OUT_MAX
h_number: .skip 32
h_ws_early_len: .skip 8
h_ws_early: .skip 65536
h_proxy_client: .skip 8
h_proxy_rq: .skip 8
h_proxy_up: .skip 8
h_proxy_body: .skip 8
h_proxy_body_len: .skip 8
h_proxy_ac: .skip 8
h_up_fd: .skip 8
h_response_head_len: .skip 8
h_remaining: .skip 8
h_do_convert: .skip 8
h_is_sse: .skip 8
h_capture_len: .skip 8
h_capture_bad: .skip 8
h_capture: .skip H_CAPTURE_MAX
h_converted: .skip H_CAPTURE_MAX
h_sse_line_len: .skip 8
h_sse_data_len: .skip 8
h_sse_bad: .skip 8
h_sse_error: .skip 8
h_sse_after_cr: .skip 8
h_sse_untrusted: .skip 8
h_sse_done: .skip 8
h_sse_final_usage: .skip 8
h_sse_started: .skip 8
h_sse_candidates_seen: .skip 8
h_sse_candidates_finished: .skip 8
h_sse_text: .skip 128
h_sse_tokens: .skip 32768*JT_SIZE
h_stream_convert: .skip 8
h_stream_error_sent: .skip 8
h_sse_line: .skip H_CAPTURE_MAX
h_sse_data: .skip H_CAPTURE_MAX
h_sse_converted: .skip H_CAPTURE_MAX
h_tunnel_buf: .skip 65536

.section .note.GNU-stack,"",@progbits
