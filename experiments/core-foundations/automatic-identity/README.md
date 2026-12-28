# P71. Try automatic identity in isolation

`identity` is an ordinary generic Kvist procedure. The [candidate](identity.kvist)
returns its input without copying a slice or allocating a function object.
The [tests](tests/main.kvist) use it directly, in eager `map`, as a
qualified call and in a saved transformation.

```clojure
(def saved (comp (map identity) (distinct-by identity)))

(transduce saved + 0 ([]int [2 2 3]))  ;; 5
```

The standard compiler and existing extension builds still require an
explicit import. The [verifier](verify.py) creates a temporary copy of
`KVIST_ROOT`, stages the candidate under `coll` and compares two builds
against that same library. Both enable `KVIST_EXPERIMENTAL_EXTENSIONS`.
Only the trial adds `-define:KVIST_EXPERIMENTAL_CORE_IDENTITY=true`.
The installed library is unchanged.

```sh
python3 experiments/core-foundations/automatic-identity/verify.py
python3 experiments/core-foundations/automatic-identity/verify.py --projects "$HOME/Projects"
```

The second command also checks the [pinned Ro Agent Ops snapshot](../../static-extensions/ro/verify.py)
using the local `temporal-sdk-odin` checkout. It builds no live client and
runs no application setup. The two meeting modules call a package named
`identity`. A bare function and an import alias can coexist because
`(identity x)` and `(identity.reserve dir request)` refer to different
things. An explicit referral or a local declaration wins over the weak
binding. Ordinary package rules still disallow declaring a top-level
procedure with the same name as a package alias.

## What to check

- A direct call keeps a borrowed slice tied to its source. The tests also
  cover managed Data, lexical shadowing and a quoted EDN query. An owned
  native buffer passed through `identity` still needs its own cleanup.
- The editor should point to the chosen declaration. The automatic,
  explicitly referred and application-defined versions must agree with
  execution in both flat and packaged builds.
- A program whose only use is `(map identity)` in `transduce` should
  detect a dependency edit. The verifier temporarily changes the procedure
  to add zero, then one, then zero again. These same-size edits retain
  the timestamp and give 6, 9 and 6 with both cold and cached builds.
- A REPL definition made before the user defines `identity` retains
  its original behavior. A failed redefinition keeps the last successful
  definition. Explicitly qualified package calls still use the alias.

For bare callbacks, discovery lets the lexical rewriter try a provisional
binding before loading the library. A string-valued local named `identity`
in an imported package otherwise introduced unrelated collection imports
and changed generated procedure numbering. The optional application check
compares the generated Odin byte for byte before adding a direct call
to each temporary module and asking Odin to check it as a library.

## Results on 28 December 2026

With Odin `dev-2026-09:a2fb372b7` on macOS arm64, the three tracked
tests passed in debug and optimized builds. Execution and editor lookup
agreed in all three scopes. The cache trial returned 6, 9 and 6.
REPL calls returned 23, 24 and 26 after successive definitions. The
rejected edit left 26 in effect, the older function returned 23 and
the package call returned 24. Both unchanged meeting modules in Ro
Agent Ops revision `d786250` emitted identical Odin under both builds.
Both augmented modules passed `odin check -no-entry-point`.

The trial also exposed a problem in ordinary interactive sessions.
After defining `(defn first [n: int] -> int (+ n 1))`, evaluating
`(first 41)` previously selected the collection operation and reported
`expected Reducible receiver, got int`. The [regression test](../../../tests/compiler_package_resolution_test.odin)
checks that re-expanding the call respects the retained declaration.
This fix applies to standard and extension builds.
