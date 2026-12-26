package main

import "base:runtime"
import "core:fmt"
import "core:os"
import kvist "../../../src/odin/kvist"

// Every call starts with a single known int. No live REPL or native
// procedures are available. Only return the scalar, never the IR.
evaluate :: proc(helper: kvist.Proc_Decl, n: int) -> (int, bool) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    features := kvist.Emitter_Features{}
    emitter := kvist.Emitter{features = &features}
    param := helper.params[0]
    kvist.bind_local_type(&emitter, param.name, param.ty)
    analyzer := kvist.Repl_Semantic_Analyzer{emitter = &emitter, next_local = 1}
    append(&analyzer.locals, kvist.Repl_Semantic_Local{
        name = param.name, slot = 0, value = {kind = .Int, constant = true, int_value = n},
    })
    append(&analyzer.local_kinds, kvist.Semantic_Value_Kind.Int)
    root, ok := kvist.semantic_analyze_expr(&analyzer, helper.body[0], .Int)
    if !ok { return 0, false }
    for expr in analyzer.ir.expressions {
        if expr.value.kind != .Int || !expr.value.constant { return 0, false }
        // Negating a machine integer cannot produce the minimum value
        // without overflow. Guard this even on older analyzer revisions.
        if expr.kind == .Subtract && expr.children_count == 1 && expr.value.int_value == min(int) {
            return 0, false
        }
        #partial switch expr.kind {
        case .Local, .Int_Literal, .Let, .Add, .Subtract, .Multiply, .Divide, .Modulo:
        case: return 0, false
        }
    }
    return analyzer.ir.expressions[root].value.int_value, true
}

// Refuse a call before lookup can consult any external definition. The
// semantic analyzer still checks arity, binding, types and arithmetic.
check_body :: proc(form: kvist.CST_Form) -> kvist.Compile_Error {
    if form.kind == .Symbol {
        if _, recent := kvist.repl_plan_recent_result_index(form.text); recent {
            return {span = form.span, message = "interactive results cannot enter a build"}
        }
    }
    if form.kind == .List {
        head := kvist.decl_head_name(form)
        switch head {
        case "let", "+", "-", "*", "/", "%":
        case "score": return {span = form.span, message = "cyclic build dependency: score -> score"}
        case: return {span = form.span, message = fmt.tprintf("unsupported build-time call '%s'", head)}
        }
    }
    for child in form.items {
        if err := check_body(child); err.message != "" { return err }
    }
    return {}
}

run :: proc() -> int {
    if len(os.args) < 4 {
        fmt.eprintln("usage: resident helper.kvist native INT ...")
        return 2
    }
    if os.args[2] != "native" {
        fmt.eprintln("cross-target int evaluation is unsupported, use native")
        return 2
    }
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    path := os.args[1]
    bytes, io_err := os.read_entire_file_from_path(path, context.allocator)
    if io_err != nil {
        fmt.eprintf("%s: cannot read helper\n", path)
        return 1
    }
    // Never load the import graph, expand macros or initialize an app.
    forms, read_err, read_ok := kvist.read_top_forms(string(bytes), path)
    if !read_ok {
        fmt.eprintln(kvist.format_compile_error(path, string(bytes), read_err))
        return 1
    }
    if len(forms) != 2 || kvist.decl_head_name(forms[0].form) != "package" ||
       kvist.decl_head_name(forms[1].form) != "defn" || len(forms[1].form.items) != 6 {
        fmt.eprintf("%s: expected one package and one ordinary single-expression defn\n", path)
        return 1
    }
    program, parse_err, parsed := kvist.parse_program(forms[:])
    if !parsed {
        fmt.eprintln(kvist.format_compile_error(path, string(bytes), parse_err))
        return 1
    }
    if len(program.decls) != 2 || program.decls[0].kind != .Package ||
       program.decls[1].kind != .Proc {
        fmt.eprintf("%s: expected one package and one procedure\n", path)
        return 1
    }
    helper := program.decls[1].proc_decl
    if helper.name != "score" || len(helper.params) != 1 || helper.params[0].ty != "int" ||
       helper.params[0].has_default || helper.returns.single_ty != "int" || len(helper.body) != 1 {
        fmt.eprintf("%s: expected score [n: int] -> int\n", path)
        return 1
    }
    if err := check_body(helper.body[0]); err.message != "" {
        fmt.eprintln(kvist.format_compile_error(path, string(bytes), err))
        return 1
    }
    results := make([]int, len(os.args)-3)
    for arg, i in os.args[3:] {
        n, valid := kvist.repl_plan_parse_int(arg)
        if !valid {
            fmt.eprintf("invalid int argument %s\n", arg)
            return 2
        }
        value, ok := evaluate(helper, n)
        if !ok {
            err := kvist.Compile_Error{
                span = helper.body[0].span,
                message = fmt.tprintf("score(%d) requires constant integer arithmetic without overflow or zero division", n),
            }
            fmt.eprintln(kvist.format_compile_error(path, string(bytes), err))
            return 1
        }
        results[i] = value
    }
    for value in results { fmt.println(value) }
    return 0
}

main :: proc() {
    if code := run(); code != 0 { os.exit(code) }
}
