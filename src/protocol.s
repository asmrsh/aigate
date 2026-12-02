.include "include/aigate.inc"

# The dispatcher serializes calls within a process. Buffers belong to that
# process; forked connection handlers have independent copies.
.section .bss
.balign 16
p_tokens: .skip 1048576
p_body: .quad 0
p_length: .quad 0
p_out: .quad 0
p_capacity: .quad 0
p_written: .quad 0
p_error: .quad 0
p_source: .quad 0
p_target: .quad 0
p_string_buf: .skip 1048576
p_nested_tokens: .skip 1048576
p_bridge: .skip 1048576
p_enum: .skip 256
p_mode: .quad 0
p_model: .quad 0
p_messages: .quad 0
p_system: .quad 0
p_tools: .quad 0
p_first: .quad 0
p_usage_account: .skip AC_SIZE
p_join: .skip 1048576
p_g_map: .skip 4096
p_g_count: .quad 0
p_g_has_signature: .quad 0
p_g_usage_slots: .skip 1024
p_g_usage_slot: .quad 0

.include "include/protocol_data.inc"

.section .text
# Parse an object into process-local tokens. rdi=bytes, rsi=length.
.type p_parse,@function
p_parse:
    cmpq $1048576, %rsi
    ja .Lparse_invalid
    movq %rdi, p_body(%rip)
    movq %rsi, p_length(%rip)
    leaq p_tokens(%rip), %rdx
    movq $32768, %rcx
    subq $8, %rsp
    call json_parse
    addq $8, %rsp
    testq %rax, %rax
    js .Lparse_invalid
    cmpq $J_OBJECT, p_tokens+JT_KIND(%rip)
    jne .Lparse_invalid
    ret
.Lparse_invalid:
    movq $-22, %rax
    ret
.size p_parse,.-p_parse

# rdi=object index, rsi=key bytes, rdx=key length -> value index/-1.
.type p_find,@function
p_find:
    movq %rdx, %r8
    movq %rsi, %rcx
    movq %rdi, %rdx
    movq p_body(%rip), %rdi
    leaq p_tokens(%rip), %rsi
    jmp json_find
.size p_find,.-p_find

# rdi=object index, rsi=key, rdx=key length -> rax=u64,
# rdx=1 present, 0 absent, -1 invalid. Null is absent.
.type p_number,@function
p_number:
    subq $8, %rsp
    call p_find
    testq %rax, %rax
    js .Lnumber_absent
    shlq $5, %rax
    leaq p_tokens(%rip), %rsi
    addq %rax, %rsi
    cmpq $J_NULL, JT_KIND(%rsi)
    je .Lnumber_absent
    movq p_body(%rip), %rdi
    call json_u64
    testq %rdx, %rdx
    js .Lnumber_done
    movq $1, %rdx
    jmp .Lnumber_done
.Lnumber_absent:
    xorq %rax, %rax
    xorq %rdx, %rdx
.Lnumber_done:
    addq $8, %rsp
    ret
.size p_number,.-p_number

# rdi=JSON bytes, rsi=length, rdx=PROTO_*, rcx=AC_*.
# Returns 1 when counters were found, 0 when absent, -22 for malformed data.
# Updates are transactional. Missing incremental fields keep previous values.
.globl usage_extract
.type usage_extract,@function
usage_extract:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $72, %rsp
    movq %rdx, %rbp
    movq %rcx, %r14
    movq AC_INPUT(%r14), %rax
    movq %rax, 0(%rsp)
    movq AC_OUTPUT(%r14), %rax
    movq %rax, 8(%rsp)
    movq AC_CACHE_READ(%r14), %rax
    movq %rax, 16(%rsp)
    movq AC_CACHE_WRITE(%r14), %rax
    movq %rax, 24(%rsp)
    movq AC_REASONING(%r14), %rax
    movq %rax, 32(%rsp)
    movq $0, 40(%rsp)
    movq $0, 48(%rsp)
    movq $0, 56(%rsp)
    movq $0, 64(%rsp)
    movq $0, p_g_usage_slot(%rip)
    cmpq $PROTO_GEMINI, %rbp
    jne .Lusage_parse
    leaq p_g_usage_slots(%rip), %r8
    movq $64, %r9
    xorq %r10, %r10
.Lusage_slot_loop:
    cmpq %r14, 0(%r8)
    je .Lusage_slot_found
    cmpq $0, 0(%r8)
    jne .Lusage_slot_next
    movq %r8, %r10
.Lusage_slot_next:
    addq $16, %r8
    decq %r9
    jnz .Lusage_slot_loop
    testq %r10, %r10
    jz .Lusage_invalid
    movq %r10, %r8
.Lusage_slot_found:
    movq %r8, p_g_usage_slot(%rip)
    cmpq $0, AC_USAGE_KNOWN(%r14)
    je .Lusage_parse
    cmpq %r14, 0(%r8)
    jne .Lusage_invalid
    movq 8(%r8), %rax
    movq %rax, 64(%rsp)
.Lusage_parse:
    call p_parse
    testq %rax, %rax
    js .Lusage_invalid
    xorq %rdi, %rdi
    cmpq $PROTO_GEMINI, %rbp
    je .Lusage_g_find
    leaq .Lk_usage(%rip), %rsi
    movq $5, %rdx
    call p_find
    testq %rax, %rax
    jns .Lusage_object
    xorq %rdi, %rdi
    leaq .Lk_response(%rip), %rsi
    movq $8, %rdx
    cmpq $PROTO_ANTHROPIC, %rbp
    jne .Lusage_wrapper
    leaq .Lk_message(%rip), %rsi
    movq $7, %rdx
.Lusage_wrapper:
    call p_find
    testq %rax, %rax
    js .Lusage_none
    movq %rax, %rdi
    leaq .Lk_usage(%rip), %rsi
    movq $5, %rdx
    call p_find
    jmp .Lusage_object
.Lusage_g_find:
    leaq .Lk_metadata(%rip), %rsi
    movq $13, %rdx
    call p_find
.Lusage_object:
    testq %rax, %rax
    js .Lusage_none
    movq %rax, %r15
    shlq $5, %rax
    leaq p_tokens(%rip), %rbx
    movq JT_KIND(%rbx,%rax), %rax
    cmpq $J_NULL, %rax
    je .Lusage_none
    cmpq $J_OBJECT, %rax
    jne .Lusage_invalid
    cmpq $PROTO_GEMINI, %rbp
    je .Lusage_gemini
    cmpq $PROTO_ANTHROPIC, %rbp
    je .Lusage_anthropic
    cmpq $PROTO_RESPONSES, %rbp
    je .Lusage_responses
    movq %r15, %rdi
    leaq .Lk_prompt(%rip), %rsi
    movq $13, %rdx
    call p_number
    testq %rdx, %rdx
    js .Lusage_invalid
    jz .Lusage_chat_output
    movq %rax, 0(%rsp)
    orq $1, 40(%rsp)
    movq $1, 48(%rsp)
.Lusage_chat_output:
    movq %r15, %rdi
    leaq .Lk_completion(%rip), %rsi
    movq $17, %rdx
    call p_number
    testq %rdx, %rdx
    js .Lusage_invalid
    jz .Lusage_chat_details
    movq %rax, 8(%rsp)
    orq $2, 40(%rsp)
.Lusage_chat_details:
    movq %r15, %rdi
    leaq .Lk_prompt_details(%rip), %rsi
    movq $21, %rdx
    call p_find
    movq %rax, %r12
    movq %r15, %rdi
    leaq .Lk_completion_details(%rip), %rsi
    movq $25, %rdx
    call p_find
    movq %rax, %r13
    jmp .Lusage_details
.Lusage_responses:
    movq %r15, %rdi
    leaq .Lk_input(%rip), %rsi
    movq $12, %rdx
    call p_number
    testq %rdx, %rdx
    js .Lusage_invalid
    jz .Lusage_res_output
    movq %rax, 0(%rsp)
    orq $1, 40(%rsp)
    movq $1, 48(%rsp)
.Lusage_res_output:
    movq %r15, %rdi
    leaq .Lk_output(%rip), %rsi
    movq $13, %rdx
    call p_number
    testq %rdx, %rdx
    js .Lusage_invalid
    jz .Lusage_res_details
    movq %rax, 8(%rsp)
    orq $2, 40(%rsp)
.Lusage_res_details:
    movq %r15, %rdi
    leaq .Lk_input_details(%rip), %rsi
    movq $20, %rdx
    call p_find
    movq %rax, %r12
    movq %r15, %rdi
    leaq .Lk_output_details(%rip), %rsi
    movq $21, %rdx
    call p_find
    movq %rax, %r13
.Lusage_details:
    testq %r12, %r12
    js .Lusage_reasoning_details
    movq %r12, %rdi
    call p_kind
    cmpq $J_NULL, %rax
    je .Lusage_reasoning_details
    cmpq $J_OBJECT, %rax
    jne .Lusage_invalid
    movq %r12, %rdi
    leaq .Lk_cached(%rip), %rsi
    movq $13, %rdx
    call p_number
    testq %rdx, %rdx
    js .Lusage_invalid
    jz .Lusage_reasoning_details
    movq %rax, 16(%rsp)
    orq $4, 40(%rsp)
.Lusage_reasoning_details:
    testq %r13, %r13
    js .Lusage_commit
    movq %r13, %rdi
    call p_kind
    cmpq $J_NULL, %rax
    je .Lusage_commit
    cmpq $J_OBJECT, %rax
    jne .Lusage_invalid
    movq %r13, %rdi
    leaq .Lk_reasoning(%rip), %rsi
    movq $16, %rdx
    call p_number
    testq %rdx, %rdx
    js .Lusage_invalid
    jz .Lusage_commit
    movq %rax, 32(%rsp)
    orq $16, 40(%rsp)
    jmp .Lusage_commit
.Lusage_anthropic:
    movq %r15, %rdi
    leaq .Lk_input(%rip), %rsi
    movq $12, %rdx
    call p_number
    testq %rdx, %rdx
    js .Lusage_invalid
    jz .Lusage_ant_output
    movq %rax, 0(%rsp)
    orq $1, 40(%rsp)
.Lusage_ant_output:
    movq %r15, %rdi
    leaq .Lk_output(%rip), %rsi
    movq $13, %rdx
    call p_number
    testq %rdx, %rdx
    js .Lusage_invalid
    jz .Lusage_ant_read
    movq %rax, 8(%rsp)
    orq $2, 40(%rsp)
.Lusage_ant_read:
    movq %r15, %rdi
    leaq .Lk_cache_read(%rip), %rsi
    movq $23, %rdx
    call p_number
    testq %rdx, %rdx
    js .Lusage_invalid
    jz .Lusage_ant_write
    movq %rax, 16(%rsp)
    orq $4, 40(%rsp)
.Lusage_ant_write:
    movq %r15, %rdi
    leaq .Lk_cache_write(%rip), %rsi
    movq $27, %rdx
    call p_number
    testq %rdx, %rdx
    js .Lusage_invalid
    jz .Lusage_commit
    movq %rax, 24(%rsp)
    orq $8, 40(%rsp)
    jmp .Lusage_commit
.Lusage_gemini:
    movq %r15, %rdi
    leaq .Lk_g_prompt(%rip), %rsi
    movq $16, %rdx
    call p_number
    testq %rdx, %rdx
    js .Lusage_invalid
    jz .Lusage_g_output
    movq %rax, 0(%rsp)
    orq $1, 40(%rsp)
    movq $1, 48(%rsp)
.Lusage_g_output:
    movq %r15, %rdi
    leaq .Lk_g_output(%rip), %rsi
    movq $20, %rdx
    call p_number
    testq %rdx, %rdx
    js .Lusage_invalid
    jz .Lusage_g_cache
    movq %rax, 8(%rsp)
    orq $2, 40(%rsp)
    movq $1, 56(%rsp)
.Lusage_g_cache:
    movq %r15, %rdi
    leaq .Lk_g_cache(%rip), %rsi
    movq $23, %rdx
    call p_number
    testq %rdx, %rdx
    js .Lusage_invalid
    jz .Lusage_g_thoughts
    movq %rax, 16(%rsp)
    orq $4, 40(%rsp)
.Lusage_g_thoughts:
    movq %r15, %rdi
    leaq .Lk_g_thoughts(%rip), %rsi
    movq $18, %rdx
    call p_number
    testq %rdx, %rdx
    js .Lusage_invalid
    jz .Lusage_g_tool
    movq %rax, 32(%rsp)
    orq $16, 40(%rsp)
.Lusage_g_tool:
    movq %r15, %rdi
    leaq .Lk_g_tool_tokens(%rip), %rsi
    movq $23, %rdx
    call p_number
    testq %rdx, %rdx
    js .Lusage_invalid
    jz .Lusage_g_merge
    movq %rax, 64(%rsp)
    orq $32, 40(%rsp)
.Lusage_g_merge:
    cmpq $0, 56(%rsp)
    jne .Lusage_g_add_reasoning
    testq $16, 40(%rsp)
    jz .Lusage_commit
    movq AC_REASONING(%r14), %rax
    subq %rax, 8(%rsp)
    jc .Lusage_invalid
.Lusage_g_add_reasoning:
    movq 32(%rsp), %rax
    addq %rax, 8(%rsp)
    jc .Lusage_invalid
.Lusage_commit:
    cmpq $0, 40(%rsp)
    je .Lusage_none
    cmpq $0, 48(%rsp)
    jne .Lusage_subtract_cache
    cmpq $PROTO_ANTHROPIC, %rbp
    je .Lusage_tool_merge
    testq $4, 40(%rsp)
    jz .Lusage_tool_merge
    cmpq $0, AC_USAGE_KNOWN(%r14)
    je .Lusage_tool_merge
    movq AC_CACHE_READ(%r14), %rax
    addq %rax, 0(%rsp)
    jc .Lusage_invalid
.Lusage_subtract_cache:
    movq 16(%rsp), %rax
    subq %rax, 0(%rsp)
    jc .Lusage_invalid
.Lusage_tool_merge:
    cmpq $PROTO_GEMINI, %rbp
    jne .Lusage_store
    cmpq $0, 48(%rsp)
    jne .Lusage_tool_add
    testq $32, 40(%rsp)
    jz .Lusage_store
    cmpq $0, AC_USAGE_KNOWN(%r14)
    je .Lusage_tool_add
    movq p_g_usage_slot(%rip), %rax
    movq 8(%rax), %rax
    subq %rax, 0(%rsp)
    jc .Lusage_invalid
.Lusage_tool_add:
    movq 64(%rsp), %rax
    addq %rax, 0(%rsp)
    jc .Lusage_invalid
.Lusage_store:
    cmpq $PROTO_GEMINI, %rbp
    jne .Lusage_store_account
    movq p_g_usage_slot(%rip), %rdx
    movq %r14, 0(%rdx)
    movq 64(%rsp), %rax
    movq %rax, 8(%rdx)
.Lusage_store_account:
    movq 0(%rsp), %rax
    movq %rax, AC_INPUT(%r14)
    movq 8(%rsp), %rax
    movq %rax, AC_OUTPUT(%r14)
    movq 16(%rsp), %rax
    movq %rax, AC_CACHE_READ(%r14)
    movq 24(%rsp), %rax
    movq %rax, AC_CACHE_WRITE(%r14)
    movq 32(%rsp), %rax
    movq %rax, AC_REASONING(%r14)
    movq $1, AC_USAGE_KNOWN(%r14)
    movq $1, %rax
    jmp .Lusage_done
.Lusage_none:
    xorq %rax, %rax
    jmp .Lusage_done
.Lusage_invalid:
    movq $-22, %rax
.Lusage_done:
    addq $72, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size usage_extract,.-usage_extract

.macro OUT text
    .pushsection .rodata
.Lliteral\@:
    .ascii "\text"
.Lliteral_end\@:
    .popsection
    leaq .Lliteral\@(%rip), %rdi
    movq $(.Lliteral_end\@-.Lliteral\@), %rsi
    call p_emit
.endm

.macro GET object,key,length
    movq \object, %rdi
    leaq \key(%rip), %rsi
    movq $\length, %rdx
    call p_find
.endm

.macro EQ index,text,length
    movq \index, %rdi
    leaq \text(%rip), %rsi
    movq $\length, %rdx
    call p_equals
.endm

.macro CHECK object,keys,failure
    movq \object, %rdi
    leaq \keys(%rip), %rsi
    call p_check_keys
    testq %rax, %rax
    js \failure
.endm

# Append bytes, respecting capacity even after an earlier error.
.type p_emit,@function
p_emit:
    cmpq $0, p_error(%rip)
    jne .Lemit_error
    movq p_written(%rip), %rax
    movq p_capacity(%rip), %rdx
    subq %rax, %rdx
    jc .Lemit_full
    cmpq %rdx, %rsi
    ja .Lemit_full
    movq %rsi, %rcx
    movq %rdi, %rsi
    movq p_out(%rip), %rdi
    addq %rax, %rdi
    addq %rcx, %rax
    movq %rax, p_written(%rip)
    rep movsb
    xorq %rax, %rax
    ret
.Lemit_full:
    movq $-28, p_error(%rip)
.Lemit_error:
    movq p_error(%rip), %rax
    ret
.size p_emit,.-p_emit

.type p_raw,@function
p_raw:
    testq %rdi, %rdi
    js .Lraw_bad
    shlq $5, %rdi
    leaq p_tokens(%rip), %rax
    addq %rdi, %rax
    movq JT_END(%rax), %rsi
    movq JT_START(%rax), %rdi
    subq %rdi, %rsi
    addq p_body(%rip), %rdi
    jmp p_emit
.Lraw_bad:
    movq $-22, p_error(%rip)
    movq $-22, %rax
    ret
.size p_raw,.-p_raw

# Compare decoded string token to bytes. Non-string and oversized strings differ.
.type p_equals,@function
p_equals:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    movq %rsi, %rbx
    movq %rdx, %r12
    testq %rdi, %rdi
    js .Lequals_no
    shlq $5, %rdi
    leaq p_tokens(%rip), %rsi
    addq %rdi, %rsi
    movq p_body(%rip), %rdi
    leaq p_enum(%rip), %rdx
    movq $256, %rcx
    call json_string
    cmpq %r12, %rax
    jne .Lequals_no
    leaq p_enum(%rip), %rdi
    movq %rbx, %rsi
    movq %r12, %rcx
    repe cmpsb
    jne .Lequals_no
    movq $1, %rax
    jmp .Lequals_done
.Lequals_no:
    xorq %rax, %rax
.Lequals_done:
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret
.size p_equals,.-p_equals

# Object's allowed key list is NUL-separated, terminated with another NUL.
.type p_check_keys,@function
p_check_keys:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    subq $8, %rsp
    movq %rdi, 0(%rsp)
    movq %rsi, %r13
    movq %rdi, %rbx
    testq %rdi, %rdi
    js .Lkeys_bad
    shlq $5, %rdi
    leaq p_tokens(%rip), %r12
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
    xorq %rdx, %rdx
.Lkeys_len:
    cmpb $0, (%rsi,%rdx)
    je .Lkeys_compare
    incq %rdx
    jmp .Lkeys_len
.Lkeys_compare:
    pushq %rsi
    pushq %rdx
    movq %rbx, %rdi
    call p_equals
    popq %rdx
    popq %rsi
    testq %rax, %rax
    jnz .Lkeys_match
    leaq 1(%rsi,%rdx), %rsi
    jmp .Lkeys_scan
.Lkeys_match:
    movq 0(%rsp), %rdi
    call p_find
    leaq 1(%rbx), %rdx
    cmpq %rdx, %rax
    jne .Lkeys_bad
    leaq 1(%rbx), %rax
    shlq $5, %rax
    movq JT_NEXT(%r12,%rax), %rbx
    jmp .Lkeys_next
.Lkeys_ok:
    xorq %rax, %rax
    jmp .Lkeys_done
.Lkeys_bad:
    movq $-95, %rax
.Lkeys_done:
    addq $8, %rsp
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    ret
.size p_check_keys,.-p_check_keys

# rdi=token -> token kind; -1 when absent.
.type p_kind,@function
p_kind:
    movq $-1, %rax
    testq %rdi, %rdi
    js .Lkind_done
    shlq $5, %rdi
    leaq p_tokens(%rip), %rax
    movq JT_KIND(%rax,%rdi), %rax
.Lkind_done:
    ret
.size p_kind,.-p_kind

# rdi=token -> next token index.
.type p_next,@function
p_next:
    shlq $5, %rdi
    leaq p_tokens(%rip), %rax
    movq JT_NEXT(%rax,%rdi), %rax
    ret
.size p_next,.-p_next

# Append a decoded string token as a JSON string, used for nested raw JSON.
.type p_quoted_raw,@function
p_quoted_raw:
    pushq %rbx
    shlq $5, %rdi
    leaq p_tokens(%rip), %rbx
    addq %rdi, %rbx
    movq JT_START(%rbx), %rdi
    movq JT_END(%rbx), %rsi
    subq %rdi, %rsi
    addq p_body(%rip), %rdi
    movq p_written(%rip), %rax
    movq p_out(%rip), %rdx
    addq %rax, %rdx
    movq p_capacity(%rip), %rcx
    subq %rax, %rcx
    call json_escape
    testq %rax, %rax
    js .Lquoted_error
    addq %rax, p_written(%rip)
    popq %rbx
    ret
.Lquoted_error:
    movq $-28, p_error(%rip)
    popq %rbx
    ret
.size p_quoted_raw,.-p_quoted_raw

# Decode a tool arguments string, require a JSON object, and append the object.
.type p_arguments,@function
p_arguments:
    pushq %rbx
    shlq $5, %rdi
    leaq p_tokens(%rip), %rsi
    addq %rdi, %rsi
    movq p_body(%rip), %rdi
    leaq p_string_buf(%rip), %rdx
    movq $1048576, %rcx
    call json_string
    testq %rax, %rax
    js .Larguments_bad
    movq %rax, %rbx
    leaq p_string_buf(%rip), %rdi
    movq %rax, %rsi
    leaq p_nested_tokens(%rip), %rdx
    movq $32768, %rcx
    call json_parse
    testq %rax, %rax
    js .Larguments_bad
    cmpq $J_OBJECT, p_nested_tokens(%rip)
    jne .Larguments_bad
    leaq p_string_buf(%rip), %rdi
    movq %rbx, %rsi
    call p_emit
    popq %rbx
    ret
.Larguments_bad:
    movq $-22, p_error(%rip)
    movq $-22, %rax
    popq %rbx
    ret
.size p_arguments,.-p_arguments

.globl proto_request
.type proto_request,@function
proto_request:
    xorq %r10, %r10
    jmp p_convert
.size proto_request,.-proto_request

.globl proto_response
.type proto_response,@function
proto_response:
    movq $1, %r10
    jmp p_convert
.size proto_response,.-proto_response

# rdi=bytes,rsi=len,rdx=source,rcx=target,r8=out,r9=capacity.
# Same dialect is byte-preserving. The Chat/Anthropic stream pair has a dedicated
# event adapter; other cross-dialect streams fail before contacting the upstream.
.type p_convert,@function
p_convert:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq %r10, p_mode(%rip)
    movq %r8, %r12
    movq %r9, %r13
    movq %rcx, %r14
    movq %rdx, %r15
    movq %rdx, p_source(%rip)
    movq %rcx, p_target(%rip)
    movq %r8, p_out(%rip)
    movq %r9, p_capacity(%rip)
    movq $0, p_written(%rip)
    movq $0, p_error(%rip)
    cmpq %rcx, %rdx
    je .Lconvert_copy
    cmpq $PROTO_PASSTHROUGH, %rdx
    je .Lconvert_copy
    cmpq $PROTO_PASSTHROUGH, %rcx
    je .Lconvert_copy
    cmpq $PROTO_RESPONSES, %rdx
    ja .Lconvert_unsupported
    cmpq $PROTO_RESPONSES, %rcx
    ja .Lconvert_unsupported
    call p_parse
    testq %rax, %rax
    js .Lconvert_invalid
    cmpq $0, p_mode(%rip)
    jne .Lconvert_dispatch
    GET $0,.Lk_stream,6
    testq %rax, %rax
    js .Lconvert_dispatch
    movq %rax, %rdi
    call p_kind
    cmpq $J_FALSE, %rax
    je .Lconvert_dispatch
    cmpq $J_TRUE, %rax
    jne .Lconvert_invalid
    cmpq $PROTO_OPENAI, %r15
    jne .Lconvert_ant_stream
    cmpq $PROTO_ANTHROPIC, %r14
    jne .Lconvert_unsupported
    jmp .Lconvert_dispatch
.Lconvert_ant_stream:
    cmpq $PROTO_ANTHROPIC, %r15
    jne .Lconvert_unsupported
    cmpq $PROTO_OPENAI, %r14
    jne .Lconvert_unsupported
.Lconvert_dispatch:
    cmpq $PROTO_OPENAI, %r15
    je .Lconvert_target
    cmpq $PROTO_OPENAI, %r14
    je .Lconvert_source
    leaq p_bridge(%rip), %rax
    movq %rax, p_out(%rip)
    movq $1048576, p_capacity(%rip)
    call p_from_source
    cmpq $0, p_error(%rip)
    jne .Lconvert_result
    leaq p_bridge(%rip), %rdi
    movq p_written(%rip), %rsi
    call p_parse
    testq %rax, %rax
    js .Lconvert_invalid
    movq %r12, p_out(%rip)
    movq %r13, p_capacity(%rip)
    movq $0, p_written(%rip)
    movq $PROTO_OPENAI, p_source(%rip)
.Lconvert_target:
    call p_to_target
    jmp .Lconvert_result
.Lconvert_source:
    call p_from_source
    jmp .Lconvert_result
.Lconvert_copy:
    call p_emit
    jmp .Lconvert_result
.Lconvert_invalid:
    movq $-22, p_error(%rip)
    jmp .Lconvert_result
.Lconvert_unsupported:
    movq $-95, p_error(%rip)
.Lconvert_result:
    movq p_error(%rip), %rax
    testq %rax, %rax
    jnz .Lconvert_done
    movq p_written(%rip), %rax
.Lconvert_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_convert,.-p_convert

.type p_from_source,@function
p_from_source:
    cmpq $0, p_mode(%rip)
    jne .Lfrom_response
    cmpq $PROTO_ANTHROPIC, p_source(%rip)
    je p_ant_request
    cmpq $PROTO_RESPONSES, p_source(%rip)
    je p_res_request
    cmpq $PROTO_GEMINI, p_source(%rip)
    je p_gem_request
    jmp p_unsupported
.Lfrom_response:
    cmpq $PROTO_ANTHROPIC, p_source(%rip)
    je p_ant_response
    cmpq $PROTO_RESPONSES, p_source(%rip)
    je p_res_response
    cmpq $PROTO_GEMINI, p_source(%rip)
    je p_gem_response
    jmp p_unsupported
.size p_from_source,.-p_from_source

.type p_to_target,@function
p_to_target:
    cmpq $0, p_mode(%rip)
    jne .Lto_response
    cmpq $PROTO_ANTHROPIC, p_target(%rip)
    je p_chat_ant_request
    cmpq $PROTO_RESPONSES, p_target(%rip)
    je p_chat_res_request
    cmpq $PROTO_GEMINI, p_target(%rip)
    je p_chat_gem_request
    jmp p_unsupported
.Lto_response:
    cmpq $PROTO_ANTHROPIC, p_target(%rip)
    je p_chat_ant_response
    cmpq $PROTO_RESPONSES, p_target(%rip)
    je p_chat_res_response
    cmpq $PROTO_GEMINI, p_target(%rip)
    je p_chat_gem_response
    jmp p_unsupported
.size p_to_target,.-p_to_target

.type p_unsupported,@function
p_unsupported:
    movq $-95, p_error(%rip)
    movq $-95, %rax
    ret
.size p_unsupported,.-p_unsupported

.type p_invalid,@function
p_invalid:
    movq $-22, p_error(%rip)
    movq $-22, %rax
    ret
.size p_invalid,.-p_invalid

# Begin a translated request and check the model selector.
.type p_open_model,@function
p_open_model:
    pushq %rbx
    GET $0,.Lk_model,5
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lmodel_invalid
    OUT "{\"model\":"
    movq %rbx, %rdi
    call p_raw
    xorq %rax, %rax
    popq %rbx
    ret
.Lmodel_invalid:
    call p_invalid
    popq %rbx
    ret
.size p_open_model,.-p_open_model

# Emit only the elements of a content array. rdi=content token, rsi=target.
# Supported semantic blocks are checked before remapping; unknown blocks fail.
.type p_content_inner,@function
p_content_inner:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    cmpq $PROTO_GEMINI, %rsi
    jne .Lcontent_regular
    call p_chat_gem_inner
    movq %rax, %r14
    jmp .Lcontent_done
.Lcontent_regular:
    movq %rdx, 0(%rsp)
    movq %rdi, %r12
    movq %rsi, %rbp
    xorq %r14, %r14
    call p_kind
    cmpq $J_NULL, %rax
    je .Lcontent_done
    cmpq $-1, %rax
    je .Lcontent_done
    cmpq $J_STRING, %rax
    je .Lcontent_string
    cmpq $J_ARRAY, %rax
    jne .Lcontent_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
.Lcontent_loop:
    cmpq %r13, %r12
    jae .Lcontent_done
    GET %r12,.Lk_type,4
    movq %rax, %r15
    EQ %r15,.Lstr_text,4
    testq %rax, %rax
    jnz .Lcontent_text
    EQ %r15,.Lstr_input_text,10
    testq %rax, %rax
    jnz .Lcontent_text
    EQ %r15,.Lstr_output_text,11
    testq %rax, %rax
    jnz .Lcontent_text
    EQ %r15,.Lstr_image_url,9
    testq %rax, %rax
    jnz .Lcontent_image
    EQ %r15,.Lstr_input_image,11
    testq %rax, %rax
    jnz .Lcontent_image
    EQ %r15,.Lstr_image,5
    testq %rax, %rax
    jnz .Lcontent_image
    cmpq $0, 0(%rsp)
    je .Lcontent_unsupported
    EQ %r15,.Lstr_tool_use,8
    testq %rax, %rax
    jnz .Lcontent_skip
    jmp .Lcontent_unsupported
.Lcontent_image:
    testq %r14, %r14
    jz .Lcontent_image_emit
    OUT ","
.Lcontent_image_emit:
    movq %r12, %rdi
    movq %rbp, %rsi
    call p_image_block
    incq %r14
    jmp .Lcontent_skip
.Lcontent_text:
    CHECK %r12,.Ltext_keys,.Lcontent_unsupported
    GET %r12,.Lk_annotations,11
    testq %rax, %rax
    js .Lcontent_logprobs
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lcontent_unsupported
    movq %rbx, %rdi
    call p_next
    incq %rbx
    cmpq %rbx, %rax
    jne .Lcontent_unsupported
.Lcontent_logprobs:
    GET %r12,.Lk_logprobs,8
    testq %rax, %rax
    js .Lcontent_text_value
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lcontent_unsupported
    movq %rbx, %rdi
    call p_next
    incq %rbx
    cmpq %rbx, %rax
    jne .Lcontent_unsupported
.Lcontent_text_value:
    GET %r12,.Lk_text,4
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lcontent_invalid
    testq %r14, %r14
    jz .Lcontent_text_emit
    OUT ","
.Lcontent_text_emit:
    call p_text_prefix
    movq %rbx, %rdi
    call p_raw
    OUT "}"
    incq %r14
.Lcontent_skip:
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lcontent_loop
.Lcontent_string:
    call p_text_prefix
    movq %r12, %rdi
    call p_raw
    OUT "}"
    movq $1, %r14
    jmp .Lcontent_done
.Lcontent_invalid:
    call p_invalid
    jmp .Lcontent_done
.Lcontent_unsupported:
    call p_unsupported
.Lcontent_done:
    movq %r14, %rax
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_content_inner,.-p_content_inner

# rbp is p_content_inner's target; response input supports output_text too,
# but input_text is valid for ordinary user/system messages.
.type p_text_prefix,@function
p_text_prefix:
    subq $8, %rsp
    cmpq $PROTO_RESPONSES, %rbp
    je .Lprefix_res
    cmpq $PROTO_GEMINI, %rbp
    je .Lprefix_gem
    OUT "{\"type\":\"text\",\"text\":"
    jmp .Lprefix_done
.Lprefix_res:
    OUT "{\"type\":\"input_text\",\"text\":"
    jmp .Lprefix_done
.Lprefix_gem:
    OUT "{\"text\":"
.Lprefix_done:
    addq $8, %rsp
    ret
.size p_text_prefix,.-p_text_prefix

.type p_content_array,@function
p_content_array:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq %rdi, %rbx
    movq %rsi, %r12
    movq %rdx, %r13
    OUT "["
    movq %rbx, %rdi
    movq %r12, %rsi
    movq %r13, %rdx
    call p_content_inner
    OUT "]"
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_content_array,.-p_content_array

.type p_escape_bytes,@function
p_escape_bytes:
    cmpq $0, p_error(%rip)
    jne .Lesc_existing
    movq p_written(%rip), %rax
    movq p_out(%rip), %rdx
    addq %rax, %rdx
    movq p_capacity(%rip), %rcx
    subq %rax, %rcx
    subq $8, %rsp
    call json_escape
    addq $8, %rsp
    testq %rax, %rax
    js .Lesc_full
    addq %rax, p_written(%rip)
    ret
.Lesc_full:
    movq $-28, p_error(%rip)
.Lesc_existing:
    movq p_error(%rip), %rax
    ret
.size p_escape_bytes,.-p_escape_bytes

.type p_decode,@function
p_decode:
    testq %rdi, %rdi
    js .Ldecode_invalid
    movq %rdx, %rcx
    movq %rsi, %rdx
    shlq $5, %rdi
    leaq p_tokens(%rip), %rsi
    addq %rdi, %rsi
    movq p_body(%rip), %rdi
    jmp json_string
.Ldecode_invalid:
    movq $-22, %rax
    ret
.size p_decode,.-p_decode

# Map URL/base64 images without truncating the payload or dropping fidelity
# controls. OpenAI detail and Anthropic cache-control need dedicated adapters.
.type p_image_block,@function
p_image_block:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq %rdi, %r12
    movq %rsi, %rbp
    cmpq $PROTO_RESPONSES, %rbp
    je .Limage_to_res
    cmpq $PROTO_ANTHROPIC, %rbp
    jne .Limage_to_chat
    CHECK %r12,.Limage_keys,.Limage_unsupported
    GET %r12,.Lk_image_url,9
    movq %rax, %r13
    CHECK %r13,.Limageurl_keys,.Limage_unsupported
    GET %r13,.Lk_detail,6
    testq %rax, %rax
    jns .Limage_unsupported
    GET %r13,.Lk_url,3
    movq %rax, %r14
    movq %rax, %rdi
    leaq p_string_buf(%rip), %rsi
    movq $1048576, %rdx
    call p_decode
    testq %rax, %rax
    js .Limage_invalid
    movq %rax, %r15
    leaq p_string_buf(%rip), %rbx
    cmpq $5, %r15
    jb .Limage_url
    cmpl $0x61746164, (%rbx)
    jne .Limage_url
    cmpb $58, 4(%rbx)
    jne .Limage_url
    movq $5, %r13
.Limage_separator:
    leaq 8(%r13), %rax
    cmpq %r15, %rax
    ja .Limage_unsupported
    cmpb $59, (%rbx,%r13)
    je .Limage_check_base64
    incq %r13
    jmp .Limage_separator
.Limage_check_base64:
    movabsq $0x2c3436657361623b, %rax
    cmpq %rax, (%rbx,%r13)
    jne .Limage_unsupported
    cmpq $5, %r13
    je .Limage_invalid
    OUT "{\"type\":\"image\",\"source\":{\"type\":\"base64\",\"media_type\":"
    leaq 5(%rbx), %rdi
    leaq -5(%r13), %rsi
    call p_escape_bytes
    OUT ",\"data\":"
    leaq 8(%rbx,%r13), %rdi
    movq %r15, %rsi
    subq %r13, %rsi
    subq $8, %rsi
    call p_escape_bytes
    OUT "}}"
    jmp .Limage_done
.Limage_url:
    OUT "{\"type\":\"image\",\"source\":{\"type\":\"url\",\"url\":"
    movq %r14, %rdi
    call p_raw
    OUT "}}"
    jmp .Limage_done
.Limage_to_chat:
    cmpq $PROTO_OPENAI, %rbp
    jne .Limage_unsupported
    cmpq $PROTO_RESPONSES, p_source(%rip)
    je .Limage_res_to_chat
    CHECK %r12,.Lant_image_keys,.Limage_unsupported
    GET %r12,.Lk_source,6
    movq %rax, %r13
    CHECK %r13,.Lant_source_keys,.Limage_unsupported
    GET %r13,.Lk_type,4
    movq %rax, %r14
    EQ %r14,.Lstr_url,3
    testq %rax, %rax
    jnz .Limage_chat_url
    EQ %r14,.Lstr_base64,6
    testq %rax, %rax
    jz .Limage_unsupported
    leaq p_join(%rip), %rbx
    movl $0x61746164, (%rbx)
    movb $58, 4(%rbx)
    GET %r13,.Lk_media_type,10
    movq %rax, %rdi
    leaq 5(%rbx), %rsi
    movq $1048563, %rdx
    call p_decode
    testq %rax, %rax
    jle .Limage_invalid
    leaq 5(%rax), %r14
    movabsq $0x2c3436657361623b, %rax
    movq %rax, (%rbx,%r14)
    addq $8, %r14
    GET %r13,.Lk_data,4
    movq %rax, %rdi
    leaq (%rbx,%r14), %rsi
    movq $1048576, %rdx
    subq %r14, %rdx
    call p_decode
    testq %rax, %rax
    js .Limage_invalid
    addq %rax, %r14
    OUT "{\"type\":\"image_url\",\"image_url\":{\"url\":"
    movq %rbx, %rdi
    movq %r14, %rsi
    call p_escape_bytes
    OUT "}}"
    jmp .Limage_done
.Limage_chat_url:
    OUT "{\"type\":\"image_url\",\"image_url\":{\"url\":"
    GET %r13,.Lk_url,3
    movq %rax, %r14
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Limage_invalid
    movq %r14, %rdi
    call p_raw
    OUT "}}"
    jmp .Limage_done
.Limage_to_res:
    CHECK %r12,.Limage_keys,.Limage_unsupported
    GET %r12,.Lk_image_url,9
    movq %rax, %r13
    CHECK %r13,.Limageurl_keys,.Limage_unsupported
    GET %r13,.Lk_url,3
    movq %rax, %r14
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Limage_invalid
    OUT "{\"type\":\"input_image\",\"image_url\":"
    movq %r14, %rdi
    call p_raw
    GET %r13,.Lk_detail,6
    movq %rax, %r14
    testq %rax, %rax
    js .Limage_res_end
    OUT ",\"detail\":"
    movq %r14, %rdi
    call p_raw
.Limage_res_end:
    OUT "}"
    jmp .Limage_done
.Limage_res_to_chat:
    CHECK %r12,.Lres_image_keys,.Limage_unsupported
    GET %r12,.Lk_image_url,9
    movq %rax, %r14
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Limage_invalid
    OUT "{\"type\":\"image_url\",\"image_url\":{\"url\":"
    movq %r14, %rdi
    call p_raw
    GET %r12,.Lk_detail,6
    movq %rax, %r14
    testq %rax, %rax
    js .Limage_res_chat_end
    OUT ",\"detail\":"
    movq %r14, %rdi
    call p_raw
.Limage_res_chat_end:
    OUT "}}"
    jmp .Limage_done
.Limage_invalid:
    call p_invalid
    jmp .Limage_done
.Limage_unsupported:
    call p_unsupported
.Limage_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_image_block,.-p_image_block

# Translate the common sampling and output-limit controls. rdi=target dialect.
.type p_request_options,@function
p_request_options:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq %rdi, %rbp
    GET $0,.Lk_stream,6
    testq %rax, %rax
    js .Loptions_start
    movq %rax, %rdi
    call p_kind
    cmpq $J_TRUE, %rax
    jne .Loptions_start
    OUT ",\"stream\":true"
    cmpq $PROTO_OPENAI, %rbp
    jne .Loptions_start
    cmpq $PROTO_ANTHROPIC, p_source(%rip)
    jne .Loptions_start
    OUT ",\"stream_options\":{\"include_usage\":true}"
.Loptions_start:
    GET $0,.Lk_max,10
    movq %rax, %r12
    cmpq $PROTO_RESPONSES, p_source(%rip)
    jne .Loptions_chat_limit
    GET $0,.Lk_max_output,17
    movq %rax, %r12
.Loptions_chat_limit:
    cmpq $PROTO_OPENAI, p_source(%rip)
    jne .Loptions_limit
    GET $0,.Lk_max_completion,21
    testq %rax, %rax
    js .Loptions_limit
    testq %r12, %r12
    jns .Loptions_unsupported
    movq %rax, %r12
.Loptions_limit:
    testq %r12, %r12
    js .Loptions_missing_limit
    movq %r12, %rax
    shlq $5, %rax
    leaq p_tokens(%rip), %rsi
    addq %rax, %rsi
    movq p_body(%rip), %rdi
    call json_u64
    testq %rdx, %rdx
    js .Loptions_invalid
    testq %rax, %rax
    jz .Loptions_invalid
    cmpq $PROTO_RESPONSES, %rbp
    je .Loptions_res_limit
    OUT ",\"max_tokens\":"
    jmp .Loptions_limit_value
.Loptions_res_limit:
    OUT ",\"max_output_tokens\":"
.Loptions_limit_value:
    movq %r12, %rdi
    call p_raw
    jmp .Loptions_temperature
.Loptions_missing_limit:
    cmpq $PROTO_ANTHROPIC, %rbp
    je .Loptions_invalid
.Loptions_temperature:
    GET $0,.Lk_temperature,11
    movq %rax, %r12
    testq %rax, %rax
    js .Loptions_top
    movq %rax, %rdi
    call p_kind
    cmpq $J_NUMBER, %rax
    jne .Loptions_invalid
    OUT ",\"temperature\":"
    movq %r12, %rdi
    call p_raw
.Loptions_top:
    GET $0,.Lk_top_p,5
    movq %rax, %r12
    testq %rax, %rax
    js .Loptions_stop
    movq %rax, %rdi
    call p_kind
    cmpq $J_NUMBER, %rax
    jne .Loptions_invalid
    OUT ",\"top_p\":"
    movq %r12, %rdi
    call p_raw
.Loptions_stop:
    GET $0,.Lk_stop,4
    cmpq $PROTO_ANTHROPIC, p_source(%rip)
    jne .Loptions_stop_found
    GET $0,.Lk_stop_sequences,14
.Loptions_stop_found:
    movq %rax, %r12
    testq %rax, %rax
    js .Loptions_done
    cmpq $PROTO_RESPONSES, %rbp
    je .Loptions_unsupported
    cmpq $PROTO_ANTHROPIC, %rbp
    jne .Loptions_chat_stop
    OUT ",\"stop_sequences\":"
    movq %r12, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Loptions_stop_array
    OUT "["
    movq %r12, %rdi
    call p_raw
    OUT "]"
    jmp .Loptions_done
.Loptions_stop_array:
    cmpq $J_ARRAY, %rax
    jne .Loptions_invalid
    movq %r12, %rdi
    call p_raw
    jmp .Loptions_done
.Loptions_chat_stop:
    OUT ",\"stop\":"
    movq %r12, %rdi
    call p_raw
    jmp .Loptions_done
.Loptions_invalid:
    call p_invalid
    jmp .Loptions_done
.Loptions_unsupported:
    call p_unsupported
.Loptions_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_request_options,.-p_request_options

# Tool declaration schemas are opaque JSON objects. Their surrounding envelopes
# have a deliberately narrow, checked contract.
.type p_tool_definitions,@function
p_tool_definitions:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq %rdi, %rbp
    GET $0,.Lk_tools,5
    movq %rax, %r12
    testq %rax, %rax
    js .Ldefs_choice
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Ldefs_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    xorq %r14, %r14
    OUT ",\"tools\":["
.Ldefs_loop:
    cmpq %r13, %r12
    jae .Ldefs_end
    testq %r14, %r14
    jz .Ldefs_item
    OUT ","
.Ldefs_item:
    movq %r12, %r15
    cmpq $PROTO_ANTHROPIC, p_source(%rip)
    je .Ldefs_from_ant
    cmpq $PROTO_RESPONSES, p_source(%rip)
    je .Ldefs_from_res
    CHECK %r12,.Lchat_tool_keys,.Ldefs_unsupported
    GET %r12,.Lk_type,4
    EQ %rax,.Lstr_function,8
    testq %rax, %rax
    jz .Ldefs_unsupported
    GET %r12,.Lk_function,8
    movq %rax, %r15
    CHECK %r15,.Lchat_toolfn_keys,.Ldefs_unsupported
    jmp .Ldefs_open
.Ldefs_from_res:
    CHECK %r15,.Lres_tool_keys,.Ldefs_unsupported
    GET %r15,.Lk_type,4
    EQ %rax,.Lstr_function,8
    testq %rax, %rax
    jz .Ldefs_unsupported
    jmp .Ldefs_open
.Ldefs_from_ant:
    CHECK %r15,.Lant_tool_keys,.Ldefs_unsupported
.Ldefs_open:
    cmpq $PROTO_RESPONSES, %rbp
    je .Ldefs_res_open
    cmpq $PROTO_OPENAI, %rbp
    jne .Ldefs_ant_open
    OUT "{\"type\":\"function\",\"function\":{\"name\":"
    jmp .Ldefs_name
.Ldefs_ant_open:
    OUT "{\"name\":"
    jmp .Ldefs_name
.Ldefs_res_open:
    OUT "{\"type\":\"function\",\"name\":"
.Ldefs_name:
    GET %r15,.Lk_name,4
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Ldefs_invalid
    movq %rbx, %rdi
    call p_raw
    GET %r15,.Lk_description,11
    testq %rax, %rax
    js .Ldefs_schema
    movq %rax, %rbx
    OUT ",\"description\":"
    movq %rbx, %rdi
    call p_raw
.Ldefs_schema:
    GET %r15,.Lk_parameters,10
    cmpq $PROTO_ANTHROPIC, p_source(%rip)
    jne .Ldefs_schema_found
    GET %r15,.Lk_schema,12
.Ldefs_schema_found:
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_OBJECT, %rax
    jne .Ldefs_invalid
    cmpq $PROTO_OPENAI, %rbp
    je .Ldefs_chat_schema
    cmpq $PROTO_RESPONSES, %rbp
    je .Ldefs_res_schema
    jmp .Ldefs_ant_schema
.Ldefs_chat_schema:
    OUT ",\"parameters\":"
    movq %rbx, %rdi
    call p_raw
    OUT "}}"
    jmp .Ldefs_next
.Ldefs_res_schema:
    OUT ",\"parameters\":"
    movq %rbx, %rdi
    call p_raw
    OUT "}"
    jmp .Ldefs_next
.Ldefs_ant_schema:
    OUT ",\"input_schema\":"
    movq %rbx, %rdi
    call p_raw
    OUT "}"
.Ldefs_next:
    incq %r14
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Ldefs_loop
.Ldefs_end:
    OUT "]"
.Ldefs_choice:
    GET $0,.Lk_tool_choice,11
    movq %rax, %r12
    testq %rax, %rax
    js .Ldefs_done
    cmpq $PROTO_ANTHROPIC, p_source(%rip)
    je .Ldefs_choice_source_ant
    cmpq $PROTO_ANTHROPIC, %rbp
    je .Ldefs_choice_source_ant
    EQ %r12,.Lstr_auto,4
    testq %rax, %rax
    jnz .Ldefs_choice_copy
    EQ %r12,.Lstr_none,4
    testq %rax, %rax
    jnz .Ldefs_choice_copy
    EQ %r12,.Lstr_required,8
    testq %rax, %rax
    jz .Ldefs_unsupported
.Ldefs_choice_copy:
    OUT ",\"tool_choice\":"
    movq %r12, %rdi
    call p_raw
    jmp .Ldefs_done
.Ldefs_choice_source_ant:
    cmpq $PROTO_OPENAI, %rbp
    je .Ldefs_choice_to_chat
    EQ %r12,.Lstr_auto,4
    testq %rax, %rax
    jnz .Ldefs_choice_ant_auto
    EQ %r12,.Lstr_none,4
    testq %rax, %rax
    jnz .Ldefs_choice_ant_none
    EQ %r12,.Lstr_required,8
    testq %rax, %rax
    jnz .Ldefs_choice_ant_any
    jmp .Ldefs_unsupported
.Ldefs_choice_ant_auto:
    OUT ",\"tool_choice\":{\"type\":\"auto\"}"
    jmp .Ldefs_done
.Ldefs_choice_ant_none:
    OUT ",\"tool_choice\":{\"type\":\"none\"}"
    jmp .Ldefs_done
.Ldefs_choice_ant_any:
    OUT ",\"tool_choice\":{\"type\":\"any\"}"
    jmp .Ldefs_done
.Ldefs_choice_to_chat:
    CHECK %r12,.Lchoice_type_keys,.Ldefs_unsupported
    GET %r12,.Lk_type,4
    movq %rax, %r15
    EQ %r15,.Lstr_auto,4
    testq %rax, %rax
    jnz .Ldefs_choice_chat_auto
    EQ %r15,.Lstr_none,4
    testq %rax, %rax
    jnz .Ldefs_choice_chat_none
    EQ %r15,.Lstr_any,3
    testq %rax, %rax
    jnz .Ldefs_choice_chat_any
    jmp .Ldefs_unsupported
.Ldefs_choice_chat_auto:
    OUT ",\"tool_choice\":\"auto\""
    jmp .Ldefs_done
.Ldefs_choice_chat_none:
    OUT ",\"tool_choice\":\"none\""
    jmp .Ldefs_done
.Ldefs_choice_chat_any:
    OUT ",\"tool_choice\":\"required\""
    jmp .Ldefs_done
.Ldefs_invalid:
    call p_invalid
    jmp .Ldefs_done
.Ldefs_unsupported:
    call p_unsupported
.Ldefs_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_tool_definitions,.-p_tool_definitions

# Append OpenAI function calls as Anthropic content blocks.
# rdi=tool_calls array, rsi=number of blocks already emitted.
.type p_chat_calls,@function
p_chat_calls:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq %rdi, %r12
    movq %rsi, %r14
    testq %rdi, %rdi
    js .Lcalls_done
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lcalls_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
.Lcalls_loop:
    cmpq %r13, %r12
    jae .Lcalls_done
    CHECK %r12,.Lchat_call_keys,.Lcalls_unsupported
    movq %r12, %rdi
    call p_g_allow_id_marker
    GET %r12,.Lk_type,4
    EQ %rax,.Lstr_function,8
    testq %rax, %rax
    jz .Lcalls_unsupported
    GET %r12,.Lk_function,8
    movq %rax, %r15
    CHECK %r15,.Lchat_fn_keys,.Lcalls_unsupported
    testq %r14, %r14
    jz .Lcalls_open
    OUT ","
.Lcalls_open:
    OUT "{\"type\":\"tool_use\",\"id\":"
    GET %r12,.Lk_id,2
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lcalls_invalid
    movq %rbx, %rdi
    call p_raw
    OUT ",\"name\":"
    GET %r15,.Lk_name,4
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lcalls_invalid
    movq %rbx, %rdi
    call p_raw
    OUT ",\"input\":"
    GET %r15,.Lk_arguments,9
    movq %rax, %rdi
    testq %rax, %rax
    js .Lcalls_invalid
    call p_arguments
    OUT "}"
    incq %r14
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lcalls_loop
.Lcalls_invalid:
    call p_invalid
    jmp .Lcalls_done
.Lcalls_unsupported:
    call p_unsupported
.Lcalls_done:
    movq %r14, %rax
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_chat_calls,.-p_chat_calls

# Append a tool_calls member for Anthropic tool_use blocks, if any.
.type p_ant_calls,@function
p_ant_calls:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq %rdi, %r12
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lacalls_done
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    xorq %r14, %r14
.Lacalls_loop:
    cmpq %r13, %r12
    jae .Lacalls_end
    GET %r12,.Lk_type,4
    EQ %rax,.Lstr_tool_use,8
    testq %rax, %rax
    jz .Lacalls_next
    CHECK %r12,.Ltooluse_keys,.Lacalls_unsupported
    testq %r14, %r14
    jnz .Lacalls_comma
    OUT ",\"tool_calls\":["
    jmp .Lacalls_open
.Lacalls_comma:
    OUT ","
.Lacalls_open:
    OUT "{\"type\":\"function\",\"id\":"
    GET %r12,.Lk_id,2
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lacalls_invalid
    movq %rbx, %rdi
    call p_raw
    OUT ",\"function\":{\"name\":"
    GET %r12,.Lk_name,4
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lacalls_invalid
    movq %rbx, %rdi
    call p_raw
    OUT ",\"arguments\":"
    GET %r12,.Lk_input_arg,5
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_OBJECT, %rax
    jne .Lacalls_invalid
    movq %rbx, %rdi
    call p_quoted_raw
    OUT "}}"
    incq %r14
.Lacalls_next:
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lacalls_loop
.Lacalls_end:
    testq %r14, %r14
    jz .Lacalls_done
    OUT "]"
    jmp .Lacalls_done
.Lacalls_invalid:
    call p_invalid
    jmp .Lacalls_done
.Lacalls_unsupported:
    call p_unsupported
.Lacalls_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_ant_calls,.-p_ant_calls

# Append OpenAI function calls as Responses input/output items.
.type p_chat_res_calls,@function
p_chat_res_calls:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq %rdi, %r12
    movq %rsi, %r14
    testq %r12, %r12
    js .Lrcalls_done
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lrcalls_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
.Lrcalls_loop:
    cmpq %r13, %r12
    jae .Lrcalls_done
    CHECK %r12,.Lchat_call_keys,.Lrcalls_unsupported
    movq %r12, %rdi
    call p_g_allow_id_marker
    GET %r12,.Lk_type,4
    EQ %rax,.Lstr_function,8
    testq %rax, %rax
    jz .Lrcalls_unsupported
    GET %r12,.Lk_function,8
    movq %rax, %r15
    CHECK %r15,.Lchat_fn_keys,.Lrcalls_unsupported
    testq %r14, %r14
    jz .Lrcalls_open
    OUT ","
.Lrcalls_open:
    OUT "{\"type\":\"function_call\",\"call_id\":"
    GET %r12,.Lk_id,2
    movq %rax, %rdi
    call p_raw
    cmpq $0, p_mode(%rip)
    je .Lrcalls_name
    OUT ",\"id\":"
    GET %r12,.Lk_id,2
    movq %rax, %rdi
    call p_raw
    OUT ",\"status\":\"completed\""
.Lrcalls_name:
    OUT ",\"name\":"
    GET %r15,.Lk_name,4
    movq %rax, %rdi
    call p_raw
    OUT ",\"arguments\":"
    GET %r15,.Lk_arguments,9
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lrcalls_invalid
    movq %rbx, %rdi
    call p_raw
    OUT "}"
    incq %r14
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lrcalls_loop
.Lrcalls_invalid:
    call p_invalid
    jmp .Lrcalls_done
.Lrcalls_unsupported:
    call p_unsupported
.Lrcalls_done:
    movq %r14, %rax
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_chat_res_calls,.-p_chat_res_calls

.type p_res_chat_call,@function
p_res_chat_call:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq %rdi, %r12
    CHECK %r12,.Lres_call_keys,.Lrcc_unsupported
    OUT "{\"type\":\"function\",\"id\":"
    GET %r12,.Lk_call_id,7
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lrcc_invalid
    movq %rbx, %rdi
    call p_raw
    OUT ",\"function\":{\"name\":"
    GET %r12,.Lk_name,4
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lrcc_invalid
    movq %rbx, %rdi
    call p_raw
    OUT ",\"arguments\":"
    GET %r12,.Lk_arguments,9
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lrcc_invalid
    movq %rbx, %rdi
    call p_raw
    OUT "}}"
    jmp .Lrcc_done
.Lrcc_invalid:
    call p_invalid
    jmp .Lrcc_done
.Lrcc_unsupported:
    call p_unsupported
.Lrcc_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_res_chat_call,.-p_res_chat_call

.type p_uint,@function
p_uint:
    subq $40, %rsp
    leaq 40(%rsp), %r9
    xorq %r10, %r10
    movq %rdi, %rax
    movq $10, %r8
.Luint_loop:
    xorq %rdx, %rdx
    divq %r8
    addb $48, %dl
    decq %r9
    movb %dl, (%r9)
    incq %r10
    testq %rax, %rax
    jnz .Luint_loop
    movq %r9, %rdi
    movq %r10, %rsi
    call p_emit
    addq $40, %rsp
    ret
.size p_uint,.-p_uint

# Concatenate textual blocks for an OpenAI assistant response. Tools are emitted
# separately; any other semantic block is rejected.
.type p_join_text,@function
p_join_text:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq %rdi, %r12
    xorq %r14, %r14
    call p_kind
    cmpq $J_STRING, %rax
    je .Ljoin_string
    cmpq $J_NULL, %rax
    je .Ljoin_encode
    cmpq $J_ARRAY, %rax
    jne .Ljoin_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
.Ljoin_loop:
    cmpq %r13, %r12
    jae .Ljoin_encode
    GET %r12,.Lk_type,4
    movq %rax, %r15
    EQ %r15,.Lstr_tool_use,8
    testq %rax, %rax
    jnz .Ljoin_next
    EQ %r15,.Lstr_text,4
    testq %rax, %rax
    jnz .Ljoin_block
    EQ %r15,.Lstr_output_text,11
    testq %rax, %rax
    jz .Ljoin_unsupported
.Ljoin_block:
    CHECK %r12,.Ltext_keys,.Ljoin_unsupported
    GET %r12,.Lk_annotations,11
    testq %rax, %rax
    js .Ljoin_logprobs
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Ljoin_unsupported
    movq %rbx, %rdi
    call p_next
    incq %rbx
    cmpq %rbx, %rax
    jne .Ljoin_unsupported
.Ljoin_logprobs:
    GET %r12,.Lk_logprobs,8
    testq %rax, %rax
    js .Ljoin_text_value
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Ljoin_unsupported
    movq %rbx, %rdi
    call p_next
    incq %rbx
    cmpq %rbx, %rax
    jne .Ljoin_unsupported
.Ljoin_text_value:
    GET %r12,.Lk_text,4
    movq %rax, %rbx
    jmp .Ljoin_decode
.Ljoin_string:
    movq %r12, %rbx
    movq $-1, %r13
.Ljoin_decode:
    testq %rbx, %rbx
    js .Ljoin_invalid
    shlq $5, %rbx
    leaq p_tokens(%rip), %rsi
    addq %rbx, %rsi
    movq p_body(%rip), %rdi
    leaq p_join(%rip), %rdx
    addq %r14, %rdx
    movq $1048576, %rcx
    subq %r14, %rcx
    call json_string
    testq %rax, %rax
    js .Ljoin_invalid
    addq %rax, %r14
    cmpq $-1, %r13
    je .Ljoin_encode
.Ljoin_next:
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Ljoin_loop
.Ljoin_encode:
    cmpq $0, p_error(%rip)
    jne .Ljoin_done
    leaq p_join(%rip), %rdi
    movq %r14, %rsi
    movq p_out(%rip), %rdx
    movq p_written(%rip), %rax
    addq %rax, %rdx
    movq p_capacity(%rip), %rcx
    subq %rax, %rcx
    call json_escape
    testq %rax, %rax
    js .Ljoin_full
    addq %rax, p_written(%rip)
    jmp .Ljoin_done
.Ljoin_full:
    movq $-28, p_error(%rip)
    jmp .Ljoin_done
.Ljoin_invalid:
    call p_invalid
    jmp .Ljoin_done
.Ljoin_unsupported:
    call p_unsupported
.Ljoin_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_join_text,.-p_join_text

# Append normalized usage for a translated reply, without inventing unknown
# counts. rdi=target protocol. AC_OUTPUT already includes reasoning.
.type p_response_usage,@function
p_response_usage:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq %rdi, %rbp
    leaq p_usage_account(%rip), %rdi
    movq $16, %rcx
    xorq %rax, %rax
    rep stosq
    movq p_body(%rip), %rdi
    movq p_length(%rip), %rsi
    movq p_source(%rip), %rdx
    leaq p_usage_account(%rip), %rcx
    call usage_extract
    testq %rax, %rax
    js .Lrusage_invalid
    jz .Lrusage_done
    leaq p_usage_account(%rip), %r12
    cmpq $PROTO_ANTHROPIC, %rbp
    je .Lrusage_ant
    movq AC_INPUT(%r12), %r13
    addq AC_CACHE_READ(%r12), %r13
    jc .Lrusage_invalid
    addq AC_CACHE_WRITE(%r12), %r13
    jc .Lrusage_invalid
    cmpq $PROTO_GEMINI, %rbp
    je .Lrusage_gem
    cmpq $PROTO_RESPONSES, %rbp
    je .Lrusage_res
    OUT ",\"usage\":{\"prompt_tokens\":"
    movq %r13, %rdi
    call p_uint
    OUT ",\"completion_tokens\":"
    movq AC_OUTPUT(%r12), %rdi
    call p_uint
    OUT ",\"total_tokens\":"
    movq %r13, %rdi
    addq AC_OUTPUT(%r12), %rdi
    jc .Lrusage_invalid
    call p_uint
    OUT ",\"prompt_tokens_details\":{\"cached_tokens\":"
    movq AC_CACHE_READ(%r12), %rdi
    call p_uint
    OUT "},\"completion_tokens_details\":{\"reasoning_tokens\":"
    movq AC_REASONING(%r12), %rdi
    call p_uint
    OUT "}}"
    jmp .Lrusage_done
.Lrusage_res:
    OUT ",\"usage\":{\"input_tokens\":"
    movq %r13, %rdi
    call p_uint
    OUT ",\"output_tokens\":"
    movq AC_OUTPUT(%r12), %rdi
    call p_uint
    OUT ",\"total_tokens\":"
    movq %r13, %rdi
    addq AC_OUTPUT(%r12), %rdi
    jc .Lrusage_invalid
    call p_uint
    OUT ",\"input_tokens_details\":{\"cached_tokens\":"
    movq AC_CACHE_READ(%r12), %rdi
    call p_uint
    OUT "},\"output_tokens_details\":{\"reasoning_tokens\":"
    movq AC_REASONING(%r12), %rdi
    call p_uint
    OUT "}}"
    jmp .Lrusage_done
.Lrusage_gem:
    OUT ",\"usageMetadata\":{\"promptTokenCount\":"
    movq %r13, %rdi
    call p_uint
    OUT ",\"candidatesTokenCount\":"
    movq AC_OUTPUT(%r12), %rdi
    subq AC_REASONING(%r12), %rdi
    jc .Lrusage_invalid
    call p_uint
    OUT ",\"thoughtsTokenCount\":"
    movq AC_REASONING(%r12), %rdi
    call p_uint
    OUT ",\"cachedContentTokenCount\":"
    movq AC_CACHE_READ(%r12), %rdi
    call p_uint
    OUT ",\"totalTokenCount\":"
    movq %r13, %rdi
    addq AC_OUTPUT(%r12), %rdi
    jc .Lrusage_invalid
    call p_uint
    OUT "}"
    jmp .Lrusage_done
.Lrusage_ant:
    OUT ",\"usage\":{\"input_tokens\":"
    movq AC_INPUT(%r12), %rdi
    call p_uint
    OUT ",\"output_tokens\":"
    movq AC_OUTPUT(%r12), %rdi
    call p_uint
    OUT ",\"cache_read_input_tokens\":"
    movq AC_CACHE_READ(%r12), %rdi
    call p_uint
    OUT ",\"cache_creation_input_tokens\":"
    movq AC_CACHE_WRITE(%r12), %rdi
    call p_uint
    OUT "}"
    jmp .Lrusage_done
.Lrusage_invalid:
    call p_invalid
.Lrusage_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_response_usage,.-p_response_usage

# rdi=destination protocol. Source root must carry a model and id.
.type p_response_header,@function
p_response_header:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq %rdi, %rbp
    GET $0,.Lk_id,2
    cmpq $PROTO_GEMINI, p_source(%rip)
    jne .Lrheader_id_found
    GET $0,.Lk_response_id,10
.Lrheader_id_found:
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lrheader_invalid
    cmpq $PROTO_GEMINI, %rbp
    je .Lrheader_gem_id
    OUT "{\"id\":"
    jmp .Lrheader_id_value
.Lrheader_gem_id:
    OUT "{\"responseId\":"
.Lrheader_id_value:
    movq %rbx, %rdi
    call p_raw
    cmpq $PROTO_GEMINI, %rbp
    je .Lrheader_gem_model
    OUT ",\"model\":"
    jmp .Lrheader_model_key
.Lrheader_gem_model:
    OUT ",\"modelVersion\":"
.Lrheader_model_key:
    GET $0,.Lk_model,5
    cmpq $PROTO_GEMINI, p_source(%rip)
    jne .Lrheader_model_found
    GET $0,.Lk_model_version,12
.Lrheader_model_found:
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lrheader_invalid
    movq %rbx, %rdi
    call p_raw
    cmpq $PROTO_GEMINI, %rbp
    je .Lrheader_done
    cmpq $PROTO_RESPONSES, %rbp
    je .Lrheader_res
    cmpq $PROTO_ANTHROPIC, %rbp
    jne .Lrheader_chat
    OUT ",\"type\":\"message\",\"role\":\"assistant\""
    jmp .Lrheader_done
.Lrheader_chat:
    OUT ",\"object\":\"chat.completion\",\"created\":0"
    jmp .Lrheader_done
.Lrheader_res:
    OUT ",\"object\":\"response\",\"created_at\":0"
    jmp .Lrheader_done
.Lrheader_invalid:
    call p_invalid
.Lrheader_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_response_header,.-p_response_header

# Gemini parts containing text become a Chat content array. Image/function/
# signature parts have independent schemas and are rejected here.




# Translation families are selected explicitly. A dialect without a mapped
# semantic shape returns ENOTSUP; native passthrough remains byte-preserving.
.type p_res_request,@function
p_res_request:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    CHECK $0,.Lres_keys,.Lrr_unsupported
    call p_open_model
    testq %rax, %rax
    js .Lrr_done
    OUT ",\"messages\":["
    xorq %r14, %r14
    GET $0,.Lk_instructions,12
    movq %rax, %rbx
    testq %rax, %rax
    js .Lrr_input
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lrr_invalid
    OUT "{\"role\":\"system\",\"content\":"
    movq %rbx, %rdi
    call p_raw
    OUT "}"
    movq $1, %r14
.Lrr_input:
    GET $0,.Lk_input_arg,5
    movq %rax, %r12
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    je .Lrr_string
    cmpq $J_ARRAY, %rax
    jne .Lrr_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
.Lrr_loop:
    cmpq %r13, %r12
    jae .Lrr_end
    testq %r14, %r14
    jz .Lrr_kind
    OUT ","
.Lrr_kind:
    GET %r12,.Lk_type,4
    movq %rax, %r15
    testq %rax, %rax
    js .Lrr_message
    EQ %r15,.Lstr_message,7
    testq %rax, %rax
    jnz .Lrr_message
    EQ %r15,.Lstr_function_call,13
    testq %rax, %rax
    jnz .Lrr_call
    EQ %r15,.Lstr_function_output,20
    testq %rax, %rax
    jnz .Lrr_result
    jmp .Lrr_unsupported
.Lrr_message:
    CHECK %r12,.Lres_message_keys,.Lrr_unsupported
    OUT "{\"role\":"
    GET %r12,.Lk_role,4
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lrr_invalid
    movq %rbx, %rdi
    call p_raw
    OUT ",\"content\":"
    GET %r12,.Lk_content,7
    movq %rax, %rdi
    movq $PROTO_OPENAI, %rsi
    xorq %rdx, %rdx
    call p_content_array
    OUT "}"
    jmp .Lrr_next
.Lrr_call:
    OUT "{\"role\":\"assistant\",\"content\":null,\"tool_calls\":["
    movq %r12, %rdi
    call p_res_chat_call
    OUT "]}"
    jmp .Lrr_next
.Lrr_result:
    CHECK %r12,.Lres_result_keys,.Lrr_unsupported
    OUT "{\"role\":\"tool\",\"tool_call_id\":"
    GET %r12,.Lk_call_id,7
    movq %rax, %rdi
    call p_raw
    OUT ",\"content\":"
    GET %r12,.Lk_output_arg,6
    movq %rax, %rdi
    movq $PROTO_OPENAI, %rsi
    xorq %rdx, %rdx
    call p_content_array
    OUT "}"
.Lrr_next:
    incq %r14
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lrr_loop
.Lrr_string:
    testq %r14, %r14
    jz .Lrr_string_open
    OUT ","
.Lrr_string_open:
    OUT "{\"role\":\"user\",\"content\":"
    movq %r12, %rdi
    call p_raw
    OUT "}"
.Lrr_end:
    OUT "]"
    movq $PROTO_OPENAI, %rdi
    call p_request_options
    movq $PROTO_OPENAI, %rdi
    call p_tool_definitions
    OUT "}"
    jmp .Lrr_done
.Lrr_invalid:
    call p_invalid
    jmp .Lrr_done
.Lrr_unsupported:
    call p_unsupported
.Lrr_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_res_request,.-p_res_request
.type p_gem_request,@function
p_gem_request:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq $0, p_g_count(%rip)
    CHECK $0,.Lgem_keys,.Lgr_unsupported
    call p_open_model
    testq %rax, %rax
    js .Lgr_done
    OUT ",\"messages\":["
    xorq %r14, %r14
    GET $0,.Lk_system_instruction,17
    movq %rax, %rbx
    testq %rax, %rax
    js .Lgr_messages
    OUT "{\"role\":\"system\",\"content\":"
    movq %rbx, %rdi
    xorq %rsi, %rsi
    call p_gem_content
    OUT "}"
    movq $1, %r14
.Lgr_messages:
    GET $0,.Lk_contents,8
    movq %rax, %r12
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lgr_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
.Lgr_loop:
    cmpq %r13, %r12
    jae .Lgr_end
    GET %r12,.Lk_parts,5
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lgr_invalid
    leaq 1(%rbx), %rdi
    GET %rdi,.Lk_g_result,16
    testq %rax, %rax
    js .Lgr_plain_message
    movq %r12, %rdi
    movq %r14, %rsi
    call p_gem_results
    movq %rax, %r14
    jmp .Lgr_next
.Lgr_plain_message:
    testq %r14, %r14
    jz .Lgr_role
    OUT ","
.Lgr_role:
    GET %r12,.Lk_role,4
    movq %rax, %r15
    testq %rax, %rax
    js .Lgr_user
    EQ %r15,.Lstr_user,4
    testq %rax, %rax
    jnz .Lgr_user
    EQ %r15,.Lstr_model,5
    testq %rax, %rax
    jz .Lgr_unsupported
    OUT "{\"role\":\"assistant\",\"content\":"
    movq $1, 0(%rsp)
    jmp .Lgr_content
.Lgr_user:
    movq $0, 0(%rsp)
    OUT "{\"role\":\"user\",\"content\":"
.Lgr_content:
    movq %r12, %rdi
    movq 0(%rsp), %rsi
    call p_gem_content
    cmpq $0, 0(%rsp)
    je .Lgr_message_end
    movq %r12, %rdi
    call p_gem_calls
.Lgr_message_end:
    OUT "}"
    incq %r14
.Lgr_next:
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lgr_loop
.Lgr_end:
    OUT "]"
    GET $0,.Lk_generation,16
    movq %rax, %r12
    testq %rax, %rax
    js .Lgr_close
    CHECK %r12,.Lgem_generation_keys,.Lgr_unsupported
    GET %r12,.Lk_max_gemini,15
    movq %rax, %rbx
    testq %rax, %rax
    js .Lgr_temperature
    OUT ",\"max_tokens\":"
    movq %rbx, %rdi
    call p_raw
.Lgr_temperature:
    GET %r12,.Lk_temperature,11
    movq %rax, %rbx
    testq %rax, %rax
    js .Lgr_top
    OUT ",\"temperature\":"
    movq %rbx, %rdi
    call p_raw
.Lgr_top:
    GET %r12,.Lk_top_gemini,4
    movq %rax, %rbx
    testq %rax, %rax
    js .Lgr_stop
    OUT ",\"top_p\":"
    movq %rbx, %rdi
    call p_raw
.Lgr_stop:
    GET %r12,.Lk_stop_gemini,13
    movq %rax, %rbx
    testq %rax, %rax
    js .Lgr_close
    OUT ",\"stop\":"
    movq %rbx, %rdi
    call p_raw
.Lgr_close:
    call p_gem_tools_to_chat
    OUT "}"
    jmp .Lgr_done
.Lgr_invalid:
    call p_invalid
    jmp .Lgr_done
.Lgr_unsupported:
    call p_unsupported
.Lgr_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_gem_request,.-p_gem_request
.type p_res_response,@function
p_res_response:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    CHECK $0,.Lres_response_keys,.Lrrs_unsupported
    GET $0,.Lk_output_arg,6
    movq %rax, %r12
    movq %rax, p_messages(%rip)
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lrrs_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    movq $-1, %r15
.Lrrs_scan:
    cmpq %r13, %r12
    jae .Lrrs_begin
    GET %r12,.Lk_type,4
    movq %rax, %rbx
    EQ %rbx,.Lstr_function_call,13
    testq %rax, %rax
    jnz .Lrrs_scan_next
    EQ %rbx,.Lstr_message,7
    testq %rax, %rax
    jz .Lrrs_unsupported
    testq %r15, %r15
    jns .Lrrs_unsupported
    movq %r12, %r15
    CHECK %r12,.Lres_message_keys,.Lrrs_unsupported
    GET %r12,.Lk_role,4
    EQ %rax,.Lstr_assistant,9
    testq %rax, %rax
    jz .Lrrs_unsupported
.Lrrs_scan_next:
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lrrs_scan
.Lrrs_begin:
    movq $PROTO_OPENAI, %rdi
    call p_response_header
    OUT ",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":"
    testq %r15, %r15
    js .Lrrs_empty
    GET %r15,.Lk_content,7
    movq %rax, %rdi
    call p_join_text
    jmp .Lrrs_calls
.Lrrs_empty:
    OUT "\"\""
.Lrrs_calls:
    movq p_messages(%rip), %r12
    incq %r12
    xorq %r14, %r14
.Lrrs_calls_loop:
    cmpq %r13, %r12
    jae .Lrrs_calls_end
    GET %r12,.Lk_type,4
    EQ %rax,.Lstr_function_call,13
    testq %rax, %rax
    jz .Lrrs_calls_next
    testq %r14, %r14
    jnz .Lrrs_call_comma
    OUT ",\"tool_calls\":["
    jmp .Lrrs_call_emit
.Lrrs_call_comma:
    OUT ","
.Lrrs_call_emit:
    movq %r12, %rdi
    call p_res_chat_call
    incq %r14
.Lrrs_calls_next:
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lrrs_calls_loop
.Lrrs_calls_end:
    testq %r14, %r14
    jz .Lrrs_finish
    OUT "]"
.Lrrs_finish:
    OUT "},\"finish_reason\":"
    GET $0,.Lk_status,6
    movq %rax, %r12
    EQ %r12,.Lstr_incomplete,10
    testq %rax, %rax
    jnz .Lrrs_length
    EQ %r12,.Lstr_completed,9
    testq %rax, %rax
    jz .Lrrs_unsupported
    testq %r14, %r14
    jnz .Lrrs_tools_finish
    OUT "\"stop\""
    jmp .Lrrs_close
.Lrrs_tools_finish:
    OUT "\"tool_calls\""
    jmp .Lrrs_close
.Lrrs_length:
    OUT "\"length\""
.Lrrs_close:
    OUT "}]"
    movq $PROTO_OPENAI, %rdi
    call p_response_usage
    OUT "}"
    jmp .Lrrs_done
.Lrrs_invalid:
    call p_invalid
    jmp .Lrrs_done
.Lrrs_unsupported:
    call p_unsupported
.Lrrs_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_res_response,.-p_res_response
.type p_gem_response,@function
p_gem_response:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq $0, p_g_count(%rip)
    CHECK $0,.Lgem_response_keys,.Lgrs_unsupported
    GET $0,.Lk_candidates,10
    movq %rax, %r12
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lgrs_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    cmpq %r13, %r12
    jae .Lgrs_invalid
    movq %r12, %rdi
    call p_next
    cmpq %r13, %rax
    jne .Lgrs_unsupported
    CHECK %r12,.Lgem_candidate_keys,.Lgrs_unsupported
    movq $PROTO_OPENAI, %rdi
    call p_response_header
    OUT ",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":"
    GET %r12,.Lk_content,7
    movq %rax, %r14
    movq %rax, %rdi
    call p_gem_join
    movq %r14, %rdi
    call p_gem_text_parts
    movq %r14, %rdi
    call p_gem_calls
    movq %rax, %r15
    OUT "},\"finish_reason\":"
    GET %r12,.Lk_finish_gemini,12
    movq %rax, %r13
    EQ %r13,.Lstr_g_stop,4
    testq %rax, %rax
    jnz .Lgrs_stop
    EQ %r13,.Lstr_g_max,10
    testq %rax, %rax
    jnz .Lgrs_length
    EQ %r13,.Lstr_g_safety,6
    testq %rax, %rax
    jnz .Lgrs_safety
    jmp .Lgrs_unsupported
.Lgrs_stop:
    testq %r15, %r15
    jz .Lgrs_plain_stop
    OUT "\"tool_calls\""
    jmp .Lgrs_close
.Lgrs_plain_stop:
    OUT "\"stop\""
    jmp .Lgrs_close
.Lgrs_length:
    OUT "\"length\""
    jmp .Lgrs_close
.Lgrs_safety:
    OUT "\"content_filter\""
.Lgrs_close:
    OUT "}]"
    movq $PROTO_OPENAI, %rdi
    call p_response_usage
    OUT "}"
    jmp .Lgrs_done
.Lgrs_invalid:
    call p_invalid
    jmp .Lgrs_done
.Lgrs_unsupported:
    call p_unsupported
.Lgrs_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_gem_response,.-p_gem_response
.type p_chat_res_request,@function
p_chat_res_request:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    CHECK $0,.Lchat_keys,.Lcrr_unsupported
    GET $0,.Lk_stream_options,14
    testq %rax, %rax
    jns .Lcrr_unsupported
    GET $0,.Lk_n,1
    testq %rax, %rax
    jns .Lcrr_unsupported
    call p_open_model
    testq %rax, %rax
    js .Lcrr_done
    GET $0,.Lk_messages,8
    movq %rax, %r12
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lcrr_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    xorq %r14, %r14
    OUT ",\"input\":["
.Lcrr_loop:
    cmpq %r13, %r12
    jae .Lcrr_end
    CHECK %r12,.Lchat_msg_keys,.Lcrr_unsupported
    GET %r12,.Lk_role,4
    movq %rax, %r15
    EQ %r15,.Lstr_tool,4
    testq %rax, %rax
    jnz .Lcrr_tool
    EQ %r15,.Lstr_user,4
    testq %rax, %rax
    jnz .Lcrr_content
    EQ %r15,.Lstr_system,6
    testq %rax, %rax
    jnz .Lcrr_content
    EQ %r15,.Lstr_developer,9
    testq %rax, %rax
    jnz .Lcrr_content
    EQ %r15,.Lstr_assistant,9
    testq %rax, %rax
    jz .Lcrr_unsupported
.Lcrr_content:
    GET %r12,.Lk_tool_call_id,12
    testq %rax, %rax
    jns .Lcrr_unsupported
    GET %r12,.Lk_content,7
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_NULL, %rax
    je .Lcrr_calls
    cmpq $-1, %rax
    je .Lcrr_calls
    testq %r14, %r14
    jz .Lcrr_message_open
    OUT ","
.Lcrr_message_open:
    OUT "{\"type\":\"message\",\"role\":"
    movq %r15, %rdi
    call p_raw
    OUT ",\"content\":"
    movq %rbx, %rdi
    movq $PROTO_RESPONSES, %rsi
    xorq %rdx, %rdx
    call p_content_array
    OUT "}"
    incq %r14
.Lcrr_calls:
    GET %r12,.Lk_tool_calls,10
    movq %rax, %rbx
    testq %rax, %rax
    js .Lcrr_next
    EQ %r15,.Lstr_assistant,9
    testq %rax, %rax
    jz .Lcrr_unsupported
    movq %rbx, %rdi
    movq %r14, %rsi
    call p_chat_res_calls
    movq %rax, %r14
    jmp .Lcrr_next
.Lcrr_tool:
    testq %r14, %r14
    jz .Lcrr_tool_open
    OUT ","
.Lcrr_tool_open:
    OUT "{\"type\":\"function_call_output\",\"call_id\":"
    GET %r12,.Lk_tool_call_id,12
    movq %rax, %rdi
    call p_raw
    OUT ",\"output\":"
    GET %r12,.Lk_content,7
    movq %rax, %rdi
    movq $PROTO_RESPONSES, %rsi
    xorq %rdx, %rdx
    call p_content_array
    OUT "}"
    incq %r14
.Lcrr_next:
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lcrr_loop
.Lcrr_end:
    OUT "]"
    movq $PROTO_RESPONSES, %rdi
    call p_request_options
    movq $PROTO_RESPONSES, %rdi
    call p_tool_definitions
    OUT "}"
    jmp .Lcrr_done
.Lcrr_invalid:
    call p_invalid
    jmp .Lcrr_done
.Lcrr_unsupported:
    call p_unsupported
.Lcrr_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_chat_res_request,.-p_chat_res_request
.type p_chat_gem_request,@function
p_chat_gem_request:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq $0, p_g_count(%rip)
    CHECK $0,.Lchat_keys,.Lcgr_unsupported
    GET $0,.Lk_stream_options,14
    testq %rax, %rax
    jns .Lcgr_unsupported
    GET $0,.Lk_n,1
    testq %rax, %rax
    jns .Lcgr_unsupported
    GET $0,.Lk_messages,8
    movq %rax, %r12
    movq %rax, p_messages(%rip)
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lcgr_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    xorq %r14, %r14
    xorq %r15, %r15
    OUT "{\"systemInstruction\":{\"parts\":["
.Lcgr_system:
    cmpq %r13, %r12
    jae .Lcgr_system_end
    CHECK %r12,.Lg_chat_msg_keys,.Lcgr_unsupported
    GET %r12,.Lk_role,4
    EQ %rax,.Lstr_system,6
    testq %rax, %rax
    jz .Lcgr_not_system
    testq %r15, %r15
    jnz .Lcgr_unsupported
    GET %r12,.Lk_tool_calls,10
    testq %rax, %rax
    jns .Lcgr_unsupported
    GET %r12,.Lk_tool_call_id,12
    testq %rax, %rax
    jns .Lcgr_unsupported
    GET %r12,.Lk_extra,13
    testq %rax, %rax
    jns .Lcgr_unsupported
    GET %r12,.Lk_content,7
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_NULL, %rax
    je .Lcgr_invalid
    cmpq $-1, %rax
    je .Lcgr_invalid
    cmpq $J_ARRAY, %rax
    jne .Lcgr_system_nonempty
    movq %rbx, %rdi
    call p_next
    leaq 1(%rbx), %rdx
    cmpq %rdx, %rax
    je .Lcgr_system_next
.Lcgr_system_nonempty:
    testq %r14, %r14
    jz .Lcgr_system_content
    OUT ","
.Lcgr_system_content:
    movq %rbx, %rdi
    movq $PROTO_GEMINI, %rsi
    xorq %rdx, %rdx
    call p_content_inner
    addq %rax, %r14
    jmp .Lcgr_system_next
.Lcgr_not_system:
    movq $1, %r15
.Lcgr_system_next:
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lcgr_system
.Lcgr_system_end:
    OUT "]},\"contents\":["
    movq p_messages(%rip), %r12
    incq %r12
    xorq %r14, %r14
.Lcgr_messages:
    cmpq %r13, %r12
    jae .Lcgr_end
    GET %r12,.Lk_role,4
    movq %rax, %r15
    EQ %r15,.Lstr_system,6
    testq %rax, %rax
    jnz .Lcgr_next
    testq %r14, %r14
    jz .Lcgr_role
    OUT ","
.Lcgr_role:
    EQ %r15,.Lstr_tool,4
    testq %rax, %rax
    jnz .Lcgr_tool
    GET %r12,.Lk_tool_call_id,12
    testq %rax, %rax
    jns .Lcgr_unsupported
    EQ %r15,.Lstr_user,4
    testq %rax, %rax
    jnz .Lcgr_user
    EQ %r15,.Lstr_assistant,9
    testq %rax, %rax
    jz .Lcgr_unsupported
    OUT "{\"role\":\"model\",\"parts\":"
    jmp .Lcgr_content
.Lcgr_user:
    GET %r12,.Lk_tool_calls,10
    testq %rax, %rax
    jns .Lcgr_unsupported
    OUT "{\"role\":\"user\",\"parts\":"
.Lcgr_content:
    movq %r12, %rdi
    call p_chat_gem_parts
    OUT "}"
    incq %r14
.Lcgr_next:
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lcgr_messages

.Lcgr_tool:
    OUT "{\"role\":\"user\",\"parts\":["
    xorq %rbp, %rbp
.Lcgr_tool_loop:
    testq %rbp, %rbp
    jz .Lcgr_tool_emit
    OUT ","
.Lcgr_tool_emit:
    movq %r12, %rdi
    call p_chat_gem_result
    incq %rbp
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    cmpq %r13, %r12
    jae .Lcgr_tool_end
    GET %r12,.Lk_role,4
    EQ %rax,.Lstr_tool,4
    testq %rax, %rax
    jnz .Lcgr_tool_loop
.Lcgr_tool_end:
    OUT "]}"
    incq %r14
    jmp .Lcgr_messages
.Lcgr_end:
    OUT "],\"generationConfig\":{"
    xorq %r14, %r14
    GET $0,.Lk_max,10
    movq %rax, %r12
    GET $0,.Lk_max_completion,21
    testq %rax, %rax
    js .Lcgr_limit
    testq %r12, %r12
    jns .Lcgr_unsupported
    movq %rax, %r12
.Lcgr_limit:
    testq %r12, %r12
    js .Lcgr_temperature
    OUT "\"maxOutputTokens\":"
    movq %r12, %rdi
    call p_raw
    movq $1, %r14
.Lcgr_temperature:
    GET $0,.Lk_temperature,11
    movq %rax, %r12
    testq %rax, %rax
    js .Lcgr_top
    testq %r14, %r14
    jz .Lcgr_temperature_name
    OUT ","
.Lcgr_temperature_name:
    OUT "\"temperature\":"
    movq %r12, %rdi
    call p_raw
    movq $1, %r14
.Lcgr_top:
    GET $0,.Lk_top_p,5
    movq %rax, %r12
    testq %rax, %rax
    js .Lcgr_stop
    testq %r14, %r14
    jz .Lcgr_top_name
    OUT ","
.Lcgr_top_name:
    OUT "\"topP\":"
    movq %r12, %rdi
    call p_raw
    movq $1, %r14
.Lcgr_stop:
    GET $0,.Lk_stop,4
    movq %rax, %r12
    testq %rax, %rax
    js .Lcgr_close
    testq %r14, %r14
    jz .Lcgr_stop_name
    OUT ","
.Lcgr_stop_name:
    OUT "\"stopSequences\":"
    movq %r12, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lcgr_stop_array
    OUT "["
    movq %r12, %rdi
    call p_raw
    OUT "]"
    jmp .Lcgr_close
.Lcgr_stop_array:
    cmpq $J_ARRAY, %rax
    jne .Lcgr_invalid
    movq %r12, %rdi
    call p_raw
.Lcgr_close:
    OUT "}"
    call p_chat_tools_to_gem
    OUT "}"
    jmp .Lcgr_done
.Lcgr_invalid:
    call p_invalid
    jmp .Lcgr_done
.Lcgr_unsupported:
    call p_unsupported
.Lcgr_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_chat_gem_request,.-p_chat_gem_request
.type p_chat_res_response,@function
p_chat_res_response:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    CHECK $0,.Lchat_response_keys,.Lcrrs_unsupported
    GET $0,.Lk_choices,7
    movq %rax, %r12
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lcrrs_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    cmpq %r13, %r12
    jae .Lcrrs_invalid
    movq %r12, %rdi
    call p_next
    cmpq %r13, %rax
    jne .Lcrrs_unsupported
    CHECK %r12,.Lchat_choice_keys,.Lcrrs_unsupported
    GET %r12,.Lk_message,7
    movq %rax, %r13
    CHECK %r13,.Lchat_msg_keys,.Lcrrs_unsupported
    GET %r13,.Lk_role,4
    EQ %rax,.Lstr_assistant,9
    testq %rax, %rax
    jz .Lcrrs_unsupported
    GET %r12,.Lk_finish,13
    movq %rax, %r15
    movq $PROTO_RESPONSES, %rdi
    call p_response_header
    EQ %r15,.Lstr_length,6
    testq %rax, %rax
    jnz .Lcrrs_incomplete
    EQ %r15,.Lstr_stop,4
    testq %rax, %rax
    jnz .Lcrrs_complete
    EQ %r15,.Lstr_tool_calls,10
    testq %rax, %rax
    jz .Lcrrs_unsupported
.Lcrrs_complete:
    OUT ",\"status\":\"completed\",\"error\":null,\"incomplete_details\":null"
    jmp .Lcrrs_output
.Lcrrs_incomplete:
    OUT ",\"status\":\"incomplete\",\"error\":null,\"incomplete_details\":{\"reason\":\"max_output_tokens\"}"
.Lcrrs_output:
    OUT ",\"output\":["
    xorq %r14, %r14
    GET %r13,.Lk_content,7
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_NULL, %rax
    je .Lcrrs_calls
    cmpq $-1, %rax
    je .Lcrrs_calls
    OUT "{\"type\":\"message\",\"id\":"
    GET $0,.Lk_id,2
    movq %rax, %rdi
    call p_raw
    OUT ",\"status\":\"completed\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"annotations\":[],\"text\":"
    movq %rbx, %rdi
    call p_join_text
    OUT "}]}"
    movq $1, %r14
.Lcrrs_calls:
    GET %r13,.Lk_tool_calls,10
    movq %rax, %rdi
    movq %r14, %rsi
    call p_chat_res_calls
    OUT "]"
    movq $PROTO_RESPONSES, %rdi
    call p_response_usage
    OUT "}"
    jmp .Lcrrs_done
.Lcrrs_invalid:
    call p_invalid
    jmp .Lcrrs_done
.Lcrrs_unsupported:
    call p_unsupported
.Lcrrs_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_chat_res_response,.-p_chat_res_response
.type p_chat_gem_response,@function
p_chat_gem_response:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    movq $0, p_g_count(%rip)
    CHECK $0,.Lchat_response_keys,.Lcgrs_unsupported
    GET $0,.Lk_choices,7
    movq %rax, %r12
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lcgrs_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    cmpq %r13, %r12
    jae .Lcgrs_invalid
    movq %r12, %rdi
    call p_next
    cmpq %r13, %rax
    jne .Lcgrs_unsupported
    CHECK %r12,.Lchat_choice_keys,.Lcgrs_unsupported
    GET %r12,.Lk_message,7
    movq %rax, %r13
    CHECK %r13,.Lg_chat_msg_keys,.Lcgrs_unsupported
    GET %r13,.Lk_role,4
    EQ %rax,.Lstr_assistant,9
    testq %rax, %rax
    jz .Lcgrs_unsupported
    movq $PROTO_GEMINI, %rdi
    call p_response_header
    OUT ",\"candidates\":[{\"index\":0,\"content\":{\"role\":\"model\",\"parts\":"
    movq %r13, %rdi
    call p_chat_gem_parts
    OUT "},\"finishReason\":"
    GET %r12,.Lk_finish,13
    movq %rax, %r13
    EQ %r13,.Lstr_stop,4
    testq %rax, %rax
    jnz .Lcgrs_stop
    EQ %r13,.Lstr_tool_calls,10
    testq %rax, %rax
    jnz .Lcgrs_stop
    EQ %r13,.Lstr_length,6
    testq %rax, %rax
    jnz .Lcgrs_length
    EQ %r13,.Lstr_content_filter,14
    testq %rax, %rax
    jnz .Lcgrs_safety
    jmp .Lcgrs_unsupported
.Lcgrs_stop:
    OUT "\"STOP\""
    jmp .Lcgrs_close
.Lcgrs_length:
    OUT "\"MAX_TOKENS\""
    jmp .Lcgrs_close
.Lcgrs_safety:
    OUT "\"SAFETY\""
.Lcgrs_close:
    OUT "}]"
    movq $PROTO_GEMINI, %rdi
    call p_response_usage
    OUT "}"
    jmp .Lcgrs_done
.Lcgrs_invalid:
    call p_invalid
    jmp .Lcgrs_done
.Lcgrs_unsupported:
    call p_unsupported
.Lcgrs_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_chat_gem_response,.-p_chat_gem_response
.type p_chat_ant_request,@function
p_chat_ant_request:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    CHECK $0,.Lchat_keys,.Lcar_unsupported
    GET $0,.Lk_stream_options,14
    movq %rax, %r12
    testq %rax, %rax
    js .Lcar_n
    CHECK %r12,.Lstream_options_keys,.Lcar_unsupported
    GET $0,.Lk_stream,6
    movq %rax, %rdi
    call p_kind
    cmpq $J_TRUE, %rax
    jne .Lcar_invalid
    GET %r12,.Lk_include_usage,13
    testq %rax, %rax
    js .Lcar_n
    movq %rax, %rdi
    call p_kind
    cmpq $J_TRUE, %rax
    je .Lcar_n
    cmpq $J_FALSE, %rax
    jne .Lcar_invalid
.Lcar_n:
    GET $0,.Lk_n,1
    testq %rax, %rax
    js .Lcar_model
    movq %rax, %rsi
    shlq $5, %rsi
    leaq p_tokens(%rip), %rax
    addq %rax, %rsi
    movq p_body(%rip), %rdi
    call json_u64
    testq %rdx, %rdx
    js .Lcar_invalid
    cmpq $1, %rax
    jne .Lcar_unsupported
.Lcar_model:
    call p_open_model
    testq %rax, %rax
    js .Lcar_done
    GET $0,.Lk_messages,8
    movq %rax, %r12
    movq %rax, p_messages(%rip)
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lcar_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    xorq %r14, %r14
    xorq %r15, %r15
    OUT ",\"system\":["
.Lcar_system_loop:
    cmpq %r13, %r12
    jae .Lcar_system_end
    CHECK %r12,.Lchat_msg_keys,.Lcar_unsupported
    GET %r12,.Lk_role,4
    EQ %rax,.Lstr_system,6
    testq %rax, %rax
    jz .Lcar_non_system
    testq %r15, %r15
    jnz .Lcar_unsupported
    GET %r12,.Lk_tool_calls,10
    testq %rax, %rax
    jns .Lcar_unsupported
    GET %r12,.Lk_tool_call_id,12
    testq %rax, %rax
    jns .Lcar_unsupported
    GET %r12,.Lk_content,7
    movq %rax, %rbx
    testq %rax, %rax
    js .Lcar_invalid
    movq %rbx, %rdi
    call p_kind
    cmpq $J_NULL, %rax
    je .Lcar_invalid
    cmpq $J_ARRAY, %rax
    jne .Lcar_system_nonempty
    movq %rbx, %rdi
    call p_next
    leaq 1(%rbx), %rdx
    cmpq %rdx, %rax
    je .Lcar_system_next
.Lcar_system_nonempty:
    testq %r14, %r14
    jz .Lcar_system_content
    OUT ","
.Lcar_system_content:
    movq %rbx, %rdi
    movq $PROTO_ANTHROPIC, %rsi
    xorq %rdx, %rdx
    call p_content_inner
    addq %rax, %r14
    jmp .Lcar_system_next
.Lcar_non_system:
    movq $1, %r15
.Lcar_system_next:
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lcar_system_loop
.Lcar_system_end:
    OUT "],\"messages\":["
    movq p_messages(%rip), %r12
    incq %r12
    xorq %r14, %r14
.Lcar_messages_loop:
    cmpq %r13, %r12
    jae .Lcar_messages_end
    GET %r12,.Lk_role,4
    movq %rax, %r15
    EQ %r15,.Lstr_system,6
    testq %rax, %rax
    jnz .Lcar_message_next
    testq %r14, %r14
    jz .Lcar_role
    OUT ","
.Lcar_role:
    EQ %r15,.Lstr_user,4
    testq %rax, %rax
    jnz .Lcar_user
    EQ %r15,.Lstr_assistant,9
    testq %rax, %rax
    jnz .Lcar_assistant
    EQ %r15,.Lstr_tool,4
    testq %rax, %rax
    jnz .Lcar_tool
    jmp .Lcar_unsupported
.Lcar_user:
    GET %r12,.Lk_tool_calls,10
    testq %rax, %rax
    jns .Lcar_unsupported
    OUT "{\"role\":\"user\",\"content\":["
    jmp .Lcar_plain_content
.Lcar_assistant:
    OUT "{\"role\":\"assistant\",\"content\":["
.Lcar_plain_content:
    GET %r12,.Lk_tool_call_id,12
    testq %rax, %rax
    jns .Lcar_unsupported
    GET %r12,.Lk_content,7
    movq %rax, %rdi
    movq $PROTO_ANTHROPIC, %rsi
    xorq %rdx, %rdx
    call p_content_inner
    movq %rax, %rbx
    GET %r12,.Lk_tool_calls,10
    movq %rax, %rdi
    movq %rbx, %rsi
    call p_chat_calls
    OUT "]}"
    jmp .Lcar_message_emitted
.Lcar_tool:
    GET %r12,.Lk_tool_calls,10
    testq %rax, %rax
    jns .Lcar_unsupported
    OUT "{\"role\":\"user\",\"content\":[{\"type\":\"tool_result\",\"tool_use_id\":"
    GET %r12,.Lk_tool_call_id,12
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lcar_invalid
    movq %rbx, %rdi
    call p_raw
    OUT ",\"content\":"
    GET %r12,.Lk_content,7
    testq %rax, %rax
    js .Lcar_invalid
    movq %rax, %rdi
    movq $PROTO_ANTHROPIC, %rsi
    xorq %rdx, %rdx
    call p_content_array
    OUT "}]}"
.Lcar_message_emitted:
    incq %r14
.Lcar_message_next:
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lcar_messages_loop
.Lcar_messages_end:
    testq %r14, %r14
    jz .Lcar_invalid
    OUT "]"
    movq $PROTO_ANTHROPIC, %rdi
    call p_request_options
    movq $PROTO_ANTHROPIC, %rdi
    call p_tool_definitions
    OUT "}"
    jmp .Lcar_done
.Lcar_invalid:
    call p_invalid
    jmp .Lcar_done
.Lcar_unsupported:
    call p_unsupported
.Lcar_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_chat_ant_request,.-p_chat_ant_request
.type p_ant_request,@function
p_ant_request:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    CHECK $0,.Lant_keys,.Lar_unsupported
    call p_open_model
    testq %rax, %rax
    js .Lar_done
    OUT ",\"messages\":["
    xorq %r14, %r14
    GET $0,.Lk_system,6
    testq %rax, %rax
    js .Lar_messages
    movq %rax, %rbx
    OUT "{\"role\":\"system\",\"content\":"
    movq %rbx, %rdi
    movq $PROTO_OPENAI, %rsi
    xorq %rdx, %rdx
    call p_content_array
    OUT "}"
    movq $1, %r14
.Lar_messages:
    GET $0,.Lk_messages,8
    movq %rax, %r12
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lar_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
.Lar_loop:
    cmpq %r13, %r12
    jae .Lar_end
    CHECK %r12,.Lant_msg_keys,.Lar_unsupported
    GET %r12,.Lk_role,4
    movq %rax, %r15
    EQ %r15,.Lstr_user,4
    testq %rax, %rax
    jnz .Lar_user
    EQ %r15,.Lstr_assistant,9
    testq %rax, %rax
    jz .Lar_unsupported
    movq $1, %rbp
    jmp .Lar_regular
.Lar_user:
    xorq %rbp, %rbp
    GET %r12,.Lk_content,7
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lar_regular
    movq %rbx, %rdi
    call p_next
    leaq 1(%rbx), %rdi
    cmpq %rax, %rdi
    jae .Lar_regular
    GET %rdi,.Lk_type,4
    EQ %rax,.Lstr_tool_result,11
    testq %rax, %rax
    jnz .Lar_tool_results
.Lar_regular:
    testq %r14, %r14
    jz .Lar_regular_open
    OUT ","
.Lar_regular_open:
    OUT "{\"role\":"
    movq %r15, %rdi
    call p_raw
    OUT ",\"content\":"
    GET %r12,.Lk_content,7
    testq %rax, %rax
    js .Lar_invalid
    movq %rax, %rbx
    movq %rax, %rdi
    movq $PROTO_OPENAI, %rsi
    movq %rbp, %rdx
    call p_content_array
    testq %rbp, %rbp
    jz .Lar_regular_close
    movq %rbx, %rdi
    call p_ant_calls
.Lar_regular_close:
    OUT "}"
    incq %r14
    jmp .Lar_next
.Lar_tool_results:
    movq %rbx, %rdi
    call p_next
    movq %rax, %r15
    incq %rbx
.Lar_results_loop:
    cmpq %r15, %rbx
    jae .Lar_next
    CHECK %rbx,.Ltoolresult_keys,.Lar_unsupported
    GET %rbx,.Lk_type,4
    EQ %rax,.Lstr_tool_result,11
    testq %rax, %rax
    jz .Lar_unsupported
    GET %rbx,.Lk_is_error,8
    testq %rax, %rax
    js .Lar_result_open
    movq %rax, %rdi
    call p_kind
    cmpq $J_FALSE, %rax
    jne .Lar_unsupported
.Lar_result_open:
    testq %r14, %r14
    jz .Lar_result_body
    OUT ","
.Lar_result_body:
    OUT "{\"role\":\"tool\",\"tool_call_id\":"
    GET %rbx,.Lk_tool_use_id,11
    movq %rax, %rbp
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lar_invalid
    movq %rbp, %rdi
    call p_raw
    OUT ",\"content\":"
    GET %rbx,.Lk_content,7
    movq %rax, %rdi
    movq $PROTO_OPENAI, %rsi
    xorq %rdx, %rdx
    call p_content_array
    OUT "}"
    incq %r14
    movq %rbx, %rdi
    call p_next
    movq %rax, %rbx
    jmp .Lar_results_loop
.Lar_next:
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lar_loop
.Lar_end:
    OUT "]"
    movq $PROTO_OPENAI, %rdi
    call p_request_options
    movq $PROTO_OPENAI, %rdi
    call p_tool_definitions
    OUT "}"
    jmp .Lar_done
.Lar_invalid:
    call p_invalid
    jmp .Lar_done
.Lar_unsupported:
    call p_unsupported
.Lar_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_ant_request,.-p_ant_request
.type p_ant_response,@function
p_ant_response:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    CHECK $0,.Lant_response_keys,.Lars_unsupported
    GET $0,.Lk_role,4
    EQ %rax,.Lstr_assistant,9
    testq %rax, %rax
    jz .Lars_unsupported
    movq $PROTO_OPENAI, %rdi
    call p_response_header
    OUT ",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":"
    GET $0,.Lk_content,7
    movq %rax, %r12
    movq %rax, %rdi
    call p_join_text
    movq %r12, %rdi
    call p_ant_calls
    OUT "},\"finish_reason\":"
    GET $0,.Lk_stop_reason,11
    movq %rax, %r12
    EQ %r12,.Lstr_end_turn,8
    testq %rax, %rax
    jnz .Lars_stop
    EQ %r12,.Lstr_stop_sequence,13
    testq %rax, %rax
    jnz .Lars_stop
    EQ %r12,.Lstr_max_tokens,10
    testq %rax, %rax
    jnz .Lars_length
    EQ %r12,.Lstr_tool_use,8
    testq %rax, %rax
    jnz .Lars_tool
    jmp .Lars_unsupported
.Lars_stop:
    OUT "\"stop\""
    jmp .Lars_finish
.Lars_length:
    OUT "\"length\""
    jmp .Lars_finish
.Lars_tool:
    OUT "\"tool_calls\""
.Lars_finish:
    OUT "}]"
    movq $PROTO_OPENAI, %rdi
    call p_response_usage
    OUT "}"
    jmp .Lars_done
.Lars_unsupported:
    call p_unsupported
.Lars_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_ant_response,.-p_ant_response
.type p_chat_ant_response,@function
p_chat_ant_response:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp
    CHECK $0,.Lchat_response_keys,.Lcars_unsupported
    GET $0,.Lk_choices,7
    movq %rax, %r12
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lcars_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    cmpq %r13, %r12
    jae .Lcars_invalid
    movq %r12, %rdi
    call p_next
    cmpq %r13, %rax
    jne .Lcars_unsupported
    CHECK %r12,.Lchat_choice_keys,.Lcars_unsupported
    GET %r12,.Lk_message,7
    movq %rax, %r13
    CHECK %r13,.Lchat_msg_keys,.Lcars_unsupported
    GET %r13,.Lk_role,4
    EQ %rax,.Lstr_assistant,9
    testq %rax, %rax
    jz .Lcars_unsupported
    movq $PROTO_ANTHROPIC, %rdi
    call p_response_header
    OUT ",\"content\":["
    GET %r13,.Lk_content,7
    movq %rax, %rdi
    movq $PROTO_ANTHROPIC, %rsi
    xorq %rdx, %rdx
    call p_content_inner
    movq %rax, %r14
    GET %r13,.Lk_tool_calls,10
    movq %rax, %rdi
    movq %r14, %rsi
    call p_chat_calls
    OUT "],\"stop_sequence\":null,\"stop_reason\":"
    GET %r12,.Lk_finish,13
    movq %rax, %r12
    EQ %r12,.Lstr_stop,4
    testq %rax, %rax
    jnz .Lcars_stop
    EQ %r12,.Lstr_length,6
    testq %rax, %rax
    jnz .Lcars_length
    EQ %r12,.Lstr_tool_calls,10
    testq %rax, %rax
    jnz .Lcars_tool
    jmp .Lcars_unsupported
.Lcars_stop:
    OUT "\"end_turn\""
    jmp .Lcars_finish
.Lcars_length:
    OUT "\"max_tokens\""
    jmp .Lcars_finish
.Lcars_tool:
    OUT "\"tool_use\""
.Lcars_finish:
    movq $PROTO_ANTHROPIC, %rdi
    call p_response_usage
    OUT "}"
    jmp .Lcars_done
.Lcars_invalid:
    call p_invalid
    jmp .Lcars_done
.Lcars_unsupported:
    call p_unsupported
.Lcars_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_chat_ant_response,.-p_chat_ant_response

.section .note.GNU-stack,"",@progbits

.section .text

.include "include/protocol_gemini.inc"
