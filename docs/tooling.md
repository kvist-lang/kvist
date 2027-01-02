# Tooling

The `kvist` CLI compiles Kvist source to Odin and maps Odin diagnostics back to
Kvist source where source-map information is available.

## Working with a coding agent

Give the agent a source file, the behavior to change and a way to verify
it. For example, ask it to change the [invoice report](README.md) so that
a paid invoice counts only when its amount meets a minimum. Specify
whether an amount equal to the minimum counts.

From the repository root, find the signature and its callers before
editing. Limit the search to the example directory for this exercise.

```sh
file=examples/collections/paid-total.kvist
./kvist lookup "$file" paid-total
./kvist references "$file" paid-total --root examples/collections
./kvist check "$file" --ownership-audit
./kvist run "$file"
```

The original signature is `(paid-total [rows: []Invoice] -> int)` and the
program prints `165`. After adding an inclusive minimum of `100`, the same
three invoices should total `120`. If the new signature is
`(paid-total [rows: []Invoice minimum: int] -> int)`, check the boundary
and an empty slice after updating the caller.

```sh
./kvist eval "$file" '(paid-total [(Invoice 100 true) (Invoice 101 false) (Invoice 99 true)] 100)'
./kvist eval "$file" '(paid-total ([]Invoice []) 100)'
```

Expect `100` and `0`. The first check catches a strict comparison,
an ignored payment flag and a missing threshold. To verify the storage
cost, inspect `./kvist compile "$file"` for a single loop with no
intermediate collection.

Use [symbol queries](#symbols) for callers, [ownership inspection](#ownership-inspection)
for resource questions and [expansion](#evaluation-and-expansion) for
generated code. Check the affected tests and review the diff. The
reference index has limits around generated bindings, and a successful
ownership audit does not establish that arbitrary native code is safe.

The [change fixtures](../benchmarks/agent_changes/README.md) exercise the
invoice task, a borrowed return, cleanup on failure and an imported
encoder. The [session runner](../benchmarks/agent_changes/README.md#measuring-complete-sessions)
can replay saved candidates and count the cost of failed attempts.
In the
[typed macro experiment](macros.md#typed-macro-parameters-and-comptime),
`lookup` and `xref` identify the destination argument of a supported
generator. `references` from that argument finds callers across package
aliases. Looking up the generator itself finds the macro definition.
Only direct, unshadowed declaration names are discoverable this way.

## Commands

```sh
kvist compile file.kvist -o file.odin
kvist build file.kvist --out dist/app
kvist check file.kvist
kvist frontend-check file.kvist
kvist run file.kvist
kvist test file.kvist
kvist explain KVO004
```

`compile` writes generated Odin. `build`, `check`, `run`, and `test` invoke
Odin. `frontend-check` reports Kvist diagnostics without running the Odin
checker. Use `check` to validate the generated Odin too.

Test selection and memory tracking are optional:

```sh
kvist test file.kvist --names test_one,test_two
kvist test file.kvist --track-memory
```

## Evaluation And Expansion

These commands use the imports and declarations from a source file:

```sh
kvist eval file.kvist '(form)'
kvist expand file.kvist '(form)'
kvist macroexpand file.kvist '(form)'
```

`eval` compiles and runs the form. `expand` prints generated Odin.
`macroexpand` prints Kvist after macro expansion.
Use `eval --check` to validate without running and `eval --no-print` to suppress
automatic result printing.

## REPL

Start a persistent session using a Kvist source file as its package context:

```sh
kvist repl file.kvist
```

Forms submitted to the REPL use the normal Kvist compiler. Successful
definitions and supported typed values are available to later forms; `:reset`
clears the session and `:quit` stops it.

Editor clients use the same session through an editor-neutral JSONL protocol:

```sh
kvist repl file.kvist --protocol jsonl
```

See the [REPL guide](REPL.md) for session behavior, editor integration, and
attachment to running applications.

## Symbols

Human-readable documentation:

```sh
kvist doc file.kvist symbol
```

Editor-oriented queries:

```sh
kvist lookup file.kvist symbol
kvist complete file.kvist prefix
kvist xref file.kvist symbol
kvist references file.kvist symbol
kvist symbols file.kvist
kvist editor-symbols file.kvist
kvist imported-symbols file.kvist
kvist package-symbols kvist:arr arr
kvist builtin-symbols
```

Use `--source PATH` with `editor-symbols`, `complete`, `lookup`, `doc` or
`xref` to replace one file in memory for a single query. Pass the real
file name as the input and the unsaved text as the replacement.

```sh
kvist complete widgets/main.kvist fre --source /tmp/buffer
kvist xref widgets/main.kvist fresh --source /tmp/buffer
```

Both queries see the same siblings and report locations in
`widgets/main.kvist`. A name deleted in the buffer disappears immediately.
Omit `--source` to query the disk version again. The editor can skip a
broken sibling while the compiler's package checks remain strict.

Machine-oriented symbol commands print tab-separated rows with declaration
kind, name, location, signature, documentation, and source file.
For a `defprotocol` declaration, `protocol` identifies the group and `method`
identifies each callable signature. These rows describe the source even
when the compiler requires an experimental build to compile the declaration.
Use `lifetimes --calls` to see which implementation a compiled call selects.

For bare names, `doc` and `lookup` prefer explicit `:refer` imports over
automatic core helpers. For example, when a file refers to `count` from
`kvist:arr`, use `doc` with `core.count` to read the core macro instead.
For automatic collection operations, `doc` names the public `kvist:core`
API. The location and `xref` point to its implementation in the installed
`coll` directory.

`xref` finds definitions. `references` (also available as `usages`) finds
source uses and excludes declaration sites. Each command prints one
tab-separated row per location.

| Command | Location | Second column | Third column |
| --- | --- | --- | --- |
| `xref` | `absolute-file:line:column` | declaration kind | name |
| `references` | `absolute-file:line:column` | spelling at the use | source line |

Positions are one-based. Columns count UTF-8 bytes, as in compiler
diagnostics. An unused declaration produces empty `references` output
with a successful exit status.

Without a position the name resolves in the file's top-level context.
For a particular occurrence, supply both `--line` and `--column`. For
example, in the [parcel program](../examples/language/match.kvist),
the same name appears three times in this arm.

```clojure
    (Event :arrived (Parcel :express true :city city)) city
```

```sh
# The keyword points to the field in Parcel on line 3.
kvist xref examples/language/match.kvist :city --line 8 --column 43
# The result points to the capture in the same arm at column 49.
kvist xref examples/language/match.kvist city --line 8 --column 56
# Start at the capture to find its use at column 56.
kvist references examples/language/match.kvist city --line 8 --column 49
```

Each `match` arm has its own scope, for both Data and native patterns.
Nested constructor keywords link to struct fields and union variants,
including through imports and simple type aliases. Finding uses from a
field or variant declaration includes named constructors as well as
patterns. Emacs uses the same positions for `M-.` and `M-?`.

The source index covers `.kvist` files below the nearest Git root, or the
input's directory outside a Git project. Use `--root DIR` to choose another
search scope. Hidden directories, build output, generated `.packages`
trees and symlinked directories are skipped. The input file is always
included. Editors can pass `--source PATH` with a position to use a
read-only buffer snapshot while retaining the file's identity and import
context. Other files are read from disk.

```sh
kvist references app/main.kvist service.fetch --root .
kvist usages app/main.kvist value --line 12 --column 9
```

Positional `xref` and `references` parse source without compiling the
application or executing macros. They track imports, aliases, `:refer`,
dot/slash qualification, function and macro parameters, `let`, result-binding
conditionals, loops and compact native type annotations. They skip comments,
strings, discarded forms, quoted data and unparseable unrelated files.
Executable unquotes are included. An invalid input is an error.

The index does not infer the receiver type of an ordinary field access
such as `parcel.city`. Enum members, arbitrary macro-generated bindings and
raw Odin bodies remain outside its scope. Use plain `xref` without a
position for compiler-provided definitions and Odin packages.

## Protocol requirements

Inspect a generic library before any caller chooses a concrete type.

```sh
kvist requirements file.kvist
kvist requirements file.kvist --source /tmp/buffer
kvist requirements file.kvist --directory
```

For example, this function uses `first` from the standard library.

```clojure
(defn populated? [xs: $C] -> bool
  (let [[_ ok] (first xs)] ok))
```

The report says `C` requires `Reducible` and gives the path
`populated? -> first -> Reducible`. The evidence points to `first`.
The [lookup example](../experiments/core-foundations/requirements/README.md)
has two requirements on different variables. Its receiver needs `Lookup`
and its returned value needs `Printable`. This example needs `KVIST_EXPERIMENTAL_EXTENSIONS`. For one
[explicit protocol constraint](protocols.md), use the standard compiler.

The tab-separated output starts with a header.

| Columns | Meaning |
|---|---|
| `file`, `line`, `column`, `declaration` | The function name in the requested file |
| `kind` | `declared` for a signature or `inferred` for a use in the body |
| `subject`, `protocol` | Type variable without `$` and the required protocol. Names are qualified when two protocols in the declaration share a name. |
| `target_file`, `target_line`, `target_column` | The signature annotation, method or call that supplies the evidence, possibly in another file |
| `detail` | A path from the declaration to the requirement |

Positions use one-based lines and UTF-8 byte columns. `--source` supplies
the contents of the requested file while keeping its path, siblings and
relative imports. In Emacs, `C-c g r` uses the current buffer. Prefix it
with `C-u` for all declarations. Press `RET` to visit evidence and `g`
to refresh after an edit.

The compiler expands and lowers the program, then follows known generic
variables through calls, named results, callback signatures and local
bindings. It reports one example per declaration, variable and protocol.
A declared requirement takes precedence. The analysis skips ambiguous
method groups, anonymous function bodies and `match` arms. An empty
report cannot prove the absence of requirements. Use
[call inspection](#inspect-individual-calls) to see concrete implementations
and `kvist check` to validate the application.

## Ownership Inspection

Show inferred ownership at procedure boundaries:

```sh
kvist lifetimes file.kvist
```

The report marks relevant parameters as borrowed or consumed and results as
borrowed, owned, or unknown.

With `KVIST_EXPERIMENTAL_EXTENSIONS` enabled, the [owned group
trial](../experiments/owned-groups/README.md#inspect-the-cleanup) also shows
which procedure releases a nested result. Look for the generated symbol
and the location of its definition. A named result such as `rows` gets its
own line. The compiler follows forwarding functions across imports and
reports conflicting cleanup paths when it cannot select one destructor.

### Trace local storage

```sh
kvist lifetimes file.kvist --locals
kvist lifetimes file.kvist --locals --source /tmp/buffer
kvist lifetimes file.kvist --locals --directory
```

Use `--locals` to follow a particular binding through a procedure.
After the filename, `--locals`, `--directory` and `--source PATH` can
appear in any order. For example, saving a view before replacing it
preserves the original borrow.

```clojure
(defn saved [input: []int] -> []int
  (let [items: []int [1 2 3] previous items]
    (set! items input[:])
    previous))
```

The `initializer` for `items` points to the literal. The `copy` for
`previous` points back to the binding of `items`. The `reassign` changes
only `items`. The return of `previous` still escapes the literal's storage.
The report shows a definite KVO005 diagnostic at the return with the same
origin as the note from `kvist check`. This lets you inspect later functions
even when a local escape prevents a build. Use `kvist check` for validation.

The command prints one tab-separated row per event in source order. Lines
and UTF-8 byte columns start at one.

| Columns | Meaning |
|---|---|
| `file`, `line`, `column` | The event in the requested file. Writes point to the value expression. |
| `declaration`, `local` | Procedure and local name, including tracked field paths. |
| `binding_line`, `binding_column` | The binding, distinguishing shadowed names and siblings in a result pattern. Diagnostic rows point to the storage origin, which may be a literal in a later assignment. |
| `kind`, `detail` | The operation and a short source excerpt, origin, cleanup obligation or diagnostic, followed by any known branch conditions. |

In the [Vev fallback](../experiments/data-integer-ranges/generated/vev/fallback/main.kvist),
the same `row.items` appears in a transfer and a deletion. Both rows
refer to the binding at 14:10. Look at the end of `detail` to tell
which path runs each operation.

| Location | Kind | Detail |
|---|---|---|
| 15:24 | transfer | `Return [hit? at 15:11 true]` |
| 16:13 | delete | `row.items [hit? at 15:11 false]` |

The test at 15:11 sends control to the return on a hit. Only a miss
can reach the delete. If you omit the explicit delete, the report shows
`Always on Fallthrough (Synthetic) [hit? at 15:11 false]` at the binding.
Here `Always` applies to that exit alone.

For a reassigned owner, read the `from` locations on a delete, transfer
or cleanup row. In the [Vev work-array example](../experiments/data-integer-ranges/generated/vev/README.md#a-remaining-warning-about-the-final-work-array),
the important rows are

| Location | Local | Kind | Detail |
|---|---|---|---|
| 7:9 | current | diagnostic | `KVO002 unreleased local` |
| 13:17 | current | delete | `current (from 7:17 or 10:26 via 14:23) [[i steps] at 9:10 iteration]` |
| 14:23 | next-current | transfer | `Store to current at 14:15 [[i steps] at 9:10 iteration]` |
| 17:5 | current | cleanup-needed | `Always on Return (Tail) (from 7:17 or 10:26 via 14:23)` |

With zero iterations, `current` still holds the value created at 7:17.
Each iteration deletes the old value and assigns the buffer created at
10:26 through the right-hand side at 14:23. The final iteration leaves
that buffer in `current`. Adding `(delete current)` after the last read
moves the same two possible origins to the explicit delete and clears
KVO002. A KVO004 diagnostic at a `set!` target instead describes the
value that may still be live **before** the assignment.

These are source locations for possible values. A dynamic array can
allocate or grow later, for example at an append marked `invalidate`.
The report follows control-flow edges and direct ownership transfers.
It cannot determine the iteration count or prove that every combination
of branch conditions can occur. A transfer destination can be a
tracked binding, the left side of `set!` or the head of a consuming
call. The report omits destinations it cannot locate.

Nested conditions appear in the order taken. After branches rejoin,
only conditions shared by all incoming paths remain. A loop body can
show an iteration or a true test. A multiway arm can show its body
location. These labels describe the control flow in the ownership graph.
A missing label can mean the condition has no source location, or the
graph has no separate block for that decision. A recorded test describes
its value when evaluated, even if the variable changes later.

`last-use` marks the last tracked read in source order, including a return
or transfer. Different branches can execute different reads, and a loop can
repeat them. A `copy` records a value or descriptor copy and can preserve a
borrow. An `escape` records a value leaving the scope. Check the `diagnostic`
rows to distinguish proven local storage escapes from possible ones.

`acquire`, `transfer`, `delete`, `defer` and `invalidate` describe ownership
events. `cleanup-needed` records a verified cleanup obligation for an exit.
Synthetic exits use the binding location. Inspect generated Odin to see how
the obligation is discharged. The report covers bindings and fields tracked
by ownership lowering. It can omit uses, including inside generated code
and Data destructuring. An empty report gives no safety guarantee.

In Emacs, `C-c g l` inspects the enclosing declaration in the unsaved
buffer. Use `C-u C-c g l` for the whole file, `RET` to visit an event and
`g` to refresh after editing.

### Trace storage inside an array

`element-storage` rows describe one operation on a tracked array.
The path `rows[].items` means the dynamic buffer in the `items` field
of a row. Consider copying the rows and then freeing the old array.

```clojure
(for [candidate current]
  (arr.push! out candidate))
(delete current)
```

| Operation | Detail |
| --- | --- |
| Append the row | `out[].items shares storage with current[].items` |
| Release the old array | `delete of current does not release current[].items` |

Here the second line explains why the copy can still use its buffers.
If you discard the rows instead, check whether another owner will free
each inner array. A visible helper that iterates over the elements and
deletes a field before deleting the container gets a separate entry.
If an element in that field holds yet another dynamic array, the report
shows where the delete stops.

This inspection covers direct iteration, whole-row appends and simple
deletes. It follows fields in records stored by value up to a bounded
search. It stops at pointers, slices, hidden helpers and transformations
whose results might be different rows. The report cannot decide which
side of a copy should own a shared payload. It adds no cleanup. Compare
the [tracked tuple tests](../experiments/data-integer-ranges/generated/vev/binding/README.md#inspect-the-two-deletes).

A fresh array can still contain old descriptors. When the compiler can
see a builder, look for a pair of observations like these.

```text
current[].items rebuilt by clone-binding from binding.items
current[].items[].value.items shares storage with binding.items[].value.items
```

The new item array is independent. Releasing the inner payload through
one copy can invalidate the other. If a visible helper rebuilds the
payload in only some branches, the report names those branches and
describes the fallback. See [two builders with the same signature](../experiments/data-integer-ranges/generated/vev/binding/README.md#compare-the-two-builders).
These observations describe individual writes. They do not establish
exclusive ownership of the entire result.

### Inspect individual calls

To see which declaration Kvist chose at each use in a file, run

```sh
kvist lifetimes file.kvist --calls
kvist lifetimes widgets/view.kvist --calls --directory --source /tmp/view.kvist
```

Like `--locals`, `--calls` can inspect an unsaved buffer. In the second
command the compiler reads the text from `/tmp/view.kvist`, resolves
imports relative to `widgets/view.kvist` and includes sibling files from
`widgets`. The report uses the project path and positions in the buffer.
The project file need not exist yet. Omit `--directory` to inspect one
source file and its imports. Choose one of `--calls` and `--locals` per run.

For example, `(filter odd? xs)` on a native slice and `(filter keep? values)`
on `Data` can appear on the same line. Both rows have `filter` in the `call`
field. The `column` field distinguishes the two uses. The `declaration`
field gives `native-filter` and `filter`, respectively.

The command compiles through Odin source generation without running the
program. It prints a tab-separated header and rows in source order. The
first four fields (`file`, `line`, `column`, `call`) locate the original
spelling. After `kind`, the fields `declaration`, `target_file`, `target_line`
and `target_column` identify the Kvist definition, including across imports.
Positions are one-based and columns count UTF-8 bytes. The last two fields
give the generated `symbol` and any additional `detail`. The symbol
matches flat compilation. Package builds may number specializations
differently. Use the declaration and source location to compare builds.
For a generated declaration, the target can point to the macro invocation
that created it.
For example, a generated fixture helper points to `t.use-fixtures`.

| Kind | What the target identifies |
| --- | --- |
| `direct` | A procedure called directly, possibly through a generated specialization. |
| `selected` | The overload member Kvist selected. |
| `group` | An overload group whose final selection is left to Odin. |
| `signature` | The one viable member that supplies an ordinary overload's named result types. Its `symbol` is still the emitted group. |
| `implementation` | The implementation supplied for an operation such as `Reducible`, or an iterator used by a consumer. |
| `forward` | A unary generic procedure whose whole body returns its argument unchanged. |
| `borrow` | A procedure or library step that can return a borrowed value. |
| `view` | A result that borrows or may borrow from an argument under an experimental external lifetime contract. |
| `end` | A call that ends or may end the lifetime of an external owner. |
| `owned` | A named result that requires its own deletion. |
| `uncertain` | A named result mixes allocation and borrowing, or a reassignment prevents a fixed origin. |
| `cleanup` | The destructor responsible for a nested result, including one forwarded by a wrapper. |

In the [indexed lookup](../experiments/functional-vev/indexed-calls/README.md),
`(v.referrers account u.account)` has a `group` row for `referrers`
and a `signature` row for `from-entity`. Both show `v__referrers` as
the generated symbol. The signature gives the ordered result types
`(v__q__Entities, v__Read_Error)`. The subsequent `count` uses the
implementation for that collection. Where several members remain
possible, the compiler can still infer common types without attributing
them or a borrow to any one member.

In Emacs, use `C-c g c` to inspect the enclosing form, `C-u C-c g c`
for the whole buffer, and `RET` to visit a result. Refresh with `g`
after editing. The command includes unsaved changes. Ordinary `M-.`
continues to follow the name at point.

One use can have several rows. For `(identity xs)` the `direct` row
locates the procedure. A `forward` row says `result is argument 1 (xs)`.
An expression such as `(identity (map twice xs))` has no argument name.
The proof also works for a matching named argument and a user procedure
with the same body. A `$T -> T` signature alone proves nothing about
the result’s origin. A forwarded slice can be borrowed and a forwarded
fresh array can require cleanup.

A `direct` row can also have a
`borrow` row at the same position with detail such as
`result may borrow argument 2 (y)`. For a library step, the detail can say
`[]byte from s.buffer until next feed, finish or close`. If a named transform
includes this step, each use gets its own row. Library steps and nested
result cleanup require `KVIST_EXPERIMENTAL_EXTENSIONS`.

With [external owners](ownership.md#experimental-external-owners)
enabled, the dispatch row stays in the report. A separate row points to
the same declaration and symbol for each effect. For example, in the
[conditional close](ownership.md#experimental-external-owners) example
the report includes the following details.

| Call | Kind | Detail |
| --- | --- | --- |
| `(open-view (addr pool))` | `view` | `result borrows argument 1 (pool)` |
| `(reset-pool pool)` inside the helper | `end` | `ends lifetime of argument 1 (pool)` |
| `(reset-if (addr pool) flag)` | `end` | `may end lifetime of argument 1 (pool)` |

Read each effect at the call site. The inner call closes the pool whenever
it runs. The outer call can skip it. A result forwarded by a helper says
`may borrow` and can have one row per possible source. Argument numbers
count supplied values in source order, skipping keyword labels. An Odin
group gets a `view` row only when the viable members agree on the inputs.
A possible close in even one member merits an `end` row. An absent row
does not prove that an opaque handle is live.

A new native map can own its buckets while borrowing string keys.
For example, `(c.select-keys :keys requests :source scores)` can report
`result keys borrow argument 1 (requests)`. This identifies the source of
the key bytes. Similarly, `(coll.count-by data.string rows)` reports
`result keys borrow argument 2 (rows)`. The [return check](../tests/compiler_projected_keys_test.odin)
uses the same argument mapping. The map's values may have separate
lifetime requirements.

For a direct multiple return, read the result name on each row. For
example, one call can report `result copy requires delete` and
`result view borrows argument 3 (xs)` at the same source position.
The number counts argument values as written, including any reordered
named arguments. A slice of `xs` still points into its storage.
The [compiler tests](../tests/compiler_named_origins_test.odin) compare
these rows with the warning location and the generated cleanup.

If different branches borrow different arguments, keep each `borrow`
row. A call may report both `result window may borrow argument 2 (ys)`
and `result window may borrow argument 3 (xs)`. The corresponding
procedure report uses formal parameter names. Symbol and editor details
use zero-based declaration indices. For example, `result-owned=0`
identifies the first result, and `result-may-borrow=1:0` and
`result-may-borrow=1:1` identify the first two parameters as possible
sources for the second result. A single known source uses
`result-borrowed=1:1`. Mixed ownership gives `result-uncertain=1`.
If a reassigned local blocks the proof, `result-reassigned=1:tmp`
identifies the second result and the local `tmp`. The `uncertain` row
in the call report names the write. Possible sources remain visible.
See the [forwarding tests](../tests/compiler_forwarded_origins_test.odin)
and [reassignment tests](../tests/compiler_generic_origins_test.odin).

A generic call can report the [protocol methods](protocols.md) reached
through its specialized body. The standard build reports the method and
selected adapter for a single explicit constraint. The wider extensions
build supports multiple requirements. Its [combined report](../experiments/core-foundations/combined/README.md#p74-inspect-both-requirements)
gives one `direct` row for `report.forward` and two `implementation` rows.
The `detail` field of the printer row reads
`report.forward -> write-later -> Printable.print-to`. Its target is
the `print-version` declaration. This describes a compile-time choice.
A branch can skip the call at runtime.

Group rows by file, line and column. Keep every row at that position
and use `kind` to distinguish the caller from the implementations.
The compiler follows concrete specializations and stops on cycles.
If a value method is missing, the diagnostic identifies the calling
expression and a note shows the path to the library requirement.

Only calls with a known Kvist target are reported. Local function parameters
and raw Odin calls have no such declaration. Use [references](#symbols) to
find source uses without compiling.

### Ownership warnings

Add `--ownership-audit` to compilation commands to include conservative
ownership warnings that are hidden by default:

```sh
kvist check file.kvist --ownership-audit
```

A proven [local array escape](ownership.md#views-into-local-arrays) fails
`frontend-check` and `check` with `error[KVO005/invalid-borrow-lifetime]`.
The JSONL REPL reports the code, name, definite confidence and a separate
note for the storage origin. Editor ranges include the submitted source
offset. Other KVO005 diagnostics can still be warnings. Read the severity
alongside the code.

Warnings have stable codes, readable names, and confidence levels. Formatted
output includes both identifiers plus the relevant source line and caret, for
example `warning[KVO004/overwrite-before-cleanup, conservative]`. Editor JSON
keeps `code`, `name`, and `confidence` as separate fields. Ownership warnings
are suppressed when the compiler proves and emits deterministic native cleanup.

Use either identifier to get the short, stable explanation without compiling a
file:

```sh
kvist explain KVO004
kvist explain overwrite-before-cleanup
```

| Code | Name |
| --- | --- |
| `KVO001` | `discarded-owned-result` |
| `KVO002` | `unreleased-owned-local` |
| `KVO003` | `use-after-ownership-transfer` |
| `KVO004` | `overwrite-before-cleanup` |
| `KVO005` | `invalid-borrow-lifetime` |
| `KVO006` | `delete-of-borrowed-value` |
| `KVO007` | `defer-inside-loop` |
| `KVO008` | `automatic-cleanup-not-proven` |

## Packages

`kvist:*` imports resolve from:

1. `KVIST_ROOT`, when set;
2. the package root beside an installed `bin/kvist`;
3. `src/kvist` beside a compiler built in this repository.

```sh
kvist root
```

The compiler does not search the current application repository for shipped
packages.

### Inspect package context

```sh
kvist package-context src/widgets/rows.kvist
kvist package-context src/widgets/rows.kvist --directory
kvist lifetimes src/widgets/rows.kvist --locals --directory --source /tmp/buffer
kvist requirements src/widgets/rows.kvist --directory
```

For a direct file check, Kvist includes siblings declaring the same
package when one file is called `main.kvist` or has the directory's
name, such as `widgets/widgets.kvist`. Without either entry point,
imports from siblings can be missing. Run `package-context` to see which
files and explicit imports participate, even when a later macro or
ownership check fails.

For example, in [Vev](../experiments/data-integer-ranges/generated/vev/README.md#check-the-producer-and-grouped-replacements)
the default report marks the `(import arr "kvist:arr")` in
`core.kvist` as `excluded` when inspecting the file containing the
caller. The `arr.push!` macro cannot expand and its argument can appear
to have no owner. With `--directory` the import participates and the
local report can trace the caller.

The tab-separated report contains `file`, `line`, `column`, `package`,
`selection`, `kind` and `detail`. Locations use one-based lines and
UTF-8 byte columns. A `file` row identifies the requested input, an
anchor or another sibling. An `import` row shows the written import
before expansion. Only explicit imports in the listed files appear.

| Selection | Meaning |
|---|---|
| `single` | The requested file stands alone. |
| `excluded` | A matching sibling is outside this single-file inspection. |
| `anchored` | A package entry point includes the files declaring this package. |
| `directory` | The explicit directory request includes the directory's source files in import order. |

The `--directory` option on these three commands uses the directory
import loader. All regular `.kvist` files must declare the same package.
The `--source` option replaces only the requested file, which may be
new. Other files come from disk. Both options preserve the requested
file's path for relative imports, locations and diagnostics. Local
lifetimes and requirements still report only declarations in that file.
Neither option changes ordinary compilation or `lifetimes --calls`.

In Emacs, use `C-c g p` to visit the package files and imports. Toggle
`M-x kvist-directory-inspection-mode` in that source buffer and refresh
the results with `g` to compare the two selections.

## Generated Files And Source Maps

Use `--generated` to keep generated Odin from `build`, `check`, `run`, or
`test`. `compile --map path` writes a source map.

```sh
kvist compile app.kvist -o build/app.odin --packages
kvist compile app.kvist -o build/app.odin --map build/app.map
```

`--packages` writes the generated package tree as well as the root unit.
When an imported `kvist:*` package includes raw Odin sidecar files, commands
that write generated Odin copy that package into
`<output>.packages/kvist-runtime`. The generated import points at this copy
instead of the compiler installation. Keep the `.packages` directory beside
the generated file when moving or building it elsewhere.

## Cache

The default cache is `.kvist-cache`. Set `KVIST_CACHE_DIR` to use another
location.

```sh
kvist check app.kvist --explain-cache
kvist cache inspect
kvist cache clear app.kvist
kvist cache clear
```

`frontend-check`, `check`, `build`, `run`, `test` and `compile --packages`
share a cache of generated package graphs. A frontend check can prepare
the graph for a subsequent build. The build still invokes Odin. Plain
`compile` emits one flattened file and bypasses this cache.

After a source edit, `--timings-json` can report a graph miss and a
positive `packages_reused` count together. That count covers generated
packages. Separately, `imports_reused` tells you whether Kvist loaded
resolved imports and expanded library declarations while compiling the
edited program. An exact graph hit skips this step, reports
`imports_reused: false`, replays warnings and loads source maps on demand.

For core collections, a graph miss counts the full
packages checked and emitted or reused before linking. An exact hit counts
the packages in the saved graph. A native pipeline can therefore report
four packages on a cold build and three on a hit. The linked graph omits
the unused Data implementation. The reusable library entry still includes
it for a later edit that changes the receiver type.

The frontend timings distinguish saving an import snapshot
(`import_publish`) from checking package inputs (`package_validation`),
reading and writing generated packages (`package_load` and
`package_publish`) and connecting them (`package_link`). Changing
`KVIST_ROOT` or redirecting an imported symlink changes the cache key.

`cache inspect` lists graph keys. `cache clear app.kvist` removes the graph
for the current version of the file and its dependencies. Other revisions
and reusable packages remain. `cache clear` removes all compiler caches
including import snapshots, packages, fingerprints and native REPL entries. Saved
evaluation output stays in place. Set `KVIST_NO_COMPILE_CACHE=1` to force
fresh translation without reading or writing compiler cache entries.

Evaluation output can be saved separately:

```sh
kvist eval file.kvist FORM --save NAME
kvist cache list
kvist cache path NAME
kvist cache rm NAME
```

## Timings

```sh
kvist check app.kvist --timings
kvist build app.kvist --timings-json build/timings.json
```

Timing reports cover Kvist compilation, cache work, Odin phases, and program
runtime where applicable.

## Emacs

The Emacs mode provides persistent native evaluation, checking, expansion,
documentation, completion, xref, typed value inspection, source-level
debugging, execution traces, conditions and restarts, and live-application
attachment through the CLI protocol. See
[the Emacs guide](../emacs/README.md).
