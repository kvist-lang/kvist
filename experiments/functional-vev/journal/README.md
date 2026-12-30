# Recover a writer and select a prefix of editors

A reader wants the first few actor IDs after the original revision.
A writer needs a validated journal tip, including the token for its next
commit. Both can share a single replay.

[The adapter](journal.kvist) gives Vev's cursor a `coll.Reducible`
implementation. Each successful `s.read-frame!` yields a `j.Stamp` by
value. The DB stays in Vev's rotating window. The reusable
[collection code](../../../src/kvist/coll/coll.kvist) drives the cursor
and honors the reducer's stop flag.

```clojure
(def- editors (comp (filter edit?) (map editor)))

(arr.into! out.ids (comp editors (take limit)) (Revisions (addr replay)))
```

Here an edit is a revision with a parent. The same saved transformation
works on an array of stamps. A fresh cursor can also feed a running count
with `(coll.reductions count-edits 0 (Revisions (addr r)))`. The test
journal with one original revision and two edits yields `[0 0 1 2]`,
including the initial count.

## Where validation lives

`take` bounds what the consumer sees. At zero demand Kvist skips the
reduction entirely. When the consumer stops early, `s.resume` validates
the remaining bytes with the same window, rules and cursor. The backend
still loads the file in full. The consumer never sees the remaining
stamps and the adapter builds no intermediate history.

Vev marks the cursor `.Incomplete` after a valid frame and on a truncated
tail. `Replay.ended` records whether the adapter has already observed a
terminal result. Only a nonempty journal ending in `.Ready` permits a
fork into the caller's owner. The caller transfers the seed array into
`open-editors`. On success the caller owns the returned array. On failure
the adapter frees the seed and any partial results together and returns
an empty view and an unusable writer.

## Reproduce

From the Kvist root with the standard compiler, Python 3, Git, tar and
Odin available, run

```sh
python3 -Bu experiments/functional-vev/journal/verify.py \
  --vev ~/Projects/vev --compiler ./kvist
```

The [driver](verify.py) archives Vev `42f40548` into a temporary directory
and tests the 17 original session cases before adding [five cases](checks.kvist)
to that package. Both suites run in debug and optimized mode with memory
tracking. The ownership audit permits the known warning at
`durable/pages/read.kvist:52`. The checkout and its Kvist pin stay intact.

The tests compare a 132-revision replay against an ordinary `db.open` and
an array reduction through two window rotations. They verify the typed
quantity at the tip after the window is gone and count starts, pulls,
offered stamps, resumes and discarded IDs. They also commit through a
recovered file writer and check missing, empty, truncated, corrupt and
rule-violating journals, including failures beyond the requested prefix.

## Choosing a task

The same driver tests a second use of the cursor loop in the archive.
Vev's `Matches` and `Neighbors` already have a shared `next-id` reader.
In `vev/views.kvist`, `reduce-ids` can keep its signature and replace
its manual loop with these two lines.

```clojure
(let [cursor xs]
  (coll.reduce-cursor step init next-id (addr cursor)))
```

The [task comparison](tasks.kvist) asks which task in a project has the
most direct dependents. The [rank package](../../collection-contracts/extrema/README.md)
visits each candidate in the project index once. Its scoring function
counts matching IDs in the reverse link index. Neither index is converted
to an array. This is one reverse lookup per candidate, so an application
that repeats this query frequently might prefer a maintained count.

The original task sample has a three-way tie. Task 3 wins in index
order. A new link makes task 4 the winner in the next snapshot. A project
with a single independent task and an empty project give different
answers. The driver runs the original 13 task tests, then 15 with the
new cases and the shared cursor, plus three set tests on the changed views.
