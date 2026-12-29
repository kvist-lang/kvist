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
```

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

The macro knows the fields of these records by hand. It expands to one
`case`, tests the constraints of each matching arm in source order and
binds captures only inside that arm. It needs a final `_` even if all
named payloads appear. It catches an arm after a catch-all for the same
variant. General coverage, guards and schema discovery remain open.

[The driver](verify.py) runs the reference and the macro together and
compiles eight invalid patterns. Two more probes check returning a
captured view versus returning a copy. The diagnostics identify the
macro call. A language feature should identify the offending pattern
or field within it.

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
