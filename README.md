<div align="center">
  <img src="kvist.png" alt="Kvist logo" width="220">
</div>

# Kvist

**A practical Lisp for native software.**

Kvist is a statically typed Lisp that compiles to readable Odin. It pairs
Clojure-inspired collection operations and source macros with Odin's
native types and memory model.

Try a function in the native REPL, change it, then build the same code
into an executable. The program needs no VM or garbage collector.

[First program](docs/README.md) · [Design principles](docs/design-principles.md) · [Quickstart](#quickstart) · [Website](https://kvist-lang.org/) · [Language reference](docs/language.md)

## From a pipeline to a loop

Here is a complete [program](examples/collections/paid-total.kvist) that
adds up paid invoices. The input is a slice of native structs. The
pipeline runs in one pass without allocating a collection for each step.

```clojure
(defstruct Invoice [amount: int paid: bool])

(defn paid-total [rows: []Invoice] -> int
  (transduce
    (comp (filter .paid) (map .amount))
    + 0 rows))

(defn main []
  (println (paid-total [(Invoice 120 true)
                        (Invoice 90 false)
                        (Invoice 45 true)])))
```

The program prints `165`. This is the loop in the generated Odin.

```odin
for kvist_item in kvist_source {
    if kvist_item.paid {
        kvist_xform_1 := kvist_item.amount
        kvist_acc += kvist_xform_1
    }
}
```

## Programming in Kvist

- **Work interactively.** Keep typed values, definitions, macros and imports
  in a [native REPL](docs/REPL.md) session. Inspect the generated Odin
  when you want to see what a call costs.
- **Choose the representation.** Use native structs, slices, maps and pointers
  for concrete layouts. Use immutable [`Data`](docs/data.md) for messages,
  queries and other values whose shape varies.
- **Match a native union.** [Constructor patterns](docs/language.md#constructor-patterns)
  test a variant and bind nested fields in one expression. The subject
  runs once. A final `_` handles an empty union.
- **Program against collection operations.** Familiar names such as `map`,
  `filter` and `reduce` are [available by default](docs/packages.md#core-collections).
  Kvist selects an implementation from the input type at compile time.
  `first`, `second` and `last` return an item and a flag that tells you
  whether it was present. [Take a prefix](docs/packages.md#prefixes-and-suffixes)
  with `(take 3 xs)` or compose `(take 3)` with other steps in one loop.
  [Name a rule once](docs/transforms.md#name-a-rule-once) with `def`,
  then refine it locally with `let`. [Sample every nth item, collapse
  repeated readings or insert separators](docs/packages.md#sampling-and-adjacent-items)
  with `take-nth`, `dedupe` and `interpose`. Use the same step for
  [a final balance or its history](examples/collections/running-balances.kvist)
  with `reduce` and `reductions`.
- **Share behavior across types.** A [static protocol](docs/protocols.md)
  lets a library ask whether a job is ready without knowing its fields.
  One [reduction adapter](experiments/collection-contracts/README.md)
  lets `find`, `some`, `transduce` and `into` read a compressed signal
  without expanding it first. [One saved transformation](docs/protocols.md#using-a-method-as-a-callback)
  can use the same predicates and mappers on different record types.
  [Resume the same reader](examples/collections/frost-spells.kvist) after
  a `take` and feed the rest to a writer in bounded groups. Kvist selects concrete procedures at compile time.
- **Extend the language in Kvist.** [Source macros](docs/macros.md) define
  forms such as [`when` and `->>`](src/kvist/core/core.kvist).
  The [collection library](src/kvist/coll/coll.kvist) uses ordinary
  Kvist functions to implement operations on native slices and Data.
  [`identity`](docs/packages.md#identity) is a generic Kvist function
  you can pass directly to `map` or use in a saved transformation.
- **Use Odin directly.** Import [Odin packages](docs/odin.md) and share
  types and source packages. Kvist keeps Odin's value semantics and
  allocators. It inserts [cleanup](docs/ownership.md) when it can prove
  ownership and lifetime.

## Compose functions and transformations

A function combines calculations on one value. A transform describes
what to do as values arrive. Here `score` adds one before doubling,
and `scores` filters each input before scoring it.

```clojure
(import f "kvist:core")

(defn add-one [x: int] -> int (+ x 1))
(defn twice [x: int] -> int (* 2 x))
(defn positive? [x: int] -> bool (> x 0))
(defn small? [x: int] -> bool (< x 4))

(def score (f.comp twice add-one))
(def inside? (f.every-pred positive? small?))
(def scores (comp (filter inside?) (map score)))

(transduce scores + 0 ([]int [-1 0 1 2 3 4])) ; 18
```

Run the [complete example](examples/language/composition.kvist).
The [four function helpers](docs/packages.md#composing-functions) are
written in Kvist and imported explicitly. Ordinary `comp` keeps its
transform meaning.

A library can also [define a stateful step](docs/transforms.md#write-a-stateful-library-step)
with the provisional `kvist:xf` package. In the [billing example](experiments/open-transforms/example/main.kvist),
one package groups payments in pairs, another computes revenue and the
caller chooses how many groups to read. It runs with a standard build.

## Data as a language

A page and a database query can both be ordinary immutable values.

```clojure
(defn page [title: string] -> Data
  [:main {:class "page"}
   [:h1 title]
   [:p "Ready"]])

(def names-query
  '[:find ?name
    :where [?e :contact/name ?name]])
```

The official [HTML package](https://github.com/kvist-lang/html) renders the
first value as Hiccup-shaped HTML. [VevDB](https://github.com/vevdb/vev) uses
the same `Data` model for Datomic-style transactions, Datalog queries, rules,
pull patterns, and query results.

## Quickstart

Install the [Odin compiler](https://odin-lang.org/docs/install/), clone this
repository, and build the Kvist CLI from the repo root:

```sh
git clone https://github.com/kvist-lang/kvist.git
cd kvist
odin build src/cli/kvist -o:speed
```

This builds an optimized compiler for normal use. When developing Kvist
itself, omit `-o:speed` for shorter rebuilds.

Add a main function to a `hello.kvist` file:

```clojure
(defn main []
  (println "hello from kvist"))
```

Run it:

```sh
$ ./kvist run hello.kvist
hello from kvist
```

Or use the same file as context for the REPL:

```text
$ ./kvist repl hello.kvist
Kvist native REPL
kvist=> (+ 1 1)
2
kvist=> (defn square [x: int] -> int (* x x))
kvist=> (square 11)
121
```

To install the compiler and shipped packages under a separate root:

```sh
./scripts/install.sh ~/.local/lib/kvist
export PATH="$HOME/.local/lib/kvist/bin:$PATH"
```

Use a dedicated directory. On upgrade the installer checks its
`.kvist-install-v1` inventory before replacing files. It leaves unrelated
files in place and stops on local changes or symlinks in the install
paths. An older installation without an inventory can be adopted if
all shipped files still match. Otherwise install into a new directory
and update `PATH` after checking the new compiler.

## Interactive Development

A REPL submission is ordinary Kvist, with the same static types, ownership,
and Odin interoperability as compiled programs. Definitions and supported
typed values persist, and compatible redefinitions update later calls without
replaying earlier forms.

The terminal client and editor-neutral JSONL protocol use the same native
session. The Emacs client adds source-buffer evaluation, completion,
documentation, retained value inspection, source-level stepping, execution
traces, conditions and restarts, and attachment to running applications.

See the [native REPL guide](docs/REPL.md) and
[Emacs guide](emacs/README.md). For Calva and CIDER, see the
[nREPL editor guide](docs/NREPL.md).

## Odin Interoperability

Kvist imports Odin packages directly:

```clojure
(import os "core:os")
(import sha2 "core:crypto/sha2")
(import raylib "vendor:raylib")
```

Procedures, types, constants, enums, multiple return values, allocators, and
errors retain their Odin semantics. Kvist and Odin source may also live in the
same package and call each other without a wrapper layer.

The same boundary is available interactively: persistent Kvist definitions can
contain Odin bodies, or a small Kvist development file can import a much larger
Odin package. See the [REPL/Odin example](examples/interop/repl-odin.kvist).

See the [Odin interoperability guide](docs/odin.md) and
[interop examples](examples/interop/).

## More Language Features

- Clojure-style threading, nested destructuring, and structural `Data`
  matching.
- Typed `Data` validation and decoding into native structs, enums, and arrays,
  with precise error paths.
- [`loop` and `recur`](docs/language.md#loop-and-recur) carry values between
  iterations and compile to native loops with constant stack use. Kvist also
  turns direct tail calls such as `(gcd b (% a b))` into loops when it can
  safely reuse the current frame.
- [`try`](docs/language.md#propagating-failure-with-try) propagates an Odin
  error or a failed boolean status while preserving progress in named results.
  It also accepts a [macro that reduces to a single error status](experiments/try/imports/records.kvist).
- Explicit conditions and compiled restarts for programmatic or interactive
  recovery.
- Parametric polymorphism, overload sets, multiple return values, pointers,
  custom allocators, and struct-of-arrays storage.
- Inferred ownership boundaries, source-mapped diagnostics, compilation caches,
  and lifetime inspection.
- Shipped packages for native collections, EDN, regular expressions, parallel
  work, testing, bit operations, strings, and immutable `Data`.

## Tooling

The CLI can answer narrow questions about a program. Use
[`lookup` and `references`](docs/tooling.md#working-with-a-coding-agent)
to find a contract and its callers before editing. The same commands work
for a person at a terminal, an editor or a coding agent. Our
[design goal](docs/design-principles.md#design-for-people-and-coding-agents)
is to make native code economical to change and easy for a person to review.
Use [`requirements`](docs/tooling.md#protocol-requirements) to see which
type needs each protocol in a generic function. Use
[`lifetimes --calls`](docs/tooling.md#inspect-individual-calls) to trace
a call to its implementation and see which input a result can borrow.
Use [`lifetimes --locals`](docs/tooling.md#trace-local-storage) to follow a
binding from its initializer through copies, reassignment and cleanup.

```sh
./kvist check examples/language/hello.kvist
./kvist run examples/language/hello.kvist
./kvist repl examples/language/hello.kvist
./kvist test examples/coverage/packages/test-package-tests.kvist
./kvist eval examples/collections/higher-order.kvist '(threaded-total)'
./kvist expand examples/collections/higher-order.kvist '(threaded-total)'
./kvist lifetimes examples/collections/ownership-warnings.kvist
./kvist lifetimes examples/collections/higher-order.kvist --calls
./kvist lifetimes examples/collections/ownership-warnings.kvist --locals
```

Run `./scripts/smoke.sh` for a quick local check.

## Platform Support

Kvist is tested on macOS and Linux. The core CLI and representative programs
are also tested on Windows, but the complete test suite and shell-based tooling
are not yet covered there.

Building Kvist requires an Odin toolchain supported by the host platform. The
scripts in `scripts/` require a POSIX-compatible shell.

## Experiments

The examples above use the standard compiler. Two opt-in experiments
explore how much more of the language can live in Kvist libraries.

- [Wider protocol contracts](experiments/static-extensions/README.md#protocol-syntax)
  explore multiple requirements, associated types and inline implementations.
- [Typed macros and `comptime`](docs/macros.md#typed-macro-parameters-and-comptime)
  let eligible ordinary functions compute values during compilation.
  Their syntax and limits may change.

## Documentation

- [Your first Kvist program](docs/README.md)
- [Language reference](docs/language.md)
- [Native REPL and live development](docs/REPL.md)
- [nREPL editor integration](docs/NREPL.md)
- [Data](docs/data.md)
- [Data-oriented programming](docs/DATA-ORIENTED-PROGRAMMING.md)
- [Sequences](docs/sequences.md)
- [Transforms and iterators](docs/transforms.md)
- [Macros](docs/macros.md)
- [Conditions and restarts](docs/CONDITIONS.md)
- [Packages](docs/packages.md)
- [Odin interoperability](docs/odin.md)
- [Parallel helpers](docs/parallel.md)
- [Testing](docs/testing.md)
- [Tooling](docs/tooling.md)
- [Emacs](emacs/README.md)
- [Examples](examples/README.md)

## License

Kvist is licensed under the MIT License. See [LICENSE](LICENSE).

Programs written in Kvist, and Odin code generated from user-authored Kvist
source, are not required to use the MIT License merely because they were
compiled with Kvist. Code copied from Kvist packages or runtime support remains
under its applicable license.
