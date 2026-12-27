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
applies to aliases, explicitly referred operations and evaluator helpers
such as `count`. The [forwarding macros](../experiments/macro-hygiene/facade/facade.kvist)
exercise both qualified and referred calls across a third package.

Generated bindings still shadow the package's declarations within their
scope. In `(let [helper (helper ~x)] (+ helper 2))` the initializer calls
the private procedure and the addition uses the new local. An unquote
or splice resumes the enclosing evaluator, including in type positions.
In the library's `install` macro, `~helper` belongs to the generated macro
and `~~adjustment` reaches the original macro.

## Limits and compatibility

The default compiler preserves the spelling of `value#` and its existing
package lookup rules. With the flag enabled, only marked locals receive
automatic names. A macro can still capture a caller's binding by
introducing an ordinary name. The compiler can resolve lexical shadowing
in static binding forms. It cannot predict the names in a binding vector
assembled by a splice. A dynamically assembled reference in a
later expansion can also bypass the collision check, which sees the
current assembled template. This experiment makes no general change to
lexical binding identities.

The [compiler tests](../tests/compiler_macro_hygiene_test.odin) check both
modes, nested templates, explicit names, caller collisions and repeatable
file compilation. On macOS arm64 with Odin `dev-2026-09:a2fb372b7`, the
example passed with a cold and a warm cache. Renaming `value#` to `fresh#`
in a temporary library copy and then editing the caller both invalidated
the cached output. For each edit the generated packages and source maps
matched a compilation with `KVIST_NO_COMPILE_CACHE=1`.
