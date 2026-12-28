package kvist

import "core:fmt"

// A concrete declaration can be queued by inference long before any call
// is emitted. Keep the first real caller for diagnostics. Inspection also
// needs every incoming call, including uses of an existing specialization.
Mapping_Trace :: struct {
    caller: ^Mapping_Trace,
    label: string,
    site: Span,
    path, file: string,
    steps: [dynamic]Mapping_Step,
}

Mapping_Step :: struct {
    label: string,
    next: ^Mapping_Trace,
    target, symbol: string,
}

mapping_call_label :: proc(head: CST_Form) -> string {
    return head.source_text if head.source_text != "" else head.text
}

record_mapping_call :: proc(e: ^Emitter, head: CST_Form, spec: ^Captured_Proc_Specialization) {
    if head.local_call { return }
    label := mapping_call_label(head)
    if spec.trace == nil {
        spec.trace = new(Mapping_Trace, context.temp_allocator)
        spec.trace^ = {
            caller = e.mapping_trace, label = label, site = head.span,
            path = e.current_source_path, file = e.current_source_file,
        }
    }
    if inspection := e.call_inspection; inspection != nil {
        if e.current_source_path == inspection.source_path {
            append(&inspection.mapping_calls, Inspected_Mapping{head.span, label, spec.trace})
        }
        if parent := e.mapping_trace; parent != nil {
            append(&parent.steps, Mapping_Step{label = label, next = spec.trace})
        }
    }
}

// One operation may belong to several protocols. Only name a protocol
// when the operation identifies it unambiguously.
mapping_method_label :: proc(op: ^Operation_Contract) -> string {
    if len(op.protocols) == 1 {
        return fmt.tprintf("%s.%s", extension_display_name(op.protocols[0].name), op.source_name)
    }
    return op.source_name
}

// A simple receiver such as (print-to a dst) can fail before the
// specialization is emitted. Retain the original use when forwarding
// that requirement, and join it to any enclosing concrete calls.
Mapping_Evidence :: struct {
    owner, label: string,
    span: Span,
    next: ^Mapping_Evidence,
}

mapping_requirement_error :: proc(e: ^Emitter, failure: Compile_Error, req: Mapping_Requirement, head: CST_Form) -> Compile_Error {
    group, found := find_overload_decl(e, req.operation)
    if !found || group.operation == nil || req.evidence == nil { return failure }
    use := req.evidence
    chain := ""
    for use.next != nil {
        chain = fmt.tprintf("%s%s -> ", chain, use.label)
        use = use.next
    }
    index, ok := e.proc_indices[use.owner]
    if !ok { return failure }
    decl := &e.decls[index]
    start := Mapping_Trace{caller = e.mapping_trace, label = mapping_call_label(head), site = head.span,
                           path = e.current_source_path, file = e.current_source_file}
    return mapping_failure_at(&start, failure, fmt.tprintf("%s%s", chain, mapping_method_label(group.operation)),
                              decl.source_path, decl.source_file, use.span)
}

mapping_call_error :: proc(e: ^Emitter, failure: Compile_Error, method: string, site: Span) -> Compile_Error {
    return mapping_failure_at(e.mapping_trace, failure, method, e.current_source_path, e.current_source_file, site)
}

mapping_failure_at :: proc(start: ^Mapping_Trace, failure: Compile_Error, method, source_path, source_file: string, site: Span) -> Compile_Error {
    trace := start
    if trace == nil || failure.note != nil || method == "" { return failure }
    path := method
    for {
        path = fmt.tprintf("%s -> %s", trace.label, path)
        if trace.caller == nil { break }
        trace = trace.caller
    }
    if trace.site.end <= trace.site.start || source_file == "" { return failure }
    result := failure
    result.note = compile_note(path, {source_path = source_path, source_file = source_file}, site)
    result.span, result.source_path, result.source_file = trace.site, trace.path, trace.file
    // Eval spans are relative to the submitted expression. The last
    // declaration emitted before it may belong to an unrelated package.
    if trace.site.source == .Eval { result.source_path, result.source_file = "", "" }
    return result
}

Inspected_Mapping :: struct {
    site: Span,
    label: string,
    trace: ^Mapping_Trace,
}

// Follow only edges observed while emitting a concrete body. A breadth
// first walk gives a shortest path and terminates on recursive calls.
inspect_mapping_calls :: proc(e: ^Emitter) {
    report := e.call_inspection
    if report == nil || len(report.mapping_calls) == 0 { return }
    previous_path, previous_file := e.current_source_path, e.current_source_file
    defer { e.current_source_path, e.current_source_file = previous_path, previous_file }
    e.current_source_path, e.current_source_file = report.source_path, report.source_file
    for root in report.mapping_calls {
        queue: [dynamic]Inspected_Mapping
        seen := make(map[^Mapping_Trace]bool)
        defer delete(queue)
        defer delete(seen)
        append(&queue, root)
        seen[root.trace] = true
        for i := 0; i < len(queue); i += 1 {
            current := queue[i]
            for step in current.trace.steps {
                if step.next != nil && seen[step.next] { continue }
                path := fmt.tprintf("%s -> %s", current.label, step.label)
                if step.next == nil {
                    inspect_call_use(e, root.site, "implementation", step.target, path, step.symbol)
                } else {
                    seen[step.next] = true
                    append(&queue, Inspected_Mapping{root.site, path, step.next})
                }
            }
        }
    }
}
