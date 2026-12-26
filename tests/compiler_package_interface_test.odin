package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

Package_Interface_Edit :: struct {
    definition: string,
    expected:   string,
    reuse:      bool,
}

check_package_interface_edits :: proc(t: ^testing.T, caller: string, edits: []Package_Interface_Edit) {
    dir, dir_err := os.make_directory_temp("", "kvist-package-interface-*", context.allocator)
    testing.expect(t, dir_err == nil)
    if dir_err != nil do return
    defer delete(dir)
    defer os.remove_all(dir)

    cache := fmt.tprintf("%s/cache", dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    model := fmt.tprintf("%s/model/model.kvist", dir)
    testing.expect(t, os.make_directory_all(cache) == nil)
    testing.expect(t, os.make_directory_all(fmt.tprintf("%s/model", dir)) == nil)
    testing.expect(t, os.write_entire_file_from_string(main, caller) == nil)
    for edit in edits {
        definition := fmt.tprintf("(package model)\n%s\n", edit.definition)
        testing.expect(t, os.write_entire_file_from_string(model, definition) == nil)
        result, err, ok := kvist.compile_path_with_package_artifacts(main, cache_dir = cache)
        testing.expect(t, ok)
        if !ok {
            defer kvist.compile_error_delete(&err)
            testing.expect_value(t, err.message, "")
            return
        }
        defer kvist.package_emit_result_delete(&result)
        testing.expectf(
            t, strings.contains(result.root.output, edit.expected),
            "missing %s after %s", edit.expected, edit.definition,
        )
        // The shared runtime is emitted even on a full cache hit.
        if edit.reuse do testing.expect_value(t, result.packages_emitted, 1)
    }
}

@(test)
package_artifact_cache_tracks_struct_defaults :: proc(t: ^testing.T) {
    // The caller writes omitted fields into its own Odin constructor.
    // Repeating and restoring defaults should still reuse both packages.
    check_package_interface_edits(t, `(package main)
(import model "model")
(defn main []
  (let [box (model.Box)]
    (println box.n)))`, {
        {`(defstruct Box [n: int :default 1])`, "model__Box{1}", false},
        {`(defstruct Box [n: int :default 2])`, "model__Box{2}", false},
        {`(defstruct Box [n: int :default 2])`, "model__Box{2}", true},
        {`(defstruct Box [n: int])`, "model__Box{}", false},
        {`(defstruct Box [n: int :default 1])`, "model__Box{1}", true},
    })
}

@(test)
package_artifact_cache_tracks_decode_keywords :: proc(t: ^testing.T) {
    // Both spellings produce the same Odin names. Decode uses Kvist keywords.
    check_package_interface_edits(t, `(package main)
(import model "model")
(import data "kvist:data")
(defn main []
  (let [[box error ok] (data.decode model.Box {})]
    (println ok)))`, {
        {`(defenum Mode [Fast-Start]) (defstruct Box [run-mode: Mode])`, `":run-mode"`, false},
        {`(defenum Mode [Fast-Start]) (defstruct Box [run_mode: Mode])`, `":run_mode"`, false},
        {`(defenum Mode [Fast_Start]) (defstruct Box [run_mode: Mode])`, `":fast_start"`, false},
    })
}

@(test)
package_artifact_cache_tracks_overload_members :: proc(t: ^testing.T) {
    // Only the overload group changes. Its member determines the type of [2].
    members :: `(defn render-a [x: []int] -> int 3)
(defn render-b [x: []f64] -> int 4)
(defn render-str [x: string] -> string x)
`
    check_package_interface_edits(t, `(package main)
(import model "model")
(defn main [] (println (model.render [2])))`, {
        {members + "(def render (overload render-a render-str))", "model__render([]int{2})", false},
        {members + "(def render (overload render-b render-str))", "model__render([]f64{2})", false},
    })
}

@(test)
package_artifact_cache_tracks_managed_specializations :: proc(t: ^testing.T) {
    // This instantiation leaves no reference to model in the generated Odin.
    check_package_interface_edits(t, `(package main)
(import model "model")
(defn main []
  (let [obj: Data {:value 1}] (println (model.render obj))))`, {
        {`(defn render [x: $T] -> int 3)`, "return 3", false},
        {`(defn render [x: $T] -> int 3)`, "return 3", true},
        {`(defn render [x: $T] -> int 4)`, "return 4", false},
        {`(defn render [x: $T] -> int 3)`, "return 3", true},
    })
}

@(test)
package_artifact_cache_tracks_callback_specializations :: proc(t: ^testing.T) {
    signature :: "(defn render [f: (fn [x: int] -> int)] -> int "
    check_package_interface_edits(t, `(package main)
(import model "model")
(defn main []
  (let [y 4] (println (model.render (fn [x: int] -> int (+ x y))))))`, {
        {signature + "(f 3))", "return f(kvist_capture_1, 3)", false},
        {signature + "(f 3))", "return f(kvist_capture_1, 3)", true},
        {signature + "(f 4))", "return f(kvist_capture_1, 4)", false},
        {signature + "(f 3))", "return f(kvist_capture_1, 3)", true},
    })
}
