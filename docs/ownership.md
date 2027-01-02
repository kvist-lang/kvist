# Ownership And Deterministic Cleanup

Kvist uses one control-flow ownership engine for deterministic cleanup and
ownership diagnostics. It does not add ownership annotations to ordinary
Kvist code. Explicit Odin-style cleanup remains available, while cleanup is
inserted automatically when ownership, the destructor, and non-escape are all
proven.

The engine operates on semantic events after macro expansion and ownership
contract resolution. Syntax such as `delete`, a custom `release` call, a
return, or an owned argument is lowered before the dataflow analysis runs.
Consequently, adding another spelling for an existing operation should not
require another analysis rule.

## Ownership Events

Each local ownership place has `may_live` and `must_live` facts at every basic
block boundary. Branches join with logical OR for `may_live` and logical AND
for `must_live`; loops use the same finite lattice to a fixed point.

| Event | Meaning |
| --- | --- |
| `Acquire` | A new ownership obligation becomes live. |
| `Reassign` | New owned storage replaces the value in a place. A live old value can produce KVO004. |
| `Refresh` | A callee frees and replaces a field through a pointer. The caller retains one cleanup obligation. Earlier views of the field can become invalid. |
| `Borrow` | The owned value is observed without transferring it. |
| `Copy` | Ownership facts are copied to another tracked place without clearing the source. This is reserved for values whose ownership contract permits it. |
| `Move` | Ownership moves to another local place and the source becomes empty. |
| `Store` | Ownership moves into tracked aggregate storage or leaves the local graph. |
| `Destroy` | Cleanup runs now. The ownership obligation ends and dependent borrows become invalid. |
| `Schedule_Destroy` | Cleanup is scheduled for scope exit. The value remains usable until that exit. |
| `Transfer` | A consuming call takes ownership. The local ownership obligation ends. |
| `Return` | Ownership leaves the procedure through a result. |
| `Discard` | A produced owned value is thrown away; this can produce KVO001. |
| `Call` | A sequencing point without an ownership effect of its own. |

`Destroy` is the common operation for explicit `delete` and recognized custom
destructors. The analysis does not diagnose by matching those source forms
after lowering.

### Reassigning a dynamic array

An untouched `(make [dynamic]int)` has no backing allocation. The same
holds for literal zero length and capacity. Replacing it for the first
time does not lose storage. Length alone is insufficient evidence. For
example, `(make [dynamic]int 0 8)` has eight reserved slots to release.

```clojure
(defn choose [present: bool] -> [dynamic]int
  (let [children (make [dynamic]int)]
    (when present (set! children (make [dynamic]int 3)))
    children))
```

Kvist keeps the descriptor live and preserves scheduled cleanup. The
empty state affects KVO004 at a write and KVO002 on exit. It requires
agreement on all incoming paths. If only one path grows the array,
`--ownership-audit` can report a conservative overwrite. An observed
use or an exposed address can also rule out the proof. Resetting a
descriptor to empty leaves no new allocation to release. The old
value still needs a transfer or a delete before the reset.

A deferred helper can release both the elements and the backing array.
For a visible helper Kvist checks which parameter reaches a direct
unconditional `delete`, including after an element loop. The check
matches named arguments by parameter and rejects a loop that can
return early. A loop that deletes only the elements leaves the backing
array to its owner. See the [tracked examples](../experiments/data-integer-ranges/generated/vev/reassignment/main.kvist)
and [local lifetime inspection](tooling.md#trace-storage-inside-an-array).

### When a cleanup name is a read

A function with `release` in its name might read a record. For a visible
by-value procedure, Kvist can check uses of an array field such as its
length, an indexed read or iteration. The check can follow a visible
predicate one call deep. A real delete, a pointer to the argument or
an unknown recipient rules out that proof. The [music query example](../experiments/data-integer-ranges/generated/vev/relation/README.md)
shows how this protects automatic cleanup at the caller. Explicitly
owned parameters still transfer ownership.

### Reading a returned record

Copying an Odin record copies the descriptors of its dynamic arrays.
The copy can therefore read the same elements without becoming a second
owner. For example, this lookup always returns the input record in its
first result, even on a miss.

```clojure
(defstruct DB [index: [dynamic]int])

(defn lookup [db: DB hit: bool] -> [selected: DB ok: bool]
  (when hit (return db true))
  (return db false))

(defn read-index [db: DB hit: bool] -> int
  (let [[selected ok] (lookup :hit hit :db db)]
    (if ok selected.index[0] selected.index[1])))

(defn query [hit: bool] -> int
  (let [owner (DB ([dynamic]int [4 9]))]
    (read-index owner hit)))
```

Here `query` owns the array. Kvist can schedule one
`defer delete(owner.index)`. An explicit delete after the read also
works. In that version `lifetimes --locals` reports the explicit delete
and no release at `read-index`.

This proof applies at the binding that receives the record. The compiler
must see the same parameter returned directly in the same slot on every
exit, with plain scalar siblings. It checks the other arguments and
the operations up to the last read, including later initializers in
the same `let`. It recognizes array measurements and indexing that
copies a plain scalar. A call through an unknown function, a store of
the descriptor, a further return or a possible release through another
handle can prevent the proof. A different call to the same lookup may
therefore still transfer ownership. See the [tracked examples and
compile-only controls](../experiments/returned-aliases/README.md).

### When cleanup depends on a condition

An aggregate field may be released along just one path through a helper.
KVO008 can include a note at the deciding condition in the helper, even
when the caller is in another file. The note names the branch required
for one cleanup path. Other conditions may also matter.

For example, [a reference-counted page](../experiments/data-integer-ranges/generated/vev/reference-count/README.md)
releases its arrays only when the count reaches zero. The compiler
keeps the possibility that storage is still live. A later read of a
retained alias can therefore produce a conservative KVO003. An
unconditional second delete would be unsafe on the path that did run
the cleanup. The compiler leaves that decision to the program. Keep
the count and the backing storage under a single ownership contract.

## Borrow Events

Borrow provenance is a separate dataflow lattice because a value can be
borrowed on every path while referring to different owners on those paths.
The engine therefore tracks both row-level `may`/`must` facts and the set of
possible owners.

| Event | Meaning |
| --- | --- |
| `Borrow_Assign` | A borrower is assigned a view of one owner. Previous provenance and invalidation are cleared. |
| `Borrow_Copy` | Active and invalid provenance are copied through a local alias. |
| `Borrow_Clear` | Assignment of an owned or independent value removes borrowed provenance. |
| `Borrow_Use` | The value is actually consumed or inspected. An invalid borrow produces KVO005 here. |
| `Borrow_Escape` | A borrowed value leaves through a return or returned composite. |
| `Borrow_Delete` | Cleanup is attempted on a borrowed value, producing KVO006. |
| `May_Relocate` | Mark existing views of a dynamic array as possibly stale. The owner and its cleanup stay live. |
| `Borrow_Owner_Exit` | A borrowed value crosses a cleanup boundary belonging to its owner. |

When `Destroy` runs, active owner relations move to invalid-owner relations.
If every incoming path has lost its owner, a later use is definite. If only
some paths destroyed the owner, the finding is conservative. Reassigning the
borrower clears the stale relation, and a stale value that is never used does
not produce a use-after-destroy warning.

### Views across array growth

A dynamic array can move while its owner is still alive. With
`--ownership-audit`, KVO005 points to the first example's stale read.

```clojure
(import arr "kvist:arr")

(let [xs (arr.dynamic int [1 2 3]) :defer
      view (arr.slice xs 0 1)]
  (arr.push! xs 4)
  (println view[0]))   ;; the old storage may have moved
```

Take the view after the last operation that can move the array. If the
old contents matter, make an independent copy before the mutation.

```clojure
(let [xs (arr.dynamic int [1 2 3]) :defer]
  (arr.push! xs 4)
  (let [view xs[:1]]
    (println view[0])))
```

The audit recognizes direct `append` (including `arr.push!`), `reserve`
and `resize` on tracked local dynamic arrays. It reads the arguments
before marking existing views and their aliases. A view read only as
the value to append is safe from that operation. Rebinding the view on
every path clears the old relation. The warning is conservative because
the allocation may have enough capacity. The analysis cannot prove
stability across arbitrary pointer aliases or foreign calls.

The same check follows the address of a tracked array through a known
Kvist helper. For example, after `(defn grow [p: ^[dynamic]int] (reserve p 64))`,
calling `(grow (mut xs))` can invalidate an earlier `xs[:]`. Take a fresh
view after the call. `lifetimes --locals` records the possible move at the
call site, and KVO005 points to the later use of the old view.

The effect belongs to the parameter that reaches the growth operation.
It follows unchanged pointer arguments through known calls, including
[imported generic helpers](../tests/compiler_storage_relocation_test.odin).
Writing an element in place does not move the backing array. Pointer
aliases, fields and calls with an unresolved target remain outside
this proof.

### Which input backs a view?

```clojure
(defn prefix [limit: []int values: []int] -> []int
  values[:(min (len limit) (len values))])
```

In `(prefix x[:] y[:])` the length of `x` affects the result, but its
storage can be released after the call. Keep `y` alive through the last
use of the returned slice. [`lifetimes --calls`](tooling.md#inspect-individual-calls)
points to argument 2. Named calls number the values in source order.

When either of two arguments can supply the returned storage, keep both
alive. The audit follows the possible origins through known wrappers and
tracks separate slice results in a destructuring binding. A record may
carry more than one borrowed field. In uncertain cases the audit can
retain several candidates. Use `--ownership-audit` to include conservative
diagnostics. The analysis does not prove the lifetime of arbitrary native
pointers or foreign callbacks.

A named result can borrow from either input even when another result
always owns a copy. In the [routed example](../experiments/try/partials/main.kvist),
`copy` is a fresh string on both branches. One branch forwards a call
that returns a slice of `left`. The other returns `right`. Keep both
inputs live while using `view`. `try` can release the copy on failure
and leave the slice alone. If the **same** result is borrowed on one
path and allocated on another, `try` cannot choose a cleanup. Give that
result a consistent ownership rule across the branches.

The [analysis](../tests/compiler_forwarded_origins_test.odin) covers
complete calls with named results, up to 64 parameters and no defaults.
It follows unchanged bindings, early returns and a tuple immediately
returned in the same order. Recursion can leave an origin unknown.

### Reading a string from a returned record

```clojure
(defstruct Row [text: string])

(defn pick [rows: []Row] -> [row: Row ok: bool]
  (when (= (len rows) 0) (return (Row) false))
  (return rows[0] true))

(defn first-label [rows: []Row] -> [label: string ok: bool]
  (let [[row ok] (pick rows)] (return row.text ok)))

(defn width [rows: []Row] -> [n: int ok: bool]
  (let [s (try (first-label rows))] (return (len s) true)))
```

On a hit the bytes still belong to the source of the row's text. On a
miss the zero record contributes an empty string. Neither exit gives
`try` a string to delete. Keep the backing text alive through the last
read. `kvist lifetimes FILE --calls` reports a possible borrow from
`rows`. For a record passed through unchanged it can also name the field.

The [same analysis](../tests/compiler_projection_storage_test.odin)
follows a typed cursor when every step descends through its own fields
and preserves its type. It checks the bodies of called helpers as well
as early returns. A cursor reassigned to a different root, an unknown
call, a write through a pointer or a freshly allocated alternative can
prevent this proof. Handle the pair explicitly in those cases.

The [Vev check](../experiments/functional-vev/try-lookup/README.md)
illustrates a limit. Kvist can trace the result to the caller's database
handle. Only the application knows when it closes the memory behind
that handle. Consume the text before closing the owner or copy it while
the owner is live.

### Returning the same opaque handle

```clojure
(def Token (distinct rawptr))
(defn accept [h: Token] -> [out: Token ok: bool] (return h true))
(defn decline [h: Token] -> [out: Token ok: bool] (return h false))

(defn check [h: Token ready: bool] -> [out: Token ok: bool]
  (let [[picked allowed] (if ready (accept h) (decline h))]
    (return picked allowed)))
```

Both paths copy the same input. It is already in scope before the
conditional and remains in scope when the results are bound. Returning
it unchanged leaves responsibility for the storage with its owner.
The same check applies to a record containing a handle, to a tuple
leaving a `let` or `do`, and when `try` propagates the final status.

For each handle result the compiler follows aliases and helper returns
back to one enclosing binding. The [tests](../tests/compiler_conditional_handles_test.odin)
cover distinct types, hidden writes, a local address, two different
inputs and an imported helper whose implementation changes. When the
compiler cannot establish the origin, keep the binding and its use
inside the branch where the owner is known to be live.

An opaque handle does not describe when the application closes its
owner. Keep that owner alive through the last use. A
[newly published revision](../experiments/functional-vev/conditional-writes/README.md#publishing-a-new-revision)
can have the same type as its input and refer to different storage.
In the [two-owner example](../experiments/functional-vev/external-owners/README.md),
publishing a revision preserves its parent. Retaining copies in another
owner lets those copies survive closure of the writer. The compiler
does not yet infer these effects from the imported operations.

### Experimental external owners

Build the compiler with `-define:KVIST_EXPERIMENTAL_EXTERNAL_OWNERS=true`
to try library declarations that associate an opaque view with its owner.
The standard compiler keeps the existing language surface. This experiment
relies on the library author to state a relationship that cannot be
recovered from a raw pointer. It checks the names and slots but does
not verify the implementation of the declared effect.

```clojure
(defn open-view [pool: ^Pool] -> Ticket :lifetime [:view pool]
  (publish pool))

(defn previous [ticket: Ticket] -> [prior: Ticket ok: bool]
  :lifetime [:view prior ticket]
  (lookup-parent ticket))

(defn reset-pool [pool: ^Pool] :lifetime [:end pool]
  (release-pages pool))
```

The first declaration ties the result to the local passed as
`(addr pool)`. The second copies the lifetime of the input ticket to
the named result `prior`. The status remains independent. A result
retained by a different owner should name the destination pool, even
if the function also reads the original ticket.

An end event expires existing views. A later call can open a new view
on the same owner, and old aliases stay invalid. Ordinary writes do
not end this lifetime. The compiler emits the same Odin calls and adds
no reference counting or automatic cleanup for these declarations.

The [branch tests](../tests/compiler_external_views_test.odin) cover
lexical shadowing, conditional expiry, reassignment, reordered arguments
and reopening. The [Vev driver](../experiments/functional-vev/external-owners/README.md#opt-in-lifetime-contracts)
checks five declarations across imported helpers. A use after expiry
produces KVO005. An overload group must agree on the actual source before
the caller can rely on it.

The [conditional tests](../tests/compiler_conditional_views_test.odin)
use a single binding even when the selected result can come from two
different owners.

```clojure
(let [[ticket ok] (if choose-left (previous left) (previous right))]
  (when ok (inspect ticket)))
```

Each arm must call a procedure that publishes a view, directly or through
a helper. On each return the helper must supply a declared view or pass
through an input unchanged. For each result the possible overloads must
agree on the argument positions after keyword arguments are mapped.
The source must be a handle already in scope or the address of an
enclosing owner. A branch-local allocation, an unknown return or a
conflicting overload prevents the binding.

The compiler tracks each source in its own control-flow branch. Keep
both possible owners alive until the last read. Closing either one
before reading `ticket` can produce KVO005. The boolean and a copy
retained in another pool have independent lifetimes. The
[invoice driver](../experiments/functional-vev/conditional-writes/README.md#publishing-a-new-revision)
runs the same writes with overloaded calls and with typed helpers.

### Closing an external owner through a helper

Only the operation that actually closes the owner needs the declaration.
A wrapper can forward its pointer, even across an import.

```clojure
(defn reset-if [pool: ^Pool stop: bool]
  (when stop (reset-pool pool)))

(defn check [flag: bool]
  (let [pool (Pool) ticket (open-view (addr pool))]
    (reset-if (addr pool) flag)
    (println ticket)))
```

The final read of `ticket` produces a conservative KVO005. If both arms
close the owner, the warning is definite. A return before the close can
leave the original view live on that path. Reopening the pool starts a
new lifetime and leaves earlier views subject to the original warning.

Run [`kvist lifetimes FILE --calls`](tooling.md#inspect-individual-calls)
to trace this warning. The `view` row on `open-view` names `pool`, and
the `end` row on `reset-if` reports a possible end of that same lifetime.
The report describes each call even if the program never reads the
ticket again. KVO005 points to the invalid read.

The [compiler checks](../tests/compiler_external_expiry_test.odin)
follow each pointer parameter separately through named arguments and
helper calls. A recursive call alone provides no evidence of closure.
For an overloaded call the compiler requires every viable member to
close the same argument before reporting definite expiry. The
[Vev comparison](../experiments/functional-vev/external-owners/README.md#conditional-writer-close)
also checks a retained copy and a read on the open branch.

The experiment accepts one effect per declaration. Callers pass a
named owner's address directly and wrappers forward the pointer
parameter. Arbitrary pointer aliases, effects hidden in foreign code
and multiple independent result contracts remain outside this check.
A clean audit alone cannot establish that an opaque handle is live.

### Generic slices

A slice keeps its backing storage when a generic wrapper changes the
name of its element type. The same rule works through a function with
a [static protocol constraint](protocols.md).

```clojure
(import text "core:strings")

(defn labeled-items [xs: []$T good: bool] -> [label: string view: []T ok: bool]
  (return (text.clone "items") xs[1:] good))

(defn forward-items [xs: []$U good: bool] -> [copy: string tail: []U ok: bool]
  (labeled-items :good good :xs xs))
```

For nonempty `xs`, `(try (forward-items xs good))` gives the caller an
owned string and a view on success. On failure `try` deletes the copy.
In both cases the owner of `xs` retains its storage. The [tracked example](../experiments/try/partials/main.kvist)
uses integer and string elements. A bare type variable alone cannot tell
Kvist whether a value is a slice.

If a local starts as `x` and `(set! tmp y)` can replace it, a result
returning `tmp` has lost its original proof. The [audit and call report](../tests/compiler_generic_origins_test.odin)
keep compatible inputs as possible sources. The report names `tmp`.
This conservative set can include inputs that no branch actually uses.
When possible, return the chosen slice directly from each branch.
That lets Kvist prove that every path borrows and lets `try` handle
the other results independently.

For a unary generic function whose entire body returns its parameter,
the compiler can identify the actual argument even when it is named.
Inference, emitted calls, cleanup and `lifetimes --calls` use the same
mapping. A forwarded slice still borrows its original storage. Forwarding
a fresh dynamic array still requires one cleanup. A `$T -> T` signature
on its own cannot establish either property.

A scalar or enum copied before deferred cleanup can escape the scope
through a type alias. An alias of a slice or pointer still carries the
storage dependency. See the [deferred result tests](../tests/compiler_result_dependencies_test.odin).

### Borrowed fields in multiple results

A returned record can hold a view into its caller's storage. Putting
the view in a record leaves the original owner responsible for cleanup.

```clojure
(import fmt "core:fmt")
(defstruct Session [path: string])

(defn open-session [path: string] -> [session: Session ok: bool]
  (return (Session path) true))

(defn main []
  (let [path (fmt.aprintf "%s/log" "tmp") :defer
        [one _] (open-session path)
        [two _] (open-session path)]
    (fmt.println one.path two.path path)))
```

Both fields refer to `path`. The generated code deletes `path` once at
scope exit. Calling the same procedure with a string literal requires
no cleanup. With `(Session (strings.clone path))` and a `core:strings`
import, the result instead owns the cloned field.

Keep a borrowed record inside the owner's lifetime. Returning such a
record from a scope that frees the argument would leave its field
dangling. A separate boolean result can still leave that scope. The
[compiler regressions](../tests/compiler_returned_views_test.odin)
check repeated calls, forwarded results, explicit consumption and
temporary inputs. The [tracked tests](../examples/coverage/packages/ownership-transfer-tests.kvist)
also exercise generated cleanup at runtime.

A wrapper with one direct constructor can store a fresh string in a
single field. The caller then owns that field. This example reuses
`Session` above and imports `strings` from `core:strings`.

```clojure
(import strings "core:strings")

(defn wrap [path: string] -> Session (Session :path path))

(defn show [path: string]
  (let [view (wrap path)
        copy (wrap (strings.clone path))]
    (fmt.println view.path copy.path)))
```

Here `copy.path` gets one deletion. The input to `view` stays with its
original owner. The same rule works for a flat record with several
fields and reordered named arguments. It requires a known allocation
and a unique destination. If the wrapper also computes other fields
with calls, or reuses the parameter, keep the allocation in a named
binding for local use or make the copy inside the constructor.

The same lifetime rule applies when the view is a string. If `strip`
returns a trimmed view, the following version copies the text while
the temporary is still live.

```clojure
(import text "core:strings")
(defn strip [s: string] -> string (text.trim_space s))
(defn normalized [s: string] -> string
  (let [trimmed (strip (text.to_lower s))]
    (text.clone trimmed)))
```

Returning `trimmed` here would leave the caller with a view into freed
storage. Reading an element from a `[]string` is different. The lifetime
of the array of descriptors does not determine the lifetime of each
string's backing storage. Putting a named string into a local
`([]string [name])` or `([1]string [name])` copies its descriptor.
Keep the owner alive and release the bytes once.

### Returning an owned field from a fast path

A function can try a cheaper operation before building a fallback.
In this [example](../experiments/data-integer-ranges/generated/vev/fallback/main.kvist),
each call to `fresh` returns a new array.

```clojure
(defstruct Row [items: [dynamic]int])

(defn fresh [n: int] -> Row
  (Row :items (make [dynamic]int n)))

(defn fast [ok: bool] -> [row: Row hit?: bool]
  (return (fresh 1) ok))

(defn step [ok: bool] -> Row
  (let [[row hit?] (fast ok)]
    (when hit? (return row))
    (delete row.items))
  (fresh 2))
```

On a hit, the caller takes ownership of `row.items`. On a miss, `step`
deletes that array before it constructs another. Either way a caller
that just reads the result gets one automatic delete. Removing the
explicit delete above lets Kvist place it on the miss path too.

The proof checks the selected result position, the struct type and
the individual owned fields. It accepts a direct guarded return of an
intact binding when the condition is a boolean from the same call.
This also works for several independent attempts under one guard.
A computed condition could pass the row to a function that frees a
field through a pointer. That case keeps the warning.
A directly constructed `(make []int n)` field owns its allocation. A
view such as `(slice input 0)` borrows the input. A borrowed result on
one path and an owned result on another leaves KVO008 in place. An
early `(return (Job))` followed by `(Job name)` for a borrowed string
parameter needs no cleanup on either exit.

Use [local lifetime inspection](tooling.md#trace-local-storage) to see
the transfer and the delete at their source locations. The [executable
checks](../experiments/data-integer-ranges/generated/vev/fallback/README.md)
also verify their order in generated Odin and run both branches with
memory tracking.

A false status can also accompany a freshly allocated empty record.
In [the three-exit producer](../experiments/data-integer-ranges/generated/vev/producer/main.kvist),
a skipped attempt returns an empty row. A failed attempt abandons a
partially filled row and returns a different empty row. A successful
attempt transfers the filled row. In the failure case both rows need
cleanup, at different sites. Removing the two explicit release calls
lets Kvist clean up the partial row before the failure return and the
returned empty row on the caller's miss path.

This inference requires explicit returns with a record and a boolean in
either order. Every exit must produce the same owned fields through
known factories. The record can contain plain scalars and owned slices
or dynamic arrays of plain scalars. A visible fill procedure can update
scalar metadata and indexed elements. A second helper can perform the
write if Kvist can inspect every use of the pointer. Saving the pointer,
deleting a field, replacing its descriptor or returning a borrowed field
prevents this proof. Keep cleanup explicit when a field needs a deeper destructor.

### Returning a map built through a pointer

A helper can fill a fresh map through its address and return the map
alongside a status. In this [example](../experiments/collection-contracts/construction/optional/main.kvist),
the reducer writes entries and returns the original pointer.

```clojure
(defn add! [dst: (ptr (map int int)) n: int] -> (ptr (map int int))
  (set! (deref dst)[n] n)
  dst)

(defn collect [xs: []int ok?: bool] -> [index: (map int int) complete?: bool]
  (let [out (make (map int int))]
    (discard (reduce add! (addr out) xs))
    (when (not ok?) (delete out) (return nil false))
    (return out true)))
```

The failure branch releases the partial table and exits. On success the
caller owns the map. A caller that only reads the result gets one scoped
delete, which is also safe for `nil`. An explicit `:defer` still schedules
just one delete.

The [argument analysis](../src/odin/kvist/call_storage.odin) distinguishes
writing an entry from replacing the descriptor. It checks the selected
parameter through visible helpers. For a reduction it also checks both
the driver and the step. The [accumulator check](../src/odin/kvist/accumulator_flow.odin)
follows the seed through local bindings, loop updates, early returns and
the first result of the selected step. A user adapter can implement the
loop itself or forward the step and seed, as in
[Vev's project scan](../experiments/functional-vev/summaries/pages.kvist).
The callback must return the same pointer and the producer must discard
the resulting alias. The [driver tests](../tests/compiler_accumulator_contract_test.odin)
also cover a reordered helper, a replacement value and an escaping alias.

This proof covers plain scalar keys, values and sibling results. Keeping
the pointer, replacing the map or returning a borrowed table on one exit
can prevent automatic cleanup. Raw Odin can refer to the pointer inside
a string, so the analysis also stops at opaque code in the producer's
binding scope, adapter, callback or predicate.
The [compiler tests](../tests/compiler_storage_effects_test.odin) check these cases and repeat the analysis after editing an imported
callback or adapter. Inspect the linked decision with `kvist lifetimes`
and `kvist lifetimes --calls`. A source-only symbol query can report an
uncertain result before the imports and protocol implementation are linked.

### Views into local arrays

A fixed array in a by-value parameter needs addressable storage before
it can be sliced. For example, given `(defstruct Batch [ops: [2]int n: int])`,
Kvist points to `p.ops` in `(slice p.ops 0 p.n)`. If a local copy is
appropriate, use the slice inside its scope.

```clojure
(defn used [p: Batch] -> int
  (let [ops p.ops]
    (len (slice ops 0 p.n))))
```

Pass a pointer to the original storage if callers need to see writes.
A slice of the local copy cannot outlive the binding. In particular,
`(total (let [ops p.ops] ops[:]))` can return a slice from a generated
procedure before `total` runs. Move the call inside the `let` as in
`(let [ops p.ops] (total ops[:]))`. The same rule applies to a fixed
array field in a local struct copy and to a local array in an anonymous
function. Returning an entire fixed array by value copies its storage.

A typed slice literal can be sliced with a runtime bound. For example,
`(len (slice ([]int [4 5 6]) 0 n))` reads a prefix length. The literal
has local storage. Returning the view itself, directly or through a
binding, gives `KVO005`. Pass a caller-owned slice to return a view.

A local fixed array owns its storage until the end of its scope. No
destructor runs. For fixed arrays of owned Data references, explicitly
[clear the slots](data.md#reusing-a-data-buffer). A slice still points
into that storage when assigned to another name. The following function fails compilation with
`error[KVO005/invalid-borrow-lifetime]` at `view`. A second location points
to the binding of `buf`. This check runs with ordinary compiler settings.

```clojure
(defn bad-tail [] -> []int
  (let [buf ([3]int [1 2 3])
        view buf[1:]]
    view))
```

When the caller needs independent storage, copy the items and give the
caller responsibility for freeing the slice.

```clojure
(import slice "core:slice")

(defn tail-values [] -> []int
  (let [buf ([3]int [1 2 3])
        view buf[1:]]
    (slice.clone view)))

(defn main []
  (let [xs (tail-values) :defer]
    (println xs)))
```

For a borrowed result, accept storage from the caller and keep it alive
through the last use. Returning a fixed array by value is also valid.
`slice.clone` copies the elements. Any pointers inside an element still
need their own lifetime analysis.

Nonempty local slice literals can also have local backing arrays. Using
`delete` or `:defer` to release such storage triggers `KVO006`. The
compiler inserts no implicit clone. KVO006 remains a warning. Only a
proven escape of a view into local array storage becomes a KVO005 error.
Use `--ownership-audit` for conservative findings such as a view with
both local and caller-backed origins after a branch. Inferred call origins,
possible relocation and use after cleanup retain their warning policies.

The check follows aliases, further slicing, directly returned composites
and individual slice fields of a named local struct. Copying a struct
copies each slice descriptor. Replacing a field in one copy leaves the
other copy pointing at the original storage.

```clojure
(defstruct Window [items: []int])

(defn invalid-window [input: []int] -> Window
  (let [buf ([3]int [1 2 3])
        current (Window :items buf[1:])
        saved current]
    (set! current.items input)
    saved))
```

Here `KVO005` points to `saved`. Returning `current` is safe while
the caller keeps `input` alive. If you replace the assignment with
`(set! current.items [1 2])`, the field supplies the expected `[]int`
type. Its new backing array is local, so returning `current` now triggers
`KVO005` as well. An empty literal has no backing array to outlive.

The field check covers direct slice and fixed array fields.
Nested records, arbitrary pointer aliases, closure captures and storage in
containers can escape these checks.

### Selecting a borrowed item

Copying a string or slice out of a collection copies its descriptor.
The bytes still belong to the original owner. For example, the following
[selection](packages.md#selecting-exactly-one-item) triggers a conservative
`KVO005` on return.

```clojure
(import coll "kvist:coll")
(import data "kvist:data")

(defn expired [] -> string
  (let [owner (data.from-string "Ada")
        names ([]string [(data.string owner)])
        [name status] (coll.single names)]
    name))
```

Keep the owner in the caller or return a stable copy. Returning only the
status does not carry the borrow. A selected `Data` value itself retains
a reference. For a local slice literal, temporary managed items are
released at scope exit and named items keep their original owners.

The audit follows the possible element owners of local slice and fixed
array literals containing strings or slices. It joins possible elements,
so it can warn even when a particular index always selects independent
storage. It does not track every subsequent write through an element
alias or arbitrary pointer.

### Borrowing through callback results

A projection may return two strings, one from the item and one from
static storage. When the next callback chooses one, the audit follows
the chosen result through its corresponding argument. A stop flag can
inspect the other string without borrowing it. The same check applies
to [keyed reductions](packages.md#reducing-by-key) and user libraries
that connect callbacks through declared type variables.

A fold may also return its initial accumulator on empty input. Keep
that storage alive independently of any projected item. The audit
cannot prove every path through mutation or an opaque callback. A
caller-owned map can retain a borrowed key even after the fold stops.

### Replacing an owned field through a pointer

A procedure can replace an owned array without transferring its final
cleanup obligation. The caller can still read the new field.

```clojure
(defstruct Column [items: [dynamic]int])

(defn new-column [] -> Column
  (Column :items (make [dynamic]int 1)))

(defn reset! [column: ^Column]
  (delete column^.items)
  (set! column^.items (make [dynamic]int 2)))

(defn size-after-reset [] -> int
  (let [column (new-column)]
    (reset! (addr column))
    (count column.items)))
```

Here the caller releases the replacement at scope exit. An explicit
release of the same field takes precedence. A view taken **before** the
reset still points at the old storage. Reading it after the call produces
KVO005, conservatively if the call can skip the reset.

The proof requires a direct field of the original local record, a visible
pointer parameter and a matching assignment immediately after a single
deletion or a complete group of deletions. A direct `make` of the same dynamic array or map type with
literal bounds can establish fresh storage, as can a recognized string
clone. The check follows one simple pointer forwarding call. A write
through a copied record, an intervening exit or a borrowed replacement
cannot establish this contract. The
[tracked comparison](../experiments/data-integer-ranges/generated/vev/replacement/verify.py)
also checks a consume-only procedure without running its invalid caller.

A [grouped reset](../experiments/data-integer-ranges/generated/vev/replacement/grouped/main.kvist)
can delete several fields consecutively and write them in another
order. All writes must immediately follow the group, each deleted field
must receive exactly one fresh array or map of its own type, and bounds
on direct allocations must be numeric literals. A missing or duplicate write invalidates
the whole group. String clones are excluded because the source could
refer to a field that was just deleted.

A grouped reset can also [move a prepared dynamic array](../experiments/data-integer-ranges/generated/vev/replacement/moved/main.kvist)
from the last binding in the enclosing `let`. Its capacity can come
from a local value because the allocation happens before any deletion.
The proof allows native appends to that buffer before the move. Giving
it an alias, scheduling cleanup or using it again after the move
prevents this inference. A helper that takes the original record by
value can read the field length or index its elements. Old views still
refer to the original allocation.

### A helper with two buffer arguments

```clojure
(defn- release [items: [dynamic]int scratch: [dynamic]int]
  (set! items[0] 42)
  (delete scratch))
```

In the [tracked example](../experiments/data-integer-ranges/generated/vev/mixed/main.kvist),
`(release a b)`, `(release :scratch b :items a)` and
`(release a :scratch b)` all have the same effect. You can still read
`a[0]` and the caller remains responsible for `a`. The helper freed
`b`. In `kvist lifetimes file.kvist --locals`, look for `cleanup-needed`
on the first buffer and `delete` on the second.

Kvist follows each argument to the matching parameter, including through
a wrapper that reorders the arguments. A read or an indexed write of a
plain scalar preserves the buffer. Passing the same buffer to both
parameters lets the second consume it.

A helper that might delete the buffer changes what the caller can prove.
For example, `(when flag (delete items))` rules out a second automatic
delete on a returned buffer. It cannot satisfy a requirement to release
the buffer on every path. Both `try` and `mapcat` check the original
buffer and its local aliases. See the [positive and negative cases](../tests/compiler_effect_consumer_test.odin).

An unconditional delete can be followed through a chain of single-call
wrappers when the descriptor is forwarded exactly once, arguments are
simple values and all calls resolve. Cleanup of fields inside each
element requires separate evidence from the procedure that runs the loop.

### Borrowed collection items

A length is independent of its source. A fresh array sized with
`(make [dynamic]byte (len scratch))` can outlive `scratch` even when
the binding has `:defer`. The compiler checks the resolved native `len`
or `cap` and checks each explicit return value against its own result
slot. A locally defined function named `len` can have a different
contract. Storing a slice of `scratch` into an array with a direct
indexed write or append can still make the return invalid. The
[regressions](../tests/compiler_result_dependencies_test.odin) cover
both cases. Arbitrary effects through helper calls remain outside this check.

A fresh native array of strings
or slices owns the slots. The bytes behind each item can still belong
to an iterator's source. For example, a `map` that trims a line and a
`find` that selects it can both preserve the original process buffer.
Shallow deletion of the array is safe once no slot is needed. Releasing
stdout before reading the returned line is unsafe.

The [process example](../experiments/static-extensions/consumers/README.md#borrow-check)
shows the safe and unsafe return paths, including fused transforms.
The compiler follows direct item-only uses and simple forwarding calls.
It still rejects escapes of a deferred array itself or an address into
its storage. Unknown callbacks and mutation can obscure the dependency.

A `mapcat` transform can copy a fixed array while its strings still point
into a source buffer. Wrapping a selected item in a struct also preserves
that dependency. Keep each owner alive until its last borrowed field is
no longer needed.

For example, `strings.split_n` allocates a temporary slice of descriptors.
Each field still refers to its original line.

```clojure
(import strings "core:strings")

(defn columns [line: string] -> []string
  (strings.split_n line "," 2))

(defn fields [lines: []string] -> [dynamic]string
  (into [dynamic]string (mapcat columns) lines))
```

The caller owns the array returned by `fields` and must keep the line bytes
alive. The transform deletes each temporary slice after traversing it,
even on `reduced` or `break`. The audit can trace a borrowed field back to
the iterator that supplied the line, including explicit `defiter` calls.

Automatic cleanup covers ordinary positional `core:strings` split calls
with the default allocator, plus `make` and dynamic array literals with
plain value elements. A default-allocator `(make []string n)` also
creates a temporary descriptor slice. The step releases that slice,
including on an early stop. It never frees the strings' backing bytes.
The compiler rejects a known fresh slice when it cannot establish how
to clean up its elements. Kvist follows simple helpers and local aliases.
A callback may also return `nil`. Mixing a proven allocation with a
borrowed result or returning a window into that allocation is rejected.

#### Mapcat records

A fresh dynamic array literal can also hold records with plain fields
and borrowed text, including nested records. Kvist checks each result
path and follows helpers to the returned fields. String literals and
proven borrows can outlive the temporary array. A newly allocated string
inside a record would need its own cleanup. The compiler rejects that
case, along with nested dynamic buffers and results with unclear ownership.
A [transaction example](transforms.md#composing-arrays-of-changes)
shows how to return several records from one input.

The literal may be the last binding of a `let` that returns the array
directly. For example, a helper can assign a sequence number to each row
before the callback returns it. Kvist follows the selected helper and
checks writes through pointers to individual records. An alias, an opaque
call involving the buffer or a replacement of a borrowed text field
prevents this proof. The [regression cases](../tests/compiler_mapcat_records_test.odin)
show both accepted and rejected updates.

A named transform callback must resolve to the procedure whose body
was checked. If a parameter shadows a package procedure, call the
parameter inside a typed `fn`. Its result cannot inherit the package
procedure's allocation contract. The [tracked examples](../examples/coverage/packages/transform-exit-tests.kvist)
include a callback that returns the same borrowed slice twice.

Borrowed slices and fixed arrays require no cleanup. Dynamic arrays
require proof of ownership. For custom allocators and opaque slice
producers, keep cleanup explicit outside the transform. The separate
`arr.mapcat` helper expects borrowed slices.

### Selecting a split string

```clojure
(import strings "core:strings")

(defn first-part [key: string] -> string
  (get (strings.split key ":") 0))
```

The result borrows bytes from `key`. The compiler copies the selected
string descriptor and frees the temporary array of descriptors. It
rejects taking the address of that temporary element or returning a
view into a temporary `(strings.clone key)`. Direct indexing follows
the same rule. Automatic cleanup covers the positional split family
with its default allocator. For a custom allocator, bind the array and
release it with that allocator. If only the first part matters,
`strings.split_iterator` avoids allocating the array altogether.

### Rejected native results

When a callback returns a dynamic array and a boolean, a false result
can still carry allocated storage. Direct `some`, `keep` and
`keep-indexed` calls release the rejected array if every result path
proves a fresh array of plain elements or nil. The proof applies to
the specific callback at that call site. A callback of the same type
can return storage borrowed from its input.

A [user-defined consumer](../experiments/collection-contracts/selection/main.kvist)
can receive the same cleanup. Its declaration must connect the protocol
item to the callback and the callback value to the result. The compiler
checks that each call binds the pair directly and only uses the value
under its original success flag. Forwarding the callback, changing the
flag or using the value on a miss prevents this automatic delete.

For a successful owned result, the caller still releases the array.
For `keep` and `keep-indexed`, release each owned element before the
outer collection. See the [tracked examples](../examples/coverage/packages/core-collection-tests.kvist).
For indirect callbacks or mixed ownership, arrange to free any rejected
allocation inside the callback and return nil on a miss.

### Scratch storage in a reduction

A `coll.Reducible` adapter may lend its callback a slice
of a local buffer. The next call can overwrite the same storage. Saving
the slice header in a field would leave that field pointing into the
adapter. Read the elements immediately or take an independent copy.

```clojure
(import slice "core:slice")

(defn snapshot [out: ^Sink view: []int] -> ^Sink
  (let [owned (slice.clone view)] (set! out.saved owned))
  out)
```

This example assumes an empty slot. The owner must delete the copy when
finished and release an earlier copy before replacing it. Cloning a slice
copies the elements by value. Pointers inside an element still refer to
the same storage.

The [scratch checks](../tests/compiler_scratch_borrows_test.odin) cover
recognized slices from adapter-local fixed arrays and dynamic arrays
with deferred deletion. They follow simple aliases and forwarded callbacks
and reject escapes through fields, appends, direct results and collection
operations. The [protocol tests](../tests/compiler_scratch_contract_test.odin)
include optional projections, accumulator histories and grouped results.
For example, a callback that returns `(return x true)` from `some` would
keep the borrowed slice. A callback that only reads `(len x)` to choose
an independently backed result can safely finish before the next pull.
A slice supplied by the caller can have a longer lifetime.
Arbitrary aliasing and opaque helper calls remain the author's responsibility.

### Nested group results in the extension trial

The [owned groups experiment](../experiments/owned-groups/README.md)
uses ordinary dynamic arrays for both the collection and each row.
A producer declares a private destructor for its result. The compiler
checks the outer ownership proof, destructor signature and forwarding
paths. The library must ensure that it owns every row and that its
destructor releases all retained items.

```clojure
(defn row [n: int] -> Data [n])
(defn width [group: [dynamic]Data] -> int (len group))

(defn sizes [xs: []int] -> [dynamic]int
  (map width (g.partition-all 2 (map row xs))))
```

Here `g` names the experimental package. The temporary rows stay alive
until the grouping step has retained them. After the outer map has
copied each length, both levels of grouping storage are released.
The resulting array of integers belongs to the caller.

Returning the entire group collection transfers the cleanup obligation.
Returning `groups[0]` by itself would leave a row pointing into storage
the destructor frees. Kvist rejects that escape and separate cleanup of
an inner row. The same checks apply to recognized borrowed slices from
a reduction's scratch storage. A new outer buffer cannot keep those
slices alive.

For a checked function returning groups and a status, `try` releases
partially filled groups on failure. An empty `nil` alternative can share
the result's cleanup contract. Two distinct destructors require separate
paths. See the [executable tests](../experiments/owned-groups/main.kvist)
and [rejected cases](../tests/compiler_nested_cleanup_test.odin).

### Optional dynamic arrays

A function returning a dynamic array of plain scalars can use an early
`(return nil)` when its final expression returns an owned array. With a
second boolean result, `(return nil false)` works the same way. The
compiler checks the other returns for ownership and recognizes a literal
boolean in the second slot. An exit returning a caller's array still
prevents this proof.

```clojure
(defn checked-value [n: int] -> [items: [dynamic]int valid?: bool]
  (when (< n 0) (return nil false))
  (return ([dynamic]int [n]) true))

(defn print-checked [n: int]
  (let [[items valid?] (checked-value n) :defer]
    (when valid? (println items))))
```

Use `:defer` on this destructuring binding to release the array at scope
exit. Deleting a nil dynamic array is safe.

### Optional native strings

For a named result with one string and scalar siblings, a procedure can
return `""` or `(zero string)` on one path and a fresh string on another.
Kvist can then release the returned string on either path. This check
recognizes direct copies, concatenation and allocating formatting with the
usual allocator. A success flag alone never proves ownership. Even an
empty slice of a string can point into someone else's storage.

When the caller stores the string as a map key, the map keeps the string
descriptor. Keep the bytes alive and arrange cleanup after the final
lookup. For an owned local string used directly as a native map key,
an indexed `set!` can store the descriptor. Kvist stops automatic
cleanup on that path. A lookup alone leaves cleanup in place. When
updating a count with a freshly allocated key, check for an existing
entry first and release the duplicate explicitly. Deleting the map
alone does not release its keys. The [branch tests](../tests/compiler_map_key_branch_test.odin)
exercise both insertion orders, a pointer destination and a lookup-only path.
The [runtime examples](../examples/coverage/packages/ownership-transfer-tests.kvist)
cover ordinary use, discards and a key that outlives its producer.

### Returning a count map

For [counts by key](packages.md#counting-by-a-key), a native map can
outlive the owner of its text. Kvist rejects a return of
`(coll.count-by data.string (names))` when `names` constructs a fresh
Data collection. The same check recognizes a direct text reader on a
locally owned dynamic array of Data in `arr.count-by`. An integer key
or a static string does not need the input after the reduction.

Keep the source in the caller through the last lookup, or use
`(data.count-by data.retain (names))` for an independent Data map.
The [return check](../tests/compiler_projected_keys_test.odin) follows
simple forwarding calls and local bindings. It also applies to a
locally bound map updated through `coll.count-into!` or `coll.by-key!`.
The result of the update can be a boolean even when the map retains
part of the input.

```clojure
(defn counts [rows: Data] -> (map string int)
  (let [dst (make (map string int))]
    (coll.count-into! data.string (addr dst) rows)
    dst))
```

Here the caller must keep `rows` alive. Building the input locally
and returning `dst` would leave the keys pointing at released bytes.
Use `kvist lifetimes FILE --calls` to see which argument supplies
the keys. The check follows visible writes through simple forwarding
functions and matches the callback result used as a key. A fixed key
can be safe even when the callback's second result reads the input.
The [Ro comparison](../experiments/ro-config/keyed/README.md) exercises
both cases.

### Storing and replacing text values

A native map owns its buckets. The key and value can each point to
bytes owned elsewhere. In this example, the integer key is independent.
The value borrows text from the caller's Data.

```clojure
(import coll "kvist:coll")
(import data "kvist:data")

(defn entry [row: Data] -> [group: int id: string]
  (return 0 (data.string row)))

(defn latest [prior: string present: bool group: int id: string]
    -> [value: string stop: bool]
  (return id false))

(defn index [rows: Data] -> (map int string)
  (let [out (make (map int string))]
    (discard (coll.by-key! entry latest (addr out) rows))
    out))
```

Keep `rows` alive while using `(index rows)`. The output of
`kvist lifetimes FILE --calls` includes `values in out borrow argument 4 (rows)`
at the update and `result values borrow argument 1 (rows)` at the
call to `index`. If the function builds
the rows locally, returning the table would outlive those strings.
Kvist rejects the return. For a write through a caller's map pointer,
it can reject the write itself. The same rule applies to visible
indexed assignments and [direct helpers](../tests/compiler_direct_stores_test.odin)
such as `coll.update-entry!`. Using the ID only to decide when to stop
does not introduce a borrow into the stored value. The
[Ro export](../experiments/ro-config/keyed/README.md#ids-as-map-values)
also tests returning a fixed status after inspecting the ID.

**Replacement is explicit.** Replacing a borrowed value leaves its
bytes with the original owner. For a table of owned strings, make a
copy before replacing an entry, handle a failed allocation, then release
the displaced copy. Release each remaining copy before deleting the
table. Deleting a native map alone does not release its strings.

The [text index](packages.md#independent-text-indexes) implements this
sequence in Kvist. [Vev](../experiments/functional-vev/borrowed/README.md#keep-the-latest-address-per-account)
updates a reserved table. [Ro](../experiments/ro-config/keyed/README.md#keep-the-last-ids-after-releasing-the-rows)
builds a fresh one. Reads borrow each copy until replacement or
destruction. Never mix borrowed entries into a table whose values
will be released by `idx.destroy!`.

For a [complete refresh](../experiments/collection-contracts/refresh/README.md),
`idx.refresh!` keeps the previous allocation alive through the last
projection and the approval callback. A successful refresh invalidates
every old view. Failure releases only the candidate. Both tables can be
live at once and the caller needs exclusive access during the operation.

The check records a possible borrow for the table as a whole. A later
write might update a different entry, so it cannot cancel an earlier
borrow. Arbitrary pointer aliases, opaque owners, and mutations hidden
inside other callbacks still require manual lifetime checks. The
analysis never inserts a delete for a replaced string.

### Returning a decoded record

A native record from `data.decode-strict` can own strings and dynamic
arrays. When a wrapper destructures the results and returns the whole
record, its caller takes ownership. If the wrapper discards the record
on another path, the wrapper still releases it there. Records containing
Data use their existing managed copy and release rules. The
[package tests](../examples/coverage/packages/package-edge-tests.kvist)
exercise both paths through two wrappers.

## Cleanup Planning

Each reachable procedure exit receives a cleanup need:

- `None`: no ownership obligation reaches the exit;
- `Always`: every path reaching the exit owns the value;
- `Conditional`: only some paths own it.

Uniform actions can become one scope `defer`. Mixed actions are emitted on
individual return, break, continue, or fallthrough edges when the emitter can
preserve evaluation order. Native strings, slices, dynamic arrays, SOA values,
and maps use known `delete` semantics. Managed `Data` and supported aggregates
use their structural lifecycle. Opaque resources require an exact destructor
contract or explicit cleanup.

Opaque foreign calls enter the same model through exact `Ownership_Call_Contract`
records. One normalization step converts a contract's result flow, cleanup
policy, activation condition, and result type into the result lifecycle used by
lowering. The resulting `contract_cleanup` need is an adoption guard for the
canonical IR plan, not a second diagnostic engine.

Before emission, an independent verifier checks the completed plan against the
control-flow analysis and lowered ownership metadata. Every tracked lexical
exit must have exactly one matching action; action reachability and cleanup
need must agree with dataflow; places, owner groups, projections, cleanup
metadata, and boundary blocks must be valid; and a scheduled destructor cannot
also authorize automatic cleanup. Verification failure is an internal compiler
error, so an inconsistent plan cannot silently become generated Odin.

KVO001–KVO006 and KVO008 are created as facts by the ownership plan and
formatted centrally. KVO007 remains a deliberately syntactic warning because
it explains when a source-level `defer` inside a loop executes rather than
reasoning about ownership state.

### Returning native strings

A final allocation alone cannot establish ownership across earlier
returns. A procedure with `(when borrow? (return s))` followed by
`(strings.clone s)` can return either a borrow or a copy. The caller
needs a way to distinguish the two. Returning copies on both paths is
one option. The [return tests](../tests/compiler_result_provenance_test.odin)
also check deep branches and the first result of `core:net`'s
`percent_decode` with the default allocator. An explicit allocator
remains the caller's responsibility.

Replacing a field through a pointer can leave its owner responsible for
the new string. Kvist recognizes an immediate delete and fresh clone
into the same field, including one forwarding call. A pointer alias,
intervening exit or uncertain write prevents this proof.

### Ownership across iterations

`recur` evaluates every argument before committing the next state.
This makes `(recur right left)` a swap even when both bindings own
dynamic arrays. A native owner can move to one compatible slot. Using
the same owner twice would install two cleanup obligations for the
same allocation, so the compiler rejects that step.

```clojure
(defn replace-buffer [turns: int] -> int
  (loop [i 0 buffer ([dynamic]int [7])]
    (if (= i turns)
      buffer[0]
      (recur (+ i 1) ([dynamic]int [(+ buffer[0] 2)])))))
```

The allocation reads the previous buffer first. Kvist releases the old
buffer after all arguments succeed. A failed `try` halfway through a step
leaves the original slots in place for exit cleanup. Newly allocated
temporaries are cleaned up on that failure path as well.

The [tracked examples](../experiments/recur/ownership/main.kvist) cover
fresh dynamic arrays of plain values, default-allocator slices from
`make`, owned strings and managed Data. Borrowed inputs keep their normal
lifetime. Keep externally owned resources and custom cleanup in an outer
`let`. Avoid mixing a borrowed value and a fresh allocation in the same
slot. Kvist rejects changes of ownership it cannot establish for native
array bindings.

For a [direct tail call](language.md#loop-and-recur), a view into a slice
parameter can travel to the next iteration. A slice of a local buffer
needs the caller's storage to stay alive, so Kvist keeps the call.
Pending `defer` actions likewise need the original return edge. The
[ordering tests](../experiments/recur/ordering/main.kvist) record the
order in which deferred actions run as recursive calls return.

### Cleanup on a `try` exit

A failed call may return a partially filled buffer. With
`(let [rows (try (load-users path))] …)`, the status goes to the caller
and the local `rows` stays behind. Kvist checks each result separately,
including a value discarded with `_`. The failure path releases owned
partials and earlier local acquisitions. A borrowed slice remains with
its owner. On success the usual transfer rules apply.

A named output already assigned before the failure still belongs to the
caller. For example, a counter keeps its progress and a buffer stored
in an output survives the return. A preceding `:errdefer` observes the
propagated error. Use `:or-return` to forward the failed call's own
partial output.

For native buffers, an allocation on one path and a borrowed input on
another can require different cleanup. If Kvist cannot prove a safe
rule, it reports the result position at the call. Bind all results
explicitly and branch on the status. The
[tracked cases](../experiments/try/README.md) exercise both exits,
including a callback with its own local allocation.

## Optional results and defaults

The flag in a pair such as `[value: []int ok: bool]` tells the caller
whether the lookup succeeded. It says nothing about who must release
the first slot. A miss can still return a fresh allocation.

For a plain value use `(or-else (read key) fallback)`. A stored zero or
false is a hit. For a known Kvist reader returning a slice view and a
boolean, keep both possible sources alive. For example, this return
would let a view escape from a local array on the hit path.

```clojure
(defn read [xs: []int hit: bool] -> [v: []int ok: bool]
  (return xs hit))

(defn invalid [hit: bool other: []int] -> []int
  (let [buf ([3]int [1 2 3])]
    (or-else (read buf[:] hit) other)))  ;; KVO005
```

Swapping `buf[:]` and `other` makes the miss path unsafe. Using the
view locally while both sources are alive is fine. When an intermediate
binding merges several possible owners the audit can report a
conservative warning.

A named reader can also borrow a string. This [station example](../experiments/collection-contracts/text/main.kvist)
uses a presence flag so a station with an empty label still counts as a hit.

```clojure
(defstruct Station [id: int label: string])

(defn label-at [station: Station id: int] -> [label: string ok: bool]
  (when (= id station.id) (return station.label true))
  (return "" false))

(let [name (strings.clone "Bryggen") :defer
      other (strings.clone "Away") :defer
      selected (or-else (label-at (Station 0 name) id) other)]
  (strings.clone selected))
```

Reading `selected` in this scope needs no copy. The final clone lets
the caller keep the bytes after both owners are released. The caller
must release that copy. A newly allocated fallback such as
`(or-else (label-at station id) (strings.clone "Away"))` can lose an
owner. Bind the fallback with cleanup as above, or branch on the flag
explicitly when the allocation should happen only on a miss.

Run `kvist lifetimes FILE` to see `result label: may borrow station.label`.
Add `--calls` to see the corresponding argument at each call. A literal
has static storage. An unknown origin is no guarantee of safety.
The [text tests](../tests/compiler_optional_text_test.odin) cover
forwarding, keyword arguments, `try`, and reads after deleting either
source. An ordinary wrapper can also return the selected text. The
audit follows both inputs when a call binds its type variable to
`string`. A result with several possible owners can produce a
conservative warning.

A [named static reader](../experiments/collection-contracts/text/README.md#change-only-the-reader)
can be passed through another function. For a concrete `[string bool]`
signature, the audit follows the selected Kvist body through `or-else`.
It also checks the fallback. Bind temporary owned arguments and
fallbacks separately. A reader that can allocate even on a miss needs
explicit handling of both results.

A struct key can select the reader while another argument owns the
bytes. Ordinary overloads can use positional or fully supplied named
arguments. For example, `(field key :b other :a text :hit true)`
can borrow from `text` even when the declarations list the parameters
in different orders. `kvist lifetimes FILE --calls` reports the
overload group, the declaration supplying the result types and the
proven source argument. A scalar and a record can also distinguish
readers. Each named argument is matched against the parameter order
of each candidate. If two readers have the same result types and
can borrow from different arguments, [type agreement](../tests/compiler_overload_decisions_test.odin)
alone supplies no ownership evidence. Unknown callbacks, implicit
conversions and a database's internal ownership remain outside this
proof. Keep the snapshot live or clone the text before closing it.

### Reading a text field

A record can carry strings from different owners. A reader returning
`key.left` borrows the bytes of that field. A wrapper using
`(or-else (read key) key.right)` can borrow either one. Keep both alive
until the last read if both are possible. `kvist lifetimes --locals`
shows the candidate sources of the result.

```clojure
(defstruct Caption [left: string right: string])
(defn pick [key: Caption] -> string key.left)

(let [left (strings.clone "L")
      right (strings.clone "R")
      selected (pick (Caption left right))]
  (println selected))

(let [key (Caption (strings.clone "L") (strings.clone "R"))]
  (println (pick key)))
```

In the first example, the temporary record lends two existing
descriptors to a read-only procedure. The local strings retain their
cleanup. In the second, the named record owns both fresh allocations.
Putting both `strings.clone` calls inside an unnamed constructor passed
to `pick` would leave no binding to release them. The compiler points
at the allocation and asks for a separate binding.

The [tracked examples](../experiments/collection-contracts/text/main.kvist)
cover direct field reads and an optional reader with an early return.
The compiler checks visible read-only bodies and simple forwarders.
A procedure that consumes the record, deletes a sibling field or hides
its effects behind an opaque call does not qualify. This analysis does
not make every record field borrowed. Do not return a selected string
past the cleanup of its owner. Use `strings.clone` for an independent
result.

A [protocol lookup](protocols.md#returning-text-from-a-lookup) can
also expose a string in the first result slot. Its selected adapter
must establish an origin on every exit. A wrapper can introduce a
second possible owner on a miss. The [invoice tests](../experiments/functional-vev/borrowed/README.md)
check the borrowed address, a separate fallback and an independent
rendered copy that survives closing the database.

### Owned reader results

For a reader returning owned storage, bind both slots. In this example
the reader always allocates. The same `defer` covers both exits.

```clojure
(defn allocate [n: int hit: bool] -> [items: []int ok: bool]
  (return (make []int n) hit))

(defn size [hit: bool] -> int
  (let [[items ok] (allocate 3 hit)]
    (defer (delete items))
    (if ok (len items) 0)))
```

The compiler rejects discarding a known managed result, an owned text
result or an owned slice via `or-else`. The [regressions](../tests/compiler_optional_slice_test.odin)
cover direct named Kvist results. Opaque callbacks and foreign readers
can require separate checks. In a [generic fallback policy](../experiments/core-foundations/lookup-methods/README.md)
the reader and fallback share a value type. Use plain values there.
Keep the lifetime contract explicit for readers that produce storage.

## Manual Control

Automatic cleanup is optional in the practical sense: writing `delete`,
`defer`, `errdefer`, or the exact custom destructor remains valid and visible
in generated Odin. The engine accounts for those operations so it does not
also emit an automatic destructor on the same path. Ambiguous ownership,
unknown native destructors, captures, and unsupported storage intentionally
fall back to explicit cleanup with a diagnostic where useful.

This preserves the important Odin properties: deterministic destruction,
allocator choice, inspectable generated code, explicit transfer, and the
ability to manage resources manually where that control matters.

### Deleting through a pointer

A helper can take over the cleanup of a caller's native container.
For example, this map has one cleanup on scope exit.

```clojure
(defn- dispose [counts: ^map[int]int]
  (delete counts^))

(defn demo []
  (let [counts (make (map int int))]
    (defer (dispose (addr counts)))
    (set! (get counts 1) 2)))
```

Kvist can prove that the helper deletes the value behind the pointer
when its entire body is a direct `delete` of that dereferenced parameter.
The caller must pass the local's address directly. `kvist lifetimes`
describes this relationship. A call made immediately invalidates existing
views. A deferred call leaves them usable until cleanup. If control
returns before the `defer` is reached, the inferred cleanup still runs.

Reading the length through a pointer leaves the caller responsible for
the allocation. A parameter or procedure named `delete` can perform a
different operation. The compiler preserves that call and keeps its
own cleanup separate. A helper that replaces the value after deleting it also
falls outside this proof. For more complex helpers, give the caller one
clear cleanup path and check generated Odin and memory-tracked tests.

## Deliberate Boundaries

The completed local engine tracks named locals, supported aggregate fields,
aliases, branches, loops, and lexical exits. The following are separate future
features rather than missing special cases in this engine:

- arbitrary borrows stored inside general containers;
- borrow provenance captured by closures;
- field-sensitive provenance for every imported or union representation;
- whole-program lifetime proofs across unknown foreign calls;
- automatic cleanup for opaque resources without an exact destructor and
  success-condition contract.

Until those features have explicit representations, Kvist remains
conservative: it skips automatic cleanup or asks for explicit ownership rather
than guessing. Extending one of these boundaries should introduce a general
place, relation, or call-contract capability and corresponding control-flow
tests—not a new surface annotation or a source-spelling exception.
