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
most direct dependents. The [coll.max-by operation](../../collection-contracts/extrema/README.md)
visits each candidate in the project index once. Its scoring function
counts matching IDs in the reverse link index. Neither index is converted
to an array. This is one reverse lookup per candidate, so an application
that repeats this query frequently might prefer a maintained count.

The original task sample has a three-way tie. Task 3 wins in index
order. A new link makes task 4 the winner in the next snapshot. A project
with a single independent task and an empty project give different
answers. The driver runs the original 13 task tests, then 15 with the
new cases and the shared cursor, plus three set tests on the changed views.

## Indexing a buffered journal in batches

The driver also archives Vev `9c697dbe`, which pins Kvist `83aff354`.
That revision already adapts a file scan to `coll.Reducible` as
`Stamps`. The [index comparison](batches.kvist) uses that adapter
unchanged. It runs 25 original session tests and 28 with the
[batch library](../../../src/kvist/batch/batch.kvist)
and three new tests, in both build modes.

```clojure
(let [buffer (zero [2]j.Stamp)
      report (batch.consume! stage! (addr sink) (slice buffer 0) (Stamps scan))]
  (when (= report.status .Stopped)
    (discard (s.through! scan nil (j.Stamp))))
  (when (and (= report.status .Drained) (= scan^.cursor.state .Ready))
    (batch.finish! stage! (addr sink) (slice buffer 0) (addr report))))
```

The staging function borrows two slots and copies the first and last
stamp of each page into a private index. Only this scratch space has a
fixed size. The index grows with the number of pages. The writer and
index become usable together after both the sink and the scan succeed.
A successful caller owns the index. A failure releases it inside
`open-index`. The caller always closes the scan.

* On four, five and 132 revisions the reader consumes each byte once,
  in 29-byte chunks. The tests close the scan before checking every
  span, including the single-stamp tail. Stopping after the first page
  still requires the rest of the scan before the next commit.
* A sink failure on either full page or on the final short page aborts
  publication. A failed full page stops reading at its last stamp.
* A truncated fourth frame leaves the third stamp pending. Shortening
  the file after opening it causes an actual short read. Both failures
  discard the index without sending a short page, even when the
  consumer had already requested a stop.

## Finishing a transformed page

Vev `5954b496` already uses `batch.consume!` on `Stamps`. The
[actor test](transformed.kvist) reuses the same source and saves
`(comp (filter edit?) (map actor) (take 3))` for `batch.transduce!`.
A two-frame journal ends cleanly with one actor pending. On five
frames the quota stops at frame four. The reader must still validate
frame five before sending the last actor. Corrupting its final byte
leaves that actor pending and the earlier page private. The driver runs
28 original and 29 extended session tests in both build modes.

## Sharing history calls across journals and explicit backends

Vev `bb3e0f9b` pins Kvist `d8593740`. Its journal callers can omit a
seed and let the two callbacks supply the view type. Its explicit backend
callers use separate names ending in `-with`. On the earlier compiler,
combining these entry points lost a default or added a second cleanup
of a seed containing a dynamic array.

Run the [overload comparison](overloads.py) from the Kvist root with a
standard compiler, Odin on `PATH` and a local Vev checkout containing
that revision.

```sh
odin build src/cli/kvist -out:./kvist
python3 -Bu experiments/functional-vev/journal/overloads.py \
  --vev ~/Projects/vev --compiler ./kvist
```

The driver first tests both original suites. In the same temporary
archive, it makes the two journal wrappers private and adds two groups.

```clojure
(def history-through (overload read-history history-through-with))
(def open-history (overload reopen-history open-history-with))
```

The seven explicit backend calls in the session tests then use the
groups. The six journal calls and the invoice clients stay unchanged.
Each group has a default `(zero A)` and accepts an explicit seed in
either member. On rejection the release callback runs once. On success
the caller receives the expanded view and releases it once. The session
tests check both the callback counts and the saved rows.

On 30 December 2026, standard Kvist `3864b13a` with Odin
`dev-2026-09:a2fb372b7` on macOS arm64 passed 39 session tests and
44 invoice tests per API in both debug and optimized builds with
memory tracking. Each suite retained the single known KVO008 at
`durable/pages/read.kvist:52:43`. With the same compile cache, the
generated session client matched byte for byte after normalizing the
two private names and generated package paths. Vev's checkout and
compiler pin stay unchanged.
