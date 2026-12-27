# Compatibility with Kimen and Vev

The [offline verifier](verify.py) reads pinned Git objects from two
local repositories. It copies only Kvist sources and Odin sidecars to a
temporary directory. It builds both compiler modes and compares the
applications' behavior and ownership diagnostics. Run from the Kvist root
on a system with Odin and a system SQLite library.

```sh
python3 -B experiments/static-extensions/applications/verify.py --repos ..
```

Use `--app kimen` or `--app vev` for one application. With existing
compilers from this checkout, add `--default /path/to/kvist` and
`--experimental /path/to/kvist-exp`. The Vev check compiles the database
engine several times and may take several minutes.

The [build-time policy fixtures](../../buildtime/applications/README.md)
compare Kimen and Ro procedures with constants produced at expansion time.
The [Vev enum verifier](verify_enum.py) runs the standard compiler against
the sort order of all 13 value kinds, then adds a variant to the snapshot
to check that the diagnostic names the missing case.

```sh
python3 -B experiments/static-extensions/applications/verify_enum.py --repos ..
```

## Kimen

Revision `c6d41d3` parses synthetic mapping files in a private directory.
Only `map lint` runs. The binary receives a temporary home with no inherited
vault settings or credentials. The verifier checks exit code, standard
output and standard error for valid and malformed records and duplicate
stdin mappings, including strict mode with the flag in either position.

After the unchanged application passes in both modes, the experimental
compiler builds a copy with [arg-flag?](arg-flag.kvist) using a captured
predicate and the automatic `find` operation. The verifier checks the
generated specialization and replays the same five cases.

## Vev

Revision `2dce405c` runs a transaction, a Datalog query, a pull and an info
request through the CLI. Each mode uses a fresh SQLite database. Subsequent
commands reopen the same file. The test compares persisted results and
metadata across modes. Both compilers run all 12 upstream tests in
`managed_ownership_test.kvist` with memory tracking.

Two [additional tests](relations.kvist) use the experimental core. A
relation created from temporary Data exposes a slice owned by Vev's
`Query-Input`. The test selects the first column with `keep-indexed`,
sums the ids, checks a string cell and invokes Vev's own cleanup.
The verifier rejects KVO005 for that full slice. Returning the record
disarms automatic cleanup of the original `flat` buffer. A partial slice
or an explicitly deferred owner still requires lifetime checking. A
nested pull pattern exercises `map` with a field selector and `find`
with a predicate. The owner outlives all reads in both tests.

The applications already produce conservative ownership warnings.
The verifier reports counts and rejects additional diagnostics relative
to the default compiler for the same source. The two experimental examples
must also fit within their respective upstream warning sets.

## Deriving functions for Vev

Run the optional [derivation tests](derive.kvist) on the same snapshot.

```sh
python3 -B experiments/static-extensions/applications/verify.py --repos .. --app vev --derive
```

The verifier adds the [codec library](../../derivation/codec/codec.kvist)
to the temporary source tree. When supplying `--experimental`, build
that CLI with both `KVIST_EXPERIMENTAL_EXTENSIONS=true` and
`KVIST_EXPERIMENTAL_DERIVATION=true`. The tests check the order and
contents of a generated Data map for `Query-Stats` and the names of
`Value-Kind` variants. They deliberately import `kvist:data` as `data`
before importing Vev, which uses the alias `kdata` alongside implicit
Data operations. Both tests use memory tracking and the same warning
baseline as the other Vev fixtures.

## Using existing Vev functions during compilation

The [transaction example](tx-attributes.kvist) uses three ordinary functions
from the pinned Vev package without editing them. The generator calls
`vev.tx-data-op-known?` to reject unknown operations. It then calls
`vev.tx-data-op-needs-attr?` to decide which checks to emit.

```clojure
(derive attribute-check vev.Tx-Data add-attribute? ":db/add")
(derive attribute-check vev.Tx-Data retract-entity-attribute? ":db/retractEntity")
```

For addition the generated body is
`(and (= item.op ":db/add") (vev.attr-name-valid? item.a))`. For entity
retraction it is just `(= item.op ":db/retractEntity")`. Both keep the
operation check because the actual transaction arrives at runtime.
When the attribute is known during expansion, the generator can also
call the original `vev.attr-name-valid?` with its string argument.

```clojure
(derive fixed-attribute vev.Tx-Data add-name? ":db/add" ":user/name")
```

The generated body is `(and (= item.op ":db/add") (= item.a ":user/name"))`.
An invalid attribute or an operation that takes no attribute fails at
the derive request. These predicates cover only the operation and its
attribute requirement.
Vev remains responsible for validating the transaction as a whole.

```sh
python3 -B experiments/static-extensions/applications/verify.py --repos .. --app vev --build-call
```

This option enables derivation and build calls for the experimental CLI.
A prebuilt experimental CLI also needs static extensions. The verifier
checks all three expansions, invalid operations and attributes and three
memory-tracked tests against the equivalent runtime policy. It also
checks that the tests introduce no new ownership diagnostics. The option
can run together with `--derive`.

## Frontend cost

26 December 2026 on an Apple M1 Pro, macOS arm64, Odin
`dev-2026-09:a2fb372b7`. The [benchmark](bench_frontend.py) uses the
default compiler and matching library from each revision. Both see
the same pinned application sources with ownership auditing enabled.
It disables compilation caching and alternates compiler order.
Each sample must run the analysis phase and produce the same diagnostics
as other samples of that revision.

```sh
before=$(mktemp -d)
git archive d22285c9 | tar -xf - -C "$before"
python3 -B experiments/static-extensions/applications/bench_frontend.py \
  --repos .. --compare "$before" --samples 3
```

Median milliseconds across three runs. The frontend includes reading,
resolution, expansion, analysis and Odin source emission. These numbers
exclude native compilation and application runtime.

| Application | Revision | Analysis | Emission | Frontend | Warnings |
|---|---|---:|---:|---:|---:|
| Kimen | `d22285c9` | 10.4 | 174.3 | 224.4 | 13 |
| Kimen | `477235d7` | 9.1 | 162.6 | 213.3 | 13 |
| Vev | `d22285c9` | 34,074.2 | 12,165.2 | 47,408.6 | 1,104 |
| Vev | `477235d7` | 5,842.5 | 6,755.2 | 13,830.2 | 674 |

Median frontend time fell by 70.8% on Vev and 5.0% on Kimen.

### Where the time went

A profile of the Ro client showed that resolving a procedure value could
scan every declaration looking for a global variable. The compiler now
consults the same declaration index it uses for other lookups. Names
that need no punctuation changes take a single bulk copy.

In Vev, checking one owned field could traverse a large recursive
call graph repeatedly. The [analysis](../../../src/odin/kvist/emit_ownership_analysis.odin)
indexes the places where each procedure may forward or clean up its
parameter. It resolves those calls again against current ownership
contracts, so a change in a callee can still affect callers. A search
for any possible cleanup only revisits the same declaration, parameter
and field when the new path has a larger remaining depth budget. A
separate check still requires proof across all branches for definite
cleanup. [Tests](../../../tests/compiler_emitter_indexes_test.odin)
cover recursion, shadowing, depth and changing ownership facts.

Vev previously reported uses of old fields after a loop had replaced
the whole record. Correctly tracking those assignments removes 429
KVO003 reports. The full-slice transfer accounts for one KVO005.
The remaining 674 diagnostics include 495 KVO008, 158 KVO003,
16 KVO004 and five KVO002 reports. They still require individual
review. These timings compare the complete revisions and include
the change in diagnostic volume.

## Serializing nested values

The follow-up audit of Vev reports 636 diagnostics in the CLI, including
454 KVO008 and 161 KVO003. The three newly visible transfers are in the
recursive serializer. Each of the vector, set and map branches pushes
the same owned string into `parts` and `owned-parts`. The first array
supplies the fragments to concatenate. The second records what to free.
The second push reads a local after the first has transferred it.

The verifier runs [two tests](serialization.kvist) on the original
implementation and on an [experimental replacement](serialize-items.kvist)
in the isolated copy. It checks a nested map, a vector, a set, an empty
map and a singleton containing non-ASCII text. Both versions pass with
memory tracking. The audit observes a transfer even where these executions
free each fragment exactly once.

The replacement maps the existing recursive serializer over the elements,
joins the strings with spaces and frees each original fragment once.
The array, joined body and returned text have independent lifetimes. This
removes all three duplicate transfers. There is an extra intermediate
string for the joined body. We measured allocator requests separately.

## Allocation measurements

Run the [paired measurement](../measure_apps.py) from the Kvist root
with local checkouts of Vev, Ro and the Temporal SDK.

```sh
python3 -B experiments/static-extensions/measure_apps.py --repos ..
```

The [serialization probe](measure-serialization.kvist) measures Vev
serializing a vector of repeated integer sevens. The
[selection probe](../ro/measure-selection.kvist) measures Ro selecting
active work and looking up a unit and a host. The Python runner uses
the experimental compiler for both the original and changed sources.
It never launches either application. Each line reports the variant,
operation, input count, stride for selection, allocation count, total
requested bytes and peak live bytes.

On macOS arm64 with Kvist `3e6afb4f` and Odin `dev-2026-09:a2fb372b7`,
the probes record requests to `context.allocator` during the operation.
They exclude fixture construction and printing. Each case checks its
result length and requires zero outstanding tracked bytes after cleanup.
Peak bytes are for the tracked allocator. They exclude the stack and
temporary allocator. No elapsed time was measured.

| Workload | Variant | Allocations | Requested bytes | Peak bytes |
|---|---|---:|---:|---:|
| Vev, empty vector | Loop | 5 | 260 | 260 |
| Vev, empty vector | `map` | 1 | 2 | 2 |
| Vev, 32 values | Loop | 76 | 8,066 | 4,226 |
| Vev, 32 values | `map` | 35 | 672 | 640 |
| Vev, 1,024 values | Loop | 2,070 | 265,986 | 135,170 |
| Vev, 1,024 values | `map` | 1,027 | 21,504 | 20,480 |
| Ro, all 1,024 selected | Loop | 8 | 32,640 | 16,384 |
| Ro, all 1,024 selected | `keep` and `find` | 1 | 16,384 | 16,384 |
| Ro, 128 of 1,024 selected | Loop | 5 | 3,968 | 2,048 |
| Ro, 128 of 1,024 selected | `keep` and `find` | 1 | 16,384 | 16,384 |

Vev eliminates two growable arrays and individually allocated separators.
The replacement holds one array of mapped strings, a joined body and
the final text. At that revision, Ro's `keep` reserved enough slots for every input.
That avoided growth when all items passed and used eight times the peak
storage when every eighth item passes. Both selection variants allocate
zero bytes for empty input. These are specific fixture distributions.

### After bounded reservation

At `c8618eac`, the standard build ran the same probe. Ro's `keep` with
128 matches in 1,024 inputs made one 2,048-byte request. With all 1,024
matches it made two requests totalling 18,432 bytes and peaked at
16,384 bytes. Both empty selections still allocated zero bytes.
See the [element-size and density comparison](../capacity/README.md)
for the cost of growing an initially small buffer.

The Vev CLI audit now reports 631 warnings. Of the 19 newly resolved
return-path warnings, 11 call sites still need a storage decision because
they insert a key into a map or set. KVO008 therefore went from 454 to
446. The three new KVO003 reports concern `unique-key` in
`index_storage.kvist` at lines 1518, 1547 and 1550. The procedure appends
the string to `unique-keys` and then uses it for lookup and cloning. Those
reports identify uses after a transfer under Kvist's rules. They do not
establish that the bytes were already freed.
