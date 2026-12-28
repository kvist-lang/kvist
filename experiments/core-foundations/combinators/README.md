# P64. Combine functions with known signatures

The [function library](../functions/functions.kvist) implements `juxt`,
`partial` and `constantly` as Kvist macros. Import them explicitly with
`KVIST_EXPERIMENTAL_EXTENSIONS` enabled. The [executable cases](main.kvist)
use both `def` and ordinary local `let` bindings.

## Return several projections

```clojure
(import "../functions" :refer [juxt partial constantly])

(defstruct Reading [value: int valid: bool])
(defn value [r: Reading] -> int r.value)
(defn valid? [r: Reading] -> bool r.valid)
(defn scaled [r: Reading] -> f64 (* (f64 r.value) 0.5))

(def inspect (juxt value valid? scaled))

(let [[n ok half] (inspect (Reading 7 true))]
  (println n ok half))  ;; 7 true 3.5
```

One argument feeds all the projections in source order. The generated
procedure binds each result before starting the next call. Its three
native return slots carry an `int`, a `bool` and an `f64`. There is no
intermediate vector to allocate. Calling `inspect` with an observable
argument and three observable projections records `1234`, the same as
the handwritten procedure in the tests.

Each projection must be a named unary function with an explicit concrete
signature. Inputs must agree. This trial accepts only scalar results.
A function returning Data, a slice, a string or a record requires a
separate decision about the output and its lifetime.

## Fix leading arguments

```clojure
(defn between? [lower: int upper: int x: int] -> bool
  (and (>= x lower) (< x upper)))

(def middle? (partial between? 2 5))

(transduce (filter middle?) + 0 ([]int [0 1 2 3 4 5 6]))  ;; 9
```

`partial` binds at least one leading argument, leaving exactly one
input. Each bound argument must be an `int`, `f64` or `bool` literal
matching the declared parameter type. The underlying named procedure
must have one scalar result. The generated procedure calls it directly.
The same `middle?` works with eager `filter`.

A computed bound argument needs a storage location. Substituting
`(next-limit)` into the procedure body would run it for each item.
The macro rejects that expression at its source. Evaluate it once in
the caller and use a nonescaping callback for a runtime threshold.

```clojure
(let [limit (next-limit)]
  (transduce (filter (fn [x: int] -> bool (< x limit))) + 0 xs))
```

## Return a literal

```clojure
(def points (constantly 3))
(def accept? (constantly true))

(transduce (comp (filter accept?) (map points)) + 0 ([]int [4 8]))  ;; 6
```

`constantly` accepts the same three kinds of literal. Its procedure
evaluates and ignores one argument. The tests exercise numeric, boolean,
record and managed inputs. Named generic transform callbacks can now
bind `$T` from a plain item or Data and return a fixed scalar. When
the input is Data, Kvist emits a managed specialization. The inferred
scalar type also determines the key map in `(distinct-by points)`.

P67 uses the same type information in eager calls. With integer input,
`(map points xs)` returns a native array of threes and `(filter accept? xs)`
keeps every item. The [tests](main.kvist) also use `identity` on Data
and on a native array of Data. When the expected callback type is
concrete the compiler emits a typed procedure that invokes the chosen
specialization. No procedure environment needs to be allocated.
A binding that must retain an arbitrary runtime expression or transfer
owned storage is outside this trial.

## Verification

```sh
python3 experiments/core-foundations/combinators/verify.py
```

The [verifier](verify.py) accepts `--compiler PATH`, runs tracked debug
and optimized tests, and checks seven rejected programs. A second
package imports the generated rules and defines an unrelated `twice`.
The output changes from `8 true 9` to `8 false 3` and back after
same-size threshold edits with restored timestamps. Flat and packaged
builds must agree at every step.
