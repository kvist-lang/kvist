# A destination can fail during delivery

A meter sends records as alternating counts and byte values. A record
can end with a missing value, a decoded value can exceed 255, or the
destination can run out of space. In each case, keep the bytes already
accepted and stop reading the source.

The [writer package](writer/writer.kvist) uses the same checked reduction
as [checked batches](failure.md). A small macro captures the destination
once and supplies an inline reducer. The reducer calls an ordinary Kvist
function for each offer. On failure it returns `(reduced err)`. The
separate error handler converts decoder failures to `writer.Write-Error`.

```clojure
(import strings "core:strings")
(import checked "checked")
(import writer "writer")

(def unpacked (checked.unpack 10))

(let [storage (zero [3]byte)
      buffer (strings.builder-from-bytes storage[:])
      dst (writer.Destination :stream (strings.to-writer (addr buffer)))
      err (writer.bytes! (addr dst) unpacked ([]int [2 65 2 66 1 67]))]
  (println (strings.to-string buffer) dst.written err dst.err))
;; AAB 3 IO EOF
```

The fourth byte would be a second B. Odin's fixed-capacity builder
reports `.EOF` to the writer. The decoder stops in that burst before
requesting the final count or value. The caller owns the stream and
decides when to flush or close it. The destination counts accepted bytes
across calls. Its `err` field records the last I/O attempt. Check the
returned `Write-Error` for the outcome of the current reduction.

## Propagate the error to a caller

The [record example](writer.kvist) wraps the writer macro in `try`.
Its expansion binds the destination once and returns a single known
error status from `transduce`. A successful record gets a newline. A truncated one
keeps its partial contents and skips the terminator.

```clojure
(defn send-record [dst: ^writer.Destination xs: []int] -> writer.Write-Error
  (try (writer.bytes! dst unpacked xs))
  (writer.write! dst 10))
```

## Retained groups

`writer.pages!` checks the capacity before retaining a Data page. The
pipeline releases every offer, including one rejected during completion.
The caller releases accepted pages with `data.delete-owned-array!`.

```clojure
(import batch "batch")
(import data "kvist:data")

(def pages (comp unpacked (batch.partition-all 2)))

(let [dst (writer.Pages :capacity 1)
      err (writer.pages! (addr dst) pages ([]int [3 4]))]
  (defer (data.delete-owned-array! dst.items))
  (println err))
;; Full. The complete page [4 4] survives rejection of the final [4].
```

The [nested call test](writer_capture.kvist) passes the result straight
to a predicate. Taking the address of `dst` inside an immediate expression
block still updates the caller's destination.

## Verification

The [telemetry command](telemetry.md) adds a separate validation package
and streams input and output through the same library. Its receipt
counts only the bytes accepted during the current call.

Run the [open transform suite](README.md#run-the-experiment). The
[tests](writer.kvist) vary input length, invalid record position and
byte capacity in 2,366 cases. They check the exact prefix, error,
iterator pulls and disposal. Additional cases cover a producer that
reports an error after a rejected offer, a non-writable stream, and a
full page store during both a burst and final completion.
