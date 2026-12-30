# A release in a music query

In Vev `2dce405c`, 44 KVO008 warnings pointed at two calls in
`src/vev/db_read_source_query.kvist`. Each call mentioned the same 22
fields of its **input** `branch-query`. A single incorrect assumption
about a procedure name reached both calls.

The typed evaluator at line 1245 delegates to its raw implementation.
That implementation optionally calls `db-read-source-query-relation-track-release`
at line 1021. Its first binding, in `query_source_stream.kvist` at 470,
calls `db-read-source-query-track-release-projection`. The word
`release` refers to a music release. Kvist treated the projection like a
destructor and inferred ownership of the query in the calling procedure.
As the route is conditional, the callers couldn't prove who releases
each field.

The projection reads array lengths and elements, iterates over rules
and passes the query to two predicates in `query_source_projection_plan.kvist`.
Neither predicate takes a descriptor. The compiler now inspects these
uses in visible by-value procedures before accepting a cleanup name
as evidence. A locally shadowed measurement, a pointer argument, an
opaque call or a delete prevents this proof. The [compiler controls](../../../../../tests/compiler_cleanup_arguments_test.odin)
also change an imported predicate while keeping its signature stable.

## What each caller releases

`query_model.kvist` constructs 22 dynamic arrays. In these branches,
`with`, `inputs`, `collection-inputs`, `tuple-inputs`, `relation-inputs`,
`or-groups`, `pulls` and `aggregates` have empty inputs. Three more fields
start empty and stay empty here, namely `input-specs`, `rule-call-plans`
and `return-map-keys`. The other eleven can depend on the branch.
A descriptor count alone cannot tell us how many allocations occurred.

Both callers already defer `delete-query-shallow` once. It releases
20 arrays directly and delegates `rule-call-plans` and `get-somes` to
element-aware destructors. The original clauses and rules need to
remain alive while their contents are borrowed. Keep this explicit
cleanup in Vev.

| Call | Fallback | Selected path |
| --- | --- | --- |
| 686, anti-join | Delete the relation and return an empty result. | Delete it after the empty case or after projection. |
| 870, disjunction | Delete the relation and release the result builder and attribute arrays. | Delete it on failure to find common variables or after joining. |

In each case the query defer runs independently of the relation.
`Query-Stats` contains integers, and the flag is a boolean. Neither
requires cleanup. This analysis keeps each field available to tooling.

## Reproduce the comparison

```sh
python3 experiments/data-integer-ranges/generated/vev/relation/verify.py \
  --compiler ./kvist --baseline /path/to/kvist-at-b51c71b3 --vev ~/Projects/vev
```

Omit both optional arguments to run only the [two-field reduction](main.kvist)
with the current compiler. It checks the emitted cleanup and runs both
exits under memory tracking, with and without the explicit defer.
The simplified record holds only arrays of integers.

| Compiler and cleanup | KVO008 | Leaks across both exits |
| --- | ---: | ---: |
| `b51c71b3`, explicit | 2 | 0 |
| `b51c71b3`, automatic | 2 | 4 |
| Candidate, explicit | 0 | 0 |
| Candidate, automatic | 0 | 0 |

With both options, the driver compiles the same archived Vev sources
twice in isolation. The direct import dropped from 539 to 495 warnings.
The driver checks the exact removed fields at both locations, every
other warning and the generated Odin byte for byte. This is a compiler
comparison. The memory measurements above apply to the reduction.

Since `7a14237a` the same comparison also checks the
[conditional cleanup notes](../reference-count/README.md) for 21
snapshot fields. Twelve KVO003 became conservative in the direct Vev
import. The driver verifies each changed location, code and message
before comparing the remaining warnings.
