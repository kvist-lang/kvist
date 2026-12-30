# Kvist Examples

Examples are grouped by what they demonstrate. Start with the small ones, then
move into the larger demos once the core syntax feels familiar. Coverage
fixtures live under `coverage/` so the tutorial path stays readable.

## Start Here

- [`language/hello.kvist`](./language/hello.kvist) - smallest program
- [`language/data-literals.kvist`](./language/data-literals.kvist) - typed arrays, maps, structs, allocators
- [`language/keywords.kvist`](./language/keywords.kvist) - first-class `keyword` values in structs, `case`, maps, and sets
- [`language/threading-forms.kvist`](./language/threading-forms.kvist) - `cond->`, `as->`, and value-oriented threading
- [`language/control-flow.kvist`](./language/control-flow.kvist) - `if`, `when`, `while`, `for`, `case`
- [`language/match.kvist`](./language/match.kvist) - select a union variant and capture a parcel's destination
- [`language/loop.kvist`](./language/loop.kvist) - sum a slice with `loop` and compare a direct tail call with explicit `recur`
- [`language/try.kvist`](./language/try.kvist) - stop on the first invalid ID and return the number already processed
- [`language/errdefer.kvist`](./language/errdefer.kvist) - failure-only cleanup for owned return values
- [`language/composition.kvist`](./language/composition.kvist) - reuse a score and a predicate in a transform
- [`language/protocols.kvist`](./language/protocols.kvist) - select a ready job with a static protocol
- [`language/function-values.kvist`](./language/function-values.kvist) - `fn` and function types
- [`language/closures.kvist`](./language/closures.kvist) - captured callback boundaries
- [`language/polymorphism.kvist`](./language/polymorphism.kvist) - `$T`, `where`, generic formatting, and overload declarations
- [`language/macro-authoring.kvist`](./language/macro-authoring.kvist) - practical macro writing
- [`collections/frost-spells.kvist`](./collections/frost-spells.kvist) - take one frost spell and resume the same reader with a saved transform and bounded writer
- [`collections/peak-readings.kvist`](./collections/peak-readings.kvist) - find the first peak in each group with one reusable buffer
- [`collections/running-balances.kvist`](./collections/running-balances.kvist) - compute a final balance or its history with the same step, then print each balance in order
- [`collections/paid-total.kvist`](./collections/paid-total.kvist) - [first program](../docs/README.md) with a filter, a map and a reduction in one loop
- [`collections/sequences.kvist`](./collections/sequences.kvist) - collection helpers over structs with `:as` imports
- [`collections/package-tour.kvist`](./collections/package-tour.kvist) - `arr`/`map`/`set`/`str` ownership basics
- [`collections/unaliased-arr-import.kvist`](./collections/unaliased-arr-import.kvist) - explicit `:refer` import with bare array helpers
- [`collections/data-transforms.kvist`](./collections/data-transforms.kvist) - fused transforms with `into`, `transduce`, and `for`
- [`collections/transforms.kvist`](./collections/transforms.kvist) - broader transform feature coverage
- [`collections/log-source.kvist`](./collections/log-source.kvist) - `defiter` with `for`, `into`, `transduce`, and cleanup
- [`collections/orders-report.kvist`](./collections/orders-report.kvist) - realistic collection pipeline
- [`visual/matrix-kinematics.kvist`](./visual/matrix-kinematics.kvist) - small raylib/linalg demo

## Layout

- `language/` - core syntax and declarations
- `collections/` - arrays, maps, ownership, transforms, pipelines
- `packages/` - package demos, tests, and measurements
- `coverage/` - compiler/package fixtures used by tests and scripts
- `interop/` - direct Odin package/vendor interop
- `visual/` - raylib demos and simulations
- `support/` - source packages imported by examples

## Run

Compile/check one example:

```sh
./kvist check examples/language/hello.kvist
```

Run one example:

```sh
./kvist run examples/language/hello.kvist
```

Evaluate one form:

```sh
./kvist eval examples/collections/sequences.kvist '(age-for-ada)'
```

Check the ordinary example sweep:

```sh
./scripts/check_examples.sh
```

That script also checks `coverage/`.

## Package Examples

Package examples are the practical companion to the docs:

- [`packages/testing.kvist`](./packages/testing.kvist) - `kvist:test`
- [`packages/parallel.kvist`](./packages/parallel.kvist) - `kvist:parallel`
- [`packages/soa.kvist`](./packages/soa.kvist) - `kvist:soa`

For the package map, see [`../docs/packages.md`](../docs/packages.md).

## Odin Interop Examples

- [`interop/repl-odin.kvist`](./interop/repl-odin.kvist) - use persistent typed
  definitions around embedded Odin and an imported Odin-only package
- [`interop/core/core-os-paths.kvist`](./interop/core/core-os-paths.kvist) -
  files and paths
- [`interop/core/core-text-encoding.kvist`](./interop/core/core-text-encoding.kvist) -
  strings, parsing, encodings, and cryptography
- [`interop/core/core-math-linalg.kvist`](./interop/core/core-math-linalg.kvist) -
  math, vectors, matrices, and random numbers
- [`interop/core/core-concurrency.kvist`](./interop/core/core-concurrency.kvist) -
  threads, channels, and synchronization
- [`interop/core/core-container-queue.kvist`](./interop/core/core-container-queue.kvist) -
  Odin's generic queue
- [`interop/vendor/vendor-raylib.kvist`](./interop/vendor/vendor-raylib.kvist) -
  a maintained Odin vendor binding

See [`../docs/odin.md`](../docs/odin.md) for the interoperability model.

## Visual Examples

Visual examples need the same native dependencies as the generated Odin code.
For a quick raylib check:

```sh
./kvist compile examples/visual/matrix-kinematics.kvist -o /tmp/matrix-kinematics.odin
odin run /tmp/matrix-kinematics.odin -file
```

Larger visual demos such as `particle-sim`, `stable-fluids`, and `robo-mower`
are useful stress tests, not first-reading material.
