# Macros

A Kvist macro receives source forms and produces code before Odin
emission. It can choose where a caller's expression appears, how often
it runs and what names the generated code introduces.

`defn` and `defmacro` are available in the standard compiler.
Typed macro parameters and `comptime` require an experimental build.

## Choosing a function, a macro or comptime

Start with a function. The next question is what the caller needs.

| The caller needs | Choose | Example |
|---|---|---|
| A result from values supplied by the program | `defn` | Normalize a tag from an HTTP request |
| A fixed value computed from known inputs | A literal or `def`, or experimental `comptime` for an eligible calculation | Normalize a built-in default with the same function |
| Control over which expressions run, or code that introduces names | `defmacro` | Run a body only on failure, or generate a named encoder |
| Code that depends on a declared type | Experimental typed `defmacro` | Inspect the fields of a struct and emit field accesses |

### When a function is enough

```clojure
(import str "kvist:str")

(defn normalize [s: string] -> string
  (str.lower (str.trim s)))
```

If the input comes from a user, call `(normalize input)`. The code works
on values and follows the usual runtime ownership rules. If the default
is already written as `"åpen"`, a literal is sufficient.

### When you want a value during compilation

With the [typed macro experiment](#typed-macro-parameters-and-comptime)
enabled, keep the same function and choose the evaluation point at the call.

```clojure
(def default-tag (comptime (normalize "  ÅPEN  ")))
```

Here the compiler checks and evaluates the expression and emits the string
`"åpen"`. The initializer needs no runtime normalization. A runtime argument
such as the current request's tag would be rejected. Avoid writing a
`tag` macro solely to give this one calculation a shorter name.

### When you need the caller's code

A regular function receives the results of evaluating its arguments.
A macro can put an argument inside a branch, bind it once, or use it as
the name of a new function. For example, this call must return from the
*enclosing* function only when the check fails.

```clojure
(unless (> n 0)
  (return "non-positive"))
```

The [standard macro below](#basic-form) expands it to
`(if (> n 0) (do) (do (return "non-positive")))`. The decision still
happens at runtime. Inspect the expansion yourself.

```sh
./kvist macroexpand examples/language/macros.kvist '(unless (> n 0) (return "non-positive"))'
```

A generator can combine the techniques. In the
[encoder example](../experiments/typed-macros/json/json.kvist), an
ordinary `wire-key` function decides how to spell a field name. A typed
macro calls it while building the function, then emits code that reads
a real record at runtime. There is no need to wrap the call inside the
macro in `comptime`.

## Basic Form

```clojure
(defmacro unless [condition & body]
  `(if ~condition
     (do)
     (do ~@body)))
```

Macro parameters receive source forms. A rest parameter is written as `& name`
at the end of the parameter vector and receives zero or more forms.

Use `defmacro-` for package-private macros.

Macros see source keywords such as `:else` and `:db/add` as source forms. That
is separate from ordinary runtime `keyword` values in Kvist code. Macro-time
`keyword?`, `keyword`, `name`, and `source` work on the source
representation; after expansion, ordinary lowering turns keyword literals in
emitted code into runtime `keyword` values.

For a small runnable version of this shape, see
[examples/language/macros.kvist](../examples/language/macros.kvist).

## Quoting

`'form` is reader syntax for `(quote form)`. In the macro evaluator it returns
one source form without evaluating it. In ordinary runtime code it produces a
first-class immutable `Data` value. `Data` and macro syntax are deliberately
separate: syntax retains compiler context and source locations, while runtime
data does not.

Backtick is reader syntax for `quasiquote`. It builds a form while allowing
selected parts to be evaluated:

```clojure
`(defn ~fn-name [] -> int
   ~value)
```

`~` is reader syntax for `unquote` and inserts one evaluated macro value.
`~@` is reader syntax for `splice` and inserts zero or more forms into a
quasiquoted list, vector, or brace literal.

```clojure
`(do ~@body)
```

The long forms `quote`, `quasiquote`, `unquote`, and `splice` remain valid.
The reader syntax is the preferred spelling for macro code.
In the standard build, backtick preserves ordinary symbol names.
The [hygiene experiment](macro-hygiene.md) gives marked locals such as
`value#` a fresh name per evaluated template.

## Returning Forms

Most expression macros return one form. Top-level DSL macros often return
multiple forms with `forms`:

```clojure
(defmacro defentity [name fields]
  (let [make-name (symbol (str "make-" (name name)))]
    (forms
      `(defstruct ~name ~fields)
      `(defn ~make-name [] -> ~name
         (~name)))))
```

`concat` also returns a sequence of forms by concatenating evaluated form
sequences.

### Constructing a collection call

A macro may assemble the operation
name as well as its arguments. This example deliberately builds `reduce`
from two pieces to exercise lookup after expansion.

```clojure
(defmacro sum-items [xs]
  (list (symbol (str "red" "uce")) '+ 0 xs))

(sum-items ([]int [2 4 6]))  ; => 12
```

The generated call uses the caller's bindings. A local definition or an
explicit referral can take precedence over the automatic core name.
The compiler can discover a new dependency during expansion and repeat
resolution once. Prefer a template with the name spelled out when it is
known in advance. That also lets readers see which operations it uses.

### Exporting generated functions

A top-level source macro can expand through other macros before it emits
a `defn`. The public function belongs to the package that invoked the
macro. Other files in that package can call it directly. A client can
use a qualified name or `:refer`. A generated `defn-` helper stays private
to the invoking package, so two packages can use the same helper name.

For example, the [package test](../tests/compiler_generated_members_test.odin)
invokes `(g.install rule 2)` in `left` and `(g.install rule 4)` in `right`.
The macro computes the public name `apply-rule` and calls a private
`adjust` in each generated function.

```clojure
(import "left" :as l :refer [apply-rule])
(import r "right")

(apply-rule 3)     ; 6
(r.apply-rule 3)   ; 12
```

The same expansion can define a constant and a function that uses it.

```clojure
;; In the generator package
(defmacro declare [key]
  (let [at (symbol (str (name key) "-at"))]
    (forms `(def ~key 7)
           `(defn ~at [id: int] -> int (+ id ~key)))))

;; In the importing app package
(g.declare rank)

;; In a client that imports app as a
(println a.rank (a.rank-at 8))  ;; 7 15
```

Use a qualified name to access a generated public `def`. A private
`def-` is available to sibling definitions only inside the invoking
package. The compiler resolves the generated function's reference to
`rank` there even if the client only calls `a.rank-at`. Local parameters
still shadow package names. If a macro produces a record constant,
another definition in that package may select a field directly, for
example `(def sort-id rank.id)`. When the record type itself comes from
a different package, use `(let [r a.rank] r.id)` in the client. The
package export check may reject `a.rank.id` for a record whose fields
it cannot see, including a handwritten binding.

A generated struct also belongs to the invoking package. For example,
a macro can build `InvoiceView` with `(symbol (str (name type) "View"))`
when the caller passes its own `Invoice` type. Sibling files can use
`InvoiceView` in field types, return types and constructors. Clients can
use `b.InvoiceView` when the macro emits a public `defstruct`.
A `defstruct-` stays private. Two packages can each generate an `Amount`
type and register a different [reader](protocols.md#calling-a-struct-value)
for it.

The compiler indexes the declarations after expansion using the same
package rules as for handwritten declarations. It checks pending
references against that index without running the generator again.

## Form Inspection

The macro evaluator provides predicates for source shapes:

```clojure
(form? x)
(list? x)
(vector? x)
(brace? x)
(set? x)
(symbol? x)
(keyword? x)
(string? x)
(number? x)
```

`keyword?` here means "is this source form spelled like `:name`?", not "does
this runtime expression have type `keyword`?".

More specific literal classifiers, such as integer, float, boolean, or nil
checks, should be local macro helpers over `source`, `number?`, `symbol?`, and
ordinary string predicates.
Field selector predicates should use the same local-helper style:

```clojure
(defmacro- field-selector? [form]
  (and (symbol? form)
       (> (count (source form)) 1)
       (= (slice (source form) 0 1) ".")))
```

Field-place decomposition should also be local macro source. For example,
`assoc`-style macros can split `user.profile.name` into target `user` and
selector `.profile.name` with private helpers over `source`, `count`, `slice`,
and `symbol`; this is ordinary source code, not evaluator knowledge.

Sequence helpers for form collections:

```clojure
(first xs)
(rest xs)
(nth xs i)
(count xs)
(contains? xs value)
(slice xs start)
(slice xs start end)
(concat xs ys ...)
(not value)
(and a b ...)
(or a b ...)
```

Small form-sequence transforms can be written as ordinary recursive macros when
macro code needs to inspect or rewrite source lists:

```clojure
(map source forms)
(filter symbol? forms)
(some? keyword? forms)
(every? symbol? forms)
```

These are iterative macro-time operations over source forms, not runtime
`kvist:arr` helpers. Their unary operation may be a supported builtin such as
`symbol?`, `keyword?`, `source`, `name`, or `text`, or a unary user macro.
`some?` and `every?` short-circuit. Prefer these helpers to recursive
`first`/`rest` walkers: large generated forms then use bounded native stack.

Constructors and text helpers:

```clojure
(list a b c)
(vector a b c)
(brace key value)
(symbol "make-Point")
(keyword "else")
(name .field)       ;; "field"
(name :else)        ;; "else"
(name pkg.member)   ;; "member" for rewritten source-package symbols
(text form-or-value)
(source :db/add)    ;; ":db/add"
(str "prefix-" (name sym))
(gensym "tmp")
```

Use `source` for token spellings such as EDN-style keywords. Use `name`
to derive a new identifier from a symbol. Both `invoice` in its own
package and `b.invoice` in a client give `"invoice"`, even when the
compiler has already resolved the declaration. An explicit `__` in a
source name survives. Use `text` when the resolved symbol matters, for
example to distinguish a package function called `inc` from a built-in
operation. Splice the original symbol to keep its binding in a call.

`nth` and `slice` accept an integer computed by a macro or a literal
passed as syntax. For example, `(defmacro pick [xs i] (nth xs i))`
makes `(pick [10 20 30] 1)` expand to `20`. Fractional and out-of-range
integer literals are rejected as indices. A valid integer outside the
sequence returns `nil` from `nth`. For template substitution see the
private `subst-form` helper in [kvist:test](../src/kvist/test/test.kvist).

Use `keyword` when a macro needs to emit a keyword literal back into
ordinary Kvist code:

```clojure
(defmacro else-branch []
  (keyword "else"))
```

Macro-time helpers intentionally cover only source forms and simple scalar
values. If a helper operates on runtime arrays, maps, sets, or owned strings,
use the ordinary package helper in runtime Kvist code instead.

Use `error` for macro validation failures:

```clojure
(if (field-selector? field)
  field
  (error "expected a field selector such as .name"))
```

Errors raised while expanding macros include the macro expansion context.

## Typed macro parameters and comptime

This experiment requires `-define:KVIST_EXPERIMENTAL_TYPED_MACROS=true`.
The [runnable example](../experiments/typed-macros/README.md) uses this
flag alone. The default compiler still uses the untyped macro language.

Choose the argument's meaning at the parameter. A macro can mix typed
and untyped parameters.

| Parameter | Meaning |
| --- | --- |
| `x` | Existing untyped macro binding |
| `x: Form` | Unevaluated caller syntax |
| `x: Symbol` | A symbol, for example the name of a new procedure |
| `T: Type` | A type resolved in the caller's scope |
| `x: int`, `x: bool`, `x: string` | A scalar computed during compilation |

The existing `x #form` convention and trailing `& body` remain available.
Rest parameters are untyped.

```clojure
(defmacro double-value [x: int]
  (* x 2))

(defmacro twice [x: Form]
  (let [value (gensym "value")]
    `(let [~value ~x] (+ ~value ~value))))
```

`(double-value (+ 10 11))` produces the literal `42`. Passing an operation
that needs runtime input fails at the argument. In `(twice (read-number))`
the macro receives syntax. The generated `let` calls `read-number` once
at runtime and uses the result twice.

### Sharing an ordinary procedure

```clojure
(import str "kvist:str")

(defn normalize [s: string] -> string
  (str.lower (str.trim s)))

(defmacro tag [s: string]
  (normalize s))

(def default-tag (comptime (normalize "  ÅPEN  ")))
```

Both `(tag "  ÅPEN  ")` and `default-tag` produce `"åpen"`. Normal calls
such as `(normalize input)` still run at runtime. Inside a typed macro,
macro operations and macros take precedence over ordinary procedures.
A quasiquoted call becomes output syntax unless explicitly unquoted.
The compiler checks scalar arguments and `comptime` with the same
bounded evaluator. It checks every branch and executes the selected
branch. It never invokes a macro to obtain a scalar from caller syntax.

Helpers can use up to four immutable scalar parameters and one scalar
result. The supported expression subset includes `let`, `if`, scalar
`case` with a default, checked arithmetic, comparisons, boolean operations,
selected string operations and calls to other eligible procedures.
For strings, `count` and `slice` use byte offsets. For example,
`(comptime (s.count "Ås"))` evaluates to `3` with
`(import s "kvist:str")`. You can use `empty?` to guard the slice.
The compiler resolves the actual core macros, including qualified
imports. A local macro called `count` cannot stand in for that operation.

Runtime locals, recursion, effects, loops and arbitrary Odin calls are
outside this subset. An evaluated integer or intermediate result must
fit a signed 32-bit target. See the [limits](../experiments/typed-macros/README.md#limits).

### Generating a function

```clojure
;; In the json package
(defmacro defencoder [f: Symbol T: Type]
  (let [entries (map entry (type.fields T))]
    `(defn ~f [row: ~T] -> Data {~@entries})))

;; In the caller
(json.defencoder encode-user User)
```

The library's [entry macro](../experiments/typed-macros/json/json.kvist)
uses a private procedure for the external key. `type.fields` returns
one vector per field in source order, for example `[user-id int]`.
Defaults are omitted. `type.variants` returns enum symbols in declaration
order. A bound type can be inserted into generated signatures, passed
to a macro helper or used to locate a field in an error message.
Constructing a symbol with the same spelling does not grant access
to a declaration.

Package imports and editor navigation can discover a public `defn`
whose name is a direct unquote of a `Symbol` parameter in the final
template. The template may be inside `let` or `do`. A macro that only
inspects a symbol declares nothing. Computed names and conditional
templates are outside this discovery rule.

A generator with this direct `defn` template can also use a struct or
enum that another macro creates in the same file. The two calls can
appear in either order.

```clojure
(defmacro layout [T: Symbol]
  `(defstruct ~T [id: int title: string]))

(defmacro width [f: Symbol T: Type]
  (let [n (count (type.fields T))]
    `(defn ~f [] -> int ~n)))

(width columns Row)
(layout Row)
```

Here `(columns)` returns `2`. The compiler waits for ordinary expansion
before running a generator whose type is missing. It preserves the
function's position and reports errors at the original call. The extra
lookup is local to the file. It does not export `Row` to other packages
or run either macro during editor lookup.

The same rule applies when you enter `(json.defencoder encode-user User)`
at the REPL after importing the library. A layout change regenerates the
function. A failed replacement leaves the previous definition available.
If an edit changes which argument names the retained function, drop the
old definition before registering the new one.

The [record library](../experiments/derivation/records/README.md) uses
`(codec.defdecoder read-user User)` to generate a strict decoder. It keeps
the outer `defn` visible and chooses the body in a helper. A record that
uses native keys can call `data.decode-strict` directly. Records with
renamed keys also translate errors back to the external names.

## Deriving a function

The earlier prototype remains available for comparison.
Build with `-define:KVIST_EXPERIMENTAL_DERIVATION=true` to try this
syntax. A derivation is a top-level request for one named function.
The name is visible to imports, editor navigation and REPL replacement
before the generator runs.

```clojure
(import codec "../codec")
(defstruct User [id: i64, name: string])
(derive codec.to-data User user-to-data)
```

The [library](../experiments/derivation/codec/codec.kvist) defines
`to-data` as an ordinary macro with parameters `[T fn-name]`. It chooses
the supported field types and the keys. This request expands to the
equivalent of the following function.

```clojure
(defn user-to-data [row: User] -> Data
  {:id row.id :name row.name})
```

Ordinary macros run first. Their output and the other visible
declarations form a read-only snapshot. A request can precede its
target in a file. The generator receives the target symbol, destination
symbol and any additional arguments as syntax. It must return one
`defn` with that destination. It may return another `derive` for the
same type and destination. Cycles report the chain of generators.

Two helpers inspect only the requested type during generation.

- `(struct-fields T)` returns a sequence of syntax vectors in declaration
  order. For `User` these are `[id i64]` and `[name string]`. Use
  `first` for the field name and `rest` for the type. A function type
  can occupy several forms. Defaults and `:using` modifiers are omitted.
- `(enum-variants T)` returns the variant symbols in declaration order,
  including the source spellings of explicitly numbered entries.
  `{:OK 200 :Not-Found 404}` yields `OK` and `Not-Found`.

The syntax retains field and type spans. Template-generated code and
generator errors point to the request. The emitted function goes through
ordinary parsing and ownership analysis. Existing runtime expressions
such as `(struct-fields 'User)` keep their separate lowering rules.
A REPL session retains the request and regenerates the function against
the latest type declaration. This applies to requests in the context
file and at the prompt.

Inside a generator, pass the offending syntax as a second argument to
`error` to add a note at its declaration.

```clojure
(error (str "to-data cannot encode field " (name (first field))) field)
```

Use a row from `struct-fields`, its name, one of its type forms or a
symbol from `enum-variants`. This works through helpers such as `map`.
A newly constructed symbol or a quoted lookalike has no declaration
location and is rejected. The primary error still points to `derive`.
Ordinary macros continue to use `(error message)`.

Try the [verification script](../experiments/derivation/verify.py) or
inspect a request in the example application.

```sh
odin build src/cli/kvist -define:KVIST_EXPERIMENTAL_DERIVATION=true -out:/tmp/kvist-derive
export KVIST_ROOT="$PWD/src/kvist"
/tmp/kvist-derive macroexpand experiments/derivation/app/main.kvist '(derive codec.to-data m.User convert)'
```

### Calling an ordinary function during derivation

With `KVIST_EXPERIMENTAL_BUILD_CALL=true` as well, a generator can
call a typed Kvist function that also runs at runtime.

```clojure
(defn public-field? [field: string] -> bool
  (let [key (wire-key field)]
    (or (= key "id") (= key "name"))))

(defmacro- public-entry [field]
  (let [key (name (first field))]
    (if (build-call public-field? key)
      (forms (keyword (build-call wire-key key)) (symbol (str "row." key)))
      (forms))))
```

The function takes one to four arguments and returns one value.
Each can be `int`, `bool` or `string`. Static calls can cross packages.
The [integer example](../experiments/buildtime/README.md#computing-integers-inside-a-generator)
uses `(build-call batches (count (struct-fields T)) width)` to generate a
constant from the number of fields. The compiler checks both branches
against the [resource and effect limits](../experiments/buildtime/README.md#which-helpers-can-run).
Only selected branches execute. A zero divisor or integer overflow on
the executed path reports both the request and the arithmetic operation.
[Ordinary string helpers](../experiments/buildtime/README.md#working-with-strings)
use byte offsets. If an intermediate integer requires 64 bits, the generated
[width check](../experiments/buildtime/README.md#target-integer-width) runs
when Odin compiles the code for the selected target.

The [record codec](../experiments/derivation/records/README.md) uses
the same mapping in an encoder and a strict decoder. Both flags are
off by default.

## Compile-Time Files

Use the unqualified `read-file` helper in macros. Relative paths start in the
directory of the entry file being compiled, including when the macro is
imported from another package.

```clojure
(defmacro def-template []
  (let [text (read-file "template.html")]
    `(def template: string ~text)))
```

Use this for small source assets or generated constants. Runtime file work
belongs in ordinary Kvist code such as `io.read`.

Kvist records each path and a hash of the bytes read during expansion.
Before a cache hit, it checks the contents again, even when file size and
timestamp match.
A changed file triggers expansion again, and a missing file reports the
ordinary `read-file` error. A macro may read one file to choose another.
Only the files read by the latest successful expansion remain dependencies.
Use `kvist run main.kvist --explain-cache` to see the paths marked
`(read-file)` and which file invalidated a cached build. A symbolic link to
the entry file can change the base directory, so Kvist skips the graph cache
for that entry.

Generated package artifacts share the graph's macro inputs. When a REPL
context or expression reads files, Kvist expands it again and uses the
native execution path. Use the default execution mode or `--execution native`
for these evaluations. Resident-only execution cannot refresh these inputs.

## Hygiene

The standard compiler expands macros by explicit source rewriting. Use
`gensym` for generated locals that must not collide with user code:

```clojure
(defmacro once [expr]
  (let [tmp (gensym "value")]
    `(let [~tmp ~expr]
       ~tmp)))
```

Package-qualified symbols and generated symbols are emitted exactly as source
forms, then go through normal Kvist package and name lowering.

When generating the canonical typed-declaration shorthand, the `:` belongs to
the generated name symbol:

```clojure
(let [typed-name (symbol (str (name const-name) ":"))]
  `(def ~typed-name string "value"))
```

This expands to a normal typed declaration such as:

```clojure
(def Label: string "value")
```

The equivalent full form is `(def Label : string "value")`. Both compile, but
generated source should follow the same attached shorthand as handwritten
Kvist unless a macro specifically needs the separator as its own form.

## Inspecting Expansions

Use the CLI to inspect macro output before Odin lowering:

```sh
kvist macroexpand file.kvist '(some-macro arg)'
```

The command reads the root package, including sibling declarations and
relative imports. The REPL's `macroexpand` operation also sees retained
definitions. For example, the [migration fixture](../experiments/macro-hygiene/migration/main.kvist)
uses a macro from a sibling file and a public macro from a library.

```sh
kvist macroexpand experiments/macro-hygiene/migration/main.kvist '(literal)'
kvist macroexpand experiments/macro-hygiene/migration/main.kvist '(lib.local 1)'
```

The first prints `"abc#"`. The second prints `(lib__helper 1)`. This
internal name shows which helper the template selected. A direct request
for the private `lib.helper` still reports an error at the caller's form.

Use `kvist expand` to inspect the generated Odin after macro expansion and
ordinary lowering:

```sh
kvist expand file.kvist '(some-expression)'
```

Macro code should produce clear Kvist forms first; readable Odin follows from
that.

## Examples

- [examples/language/macros.kvist](../examples/language/macros.kvist) - small
  expression macro
- [examples/language/macro-dsl.kvist](../examples/language/macro-dsl.kvist) -
  macro that emits several top-level forms
- [examples/language/macro-messages.kvist](../examples/language/macro-messages.kvist) -
  declaration DSL with generated structs, union entries, and constructors
- [kvist-lang/html](https://github.com/kvist-lang/html/blob/main/html.kvist) -
  external package with form inspection, validation, and generated rendering
