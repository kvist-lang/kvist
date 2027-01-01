# Resuming an index scan and ranking tasks

The [driver](verify.py) unpacks Vev `908c1a34` into a temporary directory.
It runs the original 13 task tests, then five [summary tests](main.kvist),
two [page tests](pages.kvist) and three [bookmark tests](bookmarks.kvist)
on the same application packages with memory tracking in debug and
optimized builds.
The [benchmark](bench/main.kvist) runs with `-o:speed`.

```sh
TMPDIR=/tmp python3 -Bu experiments/functional-vev/summaries/verify.py \
  --vev ~/Projects/vev --compiler ./kvist
```

Pass `--previous` to repeat the same checks on Vev `5954b496`. Both
archives contain the same task model and index code.

## One lookahead, one cursor

The project index visits tasks 1, 3, 4, 5 and 6 in ID order. Reading
their priorities gives `[0 0 1 1 2]`. The same scan works on both Vev
index implementations, the tree and the flat snapshot.

| Call to `runs.next!` | Priority and length | Last ID read | Total pulls | State |
| --- | --- | ---: | ---: | --- |
| First | 0, 2 | 4 | 3 | Pending 1 |
| Second | 1, 2 | 6 | 5 | Pending 2 |
| Third | 2, 1 | 6 | 6 | Done |
| Fourth | Empty | 6 | 6 | Done |

Keep the cursor, state and pending key together between calls. ID 4 has
already left the index when the first call returns. Its priority counts
toward the next run. The final pull detects the end. Changing task 6's
priority to zero produces three runs with keys 0, 1 and 0. Removing
task 5's priority instead causes a failure while reading the second run.
The caller gets no partial count and a retry makes no further read.

## A page between two transforms

The [page example](pages.kvist) uses the same cursor. It groups tasks
by a fixed page width and assigns each page the most urgent priority
in it. The [experimental adapter](../../collection-contracts/pipeline/groups/groups.kvist)
lets an ordinary downstream reduction decide when to stop.

```clojure
(def- priorities (map by-priority))
(groups.defreducer reduce-pages Pages int Page priorities summarize valid?)
(extend-type Pages coll.Reducible (reduce-step reduce-pages))

(def- first-ordinary (comp (filter ordinary?) (map size) (take 1)))
(transduce first-ordinary + 0 pages)
```

Only `Page` values with a priority and a size leave the adapter.
The caller supplies the integer scratch buffer and a status pointer.
Changing task 1's priority gives ranks `[1 0 1 1 2]`. Both scans skip
the first page because it contains a zero. Both return size two.

| Width | First page without a zero | Last ID read | End of input checked | Status |
| ---: | --- | ---: | --- | --- |
| 2 | `[1 1]` | 5 | No | Stopped |
| 3 | `[1 2]` | 6 | Yes | Stopped |

On the original snapshot, `tally.into!` counts one page at each
priority with width two. Removing task 5's priority leaves the first
page in the map and reports `Failed`. Task 4 was waiting for its
partner and never counts as a short page. Check the status before
publishing the map as a complete result.

## Refresh bookmarks from the project index

A [bookmark](bookmarks.kvist) lets a reader jump to a task at a given
priority. Project 7 visits IDs 1, 3, 4, 5 and 6 at priorities 0, 0, 1,
1 and 2. A native map can retain just the numbers after closing Vev.

```clojure
(defn- bookmark [item: v.Fact] -> (map.entry int int)
  ((map.entry int int) :key item.n :value item.e))

(into (map int int) (map bookmark) (Project (addr cursor)))
```

For the **last** task at each priority, `into` already does the job. It
assigns each entry as it arrives. A shortcut to the **first** task needs
a different duplicate rule. The local `first-task!` reducer inserts only
missing keys. Both consumers visit each project member once.

| Project input | Cursor pulls | Caller-owned result of `into` | First-task index after `refresh!` |
| --- | ---: | --- | --- |
| Complete sample | 6 including end | `{0 3, 1 5, 2 6}` | `{0 1, 1 4, 2 6}` |
| Task 5 missing priority | 4 including failure | Partial `{0 3, 1 4}` | Previous complete index still available |
| Empty project | 1 for end | Empty | Replaced by an empty index |

`Project` reports a missing priority through its cursor. The caller must
check that status before using the result of `into`, and release the map
even on failure. The checked builder stages its own table. On failure it
deletes that table. On success it releases the old index and hands the
new one to the caller. This requires room for both indexes during a
refresh. The tests reuse one destination across all three states on
both tree and flat snapshots. The counting benchmark below measures a
different query.

`build-bookmarks` returns a fresh index on success and releases the
partial index before returning `nil false` on failure. The caller closes
Vev before checking the numbers and leaves cleanup to Kvist. Both scan
implementations exercise success and failure. The [smaller slice example](../../collection-contracts/construction/README.md#a-separate-ownership-control)
also checks explicit cleanup.

With this test on Vev `908c1a34`, Kvist `bba8a185` reported KVO008 and
leaked 320 bytes per successful index, 640 bytes in total. With Kvist
`9832b250`, all 13 task and ten summary tests passed with memory tracking
and no warnings in debug and optimized builds on macOS arm64. The
standard and five-switch compilers both passed.

On 31 December 2026, Kvist `9811d02d` with Odin `dev-2026-09:a2fb372b7`
on macOS arm64 passed all 13 task and nine summary tests in both modes
on both Vev revisions without warnings. The five-switch compiler also
passed both suites on `908c1a34`.

## Preview a shared prerequisite

The [query](queries/queries.kvist) needs two dependent IDs to explain
a shared prerequisite. It uses the [same per-key fold](../../collection-contracts/keyed/README.md)
as the toll example. Both import `kvist:coll` directly. For each
requirement the query records the dependent
under the prerequisite ID. On a second distinct dependent it stores
both IDs and stops. The remaining table is a prefix of the scan.

A complete scan of the sample finds no shared prerequisite. Task 5
requires task 4. Previewing that same link again leaves the result
unchanged. Making task 2 also require task 4 produces the pair 5 and 2.
The preview only mutates the scratch map. The test compares it with a
separate snapshot that contains the new link and a decoy attribute,
checks the reverse index, then reuses the table on the original snapshot.
Both index representations give the same two IDs in either visit order.

## Which task has the most direct dependents?

All three [query plans](queries/queries.kvist) use `coll.max-by` over the same
project index. The tests check the expected winners on both indexes.
A tie goes to the first task. A dependency can cross projects.
The direct plan looks up incoming links per candidate, like the
[original task query](../journal/README.md#choosing-a-task). The counted
plan scans the snapshot's facts once, offers only `requires` links to
`coll.count-by`, then scores every candidate from the resulting map.
Integer keys survive subsequent reads. Missing entries score zero.
The map lives for one batch of queries on one snapshot.

The projected plan keeps the fact source that Vev already provides.
A saved rule selects the references and produces their target IDs.
This replaces the dedicated `Requirements` adapter in the counted plan.

```clojure
(import tally "kvist:coll/tally")

(def- targets (comp (filter requirement?) (map target)))

(let [counts (make (map int int)) :defer]
  (discard (tally.into! int (addr counts) targets (v.facts db)))
  (rank db scopes counts))
```

The [experimental consumer](../../../src/kvist/coll/tally/tally.kvist)
expands to an ordinary `transduce`. It returns the number of accepted
keys. This query needs just the map. The [file example](../../collection-contracts/rows/counts.kvist)
uses both results and checks the reader for errors.

The benchmark uses 1,024 tasks with four scalar facts each. Every task
except the first requires its parent at ID `i / 2`, giving 1,023 links
and 5,119 facts. Two workloads separate repeated scoring from coverage.

* One large project visits all 1,024 candidates each time. Repeating
  this query measures the cost of scoring again. An application needing
  the exact same answer repeatedly could cache the winning ID.
* Each small project has 16 different candidates. Requesting all 64
  projects visits every task once. Even one small project pays for all
  5,119 facts in either counting plan.

All three plans check the sum of winning IDs and the number of results.
Setup is outside the timer. Both counting plans include map creation
and cleanup. A separate pass measures allocations through
`context.allocator` and checks that each plan releases all storage.
The projected plan must stay within the allocation count and peak
storage of the dedicated adapter. The driver rotates the three plans
and reports medians of ten samples after one warmup. Timings are
observations on one machine, with no pass threshold.

### Measured tradeoff on Vev `5954b496`

30 December 2026, Apple M1 Pro, Odin `dev-2026-09:a2fb372b7`,
standard Kvist with the ninth milestone libraries. Other tests ran
concurrently, so treat small timing differences as noise.
The times below are microseconds for the whole batch of queries.
The candidate count is also the number of reverse seeks on the
direct path and the number of map lookups on the counted path.

| IDs per project | Queries | Candidates | Direct µs | Counted µs | Projected µs |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 16 | 1 | 16 | 2.6 | 74.7 | 74.2 |
| 16 | 8 | 128 | 17.8 | 76.6 | 76.3 |
| 16 | 64 | 1,024 | 117.2 | 96.8 | 96.0 |
| 1,024 | 1 | 1,024 | 115.9 | 93.9 | 91.4 |
| 1,024 | 8 | 8,192 | 917.5 | 198.2 | 193.1 |
| 1,024 | 64 | 65,536 | 7,365.9 | 1,077.6 | 1,030.9 |

The direct path allocated zero bytes. The count table held 512 keys
and reached a peak of 37,120 bytes over eight allocations for every
batch in both counting plans. All three paths returned to zero live
bytes. Looking up a few tasks directly avoids a scan and the table. Counting once can pay off across
many projects on the same snapshot. Recheck the crossover for a
different mix of links, project sizes or unrelated facts.

### Recheck on Vev `908c1a34`

The same machine and compiler ran all 198 samples again with the
shared `kvist:coll/tally` package. A single 16-task project took
2.5 µs direct, 70.0 µs counted and 69.3 µs projected. Across 64
distinct projects those times were 118.0, 93.9 and 92.0 µs. Both
counting plans still allocated eight times and peaked at 37,120
bytes. Direct still allocated nothing. The buffered page tests run
separately from these three query plans.
