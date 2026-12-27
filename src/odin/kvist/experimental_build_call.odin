package kvist

import "core:fmt"
import "core:strings"

// The legacy build-call form is specific to derivations. Typed macro arguments
// and comptime share its bounded analyzer and evaluator independently.
EXPERIMENTAL_BUILD_CALL :: EXPERIMENTAL_DERIVATION && #config(KVIST_EXPERIMENTAL_BUILD_CALL, false)
BUILD_MAX_FRAMES :: 32
BUILD_MAX_STEPS :: 4096
BUILD_MAX_ARGS :: 4

build_scalar_type :: proc(ty: string) -> bool {
    return ty == "string" || ty == "bool" || ty == "int"
}

Build_Helpers :: struct {
    procedures: map[string]CST_Top_Form,
    string_imports: map[string]bool,
    plans: map[string]^Build_Plan,
    stack: [dynamic]string,
    scratch: [dynamic]Build_Value,
    imported_macro: bool,
    case_shadowed: bool,
    needs_wide_int: bool,
    core_ops: map[string]Build_String_Op,
}

Build_Plan :: struct {
    declaration: Proc_Decl,
    source: CST_Top_Form,
    jumps: []Build_Jump,
    ir: Semantic_Expression_IR,
    callees: map[string]^Build_Plan,
    slot_sources: []int,
    frames, steps: int,
}

build_helpers_delete :: proc(helpers: ^Build_Helpers) {
    for _, plan in helpers.plans {
        build_plan_delete(plan)
        free(plan)
    }
    delete(helpers.scratch)
    delete(helpers.stack)
    delete(helpers.string_imports)
    delete(helpers.core_ops)
    delete(helpers.procedures)
    delete(helpers.plans)
}

build_plan_delete :: proc(plan: ^Build_Plan) {
    semantic_expression_ir_delete(&plan.ir)
    delete(plan.jumps)
    delete(plan.slot_sources)
    delete(plan.callees)
}

Build_Expression_Check :: struct {
    remaining: int,
    calls: [dynamic]CST_Form,
    raw: bool,
    reason: string,
}

// Collect every call site, including duplicates and both branches, before
// descending into other procedures. Never interleave the two recursion limits.
check_build_expression :: proc(
    helpers: ^Build_Helpers, form: CST_Form, check: ^Build_Expression_Check, depth := 0,
) -> bool {
    if check.remaining <= 0 || depth > 64 { return false }
    check.remaining -= 1
    // Lexical visibility and types of locals are checked by the semantic
    // analyzer below. It has no recent results or global bindings.
    if form.kind == .String || form.kind == .Bool || form.kind == .Symbol { return true }
    if form.kind == .Number {
        _, valid := repl_plan_parse_int(form.text)
        return valid
    }
    head := decl_head_name(form)
    if check.raw && head == "case" { return check_build_case(helpers, form, check, depth) }
    switch head {
    case "let":
        if len(form.items) != 3 || form.items[1].kind != .Vector { return false }
        bindings, _, valid := parse_let_bindings(form.items[1])
        defer delete(bindings)
        if !valid { return false }
        for b in bindings {
            if b.name == "" || b.is_destructure || b.is_data_destructure || b.is_result_binding ||
               b.deferred_delete || b.err_deferred_delete || b.defer_with_cleanup || b.or_modifier != "" ||
               (b.is_typed && !build_scalar_type(b.ty)) { return false }
            if !check_build_expression(helpers, b.value, check, depth+1) { return false }
        }
        return check_build_expression(helpers, form.items[2], check, depth+1)
    case "+", "*", "/", "%", "and", "or":
        if len(form.items) < 3 { return false }
    case "-":
        if len(form.items) < 2 { return false }
    case "not":
        if len(form.items) != 2 { return false }
    case "if":
        if len(form.items) != 4 { return false }
    case "=", "==", "!=", "<", ">", "<=", ">=":
        if len(form.items) != 3 { return false }
    case "":
        return false
    case:
        if len(form.items) > BUILD_MAX_ARGS+1 || form.items[0].local_call { return false }
        if build_string_op(helpers, form) == .None { append(&check.calls, form.items[0]) }
    }
    for item in form.items[1:] {
        if !check_build_expression(helpers, item, check, depth+1) { return false }
    }
    return true
}

build_helper_label :: proc(name: string) -> string {
    label, _ := strings.replace_all(name, "__", ".", context.temp_allocator)
    return label
}

prepare_build_plan :: proc(helpers: ^Build_Helpers, reference: CST_Form, imported: bool, legacy := false) -> (^Build_Plan, string) {
    name := reference.text
    top, found := helpers.procedures[name]
    form := top.form
    // Check visibility even on a cache hit. A trusted expansion may already
    // have prepared a private helper whose internal spelling a caller guessed.
    // Calls from imported code must also have passed package resolution.
    // A missing library helper must never bind to an entry-file procedure.
    if !found || reference.local_call || unresolved_package_name(form, reference) || (imported && reference.source_text == "") {
        if legacy && len(helpers.stack) == 0 {
            return nil, fmt.tprintf("build-call needs an ordinary defn available before derivation: %s", build_helper_label(name))
        }
        return nil, fmt.tprintf("unsupported call to %s", build_helper_label(name))
    }
    if plan, prepared := helpers.plans[name]; prepared { return plan, "" }
    if contains_text(helpers.stack[:], name) {
        path: [dynamic]string
        defer delete(path)
        for entry in helpers.stack { append(&path, build_helper_label(entry)) }
        append(&path, build_helper_label(name))
        label := "build-call" if legacy else "compile-time call"
        return nil, fmt.tprintf("cyclic %s: %s", label, strings.join(path[:], " -> ", context.temp_allocator))
    }
    if len(helpers.stack) >= BUILD_MAX_FRAMES { return nil, "call depth exceeds 32 helpers" }
    append(&helpers.stack, name)
    defer pop(&helpers.stack)

    // Use the ordinary declaration parser, including docstrings and directives.
    decl, _, parsed := parse_decl(top)
    helper := decl.proc_decl
    if !parsed || len(helper.params) > BUILD_MAX_ARGS || len(helper.body) != 1 ||
       helper.returns.kind != .Single || !build_scalar_type(helper.returns.single_ty) ||
       helper.calling_convention != "" || len(helper.where_constraints) != 0 {
        return nil, fmt.tprintf("invalid signature or body of %s", build_helper_label(name))
    }
    for param in helper.params {
        if !build_scalar_type(param.ty) || param.has_default || param.mutable {
            return nil, fmt.tprintf("invalid parameter %s in %s", param.name, build_helper_label(name))
        }
    }
    plan := new(Build_Plan)
    plan.declaration = helper
    plan.source = top
    expected := semantic_value_kind_for_type(helper.returns.single_ty)
    failure := plan_build_expression(helpers, plan, helper.body[0], expected, form.items[1].source_text != "", legacy)
    if failure != "" {
        build_plan_delete(plan)
        free(plan)
        return nil, failure
    }
    helpers.plans[name] = plan
    return plan, ""
}

// A root expression has no parameters or frame of its own. Only named
// procedures are cached, so each caller keeps its own spans and expected type.
plan_build_expression :: proc(
    helpers: ^Build_Helpers, plan: ^Build_Plan, expr: CST_Form, expected: Semantic_Value_Kind, imported: bool, legacy := false,
) -> string {
    helper := &plan.declaration
    is_helper := len(plan.source.form.items) != 0
    label := build_helper_label(plan.source.form.items[1].text) if is_helper else "compile-time expression"
    check := Build_Expression_Check{remaining = 512, raw = !legacy}
    defer delete(check.calls)
    if !check_build_expression(helpers, expr, &check) {
        if check.reason != "" { return fmt.tprintf("%s in %s", check.reason, label) }
        return fmt.tprintf("unsupported or excessive expression in %s", label)
    }

    // Give the ordinary semantic analyzer only verified direct dependencies.
    // A repeated edge shares the plan but still incurs its full execution cost.
    decls: [dynamic]IR_Decl
    names: [dynamic]string
    defer delete(decls)
    defer delete(names)
    plan.frames, plan.steps = int(is_helper), 512 - check.remaining
    for call in check.calls {
        child, failure := prepare_build_plan(helpers, call, imported, legacy)
        if child == nil { return failure }
        plan.steps += child.steps
        plan.frames = max(plan.frames, child.frames + int(is_helper))
        if plan.steps > BUILD_MAX_STEPS { return "evaluation exceeds 4096 expression visits" }
        if plan.frames > BUILD_MAX_FRAMES { return "call depth exceeds 32 helpers" }
        resolved := child.declaration.name
        if existing, seen := plan.callees[resolved]; seen {
            if existing != child { return fmt.tprintf("ambiguous helper %s", build_helper_label(call.text)) }
            continue
        }
        plan.callees[resolved] = child
        append(&decls, IR_Decl{kind = .Proc, proc_decl = child.declaration})
        append(&names, resolved)
    }
    features: Emitter_Features
    emitter := Emitter{features = &features, decls = decls[:]}
    defer delete(emitter.local_types)
    analyzer := Repl_Semantic_Analyzer{
        emitter = &emitter, next_local = len(helper.params), program_proc_names = names[:],
        build_helpers = helpers, raw_build_case = check.raw,
    }
    for param, i in helper.params {
        kind := semantic_value_kind_for_type(param.ty)
        bind_local_type(&emitter, param.name, param.ty)
        append(&analyzer.locals, Repl_Semantic_Local{name = param.name, slot = i, value = {kind = kind}})
        append(&analyzer.local_kinds, kind)
    }
    defer delete(analyzer.locals)
    defer delete(analyzer.local_kinds)
    root, valid := semantic_analyze_expr(&analyzer, expr, expected)
    if !valid || (expected != .Invalid && analyzer.ir.expressions[root].value.kind != expected) {
        semantic_expression_ir_delete(&analyzer.ir)
        return fmt.tprintf("ill-typed expression in %s", label)
    }
    analyzer.ir.result_expr = root
    plan.ir = analyzer.ir
    // Slots are unique even across nested let scopes. A read can reuse
    // the immutable initializer directly, regardless of binding order.
    if len(plan.ir.bindings) > 0 {
        plan.slot_sources = make([]int, analyzer.next_local)
        for binding in plan.ir.bindings { plan.slot_sources[binding.slot] = binding.value_expr }
    }
    plan.jumps = build_control_flow(&plan.ir)
    return ""
}

Build_Value :: struct { text: string, number: int, flag: bool }

Build_Jump :: struct {
    when_true, when_false: int,
}

// Within a typed expression each child subtree is contiguous and ends at
// the child's result index. Both branches were checked and budgeted, but
// only the selected subtree may execute. All control transfers go forward.
build_control_flow :: proc(ir: ^Semantic_Expression_IR) -> []Build_Jump {
    jumps: []Build_Jump
    for expr, i in ir.expressions {
        if expr.kind != .If && expr.kind != .And && expr.kind != .Or { continue }
        if jumps == nil { jumps = make([]Build_Jump, len(ir.expressions)) }
        children := ir.child_indices[expr.children_start:][:expr.children_count]
        if expr.kind == .If {
            jumps[children[0]].when_false = children[1] + 1
            jumps[children[1]] = {i, i}
        } else {
            for child in children[:len(children)-1] {
                if expr.kind == .And { jumps[child].when_false = i }
                else { jumps[child].when_true = i }
            }
        }
    }
    return jumps
}

build_evaluation_error :: proc(plan: ^Build_Plan, expr: Semantic_Expr, reason: string, legacy: bool) -> Compile_Error {
    if len(plan.source.form.items) == 0 {
        return {message = fmt.tprintf("compile-time expression: %s", reason), span = expr.span}
    }
    label := build_helper_label(plan.source.form.items[1].text)
    return Compile_Error{
        message = fmt.tprintf("%s: %s in %s", "build-call" if legacy else "compile-time call", reason, label),
        note = compile_note("string operation evaluated here" if expr.kind == .Build_String else "arithmetic expression evaluated here", plan.source, expr.span),
    }
}

// A final boolean or small number can depend on a wider intermediate.
// Track each executed operation, including every step of a variadic fold.
build_check_width :: proc(wide: ^bool, n: int) {
    if n < int(min(i32)) || n > int(max(i32)) { wide^ = true }
}

// A callee uses the tail of its caller's scratch space. All local values
// borrow from literals, arguments or shared storage for this evaluation.
evaluate_build_plan :: proc(
    plan: ^Build_Plan, args: []Build_Value, scratch: []Build_Value, wide: ^bool, storage: ^Build_String_Storage, legacy := false,
) -> (Build_Value, Compile_Error, bool) {
    ir := &plan.ir
    if len(ir.expressions) > len(scratch) { return {}, {message = "compile-time expression budget exhausted"}, false }
    values := scratch[:len(ir.expressions)]
    for i := 0; i < len(ir.expressions); {
        expr := ir.expressions[i]
        children := ir.child_indices[expr.children_start:][:expr.children_count]
        #partial switch expr.kind {
        case .Local:
            if expr.operand < len(args) {
                values[i] = args[expr.operand]
            } else {
                values[i] = values[plan.slot_sources[expr.operand]]
            }
        case .Let:
            values[i] = values[expr.body]
        case .Bool_Literal:
            values[i].flag = expr.value.bool_value
        case .Int_Literal:
            values[i].number = expr.value.int_value
            build_check_width(wide, values[i].number)
        case .Not:
            values[i].flag = !values[children[0]].flag
        case .And, .Or:
            conjunction := expr.kind == .And
            values[i].flag = conjunction
            for child in children {
                if values[child].flag != conjunction {
                    values[i].flag = !conjunction
                    break
                }
            }
        case .String_Literal:
            values[i].text = expr.string_value
        case .Build_String:
            result, failure := evaluate_build_string(Build_String_Op(expr.operand), values, children, storage)
            if failure != "" { return {}, build_evaluation_error(plan, expr, failure, legacy), false }
            if expr.value.kind == .Int { build_check_width(wide, result.number) }
            values[i] = result
        case .Program_Call:
            child := plan.callees[expr.resolved_name]
            if child == nil || len(children) != len(child.declaration.params) {
                return {}, {message = "unresolved compile-time dependency"}, false
            }
            inputs: [BUILD_MAX_ARGS]Build_Value
            for index, j in children { inputs[j] = values[index] }
            result, err, ok := evaluate_build_plan(child, inputs[:len(children)], scratch[len(values):], wide, storage, legacy)
            if !ok { return {}, err, false }
            values[i] = result
        case .If:
            branch := 1 if values[children[0]].flag else 2
            values[i] = values[children[branch]]
        case .Equal, .Not_Equal:
            left, right := values[children[0]], values[children[1]]
            equal: bool
            #partial switch ir.expressions[children[0]].value.kind {
            case .String: equal = left.text == right.text
            case .Bool: equal = left.flag == right.flag
            case .Int: equal = left.number == right.number
            case: return {}, {message = "unsupported compile-time comparison"}, false
            }
            values[i].flag = equal if expr.kind == .Equal else !equal
        case .Less, .Less_Equal, .Greater, .Greater_Equal:
            a, b := values[children[0]].number, values[children[1]].number
            #partial switch expr.kind {
            case .Less:          values[i].flag = a < b
            case .Less_Equal:    values[i].flag = a <= b
            case .Greater:       values[i].flag = a > b
            case .Greater_Equal: values[i].flag = a >= b
            }
        case .Add, .Subtract, .Multiply, .Divide, .Modulo:
            acc := values[children[0]].number
            start := 1
            if len(children) == 1 { acc, start = 0, 0 } // unary minus
            for child in children[start:] {
                b := values[child].number
                value, ok := semantic_checked_integer(expr.kind, acc, b)
                if !ok {
                    reason := "integer overflow"
                    if b == 0 && expr.kind == .Divide { reason = "division by zero" }
                    if b == 0 && expr.kind == .Modulo { reason = "remainder by zero" }
                    return {}, build_evaluation_error(plan, expr, reason, legacy), false
                }
                build_check_width(wide, value)
                acc = value
            }
            values[i].number = acc
        case: return {}, {message = "unsupported compile-time expression"}, false
        }
        next := i + 1
        if plan.jumps != nil {
            jump := plan.jumps[i]
            target := jump.when_true if values[i].flag else jump.when_false
            if target != 0 { next = target }
        }
        i = next
    }
    return values[ir.result_expr], {}, true
}

// A macro parameter may contain literal syntax. Never evaluate arbitrary
// caller syntax as an expression in the helper's environment.
build_argument :: proc(value: ^Macro_Value, ty: string) -> (Build_Value, bool) {
    switch ty {
    case "int":
        number, ok := macro_index_value(value^)
        return {number = number}, ok
    case "bool":
        if value.kind == .Form && value.form.kind == .Bool { return {flag = value.form.text == "true"}, true }
        if value.kind == .Bool { return {flag = value.bool_value}, true }
    case "string":
        if value.kind == .Form && value.form.kind == .String {
            text := unquote_string(value.form.text)
            macro_value_delete_backing(value)
            value^ = macro_owned_string_value(text)
        }
        if value.kind == .String { return {text = value.string_value}, true }
    }
    return {}, false
}

macro_build_call :: proc(form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding) -> (Macro_Value, Compile_Error, bool) {
    err := Compile_Error{message = "build-call expects a helper and 1 to 4 scalar arguments inside derive", span = macro_generated_span(form.span)}
    if active_derivation == nil || len(form.items) < 3 || len(form.items) > BUILD_MAX_ARGS+2 || form.items[1].kind != .Symbol { return {}, err, false }
    return invoke_macro_helper(active_derivation.helpers, form, macros, bindings, true)
}

macro_call_helper :: proc(
    helpers: ^Build_Helpers, form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding,
) -> (Macro_Value, Compile_Error, bool) {
    if helpers == nil || form.kind != .List || len(form.items) == 0 || form.items[0].kind != .Symbol {
        return {}, {message = "expected a compile-time function call", span = form.span}, false
    }
    return invoke_macro_helper(helpers, form, macros, bindings, false)
}

invoke_macro_helper :: proc(
    helpers: ^Build_Helpers, form: CST_Form, macros: []User_Macro, bindings: []Macro_Binding, legacy: bool,
) -> (Macro_Value, Compile_Error, bool) {
    label := "build-call" if legacy else "compile-time call"
    reference := form.items[int(legacy)]
    sources := form.items[int(legacy)+1:]
    err := Compile_Error{span = macro_generated_span(form.span)}
    plan, reason := prepare_build_plan(helpers, reference, helpers.imported_macro, legacy)
    if plan == nil {
        err.message = fmt.tprintf("%s requires a pure scalar helper: %s", label, reason)
        return {}, err, false
    }
    name := build_helper_label(reference.text)
    params := plan.declaration.params[:]
    if len(params) != len(sources) {
        err.message = fmt.tprintf("%s: %s expects %d arguments, got %d", label, name, len(params), len(sources))
        return {}, err, false
    }
    wide := false
    inputs: [BUILD_MAX_ARGS]Build_Value
    args: [BUILD_MAX_ARGS]Macro_Value
    defer { for &arg in args { macro_value_delete_backing(&arg) } }
    for param, i in params {
        source := sources[i]
        // Preserve the token until the checked integer parser has seen it.
        // A macro binding is evaluated once. A syntax result is never
        // reinterpreted as code, even when the helper expects a scalar.
        if source.kind == .Number {
            args[i] = macro_form_value(source)
        } else {
            arg, failure, ok := macro_eval_expr(source, macros, bindings)
            if !ok { return {}, failure, false }
            args[i] = arg
        }
        input, valid := build_argument(&args[i], param.ty)
        if !valid {
            err.message = fmt.tprintf("%s: %s argument %d must be %s", label, name, i+1, param.ty)
            return {}, err, false
        }
        if param.ty == "int" { build_check_width(&wide, input.number) }
        inputs[i] = input
    }
    // Nested macro arguments may have used this same buffer.
    if len(helpers.scratch) < plan.steps { resize(&helpers.scratch, plan.steps) }
    storage: Build_String_Storage
    defer build_string_storage_delete(&storage)
    result, failure, evaluated := evaluate_build_plan(
        plan, inputs[:len(params)], helpers.scratch[:plan.steps], &wide, &storage, legacy,
    )
    if !evaluated {
        if !legacy && failure.note != nil { failure.span = err.span }
        return {}, failure, false
    }
    if wide {
        if !legacy { return {}, {message = COMPILE_TIME_WIDTH_ERROR, span = err.span}, false }
        helpers.needs_wide_int = true
    }
    return compile_time_result(result, semantic_value_kind_for_type(plan.declaration.returns.single_ty)), {}, true
}
