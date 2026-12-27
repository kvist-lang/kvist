# Running a library rule over an iterator

The [open transforms experiment](README.md) accepts explicit `defiter`
calls and receivers with a registered iteration source. The same named
rule also runs over native arrays, slices and reduction-only sources.

```clojure
(def pairs (batch.sums 2))
(def first-block (comp (stream.reverse-blocks 4) (take 3) pairs))

(transduce first-block + 0 (arr.range 1 6))       ;; 9
(into [dynamic]int first-block (arr.range 1 6))  ;; [7 2]
(arr.into! saved first-block (arr.range 1 6))    ;; appends 7 and 2
```

The first four inputs produce a burst of 4, 3, 2, 1. The third offer
satisfies `take`. The last stage emits 7 and finishes its partial group
with 2. The iterator never receives a fifth request.

## Lifetime and demand

- The run evaluates each source argument once and opens one cursor. A
  registered cursor takes precedence over a push adapter on the same type.
- With `(take 0)` the cursor still opens and disposes. No stage starts
  and no item is requested. An empty source with positive demand makes
  one request to detect the end, and the stages finish as usual.
- A downstream stop prevents another pull. An upstream stop still lets
  downstream stages finish. A [checked failure](failure.md) cancels all
  remaining offers, including during completion.
- Open stages close in reverse order before the cursor's `:dispose`
  runs. A cursor can reuse its scratch storage on the next pull, even
  without a disposer. Project a borrowed item to a plain value before
  buffering it, for example `(comp (map (fn [x: []int] -> int x[0])) pairs)`.
  The compiler checks for stores of that view in the preceding callbacks.

[The executable examples](iterator.kvist) cover explicit and implicit
cursors, generic sources, owned Data results and scratch views. The
checked comparison varies input length, failure position and demand in
832 cases across all three traversals. It checks the additional request
at end of input separately from successful pulls.
