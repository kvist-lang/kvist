# Propagating ordinary results with `try`

The standard compiler accepts `(try call)`. Run the [small program](../../examples/language/try.kvist)
and the failure paths from the repository root.

```sh
odin build src/cli/kvist -warnings-as-errors -out:./kvist
./kvist run examples/language/try.kvist
for suite in imports ordering scopes partials cleanup files retries
do
  ./kvist test "experiments/try/$suite/main.kvist" --ownership-audit --track-memory || exit 1
done
```

The example prints `2 Invalid`. The first two IDs pass validation and
the third fails before the counter advances.

| Suite | What to check |
|---|---|
| [imports](imports/main.kvist) | A failed load returns zero. Failure on save 43 returns 42 and the original error. No later save runs. |
| [records](imports/records.kvist) | A macro returning a single error evaluates its destination once. The outer function skips the success path after a failed reduction. |
| [ordering](ordering/main.kvist) | Trace digits record exactly which arguments, branches and later bindings run. Only the selected side of a short circuit runs. |
| [scopes](scopes/main.kvist) | Shadowed status names, expression blocks, a nested function, a loop condition and an error enum imported from another package. |
| [partials](partials/main.kvist) | Independently owned and borrowed slots, discarded values, transfer of one sibling, a callback, a slice allocation, owned text and Data. A call with reordered named arguments pairs a borrowed window with owned scratch storage on both exits. A second example follows a fresh copy and a view of either input through a forwarding call or a direct return. |
| [cleanup](cleanup/main.kvist) | Fail at each acquisition or after both. Preserve existing named outputs, forward partials with `:or-return` and run `:errdefer` on failure. |
| [files](files/main.kvist) | Open and read a real file, then test a missing path. Check the original `os.Error` and the byte count. |
| [retries](retries/main.kvist) | Keep input order and duplicates. A bad delay after several good ones releases the partially built array. |

[Compiler tests](../../tests/compiler_try_test.odin) also check diagnostic
spans, generated names, single evaluation, invalid contracts, quoted data
and existing procedures called `try`. [Lifetime tests](../../tests/compiler_try_lifecycle_test.odin)
compare lowered calls with ordinary destructuring and check when a named
result can still be proven empty on failure. The Odin matrix runs the
seven suites and checks both outcomes in a persistent REPL.

See the [language reference](../../docs/language.md#propagating-failure-with-try)
and [cleanup rules](../../docs/ownership.md#cleanup-on-a-try-exit).
