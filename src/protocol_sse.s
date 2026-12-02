.include "include/aigate.inc"

.equ SC_TOOL_SIZE, 1072
.equ SC_TOOL_ID, 24
.equ SC_TOOL_NAME, 536
.equ SC_TOOL_ARGS_LEN, 1048
.equ SC_TOOL_ARGS, 1056

.section .text

# Stream conversion uses one explicit state per sequential worker connection.
# The HTTP boundary calls reset once, then supplies complete SSE data events.
.globl proto_sse_reset
.type proto_sse_reset, @function
proto_sse_reset:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    movq %rdi, %rbx
    movq %rsi, %r12
    leaq sc_state(%rip), %rdi
    movl $(sc_state_end-sc_state)/8, %ecx
    xorl %eax, %eax
    rep stosq
    movq %rbx, sc_source(%rip)
    movq %r12, sc_target(%rip)
    movq $-1, sc_text_block(%rip)
    cmpq $PROTO_OPENAI, %rbx
    jne .SCreset_ant
    cmpq $PROTO_ANTHROPIC, %r12
    jne .SCreset_unsupported
    leaq sc_id(%rip), %rdi
    leaq sc_default_id(%rip), %rsi
    movl $9, %edx
    call a_copy
    movq $8, sc_id_len(%rip)
    leaq sc_model(%rip), %rdi
    leaq sc_default_model(%rip), %rsi
    movl $10, %edx
    call a_copy
    movq $9, sc_model_len(%rip)
    xorl %eax, %eax
    jmp .SCreset_done
.SCreset_ant:
    cmpq $PROTO_ANTHROPIC, %rbx
    jne .SCreset_unsupported
    cmpq $PROTO_OPENAI, %r12
    jne .SCreset_unsupported
    call sse_ant_reset
    jmp .SCreset_done
.SCreset_unsupported:
    movq $-95, %rax
.SCreset_done:
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret
.size proto_sse_reset, .-proto_sse_reset

# in: data, len, source, target, output, capacity
# ret: complete target SSE frames length / 0 / -22 invalid / -28 cap / -95 unsupported
.globl proto_sse
.type proto_sse, @function
proto_sse:
    cmpq sc_source(%rip), %rdx
    jne .SCdispatch_bad
    cmpq sc_target(%rip), %rcx
    jne .SCdispatch_bad
    cmpq $PROTO_ANTHROPIC, %rdx
    je sse_ant_event
    cmpq $PROTO_OPENAI, %rdx
    jne .SCdispatch_bad
    jmp sc_event
.SCdispatch_bad:
    movq $-95, %rax
    ret
.size proto_sse, .-proto_sse

.globl proto_sse_finished
.type proto_sse_finished, @function
proto_sse_finished:
    cmpq $PROTO_ANTHROPIC, sc_source(%rip)
    je sse_ant_finished
    xorl %eax, %eax
    cmpq $1, sc_finished(%rip)
    sete %al
    ret
.size proto_sse_finished, .-proto_sse_finished

.type sc_append, @function
sc_append:
    cmpq $0, sc_error(%rip)
    jne .SCappend_old_error
    movq sc_out_len(%rip), %rax
    movq %rax, %rcx
    addq %rsi, %rcx
    jc .SCappend_overflow
    cmpq sc_out_cap(%rip), %rcx
    ja .SCappend_overflow
    movq %rcx, sc_out_len(%rip)
    movq %rsi, %rdx
    movq %rdi, %rsi
    movq sc_out(%rip), %rdi
    addq %rax, %rdi
    jmp a_copy
.SCappend_overflow:
    movq $-28, sc_error(%rip)
.SCappend_old_error:
    movq sc_error(%rip), %rax
    ret
.size sc_append, .-sc_append

.type sc_z, @function
sc_z:
    pushq %rbx
    movq %rdi, %rbx
    call a_strlen
    movq %rax, %rsi
    movq %rbx, %rdi
    call sc_append
    popq %rbx
    ret
.size sc_z, .-sc_z

.macro SCZ label
    leaq \label(%rip), %rdi
    call sc_z
.endm

.type sc_number, @function
sc_number:
    subq $8, %rsp
    leaq sc_number_buf(%rip), %rsi
    call a_utoa
    movq %rax, %rsi
    leaq sc_number_buf(%rip), %rdi
    call sc_append
    addq $8, %rsp
    ret
.size sc_number, .-sc_number

.type sc_get, @function
sc_get:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    movq %rdi, %rbx
    movq %rsi, %r12
    movq %rsi, %rdi
    call a_strlen
    movq %rax, %r8
    movq sc_input(%rip), %rdi
    leaq sc_tokens(%rip), %rsi
    movq %rbx, %rdx
    movq %r12, %rcx
    call json_find
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret
.size sc_get, .-sc_get

.macro SCGET object, key
    movq \object, %rdi
    leaq \key(%rip), %rsi
    call sc_get
.endm

.type sc_token, @function
sc_token:
    movq %rdi, %rax
    shlq $5, %rax
    leaq sc_tokens(%rip), %rdx
    addq %rdx, %rax
    ret
.size sc_token, .-sc_token

.type sc_raw, @function
sc_raw:
    subq $8, %rsp
    call sc_token
    movq JT_START(%rax), %rdi
    movq JT_END(%rax), %rsi
    subq %rdi, %rsi
    addq sc_input(%rip), %rdi
    call sc_append
    addq $8, %rsp
    ret
.size sc_raw, .-sc_raw

# Copy a raw JSON string and append NUL for stable IDs and metadata checks.
.type sc_copy_string, @function
sc_copy_string:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq %rsi, %r12
    movq %rdx, %r13
    call sc_token
    cmpq $J_STRING, JT_KIND(%rax)
    jne .SCcopy_bad
    movq JT_START(%rax), %rsi
    movq JT_END(%rax), %rbx
    subq %rsi, %rbx
    cmpq %r13, %rbx
    jae .SCcopy_large
    addq sc_input(%rip), %rsi
    movq %r12, %rdi
    movq %rbx, %rdx
    call a_copy
    movb $0, (%rax)
    movq %rbx, %rax
    jmp .SCcopy_done
.SCcopy_large:
    movq $-95, %rax
    jmp .SCcopy_done
.SCcopy_bad:
    movq $-22, %rax
.SCcopy_done:
    popq %r13
    popq %r12
    popq %rbx
    ret
.size sc_copy_string, .-sc_copy_string

.type sc_equal_string, @function
sc_equal_string:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    movq %rsi, %r12
    call sc_token
    movq %rax, %rsi
    movq sc_input(%rip), %rdi
    leaq sc_scratch(%rip), %rdx
    movl $1024, %ecx
    call json_string
    testq %rax, %rax
    js .SCequal_no
    movq %rax, %rbx
    movq %r12, %rdi
    call a_strlen
    cmpq %rbx, %rax
    jne .SCequal_no
    leaq sc_scratch(%rip), %rdi
    movb $0, (%rdi,%rbx)
    movq %r12, %rsi
    call a_equal
    jmp .SCequal_done
.SCequal_no:
    xorl %eax, %eax
.SCequal_done:
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret
.size sc_equal_string, .-sc_equal_string

.type sc_uint, @function
sc_uint:
    subq $8, %rsp
    call sc_token
    movq %rax, %rsi
    movq sc_input(%rip), %rdi
    call json_u64
    testq %rdx, %rdx
    jz .SCuint_ok
    movq $-22, %rax
.SCuint_ok:
    addq $8, %rsp
    ret
.size sc_uint, .-sc_uint

.type sc_identity, @function
sc_identity:
    subq $8, %rsp
    xorl %edi, %edi
    leaq sc_key_id(%rip), %rsi
    call sc_get
    testq %rax, %rax
    js .SCidentity_model
    movq %rax, %rdi
    leaq sc_id(%rip), %rsi
    movl $1024, %edx
    call sc_copy_string
    testq %rax, %rax
    js .SCidentity_done
    movq %rax, sc_id_len(%rip)
.SCidentity_model:
    xorl %edi, %edi
    leaq sc_key_model(%rip), %rsi
    call sc_get
    testq %rax, %rax
    js .SCidentity_ok
    movq %rax, %rdi
    leaq sc_model(%rip), %rsi
    movl $1024, %edx
    call sc_copy_string
    testq %rax, %rax
    js .SCidentity_done
    movq %rax, sc_model_len(%rip)
.SCidentity_ok:
    xorl %eax, %eax
.SCidentity_done:
    addq $8, %rsp
    ret
.size sc_identity, .-sc_identity

.type sc_usage, @function
sc_usage:
    subq $8, %rsp
    SCZ sc_usage_input
    movq sc_account+AC_INPUT(%rip), %rdi
    call sc_number
    SCZ sc_usage_output
    movq sc_account+AC_OUTPUT(%rip), %rdi
    call sc_number
    SCZ sc_usage_read
    movq sc_account+AC_CACHE_READ(%rip), %rdi
    call sc_number
    SCZ sc_usage_write
    movq sc_account+AC_CACHE_WRITE(%rip), %rdi
    call sc_number
    SCZ sc_close_object
    addq $8, %rsp
    ret
.size sc_usage, .-sc_usage

.type sc_start, @function
sc_start:
    subq $8, %rsp
    SCZ sc_message_start
    leaq sc_id(%rip), %rdi
    movq sc_id_len(%rip), %rsi
    call sc_append
    SCZ sc_message_start_model
    leaq sc_model(%rip), %rdi
    movq sc_model_len(%rip), %rsi
    call sc_append
    SCZ sc_message_start_tail
    call sc_usage
    SCZ sc_message_start_end
    movq $1, sc_started(%rip)
    addq $8, %rsp
    ret
.size sc_start, .-sc_start

.type sc_text, @function
sc_text:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    movq %rdi, %r12
    call sc_token
    cmpq $J_NULL, JT_KIND(%rax)
    je .SCtext_ok
    cmpq $J_STRING, JT_KIND(%rax)
    jne .SCtext_bad
    movq JT_END(%rax), %rdx
    subq JT_START(%rax), %rdx
    cmpq $2, %rdx
    je .SCtext_ok
    movq sc_text_block(%rip), %rbx
    testq %rbx, %rbx
    jns .SCtext_delta
    movq sc_blocks(%rip), %rbx
    incq sc_blocks(%rip)
    movq %rbx, sc_text_block(%rip)
    SCZ sc_block_start
    movq %rbx, %rdi
    call sc_number
    SCZ sc_text_start_tail
.SCtext_delta:
    SCZ sc_block_delta
    movq %rbx, %rdi
    call sc_number
    SCZ sc_text_delta
    movq %r12, %rdi
    call sc_raw
    SCZ sc_delta_end
.SCtext_ok:
    xorl %eax, %eax
    jmp .SCtext_done
.SCtext_bad:
    movq $-22, %rax
.SCtext_done:
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret
.size sc_text, .-sc_text

# Reject non-null delta fields whose semantics cannot be represented.
.type sc_check_delta, @function
sc_check_delta:
    pushq %rbx
    pushq %rbp
    pushq %r12
    pushq %r13
    subq $8, %rsp
    movq %rdi, %rbx
    call sc_token
    cmpq $J_OBJECT, JT_KIND(%rax)
    jne .SCdelta_invalid
    movq JT_NEXT(%rax), %rbp
    incq %rbx
.SCdelta_key:
    cmpq %rbp, %rbx
    jae .SCdelta_ok
    movq %rbx, %rdi
    call sc_token
    movq JT_NEXT(%rax), %r12
    movq %r12, %rdi
    call sc_token
    movq JT_NEXT(%rax), %r13
    cmpq $J_NULL, JT_KIND(%rax)
    je .SCdelta_next
    movq %rbx, %rdi
    leaq sc_key_role(%rip), %rsi
    call sc_equal_string
    testq %rax, %rax
    jnz .SCdelta_next
    movq %rbx, %rdi
    leaq sc_key_content(%rip), %rsi
    call sc_equal_string
    testq %rax, %rax
    jnz .SCdelta_next
    movq %rbx, %rdi
    leaq sc_key_tool_calls(%rip), %rsi
    call sc_equal_string
    testq %rax, %rax
    jz .SCdelta_unsupported
.SCdelta_next:
    movq %r13, %rbx
    jmp .SCdelta_key
.SCdelta_ok:
    xorl %eax, %eax
    jmp .SCdelta_done
.SCdelta_unsupported:
    movq $-95, %rax
    jmp .SCdelta_done
.SCdelta_invalid:
    movq $-22, %rax
.SCdelta_done:
    addq $8, %rsp
    popq %r13
    popq %r12
    popq %rbp
    popq %rbx
    ret
.size sc_check_delta, .-sc_check_delta

.type sc_finish_reason, @function
sc_finish_reason:
    pushq %rbx
    movq %rdi, %rbx
    call sc_token
    cmpq $J_NULL, JT_KIND(%rax)
    je .SCreason_ok
    movq %rbx, %rdi
    leaq sc_stop(%rip), %rsi
    call sc_equal_string
    testq %rax, %rax
    jnz .SCreason_stop
    movq %rbx, %rdi
    leaq sc_key_tool_calls(%rip), %rsi
    call sc_equal_string
    testq %rax, %rax
    jnz .SCreason_tool
    movq %rbx, %rdi
    leaq sc_length(%rip), %rsi
    call sc_equal_string
    testq %rax, %rax
    jnz .SCreason_length
    movq %rbx, %rdi
    leaq sc_content_filter(%rip), %rsi
    call sc_equal_string
    testq %rax, %rax
    jnz .SCreason_refusal
    movq $-95, %rax
    popq %rbx
    ret
.SCreason_stop:
    leaq sc_end_turn(%rip), %rax
    jmp .SCreason_store
.SCreason_tool:
    leaq sc_tool_use(%rip), %rax
    jmp .SCreason_store
.SCreason_length:
    leaq sc_max_tokens(%rip), %rax
    jmp .SCreason_store
.SCreason_refusal:
    leaq sc_refusal(%rip), %rax
.SCreason_store:
    movq %rax, sc_finish(%rip)
.SCreason_ok:
    xorl %eax, %eax
    popq %rbx
    ret
.size sc_finish_reason, .-sc_finish_reason

# One Chat tool delta, using its stable tool index to assign an Anthropic block.
.type sc_tool, @function
sc_tool:
    pushq %rbx
    pushq %rbp
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $24, %rsp
    movq %rdi, %r12
    SCGET %r12, sc_key_index
    testq %rax, %rax
    js .SCtool_bad
    movq %rax, %rdi
    call sc_uint
    cmpq $64, %rax
    jae .SCtool_bad
    movq %rax, 16(%rsp)
    imulq $SC_TOOL_SIZE, %rax, %rax
    leaq sc_tools(%rip), %r13
    addq %rax, %r13
    SCGET %r12, sc_key_function
    testq %rax, %rax
    js .SCtool_bad
    movq %rax, %r14
    movq %rax, %rdi
    call sc_token
    cmpq $J_OBJECT, JT_KIND(%rax)
    jne .SCtool_bad
    SCGET %r12, sc_key_type
    testq %rax, %rax
    js .SCtool_type_ok
    movq %rax, %rdi
    leaq sc_key_function(%rip), %rsi
    call sc_equal_string
    testq %rax, %rax
    jz .SCtool_unsupported
.SCtool_type_ok:
    movq (%r13), %rbx
    testq %rbx, %rbx
    jnz .SCtool_existing
    SCGET %r12, sc_key_id
    testq %rax, %rax
    js .SCtool_bad
    movq %rax, %rdi
    leaq SC_TOOL_ID(%r13), %rsi
    movl $512, %edx
    call sc_copy_string
    testq %rax, %rax
    js .SCtool_done
    cmpq $2, %rax
    jbe .SCtool_bad
    movq %rax, 8(%r13)
    SCGET %r14, sc_key_name
    testq %rax, %rax
    js .SCtool_bad
    movq %rax, %rdi
    leaq SC_TOOL_NAME(%r13), %rsi
    movl $512, %edx
    call sc_copy_string
    testq %rax, %rax
    js .SCtool_done
    cmpq $2, %rax
    jbe .SCtool_bad
    movq %rax, 16(%r13)
    movq sc_blocks(%rip), %rbx
    incq sc_blocks(%rip)
    leaq 1(%rbx), %rax
    movq %rax, (%r13)
    movq 16(%rsp), %rax
    shlq $16, %rax
    leaq sc_tool_args(%rip), %rdx
    addq %rdx, %rax
    movq %rax, SC_TOOL_ARGS(%r13)
    SCZ sc_block_start
    movq %rbx, %rdi
    call sc_number
    SCZ sc_tool_start_id
    leaq SC_TOOL_ID(%r13), %rdi
    movq 8(%r13), %rsi
    call sc_append
    SCZ sc_tool_start_name
    leaq SC_TOOL_NAME(%r13), %rdi
    movq 16(%r13), %rsi
    call sc_append
    SCZ sc_tool_start_end
    jmp .SCtool_arguments
.SCtool_existing:
    decq %rbx
    SCGET %r12, sc_key_id
    testq %rax, %rax
    js .SCtool_check_name
    movq %rax, %rdi
    leaq sc_compare(%rip), %rsi
    movl $512, %edx
    call sc_copy_string
    testq %rax, %rax
    js .SCtool_done
    leaq sc_compare(%rip), %rdi
    leaq SC_TOOL_ID(%r13), %rsi
    call a_equal
    testq %rax, %rax
    jz .SCtool_unsupported
.SCtool_check_name:
    SCGET %r14, sc_key_name
    testq %rax, %rax
    js .SCtool_arguments
    movq %rax, %rdi
    leaq sc_compare(%rip), %rsi
    movl $512, %edx
    call sc_copy_string
    testq %rax, %rax
    js .SCtool_done
    leaq sc_compare(%rip), %rdi
    leaq SC_TOOL_NAME(%r13), %rsi
    call a_equal
    testq %rax, %rax
    jz .SCtool_unsupported
.SCtool_arguments:
    SCGET %r14, sc_key_arguments
    testq %rax, %rax
    js .SCtool_ok
    movq %rax, %r15
    movq %rax, %rdi
    call sc_token
    cmpq $J_STRING, JT_KIND(%rax)
    jne .SCtool_bad
    movq %rax, %rsi
    movq sc_input(%rip), %rdi
    movq SC_TOOL_ARGS(%r13), %rdx
    addq SC_TOOL_ARGS_LEN(%r13), %rdx
    movq $65536, %rcx
    subq SC_TOOL_ARGS_LEN(%r13), %rcx
    call json_string
    testq %rax, %rax
    js .SCtool_unsupported
    addq %rax, SC_TOOL_ARGS_LEN(%r13)
    SCZ sc_block_delta
    movq %rbx, %rdi
    call sc_number
    SCZ sc_tool_delta
    movq %r15, %rdi
    call sc_raw
    SCZ sc_delta_end
.SCtool_ok:
    xorl %eax, %eax
    jmp .SCtool_done
.SCtool_unsupported:
    movq $-95, %rax
    jmp .SCtool_done
.SCtool_bad:
    movq $-22, %rax
.SCtool_done:
    addq $24, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbp
    popq %rbx
    ret
.size sc_tool, .-sc_tool

.type sc_end, @function
sc_end:
    pushq %rbx
    cmpq $1, sc_finished(%rip)
    je .SCend_ok
    cmpq $0, sc_finished(%rip)
    jne .SCend_invalid
    cmpq $1, sc_started(%rip)
    jne .SCend_invalid
    xorl %ebx, %ebx
.SCend_tool_validate:
    cmpq $64, %rbx
    jae .SCend_validated
    imulq $SC_TOOL_SIZE, %rbx, %rax
    leaq sc_tools(%rip), %rdi
    addq %rax, %rdi
    cmpq $0, (%rdi)
    je .SCend_tool_next
    movq SC_TOOL_ARGS_LEN(%rdi), %rsi
    testq %rsi, %rsi
    jz .SCend_tool_empty
    movq SC_TOOL_ARGS(%rdi), %rdi
    leaq sc_tokens(%rip), %rdx
    movl $32768, %ecx
    call json_parse
    testq %rax, %rax
    js .SCend_invalid
    cmpq $J_OBJECT, sc_tokens+JT_KIND(%rip)
    jne .SCend_invalid
    jmp .SCend_tool_next
.SCend_tool_empty:
    SCZ sc_block_delta
    imulq $SC_TOOL_SIZE, %rbx, %rax
    leaq sc_tools(%rip), %rdi
    movq (%rdi,%rax), %rdi
    decq %rdi
    call sc_number
    SCZ sc_tool_delta
    SCZ sc_empty_object_string
    SCZ sc_delta_end
.SCend_tool_next:
    incq %rbx
    jmp .SCend_tool_validate
.SCend_validated:
    xorl %ebx, %ebx
.SCend_block:
    cmpq sc_blocks(%rip), %rbx
    jae .SCend_message
    SCZ sc_block_stop
    movq %rbx, %rdi
    call sc_number
    SCZ sc_event_end
    incq %rbx
    jmp .SCend_block
.SCend_message:
    SCZ sc_message_delta
    movq sc_finish(%rip), %rdi
    testq %rdi, %rdi
    jnz .SCend_reason
    leaq sc_end_turn(%rip), %rdi
.SCend_reason:
    call sc_z
    SCZ sc_message_delta_tail
    cmpq $0, sc_account+AC_USAGE_KNOWN(%rip)
    je .SCend_no_usage
    SCZ sc_comma_usage
    call sc_usage
.SCend_no_usage:
    SCZ sc_event_end
    SCZ sc_message_stop
    movq $1, sc_finished(%rip)
.SCend_ok:
    xorl %eax, %eax
    popq %rbx
    ret
.SCend_invalid:
    movq $-22, %rax
    popq %rbx
    ret
.size sc_end, .-sc_end

.type sc_event, @function
sc_event:
    pushq %rbx
    pushq %rbp
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $24, %rsp
    movq %r8, sc_out(%rip)
    movq %r9, sc_out_cap(%rip)
    movq $0, sc_out_len(%rip)
    movq $0, sc_error(%rip)
    movq %rdi, sc_input(%rip)
    movq %rsi, sc_input_len(%rip)
    cmpq $6, %rsi
    jne .SCevent_json
    cmpl $0x4e4f445b, (%rdi)
    jne .SCevent_json
    cmpw $0x5d45, 4(%rdi)
    jne .SCevent_json
    call sc_end
    testq %rax, %rax
    js .SCevent_done
    jmp .SCevent_output
.SCevent_json:
    cmpq $0, sc_finished(%rip)
    jne .SCevent_invalid
    cmpq $1048576, %rsi
    ja .SCevent_invalid
    movl $PROTO_OPENAI, %edx
    leaq sc_account(%rip), %rcx
    call usage_extract
    movq %rax, 0(%rsp)
    movq sc_input(%rip), %rdi
    movq sc_input_len(%rip), %rsi
    leaq sc_tokens(%rip), %rdx
    movl $32768, %ecx
    call json_parse
    testq %rax, %rax
    js .SCevent_invalid
    cmpq $J_OBJECT, sc_tokens+JT_KIND(%rip)
    jne .SCevent_invalid
    xorl %edi, %edi
    leaq sc_key_error(%rip), %rsi
    call sc_get
    testq %rax, %rax
    jns .SCevent_error
    xorl %edi, %edi
    leaq sc_key_choices(%rip), %rsi
    call sc_get
    testq %rax, %rax
    js .SCevent_only_usage
    movq %rax, %rbx
    movq %rax, %rdi
    call sc_token
    cmpq $J_ARRAY, JT_KIND(%rax)
    jne .SCevent_invalid
    movq JT_NEXT(%rax), %rbp
    incq %rbx
    cmpq %rbp, %rbx
    je .SCevent_output
    movq %rbx, %rdi
    call sc_token
    cmpq $J_OBJECT, JT_KIND(%rax)
    jne .SCevent_invalid
    cmpq JT_NEXT(%rax), %rbp
    jne .SCevent_unsupported
    SCGET %rbx, sc_key_index
    testq %rax, %rax
    js .SCevent_index_ok
    movq %rax, %rdi
    call sc_uint
    testq %rax, %rax
    jne .SCevent_unsupported
.SCevent_index_ok:
    SCGET %rbx, sc_key_finish_reason
    testq %rax, %rax
    js .SCevent_delta
    movq %rax, %rdi
    call sc_finish_reason
    testq %rax, %rax
    js .SCevent_done
.SCevent_delta:
    SCGET %rbx, sc_key_delta
    testq %rax, %rax
    js .SCevent_output
    movq %rax, %r12
    movq %rax, %rdi
    call sc_check_delta
    testq %rax, %rax
    js .SCevent_done
    cmpq $0, sc_started(%rip)
    jne .SCevent_started
    call sc_identity
    testq %rax, %rax
    js .SCevent_done
    call sc_start
.SCevent_started:
    SCGET %r12, sc_key_role
    testq %rax, %rax
    js .SCevent_content
    movq %rax, %r13
    movq %rax, %rdi
    call sc_token
    cmpq $J_NULL, JT_KIND(%rax)
    je .SCevent_content
    movq %r13, %rdi
    leaq sc_assistant(%rip), %rsi
    call sc_equal_string
    testq %rax, %rax
    jz .SCevent_unsupported
.SCevent_content:
    SCGET %r12, sc_key_content
    testq %rax, %rax
    js .SCevent_tools
    movq %rax, %rdi
    call sc_text
    testq %rax, %rax
    js .SCevent_done
.SCevent_tools:
    SCGET %r12, sc_key_tool_calls
    testq %rax, %rax
    js .SCevent_output
    movq %rax, %rbx
    movq %rax, %rdi
    call sc_token
    cmpq $J_NULL, JT_KIND(%rax)
    je .SCevent_output
    cmpq $J_ARRAY, JT_KIND(%rax)
    jne .SCevent_invalid
    movq JT_NEXT(%rax), %rbp
    incq %rbx
.SCevent_tool_loop:
    cmpq %rbp, %rbx
    jae .SCevent_output
    movq %rbx, %rdi
    call sc_tool
    testq %rax, %rax
    js .SCevent_done
    movq %rbx, %rdi
    call sc_token
    movq JT_NEXT(%rax), %rbx
    jmp .SCevent_tool_loop
.SCevent_only_usage:
    cmpq $1, 0(%rsp)
    je .SCevent_output
    jmp .SCevent_invalid
.SCevent_error:
    movq %rax, %rbx
    movq %rax, %rdi
    call sc_token
    cmpq $J_OBJECT, JT_KIND(%rax)
    jne .SCevent_invalid
    SCZ sc_error_prefix
    movq %rbx, %rdi
    call sc_raw
    SCZ sc_event_end
    movq $1, sc_finished(%rip)
.SCevent_output:
    movq sc_error(%rip), %rax
    testq %rax, %rax
    js .SCevent_done
    movq sc_out_len(%rip), %rax
    jmp .SCevent_done
.SCevent_unsupported:
    movq $-95, %rax
    jmp .SCevent_done
.SCevent_invalid:
    movq $-22, %rax
.SCevent_done:
    testq %rax, %rax
    jns .SCevent_return
    movq $3, sc_finished(%rip)
.SCevent_return:
    addq $24, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbp
    popq %rbx
    ret
.size sc_event, .-sc_event

.section .rodata
sc_default_id: .asciz "\"aigate\""
sc_default_model: .asciz "\"unknown\""
sc_key_id: .asciz "id"
sc_key_model: .asciz "model"
sc_key_type: .asciz "type"
sc_key_choices: .asciz "choices"
sc_key_delta: .asciz "delta"
sc_key_index: .asciz "index"
sc_key_finish_reason: .asciz "finish_reason"
sc_key_role: .asciz "role"
sc_key_content: .asciz "content"
sc_key_tool_calls: .asciz "tool_calls"
sc_key_function: .asciz "function"
sc_key_name: .asciz "name"
sc_key_arguments: .asciz "arguments"
sc_key_error: .asciz "error"
sc_assistant: .asciz "assistant"
sc_stop: .asciz "stop"
sc_length: .asciz "length"
sc_content_filter: .asciz "content_filter"
sc_end_turn: .asciz "\"end_turn\""
sc_tool_use: .asciz "\"tool_use\""
sc_max_tokens: .asciz "\"max_tokens\""
sc_refusal: .asciz "\"refusal\""
sc_empty_object_string: .asciz "\"{}\""
sc_message_start: .asciz "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"id\":"
sc_message_start_model: .asciz ",\"type\":\"message\",\"role\":\"assistant\",\"content\":[],\"model\":"
sc_message_start_tail: .asciz ",\"stop_reason\":null,\"stop_sequence\":null,\"usage\":"
sc_message_start_end: .asciz "}}\n\n"
sc_usage_input: .asciz "{\"input_tokens\":"
sc_usage_output: .asciz ",\"output_tokens\":"
sc_usage_read: .asciz ",\"cache_read_input_tokens\":"
sc_usage_write: .asciz ",\"cache_creation_input_tokens\":"
sc_close_object: .asciz "}"
sc_comma_usage: .asciz ",\"usage\":"
sc_block_start: .asciz "event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":"
sc_text_start_tail: .asciz ",\"content_block\":{\"type\":\"text\",\"text\":\"\"}}\n\n"
sc_tool_start_id: .asciz ",\"content_block\":{\"type\":\"tool_use\",\"id\":"
sc_tool_start_name: .asciz ",\"name\":"
sc_tool_start_end: .asciz ",\"input\":{}}}\n\n"
sc_block_delta: .asciz "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":"
sc_text_delta: .asciz ",\"delta\":{\"type\":\"text_delta\",\"text\":"
sc_tool_delta: .asciz ",\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":"
sc_delta_end: .asciz "}}\n\n"
sc_block_stop: .asciz "event: content_block_stop\ndata: {\"type\":\"content_block_stop\",\"index\":"
sc_event_end: .asciz "}\n\n"
sc_message_delta: .asciz "event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":"
sc_message_delta_tail: .asciz ",\"stop_sequence\":null}"
sc_message_stop: .asciz "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"
sc_error_prefix: .asciz "event: error\ndata: {\"type\":\"error\",\"error\":"

.section .bss
.balign 16
sc_state:
sc_source: .skip 8
sc_target: .skip 8
sc_started: .skip 8
sc_finished: .skip 8
sc_blocks: .skip 8
sc_text_block: .skip 8
sc_finish: .skip 8
sc_id_len: .skip 8
sc_model_len: .skip 8
sc_account: .skip AC_SIZE
sc_id: .skip 1024
sc_model: .skip 1024
sc_tools: .skip SC_TOOL_SIZE*64
sc_state_end:
sc_tool_args: .skip 64*65536
sc_input: .skip 8
sc_input_len: .skip 8
sc_out: .skip 8
sc_out_cap: .skip 8
sc_out_len: .skip 8
sc_error: .skip 8
sc_tokens: .skip 32768*JT_SIZE
sc_scratch: .skip 1025
sc_compare: .skip 512
sc_number_buf: .skip 32
.section .note.GNU-stack,"",@progbits
