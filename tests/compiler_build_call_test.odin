package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

BUILD_LABEL_FIXTURE :: `
(defstruct Row [user-id: string])
(defmacro label [T f]
  (let [key (name (first (first (struct-fields T))))]
    (quasiquote (defn (unquote f) [] -> string (unquote (build-call wire key))))))
(derive label Row row-label)
`

check_build_label :: proc(t: ^testing.T, definitions: string, expected: string, success := true, imports := "") {
    source := fmt.aprintf("(package main)\n%s%s%s", imports, BUILD_LABEL_FIXTURE, definitions)
    defer delete(source)
    code, err, ok := kvist.compile_source(source)
    defer delete(code)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok == success && strings.contains(code if ok else err.message, expected),
                   fmt.tprintf("expected %s, got %s", expected, err.message if !ok else "unexpected compiled code"))
}

@(test)
build_calls_bind_typed_locals_and_shared_predicates :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_BUILD_CALL { return }
    check_build_label(t, `
(defn wire [field: string] -> string
  (let [normalized: string (key-of field)
        visible (let [accepted (include? normalized)] (and accepted (not (= field "skip"))))]
    (if visible (key-of normalized) "none")))
(defn- include? [s: string] -> bool (or (= s "id") (= s "name")))
(defn- key-of [s: string] -> string (if (= s "user-id") "id" s))
`, "return \"id\"")
    // A predicate is also a macro value. False must not be a truthy syntax node.
    code, err, ok := kvist.compile_source(`(package main)
(defstruct Row [user-id: int])
(defn expose? [field: string] -> bool (if (= field "user-id") false true))
(defmacro inspect [T f]
  (let [key (name (first (first (struct-fields T))))]
    (quasiquote (defn (unquote f) [] -> bool
      (unquote (if (build-call expose? key) true false))))))
(derive inspect Row visible?)
`)
    defer delete(code)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, ok && strings.contains(code, "return false"), err.message)
}

@(test)
build_calls_reject_invalid_transitive_bodies_and_shadowed_callees :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_BUILD_CALL { return }
    check_build_label(t, `
(defn wire [s: string] -> string (a s))
(defn a [s: string] -> string (b s))
(defn b [s: string] -> string (if (= s "never") (a s) s))
`, "cyclic build-call: wire -> a -> b -> a", false)
    for body in ([]string{
        "(if (= s \"never\") (println s) s)",
        "(let [f s] (f s))", "(let [x s :defer] x)", "(let [x s] (set! x s))",
        "(let [x (f (= s \"no\"))] x)", "(let [x: bool s] s)",
        "(let [x s] absent)", "(let [x s] *1)", "(if (and false (println s)) s s)",
        "(let [x (if (= s \"no\") s true)] x)", "(let [x y y s] x)",
    }) {
        check_build_label(t, fmt.tprintf(`
(defn f [s: string] -> string s)
(defn wire [s: string] -> string (nested s))
(defn nested [s: string] -> string %s)
`, body), "build-call requires a pure scalar", false)
    }
}

@(test)
build_calls_charge_reused_plans_for_every_invocation :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_BUILD_CALL { return }
    // leaf costs one expression. Each wN costs three plus twice its
    // predecessor, so w10 costs 4093 and w11 costs 8189.
    for levels in ([]int{10, 11}) {
        b := strings.builder_make()
        defer strings.builder_destroy(&b)
        fmt.sbprintf(&b, "(defn w0 [s: string] -> string s)\n")
        for i in 1..=levels {
            fmt.sbprintf(&b, "(defn w%d [s: string] -> string (w%d (w%d s)))\n", i, i-1, i-1)
        }
        fmt.sbprintf(&b, "(defn wire [s: string] -> string (w%d s))", levels)
        check_build_label(t, strings.to_string(b), "return \"user-id\"" if levels == 10 else "4096 expression visits", levels == 10)
    }
}

@(test)
build_calls_bound_depth_even_when_the_tail_was_prepared_earlier :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_BUILD_CALL { return }
    for levels in ([]int{30, 31}) {
        b := strings.builder_make()
        defer strings.builder_destroy(&b)
        fmt.sbprintf(&b, "(defn w0 [s: string] -> string s)\n")
        for i in 1..=levels {
            fmt.sbprintf(&b, "(defn w%d [s: string] -> string (w%d s))\n", i, i-1)
        }
        // The outer call is visited first, so wN-1 is already prepared
        // when the planner reaches wN in the argument.
        fmt.sbprintf(&b, "(defn wire [s: string] -> string (w%d (w%d s)))", levels-1, levels)
        check_build_label(t, strings.to_string(b), "return \"user-id\"" if levels == 30 else "depth exceeds 32", levels == 30)
    }
}
