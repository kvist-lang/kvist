package tests

import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
map_projection_tracks_requested_keys_through_forwarding :: proc(t: ^testing.T) {
    source :: `(package main)
(import "kvist:core" :refer [select-keys update-vals])
(defn positive? [x: int] -> bool (> x 0))
(defn flags [m: map[string]int ks: []string] -> map[string]bool
  (-> m (select-keys ks) (update-vals positive?)))
(defn sample [keys: []string] -> map[string]bool
  (let [m (map[string]int {"a" 1}) :defer]
    (flags m keys)))
(defn pick [requests: []string data: map[string]int] -> map[string]int
  (let [result (make map[string]int)]
    (for [k requests]
      (let [[v ok] (get data k)]
        (when ok (set! (get result k) v))))
    result))
(defn pick-sample [keys: []string] -> map[string]int
  (let [stock (map[string]int {"a" 1}) :defer]
    (pick keys stock)))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for name in ([]string{"defer delete(m)", "defer delete(stock)", "defer delete(kvist_thread_"}) {
        testing.expect_value(t, strings.count(output, name), 1)
    }
}

@(test)
map_projection_rejects_borrowed_keys_values_and_unproven_writes :: proc(t: ^testing.T) {
    prefix :: `(package main)
(import text "core:strings")
(import "kvist:core" :refer [select-keys update-vals])
(defn positive? [x: int] -> bool (> x 0))
(defn flags [m: map[string]int ks: []string] -> map[string]bool
  (-> m (select-keys ks) (update-vals positive?)))
`
    for body in ([]string{
        `(defn bad [m: map[string]int] -> map[string]bool
  (let [key (text.clone "a") :defer ks ([]string [key])]
    (flags m ks)))`,
        `(defn bad [keys: []string] -> map[string]string
  (let [name (text.clone "a") :defer m (map[string]string {"a" name})]
    (select-keys m keys)))`,
        `(defn bad [] -> map[string]bool
  (let [key (text.clone "a") :defer m (map[string]int {key 1})]
    (update-vals m positive?)))`,
        `(defn write [data: map[string]string ks: []string] -> map[string]bool
  (let [out (make map[string]bool)]
    (for [key ks]
      (let [[key ok] (get data key)]
        (when ok (set! (get out key) ok))))
    out))
(defn bad [keys: []string] -> map[string]bool
  (let [name (text.clone "a") :defer m (map[string]string {"x" name})]
    (write m keys)))`,
    }) {
        source := strings.concatenate({prefix, body})
        defer delete(source)
        output, issue, ok := kvist.compile_source(source)
        defer delete(output)
        defer kvist.compile_error_delete(&issue)
        testing.expectf(t, !ok && strings.contains(issue.message, "returned value depends on"), "%s: %s", body, issue.message)
    }
}
