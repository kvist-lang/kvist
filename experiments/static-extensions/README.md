# Static extension across Kvist packages

25 December 2026 · [M5 experiment](../../docs/implementation-plan.md#m5--prove-open-extension-across-package-boundaries)

A third package can add a concrete collection to an existing overload.
The [application](main.kvist) imports [invoicemap](invoicemap/adapter.kvist)
and uses the same operation for three different inputs.

```clojure
(let [a (ops.map inc numbers)
      b (ops.map wrap values)
      c (ops.map serial batch)]
  ...)
```

The first two calls use the original [overload](../../examples/coverage/packages/overloadops/ops.kvist)
for slices and Data. The last generates a direct call to the adapter.
Neither the overload package nor the [billing package](billing/billing.kvist)
imports the adapter. The compiler infers the owned `[dynamic]int` result and
emits cleanup for it. This adapter supports callbacks from Invoice to int.
A general mapping operation with an arbitrary result type remains open.

## One default per program

The application selects the default by importing the
[customer adapter](customerids/adapter.kvist). Every package then uses
`Customer.id` for `entity-id`. A CRM comparison can supply its own key
directly to the same generic algorithm. Here two customers have different
internal IDs and share one external ID.

```clojure
(defn external-id [c: customers.Customer] -> int c.external-id)

(let [a (customers.Customer 1 100)
      b (customers.Customer 2 100)]
  (identity.same-id? a b)              ; false
  (identity.same-by? external-id a b)  ; true
  (identity.same-id? a b))             ; false
```

The [executable test](main.kvist) checks all three results. The explicit
key is a compile-time argument and affects only the middle call. It needs
no second registration. Two competing registrations remain an error.

## Forwarding through generic functions

The [search package](search/search.kvist) imports only [pairs](pairs/pairs.kvist).
Neither package knows the Customer type or the adapter.

```clojure
;; pairs
(defn matches? [a: $T, b: T] -> bool
  (identity.same-id? a b))

;; search
(defn contains-entity? [xs: []$U, target: U] -> bool
  (for [x xs]
    (when (pairs.matches? x target)
      (return true)))
  false)
```

At the application call site, the element type is concrete. These calls
compare internal IDs even when the external IDs suggest the opposite.

```clojure
(let [clients ([]customers.Customer [(customers.Customer 1 100)])]
  (search.contains-entity? clients (customers.Customer 1 200))  ; true
  (search.contains-entity? clients (customers.Customer 2 100))) ; false
```

Previously the compiler tried to look up an implementation for `$T` while
compiling `matches?`. Now the [inference pass](../../src/odin/kvist/experimental_forwarding.odin)
records that `matches?` needs `entity-id` for `T`. It follows the call in
`contains-entity?` and infers the same requirement for `U`. This repeats
until no new operation and type parameter pairs appear. Only then does
the compiler split the program into packages.

The application supplies `customer-id` to `contains-entity?`. Both generic
functions pass it on as an Odin compile-time parameter. In the generated
Odin, with names shortened, the loop looks like this.

```odin
contains_entity :: proc(xs: []$U, target: U, $impl: $F) -> bool {
    for x in xs {
        if pairs.matches(x, target, impl) { return true }
    }
    return false
}
```

The same source functions work for User and int. The verifier also calls
a function requiring two distinct receiver types, reverses import order
and removes one adapter. The error points to the concrete call in the
application. An explicit key passed to `same-by?` needs no inferred default.

## Reproduce

From the repository root, with Python 3 and Odin on the path, run

```sh
python3 experiments/static-extensions/verify.py
```

The script builds a separate CLI with
`-define:KVIST_EXPERIMENTAL_EXTENSIONS=true`. It copies the inputs, edits
the copies and uses a private cache. The normal compiler leaves both
experimental forms disabled. To keep the generated Odin for inspection, run

```sh
work=$(mktemp -d)
odin build src/cli/kvist -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:"$work/kvist"
KVIST_ROOT="$PWD/src/kvist" KVIST_CACHE_DIR="$work/cache" "$work/kvist" test \
  experiments/static-extensions/main.kvist --track-memory --ownership-audit \
  --generated "$work/main.odin"
```

## Where the generic algorithm gets its implementation

The [identity library](identity/identity.kvist) supplies an integer ID
operation and a generic equality algorithm. The algorithm calls its
compile-time parameter twice. It has no domain imports.

```clojure
(defn same-by? [$get-id: (fn [item: $T] -> int), a: T, b: T] -> bool
  (= (get-id a) (get-id b)))
```

The [invoice adapter](invoiceids/adapter.kvist) implements the operation
using a private helper and registers its public function with
`(identity.implement invoice-id)`. To add support, the application imports
the adapter and calls `(identity.same-id? invoice other)`. The library's
macro binds the first argument once, looks up the implementation for that
local's type and supplies the function to `same-by?`. With package names
shortened, the two forms of generated calls look like this.

```odin
identity.same_by_p(invoices.invoice_id, item, other)
batches.map_batch(serial, batch)
```

Odin specializes the first procedure on the selected function. The second
call already names its target. The values retain their original layouts.
There is no runtime protocol table, wrapper or type switch. The generic
body appears once in the generated library source. This says nothing about
how many machine-code copies Odin emits.

## Comparison

| Approach | Three independent adapters | Adapter calls the library's integer helper |
|---|---|---|
| A. Assemble the group in the algorithm package | Works when the library imports all three adapters | Source import cycle from library to adapter and back |
| B. Select at the caller and pass a compile-time procedure | Works with the original library and an extra application import | Works with the same dependency direction |

A is a hand-assembled control generated by the script. It removes the
registration macros and their imports, then puts the three functions in
the library's group. This demonstrates the dependency issue for that
placement of the group. Other compilation strategies could move the body.
B uses the experimental compiler. Its macro requests an implementation.
The compiler resolves it at a concrete call site, including through the
generic calls above.

On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, one run generated 2,901
bytes of Odin for A and 2,844 for B, counting the entry and package files.
One cold build each took 0.369 s and 0.354 s respectively. These samples
only check scale. The dependency graph is the reason to pursue B.

## Behavior under test

- The application opts in by directly importing adapters. The prototype
  uses one set for the whole compilation. A transitive import alone has
  no effect, even if it loads the package first.
- A missing invoice adapter gives a Kvist error from the lookup in
  `same-id?`. Two competing adapters give the same conflict with both
  source locations in either import order. Adding the adapter back works.
- User, Order, Invoice and Odin's `time.Duration` have equal and unequal
  cases. A counter checks that two side-effecting arguments run twice in total.
  The three mapping calls run under memory tracking and the ownership audit.
- Cold and warm builds agree. Changing only the invoice registration
  changes the default in both the application and a separate compiled
  caller. An explicit comparison by serial number stays unchanged. Replacing
  the body of `matches?` with structural equality removes the inferred
  parameter from two package interfaces. Restoring the body adds it back. Package
  invalidation currently includes the visible members and every package
  interface whenever extensions are active. This is deliberately broad.
- A live REPL observes adapter edits through the search loop, redefines
  a caller with the macro inside `not` and defines a generic caller. The
  REPL reuses the loader's canonical prefix when a macro package is first
  imported transitively. Compile-time parameters have no runtime slots,
  and a nested Odin procedure inspects only its own parameters and locals.

## Before making this a language feature

The two compiler forms are internal probes. The registration form links a
named procedure to a known overload after expansion. Direct dispatch uses
the exact type of the last positional argument and the arity. The lookup
form accepts a local witness for a unary operation. The experiment covers
named structs and qualified Odin types. Aliases, richer overlapping generic
signatures, callback overloads and full signature validation need further
work. Ordinary unresolved group calls can still reach Odin diagnostics.

Forwarding covers calls to named functions with all arguments supplied
positionally. The receiver type must be evident from a value or a slice
element. The leaf operation uses the experimental unary lookup in the
library macro. The compiler does not infer arbitrary constraints from
ordinary Odin overloads. Higher-order callbacks, nested generic types and
operations with multiple arguments such as generic `map` need further
experiments. Public protocol syntax remains open.
