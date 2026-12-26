package main

import "core:testing"
import kvist "../../../src/odin/kvist"

@(test)
checked_integer_boundaries :: proc(t: ^testing.T) {
    Case :: struct {
        source: string,
        input, expected: int,
        accepted: bool,
    }
    cases := []Case{
        {"(+ n 1)", max(int)-1, max(int), true},
        {"(+ n 1)", max(int), 0, false},
        {"(- n 1)", min(int), 0, false},
        {"(- n)", min(int), 0, false},
        {"(* n -1)", min(int), 0, false},
        {"(/ n -1)", min(int), 0, false},
        {"(/ n 3)", -13, -4, true},
        {"(% n 3)", -13, -1, true},
        {"(/ 8 n)", 0, 0, false},
        {"(% 8 n)", 0, 0, false},
        {"(let [x (* n 2)] (- x 1))", 20, 39, true},
    }
    for c in cases {
        body, _, parsed := kvist.read_single_eval_form(c.source)
        testing.expect_value(t, parsed, true)
        if !parsed { continue }
        defer kvist.delete_borrowed_cst_form(&body)
        helper := kvist.Proc_Decl{}
        append(&helper.params, kvist.Param{name = "n", ty = "int"})
        append(&helper.body, body)
        defer delete(helper.params)
        defer delete(helper.body)
        for _ in 0..<64 {
            value, ok := evaluate(helper, c.input)
            testing.expect_value(t, ok, c.accepted)
            if ok { testing.expect_value(t, value, c.expected) }
        }
    }
}
