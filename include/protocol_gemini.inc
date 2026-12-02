.ifndef AIGATE_PROTOCOL_GEMINI_INC
.set AIGATE_PROTOCOL_GEMINI_INC, 1
# Gemini conversion helpers. Included after the shared builders in protocol.s.
# All symbols remain private to the same assembly translation unit.
.section .text
.type p_g_extra,@function
p_g_extra:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    # rdi=Chat object -> Google extra-content object, or -1 when absent.
    GET %rdi,.Lk_extra,13
    movq %rax, %r12
    testq %rax, %rax
    js .Lp_g_extra_done
    CHECK %r12,.Lg_extra_keys,.Lp_g_extra_unsupported
    GET %r12,.Lk_google,6
    movq %rax, %r12
    movq %rax, %rdi
    call p_kind
    cmpq $J_OBJECT, %rax
    jne .Lp_g_extra_invalid
    movq %r12, %rax

    jmp .Lp_g_extra_done
.Lp_g_extra_invalid:
    call p_invalid
    jmp .Lp_g_extra_done
.Lp_g_extra_unsupported:
    call p_unsupported
.Lp_g_extra_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_g_extra,.-p_g_extra

.type p_g_string,@function
p_g_string:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    movq %rdi, %r12
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lp_g_string_invalid
    movq %r12, %rdi
    call p_raw

    jmp .Lp_g_string_done
.Lp_g_string_invalid:
    call p_invalid
    jmp .Lp_g_string_done
.Lp_g_string_unsupported:
    call p_unsupported
.Lp_g_string_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_g_string,.-p_g_string

.type p_g_equal_tokens,@function
p_g_equal_tokens:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    # Compare decoded strings, including escaped tool IDs/names.
    movq %rsi, %r12
    leaq p_string_buf(%rip), %rsi
    movq $1048576, %rdx
    call p_decode
    testq %rax, %rax
    js .Lp_g_equal_tokens_invalid
    movq %rax, %r13
    movq %r12, %rdi
    leaq p_join(%rip), %rsi
    movq $1048576, %rdx
    call p_decode
    cmpq %r13, %rax
    jne .Lget_no
    leaq p_string_buf(%rip), %rsi
    leaq p_join(%rip), %rdi
    movq %r13, %rcx
    repe cmpsb
    jne .Lget_no
    movq $1, %rax
    jmp .Lp_g_equal_tokens_done
.Lget_no:
    xorq %rax, %rax

    jmp .Lp_g_equal_tokens_done
.Lp_g_equal_tokens_invalid:
    call p_invalid
    jmp .Lp_g_equal_tokens_done
.Lp_g_equal_tokens_unsupported:
    call p_unsupported
.Lp_g_equal_tokens_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_g_equal_tokens,.-p_g_equal_tokens

.type p_g_emit_signature,@function
p_g_emit_signature:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    # rdi=validated Google extra object. Emit a Gemini Part signature.
    testq %rdi, %rdi
    js .Lp_g_emit_signature_done
    GET %rdi,.Lk_signature,17
    movq %rax, %r12
    testq %rax, %rax
    js .Lp_g_emit_signature_done
    OUT ",\"thoughtSignature\":"
    movq %r12, %rdi
    call p_g_string

    jmp .Lp_g_emit_signature_done
.Lp_g_emit_signature_invalid:
    call p_invalid
    jmp .Lp_g_emit_signature_done
.Lp_g_emit_signature_unsupported:
    call p_unsupported
.Lp_g_emit_signature_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_g_emit_signature,.-p_g_emit_signature

.type p_g_chat_signature,@function
p_g_chat_signature:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    # rdi=Gemini part. Emit standard Google thought_signature extension.
    GET %rdi,.Lk_g_signature,16
    movq %rax, %r12
    testq %rax, %rax
    js .Lp_g_chat_signature_done
    OUT ",\"extra_content\":{\"google\":{\"thought_signature\":"
    movq %r12, %rdi
    call p_g_string
    OUT "}}"

    jmp .Lp_g_chat_signature_done
.Lp_g_chat_signature_invalid:
    call p_invalid
    jmp .Lp_g_chat_signature_done
.Lp_g_chat_signature_unsupported:
    call p_unsupported
.Lp_g_chat_signature_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_g_chat_signature,.-p_g_chat_signature

.type p_g_allow_id_marker,@function
p_g_allow_id_marker:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    # Other dialects may replace our synthetic ID marker with their required ID,
    # but must reject provider signatures and all other native semantics.
    call p_g_extra
    movq %rax, %r12
    cmpq $-1, %rax
    je .Lp_g_allow_id_marker_done
    testq %rax, %rax
    js .Lp_g_allow_id_marker_done
    CHECK %r12,.Lg_id_marker_keys,.Lp_g_allow_id_marker_unsupported
    GET %r12,.Lk_id_absent,9
    movq %rax, %rdi
    call p_kind
    cmpq $J_TRUE, %rax
    je .Lp_g_allow_id_marker_done
    cmpq $J_FALSE, %rax
    jne .Lp_g_allow_id_marker_unsupported

    jmp .Lp_g_allow_id_marker_done
.Lp_g_allow_id_marker_invalid:
    call p_invalid
    jmp .Lp_g_allow_id_marker_done
.Lp_g_allow_id_marker_unsupported:
    call p_unsupported
.Lp_g_allow_id_marker_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_g_allow_id_marker,.-p_g_allow_id_marker

.type p_chat_tools_to_gem,@function
p_chat_tools_to_gem:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    GET $0,.Lk_tools,5
    movq %rax, %r12
    testq %rax, %rax
    js .Lctg_choice
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lp_chat_tools_to_gem_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    xorq %r14, %r14
    OUT ",\"tools\":[{\"functionDeclarations\":["
.Lctg_loop:
    cmpq %r13, %r12
    jae .Lctg_tools_end
    CHECK %r12,.Lchat_tool_keys,.Lp_chat_tools_to_gem_unsupported
    GET %r12,.Lk_type,4
    EQ %rax,.Lstr_function,8
    testq %rax, %rax
    jz .Lp_chat_tools_to_gem_unsupported
    GET %r12,.Lk_function,8
    movq %rax, %r15
    CHECK %r15,.Lchat_toolfn_keys,.Lp_chat_tools_to_gem_unsupported
    testq %r14, %r14
    jz .Lctg_tool
    OUT ","
.Lctg_tool:
    OUT "{\"name\":"
    GET %r15,.Lk_name,4
    movq %rax, %rdi
    call p_g_string
    GET %r15,.Lk_description,11
    movq %rax, %rbx
    testq %rax, %rax
    js .Lctg_parameters
    OUT ",\"description\":"
    movq %rbx, %rdi
    call p_g_string
.Lctg_parameters:
    GET %r15,.Lk_parameters,10
    movq %rax, %rbx
    testq %rax, %rax
    js .Lctg_tool_end
    movq %rax, %rdi
    call p_kind
    cmpq $J_OBJECT, %rax
    jne .Lp_chat_tools_to_gem_invalid
    OUT ",\"parametersJsonSchema\":"
    movq %rbx, %rdi
    call p_raw
.Lctg_tool_end:
    OUT "}"
    incq %r14
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lctg_loop
.Lctg_tools_end:
    OUT "]}]"
.Lctg_choice:
    GET $0,.Lk_tool_choice,11
    movq %rax, %r12
    testq %rax, %rax
    js .Lp_chat_tools_to_gem_done
    OUT ",\"toolConfig\":{\"functionCallingConfig\":{\"mode\":"
    EQ %r12,.Lstr_auto,4
    testq %rax, %rax
    jnz .Lctg_auto
    EQ %r12,.Lstr_none,4
    testq %rax, %rax
    jnz .Lctg_none
    EQ %r12,.Lstr_required,8
    testq %rax, %rax
    jz .Lp_chat_tools_to_gem_unsupported
    OUT "\"ANY\""
    jmp .Lctg_end
.Lctg_auto:
    OUT "\"AUTO\""
    jmp .Lctg_end
.Lctg_none:
    OUT "\"NONE\""
.Lctg_end:
    OUT "}}"

    jmp .Lp_chat_tools_to_gem_done
.Lp_chat_tools_to_gem_invalid:
    call p_invalid
    jmp .Lp_chat_tools_to_gem_done
.Lp_chat_tools_to_gem_unsupported:
    call p_unsupported
.Lp_chat_tools_to_gem_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_chat_tools_to_gem,.-p_chat_tools_to_gem

.type p_gem_tools_to_chat,@function
p_gem_tools_to_chat:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    GET $0,.Lk_tools,5
    movq %rax, %r12
    testq %rax, %rax
    js .Lgtc_choice
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lp_gem_tools_to_chat_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, 0(%rsp)
    incq %r12
    xorq %r14, %r14
    OUT ",\"tools\":["
.Lgtc_tool_loop:
    cmpq 0(%rsp), %r12
    jae .Lgtc_tools_end
    CHECK %r12,.Lg_tool_keys,.Lp_gem_tools_to_chat_unsupported
    GET %r12,.Lk_g_declarations,20
    movq %rax, %r13
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lp_gem_tools_to_chat_invalid
    movq %r13, %rdi
    call p_next
    movq %rax, %r15
    incq %r13
.Lgtc_decl_loop:
    cmpq %r15, %r13
    jae .Lgtc_next_tool
    CHECK %r13,.Lg_decl_keys,.Lp_gem_tools_to_chat_unsupported
    testq %r14, %r14
    jz .Lgtc_decl
    OUT ","
.Lgtc_decl:
    OUT "{\"type\":\"function\",\"function\":{\"name\":"
    GET %r13,.Lk_name,4
    movq %rax, %rdi
    call p_g_string
    GET %r13,.Lk_description,11
    movq %rax, %rbx
    testq %rax, %rax
    js .Lgtc_parameters
    OUT ",\"description\":"
    movq %rbx, %rdi
    call p_g_string
.Lgtc_parameters:
    GET %r13,.Lk_parameters,10
    movq %rax, %rbx
    GET %r13,.Lk_g_schema,20
    testq %rax, %rax
    js .Lgtc_proto_schema
    testq %rbx, %rbx
    jns .Lp_gem_tools_to_chat_invalid
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_OBJECT, %rax
    jne .Lp_gem_tools_to_chat_invalid
    OUT ",\"parameters\":"
    movq %rbx, %rdi
    call p_raw
    jmp .Lgtc_decl_end
.Lgtc_proto_schema:
    testq %rbx, %rbx
    js .Lgtc_decl_end
    OUT ",\"parameters\":"
    movq %rbx, %rdi
    call p_g_schema
.Lgtc_decl_end:
    OUT "}}"
    incq %r14
    movq %r13, %rdi
    call p_next
    movq %rax, %r13
    jmp .Lgtc_decl_loop
.Lgtc_next_tool:
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lgtc_tool_loop
.Lgtc_tools_end:
    OUT "]"
.Lgtc_choice:
    GET $0,.Lk_g_config,10
    movq %rax, %r12
    testq %rax, %rax
    js .Lp_gem_tools_to_chat_done
    CHECK %r12,.Lg_config_keys,.Lp_gem_tools_to_chat_unsupported
    GET %r12,.Lk_g_callconfig,21
    movq %rax, %r12
    CHECK %r12,.Lg_callconfig_keys,.Lp_gem_tools_to_chat_unsupported
    GET %r12,.Lk_g_mode,4
    movq %rax, %r12
    OUT ",\"tool_choice\":"
    EQ %r12,.Lstr_g_auto,4
    testq %rax, %rax
    jnz .Lgtc_auto
    EQ %r12,.Lstr_g_none,4
    testq %rax, %rax
    jnz .Lgtc_none
    EQ %r12,.Lstr_g_any,3
    testq %rax, %rax
    jz .Lp_gem_tools_to_chat_unsupported
    OUT "\"required\""
    jmp .Lp_gem_tools_to_chat_done
.Lgtc_auto:
    OUT "\"auto\""
    jmp .Lp_gem_tools_to_chat_done
.Lgtc_none:
    OUT "\"none\""

    jmp .Lp_gem_tools_to_chat_done
.Lp_gem_tools_to_chat_invalid:
    call p_invalid
    jmp .Lp_gem_tools_to_chat_done
.Lp_gem_tools_to_chat_unsupported:
    call p_unsupported
.Lp_gem_tools_to_chat_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_gem_tools_to_chat,.-p_gem_tools_to_chat

.section .text

.type p_g_schema,@function
p_g_schema:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    xorq %rsi, %rsi
    call p_g_schema_walk

    jmp .Lp_g_schema_done
.Lp_g_schema_invalid:
    call p_invalid
    jmp .Lp_g_schema_done
.Lp_g_schema_unsupported:
    call p_unsupported
.Lp_g_schema_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_g_schema,.-p_g_schema

.type p_g_schema_walk,@function
p_g_schema_walk:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    # mode 0 schema; mode 1 arbitrary property names mapping to schemas.
    movq %rdi, %r12
    movq %rsi, %rbp
    call p_kind
    cmpq $J_ARRAY, %rax
    je .Lgsw_array
    cmpq $J_OBJECT, %rax
    jne .Lp_g_schema_walk_invalid
    testq %rbp, %rbp
    jnz .Lgsw_object
    CHECK %r12,.Lg_schema_keys,.Lp_g_schema_walk_unsupported
.Lgsw_object:
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    xorq %r14, %r14
    OUT "{"
.Lgsw_loop:
    cmpq %r13, %r12
    jae .Lgsw_object_end
    testq %r14, %r14
    jz .Lgsw_key
    OUT ","
.Lgsw_key:
    movq %r12, %rdi
    call p_raw
    OUT ":"
    leaq 1(%r12), %r15
    testq %rbp, %rbp
    jnz .Lgsw_nested
    EQ %r12,.Lk_type,4
    testq %rax, %rax
    jnz .Lgsw_type
    EQ %r12,.Lk_properties,10
    testq %rax, %rax
    jnz .Lgsw_properties
    EQ %r12,.Lk_items,5
    testq %rax, %rax
    jnz .Lgsw_nested
    EQ %r12,.Lk_anyof,5
    testq %rax, %rax
    jnz .Lgsw_nested
    EQ %r12,.Lk_additional,20
    testq %rax, %rax
    jnz .Lgsw_additional
    movq %r12, %rdi
    movq %r15, %rsi
    call p_g_schema_bound
    testq %rax, %rax
    js .Lp_g_schema_walk_done
.Lgsw_raw:
    movq %r15, %rdi
    call p_raw
    jmp .Lgsw_next
.Lgsw_additional:
    movq %r15, %rdi
    call p_kind
    cmpq $J_OBJECT, %rax
    je .Lgsw_nested
    cmpq $J_TRUE, %rax
    je .Lgsw_raw
    cmpq $J_FALSE, %rax
    je .Lgsw_raw
    jmp .Lp_g_schema_walk_unsupported
.Lgsw_properties:
    movq %r15, %rdi
    movq $1, %rsi
    call p_g_schema_walk
    jmp .Lgsw_next
.Lgsw_nested:
    movq %r15, %rdi
    xorq %rsi, %rsi
    call p_g_schema_walk
    jmp .Lgsw_next
.Lgsw_type:
    leaq .Lg_schema_types(%rip), %rbx
.Lgsw_type_try:
    cmpb $0, (%rbx)
    je .Lp_g_schema_walk_unsupported
    xorq %rdx, %rdx
.Lgsw_type_length:
    cmpb $0, (%rbx,%rdx)
    je .Lgsw_type_compare
    incq %rdx
    jmp .Lgsw_type_length
.Lgsw_type_compare:
    movq %rdx, 0(%rsp)
    movq %r15, %rdi
    movq %rbx, %rsi
    call p_equals
    testq %rax, %rax
    jnz .Lgsw_type_emit
    movq 0(%rsp), %rdx
    leaq 1(%rbx,%rdx), %rsi
    movq %r15, %rdi
    call p_equals
    testq %rax, %rax
    jnz .Lgsw_type_emit
    movq 0(%rsp), %rax
    leaq 2(%rbx,%rax,2), %rbx
    jmp .Lgsw_type_try
.Lgsw_type_emit:
    movq 0(%rsp), %rsi
    leaq 1(%rbx,%rsi), %rdi
    call p_escape_bytes
.Lgsw_next:
    incq %r14
    movq %r15, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lgsw_loop
.Lgsw_object_end:
    OUT "}"
    jmp .Lp_g_schema_walk_done
.Lgsw_array:
    testq %rbp, %rbp
    jnz .Lp_g_schema_walk_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    xorq %r14, %r14
    OUT "["
.Lgsw_array_loop:
    cmpq %r13, %r12
    jae .Lgsw_array_end
    testq %r14, %r14
    jz .Lgsw_array_item
    OUT ","
.Lgsw_array_item:
    movq %r12, %rdi
    xorq %rsi, %rsi
    call p_g_schema_walk
    incq %r14
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lgsw_array_loop
.Lgsw_array_end:
    OUT "]"

    jmp .Lp_g_schema_walk_done
.Lp_g_schema_walk_invalid:
    call p_invalid
    jmp .Lp_g_schema_walk_done
.Lp_g_schema_walk_unsupported:
    call p_unsupported
.Lp_g_schema_walk_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_g_schema_walk,.-p_g_schema_walk

.type p_chat_gem_inner,@function
p_chat_gem_inner:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    # Chat content token -> inner Gemini parts, returning part count.
    movq %rdi, %r12
    xorq %r14, %r14
    call p_kind
    cmpq $J_NULL, %rax
    je .Lcgi_return_count
    cmpq $-1, %rax
    je .Lcgi_return_count
    cmpq $J_STRING, %rax
    je .Lcgi_string
    cmpq $J_ARRAY, %rax
    jne .Lp_chat_gem_inner_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
.Lcgi_loop:
    cmpq %r13, %r12
    jae .Lcgi_return_count
    testq %r14, %r14
    jz .Lcgi_type
    OUT ","
.Lcgi_type:
    GET %r12,.Lk_type,4
    movq %rax, %r15
    EQ %r15,.Lstr_image_url,9
    testq %rax, %rax
    jnz .Lcgi_image
    EQ %r15,.Lstr_text,4
    testq %rax, %rax
    jz .Lp_chat_gem_inner_unsupported
    CHECK %r12,.Lg_chat_text_keys,.Lp_chat_gem_inner_unsupported
    movq %r12, %rdi
    call p_g_extra
    movq %rax, %rbx
    cmpq $-1, %rax
    je .Lcgi_text
    testq %rax, %rax
    js .Lp_chat_gem_inner_done
    CHECK %rbx,.Lg_sig_keys,.Lp_chat_gem_inner_unsupported
.Lcgi_text:
    OUT "{\"text\":"
    GET %r12,.Lk_text,4
    movq %rax, %rdi
    call p_g_string
    movq %rbx, %rdi
    call p_g_emit_signature
    OUT "}"
    jmp .Lcgi_next
.Lcgi_image:
    movq %r12, %rdi
    call p_chat_gem_image
.Lcgi_next:
    incq %r14
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lcgi_loop
.Lcgi_string:
    OUT "{\"text\":"
    movq %r12, %rdi
    call p_raw
    OUT "}"
    movq $1, %r14
.Lcgi_return_count:
    movq %r14, %rax

    jmp .Lp_chat_gem_inner_done
.Lp_chat_gem_inner_invalid:
    call p_invalid
    jmp .Lp_chat_gem_inner_done
.Lp_chat_gem_inner_unsupported:
    call p_unsupported
.Lp_chat_gem_inner_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_chat_gem_inner,.-p_chat_gem_inner

.type p_chat_gem_image,@function
p_chat_gem_image:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    movq %rdi, %r12
    CHECK %r12,.Lg_chat_image_keys,.Lp_chat_gem_image_unsupported
    movq %r12, %rdi
    call p_g_extra
    movq %rax, 0(%rsp)
    cmpq $-1, %rax
    je .Lcgim_url
    testq %rax, %rax
    js .Lp_chat_gem_image_done
    CHECK %rax,.Lg_image_extra_keys,.Lp_chat_gem_image_unsupported
.Lcgim_url:
    GET %r12,.Lk_image_url,9
    movq %rax, %r13
    CHECK %r13,.Limageurl_keys,.Lp_chat_gem_image_unsupported
    GET %r13,.Lk_detail,6
    testq %rax, %rax
    jns .Lp_chat_gem_image_unsupported
    GET %r13,.Lk_url,3
    movq %rax, %r14
    movq %rax, %rdi
    leaq p_string_buf(%rip), %rsi
    movq $1048576, %rdx
    call p_decode
    testq %rax, %rax
    js .Lp_chat_gem_image_invalid
    movq %rax, %r15
    leaq p_string_buf(%rip), %rbx
    cmpq $5, %r15
    jb .Lcgim_file
    cmpl $0x61746164, (%rbx)
    jne .Lcgim_file
    cmpb $58, 4(%rbx)
    jne .Lcgim_file
    cmpq $11, %r15
    jb .Lp_chat_gem_image_invalid
    cmpl $0x67616d69, 5(%rbx)
    jne .Lp_chat_gem_image_unsupported
    cmpw $0x2f65, 9(%rbx)
    jne .Lp_chat_gem_image_unsupported
    movq $11, %r13
.Lcgim_sep:
    leaq 8(%r13), %rax
    cmpq %r15, %rax
    ja .Lp_chat_gem_image_unsupported
    cmpb $59, (%rbx,%r13)
    je .Lcgim_base64
    incq %r13
    jmp .Lcgim_sep
.Lcgim_base64:
    movabsq $0x2c3436657361623b, %rax
    cmpq %rax, (%rbx,%r13)
    jne .Lp_chat_gem_image_unsupported
    movq 0(%rsp), %rdi
    testq %rdi, %rdi
    js .Lcgim_inline
    GET %rdi,.Lk_g_extra_mime,9
    testq %rax, %rax
    jns .Lp_chat_gem_image_unsupported
.Lcgim_inline:
    OUT "{\"inlineData\":{\"mimeType\":"
    leaq 5(%rbx), %rdi
    leaq -5(%r13), %rsi
    call p_escape_bytes
    OUT ",\"data\":"
    leaq 8(%rbx,%r13), %rdi
    movq %r15, %rsi
    subq %r13, %rsi
    subq $8, %rsi
    call p_escape_bytes
    OUT "}"
    jmp .Lcgim_signature
.Lcgim_file:
    OUT "{\"fileData\":{\"fileUri\":"
    movq %r14, %rdi
    call p_raw
    movq 0(%rsp), %rdi
    testq %rdi, %rdi
    js .Lcgim_file_end
    GET %rdi,.Lk_g_extra_mime,9
    movq %rax, %r13
    testq %rax, %rax
    js .Lcgim_file_end
    movq %rax, %rdi
    call p_g_image_mime
    testq %rax, %rax
    js .Lp_chat_gem_image_done
    OUT ",\"mimeType\":"
    movq %r13, %rdi
    call p_raw
.Lcgim_file_end:
    OUT "}"
.Lcgim_signature:
    movq 0(%rsp), %rdi
    call p_g_emit_signature
    OUT "}"

    jmp .Lp_chat_gem_image_done
.Lp_chat_gem_image_invalid:
    call p_invalid
    jmp .Lp_chat_gem_image_done
.Lp_chat_gem_image_unsupported:
    call p_unsupported
.Lp_chat_gem_image_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_chat_gem_image,.-p_chat_gem_image

.type p_g_image_mime,@function
p_g_image_mime:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    # Ensure the explicitly typed media really is an image.
    leaq p_enum(%rip), %rsi
    movq $256, %rdx
    call p_decode
    cmpq $6, %rax
    jbe .Lp_g_image_mime_unsupported
    leaq p_enum(%rip), %rdi
    cmpl $0x67616d69, (%rdi)
    jne .Lp_g_image_mime_unsupported
    cmpw $0x2f65, 4(%rdi)
    jne .Lp_g_image_mime_unsupported
    xorq %rax, %rax

    jmp .Lp_g_image_mime_done
.Lp_g_image_mime_invalid:
    call p_invalid
    jmp .Lp_g_image_mime_done
.Lp_g_image_mime_unsupported:
    call p_unsupported
.Lp_g_image_mime_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_g_image_mime,.-p_g_image_mime

.type p_gem_image,@function
p_gem_image:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    # rdi=Gemini part -> Chat image block; keep URI MIME and signatures.
    movq %rdi, %r12
    GET %r12,.Lk_g_inline,10
    movq %rax, %r13
    testq %rax, %rax
    js .Lgim_file
    CHECK %r13,.Lg_inline_keys,.Lp_gem_image_unsupported
    GET %r13,.Lk_g_mime,8
    movq %rax, %r14
    movq %rax, %rdi
    call p_g_image_mime
    testq %rax, %rax
    js .Lp_gem_image_done
    leaq p_join(%rip), %rbx
    movl $0x61746164, (%rbx)
    movb $58, 4(%rbx)
    movq %r14, %rdi
    leaq 5(%rbx), %rsi
    movq $1048563, %rdx
    call p_decode
    testq %rax, %rax
    js .Lp_gem_image_invalid
    leaq 5(%rax), %r15
    movabsq $0x2c3436657361623b, %rax
    movq %rax, (%rbx,%r15)
    addq $8, %r15
    GET %r13,.Lk_data,4
    movq %rax, %rdi
    leaq (%rbx,%r15), %rsi
    movq $1048576, %rdx
    subq %r15, %rdx
    call p_decode
    testq %rax, %rax
    js .Lp_gem_image_invalid
    addq %rax, %r15
    OUT "{\"type\":\"image_url\",\"image_url\":{\"url\":"
    movq %rbx, %rdi
    movq %r15, %rsi
    call p_escape_bytes
    OUT "}"
    movq %r12, %rdi
    call p_g_chat_signature
    OUT "}"
    jmp .Lp_gem_image_done
.Lgim_file:
    GET %r12,.Lk_g_file,8
    movq %rax, %r13
    CHECK %r13,.Lg_file_keys,.Lp_gem_image_unsupported
    GET %r13,.Lk_g_mime,8
    movq %rax, %r14
    testq %rax, %rax
    js .Lgim_file_emit
    movq %rax, %rdi
    call p_g_image_mime
    testq %rax, %rax
    js .Lp_gem_image_done
.Lgim_file_emit:
    OUT "{\"type\":\"image_url\",\"image_url\":{\"url\":"
    GET %r13,.Lk_g_uri,7
    movq %rax, %rdi
    call p_g_string
    OUT "}"
    testq %r14, %r14
    js .Lgim_file_sig_only
    OUT ",\"extra_content\":{\"google\":{\"mime_type\":"
    movq %r14, %rdi
    call p_raw
    GET %r12,.Lk_g_signature,16
    movq %rax, %r15
    testq %rax, %rax
    js .Lgim_extra_end
    OUT ",\"thought_signature\":"
    movq %r15, %rdi
    call p_g_string
.Lgim_extra_end:
    OUT "}}"
    jmp .Lgim_file_end
.Lgim_file_sig_only:
    movq %r12, %rdi
    call p_g_chat_signature
.Lgim_file_end:
    OUT "}"

    jmp .Lp_gem_image_done
.Lp_gem_image_invalid:
    call p_invalid
    jmp .Lp_gem_image_done
.Lp_gem_image_unsupported:
    call p_unsupported
.Lp_gem_image_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_gem_image,.-p_gem_image

.section .text

.type p_gem_part_type,@function
p_gem_part_type:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    movq %rdi, %r12
    CHECK %r12,.Lg_part_keys,.Lp_gem_part_type_unsupported
    xorq %r13, %r13
    xorq %r14, %r14
    GET %r12,.Lk_text,4
    testq %rax, %rax
    js .Lgpt_inline
    incq %r13
    movq $1, %r14
.Lgpt_inline:
    GET %r12,.Lk_g_inline,10
    testq %rax, %rax
    js .Lgpt_file
    incq %r13
    movq $2, %r14
.Lgpt_file:
    GET %r12,.Lk_g_file,8
    testq %rax, %rax
    js .Lgpt_call
    incq %r13
    movq $3, %r14
.Lgpt_call:
    GET %r12,.Lk_g_call,12
    testq %rax, %rax
    js .Lgpt_result
    incq %r13
    movq $4, %r14
.Lgpt_result:
    GET %r12,.Lk_g_result,16
    testq %rax, %rax
    js .Lgpt_count
    incq %r13
    movq $5, %r14
.Lgpt_count:
    cmpq $1, %r13
    jne .Lp_gem_part_type_unsupported
    GET %r12,.Lk_g_signature,16
    testq %rax, %rax
    js .Lgpt_return
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lp_gem_part_type_invalid
.Lgpt_return:
    movq %r14, %rax

    jmp .Lp_gem_part_type_done
.Lp_gem_part_type_invalid:
    call p_invalid
    jmp .Lp_gem_part_type_done
.Lp_gem_part_type_unsupported:
    call p_unsupported
.Lp_gem_part_type_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_gem_part_type,.-p_gem_part_type

.type p_gem_content,@function
p_gem_content:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    # rdi=Content, rsi=whether assistant function-call parts may be skipped.
    movq %rdi, %r12
    movq %rsi, %rbp
    CHECK %r12,.Lgem_content_keys,.Lp_gem_content_unsupported
    GET %r12,.Lk_parts,5
    movq %rax, %r12
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lp_gem_content_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    xorq %r14, %r14
    xorq %r15, %r15
    OUT "["
.Lgnc_loop:
    cmpq %r13, %r12
    jae .Lgnc_end
    movq %r12, %rdi
    call p_gem_part_type
    cmpq $4, %rax
    je .Lgnc_call
    cmpq $5, %rax
    je .Lp_gem_content_unsupported
    testq %rax, %rax
    js .Lp_gem_content_done
    testq %r15, %r15
    jnz .Lp_gem_content_unsupported
    movq %rax, %rbx
    testq %r14, %r14
    jz .Lgnc_emit
    OUT ","
.Lgnc_emit:
    cmpq $1, %rbx
    jne .Lgnc_image
    OUT "{\"type\":\"text\",\"text\":"
    GET %r12,.Lk_text,4
    movq %rax, %rdi
    call p_g_string
    movq %r12, %rdi
    call p_g_chat_signature
    OUT "}"
    jmp .Lgnc_count
.Lgnc_image:
    movq %r12, %rdi
    call p_gem_image
.Lgnc_count:
    incq %r14
    jmp .Lgnc_next
.Lgnc_call:
    testq %rbp, %rbp
    jz .Lp_gem_content_unsupported
    movq $1, %r15
.Lgnc_next:
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lgnc_loop
.Lgnc_end:
    OUT "]"
    movq %r14, %rax

    jmp .Lp_gem_content_done
.Lp_gem_content_invalid:
    call p_invalid
    jmp .Lp_gem_content_done
.Lp_gem_content_unsupported:
    call p_unsupported
.Lp_gem_content_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_gem_content,.-p_gem_content

.type p_gem_join,@function
p_gem_join:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    # Keep the ordinary Chat response text a string. Signed boundaries are
    # retained separately by p_gem_text_parts and validated on replay.
    movq %rdi, %r12
    movq $0, p_g_has_signature(%rip)
    CHECK %r12,.Lgem_content_keys,.Lp_gem_join_unsupported
    GET %r12,.Lk_parts,5
    movq %rax, %r12
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lp_gem_join_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    xorq %r14, %r14
    xorq %r15, %r15
.Lgnj_loop:
    cmpq %r13, %r12
    jae .Lgnj_end
    movq %r12, %rdi
    call p_gem_part_type
    cmpq $4, %rax
    je .Lgnj_call
    cmpq $1, %rax
    jne .Lp_gem_join_unsupported
    testq %r15, %r15
    jnz .Lp_gem_join_unsupported
    GET %r12,.Lk_g_signature,16
    testq %rax, %rax
    js .Lgnj_text
    movq $1, p_g_has_signature(%rip)
.Lgnj_text:
    GET %r12,.Lk_text,4
    movq %rax, %rdi
    leaq p_join(%rip), %rsi
    addq %r14, %rsi
    movq $1048576, %rdx
    subq %r14, %rdx
    call p_decode
    testq %rax, %rax
    js .Lp_gem_join_invalid
    addq %rax, %r14
    jmp .Lgnj_next
.Lgnj_call:
    movq $1, %r15
.Lgnj_next:
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lgnj_loop
.Lgnj_end:
    leaq p_join(%rip), %rdi
    movq %r14, %rsi
    call p_escape_bytes

    jmp .Lp_gem_join_done
.Lp_gem_join_invalid:
    call p_invalid
    jmp .Lp_gem_join_done
.Lp_gem_join_unsupported:
    call p_unsupported
.Lp_gem_join_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_gem_join,.-p_gem_join

.type p_gem_text_parts,@function
p_gem_text_parts:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    cmpq $0, p_g_has_signature(%rip)
    je .Lp_gem_text_parts_done
    GET %rdi,.Lk_parts,5
    movq %rax, %r12
    movq %rax, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    xorq %r14, %r14
    OUT ",\"extra_content\":{\"google\":{\"text_parts\":["
.Lgtp_loop:
    cmpq %r13, %r12
    jae .Lgtp_end
    GET %r12,.Lk_g_call,12
    testq %rax, %rax
    jns .Lgtp_next
    testq %r14, %r14
    jz .Lgtp_emit
    OUT ","
.Lgtp_emit:
    movq %r12, %rdi
    call p_raw
    incq %r14
.Lgtp_next:
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lgtp_loop
.Lgtp_end:
    OUT "]}}"

    jmp .Lp_gem_text_parts_done
.Lp_gem_text_parts_invalid:
    call p_invalid
    jmp .Lp_gem_text_parts_done
.Lp_gem_text_parts_unsupported:
    call p_unsupported
.Lp_gem_text_parts_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_gem_text_parts,.-p_gem_text_parts

.type p_g_id,@function
p_g_id:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    movq %rdi, %r12
    movq 0(%r12), %rdi
    testq %rdi, %rdi
    js .Lgid_synthetic
    call p_raw
    jmp .Lp_g_id_done
.Lgid_synthetic:
    OUT "\"call_gem_"
    movq 16(%r12), %rdi
    call p_uint
    OUT "\""

    jmp .Lp_g_id_done
.Lp_g_id_invalid:
    call p_invalid
    jmp .Lp_g_id_done
.Lp_g_id_unsupported:
    call p_unsupported
.Lp_g_id_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_g_id,.-p_g_id

.type p_gem_calls,@function
p_gem_calls:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    GET %rdi,.Lk_parts,5
    movq %rax, %r12
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lp_gem_calls_invalid
    movq %rax, %rdi
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    xorq %r14, %r14
.Lgncall_loop:
    cmpq %r13, %r12
    jae .Lgncall_end
    GET %r12,.Lk_g_call,12
    movq %rax, %r15
    testq %rax, %rax
    js .Lgncall_next
    CHECK %r15,.Lg_call_keys,.Lp_gem_calls_unsupported
    movq p_g_count(%rip), %rax
    cmpq $128, %rax
    jae .Lp_gem_calls_unsupported
    shlq $5, %rax
    leaq p_g_map(%rip), %rbx
    addq %rax, %rbx
    GET %r15,.Lk_id,2
    movq %rax, 0(%rbx)
    testq %rax, %rax
    js .Lgncall_name
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lp_gem_calls_invalid
    xorq %rbp, %rbp
.Lgncall_unique:
    cmpq p_g_count(%rip), %rbp
    jae .Lgncall_name
    movq %rbp, %rax
    shlq $5, %rax
    leaq p_g_map(%rip), %rdx
    movq 0(%rdx,%rax), %rsi
    testq %rsi, %rsi
    js .Lgncall_unique_next
    movq 0(%rbx), %rdi
    call p_g_equal_tokens
    testq %rax, %rax
    jnz .Lp_gem_calls_invalid
.Lgncall_unique_next:
    incq %rbp
    jmp .Lgncall_unique
.Lgncall_name:
    GET %r15,.Lk_name,4
    movq %rax, 8(%rbx)
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lp_gem_calls_invalid
    movq p_g_count(%rip), %rax
    movq %rax, 16(%rbx)
    movq $0, 24(%rbx)
    incq p_g_count(%rip)
    testq %r14, %r14
    jnz .Lgncall_comma
    OUT ",\"tool_calls\":["
    jmp .Lgncall_emit
.Lgncall_comma:
    OUT ","
.Lgncall_emit:
    OUT "{\"id\":"
    movq %rbx, %rdi
    call p_g_id
    OUT ",\"type\":\"function\",\"function\":{\"name\":"
    movq 8(%rbx), %rdi
    call p_raw
    OUT ",\"arguments\":"
    GET %r15,.Lk_g_args,4
    movq %rax, %rbp
    testq %rax, %rax
    js .Lgncall_empty_args
    movq %rax, %rdi
    call p_kind
    cmpq $J_OBJECT, %rax
    jne .Lp_gem_calls_invalid
    movq %rbp, %rdi
    call p_quoted_raw
    jmp .Lgncall_fn_end
.Lgncall_empty_args:
    OUT "\"{}\""
.Lgncall_fn_end:
    OUT "}"
    GET %r12,.Lk_g_signature,16
    movq %rax, %rbp
    cmpq $0, 0(%rbx)
    jl .Lgncall_extra
    testq %rbp, %rbp
    js .Lgncall_call_end
.Lgncall_extra:
    OUT ",\"extra_content\":{\"google\":{"
    cmpq $0, 0(%rbx)
    jge .Lgncall_signature
    OUT "\"id_absent\":true"
    testq %rbp, %rbp
    js .Lgncall_extra_end
    OUT ","
.Lgncall_signature:
    OUT "\"thought_signature\":"
    movq %rbp, %rdi
    call p_g_string
.Lgncall_extra_end:
    OUT "}}"
.Lgncall_call_end:
    OUT "}"
    incq %r14
.Lgncall_next:
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lgncall_loop
.Lgncall_end:
    testq %r14, %r14
    jz .Lgncall_count
    OUT "]"
.Lgncall_count:
    movq %r14, %rax

    jmp .Lp_gem_calls_done
.Lp_gem_calls_invalid:
    call p_invalid
    jmp .Lp_gem_calls_done
.Lp_gem_calls_unsupported:
    call p_unsupported
.Lp_gem_calls_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_gem_calls,.-p_gem_calls

.type p_g_find_result,@function
p_g_find_result:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    # Missing IDs must match exactly one outstanding call by name.
    movq %rdi, %r12
    GET %r12,.Lk_name,4
    movq %rax, %r13
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lp_g_find_result_invalid
    GET %r12,.Lk_id,2
    movq %rax, %r14
    testq %rax, %rax
    js .Lgfr_begin
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lp_g_find_result_invalid
.Lgfr_begin:
    xorq %rbp, %rbp
    xorq %r15, %r15
    leaq p_g_map(%rip), %rbx
.Lgfr_loop:
    cmpq p_g_count(%rip), %rbp
    jae .Lgfr_end
    cmpq $0, 24(%rbx)
    jne .Lgfr_next
    testq %r14, %r14
    js .Lgfr_name
    movq 0(%rbx), %rsi
    testq %rsi, %rsi
    js .Lgfr_next
    movq %r14, %rdi
    call p_g_equal_tokens
    testq %rax, %rax
    jz .Lgfr_next
.Lgfr_name:
    movq %r13, %rdi
    movq 8(%rbx), %rsi
    call p_g_equal_tokens
    testq %rax, %rax
    jnz .Lgfr_found
    testq %r14, %r14
    jns .Lp_g_find_result_invalid
    jmp .Lgfr_next
.Lgfr_found:
    testq %r15, %r15
    jnz .Lp_g_find_result_unsupported
    movq %rbx, %r15
.Lgfr_next:
    incq %rbp
    addq $32, %rbx
    jmp .Lgfr_loop
.Lgfr_end:
    testq %r15, %r15
    jz .Lp_g_find_result_invalid
    movq $1, 24(%r15)
    movq %r15, %rax

    jmp .Lp_g_find_result_done
.Lp_g_find_result_invalid:
    call p_invalid
    jmp .Lp_g_find_result_done
.Lp_g_find_result_unsupported:
    call p_unsupported
.Lp_g_find_result_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_g_find_result,.-p_g_find_result

.type p_gem_results,@function
p_gem_results:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    movq %rsi, %r14
    movq %rdi, %r12
    CHECK %r12,.Lgem_content_keys,.Lp_gem_results_unsupported
    GET %r12,.Lk_role,4
    testq %rax, %rax
    js .Lgres_parts
    EQ %rax,.Lstr_user,4
    testq %rax, %rax
    jz .Lp_gem_results_unsupported
.Lgres_parts:
    GET %r12,.Lk_parts,5
    movq %rax, %r12
    movq %rax, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lp_gem_results_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
.Lgres_loop:
    cmpq %r13, %r12
    jae .Lgres_end
    movq %r12, %rdi
    call p_gem_part_type
    cmpq $5, %rax
    jne .Lp_gem_results_unsupported
    GET %r12,.Lk_g_result,16
    movq %rax, %r15
    CHECK %r15,.Lg_result_keys,.Lp_gem_results_unsupported
    movq %r15, %rdi
    call p_g_find_result
    testq %rax, %rax
    js .Lp_gem_results_done
    movq %rax, %rbx
    testq %r14, %r14
    jz .Lgres_open
    OUT ","
.Lgres_open:
    OUT "{\"role\":\"tool\",\"tool_call_id\":"
    movq %rbx, %rdi
    call p_g_id
    OUT ",\"content\":"
    GET %r15,.Lk_response,8
    movq %rax, %rbx
    movq %rax, %rdi
    call p_kind
    cmpq $J_OBJECT, %rax
    jne .Lp_gem_results_invalid
    movq %rbx, %rdi
    call p_quoted_raw
    movq %r12, %rdi
    call p_g_chat_signature
    OUT "}"
    incq %r14
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lgres_loop
.Lgres_end:
    movq %r14, %rax

    jmp .Lp_gem_results_done
.Lp_gem_results_invalid:
    call p_invalid
    jmp .Lp_gem_results_done
.Lp_gem_results_unsupported:
    call p_unsupported
.Lp_gem_results_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_gem_results,.-p_gem_results

.section .text

.type p_g_add_chat_call,@function
p_g_add_chat_call:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    movq %rdi, %r12
    CHECK %r12,.Lchat_call_keys,.Lp_g_add_chat_call_unsupported
    GET %r12,.Lk_type,4
    EQ %rax,.Lstr_function,8
    testq %rax, %rax
    jz .Lp_g_add_chat_call_unsupported
    GET %r12,.Lk_function,8
    movq %rax, %rbx
    CHECK %rbx,.Lchat_fn_keys,.Lp_g_add_chat_call_unsupported
    GET %rbx,.Lk_name,4
    movq %rax, %r14
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lp_g_add_chat_call_invalid
    GET %r12,.Lk_id,2
    movq %rax, %r13
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lp_g_add_chat_call_invalid
    xorq %r15, %r15
    movq %r12, %rdi
    call p_g_extra
    cmpq $-1, %rax
    je .Lgacc_map
    testq %rax, %rax
    js .Lp_g_add_chat_call_done
    movq %rax, %rbx
    CHECK %rbx,.Lg_call_extra_keys,.Lp_g_add_chat_call_unsupported
    GET %rbx,.Lk_id_absent,9
    testq %rax, %rax
    js .Lgacc_map
    movq %rax, %rdi
    call p_kind
    cmpq $J_FALSE, %rax
    je .Lgacc_map
    cmpq $J_TRUE, %rax
    jne .Lp_g_add_chat_call_invalid
    movq $1, %r15
.Lgacc_map:
    cmpq $128, p_g_count(%rip)
    jae .Lp_g_add_chat_call_unsupported
    xorq %rbp, %rbp
    leaq p_g_map(%rip), %rbx
.Lgacc_unique:
    cmpq p_g_count(%rip), %rbp
    jae .Lgacc_store
    movq %r13, %rdi
    movq 0(%rbx), %rsi
    call p_g_equal_tokens
    testq %rax, %rax
    jnz .Lp_g_add_chat_call_invalid
    incq %rbp
    addq $32, %rbx
    jmp .Lgacc_unique
.Lgacc_store:
    movq %r13, 0(%rbx)
    movq %r14, 8(%rbx)
    movq %r15, 16(%rbx)
    movq $0, 24(%rbx)
    incq p_g_count(%rip)
    movq %rbx, %rax

    jmp .Lp_g_add_chat_call_done
.Lp_g_add_chat_call_invalid:
    call p_invalid
    jmp .Lp_g_add_chat_call_done
.Lp_g_add_chat_call_unsupported:
    call p_unsupported
.Lp_g_add_chat_call_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_g_add_chat_call,.-p_g_add_chat_call

.type p_chat_gem_calls,@function
p_chat_gem_calls:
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
    js .Lcgc_count
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lp_chat_gem_calls_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
.Lcgc_loop:
    cmpq %r13, %r12
    jae .Lcgc_count
    movq %r12, %rdi
    call p_g_add_chat_call
    testq %rax, %rax
    js .Lp_chat_gem_calls_done
    movq %rax, %rbx
    testq %r14, %r14
    jz .Lcgc_open
    OUT ","
.Lcgc_open:
    OUT "{\"functionCall\":{"
    cmpq $0, 16(%rbx)
    jne .Lcgc_name
    OUT "\"id\":"
    movq 0(%rbx), %rdi
    call p_raw
    OUT ","
.Lcgc_name:
    OUT "\"name\":"
    movq 8(%rbx), %rdi
    call p_raw
    OUT ",\"args\":"
    GET %r12,.Lk_function,8
    GET %rax,.Lk_arguments,9
    movq %rax, %rdi
    call p_arguments
    OUT "}"
    movq %r12, %rdi
    call p_g_extra
    movq %rax, %rdi
    call p_g_emit_signature
    OUT "}"
    incq %r14
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lcgc_loop
.Lcgc_count:
    movq %r14, %rax

    jmp .Lp_chat_gem_calls_done
.Lp_chat_gem_calls_invalid:
    call p_invalid
    jmp .Lp_chat_gem_calls_done
.Lp_chat_gem_calls_unsupported:
    call p_unsupported
.Lp_chat_gem_calls_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_chat_gem_calls,.-p_chat_gem_calls

.type p_chat_gem_result,@function
p_chat_gem_result:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    movq %rdi, %r12
    CHECK %r12,.Lg_chat_msg_keys,.Lp_chat_gem_result_unsupported
    GET %r12,.Lk_tool_calls,10
    testq %rax, %rax
    jns .Lp_chat_gem_result_unsupported
    GET %r12,.Lk_tool_call_id,12
    movq %rax, %r13
    movq %rax, %rdi
    call p_kind
    cmpq $J_STRING, %rax
    jne .Lp_chat_gem_result_invalid
    movq %r12, %rdi
    call p_g_extra
    movq %rax, 0(%rsp)
    cmpq $-1, %rax
    je .Lcgres_find
    testq %rax, %rax
    js .Lp_chat_gem_result_done
    CHECK %rax,.Lg_sig_keys,.Lp_chat_gem_result_unsupported
.Lcgres_find:
    xorq %rbp, %rbp
    leaq p_g_map(%rip), %rbx
.Lcgres_loop:
    cmpq p_g_count(%rip), %rbp
    jae .Lp_chat_gem_result_invalid
    cmpq $0, 24(%rbx)
    jne .Lcgres_next
    movq %r13, %rdi
    movq 0(%rbx), %rsi
    call p_g_equal_tokens
    testq %rax, %rax
    jnz .Lcgres_found
.Lcgres_next:
    incq %rbp
    addq $32, %rbx
    jmp .Lcgres_loop
.Lcgres_found:
    movq $1, 24(%rbx)
    OUT "{\"functionResponse\":{"
    cmpq $0, 16(%rbx)
    jne .Lcgres_name
    OUT "\"id\":"
    movq 0(%rbx), %rdi
    call p_raw
    OUT ","
.Lcgres_name:
    OUT "\"name\":"
    movq 8(%rbx), %rdi
    call p_raw
    OUT ",\"response\":"
    GET %r12,.Lk_content,7
    movq %rax, %r14
    movq %rax, %rdi
    call p_g_result_text
    testq %rax, %rax
    js .Lp_chat_gem_result_done
    movq %rax, %r15
    leaq p_string_buf(%rip), %rdi
    movq %rax, %rsi
    leaq p_nested_tokens(%rip), %rdx
    movq $32768, %rcx
    call json_parse
    testq %rax, %rax
    js .Lcgres_wrap
    cmpq $J_OBJECT, p_nested_tokens+JT_KIND(%rip)
    jne .Lcgres_wrap
    leaq p_string_buf(%rip), %rdi
    movq %r15, %rsi
    call p_emit
    jmp .Lcgres_response_end
.Lcgres_wrap:
    OUT "{\"result\":"
    leaq p_string_buf(%rip), %rdi
    movq %r15, %rsi
    call p_escape_bytes
    OUT "}"
.Lcgres_response_end:
    OUT "}"
    movq 0(%rsp), %rdi
    call p_g_emit_signature
    OUT "}"

    jmp .Lp_chat_gem_result_done
.Lp_chat_gem_result_invalid:
    call p_invalid
    jmp .Lp_chat_gem_result_done
.Lp_chat_gem_result_unsupported:
    call p_unsupported
.Lp_chat_gem_result_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_chat_gem_result,.-p_chat_gem_result

.type p_g_replay_parts,@function
p_g_replay_parts:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    # Verify a signed response's visible text before reusing its exact parts.
    movq %rdi, %r12
    movq %rsi, %rdi
    leaq p_string_buf(%rip), %rsi
    movq $1048576, %rdx
    call p_decode
    testq %rax, %rax
    js .Lp_g_replay_parts_unsupported
    movq %rax, %r15
    movq %r12, 0(%rsp)
    movq %r12, %rdi
    call p_kind
    cmpq $J_ARRAY, %rax
    jne .Lp_g_replay_parts_invalid
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    xorq %r14, %r14
    xorq %rbp, %rbp
.Lgrp_loop:
    cmpq %r13, %r12
    jae .Lgrp_compare
    CHECK %r12,.Lg_text_keys,.Lp_g_replay_parts_unsupported
    movq %r12, %rdi
    call p_gem_part_type
    cmpq $1, %rax
    jne .Lp_g_replay_parts_unsupported
    GET %r12,.Lk_text,4
    movq %rax, %rdi
    leaq p_join(%rip), %rsi
    addq %r14, %rsi
    movq $1048576, %rdx
    subq %r14, %rdx
    call p_decode
    testq %rax, %rax
    js .Lp_g_replay_parts_invalid
    addq %rax, %r14
    incq %rbp
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lgrp_loop
.Lgrp_compare:
    cmpq %r14, %r15
    jne .Lp_g_replay_parts_unsupported
    leaq p_string_buf(%rip), %rdi
    leaq p_join(%rip), %rsi
    movq %r14, %rcx
    repe cmpsb
    jne .Lp_g_replay_parts_unsupported
    movq 0(%rsp), %rax
    shlq $5, %rax
    leaq p_tokens(%rip), %rdx
    addq %rax, %rdx
    movq JT_START(%rdx), %rdi
    incq %rdi
    movq JT_END(%rdx), %rsi
    decq %rsi
    subq %rdi, %rsi
    addq p_body(%rip), %rdi
    call p_emit
    movq %rbp, %rax

    jmp .Lp_g_replay_parts_done
.Lp_g_replay_parts_invalid:
    call p_invalid
    jmp .Lp_g_replay_parts_done
.Lp_g_replay_parts_unsupported:
    call p_unsupported
.Lp_g_replay_parts_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_g_replay_parts,.-p_g_replay_parts

.type p_chat_gem_parts,@function
p_chat_gem_parts:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    movq %rdi, %r12
    CHECK %r12,.Lg_chat_msg_keys,.Lp_chat_gem_parts_unsupported
    movq %r12, %rdi
    call p_g_extra
    movq %rax, %r13
    cmpq $-1, %rax
    je .Lcgp_normal
    testq %rax, %rax
    js .Lp_chat_gem_parts_done
    CHECK %r13,.Lg_message_extra_keys,.Lp_chat_gem_parts_unsupported
    GET %r13,.Lk_text_parts,10
    movq %rax, %rbx
    GET %r13,.Lk_signature,17
    movq %rax, %r15
    testq %rbx, %rbx
    js .Lcgp_signature
    testq %r15, %r15
    jns .Lp_chat_gem_parts_unsupported
    OUT "["
    GET %r12,.Lk_content,7
    movq %rax, %rsi
    movq %rbx, %rdi
    call p_g_replay_parts
    movq %rax, %r14
    jmp .Lcgp_calls
.Lcgp_signature:
    testq %r15, %r15
    js .Lcgp_normal
    OUT "[{\"text\":"
    GET %r12,.Lk_content,7
    movq %rax, %rdi
    call p_g_string
    movq %r13, %rdi
    call p_g_emit_signature
    OUT "}"
    movq $1, %r14
    jmp .Lcgp_calls
.Lcgp_normal:
    OUT "["
    GET %r12,.Lk_content,7
    movq %rax, %rdi
    call p_chat_gem_inner
    movq %rax, %r14
.Lcgp_calls:
    GET %r12,.Lk_tool_calls,10
    movq %rax, %rdi
    movq %r14, %rsi
    call p_chat_gem_calls
    movq %rax, %r14
    OUT "]"
    movq %r14, %rax

    jmp .Lp_chat_gem_parts_done
.Lp_chat_gem_parts_invalid:
    call p_invalid
    jmp .Lp_chat_gem_parts_done
.Lp_chat_gem_parts_unsupported:
    call p_unsupported
.Lp_chat_gem_parts_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_chat_gem_parts,.-p_chat_gem_parts

.section .text

.type p_g_schema_bound,@function
p_g_schema_bound:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    movq %rdi, %r12
    movq %rsi, %r13
    xorq %r14, %r14
    leaq .Lg_schema_bounds(%rip), %rbx
.Lgsb_loop:
    cmpb $0, (%rbx)
    je .Lgsb_ok
    xorq %rdx, %rdx
.Lgsb_length:
    cmpb $0, (%rbx,%rdx)
    je .Lgsb_compare
    incq %rdx
    jmp .Lgsb_length
.Lgsb_compare:
    movq %rdx, 0(%rsp)
    movq %r12, %rdi
    movq %rbx, %rsi
    call p_equals
    testq %rax, %rax
    jnz .Lgsb_check
    movq 0(%rsp), %rax
    leaq 1(%rbx,%rax), %rbx
    incq %r14
    jmp .Lgsb_loop
.Lgsb_check:
    movq %r13, %rdi
    call p_kind
    cmpq $J_NUMBER, %rax
    jne .Lp_g_schema_bound_unsupported
    cmpq $6, %r14
    jae .Lgsb_ok
    shlq $5, %r13
    leaq p_tokens(%rip), %rsi
    addq %r13, %rsi
    movq p_body(%rip), %rdi
    call json_u64
    testq %rdx, %rdx
    js .Lp_g_schema_bound_unsupported
.Lgsb_ok:
    xorq %rax, %rax

    jmp .Lp_g_schema_bound_done
.Lp_g_schema_bound_invalid:
    call p_invalid
    jmp .Lp_g_schema_bound_done
.Lp_g_schema_bound_unsupported:
    call p_unsupported
.Lp_g_schema_bound_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_g_schema_bound,.-p_g_schema_bound

.type p_g_result_text,@function
p_g_result_text:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    movq %rdi, %r12
    call p_kind
    cmpq $J_STRING, %rax
    je .Lgrt_string
    cmpq $J_ARRAY, %rax
    jne .Lp_g_result_text_unsupported
    movq %r12, %rdi
    call p_next
    movq %rax, %r13
    incq %r12
    xorq %r14, %r14
.Lgrt_loop:
    cmpq %r13, %r12
    jae .Lgrt_count
    CHECK %r12,.Lg_chat_text_keys,.Lp_g_result_text_unsupported
    GET %r12,.Lk_type,4
    EQ %rax,.Lstr_text,4
    testq %rax, %rax
    jz .Lp_g_result_text_unsupported
    GET %r12,.Lk_extra,13
    testq %rax, %rax
    jns .Lp_g_result_text_unsupported
    GET %r12,.Lk_text,4
    movq %rax, %rdi
    leaq p_string_buf(%rip), %rsi
    addq %r14, %rsi
    movq $1048576, %rdx
    subq %r14, %rdx
    call p_decode
    testq %rax, %rax
    js .Lp_g_result_text_invalid
    addq %rax, %r14
    movq %r12, %rdi
    call p_next
    movq %rax, %r12
    jmp .Lgrt_loop
.Lgrt_count:
    movq %r14, %rax
    jmp .Lp_g_result_text_done
.Lgrt_string:
    movq %r12, %rdi
    leaq p_string_buf(%rip), %rsi
    movq $1048576, %rdx
    call p_decode
    testq %rax, %rax
    js .Lp_g_result_text_invalid

    jmp .Lp_g_result_text_done
.Lp_g_result_text_invalid:
    call p_invalid
    jmp .Lp_g_result_text_done
.Lp_g_result_text_unsupported:
    call p_unsupported
.Lp_g_result_text_done:
    addq $8, %rsp
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    popq %rbp
    ret
.size p_g_result_text,.-p_g_result_text

.endif
