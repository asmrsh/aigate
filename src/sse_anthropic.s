.include "include/aigate.inc"

# Stateful Anthropic Messages SSE -> OpenAI Chat Completion chunks.
# One handler owns the process-local state; reset once before every stream.
# Input is one complete data JSON value, excluding the SSE framing.
.section .bss
.balign 16
sa_tokens: .skip 1048576
sa_arg_tokens: .skip 1048576
sa_arguments: .skip 4194304
# Per block: open kind, mapped tool index, argument length, sealed input.
sa_blocks: .skip 4096
sa_id: .skip 1048576
sa_model: .skip 1048576
sa_enum: .skip 256
sa_account: .skip AC_SIZE
sa_body: .quad 0
sa_length: .quad 0
sa_out: .quad 0
sa_capacity: .quad 0
sa_written: .quad 0
sa_error: .quad 0
sa_state: .quad 0
sa_open_count: .quad 0
sa_next_index: .quad 0
sa_tool_count: .quad 0
sa_finish: .quad 0
sa_id_length: .quad 0
sa_model_length: .quad 0

.section .rodata
.Lsa_type: .ascii "type"
.Lsa_message: .ascii "message"
.Lsa_id_key: .ascii "id"
.Lsa_model_key: .ascii "model"
.Lsa_role: .ascii "role"
.Lsa_content: .ascii "content"
.Lsa_index: .ascii "index"
.Lsa_block: .ascii "content_block"
.Lsa_text: .ascii "text"
.Lsa_name: .ascii "name"
.Lsa_input: .ascii "input"
.Lsa_delta: .ascii "delta"
.Lsa_partial: .ascii "partial_json"
.Lsa_reason: .ascii "stop_reason"
.Lsa_sequence: .ascii "stop_sequence"
.Lsa_error_key: .ascii "error"
.Lsa_assistant: .ascii "assistant"
.Lsa_start: .ascii "message_start"
.Lsa_block_start: .ascii "content_block_start"
.Lsa_block_delta: .ascii "content_block_delta"
.Lsa_block_stop: .ascii "content_block_stop"
.Lsa_message_delta: .ascii "message_delta"
.Lsa_message_stop: .ascii "message_stop"
.Lsa_ping: .ascii "ping"
.Lsa_tool: .ascii "tool_use"
.Lsa_text_delta: .ascii "text_delta"
.Lsa_json_delta: .ascii "input_json_delta"
.Lsa_end_turn: .ascii "end_turn"
.Lsa_stop_sequence: .ascii "stop_sequence"
.Lsa_max_tokens: .ascii "max_tokens"
.Lsa_refusal: .ascii "refusal"
.Lsa_start_keys: .asciz "type","message",""
.Lsa_message_keys: .asciz "id","type","role","model","content","usage","stop_reason","stop_sequence",""
.Lsa_block_start_keys: .asciz "type","index","content_block",""
.Lsa_block_delta_keys: .asciz "type","index","delta",""
.Lsa_block_stop_keys: .asciz "type","index",""
.Lsa_text_keys: .asciz "type","text",""
.Lsa_tool_keys: .asciz "type","id","name","input",""
.Lsa_json_keys: .asciz "type","partial_json",""
.Lsa_message_delta_keys: .asciz "type","delta","usage",""
.Lsa_delta_keys: .asciz "stop_reason","stop_sequence",""
.Lsa_only_type: .asciz "type",""
.Lsa_error_keys: .asciz "type","error",""

.macro SA_OUT text
    .pushsection .rodata
.Lsa_literal\@:
    .ascii "\text"
.Lsa_literal_end\@:
    .popsection
    leaq .Lsa_literal\@(%rip), %rdi
    movq $(.Lsa_literal_end\@-.Lsa_literal\@), %rsi
    call sa_emit
.endm
.macro SA_GET object,key,length
    movq \object, %rdi
    leaq \key(%rip), %rsi
    movq $\length, %rdx
    call sa_find
.endm
.macro SA_EQ token,value,length
    movq \token, %rdi
    leaq \value(%rip), %rsi
    movq $\length, %rdx
    call sa_equals
.endm
.macro SA_CHECK object,keys
    movq \object, %rdi
    leaq \keys(%rip), %rsi
    call sa_check
    testq %rax, %rax
    js .Lsa_unsupported
.endm

.section .text
.globl sse_ant_reset
.type sse_ant_reset,@function
sse_ant_reset:
    movq $0, sa_state(%rip)
    movq $0, sa_open_count(%rip)
    movq $0, sa_next_index(%rip)
    movq $0, sa_tool_count(%rip)
    movq $0, sa_finish(%rip)
    movq $0, sa_id_length(%rip)
    movq $0, sa_model_length(%rip)
    leaq sa_account(%rip), %rdi
    movq $(AC_SIZE/8), %rcx
    xorq %rax, %rax
    rep stosq
    leaq sa_blocks(%rip), %rdi
    movq $512, %rcx
    rep stosq
    ret
.size sse_ant_reset,.-sse_ant_reset

.globl sse_ant_finished
.type sse_ant_finished,@function
sse_ant_finished:
    xorl %eax, %eax
    cmpq $2, sa_state(%rip)
    sete %al
    ret
.size sse_ant_finished,.-sse_ant_finished

# rdi=data, rsi=len, r8=out, r9=capacity -> emitted SSE bytes / 0 / error.
# -22 malformed/order/argument error; -95 unsupported semantic block;
# -28 buffer capacity. A negative return makes this stream terminal.
.globl sse_ant_event
.type sse_ant_event,@function
sse_ant_event:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $40, %rsp
    movq %rdi, sa_body(%rip)
    movq %rsi, sa_length(%rip)
    movq %r8, sa_out(%rip)
    movq %r9, sa_capacity(%rip)
    movq $0, sa_written(%rip)
    movq $0, sa_error(%rip)
    cmpq $1048576, %rsi
    ja .Lsa_invalid
    cmpq $2, sa_state(%rip)
    jae .Lsa_invalid
    leaq sa_tokens(%rip), %rdx
    movq $32768, %rcx
    call json_parse
    testq %rax, %rax
    js .Lsa_invalid
    cmpq $J_OBJECT, sa_tokens+JT_KIND(%rip)
    jne .Lsa_invalid
    SA_GET $0,.Lsa_type,4
    movq %rax, %r12
    SA_EQ %r12,.Lsa_ping,4
    testq %rax, %rax
    jnz .Lsa_ping_event
    SA_EQ %r12,.Lsa_error_key,5
    testq %rax, %rax
    jnz .Lsa_error_event
    SA_EQ %r12,.Lsa_start,13
    testq %rax, %rax
    jnz .Lsa_start_event
    cmpq $1, sa_state(%rip)
    jne .Lsa_invalid
    SA_EQ %r12,.Lsa_block_start,19
    testq %rax, %rax
    jnz .Lsa_block_start_event
    SA_EQ %r12,.Lsa_block_delta,19
    testq %rax, %rax
    jnz .Lsa_block_delta_event
    SA_EQ %r12,.Lsa_block_stop,18
    testq %rax, %rax
    jnz .Lsa_block_stop_event
    SA_EQ %r12,.Lsa_message_delta,13
    testq %rax, %rax
    jnz .Lsa_message_delta_event
    SA_EQ %r12,.Lsa_message_stop,12
    testq %rax, %rax
    jnz .Lsa_stop_event
    jmp .Lsa_unsupported

.Lsa_ping_event:
    SA_CHECK $0,.Lsa_only_type
    jmp .Lsa_done

.Lsa_error_event:
    SA_CHECK $0,.Lsa_error_keys
    SA_GET $0,.Lsa_error_key,5
    movq %rax, %r12
    movq %rax, %rdi
    call sa_kind
    cmpq $J_OBJECT, %rax
    jne .Lsa_invalid
    SA_GET %r12,.Lsa_type,4
    movq %rax, %rdi
    call sa_kind
    cmpq $J_STRING, %rax
    jne .Lsa_invalid
    SA_GET %r12,.Lsa_message,7
    movq %rax, %rdi
    call sa_kind
    cmpq $J_STRING, %rax
    jne .Lsa_invalid
    SA_OUT "data: {\"error\":"
    movq %r12, %rdi
    call sa_raw
    SA_OUT "}\n\ndata: [DONE]\n\n"
    movq $2, sa_state(%rip)
    jmp .Lsa_done

.Lsa_start_event:
    cmpq $0, sa_state(%rip)
    jne .Lsa_invalid
    SA_CHECK $0,.Lsa_start_keys
    SA_GET $0,.Lsa_message,7
    movq %rax, %r12
    SA_CHECK %r12,.Lsa_message_keys
    SA_GET %r12,.Lsa_type,4
    SA_EQ %rax,.Lsa_message,7
    testq %rax, %rax
    jz .Lsa_invalid
    SA_GET %r12,.Lsa_role,4
    SA_EQ %rax,.Lsa_assistant,9
    testq %rax, %rax
    jz .Lsa_unsupported
    SA_GET %r12,.Lsa_content,7
    movq %rax, %r13
    movq %rax, %rdi
    call sa_kind
    cmpq $J_ARRAY, %rax
    jne .Lsa_invalid
    movq %r13, %rdi
    call sa_next
    incq %r13
    cmpq %r13, %rax
    jne .Lsa_unsupported
    SA_GET %r12,.Lsa_reason,11
    movq %rax, %rdi
    call sa_kind
    cmpq $-1, %rax
    je .Lsa_start_sequence
    cmpq $J_NULL, %rax
    jne .Lsa_unsupported
.Lsa_start_sequence:
    SA_GET %r12,.Lsa_sequence,13
    movq %rax, %rdi
    call sa_kind
    cmpq $-1, %rax
    je .Lsa_start_strings
    cmpq $J_NULL, %rax
    jne .Lsa_unsupported
.Lsa_start_strings:
    SA_GET %r12,.Lsa_id_key,2
    movq %rax, %rdi
    leaq sa_id(%rip), %rsi
    call sa_save_string
    testq %rax, %rax
    js .Lsa_invalid
    movq %rax, sa_id_length(%rip)
    SA_GET %r12,.Lsa_model_key,5
    movq %rax, %rdi
    leaq sa_model(%rip), %rsi
    call sa_save_string
    testq %rax, %rax
    js .Lsa_invalid
    movq %rax, sa_model_length(%rip)
    call sa_usage
    testq %rax, %rax
    js .Lsa_invalid
    movq $1, sa_state(%rip)
    call sa_header
    SA_OUT "\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"content\":\"\"},\"finish_reason\":null}]}\n\n"
    jmp .Lsa_done

.Lsa_block_start_event:
    SA_CHECK $0,.Lsa_block_start_keys
    cmpq $0, sa_finish(%rip)
    jne .Lsa_invalid
    call sa_index
    testq %rax, %rax
    js .Lsa_invalid
    cmpq sa_next_index(%rip), %rax
    jne .Lsa_invalid
    movq %rdx, %rbx
    incq sa_open_count(%rip)
    incq sa_next_index(%rip)
    SA_GET $0,.Lsa_block,13
    movq %rax, %r12
    SA_GET %r12,.Lsa_type,4
    movq %rax, %r13
    SA_EQ %r13,.Lsa_text,4
    testq %rax, %rax
    jnz .Lsa_text_start
    SA_EQ %r13,.Lsa_tool,8
    testq %rax, %rax
    jz .Lsa_unsupported
    SA_CHECK %r12,.Lsa_tool_keys
    cmpq $64, sa_tool_count(%rip)
    jae .Lsa_unsupported
    movq $2, 0(%rbx)
    movq sa_tool_count(%rip), %rax
    movq %rax, 8(%rbx)
    movq $0, 16(%rbx)
    movq $0, 24(%rbx)
    SA_GET %r12,.Lsa_input,5
    movq %rax, %r13
    movq %rax, %rdi
    call sa_kind
    cmpq $J_OBJECT, %rax
    jne .Lsa_invalid
    movq %r13, %rdi
    call sa_next
    leaq 1(%r13), %rdx
    cmpq %rdx, %rax
    je .Lsa_tool_start_empty
    movq $1, 24(%rbx)
.Lsa_tool_start_empty:
    call sa_header
    SA_OUT "\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":"
    movq sa_tool_count(%rip), %rdi
    call sa_uint
    SA_OUT ",\"id\":"
    SA_GET %r12,.Lsa_id_key,2
    movq %rax, %rdi
    call sa_string
    SA_OUT ",\"type\":\"function\",\"function\":{\"name\":"
    SA_GET %r12,.Lsa_name,4
    movq %rax, %rdi
    call sa_string
    SA_OUT ",\"arguments\":"
    cmpq $0, 24(%rbx)
    je .Lsa_tool_empty_arguments
    movq %r13, %rdi
    call sa_quote_raw
    jmp .Lsa_tool_start_end
.Lsa_tool_empty_arguments:
    SA_OUT "\"\""
.Lsa_tool_start_end:
    SA_OUT "}}]},\"finish_reason\":null}]}\n\n"
    incq sa_tool_count(%rip)
    jmp .Lsa_done
.Lsa_text_start:
    SA_CHECK %r12,.Lsa_text_keys
    movq $1, 0(%rbx)
    SA_GET %r12,.Lsa_text,4
    movq %rax, %r14
    movq %rax, %rdi
    call sa_kind
    cmpq $J_STRING, %rax
    jne .Lsa_invalid
    movq %r14, %rdi
    call sa_text_frame
    jmp .Lsa_done

.Lsa_block_delta_event:
    SA_CHECK $0,.Lsa_block_delta_keys
    cmpq $0, sa_finish(%rip)
    jne .Lsa_invalid
    call sa_index
    testq %rax, %rax
    js .Lsa_invalid
    movq %rdx, %rbx
    cmpq $0, 0(%rbx)
    je .Lsa_invalid
    SA_GET $0,.Lsa_delta,5
    movq %rax, %r12
    SA_GET %r12,.Lsa_type,4
    movq %rax, %r13
    SA_EQ %r13,.Lsa_text_delta,10
    testq %rax, %rax
    jnz .Lsa_text_delta_event
    SA_EQ %r13,.Lsa_json_delta,16
    testq %rax, %rax
    jz .Lsa_unsupported
    cmpq $2, 0(%rbx)
    jne .Lsa_invalid
    cmpq $0, 24(%rbx)
    jne .Lsa_invalid
    SA_CHECK %r12,.Lsa_json_keys
    SA_GET %r12,.Lsa_partial,12
    movq %rax, %r14
    testq %rax, %rax
    js .Lsa_invalid
    shlq $5, %rax
    leaq sa_tokens(%rip), %rsi
    addq %rax, %rsi
    movq sa_body(%rip), %rdi
    movq 8(%rbx), %rdx
    shlq $16, %rdx
    leaq sa_arguments(%rip), %rcx
    addq %rcx, %rdx
    movq 16(%rbx), %rax
    addq %rax, %rdx
    movq $65536, %rcx
    subq %rax, %rcx
    call json_string
    cmpq $-2, %rax
    je .Lsa_capacity_error
    testq %rax, %rax
    js .Lsa_invalid
    addq %rax, 16(%rbx)
    call sa_tool_delta_header
    movq %r14, %rdi
    call sa_string
    call sa_tool_delta_end
    jmp .Lsa_done
.Lsa_text_delta_event:
    cmpq $1, 0(%rbx)
    jne .Lsa_invalid
    SA_CHECK %r12,.Lsa_text_keys
    SA_GET %r12,.Lsa_text,4
    movq %rax, %rdi
    call sa_text_frame
    jmp .Lsa_done

.Lsa_block_stop_event:
    SA_CHECK $0,.Lsa_block_stop_keys
    cmpq $0, sa_finish(%rip)
    jne .Lsa_invalid
    call sa_index
    testq %rax, %rax
    js .Lsa_invalid
    movq %rdx, %rbx
    cmpq $0, 0(%rbx)
    je .Lsa_invalid
    cmpq $2, 0(%rbx)
    jne .Lsa_block_closed
    cmpq $0, 24(%rbx)
    jne .Lsa_block_closed
    cmpq $0, 16(%rbx)
    jne .Lsa_validate_arguments
    call sa_tool_delta_header
    SA_OUT "\"{}\""
    call sa_tool_delta_end
    jmp .Lsa_block_closed
.Lsa_validate_arguments:
    movq 8(%rbx), %rdi
    shlq $16, %rdi
    leaq sa_arguments(%rip), %rax
    addq %rax, %rdi
    movq 16(%rbx), %rsi
    leaq sa_arg_tokens(%rip), %rdx
    movq $32768, %rcx
    call json_parse
    testq %rax, %rax
    js .Lsa_invalid
    cmpq $J_OBJECT, sa_arg_tokens+JT_KIND(%rip)
    jne .Lsa_invalid
.Lsa_block_closed:
    movq $0, 0(%rbx)
    decq sa_open_count(%rip)
    jmp .Lsa_done

.Lsa_message_delta_event:
    SA_CHECK $0,.Lsa_message_delta_keys
    cmpq $0, sa_open_count(%rip)
    jne .Lsa_invalid
    SA_GET $0,.Lsa_delta,5
    movq %rax, %r12
    SA_CHECK %r12,.Lsa_delta_keys
    SA_GET %r12,.Lsa_sequence,13
    movq %rax, %rdi
    call sa_kind
    cmpq $-1, %rax
    je .Lsa_delta_reason
    cmpq $J_NULL, %rax
    je .Lsa_delta_reason
    cmpq $J_STRING, %rax
    jne .Lsa_invalid
.Lsa_delta_reason:
    SA_GET %r12,.Lsa_reason,11
    movq %rax, %r13
    movq %rax, %rdi
    call sa_kind
    cmpq $-1, %rax
    je .Lsa_delta_usage
    cmpq $J_NULL, %rax
    je .Lsa_delta_usage
    cmpq $0, sa_finish(%rip)
    jne .Lsa_invalid
    SA_EQ %r13,.Lsa_end_turn,8
    testq %rax, %rax
    jnz .Lsa_reason_stop
    SA_EQ %r13,.Lsa_stop_sequence,13
    testq %rax, %rax
    jnz .Lsa_reason_stop
    SA_EQ %r13,.Lsa_max_tokens,10
    testq %rax, %rax
    jnz .Lsa_reason_length
    SA_EQ %r13,.Lsa_tool,8
    testq %rax, %rax
    jnz .Lsa_reason_tool
    SA_EQ %r13,.Lsa_refusal,7
    testq %rax, %rax
    jnz .Lsa_reason_filter
    jmp .Lsa_unsupported
.Lsa_reason_stop:
    movq $1, sa_finish(%rip)
    jmp .Lsa_delta_usage
.Lsa_reason_length:
    movq $2, sa_finish(%rip)
    jmp .Lsa_delta_usage
.Lsa_reason_tool:
    cmpq $0, sa_tool_count(%rip)
    je .Lsa_invalid
    movq $3, sa_finish(%rip)
    jmp .Lsa_delta_usage
.Lsa_reason_filter:
    movq $4, sa_finish(%rip)
.Lsa_delta_usage:
    call sa_usage
    testq %rax, %rax
    js .Lsa_invalid
    jmp .Lsa_done

.Lsa_stop_event:
    SA_CHECK $0,.Lsa_only_type
    cmpq $0, sa_open_count(%rip)
    jne .Lsa_invalid
    cmpq $0, sa_finish(%rip)
    je .Lsa_invalid
    call sa_header
    SA_OUT "\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":"
    cmpq $2, sa_finish(%rip)
    je .Lsa_finish_length
    cmpq $3, sa_finish(%rip)
    je .Lsa_finish_tools
    cmpq $4, sa_finish(%rip)
    je .Lsa_finish_filter
    SA_OUT "\"stop\""
    jmp .Lsa_finish_end
.Lsa_finish_length:
    SA_OUT "\"length\""
    jmp .Lsa_finish_end
.Lsa_finish_tools:
    SA_OUT "\"tool_calls\""
    jmp .Lsa_finish_end
.Lsa_finish_filter:
    SA_OUT "\"content_filter\""
.Lsa_finish_end:
    SA_OUT "}]}\n\n"
    cmpq $0, sa_account+AC_USAGE_KNOWN(%rip)
    je .Lsa_final_done
    movq sa_account+AC_INPUT(%rip), %r12
    addq sa_account+AC_CACHE_READ(%rip), %r12
    jc .Lsa_invalid
    addq sa_account+AC_CACHE_WRITE(%rip), %r12
    jc .Lsa_invalid
    movq %r12, %r13
    addq sa_account+AC_OUTPUT(%rip), %r13
    jc .Lsa_invalid
    call sa_header
    SA_OUT "\"choices\":[],\"usage\":{\"prompt_tokens\":"
    movq %r12, %rdi
    call sa_uint
    SA_OUT ",\"completion_tokens\":"
    movq sa_account+AC_OUTPUT(%rip), %rdi
    call sa_uint
    SA_OUT ",\"total_tokens\":"
    movq %r13, %rdi
    call sa_uint
    SA_OUT ",\"prompt_tokens_details\":{\"cached_tokens\":"
    movq sa_account+AC_CACHE_READ(%rip), %rdi
    call sa_uint
    SA_OUT "}}}\n\n"
.Lsa_final_done:
    SA_OUT "data: [DONE]\n\n"
    movq $2, sa_state(%rip)
    jmp .Lsa_done

.Lsa_capacity_error:
    movq $-28, sa_error(%rip)
    jmp .Lsa_done
.Lsa_invalid:
    movq $-22, sa_error(%rip)
    jmp .Lsa_done
.Lsa_unsupported:
    movq $-95, sa_error(%rip)
.Lsa_done:
    movq sa_error(%rip), %rax
    testq %rax, %rax
    jz .Lsa_return_length
    movq $3, sa_state(%rip)
    jmp .Lsa_return
.Lsa_return_length:
    movq sa_written(%rip), %rax
.Lsa_return:
    addq $40, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size sse_ant_event,.-sse_ant_event

.type sa_usage,@function
sa_usage:
    movq sa_body(%rip), %rdi
    movq sa_length(%rip), %rsi
    movq $PROTO_ANTHROPIC, %rdx
    leaq sa_account(%rip), %rcx
    jmp usage_extract
.size sa_usage,.-sa_usage

.type sa_emit,@function
sa_emit:
    cmpq $0, sa_error(%rip)
    jne .Lsa_emit_return_error
    movq sa_written(%rip), %rax
    movq sa_capacity(%rip), %rdx
    subq %rax, %rdx
    cmpq %rsi, %rdx
    jb .Lsa_emit_full
    movq %rdi, %r10
    movq sa_out(%rip), %rdi
    addq %rax, %rdi
    addq %rsi, sa_written(%rip)
    movq %rsi, %rcx
    movq %r10, %rsi
    rep movsb
    xorq %rax, %rax
    ret
.Lsa_emit_full:
    movq $-28, sa_error(%rip)
.Lsa_emit_return_error:
    movq sa_error(%rip), %rax
    ret
.size sa_emit,.-sa_emit

.type sa_find,@function
sa_find:
    movq %rdx, %r8
    movq %rsi, %rcx
    movq %rdi, %rdx
    movq sa_body(%rip), %rdi
    leaq sa_tokens(%rip), %rsi
    jmp json_find
.size sa_find,.-sa_find

.type sa_kind,@function
sa_kind:
    movq $-1, %rax
    testq %rdi, %rdi
    js .Lsa_kind_done
    shlq $5, %rdi
    leaq sa_tokens(%rip), %rax
    movq JT_KIND(%rax,%rdi), %rax
.Lsa_kind_done:
    ret
.size sa_kind,.-sa_kind

.type sa_next,@function
sa_next:
    shlq $5, %rdi
    leaq sa_tokens(%rip), %rax
    movq JT_NEXT(%rax,%rdi), %rax
    ret
.size sa_next,.-sa_next

.type sa_equals,@function
sa_equals:
    pushq %rbx
    pushq %r12
    subq $8, %rsp
    movq %rsi, %rbx
    movq %rdx, %r12
    testq %rdi, %rdi
    js .Lsa_eq_no
    shlq $5, %rdi
    leaq sa_tokens(%rip), %rsi
    addq %rdi, %rsi
    movq sa_body(%rip), %rdi
    leaq sa_enum(%rip), %rdx
    movq $256, %rcx
    call json_string
    cmpq %r12, %rax
    jne .Lsa_eq_no
    leaq sa_enum(%rip), %rdi
    movq %rbx, %rsi
    movq %r12, %rcx
    repe cmpsb
    jne .Lsa_eq_no
    movq $1, %rax
    jmp .Lsa_eq_done
.Lsa_eq_no:
    xorq %rax, %rax
.Lsa_eq_done:
    addq $8, %rsp
    popq %r12
    popq %rbx
    ret
.size sa_equals,.-sa_equals

# Reject unrecognized or duplicate direct members before remapping an object.
.type sa_check,@function
sa_check:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    subq $8, %rsp
    movq %rdi, 0(%rsp)
    movq %rsi, %r13
    movq %rdi, %rbx
    testq %rdi, %rdi
    js .Lsa_keys_bad
    shlq $5, %rdi
    leaq sa_tokens(%rip), %r12
    cmpq $J_OBJECT, JT_KIND(%r12,%rdi)
    jne .Lsa_keys_bad
    movq JT_NEXT(%r12,%rdi), %r14
    incq %rbx
.Lsa_keys_next:
    cmpq %r14, %rbx
    jae .Lsa_keys_ok
    movq %r13, %rsi
.Lsa_keys_scan:
    cmpb $0, (%rsi)
    je .Lsa_keys_bad
    xorq %rdx, %rdx
.Lsa_keys_len:
    cmpb $0, (%rsi,%rdx)
    je .Lsa_keys_compare
    incq %rdx
    jmp .Lsa_keys_len
.Lsa_keys_compare:
    pushq %rsi
    pushq %rdx
    movq %rbx, %rdi
    call sa_equals
    popq %rdx
    popq %rsi
    testq %rax, %rax
    jnz .Lsa_keys_match
    leaq 1(%rsi,%rdx), %rsi
    jmp .Lsa_keys_scan
.Lsa_keys_match:
    movq 0(%rsp), %rdi
    call sa_find
    leaq 1(%rbx), %rdx
    cmpq %rdx, %rax
    jne .Lsa_keys_bad
    shlq $5, %rdx
    movq JT_NEXT(%r12,%rdx), %rbx
    jmp .Lsa_keys_next
.Lsa_keys_ok:
    xorq %rax, %rax
    jmp .Lsa_keys_done
.Lsa_keys_bad:
    movq $-95, %rax
.Lsa_keys_done:
    addq $8, %rsp
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    ret
.size sa_check,.-sa_check

.type sa_index,@function
sa_index:
    subq $8, %rsp
    SA_GET $0,.Lsa_index,5
    testq %rax, %rax
    js .Lsa_index_bad
    shlq $5, %rax
    leaq sa_tokens(%rip), %rsi
    addq %rax, %rsi
    movq sa_body(%rip), %rdi
    call json_u64
    testq %rdx, %rdx
    js .Lsa_index_bad
    cmpq $128, %rax
    jae .Lsa_index_bad
    movq %rax, %rdx
    shlq $5, %rdx
    leaq sa_blocks(%rip), %rcx
    addq %rcx, %rdx
    jmp .Lsa_index_done
.Lsa_index_bad:
    movq $-22, %rax
.Lsa_index_done:
    addq $8, %rsp
    ret
.size sa_index,.-sa_index

.type sa_raw,@function
sa_raw:
    testq %rdi, %rdi
    js .Lsa_raw_bad
    shlq $5, %rdi
    leaq sa_tokens(%rip), %rax
    addq %rdi, %rax
    movq JT_START(%rax), %rdx
    movq JT_END(%rax), %rsi
    subq %rdx, %rsi
    movq sa_body(%rip), %rdi
    addq %rdx, %rdi
    jmp sa_emit
.Lsa_raw_bad:
    movq $-22, sa_error(%rip)
    movq $-22, %rax
    ret
.size sa_raw,.-sa_raw

.type sa_string,@function
sa_string:
    testq %rdi, %rdi
    js .Lsa_string_bad
    movq %rdi, %rax
    shlq $5, %rax
    leaq sa_tokens(%rip), %rdx
    cmpq $J_STRING, JT_KIND(%rdx,%rax)
    jne .Lsa_string_bad
    jmp sa_raw
.Lsa_string_bad:
    movq $-22, sa_error(%rip)
    movq $-22, %rax
    ret
.size sa_string,.-sa_string

# rdi=token, rsi=1 MiB destination -> raw quoted string length.
.type sa_save_string,@function
sa_save_string:
    testq %rdi, %rdi
    js .Lsa_save_bad
    shlq $5, %rdi
    leaq sa_tokens(%rip), %rax
    addq %rdi, %rax
    cmpq $J_STRING, JT_KIND(%rax)
    jne .Lsa_save_bad
    movq JT_START(%rax), %rdx
    movq JT_END(%rax), %rax
    subq %rdx, %rax
    cmpq $1048576, %rax
    ja .Lsa_save_bad
    movq %rsi, %rdi
    movq sa_body(%rip), %rsi
    addq %rdx, %rsi
    movq %rax, %rcx
    rep movsb
    ret
.Lsa_save_bad:
    movq $-22, %rax
    ret
.size sa_save_string,.-sa_save_string

.type sa_quote_raw,@function
sa_quote_raw:
    cmpq $0, sa_error(%rip)
    jne .Lsa_quote_existing
    shlq $5, %rdi
    leaq sa_tokens(%rip), %rax
    addq %rdi, %rax
    movq JT_START(%rax), %rdx
    movq JT_END(%rax), %rsi
    subq %rdx, %rsi
    movq sa_body(%rip), %rdi
    addq %rdx, %rdi
    movq sa_written(%rip), %rax
    movq sa_out(%rip), %rdx
    addq %rax, %rdx
    movq sa_capacity(%rip), %rcx
    subq %rax, %rcx
    subq $8, %rsp
    call json_escape
    addq $8, %rsp
    testq %rax, %rax
    js .Lsa_quote_full
    addq %rax, sa_written(%rip)
    ret
.Lsa_quote_full:
    movq $-28, sa_error(%rip)
.Lsa_quote_existing:
    movq sa_error(%rip), %rax
    ret
.size sa_quote_raw,.-sa_quote_raw

.type sa_uint,@function
sa_uint:
    subq $40, %rsp
    movq %rdi, %rax
    leaq 32(%rsp), %r8
    movq %r8, %r9
    movq $10, %r10
.Lsa_uint_loop:
    xorq %rdx, %rdx
    divq %r10
    addb $48, %dl
    decq %r8
    movb %dl, (%r8)
    testq %rax, %rax
    jnz .Lsa_uint_loop
    movq %r8, %rdi
    movq %r9, %rsi
    subq %r8, %rsi
    call sa_emit
    addq $40, %rsp
    ret
.size sa_uint,.-sa_uint

.type sa_header,@function
sa_header:
    subq $8, %rsp
    SA_OUT "data: {\"id\":"
    leaq sa_id(%rip), %rdi
    movq sa_id_length(%rip), %rsi
    call sa_emit
    SA_OUT ",\"object\":\"chat.completion.chunk\",\"created\":0,\"model\":"
    leaq sa_model(%rip), %rdi
    movq sa_model_length(%rip), %rsi
    call sa_emit
    SA_OUT ","
    addq $8, %rsp
    ret
.size sa_header,.-sa_header

.type sa_text_frame,@function
sa_text_frame:
    pushq %rbx
    movq %rdi, %rbx
    call sa_header
    SA_OUT "\"choices\":[{\"index\":0,\"delta\":{\"content\":"
    movq %rbx, %rdi
    call sa_string
    SA_OUT "},\"finish_reason\":null}]}\n\n"
    popq %rbx
    ret
.size sa_text_frame,.-sa_text_frame

.type sa_tool_delta_header,@function
sa_tool_delta_header:
    subq $8, %rsp
    call sa_header
    SA_OUT "\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":"
    movq 8(%rbx), %rdi
    call sa_uint
    SA_OUT ",\"function\":{\"arguments\":"
    addq $8, %rsp
    ret
.size sa_tool_delta_header,.-sa_tool_delta_header

.type sa_tool_delta_end,@function
sa_tool_delta_end:
    subq $8, %rsp
    SA_OUT "}}]},\"finish_reason\":null}]}\n\n"
    addq $8, %rsp
    ret
.size sa_tool_delta_end,.-sa_tool_delta_end

.section .note.GNU-stack,"",@progbits
