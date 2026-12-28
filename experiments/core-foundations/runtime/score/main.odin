package main

import "core:fmt"
import "core:mem"

main :: proc() {
    tracker: mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracker, context.allocator)
    defer mem.tracking_allocator_destroy(&tracker)
    xs := [4]int{1, 2, 3, 4}
    total := 0
    {
        context.allocator = mem.tracking_allocator(&tracker)
        context.temp_allocator = context.allocator
        for i in 0..<10_000 {
            total += score(2 + i % 4, 5, xs[:])
        }
    }
    fmt.println(total, tracker.total_allocation_count, tracker.total_memory_allocated)
}
