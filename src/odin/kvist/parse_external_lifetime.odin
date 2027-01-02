package kvist

import "core:strings"

EXTERNAL_OWNERS :: #config(KVIST_EXPERIMENTAL_EXTERNAL_OWNERS, false)

is_lifetime_keyword :: proc(form: CST_Form) -> bool {
    return form.kind == .Keyword && form.text == ":lifetime"
}

parse_external_lifetime :: proc(form: CST_Form, params: []Param, returns: Return_Spec) -> (External_Lifetime, Compile_Error, bool) {
    if form.kind != .Vector || len(form.items) == 0 || form.items[0].kind != .Keyword {
        return {}, Compile_Error{message = ":lifetime expects a [:view ...] or [:end ...] vector", span = form.span}, false
    }
    result := 0
    switch form.items[0].text {
    case ":end":
        if len(form.items) != 2 {
            return {}, Compile_Error{message = ":end expects one pointer parameter", span = form.span}, false
        }
    case ":view":
        switch returns.kind {
        case .None:
            return {}, Compile_Error{message = ":view requires a result", span = form.span}, false
        case .Single:
            if len(form.items) != 2 {
                return {}, Compile_Error{message = ":view expects one source parameter for a single result", span = form.span}, false
            }
            result = 1
        case .Named:
            if len(form.items) != 3 || form.items[1].kind != .Symbol {
                return {}, Compile_Error{message = ":view expects a result name and a source parameter", span = form.span}, false
            }
            name := map_name(form.items[1].text)
            defer delete(name)
            for slot, i in returns.named {
                if slot.name == name { result = i+1; break }
            }
            if result == 0 {
                return {}, Compile_Error{message = "unknown :view result name", span = form.items[1].span}, false
            }
        }
    case:
        return {}, Compile_Error{message = "unknown :lifetime operation, expected :view or :end", span = form.items[0].span}, false
    }
    source := form.items[len(form.items)-1]
    if source.kind != .Symbol {
        return {}, Compile_Error{message = ":lifetime expects a parameter name", span = source.span}, false
    }
    name := map_name(source.text)
    defer delete(name)
    for param, i in params {
        if param.name != name { continue }
        if result == 0 && !strings.has_prefix(param.ty, "^") {
            return {}, Compile_Error{message = ":end requires a pointer parameter", span = source.span}, false
        }
        return {source = i+1, result = result}, {}, true
    }
    return {}, Compile_Error{message = "unknown :lifetime source parameter", span = source.span}, false
}
