# Writing one borrowed frame

[The sink](sink/sink.kvist) is an ordinary Kvist function. It accepts
an Odin `io.Writer`, a borrowed `[]byte` payload and a retry budget.
It returns the number of bytes accepted during this call and an
`io.Error`. An empty frame succeeds without touching the stream.

```clojure
(import sink "../sink")
(import strings "core:strings")

(let [storage (zero [4]byte)
      out (strings.builder-from-bytes storage[:])
      dst (strings.to-writer (addr out))
      [n err] (sink.write! dst ([]byte [65 66 67]) 2)]
  (println n err (strings.to-string out)))
;; 3 None ABC
```

## Progress and failure

If the destination accepts two bytes of `ABCDE`, the next write offers
`CDE`. The sink advances by every valid byte count, even when a write
also reports an error. This matters when a device fails midway through
a frame. Replaying the whole frame would duplicate its accepted prefix.

| Reply from `io.write` | Action |
|---|---|
| Count below zero or above the offered length | Stop with `.Invalid-Write`. Keep only the earlier, trustworthy count. |
| Last byte accepted | Return the full count and the reported status, including an error. |
| Bytes remain and the status is `.None`, `.Short-Write` or `.No-Progress` | Retry the remaining suffix under the policy below. |
| Any other status | Stop immediately and preserve the error. |

Each positive write restores the entire retry budget. A zero-byte
reply spends one retry. With a budget of two, the third consecutive
empty reply ends the operation with `.No-Progress`. A negative budget
behaves like zero. A payload of length `n` therefore needs at most
`n * (1 + max(0, retries))` calls. The bound assumes each call returns.
The sink does no scheduling, waiting or backoff.

The sink borrows the payload until it returns and allocates no storage
for retries. The writer must consume or copy the supplied bytes during
the call. The caller owns the stream and handles flushing and closing.
The returned count describes acceptance by the writer, which may have
its own buffer.

## Verification

The [tests](sink-tests/main.kvist) run on the standard compiler. From
the repository root, use a local Kvist build.

```sh
KVIST_ROOT="$PWD/src/kvist" ./kvist test experiments/framed-stream/sink-tests/main.kvist \
  --track-memory --ownership-audit
```

A scripted writer checks the exact suffix of every offer. It spends
the full retry budget before each successful chunk in 3,840 combinations
of frame length (0 through 255), chunk width (1, 2, 7, 64 and 255) and
retry budget (0 through 2). Further cases cover invalid counts, partial
failure, errors accompanying a complete write, exhaustion and reuse
of a fixed-size destination.
