package kvist

import "core:fmt"
import "core:strings"

// The receiver fixes the associated result. An operation's concrete
// arguments are ordinary constraints, never additional dispatch slots.
// Check known scalar and record arguments without rejecting contextual
// literals, union injection or expressions left for Odin to type.
lookup_argument_error :: proc(e: ^Emitter, form: CST_Form, params: []Param) -> Compile_Error {
    args := form.items[1:]
    if len(args) != len(params) { return {} }
    for p, i in params {
        if type_text_is_proc(p.ty) || strings.contains(p.ty, "$") { continue }
        expected := resolve_callback_type_aliases(e, p.ty)
        defer delete(expected)
        if _, record := find_struct_decl(e, expected); !record && !type_text_is_plain_value_scalar(expected) { continue }
        actual, known := obvious_form_type(e, args[i])
        if !known || actual == "" || callback_type_texts_equivalent(e, expected, actual) ||
           form_accepts_expected_numeric_type(e, args[i], expected) { continue }
        return {message = fmt.tprintf("%s argument %d (%s) expected %s, got %s",
                 extension_display_name(form.items[0].text), i+1, p.name,
                 extension_display_name(expected), extension_display_name(actual)), span = args[i].span}
    }
    return {}
}

// A protocol operation can arrive as a static callback. The concrete
// signature now gives us its receiver and key independently. Use the
// same adapter as a direct call, including adapters in another package.
// Only plain results can cross this callback boundary without a policy
// for transferring ownership.
prepare_lookup_callbacks :: proc(e: ^Emitter, original, concrete: ^Proc_Decl, call: ^CST_Form) -> Compile_Error {
    args := call.items[1:]
    if len(args) > len(concrete.params) || len(original.params) != len(concrete.params) { return {} }
    params := concrete.params[:]
    inferred: [dynamic]Param
    defer delete(inferred)
    copied := false
    for arg, i in args {
        if arg.kind != .Symbol || !type_text_is_proc(params[i].ty) { continue }
        name := map_name(arg.text)
        defer delete(name)
        group, known := find_overload_decl(e, name)
        if !known || group.operation == nil { continue }
        scalar := scalar_method_callback(group)
        if group.operation.item_slot == 0 && !scalar { continue }
        if _, local := lookup_local_type(e, name); local { continue }
        // A generic library may accept just a function. In that case the
        // other arguments supply the signature without a protocol parameter.
        // Copy only calls that actually pass a method, never the shared CST.
        if !copied {
            if first_keyword_arg_tail_start(args) >= 0 { return {} }
            if original == concrete {
                valid: bool
                inferred, _, valid = proc_decl_specialized_signature_for_args(e, original, args)
                if !valid { return {message = "cannot infer method callback signature", span = arg.span} }
                params = inferred[:]
            }
            if len(original.mapping_requirements) == 0 {
                // prepare_mapping_call already owns a copy for constrained calls.
                items := call.items
                call.items = nil
                append(&call.items, ..items[:])
            }
            copied = true
        }
        p := params[i]
        if !static_proc_param(p) {
            return {message = fmt.tprintf("pass %s to a static callback parameter such as $%s", group.operation.source_name, p.name), span = args[i].span}
        }
        op := group.operation
        inputs, valid := proc_type_param_types(p.ty)
        defer delete(inputs)
        if !valid || len(inputs) != len(op.params) {
            return {message = fmt.tprintf("%s expects %d arguments", op.source_name, len(op.params)), span = args[i].span}
        }
        if scalar {
            output, single := proc_type_single_return_type(p.ty)
            if !single { return {message = "method requires a single callback result", span = arg.span} }
            selected, issue := resolve_mapping_callback(e, arg, "", inputs[:], output, true)
            if issue.message != "" { return issue }
            call.items[i+1].text = selected.member
            continue
        }
        // Parsing guarantees one receiver in op.params. The linker
        // verifies identical parameter counts on all its adapters.
        receiver := inputs[op.receiver_index]
        member, _ := operation_member_for_type(e, group, receiver)
        if member == nil {
            return {message = fmt.tprintf("no implementation of %s for %s", op.source_name, extension_display_name(receiver)), span = args[i].span}
        }
        for input, j in inputs {
            expected := member.params[j].ty
            if callback_type_texts_equivalent(e, expected, input) { continue }
            span := args[i].span
            // When a standalone argument binds the key, report the
            // mismatch there, even if the callback appears before it.
            raw, _ := proc_type_param_types(original.params[i].ty)
            defer delete(raw)
            if j < len(raw) {
                for param, k in original.params {
                    if k < len(args) && (strings.has_prefix(param.ty, "$") || strings.has_prefix(raw[j], "$")) &&
                       extension_type_name(param.ty) == extension_type_name(raw[j]) {
                        span = args[k].span
                        break
                    }
                }
            }
            return {message = fmt.tprintf("%s argument %d (%s) expected %s, got %s", op.source_name, j+1, op.params[j].name,
                       extension_display_name(expected), extension_display_name(input)), span = span}
        }
        results, parsed := proc_type_return_types(p.ty)
        defer delete(results)
        if !parsed || len(results) != len(member.returns.named) {
            return {message = fmt.tprintf("%s returns %d results", op.source_name, len(member.returns.named)), span = args[i].span}
        }
        for field, j in member.returns.named {
            ty := resolve_callback_type_aliases(e, field.ty)
            defer delete(ty)
            if !callback_type_texts_equivalent(e, ty, results[j]) {
                return {message = fmt.tprintf("%s result %d expected %s, got %s", op.source_name, j+1,
                           extension_display_name(results[j]), extension_display_name(ty)), span = args[i].span}
            }
            if !type_text_is_plain_value(e, ty) {
                return {message = "operation callbacks require plain results", span = args[i].span}
            }
        }
        if err, ok := validate_callback_decl(e, member, args[i].span); !ok { return err }
        if _, hidden := lookup_local_type(e, member.name); hidden {
            return {message = fmt.tprintf("a local hides the selected implementation of %s", op.source_name), span = args[i].span}
        }
        if e.call_inspection != nil {
            inspect_call_use(e, args[i].span, "selected", member.name, mapping_method_label(op))
        }
        call.items[i+1].text = member.name
    }
    return {}
}

// A static reader returning (V, bool) can produce a borrowed view or an
// owner even on a miss. A generic procedure choosing between that slot
// and a V argument has no transfer contract for either path. Check the
// actual item type also for ordinary functions, before Odin specializes
// the wrapper. Protocol methods already enforce this at registration.
validate_lookup_fallback :: proc(
    e: ^Emitter, callee: ^Proc_Decl, args: []CST_Form, resolution: Keyword_Args_Call_Resolution,
) -> Compile_Error {
    if resolution.mode == .Ambiguous { return {} }
    if err := validate_optional_text_readers(e, callee, args); err.message != "" { return err }
    if callee.returns.kind != .Single { return {} }
    result := extension_type_name(callee.returns.single_ty)
    for &p, i in callee.params {
        if !static_proc_param(p) || !strings.contains(p.ty, "$") { continue }
        slots, parsed := proc_type_return_types(p.ty)
        defer delete(slots)
        if !parsed || len(slots) != 2 || slots[1] != "bool" || extension_type_name(slots[0]) != result { continue }
        // A reducing step returns its accumulator. Its seed and stop flag
        // have a separate contract from a value produced by a reader.
        inputs, valid := proc_type_param_types(p.ty)
        defer delete(inputs)
        if !valid || (len(inputs) > 0 && extension_type_name(inputs[0]) == result) { continue }
        fallback := false
        for param in callee.params {
            if extension_type_name(param.ty) == result { fallback = true; break }
        }
        if !fallback { continue }
        generics := proc_decl_generic_candidates(callee)
        defer delete(generics)
        if !generic_param_in_slice(generics[:], result) { continue }
        params, returns, known := proc_decl_specialized_signature_for_args(e, callee, args)
        defer delete(params)
        if known && type_text_is_plain_value(e, returns.single_ty) { continue }
        positional := resolution.split if resolution.mode == .Named else len(args)
        arg := static_transform_argument(args, positional, i, &p)
        return {message = "a generic lookup with a fallback requires a plain result. Bind the reader's value and status directly and handle storage on both paths", span = arg.span}
    }
    return {}
}
