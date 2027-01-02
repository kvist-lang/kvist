package kvist

// Once an effect has occurred its path is complete. Only paths still
// falling through can pick up the effect from a later statement.
Parameter_Effect :: enum {None, Possible, Definite}
Parameter_Effect_Sites :: map[^CST_Form]Parameter_Effect
Parameter_Effect_Path :: enum {Fallthrough, Returned, Applied}
Parameter_Effect_Paths :: bit_set[Parameter_Effect_Path]

parameter_effect_sequence :: proc(
    forms: []CST_Form, sites: Parameter_Effect_Sites, depth: int,
) -> Parameter_Effect_Paths {
    paths := Parameter_Effect_Paths{.Fallthrough}
    for form in forms {
        if .Fallthrough not_in paths { break }
        paths -= {.Fallthrough}
        paths += parameter_effect_paths(form, sites, depth+1)
    }
    return paths
}

// The lexical index identifies the exact call nodes. Determine coverage
// separately, so a missing syntactic guard is never proof of execution.
parameter_effect_paths :: proc(
    form: CST_Form, sites: Parameter_Effect_Sites, depth: int,
) -> Parameter_Effect_Paths {
    if len(form.items) == 0 { return {.Fallthrough} }
    if depth > 32 { return {.Fallthrough, .Returned, .Applied} }
    if form.kind != .List { return parameter_effect_sequence(form.items[:], sites, depth) }
    if ownership_ir_nonempty_slice_literal(form, false) {
        return parameter_effect_sequence(form.items[1].items[:], sites, depth)
    }
    head := decl_head_name(form)
    switch head {
    case "quote", "quasiquote", "fn": return {.Fallthrough}
    case "do", "block", "defer":
        return parameter_effect_sequence(form.items[1:], sites, depth)
    case "return":
        paths := parameter_effect_sequence(form.items[1:], sites, depth)
        if .Fallthrough in paths { paths -= {.Fallthrough}; paths += {.Returned} }
        return paths
    case "when", "if":
        if len(form.items) < 3 { return {.Fallthrough} }
        paths := parameter_effect_paths(form.items[1], sites, depth+1)
        if .Fallthrough not_in paths { return paths }
        paths -= {.Fallthrough}
        if head == "when" {
            return paths | {.Fallthrough} | parameter_effect_sequence(form.items[2:], sites, depth)
        }
        paths += parameter_effect_paths(form.items[2], sites, depth+1)
        if len(form.items) == 4 { paths += parameter_effect_paths(form.items[3], sites, depth+1) }
        else { paths += {.Fallthrough} }
        return paths
    case "for":
        if len(form.items) < 3 || form.items[1].kind != .Vector { return {.Fallthrough} }
        header := form.items[1]
        paths := parameter_effect_sequence(header.items[for_source_index(header):], sites, depth)
        // The input runs once even if there are no iterations.
        if .Fallthrough in paths { paths += parameter_effect_sequence(form.items[2:], sites, depth) }
        return paths
    case "let":
        if len(form.items) < 3 { return {.Fallthrough} }
        bindings, _, ok := parse_let_bindings(form.items[1])
        defer delete(bindings)
        if !ok { return {.Fallthrough, .Returned, .Applied} }
        paths := Parameter_Effect_Paths{.Fallthrough}
        for binding in bindings {
            if .Fallthrough not_in paths { return paths }
            paths -= {.Fallthrough}
            paths += parameter_effect_paths(binding.value, sites, depth+1)
            if binding.or_modifier != "" { paths += {.Returned} }
        }
        if .Fallthrough in paths {
            paths -= {.Fallthrough}
            paths += parameter_effect_sequence(form.items[2:], sites, depth)
        }
        return paths
    }
    // An indexed call always runs when its statement runs. For effects
    // nested in other expressions (including loops and short circuiting)
    // retain the possibility that the expression was skipped.
    switch sites[&form.items[0]] {
    case .Definite: return {.Applied}
    case .Possible: return {.Fallthrough, .Applied}
    case .None:
    }
    paths := Parameter_Effect_Paths{.Fallthrough}
    for child in form.items[1:] {
        paths += parameter_effect_paths(child, sites, depth+1)
    }
    return paths
}
