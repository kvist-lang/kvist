# Decode once and deliver each record

This experiment asks whether a Kvist library can hand a whole record to
a writer without allocating a new array for each one. The input starts
each record with its size in bytes. A zero length is a valid empty
record. The [unpack command](command.md) strips the headers.

```clojure
(def records (frames.decode 255))
```

The same rule runs over a slice, an interval that only supports reduction
and a cursor that reads from an Odin stream. Each run opens its own
[decoder](decoder.md) with a fixed buffer. The decoder lends a slice of
that buffer to the consumer. There are two ways to finish reading it
before the next input can overwrite it.

| Need | Consumer | What survives |
|---|---|---|
| Score each record | [Map a named function](measure/main.kvist) | A number |
| Stream records to a destination | [Reduce directly](delivery/delivery.kvist) | Completed records, accepted bytes and an error if delivery stopped |

The [writer](sink.md) retries only the unwritten suffix. A call can
accept bytes and fail at the same time. In that case the byte count
advances and the record count stays put. The reducer records the error
before stopping. No subsequent byte is requested. The application owns
both streams.

## What Kvist checks

The decoder, delivery policy and writer are Kvist code. The writer works
with the standard compiler. The library step and checked reduction still
require `KVIST_EXPERIMENTAL_EXTENSIONS`.

A terminal reducer must have a plain accumulator. The compiler follows
direct Kvist calls with matching slice parameters and checks their bodies.
It permits by-value iteration, `len`, further slicing for a checked call
and a synchronous write through the imported `core:io` package. Saving
the slice, capturing it in a nested callback and passing it to an unknown
function are rejected. The check is deliberately conservative. It can
reject shadowed names and recursive or very deep call chains.

The native writer must consume or copy the bytes before returning.
Kvist cannot inspect a foreign callback or guarantee what injected Odin
does. A library also has to keep the backing field valid until the next
feed, finish or close. To retain the result, project it immediately into
an independent value or choose a representation with owned storage.

## Reproduce

Run from the repository root with Odin on the path.

```sh
python3 -B experiments/framed-stream/verify.py
```

The [verifier](verify.py) builds the experimental compiler, runs three
memory-tracked suites in debug and optimized modes, checks the generated
loop and compares the executable with an independent decoder. It also
edits the writer without changing its interface, file length or timestamp.
Both warm and cold builds must reject the version that saves the slice.
Restoring the original body must allow compilation again.

- [Decoder tests](decoder-tests/main.kvist) compare 7,344 prefix,
  corruption, limit and quota combinations on each of three inputs.
- [Writer tests](sink-tests/main.kvist) cover 3,840 combinations of
  payload length, chunk width and retry budget.
- [Delivery tests](delivery-tests/main.kvist) compare 891 input and
  failure boundaries on a cursor and a reduction-only source, including
  disposal and the exact number of pulls.
- [Command tests](verify_command.py) compare output, diagnostics and
  exit status on 637 inputs, including buffer boundaries.
- [Measurements](measure.md) compare a handwritten parser and a named
  composition on both complete and truncated input.

With an experimental compiler, inspect the actual hand-off using

```sh
kvist lifetimes experiments/framed-stream/delivery/delivery.kvist --calls
```

The `borrow` row for `records` points to `feed` in the decoder package
and names `s.buffer` as the source of the slice.
