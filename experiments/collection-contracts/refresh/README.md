# Refresh a contact list without losing the last good result

A file of contacts can contain a valid prefix followed by a broken row.
A reduction can return a useful accumulator in either case. The application
needs evidence that it reached the end before it can replace the live list.

The [tests](main.kvist) use one projection for two sources.

```clojure
(import idx "kvist:coll/text-index")
(import r "./roster")

(defn contact [row: r.Row] -> [key: int text: string]
  (return row.id row.name))

(defn reload! [live: (ptr (map int string)) file: r.File] -> bool
  (idx.refresh! contact r.complete? live file))
```

The [file adapter](roster/roster.kvist) implements `coll.Reducible`.
It reads lines such as `1,Ada` into a reusable 64-byte buffer. IDs are
positive decimal numbers of at most nine digits. Labels may be empty
and contain no commas. This deliberately small format lets the tests
exercise a record that crosses a buffer refill. Each label is valid
only during the step. The index copies it before requesting another row.

## When the table changes

| Input | What happens to the live table |
| --- | --- |
| Valid file, including a final line without a newline | The last name for each ID wins. IDs omitted from the file disappear. |
| Empty file | A successful refresh clears the table. |
| Invalid or overlong row, open or read error | All provisional copies are released. Existing names keep their original addresses. |
| Cancellation after two rows | The third row is never parsed. A second attempt can read the file from the start. |
| Allocation failure during the build | The reducer stops, its partial table is released and the approval callback is skipped. |

On every traversal the reader resets its report and closes any opened
file before `r.complete?` inspects it. Only `.End` is sufficient. A
consumer that stops on the last row still sees `.Stopped`. Cancellation
at the same boundary gives `.Cancelled`. Neither means the reader
finished by itself. The report remains available to explain a failure.

For a slice of already validated rows the approval function can simply
return true. [Ro Next](../../ro-config/keyed/README.md#publish-a-complete-actor-preview)
can instead validate every decoded row before publication. A one-pass
source must record its own outcome during traversal.

## Limits and checks

The caller has exclusive access to the live map during refresh. Both
tables can be live at once. A successful swap invalidates all earlier
views, even for IDs that kept the same name. Use the same allocator
throughout and call `idx.destroy!` when finished. The source and the
approval callback must leave the destination alone. This API provides
no synchronization for concurrent readers.

A regression test refreshes the table 500 times using the previous
name as input. The callback sees the same address as the source on
each pass. Replacing the table before approval would fail that check.

Run the stream and [allocation failure](../text-index/main.kvist)
checks from the repository root.

```sh
./kvist test experiments/collection-contracts/refresh/main.kvist --track-memory --ownership-audit
./kvist test experiments/collection-contracts/text-index/main.kvist --track-memory --ownership-audit
```
