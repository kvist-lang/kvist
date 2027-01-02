package tests

import "core:testing"
import kvist "../src/odin/kvist"

// Model the facts an external API would have to supply. The graph does
// not need to know the representation of a handle or own either resource.
@(test)
external_owner_refresh_expires_aliases_but_preserves_retained_copies :: proc(t: ^testing.T) {
    writer, keeper :: 0, 1
    initial, published, retained, parent, reopened :: 2, 3, 4, 5, 6
    graph := kvist.Ownership_IR_Proc{place_count = 7, entry = 0}
    defer kvist.ownership_ir_proc_delete(&graph)
    start := kvist.ownership_ir_add_block(&graph)
    unchanged := kvist.ownership_ir_add_block(&graph)
    edited := kvist.ownership_ir_add_block(&graph)
    retain := kvist.ownership_ir_add_block(&graph)
    close_writer := kvist.ownership_ir_add_block(&graph)
    close_keeper := kvist.ownership_ir_add_block(&graph)
    kvist.ownership_ir_add_successor(&graph, start, unchanged)
    kvist.ownership_ir_add_successor(&graph, start, edited)
    kvist.ownership_ir_add_successor(&graph, unchanged, retain)
    kvist.ownership_ir_add_successor(&graph, edited, retain)
    kvist.ownership_ir_add_successor(&graph, retain, close_writer)
    kvist.ownership_ir_add_successor(&graph, close_writer, close_keeper)

    kvist.ownership_ir_add_event(&graph, start, {kind = .Borrow_Assign, place = initial, target = writer})
    kvist.ownership_ir_add_event(&graph, unchanged, {kind = .Borrow_Copy, place = published, target = initial})
    // A different handle can belong to the same owner without expiring the first.
    kvist.ownership_ir_add_event(&graph, edited, {kind = .Borrow_Assign, place = published, target = writer})
    kvist.ownership_ir_add_event(&graph, retain, {kind = .Borrow_Assign, place = retained, target = keeper})
    kvist.ownership_ir_add_event(&graph, retain, {kind = .Borrow_Copy, place = parent, target = retained})
    kvist.ownership_ir_add_event(&graph, close_writer, {kind = .Refresh, place = writer})
    kvist.ownership_ir_add_event(&graph, close_writer, {kind = .Borrow_Assign, place = reopened, target = writer})
    kvist.ownership_ir_add_event(&graph, close_keeper, {kind = .Refresh, place = keeper})

    facts := kvist.ownership_ir_analyze_borrows(graph)
    defer kvist.ownership_ir_borrow_analysis_delete(&facts)
    if !testing.expect(t, facts.valid && facts.converged) { return }
    for handle in ([]int{initial, published, retained, parent}) {
        testing.expect(t, !facts.blocks[retain].exit_invalid[handle].may_invalid)
        after := facts.blocks[close_writer].exit_invalid[handle]
        expired := handle == initial || handle == published
        testing.expect_value(t, after.may_invalid, expired)
        testing.expect_value(t, after.must_invalid, expired)
        testing.expect(t, facts.blocks[close_keeper].exit_invalid[handle].must_invalid)
    }
    testing.expect(t, !facts.blocks[close_keeper].exit_invalid[reopened].may_invalid)
    testing.expect(t, facts.blocks[close_keeper].exit_owners[reopened*graph.place_count+writer])
}
