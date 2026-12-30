package kvist

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

// Describe selection before expansion. This stays usable even when a
// missing sibling import prevents macro expansion or ownership analysis.
package_context_source :: proc(path, source: string, directory := false) -> (string, Compile_Error, bool) {
    result_allocator := context.allocator
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    buffer := Root_Source{text = source, directory = directory}
    files, issue, ok := read_root_package_files(path, root_source = &buffer)
    if !ok { return "", clone_compile_error(issue, result_allocator), false }

    dir, _ := os.split_path(path)
    if dir == "" { dir = "." }
    selection := "single"
    if directory { selection = "directory" }
    else if buffer.anchored { selection = "anchored" }

    out := strings.builder_make()
    strings.write_string(&out, "file\tline\tcolumn\tpackage\tselection\tkind\tdetail\n")
    for group, i in ([2][]Package_File{files, buffer.excluded}) {
        // The directory loader already sorts its files. Direct inspection
        // keeps the requested file first and sorts the siblings for display.
        if len(group) > 1 && !directory {
            start := 1 if i == 0 else 0
            slice.sort_by(group[start:], proc(a, b: Package_File) -> bool { return a.path < b.path })
        }
        mode := selection if i == 0 else "excluded"
        for file in group {
            _, name := os.split_path(file.path)
            role := "input" if file.path == path else "sibling"
            if file.package_name != "" && is_package_anchor_filename(dir, name) {
                role = "input anchor" if file.path == path else "anchor"
            }
            line, col := 1, 1
            for top in file.forms {
                if decl_head_name(top.form) != "package" { continue }
                line, col, _, _ = source_position(file.source, top.form.span.start)
                break
            }
            fmt.sbprintf(&out, "%s\t%d\t%d\t%s\t%s\tfile\t%s\n", file.path, line, col, file.package_name, mode, role)
            for top in file.forms {
                if decl_head_name(top.form) != "import" { continue }
                line, col, _, _ = source_position(file.source, top.form.span.start)
                fmt.sbprintf(&out, "%s\t%d\t%d\t%s\t%s\timport\t", file.path, line, col, file.package_name, mode)
                symbols_write_escaped_doc(&out, []string{macro_form_text(top.form, source_names = true)})
                strings.write_byte(&out, '\n')
            }
        }
    }
    return strings.clone(strings.to_string(out), result_allocator), {}, true
}
