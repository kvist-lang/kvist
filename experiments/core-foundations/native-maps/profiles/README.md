# Selecting agent profiles in a configuration export

Ro Next selects a profile for export if **any** actor with the same
ID is an active agent. An active human and an inactive agent both fail that
test. Each profile has its own position in the export, so selecting
the same actor twice can still produce two output rows. Projection
also drops workspace IDs, revisions and other local metadata.

## When a catalog is already keyed

The [standalone comparison](main.kvist) starts with one actor per ID
in a native table or a managed Data map. A caller can compute the
decisions once, then walk a list of profiles in its original order.

```clojure
(import "kvist:core" :refer [select-keys update-vals])
(import data "kvist:data")

(defn- native-flags [actors: map[string]Actor ids: []string] -> map[string]bool
  (-> actors (select-keys ids) (update-vals eligible?)))

(defn- managed-flags [actors: Data ids: Data] -> Data
  (data.update-vals eligible-data (data.select-keys actors ids)))
```

In both cases a missing ID stays absent and an ineligible ID maps to
false. Both callbacks run once per distinct selected key. For the
request `b, missing, a, b` the current Data implementation visits
`b, a`, the order of the first matching requests. The native callback
can see either order. The tests check both the callback trace and the
ordered profile decisions separately.

The native pipeline takes its keys from `ids`. Once it returns, the
caller keeps those bytes alive. The test compares backing pointers
after deleting the source table. The managed map retains its keys
and survives both input bindings.

In `local-catalog`, `:defer` releases `actors` when the function returns
`(native-flags actors ids)`. The compiler follows the keys inserted
into each new table back to `ids`. The boolean values are plain copies.
The test checks that the returned key still has the request's data
pointer. Keep those bytes live while using the table.

## What Ro does with rows

In `ro-next` at `f6ef5a3b` the source is a vector of actors. In
`src/target_config_bundle/bundle.kvist`, `project-family` searches
that vector again for every profile. It uses `data.select-keys` to
copy the portable fields of matching profiles.

The [index variant](index.patch) visits the actors once and stores
only active agent IDs. It borrows their bytes while the source is
live. It keeps the original profile loop, shape checks and Data
projection. Inserting only matching rows preserves the existential
test when an inactive duplicate follows an active one. The index
skips non-string actor IDs to avoid reading invalid text when scanning
beyond the first match. Equivalence here assumes well-typed IDs.
Whole-document validation is separate from the selection step.

### Run offline

The four standalone tests need just Kvist. The [driver](verify.py)
also needs Python 3, Odin, Git and a local Ro Next repository containing
`f6ef5a3bed0d97ea608a30b6da8d2ae42cf821d7`.

```sh
kvist test experiments/core-foundations/native-maps/profiles/main.kvist --track-memory --ownership-audit
python3 -B experiments/core-foundations/native-maps/profiles/verify.py --ro "$HOME/Projects/ro/ro-next"
```

The driver reads four source files into temporary directories, runs
the 17 unmodified application tests and then runs those tests with
[two additional tests](cases.kvist.in) in both variants. The
[probe](probe.kvist.in) counts actor visits, checks exact Data vector
equality and measures allocations inside the projection and comparison.
It excludes input and expected value construction. The driver compares
ownership warnings with the baseline, which had two `KVO008` warnings
for `with-extracted-dependencies-v1` in this run.

### Measurements on 29 December 2026

On macOS arm64 with Odin `dev-2026-09:a2fb372b7` both variants passed
all 19 tests with the standard compiler and the extensions build.
Each pair shows **scan / index**. Every case freed all
tracked allocations. No timings were measured.

| Profiles | Actor visits | Allocations | Total bytes | Peak bytes |
|---|---:|---:|---:|---:|
| Empty | 0 / 0 | 1 / 1 | 120 / 120 | 120 / 120 |
| One first match | 1 / 3 | 10 / 13 | 1,200 / 1,808 | 840 / 1,224 |
| Original fixture | 4 / 3 | 14 / 14 | 1,632 / 1,904 | 840 / 1,224 |
| Mixed including repeated ID | 21 / 4 | 49 / 33 | 5,760 / 4,240 | 1,552 / 1,936 |
| Unknown ID | 4 / 4 | 6 / 7 | 664 / 1,048 | 232 / 616 |
| Mixed with duplicate actor | 24 / 5 | 52 / 34 | 6,096 / 4,352 | 1,552 / 1,936 |
| One per agent, 16 distinct IDs | 136 / 16 | 265 / 148 | 34,680 / 23,160 | 6,440 / 7,400 |

The extra table raises peak memory. It saves repeated shape checks
and allocations when many profiles use the same catalog. For a single
early match the scan costs less. For repeated queries over rows,
build the membership index directly. The two-stage pipeline applies
when a keyed catalog already exists and the caller also needs to
distinguish false from missing.

## Library recommendation

A search for `select-keys` and `update-vals` in tracked Kvist files
found three `data.select-keys` calls in Ro Next and no `update-vals`
calls there or in Ro Agent Ops `d786250`, Kimen `c6d41d3` or Vev
`b5f57444`. The sample gives little evidence about preferred argument
order. Keep native `(update-vals table f)` for threading with `->`
and `(data.update-vals f table)` alongside `data.update-keys` and
`data.filter-entries`. Keep native imports explicit. Neither the
[ordered Vev report](../vev/README.md) nor this row index would gain
from fusing two calls on an existing map.
