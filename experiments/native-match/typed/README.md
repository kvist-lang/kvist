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
| [Patched typed macros](candidate/schema.kvist) | The same helpers plus `type.payloads` | All three additions work. A [second union](candidate/second.kvist) uses the same planner |

The [patch](candidate/inspect.patch) applies only to the third copy.
It reuses the parser for `defunion` to expose rows such as
`[timed-out int]` in declaration order. It also tests `error-at`, a way
for a typed macro to report a problem at a caller operand. Neither
primitive is in the shipped compiler. The patch contains no pattern
parser or pattern-specific lowering.

## What runs

The [Event example](../main.kvist) checks a native `case` against the
macro for seven inputs. It counts subject evaluations and selected
results independently, then checks interleaved arms in another function.
The driver requires identical `macroexpand` output and byte-identical
generated Odin across the three builds. Each build also checks 12
invalid patterns and two capture lifetimes. Returning a view of deferred
storage fails. Copying the captured name succeeds.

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
Nested type syntax is resolved through another `Type` parameter in the
local package. The helper accepts a single named type per row. Imported
and private types, multi-form types and aliases need separate tests.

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

This proof considers one earlier arm at a time. The driver also records
a limitation. After `:active true` and `:active false` the macro still
accepts an unconstrained login arm. An empty union is a separate case,
so the experiment always requires a fallback even when each named
variant has an unconstrained arm.

Keep the ordering, field traversal and capture rules in Kvist while
testing these decisions. Test whether existing type information can
supply the subject type and a complete coverage check before settling
on syntax. Keep the fallback rule explicit until the empty union has
a specified treatment.
