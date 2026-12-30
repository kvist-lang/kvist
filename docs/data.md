# Data

Most Kvist values are native Odin-shaped values: structs have fixed fields,
arrays have one element type, and ownership is explicit. `Data` is the
alternative for Clojure-shaped data whose structure is useful at runtime.

A single `Data` value can contain nil, booleans, integers, floats, strings,
symbols, keywords, lists, vectors, maps, sets, tagged values, and any nesting of
those values:

```clojure
(import data "kvist:data")

(def contact: Data
  {:name "Ada Lovelace"
   :born 1815
   :active? true
   :roles [:mathematician :programmer]
   :address nil})
```

The `Data` annotation tells the compiler that the map and nested vector are
Data rather than native homogeneous collections. This is one immutable value,
not a native struct containing several native collections. Its shape can be
inspected, transformed, printed as EDN, stored, or passed to code that
interprets the structure.

In practical terms, `Data` is EDN in memory. EDN is its text representation;
`Data` is the value a Kvist program reads, builds, and transforms.

## Value Contract

Data equality is structural and independent of allocation, reference sharing,
and whether a value was quoted, constructed at runtime, or read from EDN.
`data.equal?` and Data `=` use the same relation. Equality is reflexive,
symmetric, and transitive.

| Kind | Equality |
| --- | --- |
| nil | Equal to nil only. |
| bool, int | Same kind and value. Integers are signed 64-bit values. |
| float | Same numeric value; `-0.0` equals `0.0`; all NaNs equal one another. Infinities compare by sign. |
| string, symbol, keyword | Same kind and exact text, without Unicode normalization. |
| list, vector | Same kind, length, and equal elements in the same order. |
| map | Same number of entries and equal key/value pairs, independent of entry order. |
| set | Same members, independent of traversal order. |
| tagged | Same tag text and equal contained value. No tag-specific interpretation is performed. |

Kinds remain distinct: `1` differs from `1.0`, `(1 2)` differs from `[1 2]`,
and `name`, `:name`, and `"name"` are three different values. NaN equality is
a Data value rule; native floating-point comparisons keep their usual IEEE
behavior.

Every Data kind can be a map key or set member, including nil, collections,
tagged values, and NaN. Equal values address the same map entry and count as
one set member. For example, maps with differently ordered entries can be
used interchangeably as keys.

### Structural Hashing

`data.hash` returns a deterministic `u64` for every Data kind. Equal values
have equal hashes, including maps and sets with different traversal orders,
all NaNs, and the two signs of zero. Hashes follow the visible value, including
collection views, rather than its backing allocation. Collisions are possible;
use `data.equal?` to establish equality.

```clojure
(assert (= (data.hash '{:a 1 :b 2})
           (data.hash '{:b 2 :a 1})))
```

Hashing traverses the value without allocations, reference-count changes, or
mutation. It takes time proportional to the visited elements and text bytes,
including repeated occurrences of shared children. Hashes are currently
uncached, so hashing itself adds no node fields or cached state.
Results are reproducible across processes using the same Kvist version; the
algorithm may change between versions, so hashes are not persistent IDs.

### Ordered Map Index

Newly constructed, node-backed maps with at least 32 unique entries also own
an immutable hash index. Canonical entries still determine traversal and EDN
output order. The index stores entry positions, resolving collisions with
structural equality. Map lookup, presence checks, invocation, update key
searches, and unordered map equality use it when available. Expected lookup
cost is independent of entry count, plus hashing and comparing the key;
collisions can still require a linear scan.

Smaller maps use linear lookup. Quoted maps keep their allocation-free static
backing and linear lookup, as do partial views of indexed maps. A view must
never expose entries outside its visible slice. Reading a map never builds
or mutates an index.

An index adds one allocation. Slots use a power-of-two capacity at least twice
the number of unique entries: for example, 32 entries use 64 native integer
slots, or 512 bytes on a 64-bit target. Index metadata reuses the node's
otherwise unused text storage, so Data values, entries, and nodes retain their
previous sizes. Other Data kinds do not pay a node-size penalty.

Changed immutable updates copy the entries and build a fresh index above the
threshold; shrinking below it returns to linear storage. No-op updates reuse
the original backing and index. Constructors still perform linear duplicate
checks before indexing, so this change does not make general map construction
linear-time. The current threshold is an implementation choice informed by
the [map benchmarks](../benchmarks/README.md#data-map-lookup-and-index-benchmarks).

### Order, Duplicates, And Updates

Maps preserve insertion order for traversal and printing. Replacing an equal
key keeps the original key and its position; adding a new key appends it.
Deleting and then reinserting a key puts it at the end. Set traversal and
printing follow deterministic backing order; applications should not assign
semantic meaning to that order.

Duplicate handling depends on the operation:

- Quoted maps, runtime map construction, and `assoc` keep the last value for
  an equal key, at the first key's position.
- The EDN reader rejects duplicate map keys, including structurally equal
  collections, two NaNs, or `-0.0` and `0.0`.
- Quoted sets, runtime set construction, and EDN sets retain the first of
  equal members and discard repetitions.
- Low-level constructors named `unique` require the caller to have established
  uniqueness already; they do not perform duplicate checks.

Updates preserve the original value. A result may share unchanged children
or reuse the complete original backing for a no-op; callers should rely on
value semantics rather than a particular allocation. A retained nested child
obtained by lookup can outlive its parent. Views into collection storage can
keep that backing alive.

Missing map keys and present nil values are distinct. `get` returns its
fallback only when the key is absent; `data.lookup` reports presence explicitly.

### EDN Roundtrips

For values with EDN-representable symbols, keywords, and tags whose serialized
form fits the configured reader limits,
`data.equal? value (edn.read (edn.write value))` is true. Writing a reparsed
value produces the same text. Floating-point output preserves the float kind,
including integral floats, and uses `##NaN`, `##Inf`, and `##-Inf` for
non-finite values. All non-NaN floating-point bits survive a roundtrip,
including the sign of zero; NaN signs and payload bits are not preserved.

The text is deterministic for a value's backing order. It is not a unique
encoding of an equality class: equal maps or sets with different backing
orders can print differently. Do not use EDN text equality as Data equality.

`from-symbol`, `from-keyword`, and `tagged` are low-level text constructors,
not EDN name validators. Callers requiring roundtrips must supply spellings
that the reader recognizes as the intended kind: for example, `"name"` for a
symbol, `":name"` for a keyword, and `"app/id"` for a tag. A symbol constructed
with the text `"nil"` would read back as nil; an arbitrary string containing
spaces is not a valid symbol spelling. Tagged literals remain inert Data.

## Clojure-Shaped Programming

Code built around Data can be almost identical to Clojure. This Clojure
function:

```clojure
(defn contact [name]
  {:name name
   :active? true
   :roles [:author :admin]})
```

becomes:

```clojure
(defn contact [name: string] -> Data
  {:name name
   :active? true
   :roles [:author :admin]})
```

The important addition is `-> Data`. It tells the compiler that the map and
nested vector are Data rather than native homogeneous collections. Parameters
and local bindings can provide the same context.

Collection pipelines retain their Clojure shape:

```clojure
(import data "kvist:data")

(defn active? [user: Data] -> bool
  (data.bool (:active? user)))

(defn user-name [user: Data] -> Data
  (:name user))

(defn active-names [users: Data] -> Data
  (->> users
       (data.filter active?)
       (data.map user-name)))
```

The remaining differences are deliberate:

- Data parameters and results use the `Data` type;
- callbacks have statically checked parameter and return types;
- predicates return native `bool`;
- scalar accessors such as `data.string` cross back to native values;
- collection operations are eager, not lazy;
- memory is managed deterministically, without garbage collection.

## Native Values And Data

Use a native struct when the shape is part of the compiled program:

```clojure
(defstruct Contact [
  name: string
  born: int
  active?: bool
])

(defn contact [name: string, born: int] -> Contact
  (Contact :name name :born born :active? true))
```

Fields and types are checked statically. Native arrays and maps are similarly
homogeneous and use Odin's ordinary allocation and cleanup rules.

Use `Data` when the shape itself is a value:

```clojure
(defn contact [name: string, born: i64, roles: Data] -> Data
  {:name name
   :born born
   :active? true
   :roles roles})
```

The `Data` return type gives the map and nested collections Data context.
Runtime expressions such as `name`, `born`, and `roles` are evaluated and
inserted into the result.

The same collection syntax therefore has two meanings:

```clojure
[1 2 3]                 ; native homogeneous collection

(def number-list: Data
  [1 2 3])               ; runtime Data vector from expected type

(defn numbers [] -> Data
  [1 2 3])               ; runtime Data vector from expected type
```

Quote has its usual Lisp meaning: preserve a form as data instead of evaluating
it. The resulting value is `Data`, but quote is not merely another spelling of
a `Data` type annotation:

```clojure
(def name "Ada")

(def evaluated: Data
  {:name name})           ; {:name "Ada"}

(def literal
  '{:name name})          ; {:name name}
```

Use a `Data` annotation when the intent is to select the Data representation
while still evaluating expressions inside the collection. Use quote when the
form itself is the value, including any symbols or lists it contains. Quoted
Data literals are compiled into static storage and require no cleanup. Runtime
Data is deterministically managed by the compiler.

## Working With A Value

Data uses familiar Clojure-shaped operations:

```clojure
(let [contact: Data
      {:name "Ada"
       :roles [:admin :author]}
      name (:name contact)
      roles (:roles contact)
      updated (assoc contact :active? true)]
  (println (data.string name)
           (data.includes? roles :admin)
           (data.bool (:active? updated))))
```

Lookup borrows from the input. `assoc`, `update`, and collection
transformations return new immutable Data values; the original remains valid.
Native values are recovered explicitly with accessors such as `data.string`,
`data.int`, and `data.bool`.

Nested destructuring works directly:

```clojure
(let [{:keys [name roles]
       :or {roles []}}
      contact
      [primary & remaining] roles]
  ...)
```

## Good Uses

Use `Data` when:

- the structure is a small language or protocol;
- values cross a dynamic boundary such as EDN, a database, or a message bus;
- keys and shapes evolve independently of compiled native code;
- collections contain heterogeneous values;
- applications need to inspect or transform the structure generically;
- immutable sharing is more useful than in-place mutation.

Prefer native structs and homogeneous arrays when:

- a shape is stable and used throughout an internal subsystem;
- field access and compact concrete representation dominate;
- numeric loops need maximum throughput;
- mutation is local, explicit, and useful;
- an API already has a natural native type.

### HTML As Data

The official [kvist-lang/html](https://github.com/kvist-lang/html) package
renders Hiccup-shaped Data. A vector represents an element, a map holds
attributes, and nested vectors are children:

```clojure
(import html "deps/html")

(defn page [title: string] -> string
  (html.render
    [:main {:class "page"}
     [:h1 title]
     [:p "Ready"]]))
```

`html.render` declares its argument as `Data`, so this vector literal constructs
a `Data` value and inserts `title` normally. The document can be built,
traversed, and transformed as data before it is rendered.

### Datomic Data

[VevDB](https://github.com/vevdb/vev) uses Data for Datomic-style transaction
data, Datalog queries, rules, pull patterns, and query results:

```clojure
(def contact-tx
  '[{:db/id 1
     :contact/name "Ada"
     :contact/email "ada@example.com"}])

(def names-query
  '[:find ?name
    :where [?e :contact/name ?name]])

(d.transact conn contact-tx)
(d.q names-query (d.db conn))
```

The transaction and query are ordinary immutable values. They can be composed
in code, read from EDN, logged, stored, or sent across an API without defining
a native type for every clause.

### Configuration And Messages

EDN provides a text representation of the same data model:

```clojure
(import edn "kvist:edn")

(defn read-config [] -> Data
  (edn.read
    "{:port 8080
      :features #{:query :pull}}"))

(let [config (read-config)]
  (data.int (:port config)))
```

This is useful for configuration, command payloads, event data, syntax trees,
and other boundaries where retaining the original structure is valuable.

### EDN Diagnostics And Reader Limits

`edn.try-read` returns `[value error ok]`. On failure, `error.offset` is a
zero-based byte offset and `error.line`/`error.column` are one-based. Columns
count Unicode code points; a tab counts as one column. LF, CRLF, and bare CR
are line endings, including at the end of comments.

`error.excerpt` contains up to 160 bytes from the failing line, clipped at
UTF-8 boundaries. `error.excerpt-column` identifies its first column. For a
duplicate key, `error.related?` is true and `error.related` describes the first
definition with the same fields. `form` contains up to 160 bytes of the key or
invalid numeric token when available. These strings own bounded copies of
the source through managed Data storage: errors can be returned, copied, and
kept after the original input or file buffer has been freed. Ordinary bindings
receive automatic cleanup.

EDN integers must fit in a signed 64-bit `Data` value. Values outside
`-9223372036854775808` through `9223372036854775807` cause a read error at
the start of the token, including inside a collection.

Use `edn.format-error` for a readable message with source excerpts, carets, and
the first definition of a duplicate key. Its returned string is caller-owned:

```clojure
(let [[value error ok] (edn.try-read source)]
  (if ok
    (handle value)
    (let [message (edn.format-error error) :defer]
      (println message))))
```

The asserting `read` and `read-file` helpers use the same formatted diagnostic.
Default reader limits also apply to the original one-argument APIs:

| `Read-Options` field | Default | Meaning |
| --- | --- | --- |
| `max-input-bytes` | 8,388,608 | Entire input, including whitespace and comments. |
| `max-depth` | 128 | Maximum value depth; the root is depth 1 and each contained value adds one. Tagged payloads add depth too. |
| `max-collection-size` | 65,536 | Forms in each list/vector/set, or key/value pairs in each map. Set repetitions count before deduplication. |
| `max-token-bytes` | 1,048,576 | Raw bytes in an atom, string body, or tag name. String escapes count as written; surrounding string quotes and a tag's leading `#` are excluded. Symbolic floats include both `#` bytes. |
| `allow-tags?` | true | Allow inert tagged literals. Disabling tags still permits sets and symbolic floats. |

Limits are inclusive and non-negative. Zero permits no bytes, value depth,
members, or token bytes respectively; empty collections still meet a size
limit of zero. Negative limits return a structured error. There is no special
unlimited sentinel.

Use a `*-with` variant to set limits for a particular boundary:

```clojure
(let [options (edn.Read-Options
                :max-input-bytes 65536
                :max-depth 16
                :max-collection-size 256
                :max-token-bytes 4096
                :allow-tags? false)
      [value error ok] (edn.try-read-with source options)]
  ...)
```

`read-with`, `try-read-file-with`, and `read-file-with` accept the same options
as their final argument. Oversized input is rejected before parsing, with
offset zero. File readers check the file size before reading, then enforce
the input limit while reading in chunks, including when a file grows or has
no known size. File I/O and preflight size errors have no source excerpt.

## Typed Boundaries

Decode at a boundary when native code should own the resulting shape:

```clojure
(let [[settings error ok] (data.decode Settings message)]
  (if ok
    (start settings)
    (report error)))
```

Use `data.validate` when code should keep operating on the original Data after
checking the same native shape. Validation does not construct the native
target.

Both operations return a `data.Decode-Error` on failure. Use
`data.format-decode-error` for a caller-owned diagnostic string:

```clojure
(let [[settings error ok] (data.decode Settings message [:settings])]
  (if ok
    (start settings)
    (let [diagnostic (data.format-decode-error error) :defer]
      (println diagnostic))))
```

A nested error reads, for example,
`at [:settings :users 1 :age]: expected :int, got :string`. Invalid enum
keywords name the expected enum and offending value. The formatter does not
retain its input or change the error; its returned string owns its text.

Struct fields with `:default` are optional: absence evaluates the declared
default, while present nil is validated as nil. Fields without defaults must
match their native shape; an unconstrained `Data` field also accepts nil from
a missing key. Unknown map keys are ignored by these default operations. Decoding and validation
report the first incompatible field or array element in declaration/traversal
order. Numeric scalar fields use native casts by default.

Use `data.decode-strict` or `data.validate-strict` with the same arguments to
reject unknown keys recursively in native struct maps. For example:

```clojure
(data.decode-strict Settings message [:settings])
```

An unknown key sets `error.unknown-key?` and appends the key to the error path:
`at [:settings :users 1 :typo]: unknown field :typo`. Keys must match declared
field keywords; a string with the same spelling is an unknown key. The check
visits the map's insertion order before decoding that struct's fields. Nested
structs and typed arrays use the same policy. Unconstrained `Data` fields keep
their contents open, and declared defaults retain their ordinary behavior.

Native strings and supported dynamic arrays are owned by a successful decoded
result, with normal deterministic cleanup. The error path also owns its Data
references and can outlive the input. See the
[typed decoding guide](language.md#decoding-data-into-native-structs) for nested
structs, enums, collections, and defaulted fields.

### Checked integers

Append `:integers :checked` to `data.validate` or `data.decode` when
a native integer must represent the original value exactly. Both strict
variants accept the same option. Place the optional path before the
literal pair. The option applies to this call, including nested records
and dynamic arrays.

```clojure
(import data "kvist:data")

(defstruct Sample [level: u8])
(defstruct Batch [samples: [dynamic]Sample])

(defn main []
  (let [source: Data {:samples [{:level 256}]}
        [issue valid?] (data.validate Batch source [:input] :integers :checked)
        [batch err ok?] (data.decode-strict Batch source [:input] :integers :checked)]
    (assert (not (or valid? ok?)))
    (assert (data.integer-range-error? err))
    (assert (data.equal? issue.path err.path))
    (let [text (data.format-decode-error err) :defer]
      (println text))))
```

This prints `at [:input :samples 0 :level]: 256 outside u8`. The error
retains the original signed integer as `err.actual-value` and the target
name as `err.expected-type`. Both kinds are `.Int`. Use
`data.integer-range-error?` to distinguish this failure from a wrong
kind, an unknown key or an invalid enum. The predicate checks the fields
and the range, so a copy or an equivalent manually constructed error gives
the same result. The seven-field `data.Decode-Error` constructor is unchanged.

Strict mode controls unknown keys independently. Without the option,
even `data.decode-strict` converts `256` to `0` and `-1` to `255` for
a `u8` field. With the option, each present integer is checked immediately
after its kind, before constructing the native result. The first failure
wins in the usual traversal order. Missing defaulted fields still use
their defaults.

Supported integer targets are `int`, `i8`, `i16`, `i32`, `i64`, `u8`,
`u16`, `u32` and `u64`. Native `int` uses the target width. Data integers
are signed 64-bit, so every one fits `i64` and only nonnegative values
fit `u64`. The option leaves floats, unrestricted Data fields and narrower
application rules such as valid port numbers to their existing checks.
The [reader tests](../experiments/data-integer-ranges/generated/README.md)
exercise both policies in one package and on a 32-bit target.

The [Vev consumer fixture](../benchmarks/data_consumers.kvist) demonstrates
strict decoding of Datalog return maps into `Contact-Summary` immediately at
the boundary, including an unknown-key diagnostic at `[:contacts 0 :compnay]`.

## Lookup shorthand

Keywords and Data maps are directly callable:

```clojure
(:owner matter)
(:owner matter :unknown)
(matter :owner)
(matter :owner :unknown)
```

These forms lower to borrowed map lookup. They do not introduce a universal
runtime function interface. The target must be map or nil Data, and the
optional fallback is returned only when the key is absent; a present Data nil
is preserved.

Use `get` when generic indexed/map access is clearer. Keyword invocation is
normally the most readable choice for map-shaped application data. Use
`data.lookup` when code needs the value and its presence in one map scan:

```clojure
(let [[address present?] (data.lookup contact :address)]
  (if present?
    (handle-address address)
    (handle-missing-address)))
```

This distinguishes an absent key from a present Data nil without a separate
`contains?` call.

Data-heavy files may refer selected eager helpers:

```clojure
(import "kvist:data" :refer [map filter remove reduce group-by])
```

Core already supplies unqualified statically dispatched `get`, `count`,
`empty?`, `contains?`, `assoc`, `update`, `dissoc`, and `dissoc-in`. Keep the
`data.` and `arr.` prefixes in files that mix Data with native arrays so their
different representation and ownership contracts remain visible.

## Sequential Data

Sequential collection functions accept nil, list, vector, and set Data. Maps
use explicit map operations. Strings use string operations rather than an
implicit character sequence.

Accessors borrow from the input:

```clojure
(data.first values)
(data.second values)
(data.last values)
(data.peek stack)
(data.nth values 4)
```

`first`, `second`, `last`, `peek`, and `nth` return nil Data when the requested
item is absent. `peek` reads the front of a list and the back of a vector.
`pop` preserves list/vector stack behavior and rejects empty inputs.

Selection operations return owned vector Data:

```clojure
(data.rest values)
(data.take 10 values)
(data.drop 10 values)
(data.take-while active? values)
(data.drop-while active? values)
(data.take-nth 3 values)
(data.split-at 10 values)
(data.partition 3 values)
(data.partition-all 3 values)
(data.partition-by owner-id values)
(data.interleave ids titles)
```

Set traversal follows deterministic backing order, but set equality remains
order independent. Do not give backing order application meaning.

`split-at` returns two owned vectors. Partition functions return a vector of
owned vector groups. `partition` omits a short final group while
`partition-all` includes it. `interleave` stops at the shorter input.

## Eager transformations

Transform callbacks receive borrowed items and have statically checked types:

```clojure
(defn summarize [matter: Data] -> Data
  {:id (get matter :id)
   :title (get matter :title)})

(data.map summarize matters)
(data.map-indexed label-by-index matters)
(data.filter visible? matters)
(data.remove archived? matters)
(data.keep optional-summary matters)
(data.mapcat child-matters matters)
```

`keep` drops Data nil and keeps every other value, including boolean false.
There is no ambient truthiness conversion.

Results are complete immutable values, normally vectors. `concat`, `reverse`,
`interpose`, `distinct`, and `distinct-by` follow the same eager rule.
`sort-by` accepts a native ordered callback key and computes it once per item;
`sort-with` accepts an explicit Data comparator.

Bulk functions append retained items to an internal native buffer and freeze
that buffer into one immutable node. They do not build flat vectors with
repeated immutable `conj`.

## Reduction and search

Reduction always has an explicit initial value:

```clojure
(data.reduce
  (fn [total: i64, matter: Data] -> i64
    (if (= (get matter :status) :done)
      total
      (+ total 1)))
  (i64 0)
  matters)
```

The explicit init fixes the accumulator type and defines the empty result.
There is no zero-argument or one-item reducer protocol.

Predicates return native `bool`:

```clojure
(data.some? urgent? matters)
(data.every? valid? matters)
(data.not-any? archived? matters)
```

`some?` returns a boolean. Use `data.find` when the matching item is needed:

```clojure
(let [[matter ok] (data.find urgent? matters)]
  ...)
```

`find` and `find-indexed` include a presence flag. The
[selection functions](packages.md#selecting-by-a-key) `data.min-by` and
`data.max-by` return an item and an `ok` flag. The selected Data reference
can outlive the source. A string borrowed from the item still needs that
item to remain alive.

## Maps and entries

Map functions traverse key/value backing directly where possible:

```clojure
(data.select-keys message [:id :status])
(data.merge defaults overrides)
(data.merge-with combine-count defaults overrides)
(data.update-keys canonical-key message)
(data.update-vals normalize-value message)
(data.filter-entries public-entry? message)
(data.reduce-kv add-entry init message)
```

`data.group-by`, `data.index-by`, `data.frequencies`, and `data.count-by`
return immutable map Data. Group values are vectors and preserve input order.

Use `data.entries` when entry vectors are the desired data representation.
`data.map-entries` passes key and value separately to avoid allocating input
entry vectors; its callback returns one `[key value]` Data value.

`data.keys` and `data.vals` return vector Data, so they remain composable:

```clojure
(->> (data.vals message)
     (data.filter valid?)
     (data.map normalize))
```

Use [`for`](language.md#for) to visit items directly. The item comes first
and the optional zero-based index comes second. An empty or absent list
of rows takes zero iterations.

```clojure
(let [doc (edn.read "{:rows [10 20 30]}")]
  (for [row i (:rows doc)]
    (println i (data.int row))))
```

## Destructuring and structural matching

Data maps and sequential values support nested `let` destructuring with
`:keys`, `:strs`, `:syms`, `:or`, `:as`, and sequential rest bindings:

```clojure
(let [{:keys [name roles]
       :or {roles []}
       :as contact}
      value
      [primary & remaining] roles]
  ...)
```

Use `match` for exhaustive structural dispatch:

```clojure
(match message
  {:op :query :query query}
  (run-query query)

  (kind :vector [head & tail])
  (handle-sequence head tail)

  :else
  (unknown-message message))
```

Captured values remain Data and are ownership-managed. See the
[language reference](language.md#match) and
[pattern example](../examples/data_patterns.kvist) for the complete contract.

## Paths

Nested operations use list or vector Data paths:

```clojure
(data.get-in message [:request :credentials])
(data.assoc-in message [:request :attempts] 1)
(data.update-in message [:request :status] next-status)
(data.dissoc-in message [:request :credentials])
```

These functions declare the path parameter as `Data`, so the ordinary vector
literal constructs a `Data` vector.
`get-in` accepts an empty path and borrows the input. `assoc-in` and
`update-in` require a non-empty path. Missing or nil intermediate map values
become maps. `dissoc-in` preserves empty parents.

## Ownership

The practical rules are:

- element access and successful search borrow from their input;
- collection transformations return owned Data;
- a result node retains every child it stores;
- static quoted Data is immortal, so retain/release are no-ops;
- ordinary bindings, assignment, arguments, and returns are compiler managed;
- native containers containing Data require an explicit ownership contract.

Every call to a Kvist procedure returning `Data` supplies one caller-owned
reference, including calls through `fn` parameters, global and local procedure
aliases, indexed procedure values, and procedure-valued struct fields. The same convention applies to structs
containing Data and to each Data-bearing result of a multiple-result call.
Returning a borrowed input retains it at the procedure boundary; returning an
owned result transfers its reference. Callers receive ordinary automatic
cleanup without adding another retain, including for ignored results and when
a separate success flag is false. Native callback results still require their
own ownership contract.

A borrowed Data parameter remains usable by the caller after the call, even
when the procedure explicitly returns that parameter. Sharing its payload in
the result does not consume the caller's reference. Generic procedures whose
type arguments contain Data use concrete managed lifecycles for local copies,
accumulator replacement and returns. Temporary arguments are also released
when a result is ignored, in expression branches, and on each condition
evaluation; boolean short-circuit evaluation is preserved.

Use the native-array escape hatch only when an API requires concrete storage:

```clojure
(let [items (data.to-owned-array values) :defer-with data.delete-owned-array!]
  (call-native items[:]))
```

`to-owned-array`, `keys-owned-array`, and `vals-owned-array` retain every Data
element. `delete-owned-array!` releases those references and deletes the native
storage. A plain `delete` is insufficient for these arrays.

Owned and borrowed callback results are both safe. Eager builders retain the
value they accept, while compiler-managed callback temporaries release exactly
once. Fused transforms similarly clean Data intermediates that a later filter
rejects.

### Reusing a Data buffer

A dynamic array created with `(make [dynamic]Data width)` owns its
slots. A zeroed fixed array needs explicit slot cleanup when you store
owned Data references in it. Use `data.clear-slots!` to release those
references and reset the slots to nil. The caller keeps the storage.

```clojure
(let [buffer (zero [2]Data) scratch (slice buffer 0)]
  (defer (data.clear-slots! scratch))
  (set! buffer[0] (data.from-string "first"))
  (data.clear-slots! scratch[:1])
  (set! buffer[0] (data.from-string "second")))
```

Clear the entire owned buffer when finished. A short final batch can
leave older items in the remaining slots. Clearing an already empty
slot is safe. Use `data.retain` when storing a reference that the
caller also needs to keep. Only pass writable storage whose slots own
their references. Never clear a borrowed view into immutable Data.

## Fused transforms

When several reports need the same selection, name the rule once.
Here the full report and a ten-item preview both exclude archived
records and deduplicate summaries by their identifier.

```clojure
(def visible-summaries
  (comp (filter visible?)
        (remove archived?)
        (map matter-summary)
        (distinct-by summary-id)))

(into Data visible-summaries matters)
(into Data (comp visible-summaries (take 10)) matters)
```

Each call starts with its own set of identifiers. The preview stops
after ten distinct summaries. A list, vector, set, or nil Data value
is a direct transform source. `into Data` collects into one vector
builder and freezes once.

For a different question, such as how many records pass just the first
filter, use a single step inline.

```clojure
(transduce (filter visible?) count-visible (i64 0) matters)
```

Sorting still materializes because ordering requires all selected items.
Fused `mapcat` accepts callbacks returning nil, list, vector, or set Data and
traverses each callback result directly while keeping owned intermediates
scoped correctly. Data pipelines also support `(distinct)` and
`(distinct-by f)` without materializing an intermediate collection.

## Inspection and readable printing

`data.kind` returns the native `Data-Kind` enum. `data.kind-keyword` returns a
Data keyword, and `data.describe` builds a shallow, immutable description:

```clojure
(data.describe {:id 7 :status :open})
;; => {:kind :map :count 2 :keys [:id :status]}
```

Descriptions intentionally omit backing nodes and reference counts.

Use the EDN package for readable output:

```clojure
(import edn "kvist:edn")

(edn.prn value)
(edn.pprint value)

(let [text (edn.pr-str value) :defer
      formatted (edn.pretty value) :defer]
  ...)
```

`pr-str` is an alias for canonical `edn.write`. `pr` and `prn` write canonical
one-line EDN. `pretty`, `pretty-with`, `pprint`, and
`pprint-with` provide multiline rendering. Plain native `println` remains an
Odin-level structural debug print and can expose Data backing details.

## Other Construction

`data.vec`, `data.list`, and `data.set` convert sequential Data. `data.into`
adds a sequential source to an existing list, vector, set, or map Data. Use
`data.tagged` for tagged values; the EDN reader also accepts tagged literals
such as `#app/id 42`.

Low-level native boundaries use `list-from-array`, `vector-from-array`,
`set-from-array`, and `map-from-alternating`. Application code rarely needs
them. `map-from-owned-unique!` is the ownership-transfer variant for parsers
and builders that already hold a retained alternating buffer and have already
validated key uniqueness.

## Rules To Remember

- Data `map`, `filter`, and friends are eager, not lazy.
- Keyword/map invocation is compiler-lowered lookup, not a universal `IFn`.
- Maps do not implicitly become sequences of entries.
- Predicates return native booleans; Data has no general truthiness.
- `some?` returns bool; `find` returns an item and `ok`.
- `reduce` always takes an init value.
- `rest`, `take`, and `drop` return vector Data.
- `contains?` is map/set membership. Use `data.includes?` for sequential value
  membership.
- Data paths are list/vector Data, not arbitrary seqable values.
- Immediate collection backing is flat; immutable updates share nested
  subtrees but copy the changed immediate collection.
- Deterministic reference counting replaces garbage collection.

More examples:

- [Data from runtime values](../examples/data/contextual-data.kvist) - runtime
  values inside Data literals
- [EDN configuration](../examples/data/edn-config.kvist) - reading Data from
  text
- [message pipeline](../examples/data/message-pipeline.kvist) - nested lookup,
  transformation, grouping, and updates
