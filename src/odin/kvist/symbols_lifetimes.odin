package kvist

import "core:fmt"
import "core:os"
import "core:sort"
import "core:strings"
import "base:runtime"

procedure_ownership_contract_detail :: proc(
    contract: ^Procedure_Ownership_Contract,
) -> string {
    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)
    first := true
    if contract.result_flow == .Owned {
        strings.write_string(&builder, "lifetime=result-owned")
        first = false
    } else if contract.result_flow == .Borrowed {
        strings.write_string(&builder, "lifetime=result-borrowed")
        first = false
    }
    if contract.result_uncertain {
        if !first {
            strings.write_byte(&builder, ';')
        }
        strings.write_string(&builder, "result=uncertain")
        first = false
    }
    for field_index in contract.owned_result_fields {
        if !first {
            strings.write_byte(&builder, ';')
        }
        fmt.sbprintf(&builder, "result-field-owned=%d", field_index)
        first = false
    }
    for leaf in contract.owned_result_leaf_fields {
        // A direct leaf is already represented by result-field-owned.
        if !strings.contains(leaf.name, ".") { continue }
        if !first { strings.write_byte(&builder, ';') }
        fmt.sbprintf(&builder, "result-leaf-owned=%s", leaf.name)
        first = false
    }
    if contract.result_fields_uncertain {
        if !first {
            strings.write_byte(&builder, ';')
        }
        strings.write_string(&builder, "result-fields=uncertain")
        first = false
    }
    for idx in contract.consumed_parameters {
        if !first {
            strings.write_byte(&builder, ';')
        }
        fmt.sbprintf(&builder, "consumes=%d", idx)
        first = false
    }
    return strings.to_string(builder)
}

// Keep declaration indices stable for editors. At a call site, the same
// proof is instead projected onto the caller's source argument positions.
named_result_details :: proc(e: ^Emitter, decl: ^Proc_Decl, human := false) -> string {
    if e == nil || !direct_named_return(decl) { return "" }
    out: strings.Builder
    for result, index in decl.returns.named {
        origin := named_result_origin(e, decl, index)
        if !origin.allocated && !origin.literal && !origin.empty && origin.inputs == 0 && origin.changed == "" { continue }
        label := unescape_odin_keyword(result.name)
        if origin.changed != "" {
            if human {
                fmt.sbprintf(&out, "  result %s: uncertain after set! on %s\n", label, origin.changed)
            } else {
                if strings.builder_len(out) > 0 { strings.write_byte(&out, ';') }
                fmt.sbprintf(&out, "result-uncertain=%d;result-reassigned=%d:%s", index, index, origin.changed)
            }
        }
        if !origin.allocated && origin.inputs == 0 && (origin.literal || origin.empty) {
            if human {
                fmt.sbprintf(&out, "  result %s: static storage\n", label)
            } else {
                if strings.builder_len(out) > 0 { strings.write_byte(&out, ';') }
                fmt.sbprintf(&out, "result-static=%d", index)
            }
        }
        if origin.allocated {
            if human {
                detail := "owned, requires delete" if origin.inputs == 0 else "uncertain, may be owned or borrowed"
                if origin.inputs == 0 && origin.literal { detail = "uncertain, may be owned or static" }
                fmt.sbprintf(&out, "  result %s: %s\n", label, detail)
            } else {
                if strings.builder_len(out) > 0 { strings.write_byte(&out, ';') }
                tag := "result-owned" if origin.inputs == 0 && !origin.literal else "result-uncertain"
                fmt.sbprintf(&out, "%s=%d", tag, index)
            }
        }
        if origin.inputs == 0 { continue }
        possible := origin.allocated || origin.empty || origin.literal || origin.changed != "" || (origin.inputs & (origin.inputs-1)) != 0
        for param, i in decl.params {
            if origin.inputs & (u64(1) << uint(i)) == 0 { continue }
            if human {
                verb := "may borrow" if possible else "borrows"
                fmt.sbprintf(&out, "  result %s: %s %s", label, verb, unescape_odin_keyword(param.name))
                if origin.field != "" { fmt.sbprintf(&out, ".%s", origin.field) }
                strings.write_byte(&out, '\n')
            } else {
                if strings.builder_len(out) > 0 { strings.write_byte(&out, ';') }
                tag := "result-may-borrow" if possible else "result-borrowed"
                fmt.sbprintf(&out, "%s=%d:%d", tag, index, i)
                if origin.field != "" { fmt.sbprintf(&out, ";result-borrow-field=%d:%d:%s", index, i, origin.field) }
            }
        }
    }
    return strings.to_string(out)
}

symbols_proc_lifetime_detail :: proc(decl: ^Proc_Decl, e: ^Emitter = nil) -> string {
    contract := procedure_ownership_contract(decl)
    defer procedure_ownership_contract_delete(&contract)
    named := named_result_details(e, decl)
    if named == "" { return procedure_ownership_contract_detail(&contract) }
    // A whole-procedure label would incorrectly describe all siblings.
    contract.result_flow = .Unknown
    other := procedure_ownership_contract_detail(&contract)
    if other == "" { return named }
    return fmt.tprintf("%s;%s", named, other)
}

lifetime_type_is_relevant :: proc(ty: string) -> bool {
    text := strings.trim_space(ty)
    return text == "Data" ||
           text == "string" ||
           text == "cstring" ||
           text == "rawptr" ||
           type_text_is_slice_or_fixed_array(text) ||
           type_text_is_dynamic_array(text) ||
           type_text_is_map(text) ||
           strings.has_prefix(text, "^")
}

// Use the same per-result proof as emission and package invalidation.
// The generated name identifies the exact call even for a private helper.
lifetimes_nested_cleanup :: proc(e: ^Emitter, decl: ^Proc_Decl) -> string {
    if !EXPERIMENTAL_EXTENSIONS || e == nil { return "" }
    builder: strings.Builder
    defer strings.builder_destroy(&builder)
    for index in 0..<result_dependency_count(decl) {
        if !nested_array_type(result_dependency_type(decl, index)) { continue }
        cleanup, mixed := nested_result_slot_cleanup(e, decl, index)
        if cleanup == "" && !mixed { continue }
        strings.write_string(&builder, "  result")
        if decl.returns.kind == .Named {
            fmt.sbprintf(&builder, " %s", unescape_odin_keyword(decl.returns.named[index].name))
        }
        if mixed {
            strings.write_string(&builder, " cleanup: inconsistent across return paths\n")
            continue
        }
        fmt.sbprintf(&builder, " cleanup: %s", cleanup)
        if idx, ok := e.proc_indices[cleanup]; ok {
            target := &e.decls[idx]
            if target.source_path != "" && target.source_file != "" {
                line, col, _, _ := source_position(target.source_file, target.span.start)
                fmt.sbprintf(&builder, " (%s:%d:%d)", target.source_path, line, col)
            }
        }
        strings.write_byte(&builder, '\n')
    }
    return strings.clone(strings.to_string(builder), context.temp_allocator)
}

lifetimes_write_proc :: proc(
    builder: ^strings.Builder,
    name: string,
    decl: ^Proc_Decl,
    e: ^Emitter = nil,
) {
    contract := procedure_ownership_contract(decl, e)
    defer procedure_ownership_contract_delete(&contract)
    cleanup := lifetimes_nested_cleanup(e, decl)
    named := named_result_details(e, decl, human = true)
    relevant := named != "" || cleanup != "" || procedure_ownership_contract_has_facts(&contract)
    if !relevant {
        for param in decl.params {
            if lifetime_type_is_relevant(param.ty) {
                relevant = true
                break
            }
        }
    }
    if !relevant && decl.returns.kind == .Single {
        relevant = lifetime_type_is_relevant(decl.returns.single_ty)
    }
    if !relevant {
        return
    }

    display_name, display_allocated := strings.replace_all(unescape_odin_keyword(name), "_", "-")
    if display_allocated {
        defer delete(display_name)
    }
    signature := symbols_proc_signature(display_name, decl^)
    defer delete(signature)
    fmt.sbprintf(builder, "%s\n  %s\n", display_name, signature)

    borrowed_result := contract.result_flow == .Borrowed
    owned_result := contract.result_flow == .Owned
    if decl.returns.kind == .Single && lifetime_type_is_relevant(decl.returns.single_ty) {
        if decl.returns.single_ty == "Data" && borrowed_result {
            strings.write_string(builder, "  result: caller-owned Data reference; the compiler retains the borrowed source at the return boundary\n")
        } else if decl.returns.single_ty == "Data" && owned_result {
            strings.write_string(builder, "  result: caller-owned Data reference; every inferred return path already produces a new reference\n")
        } else if owned_result {
            strings.write_string(builder, "  result: owned; every inferred return path produces a new value\n")
        } else if borrowed_result {
            strings.write_string(builder, "  result: borrowed; the return aliases an input or a known foreign view\n")
        } else if contract.result_uncertain {
            strings.write_string(builder, "  result: uncertain across return paths; automatic caller cleanup is not inserted\n")
        } else {
            strings.write_string(builder, "  result: explicit/unknown; Kvist does not infer transfer at this boundary\n")
        }
    }

    strings.write_string(builder, named)
    strings.write_string(builder, cleanup)
    if len(contract.owned_result_leaf_fields) > 0 {
        for leaf in contract.owned_result_leaf_fields {
            fmt.sbprintf(
                builder,
                "  result field %s: owned; ownership transfers to the caller and automatic scoped cleanup is available\n",
                leaf.name,
            )
        }
    } else if len(contract.owned_result_fields) > 0 {
        return_struct, ok_struct := proc_single_struct_return(e, decl)
        for field_index in contract.owned_result_fields {
            if ok_struct && field_index >= 0 &&
               field_index < len(return_struct.fields) {
                fmt.sbprintf(
                    builder,
                    "  result field %s: owned; ownership transfers to the caller and automatic scoped cleanup is available\n",
                    return_struct.fields[field_index].name,
                )
            } else {
                fmt.sbprintf(
                    builder,
                    "  result field #%d: owned; ownership transfers to the caller and automatic scoped cleanup is available\n",
                    field_index,
                )
            }
        }
    }
    if contract.result_fields_uncertain {
        strings.write_string(
            builder,
            "  result fields: uncertain across returns or mutations; automatic caller cleanup is not inserted\n",
        )
    }

    for param, idx in decl.params {
        if !lifetime_type_is_relevant(param.ty) {
            continue
        }
        if procedure_deletes_native_pointee(e, decl, param) {
            fmt.sbprintf(builder, "  %s: borrowed pointer, deletes the native value it points to\n",
                         unescape_odin_keyword(param.name))
        } else if procedure_ownership_contract_consumes(&contract, idx) {
            fmt.sbprintf(
                builder,
                "  %s: consumed; the body explicitly deletes it or transfers it through an owned result\n",
                unescape_odin_keyword(param.name),
            )
        } else {
            fmt.sbprintf(
                builder,
                "  %s: borrowed; no consuming path was inferred\n",
                unescape_odin_keyword(param.name),
            )
        }
    }
    strings.write_byte(builder, '\n')
}

lifetimes_source :: proc(source: string) -> (output: string, err: Compile_Error, ok: bool) {
    result_allocator := context.allocator
    old_allocator := context.allocator
    temp_scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(temp_scope)
    context.allocator = context.temp_allocator
    defer context.allocator = old_allocator

    forms, err_forms, ok_forms := read_kvist_top_forms(source)
    if !ok_forms {
        return "", clone_compile_error(err_forms, result_allocator), false
    }
    defer delete_borrowed_cst_top_form_slice(&forms)

    program, err_program, ok_program := parse_program(forms[:])
    if !ok_program {
        return "", clone_compile_error(err_program, result_allocator), false
    }
    lowered, err_lower, ok_lower := lower_program(program)
    if !ok_lower {
        return "", clone_compile_error(err_lower, result_allocator), false
    }

    features := Emitter_Features{}
    import_cache := Emitter_Import_Cache{}
    defer emitter_import_cache_delete(&import_cache)
    emitter := analyze_lifetime_decls(lowered.decls[:], &features, &import_cache, lowered.direct_returns)

    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)
    strings.write_string(
        &builder,
        "Inferred lifetime boundaries (no source annotations):\n\n",
    )
    for &decl in emitter.decls {
        if decl.kind != .Proc {
            continue
        }
        lifetimes_write_proc(
            &builder,
            decl.proc_decl.name,
            &decl.proc_decl,
            &emitter,
        )
    }
    return strings.clone(strings.to_string(builder), result_allocator), {}, true
}

lifetimes_path :: proc(path: string) -> (output: string, err: Compile_Error, ok: bool) {
    result_allocator := context.allocator
    old_allocator := context.allocator
    temp_scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(temp_scope)
    context.allocator = context.temp_allocator
    defer context.allocator = old_allocator

    program, err_program, ok_program := load_path_program(path)
    if !ok_program {
        return "", clone_compile_error(err_program, result_allocator), false
    }
    lowered, err_lower, ok_lower := lower_program(program)
    if !ok_lower {
        return "", clone_compile_error(err_lower, result_allocator), false
    }

    features := Emitter_Features{}
    import_cache := Emitter_Import_Cache{}
    defer emitter_import_cache_delete(&import_cache)
    emitter := analyze_lifetime_decls(lowered.decls[:], &features, &import_cache, lowered.direct_returns)

    canonical_path, canonical_err := os.get_absolute_path(path, context.allocator)
    if canonical_err != nil {
        canonical_path = path
    }
    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)
    strings.write_string(
        &builder,
        "Inferred lifetime boundaries (no source annotations):\n\n",
    )
    for &decl in emitter.decls {
        if decl.kind != .Proc {
            continue
        }
        if decl.source_path != "" {
            decl_path, decl_path_err := os.get_absolute_path(decl.source_path, context.allocator)
            same_file := decl_path_err == nil && decl_path == canonical_path
            if decl_path_err == nil {
                delete(decl_path)
            }
            if !same_file {
                continue
            }
        }
        lifetimes_write_proc(
            &builder,
            decl.proc_decl.name,
            &decl.proc_decl,
            &emitter,
        )
    }
    return strings.clone(strings.to_string(builder), result_allocator), {}, true
}
