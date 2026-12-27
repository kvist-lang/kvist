# Library-defined transducers

This [collection architecture experiment](../../docs/collection-architecture.md#c-library-defined-transducers)
asks how much of a stateful transducer can live in an ordinary Kvist package.
The driver and steps use existing functions, explicit state and typed callbacks.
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

## How it works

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

## Evidence and limits

The scalar control compares `(transduce (comp (filter odd?) (take 3)) + 0 xs)`
with the library fold. Both return 9 after five input items and allocate
nothing. The grouped version makes one buffer allocation and leaves zero
bytes live. The generated Odin specializes traversal for each source and
passes the feed procedure and state explicitly to the callback.

- The borrowed group slice expires when the sink returns. A sink that saves
  a group must copy it. The buffer copies items with native value semantics.
  Use values valid until flush. Managed items and borrowed data from a
  source that reuses storage need a separate retention contract.
- The examples wire initialization, demand and completion by hand. A
  reusable composition mechanism must preserve the stop position so it
  can finish only the steps that still accept output.
- The group helpers bind the state type before `$emit`. Both callbacks
  are compile-time parameters. The [Odin compatibility note](../../docs/odin-compatibility.md#forwarding-constant-procedures)
  explains why two steps with the same signature are a useful regression.
  Other calls can still pass ordinary typed procedure values. There is no
  guarantee that all calls are inlined.
- `.Failed` models an explicit failure. The caller receives a boolean and
  may keep details in its state. Cleanup uses `defer` on ordinary returns.
  Panic recovery and rollback of already received groups are out of scope.

## Repeating the scalar comparison

The [measurement program](measure/main.kvist) checks a handwritten loop,
a fused transform and `xf.run` on the same reduction-only input. It sums
the first million matches for `(x * 17) % 31 < 9`. Each round changes the
starting value and rotates the order of the three implementations. A
difference in checksum or number of source items aborts the run. Timings
include setup and completion. Run after building the compiler above on a
64-bit host.

```sh
"$work/kvist" compile experiments/library-transducers/measure/main.kvist \
  --packages -o "$work/measure.odin"
odin build "$work/measure.odin" -file -warnings-as-errors -o:speed -out:"$work/measure"
"$work/measure"
```

Read the last three columns as elapsed nanoseconds. Discard the first
three rounds and compare medians across the next fifteen. See the
[recorded run](../../docs/implementation-results-2026-12-25.md#collection-abstractions)
for the build, workload and interpretation.
