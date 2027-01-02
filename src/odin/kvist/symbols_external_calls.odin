package kvist

import "core:fmt"

// Keep the actual dispatch target. An Odin group can agree on a lifetime
// effect even when it has no single signature for Kvist to report.
inspect_external_call :: proc(e: ^Emitter, form: CST_Form, target, symbol: string) {
    if e.current_source_path != e.call_inspection.source_path ||
       (!e.external_ends && len(e.external_views) == 0) { return }
    candidates := external_call_candidates(e, form, true)
    defer delete(candidates)
    if len(candidates) == 0 { return }
    args := form.items[1:]
    first := candidates[0]
    named := selected_arguments(first, args, e).named_start
    if e.external_ends {
        for _, i in args {
            end := external_argument_end(e, candidates[:], args, i)
            if end == .None { continue }
            label := "ends lifetime of" if end == .Definite else "may end lifetime of"
            inspect_external_argument(e, form, target, symbol, "end", label, i, named)
        }
    }
    for index in 0..<result_dependency_count(first) {
        if result_dependency_type(first, index) not_in e.external_views { continue }
        query := Result_Dependency_Query{external_views = true, states = make(map[Result_Dependency_Key]Result_Dependency_State)}
        defer delete(query.states)
        inputs, declared := external_view_sources(e, candidates[:], form, index, &query, 0)
        if inputs == 0 { continue }
        result := external_result_label(candidates[:], index)
        label := fmt.tprintf("%s %s", result, "borrows" if declared else "may borrow")
        for _, i in args {
            if inputs & (u64(1) << uint(i)) != 0 {
                inspect_external_argument(e, form, target, symbol, "view", label, i, named)
            }
        }
    }
}

external_result_label :: proc(candidates: []^Proc_Decl, index: int) -> string {
    name: string
    for fn, i in candidates {
        slot := ""
        if fn.returns.kind == .Named { slot = fn.returns.named[index].name }
        if i > 0 && slot != name { return fmt.tprintf("result %d", index+1) }
        name = slot
    }
    if name == "" { return "result" }
    return fmt.tprintf("result %s", unescape_odin_keyword(name))
}

inspect_external_argument :: proc(
    e: ^Emitter, form: CST_Form, target, symbol, kind, label: string, index, named: int,
) {
    root := form.items[index+1]
    _, addressed := native_cleanup_address(root)
    if addressed && root.kind == .List {
        root = root.items[1]
    }
    detail := inspection_argument_detail(e, root, label, index+1, named, addressed)
    inspect_call_use(e, form.items[0].span, kind, target, detail, symbol)
}
