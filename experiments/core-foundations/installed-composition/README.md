# Installing the composition trial

The [ordinary program](main.kvist) computes a score, filters the inputs
and reuses the calculation in an eager map and a saved transform.
It prints `6 8 true 18`. A programmer can write this today.

```clojure
(defn score [n: int] -> int (twice (add n)))
(defn inside? [n: int] -> bool (and (positive? n) (small? n)))
(defn outside? [n: int] -> bool (not (inside? n)))
(def saved (comp (filter inside?) (map score)))
```

The [check](verify.py) copies the [trial package](../functions/functions.kvist)
into an isolated source installation and replaces only the definitions
of the three procedures. With experimental extensions it can write

```clojure
(import fun "kvist:functions")
(def score (fun.comp twice add))
(def inside? (fun.every-pred positive? small?))
(def outside? (fun.complement inside?))
```

The saved step stays unchanged. Ordinary function composition runs
right to left. The transform visits `filter` before `map`. Referring
`comp` explicitly allows both uses in the same file.

```sh
kvist run experiments/core-foundations/installed-composition/main.kvist
python3 experiments/core-foundations/installed-composition/verify.py
```

The verifier builds both compilers by default. Use `--standard-compiler`
and `--compiler` to supply existing standard and extensions binaries.
It compares flat and package builds, follows `lookup` to the installed
file and changes `add` without changing the source length or timestamp.
Updating and restoring the operand must agree with cold compilation.
The [tracked tests](../composition/main.kvist) check single evaluation
and the order in which predicates stop.

**Keep the package experimental.** Copying the source files into an
ordinary installation is insufficient. The current macros ask the
compiler to identify declared procedures, read their unary signatures
and preserve transform syntax. In a standard build `(fun.comp twice add)`
can fail inside the macro with
`comp expects kvist-intrinsic-unary-signature at twice but receives f`.
Use the typed functions above in standard code. Before publishing helpers,
decide how library code can request these facts with a useful diagnostic
at the source operand. This check installs no permanent package and
reserves no new names.
