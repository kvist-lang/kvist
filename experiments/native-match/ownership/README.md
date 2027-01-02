# Lifetimes across constructor patterns

Run from the repository root with a compiler built from the same tree.
Use `--library PATH` to select a separate `src/kvist` directory.

```sh
python3 -Bu experiments/native-match/ownership/verify.py --compiler ./kvist
```

The [client](main.kvist) matches [imported messages](model/message.kvist).
It checks the original buffer addresses of a string and a byte slice,
the first matching arm, and a single evaluation for each message. A
private payload and an empty union both reach the final `_`. The
measured reads allocate nothing through the tracked allocator.

The caller clones a string before releasing its source. Capturing a
managed `Data` value directly or through a record retains it without
a deep copy. Both captures remain valid after the original bindings
leave scope. A staged record keeps its lexical owner.
When a fresh record containing Data goes directly into a local union,
the compiler installs cleanup on the union. Three cases
exercise a named constructor, a positional constructor in a nested
initializer and a captured Data reference that survives its subject.
In the last case the explicit `v: Data` gives the expression its result
type. The selected branch already returns one owned reference.

For the imported `Target` union, `match` and a `case` type switch must
return the caller's original `^Counter`. The caller mutates the captured
pointer and checks the change through both the original and the switch
result. The tracker must see one allocation and no frees until the caller
frees the counter. A typed `nil` still selects the pointer arm. The
integer variant and empty union return a separate fallback pointer.
Each match evaluates its subject once.

The [driver](verify.py) runs nine tracked tests on a fresh compilation,
then changes only a comment in the client and recompiles using the same
cache. Generated files stay outside the client package so the unchanged
import can reuse its snapshot. It also tests the optimized binary.
Compile-only probes reject two escapes past `:defer` and two attempts
to name a private payload, including an explicit tag with a wildcard.
They run in both flat and packaged modes.
