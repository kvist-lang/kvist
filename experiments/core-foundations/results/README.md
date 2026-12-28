# P60 and P65 · Named results in value protocols

The [record printer](../printing/README.md) returns an `out.Result` with
`written` and `err` fields. A caller that only needs to unpack the count
and error can use the [pair protocol](pair/pair.kvist) instead. Both
contracts are experimental and both use the same
[formatting procedure](../printing/version/version.kvist).

```clojure
(defprotocol Printable
  (print-to [x: $Self dst: io.Writer] -> [written: int err: io.Error]))

(defn report [x: (Printable $V) dst: io.Writer] -> [n: int failure: io.Error]
  (print-to x dst))
```

## Choosing a result

The [example](app/main.kvist) opts into two independent adapters. The
names `out` and `pair` distinguish the protocols even though both declare
`print-to` on the same version type. Each expression below writes the
version to the caller's writer once.

```clojure
(let [record (out.print-to v dst)
      [n err] (pair.print-to v dst)
      [written failure] (pair.report v dst)]
  (println record.written n written record.err err failure))
```

Use a record to store the result or pass it on as a single value. Use
named outputs when the caller normally destructures the result at once
or returns it directly from another procedure. The compiler checks
the number, order and types of the results. Result names belong to
each declaration. The [pair adapter](version/version.kvist) is free
to call the first slot `n` and the second `failure`.

An output error may arrive with a nonzero count, even on the last
byte. Both contracts preserve that count. A caller deciding whether
to retry must keep it. Use `try` only when dropping the other outputs
on failure is appropriate. The [tests](tests/main.kvist) demonstrate
`try` on an unrelated operation returning a pair of integer bounds
and a boolean status.

## P65. Carry a reference in each Data slot

An [envelope](envelope/envelope.kvist) has a value, a revision and a
visibility flag. The [lookup protocol](lookup/lookup.kvist) returns the
value and a fresh history node with the revision between them. Its adapter
always supplies both references, including when visibility is false.

```clojure
(defprotocol Readable
  (read [x: $Self] -> [item: Data revision: int history: Data ok: bool]))

(defn forward [x: (Readable $T)] -> [v: Data n: int trail: Data found: bool]
  (read x))
```

For `(envelope.Envelope [17] 3 true)`, each of these calls returns
`[17]`, `3`, `[[17]]` and `true`. Use `_` for results you do not need.

```clojure
(let [[item revision _ found] (lookup.read x)
      [_ _ history ok] (lookup.forward x)]
  (when (and found ok)
    (println revision (count item) (count history))))
```

Each Data slot transfers one reference. Returning an existing field
retains it and returning a fresh vector transfers the newly created
reference. The consumer releases each discarded slot independently.
Binding a result keeps it alive for the binding's scope. Returning that
binding from the caller preserves the reference for the next consumer.

```clojure
(defn history-of [x: envelope.Envelope] -> [result: Data ok: bool]
  (let [[item revision history] (try (lookup.read x))]
    (when (= revision 3) (return history true))
    (return item true)))
```

The failure path of `try` releases both Data results before returning
the status. To preserve partial results on failure, bind all four slots
and return the desired values explicitly. In extension builds, `:or-return`
rejects a managed Data result. That form assigns directly into the
enclosing named outputs and a later return could overwrite a live
reference. Guarded `:or-continue` and `:or-break` bindings clean up a
discarded slot before transferring control.

## Supported types and diagnostics

A value operation has a `$Self` parameter and no callback. Its result
vector uses ordinary named return syntax. Concrete plain values include
scalars, aggregates that pass Kvist's recursive plain-value check and
imported Odin enums such as `io.Error`. In a vector of at least two
results a slot may also be the built-in `Data`. Spell that type directly
in both the contract and implementation. A lone named `[value: Data]`
uses a different scalar binding path and remains unsupported.

P75 lets a [lookup adapter](../lookup/README.md) supply a concrete
plain type in a single `(result Self)` slot. A named slice or `Data`
still requires its own explicit type and ownership checks.

Only the selected implementation appears in a concrete call. An
`io.Writer` still invokes the destination's procedure pointer.
Operations that accept a generic callback continue to require a
single result.

P70 also accepts one direct slice of plain elements in a tuple.
For example, the [native reader](../native-results/README.md) can
combine a slice with independently managed results.

```clojure
(defprotocol Reader
  (read [x: $Self] -> [value: Data bytes: []int present: bool]))
```

The selected adapter must consistently allocate the slice with the
default allocator or borrow it from an input. An unsupported slot such
as `[]Data` fails even without an adapter. Strings, pointers, dynamic
arrays and records containing borrowed or managed fields still require
a separate lifetime proof. Use an ordinary typed function with an explicit cleanup or
transfer point for these cases.

### Evidence behind the boundary

The P60 prototype leaked 152 bytes in two allocations for a directly
called operation returning a freshly built single-item Data vector and a
boolean. A constrained generic wrapper cleaned up the same value. The
direct call emitted the chosen procedure but ownership analysis looked
up the protocol method's name. The compiler now uses the receiver to
select the adapter for result count, binding types, cleanup and discard.
The same four-case probe still leaked 24 bytes per call for freshly
allocated three-integer slices on both paths. P65 therefore rejected
both cases. P70 checks the selected adapter before scheduling cleanup.
Treating all slices as fresh could free storage owned by the caller.

A separate probe found that a lone named Data result leaked 152 bytes
on each path. Four `[_ ok]` bindings with `:or-continue` leaked a total
of 608 bytes before guarded discards began using the same cleanup path
as ordinary destructuring. These observations come from tracked runs
on macOS arm64.

## Verification

```sh
python3 experiments/core-foundations/results/verify.py
```

The [verifier](verify.py) builds the extension compiler or accepts
`--compiler PATH`. Seven tests run with memory tracking in debug and
optimized builds. Eight writer limits cover zero progress, a partial
prefix, an error on the final byte and success. The test with a
caller-backed builder observes zero allocations through
`context.allocator` across all three calls. A different writer may
allocate internally.

The managed tests exercise two nonadjacent Data slots, early returns,
failed `try` calls, whole-call discard and ignored slots. An equal-size
edit changes `Data` to `[]u8` in the imported contract while retaining
the file timestamp. The unchanged adapter still returns Data in that slot. Cold and cached builds must reject the mismatch and run the
tracked tests again after restoration.

The verifier compares `lifetimes --calls` with emitted Odin, runs the
flat and packaged application and checks both cold and warm builds.
Changing one result type in the protocol or adapter must invalidate
a cached caller even when file size and timestamp stay fixed. Restoring
the signature must restore the output. The
[compiler tests](../../../tests/compiler_protocol_results_test.odin)
cover malformed declarations, mismatched implementations, aliases,
nested borrows, unsupported managed outputs, guarded forwarding, fresh
and borrowed slices and pointers to imported enums.
