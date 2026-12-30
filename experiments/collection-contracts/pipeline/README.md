# A buffered source between two saved rules

One rule projects readings. A caller-owned slice sets the group width.
A second rule sees one sum per group and keeps its own quota across groups.
The [adapter](groups/groups.kvist) uses the standard compiler and
[`kvist:batch`](../../../src/kvist/batch/batch.kvist).

```clojure
(import b "kvist:batch")
(import coll "kvist:coll")
(import "kvist:protocols" :refer [extend-type])
(import groups "./groups")
(import s "../signal")

(def projected (comp (filter positive?) (map twice)))
(defstruct Pages [source: s.Signal scratch: []int status: ^b.Status])
(defn summarize [items: []int] -> int (reduce + 0 items))
(defn valid? [xs: s.Signal] -> bool true)
(groups.defreducer reduce-pages Pages int int projected summarize valid?)
(extend-type Pages coll.Reducible (reduce-step reduce-pages))

(def two (comp (map twice) (take 2)))
(transduce two + 0 pages)
(into [dynamic]int (comp (drop 1) two) pages)
```

The two types after `Pages` name the projected item and the summary.
[The tests](main.kvist) also turn integers into records. For input
`[0 0 1 1 2 2 2]` at width two, the first rule produces `[2 2 4 4 4]`.
The downstream rule sees `[4 8 4]`. The sum above is 24 and the second
traversal collects `[16 8]`. Each traversal needs exclusive access to
the scratch and status. Summarize must return a value independent of
the borrowed group. The trial uses plain summaries and accumulators.

## Who decides when to finish?

* A downstream zero quota skips the adapter entirely, leaving status
  untouched. Empty scratch returns the seed with `.NoSpace`.
* A full group goes straight to the downstream step. A stop cancels the
  projection, even inside `mapcat`. The adapter records `.Stopped`.
* After the projection drains, `valid?` inspects the source even when
  there is no pending group. Success permits one final short group.
  A local projection quota can count as success for an in-memory input.
  [The file adapter](files.kvist) requires a clean end of input.
  Failure records `.Failed` and withholds the tail. Earlier outputs
  remain provisional.
* A failed downstream writer owns its error and partial receipt. The
  adapter sees a stop. If the final short group triggers the failure,
  the reader has already closed. Consult all three reports before
  accepting results or finishing another buffered sink.

[Managed inputs](managed.kvist) use a separate binding for the slice
of a dynamic Data array. Its owner releases every slot, including
references outside the last short group. Fixed Data storage needs
`data.clear-slots!` on exit. The writer captures the accumulator address
and uses the concrete status pointer as its batch target. This avoids
specializing the Data writer on the outer generic accumulator type.

## Scope of the result

The [library composer](../../library-transducers/README.md) generates a
procedure per recipe and sink with a private stage description. Here the
same `coll.Reducible` adapter serves `reduce`, `transduce`, `into` and a
second batch writer. The [open transform](../../open-transforms/README.md)
can place grouping directly inside one `comp`, emit multiple values on
completion and propagate typed errors. Here the application declares
a source type, splits the two rules and checks reports. This replaces
the private machinery for one synchronous summary per group. It leaves
general composition and borrowed output lifetimes open.

## Repeat the checks

Run from the repository root with the standard compiler.

```sh
work=$(mktemp -d)
./kvist test experiments/collection-contracts/pipeline/main.kvist \
  --track-memory --ownership-audit --generated "$work/pipeline.odin"
odin test "$work/pipeline.odin" -file -o:speed -warnings-as-errors \
  -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_TRACK_MEMORY=true \
  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/pipeline-tests"
```

The tests check 114 combinations of input length and width. With three
integer slots, a million readings take one traversal and zero allocations
through `context.allocator` during the reduction. Taking two groups reads
six items. Taking one group of three from a projection emitting pairs
reads two inputs. The file checks count pulls and closes on cancellation,
malformed input and writer failure.
