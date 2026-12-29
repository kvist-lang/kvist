package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
returned_structs_keep_borrowed_views_and_owned_copies_separate :: proc(t: ^testing.T) {
    source := `(package main)
(import fmt "core:fmt")
(import strings "core:strings")
(defstruct Session [path: string])
(defstruct Pair [path: string copy: string])
(defstruct View [bytes: []byte])
(defn create! [path: string] -> [session: Session ok: bool]
  (return (Session path) true))
(defn direct [path: string] -> Session (return (Session :path path)))
(defn borrowed [path: string] -> [session: Session ok: bool]
  (let [alias path] (return (Session :path alias) true)))
(defn borrowed-bytes [b: []byte] -> [view: View ok: bool] (return (View b) true))
(defn copied [path: string] -> Session (return (Session (strings.clone path))))
(defn mixed [path: string] -> [value: Pair ok: bool]
  (return (Pair :copy (strings.clone path) :path path) true))
(defn run [path: string bytes: []byte]
  (let [[s ok] (create! path)
        direct-value (direct path)
        [alias good] (borrowed path)
        [v valid] (borrowed-bytes bytes)
        cloned (copied path)
        [pair success] (mixed path)]
    (fmt.println s.path ok direct-value.path alias.path good valid v.bytes[0] cloned.path pair.copy pair.path success)))
(defn main [] (let [b ([1]byte [65])] (run "tmp" b[:])))`
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    testing.expect_value(t, len(result.warnings), 0)
    body := aggregate_handoff_proc_body(result.output, "run")
    testing.expect_value(t, strings.count(body, "delete("), 2)
    testing.expect(t, strings.contains(body, "defer delete(cloned.path)"), body)
    testing.expect(t, strings.contains(body, "defer delete(pair.copy)"), body)
    symbols, problem, known := kvist.symbols_source(source)
    defer delete(symbols)
    defer kvist.compile_error_delete(&problem)
    if testing.expect(t, known, problem.message) {
        testing.expect(t, !strings.contains(symbols, "consumes="), symbols)
    }
}

@(test)
caller_retains_cleanup_for_text_returned_in_a_tuple_field :: proc(t: ^testing.T) {
    source := `(package main)
(import fmt "core:fmt")
(defstruct Session [path: string])
(defn create! [path: string] -> [session: Session ok: bool]
  (return (Session path) true))
(defn seed! [path: string] -> Session
  (let [[s ok] (create! path)] (when (not ok) (panic "bad")) s))
(defn main []
  (let [path (fmt.aprintf "%s/log" "tmp") :defer s (seed! path)]
    (fmt.println s.path)))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect_value(t, strings.count(output, "delete("), 1)
    testing.expect(t, strings.contains(output, "defer delete(path)"), output)
}

@(test)
real_text_consumption_still_rejects_deferred_cleanup :: proc(t: ^testing.T) {
    source := `(package main)
(import fmt "core:fmt")
(defn drop-text [path: string] (let [name path] (delete name)))
(defn consume [path: string] (drop-text path))
(defn run [] (let [name (fmt.aprintf "%s" "tmp") :defer] (consume name)))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    testing.expect(t, !ok && strings.contains(err.message, "ownership is transferred before scope exit"), err.message)
}

@(test)
repeated_tuple_views_leave_one_cleanup_with_the_caller :: proc(t: ^testing.T) {
    source := `(package main)
(import fmt "core:fmt")
(defstruct Session [path: string])
(defn open [path: string] -> [session: Session ok: bool] (return (Session path) true))
(defn main []
  (let [path (fmt.aprintf "%s/log" "tmp") :defer
        [one _] (open path)
        [two _] (open path)]
    (fmt.println one.path two.path path)))`
    result, err, ok := kvist.compile_source_with_map(source)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    defer delete(result.output)
    defer kvist.source_map_slice_delete(result.source_map)
    defer kvist.compile_warning_slice_delete(result.warnings)
    testing.expect_value(t, len(result.warnings), 0)
    testing.expect_value(t, strings.count(result.output, "delete("), 1)
    testing.expect(t, strings.contains(result.output, "defer delete(path)"), result.output)
}

@(test)
locally_owned_view_arguments_cannot_escape_through_returned_fields :: proc(t: ^testing.T) {
    header :: `(package main)
(import fmt "core:fmt")
(defstruct Session [path: string])
(defn open [path: string] -> [session: Session ok: bool] (return (Session path) true))
(defn wrap [path: string] -> Session (let [[s _] (open path)] s))
`
    for example in ([]string{
        `(let [s (wrap (fmt.aprintf "%s" "tmp"))] s)`,
        `(let [[s _] (open (fmt.aprintf "%s" "tmp"))] s)`,
        `(let [path (fmt.aprintf "%s" "tmp") [s _] (open path)] s)`,
        `(let [path (fmt.aprintf "%s" "tmp") :defer [s _] (open path)] s)`,
    }) {
        source := strings.concatenate({header, "(defn out [] -> Session ", example, ")"})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expect(t, !ok && strings.contains(err.message, "returned value"), example)
    }
}

@(test)
direct_record_constructor_moves_a_fresh_string_into_its_field :: proc(t: ^testing.T) {
    source :: `(package main)
(import strings "core:strings")
(defstruct Line [text: string size: int])
(defn copied [s: string] -> string (strings.concatenate ([]string [s ""])))
(defn line [text: string] -> Line (Line (copied text) 1))
(defn demo [] -> int (let [item (line "test")] (count item.text)))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect_value(t, strings.count(output, "delete("), 1)
    testing.expect(t, strings.contains(output, "defer delete(item.text)"), output)
}

@(test)
borrowed_text_cannot_escape_the_temporary_used_by_a_trim_wrapper :: proc(t: ^testing.T) {
    header :: `(package main)
(import text "core:strings")
(defn strip [s: string] -> string (text.trim_right_space (text.trim_left_space s)))
(defn demo [s: string] -> string (let [trimmed (strip (text.to_lower s))] `
    for test in ([]struct { tail: string, valid: bool }{
        {"trimmed", false}, {"(slice trimmed 1)", false}, {"(text.clone trimmed)", true},
    }) {
        source := strings.concatenate({header, test.tail, "))"})
        defer delete(source)
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        testing.expectf(t, test.valid == ok, "%s - %s", test.tail, err.message)
        if !test.valid { testing.expect(t, strings.contains(err.message, "returned value borrows"), test.tail) }
    }
}

@(test)
returning_a_record_needs_a_path_to_the_input_storage :: proc(t: ^testing.T) {
    header :: `(package main)
(import text "core:strings")
(defstruct Entry [value: string])
(defstruct Result-Page [entries: [dynamic]Entry label: string])
(defn rows [key: string] -> [items: [dynamic]Entry ok: bool]
  (let [out (make [dynamic]Entry)]
    (append (addr out) (Entry "independent"))
    (return out true)))
(defn read [key: string] -> Result-Page
  (let [[items _] (rows key)] (Result-Page items `
    for example in ([]struct { field: string, valid: bool }{
        {`"ready"`, true},
        {`key`, false},
        {`(text.trim_space key)`, false},
        {`(text.clone key)`, true},
    }) {
        source := strings.concatenate({header, example.field, `)))
(defn result [] -> Result-Page
  (let [key (text.clone " abc ") page (read key)] page))`})
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, ok == example.valid, "%s %s", example.field, issue.message)
        if !example.valid { testing.expect(t, strings.contains(issue.message, "returned value"), issue.message) }
    }
}

@(test)
conditional_string_in_a_local_wrapper_needs_an_owner :: proc(t: ^testing.T) {
    source :: `(package main)
(import strings "core:strings")
(defstruct Box [text: string])
(defn wrap [s: string] -> Box (Box s))
(defn copy [s: string] -> string (strings.clone s))
(defn demo [flag: bool s: string] -> int
  (let [x (wrap (if flag s (copy s)))] (count x.text)))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    testing.expect(t, !ok && strings.contains(issue.message, "owned result"), issue.message)
}
