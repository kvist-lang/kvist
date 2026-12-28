# P76. Copy a prefix of a byte stream

The [command](head/main.kvist) copies the first N lines from stdin to
stdout. It uses one 4 KiB buffer. It preserves the bytes of each line,
including CRLF, and copies an unterminated final line. A read can bring
in bytes beyond the last requested LF. The command discards that suffix
and never asks the source for another chunk after reaching its quota.

```sh
odin build src/cli/kvist -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:/tmp/kvist-reader
export KVIST_ROOT="$PWD/src/kvist"
/tmp/kvist-reader compile experiments/core-foundations/reader-consumer/head/main.kvist -o /tmp/lines.odin
printf 'one\ntwo\nthree\n' | odin run /tmp/lines.odin -file -- 2
```

## One buffer, one count

The [consumer](lines/lines.kvist) uses a protocol with one native slice
in its result. A short read returns the original buffer and the number
of valid bytes.

```clojure
(defprotocol Chunked
  (read-chunk [source: $Self] -> [buffer: []byte used: int err: io.Error]))
```

The [adapters](sources/sources.kvist) use the same Odin `io.Reader`.
`Reuse` fills the caller's storage. A retained view sees the next read's
bytes. `Fresh` allocates a buffer per pull. The compiler selects the
implementation at specialization and schedules cleanup inside the loop
only for `Fresh`. The consumer scans `buffer[:used]` and passes just the
requested prefix to the [synchronous writer](../../framed-stream/sink.md)
before the next pull. Neither adapter needs to return two related views.

A read may deliver bytes together with an error. The consumer writes the
valid prefix first. A write error wins and the count includes every
accepted byte. Reaching the requested line count succeeds even if an
input error arrived with that chunk. Otherwise EOF succeeds and a hard
read error propagates. The consumer stops after 128 consecutive empty
reads without a status.

## Regression evidence

Run `python3 experiments/core-foundations/reader-consumer/verify.py`.
Pass `--compiler PATH` to use an existing extensions build.

- Seven [tests](main.kvist) run with memory tracking in debug and optimized
  builds. Nine buffer widths and five quotas agree across adapters. A
  one-byte writer exercises short writes. Further cases cover stalls,
  partial errors, invalid counts, empty storage and zero demand.
- With a three-byte buffer, 128 stalled reads cost `Reuse` zero allocations.
  `Fresh` records 128 allocations, 128 releases and three peak live bytes.
  Both end with zero live bytes. Before the loop fix, the 45 width and
  quota cases leaked 266 bytes in 74 allocations. The compiler treated
  the header of `(for [b i buffer[:used]] ...)` as a stored vector.
  [Compiler tests](../../../tests/compiler_ownership_test.odin) check
  cleanup while still inspecting the slice bounds and body for escapes.
- An ordinary wrapper returning the same fresh protocol buffer twice
  previously generated two deletes. The [forwarding tests](../../../tests/compiler_protocol_results_test.odin)
  require rejection whenever a wrapper forwards a protocol slice
  alongside another slice. Ordinary pairs of independent input views
  remain available. Proving independent ownership would be necessary
  before relaxing the protocol rule.
- The [verifier](verify.py) runs the command in flat and packaged builds
  with empty and binary input, a UTF-8 character crossing the 4 KiB
  boundary, long lines, different quotas and invalid arguments.
