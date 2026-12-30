# A snapshot with a reference count

In Vev `2dce405c`, `create-shared-conn-from-db` hands a snapshot to
`shared-write-state-from-shared-snapshot-metadata`. The callee puts
a pointer to a local copy in a read source while building state, and
reads the next transaction number. The caller deletes the snapshot on
failure and stores it in the returned connection on success.

All 21 KVO008 warnings at `index_storage.kvist:2824:34` refer to the
failure branch's `delete-shared-db-snapshot`. These are conditional
releases. The three fields are `chunks`, `chunk-starts` and `refs` in
each of seven records. The compiler now shows which condition guards
one cleanup path, including through the nested calls.

| Guard in `shared_index_log.kvist` | Records | Fields |
| --- | --- | ---: |
| `824:9`, `(= log.refs[0] 0)` | datoms | 3 |
| `88:9`, `(= index.refs[0] 0)` | current, current-avet, eavt, aevt, avet, vaet | 18 |

Kvist cannot prove the application's counter invariants. It leaves
cleanup explicit even when the guard is easy to recognize. In
particular, killing a reference can leave other references usable.
A later read may be invalid, so the audit keeps KVO003 as conservative.
Once a definite release is seen, a subsequent read is again a definite
error in the ownership model.

From the repository root run the [three cases](main.kvist).

```sh
kvist test experiments/data-integer-ranges/generated/vev/reference-count/main.kvist --ownership-audit --track-memory
```

A failed connection releases the new snapshot. A successful connection
returns it and the recipient releases it. Retaining a copy leaves it
readable after releasing the first handle. All three cases pass memory
tracking. The audit shows six KVO008 with the condition in `release-page`.
Four KVO003 on the retained copy changed from definite to conservative.
These checks exercise the reduced example. The [pinned comparison](../relation/README.md)
checks all 21 original guard locations and generated Odin.
