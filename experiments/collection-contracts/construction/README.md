# Building a lookup from an ordered source

A reading of `105` sets channel 1 to 5. A later reading of `100` resets
that channel to zero. [The same projection](main.kvist) works for a
slice and a [compressed signal](../signal/signal.kvist). The signal
only implements `coll.Reducible`.

```clojure
(import map "kvist:map")
(import build "build")

(defn reading [x: int] -> (map.entry int int)
  ((map.entry int int) :key (/ x 100) :value (% x 100)))

;; Fresh result. The caller owns this map.
(into (map int int) (map reading) xs)

;; Existing table. The caller retains ownership.
(build.put! reading (addr out) xs)
```

Both keep the last value offered for each key. On `105 211 100 211`
the map has two entries, `{1 0, 2 11}`. The [builder](build/build.kvist)
reports four writes. It also keeps unrelated entries already in `out`.
An empty input therefore has different effects on the two destinations.
The order matters. A source with no traversal order cannot promise which
duplicate wins. The trial uses plain keys and values that need no cleanup
when overwritten.

## Demand and storage

* A `take 2` after the projection counts two writes even when both hit
  the same key. A quota of zero skips the source.
* The [allocation test](storage.kvist) compares two readings with 20,000
  readings for the same two channels. Both fresh maps used the same
  allocation count and live bytes. After reserving two entries, the
  in-place builder needed no further allocations. Deleting the three
  tables returned the tracked byte count to zero. These checks cover
  the current allocator and this input distribution.

## Accept a result only when the source is complete

The [file tests](checked/main.kvist) use a weather report in tenths
of a degree. Here the key is a boolean indicating a temperature below
zero. The rows `25 -7 0 bad 31` yield three readings, then a parse error.
The reader closes the file before control returns.

| Operation | Malformed fourth row | Clean empty file |
| --- | --- | --- |
| Write directly with `put!` | The caller sees all three writes and still owns the table. | No writes. |
| Build with `into`, then run the check in `replace!` | Delete the provisional table and retain the old table. | Release the old table and publish an empty one. |

The caller chooses what counts as completion. Here only `.End` permits
replacement. A stopped traversal might be enough to answer a prefix
query. The checked replacement requires enough space for both tables
during the read and exclusive access to the destination.

The [immutable version](snapshots/README.md) can keep the original Data
value throughout a fold. [Vev task bookmarks](../../functional-vev/summaries/README.md#refresh-bookmarks-from-the-project-index)
use a different rule for duplicates. A shortcut to the first task at
a priority keeps the first ID and checks the cursor before publishing.

## A separate ownership control

[Returning a map and a boolean](optional/main.kvist) exposes a compiler
limitation. The reducer receives the address of a new map. On failure
the function deletes it and returns `nil false`. On success it returns
the map to the caller. Both paths are safe with this explicit cleanup.

```clojure
(let [[index complete?] (collect ([]int [1 2]) success) :defer]
  (println complete? (len index)))
```

On Kvist `aecd971c` the audit still reports KVO008. With `:defer`
the generated caller contains one `defer delete(index)`. Removing
`:defer` also removes that cleanup. The compiler cannot yet establish
that the selected reducer only writes entries through the pointer.
Treat this as a separate control when evaluating future inference changes.

```sh
./kvist test experiments/collection-contracts/construction/optional/main.kvist \
  --ownership-audit --track-memory
```

## Run the three suites

From the repository root with a compiler built from this checkout, run

```sh
export KVIST_ROOT="$PWD/src/kvist"
root=experiments/collection-contracts/construction
for suite in "$root" "$root/checked" "$root/snapshots"; do
  ./kvist test "$suite/main.kvist" --track-memory --ownership-audit || exit 1
done
```
