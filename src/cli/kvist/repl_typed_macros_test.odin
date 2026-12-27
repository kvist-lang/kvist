package main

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
