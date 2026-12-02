# Persistent API keys and integer billing; Linux x86_64, SysV ABI, zero libc.
# Journal v1: fixed 256-byte records; SHA-256 covers the first 224 bytes.
# Locking uses a fresh open file description per transaction, including after fork.
.include "include/aigate.inc"
.include "sha256/sha256.inc"
.hidden sha256_hash, sha256_hex, sha256_compress, sha256_k

.equ ST_MAX, 256
.equ K_SIZE, 352
.equ K_ID, 0
.equ K_ACTIVE, 8                 # bit 0 active, bit 1 native passthrough
.equ K_BAL, 16
.equ K_RPM, 24
.equ K_EXP, 32
.equ K_WIN, 40
.equ K_COUNT, 48
.equ K_REQUESTS, 56
.equ K_CHARGED, 64
.equ K_PENDING, 72
.equ K_INPUT, 80
.equ K_OUTPUT, 88
.equ K_READ, 96
.equ K_WRITE, 104
.equ K_HASH, 112
.equ K_NAME, 144
.equ K_MODELS, 192              # up to 159 CSV bytes plus NUL
.equ R_TYPE, 8
.equ R_SEQ, 16
.equ R_KEY, 24
.equ R_TIME, 32
.equ R_AMOUNT, 40
.equ R_FLAGS, 48
.equ R_REQ, 56
.equ R_DATA, 64
.equ R_CREATE, 1
.equ R_REVOKE, 2
.equ R_CREDIT, 3
.equ R_AUTH, 4
.equ R_PENDING, 5
.equ R_CHARGE, 6
.equ R_PERMISSIONS, 7
.equ R_INTENT, 8
.equ R_MODELS, 9
.equ ST_MAGIC, 0x314c4e4a45544741

.section .rodata
st_filename: .asciz "journal.bin"
st_hex: .ascii "0123456789abcdef"
.section .data
.align 8
st_dirfd: .quad -1
st_fd: .quad -1
.section .bss
.align 16
st_busy: .skip 8
st_count: .skip 8
st_seq: .skip 8
st_bytes: .skip 8
st_query: .skip 8
st_match_type: .skip 8
st_log_count: .skip 8
st_log_next: .skip 8
st_log_records: .skip 64*256
st_table: .skip ST_MAX*K_SIZE
st_record: .skip 256
st_match: .skip 256
st_digest: .skip 32
st_random: .skip 32
st_plain: .skip 80
st_out: .skip 8
st_cap: .skip 8
st_len: .skip 8
st_err: .skip 8
st_totals: .skip K_SIZE
.text

# rdi=state directory. A state directory is private to its owner.
.globl store_init
store_init:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    movq %rdi, %r12
    movq $83, %rax
    movq $0700, %rsi
    syscall
    testq %rax, %rax
    jz .Lsi_open
    cmpq $-17, %rax
    jne .Lsi_done
.Lsi_open:
    movq $2, %rax
    movq %r12, %rdi
    movq $0xb0000, %rsi
    xorq %rdx, %rdx
    syscall
    testq %rax, %rax
    js .Lsi_done
    movq %rax, %rbx
    movq $91, %rax
    movq %rbx, %rdi
    movq $0700, %rsi
    syscall
    testq %rax, %rax
    js .Lsi_close_new
    movq st_dirfd(%rip), %rdi
    testq %rdi, %rdi
    js .Lsi_set
    movq $3, %rax
    syscall
.Lsi_set:
    movq %rbx, st_dirfd(%rip)
    xorq %rdi, %rdi
    call st_begin
    testq %rax, %rax
    js .Lsi_done
    xorq %rax, %rax
    call st_end
    jmp .Lsi_done
.Lsi_close_new:
    movq %rax, %r12
    movq $3, %rax
    movq %rbx, %rdi
    syscall
    movq %r12, %rax
.Lsi_done:
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret

# rdi=request ID to find while replaying (0 disables lookup).
st_begin:
    pushq %rbx
    pushq %r12
    subq $152, %rsp
    movq %rdi, %r12
.Lsb_mutex:
    movl $1, %eax
    xchgq %rax, st_busy(%rip)
    testq %rax, %rax
    jz .Lsb_locked
    movq $24, %rax
    syscall
    jmp .Lsb_mutex
.Lsb_locked:
    movq %r12, st_query(%rip)
    movq $0, st_match_type(%rip)
    movq st_dirfd(%rip), %rdi
    testq %rdi, %rdi
    js .Lsb_invalid
    movq $257, %rax
    leaq st_filename(%rip), %rsi
    movq $0xa0842, %rdx
    movq $0600, %r10
    syscall
    testq %rax, %rax
    js .Lsb_fail
    movq %rax, st_fd(%rip)
    movq %rax, %rdi
    movq $5, %rax
    movq %rsp, %rsi
    syscall
    testq %rax, %rax
    js .Lsb_fail
    movl 24(%rsp), %eax
    andl $0xf000, %eax
    cmpl $0x8000, %eax
    jne .Lsb_invalid
    cmpq $1, 16(%rsp)
    jne .Lsb_invalid
    movq $102, %rax
    syscall
    cmpl 28(%rsp), %eax
    jne .Lsb_invalid
    movq $91, %rax
    movq st_fd(%rip), %rdi
    movq $0600, %rsi
    syscall
    testq %rax, %rax
    js .Lsb_fail
.Lsb_flock:
    movq $73, %rax
    movq st_fd(%rip), %rdi
    movq $2, %rsi
    syscall
    cmpq $-4, %rax
    je .Lsb_flock
    testq %rax, %rax
    js .Lsb_fail
    movq $74, %rax
    movq st_dirfd(%rip), %rdi
    syscall
    testq %rax, %rax
    js .Lsb_fail
    leaq st_table(%rip), %rdi
    movq $(ST_MAX*K_SIZE/8), %rcx
    xorq %rax, %rax
    rep stosq
    movq %rax, st_count(%rip)
    movq %rax, st_seq(%rip)
    movq %rax, st_bytes(%rip)
    movq %rax, st_log_count(%rip)
    movq %rax, st_log_next(%rip)
.Lsb_next:
    xorq %rbx, %rbx
.Lsb_read:
    movq $0, %rax
    movq st_fd(%rip), %rdi
    leaq st_record(%rip), %rsi
    addq %rbx, %rsi
    movq $256, %rdx
    subq %rbx, %rdx
    syscall
    cmpq $-4, %rax
    je .Lsb_read
    testq %rax, %rax
    js .Lsb_fail
    jz .Lsb_eof
    addq %rax, %rbx
    cmpq $256, %rbx
    jb .Lsb_read
    movabsq $ST_MAGIC, %rax
    cmpq st_record(%rip), %rax
    jne .Lsb_corrupt
    movq st_seq(%rip), %rax
    incq %rax
    cmpq st_record+R_SEQ(%rip), %rax
    jne .Lsb_corrupt
    leaq st_record(%rip), %rdi
    movq $224, %rsi
    leaq st_digest(%rip), %rdx
    call sha256_hash
    leaq st_digest(%rip), %rdi
    leaq st_record+224(%rip), %rsi
    call st_equal32
    testq %rax, %rax
    jz .Lsb_corrupt
    call st_apply
    testq %rax, %rax
    js .Lsb_corrupt
    call st_remember_billing
    incq st_seq(%rip)
    addq $256, st_bytes(%rip)
    movq st_query(%rip), %rax
    testq %rax, %rax
    jz .Lsb_next
    cmpq st_record+R_REQ(%rip), %rax
    jne .Lsb_next
    movq st_record+R_TYPE(%rip), %rax
    cmpq $R_PENDING, %rax
    jb .Lsb_next
    movq %rax, st_match_type(%rip)
    leaq st_record(%rip), %rsi
    leaq st_match(%rip), %rdi
    movq $32, %rcx
    rep movsq
    jmp .Lsb_next
.Lsb_eof:
    testq %rbx, %rbx
    jz .Lsb_ok
    movq $77, %rax
    movq st_fd(%rip), %rdi
    movq st_bytes(%rip), %rsi
    syscall
    testq %rax, %rax
    js .Lsb_fail
    call st_sync
    testq %rax, %rax
    js .Lsb_fail
.Lsb_ok:
    xorq %rax, %rax
    jmp .Lsb_return
.Lsb_invalid:
    movq $-22, %rax
    jmp .Lsb_fail
.Lsb_corrupt:
    movq $-84, %rax
.Lsb_fail:
    call st_end
.Lsb_return:
    addq $152, %rsp
    popq %r12
    popq %rbx
    ret

# Keep the last 64 verified billing events, in a replay-only circular buffer.
# This is derived state: no journal format change and no separate log file.
st_remember_billing:
    movq st_record+R_TYPE(%rip), %rax
    cmpq $R_PENDING, %rax
    je .Lrb_keep
    cmpq $R_CHARGE, %rax
    je .Lrb_keep
    cmpq $R_INTENT, %rax
    jne .Lrb_done
.Lrb_keep:
    movq st_log_next(%rip), %rax
    shlq $8, %rax
    leaq st_log_records(%rip), %rdi
    addq %rax, %rdi
    leaq st_record(%rip), %rsi
    movl $32, %ecx
    rep movsq
    incq st_log_next(%rip)
    andq $63, st_log_next(%rip)
    cmpq $64, st_log_count(%rip)
    jae .Lrb_done
    incq st_log_count(%rip)
.Lrb_done:
    ret

# Return rax unchanged while releasing the journal and process-local mutex.
st_end:
    pushq %rax
    movq st_fd(%rip), %rdi
    testq %rdi, %rdi
    js .Lse_unlock
    movq $3, %rax
    syscall
    movq $-1, st_fd(%rip)
.Lse_unlock:
    movq $0, st_busy(%rip)
    popq %rax
    ret

# rdi=id -> rax=slot or 0. All callers hold the transaction lock.
st_slot:
    testq %rdi, %rdi
    jle .Lss_none
    cmpq st_count(%rip), %rdi
    ja .Lss_none
    decq %rdi
    imulq $K_SIZE, %rdi, %rax
    leaq st_table(%rip), %rdx
    addq %rdx, %rax
    ret
.Lss_none:
    xorq %rax, %rax
    ret

# Compare exactly 32 bytes without data-dependent branches.
st_equal32:
    movq 0(%rdi), %rax
    xorq 0(%rsi), %rax
    movq 8(%rdi), %rdx
    xorq 8(%rsi), %rdx
    orq %rdx, %rax
    movq 16(%rdi), %rdx
    xorq 16(%rsi), %rdx
    orq %rdx, %rax
    movq 24(%rdi), %rdx
    xorq 24(%rsi), %rdx
    orq %rdx, %rax
    sete %al
    movzbl %al, %eax
    ret

# Validate and replay one checksummed record.
st_apply:
    pushq %rbx
    movq st_record+R_KEY(%rip), %rdi
    movq st_record+R_TYPE(%rip), %r8
    cmpq $R_CREATE, %r8
    je .Lsa_create
    call st_slot
    testq %rax, %rax
    jz .Lsa_bad
    movq %rax, %rbx
    cmpq $R_REVOKE, %r8
    je .Lsa_revoke
    cmpq $R_CREDIT, %r8
    je .Lsa_credit
    cmpq $R_AUTH, %r8
    je .Lsa_auth
    cmpq $R_PENDING, %r8
    je .Lsa_pending
    cmpq $R_INTENT, %r8
    je .Lsa_intent
    cmpq $R_PERMISSIONS, %r8
    je .Lsa_permissions
    cmpq $R_MODELS, %r8
    je .Lsa_models
    cmpq $R_CHARGE, %r8
    jne .Lsa_bad
    movq st_record+R_AMOUNT(%rip), %rax
    testq %rax, %rax
    js .Lsa_bad
    subq %rax, K_BAL(%rbx)
    jo .Lsa_bad
    addq %rax, K_CHARGED(%rbx)
    jo .Lsa_bad
    movq st_record+R_DATA+AC_INPUT(%rip), %rax
    addq %rax, K_INPUT(%rbx)
    jc .Lsa_bad
    movq st_record+R_DATA+AC_OUTPUT(%rip), %rax
    addq %rax, K_OUTPUT(%rbx)
    jc .Lsa_bad
    movq st_record+R_DATA+AC_CACHE_READ(%rip), %rax
    addq %rax, K_READ(%rbx)
    jc .Lsa_bad
    movq st_record+R_DATA+AC_CACHE_WRITE(%rip), %rax
    addq %rax, K_WRITE(%rbx)
    jc .Lsa_bad
    cmpq $0, st_record+R_FLAGS(%rip)
    je .Lsa_ok
    cmpq $1, st_record+R_FLAGS(%rip)
    jne .Lsa_bad
    cmpq $0, K_PENDING(%rbx)
    je .Lsa_bad
    decq K_PENDING(%rbx)
    jmp .Lsa_ok
.Lsa_create:
    movq st_count(%rip), %rax
    cmpq $ST_MAX, %rax
    jae .Lsa_bad
    incq %rax
    cmpq %rax, %rdi
    jne .Lsa_bad
    movq %rax, st_count(%rip)
    call st_slot
    movq %rax, %rbx
    movq st_record+R_KEY(%rip), %rax
    movq %rax, K_ID(%rbx)
    movq $1, K_ACTIVE(%rbx)
    movq st_record+R_AMOUNT(%rip), %rax
    testq %rax, %rax
    jle .Lsa_bad
    movq %rax, K_BAL(%rbx)
    movq st_record+64(%rip), %rax
    testq %rax, %rax
    js .Lsa_bad
    movq %rax, K_RPM(%rbx)
    movq st_record+72(%rip), %rax
    testq %rax, %rax
    js .Lsa_bad
    movq %rax, K_EXP(%rbx)
    leaq st_record+80(%rip), %rsi
    leaq K_HASH(%rbx), %rdi
    movq $10, %rcx
    rep movsq
    cmpb $0, K_NAME+47(%rbx)
    jne .Lsa_bad
    jmp .Lsa_ok
.Lsa_revoke:
    movq $0, K_ACTIVE(%rbx)
    jmp .Lsa_ok
.Lsa_credit:
    movq st_record+R_AMOUNT(%rip), %rax
    testq %rax, %rax
    jle .Lsa_bad
    addq %rax, K_BAL(%rbx)
    jo .Lsa_bad
    jmp .Lsa_ok
.Lsa_auth:
    testq $1, K_ACTIVE(%rbx)
    jz .Lsa_bad
    movq st_record+R_TIME(%rip), %rax
    xorq %rdx, %rdx
    movq $60, %rcx
    divq %rcx
    cmpq K_WIN(%rbx), %rax
    je .Lsa_auth_same
    movq %rax, K_WIN(%rbx)
    movq $0, K_COUNT(%rbx)
.Lsa_auth_same:
    addq $1, K_COUNT(%rbx)
    jc .Lsa_bad
    addq $1, K_REQUESTS(%rbx)
    jc .Lsa_bad
    jmp .Lsa_ok
.Lsa_pending:
    cmpq $0, st_record+R_FLAGS(%rip)
    je .Lsa_intent
    cmpq $1, st_record+R_FLAGS(%rip)
    jne .Lsa_bad
    cmpq $0, K_PENDING(%rbx)
    je .Lsa_bad
    jmp .Lsa_ok
.Lsa_intent:
    cmpq $0, st_record+R_FLAGS(%rip)
    jne .Lsa_bad
    addq $1, K_PENDING(%rbx)
    jc .Lsa_bad
    jmp .Lsa_ok
.Lsa_permissions:
    testq $1, K_ACTIVE(%rbx)
    jz .Lsa_bad
    movq st_record+R_AMOUNT(%rip), %rax
    cmpq $1, %rax
    ja .Lsa_bad
    leaq 1(%rax,%rax), %rax
    movq %rax, K_ACTIVE(%rbx)
    jmp .Lsa_ok
.Lsa_models:
    testq $1, K_ACTIVE(%rbx)
    jz .Lsa_bad
    leaq st_record+R_DATA(%rip), %rdi
    call st_models_validate
    testq %rax, %rax
    js .Lsa_bad
    leaq st_record+R_DATA(%rip), %rsi
    leaq K_MODELS(%rbx), %rdi
    movl $20, %ecx
    rep movsq
.Lsa_ok:
    xorq %rax, %rax
    popq %rbx
    ret
.Lsa_bad:
    movq $-84, %rax
    popq %rbx
    ret

# rdi=type,rsi=key,r dx=amount -> zeroed record with sequence and timestamp.
st_new_record:
    movq %rdi, %r8
    movq %rsi, %r9
    movq %rdx, %r10
    leaq st_record(%rip), %rdi
    xorq %rax, %rax
    movq $32, %rcx
    rep stosq
    movabsq $ST_MAGIC, %rax
    movq %rax, st_record(%rip)
    movq %r8, st_record+R_TYPE(%rip)
    movq %r9, st_record+R_KEY(%rip)
    movq %r10, st_record+R_AMOUNT(%rip)
    movq st_seq(%rip), %rax
    incq %rax
    movq %rax, st_record+R_SEQ(%rip)
    movq $201, %rax
    xorq %rdi, %rdi
    syscall
    movq %rax, st_record+R_TIME(%rip)
    ret

st_sync:
    movq $74, %rax
    movq st_fd(%rip), %rdi
    syscall
    cmpq $-4, %rax
    je st_sync
    ret

st_append:
    pushq %rbx
    leaq st_record(%rip), %rdi
    movq $224, %rsi
    leaq st_record+224(%rip), %rdx
    call sha256_hash
    movq $8, %rax
    movq st_fd(%rip), %rdi
    xorq %rsi, %rsi
    movq $2, %rdx
    syscall
    testq %rax, %rax
    js .Lap_done
    xorq %rbx, %rbx
.Lap_write:
    movq $1, %rax
    movq st_fd(%rip), %rdi
    leaq st_record(%rip), %rsi
    addq %rbx, %rsi
    movq $256, %rdx
    subq %rbx, %rdx
    syscall
    cmpq $-4, %rax
    je .Lap_write
    testq %rax, %rax
    js .Lap_done
    jz .Lap_zero
    addq %rax, %rbx
    cmpq $256, %rbx
    jb .Lap_write
    call st_sync
    jmp .Lap_done
.Lap_zero:
    movq $-5, %rax
.Lap_done:
    popq %rbx
    ret

# Strict UTF-8, at most 47 bytes; keeps JSON output valid and rejects overlongs.
st_name_length:
    xorq %rax, %rax
.Lnl_next:
    movzbl (%rdi,%rax), %edx
    testl %edx, %edx
    jz .Lnl_done
    cmpq $47, %rax
    jae .Lnl_bad
    incl %eax
    cmpl $0x80, %edx
    jb .Lnl_next
    cmpl $0xc2, %edx
    jb .Lnl_bad
    movl $1, %ecx
    cmpl $0xdf, %edx
    jbe .Lnl_cont
    incl %ecx
    cmpl $0xef, %edx
    jbe .Lnl_three
    incl %ecx
    cmpl $0xf4, %edx
    ja .Lnl_bad
    movzbl (%rdi,%rax), %r8d
    cmpl $0xf0, %edx
    jne .Lnl_four_hi
    cmpl $0x90, %r8d
    jb .Lnl_bad
.Lnl_four_hi:
    cmpl $0xf4, %edx
    jne .Lnl_cont
    cmpl $0x8f, %r8d
    ja .Lnl_bad
    jmp .Lnl_cont
.Lnl_three:
    movzbl (%rdi,%rax), %r8d
    cmpl $0xe0, %edx
    jne .Lnl_three_hi
    cmpl $0xa0, %r8d
    jb .Lnl_bad
.Lnl_three_hi:
    cmpl $0xed, %edx
    jne .Lnl_cont
    cmpl $0x9f, %r8d
    ja .Lnl_bad
.Lnl_cont:
    cmpq $47, %rax
    jae .Lnl_bad
    movzbl (%rdi,%rax), %edx
    andl $0xc0, %edx
    cmpl $0x80, %edx
    jne .Lnl_bad
    incq %rax
    decl %ecx
    jnz .Lnl_cont
    jmp .Lnl_next
.Lnl_done:
    testq %rax, %rax
    jz .Lnl_bad
    ret
.Lnl_bad:
    movq $-22, %rax
    ret

# rdi=name,rsi=credit,rdx=rpm,rcx=expiry,r8=out>=80; plaintext returned once.
.globl store_key_create
store_key_create:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $16, %rsp
    movq %rdi, %r12
    movq %rsi, %r13
    movq %rdx, %r14
    movq %rcx, %r15
    movq %r8, (%rsp)
    testq %r13, %r13
    jle .Lkc_invalid
    testq %r14, %r14
    js .Lkc_invalid
    testq %r15, %r15
    js .Lkc_invalid
    call st_name_length
    testq %rax, %rax
    js .Lkc_done
    movq %rax, 8(%rsp)
    xorq %rdi, %rdi
    call st_begin
    testq %rax, %rax
    js .Lkc_done
    cmpq $ST_MAX, st_count(%rip)
    jae .Lkc_full
    xorq %rbx, %rbx
.Lkc_random:
    movq $318, %rax
    leaq st_random(%rip), %rdi
    addq %rbx, %rdi
    movq $32, %rsi
    subq %rbx, %rsi
    xorq %rdx, %rdx
    syscall
    cmpq $-4, %rax
    je .Lkc_random
    testq %rax, %rax
    jle .Lkc_end
    addq %rax, %rbx
    cmpq $32, %rbx
    jb .Lkc_random
    leaq st_plain(%rip), %rdi
    movl $0x005f6761, (%rdi)
    leaq st_random(%rip), %rsi
    leaq st_hex(%rip), %r8
    xorq %rcx, %rcx
.Lkc_hex:
    movzbl (%rsi,%rcx), %eax
    movl %eax, %edx
    shrl $4, %edx
    andl $15, %eax
    movzbl (%r8,%rdx), %edx
    movb %dl, 3(%rdi,%rcx,2)
    movzbl (%r8,%rax), %eax
    movb %al, 4(%rdi,%rcx,2)
    incq %rcx
    cmpq $32, %rcx
    jb .Lkc_hex
    movb $0, 67(%rdi)
    movq $R_CREATE, %rdi
    movq st_count(%rip), %rsi
    incq %rsi
    movq %rsi, %rbx
    movq %r13, %rdx
    call st_new_record
    movq %r14, st_record+64(%rip)
    movq %r15, st_record+72(%rip)
    leaq st_plain(%rip), %rdi
    movq $67, %rsi
    leaq st_record+80(%rip), %rdx
    call sha256_hash
    movq %r12, %rsi
    leaq st_record+112(%rip), %rdi
    movq 8(%rsp), %rcx
    rep movsb
    call st_append
    testq %rax, %rax
    js .Lkc_end
    leaq st_plain(%rip), %rsi
    movq (%rsp), %rdi
    movq $68, %rcx
    rep movsb
    movq %rbx, %rax
    jmp .Lkc_end
.Lkc_full:
    movq $-28, %rax
.Lkc_end:
    movq %rax, %rbx
    leaq st_plain(%rip), %rdi
    xorq %rax, %rax
    movq $10, %rcx
    rep stosq
    leaq st_random(%rip), %rdi
    movq $4, %rcx
    rep stosq
    movq %rbx, %rax
    call st_end
    jmp .Lkc_done
.Lkc_invalid:
    movq $-22, %rax
.Lkc_done:
    addq $16, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    ret

.globl store_key_revoke
store_key_revoke:
    pushq %rbx
    movq %rdi, %rbx
    xorq %rdi, %rdi
    call st_begin
    testq %rax, %rax
    js .Lkr_done
    movq %rbx, %rdi
    call st_slot
    testq %rax, %rax
    jz .Lkr_missing
    cmpq $0, K_ACTIVE(%rax)
    je .Lkr_already
    movq $R_REVOKE, %rdi
    movq %rbx, %rsi
    xorq %rdx, %rdx
    call st_new_record
    call st_append
    jmp .Lkr_end
.Lkr_missing:
    movq $-2, %rax
    jmp .Lkr_end
.Lkr_already:
    xorq %rax, %rax
.Lkr_end:
    call st_end
.Lkr_done:
    popq %rbx
    ret

# Flags: bit 0 grants native passthrough. Revoked keys cannot be granted access.
.globl store_set_permissions
store_set_permissions:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    movq %rdi, %rbx
    movq %rsi, %r12
    cmpq $1, %r12
    ja .Lsp_invalid
    xorq %rdi, %rdi
    call st_begin
    testq %rax, %rax
    js .Lsp_done
    movq %rbx, %rdi
    call st_slot
    testq %rax, %rax
    jz .Lsp_missing
    movq K_ACTIVE(%rax), %rax
    testq $1, %rax
    jz .Lsp_revoked
    shrq $1, %rax
    cmpq %r12, %rax
    je .Lsp_unchanged
    movq $R_PERMISSIONS, %rdi
    movq %rbx, %rsi
    movq %r12, %rdx
    call st_new_record
    call st_append
    jmp .Lsp_end
.Lsp_missing:
    movq $-2, %rax
    jmp .Lsp_end
.Lsp_revoked:
    movq $-13, %rax
    jmp .Lsp_end
.Lsp_unchanged:
    xorq %rax, %rax
.Lsp_end:
    call st_end
    jmp .Lsp_done
.Lsp_invalid:
    movq $-22, %rax
.Lsp_done:
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret

.globl store_permissions
store_permissions:
    pushq %rbx
    movq %rdi, %rbx
    xorq %rdi, %rdi
    call st_begin
    testq %rax, %rax
    js .Lpg_done
    movq %rbx, %rdi
    call st_slot
    testq %rax, %rax
    jz .Lpg_missing
    movq K_ACTIVE(%rax), %rax
    testq $1, %rax
    jz .Lpg_revoked
    shrq $1, %rax
    jmp .Lpg_end
.Lpg_missing:
    movq $-2, %rax
    jmp .Lpg_end
.Lpg_revoked:
    movq $-13, %rax
.Lpg_end:
    call st_end
.Lpg_done:
    popq %rbx
    ret

# Return the first exact CSV entry matching rsi/rdx bytes, or zero. rdi is a
# previously validated NUL CSV. Does not modify rdx, the model byte length.
st_model_find:
    movq %rdi, %r8
.Lmf_entry:
    cmpb $0, (%r8)
    je .Lmf_none
    xorl %ecx, %ecx
.Lmf_length:
    movzbl (%r8,%rcx), %eax
    testl %eax, %eax
    jz .Lmf_compare
    cmpb $',', %al
    je .Lmf_compare
    incq %rcx
    jmp .Lmf_length
.Lmf_compare:
    cmpq %rdx, %rcx
    jne .Lmf_next
    xorl %r9d, %r9d
.Lmf_byte:
    cmpq %rdx, %r9
    jae .Lmf_found
    movzbl (%r8,%r9), %eax
    cmpb %al, (%rsi,%r9)
    jne .Lmf_next
    incq %r9
    jmp .Lmf_byte
.Lmf_next:
    addq %rcx, %r8
    cmpb $0, (%r8)
    je .Lmf_none
    incq %r8
    jmp .Lmf_entry
.Lmf_found:
    movq %r8, %rax
    ret
.Lmf_none:
    xorl %eax, %eax
    ret

# Empty CSV means unrestricted. Otherwise 1..63 printable non-space ASCII
# bytes per entry, no empty or duplicate entries; whole CSV <=159 bytes.
st_models_validate:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq %rdi, %rbx
    xorl %eax, %eax
    xorl %ecx, %ecx
.Lmv_scan:
    cmpq $160, %rax
    jae .Lmv_bad
    movzbl (%rbx,%rax), %edx
    testl %edx, %edx
    jz .Lmv_end
    cmpb $',', %dl
    je .Lmv_comma
    cmpb $33, %dl
    jb .Lmv_bad
    cmpb $126, %dl
    ja .Lmv_bad
    incq %rcx
    cmpq $63, %rcx
    ja .Lmv_bad
    jmp .Lmv_next
.Lmv_comma:
    testq %rcx, %rcx
    jz .Lmv_bad
    xorl %ecx, %ecx
.Lmv_next:
    incq %rax
    jmp .Lmv_scan
.Lmv_end:
    testq %rax, %rax
    jz .Lmv_done
    testq %rcx, %rcx
    jz .Lmv_bad
    movq %rax, %r12
    movq %rbx, %r13
.Lmv_entry:
    xorl %edx, %edx
.Lmv_length:
    movzbl (%r13,%rdx), %eax
    testl %eax, %eax
    jz .Lmv_unique
    cmpb $',', %al
    je .Lmv_unique
    incq %rdx
    jmp .Lmv_length
.Lmv_unique:
    movq %rbx, %rdi
    movq %r13, %rsi
    call st_model_find
    cmpq %r13, %rax
    jne .Lmv_bad
    addq %rdx, %r13
    cmpb $0, (%r13)
    je .Lmv_valid
    incq %r13
    jmp .Lmv_entry
.Lmv_valid:
    movq %r12, %rax
    jmp .Lmv_done
.Lmv_bad:
    movq $-22, %rax
.Lmv_done:
    popq %r13
    popq %r12
    popq %rbx
    ret

.globl store_set_models
store_set_models:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq %rdi, %rbx
    movq %rsi, %r12
    movq %rsi, %rdi
    call st_models_validate
    testq %rax, %rax
    js .Lsm_done
    movq %rax, %r13
    xorl %edi, %edi
    call st_begin
    testq %rax, %rax
    js .Lsm_done
    movq %rbx, %rdi
    call st_slot
    testq %rax, %rax
    jz .Lsm_missing
    testq $1, K_ACTIVE(%rax)
    jz .Lsm_denied
    leaq K_MODELS(%rax), %rdi
    movq %r12, %rsi
    leaq 1(%r13), %rcx
    repe cmpsb
    je .Lsm_unchanged
    movl $R_MODELS, %edi
    movq %rbx, %rsi
    xorl %edx, %edx
    call st_new_record
    leaq st_record+R_DATA(%rip), %rdi
    movq %r12, %rsi
    movq %r13, %rcx
    rep movsb
    call st_append
    jmp .Lsm_end
.Lsm_missing:
    movq $-2, %rax
    jmp .Lsm_end
.Lsm_denied:
    movq $-13, %rax
    jmp .Lsm_end
.Lsm_unchanged:
    xorl %eax, %eax
.Lsm_end:
    call st_end
.Lsm_done:
    popq %r13
    popq %r12
    popq %rbx
    ret

.globl store_models_restricted
store_models_restricted:
    pushq %rbx
    movq %rdi, %rbx
    xorl %edi, %edi
    call st_begin
    testq %rax, %rax
    js .Lmr_done
    movq %rbx, %rdi
    call st_slot
    testq %rax, %rax
    jz .Lmr_missing
    testq $1, K_ACTIVE(%rax)
    jz .Lmr_denied
    cmpb $0, K_MODELS(%rax)
    setne %al
    movzbl %al, %eax
    jmp .Lmr_end
.Lmr_missing:
    movq $-2, %rax
    jmp .Lmr_end
.Lmr_denied:
    movq $-13, %rax
.Lmr_end:
    call st_end
.Lmr_done:
    popq %rbx
    ret

.globl store_check_model
store_check_model:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    movq %rdi, %rbx
    movq %rsi, %r12
    xorl %edi, %edi
    call st_begin
    testq %rax, %rax
    js .Lcm_done
    movq %rbx, %rdi
    call st_slot
    testq %rax, %rax
    jz .Lcm_missing
    testq $1, K_ACTIVE(%rax)
    jz .Lcm_denied
    movq %rax, %rbx
    cmpb $0, K_MODELS(%rbx)
    je .Lcm_allowed
    testq %r12, %r12
    jz .Lcm_denied
    xorl %edx, %edx
.Lcm_length:
    cmpq $63, %rdx
    ja .Lcm_denied
    cmpb $0, (%r12,%rdx)
    je .Lcm_find
    incq %rdx
    jmp .Lcm_length
.Lcm_find:
    testq %rdx, %rdx
    jz .Lcm_denied
    leaq K_MODELS(%rbx), %rdi
    movq %r12, %rsi
    call st_model_find
    testq %rax, %rax
    jz .Lcm_denied
.Lcm_allowed:
    xorl %eax, %eax
    jmp .Lcm_end
.Lcm_missing:
    movq $-2, %rax
    jmp .Lcm_end
.Lcm_denied:
    movq $-13, %rax
.Lcm_end:
    call st_end
.Lcm_done:
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret

.globl store_credit
store_credit:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    movq %rdi, %rbx
    movq %rsi, %r12
    testq %r12, %r12
    jle .Lcr_invalid
    xorq %rdi, %rdi
    call st_begin
    testq %rax, %rax
    js .Lcr_done
    movq %rbx, %rdi
    call st_slot
    testq %rax, %rax
    jz .Lcr_missing
    movq K_BAL(%rax), %rax
    addq %r12, %rax
    jo .Lcr_overflow
    movq $R_CREDIT, %rdi
    movq %rbx, %rsi
    movq %r12, %rdx
    call st_new_record
    call st_append
    jmp .Lcr_end
.Lcr_missing:
    movq $-2, %rax
    jmp .Lcr_end
.Lcr_overflow:
    movq $-75, %rax
.Lcr_end:
    call st_end
    jmp .Lcr_done
.Lcr_invalid:
    movq $-22, %rax
.Lcr_done:
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret

# Successful auth consumes one request in the current Unix-minute RPM window.
.globl store_auth
store_auth:
    xorl %edx, %edx
    jmp .Lau_common

# Read-only identity: active and unexpired; no balance/RPM gate or auth event.
.globl store_identify
store_identify:
    movl $1, %edx
.Lau_common:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq %rdx, %r13
    movq %rdi, %r12
    cmpq $67, %rsi
    jne .Lau_denied
    xorq %rdi, %rdi
    call st_begin
    testq %rax, %rax
    js .Lau_done
    movq %r12, %rdi
    movq $67, %rsi
    leaq st_digest(%rip), %rdx
    call sha256_hash
    leaq st_table(%rip), %rbx
    movq st_count(%rip), %r12
.Lau_find:
    testq %r12, %r12
    jz .Lau_deny_end
    leaq st_digest(%rip), %rdi
    leaq K_HASH(%rbx), %rsi
    call st_equal32
    testq %rax, %rax
    jnz .Lau_found
    addq $K_SIZE, %rbx
    decq %r12
    jmp .Lau_find
.Lau_found:
    testq $1, K_ACTIVE(%rbx)
    jz .Lau_deny_end
    testq %r13, %r13
    jnz .Lau_clock
    cmpq $0, K_BAL(%rbx)
    jle .Lau_credit
.Lau_clock:
    movq $201, %rax
    xorq %rdi, %rdi
    syscall
    testq %rax, %rax
    js .Lau_end
    cmpq $0, K_EXP(%rbx)
    je .Lau_rpm
    cmpq K_EXP(%rbx), %rax
    jae .Lau_deny_end
.Lau_rpm:
    testq %r13, %r13
    jnz .Lau_identified
    cmpq $0, K_RPM(%rbx)
    je .Lau_accept
    xorq %rdx, %rdx
    movq $60, %rcx
    divq %rcx
    cmpq K_WIN(%rbx), %rax
    jne .Lau_accept
    movq K_COUNT(%rbx), %rax
    cmpq K_RPM(%rbx), %rax
    jae .Lau_rate
.Lau_accept:
    movq K_ID(%rbx), %r13
    movq $R_AUTH, %rdi
    movq %r13, %rsi
    xorq %rdx, %rdx
    call st_new_record
    call st_append
    testq %rax, %rax
    js .Lau_end
    movq %r13, %rax
    jmp .Lau_end
.Lau_identified:
    movq K_ID(%rbx), %rax
    jmp .Lau_end
.Lau_rate:
    movq $-11, %rax
    jmp .Lau_end
.Lau_credit:
    movq $-122, %rax
    jmp .Lau_end
.Lau_deny_end:
    movq $-13, %rax
.Lau_end:
    call st_end
    jmp .Lau_done
.Lau_denied:
    movq $-13, %rax
.Lau_done:
    popq %r13
    popq %r12
    popq %rbx
    ret

# rdi=AC. Sum four 128-bit products, then one ceiling division, plus flat cost.
st_calculate:
    xorq %r8, %r8
    xorq %r9, %r9
    xorq %rcx, %rcx
.Lcalc_product:
    movq AC_INPUT(%rdi,%rcx,8), %rax
    testq %rax, %rax
    js .Lcalc_bad
    movq AC_INPUT_RATE(%rdi,%rcx,8), %rsi
    testq %rsi, %rsi
    js .Lcalc_bad
    mulq %rsi
    addq %rax, %r8
    adcq %rdx, %r9
    jc .Lcalc_overflow
    incq %rcx
    cmpq $4, %rcx
    jb .Lcalc_product
    cmpq $0, AC_REASONING(%rdi)
    jl .Lcalc_bad
    addq $999999, %r8
    adcq $0, %r9
    jc .Lcalc_overflow
    cmpq $1000000, %r9
    jae .Lcalc_overflow
    movq %r8, %rax
    movq %r9, %rdx
    movq $1000000, %rsi
    divq %rsi
    testq %rax, %rax
    js .Lcalc_overflow
    movq AC_FLAT_COST(%rdi), %rdx
    testq %rdx, %rdx
    js .Lcalc_bad
    addq %rdx, %rax
    jo .Lcalc_overflow
    ret
.Lcalc_bad:
    movq $-22, %rax
    ret
.Lcalc_overflow:
    movq $-75, %rax
    ret

.globl store_charge
store_charge:
    xorl %esi, %esi
    jmp .Lch_common

# Durable request intent. Caller must fsync this before sending any upstream
# bytes, and must not replay an interrupted request. A zero ID is invalid here.
# The final store_charge transitions this intent to pending or settled exactly
# once. Exact duplicate intent calls are idempotent; later final states conflict.
.globl store_intent
store_intent:
    movl $R_INTENT, %esi
.Lch_common:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    movq %rdi, %r12
    movq %rsi, %r14
    cmpq $1, AC_USAGE_KNOWN(%r12)
    ja .Lch_invalid
    cmpq $R_INTENT, %r14
    jne .Lch_id
    cmpq $0, AC_USAGE_KNOWN(%r12)
    jne .Lch_invalid
    cmpq $0, AC_REQUEST_ID(%r12)
    je .Lch_invalid
    cmpq $0, AC_PROVIDER(%r12)
    jle .Lch_invalid
    xorl %ecx, %ecx
.Lch_intent_fields:
    cmpq $0, AC_INPUT(%r12,%rcx,8)
    jl .Lch_invalid
    incq %rcx
    cmpq $10, %rcx
    jb .Lch_intent_fields
.Lch_id:
    cmpq $0, AC_REQUEST_ID(%r12)
    jne .Lch_begin
.Lch_random:
    movq $318, %rax
    leaq AC_REQUEST_ID(%r12), %rdi
    movq $8, %rsi
    xorq %rdx, %rdx
    syscall
    cmpq $-4, %rax
    je .Lch_random
    cmpq $8, %rax
    jne .Lch_random_fail
    cmpq $0, AC_REQUEST_ID(%r12)
    je .Lch_random
.Lch_begin:
    movq AC_REQUEST_ID(%r12), %rdi
    call st_begin
    testq %rax, %rax
    js .Lch_done
    movq AC_KEY_ID(%r12), %rdi
    call st_slot
    testq %rax, %rax
    jz .Lch_missing
    movq %rax, %rbx
    cmpq $0, AC_USAGE_KNOWN(%r12)
    je .Lch_pending
    movq %r12, %rdi
    call st_calculate
    testq %rax, %rax
    js .Lch_end
    movq %rax, %r13
    movq %rax, AC_COST(%r12)
    movq $R_CHARGE, %r14
    jmp .Lch_dedup
.Lch_pending:
    movq $-1, AC_COST(%r12)
    xorq %r13, %r13
    cmpq $R_INTENT, %r14
    je .Lch_dedup
    movq $R_PENDING, %r14
.Lch_dedup:
    xorq %r15, %r15
    movq st_match_type(%rip), %rax
    testq %rax, %rax
    jz .Lch_validate
    movq AC_KEY_ID(%r12), %rdx
    cmpq st_match+R_KEY(%rip), %rdx
    jne .Lch_conflict
    cmpq %r14, %rax
    je .Lch_compare
    cmpq $R_INTENT, %r14
    je .Lch_conflict
    cmpq $R_INTENT, %rax
    je .Lch_transition
    cmpq $R_PENDING, %rax
    jne .Lch_conflict
    cmpq $R_CHARGE, %r14
    jne .Lch_conflict
.Lch_transition:
    movq AC_PROVIDER(%r12), %rax
    cmpq st_match+R_DATA+AC_PROVIDER(%rip), %rax
    jne .Lch_conflict
    movq $1, %r15
    jmp .Lch_validate
.Lch_compare:
    movq %r12, %rsi
    leaq st_match+R_DATA(%rip), %rdi
    movq $16, %rcx
    repe cmpsq
    jne .Lch_conflict
    xorq %rax, %rax
    jmp .Lch_end
.Lch_validate:
    cmpq $R_CHARGE, %r14
    jne .Lch_write
    movq K_BAL(%rbx), %rax
    subq %r13, %rax
    jo .Lch_overflow
    movq K_CHARGED(%rbx), %rax
    addq %r13, %rax
    jo .Lch_overflow
    xorq %rcx, %rcx
.Lch_tokens:
    movq K_INPUT(%rbx,%rcx,8), %rax
    addq AC_INPUT(%r12,%rcx,8), %rax
    jc .Lch_overflow
    incq %rcx
    cmpq $4, %rcx
    jb .Lch_tokens
.Lch_write:
    movq %r14, %rdi
    movq AC_KEY_ID(%r12), %rsi
    movq %r13, %rdx
    call st_new_record
    movq %r15, st_record+R_FLAGS(%rip)
    movq AC_REQUEST_ID(%r12), %rax
    movq %rax, st_record+R_REQ(%rip)
    movq %r12, %rsi
    leaq st_record+R_DATA(%rip), %rdi
    movq $16, %rcx
    rep movsq
    call st_append
    jmp .Lch_end
.Lch_conflict:
    movq $-17, %rax
    jmp .Lch_end
.Lch_missing:
    movq $-2, %rax
    jmp .Lch_end
.Lch_overflow:
    movq $-75, %rax
.Lch_end:
    call st_end
    jmp .Lch_done
.Lch_random_fail:
    testq %rax, %rax
    js .Lch_done
    movq $-5, %rax
    jmp .Lch_done
.Lch_invalid:
    movq $-22, %rax
.Lch_done:
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    ret

# Bounded JSON output. Names are validated UTF-8 and escaped on serialization.
st_json_begin:
    movq %rdi, st_out(%rip)
    movq %rsi, st_cap(%rip)
    movq $0, st_len(%rip)
    movq $0, st_err(%rip)
    ret
st_char:
    movq st_len(%rip), %rax
    cmpq st_cap(%rip), %rax
    jae .Ljc_full
    movq st_out(%rip), %rdx
    movb %dil, (%rdx,%rax)
    incq %rax
    movq %rax, st_len(%rip)
    ret
.Ljc_full:
    movq $-28, st_err(%rip)
    ret
st_text:
    pushq %rbx
    movq %rdi, %rbx
.Ljt_loop:
    movzbl (%rbx), %edi
    testl %edi, %edi
    jz .Ljt_done
    call st_char
    incq %rbx
    jmp .Ljt_loop
.Ljt_done:
    popq %rbx
    ret
st_uint:
    subq $40, %rsp
    movq %rdi, %rax
    leaq 31(%rsp), %r8
    movb $0, (%r8)
    movq $10, %r9
.Lju_digit:
    xorq %rdx, %rdx
    divq %r9
    addb $'0', %dl
    decq %r8
    movb %dl, (%r8)
    testq %rax, %rax
    jnz .Lju_digit
    movq %r8, %rdi
    call st_text
    addq $40, %rsp
    ret
st_sint:
    testq %rdi, %rdi
    jns st_uint
    pushq %rdi
    movq $'-', %rdi
    call st_char
    popq %rdi
    negq %rdi
    jmp st_uint
st_string:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    movq %rdi, %rbx
    movq $'"', %rdi
    call st_char
.Ljs_loop:
    movzbl (%rbx), %r12d
    testl %r12d, %r12d
    jz .Ljs_end
    cmpl $32, %r12d
    jb .Ljs_control
    cmpl $'"', %r12d
    je .Ljs_slash
    cmpl $'\\', %r12d
    jne .Ljs_emit
.Ljs_slash:
    movq $'\\', %rdi
    call st_char
    jmp .Ljs_emit
.Ljs_control:
    leaq st_j_escape(%rip), %rdi
    call st_text
    movl %r12d, %eax
    shrl $4, %eax
    leaq st_hex(%rip), %rdx
    movzbl (%rdx,%rax), %edi
    call st_char
    andl $15, %r12d
    leaq st_hex(%rip), %rdx
    movzbl (%rdx,%r12), %r12d
.Ljs_emit:
    movq %r12, %rdi
    call st_char
    incq %rbx
    jmp .Ljs_loop
.Ljs_end:
    movq $'"', %rdi
    call st_char
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret
st_json_finish:
    movq st_err(%rip), %rax
    testq %rax, %rax
    js .Ljf_done
    movq st_len(%rip), %rax
    cmpq st_cap(%rip), %rax
    jae .Ljf_done
    movq st_out(%rip), %rdx
    movb $0, (%rdx,%rax)
.Ljf_done:
    ret

st_emit_stats:
    pushq %rbx
    movq %rdi, %rbx
    leaq st_j_requests(%rip), %rdi
    call st_text
    movq K_REQUESTS(%rbx), %rdi
    call st_uint
    leaq st_j_charged(%rip), %rdi
    call st_text
    movq K_CHARGED(%rbx), %rdi
    call st_uint
    leaq st_j_pending(%rip), %rdi
    call st_text
    movq K_PENDING(%rbx), %rdi
    call st_uint
    leaq st_j_input(%rip), %rdi
    call st_text
    movq K_INPUT(%rbx), %rdi
    call st_uint
    leaq st_j_output(%rip), %rdi
    call st_text
    movq K_OUTPUT(%rbx), %rdi
    call st_uint
    leaq st_j_read(%rip), %rdi
    call st_text
    movq K_READ(%rbx), %rdi
    call st_uint
    leaq st_j_write(%rip), %rdi
    call st_text
    movq K_WRITE(%rbx), %rdi
    call st_uint
    popq %rbx
    ret
st_emit_key:
    pushq %rbx
    movq %rdi, %rbx
    leaq st_j_id(%rip), %rdi
    call st_text
    movq K_ID(%rbx), %rdi
    call st_uint
    leaq st_j_name(%rip), %rdi
    call st_text
    leaq K_NAME(%rbx), %rdi
    call st_string
    leaq st_j_active(%rip), %rdi
    call st_text
    leaq st_j_false(%rip), %rdi
    cmpq $0, K_ACTIVE(%rbx)
    je .Ljk_active
    leaq st_j_true(%rip), %rdi
.Ljk_active:
    call st_text
    leaq st_j_passthrough(%rip), %rdi
    call st_text
    leaq st_j_false(%rip), %rdi
    testq $2, K_ACTIVE(%rbx)
    jz .Ljk_permissions
    leaq st_j_true(%rip), %rdi
.Ljk_permissions:
    call st_text
    leaq st_j_models(%rip), %rdi
    call st_text
    leaq K_MODELS(%rbx), %rdi
    call st_emit_models
    leaq st_j_balance(%rip), %rdi
    call st_text
    movq K_BAL(%rbx), %rdi
    call st_sint
    leaq st_j_rpm(%rip), %rdi
    call st_text
    movq K_RPM(%rbx), %rdi
    call st_uint
    leaq st_j_expiry(%rip), %rdi
    call st_text
    movq K_EXP(%rbx), %rdi
    call st_uint
    movq %rbx, %rdi
    call st_emit_stats
    movq $'}', %rdi
    call st_char
    popq %rbx
    ret

# Validated ASCII CSV to a JSON string array; quotes/backslashes remain escaped.
st_emit_models:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    movq %rdi, %rbx
    movl $'[', %edi
    call st_char
    cmpb $0, (%rbx)
    je .Lem_done
.Lem_string:
    movl $'"', %edi
    call st_char
.Lem_byte:
    movzbl (%rbx), %r12d
    testl %r12d, %r12d
    jz .Lem_close
    cmpl $',', %r12d
    je .Lem_close
    cmpl $'"', %r12d
    je .Lem_escape
    cmpl $'\\', %r12d
    jne .Lem_emit
.Lem_escape:
    movl $'\\', %edi
    call st_char
.Lem_emit:
    movl %r12d, %edi
    call st_char
    incq %rbx
    jmp .Lem_byte
.Lem_close:
    movl $'"', %edi
    call st_char
    cmpb $0, (%rbx)
    je .Lem_done
    movl $',', %edi
    call st_char
    incq %rbx
    jmp .Lem_string
.Lem_done:
    movl $']', %edi
    call st_char
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret

.globl store_list
store_list:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq %rdi, %r12
    movq %rsi, %r13
    xorq %rdi, %rdi
    call st_begin
    testq %rax, %rax
    js .Lls_done
    movq %r12, %rdi
    movq %r13, %rsi
    call st_json_begin
    movq $'[', %rdi
    call st_char
    leaq st_table(%rip), %r12
    movq st_count(%rip), %r13
    xorq %rbx, %rbx
.Lls_loop:
    cmpq %r13, %rbx
    jae .Lls_finish
    testq %rbx, %rbx
    jz .Lls_item
    movq $',', %rdi
    call st_char
.Lls_item:
    movq %r12, %rdi
    call st_emit_key
    addq $K_SIZE, %r12
    incq %rbx
    jmp .Lls_loop
.Lls_finish:
    movq $']', %rdi
    call st_char
    call st_json_finish
    call st_end
.Lls_done:
    popq %r13
    popq %r12
    popq %rbx
    ret

# rdi=key ID,rsi=out,rdx=capacity: only that key's identity and usage.
.globl store_usage_key
store_usage_key:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq %rdi, %rbx
    movq %rsi, %r12
    movq %rdx, %r13
    xorq %rdi, %rdi
    call st_begin
    testq %rax, %rax
    js .Luk_done
    movq %rbx, %rdi
    call st_slot
    testq %rax, %rax
    jz .Luk_missing
    movq %rax, %rbx
    movq %r12, %rdi
    movq %r13, %rsi
    call st_json_begin
    movq %rbx, %rdi
    call st_emit_key
    call st_json_finish
    jmp .Luk_end
.Luk_missing:
    movq $-2, %rax
.Luk_end:
    call st_end
.Luk_done:
    popq %r13
    popq %r12
    popq %rbx
    ret

.globl store_usage
store_usage:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq %rdi, %r12
    movq %rsi, %r13
    xorq %rdi, %rdi
    call st_begin
    testq %rax, %rax
    js .Lus_done
    leaq st_totals(%rip), %rdi
    xorq %rax, %rax
    movq $(K_SIZE/8), %rcx
    rep stosq
    leaq st_table(%rip), %r8
    leaq st_totals(%rip), %r9
    movq st_count(%rip), %rbx
.Lus_key:
    testq %rbx, %rbx
    jz .Lus_emit
    xorq %rcx, %rcx
.Lus_sum:
    movq K_REQUESTS(%r8,%rcx,8), %rax
    addq %rax, K_REQUESTS(%r9,%rcx,8)
    jc .Lus_overflow
    incq %rcx
    cmpq $7, %rcx
    jb .Lus_sum
    addq $K_SIZE, %r8
    decq %rbx
    jmp .Lus_key
.Lus_emit:
    movq %r12, %rdi
    movq %r13, %rsi
    call st_json_begin
    leaq st_j_keys(%rip), %rdi
    call st_text
    movq st_count(%rip), %rdi
    call st_uint
    leaq st_totals(%rip), %rdi
    call st_emit_stats
    movq $'}', %rdi
    call st_char
    call st_json_finish
    jmp .Lus_end
.Lus_overflow:
    movq $-75, %rax
.Lus_end:
    call st_end
.Lus_done:
    popq %r13
    popq %r12
    popq %rbx
    ret

# Last 64 billing events, oldest to newest. Intent->pending->settled transitions
# keep every event with the same request_id. Request IDs are unsigned strings
# to preserve all 64 random bits in JavaScript. Rates are micro-USD/1M tokens;
# pending cost is -1. Never emit the key digest, plaintext key, or key name.
.globl store_log
store_log:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    movq %rdi, %r12
    movq %rsi, %r13
    xorl %edi, %edi
    call st_begin
    testq %rax, %rax
    js .Llg_done
    movq %r12, %rdi
    movq %r13, %rsi
    call st_json_begin
    movl $'[', %edi
    call st_char
    movq st_log_count(%rip), %r14
    xorl %r15d, %r15d
    cmpq $64, %r14
    jb .Llg_start
    movq st_log_next(%rip), %r15
.Llg_start:
    xorl %ebx, %ebx
.Llg_loop:
    cmpq %r14, %rbx
    jae .Llg_finish
    testq %rbx, %rbx
    jz .Llg_item
    movl $',', %edi
    call st_char
.Llg_item:
    movq %r15, %rax
    shlq $8, %rax
    leaq st_log_records(%rip), %rdi
    addq %rax, %rdi
    call st_emit_log
    incq %r15
    andq $63, %r15
    incq %rbx
    jmp .Llg_loop
.Llg_finish:
    movl $']', %edi
    call st_char
    call st_json_finish
    call st_end
.Llg_done:
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    ret

st_emit_log:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq %rdi, %rbx
    leaq st_l_type(%rip), %rdi
    call st_text
    leaq st_l_pending(%rip), %rdi
    cmpq $R_PENDING, R_TYPE(%rbx)
    je .Lel_type
    leaq st_l_intent(%rip), %rdi
    cmpq $R_INTENT, R_TYPE(%rbx)
    je .Lel_type
    leaq st_l_settled(%rip), %rdi
.Lel_type:
    call st_text
    leaq st_l_request(%rip), %rdi
    call st_text
    movq R_REQ(%rbx), %rdi
    call st_uint
    movl $'"', %edi
    call st_char
    leaq st_l_known(%rip), %rdi
    call st_text
    leaq st_j_false(%rip), %rdi
    cmpq $0, R_DATA+AC_USAGE_KNOWN(%rbx)
    je .Lel_known
    leaq st_j_true(%rip), %rdi
.Lel_known:
    call st_text
    leaq st_l_fields(%rip), %r12
    movl $14, %r13d
.Lel_fields:
    movslq (%r12), %rdi
    leaq st_l_fields(%rip), %rax
    addq %rax, %rdi
    call st_text
    movl 4(%r12), %eax
    movq (%rbx,%rax), %rdi
    call st_uint
    addq $8, %r12
    decq %r13
    jnz .Lel_fields
    leaq st_l_cost(%rip), %rdi
    call st_text
    movq R_DATA+AC_COST(%rbx), %rdi
    call st_sint
    movl $'}', %edi
    call st_char
    popq %r13
    popq %r12
    popq %rbx
    ret

.section .rodata
st_j_escape: .asciz "\\u00"
st_j_id: .asciz "{\"id\":"
st_j_keys: .asciz "{\"keys\":"
st_j_name: .asciz ",\"name\":"
st_j_active: .asciz ",\"active\":"
st_j_passthrough: .asciz ",\"passthrough_access\":"
st_j_models: .asciz ",\"allowed_models\":"
st_j_balance: .asciz ",\"balance_micro_usd\":"
st_j_rpm: .asciz ",\"rpm_limit\":"
st_j_expiry: .asciz ",\"expires_at\":"
st_j_requests: .asciz ",\"requests\":"
st_j_charged: .asciz ",\"charged_micro_usd\":"
st_j_pending: .asciz ",\"pending\":"
st_j_input: .asciz ",\"input_tokens\":"
st_j_output: .asciz ",\"output_tokens\":"
st_j_read: .asciz ",\"cache_read_tokens\":"
st_j_write: .asciz ",\"cache_write_tokens\":"
st_j_true: .asciz "true"
st_j_false: .asciz "false"
st_l_type: .asciz "{\"type\":"
st_l_pending: .asciz "\"pending\""
st_l_intent: .asciz "\"intent\""
st_l_settled: .asciz "\"settled\""
st_l_request: .asciz ",\"request_id\":\""
st_l_known: .asciz ",\"usage_known\":"
st_l_key: .asciz ",\"key_id\":"
st_l_provider: .asciz ",\"provider\":"
st_l_status: .asciz ",\"status\":"
st_l_reasoning: .asciz ",\"reasoning_tokens\":"
st_l_in_rate: .asciz ",\"input_rate\":"
st_l_out_rate: .asciz ",\"output_rate\":"
st_l_read_rate: .asciz ",\"cache_read_rate\":"
st_l_write_rate: .asciz ",\"cache_write_rate\":"
st_l_flat: .asciz ",\"flat_cost_micro_usd\":"
st_l_time: .asciz ",\"timestamp\":"
st_l_cost: .asciz ",\"cost_micro_usd\":"
.align 4
st_l_fields:
    .long st_l_key-st_l_fields, R_KEY
    .long st_l_provider-st_l_fields, R_DATA+AC_PROVIDER
    .long st_l_status-st_l_fields, R_DATA+AC_STATUS
    .long st_j_input-st_l_fields, R_DATA+AC_INPUT
    .long st_j_output-st_l_fields, R_DATA+AC_OUTPUT
    .long st_j_read-st_l_fields, R_DATA+AC_CACHE_READ
    .long st_j_write-st_l_fields, R_DATA+AC_CACHE_WRITE
    .long st_l_reasoning-st_l_fields, R_DATA+AC_REASONING
    .long st_l_in_rate-st_l_fields, R_DATA+AC_INPUT_RATE
    .long st_l_out_rate-st_l_fields, R_DATA+AC_OUTPUT_RATE
    .long st_l_read_rate-st_l_fields, R_DATA+AC_CACHE_READ_RATE
    .long st_l_write_rate-st_l_fields, R_DATA+AC_CACHE_WRITE_RATE
    .long st_l_flat-st_l_fields, R_DATA+AC_FLAT_COST
    .long st_l_time-st_l_fields, R_TIME
.section .note.GNU-stack,"",@progbits
