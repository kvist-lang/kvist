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

In the REPL, an entry file's generator requests are re-expanded against
the current helper definitions and type layouts. A generator declared in
the session can create and replace named functions across submissions.
Changing which argument names a retained function is rejected. Arbitrary
computed names, conditional templates and discovering new requests from
an imported generator typed directly at the prompt remain outside this
rule.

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
operations. The compiler consults a declaration snapshot. A type
produced by another arbitrary macro in the same pass is not guaranteed
to appear in that snapshot. The experiment does not run arbitrary
macro expansions, I/O or user-defined Odin code to compute scalar inputs.

## Integration checks

```sh
python3 -B experiments/typed-macros/compare.py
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
