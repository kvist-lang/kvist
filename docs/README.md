# Your first Kvist program

Kvist is a statically typed Lisp that compiles to readable Odin. Start with
a small invoice report, change its input in the REPL, then inspect the loop
that runs in the executable. This guide uses the standard compiler.

## Build the CLI

Install [Odin](https://odin-lang.org/docs/install/) and run these commands.

```sh
git clone https://github.com/kvist-lang/kvist.git
cd kvist
odin build src/cli/kvist
```

Run these examples from the repository root. The CLI finds the shipped
Kvist packages beside the checkout's executable.

## Add up paid invoices

Open [paid-total.kvist](../examples/collections/paid-total.kvist).
The entire program is shown below.

```clojure
(defstruct Invoice [amount: int paid: bool])

(defn paid-total [rows: []Invoice] -> int
  (transduce
    (comp (filter .paid) (map .amount))
    + 0 rows))

(defn main []
  (println (paid-total [(Invoice 120 true)
                        (Invoice 90 false)
                        (Invoice 45 true)])))
```

`[]Invoice` is a slice, a view of contiguous records. `.paid` and
`.amount` read fields on each record. The filter keeps paid invoices,
the mapping step selects the amount, and `+` adds those amounts to a
running total that starts at zero.

```sh
./kvist run examples/collections/paid-total.kvist
```

The result is `165`. Only the first and third invoices count.

## Try a different input

```sh
./kvist repl examples/collections/paid-total.kvist
```

Mark the second invoice as paid in the expression you submit.

```text
kvist=> (paid-total [(Invoice 120 true) (Invoice 90 true) (Invoice 45 true)])
255
```

The REPL knows the struct and function from the file. Try changing a
boolean to a string to see where the type checker catches the mistake.
Enter `:quit` to return to the shell. The [REPL guide](REPL.md) covers
redefinition and inspecting values.

## Read the generated loop

```sh
./kvist compile examples/collections/paid-total.kvist
```

Find `paid_total` in the output. The body contains a single loop over
the slice. Each paid record updates an integer accumulator. Neither
the selected records nor their amounts need a temporary array.

If you need the records themselves, use an eager collection operation.
For example, this function returns a new dynamic array to its caller.

```clojure
(defn paid? [row: Invoice] -> bool row.paid)

(defn paid-invoices [rows: []Invoice] -> [dynamic]Invoice
  (filter paid? rows))
```

The caller now owns the result. See [core collections](packages.md#core-collections),
[transforms](transforms.md) and [ownership](ownership.md) for the tradeoffs.

## Share a rule between reports

When a second report needs the same steps, give them a name.

```clojure
(def paid-amounts (comp (filter .paid) (map .amount)))

(defn paid-total [rows: []Invoice] -> int
  (transduce paid-amounts + 0 rows))

(defn first-payments [rows: []Invoice n: int] -> [dynamic]int
  (let [first-n (comp paid-amounts (take n))]
    (into [dynamic]int first-n rows)))
```

The total includes every paid invoice. The second report stops after
`n` paid invoices. Each call runs its own loop. The [billing example](../examples/collections/reusable-transforms.kvist)
adds refunds and uses the same pattern.

## Group payments across packages

Run a [second report](../experiments/open-transforms/example/main.kvist)
that pays attention to the order of the invoices.

```sh
./kvist run experiments/open-transforms/example/main.kvist
```

```text
Batches [145, 50]
Revenue 195
First batch 145
```

The [billing rule](../experiments/open-transforms/billing/billing.kvist)
skips the unpaid order and subtracts refunds. The first two payments
are 100 and 45. The final 50 forms a short group when the input ends.
With `(take 1)`, the reader stops as soon as the first pair is ready.

Read [partition-all](../experiments/open-transforms/batch/batch.kvist)
to see how the grouping library creates fresh state for each report,
then [write a stateful library step](transforms.md#write-a-stateful-library-step)
using the provisional `kvist:xf` package.

## Where to go next

- Read the [design principles](design-principles.md) to see how Kvist balances expressiveness, safety and native costs.
- Try a [small change with a coding agent](tooling.md#working-with-a-coding-agent) using the same invoice report.
- For native unions, try [constructor patterns](language.md#constructor-patterns) and the [parcel example](../examples/language/match.kvist).
- For input and output with varying shapes, read [native values and Data](DATA-ORIENTED-PROGRAMMING.md).
- To decide whether you need a [function, macro or compile-time value](macros.md#choosing-a-function-a-macro-or-comptime), start with what the caller needs.
- To use an existing package, see [Odin interoperability](odin.md).

## Guides and reference

| Topic | Guides |
| --- | --- |
| Language | [Language reference](language.md), [macros](macros.md), [conditions and restarts](CONDITIONS.md) |
| Interactive development | [Native REPL](REPL.md), [nREPL for Calva and CIDER](NREPL.md), [Emacs](../emacs/README.md) |
| Representing data | [Immutable Data](data.md), [data-oriented programming](DATA-ORIENTED-PROGRAMMING.md), [ownership and cleanup](ownership.md) |
| Sharing operations across types | [Static protocols](protocols.md) and [function composition](packages.md#composing-functions) |
| Processing collections | [Sequences](sequences.md), [transforms](transforms.md), [parallel helpers](parallel.md) |
| Building software | [Packages](packages.md), [Odin interoperability](odin.md), [testing](testing.md), [CLI and editor tooling](tooling.md) |

## Design discussions

These notes cover work in progress. For the features available in a
standard build, use the guides above.

- [Typed macros and compile-time calls](../experiments/typed-macros/README.md) — share ordinary functions between runtime code and macro expansion.
- [Static extension experiment](../experiments/static-extensions/README.md) — third-party adapters, generic algorithms and owned map results.
- [First implementation results](implementation-results-2026-12-25.md) — compiler fixes, verification and remaining decisions.
- [Odin compatibility trial](odin-compatibility-2026-12-25.md) — August, September and December on macOS arm64.
- [Collection architecture](collection-architecture.md) — static protocols, reductions, transducers and the generic core library.
- [Core library foundations](core-foundations.md) — function composition, comparison, output and lifetimes, with a [streaming example](../experiments/core-foundations/README.md#p61-stream-a-release-manifest).
- [Implementation plan](implementation-plan.md) — dependencies, experiments, acceptance tests and rollout.
- [Language and compiler review, 25 December 2026](design-review-2026-12-25.md) — 56 proposals, reproductions, priorities and Odin 1.0 readiness.
