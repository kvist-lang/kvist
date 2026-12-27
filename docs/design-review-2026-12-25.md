# Kvist language and compiler review · 25 December 2026

**Discussion draft against `0142e82e`.** The 56 original proposals retain
stable numbers. Decisions are recorded as the discussion progresses. Priority, scope,
syntax and compatibility policy remain open. The separate [Odin track](#odin-10-readiness)
records the follow-up request to prepare for Odin 1.0.

Kvist's distinctive combination is a statically typed native Lisp with
immutable data, source macros and interactive development. The largest
opportunity is to make the compiler understand binding identity, types,
control flow and ownership early enough that every execution path can use
the same answers. Start with the cases where apparently valid programs
silently produce the wrong result.

[Reproductions](#reproductions-and-observations) ·
[Compiler](#compiler-architecture) · [Language](#language-design) ·
[Ownership](#ownership-and-costs) · [Data](#data-and-performance) ·
[Tools](#developer-tools) · [Tests](#testing-and-delivery) ·
[Priorities](#suggested-order) · [Direction](#direction-and-open-decisions)

## Evidence and limits

The review covered the language guides, compiler, CLI, shipped packages,
tests, workflows and existing consumer benchmarks. A freshly built CLI used
Odin `dev-2026-09:a2fb372b7` on macOS. The review used temporary programs,
generated Odin and isolated caches. It did not change the implementation.

The four-worker run of `odin test tests` in a clean archive of the revision
finished with 1,026 passes and one interrupted test. The reviewer terminated
the child of `compile_source_package_imports_mixed_kvist_and_odin_directory`
after roughly three minutes. A sample showed path resolution in
`realpath` and `getcwd`. The isolated test passed in 4.57 seconds with a
fresh temporary root and the binary in the repository copy. This does not
establish the cause of the slowdown. A first isolated invocation placed the
binary outside the package discovery tree and failed to resolve `kvist:core`.
No full cross-platform, sanitizer or consumer rerun was performed for this review.

## Reproductions and observations

Run each complete example in its own directory with `kvist run main.kvist`.
Use `--generated` with a path outside that directory to inspect Odin.
When placing the CLI outside the checkout, set `KVIST_ROOT` to the absolute
path of `src/kvist`. Entries 6 and 8 include proposed semantic choices.
Entry 10 records an analysis gap. The remaining observations reproduce
output, compilation or resource usage directly.

### 1. Generated bindings capture user names

**Critical.** This prints `1 1`. The expected output is `42 1`.

```clojure
(defn main []
  (let [kvist-item 42
        xs ([]int [1 2])]
    (for [x xs :transform (take 1)]
      (println kvist-item x))))
```

The [transform emitter](../src/odin/kvist/emit_transforms.odin) uses
`for kvist_item in xs`. The generated loop variable hides the outer
`kvist_item`. Allocate all temporary names centrally against the visible
and generated name sets. Cover nested transforms and inline callbacks.

### 2. Distinct source names collapse to one Odin name

**Critical.** This prints `2 2` where the two source bindings suggest `1 2`.

```clojure
(defn f [user-id: int, yes: bool]
  (when yes
    (let [user_id 2]
      (println user-id user_id))))

(defn main [] (f 1 true))
```

[Name mapping](../src/odin/kvist/reader.odin#L905) also maps `active?` and
`active_p`, or `save!` and `save_bang`, to identical spellings. Two bindings
in one scope can instead trigger a late Odin redeclaration error. Diagnose
both declarations while a collision is ambiguous. Resolve locals by identity
(12), preserve existing external names for Odin callers and diagnose public
ABI collisions before emission.

### 3. Early exit stops only the inner mapcat loop

**Critical.** The flattened values are 1, 2, 2, 3, 3, 4. The first positive
value should terminate the reduction with 1. The program returns 6 and the
second loop prints 1, 2, 3 instead of just 1.

```clojure
(defn pair [x: int] -> [2]int
  ([2]int [x (+ x 1)]))

(defn main []
  (let [xs ([]int [1 2 3])]
    (println
      (transduce (mapcat pair)
        (fn [sum: int, x: int] -> int
          (if (> x 0) (reduced (+ sum x)) sum))
        0 xs))
    (for [x xs :transform (mapcat pair)]
      (println x)
      (break))))
```

[Reduced branches](../src/odin/kvist/emit_transforms.odin#L1023) emit an
unqualified Odin `break`. Track the logical consumer's exit across generated
loops. Preserve breaks inside user-written nested loops, release intermediate
values and dispose iterators exactly once. This also enables `take` and
`take-while` after `mapcat`, currently rejected explicitly.

### 4. Macro file inputs are missing from cache validation

**Critical.** Save the following as `main.kvist`.

```clojure
(defmacro def-template []
  (let [text (read-file "template.html")]
    `(def template: string ~text)))

(def-template)
(defn main [] (println template))
```

Run in a new directory with two fresh cache paths.

```sh
export KVIST_CACHE_DIR="$(mktemp -d)"
printf hello > template.html
kvist run main.kvist --explain-cache
printf 'world!' > template.html
kvist run main.kvist --explain-cache
KVIST_CACHE_DIR="$(mktemp -d)" kvist run main.kvist --explain-cache
```

Observed output was `hello`, `hello`, `world!`. The warm package graph hit
listed only the Kvist input. Record every resolved file read during expansion
in the [macro evaluator](../src/odin/kvist/macro_eval_builtins.odin#L486).
Validate those dependencies before reusing either the
[package graph](../src/cli/kvist/cache.odin#L765) or intermediate artifacts.
Include edits, deletion, imported macros and changes in the set of files read.

The [macro guide](macros.md#compile-time-files) uses `kvist.read-file`.
That example emitted an undeclared Odin `read_file`. The unqualified helper
works and the [alias test](../tests/compiler_macro_eval_test.odin#L754)
explicitly excludes the qualified spelling. Align the guide and test.

### 5. Unicode identifiers produce invalid UTF-8

**High.** This example fails in Odin after Kvist emits a single byte
`F8` for `ø`. The equivalent hand-written Odin program prints 3.

```clojure
(defn øk [beløp: int] -> int (+ beløp 1))
(defn main [] (println (øk 2)))
```

[map_name](../src/odin/kvist/reader.odin#L905) counts runes as single bytes
and casts each ordinary rune to `byte`. Preserve UTF-8 while replacing ASCII
punctuation. Exercise public names, locals, editor lookups and diagnostics.

### 6. Take can keep pulling after the quota is met

**High.** The following callbacks make evaluation visible.

```clojure
(defn visit [x: int] -> int (println "visit" x) x)
(defn first-only? [x: int] -> bool (println "test" x) (= x 1))
(defn main []
  (let [xs ([]int [1 2 3 4])]
    (println (transduce (comp (map visit) (take 0)) + 0 xs))
    (println (transduce (comp (map visit) (take 1)) + 0 xs))
    (println (transduce (comp (filter first-only?) (take 1)) + 0 xs))))
```

| Pipeline | Observed callback calls | Proposed guarantee |
|---|---:|---:|
| map, take 0 | 1 | 0 |
| map, take 1 | 2 | 1 |
| filter accepting only the first item, take 1 | 4 | 1 |

The [quota check](../src/odin/kvist/emit_transforms.odin#L817) runs when
another item reaches the step. Stop pulling as soon as the last admitted
item finishes downstream processing, even if a later filter rejects it.
Specify source initialization, callback order and disposal separately.
This matters for effectful iterators and potentially unbounded sources.

### 7. Allocation ignores a known output bound

**High.** The observed length and capacity were `1 100000`.

```clojure
(import arr "kvist:arr")
(defn main []
  (let [xs (arr.range 100000) :defer
        ys (into [dynamic]int (take 1) xs) :defer]
    (println (count ys) (cap ys))))
```

[Output allocation](../src/odin/kvist/emit_transforms.odin#L1363) uses
the source length. Propagate safe upper bounds, clamp negative limits to
zero and evaluate effectful limits once. A later expanding step can invalidate
a bound. Test allocation bytes as well as values.

### 8. Strict decoding accepts out-of-range integers

**High, design decision.** Run with 256 and again with -1.

```clojure
(import data "kvist:data")
(defstruct Msg [n: u8])
(defn main []
  (let [[msg err ok] (data.decode-strict Msg {:n 256})]
    (println ok msg.n)))
```

Observed `true 0` and `true 255`. The [current contract](data.md#L479)
uses native casts and strictness addresses unknown keys. Decide whether to
change strict mode, change all decoding or offer a checked numeric policy.
Use identical rules in validation and decoding, including nested arrays.
A useful failure would read `at [:n]: expected u8 (0–255), got 256`.
Test integer bounds, signedness and platform-sized integers. Decide floating
point overflow and precision policy separately.

### 9. An assertion message changes which equality works

**Medium.** Run with `kvist test eq.kvist`.

```clojure
(package tests)
(import t "kvist:test")
(t.deftest same
  (let [a: Data {:n 1} b: Data {:n 1}]
    (t.is (= a b))))
```

Odin rejects the native comparability constraint. Adding the message in
`(t.is (= a b) "equal")` passes, as does wrapping the comparison in
`(and true ...)`. The [test macro](../src/kvist/test/test.kvist#L133)
selects a special reporting helper. Preserve Kvist structural equality,
evaluate operands once and retain helpful failure output.

### 10. Growing a dynamic array can invalidate a borrowed slice

**High, audit gap.** Inspect with `kvist check main.kvist --ownership-audit`.

```clojure
(import arr "kvist:arr")
(defn main []
  (let [xs (arr.dynamic int [1 2 3]) :defer
        view (arr.slice xs 0 1)]
    (arr.push! xs 4)
    (println view[0])))
```

The audit was silent. Replacing the push with explicit deletion and removing
the deferred cleanup produced KVO005. Growth can relocate the backing store.
No runtime fault was demonstrated. Track possible invalidation through to
the next use, distinguish definite and possible relocation and suppress a
warning if the view is refreshed before use. See 28.

## Compiler architecture

### 11. Introduce a typed semantic intermediate representation

The review counted roughly 100,000 lines of Odin under `src`. The important
constraint is where decisions happen. [IR_Decl](../src/odin/kvist/types.odin#L250)
aliases `AST_Decl`. [lower_program](../src/odin/kvist/lower.odin) validates
declaration order and copies declarations. Procedure bodies still contain
`CST_Form` values. Emission does much of the name resolution, inference,
specialization, control flow, ownership reasoning and transform lowering.

The proposed flow retains source locations through every step.

```text
Reader → CST → macro expansion → resolved bindings
       → typed expressions → control flow and ownership
       → optimization and lowering → readable Odin
```

Keep syntax available to source macros. Reuse the [ownership IR](../src/odin/kvist/ownership_ir.odin)
and learn from the [REPL expression IR](../src/odin/kvist/semantic_expr.odin),
which deliberately covers a subset. Migrate one expression family at a time.
Start with locals and calls or the transform cases above. Compare diagnostics,
generated code, runtime behavior and compilation time before expanding scope.

### 12. Give each binding a stable identity within a compilation

Record a binding ID, source spelling, emitted name, type, lexical scope and
source span. For example, binding 184 could denote `user-id` of type `int`
in scope 12, emitted as `user_id`. Resolve uses to the ID once. Renaming a
local must preserve meaning across shadowing, macro expansion, captures,
ownership, debugging and reference searches. Keep exported symbols predictable.

### 13. Represent types structurally

[Type inference](../src/odin/kvist/emit_type_inference.odin) often works
with textual types. Intern structural types and keep the Odin spelling for
input, output and diagnostics. Preserve package identity and explicitly
represent unresolved foreign types.

| Surface | Illustrative internal structure |
|---|---|
| `[dynamic]User` | `DynamicArray(User)` |
| `map[string][]User` | `Map(String, Slice(User))` |
| `^support.Config` | `Pointer(Named(support, Config))` |

Use this for generic substitution, imported types and type mismatches. A
type variable must never rewrite a similarly named member of another package.

### 14. Attach ownership facts to expressions

Compute type, ownership, possible owners, result position and cleanup
requirements once. Let the existing flow analysis determine what happens
on each path. Emission should consume the plan for cloning, moving and
destroying values.

| Expression | Type in this example | Fact |
|---|---|---|
| `(arr.range 10)` | `[dynamic]int` | Owned buffer |
| `(arr.take 3 xs)` | `[]int` | Borrows from xs |
| `(get message :name)` | `Data` | Borrows from message |
| `(assoc message :x 1)` | `Data` | Owned result |
| `(count xs)` | `int` | Plain value |

### 15. Make recursive inference predictable

The analyses use depth cutoffs including 8, 16, 24, 32, 48 and 96. Audit
which protect resources and which approximate recursive reasoning. Extend
[memoized result dependencies](../src/odin/kvist/emit_result_dependencies.odin)
with explicit cycle handling, fixed points for mutually recursive functions
where appropriate and a consistent unknown state. Retain bounded resource
use. Test equivalent wrapper chains on both sides of each cutoff, including
a borrowing base case and a genuinely independent result.

### 16. Give transforms a shared representation

```clojure
(into [dynamic]int
  (comp (filter positive?) (map square) (take 10))
  xs)
```

Represent the pipeline as source, filter, map, take and collect. Record
input and output types, ownership, cardinality bounds, termination, loop
nesting and local state per step. Let `into`, `arr.into!`, `for` and
`transduce` share the rules while preserving direct loops. Use 3, 6 and 7
as independent acceptance tests.

### 17. Share semantics across REPL and batch compilation

Have the resident REPL consume the same typed expressions where supported.
Keep the ordinary native fallback. First compare identical forms in compiled
programs, `kvist eval`, resident execution and native REPL generations.
Compare results, effects, failures and cleanup. Exercise redefinition and
failed submissions without replaying earlier effects.

## Language design

All examples in this section illustrate proposed syntax or proposed extensions.
They are discussion material, outside the current language reference.

### 18. Exhaustive case for enums and unions

```clojure
(defenum Status [Pending Running Completed Failed])
(defn label [status: Status] -> string
  (case status
    .Pending   "Venter"
    .Running   "Kjører"
    .Completed "Ferdig"
    .Failed    "Feilet"))
```

**Implemented for known Kvist enums.** [Coverage checks](../experiments/exhaustive-case/README.md)
allow omission of the default when coverage is proven. Adding `.Cancelled` should identify incomplete dispatch
sites. Keep the [existing case syntax](language.md#case). After the subject,
complete pairs specify alternatives. A single trailing expression is the
default. Preserve `:else` as an ordinary keyword in a test position.
For example, `(case k :else 1 2)` yields 1 for `:else` and 2 for other keys.
Define coverage for nil union states and foreign enums with unknown values.

### 19. Extend match to native types

**Constructor patterns preferred, details open.** Use `match` for structural matching
across Data and native structs, enums and unions, including nested patterns.
Preserve [existing match behavior](language.md#match) for evaluation order.
Evaluate the subject once and select the first matching arm. Lower native
patterns to field access, comparisons and type switches.

Check exhaustiveness wherever the compiler can prove coverage, reusing
the rules from 18. Account for constraints inside a variant. For example,
a pattern requiring an active admin leaves inactive admins uncovered. Keep a
fallback for cases where coverage cannot be established. Decide how
borrowed payloads behave when a branch returns them.

**Candidate for discussion.** Constructor patterns mirror the named fields
of a struct constructor. The following example illustrates the syntax
question. Review it against the [nested union example and runnable
reference](../experiments/native-match/README.md) before implementing native patterns.

```clojure
(Point :x 0 :y 20)

(match point
  (Point :x 0 :y y) y
  _ 0)
```

Decide how patterns distinguish captures from references to existing
values, what omitted fields mean when constructors have defaults, and how
to represent nested union payloads. Keep Data map patterns distinct.

### 20. Keep dot access for structs and explore sequence destructuring

**Decided for structs.** Use `user.name` and field selectors such as
`.name`. Keep `:keys` for Data maps. Native struct fields are statically
declared and have no missing-key lookup semantics. The earlier struct
`:keys` feature was removed in `b9cd7ad1`. Retain named struct parameters
and explicit locals such as `(let [name user.name] ...)`. A pattern under
consideration for `match` does not imply new binding syntax elsewhere.

**Separate proposal for sequences.**

```clojure
(let [[head & tail] items] ...)
(let [[[x y] [width height]] bounds] ...)
```

Build on [flat sequence bindings](language.md#L1631). Evaluate the source
once, borrow a rest slice and check nested
lengths at the earliest safe point. Preserve exact arity for multiple returns.
Decide how `:as` and temporary owners behave.

### 21. Add loop and recur

**Implemented in the standard compiler, 27 December 2026.** Both a
value-producing `loop` and direct function recurrence are available.
The [language reference](language.md#loop-and-recur) and
[executable checks](../experiments/recur/README.md) cover tail position,
ordering and ownership. Existing `for`, `while`, `break` and `continue`
retain their behavior.

```clojure
(defn sum [xs: []int] -> int
  (loop [i 0 total 0]
    (if (= i (count xs))
      total
      (recur (+ i 1) (+ total xs[i])))))

(defn gcd [a: int b: int] -> int
  (if (= b 0)
    a
    (recur b (% a b))))
```

`recur` targets the nearest enclosing `loop` or function and is valid only
in tail position relative to that target. Check argument count and types
statically. Evaluate all arguments before replacing any target bindings.
In `gcd`, the remainder therefore uses the previous values of both parameters.
Both forms lower to native loops with constant stack use across iterations.
A direct call to `gcd` in the same position now produces the same loop.
Keep `recur` as the explicit, compiler-checked guarantee. Preserve ordinary
calls when cleanup or the lifetime of a local value requires the caller's
frame.

Track ownership across each iteration. Preserve resources carried forward
and clean up those left behind exactly once. Test swapping two owned values,
early returns, nested targets, invalid tail positions and large iteration counts.

### 22. Propagate ordinary errors with try

**Implemented in the standard compiler, 27 December 2026.** The
[language reference](language.md#propagating-failure-with-try) specifies
`(try call)` over ordinary Odin results. The
[executable cases](../experiments/try/README.md) cover propagation,
partial ownership, ordering and the source return boundary. Evaluate the
operand once. On success expose the values preceding the final status.
On failure return early from the enclosing source function, even when
the emitter introduces a helper procedure. Local names are independent
of the function's named results.

```clojure
(defn load-config [path: string] -> [config: Config, err: Error]
  (let [bytes (try (read-file path))
        text  (try (decode-text bytes))
        value (try (parse-config text))]
    (return value nil)))
```

Here `read-file` represents an application runtime function. Preserve
evaluation order and short-circuiting. Skip later arguments and bindings
on failure. No exception machinery or allocated result wrapper is needed.

Supported call shapes

| Operand results | Success | Failure |
|---|---|---|
| `T, Error` | Yield T | Propagate a compatible error |
| `T, bool` | Yield T when true | Propagate false to a boolean status |
| `T, U, Error` | Yield both values for destructuring | Propagate the error |
| Known error-only contract | Continue without a value | Propagate the error |

Use ordinary type compatibility. Avoid guessing how a boolean failure
maps to a domain error. Defer custom error conversion syntax. Preserve
[existing guards](language.md#guarded-multi-return-bindings), local handling
with `if-ok` and the separate conditions and restarts model.

**Ownership.** A failed `os.read_entire_file` may still produce an owned
partial buffer. A `try` that propagates only the error must release that
buffer according to its result contract. Existing `:or-return` can forward
the partial buffer to the caller. Test failure at every step, cleanup of
earlier locals and partial results, `:errdefer`, and successful transfers.

**Decided. Preserve named results on failure.** Set the enclosing function's
final status slot to the propagated error or `false`, then perform a bare
`(return)`. All other named results retain their current values. Unassigned
slots retain their zero values. Transfer owned results to the caller and
clean up local resources according to the ordinary return rules.

```clojure
(defn import-users [path: string] -> [imported: int err: Error]
  (let [users (try (load-users path))]
    (for [user users]
      (try (save-user user))
      (inc! imported))
    (return imported nil)))
```

Acceptance cases for an error-only `save-user` contract: failure to load
returns zero and the error. Failure on the 43rd save returns 42 and the
error. Full success returns the total and nil. Verify cleanup on each path.

### 23. Name reusable generic constraints

```clojure
(defconstraint Numeric [T]
  (or (integer-type? T) (float-type? T)))

(defn average [xs: []$T] -> T
  (where (Numeric T))
  ...)
```

Allow reusable compile-time predicates over types. Explain which constraint
failed at the call site and retain native specialization. First check how
much existing macros and `where` can express without new syntax.

#### Open extension with static dispatch

**High priority for exploration.** Aim for the extensibility of
[Clojure protocols](https://clojure.org/reference/protocols). An independent
package should be able to implement an existing operation for an existing
type, including one owned by another library. Generic code should work
unchanged for new types. Select the implementation at compile time without
boxing native inputs or introducing runtime protocol lookup. Keep
[`defprotocol` and `extend-type`](../experiments/static-extensions/README.md#protocol-syntax).
The spelling of associated types remains open. Compare named variables
such as `$Item` with `(result Self)` before committing to a public form.

**Experiment on the reviewed compiler.** Two independent packages declared
`model.User` and `sales.Order`. A third package defined the following:

```clojure
(defn user-id [u: model.User] -> int u.id)
(defn order-id [o: sales.Order] -> int o.number)
(def entity-id (overload user-id order-id))
```

Calling `entity-id` on both types printed 42 and 17. A generic function in
that package also resolved the overload for both types. In a second run,
an independent macro `(defmacro same-id? [get-id a b] ...)` received
`adapter.entity-id` explicitly. Equal users and unequal orders produced
`true false`. Generated Odin used a static procedure group. Both runs
required a central list of overload members.

**Next experiment.** Put the operation and generic algorithm in one package,
each type and its implementation in separate packages. Add a third type
through an application import alone. Verify missing and conflicting
implementations fail with source locations, even across warm builds.
Check that resolution inside the algorithm uses the implementation selected
at specialization and preserves result ownership.

For collections, keep `(map f)` as a transform and explore static selection
by collection type in `(map f xs)`. The callback can depend on the element
type and the output type can depend on the callback. Preserve qualified
operations. In a separate experiment an overload wrapping `arr.map` and
`data.map` selected the correct code, but the three-element Data case
leaked 768 bytes in eight allocations under memory tracking. Calling the
same Data wrapper directly passed. Reversing overload order did not help.
Track this regression independently. A runtime check of the kind inside
a Data value remains part of the Data implementation.

### 24. Offer hygienic macro bindings

```clojure
(defmacro twice [expr]
  `(let [value# ~expr]
     (+ value# value#)))
```

**Implemented behind a flag.** The [migration examples](macro-hygiene.md#checking-an-existing-macro)
show why changing the default needs a separate decision. Within one quasiquote, all
occurrences of the same auto-gensym spelling (such as `value#`) share one
fresh symbol. Each new expansion gets a fresh identity. Keep explicit
[gensym and source rewriting](macros.md#hygiene) for deliberate control,
including intentional introduction of caller-visible bindings.

Resolve free references to known declarations in the macro's defining
package. Preserve the caller's context for forms inserted by unquote or
splice. For example, if both `debug` and `app` declare `log`, expanding
`(debug.logged (log "work"))` in `app` should call the helper in `debug`
for the macro's own log message and the one in `app` for the supplied form.
Test this separately from macro-time helper lookup. Check nested quasiquotes
and existing macros that rely on intentional capture before rollout.
Compiler-generated temporaries must be safe even without this feature.

### 25. Enable type-aware derivation in Kvist libraries

**Agreed design principle.** For every proposed language feature, first
ask whether a Kvist library can implement it using general language
primitives. If something is missing, identify the smallest reusable
compiler capability and test it with independent libraries. Keep the
compiler responsible for guarantees that require whole-program context
or control over evaluation, binding and cleanup.

#### Typed macro parameters

**Design decision, 27 December 2026.** Keep `defmacro` and make parameter
annotations optional. The parameter tells the compiler what the macro
receives. The [typed macro experiment](macros.md#typed-macro-parameters-and-comptime)
implements the examples below. The [earlier prototype](macros.md#deriving-a-function)
remains available for comparison.

| Parameter | What the macro receives |
|---|---|
| `x` | A source form, preserving the existing untyped behavior |
| `x: Form` | Unevaluated syntax, including its source location and binding context |
| `x: Symbol` | A symbol supplied by the caller |
| `T: Type` | A type resolved in the caller's scope, available for inspection and insertion into generated code |
| `x: int`, `x: bool`, `x: string` | A value of that type computed during compilation |

```clojure
(defmacro double-value [x: int]
  (* x 2))

(defmacro twice [x: Form]
  `(let [value# ~x]
     (+ value# value#)))
```

`(double-value (+ 10 11))` expands to the literal `42`. If `read-number`
needs runtime input, `(double-value (read-number))` must fail at the
argument. Never execute the input operation or silently defer the call.
`(twice (read-number))` accepts the syntax and emits one runtime read.
The example uses the separate hygiene feature for `value#`.

An ordinary typed helper can serve a runtime caller, a macro and an
explicit compile-time expression. No annotation on the helper is needed.

```clojure
(import str "kvist:str")

(defn normalize [s: string] -> string
  (str.lower (str.trim s)))

(defmacro tag [s: string]
  (normalize s))

(def default-tag (comptime (normalize "  ÅPEN  ")))
```

Both `(tag "  ÅPEN  ")` and `default-tag` yield `"åpen"`. The call
`(normalize input)` in an ordinary function keeps its runtime meaning.
Only eligible operations can run during compilation. A call inside a
quasiquote remains generated syntax unless the macro unquotes it.

Use the same parameter model for library-defined declarations.

```clojure
(defmacro defencoder [name: Symbol, T: Type]
  (let [entries (map entry (type.fields T))]
    `(defn ~name [row: ~T] -> Data {~@entries})))

;; In the importing package
(json.defencoder encode-user User)
```

Here the library supplies `entry`. The experiment uses `type.fields` and
`type.variants` with the earlier prototype's field vectors and variant
symbols. A `Symbol` parameter alone says nothing about declarations.
[Discovery](../experiments/typed-macros/README.md#generated-names) recognizes
a direct substitution in the final public function template. It runs
separately from argument evaluation.

#### Earlier derivation experiment

The following examples motivated the [opt-in prototype](../experiments/derivation/README.md).

```clojure
(derive-equality User)
(derive-hash User)
(derive-decoder User)
(derive-printer User)
```

Today [macro expansion](../src/odin/kvist/compiler.odin#L169) precedes
parsing of the expanded program. The [struct metadata helpers](../src/odin/kvist/emit.odin#L325)
resolve declarations during Odin emission, too late for a macro to iterate
over the fields and generate new declarations.

**First experiment.** Write an imported Kvist macro that derives a
conversion for a caller-defined struct with scalar fields. For example,
`(derive-data User user-to-data)` could generate the following ordinary Kvist
for a two-field User.

```clojure
(defn user-to-data [user: User] -> Data
  {:id user.id :name user.name})
```

Try a read-only declaration index between ordinary source expansion and
explicitly staged derivation. Reuse the field parser. Expose ordered source
names and declared type forms through the [macro value model](../src/odin/kvist/macro_values.odin#L75).
Preserve source spans for errors. Let the library choose output keys and
conversion policy. Return generated forms to ordinary Kvist analysis,
including ownership checks. Avoid requiring general expression inference
or runtime reflection for this experiment.

Verify the result against hand-written code, including memory tracking and
generated field access. Change a field and repeat with warm caches. Check
that the macro resolves the caller's type even when the library declares a
type with the same name. Define ordering for macro-generated declarations,
cycle errors and REPL invalidation before expanding scope. Then try enum
variants or an unrelated library on the same interface before migrating
existing compiler features such as Data decoding.

#### Ordinary Kvist at compile time

**Agreed long-term architecture goal.** The same ordinary typed Kvist
function should be usable during compilation and in the running application
without a second definition. Account for this when designing the semantic
IR, type resolution, package dependencies and REPL. Keep value computation
distinct from syntax expansion with source locations and binding context.
Use `(comptime expr)` to request compile-time evaluation in ordinary
code. The choice of evaluator remains open.

First compare one deterministic function called both ways. A field-name
conversion used by a generator and a runtime importer is a useful second
test after scalar arithmetic. Change a transitive helper and verify that
a warm build regenerates the result. Reject dependency cycles with a path
through the declarations. Avoid replaying application initialization or
reading interactive REPL state.

Evaluate the [REPL's typed expression subset](../src/odin/kvist/semantic_expr.odin)
and a separate host-native worker for broader code. Compare correctness,
cold and incremental build times, diagnostics and cleanup. A worker process
alone does not restrict filesystem or network access. Define permitted
effects, tracked inputs, host versus target semantics and how results cross
the boundary before generalizing. Never embed a pointer into compiler memory.
The first declaration-reflection experiment can proceed independently.

### 26. Keep explicit function signatures

**Decided for now.** Keep explicit signatures for public and private
functions. An omitted return type continues to mean no return value.
Defer return type inference and implicit generic parameters.

### 27. Keep mutable local bindings

**Decided. Option A keeps the current semantics.** A `let` binding can be
reassigned with `set!` without a `:mut` marker or a separate `defvar`.
Mutation stays explicit at the operation. The compiler should distinguish
rebinding a local from changing storage through a pointer or collection.
Rebinding a local holding immutable `Data` leaves the original value intact.

### Closures and functional composition

**Preferred direction, pending design.** Capture values at closure creation.
Preserve the representation of ordinary Odin-compatible `fn` values and
the [existing non-escaping callback path](language.md#L1222). Explore a
distinct `closure` type for storable functions with an environment. Keep
`fn` as the literal syntax in both cases.

```clojure
(defn make-adder [n: int] -> (closure [int] -> int)
  (fn [x: int] -> int (+ x n)))
```

Reassigning a captured scalar in the enclosing scope leaves the captured
value unchanged. Copying a pointer or slice descriptor preserves access
to its backing storage. Check that loans remain valid, retain shared Data
as needed and track owned resources through transfer and destruction.
Use explicit cloning for independent ownership.

Start with local captures and test library implementations of `partial`
and function composition. Then handle returning closures and finally
heterogeneous environments behind one callable signature in structs and
collections. Measure against the [callback benchmark](../benchmarks/closure_helpers.kvist).

Keep allocation policy open. A known environment can travel inline.
A common callable type needs a defined representation across package
boundaries even when the caller cannot see the concrete environment.
Specify how callers can tell when allocation is possible, which allocator
is used, and how copies and cleanup behave before committing to an ABI.

## Ownership and costs

### 28. Model operations that invalidate borrows

Extend the [event model](ownership.md) with storage effects, propagated
through aliases and known calls. Issue diagnostics at a later invalid use.

| Operation | Potential effect |
|---|---|
| delete | Ends backing storage lifetime |
| append, reserve | May move storage |
| resize | May move storage or shorten the valid range |
| clear | Removes logical contents, possibly preserving allocated storage |
| Replace an existing element | Usually preserves the storage address |

Distinguish relocation from logical changes. Prove safety when known capacity
allows it. Test branches, refreshed views, helper calls and unused stale views.

### 29. Publish reusable foreign ownership contracts

Extend [existing exact contracts](../src/odin/kvist/ownership_contracts.odin)
so Odin libraries can supply machine-readable argument consumption, result
borrows, per-result ownership, destructor, success condition and relocation
effects. Key them to exact symbols and signatures. Detect stale contracts
when Odin APIs change. Keep ordinary Kvist calls free of annotations.

### 30. Check lifetimes across worker boundaries

Audit [parallel tasks](parallel.md) for pointers and slice descriptors whose
storage can disappear while a worker runs. Distinguish copied input, borrowing
until `p.result`, transfer and detached work. Specify cleanup if the caller
returns early. Require evidence for any detached borrow's lifetime. No
concrete worker failure was established in this review.

### 31. Explain local decisions in kvist lifetimes

Extend the [procedure boundary report](tooling.md#ownership-inspection) with
a local trace. Include source locations and why proof failed where relevant.

```text
xs    [dynamic]int   owned at line 4, borrowed at 5, cleanup at 12
view  []int          borrows xs, possibly invalidated at 8, used at 10
```

### 32. Surface costs in editors

Show type, ownership, allocation sites, intermediate collections and cleanup
for an expression on request. A fused collection could report one output
buffer, no intermediate arrays and automatic cleanup. Label bounds, unknown
foreign effects and measured runtime counts distinctly.

## Data and performance

**Collection scope.** Native Odin collections and immutable `Data` cover
current application needs. If a concrete use case calls for persistent,
statically typed vectors, maps or sets, explore them as independent
libraries. No new core collection types are planned.

### 33. Expose scoped immutable Data builders

```clojure
(data.build-vector [out]
  (for [user users]
    (when user.active?
      (data.push! out {:id user.id :name user.name}))))
```

This proposed API exposes the [bulk construction strategy](data.md#L619)
to applications. Limit mutable access to the builder's scope and freeze once.
Test abort, early return, retained children and attempts to let the builder
escape. Compare HTML, JSON, EDN, transactions and query construction with
existing bulk operations and repeated immutable updates.

### 34. Improve construction of large Data maps

[Ordered map indexes](data.md#ordered-map-index) currently start at 32
unique entries for node-backed maps. Linear duplicate checks during
construction can still take quadratic work. Try a temporary index that can
be reused on freeze. Preserve traversal order, last-value replacement,
structural equality and allocation-free quoted values. Measure construction,
lookup, duplicates and collisions around the threshold.

### 35. Scale distinct and distinct-by

The [transform implementation](../src/odin/kvist/emit_transforms.odin#L869)
linearly searches prior keys. Many unique values can cause quadratic work.
Benchmark switching to a hash index above a measured threshold. Resolve
collisions with structural equality, preserve first occurrence order and
release retained keys on every exit.

### 36. Recognize opportunities for safe fusion

```clojure
(->> users
     (arr.filter active?)
     (arr.map email)
     (arr.take 10))
```

Initially suggest an explicit fused rewrite where useful. Automatic fusion
would require proof that callback order and counts, errors, allocation
effects and the lifetime of the final borrowed slice remain correct. A
materialized result and a borrowed view have different ownership contracts.

### 37. Optimize allocations against representative workloads

These are **historical** single-operation heap counts from the
[30 October measurements](../benchmarks/data-tooling-allocations-2026-10-30.tsv).
The [acceptance notes](../benchmarks/data-client-acceptance-2026-10-29.md)
explain setup, teardown and limitations. The timing samples do not establish
a throughput comparison.

| Workload | Heap allocations | Heap bytes |
|---|---:|---:|
| EDN | 69 | 6,974 |
| Query | 104 | 23,044 |
| Map-query | 482 | 62,286 |
| HTML, 32 elements | 593 | 56,056 |
| HTML, 256 elements | 4,628 | 447,158 |

Evaluate builders, fewer string copies, static key reuse, eliminating paired
retain/release operations and compact construction of small nodes. Measure
peak bytes, post-teardown balance and repeated throughput. Defer persistent
trees, general arena parsing and universal hash caching until measured
workloads justify their retention and complexity costs.

## Developer tools

### 38. kvist fmt

Provide a comment-preserving, idempotent formatter aware of typed names,
reader prefixes, attached indexing, macros and raw Odin. Test parse and
expansion equivalence and offer a check-only mode.

### 39. kvist lint

Report unused bindings, suspicious expressions, accidental costly patterns
and ambiguous code. Keep discretionary style findings separate from
correctness diagnostics and make each rule individually selectable.

### 40. kvist type

Inspect an expression's inferred type in its package without running the
program. Show unresolved constraints and where an expected type came from.

### 41. kvist doctor

Report the selected Odin executable, version, root, package layout, cache
location and native REPL/LLVM compatibility. Distinguish an unsupported
toolchain from a missing package or a broken installation.

### 42. Language Server Protocol

Build on [existing symbol and reference commands](tooling.md) and source
overlays for completion, hover, definitions, references and diagnostics.
Share binding identities with the compiler. Keep REPL evaluation available
through its existing protocols.

### 43. Macro expansion diagnostics

Show the originating call, intermediate macro expansions and failing
generated expression. Preserve argument spans and offer a compact default
with the full trace available on demand.

### 44. Multiline terminal REPL

Use reader completeness to prompt for balanced forms. Handle escaped
quotes, comments, discarded forms, cancellation, EOF and mismatched closing
delimiters without losing session state.

### 45. Consistent machine-readable diagnostics

Share a versioned JSON schema across CLI and editors for severity, stable
code, confidence, primary and related spans, macro origins, suggestions
and optional fixes. Document byte offsets and editor position conversion.

### 46. Expand kvist explain

Extend the [KVO explanations](tooling.md#ownership-inspection) to syntax,
type errors and macro diagnostics. Include a minimal failing example, a
correction and any limitations on automatic fixes.

### 47. Project manifest

Explore a small manifest for entry points, test roots, build options and
dependency locations. Preserve single-file use, relative source imports
and mixed Odin/Kvist directories.

### 48. Reproducible dependency versions

Record exact external package revisions in a lockfile. Specify how local
overrides, vendored folders, offline builds and intentional upgrades work.
Keep the selected Odin version visible alongside package versions.

### 49. Incremental front-end compilation

Extend existing package artifacts to reusable parsed and expanded forms
after solving 4. Account for compiler version, macros, external files,
imports, flags and source maps. Measure cold builds, warm builds and
single-file edits. Verify equivalence to a clean build before reuse.

### 50. Searchable API documentation

Generate linked signatures, documentation strings, source locations and
examples from actual declarations. Cover macros, exports, ownership and
import aliases. Execute suitable examples to catch drift such as 4.

## Testing and delivery

### 51. Test observable behavior alongside emitted Odin

Keep structural checks for important code generation guarantees. Add
executable cases for values, errors, effects and cleanup. The existing
[mapcat test](../tests/compiler_transforms_test.odin#L2222) checks generated
loop fragments. The program in 3 exercises the meaning of the loop exit.

### 52. Generate complete transform pipelines

Extend the [property suite](../tests/pbt/data_transform_properties.odin)
with compositions such as filter, mapcat, drop, take and reduce. Compare
with a small reference interpreter. Check output order, pulls, callback
counts, early stops, disposal and memory balance. Save seeds and minimized
failing pipelines.

### 53. Check invariance under local renaming

Rename bound variables and their uses without changing scope. Exercise
`kvist-item`, `kvist-source`, `kvist-acc`, `user-id`, `user_id`, `active?`,
`active_p` and `beløp`. A valid renaming must preserve behavior. A forbidden
collision should identify both source locations.

### 54. Check clean and warm build equivalence

Compare empty and warm caches after changing a source, macro, external
asset or imported package, then deleting a dependency. Compare output,
errors and source locations to a fresh build. Include shared caches across
toolchain changes and imported macros.

### 55. Reduce test setup cost

The review found 35 call sites for
[build_test_kvist_binary](../tests/compiler_macros_test.odin#L232).
It invokes `odin build` per call. Try building once per configuration and
copying the binary into isolated fixture layouts. Preserve tests explicitly
checking installation and discovery. Give the suite a dedicated temporary
root and measure parallel and single-worker runs.

### 56. Strengthen automatic CI

At the reviewed revision the [full workflow](../.github/workflows/ci.yml)
is manually triggered. [Smoke](../.github/workflows/smoke.yml) runs on pull
requests and main pushes. Propose fast compiler checks on changes, semantic
and memory tests at integration, scheduled generated cases, relevant
benchmark comparisons and compatibility runs against representative clients.
Separate platform coverage explicitly, especially the smaller Windows suite.

## Odin 1.0 readiness

**Additional proposal from the discussion.** Keep a reproducible supported
toolchain while following Odin development closely. The [Odin maintainer's
description of Odin 2027](https://forum.odin-lang.org/t/will-odin-include-more-batteries-in-the-future/2167)
distinguishes the language milestone from continued core and vendor library
development. Track both. No release date is assumed here.

| Baseline on 25 December 2026 | Observed or proposed use |
|---|---|
| `dev-2026-08` | Pinned in [CI](../.github/workflows/ci.yml), [smoke](../.github/workflows/smoke.yml), [nREPL](../.github/workflows/nrepl.yml) and [editor tests](../.github/workflows/editor-nrepl.yml) |
| `dev-2026-09:a2fb372b7` | Local compiler used for the review |
| [`dev-2026-12`](https://github.com/odin-lang/Odin/releases/tag/dev-2026-12) | First proposed isolated upgrade candidate, untested here |
| Upstream development revision | Proposed early warning run, recording the exact commit each time |

### What to check first

Review the intervening [Odin releases](https://github.com/odin-lang/Odin/releases)
from the CI pin onward. The [December newsletter](https://odin-lang.org/news/newsletter-2026-12/)
and [release notes](https://github.com/odin-lang/Odin/releases/tag/dev-2026-12)
identify concrete compatibility risks. These are inspection targets, not
confirmed failures.

| Upstream change or boundary | Kvist check |
|---|---|
| Unquoting errors in `core:strconv` | Check return handling, escaped strings and malformed input in the [REPL](../src/cli/kvist/repl.odin#L7776). |
| Sorting behavior, comparator rules and overloads | Exercise [array sorting](../src/kvist/arr/arr_sorting.kvist), cache ordering and duplicate keys. |
| SOA column representation and runtime reflection | Compile [SOA helpers](../src/kvist/soa/soa.kvist), test slices, mutation, reflection and generated Odin. |
| Allocator results and encoding changes | Audit foreign result contracts, CLI JSON, cache manifests and failure cleanup. |
| Build defines and flags | Run CLI, test and release commands with the exact flags used on each platform. |
| Native execution | Exercise [LLVM discovery](../src/odin/kvist_repl/runtime_test.odin), REPL generations, reload, dynamic library initialization and the Darwin linker workaround. Recheck before removing workarounds. |

### Proposed upgrade process

1. **Establish the baseline.** Record Kvist and Odin revisions, Odin root,
   host, target, LLVM and flags. Build the CLI with each pinned compiler.
   Use separate temporary roots, caches, generated packages and binaries.
   Keep the developer's global installation unchanged during evaluation.
2. **Test a released candidate alongside the pin.** Start with December.
   Build both the compiler and representative generated programs. If a
   regression appears, bisect by monthly release and capture the smallest
   failing Kvist or Odin program. Separate host compiler issues, emitted
   code, library contracts, toolchain integration and changed diagnostics.
3. **Track upstream.** Consider a weekly non-blocking run on a recorded
   upstream revision plus a candidate run for each tagged release. Keep
   the supported version required. Review new failures and record the
   affected platforms and first failing revision. No schedule is active
   as part of this review.
4. **Promote on evidence.** Require the supported platform checks, compiler
   tests, ownership audit and tracked runtime suites, property tests,
   examples, REPL and editor integration, mixed packages, installer and
   downstream consumers such as Vev and HTML. Compare clean/warm behavior,
   allocations and repeated benchmark runs. Investigate any new memory fault,
   semantic difference or material regression before promotion. Record any
   platform gaps.
5. **Update together.** Centralize the version selection or verify every
   workflow pin agrees. Update installation guidance, compatibility notes
   and consumer pins with the accepted revision. Retain the last known-good
   toolchain and repeat the same checks on rollback. Verify that stale
   artifacts cannot cross the version boundary.
6. **At 1.0.** Run the same matrix on any release candidates and the final
   tag. Publish a tested compatibility range only after verification.
   Continue tracking core, vendor and LLVM changes independently.

## Suggested order

The [implementation plan](implementation-plan.md) incorporates the later
design decisions and maps all 56 items to milestones. The ranking below
preserves the initial review for comparison.

Effort estimates are relative. Small correctness fixes can precede general
architecture work. The order is a starting point for discussion.

| Rank | Work | References | Scope |
|---:|---|---|---|
| 1 | Name collisions and UTF-8 | 1, 2, 5 | Medium |
| 2 | Logical loop exits and take | 3, 6 | Medium |
| 3 | Macro file dependencies | 4 | Medium |
| 4 | Executable semantics tests | 51–54 | Medium |
| 5 | Numeric decoding policy | 8 | Small–medium |
| 6 | Transform capacity | 7 | Small |
| 7 | Borrow invalidation | 10, 28 | Medium–large |
| 8 | Binding identities | 12 | Large |
| 9 | Incremental typed IR | 11, 13–17 | Large |
| 10 | Exhaustive case and native match | 18, 19 | Medium–large |
| 11 | Loop and recur | 21 | Medium |
| 12 | Data builders | 33 | Medium |
| 13 | Error propagation | 22 | Medium |
| 14 | Formatter and type inspection | 38, 40 | Medium |
| 15 | Faster tests and incremental builds | 49, 55 | Medium–large |

Begin the Odin comparison alongside the first correctness tests. Keep
toolchain upgrades and language changes independently reviewable so
behavioral changes can be attributed to the right revision.

## Direction and open decisions

| Direction | What it prioritizes |
|---|---|
| A. Native application development | Domain models, error handling, data boundaries, libraries and daily tooling |
| B. A modern compiled Lisp | Source macros, recurrence, structural matching, generics, Data and live development |
| C. Safer systems programming | Lifetime guarantees, explicit resources, parallelism and predictable cost |

The recommendation is A and B supported by C. Keep Odin as the target,
readable generated code, native values by default, explicit Data, eager
collections with opt-in fusion, direct Odin interoperation and a native REPL.
Preserve deterministic cleanup when proven, manual control where needed,
no mandatory garbage collector and a standard library written in Kvist.
Defer a wholesale rewrite and self-hosting.

### Agreed direction

The [design principles](design-principles.md) are the current guide to
language decisions. This review keeps the rationale and concrete cases.

**Language level 2.** Kvist is an independent language implemented as a thin
layer over Odin. It defines its own semantics and reuses Odin types, native
representation, pointers, allocators and calling conventions directly.
Preserve readable Odin and direct access to foreign packages.

**Memory model B. Inferred ownership with deterministic cleanup.** Automatic
cleanup is a language contract for ordinary owned resources. When the compiler
recognizes a cleanup obligation, it should discharge it, track its transfer
or explain why explicit handling is required. A refactoring must not silently
lose that obligation. Preserve manual control and allocator choice. Native
values need no general reference counting. Immutable Data retains its shared
lifecycle. This direction does not promise full static memory safety.

These are design goals. See [current ownership behavior](ownership.md) for
the implemented guarantees. Diagnostic severity for uncertain cases remains
open.

**Binding and copying.** Preserve Odin value semantics for ordinary native
bindings. Make `clone` the explicit operation for requesting an independent
copy. Infer borrowing and transfer without introducing `borrow` or `move`
syntax at this stage. A binding must never trigger an implicit deep copy
to resolve an ownership problem.

For a dynamic array of integers, `b a` copies the descriptor. Both names
observe writes to existing elements. The lengths are independent, and
growth through one descriptor can invalidate the other. The compiler must
track the cleanup obligation against the live storage. With `b (clone a)`,
each array owns its own buffer and changing an element in one leaves the
other unchanged. This describes the intended general operation. Existing
qualified Odin calls such as `os.clone` keep their own contracts.

### Agreed clone semantics

`clone` follows ownership recursively. The result can outlive the original's
owned storage. Explicit external references keep their original lifetime
requirements. This is a design decision pending implementation.

For `(clone user)`, the following fields illustrate the distinction.

| Field | Result |
|---|---|
| `name: string` | Copy owned string bytes. |
| `age: int` | Copy the value. |
| `scores: [dynamic]int` | Allocate an independent buffer and copy its elements. |
| `manager: ^User` | Preserve the pointer to the external manager. |
| `metadata: Data` | Retain the shared immutable value. |

Apply the same rules to nested owned fields and elements. Cloning a borrowed
string or slice directly creates owned storage for the visible bytes or
elements. For example, `(clone (arr.take 10 numbers))` copies the visible
prefix and can survive destruction of `numbers`. An opaque resource such as
a file handle, socket or database connection requires a known cloning
operation. Reject the clone at compile time if no such operation is known.

### Follow-up evidence for the cleanup contract

On the reviewed compiler, running this fixture with
`kvist test main.kvist --track-memory --ownership-audit` reported one 64-byte
leak and no bad frees. The generated Odin had no cleanup for the result of
`arr.range`. There was no ownership warning before the runtime test.

```clojure
(package tests)
(import arr "kvist:arr")
(import t "kvist:test")
(t.deftest alias
  (let [a (arr.range 3)
        b a]
    (t.is (= (+ (count a) (count b)) 6))))
```

Removing `b` and counting `a` twice reproduced the leak. Adding `:defer` to
the original binding of `a` in the two-name case passed memory tracking.
The alias is therefore unnecessary to reproduce this failure. Test both
cases independently of the policy for mutation through aliases.

### Open decisions

Decide how to handle references into the original object's own storage,
how to report failure partway through cloning and when growth through an
alias requires a diagnostic. Also settle numeric conversions at Data boundaries,
evaluation order, exported symbol spelling and the support
window for older Odin versions.
