# Selecting one item by a key

Which offer costs the least? Which task has the most dependents?
Both questions need one item and a way to recognize an empty input.

```clojure
(import coll "kvist:coll")

(defstruct Offer [id: int cost: int])
(defn cost [offer: Offer] -> int offer.cost)

(let [offers ([]Offer [(Offer 1 5) (Offer 2 0) (Offer 3 0)])
      [offer found] (coll.min-by cost offers)]
  (when found (println offer.id)))  ; 2
```

The `kvist:coll` package implements `min-by` and `max-by`
with one reduction over `coll.Reducible`. Each input receives one key
evaluation, including the first and every tie. A strict comparison keeps
the first item with the winning key. Empty input produces the zero value
and `false`. Zero and Data `nil` are valid winners.

The reduction keeps one item, a presence bit and a key. It builds no
intermediate array. The key must support native ordering and remain
valid until the reduction finishes. In particular, a view into a read
buffer can be overwritten on the next read. Prefer an integer score for
that case. A selected native view still borrows its original storage.
The [tests](main.kvist) include a managed string that outlives the source.

Run with standard Kvist from the repository root.

```sh
./kvist test experiments/collection-contracts/extrema/main.kvist --track-memory --ownership-audit
```

The tests compare the existing `arr` and `data` operations and count
visits on a [compressed signal](../signal/signal.kvist). The
[Vev comparison](../../functional-vev/journal/README.md#choosing-a-task)
uses the same code on two nested database views. The [selection rule](../../../src/kvist/coll/rank/rank.kvist)
expands inside each typed wrapper. The array and Data packages keep
their public interfaces and supply their own reducers. This avoids
importing all the collection helpers into either package.

## What does the import cost?

See the [current comparison](compat/README.md#comparing-generated-code)
for the shared implementation. The table below records the earlier
standalone trial, available at `83aff354:experiments/collection-contracts/extrema/rank`.

On 30 December 2026 the standard compiler built after `b7948193` gave
the following sizes for flat Odin source, including comments. Both
variants used the same three offers above, an import alias `r` and
`(println best.id ok)`. Each printed `2 true`. The second pair also
printed the length of the slice first, using `arr.count`.

| Program | Existing `kvist:arr` | Trial `rank` |
| --- | ---: | ---: |
| Select an offer | 814 lines, 22,095 bytes | 96 lines, 2,940 bytes |
| Count and select | 814 lines, 22,109 bytes | 890 lines, 24,734 bytes |

To reproduce, copy that historical `rank` directory into an empty folder, put
this `main.kvist` beside that copy and run
`kvist compile main.kvist -o result.odin` and `wc -cl result.odin`.
For the first comparison replace `"rank"` with `"kvist:arr"`. For the
second pair add `(r.count xs)` before `best.id` in the array version.
In the trial version add `(import a "kvist:arr")` and use `(a.count xs)`.

```clojure
(package main)
(import r "rank")
(defstruct Offer [id: int cost: int])
(defn cost [x: Offer] -> int x.cost)
(defn main []
  (let [xs ([]Offer [(Offer 1 5) (Offer 2 0) (Offer 3 0)])
        [best ok] (r.min-by cost xs)]
    (println best.id ok)))
```

The array import emits unrelated helpers such as `concat`. When a
program already imports that package, adding `rank` adds another
76 lines. All four outputs omit the Data runtime. These measurements
describe generated source only. Binary size, run time and the cost of
delegating inside the existing package need separate checks.
