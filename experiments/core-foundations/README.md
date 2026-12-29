# Core foundations in Kvist

Which release can this installation use? The [application](app/main.kvist)
reads four candidates. `1.2.3` is eligible, `1.4.0` was withdrawn and
`2.0.0` requires a different major version. The report writes `1.3.5`
with no trailing newline. The selection rules, ordering and presentation
are all Kvist code.

The [second application](#p61-stream-a-release-manifest) prints a list
of distinct releases across multiple pages. Run both from the repository
root with the experimental compiler.

```sh
odin build src/cli/kvist -warnings-as-errors -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:/tmp/kvist-foundations
/tmp/kvist-foundations run experiments/core-foundations/app/main.kvist
/tmp/kvist-foundations run experiments/core-foundations/manifest-app/main.kvist
```

The application imports [ordering](ordering/versions/versions.kvist)
and [printing](printing/version/version.kvist) explicitly. Removing
either import removes that capability, even if other packages know
the protocol. The shared [Version](model/model.kvist) is just three
integers. The adapters have no dependencies on one another.

## P52. Give a calculation a name

The first four macros in the [functions package](functions/functions.kvist)
compose functions and predicates.
Their operands are named, explicitly typed unary functions. Use them
in an unannotated `def`, `def-` or [local binding](local/README.md). Each
expands to an ordinary `fn`. Use the resulting name like any other function.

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

Function generation uses a private signature query. It reads
declarations in this expansion. Earlier expanded functions and explicit
`defn` signatures later in the file are available. It never runs another
macro to discover a result type. The compiler recognizes a top-level
`(def name (fn ...))` as a procedure in extension builds. Both direct
calls and transform callbacks use that procedure's signature. Replacing
a composed function in the REPL regenerates it from retained source.

### Limits of the trial

- Use a typed `fn` for general captures or [save a scalar](runtime/README.md). A
  declaration-only lookup could otherwise choose a global `twice`
  over a local `twice`. P63 supports local compositions of named
  package procedures. Capturing an operand requires a typed `fn`.
- Generic and overloaded functions, default arguments, named multiple
  returns and runtime procedure values need separate rules. The macro
  compares type spellings after package qualification. Alias equivalence
  and conversions can require an explicit typed helper.
- No implicit cleanup is introduced between calls. If `format` returns
  an owned string and `width` borrows it, `(fun.comp width format)`
  fails the lifetime check. Write a function with an explicit local
  binding so the temporary has a cleanup point.
- [Partial application](combinators/README.md#fix-leading-arguments)
  binds literals at package scope and computed scalars in a local `let`.
  Heap closures, truthy payloads and
  zero-argument identities remain open. The [design](../../docs/core-foundations.md) lists those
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
for the conditions on captured arguments.

## P57. One spelling for composition

Import `comp` explicitly to try both uses in the same file. The
[rule library](rules/rules.kvist) and [resolution tests](resolution/main.kvist)
show both named and inline steps. These are experimental packages.

```clojure
(import "../functions" :refer [comp every-pred])
(import "../sequences" :refer [mapcat])

(def score (comp twice add))
(def acceptable? (every-pred positive? small?))
(def flat (mapcat items))
(def scored (comp (filter acceptable?) (map score)))
(def process (comp flat scored))
```

`(score 2)` adds one and then doubles, giving 6. `process` first
expands each batch, then filters and scores its items. `flat` and
`scored` are both symbols, just like `twice` and `add`. The distinction
comes from the declarations visible in the defining package.

- If a named procedure is present, `comp` checks a chain of explicitly
  typed unary procedures. All of them must be valid functions. Mixed
  chains fail. There is no runtime dispatch on function values.
- Otherwise `comp` hands the operands to the transform resolver. Local
  transform names and imported rules are resolved in their lexical
  scopes. Quotes remain data.
- `(mapcat items)` is a step. `(mapcat items batches)` [collects the step](expansion/README.md)
  for a concrete callback. Selectors and overloads use the borrowed
  slice wrapper.
- If a local function or an entry package declaration shadows a referred
  name, use `functions.comp` or `sequences.mapcat` to request the library
  operation explicitly. A new REPL definition of `comp` can run as an
  ordinary function without changing rules already defined in the session.

The macro determines which operation it requests. The compiler resolves
the actual operands. The package cache preserves this distinction when
a consumer has unrelated functions or macros of the same name. Standard
Kvist keeps its existing `comp` for transforms.

## P61. Stream a release manifest

The [manifest library](manifest/manifest.kvist) uses the standard
[multiple callback support](../core-expansion/README.md#capturing-two-local-values)
together with the experimental name resolution, [native key](../native-keys/README.md)
and [named protocol results](results/README.md) trials.

```clojure
(def- active? (complement withdrawn?))
(def- available? (every-pred published? active?))
(def- series (comp major version))
(def- visible (comp (mapcat entries) (filter available?)))
```

The caller selects the major version, decides whether to show patch
numbers and supplies a limit and a writer. One predicate captures the
requested major number. A separate projection captures the display
option. The function accepts both in a single positional call.

```clojure
(let [rule (comp visible (filter include?) (map display)
                 (distinct-by identity) (take limit))]
  (for [v pages :transform rule]
    ...))
```

For the [example input](manifest-app/main.kvist), hiding patches displays
both `1.2.3` and `1.2.4` as `1.2.0`. Deduplication follows projection,
so the second occurrence consumes no quota. Major version 2 and a
withdrawn release are skipped. The exact output has two line feeds.

```text
1.2.0
1.3.0
```

The generated loop borrows each page's entries and keeps a native map
of the versions already displayed. This takes storage proportional to
the number of distinct versions accepted. It releases that map on
completion, quota exhaustion and writer failure. It never flattens the
pages into an intermediate collection. The printer receives the
caller's `io.Writer`, which remains the caller's responsibility.

The three results are complete lines, accepted bytes and the error.
A newline accepted on a failing call still counts. The
[tracked tests](manifest-tests/main.kvist) compare 70 combinations of
write width and failure point against the exact output prefix. They
also check that no write follows the error and no tracked allocation
remains live. These counts make no guarantee about durable storage.

## P62. Use a generic function as a step

The manifest originally declared `(defn- key [v: model.Version] -> model.Version v)`.
The whole version is already the key. We can delete that helper and
refer to `identity` from the [function library](functions/functions.kvist).

```clojure
(defn identity [value: $T] -> T value)
```

The procedure is ordinary Kvist. Calling it on a slice returns a view
of the same storage. Calling it on a Data node preserves that node's
lifetime. To pass it directly to a transform, the experiment binds the
single type parameter from the item reaching that step.

```clojure
(import fun "../functions")

(def unique (distinct-by fun.identity))

(transduce unique + 0 ([]int [2 2 3 5]))  ;; 10
(into Data (mapcat fun.identity) '[[2] [3]])  ;; [2 3]
```

The [tests](identity/main.kvist) run one saved transform with integers,
records and Data. Another function with the same shape doubles its
argument. Its call remains in generated Odin. Direct calls and the
`map`, `distinct-by` and `mapcat` steps share one concrete specialization
for Data. Standard Kvist now accepts `(map identity)` as a step and
`(map identity xs)` as an eager operation. A local generic function
of the same shape also works. Native keys and the wider step
library retain their own experimental boundaries.

Inference covers unconstrained unary procedures of the form `$T -> T`
and [fixed scalar results](combinators/README.md). The incoming item must be a plain value or Data.
For views, use a typed callback and check who owns the backing store.
Composition of ordinary functions still requires concrete signatures.

## P63–P68. Review a batch of messages

The [inbox](inbox/inbox.kvist) reads envelopes containing integer
priorities. One sender may have an old revision of the format. Another
envelope may be hidden. Define the two thresholds once.

```clojure
(defn- at-least? [low: int n: int] -> bool (>= n low))
(def- current? (partial at-least? 3))
(def- urgent? (partial at-least? 8))
(def- one (constantly 1))
```

A [protocol call](results/README.md#p65-carry-a-reference-in-each-data-slot)
returns a payload and a freshly built history alongside two scalar values.
The history is discarded immediately. The accepted payload must still
be usable after the call returns.

```clojure
(defn- priorities [entry: envelope.Envelope] -> Data
  (let [[items revision _ visible?] (lookup.read entry)]
    (if (and visible? (current? revision)) items 'nil)))
```

The summary collects the visible priorities once. [Two projections](combinators/README.md)
then return a count and a flag in native return slots. The quota query
instead expands each envelope just as far as needed.

```clojure
(defn summary [entries: []envelope.Envelope] -> [n: int urgent: bool]
  (let [items (mapcat priorities entries)
        inspect (juxt size needs-review?)]
    (inspect items)))

(defn review-score [entries: []envelope.Envelope threshold: int points: int limit: int] -> int
  (let [qualifies? (partial at-least? threshold)
        award (constantly points)
        rule (comp (mapcat priorities) (map priority)
                   (filter qualifies?) (take limit) (map award))]
    (transduce rule + 0 entries)))

(defn urgent-count [entries: []envelope.Envelope limit: int] -> int
  (review-score entries 8 1 limit))
```

The [tests](inbox-tests/main.kvist) start with `[5 7 5]`, skip a hidden
`[10]` and an old `[9]`, then accept `[8 1 9]`. The summary returns 6
and true. A quota of one reports one urgent item. Raising it to eight
reports both. An empty inbox gives zero and false.

### P69. Choose the threshold and points at runtime

`(review-score entries 7 5 8)` accepts three priorities, 7, 8 and 9,
for a total of 15. A limit of two gives 10. The [local bindings](runtime/README.md)
save the threshold and award once per call. The same transform can
also be consumed twice with fresh state for `take`. The protocol,
input representation and default `urgent-count` interface stay the same.

### P70–P72. Pass results and functions between packages

- The [reader](native-results/README.md) returns a native slice and a
  status. Try the same generic function with a fresh allocation and a
  borrowed input field.
- The [automatic identity check](automatic-identity/README.md) exercises
  the installed library, shadowing, memory, REPL edits and changes
  to an imported callback in a warm cache.
- The [callback examples](callbacks/README.md) pass generic functions,
  selectors and overloads through two library functions. The integration
  verifier also edits the imported implementations without changing their
  size or timestamp.

### P73. Use two capabilities on the same value

The [combined report](combined/README.md) prints the later of two
versions or the preferred release. One generic function uses two
independent adapters. Only the comparison requirement is visible
in the signature.

### P74–P78. Follow a value from its source to its consumer

- [Inspect both requirements](combined/README.md#p74-inspect-both-requirements)
  at one application call, including when a printer is missing.
- [Look up an entry](lookup/README.md) in dense counters or sparse
  inventory. Supply the associated type in a named result.
- [Copy the first N lines](reader-consumer/README.md) from a reader
  that reuses memory or allocates a fresh buffer per pull.
- [Print a lookup result](lookup-output/README.md) and distinguish
  a missing entry from a short write.
- [Derive membership](membership/README.md) and replace the generic
  lookup with a bounds check for dense indices.

### P79–P82. Choose a key, account for each result and inspect the interface

- [Select the lookup method](lookup-keys/README.md) by passing `at` or
  `by-sku` to one generic algorithm.
- [Read a cache entry](lookup-ownership/README.md) with retained headers,
  a borrowed or owned payload and a revision supplied by the adapter.
- [Inspect a generic declaration](requirements/README.md) and compare its
  requirements with the selected lookup and printer at each application call.
- [Pass a method to a plain function](lookup-methods/README.md) when
  each receiver supports only one kind of lookup.

## Verification

```sh
python3 experiments/core-foundations/verify.py
python3 experiments/core-foundations/local/verify.py
python3 experiments/core-foundations/combinators/verify.py
python3 experiments/core-foundations/runtime/verify.py
python3 experiments/core-foundations/expansion/verify.py
python3 experiments/core-foundations/ordering/verify.py
python3 experiments/core-foundations/printing/verify.py
python3 experiments/core-foundations/results/verify.py
python3 experiments/core-foundations/native-results/verify.py
python3 experiments/core-foundations/lookup/verify.py
python3 experiments/core-foundations/lookup-keys/verify.py
python3 experiments/core-foundations/lookup-ownership/verify.py
python3 experiments/core-foundations/requirements/verify.py
python3 experiments/core-foundations/reader-consumer/verify.py
python3 experiments/core-foundations/automatic-identity/verify.py
python3 experiments/native-keys/verify.py
python3 experiments/core-expansion/verify.py
```

Use `--compiler PATH` to reuse an extension build. The `automatic-identity` check also accepts a standard compiler.
The [integration verifier](verify.py) runs tracked debug and optimized
tests, compares flat and package output and checks concrete calls in
generated Odin. It changes a rule's implementation and result type
while preserving size and timestamp, checks warm and uncached compilation,
then restores the rule. A separate same-size edit changes a generic
callback in an imported transform. The cached and cold consumers must
both change their sum from 10 to 0. A failed REPL redefinition must
leave the previous working rule usable. The adapter verifiers inspect the selected calls
and exercise missing and incompatible implementations.
