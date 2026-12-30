package kvist

import "core:fmt"

ownership_cleanup_skip_reason_text :: proc(
    reason: Ownership_IR_Cleanup_Skip_Reason,
) -> string {
    #partial switch reason {
    case .Captured_By_Closure:
        return "it is captured by a closure"
    case .Stored_Or_Mutable:
        return "it is stored in an aggregate or mutable place"
    case .None:
        return ""
    }
    return ""
}

emit_ownership_plan_diagnostics :: proc(
    e: ^Emitter,
    plan: Ownership_IR_Cleanup_Plan,
) -> (Compile_Error, bool) {
    // KVO001-KVO006 and KVO008 are formatted only from ownership-plan facts.
    // KVO007 is the intentionally syntactic defer-in-loop lint.
    for diagnostic in plan.diagnostics {
        #partial switch diagnostic.kind {
        case .Aggregate_Result_Fields_Uncertain:
            emit_coded_warning(
                e,
                fmt.tprintf(
                    "ownership of fields in result from %s cannot be proven consistent across returns and mutations; avoid replacing or escaping owned fields before return, clean up explicitly, or return a consistently owned aggregate",
                    display_head_name(diagnostic.subject),
                ),
                diagnostic.span,
                .Ownership_Automatic_Cleanup_Skipped,
                .Conservative,
            )
        case .Aggregate_Field_Ownership_Uncertain:
            emit_coded_warning(
                e,
                fmt.tprintf(
                    "ownership of aggregate field `%s` differs across branches; make every branch consistently owned or borrowed, or clean up the owned branch explicitly",
                    diagnostic.subject,
                ),
                diagnostic.span,
                .Ownership_Automatic_Cleanup_Skipped,
                .Conservative,
            )
        case .Result_Ownership_Uncertain:
            emit_coded_warning(
                e,
                fmt.tprintf(
                    "ownership of result from %s differs across return paths; return a consistently owned or borrowed value, or expose ownership explicitly",
                    display_head_name(diagnostic.subject),
                ),
                diagnostic.span,
                .Ownership_Automatic_Cleanup_Skipped,
                .Conservative,
            )
        case .Explicit_Aggregate_Cleanup_Conditional:
            note: ^Compile_Note
            guard := diagnostic.cleanup_guard
            if guard.span.end > guard.span.start {
                decl := &e.decls[guard.decl_index]
                name := decl.proc_decl.name_span
                procedure := ""
                if name.end > name.start && name.start >= 0 && name.end <= len(decl.source_file) &&
                   name.end <= guard.span.start && name.source == guard.span.source {
                    procedure = fmt.tprintf(" in %s", decl.source_file[name.start:name.end])
                }
                note = compile_note(
                    fmt.tprintf("one cleanup path%s requires this condition to be %s",
                                procedure, "false" if guard.when_false else "true"),
                    {source_path = decl.source_path, source_file = decl.source_file}, guard.span,
                )
            }
            emit_coded_warning(
                e,
                fmt.tprintf(
                    "explicit cleanup of aggregate field `%s` is path-dependent; automatic cleanup was disabled to avoid double-free, so ensure the cleanup procedure releases the field on every return path",
                    diagnostic.subject,
                ),
                diagnostic.span,
                .Ownership_Automatic_Cleanup_Skipped,
                .Conservative,
                note,
            )
        case .Automatic_Cleanup_Skipped:
            reason := ownership_cleanup_skip_reason_text(
                diagnostic.reason,
            )
            if reason == "" {
                continue
            }
            emit_coded_warning(
                e,
                fmt.tprintf(
                    "automatic cleanup for owned result `%s` was skipped because %s; clean it up explicitly after its last use or transfer ownership",
                    diagnostic.subject,
                    reason,
                ),
                diagnostic.span,
                .Ownership_Automatic_Cleanup_Skipped,
                .Conservative,
            )
        case .Use_After_Transfer:
            confidence := Compile_Warning_Confidence.Definite
            if diagnostic.certainty == .Conservative {
                confidence = .Conservative
            }
            emit_coded_warning(
                e,
                fmt.tprintf(
                    "owned local %s is used after ownership transfer",
                    diagnostic.subject,
                ),
                diagnostic.span,
                .Ownership_Use_After_Transfer,
                confidence,
            )
        case .Overwrite_Before_Cleanup:
            confidence := Compile_Warning_Confidence.Definite
            if diagnostic.certainty == .Conservative {
                confidence = .Conservative
            }
            emit_coded_warning(
                e,
                fmt.tprintf(
                    "owned local %s is overwritten before cleanup; delete it or return it before set!",
                    diagnostic.subject,
                ),
                diagnostic.span,
                .Ownership_Overwrite,
                confidence,
            )
        case .Unreleased_Local:
            confidence := Compile_Warning_Confidence.Definite
            if diagnostic.certainty == .Conservative {
                confidence = .Conservative
            }
            emit_coded_warning(
                e,
                fmt.tprintf(
                    "owned local %s is never deleted or returned; add (defer (delete %s)) or return it",
                    diagnostic.subject,
                    diagnostic.subject,
                ),
                diagnostic.span,
                .Ownership_Unreleased_Local,
                confidence,
            )
        case .Discarded_Result:
            message := "owned value is discarded; bind it and clean it up, or return it"
            if diagnostic.subject != "owned value" {
                if diagnostic.supports_scoped_cleanup {
                    message = fmt.tprintf(
                        "owned result from %s is discarded; destructure its results for automatic scoped cleanup, or return it",
                        diagnostic.subject,
                    )
                } else {
                    message = fmt.tprintf(
                        "owned result from %s is discarded; bind it and clean it up, or return it",
                        diagnostic.subject,
                    )
                }
            }
            emit_coded_warning(
                e,
                message,
                diagnostic.span,
                .Ownership_Discarded_Result,
                .Definite,
            )
        case .Local_Storage_Escape:
            proven := diagnostic.certainty == .Definite
            message := fmt.tprintf(
                "borrowed view %s local storage of `%s`. The storage expires at scope exit. Return an owned copy or borrow from caller-owned storage",
                "escapes" if proven else "may escape", diagnostic.subject,
            )
            if proven {
                // The inspection-only command reports this exact error and
                // its origin as a row. Continue to inspect later procedures.
                if inspecting_local_source(e) { continue }
                err := Compile_Error{code = .Ownership_Borrowed_Escape, message = message, span = diagnostic.span}
                origin := diagnostic.origin
                if origin.end > origin.start && origin.end <= len(e.current_source_file) && origin.source == diagnostic.span.source {
                    err.note = compile_note("local storage originates here", {
                        source_path = e.current_source_path, source_file = e.current_source_file,
                    }, origin)
                }
                return err, false
            }
            emit_coded_warning(e, message, diagnostic.span, .Ownership_Borrowed_Escape, .Conservative)
        case .Borrowed_Escape:
            emit_coded_warning(
                e,
                fmt.tprintf(
                    "borrowed value escapes owner `%s`; `%s` is released when this scope exits, so the borrowed value may become invalid; return an owned copy or keep the value within the owner's lifetime",
                    diagnostic.subject,
                    diagnostic.subject,
                ),
                diagnostic.span,
                .Ownership_Borrowed_Escape,
                .Conservative,
            )
        case .Borrowed_Use_After_Growth:
            owner := "the source array"
            if diagnostic.subject != "" { owner = fmt.tprintf("`%s`", diagnostic.subject) }
            emit_coded_warning(
                e,
                fmt.tprintf("borrowed view may be invalid after growth of %s. Take a fresh view after growth or copy the data first", owner),
                diagnostic.span,
                .Ownership_Borrowed_Escape,
                .Conservative,
            )
        case .Borrowed_Use_After_Destroy:
            confidence := Compile_Warning_Confidence.Definite
            qualifier := "has been "
            if diagnostic.certainty == .Conservative {
                confidence = .Conservative
                qualifier = "may have been "
            }
            emit_coded_warning(
                e,
                fmt.tprintf(
                    "borrowed value is used after owner `%s` %sdestroyed; move the use before cleanup or create an owned copy",
                    diagnostic.subject,
                    qualifier,
                ),
                diagnostic.span,
                .Ownership_Borrowed_Escape,
                confidence,
            )
        case .Local_Storage_Delete:
            confidence := Compile_Warning_Confidence.Definite
            message := "this borrowed view must not be deleted. Remove delete or :defer"
            if diagnostic.certainty == .Conservative {
                confidence = .Conservative
                message = "this view may borrow local array storage. Only delete an owned allocation"
            } else if diagnostic.subject != "" {
                message = fmt.tprintf(
                    "this view borrows local storage of `%s`. Remove delete or :defer. Local array storage needs no cleanup",
                    diagnostic.subject,
                )
            }
            emit_coded_warning(e, message, diagnostic.span, .Ownership_Delete_Borrowed, confidence)
        case .Borrowed_Delete_Result:
            confidence := Compile_Warning_Confidence.Definite
            if diagnostic.certainty == .Conservative {
                confidence = .Conservative
            }
            emit_coded_warning(
                e,
                fmt.tprintf(
                    "%s returns a borrowed view; do not delete it, delete the owner instead",
                    diagnostic.subject,
                ),
                diagnostic.span,
                .Ownership_Delete_Borrowed,
                confidence,
            )
        case .Borrowed_Delete_Local:
            confidence := Compile_Warning_Confidence.Definite
            if diagnostic.certainty == .Conservative {
                confidence = .Conservative
            }
            emit_coded_warning(
                e,
                fmt.tprintf(
                    "borrowed local `%s` must not be deleted; delete the owner instead",
                    diagnostic.subject,
                ),
                diagnostic.span,
                .Ownership_Delete_Borrowed,
                confidence,
            )
        }
    }
    return {}, true
}
