# Typed attributes on a Vev entity

Vev's `docs/functional-api.md` at `9c8d8b90` asks how a generic entity can
provide fields of different types. In this [consumer](main.kvist) the
[attribute](billing/billing.kvist) is the protocol receiver. The entity
chooses a database revision. Kvist selects a reader returning an integer
for payment terms and a boolean for the active flag. Each returns a
second boolean for presence.

```clojure
(or-else (b.read-at b.terms account) 14)
(policy.get-or b.read-at b.terms account 14)
(policy.get-or b.read-days b.terms account 14)
```

Use `or-else` for a direct optional read. It preserves stored zero and
false and evaluates the fallback only on a miss. The [generic policy](../../core-foundations/lookup-methods/policy/policy.kvist)
shows how another library can accept a reader as a static argument.
Both the protocol method and the ordinary function select `read-days`
for payment terms. Function arguments, including the fallback, are eager.

The saved transformation `(comp (filter billable?) (map payment-days))`
uses ordinary functions to choose what a missing field means. Accounts with a false or missing
active flag are excluded. Active accounts with missing terms
get 14 days. The result is `[0 14]`. The test also reads the same ID
before and after changing its terms from 0 to 30.

## Reuse one transformation on two sources

```clojure
(def selected-days (comp (filter b.eligible?) (map b.days)))
(into [dynamic]int selected-days terms)
(transduce selected-days + 0 drafts)
```

The [billing package](billing/billing.kvist) projects the Vev fields into
a plain `Terms` record, preserving the presence bits. A local `Draft`
instead has a hold flag and a credit period. Each type supplies a
predicate and a mapper through two independent protocols. The saved
transformation returns `[0 14]` for the projected records and `[7 0]`
for the drafts. The driver checks that both `into` and `transduce`
call each source's concrete procedures directly. The tests also use
the methods with `count-if` and eager `filter` and `map`.

The projection deliberately materializes a native array to compare
it with the in-memory drafts. Direct reads in the earlier example
need no such array.

This is application code. The pinned Vev package stores the active flag
as a number in this fixture. Its reader accepts 0 and 1 and rejects other
present values. The trial covers plain values in memory. It makes no
attribute callable and defines no new storage type or automatic core name.
Borrowed text and validation of a complete invoice remain separate work.

## Reproduce

From the Kvist repository with Odin on `PATH`, run

```sh
TMPDIR=/tmp python3 -Bu experiments/functional-vev/fields/verify.py --vev ~/Projects/vev
```

The [driver](verify.py) archives the pinned package into a temporary
directory, adds the consumer and the existing policy, then builds
standard Kvist. To reuse an installation, add `--compiler PATH` and
`--library PATH` for the matching executable and package root. It
checks the generated calls and runs five tests with memory tracking
in debug and optimized modes. Finally it substitutes an integer
fallback for the boolean flag and checks that compilation fails.
The original Vev checkout and compiler pin stay unchanged.

The trial also reads `b.terms.key` and `b.active.key` directly from
exported bindings. It renames the draft mapper in the temporary billing
package, preserving file size and modification time, then restores the
original name. At each step the selected targets reported for the saved
transformation must match both generated calls. The term reader and
the two predicates stay fixed.
