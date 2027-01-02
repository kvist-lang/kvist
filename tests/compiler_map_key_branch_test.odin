package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import kvist "../src/odin/kvist"

@(test)
map_key_insertion_and_duplicate_discharge_cleanup_per_branch :: proc(t: ^testing.T) {
    source :: `(package tests)
(import fmt "core:fmt")
(import map "kvist:map")
(import t "kvist:test")
(defn record [m: (map string int) n: int] -> (map string int)
  (let [out m k (fmt.aprintf "item%d" n)]
    (if (map.contains? out k)
      (do (inc! out[k]) (delete k))
      (do (set! out[k] 1) (when (!= out[k] 1) (panic "missing key"))))
    out))
(defn reverse-order [m: (map string int) n: int] -> (map string int)
  (let [out m k (fmt.aprintf "item%d" n)]
    (if (not (map.contains? out k))
      (do (set! out[k] 1) (when (!= out[k] 1) (panic "missing key")))
      (do (inc! out[k]) (delete k)))
    out))
(defn maybe-store! [m: (ptr (map string int)) n: int insert: bool]
  (let [k (fmt.aprintf "item%d" n)]
    (if insert
      (do (set! (get m^ k) n) (when (!= (len k) 5) (panic "key unreadable")))
      (when (= (get m^ k) 0) (panic "expected existing key")))))
(t.deftest unique-and-duplicate
  (let [owner (make (map string int) 8) :defer
        first (record owner 4)
        second (reverse-order first 9)
        third (record second 4)
        items (reverse-order third 9)]
    (t.is (= (len items) 2))
    (t.is (= items["item4"] 2))
    (t.is (= items["item9"] 2))
    (for [key _ items] (delete key))))
(t.deftest conditional-key-storage
  (let [table (make (map string int)) :defer]
    (maybe-store! (addr table) 3 true)
    (maybe-store! (addr table) 3 false)
    (t.is (= table["item3"] 3))
    (for [key _ table] (delete key))))`
    output, issue, ok := kvist.compile_source(source)
    defer delete(output)
    defer kvist.compile_error_delete(&issue)
    if !testing.expect(t, ok, issue.message) { return }
    for name in ([]string{"record", "reverse_order"}) {
        start := strings.index(output, fmt.tprintf("\n%s :: proc(", name))
        if !testing.expect(t, start >= 0, output) { return }
        end := strings.index(output[start:], "\n}")
        if !testing.expect(t, end > 0) { return }
        body := output[start:start+end]
        // A deferred delete left armed on insertion would free the key
        // still used by the map. Check the generated code before running it.
        if !testing.expect_value(t, strings.count(body, "delete(k)"), 1) { return }
        if strings.contains(body, "defer ") {
            split := strings.index(body, "else {")
            if !testing.expect(t, split > 0 && strings.contains(body[:split], " = false") &&
                               strings.contains(body[split:], " = false"), body) { return }
        }
    }

    dir, err := os.make_directory_temp("", "kvist-map-key-branch-*", context.allocator)
    if !testing.expect(t, err == nil) { return }
    defer delete(dir)
    defer os.remove_all(dir)
    root := compiler_test_repo_root()
    binary, built := build_test_kvist_binary(t, root, dir)
    if !built { return }
    defer delete(binary)
    file := fmt.tprintf("%s/main.kvist", dir)
    if !testing.expect(t, os.write_entire_file_from_string(file, source) == nil) { return }
    state, stdout, stderr, exec_err := os.process_exec({
        command = {binary, "test", file, "--track-memory", "--ownership-audit"},
        working_dir = root,
    }, context.allocator)
    defer delete(stdout)
    defer delete(stderr)
    testing.expectf(t, exec_err == nil && state.exited && state.exit_code == 0 &&
                    !strings.contains(string(stderr), "warning["), "%s%s", string(stdout), string(stderr))
}
