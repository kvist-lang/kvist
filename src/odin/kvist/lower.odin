package kvist

validate_top_level_order :: proc(program: AST_Program) -> (Compile_Error, bool) {
    seen_package := false
    seen_non_import_decl := false

    for decl in program.decls {
        #partial switch decl.kind {
        case .Package:
            if seen_package {
                return Compile_Error{message = "package declaration must appear exactly once", span = decl.span}, false
            }
            if seen_non_import_decl {
                return Compile_Error{message = "package declaration must be the first declaration", span = decl.span}, false
            }
            seen_package = true
        case .Import:
            if !seen_package {
                return Compile_Error{message = "import requires a preceding package declaration", span = decl.span}, false
            }
            if seen_non_import_decl {
                return Compile_Error{message = "import declarations must appear before other declarations", span = decl.span}, false
            }
        case:
            if !seen_package {
                return Compile_Error{message = "missing package declaration", span = decl.span}, false
            }
            seen_non_import_decl = true
        }
    }

    if !seen_package {
        return Compile_Error{message = "missing package declaration"}, false
    }
    return {}, true
}

lower_program :: proc(program: AST_Program) -> (lowered: IR_Program, err: Compile_Error, ok: bool) {
    err_order, ok_order := validate_top_level_order(program)
    if !ok_order {
        return lowered, err_order, false
    }

    result_types, protocols: [dynamic]AST_Decl
    defer delete(protocols)
    defer delete(result_types)
    for decl in program.decls {
        when CORE_COLLECTIONS {
            if decl.kind == .Const {
                if decl.const_decl.callable_protocol { continue }
                switch decl_head_name(decl.const_decl.value) {
                case "experimental-result":
                    append(&result_types, decl)
                    continue
                case "experimental-protocol":
                    append(&protocols, decl)
                    continue
                }
            }
        }
        append(&lowered.decls, IR_Decl(decl))
    }
    when CORE_COLLECTIONS {
        if issue := lower_callables(&lowered); issue.message != "" { return lowered, issue, false }
        if link_err, linked := link_operation_contracts(lowered.decls[:], protocols[:], result_types[:]); !linked {
            return lowered, link_err, false
        }
        infer_extension_requirements(lowered.decls[:])
        when STANDARD_PROTOCOLS {
            if issue := standard_protocol_requirement_error(lowered.decls[:]); issue.message != "" {
                return lowered, issue, false
            }
        }
        if len(result_types) > 0 {
            if link_err, linked := link_associated_results(lowered.decls[:], result_types[:]); !linked {
                return lowered, link_err, false
            }
        }
    }
    if issue, valid := lower_transform_bindings(lowered.decls[:]); !valid {
        return lowered, issue, false
    }
    if issue, valid := lower_flow_declarations(lowered.decls[:]); !valid {
        return lowered, issue, false
    }
    lowered.direct_returns = index_direct_returns(lowered.decls[:])
    return lowered, {}, true
}
