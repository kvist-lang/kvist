# Functional Vev on standard Kvist

This is an application check for the [abstractions plan](../../docs/abstractions-plan.md).
The [older Vev test](../data-integer-ranges/generated/vev/README.md)
still covers Data conversion, diagnostics and resource ownership.
Here the question is whether application-defined types can participate
in the same operations as built-in collections.

The [indexed call check](indexed-calls/README.md) follows a database
lookup through an overloaded reverse lookup to `count` and `into`.
It checks the group emitted for Odin and the source of each result
signature at the caller's file, line and column.

The [typed lookup check](try-lookup/README.md) compares explicit result
pairs with `try` on Vev's text and number keys. It checks that borrowed
text still refers to the live database allocation after the reader returns.
The [record check](try-lookup/README.md#overloaded-record-readers) exercises
`try` on an entity and on both overloads of the incoming link reader.
It follows a user to accounts and then to invoices.

The [external owner check](external-owners/README.md) compares live
and expired invoice revisions across a write, a clear and retention
by a second owner. All expired reads are compile-only probes.

The [task comparison](summaries/README.md) resumes two ordered indexes
and measures when counting incoming links once pays off across queries
on the same snapshot. A [link preview](summaries/README.md#preview-a-shared-prerequisite)
uses one rule to scan existing links and check a proposed link. It
identifies both tasks that would share a prerequisite.

The [invoice comparison](invoices/README.md) measures a keyed fold
and the existing transducer on the same join, including a failure
after two currencies have contributed to the totals.

The [journal reader](journal/README.md) uses the same Kvist cursor loop as
a [weather file](../collection-contracts/rows/README.md). A consumer can
stop after two edits while a writer still validates every frame.
The [buffered version](journal/README.md#indexing-a-buffered-journal-in-batches)
stages an index in batches and discards it on a short read or failed
write.

The [journal recovery comparison](recovery/README.md) tests a later
snapshot with two static callbacks, inferred initial values and explicit
nonempty seeds. The [history overload comparison](journal/README.md#sharing-history-calls-across-journals-and-explicit-backends)
checks the same choice across journal and explicit backend calls, including
the invoice clients. Both comparisons use standard Kvist.

For an independent consumer built on the next API snapshot, see
[typed attributes, saved transformations and drafts](fields/README.md).
That fixture has its own command and test counts. The
[borrowed invoice consumer](borrowed/README.md) measures a live read,
an independent message and scalar protocol methods on full invoice rows.
The [attribute comparison](attributes/README.md) calls the public
overload from `keep`, makes the generated readers private and compares
the generated client with the explicit calls. It also compares invoice
decisions using `case` and native constructor patterns. The separate
[request comparison](requests/README.md) tries one union for preview
and approval in the two real CLI handlers and checks the journal.

The [transaction example](transactions/README.md) combines a named array
type, invoice changes and an optional amount reader. It runs independently
of Vev. A separate replay exercises the same operations in Vev's adapter.

## Run the comparison

Use Odin on `PATH` and local Git checkouts containing the pinned revisions.
Record `git rev-parse HEAD` in Kvist with the output. The [driver](verify.py)
uses `git archive` for both Vev snapshots. It runs from temporary directories
and never changes Vev's checkout, dependencies or compiler pin.

```sh
python3 -Bu experiments/functional-vev/verify.py --vev ~/Projects/vev --compare
```

The candidate defaults to a standard build from this checkout. To test
an installation, pass its executable and package root together.

```sh
python3 -Bu experiments/functional-vev/verify.py --vev ~/Projects/vev \
  --compiler ~/.local/lib/kvist/bin/kvist --library ~/.local/lib/kvist
```

Omit `--compare` for just the candidate. In comparison mode Kvist
`3ce877cd` is built once with default options and once with only
`-define:KVIST_EXPERIMENTAL_EXTENSIONS=true`. The driver also builds
the older Vev pin with that flag. Each compiler uses matching packages
and its own cache. The log includes the Vev revisions, their Kvist pins
and a digest for each compiler binary used.

## All tracked debug suites at one revision

```sh
python3 -Bu experiments/functional-vev/verify.py --vev ~/Projects/vev --full
```

With `--full` the candidate runs all 29 suites in Vev `9cf195b9`,
including `entities` once. The driver reads the suite list from the
archived `experiments/functional/check.sh` as data and compares it with
the per-suite counts in [verify.py](verify.py). This gives 172 tracked
tests, including the single test in `reservations/oracle`. The comparison
covers the debug tests only. Vev's optimized runs, live dependency
checks and process demos are separate checks.

Combining `--full --compare` keeps the original four historical controls
below and the candidate's three suites at `e4309951`. Only the candidate's
`9cf195b9` run expands to 29 suites. Each revision has its own totals.

## What is checked

| Vev | Kvist pin | Suite | Tracked tests | Representative behavior |
| --- | --- | --- | ---: | --- |
| `e4309951` | `ee112298` | `tests` | 10 | Count and reduce facts, reduce an entity and choose a fallback for a missing number. |
| `e4309951` | `ee112298` | `sets/tests` | 3 | Reduce ordered unions, intersections and differences. Exercise `take 2`, `take 0` and all 256 subset pairs. |
| `e4309951` | `ee112298` | `lookup` | 3 | Use one scheduling function with a draft array and a DB attribute. Distinguish zero from missing. |
| `9cf195b9` | `3ce877cd` | `entities` | 7 | Recover a concrete entity from typed account and user views. Read values at the selected revision, including file-backed cases. |

In addition to the runtime assertions the driver checks the selected
implementation names in the four generated Odin callers above.
It checks for memory
tracking and refuses leaks, invalid frees and unexpected ownership
warnings. Nine suites, including `entities`, read the same page code.
The driver allows at most one conservative KVO008 for a file handle
at `durable/pages/read.kvist:52:43` in each of those nine suites.
No files in Vev are patched for this comparison.

## Boundaries measured on 30 December 2026

At Kvist `3ce877cd` all four standard builds stop at the import of
`kvist:coll` in `vev/views.kvist:3`. The same revision with extensions
passes all 23 tests. The older pin `ee112298` with extensions also passes
the 16 tests from `e4309951`.

The first standard candidate with collection adapters and integer Lookup
passed the first 16 checks. The next independent limit was the fixed
record result of `EntityView.entity` in `entities/view/view.kvist:7`.
For that intermediate compiler, add `--expect-entity-boundary` to require
this precise rejection and successful execution of the other three
suites. The default requires all 23 tests to run.

The subsequent standard build with fixed record projection passed all
23 tests. All three original suites had zero ownership warnings. The
entity suite retained the same single KVO008 as the extension build.
The full run at `9cf195b9` passed 172 tests across 29 suites. Nine suites
reported that same KVO008 at one source location.

The entity experiment uses a macro to recover the concrete entity before
calling an ordinary text or number overload. A passing entity suite
covers the concrete overload. The separate [invoice comparison](borrowed/README.md)
exercises an associated string field and the limit at the database handle.

## Trying the same query in Vev

Add `--single` to run a separate experiment after the unmodified entity
checks. The driver makes a second temporary copy of the functional app
and imports [`single`](../../docs/packages.md#selecting-exactly-one-item)
from the standard library.
Only this copy replaces the two cursor reads inside `owner`.

```clojure
(import coll "kvist:coll")

(let [e a.ref [id result] (coll.single (v.values e.db e.id owned-by))]
  (when (= result .Empty) (return (User) .Missing))
  (when (= result .Many) (return (User) .Ambiguous))
  (let [[person ok] (user e.db id)]
    (when (not ok) (return (User) .NotUser))
    (return person .Found)))
```

The library answers a question about the number of results. Vev decides
what missing, ambiguous and wrongly typed links mean, and which database
snapshot to read. The driver checks all seven entity tests and the calls
in the generated model package. The selected `single` takes a concrete
`Neighbors` and calls its reduction procedure. The [Ro planner trial](../ro-config/README.md#is-the-display-order-the-only-change)
uses the same query on a Data vector of changed fields.

```sh
python3 -Bu experiments/functional-vev/verify.py --vev ~/Projects/vev --compare --full --single
```

Report the trial separately from the unchanged application. Tests repeated
in the trial are already part of the 172 original tests.

## Package boundaries reported by Vev

Two reads used to fail in different places at Kvist `7f83ddaf`.
A consumer reading `b.terms.key` got
`source package member is private or undefined`. Separately, a package
that defined `org-number` with an imported constructor and passed
`org-number.key` to another global initializer emitted an unqualified
`org_number.key`. Odin reported `Undeclared name: org_number`. A
function with a local binding for the record provided a workaround.

The [regressions](../../tests/compiler_binding_fields_test.odin) check
both namespace boundaries, private and unknown names, shadowing and
same-size edits of the declared field. The [billing fixture](fields/README.md)
uses direct field reads in the consumer.

### Open question about conditional writes

The [invoice write check](conditional-writes/README.md) compares separate
bindings with a shared conditional binding before a write. The two
validation helpers return the same incoming database handle and a
decision. The compiler accepts both versions of this check. The
[ownership rule](../../docs/ownership.md#returning-the-same-opaque-handle)
also applies when a record wraps the handle.

```clojure
(def DB (distinct rawptr))
(defenum Status [Ok Missing])
(defn clear [db: DB] -> [after: DB issue: Status] (return db .Ok))
(defn write [db: DB n: int] -> [after: DB issue: Status] (return db .Ok))
(defn edit [db: DB remove: bool] -> Status
  (let [[after error] (if remove (clear db) (write db 42))] error))
```

The actual Vev writes can publish new revisions. Vev keeps the
bindings inside each branch with standard Kvist. With five library
lifetime declarations the [experimental build](conditional-writes/README.md#publishing-a-new-revision)
also accepts both forms of the shared write and diagnoses reads after
the writer closes.
The [compiler tests](../../tests/compiler_conditional_binding_test.odin)
cover incompatible results.

## Invoice application and migration reports

Vev `d4464453` contains an invoice application and pins standard Kvist
`7f83ddaf`. This is a separate check from the 29 functional suites and
the five tests in the [attribute consumer](fields/README.md). From the
root of a committed Kvist checkout, run Vev's own script on an archive.

```sh
(
  set -eu
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  git -C ~/Projects/vev archive d4464453a933eab3af161da06b8f95c85d904c96 \
    examples/invoicing experiments/functional | tar -xf - -C "$work"
  KVIST_ROOT="$PWD" KVIST_REVISION_OVERRIDE=$(git rev-parse HEAD) \
    bash "$work/experiments/functional/check.sh" invoicing
)
```

This script compiles from Git, runs 13 tests with memory tracking in
debug and optimized modes and checks multiple processes reading and
writing a temporary journal. On 30 December 2026 the unchanged app
passed, including migration, rejection of stale previews, issue,
historical reads and ordered batch output. The existing file-handle
warning at `durable/pages/read.kvist:52:43` remained.

We repeated the checks in a second archive, replacing the `unique-org`
function in `accounts/accounts.kvist` with the following binding and
using `a.unique-org` at its four call sites. This variant passed too.

```clojure
(def unique-org (v.unique org-number.key))
```

### What the compiler knows about returned text

The [small regression](../../tests/compiler_deferred_record_inputs_test.odin)
below used to report that the returned report depended on `ops`.
The procedure uses `ops` as scratch space. Its text comes from a
separate argument. The compiler now accepts this and still emits the
deferred deletion.

```clojure
(defstruct Report [text: string converted: int])
(defn migrate [text: string ops: ^[dynamic]int] -> Report
  (append ops 1)
  (Report text 1))

(defn install [text: string] -> Report
  (let [ops (make [dynamic]int) :defer
        report (migrate text (addr ops))]
    report))
```

This check requires a fresh temporary array, a direct call as the
result or final binding and a direct record constructor. The callee
can append simple values to the array. Each string field must come
from a literal or a separate string parameter. A returned view of the
array, another deferred string owner, reassignment and unresolved
origins still require the existing checks. Editing the body of an
imported producer invalidates the caller's proof.

**The full migration has a wider contract.** In a third archive,
replacing the final success expression of `billing/schema.kvist` with
`(return after report)` still reported a dependency on `ops` at
line 55. That producer reduces facts and can return text
from a fact on failure. Keep the explicit success record in Vev.
A future change must distinguish the success path with no text from
a failure that borrows text from the database, while continuing to
reject text derived from a temporary buffer.
