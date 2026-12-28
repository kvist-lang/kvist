# How much does it cost to summarize a record?

The [comparison](measure/main.kvist) gives two Kvist functions the same
integer slice. The handwritten parser scores each byte as it reads it.
The [decoder](decoder.md) lends each complete payload to a named function.

```clojure
(def scores (comp (frames.decode 255) (map score) (take 4096)))
```

Each record contributes one point plus the sum of its bytes weighted by
their one-based positions. The sample contains four records with payloads
`[]`, `[65 66]`, `[255]` and `[1 2 3]`. Their scores are 1, 198, 256 and
15. Repeating that sample 1,024 times gives 481,280 points.

## Results

An optimized run on macOS arm64 with Odin `dev-2026-09:a2fb372b7` on
28 December 2026 gave the same results in both implementations.

| Input | Complete records | Checksum | Reads | Allocations | Live bytes | Status |
|---|---:|---:|---:|---:|---:|---|
| All records followed by an invalid header | 4,096 | 481,280 | 10,240 | 0 | 0 | None |
| Missing final payload byte | 4,095 | 481,265 | 10,239 | 0 | 0 | Truncated |

The quota leaves the invalid header unread. The truncated input ends
with two bytes of a three-byte payload. Its score never reaches the
consumer. A shared counter observes each requested input value. The
allocator tracks only parsing and reduction, excluding input setup and
printing.

In the generated Odin, `projected` traverses the input once and calls
`frames__feed` directly. A deferred `frames__close` handles every exit.
The decoder copies payload bytes into its fixed 255-byte buffer and
`score` traverses that buffer once per complete record. The handwritten
loop reads the header and advances over its payload in place. Equal
input reads and heap allocation counts leave differences in copying
and execution time unmeasured.

## Reproduce

Run from the repository root.

```sh
work=$(mktemp -d)
odin build src/cli/kvist -warnings-as-errors \
  -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:"$work/kvist"
KVIST_ROOT="$PWD/src/kvist" KVIST_CACHE_DIR="$work/cache" \
  "$work/kvist" compile experiments/framed-stream/measure/main.kvist \
  --packages --ownership-audit -o "$work/measure.odin"
odin run "$work/measure.odin" -file -warnings-as-errors -o:speed
```
