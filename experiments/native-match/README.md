# Native constructor patterns

The [standard language](../../docs/language.md#constructor-patterns)
supports `match` on native unions and on Data. The [Event program](main.kvist)
keeps the original `case` and [reference macro](patterns.kvist) for
comparison. The [driver](verify.py) exercises the same program with
native `match` and no application-defined pattern macros. The
[parcel example](../../examples/language/match.kvist) runs directly.

```sh
./kvist run examples/language/match.kvist
python3 -Bu experiments/native-match/verify.py ./kvist
python3 -Bu experiments/native-match/typed/verify.py --compiler ./kvist
python3 -Bu experiments/native-match/ownership/verify.py --compiler ./kvist
```

The [declaration checks](typed/README.md#matching-an-expression)
exercise imported types, aliases and diagnostics. The
[memory tests](ownership/README.md) cover borrowed and retained
captures. A [Vev comparison](../functional-vev/attributes/README.md)
uses the same source forms for invoice decisions.

## What to compare

The input is an `Event` union with an `Account` or an integer payload.
The case on `Account` inspects two nested fields. Ordinary Kvist can
already express the selection with a type case and dot access.

```clojure
(case event
  (Account account)
  (cond
    (and account.active (= account.profile.role .Admin)) account.profile.name
    account.active "member"
    :else "inactive")
  (int attempts) (if (= attempts 0) "first" "retry")
  "empty")
```

A **constructor pattern** mirrors the syntax used to create the event.
This example uses the union's field name to select its payload.

```clojure
(match event
  (Event :login (Account :active true
                         :profile (Profile :role .Admin :name name))) name
  (Event :login (Account :active true)) "member"
  (Event :login _) "inactive"
  (Event :retry 0) "first"
  (Event :retry _) "retry"
  _ "empty")
```

The union constructor makes `(Event :retry 0)` unambiguous. For
comparisons against existing variables, use an ordinary predicate.
Keep `:keys` for Data.

## What the compiler checks

The [built-in planner](../../src/kvist/core/internal/native_match.kvist)
reads declarations through a private compiler interface and emits a type
switch. The [reference macro](patterns.kvist) uses a
[handwritten schema](schema.kvist). Both preserve the
source order of arms within each variant. A capture is bound only inside
the selected arm. The final `_` covers the empty union and any remaining
payloads.

The macro rejects an arm when an earlier pattern on the same variant
already covers it. This includes nested fields in a different order.
Several earlier arms can also cover one later pattern. In this example,
the first two arms already handle every administrator.

```clojure
(match event
  (Event :login (Account :active true :profile (Profile :role .Admin))) 1
  (Event :login (Account :active false)) 2
  (Event :login (Account :profile (Profile :role .Admin))) 3
  _ 0)
```

The [coverage check](typed/README.md#coverage-and-recommendation) splits
on at most four boolean fields. It preserves a default for undeclared
enum discriminants, which can enter through native casts. The final `_`
is required even when every named payload has an unconstrained arm.
A zero-initialized union has no payload.

[The driver](verify.py) runs three tracked tests and checks 15 invalid
patterns. It compares 108 reachability decisions with a truth table.
Two additional probes distinguish returning a captured view from returning
a copy. The reference macro reports errors at the call. Native patterns can point to the offending field. See
the [comparison](typed/README.md#diagnostics) for the difference between
declaration notes and operand locations.

## Review criteria

- Four combinations of role and active status give the name, `"inactive"`,
  `"member"` and `"inactive"`. The first two patterns overlap. The
  narrower one must win for an active administrator. A failed nested
  condition must leave the subject available for the next arm.
- Zero and two attempts give `"first"` and `"retry"`. The zero-initialized
  union gives `"empty"`. Naming both payload types still leaves that
  last state. A constrained account pattern alone cannot cover all accounts.
- The reference counts seven subject evaluations and seven selected
  branches. Arm order must survive lowering to Odin type switches.
- The login stores a view of a separately owned name. Keep it live through
  comparison and release the owner once. A capture that outlives its owner
  must follow Kvist's [borrow rules](../../docs/ownership.md).
- Check invalid field names, repeated fields, type mismatches and duplicate
  captures at the pattern's source span. Compare each accepted program
  with this reference in the CLI and REPL.
