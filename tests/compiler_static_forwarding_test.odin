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
