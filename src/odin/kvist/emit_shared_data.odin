package kvist

import "core:strings"

// Only compiler-owned Data procedures are candidates. Source declarations,
// initializers, the Data layout and configuration assertions are always kept.
Data_Helper_Range :: struct {
    start, end: int,
}

Data_Helper :: struct {
    start, end: int,
    needed: bool,
}

// Helpers in the runtime template begin in column zero and either fit on
// one line or end with a closing brace in column zero. If the template
// changes shape, keep the complete runtime instead of guessing boundaries.
index_data_helpers :: proc(
    output: string, span: Data_Helper_Range, helpers: ^[dynamic]Data_Helper, index: ^map[string]int,
) -> bool {
    start := span.start
    for start < span.end {
        n := strings.index_byte(output[start:span.end], '\n')
        if n < 0 { return false }
        line := output[start:start+n]
        end := start+n+1
        if strings.has_prefix(line, "kvist_data_") {
            sep := strings.index(line, " :: proc")
            if sep < 0 { return false }
            name := line[:sep]
            if _, found := index[name]; found { return false }
            if strings.has_suffix(line, "{") {
                for {
                    n = strings.index_byte(output[end:span.end], '\n')
                    if n < 0 { return false }
                    next := output[end:end+n]
                    end += n+1
                    if next == "}" { break }
                    if next != "" && next[0] != ' ' && next[0] != '\t' { return false }
                }
            } else if !strings.has_suffix(line, "}") {
                return false
            }
            index[name] = len(helpers^)
            append(helpers, Data_Helper{start = start, end = end})
        }
        start = end
    }
    return true
}

// Match references in direct calls, overload groups and raw Odin alike.
// A spelling in a string or comment may conservatively keep an extra helper.
mark_data_helpers :: proc(source: string, index: map[string]int, helpers: []Data_Helper, queue: ^[dynamic]int) {
    prefix :: "kvist_data_"
    rest := source
    for {
        at := strings.index(rest, prefix)
        if at < 0 { break }
        end := at+len(prefix)
        for end < len(rest) && odin_identifier_continue(rest[end]) { end += 1 }
        if i, found := index[rest[at:end]]; found && !helpers[i].needed {
            helpers[i].needed = true
            append(queue, i)
        }
        rest = rest[end:]
    }
}

// Select the shared procedures after emitting or loading every package.
// Nothing about this graph's roots is stored in a reusable package entry.
// Flat collection builds already contain every caller in output. In both
// paths, the Data template starts after the last mapped declaration.
select_shared_data_helpers :: proc(
    output: string, span: Data_Helper_Range, groups: []IR_Package_Group, flat := false,
) -> string {
    if (!flat && len(groups) == 0) || span.start == span.end { return strings.clone(output) }
    helpers: [dynamic]Data_Helper
    defer delete(helpers)
    index := make(map[string]int)
    defer delete(index)
    if !index_data_helpers(output, span, &helpers, &index) { return strings.clone(output) }

    queue: [dynamic]int
    defer delete(queue)
    for group in groups {
        mark_data_helpers(group.emitted.output, index, helpers[:], &queue)
    }
    // Scan all other shared definitions, including static literal backing
    // stores, even when a helper is not mentioned directly at a call site.
    start := 0
    for helper in helpers {
        mark_data_helpers(output[start:helper.start], index, helpers[:], &queue)
        start = helper.end
    }
    mark_data_helpers(output[start:], index, helpers[:], &queue)
    for i := 0; i < len(queue); i += 1 {
        helper := helpers[queue[i]]
        mark_data_helpers(output[helper.start:helper.end], index, helpers[:], &queue)
    }

    // Preserve the template order, including across recursive calls.
    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)
    start = 0
    for helper in helpers {
        if helper.needed { continue }
        strings.write_string(&builder, output[start:helper.start])
        start = helper.end
    }
    strings.write_string(&builder, output[start:])
    return strings.clone(strings.to_string(builder))
}
