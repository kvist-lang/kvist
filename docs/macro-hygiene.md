# Automatic local names in macro templates

This experiment gives each evaluated quasiquote its own generated names.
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
- Quoted data, strings, keywords, selectors and qualified references
  retain their spellings. A nested quasiquote creates names when it is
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

## Limits and compatibility

The flag only changes marked symbols in evaluated templates. The default
compiler preserves the spelling of `value#`. Ordinary unmarked names retain
their existing lookup rules. A macro can still capture a caller's binding
by introducing an ordinary name. A dynamically assembled reference in a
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
