package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
package_artifact_cache_tracks_struct_defaults :: proc(t: ^testing.T) {
    dir, dir_err := os.make_directory_temp("", "kvist-package-default-*", context.allocator)
    testing.expect(t, dir_err == nil)
    if dir_err != nil do return
    defer delete(dir)
    defer os.remove_all(dir)

    cache := fmt.tprintf("%s/cache", dir)
    main := fmt.tprintf("%s/main.kvist", dir)
    model := fmt.tprintf("%s/model/model.kvist", dir)
    testing.expect(t, os.make_directory_all(cache) == nil)
    testing.expect(t, os.make_directory_all(fmt.tprintf("%s/model", dir)) == nil)
    testing.expect(t, os.write_entire_file_from_string(main, `(package main)
(import model "model")
(defn main []
  (let [box (model.Box)]
    (println box.n)))`) == nil)

    // The caller writes the omitted field into its own Odin constructor.
    // Repeating and restoring defaults should still reuse both packages.
    for value, i in ([]string{"1", "2", "2", "", "1"}) {
        annotation := "" if value == "" else fmt.tprintf(" :default %s", value)
        definition := fmt.tprintf("(package model)\n(defstruct Box [n: int%s])\n", annotation)
        testing.expect(t, os.write_entire_file_from_string(model, definition) == nil)
        result, err, ok := kvist.compile_path_with_package_artifacts(main, cache_dir = cache)
        testing.expect(t, ok)
        if !ok {
            defer kvist.compile_error_delete(&err)
            testing.expect_value(t, err.message, "")
            return
        }
        defer kvist.package_emit_result_delete(&result)
        testing.expect(t, strings.contains(result.root.output, fmt.tprintf("model__Box{{%s}}", value)))
        if i == 2 || i == 4 do testing.expect(t, result.packages_reused >= 2)
    }
}
