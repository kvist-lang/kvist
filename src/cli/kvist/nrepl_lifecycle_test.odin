package main

import "core:testing"
import "core:thread"

@(test)
nrepl_terminal_reply_allows_join_before_thread_exit :: proc(t: ^testing.T) {
    active := Nrepl_Active_Request{}
    handler := thread.Thread{}
    testing.expect(t, !nrepl_active_request_finished(&active, &handler))

    // An empty payload exercises the state transition without socket I/O.
    testing.expect(t, nrepl_send_terminal(active.socket, &active.request, ""))
    testing.expect(t, !thread.is_done(&handler))
    testing.expect(t, nrepl_active_request_finished(&active, &handler))

    nrepl_request_delete(&active.request)
    testing.expect(t, !nrepl_active_request_finished(&active, &handler))
}
