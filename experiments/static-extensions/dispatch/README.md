# Loading a van from a circular conveyor

A warehouse scanner starts at slot 3 on the [sample belt](sample.edn).
The next van has room for 12 kg. Parcel 104 weighs 9 kg. After it is
loaded, two other parcels no longer fit. The scanner continues around
the belt and finds parcel 102, which weighs exactly 3 kg.

Build the experimental CLI from the repository root. Each invocation of
the program reads one EDN file and prints the updated manifest. Send the
result back through the same program to plan the next trip.

```sh
work=$(mktemp -d)
export KVIST_ROOT="$PWD/src/kvist"
odin build src/cli/kvist -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:"$work/kvist"
app=experiments/static-extensions/dispatch
"$work/kvist" build "$app/main.kvist" --out "$work/dispatch"
"$work/dispatch" "$app/sample.edn" > "$work/next.edn"
diff "$app/sample.txt" "$work/next.edn"
"$work/dispatch" "$work/next.edn"
```

| Trip | Loaded in scan order | Deferred | Weight |
|---|---|---|---:|
| 1 | 104, 102 | 106, 101 | 12 kg |
| 2 | 106, 101 | none | 12 kg |
| 3 | none | none | 0 kg |

## Manifest rules

- `:capacity` and each `:id` are integers from 1 to 1,000,000,000.
  IDs must be unique. Each parcel weighs an integer `:kg` between
  1 and the van's capacity. A parcel too heavy for an empty van is
  rejected at input.
- The vector `:parcels` is in physical slot order. The zero-based
  `:cursor` identifies the next slot to inspect. An empty belt uses 0.
- Only `:ready` parcels can be loaded. The planner marks each selected
  parcel `:sent`. Existing `:sent` and `:hold` rows keep their status.
  Rows stay in place and extra fields such as `:note` survive each trip.
- The planner accepts the first parcel that fits at each step. It looks
  through at most one rotation, with no reordering for a better fit. The
  first deferred parcel gets first turn on the next trip. When nothing
  was deferred, the cursor stays put.
- Each run replaces `:last-load` with the selected and deferred ID
  vectors and loaded weight. The [EDN reader limits](../../../docs/data.md#edn-diagnostics-and-reader-limits)
  apply on each run, including the new summary on re-read.
- Invalid input prints an error on stderr and exits with status 1.
  Semantic errors in parcels identify a one-based **physical row**.
  Usage errors exit with status 2.

## Code and checks

The [belt adapter](belt/belt.kvist) supplies Counted and Indexed. Its
iterator also supplies Reducible. The entry package imports only the
planner and its runtime dependencies. The planner imports `belt`, which
also owns the `Belt` struct. The view borrows a slice of validated native
records. [Planning](plan/plan.kvist) uses a reduction with a captured
slice of flags. The reduction stops as soon as the van is full.
Two filters traverse the belt to report selected and deferred parcels
in scan order. A separate `map-indexed` over the original immutable
Data vector applies the flags in physical order.

```sh
"$work/kvist" test "$app/tests/main.kvist" --track-memory --ownership-audit
python3 experiments/static-extensions/verify.py
```

The [Kvist tests](tests/main.kvist) compare the same generic `load!`
on a belt and on a native slice with an independent scan at all five
offsets and sixteen capacities. They also inspect a result after its
input has been released. The [CLI checks](../verify_dispatch.py) cover
repeated trips, invalid files and both generated specializations.

[The strict fixture](strict.txt) is the expected result for an edit
benchmark that changes `(<= weight remaining)` to `(< weight remaining)`
in `fits?`. That change leaves parcel 102 behind on the first trip.
