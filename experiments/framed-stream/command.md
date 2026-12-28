# Unpack a binary stream

The [unpack command](unpack/main.kvist) reads a length byte and that
many payload bytes for each record. Standard output contains the payloads
in order, without headers, separators or a trailing newline.

## Run

Build the program from the repository root with the experimental library
steps enabled.

```sh
work=$(mktemp -d)
odin build src/cli/kvist -warnings-as-errors \
  -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:"$work/kvist"
export KVIST_ROOT="$PWD/src/kvist" KVIST_CACHE_DIR="$work/cache"
"$work/kvist" compile experiments/framed-stream/unpack/main.kvist \
  --packages --ownership-audit -o "$work/unpack.odin"
odin build "$work/unpack.odin" -file -warnings-as-errors -out:"$work/unpack"

printf '\002AB\000\001C' | "$work/unpack"
printf '\002AB\002C' | "$work/unpack"
```

The first input encodes three records, including an empty one. It writes
`ABC` and exits successfully. The second writes `AB`, reports
`Truncated after 1 record, 2 bytes` on standard error and exits with
status 1. The decoder holds the incomplete final record back.

## Count records and bytes separately

[Delivery](delivery/delivery.kvist) applies one named rule to either a
native integer slice or a buffered stream.

```clojure
(def records (frames.decode 255))
```

A complete frame borrows the [decoder's buffer](decoder.md) until the
next input. [The sink](sink.md) writes that slice synchronously and
retries just the remaining suffix. The command allows two retries when a
write makes no progress. A failed write stops the reduction immediately
with `reduced`. The destination may already have accepted part of that
frame.

| Outcome | Records counted | Bytes counted |
|---|---|---|
| Empty frame | One | Zero |
| Complete frame, successful write | One | The entire payload |
| Truncated frame | Zero | Zero |
| Write failure | Zero | Every byte accepted, even on the failing call |

The receipt accumulates these counts over one delivery. An I/O failure
also returns the original Odin error. The [input cursor](../open-transforms/input/input.kvist)
delivers buffered bytes before reporting an underlying read error. A
write failure during that interval stops the run before another pull.
If a read error does surface, it explains an incomplete frame and takes
precedence over a truncation diagnostic. The caller retains ownership
of both streams.

## Verify the executable

```sh
python3 -B experiments/framed-stream/verify_command.py "$work/unpack"
```

The [reference decoder](verify_command.py) reads a whole record at a
time. It checks every byte of standard output and standard error along
with the exit status on 637 inputs. These include every permitted frame
length, records spanning 4 KiB input buffer boundaries and prefixes of
randomly generated streams from a fixed seed.
