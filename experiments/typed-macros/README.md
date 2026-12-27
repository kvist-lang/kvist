# Typed macros and ordinary compile-time calls

The [language guide](../../docs/macros.md#typed-macro-parameters-and-comptime)
introduces the syntax. This experiment runs independently of the older
derivation and build-call flags. Run from the repository root.

```sh
export KVIST_ROOT="$PWD/src/kvist"
odin build src/cli/kvist -warnings-as-errors \
  -define:KVIST_EXPERIMENTAL_TYPED_MACROS=true -out:/tmp/kvist-typed
/tmp/kvist-typed run experiments/typed-macros/app/main.kvist
src=experiments/typed-macros/tests/main.kvist
/tmp/kvist-typed test "$src" --track-memory --ownership-audit
/tmp/kvist-typed macroexpand "$src" '(double-value (+ 10 11))'
/tmp/kvist-typed macroexpand "$src" '(tag "  ÅPEN  ")'
/tmp/kvist-typed macroexpand "$src" '(comptime (normalize "  ÅPEN  "))'
/tmp/kvist-typed macroexpand "$src" '(json.defencoder encode m.User)'
```

The [application](app/main.kvist) prints `åpen åpen åpen` from a
constant, a macro and a runtime call, then the encoded user and enum
label. The four expansions are

```clojure
42
"åpen"
"åpen"
(defn encode [row: m.User] -> Data {:id row.user-id :name row.name})
```

The [tests](tests/main.kvist) also count calls to a runtime input
function. The `Form` macro evaluates its input once in the generated
program. Try `(double-value (read-number))` to see the scalar parameter
reject the same operation before it runs.

## Generated names

The [model](model/model.kvist) imports the [json library](json/json.kvist)
and declares the following functions.

```clojure
(json.defencoder encode-user User)
(json.deflabel Mode label)
```

The two macros intentionally place the destination in different
positions. The package loader and editor look for a final quasiquoted
public `defn` with a name taken directly from a `Symbol` parameter.
They check for local shadowing in the enclosing `let` or `do`.
Neither the order of the parameters nor a macro's name identifies a
declaration. The tests import the library before the model to exercise
a repeated dependency and call both functions from a third package.

Start the experimental CLI with the [tests](tests/main.kvist) as the
entry file. It imports the encoder as `json` and the model as `m`.

```sh
src=experiments/typed-macros/tests/main.kvist
/tmp/kvist-typed repl "$src"
```

Enter each form separately. The last call still uses the previous
definition after the unknown type is rejected.

```clojure
(json.defencoder write-user m.User)
(write-user (m.User 7 "Ada"))
(json.defencoder write-user Missing)
(write-user (m.User 7 "Ada"))
```

The REPL also accepts the import at the prompt. It re-expands retained
requests against the current declaration and helper definitions. A
prompt import may bring in files outside the entry fingerprint, so this
path can do extra work on each submission. Changing which argument names
a retained function requires dropping it first. Arbitrary computed names
and conditional templates remain outside discovery.

Try these queries against the file-based version.

```sh
model=experiments/typed-macros/model/model.kvist
/tmp/kvist-typed lookup "$model" encode-user
/tmp/kvist-typed xref "$model" encode-user
/tmp/kvist-typed references "$model" encode-user --root experiments/typed-macros
```

The declaration is the `encode-user` argument on line 6. The callers
are in the application and test package. Discovery reads the template
without running the library.

## Limits

The evaluator accepts one scalar expression per helper, zero to four
arguments and an explicit result type. It validates every reachable
procedure and both sides of a conditional before execution. It limits
one expression to 512 nodes and a depth of 64, a call tree to 32 frames
and 4,096 expression visits, and Unicode case conversion to a shared
1 MiB budget per evaluation. Results and executed integer intermediates
must fit a signed 32-bit integer because expansion may precede target
selection. This restriction does not change runtime Odin integers.

`Type` accepts visible named struct, enum and union declarations,
simple aliases, distinct types over supported names, built-in scalars
and `Data`. Only struct fields and enum variants have inspection
operations. A [direct function generator](../../docs/macros.md#generating-a-function)
can consume a struct, enum or union emitted by ordinary expansion in
the same file, even when the generator comes first. The compiler
checks the original declarations first. The second lookup introduces
no new exports, runs no speculative macro bodies and cannot turn an
expanded procedure into an eligible scalar helper. Nested expressions
and arbitrary generated names have no such ordering guarantee.

## A second library

The [record codec](../derivation/records/README.md) uses the same typed
parameters for four generators, including a strict decoder. Both encoder
and decoder compute external keys by calling an ordinary Kvist function.
A named `Symbol` goes straight into the generated `defn`. A helper chooses
the body so the declaration stays visible even when the decoder can
skip translation.

## Integration checks

```sh
python3 -B experiments/typed-macros/compare.py
python3 -B experiments/buildtime/strings/verify.py --typed --compiler /tmp/kvist-typed
python3 -B experiments/buildtime/integers/verify.py --typed --compiler /tmp/kvist-typed
python3 -B experiments/buildtime/dependencies/verify.py --typed --compiler /tmp/kvist-typed
python3 -B experiments/derivation/records/verify.py --typed --compiler /tmp/kvist-typed
python3 -B experiments/buildtime/fields/verify.py --typed --compiler /tmp/kvist-typed
python3 -B experiments/buildtime/applications/verify.py --typed \
  --compiler /tmp/kvist-typed --repos "$HOME/Projects"
```

The first check builds both compiler profiles and compares emitted Odin
and diagnostics byte for byte across example programs. Use
`--baseline /path/to/kvist` to compare against a previous compiler.
The field check compares generated keys, ordinary runtime keys and a
constant across same-size edits with preserved timestamps. It compares
source maps and generated Odin against fresh compilations, checks
resource limits and edits both the helper and the struct in a live REPL.
The [application checks](../buildtime/applications/README.md) additionally
require local source snapshots of Kimen, Ro, temporal-sdk-odin and Vev.

## Measuring an edit and an interactive session

Build each CLI with the typed flag alone. Pass one or more binaries to
the [measurement script](measure.py) from the repository root.

```sh
python3 -B experiments/typed-macros/measure.py /tmp/kvist-typed
```

Each compiler uses the same temporary program and a private cache. The
second check changes a literal in the entry file and requires both a
whole-program miss and an import hit. The script reports the import
snapshot size, then invokes the generated encoder from a fresh REPL.
It checks every result, separates the first request and reports the
median of five subsequent requests with different arguments. Use
`--samples N` for longer runs. The controller time includes the frontend, generated source preparation
and the Odin build. These figures overlap. Compare like
builds on an idle machine and vary the order before drawing conclusions.
