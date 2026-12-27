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

The original check used Kvist `c94bc9fa`. P21 repeated the check with
the nested report on macOS arm64 with Odin `dev-2026-09:a2fb372b7`.
Both modes passed all 21 upstream tests with memory tracking and ownership
auditing.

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

The eight additional experimental tests cover real process output, blank
lines, CRLF, a final unterminated record, early termination and ownership
of the rendered text. The [fixture](fixture/main.kvist) prints a separate
diagnostic to stderr. The script checks for both concrete Odin procedures,
then removes the entry import and the registration separately. Each edit
must reject the receiver even with a warm cache. Restoring the file must
recover the cached program and pass all tests.

## Borrow check

The verifier audits seven invalid edits without executing them. Each
returns a line after the process cleanup releases stdout. Each must
produce exactly one `KVO005` naming `process.stdout`. The cases cover a
direct reduction, a forwarded result, an eager `map` followed by `find`,
a fused `transduce`, a `mapcat` pipeline returning a nested record and
two `mapcat` pipelines that split a line into fields.

Both `split-badge` and `collected-badge` call `strings.split_n` through a
wrapper. The transform releases the temporary slice of string descriptors
on each iteration, including when the reducer stops with `reduced`. The
field bytes still belong to `process.stdout`. One test selects a field
in the reducer and the other reads it from an eager array. Both render
the field while stdout is live. Returning either field directly triggers
the borrow diagnostic.

In `first-detail`, each fixed pair contains two views into the same line.
The reducer drops the first view and stops at the second one. Putting
that view into `Badge.detail.html` preserves the loan. Rendering a new
HTML string before process cleanup lets the badge outlive the process.

The [tracked examples](tests/main.kvist) also check the safe paths.
Here the array owns its slots. Its strings still point into the process.

```clojure
(defn first-view [process: cli.RunResult] -> string
  (let [rows (map line-view process) :defer]
    (report.first-failure rows)))
```

This result can outlive `rows`. The caller must finish reading it before
`cli.delete-run-result!`. Both `eager-badge` and `fused-badge` render a
separate HTML string before releasing the process. The verifier compares
those strings after cleanup.

The [borrow tests](../../../tests/compiler_reduction_borrows_test.odin)
cover positional and named cursor construction, multiple reference
fields, reordered arguments and helpers opening or pulling from an
iterator. The check follows the field supplying the text or slice.
A field used only to compute a length does not own the result.

The analysis follows simple immutable bindings and forwarding calls up
to a depth of 24. It checks the value slot of `find` and `keep`, and
follows item selection through `nth`, indexing and `into`. A predicate
can inspect an item without borrowing storage for the result. A copied
or constant result ends the dependency. The shallow array exception
requires a fresh buffer of strings or slices and uses that only pass
elements onward. Custom cleanup, mutation, slot addresses and captures
still require the ordinary escape checks.

The owner cleanup must be visible. A nested record can draw on several
different owners. The analysis tracks individual fields up to 24 levels
and 512 expressions per source. Unknown callbacks and arbitrary control
flow can still prevent the compiler from proving a dependency. Keep the owner alive through
the last use even when the audit is silent.
