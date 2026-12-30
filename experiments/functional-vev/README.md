# Functional Vev on standard Kvist

This is an application check for the [abstractions plan](../../docs/abstractions-plan.md).
The [older Vev test](../data-integer-ranges/generated/vev/README.md)
still covers Data conversion, diagnostics and resource ownership.
Here the question is whether application-defined types can participate
in the same operations as built-in collections.

## Run the comparison

Use Odin on `PATH` and local Git checkouts containing the pinned revisions.
Record `git rev-parse HEAD` in Kvist with the output. The [driver](verify.py)
uses `git archive` for both Vev snapshots. It runs from temporary directories
and never changes Vev's checkout, dependencies or compiler pin.

```sh
python3 -Bu experiments/functional-vev/verify.py --vev ~/Projects/vev --compare
```

The candidate defaults to a standard build from this checkout. To test
an installation, pass its executable and package root together.

```sh
python3 -Bu experiments/functional-vev/verify.py --vev ~/Projects/vev \
  --compiler ~/.local/lib/kvist/bin/kvist --library ~/.local/lib/kvist
```

Omit `--compare` for just the candidate. In comparison mode Kvist
`3ce877cd` is built once with default options and once with only
`-define:KVIST_EXPERIMENTAL_EXTENSIONS=true`. The driver also builds
the older Vev pin with that flag. Each compiler uses matching packages
and its own cache. The log includes the Vev revisions, their Kvist pins
and a digest for each compiler binary used.

## All tracked debug suites at one revision

```sh
python3 -Bu experiments/functional-vev/verify.py --vev ~/Projects/vev --full
```

With `--full` the candidate runs all 29 suites in Vev `9cf195b9`,
including `entities` once. The driver reads the suite list from the
archived `experiments/functional/check.sh` as data and compares it with
the per-suite counts in [verify.py](verify.py). This gives 172 tracked
tests, including the single test in `reservations/oracle`. The comparison
covers the debug tests only. Vev's optimized runs, live dependency
checks and process demos are separate checks.

Combining `--full --compare` keeps the original four historical controls
below and the candidate's three suites at `e4309951`. Only the candidate's
`9cf195b9` run expands to 29 suites. Each revision has its own totals.

## What is checked

| Vev | Kvist pin | Suite | Tracked tests | Representative behavior |
| --- | --- | --- | ---: | --- |
| `e4309951` | `ee112298` | `tests` | 10 | Count and reduce facts, reduce an entity and choose a fallback for a missing number. |
| `e4309951` | `ee112298` | `sets/tests` | 3 | Reduce ordered unions, intersections and differences. Exercise `take 2`, `take 0` and all 256 subset pairs. |
| `e4309951` | `ee112298` | `lookup` | 3 | Use one scheduling function with a draft array and a DB attribute. Distinguish zero from missing. |
| `9cf195b9` | `3ce877cd` | `entities` | 7 | Recover a concrete entity from typed account and user views. Read values at the selected revision, including file-backed cases. |

In addition to the runtime assertions the driver checks the selected
implementation names in the four generated Odin callers above.
It checks for memory
tracking and refuses leaks, invalid frees and unexpected ownership
warnings. Nine suites, including `entities`, read the same page code.
The driver allows at most one conservative KVO008 for a file handle
at `durable/pages/read.kvist:52:43` in each of those nine suites.
No files in Vev are patched for this comparison.

## Boundaries measured on 30 December 2026

At Kvist `3ce877cd` all four standard builds stop at the import of
`kvist:coll` in `vev/views.kvist:3`. The same revision with extensions
passes all 23 tests. The older pin `ee112298` with extensions also passes
the 16 tests from `e4309951`.

The first standard candidate with collection adapters and integer Lookup
passed the first 16 checks. The next independent limit was the fixed
record result of `EntityView.entity` in `entities/view/view.kvist:7`.
For that intermediate compiler, add `--expect-entity-boundary` to require
this precise rejection and successful execution of the other three
suites. The default requires all 23 tests to run.

The subsequent standard build with fixed record projection passed all
23 tests. All three original suites had zero ownership warnings. The
entity suite retained the same single KVO008 as the extension build.
The full run at `9cf195b9` passed 172 tests across 29 suites. Nine suites
reported that same KVO008 at one source location.

The entity experiment uses a macro to recover the concrete entity before
calling an ordinary text or number overload. A passing entity suite
does not establish support for [borrowed text in an associated result](../core-foundations/lookup/README.md#borrowed-text-in-an-associated-slot).

## Trying the same query in Vev

Add `--single` to run a separate experiment after the unmodified entity
checks. The driver makes a second temporary copy of the functional app
and copies in the [generic library trial](../collection-contracts/README.md#asking-for-exactly-one-item).
Only this copy replaces the two cursor reads inside `owner`.

```clojure
(let [e a.ref [id result] (c.single (v.values e.db e.id owned-by))]
  (when (= result .Empty) (return (User) .Missing))
  (when (= result .Many) (return (User) .Ambiguous))
  (let [[person ok] (user e.db id)]
    (when (not ok) (return (User) .NotUser))
    (return person .Found)))
```

The library answers a question about the number of results. Vev decides
what missing, ambiguous and wrongly typed links mean, and which database
snapshot to read. The driver checks all seven entity tests and the calls
in the generated model package. The selected `single` takes a concrete
`Neighbors` and calls its reduction procedure.

```sh
python3 -Bu experiments/functional-vev/verify.py --vev ~/Projects/vev --compare --full --single
```

Report the trial separately from the unchanged application. Tests repeated
in the trial are already part of the 172 original tests.
