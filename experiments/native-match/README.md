# Native patterns for discussion

[main.kvist](main.kvist) runs today. It is a reference for the [open syntax
decision](../../docs/design-review-2026-12-25.md#19-extend-match-to-native-types).
The [private macro](patterns.kvist) runs the constructor design under
the name `event-case`. The two `match` forms below remain proposals.
The standard language supports
[`match` on Data](../../docs/language.md#match) and `case` on native payloads.

```sh
kvist test experiments/native-match/main.kvist --track-memory --ownership-audit
python3 experiments/native-match/verify.py "$(command -v kvist)"
python3 -B experiments/native-match/typed/verify.py
```

The [typed comparison](typed/README.md) builds three compilers in a
temporary directory. The ordinary and typed builds use unmodified Kvist
sources. The third copy adds experimental union inspection, type
resolution for declared members and diagnostics at the offending operand.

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

A **constructor pattern** could mirror the syntax used to create the event.
This sketch uses the union's field name to select its payload.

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

A **payload pattern** could instead use the type names already used in
`case`. This avoids repeating the union constructor but makes a rename of
the payload type visible at every use. A change to a union field name
would have the opposite effect.

```clojure
(match event
  (Account :active true :profile (Profile :role .Admin :name name)) name
  (Account :active true) "member"
  (Account) "inactive"
  (int 0) "first"
  (int _) "retry"
  _ "empty")
```

The constructor version keeps `(Event :retry 0)` unambiguous. In the
payload version `(int 0)` resembles a conversion and `(Account)` needs
a rule for an empty field list. Prefer the constructor version for review.
In both versions an omitted field would be unconstrained, regardless of its
constructor default. Plain names would capture and `_` would discard.
Keep explicit comparisons against existing variables in ordinary code
until there is a separate decision on guards. Keep `:keys` for Data.

## What the private macro checks

The standard build uses a [handwritten schema](schema.kvist). The
[shared expansion](patterns.kvist) emits one `case` and preserves the
source order of arms within each variant. A capture is bound only inside
the selected arm. The final `_` covers the empty union and any remaining
payloads.

The macro rejects an arm when an earlier pattern on the same variant
already covers it. This includes nested fields in a different order.
Several earlier arms can also cover one later pattern. In this example,
the first two arms already handle every administrator.

```clojure
(event-case event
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
a copy. The standard compiler reports errors at the macro call. See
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
