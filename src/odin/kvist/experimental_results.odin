package kvist

import "core:fmt"
import "core:strings"

// A library names the result of its own operation. Keep the qualified
// operation and the type parameters until the outer call binds them.
Associated_Result :: struct {
    operation, receiver: string,
    element: string, // empty when the result only depends on the receiver
}

link_associated_results :: proc(decls: []IR_Decl, definitions: []AST_Decl) -> (Compile_Error, bool) {
    features: Emitter_Features
    e := Emitter{decls = decls, features = &features}
    operations := make(map[string]string)
    defer delete(operations)
    for decl in definitions {
        alias := decl.const_decl
        items := alias.value.items
        err := Compile_Error{span = alias.value.span, source_path = decl.source_path, source_file = decl.source_file}
        if alias.has_ty || len(items) != 2 || items[1].kind != .Symbol {
            err.message = "experimental-result expects one operation in an untyped def"
            return err, false
        }
        operation := map_name(items[1].text)
        contract := operation_contract(&e, operation)
        if contract == nil || !contract.associated {
            err.message = fmt.tprintf("expected an operation with an associated result, got %s", extension_display_name(operation))
            return err, false
        }
        if _, duplicate := operations[alias.name]; duplicate {
            err.message = fmt.tprintf("duplicate associated result %s", extension_display_name(alias.name))
            return err, false
        }
        operations[alias.name] = operation
    }
    for &decl in decls {
        if decl.kind != .Proc || decl.proc_decl.returns.kind != .Single { continue }
        fn := &decl.proc_decl
        ty := fn.returns.single_ty
        open := strings.index(ty, "(")
        name := ty[:open] if open > 0 else ty
        operation, found := operations[name]
        if !found { continue }
        err := Compile_Error{span = decl.span, source_path = decl.source_path, source_file = decl.source_file}
        err.message = fmt.tprintf("%s expects a collection type parameter and a callback result type parameter", extension_display_name(name))
        contract := operation_contract(&e, operation)
        if !contract.with_output { err.message = fmt.tprintf("%s expects a collection type parameter", extension_display_name(name)) }
        if open < 1 || !strings.has_suffix(ty, ")") { return err, false }
        args := split_top_level_commas(ty[open+1:len(ty)-1])
        defer delete(args)
        generics := proc_decl_generic_candidates(fn)
        defer delete(generics)
        if len(args) != (2 if contract.with_output else 1) || !generic_param_in_slice(generics[:], args[0]) { return err, false }
        element := ""
        if contract.with_output {
            element = args[1]
            if !generic_param_in_slice(generics[:], element) { return err, false }
        }
        expected := element if contract.with_output else contract.output
        // The signature must describe an actual operation requirement.
        // A wrapper can forward it without importing the operation itself.
        for r in fn.mapping_requirements {
            if r.operation != operation || r.receiver != args[0] { continue }
            if len(contract.inputs) > 0 {
                if r.callback_index < 0 { continue }
                output, single := proc_type_single_return_type(fn.params[r.callback_index].ty)
                if !single || extension_type_name(output) != expected { continue }
            }
            result := new(Associated_Result)
            result^ = Associated_Result{operation, args[0], element}
            fn.returns.associated = result
            break
        }
        if fn.returns.associated == nil {
            err.message = fmt.tprintf("%s does not match a call to %s with collection %s",
                                     extension_display_name(name), extension_display_name(operation), args[0])
            if len(contract.inputs) > 0 { err.message = fmt.tprintf("%s and callback result %s", err.message, expected) }
            return err, false
        }
    }
    return {}, true
}

// Read the return type from the selected implementation. In particular,
// mapping to Data elements and mapping over Data can have different results.
associated_result_type :: proc(e: ^Emitter, result: ^Associated_Result, names, types: []string) -> string {
    receiver, element := "", ""
    for name, idx in names {
        if name == result.receiver { receiver = types[idx] }
        if name == result.element { element = types[idx] }
    }
    if receiver == "" || (result.element != "" && element == "") { return "" }
    impl, _ := mapping_implementation(e, result.operation, receiver, {})
    if impl == nil { return "" }
    // Substitute all free result parameters together. The callback output
    // and the collection element may have unrelated names in an adapter.
    var_names, var_types: [dynamic]string
    defer delete(var_names)
    defer delete(var_types)
    contract := operation_contract(e, result.operation)
    if contract == nil { return "" }
    source := impl.params[contract.receiver_index].ty
    if type_text_is_slice(source) || type_text_is_fixed_array(source) {
        source_item, _ := collection_element_type(source)
        item, ok := collection_element_type(receiver)
        if !ok { return "" }
        append(&var_names, extension_type_name(source_item))
        append(&var_types, item)
    }
    if result.element != "" {
        output, _ := proc_type_single_return_type(impl.params[0].ty)
        if strings.has_prefix(output, "$") {
            append(&var_names, output[1:])
            append(&var_types, element)
        } else if !callback_type_texts_equivalent(e, output, element) { return "" }
    }
    return substitute_type_names(impl.returns.single_ty, var_names[:], var_types[:])
}
