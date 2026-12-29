# P71. Automatic identity

The standard compiler now makes [`identity`](../../../src/kvist/coll/identity.kvist)
available through `kvist:core`. The installed implementation is an ordinary
generic Kvist function. Direct calls, eager `map` and saved transformations
all use that declaration.

```clojure
(def saved (map identity))

(transduce saved + 0 ([]int [2 2 3]))  ;; 7
```

With `(import k "kvist:core")` you can also write `(k.identity x)` or
`(map k.identity xs)`. A local declaration, lexical binding or explicit
`:refer` takes precedence over the automatic binding. A package alias
can coexist with the function because `(identity x)` and
`(identity.reserve dir request)` refer to different things. Ordinary
package rules still disallow declaring a top-level procedure with the
same name as a package alias. Disabling `KVIST_CORE_COLLECTIONS` also
disables the automatic referral.

## Value and ownership rules

A slice returned by `identity` still views the original storage. Keep
its owner alive. A newly allocated native buffer still requires cleanup.
For example, if `fresh` returns a new slice, use
`(let [xs (identity (fresh 3)) :defer] ...)`. Do not add `:defer` to a
borrowed alias.

For dynamic arrays of plain values the compiler can prove that a generic
function returns its sole argument unchanged when that argument is the
whole function body. Thus `(identity (map twice xs))` keeps the fresh
array’s scoped cleanup, while `(identity existing)` shares the original
owner. The proof also works for a user-defined function with that body.
The signature alone cannot establish this relationship.

The default compiler infers a simple generic callback's one input from
the source item. This works for plain values and managed Data, with a
same-type or fixed scalar result. The rule also applies to user functions.
For a view such as `[]int` passed as a collection item, use a typed
callback with an explicit lifetime contract. A direct `(identity xs)`
can still forward a borrowed slice.

## Verification

```sh
python3 experiments/core-foundations/automatic-identity/verify.py
python3 experiments/core-foundations/automatic-identity/verify.py --projects "$HOME/Projects"
```

The [verifier](verify.py) builds the standard compiler unless given
`--compiler PATH`. It uses a disposable copy of the installed library
and a separate cache. The [tests](tests/main.kvist) run with tracked
memory in debug and optimized builds. They cover native views and
cleanup, managed Data, saved steps, lexical shadowing and a quoted query.

- The editor and both flat and packaged execution must agree on the
  automatic binding, an explicit core referral, a referral from another
  package and a local declaration.
- A program whose only reference is the callback in `(map identity)`
  must detect a dependency edit. The verifier changes the procedure to
  add zero, then one, then zero again. These same-size edits retain the
  timestamp and give 6, 9 and 6 with warm and cold caches.
- A REPL definition retains its original binding after a user defines
  `identity`. A failed redefinition keeps the last successful definition.

The second command also checks the [pinned Ro Agent Ops snapshot](../../static-extensions/ro/verify.py)
using the local `temporal-sdk-odin` checkout. It runs no application setup.
Both meeting modules must keep their package alias after adding a bare
call to a temporary copy. Add `--baseline PATH` to compare generated
Odin for the original modules byte for byte against an earlier compiler.
The distinction matters because a local named `identity` can otherwise
trigger an unnecessary import and change generated procedure numbering.
Discovery checks lexical scope before loading the library for a bare
callback.

## Results on 29 December 2026

On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, the standard and
extension builds passed the tracked tests, editor and execution
checks, dependency edits and REPL checks. The two original meeting
modules at Ro Agent Ops revision `d786250` produced identical Odin
with the standard compiler before and after promotion. Both augmented
modules passed `odin check -no-entry-point`.

The earlier isolated trial also exposed a REPL issue. After defining
`(defn first [n: int] -> int (+ n 1))`, evaluating `(first 41)` previously
selected the collection operation and reported `expected Reducible
receiver, got int`. The [regression test](../../../tests/compiler_package_resolution_test.odin)
checks that re-expansion respects the retained declaration.
