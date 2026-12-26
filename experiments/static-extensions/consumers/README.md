# Reading process output through Reducible

The [line adapter](lines/lines.kvist) gives `kvist-cli`'s existing
`RunResult` a reduction over the lines of stdout. The [report package](report/report.kvist)
imports neither the process library nor the adapter. Its first-failure
search works on a captured process and an ordinary slice of strings.

```clojure
(defn first-failure [rows: $C] -> string
  (reduce (fn [previous: string, line: string] -> string
            (if (strings.has_prefix line "FAIL ") (reduced line) previous))
    "" rows))
```

The [entry package](tests/main.kvist) opts in by importing `lines` directly.
A line borrows bytes from stdout. Consume the result before calling
`cli.delete-run-result!`. The `badge` example passes the line to
`kvist-html` and returns owned, escaped HTML that survives process cleanup.

## Reproduce locally

Run the [opt-in check](verify.py) from the Kvist repository root.
`--repos` points to the parent directory of four local Git repositories.
The compiler suite has no dependency on those repositories.

```sh
python3 experiments/static-extensions/consumers/verify.py --repos ..
```

The script reads pinned Git objects into a temporary directory. It leaves
checkouts untouched and uses no network. The `kvist-io` repository must
also contain `45c8aab5`, the exact gitlink from `kvist-json`. The script
builds two compilers from this checkout. To reuse matching binaries, add
`--default /path/to/kvist --experimental /path/to/kvist-exp`.

## Results on 26 December 2026

Kvist `c94bc9fa`, Odin `dev-2026-09:a2fb372b7`, macOS arm64. Both modes
passed all 21 upstream tests with memory tracking and ownership auditing.

| Repository | Revision | Tests per mode |
|---|---|---:|
| kvist-cli | `dccb35ac` | 1 |
| kvist-html | `de88db4d` | 18 |
| kvist-io | `8e85316c` | 1 |
| kvist-json | `f7eb1e16` | 1 |

The HTML revision includes the upstream constructor migration. Older
`3cb05c4` uses `(Render-Error [])` for an empty string field, which fails
the current type check in both modes. At the tested revisions the HTML
suite emits six conservative `KVO008` warnings and the adapter suite emits
two. They refer to mixed return paths in HTML rendering.

The five additional experimental tests cover real process output, blank
lines, CRLF, a final unterminated record, early termination and ownership
of the rendered text. The [fixture](fixture/main.kvist) prints a separate
diagnostic to stderr. The script checks for both concrete Odin procedures,
then removes the entry import and the registration separately. Each edit
must reject the receiver even with a warm cache. Restoring the file must
recover the cached program and pass all tests.

## Borrow check

The verifier also checks a deliberately invalid edit without running it.
Returning `(report.first-failure process)` directly from `badge` would
release stdout before its borrowed line reached the caller. The ownership
audit emits a conservative `KVO005` naming `process.stdout`.

The [borrow tests](../../../tests/compiler_reduction_borrows_test.odin)
cover both positional and named cursor construction, several reference
fields, and helpers opening or pulling from an iterator. The compiler
follows the field supplying a returned string or slice. A separate field
used to compute the length does not become the owner.

The check also follows positional forwarding calls, including reordered
arguments and simple immutable result aliases, with a depth limit of 24.
It requires an inline reducer and visible deferred cleanup of the source
field. Mutation, unknown provenance and arbitrary intermediate transforms
can prevent a proof. Keep the owner alive through the last use.
