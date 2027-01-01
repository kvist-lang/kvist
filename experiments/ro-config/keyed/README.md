# Which profiles belong in the export?

Ro Next `f6ef5a3b` checks each configuration profile against the original
actor rows. A match requires an active agent with that ID. The original
scan stops at the first match. The [alternative](actor-index.kvist.in)
folds the actors once with `coll.by-key!` and combines repeated IDs with
logical OR. An inactive row can precede or follow the active one.

The map holds booleans and borrows the ID strings from the input Data.
The input stays alive throughout projection. A deferred deletion releases
the map even if a malformed profile aborts the export. With no profiles,
the fold never runs.

Run the comparison from the Kvist checkout with a standard compiler built from this tree.

```sh
python3 -Bu experiments/ro-config/keyed/compare.py --ro ~/Projects/ro/ro-next --compiler ./kvist
```

The [driver](compare.py) archives the four files from the
[offline comparison](../verify.py) in a private directory. Both versions
must pass the 17 upstream tests with memory tracking and the two known
`KVO008` warnings. It compares complete exports and rejections across
nine generated snapshots in debug and optimized builds, including
unknown actors, humans, duplicate observations and malformed rows.

## Who owns the actor IDs?

The [lifetime controls](key-lifetimes.kvist.in) use the same projection
and update policy as the indexed export. The [tracked test](key-tests.kvist.in)
returns an index to the caller that owns the actor rows. A second function
decodes its own rows and returns a map with the static key `"all"`.
Both maps remain readable until the caller deletes them.

The driver then changes only the second function's projection to
`actor-entry` and compiles it without running it. The map would contain
IDs borrowed from the locally decoded rows. Kvist `189f0acd` emitted a
deferred release of those rows just before the caller received the map.
The check requires a diagnostic about keys borrowing text from local Data.

### IDs as map values

The same rows also supply a preview of the last actor in each eligibility
group. Here `active-agent?` supplies a boolean key and the actor ID is
the value. The two active agents arrive in order, so the second ID
replaces the first. For the other group an inactive agent replaces a
human. The test checks both final IDs while the caller owns the rows.

A local decoder can safely inspect each ID and store a static label such
as `"present"`. The driver changes just this update policy to store
the ID itself. Kvist `ce7cfd5b` accepted the resulting map even though
the decoder released its rows on return. This second compile-only check
requires the diagnostic to identify borrowed map **values**.

### Keep the last IDs after releasing the rows

[The snapshot builder](key-lifetimes.kvist.in) decodes the same rows
inside the call and projects each actor into a boolean and an ID. The
[shared library](../../../src/kvist/coll/text-index/text_index.kvist)
copies the text while the rows are still alive.

```clojure
(import idx "kvist:coll/text-index")

(defn actor-snapshot [text: string] -> [result: (map bool string) complete?: bool]
  (let [actors (edn.read text)]
    (idx.build actor-id actors)))
```

On allocation failure the builder frees any partial result and returns
a zero map and `false`. The caller owns a successful result. After the decoder
returns, both surviving IDs must point to live allocations and match the
borrowed results. Empty input succeeds with an empty table. Calling
`idx.destroy!` on both tables leaves zero tracked bytes, including after
two replacements.

A second test tries to refresh the existing snapshot with a one-byte
arena. Copying the first actor ID fails. The test checks that both old
buffers and their contents survive.

### Publish a complete actor preview

The [refresh test](key-tests.kvist.in) starts with two groups.
`refresh-actors!` parses the replacement with `edn.try-read` and checks
that the result is a bounded vector. A truncated document fails here.

```clojure
(idx.refresh! actor-id acceptable-actors? ids actors)
```

Here `ids` points to the current table. The candidate gets its own copies
before `acceptable-actors?` checks row shapes, control fields and stable
IDs with `coll.every?`. This second pass is possible because the decoder
keeps every row alive through the call. The projection guards the string
conversion even though a non-string ID will fail validation.

One replacement has a valid first actor and a second with `:active "yes"`.
Rejecting it preserves both original buffers. Sending the first actor
alone replaces both groups with one entry that survives decoder cleanup.
An empty vector clears the preview.

The driver runs all five lifetime tests with memory tracking in debug and
optimized builds, then compiles the two invalid borrowing variants.

## Measurements on 1 January 2027

Standard Kvist `0a2f2548`, Odin
`dev-2026-09:a2fb372b7`, macOS arm64. The [probe](measure.kvist.in)
counts allocations through `context.allocator` for projection, validation,
encoding and printing after the input has been read. Debug and optimized
builds gave identical measurements. All calls left zero tracked bytes.

| Input | Scan allocations | Index allocations | Scan peak bytes | Index peak bytes |
| --- | ---: | ---: | ---: | ---: |
| One profile matching the first of 65 actors | 121 | 190 | 3,610 | 6,056 |
| 64 profiles matching 64 active agents | 3,904 | 1,893 | 58,661 | 58,661 |
| 64 profiles for 64 inactive agents | 4,251 | 224 | 2,582 | 5,776 |

For a single early hit the scan does less work. Repeated scans recheck
the shape of each visited actor and allocate a key list on every check.
Indexing saves those checks at the cost of retaining a table for the
duration of profile selection. The counts are observations, with no
timing or allocator thresholds in the driver.

The index starts with `(zero (map string bool))` and grows on insertion.
On this compiler a deferred zero map followed by
`(set! active (make (map string bool) n))` still reports `KVO004`
even before the first write. The comparison avoids replacing the empty
map. A future diagnostic test should distinguish an untouched zero map
from a populated or reserved one.
