# Application policies during compilation

Run the verifier from the repository root with local clones of Kimen,
Ro and temporal-sdk-odin. It uses the same pinned, source-only snapshots
as the [application](../../static-extensions/applications/README.md) and
[Ro](../../static-extensions/ro/README.md) checks. All edits, caches and
test binaries stay in a temporary directory. No service or credentials
are needed.

```sh
python3 -B experiments/buildtime/applications/verify.py --repos "$HOME/Projects"
```

Add `--app kimen` or `--app ro` to select one. The default build enables
only derivation and build calls. An existing compiler with those features
can be supplied via `--compiler /path/to/kvist`.

## Typed macros

Add `--typed` to build with the typed macro flag alone and run the
[Kimen](kimen-typed.kvist), [Ro](ro-typed.kvist) and [Vev](vev-typed.kvist)
fixtures. This mode also requires a local Vev clone. Select one app with
`--app kimen`, `--app ro` or `--app vev`.

```sh
python3 -B experiments/buildtime/applications/verify.py --typed --repos "$HOME/Projects"
```

Kimen and Ro use direct scalar calls and omit the unused type argument.
Vev uses real type parameters for its statistics encoder and enum labels.
The transaction checks call three of Vev's existing functions while
building predicates. Both experiments check the same emitted predicate
bodies and reject the same invalid operations and attributes.

## Ro

[ro.kvist](ro.kvist) imports three existing procedures. The generator
applies `normalized-tag`, `manual-phase` and `delta-field` to literals,
then emits an ordinary predicate. The expansion for `"  ÅPEN  "`,
`"in-progress"` and `"add_tags"` is equivalent to the following code.

```clojure
(defn selected? [tag: string phase: string key: string] -> bool
  (and (= tag "åpen") (= phase "active") (= key "tags")))
```

Two tracked tests compare the generated result with runtime calls,
including an empty tag and unknown inputs. The verifier replaces
`strings.to_lower` with `strings.to_upper` in the snapshot while
preserving file size and modification time. The generated constant must
change to `"ÅPEN"`. Restoring the original input must recover the original
cache entry. At each step the generated Odin must match an uncached build.

## Kimen

[kimen.kvist](kimen.kvist) adds a test file alongside the application's
declarations. It checks `sync-valid-setting?` on a valid path, Unicode
whitespace, LF and CR. Two tracked tests compare the compiled constants
with runtime calls. Inspecting the generator through `macroexpand` also
requires the sibling declaration of `SyncState`.

Importing this whole application under alias `k` exposes an unrelated
interop limitation in both flat and separate-package builds. The
Kvist helper becomes `k__read_line_from_file` while embedded Odin still
calls `read_line_from_file`. Odin reports `Undeclared name`. Keeping
the test in the original package preserves the native spelling.
The compiler treats raw Odin text as opaque.
