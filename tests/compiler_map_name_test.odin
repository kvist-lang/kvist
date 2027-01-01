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

@(test)
reject_colliding_local_spellings :: proc(t: ^testing.T) {
    sources := []string{
        `(package main)
(defn f [user-id: int, yes: bool]
  (when yes (let [user_id 2] (println user-id user_id))))`,
        `(package main)
(defn f [user-id: int, user_id: int] (println user-id user_id))`,
        `(package main)
(defn f [] (let [user-id 1 user_id: int 2] (println user-id user_id)))`,
        `(package main)
(defn f [user-id: int] (for [user_id ([]int [2])] (println user-id user_id)))`,
        `(package main)
(defn f [user-id: int] (let [g (fn [user_id: int] -> int user-id)] (println (g 1))))`,
    }
    for source in sources {
        _, err, ok := kvist.compile_source(source)
        testing.expect_value(t, ok, false)
        testing.expect(t, strings.contains(err.message, "'user_id' conflicts with 'user-id'"))
        testing.expect_value(t, err.span.start, strings.index(source, "user_id"))
        delete(err.message)
    }
}

@(test)
allow_separate_local_scopes_and_quoted_bindings :: proc(t: ^testing.T) {
    source := `(package main)
(defn f []
  (let [user-id 1] (println user-id))
  (let [user_id 2] (println user_id))
  (println '(let [user-id 1 user_id 2] user-id)))`
    output, err, ok := kvist.compile_source(source)
    testing.expect_value(t, ok, true)
    if !ok { testing.expect_value(t, err.message, ""); return }
    delete(output)
}

@(test)
pattern_bindings_reject_odin_name_collisions :: proc(t: ^testing.T) {
    for source in ([]string{
        `(package main)
(defn f [user-id: int]
  (when true
    (let [[user_id] ([]int [2])]
      (println user-id user_id))))
(defn main [] (f 1))`,
        `(package main)
(defn f [user-id: int] (let [[_ user_id] (values)] (println user-id user_id)))`,
        `(package main)
(defn f [user-id: int] (let [[user_id ok] (values) :or-return] (println user-id user_id)))`,
        `(package main)
(defn f [user-id: Data] (let [{:person/keys [user_id]} user-id] (println user_id)))`,
        `(package main)
(defn f [user-id: Data] (let [{[x & user_id] :items} user-id] (println x user_id)))`,
        `(package main)
(defn f [user-id: Data] (for [{:keys [x] :as user_id} user-id] (println x user_id)))`,
        `(package main)
(defn f [user-id: Data] (match user-id {:k (as user_id _)} user_id :else nil))`,
        `(package main)
(defn f [user-id: int] -> [user_id: int] (return user-id))`,
        `(package main)
(defn f [] (let [[user-id user_id] ([]int [1 2])] (println user-id user_id)))`,
    }) {
        output, err, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&err)
        if !testing.expect(t, !ok, source) { continue }
        testing.expect(t, strings.contains(err.message, "'user_id' conflicts with 'user-id' at 2:"), err.message)
        testing.expect_value(t, err.span.start, strings.index(source, "user_id"))
    }
}

@(test)
pattern_bindings_stay_in_their_own_scopes :: proc(t: ^testing.T) {
    source := `(package main)
(defn f [user-id: int]
  (when true (let [[local] ([]int [2])] (println user-id local))))
(defn g [items: Data] -> Data
  (let [{:keys [user-id] :or {user-id 1}} items] (println user-id))
  (let [[user_id] items] (println user_id))
  (match items {:a user-id} user-id {:b user_id} user_id :else nil))
(defn h [user-id: Data] -> Data
  (let [{x :user_id} user-id] x))`
    output, err, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&err)
    if !testing.expect(t, ok, err.message) { return }
    testing.expect(t, strings.contains(output, "println(user_id, local)"))
}
