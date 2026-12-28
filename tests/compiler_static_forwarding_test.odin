package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

// Odin dev-2026-09 can reuse the wrong $f when two callers differ only
// in the constant procedure. Keep the tag off the public signature.
@(test)
static_callback_forwarding_specializes_only_the_forwarded_slots :: proc(t: ^testing.T) {
    source := `(package main)
(defn one [n: int] -> int 1)
(defn apply-pair [n: int $left: (fn [n: int] -> int) $right: (fn [n: int] -> int)] -> int
  (+ (left n) (right n)))
(defn relay [n: int $f: (fn [n: int] -> int)] -> int
  (+ (apply-pair n f one) (apply-pair n one f)
     (apply-pair n f f) (apply-pair n f one)))
(defn direct [n: int] -> int (apply-pair n one one))`
    output, err, ok := kvist.compile_source(source)
    if !ok { testing.expect_value(t, err.message, ""); return }
    defer delete(output)
    for fragment in ([]string{
        "apply_pair :: proc(n: int, $left, $right: proc(n: int) -> int)",
        "return apply_pair(n, one, one)",
        "apply_pair__kvist_forward_1(kvist_callback_type_1, n, f, one)",
        "apply_pair__kvist_forward_2(kvist_callback_type_1, n, one, f)",
        "apply_pair__kvist_forward_1_2(kvist_callback_type_1, kvist_callback_type_1, n, f, f)",
    }) { testing.expect(t, strings.contains(output, fragment), fragment) }
    testing.expect_value(t, strings.count(output, "apply_pair__kvist_forward_1 :: proc("), 1)
    testing.expect_value(t, strings.count(output, " :: struct{}"), 1)
}

@(test)
ordinary_procedure_arguments_keep_their_declared_signature :: proc(t: ^testing.T) {
    source := `(package main)
(defn apply-to [n: int f: (fn [n: int] -> int)] -> int (f n))
(defn wrapper [n: int f: (fn [n: int] -> int)] -> int (apply-to n f))`
    output, err, ok := kvist.compile_source(source)
    if !ok { testing.expect_value(t, err.message, ""); return }
    defer delete(output)
    testing.expect(t, strings.contains(output, "return apply_to(n, f)"))
    testing.expect(t, !strings.contains(output, "__kvist_forward"))
    testing.expect(t, !strings.contains(output, "kvist_callback_type"))
}

@(test)
static_callback_capture_specialization_tracks_each_environment :: proc(t: ^testing.T) {
    source := `(package main)
(defn apply [$left: (fn [x: int] -> int) n: int $right: (fn [x: int] -> int)] -> int
  (right (left n)))
(defn via [$f: (fn [x: int] -> int) $g: (fn [x: int] -> int) n: int] -> int
  (apply f n g))
(defn demo [x: int y: int z: int] -> int
  (+ (via (fn [i: int] -> int (+ i x y)) (fn [i: int] -> int (* i z)) 1)
     (via (fn [i: int] -> int (* i y x)) (fn [i: int] -> int (+ i z)) 2)
     (via (fn [i: int] -> int (+ i x)) (fn [i: int] -> int (* i y z)) 3)))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    for name in ([]string{
        "via__kvist_capture_0_2__kvist_capture_1_1",
        "via__kvist_capture_0_1__kvist_capture_1_2",
        "apply__kvist_capture_0_2__kvist_capture_2_1__kvist_forward_0_2",
        "apply__kvist_capture_0_1__kvist_capture_2_2__kvist_forward_0_2",
    }) {
        signature := strings.concatenate({name, " :: proc("})
        defer delete(signature)
        testing.expect_value(t, strings.count(output, signature), 1)
    }
    for fragment in ([]string{
        "right(kvist_capture_3, left(kvist_capture_1, kvist_capture_2, n))",
        "right(kvist_capture_2, kvist_capture_3, left(kvist_capture_1, n))",
    }) { testing.expect(t, strings.contains(output, fragment), output) }
}

@(test)
static_callback_capture_rejects_either_escape :: proc(t: ^testing.T) {
    for name in ([]string{"first", "second"}) {
        source := strings.concatenate({`(package main)
(defn escape [$first: (fn [x: int] -> int) $second: (fn [x: int] -> int)] -> (fn [x: int] -> int)
  `, name, `)
(defn bad [a: int b: int] -> (fn [x: int] -> int)
  (escape (fn [n: int] -> int (+ n a)) (fn [n: int] -> int (+ n b))))`})
        defer delete(source)
        message := strings.concatenate({"callback parameter $", name, " may escape"})
        defer delete(message)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, message), err.message)
    }
}
