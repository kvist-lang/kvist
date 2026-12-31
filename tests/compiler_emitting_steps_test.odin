package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
reduced_diagnoses_unbound_calls_and_allows_explicit_bindings :: proc(t: ^testing.T) {
    for sample in ([]struct{body: string, valid: bool}{
        {`(defn stop [n: int x: int] -> int (if (> x 1) (reduced n) (+ n x)))`, false},
        {`(defn reduced [n: int] -> int n)
          (defn ordinary [n: int] -> int (reduced n))`, true},
        {`(defn ordinary [reduced: (fn [n: int] -> int)] -> int (reduced 1))`, true},
        {`(defn total [xs: []int] -> int
            (transduce (take 4) (fn [n: int x: int] -> int (reduced (+ n x))) 0 xs))`, true},
    }) {
        source := strings.concatenate({"(package main)\n", sample.body})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, ok == sample.valid, sample.body) { continue }
        if !ok {
            testing.expect(t, strings.contains(err.message, "inline fn in reduce or transduce"), err.message)
            testing.expect_value(t, source[err.span.start:err.span.end], "reduced")
        }
    }
}

@(test)
emitting_library_steps_validate_the_static_continuation :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    valid :: open_step_fixture + `
(defn send [s: ^State x: int ctx: (ptr $C) $emit: (fn [c: (ptr C) x: int] -> bool)] -> bool
  (emit ctx x))
(defn flush [s: ^State ctx: (ptr $D) $emit: (fn [c: (ptr D) x: int] -> bool)] (discard s))
(def rule (xf.step start send flush close 2))
(defn total [xs: []int] -> int (transduce rule + 0 xs))`
    when !kvist.EXPERIMENTAL_EXTENSIONS {
        output, issue, ok := kvist.compile_source(valid)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expect(t, !ok && strings.contains(issue.message, "multiple emissions require"), issue.message)
        return
    }
    for sample in ([]struct{from, to, diagnostic: string}{
        {"send flush", "send flush", ""},
        {"$emit:", "emit:", "static $emit"},
        {"(ptr C)", "(ptr D)", "static $emit"},
        {"(ptr C) x: int", "(ptr C) x: []int", "plain value or Data"},
        {"(ptr D) x: int", "(ptr D) x: bool", "same element type"},
        {"send flush", "send finish", "emitting finish expects"},
        {"] -> bool\n  (emit", "] -> int\n  (emit", "bool stop result"},
    }) {
        source, _ := strings.replace_all(valid, sample.from, sample.to, context.temp_allocator)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expectf(t, ok == (sample.diagnostic == ""), "%s: %s", sample.to, err.message) { continue }
        if !ok {
            testing.expect(t, strings.contains(err.message, sample.diagnostic), err.message)
        } else {
            testing.expect_value(t, strings.count(output, ":= send("), 1)
            testing.expect(t, !strings.contains(output, "[dynamic]"))
        }
    }
}

@(test)
fallible_library_steps_require_a_matching_error_handler :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    checked :: open_step_fixture + `
(defenum Read-Error [None Invalid])
(defn read [s: ^State x: int] -> [v: int emit?: bool err: Read-Error] (return x true nil))
(defn done [s: ^State] -> [v: int emit?: bool err: Read-Error] (return 0 false nil))
(defn failed [err: Read-Error] -> int -1)
(defn incorrect [err: int] -> int 0)
(def rule (xf.step start read done close 2))
`
    for sample in ([]struct{expr, diagnostic: string}{
        {`(transduce rule + 0 xs)`, "checked transduce reducer"},
        {`(into [dynamic]int rule xs)`, "checked transduce reducer"},
        {`(transduce rule (xf.checked +) 0 xs)`, "expects 2 arguments"},
        {`(transduce rule (xf.checked + incorrect) 0 xs)`, "checked transduce reducer"},
        {`(transduce rule (xf.checked + absent) 0 xs)`, "plain accumulator type"},
        {`(transduce rule (xf.checked + failed) 0 xs)`, ""},
    }) {
        src := strings.concatenate({checked, "(defn run [xs: []int] -> int ", sample.expr, ")"})
        defer delete(src)
        output, err, ok := kvist.compile_source(src)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expectf(t, ok == (sample.diagnostic == ""), "%s: %s", sample.expr, err.message) { continue }
        if !ok {
            testing.expect(t, strings.contains(err.message, sample.diagnostic), err.message)
        } else {
            testing.expect_value(t, strings.count(output, " = failed("), 2)
        }
    }
}

@(test)
checked_emitting_steps_share_the_error_contract :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_EXTENSIONS { return }
    valid :: open_step_fixture + `
(defenum Read-Error [None Invalid])
(defenum Write-Error [None Full])
(defn send [s: ^State x: int ctx: (ptr $C) $emit: (fn [c: (ptr C) x: int] -> bool)] -> [stop?: bool err: Read-Error]
  (return (emit ctx x) nil))
(defn flush [s: ^State ctx: (ptr $D) $emit: (fn [c: (ptr D) x: int] -> bool)] -> Read-Error .None)
(defn failed [err: Read-Error] -> int -1)
(def rule (xf.step start send flush close 2))
(defn total [xs: []int] -> int (transduce rule (xf.checked + failed) 0 xs))`
    for sample in ([]struct{from, to, diagnostic: string}{
        {"send flush", "send flush", ""},
        {"-> Read-Error .None", "-> Write-Error .None", "same error enum"},
        {"-> Read-Error .None", "(discard s)", "same error enum"},
        {"stop?: bool", "stop?: int", "bool stop result"},
        {"(xf.checked + failed)", "+", "checked transduce reducer"},
    }) {
        source, _ := strings.replace_all(valid, sample.from, sample.to, context.temp_allocator)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expectf(t, ok == (sample.diagnostic == ""), "%s: %s", sample.to, err.message) { continue }
        if ok {
            testing.expect_value(t, strings.count(output, " = failed("), 2)
        } else {
            testing.expect(t, strings.contains(err.message, sample.diagnostic), err.message)
        }
    }
}

@(test)
checked_reducers_select_one_handler_per_error_domain :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    prefix :: open_step_fixture + `
(defenum Read-Error [None Invalid])
(defenum Write-Error [None Full])
(defn read [s: ^State x: int] -> [v: int emit?: bool err: Read-Error] (return x true nil))
(defn done [s: ^State] -> [v: int emit?: bool err: Read-Error] (return 0 false nil))
(defn keep-prefix [n: int err: Read-Error] -> int n)
(defn reset-prefix [err: Read-Error] -> int -1)
(defn write-failed [err: Write-Error] -> int 0)
(defn wrong-acc [x: bool err: Read-Error] -> int 0)
(def rule (xf.step start read done close 2))
`
    for example in ([][2]string{
        {"(overload keep-prefix write-failed)", ""},
        {"(overload write-failed keep-prefix)", ""},
        {"(overload keep-prefix reset-prefix)", "ambiguous checked reducer handlers"},
        {"(overload wrong-acc write-failed)", "plain accumulator type"},
    }) {
        source := strings.concatenate({prefix, "(def failed ", example[0],
            ")\n(defn run [xs: []int] -> int (transduce rule (xf.checked + failed) 0 xs))"})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expectf(t, ok == (example[1] == ""), "%s: %s", example[0], err.message) { continue }
        if ok {
            testing.expect_value(t, strings.count(output, " = keep_prefix("), 2)
            testing.expect(t, !strings.contains(output, " = write_failed("))
        } else {
            testing.expect(t, strings.contains(err.message, example[1]), err.message)
        }
    }
}

@(test)
inline_reducer_cond_requires_a_result_on_every_path :: proc(t: ^testing.T) {
    for sample in ([]struct{op, clauses, diagnostic: string}{
        {"reduce", "(> x 2) (reduced n) (= x 1) n :else (+ n 1)", ""},
        {"transduce (take 4)", "(> x 2) (reduced n) (= x 1) n :else (+ n 1)", ""},
        {"reduce", "(> x 2) (reduced n)", "final :else"},
        {"transduce (take 4)", "(> x 2) (reduced n)", "expects test, then, and else"},
        {"reduce", "(> x 2) (reduced n) :else n x", "test and result"},
        {"reduce", "[(> x 2) (reduced n)] [:else]", "test and result"},
        {"transduce (take 4)", "[(> x 2) (reduced n)] [:else]", "reducer result expression"},
        {"reduce", "(> x 2) (reduced n x) :else n", "reduced expects one value"},
        {"reduce", "(> x 2) (return n true) :else n", "return with one accumulator value"},
        {"transduce (take 4)", "(> x 2) (reduced n x) :else n", "reduced expects one value"},
        {"reduce", "(reduced n) x :else n", "as a result branch"},
        {"transduce (take 4)", "(reduced n) x :else n", "as a result branch"},
    }) {
        source := strings.concatenate({`(package main)
(defn count-until [xs: []int] -> int
  (`, sample.op, " (fn [n: int x: int] -> int (cond ", sample.clauses, ")) 0 xs))"})
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        if !testing.expectf(t, ok == (sample.diagnostic == ""), "%s: %s", source, issue.message) { continue }
        if ok {
            testing.expect(t, !strings.contains(output, "reduced("), output)
        } else {
            testing.expect(t, strings.contains(issue.message, sample.diagnostic), issue.message)
        }
    }
}

@(test)
inline_reduce_returns_continue_the_source :: proc(t: ^testing.T) {
    when !kvist.CORE_COLLECTIONS { return }
    source :: INTO_SIGNAL_PREFIX + `
(defn total [xs: []int] -> int
  (reduce (fn [acc: int n: int] -> int
            (when (= n 1) (return acc))
            (+ acc 1)) 0 xs))
(defn call [f: (fn [n: int] -> int) n: int] -> int (f n))
(defn process [xs: Signal] -> int
  (reduce (fn [acc: int n: int] -> int
            (let [x (call (fn [input: int] -> int (return input)) n)]
              (when (= x 1) (return acc))
              (cond
                [(= x 2) (when (= acc 0) (return (+ acc 10))) acc]
                [(= x 3) (reduced (+ acc 20))]
                [:else (return (+ acc x))]))) 0 xs))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    testing.expect_value(t, strings.count(output, "return acc, false"), 3)
    for fragment in ([]string{
        "return (acc) + (1), false", "return (acc) + (10), false",
        "return (acc) + (20), true", "return (acc) + (x), false", "return input\n",
    }) {
        testing.expect(t, strings.contains(output, fragment), fragment)
    }

    // A returned accumulator still goes through ordinary ownership checks.
    bad := `(package main)
(import strings "core:strings")
(defn bad [xs: []int] -> string
  (reduce (fn [acc: string n: int] -> string
            (let [value (strings.clone "sample") :defer]
              (when (= n 1) (return value))
              acc)) "" xs))`
    result, err, valid := kvist.compile_source(bad)
    defer delete(result)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !valid && strings.contains(err.message, "ownership is transferred"), err.message)
    if !valid { testing.expect_value(t, bad[err.span.start:err.span.end], "value") }
}
