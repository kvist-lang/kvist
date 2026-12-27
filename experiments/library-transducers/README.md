# Library-defined transducers

This [collection architecture experiment](../../docs/collection-architecture.md#c-library-defined-transducers)
asks how much of a stateful transducer can live in an ordinary Kvist package.
The driver and steps use ordinary functions, explicit state and typed callbacks.
A local source macro now generates the wiring for reusable reductions. The
experiment adds no language forms and leaves the public transform API unchanged.
The experimental compiler flag enables access to `kvist:coll` and the
[reduction-only Interval](../static-extensions/reduction-only/interval/interval.kvist).

Run from the repository root.

```sh
work=$(mktemp -d)
odin build src/cli/kvist -warnings-as-errors \
  -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:"$work/kvist"
export KVIST_ROOT="$PWD/src/kvist" KVIST_CACHE_DIR="$work/cache"
"$work/kvist" test experiments/library-transducers/main.kvist \
  --track-memory --ownership-audit --generated "$work/main.odin"
```

## Compose once and reuse

[The recipes package](recipes/recipes.kvist) declares the same reduction in
terms of independently defined steps.

```clojure
(xf.pipeline generated-grouped Limits int [Receipt accept]
  (steps.select odd?)
  (steps.limit items)
  (batch.groups width)
  (steps.limit groups)
  (batch.totals))
```

The caller supplies limits, a pointer to the output receipt and any
`coll.Reducible` source of integers. These calls in [the tests](auto.kvist)
use the same generated procedures and independent state.

```clojure
(recipes.grouped p (addr actual) (interval.Interval 1 end (addr pulls)))
(recipes.grouped p (addr native) values)
```

Each use of `steps.limit` has its own counter. The `batch.groups` call
changes the item type from `int` to a borrowed `[]int`. The next limit
therefore counts groups. `batch.totals` changes the type back to `int`.
A second recipe, `chained`, uses two independent buffers with an
intermediate quota. The caller sees an ordinary boolean result.

### Inside the experiment

[The composer](xf/compose.kvist) expands each stage as a source macro.
[Selection and limits](steps/steps.kvist), [grouping and sums](batch/steps.kvist)
and a [local step that emits twice](auto.kvist) use the same private
convention. The composer knows none of their names.

A step receives a continuation, a fresh storage location, the next typed
procedure and its own arguments. It resumes expansion with a description
`[output storage demand open feed finish close]`. An underscore preserves
the previous item type or omits an optional field or phase. Each feed
expression receives `s` and `x` for the run and item. It must propagate
failure and stop making offers as soon as the next procedure stops.

The composer emits a private state type, typed procedures between steps
and one call to `xf.run`. At run time it does the following.

1. Check all demand before opening any buffers or pulling input.
2. Open from left to right. Record each attempted open, including one
   that fails. Its close operation must tolerate partial initialization.
3. While feeding, record the furthest downstream step that stopped.
   This also accounts for a stop from the terminal callback.
4. Complete only steps after that position, from left to right. A flush
   may advance the stop position again. Failure skips pending flushes.
5. Close in reverse order on every return, including failed initialization.

The positional description, generated names and implicit `s` and `x`
bindings are private to this experiment. A declaration fixes a sink and
an input type. Sharing it across packages currently requires ordinary
typed wrapper functions because package discovery cannot reliably see a
declaration produced by several rounds of macro expansion.

## Handwritten reference

[xf](xf/xf.kvist) provides `run`, `filter` and `take`.
A step receives a pointer to the current run, an item and a typed function
for the next step. It can call that function zero or more times and must
respect its result. The caller supplies storage for each stateful step.
`run` forwards the input to `coll.reduce-step` exactly once when there is
demand. The accumulator carries the latest flow signal.

| Signal | Source | Completion | Cleanup |
| --- | --- | --- | --- |
| `.More` | Continue | Once at exhaustion | Once |
| `.Stop` | Stop immediately | Once | Once |
| `.Failed` | Stop immediately | Skip if still pending | Once |

[batch](batch/batch.kvist) independently adds `partition-all`. It reserves
one buffer, emits full groups and flushes any partial group at completion.
It clears the buffer after **every** offer, including a downstream stop.
Cleanup releases storage without emitting. Neither the driver nor the
compiler needs to know the name of this step.

[The example](main.kvist) wires the steps with ordinary functions.

```clojure
(defn group [s: ^Run x: int] -> xf.Flow
  (batch.partition-all s.plan.width (addr s.buffer) s collect-group x))

(defn select-item [s: ^Run x: int] -> xf.Flow
  (xf.take (addr s.items-left) group s x))

(defn feed [s: ^Run x: int] -> xf.Flow
  (xf.filter odd? select-item s x))
```

Two uses of `take` have independent counters. With width two, limiting input
to three odd items admits 1, 3 and 5. Completion emits the last group [5].
Limiting output to one group instead stops on 3. The sink receives [1, 3]
exactly once. Either zero limit skips the source entirely.

The tests run the same pipeline over a native slice and an Interval,
reuse state and exercise failure during initialization, feeding and final
flush. The four-slot output in the example deliberately makes a fifth
group fail. This also checks that a quota expiring on a failing item
preserves the failure.

## Completing two buffers

[The second example](completion.kvist) sums pairs of input items, applies
a limit, then groups those sums in pairs. With input 1 through 5, the first
step sends 3 and 7 during traversal. At completion it sends 5. Only then
can the second step flush its last group. The final sum is 15.

Stopping after three intermediate sums reads six items and flushes one
pending sum. Stopping after one final group reads four items and offers
nothing further. The final sink can also fail while the first buffer
finishes. The driver then unwinds both buffers in reverse order.

## When an item expires before the group is full

[The managed pipeline](managed.kvist) wraps each input in a temporary
Data row. It groups rows in pairs, computes subtotals and groups those
again. For inputs 1 through 5 the final sink keeps `[3]`, `[7]` and
`[5]` after both buffers have been destroyed.

```clojure
(xf.pipeline archive-groups Settings int [Archive save-rows]
  (steps.limit items)
  (fresh-row)
  (batch.row-groups width)
  (subtotals)
  (batch.row-groups outer))
```

The [managed grouping step](batch/managed.kvist) retains one reference per
slot with `data.append-retained!`. A flush lends the slice to the next
step. On return it releases every slot, including after a stop or failure.
Closing also releases any rows still pending when a failure skipped
completion. The sink independently retains its rows and releases them
with `data.delete-owned-array!`. Tests cover failed initialization,
zero demand, stopping at a full or partial group and failure with an
item pending in each buffer.

[The scratch source](scratch.kvist) exposes a different hazard. It lends
the same two integers on every pull and overwrites them as soon as the
callback returns. The snapshot step copies both integers into a new Data
row while the view is valid. The first pair remains `[0 10]` after the
source overwrites the storage for the third time. Copying the slice
descriptor would leave all three rows pointing at the same memory.

## Evidence and limits

The scalar control compares `(transduce (comp (filter odd?) (take 3)) + 0 xs)`
with the library fold. Both return 9 after five input items and allocate
nothing. The grouped version makes one buffer allocation and leaves zero
bytes live. The generated Odin specializes traversal for each source and
passes the feed procedure and state explicitly to the callback.

- The borrowed group slice expires when the sink returns. A sink that saves
  a group must copy it. Choose the retention strategy explicitly. The
  composer does not infer whether an arbitrary borrowed value can be saved.
- The `batch.groups` step uses `[dynamic]int`. It accepts only copied
  integers and passes groups synchronously. Composing two grouping steps
  requires an intervening conversion to integers. No borrowed group is
  kept by the second buffer. Use `batch.row-groups` for Data references.
- The group helpers bind the state type before `$emit`. Both callbacks
  are compile-time parameters. The [Odin compatibility note](../../docs/odin-compatibility.md#forwarding-constant-procedures)
  explains why two steps with the same signature are a useful regression.
  Other calls can still pass ordinary typed procedure values. There is no
  guarantee that all calls are inlined.
- `.Failed` models an explicit failure. The caller receives a boolean and
  may keep details in its state. Cleanup uses `defer` on ordinary returns.
  Panic recovery and rollback of already received groups are out of scope.

[The differential tests](auto.kvist) check 2,250 single-buffer plans and
450 two-buffer plans against the handwritten runs. Each plan runs over
both a slice and an Interval. The checks cover results, success or failure
and the exact number of Interval pulls. Additional tests include the fifth
group failing during traversal or flush and a trace of open, finish and
close calls. With tracking enabled, the scalar and zero-demand runs
allocate nothing. A two-buffer run allocates twice and leaves zero bytes
live.

## Repeating the scalar comparison

The [measurement program](measure/main.kvist) checks a handwritten loop,
a fused transform, a handwritten `xf.run` and the generated composition
on the same reduction-only input. It sums
the first million matches for `(x * 17) % 31 < 9`. Each round changes the
starting value and rotates the order of the four implementations. A
difference in checksum or number of source items aborts the run. Timings
include setup and completion. Run after building the compiler above on a
64-bit host.

```sh
"$work/kvist" compile experiments/library-transducers/measure/main.kvist \
  --packages -o "$work/measure.odin"
odin build "$work/measure.odin" -file -warnings-as-errors -o:speed -out:"$work/measure"
"$work/measure"
```

Read the last four columns as elapsed nanoseconds. Discard the first four
rounds and compare medians across the next sixteen. The
[earlier three-way comparison](../../docs/implementation-results-2026-12-25.md#scalar-timing-and-verification)
used the same workload before the composer was added.

Five executions on 2026-12-27 gave 80 measured samples per implementation
on an Apple M1 Pro running macOS 15.5 arm64, Odin
`dev-2026-09:a2fb372b7`, `-o:speed`. The compiler was built from
`530653d1` with the flag above. Checksums agreed and the source supplied
3,444,442 to 3,444,448 items per round.

| Implementation | Median | Middle 50% |
| --- | ---: | ---: |
| Handwritten loop | 3.159 ms | 3.148–3.178 ms |
| Fused transform | 3.166 ms | 3.138–3.187 ms |
| Handwritten library fold | 3.158 ms | 3.112–3.172 ms |
| Composed library fold | 3.167 ms | 3.144–3.185 ms |

In the measured section, `otool -tvV` showed only calls to the clock.
The differences between medians were smaller than the variation across
rounds. These measurements cover scalar selection and stopping on this
machine. Buffering, larger item types and other targets need separate
measurements.
