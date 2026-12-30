# Where constructor patterns need compiler support

From the repository root, with Git, Python 3 and Odin available, run

```sh
python3 -B experiments/native-match/typed/verify.py
```

[The driver](verify.py) builds each compiler from a temporary copy of
`src` with a private cache. The first three expand the same
[pattern planner](../patterns.kvist) written in Kvist. The supplied
[schema](../schema.kvist) is the only part of the Event example that
changes between runs. A fourth isolated build runs the
[constructor syntax trial](#matching-an-expression). Public `match` still handles Data.

| Compiler | How the macro gets its declarations | What changes when the model grows |
|---|---|---|
| Standard | Lists of fields, enum members and payloads in the macro | The new `:badge` field is unknown |
| [Typed macros](schema.kvist) | `type.fields` for records and `type.variants` for enums, plus two handwritten Event payloads | A nested Badge and `.Guest` work. Matching the new `:note` variant fails |
| [Patched typed macros](candidate/schema.kvist) | The same helpers plus `type.payloads` and `type.member-type` | All three additions work. A [second union](candidate/second.kvist) uses the same planner |

The [inspection patch](candidate/inspect.patch) applies to the two
candidate builds. It reuses the parser for `defunion` to expose rows such as
`[timed-out int]` in declaration order. It also tests `error-at`, a way
for a typed macro to report a problem at a caller operand. The third
operation resolves a member type across package boundaries. A fourth,
`type.subject`, follows a function parameter's declared type. All four
operations exist only in the patch. The third build exposes them
through the [comparison macros](candidate/selectors.kvist). The
[planner](../patterns.kvist) handles parsing, coverage and lowering in Kvist.

## What runs

The [Event example](../main.kvist) checks a native `case` against the
macro for seven inputs. It counts subject evaluations and selected
results independently, then checks interleaved arms in another function.
The driver requires identical `macroexpand` output and byte-identical
generated Odin across the three builds. Each build checks 15
invalid patterns, 108 reachability decisions and two capture lifetimes.
Returning a view of deferred storage fails. Copying the captured name
succeeds.

In a single REPL session per build, a declared function and an inline
pattern both return `17`. A bad tag is rejected and the previous function
still returns `4` on the empty union.

In the patched experiment a caller can also pass the union as an
explicit `Type` parameter. This is a private comparison spelling.

```clojure
(payload-case Reply reply
  (Reply :received (Record :level .Critical :code n)) n
  (Reply :received _) -1
  (Reply :timed-out n) (+ n 10)
  _ 0)
```

The union type lets the macro check tag names. It only requests a
payload type for variants with an explicit arm.

### Inferring a declared subject in the private compiler

The [subject example](inferred/subjects.kvist) imports an
[API alias](inferred/api/api.kvist) for an alias in the model. In the
patched build the macro can read the annotation of a direct parameter.

```clojure
(defn- delayed [value: api.Answer] -> int
  (subject-case value
    (api.Answer :timed-out n) n
    _ 0))
```

The private `type.subject` operation reads the current function's
parameter vector at a direct call site. It can follow the same parameter
through `do` and the bodies of simple `let` forms. For example, `nested`
binds a fallback and still matches the original `value`. The trial checks
the actual argument and its visible named type in the original source.
A binding that shadows `value`, a local copy, a nested function, a loop,
destructuring or an arbitrary call expression stops inference. Use
`payload-case` with an explicit type for other expressions in this trial.
Both macros remain private experiments.

The candidate now resolves `type.subject` before introducing its own
generated temporary. The planner then matches that temporary using
the type already obtained from the caller. Two wrapper tests show why
order matters. One macro replaces `value` with a different union whose
timeout is 73. A second macro creates a fresh name and leaves the
caller's timeout of 42 intact. The explicit cases return 73 and 42
respectively. The inferred form refuses both generated calls, even
when the spelling and the source location of the argument survive.
This deliberately stops short of reconstructing lexical identity from
a name or source span after expansion.

The model also exports a union with a [private payload](inferred/private.kvist).
A final `_` covers that variant as well as the empty union. The caller
generates a switch on the visible integer payload and a default branch,
with no hidden type name or field read. A wildcard-only match evaluates
its subject once. Writing an explicit arm for the hidden tag still
requires a visible payload type, even if its inner pattern is `_`.

These cases run with both a local planner and an imported planner. The
driver also checks a bad tag against the caller's spelling when a
transitive import introduced another name for the same model.

## Imported types and private declarations

The [importing package](imported/main.kvist) aliases an
[imported union](imported/model/model.kvist). Its payload and the
payload's enum field are also aliases. Three local types with the same
names as declarations in the model test whether lookup uses the right
package. The same program matches a private union declared locally.

```clojure
(def Local-Reply m.Alias-Reply)

(defn score [reply: Local-Reply] -> int
  (payload-case Local-Reply reply
    (Local-Reply :received (m.Alias-Record :level .Critical :value n)) n
    (Local-Reply :received _) -1
    (Local-Reply :timed-out n) (+ n 10)
    _ 0))
```

Rebuilding a symbol from a row's text loses the original import
qualification. Passing the row's type token directly retains the owning
record's declaration identity. The candidate's `(type.member-type row)`
uses a row from `type.payloads` or `type.fields`. It resolves the child
and checks visibility at each link in the alias chain. The field row
itself remains available for a diagnostic note. The caller must use
the payload type spelling from the declaration, including the alias.
Each row currently needs a single named type.

The driver rejects a fabricated row, an imported private union, its
internal spelling, an alias to the private union and two public unions
that would expose a private payload directly or through an alias. The
planner emits a case for every payload, so even a wildcard on that tag
needs a visible type. A production design should decide whether to skip
unmentioned private payloads and let the fallback handle them.

Changing `value` to `other` in the imported record or `Critical` to
`Critikal` in the imported enum invalidates the unchanged caller. The
diagnostic points to the caller's stale operand. The enum error also
points to the field declaration in the other package. Restoring the
model recovers the prior cache entry. In this patch, `source` on a
resolved imported type displays the package spelling, for example
`m.Alias-Level`. The original form still expands with its internal
identity, such as `m__Alias-Level`.

The [delivery example](imported/delivery.kvist) follows a second
[imported union](imported/model/delivery.kvist) through `Retry`,
`Destination` and an alias for `Policy`. A local `Destination` has a
different field type, and a local `Priority` has different variants.
Seven inputs check first-match ordering, a nested capture, the other
tags and an empty union. Changing `Urgent` to `Prompt` in the model keeps
file size and modification time unchanged. The stale `.Urgent` must get
a diagnostic with a note at `Policy.priority`, including on a warm cache.

## Importing the pattern macro

The driver compares two layouts of the same three callers. First it
puts the [planner](../patterns.kvist) and [typed helpers](candidate/schema.kvist)
in the caller package. Then it moves both files into `./planner`, exports
only `payload-case` and qualifies every call. In the patched compiler the
two layouts produce byte-identical Odin and identical expansion of the
sample call. Both run three tests with memory tracking.

```clojure
(import p "./planner")

(defn- duration [x: Task] -> int
  (p.payload-case Task x
    (Task :queued (Pending :status .Busy :size n)) n
    _ 0))
```

The [third caller](imported/jobs.kvist) supplies its private union
`Task`. Its payload is a private alias for `Job`, whose `status` field
uses a private enum. Previously the imported helper rejected `Pending`
as unavailable. The patch lets a real field or payload row carry the
caller's declaration through the helper. The name and owner of the
declaration remain separate. Foreign private declarations, including
those reached through public aliases, stay unavailable.

A [second caller file](packaged/caller.kvist) defines macros with the
same names as the entry point and two helpers. The [planner package](packaged/planner.kvist)
also declares incompatible types with the same names as the caller's
types. The qualified macro uses its own helpers and the caller's type
in this fourth tracked test. Direct access to a private helper, guessing
a caller type by name and fabricating a member row are rejected.

Changing the arity check in the imported private planner from three to
four, with identical file size and timestamp, invalidates the untouched
caller. The error points at the caller's pattern. Restoring the planner
recovers the cache entry. In one REPL session the imported macro returns
`16`, rejects `.Stale` at the exact operand range with a note at
`Job.status`, then runs the existing `duration` function and returns `7`.

## Diagnostics

The [modified declarations](edited/model.kvist) live in a different file
from [the pattern](edited/main.kvist). Renaming `level` to `rankx`
leaves a stale `:level` in the pattern. The typed compiler locates the
invocation at line 5, column 3. The patched copy locates `:level` at
line 6, column 42. Renaming `Guest` to `Other` also tests a secondary
note at the declaration of `Profile.role`. With the patched build a
[third edit](edited/notes.kvist) removes `:note` as an accepted tag.

Each edit preserves file length and modification time. Both the package
test and single-file compiler must reject the edit with and without
cache reuse. Restoring the model must recover the previous package
cache entry. The patch checks an operand's span, kind and spelling
against the current invocation and rejects a fabricated symbol in the
probe. A production design should preserve argument provenance across
rewrites and imported macros. Long helper stacks still make diagnostics
hard to read.

## Coverage and recommendation

The planner compares the literal equalities required by each pattern.
An earlier `:active true` arm covers a subsequent arm requiring both
`:active true` and an administrator role. A capture adds no condition.
The diagnostic points to the later arm in the patched build.

Several earlier rows can also cover the new arm. The planner picks a
boolean field tested earlier and still free in the target. It proves
the target with that field fixed to `true` and again with it fixed to
`false`. Both partitions must be covered. It tries up to four splits
along any path, at most sixteen leaves. If it runs out of splits it
keeps the arm. This bound limits the work done by the macro and can
miss unreachable arms. It never reorders arms or changes the generated
tests for accepted programs.

A pattern that fixes `:role .Admin` needs only the administrator rows.
A wildcard on `:role` could also receive an undeclared discriminant.
The [runtime test](../main.kvist) constructs `(Role 17)` and checks
that it reaches the catch-all login arm after `.Admin` and `.Member`.
A zero-initialized `Event` instead reaches the final `_`. Require this
last arm for every union, including when all declared tags have already
been handled. This preserves [native enum defaults](../../exhaustive-case/README.md#coverage-boundary)
and keeps the empty union distinct from every payload.

The [truth table](../verify.py) enumerates both boolean fields and
three role values, including one unknown. Four sequences of earlier
arms are each paired with all 27 target patterns over these fields.
The macro rejects the target precisely when all its possible inputs
in the table were already covered.

Keep the ordering, field traversal and capture rules in Kvist.
A final wildcard needs no private payload type. An explicit arm for a
private tag still needs a separate design decision.

## Matching an expression

The [fourth build](constructors/match.kvist) accepts a constructor in
the first arm of an ordinary `match`. The [exercise](constructors/main.kvist)
matches a call with a side effect, an alias of a local, a shadowed
parameter inside a nested function and a binding introduced by a macro.

```clojure
(defunion- Decision [retry: m.Retry delay: int])

(defn- wait-time [decision: Decision visits: ^int] -> int
  (match (observed decision visits)
    (Decision :retry (m.Retry :attempts 0)) 10
    (Decision :delay n) n
    _ -1))
```

The first constructor supplies the union declaration for planning.
The planner saves the expression in an unannotated local. After macro
expansion, Odin infers the actual type in its lexical scope. A generated
`#assert` compares that type with the first constructor's type before
the native switch. This avoids a second evaluation and adds no runtime
type test. It also rejects a bare payload that an annotated assignment
could implicitly wrap, and a different union with identical payload
types. Aliases of the same type work.

The [dispatch patch](constructors/dispatch.patch) selects this path
only when the first pattern starts with a symbol and a keyword. It
reserves `kind` and `as` for Data. The other Data patterns and their
diagnostics keep the original path, including a wildcard-only match.
Native matches need at least one constructor and a final `_` for the
empty union. The planner uses the ordinary package rewriter to keep
helper names out of the caller's scope.

The driver also verifies multi-field captures, nested aliases, expression
position, invalid tags, reachability, private payload visibility and an
imported enum edit with unchanged file size and modification time.
A type mismatch is reported by Odin during `check` or `test`. Inspecting
the generated source with `compile` alone will show the assertion.
An invalid scalar subject can also produce an Odin type-switch error.
The trial needs a diagnostic strategy for these cases before promotion.

To use only this trial with an existing package, build it into an empty
temporary directory. Run commands from the repository root and pass
the path of a test entry point in place of `path/to/main.kvist`.

```sh
trial="$(mktemp -d)"
python3 -B experiments/native-match/typed/verify.py --constructors "$trial"
KVIST_ROOT="$trial/candidate/src/kvist" KVIST_CACHE_DIR="$trial/cache" \
  "$trial/candidate/kvist" test path/to/main.kvist --track-memory
```

Only the staged compiler and its matching copy of `kvist:core` contain
this experiment. The driver leaves the caller and the installed compiler
untouched.
