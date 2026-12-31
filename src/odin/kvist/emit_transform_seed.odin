package kvist

import "core:fmt"
import "core:strings"

// The first operand of a transformed into can be a type or a value.
// A type alias still denotes an empty destination. A local array or
// an array-producing expression supplies the prefix of a fresh result.
transform_into_seed_type :: proc(e: ^Emitter, form: CST_Form) -> (string, bool) {
    if e == nil || len(form.items) != 4 || !is_symbol(form.items[0], "into") { return "", false }
    seed := form.items[1]
    if seed.kind != .List && seed.kind != .Symbol { return "", false }
    ty, known := obvious_form_type(e, seed)
    return ty, known && type_text_is_dynamic_array(ty)
}

// Put the seed before source arguments, so it runs once, even for
// empty input, take 0, or a cursor that stops on its first pull.
transform_seed_parameter :: proc(
    e: ^Emitter, output: Transform_Into_Output, params, args: ^[dynamic]string,
) -> string {
    if output.seed == "" { return "" }
    name := transform_item_name(e, stem = "seed")
    append(params, fmt.tprintf("%s: %s", name, output.output_ty))
    append(args, output.seed)
    return name
}

emit_transform_output_init :: proc(
    e: ^Emitter, b: ^strings.Builder, output: Transform_Into_Output, out, seed, capacity: string,
) {
    capacity := capacity
    if seed != "" {
        if output.seed_owned {
            fmt.sbprintf(b, "    defer %s\n", managed_destroy_value_text(e, output.output_ty, seed))
        }
        capacity = fmt.tprintf("len(%s)", seed) if capacity == "" || capacity == "0" else
                   fmt.tprintf("len(%s) + (%s)", seed, capacity)
    }
    fmt.sbprintf(b, "    %s := %s\n", out, transform_into_make_text(output, capacity))
    if seed == "" { return }
    if output.value_ty == "Data" {
        mark_data_type(e)
        fmt.sbprintf(b, "    for kvist_value in %s {{ kvist_data_append_retained(&%s, kvist_value) }}\n", seed, out)
    } else {
        fmt.sbprintf(b, "    append(&%s, ..%s[:])\n", out, seed)
    }
}
