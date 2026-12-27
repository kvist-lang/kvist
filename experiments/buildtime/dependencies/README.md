# Calling typed helpers across packages

The [test package](tests/main.kvist) derives an encoder with one key
per field. It also computes each key at runtime through the same ordinary
Kvist functions and compares the results under memory tracking.

```clojure
(defstruct Account [account-id: i64, display-name: string, active?: bool, score: int])
(codec.encoder encode Account)
```

The [typed macro](codec-typed/encoder.kvist) calls `(wire-key key)` and
reads `(type.fields T)`. The [control](codec/derive.kvist) uses
`(build-call wire-key key)` and `(derive codec.encoder Account encode)`.
The verifier assembles each version in a temporary package, sharing
the helper functions and runtime tests. With `--typed` it also checks
`(comptime (codec.wire-key "account-id"))` after each edit.

Each package declares its own `wire-key`. The [codec](codec/codec.kvist)
uses a private helper to turn `account-id` into `user-id`. The
[policy](policy/policy.kvist) handles the display name and active flag,
calling the [wire library](wire/wire.kvist) both in a condition and on
the result of a second private helper. Only that last library maps
`user-id` to `id`. The caller's own `wire-key` returns `"caller"`.
The resulting encoder body contains only the chosen keys and field reads.

```clojure
{:id row.account-id :name row.display-name :is-active row.active? :score row.score}
```

From the repository root, run the [verifier](verify.py) with Odin on
the path. It builds an experimental CLI unless given
`--compiler /path/to/kvist`. Use a CLI with `KVIST_EXPERIMENTAL_TYPED_MACROS`
for `--typed`. The control requires `KVIST_EXPERIMENTAL_DERIVATION` and
`KVIST_EXPERIMENTAL_BUILD_CALL`.

```sh
python3 -B experiments/buildtime/dependencies/verify.py --typed
python3 -B experiments/buildtime/dependencies/verify.py
```

The verifier edits a temporary copy of the wire library, replacing
`id` with `pk` while preserving size and modification time. It checks
the exact expansion, runtime behavior and cache hits before and after
the edit. Generated Odin and source maps must match a fresh compilation.
The verifier also checks that unreachable effects, mutual recursion,
accidental references to the caller and attempts to access a private
import all fail. Restoring the original files must reproduce the
original graph from cache.
