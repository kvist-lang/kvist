package kvist

// A raw helper has not been macroexpanded. Mirror only kvist.core's scalar
// case with a default. Never run user macros while checking the caller's code.
check_build_case :: proc(
    helpers: ^Build_Helpers, form: CST_Form, check: ^Build_Expression_Check, depth: int,
) -> bool {
    items := form.items[:]
    if _, declared := helpers.procedures["case"]; declared || helpers.case_shadowed || items[0].local_call {
        check.reason = "cannot resolve shadowed compile-time case"
        return false
    }
    if len(items) < 5 || len(items)%2 == 0 {
        check.reason = "case expects subject, clause/body pairs, and default"
        return false
    }
    if items[1].kind == .Vector {
        check.reason = "compile-time case supports only scalar value clauses"
        return false
    }
    // Charge the same nodes and depth as (let [tmp subject]
    // (if (= tmp label) body ...)). The outer let has already been charged.
    arms := (len(items)-3)/2
    if arms > check.remaining/3 || depth+arms+2 > 64 { return false }
    check.remaining -= 3*arms
    if !check_build_expression(helpers, items[1], check, depth+1) { return false }
    for i in 0..<arms {
        label := items[2+2*i]
        if label.kind == .List {
            check.reason = "compile-time case supports only scalar value clauses"
            return false
        }
        if !check_build_expression(helpers, label, check, depth+i+3) ||
           !check_build_expression(helpers, items[3+2*i], check, depth+i+2) { return false }
    }
    return check_build_expression(helpers, items[len(items)-1], check, depth+arms+1)
}

// Use an anonymous slot so the subject runs once without reserving a source
// name. As in the core macro, earlier arms win and the fallback is lazy.
analyze_build_case :: proc(
    analyzer: ^Repl_Semantic_Analyzer, form: CST_Form, expected: Semantic_Value_Kind,
) -> (int, bool) {
    items := form.items[:]
    if len(items) < 5 || len(items)%2 == 0 { return 0, false }
    mapped := map_name("case")
    defer delete(mapped)
    for local in analyzer.locals {
        if local.name == mapped { return 0, false }
    }
    subject, valid := semantic_analyze_expr(analyzer, items[1])
    if !valid { return 0, false }
    kind := analyzer.ir.expressions[subject].value.kind
    slot := analyzer.next_local
    analyzer.next_local += 1
    append(&analyzer.local_kinds, kind)
    arms := make([][2]int, (len(items)-3)/2)
    defer delete(arms)
    result_kind := expected
    for &arm, i in arms {
        label := items[2+2*i]
        ref := semantic_append_expr(analyzer, {
            kind = .Local, value = {kind = kind}, operand = slot, span = items[1].span,
        })
        test, ok := semantic_analyze_expr(analyzer, label, kind)
        if !ok || analyzer.ir.expressions[test].value.kind != kind { return 0, false }
        arm[0] = semantic_append_expr(analyzer, {
            kind = .Equal, value = {kind = .Bool}, span = label.span,
        }, {ref, test})
        body, accepted := semantic_analyze_expr(analyzer, items[3+2*i], result_kind)
        if !accepted { return 0, false }
        body_kind := analyzer.ir.expressions[body].value.kind
        if result_kind == .Invalid { result_kind = body_kind }
        if body_kind != result_kind { return 0, false }
        arm[1] = body
    }
    tail, ok := semantic_analyze_expr(analyzer, items[len(items)-1], result_kind)
    if !ok || analyzer.ir.expressions[tail].value.kind != result_kind { return 0, false }
    #reverse for arm in arms {
        tail = semantic_append_expr(analyzer, {
            kind = .If, value = {kind = result_kind}, span = form.span,
        }, {arm[0], arm[1], tail})
    }
    start := len(analyzer.ir.bindings)
    append(&analyzer.ir.bindings, Semantic_Binding{
        slot = slot, value_expr = subject, value_kind = kind, span = items[1].span,
    })
    return semantic_append_expr(analyzer, {
        kind = .Let, value = {kind = result_kind}, span = form.span, body = tail,
        bindings_start = start, bindings_count = 1,
    }), true
}
