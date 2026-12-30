# Reading daily temperatures from a file

The [weather package](weather/weather.kvist) reads one daily temperature
per line in tenths of a degree Celsius. The [consumer](main.kvist) measures
how far the first two cold days fall below 18 °C.

```clojure
(defn cold? [tenths: int] -> bool (< tenths 180))
(defn deficit [tenths: int] -> int (- 180 tenths))
(def first-two-cold (comp (filter cold?) (map deficit) (take 2)))

(transduce first-two-cold + 0 file)
(into [dynamic]int first-two-cold file)
```

For rows `210`, `170`, `-10` and `bad`, each call requests three rows.
The first call returns `200` and the second returns `[10 190]`. The buffered
reader may already hold the bytes of the fourth row. Nobody asks it to
parse that row. A zero quota skips even the call to open the file.

## Where the work belongs

`File` implements `coll.Reducible` with one function. It opens the file,
defers closing it and supplies a cursor to the shared reduction loop.

```clojure
(coll.reduce-cursor step init next! (addr cursor))
```

`next!` parses the borrowed bytes before the reader can reuse them.
Each row must fit in 64 bytes including the line break. CRLF and a final
row without a line break work too. After trimming whitespace, the signed
decimal must fit in five bytes and fall between `-1000` and `1000`.

**Check the report before using the result.** A reduction returns the
accumulator even on an input error. The caller supplies a report whose
counters accumulate across calls. Its status describes the most recent
traversal. Use a fresh report to observe `.Idle` when demand is zero.

- The prefix query accepts `.Stopped` or `.End`. On failure, `extend!`
  deletes the whole owned history, including the seed and any newly
  appended values. On success, the caller retains ownership.
- The running total needs the whole file. It requires `.End` before using
  the array from `(coll.reductions add-day 31 file)`. For the three valid
  rows above, the result is `[31 31 41 231]` including the opening balance.
  The caller releases this array with `:defer`.

## Running the tests

From the repository root with a standard Kvist compiler, run

```sh
KVIST_ROOT="$PWD/src/kvist" ./kvist test experiments/collection-contracts/rows/main.kvist \
  --ownership-audit --track-memory
```

The tests create and remove their own files. The failed import also checks
that the tracking allocator has zero live bytes after discarding the history.
