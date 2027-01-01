# How many fields are on the first review page?

The Ro Next planner compares a proposed museum configuration with the
current workspace. A review page displays up to N actions whose `:code`
is `"ok"` and whose `:fields` is a vector. The user can see unchanged
actions. A blocked action gets no slot. The review counts describe
individual rows, even when a different row blocks the whole plan.

The [query library](review/review.kvist) defines two stateless readers
using [defreader](../../../src/kvist/protocols/readers). One selects
actions by code. The other returns the number of changed fields and a
presence flag. An empty vector has width zero and consumes a slot.
An absent vector has no width and consumes none.

```clojure
(defreader Allowed allowed? read-allowed)
(defreader Width width read-width)
(def widths (comp (filter allowed?) (keep width)))
```

The [client](checks/main.kvist) calls `(q.width action)`, obtains a
summary with `(q.first-page actions 1)`, or reuses the same query with
its own terminal operation, `(transduce q.widths + 0 actions)`.
On the raw actions, `(coll.some q.width actions)` skips a missing list
and stops at the first present list, including an empty one. The page
limit applies after both selection steps. A direct loop checks
the result at limits 0, 1, 2 and 5 and over the full input.

| Plan or synthetic input | First action on the page | All eligible actions | Total fields |
| --- | --- | ---: | ---: |
| Rename and reorder the loan status | Unchanged kind, zero fields | 2 | 2 |
| Disable status on an in-use kind and rename the loan status | Renamed status, one field | 1 | 1 |
| Absent field list, empty field list, then one order change | Empty field list, zero fields | 2 | 1 |

A fourth check summarizes the unchanged plan. The reduction makes zero
allocation calls through `context.allocator` after the planner has built
the rows. Only two integers survive the release of the plan. The
[compile-only client](invalid.kvist.in) passes the two-result reader to
`map`. The diagnostic points to `q.width` and requires a decision about
the second result.

## Run

```sh
python3 -Bu experiments/ro-config/queries/verify.py --ro ~/Projects/ro/ro-next --compiler ./kvist
```

The [driver](verify.py) archives the unmodified domain, bundle and
planner packages at Ro Next `f6ef5a3b`. It uses the [preview](../preview/preview.kvist)
and [museum snapshot](../snapshot.edn) from the configuration experiment.
It checks debug and optimized builds with memory tracking, then verifies
the diagnostic. The only permitted ownership warning is the known
`KVO008` in `bundle.kvist` at line 1221. Use `--library` to set a matching
Kvist package root explicitly.
