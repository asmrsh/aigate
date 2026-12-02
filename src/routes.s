.include "include/aigate.inc"
.include "include/config.inc"
.include "include/http.inc"
.section .text
.globl gateway_handle
.type gateway_handle,@function
gateway_handle:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    movq %rdi, %r12
    leaq route_req(%rip), %rbx
    movq %rbx, %rdi
    xorl %eax, %eax
    movl $RQ_SIZE/8, %ecx
    rep stosq
    leaq route_ac(%rip), %rdi
    movl $AC_SIZE/8, %ecx
    rep stosq
    movq $0, route_native(%rip)
    movq $0, route_gemini_ingress(%rip)
    movq $0, route_price_known(%rip)
    movq $-1, route_model_index(%rip)
    movq $-1, route_model_token(%rip)
    movb $0, route_model_name(%rip)
    movq %r12, %rdi
    movq %rbx, %rsi
    call http_receive
    testq %rax, %rax
    js .Lroute_receive_error
    movq RQ_PATH(%rbx), %rdi
    leaq path_health(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lroute_health
    movq RQ_PATH(%rbx), %rdi
    leaq path_admin_prefix(%rip), %rsi
    call a_prefix
    testq %rax, %rax
    jns .Lroute_admin
    cmpq $0, RQ_AUTH(%rbx)
    je .Lroute_unauthorized
    movq RQ_PATH(%rbx), %rdi
    leaq path_usage(%rip), %rsi
    call a_equal
    movq RQ_AUTH(%rbx), %rdi
    movq RQ_AUTH_LEN(%rbx), %rsi
    testq %rax, %rax
    jne .Lroute_identify
    call store_auth
    jmp .Lroute_authenticated
.Lroute_identify:
    call store_identify
.Lroute_authenticated:
    cmpq $-13, %rax
    je .Lroute_unauthorized
    cmpq $-122, %rax
    je .Lroute_no_credit
    cmpq $-11, %rax
    je .Lroute_ratelimit
    testq %rax, %rax
    js .Lroute_storage
    movq %rax, route_ac+AC_KEY_ID(%rip)
    leaq route_ac+AC_REQUEST_ID(%rip), %rdi
    call a_random_id
    testq %rax, %rax
    js .Lroute_storage
    movq RQ_PATH(%rbx), %rdi
    leaq path_usage(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lroute_usage
    movq RQ_PATH(%rbx), %rdi
    leaq path_models(%rip), %rsi
    call a_equal
    testq %rax, %rax
    je .Lroute_prepare
    movq RQ_METHOD(%rbx), %rdi
    leaq method_get(%rip), %rsi
    call a_equal
    testq %rax, %rax
    je .Lroute_prepare
    call route_models
    jmp .Lroute_json_ok
.Lroute_prepare:
    movq cfg_default(%rip), %rax
    movq %rax, route_up_index(%rip)
    movq RQ_PATH(%rbx), %rdi
    leaq path_passthrough(%rip), %rsi
    call a_prefix
    testq %rax, %rax
    js .Lroute_json_body
    movq route_ac+AC_KEY_ID(%rip), %rdi
    call store_permissions
    testq %rax, %rax
    js .Lroute_storage
    testq $1, %rax
    je .Lroute_forbidden
    movq RQ_PATH(%rbx), %rsi
    addq $3, %rsi
    leaq route_provider_name(%rip), %rdi
    xorl %ecx, %ecx
.Lroute_provider_copy:
    movb (%rsi,%rcx), %al
    testb %al, %al
    je .Lroute_notfound
    cmpb $47, %al
    je .Lroute_provider_done
    cmpq $31, %rcx
    jae .Lroute_badrequest
    movb %al, (%rdi,%rcx)
    incq %rcx
    jmp .Lroute_provider_copy
.Lroute_provider_done:
    movb $0, (%rdi,%rcx)
    leaq (%rsi,%rcx), %r14
    movq %r14, RQ_FORWARD_PATH(%rbx)
    call config_find_up
    testq %rax, %rax
    js .Lroute_notfound
    movq %rax, route_up_index(%rip)
    movq $1, route_native(%rip)
    jmp .Lroute_select
.Lroute_json_body:
    call route_parse_gemini_path
    testq %rax, %rax
    js .Lroute_badrequest
    jne .Lroute_inspect_gemini
    call route_standard_allowed
    testq %rax, %rax
    jne .Lroute_inspect_body
    movq route_ac+AC_KEY_ID(%rip), %rdi
    call store_permissions
    testq %rax, %rax
    js .Lroute_storage
    testq $1, %rax
    je .Lroute_forbidden
    movq $1, route_native(%rip)
    jmp .Lroute_select
.Lroute_inspect_gemini:
    cmpq $0, RQ_BODY_LEN(%rbx)
    je .Lroute_badrequest
    movq RQ_CONTENT_TYPE(%rbx), %rdi
    testq %rdi, %rdi
    je .Lroute_badrequest
    leaq type_json(%rip), %rsi
    call a_prefix
    testq %rax, %rax
    js .Lroute_badrequest
    cmpq $1048576, RQ_BODY_LEN(%rbx)
    ja .Lroute_too_large
    call route_parse_json
    testq %rax, %rax
    js .Lroute_badrequest
    leaq field_model(%rip), %rdi
    call route_find
    testq %rax, %rax
    jns .Lroute_badrequest
    leaq field_stream(%rip), %rdi
    call route_find
    testq %rax, %rax
    jns .Lroute_badrequest
    jmp .Lroute_find_alias
.Lroute_inspect_body:
    cmpq $0, RQ_BODY_LEN(%rbx)
    je .Lroute_select
    movq RQ_CONTENT_TYPE(%rbx), %rdi
    testq %rdi, %rdi
    je .Lroute_select
    leaq type_json(%rip), %rsi
    call a_prefix
    testq %rax, %rax
    js .Lroute_select
    cmpq $1048576, RQ_BODY_LEN(%rbx)
    ja .Lroute_too_large
    call route_parse_json
    testq %rax, %rax
    js .Lroute_badrequest
    leaq field_stream(%rip), %rdi
    call route_find
    testq %rax, %rax
    js .Lroute_find_model
    shlq $5, %rax
    leaq route_tokens(%rip), %rsi
    movq (%rsi,%rax), %rdx
    cmpq $J_TRUE, %rdx
    je .Lroute_set_stream
    cmpq $J_FALSE, %rdx
    jne .Lroute_badrequest
    jmp .Lroute_find_model
.Lroute_set_stream:
    movq $1, RQ_STREAM(%rbx)
.Lroute_find_model:
    leaq field_model(%rip), %rdi
    call route_find
    testq %rax, %rax
    js .Lroute_select
    movq %rax, route_model_token(%rip)
    shlq $5, %rax
    leaq route_tokens(%rip), %rsi
    addq %rax, %rsi
    movq RQ_BODY(%rbx), %rdi
    leaq route_model_name(%rip), %rdx
    movl $255, %ecx
    call json_string
    testq %rax, %rax
    js .Lroute_badrequest
    leaq route_model_name(%rip), %rdi
    movb $0, (%rdi,%rax)
    movq %rax, %r14
    call a_strlen
    cmpq %r14, %rax
    jne .Lroute_badrequest
.Lroute_find_alias:
    xorl %r13d, %r13d
    leaq cfg_models(%rip), %r14
.Lroute_model_loop:
    cmpq cfg_model_count(%rip), %r13
    jae .Lroute_select
    leaq route_model_name(%rip), %rdi
    movq %r14, %rsi
    call a_equal
    testq %rax, %rax
    jne .Lroute_model_found
    incq %r13
    addq $MD_SIZE, %r14
    jmp .Lroute_model_loop
.Lroute_model_found:
    movq %r13, route_model_index(%rip)
    cmpq $0, route_native(%rip)
    jne .Lroute_model_rewrite
    movq MD_UP(%r14), %rax
    movq %rax, route_up_index(%rip)
.Lroute_model_rewrite:
    cmpq $0, route_gemini_ingress(%rip)
    jne .Lroute_select
    call route_rewrite_model
    testq %rax, %rax
    js .Lroute_badrequest
.Lroute_select:
    movq route_ac+AC_KEY_ID(%rip), %rdi
    cmpq $0, route_native(%rip)
    jne .Lroute_check_native_policy
    leaq route_model_name(%rip), %rsi
    call store_check_model
    cmpq $-13, %rax
    je .Lroute_forbidden
    testq %rax, %rax
    js .Lroute_storage
    jmp .Lroute_policy_ready
.Lroute_check_native_policy:
    call store_models_restricted
    testq %rax, %rax
    js .Lroute_storage
    jne .Lroute_forbidden
.Lroute_policy_ready:
    movq RQ_BODY(%rbx), %rax
    movq %rax, route_orig_body(%rip)
    movq RQ_BODY_LEN(%rbx), %rax
    movq %rax, route_orig_len(%rip)
    movq RQ_FORWARD_PATH(%rbx), %rax
    movq %rax, route_orig_path(%rip)
    movq $0, route_attempts(%rip)
    call route_detect_source
    movq %rax, RQ_SOURCE(%rbx)
.Lroute_attempt:
    movq route_orig_path(%rip), %rax
    movq %rax, RQ_FORWARD_PATH(%rbx)
    incq route_attempts(%rip)
    cmpq $MAX_UPSTREAMS, route_attempts(%rip)
    ja .Lroute_upstream_error
    movq route_up_index(%rip), %rax
    movq %rax, %r14
    incq %rax
    movq %rax, route_ac+AC_PROVIDER(%rip)
    shlq $9, %r14
    leaq cfg_upstreams(%rip), %r13
    addq %r14, %r13
    movq UP_PROTO(%r13), %rax
    movq %rax, RQ_TARGET(%rbx)
    cmpq $PROTO_OPENAI, %rax
    jne .Lroute_target_selected
    cmpq $PROTO_RESPONSES, RQ_SOURCE(%rbx)
    jne .Lroute_target_selected
    movq $PROTO_RESPONSES, RQ_TARGET(%rbx)
.Lroute_target_selected:
    movq $0, RQ_CONVERT(%rbx)
    leaq UP_RATES(%r13), %rsi
    movq UP_PRICE_KNOWN(%r13), %rax
    movq %rax, route_price_known(%rip)
    cmpq $1, route_attempts(%rip)
    jne .Lroute_rates_ready
    movq route_model_index(%rip), %rax
    testq %rax, %rax
    js .Lroute_rates_ready
    shlq $8, %rax
    leaq cfg_models+MD_RATES(%rip), %rsi
    addq %rax, %rsi
    movq $1, route_price_known(%rip)
.Lroute_rates_ready:
    leaq route_ac+AC_INPUT_RATE(%rip), %rdi
    movl $40, %edx
    call a_copy
    movq route_orig_body(%rip), %rax
    movq %rax, route_out_body(%rip)
    movq route_orig_len(%rip), %rax
    movq %rax, route_out_len(%rip)
    cmpq $0, route_native(%rip)
    jne .Lroute_proxy
    cmpq $0, RQ_SOURCE(%rbx)
    je .Lroute_proxy
    cmpq $0, route_gemini_ingress(%rip)
    je .Lroute_compare_protocols
    cmpq $PROTO_GEMINI, RQ_TARGET(%rbx)
    jne .Lroute_compare_protocols
    call route_gemini_path
    testq %rax, %rax
    js .Lroute_badrequest
    movq %rax, RQ_FORWARD_PATH(%rbx)
    jmp .Lroute_proxy
.Lroute_compare_protocols:
    movq RQ_SOURCE(%rbx), %rax
    cmpq RQ_TARGET(%rbx), %rax
    je .Lroute_proxy
    cmpq $PROTO_RESPONSES, %rax
    jne .Lroute_convert
    cmpq $PROTO_OPENAI, RQ_TARGET(%rbx)
    jne .Lroute_convert
    movq $PROTO_RESPONSES, RQ_TARGET(%rbx)
    jmp .Lroute_proxy
.Lroute_convert:
    cmpq $0, RQ_STREAM(%rbx)
    je .Lroute_convert_request
    cmpq $PROTO_OPENAI, RQ_SOURCE(%rbx)
    jne .Lroute_stream_from_anthropic
    cmpq $PROTO_ANTHROPIC, RQ_TARGET(%rbx)
    jne .Lroute_unsupported
    jmp .Lroute_convert_request
.Lroute_stream_from_anthropic:
    cmpq $PROTO_ANTHROPIC, RQ_SOURCE(%rbx)
    jne .Lroute_unsupported
    cmpq $PROTO_OPENAI, RQ_TARGET(%rbx)
    jne .Lroute_unsupported
.Lroute_convert_request:
    cmpq $0, route_gemini_ingress(%rip)
    je .Lroute_conversion_input
    call route_gemini_conversion_body
    testq %rax, %rax
    js .Lroute_badrequest
    movq %rax, route_out_len(%rip)
    leaq route_rewritten(%rip), %rax
    movq %rax, route_out_body(%rip)
.Lroute_conversion_input:
    movq route_out_body(%rip), %rdi
    movq route_out_len(%rip), %rsi
    movq RQ_SOURCE(%rbx), %rdx
    movq RQ_TARGET(%rbx), %rcx
    leaq route_converted(%rip), %r8
    movl $1048576, %r9d
    call proto_request
    testq %rax, %rax
    js .Lroute_unsupported
    movq %rax, route_out_len(%rip)
    leaq route_converted(%rip), %rax
    movq %rax, route_out_body(%rip)
    movq $1, RQ_CONVERT(%rbx)
    movq RQ_TARGET(%rbx), %rax
    cmpq $PROTO_OPENAI, %rax
    je .Lroute_target_openai
    cmpq $PROTO_ANTHROPIC, %rax
    je .Lroute_target_anthropic
    cmpq $PROTO_RESPONSES, %rax
    je .Lroute_target_responses
    cmpq $PROTO_GEMINI, %rax
    je .Lroute_target_gemini
    jmp .Lroute_unsupported
.Lroute_target_openai:
    leaq path_chat(%rip), %rax
    jmp .Lroute_target_path
.Lroute_target_anthropic:
    leaq path_messages(%rip), %rax
    jmp .Lroute_target_path
.Lroute_target_responses:
    leaq path_responses(%rip), %rax
    jmp .Lroute_target_path
.Lroute_target_gemini:
    call route_gemini_path
    testq %rax, %rax
    js .Lroute_unsupported
.Lroute_target_path:
    movq %rax, RQ_FORWARD_PATH(%rbx)
.Lroute_proxy:
    cmpq $0, route_native(%rip)
    jne .Lroute_upstream_key
    cmpq $0, RQ_STREAM(%rbx)
    je .Lroute_upstream_key
    cmpq $PROTO_OPENAI, RQ_SOURCE(%rbx)
    jne .Lroute_upstream_key
    cmpq $PROTO_OPENAI, RQ_TARGET(%rbx)
    jne .Lroute_upstream_key
    movq route_out_body(%rip), %rdi
    movq route_out_len(%rip), %rsi
    leaq route_stream_body(%rip), %rdx
    movl $1050624, %ecx
    call openai_stream_usage
    cmpq $-28, %rax
    je .Lroute_too_large
    testq %rax, %rax
    js .Lroute_badrequest
    movq %rax, route_out_len(%rip)
    leaq route_stream_body(%rip), %rax
    movq %rax, route_out_body(%rip)
.Lroute_upstream_key:
    movq route_up_index(%rip), %rdi
    movq RQ_HEADERS(%rbx), %rsi
    movq RQ_HEADERS_COUNT(%rbx), %rdx
    call upkey_select
    testq %rax, %rax
    js .Lroute_storage
    movq %rax, UP_KEY(%r13)
    movq $0, RQ_UPSTREAM_SENT(%rbx)
    leaq store_intent(%rip), %rax
    movq %rax, RQ_PRE_SEND(%rbx)
    movq %r12, %rdi
    movq %rbx, %rsi
    movq %r13, %rdx
    movq route_out_body(%rip), %rcx
    movq route_out_len(%rip), %r8
    leaq route_ac(%rip), %r9
    call http_proxy
    movq %rax, %r15
    cmpq $-503, %rax
    je .Lroute_storage
    testq %rax, %rax
    jns .Lroute_settle
    cmpq $0, RQ_UPSTREAM_SENT(%rbx)
    jne .Lroute_settle
    cmpq $0, RQ_RESP_STARTED(%rbx)
    jne .Lroute_settle
    movq UP_FALLBACK(%r13), %rax
    testq %rax, %rax
    js .Lroute_upstream_error
    movq %rax, route_up_index(%rip)
    jmp .Lroute_attempt
.Lroute_settle:
    cmpq $0, RQ_UPSTREAM_SENT(%rbx)
    je .Lroute_after_settle
    cmpq $0, route_price_known(%rip)
    jne .Lroute_charge
    movq $0, route_ac+AC_USAGE_KNOWN(%rip)
.Lroute_charge:
    leaq route_ac(%rip), %rdi
    call store_charge
    movq %rax, %r14
    leaq route_ac(%rip), %rdi
    leaq route_model_name(%rip), %rsi
    movq %rax, %rdx
    call audit_request
    testq %r14, %r14
    js .Lroute_billing_error
.Lroute_after_settle:
    testq %r15, %r15
    jns .Lroute_done
    cmpq $0, RQ_RESP_STARTED(%rbx)
    jne .Lroute_done
    jmp .Lroute_upstream_error
.Lroute_billing_error:
    movl $2, %edi
    leaq billing_error_log(%rip), %rsi
    movl $billing_error_log_len, %edx
    call a_write
    cmpq $0, RQ_RESP_STARTED(%rbx)
    jne .Lroute_done
    jmp .Lroute_storage
.Lroute_health:
    movq RQ_METHOD(%rbx), %rdi
    leaq method_get(%rip), %rsi
    call a_equal
    testq %rax, %rax
    je .Lroute_method
    leaq health_body(%rip), %rdx
    movl $health_body_len, %ecx
    movl $200, %esi
    jmp .Lroute_reply
.Lroute_usage:
    movq RQ_METHOD(%rbx), %rdi
    leaq method_get(%rip), %rsi
    call a_equal
    testq %rax, %rax
    je .Lroute_method
    movq route_ac+AC_KEY_ID(%rip), %rdi
    leaq route_output(%rip), %rsi
    movl $524288, %edx
    call store_usage_key
    jmp .Lroute_json_ok
.Lroute_admin:
    cmpb $0, cfg_admin(%rip)
    je .Lroute_notfound
    movq RQ_AUTH(%rbx), %rsi
    testq %rsi, %rsi
    je .Lroute_unauthorized
    leaq cfg_admin(%rip), %rdi
    call a_strlen
    cmpq RQ_AUTH_LEN(%rbx), %rax
    jne .Lroute_unauthorized
    movq RQ_AUTH(%rbx), %rsi
    leaq cfg_admin(%rip), %rdi
    xorl %ecx, %ecx
    xorl %edx, %edx
.Lroute_admin_compare:
    cmpq %rax, %rcx
    jae .Lroute_admin_compared
    movzbl (%rdi,%rcx), %r8d
    xorb (%rsi,%rcx), %r8b
    orl %r8d, %edx
    incq %rcx
    jmp .Lroute_admin_compare
.Lroute_admin_compared:
    testl %edx, %edx
    jne .Lroute_unauthorized
    movq RQ_PATH(%rbx), %rdi
    leaq path_admin_log(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lroute_admin_log
    movq RQ_PATH(%rbx), %rdi
    leaq path_admin_settle(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lroute_admin_settle
    movq RQ_PATH(%rbx), %rdi
    leaq path_admin_keys(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lroute_admin_keys
    movq RQ_PATH(%rbx), %rdi
    leaq path_admin_usage(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lroute_admin_usage
    movq RQ_PATH(%rbx), %rdi
    leaq path_admin_key_prefix(%rip), %rsi
    call a_prefix
    testq %rax, %rax
    jns .Lroute_admin_key_change
    jmp .Lroute_notfound
.Lroute_admin_log:
    movq RQ_METHOD(%rbx), %rdi
    leaq method_get(%rip), %rsi
    call a_equal
    testq %rax, %rax
    je .Lroute_method
    leaq route_output(%rip), %rdi
    movl $524288, %esi
    call store_log
    jmp .Lroute_json_ok
.Lroute_admin_settle:
    movq RQ_METHOD(%rbx), %rdi
    leaq method_post(%rip), %rsi
    call a_equal
    testq %rax, %rax
    je .Lroute_method
    call route_parse_json
    testq %rax, %rax
    js .Lroute_badrequest
    leaq route_ac(%rip), %rdi
    xorl %eax, %eax
    movl $AC_SIZE/8, %ecx
    rep stosq
    leaq settlement_fields(%rip), %r13
    leaq route_ac(%rip), %r14
.Lroute_settlement_fields:
    movq (%r13), %rdi
    testq %rdi, %rdi
    je .Lroute_settlement_ready
    call route_number
    testq %rdx, %rdx
    js .Lroute_badrequest
    movq 8(%r13), %rcx
    movq %rax, (%r14,%rcx)
    addq $16, %r13
    jmp .Lroute_settlement_fields
.Lroute_settlement_ready:
    cmpq $0, AC_KEY_ID(%r14)
    jle .Lroute_badrequest
    cmpq $0, AC_REQUEST_ID(%r14)
    je .Lroute_badrequest
    movq $1, AC_USAGE_KNOWN(%r14)
    movq %r14, %rdi
    call store_charge
    jmp .Lroute_admin_changed
.Lroute_admin_usage:
    movq RQ_METHOD(%rbx), %rdi
    leaq method_get(%rip), %rsi
    call a_equal
    testq %rax, %rax
    je .Lroute_method
    leaq route_output(%rip), %rdi
    movl $524288, %esi
    call store_usage
    jmp .Lroute_json_ok
.Lroute_admin_keys:
    movq RQ_METHOD(%rbx), %rdi
    leaq method_get(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lroute_admin_list
    movq RQ_METHOD(%rbx), %rdi
    leaq method_post(%rip), %rsi
    call a_equal
    testq %rax, %rax
    je .Lroute_method
    call route_parse_json
    testq %rax, %rax
    js .Lroute_badrequest
    leaq field_name(%rip), %rdi
    call route_find
    testq %rax, %rax
    js .Lroute_badrequest
    shlq $5, %rax
    leaq route_tokens(%rip), %rsi
    addq %rax, %rsi
    movq RQ_BODY(%rbx), %rdi
    leaq route_key_name(%rip), %rdx
    movl $47, %ecx
    call json_string
    testq %rax, %rax
    js .Lroute_badrequest
    leaq route_key_name(%rip), %rdi
    movb $0, (%rdi,%rax)
    leaq field_credit(%rip), %rdi
    call route_number
    testq %rdx, %rdx
    js .Lroute_badrequest
    movq %rax, %r13
    leaq field_rpm(%rip), %rdi
    call route_number
    testq %rdx, %rdx
    js .Lroute_badrequest
    movq %rax, %r14
    leaq field_expires(%rip), %rdi
    call route_number
    testq %rdx, %rdx
    js .Lroute_badrequest
    movq %rax, %rcx
    leaq route_key_name(%rip), %rdi
    movq %r13, %rsi
    movq %r14, %rdx
    leaq route_key_plain(%rip), %r8
    call store_key_create
    testq %rax, %rax
    js .Lroute_admin_mutation_error
    movq %rax, %rdi
    leaq route_key_plain(%rip), %rsi
    leaq route_output(%rip), %rdx
    call format_key_created
    movq %rax, %rcx
    leaq route_output(%rip), %rdx
    movl $201, %esi
    jmp .Lroute_reply
.Lroute_admin_list:
    leaq route_output(%rip), %rdi
    movl $524288, %esi
    call store_list
    jmp .Lroute_json_ok
.Lroute_admin_key_change:
    movq RQ_PATH(%rbx), %r14
    addq %rax, %r14
    movq %r14, %r15
.Lroute_admin_id_scan:
    movzbl (%r15), %eax
    cmpb $47, %al
    je .Lroute_admin_id_end
    subb $48, %al
    cmpb $9, %al
    ja .Lroute_badrequest
    incq %r15
    jmp .Lroute_admin_id_scan
.Lroute_admin_id_end:
    movb $0, (%r15)
    incq %r15
    movq %r14, %rdi
    call a_u64
    testq %rdx, %rdx
    jne .Lroute_badrequest
    movq %rax, %r14
    movq RQ_METHOD(%rbx), %rdi
    leaq method_post(%rip), %rsi
    call a_equal
    testq %rax, %rax
    je .Lroute_method
    movq %r15, %rdi
    leaq operation_revoke(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lroute_admin_revoke
    movq %r15, %rdi
    leaq operation_credit(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lroute_admin_credit
    movq %r15, %rdi
    leaq operation_permissions(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lroute_admin_permissions
    movq %r15, %rdi
    leaq operation_models(%rip), %rsi
    call a_equal
    testq %rax, %rax
    je .Lroute_notfound
    call route_parse_json
    testq %rax, %rax
    js .Lroute_badrequest
    call route_model_list
    testq %rax, %rax
    js .Lroute_badrequest
    movq %r14, %rdi
    leaq route_allowed_models(%rip), %rsi
    call store_set_models
    jmp .Lroute_admin_changed
.Lroute_admin_permissions:
    call route_parse_json
    testq %rax, %rax
    js .Lroute_badrequest
    leaq field_flags(%rip), %rdi
    call route_number
    testq %rdx, %rdx
    js .Lroute_badrequest
    movq %rax, %rsi
    movq %r14, %rdi
    call store_set_permissions
    jmp .Lroute_admin_changed
.Lroute_admin_revoke:
    movq %r14, %rdi
    call store_key_revoke
    jmp .Lroute_admin_changed
.Lroute_admin_credit:
    call route_parse_json
    testq %rax, %rax
    js .Lroute_badrequest
    leaq field_amount(%rip), %rdi
    call route_number
    testq %rdx, %rdx
    js .Lroute_badrequest
    movq %rax, %rsi
    movq %r14, %rdi
    call store_credit
.Lroute_admin_changed:
    testq %rax, %rax
    js .Lroute_admin_mutation_error
    leaq ok_body(%rip), %rdx
    movl $ok_body_len, %ecx
    movl $200, %esi
    jmp .Lroute_reply
.Lroute_admin_mutation_error:
    cmpq $-2, %rax
    je .Lroute_notfound
    cmpq $-13, %rax
    je .Lroute_forbidden
    cmpq $-22, %rax
    je .Lroute_badrequest
    cmpq $-75, %rax
    je .Lroute_badrequest
    cmpq $-17, %rax
    je .Lroute_conflict
    jmp .Lroute_storage
.Lroute_json_ok:
    testq %rax, %rax
    js .Lroute_storage
    movq %rax, %rcx
    leaq route_output(%rip), %rdx
    movl $200, %esi
    jmp .Lroute_reply
.Lroute_receive_error:
    negq %rax
    cmpq $400, %rax
    jb .Lroute_badrequest
    cmpq $599, %rax
    ja .Lroute_badrequest
    movq %rax, %rsi
    leaq err_badrequest(%rip), %rdx
    jmp .Lroute_error_z
.Lroute_badrequest:
    movl $400, %esi
    leaq err_badrequest(%rip), %rdx
    jmp .Lroute_error_z
.Lroute_unauthorized:
    movl $401, %esi
    leaq err_unauthorized(%rip), %rdx
    jmp .Lroute_error_z
.Lroute_no_credit:
    movl $402, %esi
    leaq err_no_credit(%rip), %rdx
    jmp .Lroute_error_z
.Lroute_forbidden:
    movl $403, %esi
    leaq err_forbidden(%rip), %rdx
    jmp .Lroute_error_z
.Lroute_notfound:
    movl $404, %esi
    leaq err_notfound(%rip), %rdx
    jmp .Lroute_error_z
.Lroute_method:
    movl $405, %esi
    leaq err_method(%rip), %rdx
    jmp .Lroute_error_z
.Lroute_too_large:
    movl $413, %esi
    leaq err_too_large(%rip), %rdx
    jmp .Lroute_error_z
.Lroute_conflict:
    movl $409, %esi
    leaq err_conflict(%rip), %rdx
    jmp .Lroute_error_z
.Lroute_ratelimit:
    movl $429, %esi
    leaq err_ratelimit(%rip), %rdx
    jmp .Lroute_error_z
.Lroute_unsupported:
    movl $400, %esi
    leaq err_unsupported(%rip), %rdx
    jmp .Lroute_error_z
.Lroute_upstream_error:
    movl $502, %esi
    leaq err_upstream(%rip), %rdx
    jmp .Lroute_error_z
.Lroute_storage:
    movl $503, %esi
    leaq err_storage(%rip), %rdx
.Lroute_error_z:
    movq %rdx, %rdi
    call a_strlen
    movq %rax, %rcx
.Lroute_reply:
    movq %r12, %rdi
    call http_reply
.Lroute_done:
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    ret
.size gateway_handle,.-gateway_handle

.type route_standard_allowed,@function
# Only explicit inference operations have the default inference capability.
# Raw provider/resource/lifecycle endpoints require the passthrough capability.
route_standard_allowed:
    pushq %rbx
    movq route_req+RQ_METHOD(%rip), %rdi
    leaq method_post(%rip), %rsi
    call a_equal
    testq %rax, %rax
    je .Lstandard_return
    leaq standard_paths(%rip), %rbx
.Lstandard_path:
    movq (%rbx), %rsi
    testq %rsi, %rsi
    je .Lstandard_no
    movq route_req+RQ_PATH(%rip), %rdi
    call a_equal
    testq %rax, %rax
    jne .Lstandard_return
    addq $8, %rbx
    jmp .Lstandard_path
.Lstandard_no:
    xorl %eax, %eax
.Lstandard_return:
    popq %rbx
    ret
.size route_standard_allowed,.-route_standard_allowed

.type route_parse_gemini_path,@function
# Accept only explicit generation operations. Model policy uses the URI name;
# request-body model/stream selectors are rejected as ambiguous by the caller.
route_parse_gemini_path:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq route_req+RQ_METHOD(%rip), %rdi
    leaq method_post(%rip), %rsi
    call a_equal
    testq %rax, %rax
    je .Lgemparse_return
    movq route_req+RQ_PATH(%rip), %rdi
    leaq path_gemini_prefix(%rip), %rsi
    call a_prefix
    movl $15, %r13d
    testq %rax, %rax
    jns .Lgemparse_prefix
    movq route_req+RQ_PATH(%rip), %rdi
    leaq path_gemini_v1_prefix(%rip), %rsi
    call a_prefix
    movl $11, %r13d
    testq %rax, %rax
    js .Lgemparse_no
.Lgemparse_prefix:
    movq route_req+RQ_PATH(%rip), %r12
    addq %r13, %r12
    leaq route_model_name(%rip), %rbx
    xorl %ecx, %ecx
.Lgemparse_model:
    movzbl (%r12,%rcx), %eax
    cmpb $58, %al
    je .Lgemparse_operation
    testb %al, %al
    je .Lgemparse_no
    cmpq $255, %rcx
    jae .Lgemparse_bad
    cmpb $48, %al
    jb .Lgemparse_punct
    cmpb $57, %al
    jbe .Lgemparse_copy
    cmpb $65, %al
    jb .Lgemparse_punct
    cmpb $90, %al
    jbe .Lgemparse_copy
    cmpb $97, %al
    jb .Lgemparse_punct
    cmpb $122, %al
    jbe .Lgemparse_copy
.Lgemparse_punct:
    cmpb $45, %al
    je .Lgemparse_copy
    cmpb $46, %al
    je .Lgemparse_copy
    cmpb $95, %al
    jne .Lgemparse_bad
.Lgemparse_copy:
    movb %al, (%rbx,%rcx)
    incq %rcx
    jmp .Lgemparse_model
.Lgemparse_operation:
    testq %rcx, %rcx
    je .Lgemparse_bad
    movb $0, (%rbx,%rcx)
    addq %rcx, %r12
    movq %r12, %rdi
    leaq gemini_generate(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lgemparse_yes
    movq %r12, %rdi
    leaq gemini_stream(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Lgemparse_stream
    movq %r12, %rdi
    leaq gemini_stream_sse(%rip), %rsi
    call a_equal
    testq %rax, %rax
    je .Lgemparse_no
.Lgemparse_stream:
    movq $1, route_req+RQ_STREAM(%rip)
.Lgemparse_yes:
    movq $1, route_gemini_ingress(%rip)
    movq %r12, route_gemini_suffix(%rip)
    movq %r13, route_gemini_prefix_len(%rip)
    movl $1, %eax
    jmp .Lgemparse_return
.Lgemparse_no:
    movb $0, route_model_name(%rip)
    xorl %eax, %eax
    jmp .Lgemparse_return
.Lgemparse_bad:
    movq $-1, %rax
.Lgemparse_return:
    popq %r13
    popq %r12
    popq %rbx
    ret
.size route_parse_gemini_path,.-route_parse_gemini_path

.type route_gemini_conversion_body,@function
# Inject the already authorized URI model only into the conversion input.
# Matching Gemini upstreams keep the original HTTP body bytes unchanged.
route_gemini_conversion_body:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq route_model_index(%rip), %rax
    leaq route_model_name(%rip), %r12
    testq %rax, %rax
    js .Lgembody_model
    shlq $8, %rax
    leaq cfg_models+MD_REMOTE(%rip), %r12
    addq %rax, %r12
.Lgembody_model:
    leaq route_rewritten(%rip), %rdi
    leaq gemini_body_prefix(%rip), %rsi
    movl $gemini_body_prefix_len, %edx
    call a_copy
    movq %rax, %rbx
    movq %r12, %rdi
    call a_strlen
    movq %rax, %rsi
    movq %r12, %rdi
    movq %rbx, %rdx
    movl $1536, %ecx
    call json_escape
    testq %rax, %rax
    js .Lgembody_return
    addq %rax, %rbx
    cmpq $1, route_tokens+JT_NEXT(%rip)
    je .Lgembody_copy
    movb $44, (%rbx)
    incq %rbx
.Lgembody_copy:
    movq route_tokens+JT_START(%rip), %rax
    incq %rax
    movq route_orig_body(%rip), %rsi
    addq %rax, %rsi
    movq route_orig_len(%rip), %rdx
    subq %rax, %rdx
    movq %rbx, %rdi
    call a_copy
    leaq route_rewritten(%rip), %rdx
    subq %rdx, %rax
.Lgembody_return:
    popq %r13
    popq %r12
    popq %rbx
    ret
.size route_gemini_conversion_body,.-route_gemini_conversion_body

.type route_parse_json,@function
route_parse_json:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    movq route_req+RQ_BODY(%rip), %rdi
    movq route_req+RQ_BODY_LEN(%rip), %rsi
    cmpq $1048576, %rsi
    ja .Lparse_bad
    leaq route_tokens(%rip), %rdx
    movl $32768, %ecx
    call json_parse
    testq %rax, %rax
    js .Lparse_return
    cmpq $J_OBJECT, route_tokens(%rip)
    jne .Lparse_bad
    leaq route_tokens(%rip), %rbx
    movq JT_NEXT(%rbx), %r13
    movl $1, %r12d
    xorl %r14d, %r14d
.Lparse_sensitive_keys:
    cmpq %r13, %r12
    jae .Lparse_ok
    movq %r12, %r15
    shlq $5, %r15
    addq %rbx, %r15
    movq route_req+RQ_BODY(%rip), %rdi
    movq %r15, %rsi
    leaq route_field_name(%rip), %rdx
    movl $255, %ecx
    call json_string
    testq %rax, %rax
    js .Lparse_skip_key
    leaq route_field_name(%rip), %rdi
    movb $0, (%rdi,%rax)
    cmpq $5, %rax
    jne .Lparse_check_stream
    leaq field_model(%rip), %rsi
    call a_equal
    testq %rax, %rax
    je .Lparse_skip_key
    testq $1, %r14
    jne .Lparse_bad
    orq $1, %r14
    jmp .Lparse_skip_key
.Lparse_check_stream:
    cmpq $6, %rax
    jne .Lparse_skip_key
    leaq field_stream(%rip), %rsi
    call a_equal
    testq %rax, %rax
    je .Lparse_skip_key
    testq $2, %r14
    jne .Lparse_bad
    orq $2, %r14
.Lparse_skip_key:
    movq JT_NEXT(%r15), %rax
    shlq $5, %rax
    movq JT_NEXT(%rbx,%rax), %r12
    jmp .Lparse_sensitive_keys
.Lparse_ok:
    xorl %eax, %eax
    jmp .Lparse_return
.Lparse_bad:
    movq $-1, %rax
.Lparse_return:
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    ret
.size route_parse_json,.-route_parse_json

.type route_find,@function
route_find:
    pushq %rbx
    movq %rdi, %rbx
    call a_strlen
    movq %rax, %r8
    movq %rbx, %rcx
    movq route_req+RQ_BODY(%rip), %rdi
    leaq route_tokens(%rip), %rsi
    xorl %edx, %edx
    call json_find
    popq %rbx
    ret
.size route_find,.-route_find

.type route_number,@function
# Missing optional numeric fields default to zero.
route_number:
    subq $8, %rsp
    call route_find
    testq %rax, %rax
    js .Lnumber_missing
    shlq $5, %rax
    leaq route_tokens(%rip), %rsi
    addq %rax, %rsi
    cmpq $J_STRING, JT_KIND(%rsi)
    je .Lnumber_string
    movq route_req+RQ_BODY(%rip), %rdi
    call json_u64
    jmp .Lnumber_ret
.Lnumber_string:
    movq route_req+RQ_BODY(%rip), %rdi
    leaq route_number_text(%rip), %rdx
    movl $20, %ecx
    call json_string
    testq %rax, %rax
    js .Lnumber_invalid
    leaq route_number_text(%rip), %rdi
    movb $0, (%rdi,%rax)
    movq %rax, (%rsp)
    call a_strlen
    cmpq (%rsp), %rax
    jne .Lnumber_invalid
    call a_u64
    jmp .Lnumber_ret
.Lnumber_invalid:
    movq $-1, %rdx
    xorl %eax, %eax
    jmp .Lnumber_ret
.Lnumber_missing:
    xorl %eax, %eax
    xorl %edx, %edx
.Lnumber_ret:
    addq $8, %rsp
    ret
.size route_number,.-route_number

.type route_model_list,@function
route_model_list:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    leaq field_allowed_models(%rip), %rdi
    call route_find
    testq %rax, %rax
    js .Lmodel_list_bad
    movq %rax, %r12
    shlq $5, %rax
    leaq route_tokens(%rip), %rbx
    leaq (%rbx,%rax), %rsi
    cmpq $J_ARRAY, JT_KIND(%rsi)
    je .Lmodel_list_array
    cmpq $J_STRING, JT_KIND(%rsi)
    jne .Lmodel_list_bad
    movq route_req+RQ_BODY(%rip), %rdi
    leaq route_allowed_models(%rip), %rdx
    movl $159, %ecx
    call json_string
    testq %rax, %rax
    js .Lmodel_list_bad
    movq %rax, %r15
    leaq route_allowed_models(%rip), %rdi
    movb $0, (%rdi,%rax)
    call a_strlen
    cmpq %r15, %rax
    jne .Lmodel_list_bad
    jmp .Lmodel_list_ok
.Lmodel_list_array:
    movq JT_NEXT(%rsi), %r13
    incq %r12
    xorl %r15d, %r15d
    leaq route_allowed_models(%rip), %r14
.Lmodel_list_next:
    cmpq %r13, %r12
    jae .Lmodel_list_end
    cmpq $159, %r15
    jae .Lmodel_list_bad
    testq %r15, %r15
    je .Lmodel_list_string
    movb $44, (%r14,%r15)
    incq %r15
.Lmodel_list_string:
    movq %r12, %rax
    shlq $5, %rax
    leaq (%rbx,%rax), %rsi
    movq route_req+RQ_BODY(%rip), %rdi
    leaq (%r14,%r15), %rdx
    movl $159, %ecx
    subq %r15, %rcx
    cmpq $63, %rcx
    jbe .Lmodel_list_cap
    movl $63, %ecx
.Lmodel_list_cap:
    call json_string
    testq %rax, %rax
    jle .Lmodel_list_bad
    xorl %ecx, %ecx
    leaq (%r14,%r15), %rdi
.Lmodel_list_validate:
    cmpq %rax, %rcx
    jae .Lmodel_list_advance
    movzbl (%rdi,%rcx), %edx
    cmpb $33, %dl
    jb .Lmodel_list_bad
    cmpb $126, %dl
    ja .Lmodel_list_bad
    cmpb $44, %dl
    je .Lmodel_list_bad
    incq %rcx
    jmp .Lmodel_list_validate
.Lmodel_list_advance:
    addq %rax, %r15
    shlq $5, %r12
    movq JT_NEXT(%rbx,%r12), %r12
    jmp .Lmodel_list_next
.Lmodel_list_end:
    movb $0, (%r14,%r15)
.Lmodel_list_ok:
    xorl %eax, %eax
    jmp .Lmodel_list_return
.Lmodel_list_bad:
    movq $-1, %rax
.Lmodel_list_return:
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    ret
.size route_model_list,.-route_model_list

.type route_detect_source,@function
route_detect_source:
    pushq %rbx
    cmpq $0, route_gemini_ingress(%rip)
    jne .Ldetect_gemini
    movq route_req+RQ_FORWARD_PATH(%rip), %rbx
    testq %rbx, %rbx
    jne .Ldetect_path
    movq route_req+RQ_PATH(%rip), %rbx
.Ldetect_path:
    movq %rbx, %rdi
    leaq path_chat(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Ldetect_chat
    movq %rbx, %rdi
    leaq path_messages(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Ldetect_messages
    movq %rbx, %rdi
    leaq path_responses(%rip), %rsi
    call a_equal
    testq %rax, %rax
    jne .Ldetect_responses
    movq %rbx, %rdi
    leaq path_gemini_prefix(%rip), %rsi
    call a_prefix
    testq %rax, %rax
    jns .Ldetect_gemini
    xorl %eax, %eax
    jmp .Ldetect_return
.Ldetect_chat:
    movl $PROTO_OPENAI, %eax
    jmp .Ldetect_return
.Ldetect_messages:
    movl $PROTO_ANTHROPIC, %eax
    jmp .Ldetect_return
.Ldetect_responses:
    movl $PROTO_RESPONSES, %eax
    jmp .Ldetect_return
.Ldetect_gemini:
    movl $PROTO_GEMINI, %eax
.Ldetect_return:
    popq %rbx
    ret
.size route_detect_source,.-route_detect_source

.type route_rewrite_model,@function
route_rewrite_model:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    movq route_model_token(%rip), %rax
    shlq $5, %rax
    leaq route_tokens(%rip), %r12
    addq %rax, %r12
    leaq route_rewritten(%rip), %rdi
    movq route_req+RQ_BODY(%rip), %rsi
    movq JT_START(%r12), %rdx
    call a_copy
    movq %rax, %r13
    movq route_model_index(%rip), %rax
    shlq $8, %rax
    leaq cfg_models+MD_REMOTE(%rip), %r14
    addq %rax, %r14
    movq %r14, %rdi
    call a_strlen
    movq %rax, %rsi
    movq %r14, %rdi
    movq %r13, %rdx
    movl $1024, %ecx
    call json_escape
    testq %rax, %rax
    js .Lrewrite_return
    addq %rax, %r13
    movq route_req+RQ_BODY(%rip), %rsi
    addq JT_END(%r12), %rsi
    movq route_req+RQ_BODY_LEN(%rip), %rdx
    subq JT_END(%r12), %rdx
    movq %r13, %rdi
    call a_copy
    leaq route_rewritten(%rip), %rcx
    subq %rcx, %rax
    movq %rcx, route_req+RQ_BODY(%rip)
    movq %rax, route_req+RQ_BODY_LEN(%rip)
    xorl %eax, %eax
.Lrewrite_return:
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    ret
.size route_rewrite_model,.-route_rewrite_model

.type route_gemini_path,@function
route_gemini_path:
    pushq %rbx
    pushq %r12
    pushq %r13
    movq route_model_index(%rip), %rax
    leaq route_model_name(%rip), %r12
    testq %rax, %rax
    js .Lgemini_model
    shlq $8, %rax
    leaq cfg_models+MD_REMOTE(%rip), %r12
    addq %rax, %r12
.Lgemini_model:
    cmpb $0, (%r12)
    je .Lgemini_bad
    movq %r12, %rdi
.Lgemini_validate:
    movzbl (%rdi), %eax
    testb %al, %al
    je .Lgemini_build
    cmpb $48, %al
    jb .Lgemini_punct
    cmpb $57, %al
    jbe .Lgemini_next
    cmpb $65, %al
    jb .Lgemini_punct
    cmpb $90, %al
    jbe .Lgemini_next
    cmpb $97, %al
    jb .Lgemini_punct
    cmpb $122, %al
    jbe .Lgemini_next
.Lgemini_punct:
    cmpb $45, %al
    je .Lgemini_next
    cmpb $46, %al
    je .Lgemini_next
    cmpb $95, %al
    jne .Lgemini_bad
.Lgemini_next:
    incq %rdi
    jmp .Lgemini_validate
.Lgemini_build:
    leaq route_target_path(%rip), %rdi
    leaq path_gemini_prefix(%rip), %rsi
    movl $15, %edx
    cmpq $0, route_gemini_ingress(%rip)
    je .Lgemini_copy_prefix
    cmpq $11, route_gemini_prefix_len(%rip)
    jne .Lgemini_copy_prefix
    leaq path_gemini_v1_prefix(%rip), %rsi
    movl $11, %edx
.Lgemini_copy_prefix:
    call a_copy
    movq %rax, %rbx
    movq %r12, %rdi
    call a_strlen
    movq %rax, %rdx
    movq %rbx, %rdi
    movq %r12, %rsi
    call a_copy
    movq %rax, %rbx
    leaq gemini_generate(%rip), %rsi
    cmpq $0, route_gemini_ingress(%rip)
    je .Lgemini_suffix
    movq route_gemini_suffix(%rip), %rsi
.Lgemini_suffix:
    movq %rsi, %r13
    movq %rsi, %rdi
    call a_strlen
    leaq 1(%rax), %rdx
    movq %rbx, %rdi
    movq %r13, %rsi
    call a_copy
    leaq route_target_path(%rip), %rax
    jmp .Lgemini_ret
.Lgemini_bad:
    movq $-1, %rax
.Lgemini_ret:
    popq %r13
    popq %r12
    popq %rbx
    ret
.size route_gemini_path,.-route_gemini_path

.type route_models,@function
route_models:
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    leaq route_output(%rip), %rdi
    leaq models_prefix(%rip), %rsi
    movl $models_prefix_len, %edx
    call a_copy
    movq %rax, %rbx
    xorl %r12d, %r12d
    xorl %r14d, %r14d
    leaq cfg_models(%rip), %r13
.Lmodels_loop:
    cmpq cfg_model_count(%rip), %r12
    jae .Lmodels_end
    movq route_ac+AC_KEY_ID(%rip), %rdi
    movq %r13, %rsi
    call store_check_model
    cmpq $-13, %rax
    je .Lmodels_advance
    testq %rax, %rax
    js .Lmodels_return
    testq %r14, %r14
    je .Lmodels_item
    movb $44, (%rbx)
    incq %rbx
.Lmodels_item:
    movq %rbx, %rdi
    leaq model_prefix(%rip), %rsi
    movl $model_prefix_len, %edx
    call a_copy
    movq %rax, %rbx
    movq %r13, %rdi
    call a_strlen
    movq %rax, %rsi
    movq %r13, %rdi
    movq %rbx, %rdx
    movl $512, %ecx
    call json_escape
    testq %rax, %rax
    js .Lmodels_return
    addq %rax, %rbx
    movb $125, (%rbx)
    incq %rbx
    incq %r14
.Lmodels_advance:
    incq %r12
    addq $MD_SIZE, %r13
    jmp .Lmodels_loop
.Lmodels_end:
    movb $93, (%rbx)
    movb $125, 1(%rbx)
    addq $2, %rbx
    leaq route_output(%rip), %rax
    subq %rax, %rbx
    movq %rbx, %rax
.Lmodels_return:
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    ret
.size route_models,.-route_models

.section .rodata
path_health: .asciz "/healthz"
path_usage: .asciz "/v1/usage"
path_models: .asciz "/v1/models"
path_chat: .asciz "/v1/chat/completions"
path_messages: .asciz "/v1/messages"
path_responses: .asciz "/v1/responses"
path_embeddings: .asciz "/v1/embeddings"
path_count_tokens: .asciz "/v1/messages/count_tokens"
path_response_tokens: .asciz "/v1/responses/input_tokens"
path_audio_speech: .asciz "/v1/audio/speech"
path_audio_transcriptions: .asciz "/v1/audio/transcriptions"
path_audio_translations: .asciz "/v1/audio/translations"
path_image_generations: .asciz "/v1/images/generations"
path_image_edits: .asciz "/v1/images/edits"
.balign 8
standard_paths:
    .quad path_chat,path_messages,path_responses,path_embeddings
    .quad path_count_tokens,path_response_tokens,path_audio_speech
    .quad path_audio_transcriptions,path_audio_translations
    .quad path_image_generations,path_image_edits,0
path_passthrough: .asciz "/p/"
path_admin_prefix: .asciz "/admin/"
path_admin_keys: .asciz "/admin/keys"
path_admin_usage: .asciz "/admin/usage"
path_admin_log: .asciz "/admin/usage/log"
path_admin_settle: .asciz "/admin/usage/settle"
path_admin_key_prefix: .asciz "/admin/keys/"
path_gemini_prefix: .asciz "/v1beta/models/"
path_gemini_v1_prefix: .asciz "/v1/models/"
gemini_generate: .asciz ":generateContent"
gemini_stream: .asciz ":streamGenerateContent"
gemini_stream_sse: .asciz ":streamGenerateContent?alt=sse"
gemini_body_prefix: .ascii "{\"model\":"
.equ gemini_body_prefix_len,.-gemini_body_prefix
method_get: .asciz "GET"
method_post: .asciz "POST"
type_json: .asciz "application/json"
field_stream: .asciz "stream"
field_model: .asciz "model"
field_name: .asciz "name"
field_credit: .asciz "credit_micro_usd"
field_rpm: .asciz "rpm_limit"
field_expires: .asciz "expires_at"
field_amount: .asciz "amount_micro_usd"
field_flags: .asciz "flags"
field_allowed_models: .asciz "allowed_models"
field_key_id: .asciz "key_id"
field_request_id: .asciz "request_id"
field_input: .asciz "input_tokens"
field_output: .asciz "output_tokens"
field_cache_read: .asciz "cache_read_tokens"
field_cache_write: .asciz "cache_write_tokens"
field_reasoning: .asciz "reasoning_tokens"
field_input_rate: .asciz "input_rate"
field_output_rate: .asciz "output_rate"
field_cache_read_rate: .asciz "cache_read_rate"
field_cache_write_rate: .asciz "cache_write_rate"
field_flat: .asciz "flat_cost_micro_usd"
field_status: .asciz "status"
field_provider: .asciz "provider"
.balign 8
settlement_fields:
    .quad field_key_id,AC_KEY_ID,field_request_id,AC_REQUEST_ID
    .quad field_input,AC_INPUT,field_output,AC_OUTPUT
    .quad field_cache_read,AC_CACHE_READ,field_cache_write,AC_CACHE_WRITE
    .quad field_reasoning,AC_REASONING,field_input_rate,AC_INPUT_RATE
    .quad field_output_rate,AC_OUTPUT_RATE,field_cache_read_rate,AC_CACHE_READ_RATE
    .quad field_cache_write_rate,AC_CACHE_WRITE_RATE,field_flat,AC_FLAT_COST
    .quad field_status,AC_STATUS,field_provider,AC_PROVIDER,0,0
operation_revoke: .asciz "revoke"
operation_credit: .asciz "credit"
operation_permissions: .asciz "permissions"
operation_models: .asciz "models"
health_body: .ascii "{\"status\":\"ok\",\"name\":\"aigate\",\"version\":\"0.1.0\"}"
.equ health_body_len,.-health_body
ok_body: .ascii "{\"ok\":true}"
.equ ok_body_len,.-ok_body
err_badrequest: .asciz "{\"error\":{\"type\":\"invalid_request_error\",\"message\":\"Invalid or ambiguous request\"}}"
err_unauthorized: .asciz "{\"error\":{\"type\":\"authentication_error\",\"message\":\"Invalid, revoked or expired gateway key\"}}"
err_no_credit: .asciz "{\"error\":{\"type\":\"insufficient_quota\",\"message\":\"Gateway key balance is exhausted\"}}"
err_forbidden: .asciz "{\"error\":{\"type\":\"permission_error\",\"message\":\"This key does not allow the requested model or native operation\"}}"
err_notfound: .asciz "{\"error\":{\"type\":\"not_found\",\"message\":\"Unknown resource or upstream\"}}"
err_method: .asciz "{\"error\":{\"type\":\"method_not_allowed\",\"message\":\"Unsupported HTTP method\"}}"
err_too_large: .asciz "{\"error\":{\"type\":\"request_too_large\",\"message\":\"JSON inspection limit is 1 MiB\"}}"
err_conflict: .asciz "{\"error\":{\"type\":\"settlement_conflict\",\"message\":\"This request was already settled with different accounting values\"}}"
err_ratelimit: .asciz "{\"error\":{\"type\":\"rate_limit_error\",\"message\":\"Gateway key RPM limit reached\"}}"
err_unsupported: .asciz "{\"error\":{\"type\":\"unsupported_conversion\",\"message\":\"This protocol conversion cannot preserve the requested features; use a matching native upstream\"}}"
err_upstream: .asciz "{\"error\":{\"type\":\"upstream_error\",\"message\":\"Upstream connection or response failed\"}}"
err_storage: .asciz "{\"error\":{\"type\":\"accounting_unavailable\",\"message\":\"The durable key or accounting store is unavailable\"}}"
models_prefix: .ascii "{\"object\":\"list\",\"data\":["
.equ models_prefix_len,.-models_prefix
model_prefix: .ascii "{\"object\":\"model\",\"owned_by\":\"aigate\",\"id\":"
.equ model_prefix_len,.-model_prefix
billing_error_log: .ascii "aigate: durable billing failed after upstream execution; reconcile journal and upstream usage before continuing\n"
.equ billing_error_log_len,.-billing_error_log
.section .bss
.balign 16
route_req: .skip RQ_SIZE
route_ac: .skip AC_SIZE
route_native: .skip 8
route_gemini_ingress: .skip 8
route_gemini_suffix: .skip 8
route_gemini_prefix_len: .skip 8
route_price_known: .skip 8
route_model_index: .skip 8
route_model_token: .skip 8
route_up_index: .skip 8
route_attempts: .skip 8
route_orig_body: .skip 8
route_orig_len: .skip 8
route_orig_path: .skip 8
route_out_body: .skip 8
route_out_len: .skip 8
route_key_plain: .skip 80
route_key_name: .skip 64
route_provider_name: .skip 32
route_model_name: .skip 256
route_field_name: .skip 256
route_number_text: .skip 32
route_allowed_models: .skip 160
route_target_path: .skip 512
route_output: .skip 524288
route_tokens: .skip 32768*JT_SIZE
route_rewritten: .skip 1050624
route_stream_body: .skip 1050624
route_converted: .skip 1048576
.section .note.GNU-stack,"",@progbits
