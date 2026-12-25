package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
map_name_preserves_mapping_and_owned_result :: proc(t: ^testing.T) {
    cases := [][2]string{
        {"", ""},
        {"unchanged_123", "unchanged_123"},
        {"æøå-?!", "æøå__p_bang"},
        {"λ🙂", "λ🙂"},
        {"a\xff\xc0?", "a\xff\xc0_p"},
        {"has-value?", "has_value_p"},
        {"set-value!", "set_value_bang"},
        {"-?!?--!!", "__p_bang_p___bang_bang"},
    }
    for pair in cases {
        source := strings.clone(pair[0])
        actual := kvist.map_name(source)
        delete(source)
        testing.expect_value(t, actual, pair[1])
        delete(actual)
    }
}

@(test)
compile_unicode_names :: proc(t: ^testing.T) {
    source := `(package main)
(defn øk [beløp: int] -> int
  (let [påslag 1] (+ beløp påslag)))
(defn main [] (println (øk 2)))`
    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok {
        testing.expect_value(t, err.message, "")
        return
    }
    defer delete(output)
    testing.expect(t, strings.contains(output, "øk :: proc(beløp: int) -> int"))
    testing.expect(t, strings.contains(output, "påslag := 1"))
    testing.expect(t, strings.contains(output, "øk(2)"))
}
