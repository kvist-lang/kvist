package kvist

import "base:runtime"
import "core:fmt"
import "core:strings"

// Lowering keeps non-local exits explicit until the construct that owns them
// consumes them. A loop consumes break/continue; each lexical resource scope
// wraps every remaining exit in its own cleanup boundary.
Ownership_IR_Exit :: struct {
    kind:        Ownership_IR_Exit_Kind,
    source:      Ownership_IR_Exit_Source,
    block:       int,
    span:        Span,
    source_form: CST_Form,
}

Ownership_IR_Flow :: struct {
    exits: [dynamic]Ownership_IR_Exit,
}

// Cleanup behavior is semantic data. In particular, an owned union result is
// not a call to a magic cleanup function: it needs a partial switch over the
// returned variant. Keep that distinction explicit instead of encoding it in
// cleanup_head.
Ownership_IR_Shadow_Cleanup_Kind :: enum {
    None,
    Call,
    Value,
    Owned_Union_Result,
}

Ownership_IR_Owner_Group_Binding :: struct {
    name:        string,
    owner_group: int,
    span:        Span,
}

Ownership_IR_Projection :: struct {
    owner_group: int,
    path:        string,
}

Ownership_IR_Shadow_Place :: struct {
    place:                    int,
    name:                     string,
    ty:                       string,
    projection:               Ownership_IR_Projection,
    aggregate_cleanup_unsupported: bool,
    aggregate_cleanup_reassign_only: bool,
    aggregate_return_transfers_owner: bool,
    native_slice_source: bool,
    cleanup_kind:             Ownership_IR_Shadow_Cleanup_Kind,
    cleanup_head:             string,
    cleanup_form:             CST_Form,
    cleanup_result_index:     int,
    cleanup_result_count:     int,
    activation:               Ownership_Activation,
    activation_index:         int,
    scope_exits:              [dynamic]Ownership_IR_Exit,
    contract_cleanup:         Ownership_IR_Cleanup_Need,
    cleanup_skip_reason:      Ownership_IR_Cleanup_Skip_Reason,
    cleanup_scheduled:        bool,
    diagnose_use_after_transfer: bool,
    diagnose_unreleased:      bool,
    diagnose_discarded_result: bool,
    discard_supports_scoped_cleanup: bool,
    transient:                bool,
    borrowed_provenance:      bool,
    external_owner:           bool,
    local_array_storage:      bool,
    borrowed_text_field:      bool,
    automatic_cleanup:        Ownership_IR_Automatic_Cleanup,
    direct_imported_contract: bool,
    span:                     Span,
}

Ownership_IR_Shadow_Proc :: struct {
    name:                  string,
    return_count:          int,
    graph:                 Ownership_IR_Proc,
    places:                [dynamic]Ownership_IR_Shadow_Place,
    owner_group_count:     int,
    owner_group_bindings:  [dynamic]Ownership_IR_Owner_Group_Binding,
    diagnostic_candidates: [dynamic]Ownership_IR_Diagnostic_Fact,
}

ownership_ir_place_cleanup_matches_call :: proc(
    place: Ownership_IR_Shadow_Place,
    head: string,
) -> bool {
    #partial switch place.cleanup_kind {
    case .Call:
        return place.cleanup_head == head
    case .Value:
        return head == "delete"
    case .Owned_Union_Result, .None:
        return false
    }
    return false
}

Ownership_IR_Shadow_Stats :: struct {
    procedures:  int,
    places:      int,
    actions:     int,
    always:      int,
    conditional: int,
    matches:     int,
    mismatches:  int,
    invalid:     int,
}

Ownership_IR_Name_Binding :: struct {
    name:  string,
    place: int,
}

Ownership_IR_Active_Place :: struct {
    place:      int,
    owner_flag: string,
}

Ownership_IR_Lowering :: struct {
    decl: ^Proc_Decl,
    unscanned_body: []CST_Form,
    exposed_addresses: map[string]bool,
    inspection: ^Inspected_Local_Flow,
    emitter: ^Emitter,
    result:  Ownership_IR_Shadow_Proc,
    names:   [dynamic]Ownership_IR_Name_Binding,
    borrows: [dynamic]Ownership_IR_Name_Binding,
    borrow_fields: map[int][dynamic]Ownership_IR_Name_Binding,
    borrow_elements: map[int]int,
    active_owner_group_bindings: [dynamic]int,
    deferred_slice_scope: []Binding,
    current_scope_places: ^[dynamic]int,
}

ownership_ir_shadow_proc_delete :: proc(result: ^Ownership_IR_Shadow_Proc) {
    delete(result.name)
    ownership_ir_proc_delete(&result.graph)
    for &place in result.places {
        delete(place.name)
        delete(place.ty)
        delete(place.projection.path)
        delete(place.cleanup_head)
        delete(place.scope_exits)
    }
    delete(result.places)
    for &binding in result.owner_group_bindings {
        delete(binding.name)
    }
    delete(result.owner_group_bindings)
    for &diagnostic in result.diagnostic_candidates {
        delete(diagnostic.subject)
    }
    delete(result.diagnostic_candidates)
    result^ = {}
}

ownership_ir_flow_delete :: proc(flow: ^Ownership_IR_Flow) {
    delete(flow.exits)
    flow^ = {}
}

ownership_ir_flow_single :: proc(
    block: int,
    kind := Ownership_IR_Exit_Kind.Fallthrough,
    span := Span{},
    source_form := CST_Form{},
    source := Ownership_IR_Exit_Source.Synthetic,
) -> Ownership_IR_Flow {
    result := Ownership_IR_Flow{}
    append(&result.exits, Ownership_IR_Exit{
        kind = kind,
        source = source,
        block = block,
        span = span,
        source_form = source_form,
    })
    return result
}

ownership_ir_tail_flow :: proc(
    block: int,
    form: CST_Form,
    can_transfer: bool,
) -> Ownership_IR_Flow {
    if !can_transfer {
        return ownership_ir_flow_single(block)
    }
    return ownership_ir_flow_single(
        block,
        .Return,
        form.span,
        form,
        .Tail,
    )
}

ownership_ir_flow_append :: proc(
    flow: ^Ownership_IR_Flow,
    exit: Ownership_IR_Exit,
) {
    append(&flow.exits, exit)
}

ownership_ir_lowering_delete :: proc(lowering: ^Ownership_IR_Lowering) {
    for &binding in lowering.names {
        delete(binding.name)
    }
    delete(lowering.names)
    for &binding in lowering.borrows {
        delete(binding.name)
    }
    delete(lowering.borrows)
    for _, fields in lowering.borrow_fields { delete(fields) }
    delete(lowering.borrow_fields)
    delete(lowering.borrow_elements)
    delete(lowering.active_owner_group_bindings)
    for name in lowering.exposed_addresses { delete(name) }
    delete(lowering.exposed_addresses)
}

ownership_ir_lookup_name :: proc(
    lowering: ^Ownership_IR_Lowering,
    raw_name: string,
) -> (int, bool) {
    name := map_name(raw_name)
    defer delete(name)
    for index := len(lowering.names) - 1; index >= 0; index -= 1 {
        if lowering.names[index].name == name {
            return lowering.names[index].place, true
        }
    }
    return -1, false
}

ownership_ir_lookup_borrow_name :: proc(
    lowering: ^Ownership_IR_Lowering,
    raw_name: string,
) -> (int, bool) {
    name := map_value_path(raw_name)
    defer delete(name)
    root := name
    dot := strings.index_byte(name, '.')
    if dot > 0 { root = name[:dot] }
    for index := len(lowering.borrows)-1; index >= 0; index -= 1 {
        binding := lowering.borrows[index]
        if binding.name != root { continue }
        if dot <= 0 { return binding.place, true }
        // Resolve the root first. An inner binding hides all outer fields.
        return ownership_ir_borrow_field(lowering, binding.place, name[dot+1:])
    }
    return -1, false
}

ownership_ir_lower_borrow_use :: proc(
    lowering: ^Ownership_IR_Lowering,
    raw_name: string,
    block: int,
    span: Span,
) {
    if borrower, found := ownership_ir_lookup_borrow_name(
        lowering,
        raw_name,
    ); found {
        _ = ownership_ir_add_event(
            &lowering.result.graph,
            block,
            {kind = .Borrow_Use, place = borrower, span = span},
        )
    }
}

ownership_ir_bind_name :: proc(
    lowering: ^Ownership_IR_Lowering,
    name: string,
    place: int,
) {
    if name == "" {
        return
    }
    append(&lowering.names, Ownership_IR_Name_Binding{
        name = strings.clone(name),
        place = place,
    })
}

ownership_ir_bind_borrow_name :: proc(
    lowering: ^Ownership_IR_Lowering,
    name: string,
    place: int,
) {
    if name == "" {
        return
    }
    append(&lowering.borrows, Ownership_IR_Name_Binding{
        name = strings.clone(name),
        place = place,
    })
}

ownership_ir_owner_group_is_valid :: proc(
    result: Ownership_IR_Shadow_Proc,
    owner_group: int,
) -> bool {
    return owner_group > 0 && owner_group <= result.owner_group_count
}

ownership_ir_owner_group_has_name :: proc(
    result: Ownership_IR_Shadow_Proc,
    owner_group: int,
    name: string,
) -> bool {
    if !ownership_ir_owner_group_is_valid(result, owner_group) {
        return false
    }
    for binding in result.owner_group_bindings {
        if binding.owner_group == owner_group && binding.name == name {
            return true
        }
    }
    return false
}

ownership_ir_shadow_owner_group_for_binding :: proc(
    result: Ownership_IR_Shadow_Proc,
    raw_name: string,
    span: Span,
) -> (int, bool) {
    name := map_name(raw_name)
    defer delete(name)
    for index := len(result.owner_group_bindings)-1; index >= 0; index -= 1 {
        binding := result.owner_group_bindings[index]
        if binding.name == name && binding.span == span {
            return binding.owner_group, true
        }
    }
    return 0, false
}

ownership_ir_bind_owner_group :: proc(
    lowering: ^Ownership_IR_Lowering,
    name: string,
    span: Span,
    owner_group: int,
) {
    if lowering == nil || name == "" ||
       !ownership_ir_owner_group_is_valid(lowering.result, owner_group) {
        return
    }
    mapped_name := map_name(name)
    defer delete(mapped_name)
    binding_index := -1
    for index := len(lowering.result.owner_group_bindings)-1;
        index >= 0;
        index -= 1 {
        existing := lowering.result.owner_group_bindings[index]
        if existing.name == mapped_name && existing.span == span &&
           existing.owner_group == owner_group {
            binding_index = index
            break
        }
    }
    if binding_index < 0 {
        append(
            &lowering.result.owner_group_bindings,
            Ownership_IR_Owner_Group_Binding{
                name = strings.clone(mapped_name),
                owner_group = owner_group,
                span = span,
            },
        )
        binding_index = len(lowering.result.owner_group_bindings)-1
    }
    append(&lowering.active_owner_group_bindings, binding_index)
}

ownership_ir_add_owner_group :: proc(
    lowering: ^Ownership_IR_Lowering,
    name: string,
    span: Span,
) -> int {
    lowering.result.owner_group_count += 1
    owner_group := lowering.result.owner_group_count
    ownership_ir_bind_owner_group(lowering, name, span, owner_group)
    return owner_group
}

ownership_ir_lookup_owner_group :: proc(
    lowering: ^Ownership_IR_Lowering,
    raw_name: string,
) -> (int, bool) {
    if lowering == nil || raw_name == "" {
        return 0, false
    }
    name := map_name(raw_name)
    defer delete(name)
    for index := len(lowering.active_owner_group_bindings)-1;
        index >= 0;
        index -= 1 {
        binding_index := lowering.active_owner_group_bindings[index]
        binding := lowering.result.owner_group_bindings[binding_index]
        if binding.name == name {
            return binding.owner_group, true
        }
    }
    return 0, false
}

ownership_ir_owner_group_for_binding :: proc(
    lowering: ^Ownership_IR_Lowering,
    raw_name: string,
    span: Span,
) -> int {
    if lowering == nil || raw_name == "" {
        return 0
    }
    name := map_name(raw_name)
    defer delete(name)
    for index := len(lowering.active_owner_group_bindings)-1;
        index >= 0;
        index -= 1 {
        binding_index := lowering.active_owner_group_bindings[index]
        binding := lowering.result.owner_group_bindings[binding_index]
        if binding.name == name && binding.span == span {
            return binding.owner_group
        }
    }
    return ownership_ir_add_owner_group(lowering, name, span)
}

ownership_ir_projection_path :: proc(name, root: string) -> string {
    if name == root {
        return ""
    }
    if len(name) > len(root)+1 &&
       strings.has_prefix(name, root) && name[len(root)] == '.' {
        return strings.clone(name[len(root)+1:])
    }
    return strings.clone(name)
}

ownership_ir_cleanup_head_for_lifecycle :: proc(
    lifecycle: Result_Lifecycle,
) -> string {
    #partial switch lifecycle.kind {
    case .Owned_Delete:
        return strings.clone("delete")
    case .Owned_Custom:
        return strings.clone(lifecycle.cleanup_head)
    case .Owned_Managed:
        return strings.clone("data__release")
    case .Unknown, .Borrowed:
        return ""
    }
    return ""
}

ownership_ir_schedule_binding_cleanup :: proc(
    lowering: ^Ownership_IR_Lowering,
    binding: Binding,
    block: int,
) {
    if !binding.deferred_delete &&
       !binding.err_deferred_delete &&
       !binding.defer_with_cleanup {
        return
    }
    cleanup_name, ok_cleanup_name := binding_delete_target_name(binding)
    if !ok_cleanup_name {
        return
    }
    place, found := ownership_ir_lookup_name(lowering, cleanup_name)
    if found {
        if lowering.inspection != nil && !binding.defer_with_cleanup {
            inspect_local_container_delete(lowering, place, block, binding.target_span, true)
        }
        _ = ownership_ir_add_event(
            &lowering.result.graph,
            block,
            {
                kind = .Schedule_Destroy,
                place = place,
                conditional = binding.err_deferred_delete,
                span = binding.target_span,
            },
        )
    }

    // Aggregate aliases have no root place of their own: their dotted names
    // point at the original field places. An explicit cleanup on the alias is
    // therefore the cleanup for those places and must suppress cleanup on the
    // source aggregate.
    prefix := fmt.tprintf("%s.", cleanup_name)
    defer delete(prefix)
    scheduled: [dynamic]int
    defer delete(scheduled)
    for name_binding in lowering.names {
        if !strings.has_prefix(name_binding.name, prefix) ||
           ownership_ir_int_slice_contains(scheduled[:], name_binding.place) {
            continue
        }
        for &shadow_place in lowering.result.places {
            if shadow_place.place == name_binding.place {
                shadow_place.cleanup_scheduled = true
                break
            }
        }
        _ = ownership_ir_add_event(
            &lowering.result.graph,
            block,
            {
                kind = .Schedule_Destroy,
                place = name_binding.place,
                conditional = binding.err_deferred_delete,
                span = binding.target_span,
            },
        )
        append(&scheduled, name_binding.place)
    }
}

ownership_ir_contract_cleanup_need :: proc(
    e: ^Emitter,
    binding: Binding,
    bindings: []Binding,
    binding_index: int,
    body: []CST_Form,
    result_index: int,
) -> Ownership_IR_Cleanup_Need {
    lifecycle, known := infer_result_lifecycle(
        e,
        binding.value,
        result_index,
        len(binding.pattern),
    )
    if !known {
        return .None
    }
    defer result_lifecycle_delete(&lifecycle)
    if !result_lifecycle_is_owned(lifecycle) ||
       result_index < 0 ||
       result_index >= len(binding.pattern) ||
       !destructured_result_cleanup_is_safe(
           e,
           bindings,
           binding_index,
           body,
           binding.pattern[result_index],
           lifecycle.operation_slice,
       ) ||
       !result_lifecycle_condition_is_stable(
           lifecycle,
           binding.pattern[:],
           body,
       ) {
        return .None
    }
    return .Always if lifecycle.condition == .Always else .Conditional
}

ownership_ir_add_shadow_place :: proc(
    lowering: ^Ownership_IR_Lowering,
    name, cleanup_head: string,
    activation: Ownership_Activation,
    activation_index: int,
    contract_cleanup: Ownership_IR_Cleanup_Need,
    direct_imported_contract: bool,
    span: Span,
    ty := "",
    owner_group := 0,
    projection_path := "",
    aggregate_cleanup_unsupported := false,
    cleanup_skip_reason := Ownership_IR_Cleanup_Skip_Reason.None,
    cleanup_scheduled := false,
    diagnose_use_after_transfer := false,
    diagnose_unreleased := false,
    automatic_cleanup := Ownership_IR_Automatic_Cleanup.None,
    cleanup_kind := Ownership_IR_Shadow_Cleanup_Kind.None,
    cleanup_form := CST_Form{},
    cleanup_result_index := -1,
    cleanup_result_count := 0,
) -> int {
    place := lowering.result.graph.place_count
    lowering.result.graph.place_count += 1
    append(&lowering.result.places, Ownership_IR_Shadow_Place{
        place = place,
        name = strings.clone(name),
        ty = strings.clone(ty),
        projection = {
            owner_group = owner_group,
            path = strings.clone(projection_path),
        },
        aggregate_cleanup_unsupported = aggregate_cleanup_unsupported,
        cleanup_kind = cleanup_kind,
        cleanup_head = strings.clone(cleanup_head),
        cleanup_form = cleanup_form,
        cleanup_result_index = cleanup_result_index,
        cleanup_result_count = cleanup_result_count,
        activation = activation,
        activation_index = activation_index,
        contract_cleanup = contract_cleanup,
        cleanup_skip_reason = cleanup_skip_reason,
        cleanup_scheduled = cleanup_scheduled,
        diagnose_use_after_transfer = diagnose_use_after_transfer,
        diagnose_unreleased = diagnose_unreleased,
        automatic_cleanup = automatic_cleanup,
        direct_imported_contract = direct_imported_contract,
        span = span,
    })
    ownership_ir_bind_name(lowering, name, place)
    return place
}

ownership_ir_binding_automatic_cleanup :: proc(
    e: ^Emitter,
    binding: Binding,
) -> Ownership_IR_Automatic_Cleanup {
    ty, ok_ty := obvious_binding_type(e, binding)
    if !ok_ty ||
       !ownership_type_has_destructor(e, ty) ||
       binding.name == "" ||
       binding.is_destructure ||
       binding.is_result_binding {
        return .None
    }
    if form_produces_owned_managed_type(e, binding.value, ty) ||
       type_text_has_data_lifecycle(e, ty) {
        return .Managed
    }
    if binding_supports_automatic_native_cleanup(e, binding) {
        return .Native
    }
    return .None
}

ownership_ir_add_transient_place :: proc(
    lowering: ^Ownership_IR_Lowering,
    form: CST_Form,
    automatic_cleanup: Ownership_IR_Automatic_Cleanup,
    diagnose_discarded_result: bool,
) -> int {
    subject := owned_warning_subject(form)
    place := lowering.result.graph.place_count
    lowering.result.graph.place_count += 1
    append(&lowering.result.places, Ownership_IR_Shadow_Place{
        place = place,
        name = strings.clone(subject),
        diagnose_discarded_result = diagnose_discarded_result,
        discard_supports_scoped_cleanup =
            discarded_result_has_automatic_cleanup(
                lowering.emitter,
                form,
            ),
        transient = true,
        automatic_cleanup = automatic_cleanup,
        span = form.span,
    })
    return place
}

ownership_ir_add_borrow_place :: proc(
    lowering: ^Ownership_IR_Lowering,
    name: string,
    span: Span,
    transient := false,
) -> int {
    place := lowering.result.graph.place_count
    lowering.result.graph.place_count += 1
    append(&lowering.result.places, Ownership_IR_Shadow_Place{
        place = place,
        name = strings.clone(name),
        transient = transient,
        borrowed_provenance = true,
        span = span,
    })
    return place
}

// A native slice borrows its backing storage. A slice of a slice copies
// the descriptor's provenance. Keep these paths separate from ownership
// lookup so a local array never acquires a destructor or a transfer duty.
Borrow_Origin :: struct {
    place: int,
    direct, inferred: bool,
}

ownership_ir_view_sources :: proc(
    lowering: ^Ownership_IR_Lowering, form: CST_Form, origins: ^[dynamic]Borrow_Origin, inferred := false,
) {
    when EXTERNAL_OWNERS {
        if external_view_origins(lowering, form, 0, origins) { return }
    }
    ownership_ir_selected_elements(lowering, form, 0, origins)
    if decl := optional_value_reader(lowering.emitter, form); decl != nil &&
       (type_text_is_slice(decl.returns.named[0].ty) || decl.returns.named[0].ty == "string") {
        optional_value_sources(lowering, form, decl, origins, inferred)
        return
    }
    owners := form_borrow_owner_args(form, lowering.emitter)
    if len(owners) == 0 {
        optional_text_call_sources(lowering, form, origins)
        return
    }
    indirect := inferred || (!is_symbol(form.items[0], "__kvist_slice") && !is_symbol(form.items[0], "odin-slice"))
    for owner in owners { ownership_ir_argument_sources(lowering, owner, origins, indirect) }
}

ownership_ir_argument_sources :: proc(
    lowering: ^Ownership_IR_Lowering, owner: CST_Form, origins: ^[dynamic]Borrow_Origin, indirect: bool,
) {
    if source, forwarded := forwarded_generic_argument(lowering.emitter, owner); forwarded {
        ownership_ir_argument_sources(lowering, source, origins, indirect)
        return
    }
    // An inline array lives as long as a named local.
    if ownership_ir_nonempty_slice_literal(owner, false) {
        storage := ownership_ir_add_borrow_place(lowering, "slice literal", owner.span)
        lowering.result.places[storage].local_array_storage = true
        if lowering.current_scope_places != nil { append(lowering.current_scope_places, storage) }
        append(origins, Borrow_Origin{storage, true, indirect})
        return
    }
    if owner.kind == .Symbol {
        ownership_ir_append_origin(lowering, owner.text, origins, indirect)
        return
    }
    before := len(origins^)
    switch decl_head_name(owner) {
    case "if", "let", "do", "case", "cond", "match":
        // An argument can introduce aliases and shadow earlier names before
        // returning a slice. Follow the same result paths as a named helper.
        for binding in lowering.borrows {
            if !result_dependency_name(owner, {binding.name}) { continue }
            place, ok := ownership_ir_lookup_borrow_name(lowering, binding.name)
            if !ok || place != binding.place { continue }
            query := Result_Dependency_Query{states = make(map[Result_Dependency_Key]Result_Dependency_State), projected = true}
            defer delete(query.states)
            if result_dependency_expr(lowering.emitter, owner, {binding.name}, "", 0, 1, &query, 0) || query.uncertain {
                ownership_ir_append_origin(lowering, binding.name, origins, indirect)
            }
        }
    case:
        ownership_ir_view_sources(lowering, owner, origins, indirect)
    }
    if len(origins^) == before { append(origins, Borrow_Origin{-1, false, indirect}) }
}

ownership_ir_append_origin :: proc(
    lowering: ^Ownership_IR_Lowering, name: string, origins: ^[dynamic]Borrow_Origin, indirect: bool,
) {
    borrower, tracked := ownership_ir_lookup_borrow_name(lowering, name)
    if fields, record := lowering.borrow_fields[borrower]; record && indirect {
        // A copied record still carries the borrowed descriptors. A
        // wrapper may select any of them, so keep the candidate fields.
        for field in fields { append(origins, Borrow_Origin{field.place, false, indirect}) }
    } else if tracked && indirect && lowering.result.places[borrower].borrowed_text_field {
        // The source can be passed as key.left after the record took
        // ownership. Copy its descriptor origin, just as for a reader
        // that projects the same field inside its body.
        append(origins, Borrow_Origin{borrower, false, indirect})
    } else if tracked && lowering.result.places[borrower].local_array_storage {
        append(origins, Borrow_Origin{borrower, true, indirect})
    } else if storage, found := ownership_ir_lookup_name(lowering, name); found {
        append(origins, Borrow_Origin{storage, true, indirect})
    } else {
        append(origins, Borrow_Origin{borrower, false, indirect})
    }
}

// Resolve every result against the original argument scope before publishing
// any pattern name. A returned status cannot inherit a sibling slice's owner.
ownership_ir_bind_borrowed_results :: proc(lowering: ^Ownership_IR_Lowering, binding: Binding, entry: int) -> int {
    call := binding.value
    if call.items[0].local_call { return entry }
    e := lowering.emitter
    decl, fields := named_call_results(e, call)
    if len(fields) != len(binding.pattern) || (decl == nil && !EXTERNAL_OWNERS) { return entry }
    // A fresh first result can hide a borrowed sibling of a different type
    // from the older whole-procedure classification.
    borrowed := decl != nil && (decl.borrows_result || proc_decl_infers_borrowed_tail_call(e, decl, 0))
    direct := borrowed || (decl != nil && direct_named_return(decl))
    block := entry
    pending: [dynamic]Ownership_IR_Name_Binding
    defer delete(pending)
    for name, index in binding.pattern {
        if is_discard_binding_name(name) { continue }
        origins: [dynamic]Borrow_Origin
        defer delete(origins)
        external := false
        when EXTERNAL_OWNERS {
            external = external_view_origins(lowering, call, index, &origins)
        }
        if !external && decl == nil { continue }
        if !external { ownership_ir_selected_elements(lowering, call, index+1, &origins) }
        if direct && !external {
            origin := direct_named_result(e, decl, call.items[1:], index)
            if origin.sources != 0 {
                for arg, i in call.items[1:] {
                    if origin.sources & (u128(1) << uint(i)) != 0 {
                        optional_value_argument(lowering, arg, &origins, true, origin.field)
                    }
                }
            } else if origin.kind == .Unknown && borrowed {
                for owner in borrowed_call_arguments(e, decl, call.items[1:], index) {
                    ownership_ir_argument_sources(lowering, owner, &origins, true)
                }
            }
        }
        if len(origins) == 0 { continue }
        target := ownership_ir_add_borrow_place(lowering, name, binding.target_span)
        block = ownership_ir_assign_origins(lowering, target, call, block, origins[:])
        append(&pending, Ownership_IR_Name_Binding{name = name, place = target})
    }
    for item in pending { ownership_ir_bind_borrow_name(lowering, item.name, item.place) }
    return block
}

// Branch only in the analysis graph. A result may alias either argument,
// and a second sequential assignment would erase the first origin.
ownership_ir_assign_origins :: proc(
    lowering: ^Ownership_IR_Lowering, target: int, value: CST_Form, block: int, origins: []Borrow_Origin,
) -> int {
    graph := &lowering.result.graph
    join := block
    if len(origins) > 1 { join = ownership_ir_add_block(graph) }
    for origin in origins {
        branch := block
        if len(origins) > 1 {
            branch = ownership_ir_add_block(graph)
            _ = ownership_ir_add_successor(graph, block, branch)
            _ = ownership_ir_add_successor(graph, branch, join)
        }
        // An external borrow uses its own row as an unknown owner.
        _ = ownership_ir_add_event(graph, branch, {
            kind = .Borrow_Assign if origin.direct || origin.place < 0 else .Borrow_Copy,
            place = target, target = origin.place if origin.place >= 0 else target,
            inferred_owner = origin.inferred, span = value.span,
        })
    }
    return join
}

ownership_ir_lower_borrow_assignment :: proc(
    lowering: ^Ownership_IR_Lowering,
    target: int,
    value: CST_Form,
    block: int,
    typed_slice := false,
) -> int {
    if target < 0 {
        return block
    }
    if lowering.current_scope_places != nil && ownership_ir_nonempty_slice_literal(value, typed_slice) {
        // A slice descriptor can be reassigned. Its previous aliases keep
        // the literal's backing array, which lives in the enclosing scope.
        storage := ownership_ir_add_borrow_place(
            lowering, lowering.result.places[target].name, value.span,
        )
        lowering.result.places[storage].local_array_storage = true
        append(lowering.current_scope_places, storage)
        _ = ownership_ir_add_event(
            &lowering.result.graph, block,
            {kind = .Borrow_Assign, place = target, target = storage, span = value.span},
        )
        return block
    }
    // A string field copies the descriptor of a local owner. Copying
    // the owner's borrow row would lose that edge because it owns bytes.
    if value.kind == .Symbol && lowering.result.places[target].borrowed_text_field {
        if owner, owned := ownership_ir_lookup_name(lowering, value.text); owned {
            _ = ownership_ir_add_event(&lowering.result.graph, block, {
                kind = .Borrow_Assign, place = target, target = owner, span = value.span,
            })
            return block
        }
    }
    if value.kind == .Symbol {
        if source, found := ownership_ir_lookup_borrow_name(
            lowering,
            value.text,
        ); found {
            _ = ownership_ir_add_event(
                &lowering.result.graph,
                block,
                {
                    kind = .Borrow_Copy,
                    place = target,
                    target = source,
                    span = value.span,
                },
            )
            return block
        }
    }
    origins: [dynamic]Borrow_Origin
    defer delete(origins)
    ownership_ir_view_sources(lowering, value, &origins)
    if len(origins) > 0 {
        return ownership_ir_assign_origins(lowering, target, value, block, origins[:])
    }
    if form_is_borrowed_view_result(value, lowering.emitter) {
        // A borrowed result can depend on an untracked owner such as a
        // procedure parameter. Keep that borrowed-ness in the provenance
        // lattice without treating the external owner as a scoped local.
        _ = ownership_ir_add_event(
            &lowering.result.graph,
            block,
            {
                kind = .Borrow_Assign,
                place = target,
                target = target,
                span = value.span,
            },
        )
        return block
    }
    _ = ownership_ir_add_event(
        &lowering.result.graph,
        block,
        {
            kind = .Borrow_Clear,
            place = target,
            span = value.span,
        },
    )
    return block
}

// Mirror conditional binding paths for set! and individual constructor
// arguments without lowering their reads twice.
ownership_ir_lower_borrow_value :: proc(
    lowering: ^Ownership_IR_Lowering,
    target: int,
    value: CST_Form,
    block: int,
    typed_slice := false,
) -> int {
    // Copy the provenance of a proven pass-through, including stale
    // views. The actual call and argument reads were lowered separately.
    if source, forwarded := forwarded_generic_argument(lowering.emitter, value); forwarded {
        return ownership_ir_lower_borrow_value(lowering, target, source, block, typed_slice)
    }
    if value.kind != .List || len(value.items) != 4 || !is_symbol(value.items[0], "if") {
        if fields, ok := lowering.borrow_fields[target]; ok {
            return ownership_ir_assign_borrow_fields(lowering, target, fields[:], value, block)
        }
        last := block
        if elements, known := lowering.borrow_elements[target]; known {
            last = ownership_ir_assign_elements(lowering, elements, value, block)
        }
        return ownership_ir_lower_borrow_assignment(lowering, target, value, last, typed_slice)
    }
    join := ownership_ir_add_block(&lowering.result.graph)
    for arm, index in value.items[2:] {
        branch := ownership_ir_add_block(&lowering.result.graph)
        inspect_local_arm(lowering.inspection, branch, value.items[1].span, "true" if index == 0 else "false")
        _ = ownership_ir_add_successor(&lowering.result.graph, block, branch)
        last := ownership_ir_lower_borrow_value(lowering, target, arm, branch, typed_slice)
        if !ownership_ir_form_never_returns(lowering.emitter, arm) {
            _ = ownership_ir_add_successor(&lowering.result.graph, last, join)
        }
    }
    return join
}

ownership_ir_lower_borrow_delete :: proc(
    lowering: ^Ownership_IR_Lowering,
    value: CST_Form,
    block: int,
    borrowed_slot := false,
) {
    if borrowed_slot || form_is_borrowed_view_result(value, lowering.emitter) {
        subject := owned_warning_subject(value)
        place := ownership_ir_add_borrow_place(
            lowering,
            subject,
            value.span,
            transient = true,
        )
        // A direct delete only needs the fact that this is a borrow.
        // Do not fork the caller's control flow for a transient diagnostic.
        origins: [dynamic]Borrow_Origin
        defer delete(origins)
        // A whole-call lookup could select the owner of a different result.
        if !borrowed_slot { ownership_ir_view_sources(lowering, value, &origins) }
        if len(origins) == 1 {
            _ = ownership_ir_assign_origins(lowering, place, value, block, origins[:])
        } else {
            _ = ownership_ir_add_event(&lowering.result.graph, block, {
                kind = .Borrow_Assign, place = place, target = place, span = value.span,
            })
        }
        _ = ownership_ir_add_event(
            &lowering.result.graph,
            block,
            {kind = .Borrow_Delete, place = place, span = value.span},
        )
        return
    }
    if value.kind != .Symbol {
        return
    }
    if place, found := ownership_ir_lookup_borrow_name(
        lowering,
        value.text,
    ); found {
        _ = ownership_ir_add_event(
            &lowering.result.graph,
            block,
            {kind = .Borrow_Delete, place = place, span = value.span},
        )
    }
}

ownership_ir_lower_discarded_result :: proc(
    lowering: ^Ownership_IR_Lowering,
    form: CST_Form,
    block: int,
) {
    has_result_lifecycle := form_has_owned_result_lifecycle(
        lowering.emitter,
        form,
    )
    has_aggregate_result_fields := form_has_owned_aggregate_result_fields(
        lowering.emitter,
        form,
    )
    has_union_result_variant := form_has_owned_union_result_variant(
        lowering.emitter,
        form,
    )
    diagnose :=
        form_requires_explicit_owned_cleanup(form, lowering.emitter) &&
        !has_result_lifecycle &&
        !has_aggregate_result_fields &&
        !has_union_result_variant &&
        !form_supports_automatic_native_delete(form, lowering.emitter)
    handled :=
        (form_requires_owned_discard_cleanup(lowering.emitter, form) ||
         has_result_lifecycle ||
         has_aggregate_result_fields ||
         has_union_result_variant) &&
               !diagnose
    if !diagnose && !handled {
        return
    }
    automatic_cleanup := Ownership_IR_Automatic_Cleanup.None
    if handled {
        automatic_cleanup = .Native
        if !form_supports_automatic_native_delete(form, lowering.emitter) {
            automatic_cleanup = .Managed
        }
    }
    place := ownership_ir_add_transient_place(
        lowering,
        form,
        automatic_cleanup,
        diagnose,
    )
    _ = ownership_ir_add_event(
        &lowering.result.graph,
        block,
        {kind = .Acquire, place = place, span = form.span},
    )
    _ = ownership_ir_add_event(
        &lowering.result.graph,
        block,
        {
            kind = .Discard if diagnose else .Destroy,
            place = place,
            span = form.span,
        },
    )
}

// An exact parameter return aliases its caller's place. The surrounding
// expression determines whether it borrows, moves or deletes the buffer.
ownership_ir_forwarded_local :: proc(lowering: ^Ownership_IR_Lowering, form: CST_Form) -> CST_Form {
    if source, forwarded := forwarded_native_buffer(lowering.emitter, form); forwarded && source.kind == .Symbol {
        return source
    }
    return form
}

// A pointer retained across set! can grow even a newly reset descriptor.
// Native growth operations are already explicit May_Relocate events.
ownership_ir_collect_addresses :: proc(lowering: ^Ownership_IR_Lowering, form: CST_Form) {
    if raw, addressed := native_cleanup_address(form); addressed {
        name := map_name(raw)
        if name in lowering.exposed_addresses { delete(name) }
        else { lowering.exposed_addresses[name] = true }
        return
    }
    for item, index in form.items {
        if index == 1 && len(form.items) >= 3 && form_is_native_append(lowering.emitter, form) {
            if _, addressed := native_cleanup_address(item); addressed { continue }
        }
        ownership_ir_collect_addresses(lowering, item)
    }
}

ownership_ir_empty_buffer :: proc(lowering: ^Ownership_IR_Lowering, value: CST_Form, name: string) -> bool {
    if decl_head_name(value) != "make" || len(value.items) < 2 || len(value.items) > 4 ||
       !native_call_is_unshadowed(lowering.emitter, value.items[0]) { return false }
    for size in value.items[2:] {
        if size.kind != .Number || size.text != "0" { return false }
    }
    ty, _, ok := parse_type_text(value.items[1])
    defer delete(ty)
    if !ok || !type_text_is_dynamic_array(ty) { return false }
    // Build the address index at most once, only in procedures that need it.
    if len(lowering.unscanned_body) > 0 {
        for form in lowering.unscanned_body { ownership_ir_collect_addresses(lowering, form) }
        lowering.unscanned_body = nil
    }
    return name not_in lowering.exposed_addresses
}

ownership_ir_acquire_union :: proc(
    lowering: ^Ownership_IR_Lowering, binding: Binding, name: string, bindings: []Binding, binding_index: int,
    body: []CST_Form, block: int, scope_places: ^[dynamic]int, result_index, result_count: int,
) -> bool {
    union_type, variant_type, known := proc_call_owned_union_result_variant_at(
        lowering.emitter, binding.value, result_index, result_count,
    )
    defer delete(union_type)
    defer delete(variant_type)
    if !known { return false }
    owner_group := ownership_ir_owner_group_for_binding(lowering, name, binding.target_span)
    place := ownership_ir_add_shadow_place(
        lowering, name, "", .Always, -1, .None, false, binding.target_span,
        ty = union_type, owner_group = owner_group,
        aggregate_cleanup_unsupported = later_binding_aliases_name(bindings, binding_index, name) ||
            ownership_ir_body_has_deferred_transfer(lowering.emitter, body, name),
        diagnose_use_after_transfer = true,
        cleanup_kind = .Owned_Union_Result, cleanup_form = binding.value,
        cleanup_result_index = result_index, cleanup_result_count = result_count,
    )
    append(scope_places, place)
    _ = ownership_ir_add_event(&lowering.result.graph, block,
                               {kind = .Acquire, place = place, span = binding.value.span})
    return true
}

ownership_ir_lower_binding :: proc(
    lowering: ^Ownership_IR_Lowering,
    original: Binding,
    bindings: []Binding,
    binding_index: int,
    body: []CST_Form,
    block: int,
    scope_places: ^[dynamic]int,
) -> int {
    if lowering.inspection != nil {
        inspect_local_binding(&lowering.inspection.writes, original, block)
    }
    binding := original
    binding.value = ownership_ir_forwarded_local(lowering, binding.value)
    // Keep the source spelling for diagnostics. Publish the mapped name
    // only after the initializer has resolved outer names.
    borrow_place := -1
    binding_ty: string
    has_binding_ty := false
    defer { if has_binding_ty { delete(binding_ty) } }
    if !binding.is_destructure && !binding.is_result_binding && binding.name != "" {
        borrow_place = ownership_ir_add_borrow_place(
            lowering, strings.trim_suffix(binding.target.text, ":"), binding.target_span,
        )
        binding_ty, has_binding_ty = obvious_binding_type(lowering.emitter, binding)
        if has_binding_ty {
            ownership_ir_add_borrow_fields(lowering, borrow_place, binding_ty)
            ownership_ir_add_element_borrow(lowering, borrow_place, binding_ty)
            if lowering.inspection != nil {
                inspect_local_builder(lowering, original.value, borrow_place, binding_ty, block)
            }
        }
    }
    // Reserve result rows lazily while lowering the arms. Pattern names
    // stay invisible until both arms have resolved their input bindings.
    views: []int
    defer delete(views)
    when EXTERNAL_OWNERS {
        if binding_needs_tuple_slots(binding) && decl_head_name(binding.value) == "if" &&
           lowering.emitter != nil && len(lowering.emitter.external_views) > 0 {
            views = make([]int, len(binding.pattern))
            for &place in views { place = -1 }
        }
    }
    current_block := ownership_ir_lower_binding_value(
        lowering,
        binding.value,
        binding,
        scope_places,
        body,
        block,
        borrow_place,
        returned_record_read(lowering.emitter, bindings, binding_index, body),
        views,
    )
    for place, i in views {
        if place >= 0 { ownership_ir_bind_borrow_name(lowering, binding.pattern[i], place) }
    }
    if proc_call_owned_result_fields_are_uncertain(
        lowering.emitter,
        binding.value,
    ) {
        head, ok_head := form_head_symbol_text(binding.value)
        if ok_head {
            append(
                &lowering.result.diagnostic_candidates,
                Ownership_IR_Diagnostic_Fact{
                    kind = .Aggregate_Result_Fields_Uncertain,
                    subject = strings.clone(head),
                    span = binding.value.span,
                },
            )
        }
    }
    if proc_call_result_ownership_is_uncertain(
        lowering.emitter,
        binding.value,
    ) {
        head, ok_head := form_head_symbol_text(binding.value)
        if ok_head {
            append(
                &lowering.result.diagnostic_candidates,
                Ownership_IR_Diagnostic_Fact{
                    kind = .Result_Ownership_Uncertain,
                    certainty = .Conservative,
                    subject = strings.clone(head),
                    span = binding.value.span,
                },
            )
        }
    }
    if !binding.is_destructure && !binding.is_result_binding &&
       binding.name != "" {
        if !binding.deferred_delete && !binding.err_deferred_delete && !binding.defer_with_cleanup &&
           inline_managed_union_variant(lowering.emitter, binding.value) != nil {
            _ = ownership_ir_acquire_union(lowering, binding, binding.name, bindings, binding_index,
                                           body, current_block, scope_places, 0, 1)
        }
        returned_fields := proc_call_owned_result_fields(
            lowering.emitter,
            binding.value,
        )
        defer delete_struct_field_slice(&returned_fields)
        for field in returned_fields {
            if place, added := ownership_ir_add_struct_field_place(
                lowering,
                binding,
                field,
                scope_places,
                body,
            ); added {
                _ = ownership_ir_add_event(
                    &lowering.result.graph,
                    current_block,
                    {
                        kind = .Acquire,
                        place = place,
                        span = binding.value.span,
                    },
                )
            }
        }
    }
    if (binding.is_destructure || binding.is_result_binding) &&
       binding.value.kind == .List &&
       len(binding.value.items) > 0 &&
       binding.value.items[0].kind == .Symbol {
        result_count, known_count := result_lifecycle_call_result_count(
            lowering.emitter,
            binding.value,
        )
        direct_count, direct_imported_contract := ownership_imported_call_result_count(
            lowering.emitter,
            binding.value.items[0].text,
        )
        direct_imported_contract = direct_imported_contract && direct_count == result_count
        // A group can agree on the source of a view without selecting a
        // unique implementation. This never authorizes owned-result cleanup.
        if (known_count && result_count == len(binding.pattern)) || (EXTERNAL_OWNERS && !known_count) {
            current_block = ownership_ir_bind_borrowed_results(lowering, binding, current_block)
        }
        if known_count && result_count == len(binding.pattern) {
            acquired_place := false
            for name, result_index in binding.pattern {
                if name == "" {
                    continue
                }
                returned_fields := proc_call_owned_result_fields_at(
                    lowering.emitter,
                    binding.value,
                    result_index,
                    result_count,
                )
                synthetic_binding := binding
                synthetic_binding.name = name
                synthetic_binding.is_destructure = false
                synthetic_binding.is_result_binding = false
                for field in returned_fields {
                    if place, added := ownership_ir_add_struct_field_place(
                        lowering,
                        synthetic_binding,
                        field,
                        scope_places,
                        body,
                    ); added {
                        if later_binding_aliases_name(
                            bindings,
                            binding_index,
                            name,
                        ) {
                            lowering.result.places[place].aggregate_cleanup_unsupported =
                                true
                        }
                        acquired_place = true
                        _ = ownership_ir_add_event(
                            &lowering.result.graph,
                            current_block,
                            {
                                kind = .Acquire,
                                place = place,
                                span = binding.value.span,
                            },
                        )
                    }
                }
                delete_struct_field_slice(&returned_fields)
                if ownership_ir_acquire_union(lowering, binding, name, bindings, binding_index,
                                              body, current_block, scope_places, result_index, result_count) {
                    acquired_place = true
                }
                lifecycle, known_lifecycle := infer_result_lifecycle(
                    lowering.emitter,
                    binding.value,
                    result_index,
                    result_count,
                )
                if !known_lifecycle {
                    continue
                }
                if !result_lifecycle_is_owned(lifecycle) {
                    // The marker deletes the first slot even if no slot has
                    // an owned place on which to schedule destruction.
                    if result_index == 0 && lifecycle.kind == .Borrowed &&
                       (binding.deferred_delete || binding.err_deferred_delete) {
                        ownership_ir_lower_borrow_delete(lowering, binding.value, current_block, borrowed_slot = true)
                    }
                    result_lifecycle_delete(&lifecycle)
                    continue
                }
                conditional_acquire := lifecycle.condition != .Always
                activation := lifecycle.condition
                activation_index := lifecycle.condition_index
                operation_slice := lifecycle.operation_slice
                managed_result := lifecycle.kind == .Owned_Managed
                cleanup_head := ownership_ir_cleanup_head_for_lifecycle(
                    lifecycle,
                )
                result_lifecycle_delete(&lifecycle)
                contract_cleanup := ownership_ir_contract_cleanup_need(
                    lowering.emitter,
                    binding,
                    bindings,
                    binding_index,
                    body,
                    result_index,
                )
                cleanup_skip_reason := Ownership_IR_Cleanup_Skip_Reason.None
                if !managed_result &&
                   !destructured_result_cleanup_is_safe(
                    lowering.emitter,
                    bindings,
                    binding_index,
                    body,
                    name,
                    operation_slice,
                ) {
                    cleanup_skip_reason = automatic_result_cleanup_skip_reason(
                        lowering.emitter,
                        bindings,
                        binding_index,
                        body,
                        name,
                    )
                }
                place := ownership_ir_add_shadow_place(
                    lowering,
                    name,
                    cleanup_head,
                    activation,
                    activation_index,
                    contract_cleanup,
                    direct_imported_contract,
                    binding.target_span,
                    cleanup_skip_reason = cleanup_skip_reason,
                    diagnose_use_after_transfer = true,
                    cleanup_kind = .Call,
                    // Destructuring preserves the managed assignment contract.
                    // Replacing this slot releases its previous value.
                    automatic_cleanup = .Managed if managed_result else .None,
                    cleanup_form = binding.value if binding.value.try_operand && !managed_result else CST_Form{},
                )
                delete(cleanup_head)
                append(scope_places, place)
                acquired_place = true
                _ = ownership_ir_add_event(
                    &lowering.result.graph,
                    current_block,
                    {
                        kind = .Acquire,
                        place = place,
                        conditional = conditional_acquire,
                        span = binding.value.span,
                    },
                )
            }
            if acquired_place {
                ownership_ir_schedule_binding_cleanup(lowering, binding, current_block)
            }
            return current_block
        }
    }

    if !binding.is_destructure &&
       binding.name != "" &&
       binding.value.kind == .Symbol {
        ownership_ir_bind_aggregate_alias(
            lowering,
            binding.name,
            binding.value.text,
            binding.target_span,
            bindings,
            binding_index,
            body,
        )
        if place, found := ownership_ir_lookup_name(lowering, binding.value.text); found {
            ownership_ir_bind_name(lowering, binding.name, place)
        }
    }
    if !binding.is_destructure && !binding.is_result_binding &&
       binding.name != "" {
        automatic_cleanup := ownership_ir_binding_automatic_cleanup(
            lowering.emitter,
            binding,
        )
        if binding_value_produces_owned_value(binding, lowering.emitter) ||
           automatic_cleanup != .None || binding.deferred_delete ||
           binding.err_deferred_delete || binding.defer_with_cleanup {
            moved_source := -1
            has_moved_source := false
            if binding.value.kind == .Symbol {
                moved_source, has_moved_source = ownership_ir_lookup_name(
                    lowering,
                    binding.value.text,
                )
            }
            place := ownership_ir_add_shadow_place(
                lowering,
                binding.name,
                "",
                .Always,
                -1,
                .None,
                false,
                binding.target_span,
                ty = binding_ty if has_binding_ty else "",
                cleanup_scheduled = binding.deferred_delete ||
                                    binding.err_deferred_delete ||
                                    binding.defer_with_cleanup,
                diagnose_use_after_transfer = true,
                diagnose_unreleased = true,
                automatic_cleanup = automatic_cleanup,
            )
            if automatic_cleanup == .Native && has_binding_ty && type_text_is_dynamic_array(binding_ty) {
                lowering.result.places[place].native_slice_source =
                    local_array_can_transfer_as_slice(lowering.emitter, binding.value)
            }
            append(scope_places, place)
            if has_moved_source && moved_source != place {
                _ = ownership_ir_add_event(
                    &lowering.result.graph,
                    current_block,
                    {
                        // Managed aliases are emitted as retain/clone, so both
                        // places keep an independent cleanup obligation.
                        kind = .Copy if automatic_cleanup == .Managed else .Move,
                        place = moved_source,
                        target = place,
                        span = binding.value.span,
                    },
                )
            } else {
                _ = ownership_ir_add_event(
                    &lowering.result.graph,
                    current_block,
                    {
                        kind = .Acquire,
                        place = place,
                        known_empty_buffer = ownership_ir_empty_buffer(lowering, original.value, binding.name),
                        span = binding.value.span,
                    },
                )
            }
        }
        ownership_ir_schedule_binding_cleanup(lowering, binding, current_block)
        if has_binding_ty && type_text_is_fixed_array(binding_ty) && !strings.has_prefix(binding_ty, "[^]") {
            // Value copies have their own storage, even when the initializer
            // was another local array. Only a view can escape that storage.
            lowering.result.places[borrow_place].local_array_storage = true
            append(scope_places, borrow_place)
        }
        ownership_ir_bind_borrow_name(lowering, binding.name, borrow_place)
        if binding.deferred_delete && ownership_ir_nonempty_slice_literal(
            binding.value, binding.is_typed && type_text_is_slice(binding.ty),
        ) {
            _ = ownership_ir_add_event(
                &lowering.result.graph, current_block,
                {kind = .Borrow_Delete, place = borrow_place, span = binding.value.span},
            )
        } else if binding.deferred_delete || binding.defer_with_cleanup {
            ownership_ir_lower_borrow_delete(
                lowering,
                binding.value,
                current_block,
            )
        }
    }
    return current_block
}

ownership_ir_body_has_deferred_transfer :: proc(
    e: ^Emitter,
    body: []CST_Form,
    name: string,
) -> bool {
    for form in body {
        if form.kind != .List || len(form.items) < 2 ||
           form.items[0].kind != .Symbol ||
           (form.items[0].text != "defer" &&
            form.items[0].text != "errdefer") {
            continue
        }
        for deferred in form.items[1:] {
            if form_contains_potential_owned_transfer(e, deferred, name) {
                return true
            }
            head, has_head := form_head_symbol_text(deferred)
            normalized_head := map_name(head)
            delete_named_cleanup := has_head &&
                                    strings.has_prefix(
                                        normalized_head,
                                        "delete_",
                                    )
            delete(normalized_head)
            if !delete_named_cleanup {
                continue
            }
            for argument in deferred.items[1:] {
                if cleanup_arg_names_value(argument, name) {
                    return true
                }
            }
        }
    }
    return false
}

ownership_ir_nonempty_slice_literal :: proc(value: CST_Form, typed_slice: bool) -> bool {
    if value.kind == .Vector {
        return len(value.items) > 0 && typed_slice
    }
    if value.kind != .List || len(value.items) != 2 ||
       value.items[1].kind != .Vector || len(value.items[1].items) == 0 { return false }
    ty, _, ok := parse_type_text(value.items[0])
    if !ok { return false }
    defer delete(ty)
    return type_text_is_slice(ty)
}

ownership_ir_lower_binding_value :: proc(
    lowering: ^Ownership_IR_Lowering,
    value: CST_Form,
    binding: Binding,
    scope_places: ^[dynamic]int,
    body: []CST_Form,
    entry: int,
    borrow_place: int,
    read_actual := -1,
    views: []int = nil,
) -> int {
    block := entry
    // Assign provenance on each incoming branch. Assigning at the join
    // loses both the owner and the distinction between may and must.
    branch := value.kind == .List && len(value.items) >= 3 && is_symbol(value.items[0], "if")
    if borrow_place >= 0 && !branch {
        block = ownership_ir_lower_borrow_value(
            lowering, borrow_place, value, block,
            typed_slice = binding.is_typed && type_text_is_slice(binding.ty),
        )
    }

    // A typed sequence literal stores its elements. Record aggregate leaves as
    // transferred too, so copying the same nested owner into another literal
    // is diagnosed rather than silently aliasing it.
    if value.kind == .List && len(value.items) == 2 &&
       value.items[1].kind == .Vector {
        if type_text, _, ok_type := parse_type_text(value.items[0]); ok_type {
            defer delete(type_text)
            // A local view borrows named managed values, including
            // records containing Data. Only dynamic arrays take them.
            elem, sequence := collection_element_type(type_text)
            if sequence && !type_text_is_dynamic_array(type_text) &&
               (elem == "string" || type_text_has_data_lifecycle(lowering.emitter, elem)) {
                ownership_ir_lower_value_uses(lowering, value.items[1], block)
                return block
            }
            ownership_ir_lower_owned_sequence_literal(
                lowering,
                value.items[1],
                block,
            )
            return block
        }
    }
    if !branch {
        ownership_ir_lower_call(
            lowering,
            value,
            block,
            binding,
            scope_places,
            body,
            read_actual,
        )
        when EXTERNAL_OWNERS {
            if len(views) > 0 {
                block = external_lower_tuple_arm(lowering, binding, value, views, block)
            }
        }
        return block
    }

    // Binding alternatives are mutually exclusive. Lower them into separate
    // CFG blocks so an owner transferred by both alternatives is dead at the
    // join without looking like two sequential transfers.
    ownership_ir_lower_value_uses(lowering, value.items[1], block)
    then_block := ownership_ir_add_block(&lowering.result.graph)
    else_block := ownership_ir_add_block(&lowering.result.graph)
    join_block := ownership_ir_add_block(&lowering.result.graph)
    inspect_local_arm(lowering.inspection, then_block, value.items[1].span, "true")
    inspect_local_arm(lowering.inspection, else_block, value.items[1].span, "false")
    _ = ownership_ir_add_successor(&lowering.result.graph, block, then_block)
    _ = ownership_ir_add_successor(&lowering.result.graph, block, else_block)
    then_exit := ownership_ir_lower_binding_value(
        lowering,
        value.items[2],
        binding,
        scope_places,
        body,
        then_block,
        borrow_place,
        views = views,
    )
    if !ownership_ir_form_never_returns(lowering.emitter, value.items[2]) {
        _ = ownership_ir_add_successor(
            &lowering.result.graph,
            then_exit,
            join_block,
        )
    }
    if len(value.items) >= 4 {
        else_exit := ownership_ir_lower_binding_value(
            lowering,
            value.items[3],
            binding,
            scope_places,
            body,
            else_block,
            borrow_place,
            views = views,
        )
        if !ownership_ir_form_never_returns(lowering.emitter, value.items[3]) {
            _ = ownership_ir_add_successor(
                &lowering.result.graph,
                else_exit,
                join_block,
            )
        }
    } else {
        _ = ownership_ir_add_successor(
            &lowering.result.graph,
            else_block,
            join_block,
        )
    }
    return join_block
}

ownership_ir_lower_owned_sequence_literal :: proc(
    lowering: ^Ownership_IR_Lowering,
    values: CST_Form,
    block: int,
) {
    for value in values.items {
        if value.kind != .Symbol {
            ownership_ir_lower_value_uses(lowering, value, block)
            continue
        }
        ownership_ir_lower_borrow_use(
            lowering,
            value.text,
            block,
            value.span,
        )
        if place, found := ownership_ir_lookup_name(
            lowering,
            value.text,
        ); found {
            _ = ownership_ir_add_event(
                &lowering.result.graph,
                block,
                {
                    kind = .Store,
                    place = place,
                    target = -1,
                    span = value.span,
                },
            )
        } else {
            ownership_ir_store_tracked_aggregate(
                lowering,
                value,
                block,
            )
        }
    }
}

ownership_ir_struct_field_for_call_arg :: proc(
    e: ^Emitter,
    form: CST_Form,
    item_index: int,
) -> (^Struct_Field, bool) {
    if form.kind != .List || len(form.items) == 0 ||
       form.items[0].kind != .Symbol || item_index < 1 ||
       item_index >= len(form.items) {
        return nil, false
    }
    type_name := map_name(form.items[0].text)
    defer delete(type_name)
    struct_decl, ok_struct := find_struct_decl(e, type_name)
    if !ok_struct {
        return nil, false
    }
    args := form.items[1:]
    arg_index := item_index-1
    if struct_args_use_named_fields(args) {
        if arg_index%2 != 1 {
            return nil, false
        }
        field_name, ok_name := brace_key_name(args[arg_index-1], field = true)
        if !ok_name {
            return nil, false
        }
        defer delete(field_name)
        return find_struct_field(struct_decl, field_name)
    }
    if arg_index >= len(struct_decl.fields) {
        return nil, false
    }
    return &struct_decl.fields[arg_index], true
}

proc_call_owned_result_fields :: proc(
    e: ^Emitter,
    form: CST_Form,
) -> (fields: [dynamic]Struct_Field) {
    if e == nil || form.kind != .List || len(form.items) == 0 ||
       form.items[0].kind != .Symbol {
        return fields
    }
    head := form.items[0].text
    if head == "if" && len(form.items) == 4 {
        then_fields := proc_call_owned_result_fields(e, form.items[2])
        defer delete_struct_field_slice(&then_fields)
        else_fields := proc_call_owned_result_fields(e, form.items[3])
        defer delete_struct_field_slice(&else_fields)
        if !ownership_ir_struct_fields_match(then_fields[:], else_fields[:]) {
            return fields
        }
        fields = clone_struct_field_slice(then_fields[:])
        return fields
    }
    if head == "do" && len(form.items) >= 2 {
        return proc_call_owned_result_fields(e, form.items[len(form.items)-1])
    }
    _, proc_decl, ok_proc := resolve_proc_call_decl(e, head)
    if !ok_proc || proc_decl == nil {
        return fields
    }
    // Field ownership is already recorded on the declaration. Computing the
    // whole result-flow contract here re-enters allocation inference through
    // let bindings, resetting its recursion depth for recursive procedures.
    if len(proc_decl.owned_result_fields) > 0 {
        fields = clone_struct_field_slice(proc_decl.owned_result_leaf_fields[:])
    }
    for _, i in form.items[1:] {
        if field := fresh_string_constructor_field(e, form, proc_decl, i+1); field != nil {
            append(&fields, native_result_clone_field(field^))
        }
    }
    return fields
}

proc_call_owned_result_fields_at :: proc(
    e: ^Emitter,
    form: CST_Form,
    result_index, result_count: int,
) -> (fields: [dynamic]Struct_Field) {
    if result_count == 1 && result_index == 0 {
        return proc_call_owned_result_fields(e, form)
    }
    if e == nil || form.kind != .List || len(form.items) == 0 ||
       form.items[0].kind != .Symbol || result_index < 0 ||
       result_index >= result_count {
        return fields
    }
    head := form.items[0].text
    if head == "if" && len(form.items) == 4 {
        then_fields := proc_call_owned_result_fields_at(
            e,
            form.items[2],
            result_index,
            result_count,
        )
        defer delete_struct_field_slice(&then_fields)
        else_fields := proc_call_owned_result_fields_at(
            e,
            form.items[3],
            result_index,
            result_count,
        )
        defer delete_struct_field_slice(&else_fields)
        if ownership_ir_struct_fields_match(then_fields[:], else_fields[:]) {
            fields = clone_struct_field_slice(then_fields[:])
        }
        return fields
    }
    if (head == "do" || head == "block") && len(form.items) >= 2 {
        return proc_call_owned_result_fields_at(
            e,
            form.items[len(form.items)-1],
            result_index,
            result_count,
        )
    }
    _, proc_decl, ok_proc := resolve_proc_call_decl(e, head)
    if !ok_proc || proc_decl == nil {
        return fields
    }
    return_struct, ok_struct := proc_struct_return_at(
        e,
        proc_decl,
        result_index,
        result_count,
    )
    if !ok_struct {
        return fields
    }
    return infer_proc_native_result_leaves(e, proc_decl, result_index, result_count)
}

// Constructing a managed record inline transfers or retains its fields.
// No local owns that record after it enters the union. A staged record
// already has a lexical owner and the union only borrows it.
inline_managed_union_variant :: proc(e: ^Emitter, form: CST_Form) -> ^Union_Variant {
    if form.kind != .List || (len(form.items) != 2 && len(form.items) != 3) ||
       form.items[0].kind != .Symbol || form.items[0].local_call { return nil }
    value := form.items[len(form.items)-1]
    if value.kind != .List || len(value.items) == 0 || value.items[0].kind != .Symbol || value.items[0].local_call { return nil }
    name := map_name(form.items[0].text)
    defer delete(name)
    decl, found := find_union_decl(e, name)
    if !found { return nil }
    record := map_name(value.items[0].text)
    defer delete(record)
    if _, ok := find_struct_decl(e, record); !ok || !type_text_has_data_lifecycle(e, record) { return nil }
    for &variant in decl.variants {
        if variant.ty != record { continue }
        if len(form.items) == 3 {
            tag, ok := brace_key_name(form.items[1])
            if !ok || tag != variant.name { return nil }
        }
        return &variant
    }
    return nil
}

proc_call_owned_union_result_variant_at :: proc(
    e: ^Emitter,
    form: CST_Form,
    result_index, result_count: int,
) -> (union_type, variant_type: string, ok: bool) {
    if e == nil || form.kind != .List || len(form.items) == 0 ||
       form.items[0].kind != .Symbol || result_index < 0 ||
       result_index >= result_count {
        return "", "", false
    }
    head := form.items[0].text
    if result_count == 1 {
        if payload := inline_managed_union_variant(e, form); payload != nil {
            return map_name(head), strings.clone(payload.ty), true
        }
    }
    _, proc_decl, ok_proc := resolve_proc_call_decl(e, head)
    if !ok_proc || proc_decl == nil || len(proc_decl.body) == 0 {
        return "", "", false
    }
    return_union, ok_union := proc_union_return_at(
        e,
        proc_decl,
        result_index,
        result_count,
    )
    if !ok_union {
        return "", "", false
    }
    for prefix_form in proc_decl.body[:len(proc_decl.body)-1] {
        if result_form_contains_return(prefix_form) {
            return "", "", false
        }
    }
    variant, known := infer_owned_union_result_variant(
        e,
        proc_decl.body[len(proc_decl.body)-1],
        return_union,
        result_index,
        result_count,
    )
    if !known {
        return "", "", false
    }
    return strings.clone(return_union.name), strings.clone(variant.ty), true
}

ownership_ir_append_owned_leaf_fields :: proc(
    e: ^Emitter,
    field: Struct_Field,
    prefix: string,
    fields: ^[dynamic]Struct_Field,
    depth := 0,
) {
    if depth > 16 {
        return
    }
    path := strings.clone(field.name)
    if prefix != "" {
        delete(path)
        path = fmt.tprintf("%s.%s", prefix, field.name)
    }
    if type_supports_automatic_native_delete(field.ty) {
        append(fields, Struct_Field{
            name = path,
            source_name = strings.clone(field.source_name),
            ty = strings.clone(field.ty),
            owns_string = field.owns_string,
            owns_dynamic_array = field.owns_dynamic_array,
        })
        return
    }
    nested_struct, ok_nested := find_struct_decl(
        e,
        strings.trim_space(field.ty),
    )
    if ok_nested && !type_text_has_managed_lifecycle(e, nested_struct.name) {
        for nested_field in nested_struct.fields {
            ownership_ir_append_owned_leaf_fields(
                e,
                nested_field,
                path,
                fields,
                depth+1,
            )
        }
    }
    delete(path)
}

ownership_ir_struct_fields_match :: proc(
    lhs, rhs: []Struct_Field,
) -> bool {
    if len(lhs) != len(rhs) {
        return false
    }
    for field, index in lhs {
        if field.name != rhs[index].name || field.ty != rhs[index].ty {
            return false
        }
    }
    return true
}

proc_call_owned_result_fields_are_uncertain :: proc(
    e: ^Emitter,
    form: CST_Form,
) -> bool {
    if e == nil || form.kind != .List || len(form.items) == 0 ||
       form.items[0].kind != .Symbol {
        return false
    }
    head := form.items[0].text
    if head == "if" && len(form.items) == 4 {
        then_fields := proc_call_owned_result_fields(e, form.items[2])
        defer delete_struct_field_slice(&then_fields)
        else_fields := proc_call_owned_result_fields(e, form.items[3])
        defer delete_struct_field_slice(&else_fields)
        return proc_call_owned_result_fields_are_uncertain(e, form.items[2]) ||
               proc_call_owned_result_fields_are_uncertain(e, form.items[3]) ||
               !ownership_ir_struct_fields_match(
                   then_fields[:],
                   else_fields[:],
               )
    }
    if head == "do" && len(form.items) >= 2 {
        return proc_call_owned_result_fields_are_uncertain(
            e,
            form.items[len(form.items)-1],
        )
    }
    _, proc_decl, ok_proc := resolve_proc_call_decl(e, head)
    if !ok_proc || proc_decl == nil {
        return false
    }
    contract := procedure_result_ownership_contract(proc_decl, e)
    defer procedure_ownership_contract_delete(&contract)
    return contract.result_fields_uncertain
}

proc_call_result_ownership_is_uncertain :: proc(
    e: ^Emitter,
    form: CST_Form,
) -> bool {
    if e == nil || form.kind != .List || len(form.items) == 0 ||
       form.items[0].kind != .Symbol {
        return false
    }
    head := form.items[0].text
    if head == "if" && len(form.items) == 4 {
        return proc_call_result_ownership_is_uncertain(e, form.items[2]) ||
               proc_call_result_ownership_is_uncertain(e, form.items[3])
    }
    if head == "do" && len(form.items) >= 2 {
        return proc_call_result_ownership_is_uncertain(
            e,
            form.items[len(form.items)-1],
        )
    }
    _, proc_decl, ok_proc := resolve_proc_call_decl(e, head)
    if !ok_proc || proc_decl == nil {
        return false
    }
    contract := procedure_result_ownership_contract(proc_decl, e)
    defer procedure_ownership_contract_delete(&contract)
    when CORE_COLLECTIONS {
        // A generic declaration can mix storage representations across
        // receivers. A concrete call can still prove every path owns its result.
        if contract.result_uncertain && len(proc_decl.mapping_requirements) > 0 &&
           mapping_result_owned(e, proc_decl, form.items[1:]) { return false }
    }
    return contract.result_uncertain
}

ownership_ir_add_struct_field_place :: proc(
    lowering: ^Ownership_IR_Lowering,
    binding: Binding,
    field: Struct_Field,
    scope_places: ^[dynamic]int,
    body: []CST_Form,
) -> (int, bool) {
    if scope_places == nil || binding.name == "" ||
       field.name == "" || !type_supports_automatic_native_delete(field.ty) {
        return -1, false
    }
    place_name := fmt.tprintf("%s.%s", binding.name, field.name)
    aggregate_return_transfers_owner :=
        aggregate_result_body_transfers_name(
            lowering.emitter,
            body,
            binding.name,
        ) &&
        !aggregate_result_body_before_return_use_is_unsafe(
            lowering.emitter,
            body,
            binding.name,
        ) &&
        !aggregate_result_body_before_return_use_is_unsafe(
            lowering.emitter,
            body,
            place_name,
        )
    cleanup_unsupported_without_reassign := aggregate_return_transfers_owner ||
        body_deletes_or_returns_name(
            lowering.emitter,
            body,
            binding.name,
            true,
        ) ||
        body_assigns_name(body, binding.name) ||
        body_contains_result_capture(body, binding.name) ||
        body_contains_result_capture(body, place_name)
    field_reassigned := body_assigns_name(body, place_name)
    cleanup_unsupported := cleanup_unsupported_without_reassign ||
                           field_reassigned
    owner_group := ownership_ir_owner_group_for_binding(
        lowering,
        binding.name,
        binding.target_span,
    )
    projection_path := ownership_ir_projection_path(
        place_name,
        binding.name,
    )
    defer delete(projection_path)
    place := ownership_ir_add_shadow_place(
        lowering,
        place_name,
        "",
        .Always,
        -1,
        .None,
        false,
        binding.target_span,
        ty = field.ty,
        owner_group = owner_group,
        projection_path = projection_path,
        aggregate_cleanup_unsupported = cleanup_unsupported,
        diagnose_use_after_transfer = true,
        cleanup_kind = .Value,
    )
    lowering.result.places[place].aggregate_return_transfers_owner =
        aggregate_return_transfers_owner
    lowering.result.places[place].aggregate_cleanup_reassign_only =
        field_reassigned && !cleanup_unsupported_without_reassign
    append(scope_places, place)
    return place, true
}

ownership_ir_struct_field_store_place :: proc(
    lowering: ^Ownership_IR_Lowering,
    binding: Binding,
    field: Struct_Field,
    scope_places: ^[dynamic]int,
    body: []CST_Form,
) -> (int, bool) {
    // Both alternatives of a conditional constructor initialize the same
    // destination field. Reuse that place, but never cross a shadowing
    // boundary that happens to have the same mapped name.
    if binding.name != "" && field.name != "" {
        owner_group := ownership_ir_owner_group_for_binding(
            lowering,
            binding.name,
            binding.target_span,
        )
        place_name := fmt.tprintf("%s.%s", binding.name, field.name)
        defer delete(place_name)
        if place, found := ownership_ir_lookup_name(
            lowering,
            place_name,
        ); found && place >= 0 && place < len(lowering.result.places) &&
           lowering.result.places[place].projection.owner_group == owner_group &&
           lowering.result.places[place].span == binding.target_span {
            return place, true
        }
    }
    return ownership_ir_add_struct_field_place(
        lowering,
        binding,
        field,
        scope_places,
        body,
    )
}

ownership_ir_add_aggregate_return_events :: proc(
    lowering: ^Ownership_IR_Lowering,
    root_name: string,
    block: int,
    span: Span,
    explicit_return := false,
) {
    owner_group, found := ownership_ir_lookup_owner_group(
        lowering,
        root_name,
    )
    if !found {
        return
    }
    for place in lowering.result.places {
        // An explicit return moves the fields still owned on this CFG path,
        // even when pointer mutation or cleanup on a sibling path prevents a
        // whole-body proof that the aggregate always returns ownership.
        if place.projection.owner_group != owner_group ||
           (!explicit_return && !place.aggregate_return_transfers_owner) {
            continue
        }
        _ = ownership_ir_add_event(
            &lowering.result.graph,
            block,
            {kind = .Return, place = place.place, span = span},
        )
    }
}

// Contextual Data literals retain each Data member and copy native text.
// Their elements are read here, unlike fields moved into a native result.
ownership_ir_returns_data_literal :: proc(lowering: ^Ownership_IR_Lowering, form: CST_Form, slot: int) -> bool {
    if lowering.decl == nil || (form.kind != .Vector && form.kind != .Brace && form.kind != .Set) {
        return false
    }
    return type_text_is_managed_value(lowering.emitter, result_dependency_type(lowering.decl, slot))
}

ownership_ir_add_composite_return_events :: proc(
    lowering: ^Ownership_IR_Lowering,
    form: CST_Form,
    block: int,
) {
    if form.kind == .Symbol {
        ownership_ir_add_aggregate_return_events(
            lowering,
            form.text,
            block,
            form.span,
        )
        if place, found := ownership_ir_lookup_name(lowering, form.text); found {
            already_transferred := false
            if block >= 0 && block < len(lowering.result.graph.blocks) {
                for event in lowering.result.graph.blocks[block].events {
                    if event.place == place && event.span == form.span &&
                       (event.kind == .Store ||
                        event.kind == .Transfer ||
                        event.kind == .Return) {
                        already_transferred = true
                        break
                    }
                }
            }
            if !already_transferred {
                _ = ownership_ir_add_event(
                    &lowering.result.graph,
                    block,
                    {kind = .Return, place = place, span = form.span},
                )
            }
        }
        return
    }
    if form.kind == .Vector || form.kind == .Set {
        for item in form.items {
            ownership_ir_add_composite_return_events(
                lowering,
                item,
                block,
            )
        }
        return
    }
    if form.kind == .List && len(form.items) > 0 &&
       form.items[0].kind == .Symbol {
        head := map_name(form.items[0].text)
        defer delete(head)
        _, struct_constructor := find_struct_decl(lowering.emitter, head)
        _, union_constructor := find_union_decl(lowering.emitter, head)
        if struct_constructor || union_constructor {
            for item in form.items[1:] {
                ownership_ir_add_composite_return_events(
                    lowering,
                    item,
                    block,
                )
            }
        }
    }
}

ownership_ir_int_slice_contains :: proc(values: []int, candidate: int) -> bool {
    for value in values {
        if value == candidate {
            return true
        }
    }
    return false
}

ownership_ir_aggregate_alias_return_is_safe :: proc(
    lowering: ^Ownership_IR_Lowering,
    place: int,
    returned_root: string,
    bindings: []Binding,
    binding_index: int,
    body: []CST_Form,
) -> bool {
    if !aggregate_result_body_returns_name(body, returned_root) {
        return false
    }
    for binding in lowering.names {
        if binding.place != place {
            continue
        }
        dot := strings.last_index(binding.name, ".")
        if dot < 1 {
            continue
        }
        root := binding.name[:dot]
        for prior_index in 0..<binding_index {
            prior := bindings[prior_index].value
            if aggregate_result_name_use_is_unsafe(
                   lowering.emitter,
                   prior,
                   root,
               ) ||
               aggregate_result_name_use_is_unsafe(
                   lowering.emitter,
                   prior,
                   binding.name,
               ) {
                return false
            }
        }
        if aggregate_result_body_before_return_use_is_unsafe(
               lowering.emitter,
               body,
               root,
           ) ||
           aggregate_result_body_before_return_use_is_unsafe(
               lowering.emitter,
               body,
               binding.name,
           ) {
            return false
        }
    }
    return true
}

ownership_ir_bind_aggregate_alias :: proc(
    lowering: ^Ownership_IR_Lowering,
    alias, source: string,
    alias_span: Span,
    bindings: []Binding,
    binding_index: int,
    body: []CST_Form,
) {
    if alias == "" || source == "" {
        return
    }
    mapped_source := map_name(source)
    defer delete(mapped_source)
    owner_group, found := ownership_ir_lookup_owner_group(
        lowering,
        mapped_source,
    )
    if !found {
        return
    }
    ownership_ir_bind_owner_group(
        lowering,
        alias,
        alias_span,
        owner_group,
    )
    aliased_places: [dynamic]int
    defer delete(aliased_places)
    for place in lowering.result.places {
        if place.projection.owner_group != owner_group ||
           place.projection.path == "" {
            continue
        }
        alias_name := fmt.tprintf("%s.%s", alias, place.projection.path)
        ownership_ir_bind_name(lowering, alias_name, place.place)
        delete(alias_name)
        append(&aliased_places, place.place)
    }
    for place in aliased_places {
        if place < 0 || place >= len(lowering.result.places) ||
           !ownership_ir_aggregate_alias_return_is_safe(
               lowering,
               place,
               alias,
               bindings,
               binding_index,
               body,
           ) {
            continue
        }
        lowering.result.places[place].aggregate_return_transfers_owner = true
        lowering.result.places[place].aggregate_cleanup_unsupported = true
    }
}

ownership_ir_cleanup_arg_root_name :: proc(
    form: CST_Form,
) -> (string, bool) {
    if form.kind == .Symbol {
        root := form.text
        if len(root) > 0 && root[len(root)-1] == '^' {
            root = root[:len(root)-1]
        }
        return map_name(root), true
    }
    if form.kind != .List || len(form.items) != 2 ||
       form.items[0].kind != .Symbol ||
       (form.items[0].text != "addr" && form.items[0].text != "deref") {
        return "", false
    }
    return ownership_ir_cleanup_arg_root_name(form.items[1])
}

ownership_ir_has_owner_group :: proc(
    lowering: ^Ownership_IR_Lowering,
    root: string,
) -> bool {
    _, found := ownership_ir_lookup_owner_group(lowering, root)
    return found
}

ownership_ir_call_has_tracked_aggregate_arg :: proc(
    lowering: ^Ownership_IR_Lowering,
    form: CST_Form,
) -> bool {
    for item in form.items[1:] {
        root, ok_root := ownership_ir_cleanup_arg_root_name(item)
        if !ok_root {
            continue
        }
        found := ownership_ir_has_owner_group(lowering, root)
        delete(root)
        if found {
            return true
        }
    }
    return false
}

ownership_ir_store_tracked_aggregate :: proc(
    lowering: ^Ownership_IR_Lowering,
    form: CST_Form,
    block: int,
    assignment_target := CST_Form{},
) {
    root, ok_root := ownership_ir_cleanup_arg_root_name(form)
    if !ok_root {
        return
    }
    defer delete(root)
    owner_group, found := ownership_ir_lookup_owner_group(lowering, root)
    if !found {
        return
    }
    target_group := 0
    target_prefix := ""
    defer delete(target_prefix)
    if assignment_target.kind == .Symbol && assignment_target.text != "" {
        mapped_target := map_name(assignment_target.text)
        defer delete(mapped_target)
        target_group, _ = ownership_ir_lookup_owner_group(lowering, mapped_target)
    }
    if target_group == 0 {
        target_root, target_fields, _, target_is_field := field_path_place_parts(assignment_target)
        defer delete(target_fields)
        if target_is_field && target_root.kind == .Symbol {
            mapped_target := map_name(target_root.text)
            defer delete(mapped_target)
            target_group, _ = ownership_ir_lookup_owner_group(lowering, mapped_target)
            if target_group != 0 {
                target_prefix = field_path_text(target_fields[:])
            }
        }
    }
    if target_group == owner_group && target_prefix == "" { return }
    for place in lowering.result.places {
        if place.projection.owner_group != owner_group ||
           place.projection.path == "" {
            continue
        }
        target_place := -1
        if target_group != 0 {
            target_path := place.projection.path
            if target_prefix != "" {
                target_path = fmt.tprintf("%s.%s", target_prefix, target_path)
            }
            for candidate in lowering.result.places {
                if candidate.projection.owner_group == target_group &&
                   candidate.projection.path == target_path {
                    target_place = candidate.place
                    break
                }
            }
        }
        _ = ownership_ir_add_event(
            &lowering.result.graph,
            block,
            {
                kind = .Store,
                place = place.place,
                target = target_place,
                span = form.span,
            },
        )
    }
}

ownership_ir_add_tracked_aggregate_events :: proc(
    lowering: ^Ownership_IR_Lowering,
    form: CST_Form,
    block: int,
    kind: Ownership_IR_Event_Kind,
) {
    root, ok_root := ownership_ir_cleanup_arg_root_name(form)
    if !ok_root {
        return
    }
    defer delete(root)
    owner_group, found := ownership_ir_lookup_owner_group(lowering, root)
    if !found {
        return
    }
    for place in lowering.result.places {
        if place.projection.owner_group != owner_group ||
           place.projection.path == "" {
            continue
        }
        _ = ownership_ir_add_event(
            &lowering.result.graph,
            block,
            {
                kind = kind,
                place = place.place,
                span = form.span,
            },
        )
    }
}

ownership_ir_append_conditional_aggregate_cleanup_diagnostic :: proc(
    lowering: ^Ownership_IR_Lowering,
    guard: Parameter_Cleanup_Guard,
    subject: string,
    span: Span,
) {
    for diagnostic in lowering.result.diagnostic_candidates {
        if diagnostic.kind == .Explicit_Aggregate_Cleanup_Conditional &&
           diagnostic.subject == subject && diagnostic.span == span {
            return
        }
    }
    append(
        &lowering.result.diagnostic_candidates,
        Ownership_IR_Diagnostic_Fact{
            kind = .Explicit_Aggregate_Cleanup_Conditional,
            cleanup_guard = guard,
            certainty = .Conservative,
            subject = strings.clone(subject),
            span = span,
        },
    )
}

ownership_ir_add_aggregate_cleanup_events :: proc(
    lowering: ^Ownership_IR_Lowering,
    call: Resolved_Arguments,
    block: int,
    kind: Ownership_IR_Event_Kind,
    conditional := false,
    read_actual := -1,
) {
    if call.decl == nil || (kind != .Destroy && kind != .Schedule_Destroy) { return }
    for item, i in call.actuals {
        if i == read_actual {
            ownership_ir_add_tracked_aggregate_events(lowering, item, block, .Borrow)
            continue
        }
        arg := call_argument(call, i)
        if arg.decl == nil { continue }
        root, ok_root := ownership_ir_cleanup_arg_root_name(item)
        if !ok_root {
            continue
        }
        owner_group, found := ownership_ir_lookup_owner_group(lowering, root)
        if !found {
            delete(root)
            continue
        }
        for place in lowering.result.places {
            if place.projection.owner_group != owner_group ||
               place.projection.path == "" {
                continue
            }
            evidence := argument_storage(lowering.emitter, arg, place.projection.path)
            if evidence.kind == .Unknown { continue }
            definite := evidence.kind != .Conditional_Delete
            // A copied descriptor shares the original allocation but writing
            // through the copy does not update the original cleanup target.
            if kind == .Destroy && len(item.items) == 2 &&
               is_symbol(item.items[0], "addr") && item.items[1].kind == .Symbol &&
               place.name == fmt.tprintf("%s.%s", root, evidence.field) &&
               procedure_replaces_owned_field(lowering.emitter, arg.decl, arg.slot, evidence.field, place.ty) {
                _ = ownership_ir_add_event(&lowering.result.graph, block, {
                    kind = .Refresh, place = place.place, conditional = !definite, span = arg.site,
                })
                continue
            }
            if !definite {
                ownership_ir_append_conditional_aggregate_cleanup_diagnostic(
                    lowering, evidence.guard,
                    place.name,
                    arg.site,
                )
            }
            _ = ownership_ir_add_event(
                &lowering.result.graph,
                block,
                {
                    kind = kind,
                    place = place.place,
                    conditional = conditional || (kind == .Destroy && !definite),
                    span = arg.site,
                },
            )
        }
        delete(root)
    }
}

ownership_ir_form_produces_owned_value :: proc(
    e: ^Emitter,
    form: CST_Form,
) -> bool {
    if form_produces_owned_value(form, e) {
        return true
    }
    if form.kind != .List || len(form.items) == 0 ||
       form.items[0].kind != .Symbol {
        return false
    }
    head := form.items[0].text
    if head == "if" && len(form.items) == 4 {
        return ownership_ir_form_produces_owned_value(e, form.items[2]) &&
               ownership_ir_form_produces_owned_value(e, form.items[3])
    }
    if head == "do" && len(form.items) >= 2 {
        return ownership_ir_form_produces_owned_value(
            e,
            form.items[len(form.items)-1],
        )
    }
    return false
}

ownership_ir_form_owned_value_is_uncertain :: proc(
    e: ^Emitter,
    form: CST_Form,
) -> bool {
    if form.kind != .List || len(form.items) == 0 ||
       form.items[0].kind != .Symbol {
        return false
    }
    head := form.items[0].text
    if head == "if" && len(form.items) == 4 {
        then_owned := ownership_ir_form_produces_owned_value(e, form.items[2])
        else_owned := ownership_ir_form_produces_owned_value(e, form.items[3])
        return then_owned != else_owned ||
               ownership_ir_form_owned_value_is_uncertain(e, form.items[2]) ||
               ownership_ir_form_owned_value_is_uncertain(e, form.items[3])
    }
    if head == "do" && len(form.items) >= 2 {
        return ownership_ir_form_owned_value_is_uncertain(
            e,
            form.items[len(form.items)-1],
        )
    }
    return false
}

ownership_ir_acquire_owned_struct_arg :: proc(
    lowering: ^Ownership_IR_Lowering,
    form: CST_Form,
    item_index: int,
    value: CST_Form,
    binding: Binding,
    scope_places: ^[dynamic]int,
    body: []CST_Form,
    block: int,
) {
    field, ok_field := ownership_ir_struct_field_for_call_arg(
        lowering.emitter,
        form,
        item_index,
    )
    if !ok_field {
        return
    }
    if binding.name != "" &&
       ownership_ir_form_owned_value_is_uncertain(
        lowering.emitter,
        value,
    ) {
        subject := fmt.tprintf("%s.%s", binding.name, field.name)
        append(
            &lowering.result.diagnostic_candidates,
            Ownership_IR_Diagnostic_Fact{
                kind = .Aggregate_Field_Ownership_Uncertain,
                certainty = .Conservative,
                subject = subject,
                span = value.span,
            },
        )
        return
    }
    if !ownership_ir_form_produces_owned_value(
        lowering.emitter,
        value,
    ) {
        return
    }
    place, ok_place := ownership_ir_struct_field_store_place(
        lowering,
        binding,
        field^,
        scope_places,
        body,
    )
    if !ok_place {
        return
    }
    _ = ownership_ir_add_event(
        &lowering.result.graph,
        block,
        {kind = .Acquire, place = place, span = value.span},
    )
}

ownership_ir_lower_nested_struct_arg :: proc(
    lowering: ^Ownership_IR_Lowering,
    form: CST_Form,
    item_index: int,
    value: CST_Form,
    binding: Binding,
    scope_places: ^[dynamic]int,
    body: []CST_Form,
    block: int,
) -> bool {
    if binding.name == "" || value.kind != .List ||
       len(value.items) == 0 || value.items[0].kind != .Symbol {
        return false
    }
    field, ok_field := ownership_ir_struct_field_for_call_arg(
        lowering.emitter,
        form,
        item_index,
    )
    if !ok_field {
        return false
    }
    nested_head := map_name(value.items[0].text)
    defer delete(nested_head)
    nested_decl, ok_nested := find_struct_decl(
        lowering.emitter,
        nested_head,
    )
    if !ok_nested || nested_decl.name != field.ty {
        return false
    }

    nested_name := fmt.tprintf("%s.%s", binding.name, field.name)
    defer delete(nested_name)
    nested_binding := binding
    nested_binding.name = nested_name
    place_start := len(lowering.result.places)
    ownership_ir_lower_call(
        lowering,
        value,
        block,
        nested_binding,
        scope_places,
        body,
    )
    nested_group, has_nested_group := ownership_ir_lookup_owner_group(
        lowering,
        nested_name,
    )
    if !has_nested_group {
        return true
    }
    outer_group := ownership_ir_owner_group_for_binding(
        lowering,
        binding.name,
        binding.target_span,
    )
    ownership_ir_bind_owner_group(
        lowering,
        nested_name,
        binding.target_span,
        outer_group,
    )
    for &place in lowering.result.places[place_start:] {
        if place.projection.owner_group != nested_group {
            continue
        }
        place.projection.owner_group = outer_group
        delete(place.projection.path)
        place.projection.path = ownership_ir_projection_path(
            place.name,
            binding.name,
        )
        return_transfers_owner :=
            aggregate_result_body_transfers_name(
                lowering.emitter,
                body,
                binding.name,
            ) &&
            !aggregate_result_body_before_return_use_is_unsafe(
                lowering.emitter,
                body,
                binding.name,
            ) &&
            !aggregate_result_body_before_return_use_is_unsafe(
                lowering.emitter,
                body,
                place.name,
            )
        place.aggregate_return_transfers_owner = return_transfers_owner
        place.aggregate_cleanup_unsupported =
            place.aggregate_cleanup_unsupported ||
            return_transfers_owner ||
            body_deletes_or_returns_name(
                lowering.emitter,
                body,
                binding.name,
                true,
            ) ||
            body_assigns_name(body, binding.name) ||
            body_assigns_name(body, place.name) ||
            body_contains_result_capture(body, binding.name) ||
            body_contains_result_capture(body, place.name)
    }
    return true
}

ownership_ir_union_arg_owns_place :: proc(
    e: ^Emitter,
    decl: ^Union_Decl,
    lowering: ^Ownership_IR_Lowering,
    place: int,
) -> bool {
    if decl == nil {
        return false
    }
    for shadow_place in lowering.result.places {
        if shadow_place.place != place || shadow_place.ty == "" {
            continue
        }
        for variant in decl.variants {
            if variant.ty == shadow_place.ty {
                return ownership_type_has_destructor(e, variant.ty)
            }
        }
        break
    }
    owned_count := 0
    for variant in decl.variants {
        if ownership_type_has_destructor(e, variant.ty) {
            owned_count += 1
        }
    }
    return owned_count == 1
}

ownership_ir_lower_call :: proc(
    lowering: ^Ownership_IR_Lowering,
    form: CST_Form,
    block: int,
    store_binding := Binding{},
    scope_places: ^[dynamic]int = nil,
    store_body: []CST_Form = nil,
    read_actual := -1,
) {
    if form.kind != .List ||
       len(form.items) == 0 ||
       form.items[0].kind != .Symbol {
        return
    }
    head := map_name(form.items[0].text)
    defer delete(head)
    struct_decl, struct_constructor := find_struct_decl(lowering.emitter, head)
    union_decl, union_constructor := find_union_decl(lowering.emitter, head)
    aggregate_constructor := struct_constructor || union_constructor
    track_struct_fields := struct_constructor &&
                           !type_text_has_managed_lifecycle(
                               lowering.emitter,
                               struct_decl.name,
                           )
    has_tracked_arg := false
    for arg in form.items[1:] {
        if local, addressed := native_cleanup_address(arg); addressed {
            _, has_tracked_arg = ownership_ir_lookup_name(lowering, local)
        } else if arg.kind == .Symbol {
            _, has_tracked_arg = ownership_ir_lookup_name(
                lowering,
                arg.text,
            )
        } else if arg.kind == .List {
            _, has_tracked_arg = ownership_ir_deferred_cleanup_arg_place(
                lowering,
                arg,
            )
        } else if arg.kind == .Brace {
            for pair_index := 1;
                pair_index < len(arg.items);
                pair_index += 2 {
                if arg.items[pair_index].kind != .Symbol {
                    continue
                }
                _, has_tracked_arg = ownership_ir_lookup_name(
                    lowering,
                    arg.items[pair_index].text,
                )
                if has_tracked_arg {
                    break
                }
            }
        }
        if has_tracked_arg {
            break
        }
    }
    if !has_tracked_arg {
        has_tracked_arg = ownership_ir_call_has_tracked_aggregate_arg(
            lowering,
            form,
        )
    }
    args := form.items[1:]
    // Even a call without a visible target needs its named tail for
    // constructors and the lowering of nested argument expressions.
    resolver := lowering.emitter if has_tracked_arg && !aggregate_constructor else nil
    call := direct_arguments(resolver, form)
    if call.decl != nil {
        if concrete, specialized := managed_proc_specialization_for_args(lowering.emitter, call.decl, args); specialized {
            call.decl = concrete
        }
    }
    called_proc := call.decl
    called_contract := Procedure_Ownership_Contract{}
    if called_proc != nil {
        called_contract = procedure_ownership_contract(called_proc, lowering.emitter)
        ownership_ir_add_aggregate_cleanup_events(lowering, call, block, .Destroy, read_actual = read_actual)
    }
    defer procedure_ownership_contract_delete(&called_contract)
    if lowering.inspection != nil {
        inspect_local_append(lowering, form, block)
    }
    hinted := cleanup_name_hint(form.items[0].text, call.decl)
    named_start := call.named_start
    if place, found := ownership_ir_lookup_name(
        lowering,
        form.items[0].text,
    ); found {
        _ = ownership_ir_add_event(
            &lowering.result.graph,
            block,
            {
                kind = .Borrow,
                place = place,
                span = form.items[0].span,
            },
        )
    }
    argument_events_start := len(lowering.result.graph.blocks[block].events)
    for item, item_index in form.items[1:] {
        if lowering.inspection != nil {
            lowering.inspection.destinations[item.span] = form.items[0].span
        }
        if item_index == read_actual {
            ownership_ir_lower_value_uses(lowering, item, block)
            continue
        }
        arg := call_argument(call, item_index)
        if ownership_ir_lower_pointee_cleanup(lowering, arg, item, block, .Destroy, false) { continue }
        hinted_cleanup := false
        if hinted || (lowering.inspection != nil && item.kind == .Symbol && arg.decl != nil &&
                      type_text_is_dynamic_array(arg.decl.params[arg.slot].ty)) {
            fact := argument_storage(lowering.emitter, arg)
            hinted_cleanup = hinted && storage_may_be_cleanup(fact)
            if lowering.inspection != nil { inspect_local_array_argument(lowering, form, fact, block, false) }
        }
        if !aggregate_constructor && inline_text_input(lowering.emitter, form, item_index) {
            for value in item.items[1:] { ownership_ir_lower_value_uses(lowering, value, block, inline_read = true) }
            continue
        }
        if named_start >= 0 && item_index >= named_start {
            named_offset := item_index-named_start
            if named_offset%2 == 0 {
                continue
            }
            if item.kind != .Symbol {
                if !ownership_ir_lower_nested_struct_arg(
                    lowering,
                    form,
                    item_index+1,
                    item,
                    store_binding,
                    scope_places,
                    store_body,
                    block,
                ) {
                    ownership_ir_lower_value_uses(lowering, item, block)
                }
                if track_struct_fields {
                    ownership_ir_acquire_owned_struct_arg(
                        lowering,
                        form,
                        item_index+1,
                        item,
                        store_binding,
                        scope_places,
                        store_body,
                        block,
                    )
                }
                continue
            }
            ownership_ir_lower_borrow_use(
                lowering,
                item.text,
                block,
                item.span,
            )
            place, found := ownership_ir_lookup_name(
                lowering,
                item.text,
            )
            if !found {
                if aggregate_constructor {
                    ownership_ir_store_tracked_aggregate(
                        lowering,
                        item,
                        block,
                    )
                } else if arg.decl != nil {
                    if arg.decl.params[arg.slot].ownership != .Owned &&
                       proc_decl_transfers_param_in_result(lowering.emitter, arg.decl, arg.slot) {
                        ownership_ir_add_tracked_aggregate_events(
                            lowering,
                            item,
                            block,
                            .Transfer,
                        )
                    }
                }
                continue
            }
            event_kind := Ownership_IR_Event_Kind.Borrow
            store_target := -1
            if aggregate_constructor {
                field_ty, known_field_ty := call_arg_expected_type(
                    lowering.emitter,
                    form,
                    item_index+1,
                )
                owns_field := union_constructor &&
                              !known_field_ty &&
                              ownership_ir_union_arg_owns_place(
                                  lowering.emitter,
                                  union_decl,
                                  lowering,
                                  place,
                              )
                if known_field_ty || owns_field {
                    cleanup_scheduled := false
                    for shadow_place in lowering.result.places {
                        if shadow_place.place == place {
                            cleanup_scheduled = shadow_place.cleanup_scheduled
                            break
                        }
                    }
                    owns_field = owns_field || (ownership_type_has_destructor(
                        lowering.emitter,
                        field_ty,
                    ) && !type_text_has_data_lifecycle(lowering.emitter, field_ty))
                    if owns_field && !cleanup_scheduled {
                        event_kind = .Store
                    }
                    if known_field_ty {
                        delete(field_ty)
                    }
                }
                if event_kind == .Store && track_struct_fields {
                    if field, ok_struct_field :=
                        ownership_ir_struct_field_for_call_arg(
                            lowering.emitter,
                            form,
                            item_index+1,
                        ); ok_struct_field {
                        if target, ok_target := ownership_ir_struct_field_store_place(
                            lowering,
                            store_binding,
                            field^,
                            scope_places,
                            store_body,
                        ); ok_target {
                            store_target = target
                        }
                    }
                }
            } else if arg.decl != nil && procedure_ownership_contract_consumes(&called_contract, arg.slot) {
                event_kind = .Destroy if hinted_cleanup else .Transfer
            }
            _ = ownership_ir_add_event(
                &lowering.result.graph,
                block,
                {
                    kind = event_kind,
                    place = place,
                    target = store_target if event_kind == .Store else 0,
                    span = item.span,
                },
            )
            continue
        }
        if item.kind == .List {
            if place, found := ownership_ir_deferred_cleanup_arg_place(
                lowering,
                item,
            ); found {
                root, ok_root := ownership_ir_cleanup_arg_root_name(item)
                if ok_root {
                    ownership_ir_lower_borrow_use(
                        lowering,
                        root,
                        block,
                        item.span,
                    )
                    delete(root)
                }
                event_kind := Ownership_IR_Event_Kind.Borrow
                consumes := arg.decl != nil && procedure_ownership_contract_consumes(&called_contract, arg.slot)
                if consumes {
                    event_kind = .Destroy if hinted_cleanup else .Transfer
                }
                if event_kind == .Borrow {
                    for shadow_place in lowering.result.places {
                        if shadow_place.place == place &&
                           (ownership_ir_place_cleanup_matches_call(
                                shadow_place,
                                head,
                            ) ||
                            (shadow_place.diagnose_unreleased &&
                             hinted_cleanup)) {
                            event_kind = .Destroy
                            break
                        }
                    }
                }
                _ = ownership_ir_add_event(
                    &lowering.result.graph,
                    block,
                    {
                        kind = event_kind,
                        place = place,
                        span = item.span,
                    },
                )
                continue
            }
            if !ownership_ir_lower_nested_struct_arg(
                lowering,
                form,
                item_index+1,
                item,
                store_binding,
                scope_places,
                store_body,
                block,
            ) {
                ownership_ir_lower_call(lowering, item, block)
            }
            if track_struct_fields {
                ownership_ir_acquire_owned_struct_arg(
                    lowering,
                    form,
                    item_index+1,
                    item,
                    store_binding,
                    scope_places,
                    store_body,
                    block,
                )
            }
            continue
        }
        if item.kind == .Brace {
            for pair_index := 0;
                pair_index+1 < len(item.items);
                pair_index += 2 {
                field_name, ok_field := brace_key_name(
                    item.items[pair_index], field = true,
                )
                value := item.items[pair_index+1]
                if value.kind != .Symbol {
                    ownership_ir_lower_value_uses(
                        lowering,
                        value,
                        block,
                    )
                    continue
                }
                ownership_ir_lower_borrow_use(
                    lowering,
                    value.text,
                    block,
                    value.span,
                )
                place, found := ownership_ir_lookup_name(
                    lowering,
                    value.text,
                )
                if !found {
                    continue
                }
                event_kind := Ownership_IR_Event_Kind.Borrow
                if ok_field && called_proc != nil &&
                   procedure_ownership_contract_consumes_name(
                       &called_contract,
                       called_proc,
                       field_name,
                   ) {
                    event_kind = .Transfer
                }
                _ = ownership_ir_add_event(
                    &lowering.result.graph,
                    block,
                    {
                        kind = event_kind,
                        place = place,
                        span = value.span,
                    },
                )
            }
            continue
        }
        if item.kind == .Vector || item.kind == .Set {
            ownership_ir_lower_value_uses(lowering, item, block)
            continue
        }
        if item.kind != .Symbol {
            continue
        }
        ownership_ir_lower_borrow_use(
            lowering,
            item.text,
            block,
            item.span,
        )
        place, found := ownership_ir_lookup_name(lowering, item.text)
        if !found {
            if aggregate_constructor {
                ownership_ir_store_tracked_aggregate(
                    lowering,
                    item,
                    block,
                )
            } else if (form_is_native_append(lowering.emitter, form) && item_index+1 >= 2) ||
                      (arg.decl != nil && arg.decl.params[arg.slot].ownership != .Owned &&
                       proc_decl_transfers_param_in_result(lowering.emitter, arg.decl, arg.slot)) {
                // A native aggregate may have only projected field places,
                // without a place for its root. Passing it through a helper
                // that returns ownership must transfer those fields too.
                ownership_ir_add_tracked_aggregate_events(
                    lowering,
                    item,
                    block,
                    .Transfer,
                )
            }
            continue
        }
        event_kind := Ownership_IR_Event_Kind.Borrow
        for shadow_place in lowering.result.places {
            if shadow_place.place == place &&
               (ownership_ir_place_cleanup_matches_call(
                    shadow_place,
                    head,
                ) ||
                (shadow_place.diagnose_unreleased &&
                 hinted_cleanup)) {
                event_kind = .Destroy
                break
            }
        }
        if event_kind == .Borrow && aggregate_constructor {
            field_ty, known_field_ty := call_arg_expected_type(
                lowering.emitter,
                form,
                item_index+1,
            )
            owns_field := union_constructor &&
                          !known_field_ty &&
                          ownership_ir_union_arg_owns_place(
                              lowering.emitter,
                              union_decl,
                              lowering,
                              place,
                          )
            if known_field_ty || owns_field {
                cleanup_scheduled := false
                for shadow_place in lowering.result.places {
                    if shadow_place.place == place {
                        cleanup_scheduled = shadow_place.cleanup_scheduled
                        break
                    }
                }
                owns_field = owns_field || (ownership_type_has_destructor(
                    lowering.emitter,
                    field_ty,
                ) && !type_text_has_data_lifecycle(lowering.emitter, field_ty))
                if owns_field && !cleanup_scheduled {
                    event_kind = .Store
                }
                if known_field_ty {
                    delete(field_ty)
                }
            }
        }
        if event_kind == .Borrow &&
           form_is_native_append(lowering.emitter, form) &&
           item_index+1 >= 2 {
            event_kind = .Transfer
        }
        if event_kind == .Borrow &&
           ((arg.decl != nil && procedure_ownership_contract_consumes(&called_contract, arg.slot)) ||
            call_arg_targets_owned_param(
                lowering.emitter,
                form,
                item_index+1,
            ) ||
            call_arg_transfers_owned_result(
                lowering.emitter,
                form,
                item_index+1,
            )) {
            event_kind = .Transfer
        }
        store_target := -1
        if event_kind == .Store && track_struct_fields {
            if field, ok_field := ownership_ir_struct_field_for_call_arg(
                lowering.emitter,
                form,
                item_index+1,
            ); ok_field {
                if target, ok_target := ownership_ir_struct_field_store_place(
                    lowering,
                    store_binding,
                    field^,
                    scope_places,
                    store_body,
                ); ok_target {
                    store_target = target
                }
            }
        }
        _ = ownership_ir_add_event(
            &lowering.result.graph,
            block,
            {
                kind = event_kind,
                place = place,
                target = store_target if event_kind == .Store else 0,
                span = item.span,
            },
        )
    }
    if aggregate_constructor {
        // Evaluate every field expression before ownership enters the new
        // aggregate. A later field may still read an earlier field's source.
        // Transfers inside nested calls keep their original evaluation order.
        events := &lowering.result.graph.blocks[block].events
        pending: [dynamic]Ownership_IR_Event
        defer delete(pending)
        write := argument_events_start
        for event in events^[argument_events_start:] {
            deferred := false
            if event.kind == .Store || event.kind == .Transfer {
                for arg in form.items[1:] {
                    if arg.kind == .Symbol && event.span == arg.span {
                        deferred = true
                        break
                    }
                }
            }
            if deferred { append(&pending, event) }
            else { events^[write] = event; write += 1 }
        }
        resize(events, write)
        append(events, ..pending[:])
    }
    when EXTERNAL_OWNERS {
        // Even a call that ends an owner's lifetime can read it in an argument.
        external_lower_end(lowering, form, block)
    }
    // All arguments are read before any reallocation, including a
    // possible read from the old slice in the value being appended.
    if place, grows := ownership_ir_growth_target(lowering, form); grows {
        _ = ownership_ir_add_event(&lowering.result.graph, block, {
            kind = .May_Relocate, place = place, span = form.span,
        })
    } else if call.decl != nil {
        for actual, i in call.actuals {
            name, addressed := native_cleanup_address(actual)
            if !addressed { continue }
            place, tracked := ownership_ir_dynamic_array_place(lowering, name)
            if !tracked || !storage_may_relocate(lowering.emitter, call_argument(call, i)) { continue }
            _ = ownership_ir_add_event(&lowering.result.graph, block, {
                kind = .May_Relocate, place = place, span = form.span,
            })
        }
    }
    _ = ownership_ir_add_event(
        &lowering.result.graph,
        block,
        {kind = .Call, span = form.span},
    )
}

ownership_ir_growth_target :: proc(lowering: ^Ownership_IR_Lowering, form: CST_Form) -> (int, bool) {
    if !storage_native_growth(lowering.emitter, form) { return -1, false }
    target := form.items[1]
    if name, addressed := native_cleanup_address(target); addressed {
        return ownership_ir_dynamic_array_place(lowering, name)
    }
    if target.kind != .Symbol { return -1, false }
    return ownership_ir_dynamic_array_place(lowering, target.text)
}

ownership_ir_dynamic_array_place :: proc(lowering: ^Ownership_IR_Lowering, name: string) -> (int, bool) {
    place, found := ownership_ir_lookup_name(lowering, name)
    if !found || place < 0 || !type_text_is_dynamic_array(lowering.result.places[place].ty) {
        return -1, false
    }
    return place, true
}

ownership_ir_lower_value_uses :: proc(
    lowering: ^Ownership_IR_Lowering,
    form: CST_Form,
    block: int,
    inline_read := false,
) {
    if form.kind == .Symbol {
        ownership_ir_lower_borrow_use(
            lowering,
            form.text,
            block,
            form.span,
        )
        if place, found := ownership_ir_lookup_name(
            lowering,
            form.text,
        ); found {
            _ = ownership_ir_add_event(
                &lowering.result.graph,
                block,
                {kind = .Borrow, place = place, span = form.span, inline_read = inline_read},
            )
        }
        return
    }
    if form.kind == .List {
        if len(form.items) >= 3 && form.items[0].kind == .Symbol &&
           form.items[0].text == "if" {
            ownership_ir_lower_value_uses(
                lowering,
                form.items[1],
                block,
            )
            for branch in form.items[2:] {
                if !ownership_ir_form_never_returns(
                    lowering.emitter,
                    branch,
                ) {
                    ownership_ir_lower_value_uses(
                        lowering,
                        branch,
                        block,
                    )
                }
            }
            return
        }
        ownership_ir_lower_call(lowering, form, block)
        return
    }
    for item in form.items {
        ownership_ir_lower_value_uses(lowering, item, block)
    }
}

ownership_ir_deferred_cleanup_arg_place :: proc(
    lowering: ^Ownership_IR_Lowering,
    form: CST_Form,
) -> (int, bool) {
    if form.kind == .Symbol {
        return ownership_ir_lookup_name(lowering, form.text)
    }
    if source := ownership_ir_forwarded_local(lowering, form); source.kind == .Symbol {
        return ownership_ir_lookup_name(lowering, source.text)
    }
    if form.kind != .List || len(form.items) != 2 ||
       form.items[0].kind != .Symbol {
        return -1, false
    }
    head := form.items[0].text
    if head != "addr" && head != "deref" {
        return -1, false
    }
    return ownership_ir_deferred_cleanup_arg_place(
        lowering,
        form.items[1],
    )
}

ownership_ir_lower_pointee_cleanup :: proc(
    lowering: ^Ownership_IR_Lowering, arg: Call_Argument, item: CST_Form,
    block: int, kind: Ownership_IR_Event_Kind, conditional: bool,
) -> bool {
    if arg.decl == nil { return false }
    name, addressed := native_cleanup_address(item)
    if !addressed || !procedure_deletes_native_pointee(lowering.emitter, arg.decl, arg.decl.params[arg.slot]) { return false }
    place, found := ownership_ir_lookup_name(lowering, name)
    if !found { return false }
    _ = ownership_ir_add_event(&lowering.result.graph, block, {
        kind = kind, place = place, conditional = conditional, span = arg.site,
    })
    return true
}

ownership_ir_schedule_deferred_form :: proc(
    lowering: ^Ownership_IR_Lowering,
    form: CST_Form,
    block: int,
    conditional: bool,
) {
    if form.kind != .List ||
       len(form.items) == 0 ||
       form.items[0].kind != .Symbol {
        return
    }
    raw_head := form.items[0].text
    switch raw_head {
    case "do", "block", "discard":
        for item in form.items[1:] {
            ownership_ir_schedule_deferred_form(
                lowering,
                item,
                block,
                conditional,
            )
        }
        return
    case "if":
        for item in form.items[2:] {
            ownership_ir_schedule_deferred_form(
                lowering,
                item,
                block,
                true,
            )
        }
        return
    }

    head := map_name(raw_head)
    defer delete(head)
    call := direct_arguments(lowering.emitter, form)
    hinted := cleanup_name_hint(raw_head, call.decl)
    ownership_ir_add_aggregate_cleanup_events(lowering, call, block, .Schedule_Destroy, conditional)
    for item, item_index in call.actuals {
        arg := call_argument(call, item_index)
        if ownership_ir_lower_pointee_cleanup(lowering, arg, item, block, .Schedule_Destroy, conditional) { continue }
        place, found := ownership_ir_deferred_cleanup_arg_place(
            lowering,
            item,
        )
        if !found {
            continue
        }
        // Scheduling and the editor share the same declaration, parameter
        // and deletion prefix. A hint alone is never reported as a proof.
        fact := argument_storage(lowering.emitter, arg)
        if lowering.inspection != nil { inspect_local_array_argument(lowering, form, fact, block, true) }
        for shadow_place in lowering.result.places {
            if shadow_place.place != place { continue }
            if !ownership_ir_place_cleanup_matches_call(shadow_place, head) {
                if shadow_place.cleanup_kind == .None && !shadow_place.diagnose_unreleased { continue }
                if head != "delete" &&
                   !(hinted && storage_may_be_cleanup(fact)) &&
                   !(item.kind == .Symbol && fact.kind == .Delete) { continue }
            }
            _ = ownership_ir_add_event(
                &lowering.result.graph,
                block,
                {
                    kind = .Schedule_Destroy,
                    place = place,
                    conditional = conditional,
                    span = item.span,
                },
            )
            break
        }
    }
}

ownership_ir_wrap_scope_exits :: proc(
    lowering: ^Ownership_IR_Lowering,
    body_flow: Ownership_IR_Flow,
    scope_places: []int,
    outer_borrow_count: int,
    scope_span: Span,
) -> Ownership_IR_Flow {
    result := Ownership_IR_Flow{}
    for exit in body_flow.exits {
        boundary := ownership_ir_add_block(&lowering.result.graph)
        _ = ownership_ir_add_successor(
            &lowering.result.graph,
            exit.block,
            boundary,
        )
        if exit.kind != .Return {
            borrow_limit := min(
                outer_borrow_count,
                len(lowering.borrows),
            )
            for borrow_index in 0..<borrow_limit {
                for owner in scope_places {
                    ownership_ir_add_borrow_boundary_event(lowering, boundary, {
                        kind = .Borrow_Owner_Exit,
                        place = lowering.borrows[borrow_index].place,
                        target = owner,
                        span = scope_span if exit.kind == .Fallthrough else exit.span,
                    })
                }
            }
        }
        for place in scope_places {
            // Synthetic fallthrough has no source form of its own. The
            // owning scope is its stable cleanup emission site.
            append(
                &lowering.result.places[place].scope_exits,
                Ownership_IR_Exit{
                    kind = exit.kind,
                    source = exit.source,
                    block = boundary,
                    span = scope_span if exit.kind == .Fallthrough else exit.span,
                    source_form = exit.source_form,
                },
            )
        }
        if exit.kind == .Fallthrough {
            continuation := ownership_ir_add_block(&lowering.result.graph)
            _ = ownership_ir_add_successor(
                &lowering.result.graph,
                boundary,
                continuation,
            )
            ownership_ir_flow_append(
                &result,
                {kind = .Fallthrough, block = continuation},
            )
        } else {
            ownership_ir_flow_append(
                &result,
                {
                    kind = exit.kind,
                    source = exit.source,
                    block = boundary,
                    span = exit.span,
                    source_form = exit.source_form,
                },
            )
        }
    }
    return result
}

ownership_ir_merge_branches :: proc(
    lowering: ^Ownership_IR_Lowering,
    left, right: Ownership_IR_Flow,
) -> Ownership_IR_Flow {
    result := Ownership_IR_Flow{}
    join := -1
    for exit in left.exits {
        if exit.kind == .Fallthrough {
            if join < 0 {
                join = ownership_ir_add_block(&lowering.result.graph)
            }
            _ = ownership_ir_add_successor(
                &lowering.result.graph,
                exit.block,
                join,
            )
        } else {
            ownership_ir_flow_append(&result, exit)
        }
    }
    for exit in right.exits {
        if exit.kind == .Fallthrough {
            if join < 0 {
                join = ownership_ir_add_block(&lowering.result.graph)
            }
            _ = ownership_ir_add_successor(
                &lowering.result.graph,
                exit.block,
                join,
            )
        } else {
            ownership_ir_flow_append(&result, exit)
        }
    }
    if join >= 0 {
        ownership_ir_flow_append(
            &result,
            {kind = .Fallthrough, block = join},
        )
    }
    return result
}

ownership_ir_lower_multiway_branches :: proc(
    lowering: ^Ownership_IR_Lowering,
    branches: []CST_Form,
    block: int,
    can_transfer: bool,
) -> Ownership_IR_Flow {
    result := Ownership_IR_Flow{}
    join := -1
    for branch in branches {
        branch_block := ownership_ir_add_block(&lowering.result.graph)
        inspect_local_arm(lowering.inspection, branch_block, branch.span, "arm")
        _ = ownership_ir_add_successor(
            &lowering.result.graph,
            block,
            branch_block,
        )
        branch_flow := ownership_ir_lower_form(
            lowering,
            branch,
            branch_block,
            can_transfer,
        )
        for exit in branch_flow.exits {
            if exit.kind == .Fallthrough {
                if join < 0 {
                    join = ownership_ir_add_block(&lowering.result.graph)
                }
                _ = ownership_ir_add_successor(
                    &lowering.result.graph,
                    exit.block,
                    join,
                )
            } else {
                ownership_ir_flow_append(&result, exit)
            }
        }
        ownership_ir_flow_delete(&branch_flow)
    }
    if join >= 0 {
        ownership_ir_flow_append(
            &result,
            {kind = .Fallthrough, block = join},
        )
    }
    return result
}

// A for binder is a new value, even when its spelling matches an outer
// owner. Hide the outer name and its field paths only in the body. Keep
// the original places alive so an early return still cleans them up.
ownership_ir_lower_for_body :: proc(
    lowering: ^Ownership_IR_Lowering, binding: CST_Form, body: []CST_Form, block: int,
) -> Ownership_IR_Flow {
    if lowering.inspection != nil { inspect_local_element_loop(lowering, binding, body, block) }
    hidden: [dynamic]string
    defer delete(hidden)
    append_for_shadow_names(binding, &hidden)
    // Most loops introduce fresh names. Only construct a filtered scope
    // when a binder can actually hide a local or parameter.
    shadows := false
    for name in hidden {
        if _, found := lookup_local_type(lowering.emitter, name); found {
            shadows = true
            break
        }
    }
    if !shadows { return ownership_ir_lower_forms(lowering, body, block, false) }

    outer_names := lowering.names
    outer_borrows := lowering.borrows
    outer_groups := lowering.active_owner_group_bindings
    lowering.names, lowering.borrows, lowering.active_owner_group_bindings = nil, nil, nil
    defer {
        delete(lowering.names)
        delete(lowering.borrows)
        delete(lowering.active_owner_group_bindings)
        lowering.names = outer_names
        lowering.borrows = outer_borrows
        lowering.active_owner_group_bindings = outer_groups
    }
    visible :: proc(name: string, hidden: []string) -> bool {
        root := name
        if dot := strings.index(name, "."); dot > 0 { root = name[:dot] }
        return !contains_text(hidden, root)
    }
    for entry in outer_names {
        if visible(entry.name, hidden[:]) { append(&lowering.names, entry) }
    }
    for entry in outer_borrows {
        if visible(entry.name, hidden[:]) { append(&lowering.borrows, entry) }
    }
    for idx in outer_groups {
        if visible(lowering.result.owner_group_bindings[idx].name, hidden[:]) {
            append(&lowering.active_owner_group_bindings, idx)
        }
    }
    push_local_type_scope(lowering.emitter)
    defer pop_local_type_scope(lowering.emitter)
    for name in hidden { bind_local_type(lowering.emitter, name, "") }
    return ownership_ir_lower_forms(lowering, body, block, false)
}

ownership_ir_lower_loop :: proc(
    lowering: ^Ownership_IR_Lowering,
    condition: CST_Form,
    body: []CST_Form,
    block: int,
    is_for := false,
) -> Ownership_IR_Flow {
    header := ownership_ir_add_block(&lowering.result.graph)
    body_entry := ownership_ir_add_block(&lowering.result.graph)
    after_loop := ownership_ir_add_block(&lowering.result.graph)
    _ = ownership_ir_add_successor(&lowering.result.graph, block, header)
    if is_for {
        for part in condition.items[for_source_index(condition):] {
            ownership_ir_lower_value_uses(lowering, part, header)
        }
    } else {
        ownership_ir_lower_value_uses(lowering, condition, header)
    }
    inspect_local_arm(lowering.inspection, body_entry, condition.span, "iteration" if is_for else "true")
    _ = ownership_ir_add_successor(&lowering.result.graph, header, body_entry)
    _ = ownership_ir_add_successor(&lowering.result.graph, header, after_loop)

    body_flow: Ownership_IR_Flow
    if is_for {
        body_flow = ownership_ir_lower_for_body(lowering, condition, body, body_entry)
    } else {
        body_flow = ownership_ir_lower_forms(lowering, body, body_entry, false)
    }
    defer ownership_ir_flow_delete(&body_flow)
    result := ownership_ir_flow_single(after_loop)
    for exit in body_flow.exits {
        switch exit.kind {
        case .Fallthrough, .Continue:
            _ = ownership_ir_add_successor(
                &lowering.result.graph,
                exit.block,
                header,
            )
        case .Break:
            _ = ownership_ir_add_successor(
                &lowering.result.graph,
                exit.block,
                after_loop,
            )
        case .Return:
            ownership_ir_flow_append(&result, exit)
        }
    }
    return result
}

// Return emission disarms automatic cleanup when a native record takes
// the complete allocation. Match that path only for a direct slice field of
// the returned record. A deferred cleanup still runs after the return.
ownership_ir_returned_native_slice :: proc(
    lowering: ^Ownership_IR_Lowering, record: CST_Form, index: int,
) -> bool {
    view := record.items[index]
    head, ok := form_head_symbol_text(view)
    if !ok || (head != "odin-slice" && head != "__kvist_slice") ||
       len(view.items) < 2 || view.items[1].kind != .Symbol ||
       !native_slice_is_complete(view) { return false }
    owner, tracked := ownership_ir_lookup_name(lowering, view.items[1].text)
    if !tracked { return false }
    place := &lowering.result.places[owner]
    if !place.native_slice_source || place.cleanup_scheduled { return false }
    field, found := ownership_ir_struct_field_for_call_arg(lowering.emitter, record, index)
    if !found || !type_text_is_slice(field.ty) ||
       !native_result_carries_name(lowering.emitter, record, place.name) { return false }

    // The binding's allocation proof no longer suffices after replacement
    // or consumption. Explicit defer forms also schedule destruction here.
    for block in lowering.result.graph.blocks {
        for event in block.events {
            if event.place != owner { continue }
            #partial switch event.kind {
            case .Move, .Reassign, .Destroy, .Schedule_Destroy, .Store, .Transfer:
                return false
            }
        }
    }
    return true
}

ownership_ir_lower_borrow_escapes :: proc(
    lowering: ^Ownership_IR_Lowering,
    form: CST_Form,
    block: int,
    direct_result := true,
) {
    if form.kind == .Symbol {
        if borrower, found := ownership_ir_lookup_borrow_name(
            lowering,
            form.text,
        ); found {
            ownership_ir_add_borrow_boundary_event(lowering, block, {
                kind = .Borrow_Escape, place = borrower, target = -1, span = form.span,
            })
        }
        return
    }
    origins: [dynamic]Borrow_Origin
    defer delete(origins)
    ownership_ir_view_sources(lowering, form, &origins)
    for origin in origins {
        if origin.place < 0 { continue }
        _ = ownership_ir_add_event(&lowering.result.graph, block, {
            kind = .Borrow_Escape,
            place = -1 if origin.direct else origin.place,
            target = origin.place if origin.direct else -1,
            inferred_owner = origin.inferred, span = form.span,
        })
    }
    if len(origins) > 0 { return }
    if form.kind == .Vector || form.kind == .Set {
        for item in form.items {
            ownership_ir_lower_borrow_escapes(lowering, item, block, false)
        }
        return
    }
    if form.kind == .Brace {
        for index := 1; index < len(form.items); index += 2 {
            ownership_ir_lower_borrow_escapes(
                lowering,
                form.items[index],
                block,
                false,
            )
        }
        return
    }
    if !form_is_struct_or_union_constructor(lowering.emitter, form) {
        return
    }
    named := keyword_arg_tail_is_syntax(form.items[1:], 0)
    for arg, index in form.items[1:] {
        if named && index%2 == 0 { continue }
        if direct_result && ownership_ir_returned_native_slice(lowering, form, index+1) { continue }
        ownership_ir_lower_borrow_escapes(lowering, arg, block, false)
    }
}

ownership_ir_form_never_returns :: proc(
    e: ^Emitter,
    form: CST_Form,
    depth := 0,
) -> bool {
    if e == nil || depth > 16 || form.kind != .List ||
       len(form.items) == 0 || form.items[0].kind != .Symbol {
        return false
    }
    head := form.items[0].text
    switch head {
    case "do", "block":
        for item in form.items[1:] {
            if ownership_ir_form_never_returns(e, item, depth+1) {
                return true
            }
        }
        return false
    case "let":
        if len(form.items) < 3 {
            return false
        }
        for item in form.items[2:] {
            if ownership_ir_form_never_returns(e, item, depth+1) {
                return true
            }
        }
        return false
    case "if":
        return len(form.items) >= 4 &&
               ownership_ir_form_never_returns(e, form.items[2], depth+1) &&
               ownership_ir_form_never_returns(e, form.items[3], depth+1)
    }
    if imported_interop_call_matches(e, head, "core:os", "exit") {
        return true
    }
    mapped_head := map_name(head)
    defer delete(mapped_head)
    proc_decl, found := find_proc_decl(e, mapped_head)
    if !found || len(proc_decl.body) == 0 {
        return false
    }
    for item in proc_decl.body {
        if ownership_ir_form_never_returns(e, item, depth+1) {
            return true
        }
    }
    return false
}

// Native map insertion copies a string descriptor, including through a
// pointer. A lookup alone never publishes the key. Keep explicit cleanup
// under caller control, including disposal of a duplicate lookup key.
ownership_ir_lower_index_storage :: proc(lowering: ^Ownership_IR_Lowering, dst: CST_Form, block: int) {
    table, pointer := indexed_map_target(dst)
    if len(dst.items) != 3 || dst.items[2].kind != .Symbol { return }
    key := dst.items[2]
    place, tracked := ownership_ir_lookup_name(lowering, key.text)
    if !tracked || place < 0 { return }
    source := lowering.result.places[place]
    if source.automatic_cleanup != .Native || !type_text_is_string(source.ty) { return }
    ty, known := obvious_form_type(lowering.emitter, table)
    if !known { return }
    if pointer { ty = strings.trim_prefix(ty, "^") }
    if !type_text_is_map(resolved_zero_type_text(lowering.emitter, ty, preserve_distinct = true)) { return }
    _ = ownership_ir_add_event(&lowering.result.graph, block, {
        kind = .Retain_Storage, place = place, span = key.span,
    })
}

ownership_ir_lower_form :: proc(
    lowering: ^Ownership_IR_Lowering,
    form: CST_Form,
    block: int,
    can_transfer: bool,
) -> Ownership_IR_Flow {
    if form.kind == .List {
        if source := ownership_ir_forwarded_local(lowering, form); source.kind == .Symbol {
            return ownership_ir_lower_form(lowering, source, block, can_transfer)
        }
    }
    if form.kind == .Symbol {
        if can_transfer {
            ownership_ir_lower_borrow_escapes(lowering, form, block)
            ownership_ir_add_aggregate_return_events(
                lowering,
                form.text,
                block,
                form.span,
            )
        }
        if !can_transfer {
            ownership_ir_lower_borrow_use(
                lowering,
                form.text,
                block,
                form.span,
            )
        }
        if place, found := ownership_ir_lookup_name(lowering, form.text); found {
            kind := Ownership_IR_Event_Kind.Return if can_transfer else .Borrow
            _ = ownership_ir_add_event(
                &lowering.result.graph,
                block,
                {kind = kind, place = place, span = form.span},
            )
        }
        return ownership_ir_tail_flow(block, form, can_transfer)
    }
    if form.kind != .List || len(form.items) == 0 || form.items[0].kind != .Symbol {
        if can_transfer && ownership_ir_returns_data_literal(lowering, form, 0) {
            ownership_ir_lower_value_uses(lowering, form, block)
        } else if can_transfer {
            ownership_ir_lower_borrow_escapes(lowering, form, block)
            ownership_ir_add_composite_return_events(lowering, form, block)
        } else {
            ownership_ir_lower_discarded_result(lowering, form, block)
        }
        return ownership_ir_tail_flow(block, form, can_transfer)
    }

    head := form.items[0].text
    switch head {
    case "quote", "quasiquote", "fn":
        return ownership_ir_tail_flow(block, form, can_transfer)
    case "do", "block":
        if len(form.items) == 1 {
            return ownership_ir_flow_single(
                block,
                .Return if can_transfer else .Fallthrough,
            )
        }
        return ownership_ir_lower_forms(
            lowering,
            form.items[1:],
            block,
            can_transfer,
        )
    case "let":
        if len(form.items) < 3 {
            return ownership_ir_flow_single(block)
        }
        bindings, _, ok_bindings := parse_let_bindings(form.items[1])
        if !ok_bindings {
            return ownership_ir_flow_single(block)
        }
        defer delete(bindings)
        outer := lowering.deferred_slice_scope
        if deferred_slice_exchange(lowering.emitter, form, bindings[:], outer) {
            // A complete exchange reads both old values but leaves both
            // cleanup duties live. Neither assignment is an escaping store.
            ownership_ir_lower_value_uses(lowering, bindings[0].value, block)
            ownership_ir_lower_value_uses(lowering, form.items[2].items[2], block)
            return ownership_ir_flow_single(block)
        }
        push_local_type_scope(lowering.emitter)
        defer pop_local_type_scope(lowering.emitter)
        name_start := len(lowering.names)
        borrow_start := len(lowering.borrows)
        owner_group_binding_start := len(lowering.active_owner_group_bindings)
        scope_places: [dynamic]int
        defer delete(scope_places)
        outer_places := lowering.current_scope_places
        lowering.current_scope_places = &scope_places
        defer lowering.current_scope_places = outer_places
        binding_block := block
        for binding, binding_index in bindings {
            binding_block = ownership_ir_lower_binding(
                lowering,
                binding,
                bindings[:],
                binding_index,
                form.items[2:],
                binding_block,
                &scope_places,
            )
            bind_obvious_binding_types(lowering.emitter, binding)
        }
        deferred := 0
        for binding in bindings { if binding.deferred_delete { deferred += 1 } }
        lowering.deferred_slice_scope = bindings[:] if deferred >= 2 else visible_deferred_slice_scope(outer, bindings[:])
        defer lowering.deferred_slice_scope = outer
        body_flow: Ownership_IR_Flow
        if can_transfer && local_slice_result(lowering.emitter, bindings[:], form.items[2:]) == .Complete {
            // The direct full slice transfers the allocation just like
            // returning its local owner. Its bounds perform no evaluation.
            tail := form.items[2]
            explicit := is_symbol(tail.items[0], "return")
            view := tail.items[1] if explicit else tail
            body_flow = ownership_ir_lower_form(lowering, view.items[1], binding_block, true)
            body_flow.exits[0].source_form = tail
            body_flow.exits[0].span = tail.span
            body_flow.exits[0].source = .Explicit if explicit else .Tail
        } else {
            body_flow = ownership_ir_lower_forms(lowering, form.items[2:], binding_block, can_transfer)
        }
        when CORE_COLLECTIONS {
            ownership_ir_check_reduction_escape(lowering, bindings[:], form.items[2:], can_transfer)
        }
        result := Ownership_IR_Flow{}
        if len(scope_places) == 0 {
            result = body_flow
            body_flow = {}
        } else {
            result = ownership_ir_wrap_scope_exits(
                lowering,
                body_flow,
                scope_places[:],
                borrow_start,
                form.span,
            )
        }
        ownership_ir_flow_delete(&body_flow)
        for index := name_start; index < len(lowering.names); index += 1 {
            delete(lowering.names[index].name)
        }
        resize(&lowering.names, name_start)
        for index := borrow_start; index < len(lowering.borrows); index += 1 {
            delete(lowering.borrows[index].name)
        }
        resize(&lowering.borrows, borrow_start)
        resize(
            &lowering.active_owner_group_bindings,
            owner_group_binding_start,
        )
        return result
    case "if":
        if len(form.items) < 3 {
            return ownership_ir_flow_single(block)
        }
        ownership_ir_lower_value_uses(lowering, form.items[1], block)
        then_block := ownership_ir_add_block(&lowering.result.graph)
        else_block := ownership_ir_add_block(&lowering.result.graph)
        inspect_local_arm(lowering.inspection, then_block, form.items[1].span, "true")
        inspect_local_arm(lowering.inspection, else_block, form.items[1].span, "false")
        _ = ownership_ir_add_successor(&lowering.result.graph, block, then_block)
        _ = ownership_ir_add_successor(&lowering.result.graph, block, else_block)
        then_flow := ownership_ir_lower_form(
            lowering,
            form.items[2],
            then_block,
            can_transfer,
        )
        defer ownership_ir_flow_delete(&then_flow)
        else_flow := ownership_ir_flow_single(
            else_block,
            .Return if can_transfer else .Fallthrough,
        )
        defer ownership_ir_flow_delete(&else_flow)
        if len(form.items) >= 4 {
            ownership_ir_flow_delete(&else_flow)
            else_flow = ownership_ir_lower_form(
                lowering,
                form.items[3],
                else_block,
                can_transfer,
            )
        }
        return ownership_ir_merge_branches(lowering, then_flow, else_flow)
    case "type-case", "match":
        if len(form.items) < 4 {
            return ownership_ir_flow_single(block)
        }
        ownership_ir_lower_value_uses(lowering, form.items[1], block)
        branches: [dynamic]CST_Form
        defer delete(branches)
        for branch_index := 3;
            branch_index < len(form.items)-1;
            branch_index += 2 {
            append(&branches, form.items[branch_index])
        }
        append(&branches, form.items[len(form.items)-1])
        return ownership_ir_lower_multiway_branches(
            lowering,
            branches[:],
            block,
            can_transfer,
        )
    case "while":
        if len(form.items) < 3 {
            return ownership_ir_flow_single(block)
        }
        return ownership_ir_lower_loop(
            lowering,
            form.items[1],
            form.items[2:],
            block,
        )
    case "for":
        if len(form.items) < 3 || form.items[1].kind != .Vector {
            return ownership_ir_flow_single(block)
        }
        binding := form.items[1]
        return ownership_ir_lower_loop(
            lowering,
            binding,
            form.items[2:],
            block,
            is_for = true,
        )
    case "return":
        for item, slot in form.items[1:] {
            if !ownership_ir_returns_data_literal(lowering, item, slot) {
                ownership_ir_lower_borrow_escapes(lowering, item, block)
            }
            if item.kind != .Symbol {
                ownership_ir_lower_value_uses(lowering, item, block)
            }
        }
        // Return operands are all evaluated before their values leave the
        // procedure. Record their reads first so a value returned in an early
        // slot may still be used to compute a later slot.
        for item, slot in form.items[1:] {
            if ownership_ir_returns_data_literal(lowering, item, slot) { continue }
            if item.kind != .Symbol {
                ownership_ir_add_composite_return_events(
                    lowering,
                    item,
                    block,
                )
                continue
            }
            ownership_ir_add_aggregate_return_events(
                lowering,
                item.text,
                block,
                item.span,
                explicit_return = true,
            )
            if place, found := ownership_ir_lookup_name(lowering, item.text); found {
                _ = ownership_ir_add_event(
                    &lowering.result.graph,
                    block,
                    {kind = .Return, place = place, span = item.span},
                )
            }
        }
        return ownership_ir_flow_single(
            block,
            .Return,
            form.span,
            form,
            .Explicit,
        )
    case "discard":
        for item in form.items[1:] {
            ownership_ir_lower_value_uses(lowering, item, block)
            ownership_ir_lower_discarded_result(lowering, item, block)
        }
        return ownership_ir_flow_single(block)
    case "break":
        return ownership_ir_flow_single(
            block,
            .Break,
            form.span,
            form,
            .Explicit,
        )
    case "continue":
        return ownership_ir_flow_single(
            block,
            .Continue,
            form.span,
            form,
            .Explicit,
        )
    case "set!":
        if len(form.items) == 3 {
            ownership_ir_lower_index_storage(lowering, form.items[1], block)
            target := -1
            found_target := false
            borrow_target := -1
            found_borrow_target := false
            if form.items[1].kind == .Symbol {
                target, found_target = ownership_ir_lookup_name(
                    lowering,
                    form.items[1].text,
                )
                borrow_target, found_borrow_target =
                    ownership_ir_lookup_borrow_name(
                        lowering,
                        form.items[1].text,
                    )
            }
            if lowering.inspection != nil {
                lowering.inspection.destinations[form.items[2].span] = form.items[1].span
                if found_borrow_target || found_target {
                    append(&lowering.inspection.writes, Inspected_Local_Write{
                        place = borrow_target if found_borrow_target else target,
                        block = block, value = form.items[2].span, target = form.items[1].span,
                    })
                }
            }
            // Whole-record assignment can replace fields independently of
            // whether the replacement has a known cleanup contract. For
            // tracked sources Store below copies the actual liveness, so
            // a moved-from field must stay dead at the destination.
            replace_fields := !found_target && form.items[1].kind == .Symbol &&
                              ownership_ir_has_owner_group(lowering, form.items[1].text)
            if form.items[2].kind == .Symbol {
                source, found_source := ownership_ir_lookup_name(
                    lowering,
                    form.items[2].text,
                )
                if found_source && (!found_target || target != source) {
                    _ = ownership_ir_add_event(
                        &lowering.result.graph,
                        block,
                        {
                            kind = .Store,
                            place = source,
                            target = -1,
                            span = form.items[2].span,
                        },
                    )
                } else if !found_source {
                    // Native structs can own tracked field places without
                    // having a root place. Assignment moves those fields to
                    // the destination, just as storing a constructor does.
                    if replace_fields && !ownership_ir_has_owner_group(lowering, form.items[2].text) {
                        ownership_ir_add_tracked_aggregate_events(lowering, form.items[1], block, .Replace_Value)
                    }
                    ownership_ir_store_tracked_aggregate(
                        lowering, form.items[2], block, form.items[1],
                    )
                }
            } else {
                ownership_ir_lower_value_uses(
                    lowering,
                    form.items[2],
                    block,
                )
                if replace_fields {
                    // Only a direct producer is known to replace the value.
                    // A control expression could yield the old record itself.
                    if head, call := form_head_symbol_text(form.items[2]); call {
                        _, decl, _ := resolve_proc_call_decl(lowering.emitter, head)
                        if _, record := proc_single_struct_return(lowering.emitter, decl); record {
                            ownership_ir_add_tracked_aggregate_events(lowering, form.items[1], block, .Replace_Value)
                        }
                    }
                }
            }
            if found_target {
                _ = ownership_ir_add_event(
                    &lowering.result.graph,
                    block,
                    {
                        kind = .Reassign,
                        place = target,
                        known_empty_buffer = ownership_ir_empty_buffer(
                            lowering, form.items[2], lowering.result.places[target].name,
                        ),
                        span = form.items[1].span,
                    },
                )
            }
            if found_borrow_target && !lowering.result.places[borrow_target].local_array_storage {
                // Bare vectors inherit the destination type in set!, just
                // as they do in a typed binding or a struct constructor.
                typed_slice := strings.index_byte(form.items[1].text, '.') > 0
                if !typed_slice && form.items[2].kind == .Vector {
                    if ty, known := obvious_form_type(lowering.emitter, form.items[1]); known {
                        typed_slice = type_text_is_slice(ty)
                    }
                }
                last := ownership_ir_lower_borrow_value(
                    lowering, borrow_target, form.items[2], block, typed_slice,
                )
                return ownership_ir_flow_single(last)
            }
        }
        return ownership_ir_flow_single(block)
    case "delete":
        for arg in form.items[1:] {
            if lowering.inspection != nil && arg.kind == .Symbol && !form.items[0].local_call &&
               native_call_is_unshadowed(lowering.emitter, form.items[0]) {
                if place, found := ownership_ir_lookup_name(lowering, arg.text); found {
                    inspect_local_container_delete(lowering, place, block, arg.span, false)
                }
            }
            item := ownership_ir_forwarded_local(lowering, arg)
            ownership_ir_lower_borrow_delete(lowering, item, block)
            if item.kind != .Symbol {
                continue
            }
            if place, found := ownership_ir_lookup_name(lowering, item.text); found {
                _ = ownership_ir_add_event(
                    &lowering.result.graph,
                    block,
                    {kind = .Destroy, place = place, span = item.span},
                )
            }
        }
        return ownership_ir_flow_single(block)
    case "defer", "errdefer":
        for item in form.items[1:] {
            ownership_ir_schedule_deferred_form(
                lowering,
                item,
                block,
                head == "errdefer",
            )
        }
        return ownership_ir_flow_single(block)
    }
    ownership_ir_lower_call(lowering, form, block)
    if ownership_ir_form_never_returns(lowering.emitter, form) {
        return ownership_ir_flow_single(
            block,
            .Return,
            form.span,
            form,
            .Synthetic,
        )
    }
    if can_transfer {
        ownership_ir_lower_borrow_escapes(lowering, form, block)
    }
    if can_transfer &&
       form_value_arity(lowering.emitter, form) == .Single {
        ownership_ir_add_composite_return_events(
            lowering,
            form,
            block,
        )
        return ownership_ir_tail_flow(block, form, true)
    }
    if !can_transfer {
        ownership_ir_lower_discarded_result(lowering, form, block)
    }
    return ownership_ir_flow_single(
        block,
        .Return if can_transfer else .Fallthrough,
    )
}

ownership_ir_lower_forms :: proc(
    lowering: ^Ownership_IR_Lowering,
    forms: []CST_Form,
    block: int,
    can_transfer_final: bool,
) -> Ownership_IR_Flow {
    current := ownership_ir_flow_single(block)
    for form, index in forms {
        next := Ownership_IR_Flow{}
        for exit in current.exits {
            if exit.kind != .Fallthrough {
                ownership_ir_flow_append(&next, exit)
                continue
            }
            lowered := ownership_ir_lower_form(
                lowering,
                form,
                exit.block,
                can_transfer_final && index == len(forms)-1,
            )
            for lowered_exit in lowered.exits {
                ownership_ir_flow_append(&next, lowered_exit)
            }
            ownership_ir_flow_delete(&lowered)
        }
        ownership_ir_flow_delete(&current)
        current = next
    }
    return current
}

ownership_ir_lower_proc :: proc(
    e: ^Emitter,
    decl: ^Proc_Decl,
    inspection: ^Inspected_Local_Flow = nil,
) -> Ownership_IR_Shadow_Proc {
    return_count := 0
    #partial switch decl.returns.kind {
    case .Single:
        return_count = 1
    case .Named:
        return_count = len(decl.returns.named)
    case .None:
    }
    lowering := Ownership_IR_Lowering{
        decl = decl,
        unscanned_body = decl.body[:],
        inspection = inspection,
        emitter = e,
        result = {
            name = strings.clone(decl.name),
            return_count = return_count,
            graph = {entry = 0},
        },
    }
    defer ownership_ir_lowering_delete(&lowering)
    entry := ownership_ir_add_block(&lowering.result.graph)
    flow := ownership_ir_lower_forms(
        &lowering,
        decl.body[:],
        entry,
        decl.returns.kind != .None,
    )
    ownership_ir_flow_delete(&flow)
    enable_record_exit_cleanup(e, decl, &lowering.result)
    return lowering.result
}

ownership_ir_plan_proc :: proc(
    e: ^Emitter,
    decl: ^Proc_Decl,
) -> (
    Ownership_IR_Shadow_Proc,
    Ownership_IR_Cleanup_Plan,
    Compile_Error,
    bool,
) {
    inspection: Inspected_Local_Flow
    inspect := e != nil && inspecting_local_source(e)
    shadow := ownership_ir_lower_proc(e, decl, &inspection if inspect else nil)
    analysis := ownership_ir_analyze(shadow.graph)
    ownership_ir_enable_safe_aggregate_reassign_cleanup(&shadow, analysis)
    plan := ownership_ir_build_cleanup_plan(shadow, analysis)
    needs_value_liveness := false
    for place in shadow.places {
        if place.diagnose_use_after_transfer ||
           place.diagnose_discarded_result {
            needs_value_liveness = true
            break
        }
    }
    if needs_value_liveness {
        value_analysis := ownership_ir_analyze_value_liveness(shadow.graph)
        ownership_ir_append_value_diagnostics(
            shadow,
            value_analysis,
            &plan,
        )
        ownership_ir_analysis_delete(&value_analysis)
    }
    borrow_analysis := ownership_ir_analyze_borrows(shadow.graph)
    ownership_ir_append_borrow_diagnostics(
        shadow,
        borrow_analysis,
        &plan,
    )
    ownership_ir_borrow_analysis_delete(&borrow_analysis)
    verification_message, verified := ownership_ir_verify_cleanup_plan(
        shadow,
        analysis,
        plan,
    )
    if !verified {
        plan.valid = false
        ownership_ir_analysis_delete(&analysis)
        return shadow, plan, Compile_Error{
            message = fmt.tprintf(
                "internal ownership plan verification failed in %s: %s",
                decl.name,
                verification_message,
            ),
        }, false
    }
    if inspect {
        inspect_local_plan(e.local_inspection, shadow, analysis, plan, inspection)
    }
    ownership_ir_analysis_delete(&analysis)
    return shadow, plan, {}, true
}

ownership_ir_scope_exit_matches_action :: proc(
    exit: Ownership_IR_Exit,
    action: Ownership_IR_Cleanup_Action,
) -> bool {
    return exit.block == action.block &&
           exit.kind == action.exit_kind &&
           exit.source == action.exit_source &&
           exit.span == action.span
}

ownership_ir_verify_cleanup_place :: proc(
    result: Ownership_IR_Shadow_Proc,
    analysis: Ownership_IR_Analysis,
    plan: Ownership_IR_Cleanup_Plan,
    place: Ownership_IR_Shadow_Place,
) -> (string, bool) {
    if place.place < 0 || place.place >= result.graph.place_count {
        return fmt.tprintf("place %s has invalid index %d", place.name, place.place), false
    }
    if place.projection.owner_group != 0 &&
       !ownership_ir_owner_group_is_valid(
           result,
           place.projection.owner_group,
       ) {
        return fmt.tprintf(
            "place %s has invalid owner group %d",
            place.name,
            place.projection.owner_group,
        ), false
    }
    if place.projection.path != "" && place.projection.owner_group == 0 {
        return fmt.tprintf(
            "place %s has a projection path without an owner group",
            place.name,
        ), false
    }
    #partial switch place.cleanup_kind {
    case .Call:
        if place.cleanup_head == "" {
            return fmt.tprintf("place %s has call cleanup without a target", place.name), false
        }
    case .Value:
        if place.ty == "" {
            return fmt.tprintf("place %s has value cleanup without a type", place.name), false
        }
    case .Owned_Union_Result:
        if place.cleanup_result_index < 0 ||
           place.cleanup_result_index >= place.cleanup_result_count {
            return fmt.tprintf("place %s has invalid union cleanup metadata", place.name), false
        }
    case .None:
    }

    if place.cleanup_kind == .None && !place.diagnose_unreleased {
        for action in plan.actions {
            if action.place == place.place {
                return fmt.tprintf(
                    "untracked place %s has a cleanup action",
                    place.name,
                ), false
            }
        }
        return "", true
    }

    for exit in place.scope_exits {
        match_count := 0
        for action in plan.actions {
            if action.place == place.place &&
               ownership_ir_scope_exit_matches_action(exit, action) {
                match_count += 1
            }
        }
        if match_count != 1 {
            return fmt.tprintf(
                "place %s exit block %d has %d cleanup actions",
                place.name,
                exit.block,
                match_count,
            ), false
        }
    }

    // A defer covers only exits reached after its registration. Early exits
    // can still need cleanup; validate each boundary against its entry fact.
    for action in plan.actions {
        if action.place != place.place {
            continue
        }
        if action.block < 0 || action.block >= len(result.graph.blocks) ||
           action.block >= len(analysis.blocks) {
            return fmt.tprintf(
                "place %s action has invalid block %d",
                place.name,
                action.block,
            ), false
        }
        boundary_count := 0
        for exit in place.scope_exits {
            if ownership_ir_scope_exit_matches_action(exit, action) {
                boundary_count += 1
            }
        }
        if boundary_count != 1 {
            return fmt.tprintf(
                "place %s action in block %d has %d matching exits",
                place.name,
                action.block,
                boundary_count,
            ), false
        }
        block_facts := analysis.blocks[action.block]
        if action.reachable != block_facts.reachable {
            return fmt.tprintf(
                "place %s action reachability disagrees with block %d",
                place.name,
                action.block,
            ), false
        }
        expected_need := Ownership_IR_Cleanup_Need.None
        if block_facts.reachable {
            if place.place >= len(block_facts.entry) {
                return fmt.tprintf(
                    "place %s has no entry fact in block %d",
                    place.name,
                    action.block,
                ), false
            }
            expected_need = ownership_ir_cleanup_need(
                block_facts.entry[place.place],
            )
        }
        if action.need != expected_need {
            return fmt.tprintf(
                "place %s action in block %d has cleanup need %s, expected %s",
                place.name,
                action.block,
                ownership_ir_cleanup_need_text(action.need),
                ownership_ir_cleanup_need_text(expected_need),
            ), false
        }
    }
    return "", true
}

ownership_ir_verify_cleanup_plan :: proc(
    result: Ownership_IR_Shadow_Proc,
    analysis: Ownership_IR_Analysis,
    plan: Ownership_IR_Cleanup_Plan,
) -> (string, bool) {
    if !analysis.valid || !analysis.converged {
        return "ownership dataflow is invalid or did not converge", false
    }
    if !plan.valid {
        return "cleanup plan is marked invalid", false
    }
    if len(result.graph.blocks) != len(analysis.blocks) {
        return "analysis block count differs from the ownership graph", false
    }
    if result.graph.place_count < 0 ||
       len(result.places) != result.graph.place_count {
        return "ownership metadata count differs from the ownership graph", false
    }
    seen_places := make([]bool, result.graph.place_count)
    defer delete(seen_places)
    for place in result.places {
        if place.place < 0 || place.place >= len(seen_places) {
            return fmt.tprintf("place %s is outside the ownership graph", place.name), false
        }
        if seen_places[place.place] {
            return fmt.tprintf("ownership place %d is defined more than once", place.place), false
        }
        seen_places[place.place] = true
        message, ok := ownership_ir_verify_cleanup_place(
            result,
            analysis,
            plan,
            place,
        )
        if !ok {
            return message, false
        }
    }
    for action, action_index in plan.actions {
        if action.place < 0 || action.place >= len(seen_places) ||
           !seen_places[action.place] {
            return fmt.tprintf(
                "cleanup action %d references unknown place %d",
                action_index,
                action.place,
            ), false
        }
        for previous in plan.actions[:action_index] {
            if previous.place == action.place &&
               previous.block == action.block {
                return fmt.tprintf(
                    "cleanup actions for place %d duplicate block %d",
                    action.place,
                    action.block,
                ), false
            }
        }
    }
    return "", true
}

ownership_ir_reassignments_start_dead :: proc(
    result: Ownership_IR_Shadow_Proc,
    analysis: Ownership_IR_Analysis,
    place: int,
) -> bool {
    found := false
    for block, block_index in result.graph.blocks {
        if block_index >= len(analysis.blocks) ||
           !analysis.blocks[block_index].reachable {
            continue
        }
        facts: [dynamic]Ownership_IR_Live_Fact
        ownership_ir_copy_facts(&facts, analysis.blocks[block_index].entry[:])
        valid := true
        for event in block.events {
            if event.kind == .Reassign && event.place == place {
                found = true
                if place < 0 || place >= len(facts) ||
                   facts[place].may_live {
                    delete(facts)
                    return false
                }
            }
            ownership_ir_apply_event(event, &facts, &valid)
        }
        delete(facts)
        if !valid {
            return false
        }
    }
    return found
}

ownership_ir_enable_safe_aggregate_reassign_cleanup :: proc(
    result: ^Ownership_IR_Shadow_Proc,
    analysis: Ownership_IR_Analysis,
) {
    if result == nil || !analysis.valid || !analysis.converged {
        return
    }
    for &place in result.places {
        if !place.aggregate_cleanup_reassign_only ||
           !ownership_ir_reassignments_start_dead(result^, analysis, place.place) {
            continue
        }
        place.aggregate_cleanup_unsupported = false
    }
}

ownership_ir_event_requires_live_value :: proc(
    kind: Ownership_IR_Event_Kind,
) -> bool {
    #partial switch kind {
    case .Borrow, .Copy, .Move, .Store, .Retain_Storage, .Destroy, .Refresh, .Transfer, .Return:
        return true
    case .Acquire, .Reassign, .Replace_Value, .Schedule_Destroy, .Discard, .Call, .May_Relocate,
         .Borrow_Assign, .Borrow_Copy, .Borrow_Clear, .Borrow_Escape,
         .Borrow_Use, .Borrow_Delete, .Borrow_Owner_Exit:
        return false
    }
    return false
}

ownership_ir_owner_released_at_boundary :: proc(
    result: Ownership_IR_Shadow_Proc,
    plan: Ownership_IR_Cleanup_Plan,
    owner, block: int,
) -> bool {
    for action in plan.actions {
        if action.place == owner && action.block == block &&
           action.reachable && action.need != .None {
            return true
        }
    }
    for place in result.places {
        if place.place == owner && (place.cleanup_scheduled || place.local_array_storage) {
            return true
        }
    }
    for graph_block in result.graph.blocks {
        for event in graph_block.events {
            if event.kind == .Schedule_Destroy && event.place == owner {
                return true
            }
        }
    }
    return false
}

ownership_ir_append_borrowed_escape_diagnostic :: proc(
    result: Ownership_IR_Shadow_Proc,
    plan: ^Ownership_IR_Cleanup_Plan,
    owner: int,
    span: Span,
    definite := false,
) -> bool {
    if plan == nil || owner < 0 {
        return false
    }
    for place in result.places {
        if place.place != owner ||
           (place.borrowed_provenance && !place.local_array_storage) || place.name == "" {
            continue
        }
        kind := Ownership_IR_Diagnostic_Kind.Borrowed_Escape
        if place.local_array_storage { kind = .Local_Storage_Escape }
        for diagnostic in plan.diagnostics {
            if diagnostic.kind == kind &&
               diagnostic.subject == place.name &&
               diagnostic.span == span {
                return true
            }
        }
        append(&plan.diagnostics, Ownership_IR_Diagnostic_Fact{
            kind = kind,
            origin = place.span,
            certainty = .Definite if place.local_array_storage && definite else .Conservative,
            subject = strings.clone(place.name),
            span = span,
        })
        return true
    }
    return false
}

ownership_ir_append_borrowed_use_after_destroy_diagnostic :: proc(
    result: Ownership_IR_Shadow_Proc,
    plan: ^Ownership_IR_Cleanup_Plan,
    invalid_owners: []bool,
    invalid_fact: Ownership_IR_Borrow_Invalid_Fact,
    borrower, place_count: int,
    span: Span,
) -> bool {
    if plan == nil || !invalid_fact.may_invalid ||
       borrower < 0 || borrower >= place_count {
        return false
    }
    owner := -1
    start := borrower*place_count
    if start >= 0 && start+place_count <= len(invalid_owners) {
        for invalid, candidate in invalid_owners[start:start+place_count] {
            if invalid {
                owner = candidate
                break
            }
        }
    }
    if owner < 0 {
        return false
    }
    for place in result.places {
        if place.place != owner || (place.borrowed_provenance && !place.external_owner) ||
           place.name == "" {
            continue
        }
        append(&plan.diagnostics, Ownership_IR_Diagnostic_Fact{
            kind = .Borrowed_Use_After_Destroy,
            certainty = .Definite if invalid_fact.must_invalid else .Conservative,
            subject = strings.clone(place.name),
            span = span,
        })
        return true
    }
    return false
}

// External borrows use their own row as an unknown owner. They must
// not hide a known local on another path. Prefer storage that expires
// even without a destructor. Only a unique, proven origin is definite.
ownership_ir_borrow_origin :: proc(
    result: Ownership_IR_Shadow_Proc,
    owners: []bool,
    fact: Ownership_IR_Borrow_Fact,
    borrower: int,
) -> (int, bool) {
    count := result.graph.place_count
    start := borrower*count
    if start < 0 || start+count > len(owners) { return -1, false }
    definite := fact.must_borrowed && !fact.inferred_owner
    owner := -1
    for borrowed, index in owners[start:start+count] {
        if !borrowed { continue }
        place := &result.places[index]
        if owner >= 0 || (place.borrowed_provenance && !place.local_array_storage) {
            definite = false
        }
        if owner < 0 && !place.borrowed_provenance {
            owner = index
        } else if place.local_array_storage && (owner < 0 || !result.places[owner].local_array_storage) {
            owner = index
        }
    }
    return owner, definite
}

// A string descriptor and its cleanup obligation occupy separate places.
// Match the descriptor assignment and owner store at the same constructor
// argument. Only a return of that field at this exit carries the bytes too.
// Keep ambiguous paths, partial views and scheduled cleanup conservative.
ownership_ir_returns_text_owner :: proc(
    result: Ownership_IR_Shadow_Proc, plan: Ownership_IR_Cleanup_Plan,
    block: int, escape: Ownership_IR_Event, owner: int,
) -> bool {
    if !result.places[escape.place].borrowed_text_field ||
       result.places[owner].automatic_cleanup != .Native ||
       ownership_ir_owner_released_at_boundary(result, plan, owner, block) { return false }
    events := result.graph.blocks[block].events
    assignment, field := -1, -1
    for event, i in events {
        if event.place == escape.place {
            #partial switch event.kind {
            case .Borrow_Assign:
                if assignment >= 0 || event.target != owner { return false }
                assignment = i
            case .Borrow_Copy, .Borrow_Clear:
                return false
            }
        }
        if event.place == owner && event.kind == .Store {
            if assignment < 0 || event.span != events[assignment].span || event.target < 0 ||
               field >= 0 || result.places[event.target].ty != "string" { return false }
            field = event.target
            continue
        }
        if field < 0 || (event.place != owner && event.place != field) { continue }
        #partial switch event.kind {
        case .Return:
            return event.place == field && event.span == escape.span &&
                   !ownership_ir_owner_released_at_boundary(result, plan, field, block)
        case .Reassign, .Replace_Value, .Refresh, .Move, .Store, .Destroy, .Schedule_Destroy, .Transfer:
            return false
        }
    }
    return false
}

ownership_ir_append_borrow_diagnostics :: proc(
    result: Ownership_IR_Shadow_Proc,
    analysis: Ownership_IR_Borrow_Analysis,
    plan: ^Ownership_IR_Cleanup_Plan,
) {
    if plan == nil || !analysis.valid || !analysis.converged {
        return
    }
    place_count := result.graph.place_count
    for block, block_index in result.graph.blocks {
        if block_index >= len(analysis.blocks) ||
           !analysis.blocks[block_index].reachable {
            continue
        }
        owners := make(
            [dynamic]bool,
            len(analysis.blocks[block_index].entry_owners),
        )
        copy(
            owners[:],
            analysis.blocks[block_index].entry_owners[:],
        )
        invalid_owners := make(
            [dynamic]bool,
            len(analysis.blocks[block_index].entry_invalid_owners),
        )
        copy(
            invalid_owners[:],
            analysis.blocks[block_index].entry_invalid_owners[:],
        )
        facts := make(
            [dynamic]Ownership_IR_Borrow_Fact,
            len(analysis.blocks[block_index].entry),
        )
        copy(facts[:], analysis.blocks[block_index].entry[:])
        invalid_facts := make(
            [dynamic]Ownership_IR_Borrow_Invalid_Fact,
            len(analysis.blocks[block_index].entry_invalid),
        )
        copy(
            invalid_facts[:],
            analysis.blocks[block_index].entry_invalid[:],
        )
        valid := true
        for event in block.events {
            if event.kind == .Borrow_Owner_Exit &&
               event.place >= 0 && event.place < place_count &&
               event.target >= 0 && event.target < place_count &&
               ownership_ir_owner_released_at_boundary(
                   result,
                   plan^,
                   event.target,
                   block_index,
               ) {
                relation := event.place*place_count+event.target
                if relation >= 0 && relation < len(owners) &&
                   owners[relation] {
                    _ = ownership_ir_append_borrowed_escape_diagnostic(
                        result,
                        plan,
                        event.target,
                        event.span,
                    )
                }
            }
            // Prefer an invalid lifetime over possible relocation when
            // the same read is already unsafe due to destruction or escape.
            invalid_use := false
            if (event.kind == .Borrow_Use || event.kind == .Borrow_Escape) &&
               event.place >= 0 && event.place < place_count {
                invalid_use = ownership_ir_append_borrowed_use_after_destroy_diagnostic(
                    result, plan, invalid_owners[:], invalid_facts[event.place],
                    event.place, place_count, event.span,
                )
            }
            if event.kind == .Borrow_Delete &&
               event.place >= 0 && event.place < place_count {
                borrow_fact := facts[event.place]
                if borrow_fact.may_borrowed {
                    place := &result.places[event.place]
                    owner, exact := ownership_ir_borrow_origin(result, owners[:], borrow_fact, event.place)
                    if owner >= 0 && result.places[owner].local_array_storage {
                        append(&plan.diagnostics, Ownership_IR_Diagnostic_Fact{
                            kind = .Local_Storage_Delete,
                            // Deletion can be wrong on every path even when
                            // the identity of the borrowed array varies.
                            certainty = .Definite if borrow_fact.must_borrowed else .Conservative,
                            subject = strings.clone(result.places[owner].name) if exact else "",
                            span = event.span,
                        })
                    } else if place.borrowed_provenance && place.name != "" {
                        append(&plan.diagnostics, Ownership_IR_Diagnostic_Fact{
                            kind = .Borrowed_Delete_Result if place.transient else .Borrowed_Delete_Local,
                            certainty = .Definite if borrow_fact.must_borrowed else .Conservative,
                            subject = strings.clone(place.name) if place.transient else map_name(place.name),
                            span = event.span,
                        })
                    }
                }
            }
            if event.kind == .Borrow_Escape {
                owner := event.target
                definite := !event.inferred_owner
                if event.place >= 0 && !invalid_use {
                    owner, definite = ownership_ir_borrow_origin(
                        result, owners[:], facts[event.place], event.place,
                    )
                    definite = definite && !event.inferred_owner
                }
                if event.record_transfer && event.place >= 0 &&
                   (facts[event.place].transferable_field ||
                    (owner >= 0 && definite && ownership_ir_returns_text_owner(result, plan^, block_index, event, owner))) {
                    // Invalid uses were diagnosed above. A live, complete
                    // buffer travels with the returned record.
                    owner = -1
                }
                if owner >= 0 && !invalid_use {
                    invalid_use = ownership_ir_append_borrowed_escape_diagnostic(
                        result, plan, owner, event.span, definite,
                    )
                }
            }
            if !invalid_use && (event.kind == .Borrow_Use || event.kind == .Borrow_Escape) &&
               event.place >= 0 && event.place < place_count {
                growth := invalid_facts[event.place].growth_owner
                if growth != 0 {
                    name := ""
                    if growth > 0 { name = result.places[growth-1].name }
                    append(&plan.diagnostics, Ownership_IR_Diagnostic_Fact{
                        kind = .Borrowed_Use_After_Growth, certainty = .Conservative,
                        subject = strings.clone(name), span = event.span,
                    })
                }
            }
            ownership_ir_apply_borrow_event(
                event,
                &owners,
                &facts,
                &invalid_owners,
                &invalid_facts,
                place_count,
                &valid,
            )
        }
        delete(owners)
        delete(invalid_owners)
        delete(facts)
        delete(invalid_facts)
        if !valid {
            return
        }
    }
}

ownership_ir_append_value_diagnostics :: proc(
    result: Ownership_IR_Shadow_Proc,
    analysis: Ownership_IR_Analysis,
    plan: ^Ownership_IR_Cleanup_Plan,
) {
    if plan == nil || !analysis.valid || !analysis.converged {
        return
    }
    for block, block_index in result.graph.blocks {
        if block_index >= len(analysis.blocks) ||
           !analysis.blocks[block_index].reachable {
            continue
        }
        facts: [dynamic]Ownership_IR_Live_Fact
        ownership_ir_copy_facts(
            &facts,
            analysis.blocks[block_index].entry[:],
        )
        valid := true
        for event in block.events {
            place_name := ""
            diagnostic_place: ^Ownership_IR_Shadow_Place
            if event.place >= 0 && event.place < len(facts) {
                for &place in result.places {
                    if place.place == event.place {
                        diagnostic_place = &place
                    }
                    if place.place == event.place &&
                       place.diagnose_use_after_transfer {
                        place_name = place.name
                        break
                    }
                }
            }
            if ownership_ir_event_requires_live_value(event.kind) &&
               event.place >= 0 && event.place < len(facts) &&
               !facts[event.place].must_live && place_name != "" {
                append(&plan.diagnostics, Ownership_IR_Diagnostic_Fact{
                    kind = .Use_After_Transfer,
                    certainty = .Conservative if facts[event.place].may_live else .Definite,
                    subject = strings.clone(place_name),
                    span = event.span,
                })
            }
            if event.kind == .Discard &&
               event.place >= 0 && event.place < len(facts) &&
               facts[event.place].may_live &&
               diagnostic_place != nil &&
               diagnostic_place.diagnose_discarded_result {
                append(&plan.diagnostics, Ownership_IR_Diagnostic_Fact{
                    kind = .Discarded_Result,
                    certainty = .Definite,
                    supports_scoped_cleanup =
                        diagnostic_place.discard_supports_scoped_cleanup,
                    subject = strings.clone(diagnostic_place.name),
                    span = event.span,
                })
            }
            if event.kind == .Reassign &&
               event.place >= 0 && event.place < len(facts) &&
               facts[event.place].may_live && facts[event.place].buffer_storage != .Empty &&
               place_name != "" &&
               (diagnostic_place == nil ||
                diagnostic_place.automatic_cleanup != .Managed) {
                append(&plan.diagnostics, Ownership_IR_Diagnostic_Fact{
                    kind = .Overwrite_Before_Cleanup,
                    certainty = .Definite if facts[event.place].must_live &&
                                facts[event.place].buffer_storage != .Maybe_Empty else .Conservative,
                    subject = strings.clone(place_name),
                    span = event.span,
                })
            }
            ownership_ir_apply_event(
                event,
                &facts,
                &valid,
                true,
            )
        }
        delete(facts)
    }
}

ownership_ir_cleanup_plan_has_action :: proc(
    plan: Ownership_IR_Cleanup_Plan,
    place, block: int,
) -> bool {
    for action in plan.actions {
        if action.place == place && action.block == block {
            return true
        }
    }
    return false
}

ownership_ir_cleanup_boundary_events_are_valid :: proc(
    block: Ownership_IR_Block,
) -> bool {
    for event in block.events {
        if event.kind != .Borrow_Owner_Exit {
            return false
        }
    }
    return true
}

ownership_ir_build_cleanup_plan :: proc(
    result: Ownership_IR_Shadow_Proc,
    analysis: Ownership_IR_Analysis,
) -> Ownership_IR_Cleanup_Plan {
    plan := Ownership_IR_Cleanup_Plan{
        valid = analysis.valid && analysis.converged,
    }
    for diagnostic in result.diagnostic_candidates {
        append(&plan.diagnostics, Ownership_IR_Diagnostic_Fact{
            kind = diagnostic.kind,
            cleanup_guard = diagnostic.cleanup_guard,
            reason = diagnostic.reason,
            certainty = diagnostic.certainty,
            supports_scoped_cleanup =
                diagnostic.supports_scoped_cleanup,
            subject = strings.clone(diagnostic.subject),
            span = diagnostic.span,
        })
    }
    if !plan.valid {
        ownership_ir_append_cleanup_diagnostics(result, analysis, &plan)
        return plan
    }
    for place in result.places {
        if place.cleanup_kind == .None && !place.diagnose_unreleased {
            continue
        }
        if place.place < 0 ||
           place.place >= result.graph.place_count ||
           len(place.scope_exits) == 0 {
            plan.valid = false
            continue
        }
        for scope_exit in place.scope_exits {
            if scope_exit.block < 0 ||
               scope_exit.block >= len(analysis.blocks) ||
               scope_exit.block >= len(result.graph.blocks) ||
               !ownership_ir_cleanup_boundary_events_are_valid(
                   result.graph.blocks[scope_exit.block],
               ) ||
               ownership_ir_cleanup_plan_has_action(
                   plan,
                   place.place,
                   scope_exit.block,
               ) {
                plan.valid = false
                continue
            }
            reachable := analysis.blocks[scope_exit.block].reachable
            need := Ownership_IR_Cleanup_Need.None
            if reachable {
                need = ownership_ir_cleanup_need(
                    analysis.blocks[scope_exit.block].entry[place.place],
                )
            }
            append(&plan.actions, Ownership_IR_Cleanup_Action{
                place = place.place,
                block = scope_exit.block,
                exit_kind = scope_exit.kind,
                exit_source = scope_exit.source,
                need = need,
                reachable = reachable,
                references_place =
                    scope_exit.kind == .Return &&
                    result_form_references_name(
                        scope_exit.source_form,
                        place.name,
                    ),
                span = scope_exit.span,
            })
        }
    }
    ownership_ir_append_cleanup_diagnostics(result, analysis, &plan)
    return plan
}

ownership_ir_cleanup_plan_need :: proc(
    plan: Ownership_IR_Cleanup_Plan,
    place: int,
) -> Ownership_IR_Cleanup_Need {
    found := false
    any_live := false
    all_live := true
    for action in plan.actions {
        if action.place != place || !action.reachable {
            continue
        }
        found = true
        any_live = any_live || action.need != .None
        all_live = all_live && action.need == .Always
    }
    if !found || !any_live {
        return .None
    }
    return .Always if all_live else .Conditional
}

// A single lexical defer represents every scope exit exactly when all
// reachable exit actions agree. Mixed actions require explicit edge lowering.
ownership_ir_cleanup_plan_placement :: proc(
    plan: Ownership_IR_Cleanup_Plan,
    place: int,
) -> (Ownership_IR_Cleanup_Placement, Ownership_IR_Cleanup_Need) {
    if !plan.valid {
        return .None, .None
    }
    found := false
    uniform_need := Ownership_IR_Cleanup_Need.None
    for action in plan.actions {
        if action.place != place || !action.reachable {
            continue
        }
        if !found {
            found = true
            uniform_need = action.need
            continue
        }
        if action.need != uniform_need {
            return .Per_Exit, ownership_ir_cleanup_plan_need(plan, place)
        }
    }
    if !found || uniform_need == .None {
        return .None, .None
    }
    return .Scope_Defer, uniform_need
}

ownership_ir_place_has_manual_or_transfer_event :: proc(
    result: Ownership_IR_Shadow_Proc,
    place: int,
) -> bool {
    for block in result.graph.blocks {
        for event in block.events {
            if event.place != place {
                continue
            }
            #partial switch event.kind {
            case .Destroy, .Schedule_Destroy, .Transfer, .Return, .Move,
                 .Store, .Discard:
                return true
            case:
            }
        }
    }
    return false
}

ownership_ir_scope_cleanup_candidate :: proc(
    result: Ownership_IR_Shadow_Proc,
    plan: Ownership_IR_Cleanup_Plan,
    place: Ownership_IR_Shadow_Place,
) -> bool {
    placement, need := ownership_ir_cleanup_plan_placement(plan, place.place)
    if !plan.valid ||
       place.contract_cleanup == .None ||
       ownership_ir_place_has_manual_or_transfer_event(result, place.place) ||
       placement != .Scope_Defer ||
       need != place.contract_cleanup {
        return false
    }
    return true
}

ownership_ir_place_activation_is_supported :: proc(
    place: Ownership_IR_Shadow_Place,
) -> bool {
    #partial switch place.activation {
    case .Always:
        return place.activation_index < 0
    case .Sibling_Nil, .Sibling_True:
        return place.activation_index >= 0
    }
    return false
}

ownership_ir_place_acquire_need :: proc(
    place: Ownership_IR_Shadow_Place,
) -> Ownership_IR_Cleanup_Need {
    return .Always if place.activation == .Always else .Conditional
}

ownership_ir_per_exit_action_is_supported :: proc(
    result: Ownership_IR_Shadow_Proc,
    action: Ownership_IR_Cleanup_Action,
) -> bool {
    if action.span.end <= action.span.start {
        return false
    }
    #partial switch action.exit_kind {
    case .Break, .Continue:
        return action.exit_source == .Explicit
    case .Return:
        // A cleanup edge may not compute from the value it destroys.
        // Implicit tail returns are limited to one result so their value can
        // be materialized without decomposing an Odin tuple.
        return action.exit_source != .Synthetic &&
               (action.exit_source != .Tail || result.return_count == 1) &&
               (action.need == .None || !action.references_place)
    case .Fallthrough:
        return action.exit_source == .Synthetic
    }
    return false
}

ownership_ir_per_exit_candidate :: proc(
    result: Ownership_IR_Shadow_Proc,
    plan: Ownership_IR_Cleanup_Plan,
    place: Ownership_IR_Shadow_Place,
) -> bool {
    placement, _ := ownership_ir_cleanup_plan_placement(plan, place.place)
    if !plan.valid ||
       (!place.direct_imported_contract && !place.cleanup_form.try_operand && place.projection.owner_group == 0) ||
       place.cleanup_kind == .None ||
       place.contract_cleanup != .None ||
       placement != .Per_Exit {
        return false
    }
    for block in result.graph.blocks {
        for event in block.events {
            if event.place != place.place {
                continue
            }
            // Owned-argument and managed-assignment lowering clear the active
            // owner flag for Transfer and Store. Move has no production
            // emission contract yet and stays conservative.
            #partial switch event.kind {
            case .Schedule_Destroy, .Move:
                return false
            case:
            }
        }
    }
    has_cleanup := false
    has_skip := false
    for action, action_index in plan.actions {
        if action.place != place.place || !action.reachable {
            continue
        }
        if !ownership_ir_per_exit_action_is_supported(
            result,
            action,
        ) {
            return false
        }
        for previous in plan.actions[:action_index] {
            if previous.place == place.place &&
               previous.reachable &&
               previous.exit_kind == action.exit_kind &&
               previous.span == action.span &&
               previous.need != action.need {
                return false
            }
        }
        #partial switch action.need {
        case .Always, .Conditional:
            if action.need == .Conditional &&
               !ownership_ir_place_activation_is_supported(place) {
                return false
            }
            has_cleanup = true
        case .None:
            has_skip = true
        }
    }
    return has_cleanup && has_skip
}

ownership_ir_emit_place_cleanup :: proc(
    e: ^Emitter,
    place: Ownership_IR_Shadow_Place,
    deferred: bool,
) -> bool {
    #partial switch place.cleanup_kind {
    case .Call:
        if place.cleanup_head == "" || place.name == "" {
            return false
        }
        prefix := "defer " if deferred else ""
        emit_line_mapped(
            e,
            fmt.tprintf("%s%s(%s)", prefix, place.cleanup_head, place.name),
            place.span,
        )
        return true
    case .Value:
        if place.ty == "" || place.name == "" {
            return false
        }
        prefix := "defer " if deferred else ""
        emit_line_mapped(
            e,
            fmt.tprintf(
                "%s%s",
                prefix,
                ownership_destroy_value_text(e, place.ty, place.name),
            ),
            place.span,
        )
        return true
    case .Owned_Union_Result:
        return emit_owned_union_result_cleanup(
            e,
            place.cleanup_form,
            place.cleanup_result_index,
            place.cleanup_result_count,
            place.name,
            deferred,
        )
    case .None:
        return false
    }
    return false
}

ownership_ir_emit_guarded_scope_cleanup :: proc(
    e: ^Emitter,
    place: Ownership_IR_Shadow_Place,
    owner_flag: string,
) -> bool {
    if owner_flag == "" {
        return false
    }
    #partial switch place.cleanup_kind {
    case .Value:
        if place.ty == "" || place.name == "" {
            return false
        }
        emit_line_mapped(
            e,
            fmt.tprintf(
                "defer (proc(kvist_place: ^%s, kvist_owner: ^bool) {{ if kvist_owner^ {{ %s }} }})(%s, &%s)",
                place.ty,
                ownership_destroy_value_text(e, place.ty, "kvist_place^"),
                address_of_expr_text(place.name),
                owner_flag,
            ),
            place.span,
        )
        return true
    case .Owned_Union_Result:
        return emit_owned_union_result_guarded_cleanup(
            e,
            place.cleanup_form,
            place.cleanup_result_index,
            place.cleanup_result_count,
            place.name,
            owner_flag,
        )
    case .Call, .None:
        return false
    }
    return false
}

ownership_ir_plan_tracks_stored_owner :: proc(
    result: Ownership_IR_Shadow_Proc,
    plan: Ownership_IR_Cleanup_Plan,
    source_place: int,
) -> bool {
    if !plan.valid || source_place < 0 {
        return false
    }
    for block in result.graph.blocks {
        for event in block.events {
            if event.kind != .Store || event.place != source_place ||
               event.target < 0 {
                continue
            }
            target_place: ^Ownership_IR_Shadow_Place
            for &place in result.places {
                if place.place == event.target {
                    target_place = &place
                    break
                }
            }
            if target_place == nil ||
               target_place.projection.owner_group == 0 ||
               (target_place.aggregate_cleanup_unsupported &&
                !target_place.aggregate_return_transfers_owner) {
                continue
            }
            placement, need := ownership_ir_cleanup_plan_placement(
                plan,
                target_place.place,
            )
            if placement == .Scope_Defer && need != .None {
                return true
            }
            for target_block in result.graph.blocks {
                for target_event in target_block.events {
                    if target_event.place != target_place.place {
                        continue
                    }
                    #partial switch target_event.kind {
                    case .Destroy, .Schedule_Destroy, .Transfer, .Return, .Store:
                        return true
                    case:
                    }
                }
            }
        }
    }
    return false
}

ownership_ir_automatic_cleanup_covers_place :: proc(
    result: Ownership_IR_Shadow_Proc,
    place: Ownership_IR_Shadow_Place,
) -> bool {
    if place.automatic_cleanup == .None {
        return false
    }
    for block in result.graph.blocks {
        for event in block.events {
            if event.place != place.place {
                continue
            }
            #partial switch place.automatic_cleanup {
            case .Managed:
                // Managed owner flags remain active across assignments and
                // become false on transfers. An explicit cleanup suppresses
                // the generated owner-flag defer.
                if event.kind == .Destroy ||
                   event.kind == .Schedule_Destroy {
                    return false
                }
            case .Native:
                // Native owner flags are cleared by cleanup and transfer
                // events, so they safely cover the remaining paths. Reassign
                // replaces storage before that contract can protect the old
                // allocation and therefore disables automatic cleanup.
                if event.kind == .Reassign {
                    return false
                }
            case .None:
                return false
            }
        }
    }
    return true
}

ownership_ir_append_unreleased_diagnostics :: proc(
    result: Ownership_IR_Shadow_Proc,
    analysis: Ownership_IR_Analysis,
    plan: ^Ownership_IR_Cleanup_Plan,
) {
    if plan == nil || !plan.valid {
        return
    }
    for place in result.places {
        if !place.diagnose_unreleased ||
           ownership_ir_automatic_cleanup_covers_place(result, place) {
            continue
        }
        found_exit := false
        any_live := false
        definitely_live_on_every_exit := true
        for action in plan.actions {
            if action.place != place.place || !action.reachable {
                continue
            }
            found_exit = true
            storage := analysis.blocks[action.block].entry[action.place].buffer_storage
            any_live = any_live || (storage != .Empty && action.need != .None)
            definitely_live_on_every_exit =
                definitely_live_on_every_exit && storage == .Unknown && action.need == .Always
        }
        if !found_exit || !any_live {
            continue
        }
        append(&plan.diagnostics, Ownership_IR_Diagnostic_Fact{
            kind = .Unreleased_Local,
            certainty = .Definite if definitely_live_on_every_exit else .Conservative,
            subject = strings.clone(place.name),
            span = place.span,
        })
    }
}

ownership_ir_append_cleanup_diagnostics :: proc(
    result: Ownership_IR_Shadow_Proc,
    analysis: Ownership_IR_Analysis,
    plan: ^Ownership_IR_Cleanup_Plan,
) {
    if plan == nil {
        return
    }
    ownership_ir_append_unreleased_diagnostics(result, analysis, plan)
    for place in result.places {
        if place.cleanup_skip_reason == .None ||
           ownership_ir_per_exit_candidate(result, plan^, place) ||
           ownership_ir_plan_tracks_stored_owner(
               result,
               plan^,
               place.place,
           ) {
            continue
        }
        append(&plan.diagnostics, Ownership_IR_Diagnostic_Fact{
            kind = .Automatic_Cleanup_Skipped,
            reason = place.cleanup_skip_reason,
            subject = strings.clone(place.name),
            span = place.span,
        })
    }
}

ownership_ir_current_plan_authorizes_scope_cleanup :: proc(
    e: ^Emitter,
    binding: Binding,
    name: string,
    expected: Ownership_IR_Cleanup_Need,
) -> bool {
    if e == nil ||
       e.current_ownership_shadow == nil ||
       e.current_ownership_plan == nil ||
       !e.current_ownership_plan.valid ||
       binding.deferred_delete ||
       binding.err_deferred_delete ||
       binding.defer_with_cleanup {
        return false
    }
    for place in e.current_ownership_shadow.places {
        if place.name != name ||
           place.span != binding.target_span ||
           place.contract_cleanup != expected {
            continue
        }
        return ownership_ir_scope_cleanup_candidate(
            e.current_ownership_shadow^,
            e.current_ownership_plan^,
            place,
        )
    }
    return false
}

ownership_ir_current_plan_per_exit_place :: proc(
    e: ^Emitter,
    binding: Binding,
    name: string,
    expected: Ownership_IR_Cleanup_Need,
) -> (int, bool) {
    if e == nil ||
       e.current_ownership_shadow == nil ||
       e.current_ownership_plan == nil ||
       !e.current_ownership_plan.valid ||
       (expected != .Always && expected != .Conditional) ||
       binding.deferred_delete ||
       binding.err_deferred_delete ||
       binding.defer_with_cleanup {
        return -1, false
    }
    for place in e.current_ownership_shadow.places {
        if place.name != name ||
           place.span != binding.target_span ||
           ownership_ir_place_acquire_need(place) != expected ||
           !ownership_ir_place_activation_is_supported(place) ||
           (expected == .Conditional &&
            (place.activation_index < 0 ||
             place.activation_index >= len(binding.pattern) ||
             binding.pattern[place.activation_index] == "")) {
            continue
        }
        if ownership_ir_per_exit_candidate(
            e.current_ownership_shadow^,
            e.current_ownership_plan^,
            place,
        ) {
            return place.place, true
        }
    }
    return -1, false
}

ownership_ir_activate_per_exit_place :: proc(
    e: ^Emitter,
    binding: Binding,
    lifecycle: Result_Lifecycle,
    place: int,
) -> bool {
    if e == nil || e.current_ownership_shadow == nil {
        return false
    }
    matching_place := false
    for shadow_place in e.current_ownership_shadow.places {
        if shadow_place.place != place {
            continue
        }
        if shadow_place.activation != lifecycle.condition ||
           shadow_place.activation_index != lifecycle.condition_index {
            return false
        }
        matching_place = true
        break
    }
    if !matching_place {
        return false
    }
    active := Ownership_IR_Active_Place{place = place}
    if ownership_ir_active_place_needs_owner_flag(e, place) {
        condition := "true"
        if lifecycle.condition != .Always {
            condition_text, ok_condition := result_lifecycle_activation_text(
                lifecycle,
                binding.pattern[:],
            )
            if !ok_condition {
                return false
            }
            defer delete(condition_text)
            condition = condition_text
        }
        active.owner_flag = managed_owner_flag_name(e)
        emit_line(
            e,
            fmt.tprintf("%s := %s", active.owner_flag, condition),
        )
    }
    append(&e.ownership_active_per_exit_places, active)
    return true
}

ownership_ir_activate_bound_aggregate_places :: proc(
    e: ^Emitter,
    binding: Binding,
) {
    if e == nil || e.current_ownership_shadow == nil ||
       e.current_ownership_plan == nil ||
       !e.current_ownership_plan.valid ||
       binding.deferred_delete || binding.err_deferred_delete ||
       binding.defer_with_cleanup {
        return
    }
    owner_groups: [dynamic]int
    owner_flags: [dynamic]string
    defer {
        delete(owner_groups)
        delete(owner_flags)
    }
    if binding.is_destructure || binding.is_result_binding {
        for name in binding.pattern {
            if owner_group, found := ownership_ir_shadow_owner_group_for_binding(
                e.current_ownership_shadow^,
                name,
                binding.target_span,
            ); found {
                append(&owner_groups, owner_group)
                append(&owner_flags, "")
            }
        }
    } else if binding.name != "" {
        if owner_group, found := ownership_ir_shadow_owner_group_for_binding(
            e.current_ownership_shadow^,
            binding.name,
            binding.target_span,
        ); found {
            append(&owner_groups, owner_group)
            append(&owner_flags, "")
        }
    }
    if len(owner_groups) == 0 {
        return
    }
    for place in e.current_ownership_shadow.places {
        group_index := -1
        for owner_group, index in owner_groups {
            if place.projection.owner_group == owner_group {
                group_index = index
                break
            }
        }
        if group_index < 0 || place.span != binding.target_span || place.ty == "" ||
           place.aggregate_cleanup_unsupported || place.cleanup_scheduled {
            continue
        }
        placement, need := ownership_ir_cleanup_plan_placement(
            e.current_ownership_plan^,
            place.place,
        )
        if placement == .Per_Exit && need != .None {
            active := Ownership_IR_Active_Place{place = place.place}
            if ownership_ir_active_place_needs_owner_flag(e, place.place) {
                if owner_flags[group_index] == "" {
                    owner_flags[group_index] = managed_owner_flag_name(e)
                    emit_line(
                        e,
                        fmt.tprintf("%s := true", owner_flags[group_index]),
                    )
                }
                active.owner_flag = owner_flags[group_index]
            }
            append(
                &e.ownership_active_per_exit_places,
                active,
            )
            e.ownership_plan_adoptions += 1
            continue
        }
        if placement != .Scope_Defer || need == .None {
            continue
        }
        if need == .Always {
            if !ownership_ir_emit_place_cleanup(e, place, true) {
                continue
            }
        } else {
            if owner_flags[group_index] == "" {
                owner_flags[group_index] = managed_owner_flag_name(e)
                emit_line_mapped(
                    e,
                    fmt.tprintf("%s := true", owner_flags[group_index]),
                    binding.target_span,
                )
            }
            owner_flag := owner_flags[group_index]
            if !ownership_ir_emit_guarded_scope_cleanup(
                e,
                place,
                owner_flag,
            ) {
                continue
            }
            append(
                &e.ownership_active_per_exit_places,
                Ownership_IR_Active_Place{
                    place = place.place,
                    owner_flag = owner_flag,
                },
            )
        }
        e.ownership_plan_adoptions += 1
    }
}

ownership_ir_current_plan_tracks_stored_owner :: proc(
    e: ^Emitter,
    binding: Binding,
    name: string,
) -> bool {
    if e == nil || e.current_ownership_shadow == nil ||
       e.current_ownership_plan == nil ||
       !e.current_ownership_plan.valid || name == "" {
        return false
    }
    source_place := -1
    for place in e.current_ownership_shadow.places {
        if place.name == name && place.span == binding.target_span {
            source_place = place.place
            break
        }
    }
    if source_place < 0 {
        return false
    }
    return ownership_ir_plan_tracks_stored_owner(
        e.current_ownership_shadow^,
        e.current_ownership_plan^,
        source_place,
    )
}

ownership_ir_per_exit_place_is_active :: proc(e: ^Emitter, place: int) -> bool {
    for active in e.ownership_active_per_exit_places {
        if active.place == place {
            return true
        }
    }
    return false
}

ownership_ir_active_place :: proc(
    e: ^Emitter,
    place: int,
) -> (Ownership_IR_Active_Place, bool) {
    for active in e.ownership_active_per_exit_places {
        if active.place == place {
            return active, true
        }
    }
    return {}, false
}

ownership_ir_current_transient_event :: proc(
    e: ^Emitter,
    form: CST_Form,
) -> (
    Ownership_IR_Event_Kind,
    Ownership_IR_Automatic_Cleanup,
    bool,
) {
    if e == nil || e.current_ownership_shadow == nil ||
       e.current_ownership_plan == nil ||
       !e.current_ownership_plan.valid {
        return .Call, .None, false
    }
    subject := owned_warning_subject(form)
    for place in e.current_ownership_shadow.places {
        if !place.transient || place.span != form.span ||
           place.name != subject {
            continue
        }
        for block in e.current_ownership_shadow.graph.blocks {
            for event in block.events {
                if event.place != place.place || event.span != form.span {
                    continue
                }
                if event.kind == .Destroy || event.kind == .Discard {
                    return event.kind, place.automatic_cleanup, true
                }
            }
        }
    }
    return .Call, .None, false
}

ownership_ir_current_binding_cleanup :: proc(
    e: ^Emitter,
    binding: Binding,
    automatic_cleanup: Ownership_IR_Automatic_Cleanup,
) -> (
    install: bool,
    track_owner: bool,
    tracked: bool,
) {
    if e == nil || e.current_ownership_shadow == nil ||
       e.current_ownership_plan == nil ||
       !e.current_ownership_plan.valid ||
       automatic_cleanup == .None ||
       binding.name == "" || binding.is_destructure ||
       binding.is_result_binding {
        return false, false, false
    }
    for place in e.current_ownership_shadow.places {
        if place.transient || place.name != binding.name ||
           place.span != binding.target_span ||
           place.automatic_cleanup != automatic_cleanup {
            continue
        }
        if !ownership_ir_automatic_cleanup_covers_place(
            e.current_ownership_shadow^,
            place,
        ) {
            return false, false, true
        }
        need := ownership_ir_cleanup_plan_need(
            e.current_ownership_plan^,
            place.place,
        )
        // Managed values still need an owner bit when every path transfers
        // them. The emitter uses it to move instead of retain, even though no
        // exit cleanup is necessary.
        track_owner = automatic_cleanup == .Managed
        return need != .None, track_owner, true
    }
    return false, false, false
}

ownership_ir_active_event_place :: proc(
    e: ^Emitter,
    name: string,
    span: Span,
    kind: Ownership_IR_Event_Kind,
    inline_read := false,
) -> (int, bool) {
    if e == nil || e.current_ownership_shadow == nil {
        return -1, false
    }
    mapped_name := map_name(name)
    defer delete(mapped_name)
    for place in e.current_ownership_shadow.places {
        if place.name == mapped_name ||
           ownership_ir_owner_group_has_name(
               e.current_ownership_shadow^,
               place.projection.owner_group,
               mapped_name,
           ) {
            for block in e.current_ownership_shadow.graph.blocks {
                for event in block.events {
                    if event.place == place.place &&
                       event.kind == kind && (!inline_read || event.inline_read) &&
                       event.span == span {
                        return place.place, true
                    }
                }
            }
        }
    }
    return -1, false
}

ownership_ir_active_event_owner_flag :: proc(
    e: ^Emitter,
    name: string,
    span: Span,
    kind: Ownership_IR_Event_Kind,
) -> (string, bool) {
    event_place, has_event := ownership_ir_active_event_place(
        e,
        name,
        span,
        kind,
    )
    if !has_event {
        return "", false
    }
    for active_index := len(e.ownership_active_per_exit_places)-1;
        active_index >= 0;
        active_index -= 1 {
        active := e.ownership_active_per_exit_places[active_index]
        if active.place == event_place && active.owner_flag != "" {
            return active.owner_flag, true
        }
    }
    return "", false
}

ownership_ir_active_place_needs_owner_flag :: proc(
    e: ^Emitter,
    place: int,
) -> bool {
    if e == nil || e.current_ownership_plan == nil {
        return false
    }
    for action in e.current_ownership_plan.actions {
        if action.place == place &&
           action.reachable &&
           action.need == .Conditional {
            return true
        }
    }
    return false
}

ownership_ir_emit_active_destroy_updates :: proc(
    e: ^Emitter,
    form: CST_Form,
) {
    if e == nil ||
       e.current_ownership_shadow == nil ||
       form.kind != .List ||
       len(form.items) < 2 ||
       form.items[0].kind != .Symbol {
        return
    }
    for item in form.items[1:] {
        if item.kind != .Symbol {
            continue
        }
        name := map_name(item.text)
        owner_flag, found := ownership_ir_active_event_owner_flag(
            e,
            name,
            item.span,
            .Destroy,
        )
        if found && owner_flag != "" {
            emit_line_mapped(
                e,
                fmt.tprintf("%s = false", owner_flag),
                item.span,
            )
        }
        delete(name)
    }
}

ownership_ir_emit_active_transfer_updates :: proc(
    e: ^Emitter,
    form: CST_Form,
) {
    if e == nil || form.kind != .List {
        return
    }
    updated: [dynamic]string
    defer delete(updated)
    for item in form.items[1:] {
        if item.kind != .Symbol {
            continue
        }
        name := map_name(item.text)
        owner_flag, found := ownership_ir_active_event_owner_flag(
            e,
            name,
            item.span,
            .Transfer,
        )
        if !found {
            owner_flag, found = ownership_ir_active_event_owner_flag(
                e,
                name,
                item.span,
                .Store,
            )
        }
        delete(name)
        if !found || owner_flag == "" {
            continue
        }
        already_updated := false
        for existing in updated {
            if existing == owner_flag {
                already_updated = true
                break
            }
        }
        if already_updated {
            continue
        }
        emit_line_mapped(
            e,
            fmt.tprintf("%s = false", owner_flag),
            item.span,
        )
        append(&updated, owner_flag)
    }
}

ownership_ir_emit_active_assignment_updates :: proc(
    e: ^Emitter,
    place: CST_Form,
) {
    if e == nil { return }
    if len(place.items) == 3 && place.items[2].kind == .Symbol {
        key := place.items[2]
        name := map_name(key.text)
        defer delete(name)
        if _, retained := ownership_ir_active_event_place(e, name, key.span, .Retain_Storage); retained {
            if flag, active := lookup_managed_local_owner(e, name); active {
                emit_line_mapped(e, fmt.tprintf("%s = false", flag), key.span)
            }
        }
        return
    }
    if place.kind != .Symbol {
        return
    }
    name := map_name(place.text)
    defer delete(name)
    owner_flag, found := ownership_ir_active_event_owner_flag(
        e,
        name,
        place.span,
        .Reassign,
    )
    if found {
        emit_line_mapped(e, fmt.tprintf("%s = true", owner_flag), place.span)
    }
}

ownership_ir_active_edge_has_cleanup :: proc(
    e: ^Emitter,
    span: Span,
    kind: Ownership_IR_Exit_Kind,
) -> bool {
    if e == nil ||
       e.current_ownership_shadow == nil ||
       e.current_ownership_plan == nil {
        return false
    }
    for place in e.current_ownership_shadow.places {
        if !ownership_ir_per_exit_place_is_active(e, place.place) ||
           !ownership_ir_per_exit_candidate(
               e.current_ownership_shadow^,
               e.current_ownership_plan^,
               place,
           ) {
            continue
        }
        for action in e.current_ownership_plan.actions {
            if action.place == place.place &&
               action.reachable &&
               action.exit_kind == kind &&
               action.span == span &&
               action.need != .None {
                return true
            }
        }
    }
    return false
}

ownership_ir_emit_active_edge_cleanups :: proc(
    e: ^Emitter,
    span: Span,
    kind: Ownership_IR_Exit_Kind,
) {
    if e == nil ||
       e.current_ownership_shadow == nil ||
       e.current_ownership_plan == nil {
        return
    }
    for place_index := len(e.current_ownership_shadow.places)-1;
        place_index >= 0;
        place_index -= 1 {
        place := e.current_ownership_shadow.places[place_index]
        if !ownership_ir_per_exit_place_is_active(e, place.place) ||
           !ownership_ir_per_exit_candidate(
               e.current_ownership_shadow^,
               e.current_ownership_plan^,
               place,
           ) {
            continue
        }
        for action in e.current_ownership_plan.actions {
            if action.place != place.place ||
               !action.reachable ||
               action.exit_kind != kind ||
               action.span != span ||
               action.need == .None {
                continue
            }
            if action.need == .Conditional {
                active, has_active := ownership_ir_active_place(e, place.place)
                if !has_active || active.owner_flag == "" {
                    continue
                }
                emit_line_mapped(
                    e,
                    fmt.tprintf("if %s {{", active.owner_flag),
                    span,
                )
                e.indent += 1
                _ = ownership_ir_emit_place_cleanup(e, place, false)
                e.indent -= 1
                emit_line_mapped(e, "}", span)
            } else {
                _ = ownership_ir_emit_place_cleanup(e, place, false)
            }
            break
        }
    }
}

ownership_ir_cleanup_need_text :: proc(need: Ownership_IR_Cleanup_Need) -> string {
    #partial switch need {
    case .None:
        return "none"
    case .Always:
        return "always"
    case .Conditional:
        return "conditional"
    }
    return "none"
}

ownership_ir_exit_kind_text :: proc(kind: Ownership_IR_Exit_Kind) -> string {
    #partial switch kind {
    case .Fallthrough:
        return "fallthrough"
    case .Return:
        return "return"
    case .Break:
        return "break"
    case .Continue:
        return "continue"
    }
    return "fallthrough"
}

ownership_ir_cleanup_placement_text :: proc(
    placement: Ownership_IR_Cleanup_Placement,
) -> string {
    #partial switch placement {
    case .None:
        return "none"
    case .Scope_Defer:
        return "scope-defer"
    case .Per_Exit:
        return "per-exit"
    }
    return "none"
}

ownership_ir_cleanup_plan_count :: proc(
    plan: Ownership_IR_Cleanup_Plan,
    place: int,
    need: Ownership_IR_Cleanup_Need,
) -> int {
    count := 0
    for action in plan.actions {
        if action.place == place && action.reachable && action.need == need {
            count += 1
        }
    }
    return count
}

ownership_ir_write_cleanup_boundaries :: proc(
    builder: ^strings.Builder,
    plan: Ownership_IR_Cleanup_Plan,
    place: int,
) {
    first := true
    for action in plan.actions {
        if action.place != place {
            continue
        }
        if !first {
            strings.write_byte(builder, ',')
        }
        first = false
        fmt.sbprintf(
            builder,
            "b%d/%s/%s%s",
            action.block,
            ownership_ir_exit_kind_text(action.exit_kind),
            ownership_ir_cleanup_need_text(action.need),
            "" if action.reachable else "/unreachable",
        )
    }
}

ownership_ir_event_count :: proc(
    graph: Ownership_IR_Proc,
    place: int,
    kind: Ownership_IR_Event_Kind,
) -> int {
    count := 0
    for block in graph.blocks {
        for event in block.events {
            if event.place == place && event.kind == kind {
                count += 1
            }
        }
    }
    return count
}

ownership_ir_run_shadow :: proc(e: ^Emitter) -> Ownership_IR_Shadow_Stats {
    stats := Ownership_IR_Shadow_Stats{}
    if e == nil {
        return stats
    }
    for &decl in e.decls {
        if decl.kind != .Proc {
            continue
        }
        stats.procedures += 1
        shadow := ownership_ir_lower_proc(e, &decl.proc_decl)
        analysis := ownership_ir_analyze(shadow.graph)
        ownership_ir_enable_safe_aggregate_reassign_cleanup(&shadow, analysis)
        plan := ownership_ir_build_cleanup_plan(shadow, analysis)
        if !plan.valid {
            stats.invalid += 1
        } else {
            for place in shadow.places {
                if !place.borrowed_provenance {
                    stats.places += 1
                }
            }
            stats.actions += len(plan.actions)
            for action in plan.actions {
                if !action.reachable {
                    continue
                }
                if action.need == .Always {
                    stats.always += 1
                } else if action.need == .Conditional {
                    stats.conditional += 1
                }
            }
            for place in shadow.places {
                if place.borrowed_provenance {
                    continue
                }
                engine_need := ownership_ir_cleanup_plan_need(
                    plan,
                    place.place,
                )
                if engine_need == place.contract_cleanup {
                    stats.matches += 1
                } else {
                    stats.mismatches += 1
                }
            }
        }
        ownership_ir_cleanup_plan_delete(&plan)
        ownership_ir_analysis_delete(&analysis)
        ownership_ir_shadow_proc_delete(&shadow)
    }
    return stats
}

// This inspection helper deliberately accepts the post-reader core language
// subset used by shadow tests. Production compilation runs the same lowering
// after normal macro expansion.
ownership_ir_shadow_source :: proc(
    source: string,
) -> (output: string, err: Compile_Error, ok: bool) {
    result_allocator := context.allocator
    old_allocator := context.allocator
    temp_scope := runtime.default_temp_allocator_temp_begin()
    defer runtime.default_temp_allocator_temp_end(temp_scope)
    context.allocator = context.temp_allocator
    defer context.allocator = old_allocator

    forms, err_forms, ok_forms := read_kvist_top_forms(source)
    if !ok_forms {
        return "", clone_compile_error(err_forms, result_allocator), false
    }
    defer delete_borrowed_cst_top_form_slice(&forms)
    program, err_program, ok_program := parse_program(forms[:])
    if !ok_program {
        return "", clone_compile_error(err_program, result_allocator), false
    }
    lowered, err_lowered, ok_lowered := lower_program(program)
    if !ok_lowered {
        return "", clone_compile_error(err_lowered, result_allocator), false
    }

    import_cache := Emitter_Import_Cache{}
    emitter_import_cache_init(&import_cache)
    defer emitter_import_cache_delete(&import_cache)
    features := Emitter_Features{}
    emitter := Emitter{
        decls = lowered.decls[:],
        direct_returns = lowered.direct_returns,
        features = &features,
        import_cache = &import_cache,
    }
    infer_proc_lifetime_facts(&emitter)

    builder := strings.builder_make()
    defer strings.builder_destroy(&builder)
    for &decl in emitter.decls {
        if decl.kind != .Proc {
            continue
        }
        shadow := ownership_ir_lower_proc(&emitter, &decl.proc_decl)
        analysis := ownership_ir_analyze(shadow.graph)
        if !analysis.valid || !analysis.converged {
            ownership_ir_analysis_delete(&analysis)
            ownership_ir_shadow_proc_delete(&shadow)
            return "", Compile_Error{
                message = "internal ownership IR shadow analysis did not converge",
                span = decl.span,
            }, false
        }
        ownership_ir_enable_safe_aggregate_reassign_cleanup(&shadow, analysis)
        plan := ownership_ir_build_cleanup_plan(shadow, analysis)
        if !plan.valid {
            ownership_ir_cleanup_plan_delete(&plan)
            ownership_ir_analysis_delete(&analysis)
            ownership_ir_shadow_proc_delete(&shadow)
            return "", Compile_Error{
                message = "internal ownership IR cleanup plan is invalid",
                span = decl.span,
            }, false
        }
        for place in shadow.places {
            if place.borrowed_provenance {
                continue
            }
            engine_need := ownership_ir_cleanup_plan_need(
                plan,
                place.place,
            )
            placement, _ := ownership_ir_cleanup_plan_placement(
                plan,
                place.place,
            )
            fmt.sbprintf(
                &builder,
                "%s\t%s\tengine=%s\tcontract=%s\tmatch=%t\tcleanup=%s\tscheduled=%d\ttransfers=%d\texits=%d\tplan-always=%d\tplan-conditional=%d\tplan-none=%d\tplacement=%s\tadoptable=%t\tboundaries=",
                decl.proc_decl.name,
                place.name,
                ownership_ir_cleanup_need_text(engine_need),
                ownership_ir_cleanup_need_text(place.contract_cleanup),
                engine_need == place.contract_cleanup,
                place.cleanup_head,
                ownership_ir_event_count(
                    shadow.graph,
                    place.place,
                    .Schedule_Destroy,
                ),
                ownership_ir_event_count(
                    shadow.graph,
                    place.place,
                    .Transfer,
                ),
                len(place.scope_exits),
                ownership_ir_cleanup_plan_count(plan, place.place, .Always),
                ownership_ir_cleanup_plan_count(plan, place.place, .Conditional),
                ownership_ir_cleanup_plan_count(plan, place.place, .None),
                ownership_ir_cleanup_placement_text(placement),
                ownership_ir_scope_cleanup_candidate(shadow, plan, place) ||
                    ownership_ir_per_exit_candidate(shadow, plan, place),
            )
            ownership_ir_write_cleanup_boundaries(
                &builder,
                plan,
                place.place,
            )
            strings.write_byte(&builder, '\n')
        }
        ownership_ir_cleanup_plan_delete(&plan)
        ownership_ir_analysis_delete(&analysis)
        ownership_ir_shadow_proc_delete(&shadow)
    }
    return strings.clone(strings.to_string(builder), result_allocator), {}, true
}
