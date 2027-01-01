# Typed attributes as callables

The [users package](users/users.kvist) declares `email` once as a value.
The [client](main.kvist) can pass it to an explicit reader or call it
directly. Both reads return a string and a status.

```clojure
(let [[address status] (u.email user)
      [stored known] (u.read-text u.email user)]
  (and (= address stored) (= status known)))
```

The tests distinguish stored `""` and `0` from missing values. An unknown
attribute of the same type returns `.Schema`. A scalar predicate works
as `(filter u.active? users)`. To map addresses, the client explicitly
chooses a label for missing values and keeps stored empty strings.

Run from the Kvist root with a standard compiler built from this tree.

```sh
KVIST_ROOT="$PWD/src/kvist" ./kvist test experiments/callable/main.kvist --track-memory --ownership-audit
```

## Optional replay on Vev

```sh
python3 -Bu experiments/callable/vev/verify.py --vev ~/Projects/vev --compiler ./kvist
```

The [driver](vev/verify.py) exports Vev `b2bb9c61` from local Git into a
temporary directory. It runs the eight existing named attribute tests,
then adds [two forwarding methods](vev/named.kvist.in) and
[one consumer test](vev/attributes.kvist.in) in that directory. A third
run removes those methods and registers [private readers](vev/entry.kvist.in)
in the entry package. The consumer is unchanged. The package that exports
`u.email` cannot refer back to the entry package's private reader.
All three runs use the original declarations, catalog, readers and storage.

The same `u.email` value works in a write, a unique lookup, an explicit
`get` and a direct call. Stored `false` and empty text have status `.Ok`
in the edited entity and `.Missing` in the original. The replay also
checks an undeclared field (`.Schema`) and a reserved entity ID
(`.Invalid`). All runs track memory and allow the existing KVO008
warning for the file handle in Vev's `durable/pages/read.kvist:53`.

### Vev's own adapter

Vev `0f284fcd` adds an independent adapter and invoice queries. On
31 December 2026 the standard Kvist compiler at `b0711f5e` passed all
36 tests in that revision's six API suites with memory tracking. The
only ownership warning was the same page handle. This check uses the
full Vev archive because the edit suite imports the invoicing example.

```sh
(
  set -eu
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  git -C ~/Projects/vev archive 0f284fcd | tar -xf - -C "$work"
  export KVIST_ROOT="$PWD/src/kvist" KVIST_CACHE_DIR="$work/cache"
  for suite in callable attributes collections edits identity reads
  do
    ./kvist test "$work/experiments/functional/api-trials/$suite/main.kvist" \
      --track-memory --ownership-audit
  done
)
```

## Generate typed readers

Use [`kvist:protocols/readers`](../../src/kvist/protocols/readers/readers.kvist)
for a stateless attribute. A single declaration generates an empty
receiver type, a constant and a public `Callable` registration.

```clojure
(package main)
(import "kvist:protocols/readers" :refer [defreader])

(defreader Amount amount read-amount)
(defn- read-amount [field: Amount value: int] -> [n: int present: bool]
  (return value (>= value 0)))

(defn main []
  (let [[n present] (amount 0)] (println n present)))
```

The result is `0 true`. Each invocation supplies one named procedure.
Keep an explicit struct and `extend-type` for receivers with their own
state, such as the user attributes carrying a schema key.

## Export a typed query

The [activity library](users/activity.kvist) decides which statuses
mean absence. The existing `attempts` reader has three outcomes. A
schema error fails the query, missing data contributes nothing and a
stored zero counts as present. The library exports the resulting
optional reader and a saved transformation over active users.

```clojure
(def activity (comp (filter active?) (keep recorded-attempts)))
```

The [client](activity.kvist) imports the users package as `u`. Each
operation can use the same input without sharing traversal state.

| Expression | Meaning |
| --- | --- |
| `(u.recorded-attempts user)` | Read one count with a presence flag. |
| `(coll.some u.recorded-attempts users)` | Stop at the first known count among all users, including zero. |
| `(into [dynamic]int (comp u.activity (take 1)) users)` | Collect the first known count for an active user. The caller owns the result. |
| `(transduce u.activity + 0 users)` | Sum all known counts for active users. |

A named result can bind more than one generic type. The compiler
[checks the full signature](../../tests/compiler_callable_callbacks_test.odin)
before passing the closed procedure to a collection operation. A scalar
`map` cannot drop a status. A query applied to the wrong input type
reports the error at the imported query name in the client.

### Bind a reader to local data

`(u.lookup users)` returns a reader over the supplied slice and a flag.
The [client](activity.kvist) tries indices `[-1 1 0]`. With two users,
`(coll.some reader ids)` skips the invalid index and finds the second
user. A saved `(comp (keep reader) u.activity)` sums three attempts.
Inside a nested scope a new reader sees only the first row and sums zero.
Running the saved query there still gives three. The caller owns the
rows throughout.

### Compare the applications

The [Vev ledger](ledger/README.md) uses checked database entities.
The [Ro planner](../ro-config/queries/README.md) uses decoded Data.
Both clients call the library's summary procedures and also compose
their own terminals with the exported transformation. Each replay
works from a temporary Git archive.

```sh
python3 -Bu experiments/callable/ledger/verify.py --vev ~/Projects/vev --compiler ./kvist
python3 -Bu experiments/ro-config/queries/verify.py --ro ~/Projects/ro/ro-next --compiler ./kvist
```
