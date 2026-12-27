package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../../odin/kvist"

@(test)
repl_session_tracks_generated_bindings_across_submissions :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    session: Repl_Session
    defer repl_session_delete(&session)
    first :: `(defmacro install [n: int f: Symbol] (quasiquote (defn (unquote f) [] -> int (unquote n))))
(install 21 answer)
(answer)`
    for source, i in ([]string{first, "(install 42 answer)", "(install 99 another)"}) {
        definitions := repl_session_persistent_definitions(&session, source)
        defer delete(definitions)
        if !testing.expect(t, definitions != "", source) { return }
        repl_session_commit(&session, definitions, source, "", i+1)
    }
    index, found := repl_binding_index(&session, "answer")
    if !testing.expect(t, found) { return }
    binding := &session.bindings[index]
    testing.expect_value(t, binding.version, 2)
    testing.expect_value(t, binding.source, "(install 42 answer)")
    if testing.expect_value(t, len(binding.dependencies), 1) {
        testing.expect_value(t, binding.dependencies[0], "install")
    }
    blocked, dropped := repl_session_drop_binding(&session, "install")
    defer delete(blocked)
    testing.expect(t, !dropped && strings.contains(blocked, "depend on it"), blocked)
    msg, removed := repl_session_drop_binding(&session, "answer")
    defer delete(msg)
    testing.expect(t, removed, msg)
    retained := repl_session_source(&session)
    defer delete(retained)
    testing.expect(t, !strings.contains(retained, " answer)"))
    testing.expect(t, strings.contains(retained, "(install 99 another)"))
}

@(test)
repl_imported_generator_drop_uses_committed_slots_even_after_a_broken_edit :: proc(t: ^testing.T) {
    when !kvist.EXPERIMENTAL_TYPED_MACROS { return }
    dir, problem := os.make_directory_temp("", "kvist-repl-drop-generator-*", context.allocator)
    if !testing.expect(t, problem == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    if !testing.expect(t, os.make_directory(fmt.tprintf("%s/lib", dir)) == nil) { return }
    path := fmt.tprintf("%s/main.kvist", dir)
    lib := fmt.tprintf("%s/lib/lib.kvist", dir)
    if !testing.expect(t, os.write_entire_file_from_string(path, "(package main)") == nil) { return }
    if !testing.expect(t, os.write_entire_file_from_string(lib, `(package lib)
(defmacro emit [T: Type f: Symbol] (quasiquote (defn (unquote f) [] -> int 42)))`) == nil) { return }

    session: Repl_Session
    defer repl_session_delete(&session)
    for source, i in ([]string{
        "(import g \"lib\")\n(defstruct Row [id: int])",
        "(g.emit Row answer)\n(answer)",
        "(g.emit Row answer)\n(g.emit Row other)",
    }) {
        definitions := repl_session_persistent_definitions(&session, source, path)
        defer delete(definitions)
        if !testing.expect(t, definitions != "", source) { return }
        repl_session_commit(&session, definitions, source, "", i+1, path)
    }
    index, found := repl_binding_index(&session, "answer")
    if !testing.expect(t, found) { return }
    binding := &session.bindings[index]
    testing.expect_value(t, binding.version, 2)
    testing.expect_value(t, binding.source, "(g.emit Row answer)")
    if testing.expect_value(t, len(binding.dependencies), 1) {
        testing.expect_value(t, binding.dependencies[0], "Row")
    }
    if !testing.expect(t, os.remove(lib) == nil) { return }
    message, dropped := repl_session_drop_binding(&session, "answer")
    defer delete(message)
    testing.expect(t, dropped, message)
    history := repl_session_source(&session)
    defer delete(history)
    testing.expect(t, !strings.contains(history, "answer"), history)
    testing.expect(t, strings.contains(history, "(g.emit Row other)"), history)
    testing.expect(t, strings.contains(history, "(import g \"lib\")"), history)
    repl_session_clear(&session)
    testing.expect_value(t, len(session.committed_generators), 0)
}
