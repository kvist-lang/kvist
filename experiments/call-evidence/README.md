# Comparing call evidence across compilers

Run the [driver](verify.py) from the repository root with two local
Kvist executables and Odin on `PATH`.

```sh
python3 -B experiments/call-evidence/verify.py \
  --baseline /path/to/kvist-at-6e2d76d7 --compiler ./kvist --calls-overlay
```

Omit `--baseline` to check one compiler. The baseline supports unsaved
`lifetimes --locals` reports. The optional `--calls-overlay` switch
checks unsaved `lifetimes --calls` on the candidate as well.

The driver stages [one caller](main.kvist) and [a small library](parts/read.kvist)
in a temporary directory. Both compilers use the same source paths and
the checkout's standard library, with independent compile caches. Each
compilation writes into an empty output directory. The comparison includes
every generated Odin file and source map, diagnostics with their source
positions, and the tab-separated lifetime and call reports.

| Case | Expected observation |
| --- | --- |
| Reordered arguments | `page.items` and `xs` have cleanup events at the actual arguments. Each call links to the corresponding imported declaration. |
| Conditional cleanup | KVO008 points at `page`. The note in the library points at `hot?` and the true branch. Reversing the guard changes the note to `dry?` and the false branch. |
| Temporary map | The caller defers one table delete after a merge. Passing the map to `println` inside the reader invalidates the proof. Both cached and uncached checks reject the owned argument. |
| Unsaved edits | Returning the input row shares its item buffer. The original builds a new buffer that still shares the inner array. Reordering the key selection moves the reported borrow from argument one to two. |

The two edits to the library preserve its signatures, file size and
modification time. Each valid version must produce the same files and
diagnostics on a cache hit and with caching disabled. The driver runs
its generated program and checks for `9` followed by `10`. Only the
cleanup and map fold execute. The builder and key selection exercise
static inspection. An unsaved report must agree with saving those bytes
under the real caller's path. Inspecting the buffer must leave both the
file and subsequent on-disk queries unchanged.
