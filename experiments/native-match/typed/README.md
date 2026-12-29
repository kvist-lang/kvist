# Where constructor patterns need compiler support

From the repository root, with Git, Python 3 and Odin available, run

```sh
python3 -B experiments/native-match/typed/verify.py
```

[The driver](verify.py) builds each compiler from a temporary copy of
`src` with a private cache. All three expand the same
[pattern planner](../patterns.kvist) written in Kvist. The supplied
[schema](../schema.kvist) is the only part of the Event example that
changes between runs. Public `match` still handles Data.

| Compiler | How the macro gets its declarations | What changes when the model grows |
|---|---|---|
| Standard | Lists of fields, enum members and payloads in the macro | The new `:badge` field is unknown |
| [Typed macros](schema.kvist) | `type.fields` for records and `type.variants` for enums, plus two handwritten Event payloads | A nested Badge and `.Guest` work. Matching the new `:note` variant fails |
| [Patched typed macros](candidate/schema.kvist) | The same helpers plus `type.payloads` and `type.member-type` | All three additions work. A [second union](candidate/second.kvist) uses the same planner |

The [patch](candidate/inspect.patch) applies only to the third copy.
It reuses the parser for `defunion` to expose rows such as
`[timed-out int]` in declaration order. It also tests `error-at`, a way
for a typed macro to report a problem at a caller operand. The third
operation resolves a member type across package boundaries. All three
operations exist only in the patch. The [planner](../patterns.kvist)
still handles parsing, coverage and lowering in Kvist.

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

The union type lets the macro discover unmentioned payloads. The
experiment does not infer the type of an arbitrary subject expression.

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
model recovers the prior cache entry. Internal names such as
`m__Alias-Level` can still appear in diagnostic text.

The [delivery example](imported/delivery.kvist) follows a second
[imported union](imported/model/delivery.kvist) through `Retry`,
`Destination` and an alias for `Policy`. A local `Destination` has a
different field type, and a local `Priority` has different variants.
Seven inputs check first-match ordering, a nested capture, the other
tags and an empty union. Changing `Urgent` to `Prompt` in the model keeps
file size and modification time unchanged. The stale `.Urgent` must get
a diagnostic with a note at `Policy.priority`, including on a warm cache.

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

Keep the ordering, field traversal and capture rules in Kvist. Test
larger schemas and imported macro definitions, improve diagnostic
names and decide whether subject types can be inferred before choosing
a public syntax.
