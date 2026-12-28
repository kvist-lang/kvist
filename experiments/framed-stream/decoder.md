# Decode length-prefixed records

The [frames package](frames/frames.kvist) reads integers from 0 through
255. The first byte gives the number of payload bytes that follow. The
next byte after that payload starts a new record. For example, the input
`[2 65 66 0 1 255]` produces three records, `[65 66]`, `[]` and `[255]`.

Each run keeps a fixed 255-byte buffer in its own decoder state. The
returned slice borrows that buffer. Read it immediately, before another
feed, completion or cleanup can invalidate it. A projection can turn a
record into a value that survives the next read.

```clojure
(import frames "../frames")

(defn total [payload: []byte] -> int
  (let [n 0]
    (for [x payload] (mut! n += (int x)))
    n))

(def totals (comp (frames.decode 8) (map total)))
```

The projected values for this example are 131, 0 and 255. A checked
consumer handles the error separately. The [test consumer](decoder-tests/main.kvist)
keeps a count, byte size and weighted sum of all complete records.
Reusing the same rule starts with an empty buffer and a fresh accumulator.

## Boundaries and failures

The limit is inclusive. A limit of zero accepts only empty records.
A length byte of zero completes the record immediately. Empty input
contains no records.

| Condition | Outcome |
|---|---|
| Limit outside 0 through 255 | `.InvalidLimit` on the first feed or on completion of empty input |
| Header or payload outside 0 through 255 | `.InvalidByte` before conversion to `byte` |
| Valid header exceeds the configured limit | `.TooLong` without reading its payload |
| End of input inside a payload | `.Truncated` with the incomplete payload withheld |
| End of input between records | `.None` |

A quota **before** the decoder counts bytes. It may end the input in
the middle of a record, triggering `.Truncated`. A quota **after** the
projection counts complete records. Once reached, it stops the source
before another header is requested. A downstream quota of zero skips
both reading and limit validation. Validate the configuration separately
if a bad limit must always be reported.

## Verification

From the repository root, run the tests with the experimental library
interface enabled.

```sh
work=$(mktemp -d)
odin build src/cli/kvist -warnings-as-errors \
  -define:KVIST_EXPERIMENTAL_EXTENSIONS=true -out:"$work/kvist"
KVIST_ROOT="$PWD/src/kvist" KVIST_CACHE_DIR="$work/cache" \
  "$work/kvist" test experiments/framed-stream/decoder-tests/main.kvist \
  --track-memory --ownership-audit
```

An independent scanner reads whole records. For every prefix of a
16-byte sample, the tests try every single corrupted position and the
uncorrupted prefix, six length limits and eight quotas. All 7,344 cases
check the scanner against a native slice, a reduction-only interval and
a cursor. The latter two count source requests. The cursor also checks
the final EOF probe and exactly one disposal. Further tests cover the
255-byte maximum, invalid limits, repeated use, explicit `reduced` and
an upstream quota. The tracked projection and reduction allocate zero
heap bytes on the tested success, early stop and truncated input paths.
