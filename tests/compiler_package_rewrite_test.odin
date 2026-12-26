package tests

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
