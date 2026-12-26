package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
deep_branch_reuses_known_ownership_without_treating_a_borrow_as_owned :: proc(t: ^testing.T) {
    source := `(package app)
(import strings "core:strings")
(defn copy-text [s: string] -> string (strings.clone s))
(defn maybe-copy [s: string, borrow?: bool] -> string
  (when borrow? (return s))
  (strings.clone s))
(defn render [s: string, i: int] -> string
  (case i
    1 (copy-text s)
    2 (copy-text s)
    3 (copy-text s)
    4 (copy-text s)
    5 (copy-text s)
    6 (copy-text s)
    7 (copy-text s)
    8 (copy-text s)
    9 (copy-text s)
    (let [out (copy-text s)] out)))
(defn use [s: string, i: int] -> int
  (let [text (render s i)
        mixed (maybe-copy s true)]
    (+ (count text) (count mixed))))`
    result, err, ok := kvist.compile_source_with_map(source)
    testing.expect(t, ok, err.message)
    if !ok { defer delete(err.message); return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    body := aggregate_handoff_proc_body(result.output, "use")
    testing.expect(t, strings.contains(body, "(&text, &kvist_owner_"), body)
    testing.expect(t, !strings.contains(body, "&mixed") && !strings.contains(body, "delete(mixed)"), body)
    testing.expect_value(t, len(result.warnings), 1)
    if len(result.warnings) == 1 {
        testing.expect(t, strings.contains(result.warnings[0].message, "result from maybe-copy differs"), result.warnings[0].message)
    }
}
