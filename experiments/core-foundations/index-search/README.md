# Searching for a position

The alert router in Ro Agent Ops looks for the first matching source
and component. It needs an integer to update a record in place later.
A miss is `-1`. Keeping that convention also matches `str.index-of`.
An element alone would lose the position, and a copied record would
still require a second search to update the original.

```clojure
(defn condition-index [state: State source: string component: string] -> int
  (find-index
    (fn [c: Condition] -> bool
      (and (= c.source source) (= c.component component)))
    state.conditions))
```

The original loop is shorter here. For an operation that also inserts
a missing row, the adjacent `group-index` loop remains a good fit.
The benefit of [find-index](../../../src/kvist/coll/algorithms.kvist)
is the same contract for a native buffer, sequential Data or a source
that only promises reduction. `arr.find-indexed` and `data.find-indexed`
pass the index to their predicate and return the index, element and a
presence flag. Use them when the extra information is useful.

## Reproduce

From the Kvist repository, provide a local checkout containing Ro Agent
Ops revision `d786250540e515a730e2e3c2edd0a32917393e6a`.

```sh
python3 experiments/core-foundations/index-search/verify.py \
  --ro ~/Projects/ro/ro-agent-ops
```

The [driver](verify.py) reads five Git blobs into a temporary directory
and uses the standard compiler. Supply `--compiler /path/to/kvist` to
reuse a build. The original 13 tests passed on macOS arm64 with Odin
`dev-2026-09:a2fb372b7`. All three variants also passed those tests plus
the [allocation check](probe.kvist), with the same 15 pre-existing
ownership warnings. The check counts allocator calls during four searches
with already constructed inputs. Each variant allocated zero times.

| Version | What the generated code does |
|---|---|
| Original loop | Visits records in order and returns the first matching index directly. |
| arr.find-indexed | Passes both captured strings to the predicate and returns a triple. The caller discards the element and flag. |
| find-index | Passes both captured strings into a reduction over the input. A match writes the index and stops the reducer. |

These results establish behavior and allocation for this sample. They
do not establish equal execution time. The [standard tests](../../../examples/coverage/packages/core-collection-tests.kvist)
count callbacks, compare a Data nil match with `data.find-indexed` and
exercise native arrays. The [extensions tests](../../static-extensions/stdlib/main.kvist)
count pulls from a source without indexing, length or an iterator.
