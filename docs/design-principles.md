# Kvist design principles

**A practical Lisp for native software.**

Kvist is a statically typed Lisp that compiles to readable Odin. It pairs
Clojure-inspired collection operations, source macros and interactive
development with Odin's native types and memory model.

**A programmer should be able to work at a high level and still explain
what runs, what gets allocated and who owns the result.** Use this test
when changing the language, the compiler, the libraries or the way we
introduce Kvist.

These principles guide design decisions. The [language reference](language.md)
describes the standard compiler. A design goal alone does not establish
that a feature has shipped.

## How we design a feature

Ask these questions in order.

1. **Can an ordinary Kvist function express it clearly?** Start with
   values, explicit signatures and composition. Keep the rule in one
   place so different callers can reuse and test it.
2. **Can a Kvist library provide the abstraction?** Use an existing
   collection operation, a transform, a statically selected implementation
   or a small source macro. Show the code the library author and the
   application author would each write.
3. **What guarantee is missing from the compiler?** Identify the smallest
   general capability that would let the library work. Show how another
   use case benefits and which special cases can go away. Add syntax only
   when existing forms cannot express the intended semantics clearly.

For example, a library can decide whether the field `user-id` should be
written as `id`. The compiler knows which declaration a type name denotes,
which fields are visible and where to report an error. Giving a macro
access to that information can support encoders, validators and other
libraries. Hard-coding a particular wire format would settle a policy
that belongs to the library.

## What we preserve

### A Lisp with native semantics

Kvist defines its own syntax, binding rules, abstractions and diagnostics.
Keep the layer over Odin thin. Reuse Odin types, value semantics, pointers,
allocators, calling conventions and packages directly. Keep generated Odin
readable enough to inspect a call, a loop or a cleanup operation.

Prefer expressions, immutable inputs and transformations for ordinary
logic. Make mutation visible where a local buffer, state machine or
foreign interface needs it. A native struct keeps field access and
concrete layout. Immutable [Data](data.md) is an explicit choice for
messages, configuration and queries with varying shapes.

### Abstractions with a visible cost

Follow Clojure's practice of programming against a small vocabulary of
operations. Select ordinary collection implementations from static types.
Keep the choice of representation, allocation and evaluation order
understandable at the call site. Avoid implicit boxing, runtime protocol
dispatch and lazy sequences for ordinary collection code.

Use an eager `filter` when the caller needs the selected records. Use
`transduce` when the caller needs only a total. The [invoice program](README.md)
shows how to check the generated loop. The two programs have different
storage requirements even though they use the same predicate.

### Predictable ownership

Preserve ordinary native copies and aliases. A new binding must never
silently deep-copy storage to solve an ownership problem. Independent
copies should be deliberate. Keep allocator choice and manual cleanup
available.

The compiler should track a cleanup obligation through calls and returns,
discharge it when proven safe, and explain uncertainty when it needs help.
A refactor must not silently drop the obligation. Immutable Data has its
own shared lifecycle. See [ownership and cleanup](ownership.md) for the
limits of the current analysis.

### One language across tools and evaluation times

A valid call should resolve to the same declaration in a file, in an
editor and in a [REPL](REPL.md) session with the same bindings. An edit
must invalidate dependent results. A rejected redefinition must leave
the last working definition usable.

Choose the mechanism by what the caller needs.

| Need | Mechanism | Example |
| --- | --- | --- |
| Compute a result from values | Ordinary `defn` | Normalize input from a request |
| Reuse a known value | Literal or `def` | Store a fixed default |
| Evaluate an eligible function on known inputs during compilation | Experimental `comptime` | Normalize the default with the same rule as a request |
| Control evaluation or introduce names | `defmacro` | Put a caller's `return` inside a conditional |
| Generate code from a type declaration | Experimental typed macro | Generate an encoder for the caller's struct |

Keep macro bodies focused on syntax. Share ordinary functions for value
computations. A compile-time call must preserve the supported runtime
semantics or fail at the source with a useful explanation. The compiler
must never run arbitrary application effects to obtain a scalar.
See [functions, macros and comptime](macros.md#choosing-a-function-a-macro-or-comptime)
for examples and current limits.

## Design for people and coding agents

We want Kvist to be a first choice for building native software with
coding agents. A successful change should take little context to make
and little effort for a person to review. A maintainer should be able
to explain the result from the code and public contracts without seeing
the conversation that produced it.

- **Make the usual solution easy to find.** Give a common operation a
  predictable name and a conventional spelling. Prefer a small set of
  composable operations. Keep explicit signatures and meaningful names
  when they save the reader a search through the project.
- **Keep edits local.** A type, function or macro should expose enough of
  its contract to let a caller use it without reading its implementation.
  Make generated declarations discoverable and traceable to their source.
- **Make mistakes cheap to diagnose.** Tools should answer a narrow
  question with a precise location, the relevant types or ownership facts
  and enough context to correct the error. Keep the answers consistent
  across the CLI, editor, REPL and build.
- **Make the safe path easy to write.** Prefer a checked operation to
  a convention a caller must remember. Distinguish what the compiler
  rejects, what it warns about, what is checked at runtime and what the
  programmer must still prove. Kvist does not promise full static memory
  safety.
- **Measure the whole task.** Count context, tool output, edits and
  retries through a verified result. A shorter expression can cost more
  if it hides a copy, obscures a lifetime or forces the next reader to
  reconstruct a macro expansion. Reject savings that depend on cryptic
  names, weaker checks or worse runtime behavior.

The [tooling guide](tooling.md#working-with-a-coding-agent) shows the
existing workflow. The [implementation plan](implementation-plan.md#measuring-agent-assisted-changes)
defines a proposed comparison with idiomatic Rust on the same tasks.
Token efficiency, safety and native performance are separate claims.
Report the evidence for each.

## Where the code belongs

Write reusable operations, adapters, domain rules and code generators in
Kvist when its semantics are sufficient. The [core macros](../src/kvist/core/core.kvist)
and [collection algorithms](../src/kvist/coll/coll.kvist) are examples.
Keep compiler guarantees such as binding identity, type checking,
evaluation limits, ownership analysis and lowering in the compiler.
Use Odin directly where low-level control or a foreign boundary needs it.

Moving code into Kvist is worthwhile when it makes the rule easier to
express, reuse or test. Count the compiler paths we can remove and the
guarantees we preserve. A second implementation of the same semantics
adds maintenance work even if the new spelling is shorter.

## How we evaluate and present changes

- Show a real caller and the simplest working alternative. Explain which
  decisions the programmer can now avoid and which costs remain.
- Check the claims the change depends on. For a collection, inspect the
  generated code and allocation behavior. For a macro, check expansion,
  binding, errors and edits. For a helper shared across evaluation times,
  compare values and failures on the same inputs.
- Separate the standard language, opt-in experiments and proposals in
  guides and examples. Lead with a runnable program from the standard
  compiler. Let readers try it in the REPL and inspect the generated Odin.
- When a decision changes, update this document and record the reason
  and evidence in the design discussion. Keep the reference and examples
  aligned with the behavior users can actually run.
