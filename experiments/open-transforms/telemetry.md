# Decode a stream and report the committed prefix

The [unpack command](unpack/main.kvist) reads pairs of bytes from standard
input. Each pair contains a repeat count and a sample. A count of two
followed by 65 writes `AA`. Zero is a valid count. The decoder accepts
counts through 64. The meter rejects emitted samples above 200.

## Run the command

From the repository root, build the example with library steps enabled.

```sh
work=$(mktemp -d)
odin build src/cli/kvist -warnings-as-errors \
  -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:"$work/kvist"
export KVIST_ROOT="$PWD/src/kvist" KVIST_CACHE_DIR="$work/cache"
"$work/kvist" compile experiments/open-transforms/unpack/main.kvist \
  --packages -o "$work/unpack.odin"
odin build "$work/unpack.odin" -file -warnings-as-errors -out:"$work/unpack"

printf '\002A\001B' | "$work/unpack"
printf '\002A\001B\003' | "$work/unpack"
```

Both invocations write the same three bytes, `AAB`, with no newline.
The second ends before the final sample arrives. It prints
`Truncated after 3 bytes` on standard error and exits with status 1.
The [verifier](verify.py) checks both output streams and the exit code
for seven inputs, including embedded zeroes and a stream spanning several
input buffers.

## One rule, two independent libraries

```clojure
(def readings (comp (checked.unpack 64) (meter.limit 200)))
```

The [decoder](checked/runs.kvist) knows how to expand a count and report
a missing byte. The [meter](meter/meter.kvist) knows which values are in
range. Each package defines its own error enum. The [application](telemetry/telemetry.kvist)
maps those enums to one receipt with ordinary functions.

```clojure
(def- failed (overload bad-record overload-fault))
```

The compiler selects the handler for each stage by its error type.
The two-argument form receives the accumulator at the moment of failure.
A one-argument handler can discard the prefix and return a fresh value.
Missing or ambiguous conversions fail compilation. All arms must return
the same plain accumulator type. This interface is still experimental.

The destination uses [ordinary writes](writer.md). If a write fails,
`reduced` stops the producer. A receipt counts bytes accepted during
that call, even when several calls share one destination. The application
also preserves the underlying I/O error for the command-line diagnostic.

| Condition | Receipt | What survives |
|---|---|---|
| Complete input | `.None` | All decoded bytes |
| Count above 64 | `.BadRecord` | All earlier runs |
| Count with no final sample | `.Truncated` | All earlier runs |
| Sample above 200 in a nonempty run | `.Overload` | All earlier runs |
| Read or write error | `.ReadFailed` or `.WriteFailed` | The byte count accepted by the writer |

## Traversal and ownership

The [input package](input/input.kvist) defines a cursor and derives
`Reducible` with `coll.reducible-from`. The application imports it directly
to opt into that traversal. The same generic `deliver` function also
accepts an integer slice. The cursor reads into a fixed 4 KiB buffer.
A stop prevents another pull. Bytes already buffered may have been read
ahead from the underlying stream. The caller owns and closes both streams.

When a read returns both bytes and an error, the cursor delivers those
bytes before reporting the error on the next pull. A write failure that
stops the run first therefore wins. A read returning zero bytes without
an error may be temporary. After 128 consecutive empty reads the cursor
reports `.No-Progress`. Only `.EOF` ends the input normally.

The [tests](telemetry.kvist) reuse one bounded destination, distinguish
read errors from clean EOF and verify the accepted bytes. This example
writes one sample at a time to make partial writes observable. A real
device may benefit from batching or a buffered writer.
