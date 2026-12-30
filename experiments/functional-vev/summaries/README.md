# Resuming an index scan and ranking tasks

The [driver](verify.py) unpacks Vev `5954b496` into a temporary directory.
It runs the original 13 task tests, then four [new tests](main.kvist) on
the same application packages, with memory tracking in both debug and
optimized builds. The [benchmark](bench/main.kvist) runs with `-o:speed`.

```sh
TMPDIR=/tmp python3 -Bu experiments/functional-vev/summaries/verify.py \
  --vev ~/Projects/vev --compiler ./kvist
```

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

## Which task has the most direct dependents?

All three [query plans](queries/queries.kvist) use `coll.max-by` over the same
project index. A tie goes to the first task. A dependency can cross
projects. The direct plan looks up incoming links per candidate, like the
[original task query](../journal/README.md#choosing-a-task). The counted
plan scans the snapshot's facts once, offers only `requires` links to
`coll.count-by`, then scores every candidate from the resulting map.
Integer keys survive subsequent reads. Missing entries score zero.
The map lives for one batch of queries on one snapshot.

The projected plan keeps the fact source that Vev already provides.
A saved rule selects the references and produces their target IDs.
This replaces the dedicated `Requirements` adapter in the counted plan.

```clojure
(def- targets (comp (filter requirement?) (map target)))

(let [counts (make (map int int)) :defer]
  (discard (tally.into! int (addr counts) targets (v.facts db)))
  (rank db scopes counts))
```

The [experimental consumer](../../collection-contracts/counts/tally/tally.kvist)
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

### Measured tradeoff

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
