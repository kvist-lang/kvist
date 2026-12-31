package kvist

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

// User protocols and the core library share one static specializer.
// The no-core comparison build omits both. Wider contracts remain opt-in.
EXPERIMENTAL_EXTENSIONS :: #config(KVIST_EXPERIMENTAL_EXTENSIONS, false)
CORE_COLLECTIONS :: EXPERIMENTAL_EXTENSIONS || #config(KVIST_CORE_COLLECTIONS, true)
STATIC_PROTOCOLS :: CORE_COLLECTIONS
STANDARD_PROTOCOLS :: STATIC_PROTOCOLS && !EXPERIMENTAL_EXTENSIONS

extension_required :: proc(top: CST_Top_Form, name: string) -> Compile_Error {
    return extension_error(top, fmt.tprintf(
        "%s requires a compiler built with -define:KVIST_EXPERIMENTAL_EXTENSIONS=true", name,
    ))
}

// Only the installed core may use internal operation declarations in a
// standard build. Compare resolved directories, never package names, aliases
// or a generated symbol prefix. Resolve at most once per parse.
core_protocol_source :: proc(path: string, library: ^string) -> bool {
    return installed_package_source(path, library, "kvist:coll")
}

installed_package_source :: proc(path: string, library: ^string, package_name: string) -> bool {
    if path == "" { return false }
    if library^ == "" {
        library^ = installed_source_directory(path, package_name)
        if library^ == "" { return false }
    }
    source_dir, _, ok := source_package_dir(path)
    defer delete(source_dir)
    return ok && source_dir == library^
}

// A protocol registration in the struct's own package travels with the
// type. Index fully resolved names before filtering, so declaration order
// and the first alias used to load a dependency cannot change adoption.
extension_receiver_owners :: proc(forms: []CST_Top_Form) -> map[string]string {
    owners := make(map[string]string)
    for top in forms {
        head := decl_head_name(top.form)
        if head != "defstruct" && head != "defstruct-" { continue }
        items := top.form.items
        if len(items) > 1 && items[1].kind == .Symbol {
            owners[items[1].text] = top.source_path
        }
    }
    return owners
}

// Separate adapter packages and plain overload extensions still need
// an explicit application import. Compare resolved packages, never aliases.
extension_visible :: proc(top: CST_Top_Form, imports: []string, owners: map[string]string) -> bool {
    dir, _, ok := source_package_dir(top.source_path)
    if !ok { return false }
    items := top.form.items
    if decl_head_name(top.form) == "experimental-extend-protocol" && len(items) >= 3 && items[2].kind == .Symbol {
        if path, declared := owners[items[2].text]; declared {
            owner, _, found := source_package_dir(path)
            defer delete(owner)
            if found && dir == owner { return true }
        }
    }
    for path in imports {
        if strings.has_suffix(path, ".kvist") {
            file, err := os.get_absolute_path(path, context.allocator)
            actual, actual_err := os.get_absolute_path(top.source_path, context.allocator)
            if err == nil && actual_err == nil && file == actual { return true }
        } else if imported, _, resolved := source_package_dir(path); resolved && imported == dir {
            return true
        }
    }
    return false
}

extension_error :: proc(top: CST_Top_Form, message: string) -> Compile_Error {
    return {message = message, span = top.form.span, source_path = top.source_path, source_file = top.source_file}
}

// Diagnostic names omit generated import-chain prefixes. Resolution always
// uses the full qualified name.
extension_display_name :: proc(name: string) -> string {
    if sep := strings.last_index(name, "__"); sep >= 0 { return name[sep+2:] }
    return name
}

extension_location :: proc(top: CST_Top_Form) -> string {
    line, col, _, _ := source_position(top.source_file, top.form.span.start)
    return fmt.tprintf("%s:%d:%d", top.source_path, line, col)
}

// A protocol adapter can reuse the receiver's own exported procedures and
// iterators. Imports resolve their names before linking. Plain extensions
// still require a local implementation, as do adapters of opaque Odin types.
extension_implementation_allowed :: proc(top: CST_Top_Form, path: string, receiver: ^AST_Decl) -> bool {
    dir, _, known := source_package_dir(path)
    if !known { return false }
    if adapter, _, ok := source_package_dir(top.source_path); ok && dir == adapter { return true }
    if receiver == nil || decl_head_name(top.form) != "experimental-extend-protocol" { return false }
    owner, _, ok := source_package_dir(receiver.source_path)
    return ok && dir == owner
}

// Resolve after parsing so neither a forward declaration nor import order
// determines the winner. Plain overloads retain their last-argument receiver.
link_extensions :: proc(decls: []AST_Decl, registrations: []CST_Top_Form) -> (Compile_Error, bool) {
    if len(registrations) == 0 { return {}, true }
    slice.sort_by(registrations, proc(a, b: CST_Top_Form) -> bool {
        if a.source_path != b.source_path { return a.source_path < b.source_path }
        return a.form.span.start < b.form.span.start
    })
    groups := make(map[string]^Const_Decl)
    procs := make(map[string]^AST_Decl)
    structs := make(map[string]^AST_Decl)
    defer delete(structs)
    callable := ""
    seen := make(map[string]int)
    defer delete(groups)
    defer delete(procs)
    defer delete(seen)
    for &decl in decls {
        if decl.kind == .Const && decl.const_decl.callable_protocol { callable = decl.const_decl.name }
        if decl.kind == .Const && decl.const_decl.is_overload { groups[decl.const_decl.name] = &decl.const_decl }
        if decl.kind == .Proc { procs[decl.proc_decl.name] = &decl }
        if decl.kind == .Struct { structs[decl.struct_decl.name] = &decl }
    }
    expanded: [dynamic]CST_Top_Form
    defer delete(expanded)
    // Record each complete adoption independently of the operation targets.
    // A third block must not be able to repeat either of two sharing protocols.
    Adoption :: struct {protocol, receiver: string}
    adoptions := make(map[Adoption]int)
    defer delete(adoptions)
    for top, i in registrations {
        if decl_head_name(top.form) == "experimental-extend-protocol" {
            if callable != "" && len(top.form.items) >= 3 && map_name(top.form.items[1].text) == callable {
                if issue := link_callable(top, structs, procs); issue.message != "" { return issue, false }
            } else if err, ok := expand_protocol_registration(top, decls, groups, procs, structs, &expanded); !ok {
                return err, false
            }
            key := Adoption{map_name(top.form.items[1].text), map_name(top.form.items[2].text)}
            if previous, duplicate := adoptions[key]; duplicate {
                return extension_error(top, fmt.tprintf(
                    "duplicate adoption of %s for %s at %s and %s",
                    extension_display_name(key.protocol), extension_display_name(key.receiver),
                    extension_location(registrations[previous]), extension_location(top),
                )), false
            }
            adoptions[key] = i
        } else {
            append(&expanded, top)
        }
    }
    for top, i in expanded {
        items := top.form.items
        if len(items) != 3 || items[1].kind != .Symbol || items[2].kind != .Symbol {
            return extension_error(top, "experimental-extend expects an overload and an implementation"), false
        }
        op, name := map_name(items[1].text), map_name(items[2].text)
        group, impl := groups[op], procs[name]
        if group == nil || impl == nil {
            return extension_error(top, "extension requires a known overload and a named procedure"), false
        }
        params := impl.proc_decl.params
        n := len(params)
        index := n-1
        if group.operation != nil {
            if n != len(group.operation.params) { return extension_error(top, "extension arity does not match the operation"), false }
            index = group.operation.receiver_index
        }
        named := group.operation != nil && len(group.operation.named_results) > 0
        if n == 0 || params[index].has_default || (!named && impl.proc_decl.returns.kind != .Single) {
            return extension_error(top, "extension requires a receiver, fixed arity and a single result"), false
        }
        receiver := params[index].ty
        qualified_odin := strings.contains(receiver, ".") && !strings.contains_any(receiver, "$[]()^ ")
        when STANDARD_PROTOCOLS {
            if group.operation == nil || structs[receiver] == nil {
                return extension_error(top, "standard Kvist requires a protocol and a concrete Kvist struct receiver"), false
            }
        }
        if structs[receiver] == nil && !qualified_odin {
            return extension_error(top, "extension receiver must be a named struct or a qualified Odin type"), false
        }
        if !extension_implementation_allowed(top, impl.source_path, structs[receiver]) {
            if decl_head_name(top.form) == "experimental-extend-protocol" {
                return extension_error(top, "protocol implementation must belong to the adapter or receiver package"), false
            }
            return extension_error(top, "the adapter must define its implementation"), false
        }
        compatible := group.operation != nil
        for member in group.overload_members {
            base := procs[member]
            if base == nil { return extension_error(top, "cannot check an opaque overload member"), false }
            if !proc_accepts_positional_arg_count(&base.proc_decl, n) { continue }
            compatible = true
            original := base.proc_decl.params[index].ty
            candidates := proc_decl_generic_candidates(&base.proc_decl)
            defer delete(candidates)
            if original == receiver || strings.has_prefix(original, "$") || generic_param_in_slice(candidates[:], original) {
                return extension_error(top, fmt.tprintf("extension overlaps existing member %s for %s", member, receiver)), false
            }
        }
        if !compatible { return extension_error(top, "extension arity does not match the operation"), false }
        key := fmt.tprintf("%s/%d/%s", op, n, receiver)
        if previous, duplicate := seen[key]; duplicate {
            first := expanded[previous]
            // Both blocks passed completeness and ownership checks. Only
            // the same resolved procedure may supply their shared operation.
            if decl_head_name(first.form) == "experimental-extend-protocol" &&
               decl_head_name(top.form) == "experimental-extend-protocol" &&
               procs[map_name(first.form.items[2].text)] == impl {
                continue
            }
            return extension_error(top, fmt.tprintf(
                "conflicting implementations of %s for %s at %s and %s",
                extension_display_name(items[1].text), extension_display_name(receiver),
                extension_location(first), extension_location(top),
            )), false
        }
        seen[key] = i
        append(&group.extension_members, name)
    }
    return {}, true
}

extension_for_type :: proc(e: ^Emitter, group: ^Const_Decl, receiver: string, arity: int) -> ^Proc_Decl {
    for name in group.extension_members {
        decl, ok := find_proc_decl(e, name)
        if ok && len(decl.params) == arity && decl.params[arity-1].ty == receiver { return decl }
    }
    return nil
}

emit_implementation :: proc(e: ^Emitter, form: CST_Form) -> (string, Compile_Error, bool) {
    items := form.items
    // A local witness avoids evaluating a side-effecting expression twice.
    if len(items) != 3 || items[1].kind != .Symbol || items[2].kind != .Symbol {
        return "", Compile_Error{message = "experimental-implementation expects an operation and a local binding", span = form.span}, false
    }
    operation := items[1].text
    ty, known := lookup_local_type(e, map_name(items[2].text))
    if !known {
        return "", Compile_Error{message = "expected a known overload and a statically typed local", span = form.span}, false
    }
    return extension_implementation(e, operation, ty, form.span)
}

extension_implementation :: proc(e: ^Emitter, operation, ty: string, span: Span) -> (string, Compile_Error, bool) {
    for requirement in e.extension_requirements {
        if requirement.operation == operation && requirement.receiver == extension_type_name(ty) {
            return requirement.param, {}, true
        }
    }
    group, found := find_overload_decl(e, map_name(operation))
    if !found { return "", Compile_Error{message = "expected a known overload", span = span}, false }
    if member := extension_for_type(e, group, ty, 1); member != nil {
        if e.call_inspection != nil { inspect_call_use(e, span, "implementation", member.name, operation) }
        return member.name, {}, true
    }
    selected := ""
    for name in group.overload_members {
        if decl, ok := find_proc_decl(e, name); ok && len(decl.params) == 1 && decl.params[0].ty == ty {
            if selected != "" {
                return "", Compile_Error{message = "ambiguous unary overload implementation", span = span}, false
            }
            selected = name
        }
    }
    if selected != "" {
        if e.call_inspection != nil { inspect_call_use(e, span, "implementation", selected, operation) }
        return selected, {}, true
    }
    return "", Compile_Error{
        message = fmt.tprintf("no implementation of %s for %s in directly imported adapters",
                              extension_display_name(operation), extension_display_name(ty)),
        span = span,
    }, false
}

// Only for diagnostics. These registrations never become candidates,
// activate an iterator or take part in protocol completeness checks.
Indirect_Adapter :: struct {
    protocol, receiver, path: string,
}

note_indirect_adapters :: proc(decls: []AST_Decl, indirect: []CST_Top_Form) {
    constants := make(map[string]^Const_Decl)
    defer delete(constants)
    for &decl in decls {
        if decl.kind == .Const { constants[decl.const_decl.name] = &decl.const_decl }
    }
    for top in indirect {
        items := top.form.items
        if len(items) < 4 || items[1].kind != .Symbol || items[2].kind != .Symbol { continue }
        name := map_name(items[1].text)
        protocol := constants[name]
        if protocol == nil || decl_head_name(protocol.value) != "experimental-protocol" { continue }
        hint := Indirect_Adapter{name, map_name(items[2].text), top.source_path}
        for member in protocol.value.items[protocol_member_start(protocol.value):] {
            group := constants[map_name(member.text)]
            if group == nil || group.operation == nil { continue }
            append(&group.operation.indirect_adapters, hint)
        }
    }
}

adapter_import_hint :: proc(op: ^Operation_Contract, ty, message: string, protocol := "") -> string {
    if op == nil { return message }
    for hint in op.indirect_adapters {
        if hint.receiver != ty || (protocol != "" && hint.protocol != protocol) { continue }
        return fmt.tprintf("%s. Import the adapter package directly in the entry package to enable %s from %s",
                           message, extension_display_name(hint.protocol), hint.path)
    }
    return message
}
