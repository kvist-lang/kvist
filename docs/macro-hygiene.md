# Names and scopes in macro templates

This experiment gives each evaluated quasiquote its own generated names
and separates template references from the macro evaluator's bindings.
Build a separate compiler from the repository root to try it.

```sh
odin build src/cli/kvist -define:KVIST_EXPERIMENTAL_HYGIENE=true -out:/tmp/kvist-hygiene
/tmp/kvist-hygiene test experiments/macro-hygiene/main.kvist --track-memory --ownership-audit
```

A macro can evaluate an expression once and use the result twice.

```clojure
(defmacro twice [expr]
  `(let [value# ~expr]
     (+ value# value#)))

(let [value 21]
  (twice value))  ; 42
```

The three occurrences of `value#` share one generated name. Another call
to `twice` gets a new name. A separate quasiquote in the same macro also
gets a new scope. Use [explicit `gensym`](macros.md) in the evaluator when
several templates need to share a binding.

## Scope

- A type annotation such as `value#:` and field access such as
  `value#.amount` use the same name as `value#`.
- Unquoted expressions and spliced forms keep their own names. To bind a
  caller's symbol deliberately, pass it as an argument and use `~name`
  in the binding position.
- Automatic naming leaves quoted data, strings, keywords, selectors
  and qualified references alone. A nested quasiquote creates names when it is
  evaluated. This allows a macro that defines another macro to give
  every invocation of the generated macro a new local.
- The compiler assembles the template before choosing names. This
  accounts for identifiers supplied by a later splice, including
  spellings that coincide after Kvist maps hyphens to underscores in
  Odin. The exact generated names are internal.

The [library](../experiments/macro-hygiene/support/support.kvist) and
[caller](../experiments/macro-hygiene/main.kvist) both define private
helpers named `helper`, `prepare` and `twice`. Existing package resolution
keeps the library's own call to `helper` separate from the one spliced by
the caller. The two calls to `plus-helper` in `sum` use independent locals.

## Definition and evaluator scopes

A library may use the same spelling for a private procedure and a macro
parameter. In this example the first `helper` in the template calls the
private procedure. The second, `~helper`, supplies the caller's argument.

```clojure
(defn- helper [n: int] -> int (+ 10 n))

(defmacro invoke [helper]
  `(helper ~helper))
```

With the flag enabled, `(lib.invoke 1)` returns `11` even if the caller
defines a `helper` that adds 100. The default compiler can resolve the
call to the caller's `helper` and return `101`. The same distinction
applies to aliases and explicitly referred operations.

Both compiler configurations keep evaluator primitives separate from
runtime package declarations. In a library defining `text`, the template
in the following macro calls the library procedure. An unquoted
`~(text x)` still uses the macro evaluator's helper.

```clojure
(defn text [x: int] -> int x)
(defmacro read-it [x] `(text ~x))
```

The [forwarding macros](../experiments/macro-hygiene/facade/facade.kvist)
exercise both qualified and referred calls across a third package.

Generated bindings still shadow the package's declarations within their
scope. In `(let [helper (helper ~x)] (+ helper 2))` the initializer calls
the private procedure and the addition uses the new local. An unquote
or splice resumes the enclosing evaluator, including in type positions.
In the library's `install` macro, `~helper` belongs to the generated macro
and `~~adjustment` reaches the original macro.

## Interpolated bindings

The flag also covers a name supplied by unquote, a spliced sequence of
binding pairs and a complete vector supplied as one argument. For example,
the following macro lives in the same library as the private `helper`.

```clojure
(defmacro bind-helper [target n]
  `(let [~target (helper ~n)] (+ helper 1)))

(lib.bind-helper helper 1)  ; 12
```

The initializer calls the library procedure and produces 11. The addition
reads the local `helper`. Later initializers in the same vector can use
the binding too. The same rule applies to generated `for` bindings,
function parameters and macro parameters. A reference supplied by
another template retains its own package identity. For instance, the
[facade](../experiments/macro-hygiene/facade/facade.kvist) passes its own
`(helper 2)` into a template that binds `helper` to 11. The result is
1013 because the facade's procedure adds 1000.

The template may also refer to a field such as `lib.amount` when the
caller supplies `lib` as the local name. Kvist checks the assembled
binding before reporting an unavailable package member. If the caller
supplies another name, the package's normal export restrictions still
apply. The import cache keeps this pending check with the template.

The [generator](../experiments/macro-hygiene/derivation/generator/generator.kvist)
uses the name of the first field of `Row` as a binding target. For the
field `amount`, its initializer calls the generator's private `amount`
procedure and the next binding uses the result. Run it with derivation
and hygiene enabled.

```sh
odin build src/cli/kvist -define:KVIST_EXPERIMENTAL_HYGIENE=true \
  -define:KVIST_EXPERIMENTAL_DERIVATION=true -out:/tmp/kvist-derive-hygiene
/tmp/kvist-derive-hygiene test experiments/macro-hygiene/derivation/main.kvist --track-memory --ownership-audit
```

## Limits and compatibility

The default compiler preserves the spelling of `value#` and its existing
package lookup rules. With the flag enabled, only marked locals receive
automatic names. A macro can still capture a caller's binding by
introducing an ordinary name. The compiler checks a binding form whose
head is visible in the template. A binding form built entirely with
`list` or introduced by a later macro expansion has its own expansion
context. A dynamically assembled reference in a later expansion can
still bypass the collision check. This experiment makes no general
change to lexical binding identities.

The [compiler tests](../tests/compiler_macro_hygiene_test.odin) check both
modes, nested templates, explicit names, caller collisions and repeatable
file compilation. On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, the
example passed with a cold and a warm cache. Renaming `value#` to `fresh#`
in a temporary library copy and then editing the caller both invalidated
the cached output. For each edit the generated packages and source maps
matched a compilation with `KVIST_NO_COMPILE_CACHE=1`.

## Checking an existing macro

Run the [migration fixture](../experiments/macro-hygiene/migration/main.kvist)
with the standard compiler and the hygiene flag. The verifier checks
command and REPL expansions, then alternates compiler modes on one cache.

```sh
python3 -B experiments/macro-hygiene/verify.py
python3 -B experiments/macro-hygiene/verify.py --repos "$HOME/Projects"
```

For a library that adds ten and a caller that adds a hundred, these
two definitions select the same procedure under either compiler.

```clojure
(defmacro local [x]  `(helper ~x))
(defmacro caller [x] `(~(symbol "helper") ~x))
```

| Expression in the fixture | Standard | With hygiene |
|---|---|---|
| `(lib.invoke 1)` with parameter named `helper` | 101 | 11 |
| `(lib.local 1)` | 11 | 11 |
| `(lib.caller 1)` | 101 | 101 |
| `(automatic)` reads the name of a quasiquoted `abc#` | `"abc#"` | A generated name |
| `(literal)` uses `(name (quote abc#))` | `"abc#"` | `"abc#"` |

On 27 December 2026 the optional application comparison produced identical
Odin, source maps and diagnostics for Kimen, Vev CLI, Vev's managed ownership
tests and Ro with December Homebrew Odin. The two changes in the table
remain observable at runtime. Keep the flag opt-in pending a migration
decision for existing libraries.
