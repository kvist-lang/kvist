# P80. Which lookup results does the caller own?

A single-entry cache exposes its current revision even when a reader
requests a stale one. A miss can therefore return live data. The
[protocol](query/query.kvist) leaves the revision type to the adapter
and names the two slots with cleanup obligations explicitly.

```clojure
(defprotocol Lookup
  (lookup [source: $Self key: int] -> [revision: (result Self) headers: Data payload: []byte ok: bool]))
```

| [Cache](cache/cache.kvist) | Revision | Headers | Payload |
|---|---|---|---|
| `View` | `int` | Retained Data | A slice of the caller's storage |
| `Snapshot` | `Revision` record | Retained Data | An independent copy allocated by the adapter |

The receiver selects the adapter at compile time. The caller can keep
the headers after the cache goes away. A view requires the original
storage to stay alive. Mutating it updates the original bytes. Each
snapshot buffer has one owner, including on a miss.

## Keep a partial result or propagate failure

Bind the status to inspect stale entries. Use `try` to discard the
partial result and propagate a miss. The generic `frame` function
also rejects an empty frame or one with a zero tag. It returns the
two successful slots in the order needed by a decoder.

```clojure
(defn frame [source: (Lookup $C $V) key: int] -> [content: []byte attrs: Data ok: bool]
  (let [[_ headers body] (try (forward source key))]
    (when (or (= (len body) 0) (= body[0] 0)) (return (zero []byte) nil false))
    (return body headers true)))
```

On a miss or an invalid frame, the wrapper releases the headers and
any fresh buffer. A view stays with its original owner. On success,
the caller receives both results. The `metadata` and `download`
wrappers show how to keep just one of them.

The associated revision remains a plain value. Inferring either
`Data` or `[]byte` there would hide a lifetime decision. An explicit
slice still requires one consistent source of storage across the
adapter's return paths. Attaching cleanup to a borrowed result is an
error, including through a nested `let`, a branch or a subslice.
Reading its length to allocate a separate buffer is safe.

## Verify

Run `python3 experiments/core-foundations/lookup-ownership/verify.py`.
Pass `--compiler PATH` to reuse an extensions build. The [verifier](verify.py)
runs the [tests](main.kvist) under memory tracking in debug and optimized
builds. One test measures a hit, a stale query and an invalid frame
against both adapters. It expects three allocations, three releases
and zero live bytes. The cache and its headers predate that measurement.

The verifier checks the adapter selected by `lifetimes --calls`, then
compiles temporary edits in flat and packaged modes. It checks for
diagnostics on implicit managed and slice results and deletion of a
borrowed alias, then checks that the restored caller compiles.
