# Core foundations in one application

Which release can this installation use? The [application](app/main.kvist)
reads four candidates. `1.2.3` is eligible, `1.4.0` was withdrawn and
`2.0.0` requires a different major version. The report writes `1.3.5`
with no trailing newline. The selection rules, ordering and presentation
are all Kvist code.

From the repository root, run the example with the experimental compiler.

```sh
odin build src/cli/kvist -warnings-as-errors -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:/tmp/kvist-foundations
/tmp/kvist-foundations run experiments/core-foundations/app/main.kvist
```

The application imports [ordering](ordering/versions/versions.kvist)
and [printing](printing/version/version.kvist) explicitly. Removing
either import removes that capability, even if other packages know
the protocol. The shared [Version](model/model.kvist) is just three
integers. The adapters have no dependencies on one another.

## P52. Give a calculation a name

The [functions package](functions/functions.kvist) provides four macros.
Their operands are named, explicitly typed unary functions. Use them
in an unannotated top-level `def` or `def-`. Each definition expands
to an ordinary `fn`. Use the resulting name like any other function.

```clojure
(import fun "../functions")

(defn add [x: int] -> int (+ x 1))
(defn twice [x: int] -> int (* 2 x))
(def together (fun.comp twice add))
```

| Expression | Result |
|---|---|
| `(together 2)` | `6` |
| `(map together ([]int [1 2 3]))` | A native result with elements `4 6 8` |
| `(transduce (map together) + 0 ([]int [1 2 3]))` | `18` |
| `(transduce (comp (map twice) (map add)) + 0 ([]int [1 2 3]))` | `15` |

`fun.comp` nests calls from right to left. A transform passes each
accepted item through steps from left to right. Both can be given a
name with `def`. Qualifying the function macro lets the two uses
coexist with ordinary user-defined functions named `comp`.

For a shorter predicate vocabulary, import the three distinct names
with `:refer` and keep the two composition orders explicit. The
following example assumes `open?`, `valid?`, `twice` and `add` are
ordinary functions declared in the package.

```clojure
(import "../functions" :refer [every-pred some-fn complement])
(import fun "../functions")

(def selected? (every-pred open? valid?))
(def otherwise? (complement selected?))
(def either? (some-fn selected? otherwise?))
(def score (fun.comp twice add))
(def score-valid (comp (filter selected?) (map score)))
```

| Call | Contract |
|---|---|
| `(fun.comp f g h)` | Apply `h`, then `g`, then `f`. Adjacent result and input type names must agree. |
| `(fun.every-pred p q)` | Evaluate `p` first. Stop at the first false result. |
| `(fun.some-fn p q)` | Evaluate `p` first. Stop at the first true result. The result is boolean. |
| `(fun.complement p)` | Negate one boolean predicate. |

All four require at least one function. Each call evaluates its input
once. Predicates must accept the same type and return `bool`. A single
function passed to `fun.comp` still produces a typed wrapper. The
[composition tests](composition/main.kvist) record evaluation order and
verify short-circuiting with observable effects.

The only new macro operation is a private signature query. It reads
declarations in this expansion. Earlier expanded functions and explicit
`defn` signatures later in the file are available. It never runs another
macro to discover a result type. The compiler recognizes a top-level
`(def name (fn ...))` as a procedure in extension builds. Both direct
calls and transform callbacks use that procedure's signature. Replacing
a composed function in the REPL regenerates it from retained source.

### Limits of the trial

- Keep a local calculation as a typed `fn` when it needs captures. A
  declaration-only lookup could otherwise choose a global `twice`
  over a local `twice`. The compiler rejects a local `fun.comp`.
- Generic and overloaded functions, default arguments, named multiple
  returns and runtime procedure values need separate rules. The macro
  compares type spellings after package qualification. Alias equivalence
  and conversions can require an explicit typed helper.
- No implicit cleanup is introduced between calls. If `format` returns
  an owned string and `width` borrows it, `(fun.comp width format)`
  fails the lifetime check. Write a function with an explicit local
  binding so the temporary has a cleanup point.
- Keep `fun.comp` qualified. The trial makes no promise about heap
  closures, partial application, truthy payloads or zero-argument
  identities. The [design](../../docs/core-foundations.md) lists those
  decisions separately.

## P53–P56. Select and print one result

The [release library](releases/releases.kvist) composes domain functions
and then builds a transform from the result.

```clojure
(def- available? (fun.complement withdrawn?))
(def- compatible? (fun.comp supported? version))
(def eligible? (fun.every-pred published? available? compatible?))
(def- candidates (comp (filter eligible?) (map version)))

(defn- prefer [best: Choice v: model.Version] -> Choice
  (Choice true (if best.found (ops.later best.version v) v)))

(defn latest [xs: []Candidate] -> Choice
  (transduce candidates prefer (zero Choice) xs))
```

The first accepted value seeds the comparison. `found` distinguishes an
empty selection from any possible version. [Comparable](ordering/README.md)
orders versions lexicographically and keeps the first value on a tie.
[Printable](printing/README.md) writes the selected version directly to
the caller's writer. The protocol implementation is selected at compile
time. The destination still uses Odin's `io.Writer` procedure pointer.

| Outcome | `found` | `status.written` | `status.err` |
|---|---|---|---|
| No eligible release | false | 0 | `.None`, no write attempted |
| Wrote `1.3.5` | true | 5 | `.None` |
| Destination closed after `1.3` | true | 3 | `.Closed` |

The [integration tests](tests/main.kvist) also pass a projection
through [collect.expand](../core-expansion/README.md) to flatten pages.
That optional step allocates a result. The report on an existing slice
uses one traversal. With a caller-backed string builder the allocator
test measures zero allocations through `context.allocator` during
selection and printing. Other writers can allocate.

The compiler can forward a static parameter directly to `(mapcat f)`.
The wrapper requires a borrowed slice. A known allocating callback is
rejected even through a chain of helpers. Use the function directly
in `mapcat` when the step should clean up temporary storage. Native
foreign functions with unknown ownership still require caller judgment.
See the [standard examples](../../docs/transforms.md#forward-a-function-into-a-step)
for the current capture limit.

## Verification

```sh
python3 experiments/core-foundations/verify.py
python3 experiments/core-foundations/ordering/verify.py
python3 experiments/core-foundations/printing/verify.py
python3 experiments/core-expansion/verify.py
```

Each verifier accepts `--compiler PATH` for an existing extension build.
The [integration verifier](verify.py) runs tracked debug and optimized
tests, compares flat and package output and checks concrete calls in
generated Odin. It changes a rule's implementation and result type
while preserving size and timestamp, checks warm and uncached compilation,
then restores the rule. A failed REPL redefinition must leave the previous
working rule usable. The adapter verifiers inspect the selected calls
and exercise missing and incompatible implementations.
