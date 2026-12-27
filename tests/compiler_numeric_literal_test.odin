package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
hexadecimal_e_digits_are_not_decimal_exponents :: proc(t: ^testing.T) {
    for token in ([]string{"0xFE", "-0x1e", "0xDE_AD"}) {
        testing.expect_value(t, kvist.number_literal_type(token), "int")
    }
    for token in ([]string{"1e3", "-1E-3", "1.5"}) {
        testing.expect_value(t, kvist.number_literal_type(token), "f64")
    }
    output, err, ok := kvist.compile_source(`(package main)
(defstruct Sample [value: int])
(defn main []
  (let [n (Sample 0xFE)
        a: Data [0xFE -0x1e]]
    (println n.value (data.int? (data.item-at a 0)))))`)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, "int_value = i64(0xFE)"))
    testing.expect(t, strings.contains(output, "int_value = i64(-0x1e)"))
}
