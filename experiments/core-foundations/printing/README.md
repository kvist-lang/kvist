# P54 · Printing a domain value

The [release report](main.kvist) writes `1.2.3 -> 4.5.6` without a trailing
newline. The previous version must fit in a twelve-byte field. The current
version goes straight to the caller’s stream. Both use the same
[external printer](version/version.kvist). The [model](../model/model.kvist)
has no output dependency.

```clojure
(import model "../model")
(import out "output")
(import vprint "version")

;; With dst of type io.Writer and storage supplied by the caller
(let [v (model.Version 1 2 3)
      field (out.render v storage[:])
      streamed (out.print-to v dst)]
  ...)
```

The application selects the adapter by importing `version`. Removing the
import produces `expected Printable receiver, got Version` at the call
to `render`. The [output package](output/output.kvist) knows only the
contract and how to wrap a bounded slice as an Odin writer.

```clojure
(defstruct Result [written: int err: io.Error])

(defprotocol Printable
  (print-to [x: $Self dst: io.Writer] -> Result))
```

## What the caller can rely on

- `written` counts accepted bytes, including a prefix accepted together
  with an error. Check `err` even when the count equals the expected length.
  Replaying the entire value after partial progress can duplicate bytes.
- `render` writes only into the supplied slice. A four-byte slice receives
  `1.2.` and returns four bytes with `.Short-Buffer`. The caller owns the
  slice, including the prefix left on failure. No terminator is appended.
- The printer borrows the writer synchronously. The writer must copy any
  bytes it keeps. The caller handles flushing, closing and durability.
- `Version` displays three signed decimal integers separated by dots.
  Three minimum 64-bit integers and two dots fit in 62 stack bytes.
  This is a display convention. It performs no version validation or
  serialization.
- The adapter uses [sink.write!](../../framed-stream/sink/sink.kvist)
  with a zero stall budget. Positive short writes advance to the remaining
  suffix. A stall returns `.No-Progress` immediately. A terminal error
  preserves the accepted count, even on the last byte.

## Evidence and limits

From the repository root, run

```sh
python3 experiments/core-foundations/printing/verify.py
```

The verifier builds a compiler with experimental extensions enabled.
Pass `--compiler PATH` to reuse one.

The [six tests](tests/main.kvist) run with memory tracking in debug and
optimized builds. They exercise bounded writes, signed limits, stream
reuse and a second printer that writes a tag before delegating to the
version printer. A matrix of 100 width and failure positions checks the
exact prefix, error and number of calls against the direct implementation
and independent expectations. The allocation test observes zero allocations through
the tracked context allocator across successful and failed writes to these
destinations. Other writers can have their own allocation costs.

The verifier checks `lifetimes --calls` and generated Odin. Both the
specialized `render` body and the direct stream call invoke
`print-version` by name. The Odin writer still invokes its procedure
pointer. The verifier runs the flat program, changes the adapter’s
separator while preserving the file size and timestamp, and checks
stdout across cached and uncached package builds. Missing adapters and
a mismatched writer type must fail in Kvist.

This trial leaves `println`, `str` and EDN unchanged. An explicit
`io.Writer` already covers both destinations. The extra result struct
is a current language limitation. A protocol method returning
`[written: int err: io.Error]` produces `invalid defstruct field type metadata`.
An ordinary Kvist function such as `sink.write!` can return this pair
directly. Before promoting this protocol, decide whether it should use
the ordinary pair and how to surface failures in convenience functions.
