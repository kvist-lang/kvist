# Can a callback determine the initial recovery view?

Vev `6a2e9e8f` pins Kvist `423c28e0`. Its `db.open-view` reads a journal
once and returns both a writable session and an application-defined
view of the same revision. A visitor builds the view. A second callback
releases it on failure. Both receive a pointer to the same concrete type.

The shipped Vev API takes an explicit initial value. Eight calls in the
session tests construct an empty `Log`. The earlier compiler emitted
an out-of-scope `A{}` for a generic zero default and Odin could not infer
the type of the second callback when both were forwarded. Supplying
`(Log)` at the call site kept the concrete type available.

## Compare both APIs

From the Kvist root with the standard compiler, Python 3, Git, tar and
Odin available, run

```sh
python3 -Bu experiments/functional-vev/recovery/verify.py \
  --vev ~/Projects/vev --compiler ./kvist
```

The [driver](verify.py) uses a temporary archive and changes only the
session declaration and recovery test calls. It adds `:default (zero A)`
to the trailing `initial: A` parameter. Five callers omit the initial
value directly. Three go through [a generic forwarder](recover.kvist)
that deliberately uses `T` for the same type.

```clojure
(db.open-view (addr owner) path backend nil visit! release-log!)
```

The compiler emits a `Log{}` argument for each of the five direct calls.
The forwarder passes its own concrete type to the generated procedure
and uses `T{}`. Callback identity still matters. Two release functions
with identical signatures may have different effects.

Keep the two explicit `(prefix first)` arguments. They test that a
nonempty seed transfers to the returned view or is released on failure.
The invoice application also keeps `(OwnerLog :account account)` because
that field specifies the account to follow. A zero value cannot supply it.

## Evidence

Both the original and the modified archive pass 17 session tests and
33 invoice tests per build in debug and optimized mode with memory
tracking. The session tests cover window rotation, rejected and failed
opens, competing writes, existing prefixes and the selected journal tip.
The ownership audit still reports the known file handle at
`durable/pages/read.kvist:52`. Neither the Vev checkout nor its pin changes.

The [compiler regression](../../../tests/compiler_static_forwarding_test.odin)
also exercises a named argument after an omitted default and distinct
callback pairs with different effects. No public forwarding form is
needed in Kvist. Use the wrapper only where a domain operation benefits
from a separate name.
