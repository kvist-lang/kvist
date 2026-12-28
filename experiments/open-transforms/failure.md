# Checked batches in ordinary Kvist

A meter reports nonnegative readings in batches of two. Every two batches
form a billing period. A negative reading or an incomplete period cancels
the invoice. The [checked package](checked/checked.kvist) models this
policy with a small typed value. The compiler sees only the existing
experimental step descriptor and an ordinary reduction.

```clojure
(def readings (comp (map checked.reading)
                    (checked.exact-sums 2)
                    (checked.exact-sums 2)))

(defn read-total [xs: []int] -> [total: int err: checked.Batch-Error]
  (checked.unwrap (checked.total readings xs)))

(defn invoice [xs: []int] -> [amount: int err: checked.Batch-Error]
  (let [usage (try (read-total xs))]
    (return (+ usage 10) nil)))
```

A successful `Reading` carries an integer total. On failure its `value`
records the negative input or the number of pending items in the first
incomplete batch. Each grouping step immediately forwards an error it
receives. In this first version the terminal reducer uses `reduced` to stop further pulls and
cancel pending offers. `unwrap` returns zero and the original error to the
caller. Using `try` then skips the fixed charge on failure.

| Input | Outcome |
|---|---|
| `[1 2 3 4]` | The invoice is 20 including the fixed charge. |
| `[1 2 3]` | Completion of the first batch step reports `.Incomplete`. |
| `[1 2]` | Completion of the second batch step reports `.Incomplete`. |
| `[1 2 3 -4 5]` | Both steps have pending items. `.Negative` wins on pull four. |
| `[1 2 3 4 -5]` with `(comp readings (take 1))` | The first period totals 10. The fifth reading is never requested. |

For runtime widths, `(try (checked.width n))` checks the configuration
before starting the reduction. This also reports `.InvalidWidth` when
there is no demand. The example assumes that totals fit in an Odin `int`.

## Where the convention breaks

An unrelated step can swallow a failure because it travels as an item.
Suppose the first raw sample is a calibration reading that should be
skipped. The [counterexample](failure.kvist) uses `[0 -5 1]`.

```clojure
(def pairs (comp (map checked.reading) (checked.exact-sums 2)))

(checked.total (comp pairs (drop 1)) xs) ; silently succeeds with 1
(checked.total (comp (drop 1) pairs) xs) ; reports .Negative
```

In the first form `drop` discards the first output, which is the error.
The buffer still holds 0 and later pairs it with 1. In the second form
`drop` removes the raw calibration reading before validation. Choose this
order only when selection applies to the raw inputs. A predicate that
selects completed groups must explicitly preserve every error. Likewise,
`into` can collect error values without stopping. The next experiment separates
these two paths.

## Separate errors from items

The [checked channel](channel.kvist) repeats the same calculation using
a third result from feed and finish. It carries a typed error enum with
the same successful zero value required by `try`. Only successful items
reach the next value step. The source stops at the first error, all
pending finishes are skipped and the opened stages close in reverse order.

```clojure
(def strict-pairs (checked.strict-sums 2))

(defn valid-usage [xs: []int] -> [value: int err: checked.Batch-Error]
  (checked.unwrap (checked.sum (comp strict-pairs (drop 1)) xs)))

(defn charge [xs: []int] -> [value: int err: checked.Batch-Error]
  (let [usage (try (valid-usage xs))]
    (return (+ usage 10) nil)))
```

Now `[0 -5 1]` reports `.Negative` even with the downstream `drop`.
An incomplete last pair fails during completion. On `[1 2 3 4]`, the
first pair is dropped and the charge is 17. A quota that stops before
an invalid input never requests or validates that input.

The [library](checked/checked.kvist) supplies the success reducer and
a separate error conversion. `checked.sum` and `checked.summarize` use
the same rule with different accumulator types. A checked stage can
also sit downstream of an emitting stage. If it fails during a burst,
the remaining values are skipped. The same rule applies when an upstream
buffer flushes after input ends.

This interface is private and requires the extensions flag. Each stage's feed and
finish must agree on an error enum. Different stages may use independent
enums. The [telemetry consumer](telemetry.md) supplies one handler per
type using an ordinary overload. A handler can receive either the error
alone or the current accumulator and the error. The accumulator must be a
plain value. A bare `transduce`, `into` or `arr.into!` with no matching
error handler is rejected. A checked [decoder](checked/runs.kvist) can emit several readings
from one record. Feed returns a stop flag and an error. Finish returns
the same error type and can flag a missing reading at end of input.
The first terminal event wins. A stage that reports an error after a
downstream stop cannot overwrite the result. The same rule preserves an
earlier downstream error during completion. A [checked window](checked/windows.kvist)
still requires immediate projection and verifies where the slice came from.

## Choosing what to keep on failure

```clojure
(def readings (checked.unpack 10))

(let [xs ([]int [2 5 1 -2])
      saved ([dynamic]int [42])
      err (checked.append! (addr saved) readings xs)
      result (checked.collect readings xs)]
  (defer (delete result.items))
  ;; saved holds [42, 5, 5]. result.items has no backing allocation.
  (println err result.err))  ;; Negative Negative
```

These [Kvist consumers](checked/collect.kvist) implement policy around
the same checked reduction. `checked.collect` owns a fresh integer buffer
and transfers it only on success. The caller deletes the returned buffer.
`checked.append!` leaves the accepted prefix in an existing destination.
`checked.append-pages!` retains each accepted Data group and leaves
cleanup to `data.delete-owned-array!`. All three use the same error
enum. They are examples specialized to the readings library.

The [delivery tests](delivery.kvist) include a producer that ignores
a stop and reports a competing error. The [combined test](combined.kvist)
checks a decoded, sampled stream against a closed-form result and
counts the extra request needed to detect end of input on an iterator.

## Functions and macros

The arithmetic, validation, state transitions and conversion to named
results are ordinary functions. A function can consume a known rule, as
`read-total` does above. A consumer accepting arbitrary rule names still
needs expansion at the call site. Passing a rule through a parameter of
type `$T` reports `local rule is not a transform`. The named reducer
contract returns only its accumulator. The inline reducer inside
`checked.total` is where `reduced` can signal early termination.

## Evidence

Both the [item convention](failure.kvist) and the [separate channel](channel.kvist)
run through 5,616 combinations each of input
length, error position, both widths and downstream quota. The tests check the
first error, successful total and number of pulls. A second sink computes
a batch count and peak from the same rule. A managed step also returns
a Data value with an error to exercise cleanup of discarded offers. The [managed sink](receipt.kvist)
keeps an independent reference to each accepted Data page. An error during
delivery or completion leaves the first page readable and releases the
rejected page. Cleanup does not roll back a committed write.

Run the [open transform suite](README.md#run-the-experiment) with memory
tracking and the ownership audit to exercise both cases.
