# Testing

Kvist's test package is a small layer over Odin's `core:testing`. It gives you
Lisp-shaped test declarations, assertion context, table checks, and fixtures
while still using Odin's ordinary test runner underneath.

Import it as:

```clojure
(import t "kvist:test")
```

Run test files with:

```sh
./kvist test path/to/file.kvist
```

## A Small Test

```clojure
(package tests)

(import t "kvist:test")

(t.deftest arithmetic
  (t.is (= (+ 2 2) 4)))
```

`t.deftest` lowers to an Odin `@(test)` proc. Inside the test body, `t` is the
current `^testing.T`.

A string immediately after the test name becomes the generated proc docstring:

```clojure
(t.deftest parses-empty-input
  "Empty input is valid."
  (t.is true))
```

## Assertions

Use `t.is` for assertions:

```clojure
(t.is true)
(t.is (> score 10) "score should clear the bar")
(t.is (= (+ 2 3) 5))
(t.is (not failed?))
```

`t.is` records failures through Odin's testing package and returns the boolean
result from the underlying assertion helper.

Equality forms of shape `(= actual expected)` use value-aware reporting when
possible, so failures can show both sides. Ordinary boolean expressions are
checked as true or false.

When exactly one operand is a numeric literal, the other operand supplies
its type. For an `i64` counter, `(t.is (= 0 allocations))` and
`(t.is (= allocations 0))` both report the counter's value against an
expected zero. A `nil` literal can also appear on either side of a typed
value. For example, `(t.is (= nil p))` and `(t.is (= p nil))` both infer
the type from the pointer `p`. Two expressions are evaluated once each
in source order.

Two `Data` operands use structural equality with or without a message. Each
operand is evaluated once. When one side has type `Data`, the other side
can be a scalar, `nil`, map, vector or set literal. Kvist constructs and
releases temporary collections within the evaluation of the comparison.

```clojure
(t.deftest same-map
  (let [actual: Data {:n 1}]
    (t.is (= actual {:n 1}))
    (t.is (= {:n 1} actual) "same contents")
    (t.is (= 1 (:n actual)))))
```

## Context

Use `t.testing` to add a message around a group of assertions:

```clojure
(t.deftest user-score
  (t.testing "new users"
    (t.is (= 0 initial-score))
    (t.testing "after bonus"
      (t.is (= 10 final-score)))))
```

Nested contexts are joined in failure output. The context is scoped with
`defer`, so it is popped even if the body returns early.

## Table Checks

`t.are` repeats one assertion shape over rows of values:

```clojure
(t.deftest squares
  (t.are [x expected]
    (= (* x x) expected)
    1 1
    2 4
    3 9))
```

The binding vector must be non-empty. The remaining values are consumed in rows
the same size as the binding vector; if the row is incomplete, Kvist reports a
macro expansion error.

## Fixtures

Fixtures affect tests defined later in the same package file.

Use `:once` for setup that should run before the first wrapped test body:

```clojure
(defvar once-ran 0)

(defn once-fixture []
  (set! once-ran (+ once-ran 1)))

(t.use-fixtures :once once-fixture)
```

`:once` fixtures are setup-only. They do not receive a teardown continuation.

Use `:each` for wrappers around every later test:

```clojure
(defn each-fixture [t: ^testing.T, body: fn [t: ^testing.T]]
  ;; Put setup here.
  (body t))

(t.use-fixtures :each each-fixture)
```

Each `:each` fixture receives the current `^testing.T` and a body proc. Call
`(body t)` to run the test body. If the fixture allocates resources, use
ordinary Kvist cleanup patterns such as `defer`.

## Ownership In Tests

Test code is still normal Kvist code. If a helper returns owned memory, clean it
up, usually with `:defer` or `defer`:

```clojure
(import arr "kvist:arr")

(t.deftest generated-values
  (let [xs (arr.range 0 4) :defer]
    (t.is (= (count xs) 4))))
```

The test package does not hide ownership or allocator rules.

For a function using `try`, exercise failure before the first acquisition,
after a successful acquisition, and after the last one. Check the status,
preserved progress and skipped effects. Run with `--track-memory` and
`--ownership-audit` to catch discarded partial results. The
[import example](../experiments/try/imports/main.kvist) fails on save 43
and verifies exactly 42 completed saves.

## Property-Based Tests

The property-based suite is a separate Odin runner under `tests/pbt`. It uses
the [`pbt`](https://github.com/flakstad/pbt) package as a test-only dependency;
neither the Kvist compiler nor programs built with Kvist depend on it.

For local development, place the `pbt` repository next to Kvist as `../pbt`
and run:

```sh
./scripts/test_pbt.sh --text
```

Point `KVIST_PBT_ROOT` at another checkout when needed:

```sh
KVIST_PBT_ROOT=/path/to/pbt ./scripts/test_pbt.sh --text
```

The script caches the Kvist compiler, compiled targets, and PBT runner under
the ignored `tmp/pbt-cache` directory. Cache entries are separated by workspace,
Odin version, and PBT checkout, and each artifact is rebuilt when a source file
or source directory is newer. Set `KVIST_PBT_CACHE_DIR` to move the cache or
`KVIST_PBT_REBUILD=1` to force a complete rebuild. Explicit target environment
variables still bypass the corresponding cached target.

The runner accepts PBT options such as `--property`, `--tag`, `--num-tests`,
`--seed`, `--replay-seed`, and `--replay-choices`. Property suites are local
development tools and are not scheduled or run by CI.

The reader properties generate recursive forms, escaped string and regex
literals, reader sugar, and discarded forms. The same generated model is also
rendered both compactly and with varied whitespace, commas, and comments; both
renderings must produce the same normalized CST. Targeted corruptions exercise
missing, mismatched, and extra delimiters as well as unterminated string and
regex literals, and require bounded reader diagnostics.

The EDN property compiles a small Kvist target and sends generated EDN values
to it over stdin. The target requires structural `read(write(value))` equality
and idempotent canonical output, and the runner checks that a second process
roundtrip produces the same bytes. `scripts/test_pbt.sh` builds this target
automatically; set `KVIST_PBT_EDN_TARGET` to reuse an existing binary.

Three additional EDN properties use a compiled reader target to check inclusive
input/depth/collection/token limits and tag policy against an independent
model, exact positions for malformed generated values and duplicate structural
keys, and bounded termination on arbitrary bytes. The position model decodes
Unicode code points independently from the reader's byte scanning. Invalid
UTF-8 fuzz input is checked for bounded offsets and diagnostics, without a
Unicode column promise.

```sh
./scripts/test_pbt.sh --tag edn --num-tests 1000 --seed 20261020 --text
```

Set `KVIST_PBT_EDN_READER_TARGET` to reuse this target. Deterministic package
edge tests also check CR/LF/CRLF, UTF-8 clipping, duplicate locations, default
depth rejection, partially parsed collection cleanup, error copies after
freeing input, bounded file reading, and diagnostics after freeing file
buffers. Run them with memory tracking:

```sh
./kvist test examples/coverage/packages/package-edge-tests.kvist --track-memory
```

The regular compiler test also invokes this suite with memory tracking.

The Data laws property reconstructs generated recursive values with independent
text and collection storage, reversing map and set order at every level. It
checks equality and hash laws, substitution of equal structural keys, set
uniqueness, and preservation of inputs across immutable updates. Its generator
includes 64-bit integer boundaries, signed zero, subnormals, infinities, and NaN. A
second property constructs floats from arbitrary 64-bit patterns and checks
EDN roundtrips, requiring exact bits except for NaN signs and payloads. A third
property hashes original and canonical EDN inputs in separate processes and
checks that the results agree.
Run all three with:

```sh
./scripts/test_pbt.sh --tag laws --num-tests 1000 --seed 20261020 --text
```

Set `KVIST_PBT_DATA_LAWS_TARGET` to reuse the compiled laws target. Deterministic
regressions for kinds, NaN, structural keys, duplicate construction, insertion
order, and special float roundtrips also run in the package edge suite through
the regular compiler tests. Hash regressions cover visible collection slices,
NaN payloads, a known full 64-bit collision between unequal values, and zero
allocations under a tracking allocator. The contract is documented in
[Data](data.md#value-contract).

Ordered map index tests exercise the 31/32-entry boundary, rebuilding and
shrinking after immutable updates, no-op backing reuse, full hash collisions,
all key kinds, present nil, unordered equality, duplicate construction, EDN
and builder paths, quoted backing, and partial views of indexed nodes. Memory
tracking checks index release even when the active allocator differs from the
node's allocator. The REPL checkpoint integration test checks that index
allocations survive binding/result retention and can be used in a later
generation.

#### Reader Ownership Findings

Reader work exposed a managed-alias bug: the ownership IR treated `copy value`
as a move while emission retained/cloned it. The original reference then had
no cleanup. Managed alias events now use copy semantics. The package edge test
`edn-errors-own-their-excerpts` checks this through an imported error struct
with nested Data storage and borrowed string fields; memory tracking must be
clean for both the original and its copy.

The earlier guarded `os.open`/explicit deferred `os.close` reproduction now
compiles after the cleanup-verifier changes. It is no longer a known compiler
rejection. A focused runtime regression for those native file exits would
still improve coverage; the reader currently uses the existing inferred close
contract.

Multiple reader results now remain independent of a deferred input buffer:

```clojure
(defn read-buffer [] -> [value: Data, error: edn.Read-Error, ok: bool]
  (let [bytes ([dynamic]byte [49]) :defer]
    (edn.try-read (string bytes[:]))))
```

The compiler follows each result through named procedures, local aliases and
native aggregate constructors. Ownership alone is insufficient: an aggregate
can own Data and still borrow a string from the input. Negative regressions
cover such mixed results, aliases and field assignments. Unknown calls,
borrowed native container elements and analysis bounds preserve the existing
conservative escape checks. Pointer field and string-index type inference
keep byte reads from becoming spurious buffer dependencies.

The file reader now uses ordinary deferred cleanup without the former explicit
buffer deletion workaround. Memory-tracked runtime tests verify successful
Data and duplicate-key diagnostics after the source bytes have been freed.

#### Data Expression Regressions

Builtin `get` and Data map invocation give key and fallback expressions their
Data context before temporary hoisting. Regression tests cover inline and
bound map/set/vector/list keys, quoted forms, computed scalar keys, native
text keys, and owned fallback collections. In particular, these both address
the same key:

```clojure
(let [value: Data {{:a 1} :found}]
  (get value {:a 1})
  (get value '{:a 1}))
```

Previously bare map keys were hoisted as `map[keyword]int`, causing a native
type error, while quoted inline keys became `(quote {:a 1})` Data lists and
missed. Key emission now evaluates the expression before lifting it. Native
text lifts are owned temporaries, including in loop conditions; a regression
changes a native string key inside a loop and verifies that it is reevaluated
and freed on each condition evaluation.

Data-contextual arithmetic now evaluates native operands before boxing its
result. `(data.assoc value index (+ index 100))` no longer attempts to add Data
operands. Coverage includes top-level and local Data initializers, arithmetic,
comparisons, and association arguments. Numeric operator contexts for native
aliases, distinct types, and generic parameters retain their existing rules.

A real Vev compile exposed reentrant ownership inference for recursive native
text-returning procedures. A minimal reproducer is:

```clojure
(defn recursive-text [remaining: int] -> string
  (if (= remaining 0)
    "done"
    (let [value (recursive-text (- remaining 1))]
      value)))
```

Expected: compile the recursive procedure. Previously, allocation inference
asked for aggregate result fields, which recomputed the whole return contract
and restarted inference without carrying its recursion depth. This exhausted
the stack even with a larger process stack. Aggregate field discovery now
reads the declaration's existing field facts directly, preserving those facts
without reentering return-flow inference. The compiler regression
`recursive_native_text_ownership_inference_terminates` covers this path.

Vev also exercises a native set with an early return before explicit
`(defer (delete seen))`. The cleanup verifier used to reject the whole
procedure whenever any defer coexisted with a cleanup obligation on another
exit. It now checks each exit against its dataflow fact. Registering a direct
`defer delete` also clears the automatic cleanup owner flag at registration,
so the early return keeps automatic cleanup and later exits avoid double
freeing. The graph tests check both exits and reject a stale cleanup plan;
`cleanup-verification-respects-defer-registration` runs both return paths
with allocated native set storage under memory tracking.

Returned Data literals copy native text before deferred cleanup:

```clojure
(defn card [index: int] -> Data
  (let [label (fmt.aprintf "Contact %d" index) :defer]
    [:span label]))
```

Previously the compiler rejected this as depending on `label`. Escape analysis
now recognizes the owning conversion for contextual Data vector/map/set
literals. Runtime regressions cover copied text in nested vectors and sets
after the source string is freed. Native aggregate returns, including a native
struct named `Data`, still reject references to deferred text. Direct native
string returns also reject returning the freed binding; strings are no longer
classified as scalar values exempt from this check. Known independent native
text allocations, such as `fmt.aprintf` and `strings.concatenate`, remain
accepted and have memory-tracked return tests. `fmt.tprintf` also constructs
independent text in the caller's temporary allocator; its existing temporary
lifetime remains unchanged. `strings.replace`
does not qualify: it can return its input with `was_allocation=false`.

Nested Data lookups preserve their receiver type during owned temporary
hoisting:

```clojure
(let [rows: Data [{:name "Ada"}]]
  (data.string (get (data.nth rows 0) :name)))
```

Previously the emitted Odin indexed Data as a native map. Hoisted temporaries
now register their emitted types in a scoped local type environment before
the enclosing call is emitted. Compiler regressions cover builtin and helper
receivers; runtime tests cover `data.nth`, `data.item-at`, and multiple nested
lookups. The consumer probe uses these expressions without intermediate type
annotations or explicit text-copy calls.

#### Native Aggregate Handoffs Found Through Vev

The consumer probe exposed three independent ways to lose ownership of native
container fields. These are compiler lifetime bugs, rather than a Data map
index or EDN representation issue.

A helper can return a shallow struct alias inside another struct:

```clojure
(defstruct Projection [values: [dynamic]int])
(defstruct Envelope [projection: Projection, marker: Data])
(defn forward [projection: Projection] -> Projection
  (let [out projection] out))
(defn prepare [] -> Envelope
  (let [projection (Projection :values (make [dynamic]int 1))]
    (Envelope :projection (forward projection) :marker {:ready true})))
```

Expected: the recipient owns `values`. Previously a projected native field
had a cleanup place but its root struct had none, so call lowering overlooked
the transfer and freed `projection.values` when `prepare` returned. The
recipient's later cleanup reported a bad free. Transfers now include those
projected places for positional and named helper arguments. Parameters already
classified as consumed keep their existing cleanup events.

A partial destructor can also forward a struct or nested field through several
helpers. Cleanup analysis now follows those calls, including a native array
passed directly to a consuming helper, and removes automatic cleanup only for
the affected field. Local shadowing does not consume the outer parameter.
Conditional cleanup still emits the path-dependent cleanup warning. Recursive
analysis carries a bounded depth across calls and memoizes each field query;
the cache includes depth and is discarded before lifetime inference can
change declaration facts. Each query has its own temporary allocation scope
after emitter indexes are initialized; intermediate parsing and lookup
allocations are reclaimed without retaining them until compilation finishes.

Native result ownership records precise leaf paths. For a `Page` containing a
`Result` with borrowed `error: string` and owned `rows: [dynamic]int`, caller
cleanup deletes `page.result.rows` and leaves `page.result.error` borrowed.
Wrapping the result in additional structs, forwarding it through helpers, or
using a partial destructor preserves that distinction. Symbol output includes
`result-leaf-owned=result.rows`; package interface fingerprints include the
leaf paths and types so dependent cached code is invalidated when they change.

Returning an adopting helper call first evaluates its result, then disables
the former local owner's cleanup. This also covers nested native constructors
and complete slice views (`(slice buffer 0)`). Interior slices do not inherit
the allocation's deletion duty. The tracked transfer suite exercises live
buffers, borrowed literals and caller-owned text, explicit failure cleanup,
and both direct and nested helper returns.

Conditional native factories can infer consumption through a local aggregate:
one branch returns it and another destroys its container field. Boolean
constructor discriminators specialize conditional cleanup only when field
mutation analysis proves them stable, including through known pointer calls.
Changing the discriminator, replacing the source descriptor, or forwarding
an unknown pointer blocks the proof. Data and managed containers retain their
existing rules. Vev's owned-datom stream factory now uses this inference
instead of clearing the old array descriptor manually. The reduced runtime
case previously reported two bad frees; both success and failure paths now
pass memory tracking. More complex aliasing and unknown mutation remain
conservative.

Finally, `(set! holder^.projection projection)` transfers native container
fields into the holder. Previously only a root ownership place was moved;
field-only owners remained scheduled for cleanup. Assignment now transfers
projected places, connects tracked destination fields when available, and
clears an active source owner flag after assignment. This also covers a branch
where a value is stored only on some paths: other paths keep their cleanup.

AddressSanitizer also found a consuming Data overload whose caller still
released its owned argument. The overload group included a nonconsuming native
struct alternative with the same arity. Ownership inference used to include
that incompatible alternative when deciding whether the call transferred its
argument. It now excludes candidates whose concrete native parameter cannot
accept an argument already known to be Data. Unknown/generic and union types
stay conservative. Runtime regressions cover an owned temporary, an owned
local, and the unaffected native struct/integer overloads.

`compiler_aggregate_handoff_test.odin` checks helper result transfer, partial
cleanup through wrappers, recursion termination, and conditional diagnostics.
The added `ownership-transfer-tests.kvist` cases execute positional, named,
conditional, nested, shadowed, consuming, reading, and assignment paths with
memory tracking. In the real Vev probe, AddressSanitizer traced a dangling
shared snapshot to local cleanup after storing `next-snapshot` in the
connection. The probe's query and pull phases exercise that boundary together
with the smaller regressions.

Typed boundary tests also check readable nested/root/enum diagnostics,
independently owned diagnostic text, copied errors after freeing input, and
missing/defaulted/unknown-field behavior, with memory tracking enabled.

The stateful Data map property generates shrinkable command sequences over a
64-key independent Odin model, with initial sizes biased around 31/32 entries.
After every `assoc`, `dissoc`, or `lookup`, a
compiled Kvist target reports all modeled key slots. The property checks the
complete resulting state, input immutability, and an internal EDN roundtrip.
The script builds this target automatically; set `KVIST_PBT_DATA_MAP_TARGET`
to reuse an existing binary.

A second stateful Data property models two-level maps and checks sequences of
`assoc-in`, `update-in`, `get-in`, and `dissoc-in`. It covers both existing and
missing paths, including creation of intermediate maps, preservation of empty
parent maps, and sibling retention after deletion. It checks parent shape, the
queried value, the complete nested state, and input immutability after every
command. Set
`KVIST_PBT_DATA_NESTED_TARGET` to reuse its compiled target.

The stateful sequence property switches between vector and list Data while
checking `conj`, `append`, indexed `assoc`, `pop`, `nth`, `peek`, `list`, and `vec`
against an independent bounded sequence model. It covers valid vector updates,
out-of-range reads, empty peeks, and the different list/vector stack ends. Set
`KVIST_PBT_DATA_SEQUENCE_TARGET` to reuse its compiled target.

The native set property generates duplicate-rich integer inputs and compares
`kvist:set` with a finite-domain bitmask model. It checks pure and mutating
union, intersection, difference, add, and remove operations, plus subset,
superset, disjointness, membership, cardinality, and input immutability. Set
`KVIST_PBT_SET_TARGET` to reuse its compiled target.

The Data transform property compares eager sequence helpers with an independent
bounded model. It checks mapping, indexed mapping, filtering, take/drop,
remove/keep, indexed keep, mapcat, split-at, reverse, interleave, rest/butlast,
distinct and distinct-by, membership, interpose, take-nth, and concat. It also
checks `into` ordering for vectors and lists, duplicate elimination for sets,
and the identities `concat(split-at(n, xs)) = xs` and
`reverse(reverse(xs)) = xs`. Generated counts cover negative and oversized
values, while callback keys exercise collisions and negative remainders. Set
`KVIST_PBT_DATA_TRANSFORM_TARGET` to reuse its compiled target.

The native map property compares `kvist:map` with a finite-domain reference
model. It checks pure and mutating assoc, dissoc, and merge operations, lookup
and defaults, membership, keys and value projections, zip truncation, duplicate
keys, cardinality, and input immutability. Map iteration order is deliberately
excluded from the model. Set `KVIST_PBT_MAP_TARGET` to reuse its compiled
target.

The Data aggregate property checks left-to-right reduction, frequencies,
count-by, group-by, index-by, and reduce-kv against an independent model.
Generated modulo keys include negative values; groups must preserve input
order, index-by must retain the last item, and frequency maps must reduce back
to the original count and sum. Set `KVIST_PBT_DATA_AGGREGATE_TARGET` to reuse
its compiled target.

The Data scan property checks first-match search, indexed search, min/max by
key, boolean scans, take/drop-while, stable sorting, fixed partitions,
partition-all, and partition-by against an independent model. Generated inputs
include observable equal sort keys, missing searches, non-positive partition
sizes, and incomplete trailing partitions. Set `KVIST_PBT_DATA_SCAN_TARGET` to
reuse its compiled target.

The Data map transform property checks select-keys, merge and merge-with,
key/value/entry callbacks, entry filtering, and into against a finite-domain
model. Generated inputs force transformed-key and source-entry collisions. It
also reconstructs maps through both entries and paired key/value projections.
Set `KVIST_PBT_DATA_MAP_TRANSFORM_TARGET` to reuse its compiled target.

The stateful Data set property checks `conj`, `append`, membership, cardinality,
and set-to-vector/list-to-set conversions against a finite-domain bitmask
model. Every command also verifies input immutability and an EDN roundtrip;
duplicate insertions must leave the set unchanged. Set
`KVIST_PBT_DATA_SET_TARGET` to reuse its compiled target.

The Data accessor property generates every runtime Data kind with shallow,
shrinkable payloads. It checks the one-hot type predicates, kind keywords,
primitive accessor roundtrips, describe metadata, collection boundary
accessors, map entry access, tagged payloads, and success/error metadata from
the primitive decoders. Set `KVIST_PBT_DATA_ACCESS_TARGET` to reuse its
compiled target.

The typed decode property generates valid nested configuration documents and
targeted single corruptions across required fields, enums, nested structs, and
typed dynamic arrays. `data.decode` and `data.validate` must agree, failures
must report the modeled path/kinds/enum metadata, and successful native values
must match independent summaries of the generated input. Set
`KVIST_PBT_TYPED_DECODE_TARGET` to reuse its compiled target.

Compiler-semantics properties live in a separate slow runner because every
case invokes the Kvist compiler and Odin toolchain. Run its default 25 cases per
property with:

```sh
./scripts/test_pbt_compiler.sh --text
```

The generators build bounded integer, floating-point, boolean, escaped-string,
native-array, map, set, struct, enum, and tagged-union expressions containing
arithmetic, comparisons, logical operators, string transforms, literals,
selectors, casts, indexing, lookup, membership, slicing, destructuring, field
access, type-payload cases, value updates, mutation, `if`, typed-result `let`,
function calls, anonymous functions and captures, pointers and aliasing,
multi-return bindings and guards, `cond`, `case`, `for`, `while`, `break`,
`continue`, `defer`, structural Data patterns and destructuring, and `->`.
Pointer cases include dereferenced locals captured by the procedure literals
used to lower typed block expressions.
The core-macro cases additionally cover `->>`, `cond->`, `as->`, `doto`,
`when-let`, `if-let`, `when-ok`, and `if-ok`, including single evaluation and
short-circuiting across chained value/boolean and value/error bindings.
Call-resolution cases combine positional, reordered named, mixed, and defaulted
arguments with generic specialization and global, generic, and local overload
selection.
Dedicated cases verify that `and` and `or` short-circuit before an unsafe
division. Each program is compiled and executed, and its output is compared
with an independent Odin model. The runner supports the same replay and count
options as the main suite; set `KVIST_PBT_COMPILER` or
`KVIST_PBT_COMPILER_EXPRESSION_SOURCE` to override
its cached compiler or integer/boolean source fixture. Set
`KVIST_PBT_COMPILER_STRING_SOURCE` to override the separate string fixture;
this keeps the `kvist:str` package cost out of non-string compiler cases.
The script retries the known transient Odin `Queue($T=string)` type-check
assertion for at most 32 total attempts. Other compiler failures are not
retried, and the assertion remains an error if all 32 attempts fail. Compiler
cases have a 120-second outer process timeout so the bounded retry sequence can
finish before PBT classifies it as a timeout.

The compiler runner also generates invalid expressions directly against the
frontend library. It covers invalid arities, missing `case` defaults, mismatched
branch types, non-assignable mutation targets, removed forms, and statements in
expression position. Every rejection must retain its diagnostic category and
an in-bounds span attributed to the generated eval source.

Ownership-specific compiler properties generate one- to four-level aggregate
chains with both named and positional struct constructors. They verify that an
owned string leaf is transferred through every intermediate aggregate without
retaining automatic cleanup. A second property generates returned structs made
only from booleans, enums, and integers across early-return, mutation, and
branch-result shapes, and requires both compiler warnings and `kvist lifetimes`
to remain free of ownership uncertainty. Additional properties vary three to
five owned leaves across direct returns, fixed and dynamic arrays, consuming
calls, and outer structs; exercise conditional construction, conditional
storage, and loop storage; and require definite KVO003 diagnostics when leaf,
aggregate, fixed-array, or consuming-call aliases are transferred twice. They
also vary conditional procedure results and explicit aggregate aliases, staged
and direct struct or scalar union payloads, and direct or conditional owned
field expressions across nested constructors and procedure returns; these must
select exactly one cleanup owner and diagnose field replacement with definite
KVO004. Run only these fast frontend checks with:

```sh
./scripts/test_pbt_compiler.sh --tag ownership --num-tests 50 --text
```

Property suites are intentionally run locally rather than in CI. The
deterministic CI suite runs the following runtime suites with
`--track-memory --ownership-audit`:

- `ownership-transfer-tests.kvist`: native ownership, control flow and managed callbacks.
- `ownership-data-matrix-tests.kvist`: Data and struct returns, procedure aliases,
  generic accumulators, assignment, ignored results and a borrowed loop
  item shadowing a managed local.
- `ownership-data-api-tests.kvist`: dynamic payloads through Data collection APIs,
  captured callbacks and decoding.
- `ownership-data-edge-tests.kvist`: keyword/default/type arguments, short-circuit
  conditions, loop iterations, early returns, local slices borrowing Data
  bindings and partial decoding failures.
- `ownership-overload-tests.kvist` checks native and Data results, argument
  capture, local name precedence and qualified calls to the separate package
  defining the `map`, `filter` and `reduce` overloads.
- `ownership-range-tests.kvist` checks materialization, aliasing, explicit
  cleanup and return from a wrapper.
- `transform-exit-tests.kvist` checks logical exits, pull counts, iterator
  disposal, output capacity and loop variable capture.

These files are in `examples/coverage/packages`. Memory tracking requires every
test to finish with no outstanding allocations and no invalid frees. CI runs
when the workflow is dispatched.

## Inferred boolean guards in scoped conditions

`and` and `or` produce `bool`, including when their result is bound without a
type annotation. A later condition with owned Data temporaries uses a generated
procedure scope for cleanup and must capture that boolean local:

```clojure
(defn accepts [enabled: bool, value: Data] -> bool
  (let [allowed (and enabled (data.vector? value))]
    (if (and allowed (data.int? (data.nth value 0))) true false)))
```

The compiler previously omitted `allowed` from that scope's parameters, causing
an undeclared-name error in generated Odin. Type inference now records the
boolean result. Compiler regressions cover both operators; tracked runtime
cases check accepted and rejected values, short-circuiting before an invalid
lookup, and cleanup of the temporary Data result.

## Explicit native aggregate returns

A returned native aggregate moves the fields still owned on that return's
control-flow path. Pointer use before the return, or explicit cleanup on a
different branch, must not cause those fields to be deleted before returning:

```clojure
(defn prepare [valid: bool] -> [result: Stream, ok: bool]
  (let [stream (Stream :items ([dynamic]int [7]))
        loaded (load! (addr stream) valid)]
    (if loaded
      (return stream true)
      (do (delete stream.items) (return (Stream) false)))))
```

Previously a whole-body transfer proof failed for this pattern, and the
successful return freed the buffer before its recipient could use it. Explicit
returns now record moves for the active field owners in the ownership CFG.
Compiler and tracked runtime regressions cover both branches. This does not
infer a consuming contract for an opaque foreign helper or prove ownership
through arbitrary conditional DB builders.

A single return expression may itself produce several values. If local
cleanup remains, the emitter materializes each result slot, runs that cleanup,
and forwards all slots. A regression covers a native aggregate returned early
on one path and copied by a multi-result helper on the other path.

## Compiler worker stack regression

The macro evaluator's large recursive frame previously overflowed the ordinary
8,176 KiB stack on the measured macOS host. Builtin evaluation now uses separate
operation handlers. All 86 macro tests pass with AddressSanitizer and four
workers at the ordinary stack size; the full 1,024-test suite also passes with
four workers and no stack override:

```sh
odin test tests -define:ODIN_TEST_THREADS=4
```

Use distinct `-out:` paths if running independent Odin test processes at the
same time, since their default output binary is shared. A binary outside the
repository root also needs `KVIST_ROOT` set to this checkout's `src/kvist`.
See the [follow-up measurements](../benchmarks/data-boundary-followup-2026-10-29.md)
for the root cause, validation and consumer ownership results.

## Examples

- [examples/packages/testing.kvist](../examples/packages/testing.kvist) - small
  package tour
- [examples/coverage/packages/test-package-tests.kvist](../examples/coverage/packages/test-package-tests.kvist) -
  fixtures, contexts, and table assertions
- [examples/coverage/packages/builtin-package-tests.kvist](../examples/coverage/packages/builtin-package-tests.kvist) -
  broader package tests using `kvist:test`
