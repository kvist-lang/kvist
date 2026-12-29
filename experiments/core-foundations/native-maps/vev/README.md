# Which Vev suites need to run?

Vev's functional database uses the Kvist compiler's manifest for each
suite. Its reverse index identifies the suites affected by a changed
source file. The command prints their paths in manifest order. A client
that already has a path might instead want a reusable answer to “is this
suite selected?” This comparison measures the extra storage for that
answer.

## Preserve the selector's decision

The compiler supplies a catalog of paths to file IDs. It includes every
dependency. Each suite has an entry path, and Vev has already decided
which IDs to run. The [projection](flags/flags.kvist) keeps only the
suite paths and tests each ID for membership.

```clojure
(import "kvist:core" :refer [select-keys update-vals])

(defn projected [catalog: map[string]int suites: []string selected: map[int]bool] -> map[string]bool
  (-> catalog
      (select-keys suites)
      (update-vals (fn [id: int] -> bool (contains? selected id)))))
```

A present false flag means the suite can be skipped. An absent key means
the path has no entry in the result. This distinction matters earlier
in the application too. Vev responds to an **unknown changed file** by
running every suite. Applying `select-keys` to the changes before asking
Vev would lose that signal when known and unknown files occur together.

Use `(update-vals table f)` here. It reads naturally in a thread-first
pipeline and agrees with Clojure's argument order. The [tests](main.kvist)
use `c.select-keys` and `c.update-vals` in that form as well as the
explicitly referred procedures in the package. Keep the import explicit
while `data.update-vals` takes its callback first. A callback can capture
the selected map. The map iteration order is unspecified, so the
[report](report.patch) walks the manifest to print the answers. The
result borrows the suite path bytes. The numeric IDs and bool flags
are copied.

## Reproduce the comparison

Run the four isolated tests with a standard compiler from this repository.

```sh
kvist test experiments/core-foundations/native-maps/vev/main.kvist --track-memory --ownership-audit
```

The [offline driver](verify.py) needs Git, Python 3, Odin and a local Vev
clone containing commit `5b7f4040d55498d568d97e0e3b84931d4b79c783`.

```sh
python3 -B experiments/core-foundations/native-maps/vev/verify.py --vev "$HOME/Projects/vev"
```

The driver reads source files and the suite list at that revision into
a temporary directory. It runs the four tests with both standard and
extensions builds. Vev's graph uses `kvist:coll`, so both application
binaries use the extensions build. The first binary is the original
selector. The second adds the report comparison in the temporary copy.
Both run graph discovery, reconciliation and Vev's existing audit.
For each input the driver compares the exact output, coverage and
number of traversed reverse edges. Inside the probe, every manifest
entry must have the same answer from the original ID set, the two
core procedures and a single pass building the same path index.

## Results on 29 December 2026

On macOS arm64 with Odin `dev-2026-09:a2fb372b7` the scan covered 24
suites, 100 files and 829 dependency edges. All 105 comparisons agreed. These include each discovered file separately,
two different changes, the same change twice, an unknown file, a mix
of known and unknown and an empty request. Changing
`contacts/contacts.kvist` selected five suites. Repeating it visited ten
reverse edges and still printed those five suites once each.

| Report strategy | Allocations | Peak bytes | Live bytes after return |
| --- | ---: | ---: | ---: |
| Walk manifest, test selected IDs | 0 | 0 | 0 |
| Build path flags in one loop, then walk manifest | 1 | 960 | 0 |
| Select catalog entries, update values, then walk manifest | 2 | 2,112 | 0 |

[The allocator](flags/measure.kvist) starts after the catalog, manifest
and selection exist. It counts matching rows in place of formatting
and printing them. The intermediate map costs 1,152 extra bytes here.
Returning the pipeline directly gives the same counts as binding the
intermediate table explicitly on Kvist `33bb3e64`.
The result always describes all 24 suites, including the ones skipped.
The driver checks allocation counts and cleanup and reports byte totals
for the local target. These measurements cover storage only.

Keep the existing membership loop for a single ordered report. Use the
two core procedures when a caller needs a reusable path index and the
extra table is affordable. In a memory-sensitive path, the single loop
in `fused` builds the same index in one allocation. This example gives
no reason to introduce a special compiler rule for combining the two
operations.
