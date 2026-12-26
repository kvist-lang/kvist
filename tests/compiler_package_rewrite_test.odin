package tests

import "base:runtime"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
loaded_packages_transfer_declarations_in_import_order :: proc(t: ^testing.T) {
    result := kvist.Loaded_Forms{}
    defer kvist.loaded_forms_delete(&result)
    for source, i in ([]string{";; first\n(def a 1)", ";; second\n(def b 2)"}) {
        forms, err, ok := kvist.read_top_forms(source, "support.kvist")
        testing.expect(t, ok)
        if !ok {
            kvist.compile_error_delete(&err)
            return
        }
        original := raw_data(forms[0].form.items)
        nested := kvist.Loaded_Forms{decls = forms}
        kvist.append_loaded_declarations(&result, &nested)
        kvist.loaded_forms_delete(&nested)
        testing.expect_value(t, len(result.decls), i+1)
        testing.expect(t, raw_data(result.decls[i].form.items) == original)
    }
    testing.expect_value(t, result.decls[0].form.items[1].text, "a")
    testing.expect_value(t, result.decls[1].form.items[1].text, "b")
    testing.expect_value(t, result.decls[0].doc_lines[0], "// first")
    testing.expect_value(t, result.decls[1].doc_lines[0], "// second")
    testing.expect_value(t, result.decls[1].source_path, "support.kvist")
}

@(test)
package_rewrite_keeps_nested_parameter_masks_local :: proc(t: ^testing.T) {
    scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(scope)
    context.allocator = context.temp_allocator
    forms, _, parsed := kvist.read_top_forms(`(defn demo [x: int] -> int
        (let [f (fn [y: int] -> int (+ x y z))]
          (+ (f 1) x y z)))`)
    testing.expect(t, parsed)
    if !parsed do return

    index := kvist.index_rewrite_locals({"x", "y", "z", "demo"})
    rewritten, _, ok := kvist.rewrite_package_top_form(forms[0], &index, nil, nil, "pkg")
    testing.expect(t, ok)
    if !ok do return
    block := rewritten.form.items[5]
    callback := block.items[1].items[1]
    testing.expect_value(t, kvist.macro_form_text(callback.items[4]), "(+ x y pkg__z)")
    testing.expect_value(t, kvist.macro_form_text(block.items[2]), "(+ (f 1) x pkg__y pkg__z)")
    // Neither parameter can hide a declaration in the next procedure.
    testing.expect(t, kvist.rewrite_has_local(&index, "x"))
    testing.expect(t, kvist.rewrite_has_local(&index, "y"))
}

@(test)
mapped_self_prefix_matches_complete_package_name :: proc(t: ^testing.T) {
    aliases := []kvist.Alias_Prefix{{alias = "my-pkg", prefix = "parent__lib"}}
    for pair in ([][2]string{
        {"my_pkg__answer", "parent__lib__answer"},
        {"^my_pkg__answer", "^parent__lib__answer"},
        {"[]my_pkg__answer", "[]parent__lib__answer"},
        {"my_pkg__x__y", "parent__lib__x__y"},
        {"my_pkg__", "my_pkg__"},
        {"my_pkg_x", "my_pkg_x"},
        {"other__answer", "other__answer"},
    }) {
        actual, _, ok := kvist.rewrite_symbol_text(pair[0], nil, aliases, "parent__lib")
        testing.expect(t, ok)
        testing.expect_value(t, actual, pair[1])
    }
}
