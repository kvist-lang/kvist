#!/usr/bin/env python3
"""Compare local Odin executables against one committed Kvist revision on POSIX."""

import argparse
import json
import os
from pathlib import Path
import platform
import shlex
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
FOCUSED = (
    "transform_callbacks_accept_reexported_item_types",
    "transform_callbacks_keep_distinct_item_identity",
    "transform_destinations_accept_reexported_item_types",
    "transform_destinations_preserve_nominal_types_and_entry_fields",
    "transform_destinations_retain_aliased_data",
    "imported_for_bindings_shadow_package_declarations_only_in_the_body",
    "borrowed_result_cleanup_checks_the_selected_slot",
    "projection_calls_follow_forwarded_record_fields",
    "projection_calls_recheck_imported_record_fields",
    "projection_calls_report_a_stale_field_after_try",
    "projection_storage_joins_conditional_inputs",
    "projection_storage_rejects_owned_argument_temporaries",
    "projection_storage_rejects_unproven_cursor_updates",
    "projection_storage_tracks_only_the_returned_root",
    "overload_argument_shapes_preserve_captures_and_try",
    "distinct_keys_select_plain_and_borrowed_results_before_try",
    "distinct_keys_require_a_unique_member_and_proven_storage",
    "pattern_bindings_reject_odin_name_collisions",
    "pattern_bindings_stay_in_their_own_scopes",
    "macro_templates_resolve_runtime_members_separately_from_evaluator_helpers",
    "storage_relocation_follows_imported_generic_calls_after_edits",
    "storage_relocation_is_a_parameter_effect",
    "keyword_values_share_parameter_slots_and_deferred_cleanup",
    "ambiguous_keyword_call_has_no_parameter_contract",
    "keyword_value_counts_as_a_borrow_argument",
    "try_preserves_group_dispatch_for_agreed_imported_results",
    "try_rejects_uncertain_overload_shapes_and_owners",
    "immediate_blocks_address_the_callers_storage",
    "address_of_inner_shadow_leaves_outer_capture_by_value",
    "immediate_blocks_check_address_uses_for_aggregate_results",
    "immediate_blocks_preserve_unproven_address_boundaries",
    "block_tuple_scopes_inputs_and_results",
    "block_tuple_rejects_escaping_storage",
    "inline_reduce_returns_continue_the_source",
    "reduction_state_types_distinguish_different_layouts",
    "library_steps_are_resolved_statically",
    "library_step_descriptors_are_private_to_xf",
    "storage_effects_agree_on_cleanup_and_inspection",
    "storage_effects_reject_escapes_and_alternate_owners",
    "storage_effects_recheck_selected_adapter_and_callback_after_edits",
    "projected_count_keys_require_live_text",
    "projected_stores_follow_the_key_result_and_destination",
    "projected_values_follow_updates_across_callbacks",
    "direct_map_values_follow_selected_store",
    "direct_map_values_distinguish_callback_results",
    "associated_text_checks_every_reader_exit",
    "associated_text_preserves_selected_borrows",
    "overload_slice_arguments_preserve_odin_dispatch",
    "overload_slice_arguments_follow_reordered_keywords",
    "overload_slice_arguments_keep_only_fresh_arrays_alive",
    "temporary_slice_arguments_require_a_reader",
    "overload_slice_arguments_respect_dynamic_members_and_local_callbacks",
    "record_callback_checks_field_use_independently_of_helper_name",
    "cleanup_hints_distinguish_words_from_parts_of_visible_names",
    "overload_defaults_select_before_emitting_and_tracking_arguments",
    "overload_defaults_require_an_unambiguous_visible_member",
    "transduce_if_statement_preserves_range_bindings_and_short_circuiting",
    "native_match_checks_the_subject_before_switching",
    "native_match_preserves_private_members_and_import_edits",
    "native_match_uses_private_planner_and_bounded_diagnostics",
    "native_match_preserves_pointer_identity_like_type_case",
    "native_match_resolves_pointer_aliases_in_the_declaring_package",
    "native_match_rejects_private_pointees_with_member_notes",
    "native_match_never_destructures_a_pointer_as_a_record",
    "native_match_keeps_pointer_layers_and_scalar_spellings",
    "native_match_rechecks_pointer_visibility_after_import_edits",
    "native_match_repl_uses_package_and_session_types",
    "struct_reader_maps_named_arguments_per_member_order",
    "struct_reader_reports_odin_group_and_source_argument",
    "storage_evidence_follows_the_argument_and_guard",
    "storage_evidence_distinguishes_iteration_disposal_and_transfer",
    "a_guarded_return_can_bypass_forwarded_record_cleanup",
    "temporary_table_requires_an_observing_consumer",
    "temporary_table_rechecks_imported_iteration",
    "local_lifetimes_explain_nested_storage_from_visible_builders",
    "local_lifetimes_require_the_actual_returned_array_and_visible_callback",
    "conditional_cleanup_notes_follow_the_field_into_the_guarding_procedure",
    "conditional_cleanup_note_distinguishes_false_arms_and_unguarded_sites",
    "possible_field_delete_invalidates_views_without_scheduling_a_second_delete",
    "scalar_transform_callbacks_capture_lexical_values_once",
    "scalar_transform_callbacks_require_the_lexical_signature",
    "transduce_uses_the_local_scalar_reducer_signature",
    "local_lifetimes_distinguish_row_copies_from_container_cleanup",
    "local_lifetimes_do_not_infer_element_cleanup_through_conditional_code",
    "record_reader_with_cleanup_name_preserves_the_caller_buffer",
    "record_reader_rechecks_the_imported_predicate_body",
    "returned_record_read_checks_each_exit_and_the_last_use",
    "returned_record_read_rechecks_the_imported_lookup",
    "returned_record_read_keeps_later_conditional_cleanup",
    "projected_reducer_separates_copies_from_borrowed_views",
    "projected_reducer_rechecks_an_imported_result",
    "empty_buffer_evidence_stops_at_growth_aliases_and_joins",
    "deferred_cleanup_follows_the_selected_array_parameter",
    "local_lifetimes_trace_loop_carried_owners_and_final_release",
    "local_lifetimes_stop_at_replacement_and_skip_dead_paths",
    "local_lifetimes_show_untracked_store_and_consuming_call_destinations",
    "projected_view_escape_requires_an_owner",
    "compile_hello_program", "compile_defstruct_program", "repl_unquote_odin_string",
    "compile_repl_semantic_plan_uses_expanded_and_typed_forms",
    "compile_soa_column_helpers", "compile_arr_sort_by_supports_captured_callbacks",
    "emitter_import_cache_owns_odin_root", "cli_reload_command_discovers_sibling_reload_adapter",
    "reject_imported_odin_callback_mismatches", "odin_proc_group_requires_shared_parameter_types",
    "macroexpand_path_resolves_siblings_imports_and_retained_forms",
    "generated_package_constants_bind_in_the_invoking_package",
    "generated_package_names_use_the_callers_spelling_and_scope",
    "macro_name_preserves_source_spelling_while_update_uses_the_resolved_function",
    "callable_generated_receivers_are_distinct_across_packages",
    "local_callable_callbacks_respect_signatures_and_borrowing",
    "generated_package_procedures_follow_the_invocation_scope",
    "generated_package_procedures_validate_visibility_after_expansion",
    "mapping_preserves_caller_generics",
    "protocol_callbacks_share_a_result_binding_in_either_order",
    "protocol_callback_overloads_can_use_a_later_callbacks_result",
    "protocol_chains_trace_each_join_input_and_stop_at_copies",
    "protocol_chains_merge_shared_intermediates_by_input",
    "projection_cleanup_wraps_each_two_input_callback_once",
    "projection_cleanup_proves_each_callback_independently",
    "projection_cleanup_ignores_unrelated_receiver",
    "collection_item_borrows_follow_named_results",
    "callback_result_slots_follow_only_the_selected_view",
    "callback_result_slots_reject_scratch_views_in_user_libraries",
    "collection_item_slots_reject_scratch_storage",
    "scratch_checks_each_combining_input",
    "scratch_stops_at_independent_callback_results",
    "scratch_separates_receivers_with_equal_item_types",
    "standard_protocols_match_each_explicit_receiver", "standard_protocols_compose_public_adapters",
    "mapcat_record_locals_check_mutations_through_helpers",
    "mapcat_record_overloads_see_the_loop_index",
    "result_buffers_check_each_helper_argument_before_cleanup",
    "result_buffers_preserve_slice_lifetimes_across_calls",
    "result_buffers_recheck_forwarded_cleanup_after_import_changes",
    "forwarded_array_cleanup_tracks_the_actual_slot",
    "forwarded_array_updates_keep_the_callers_cleanup",
    "forwarded_array_inspection_does_not_reuse_a_foreign_prefix",
    "forwarded_array_deletes_require_an_exact_call",
    "storage_writes_follow_the_selected_pointer_through_helpers",
    "storage_writes_respect_shadowed_static_callbacks",
    "storage_writes_check_every_alias_of_a_projected_record",
    "protocol_callback_borrows_follow_reordered_declarations",
    "protocol_fold_tracks_seed_and_items_separately",
    "protocol_buffer_arguments_check_the_declared_item_slot",
    "scratch_follows_declared_receiver_and_projection",
    "scratch_tracks_accumulators_and_grouped_items",
    "scratch_rechecks_imported_projection_bodies",
    "projection_cleanup_follows_callback_and_rejected_arm",
    "projection_cleanup_rechecks_imported_consumers",
    "accumulator_contract_follows_driver_and_forwarder_slots",
    "accumulator_contract_rejects_unproven_driver_effects",
    "accumulator_contract_checks_fold_body_before_trusting_signature",
    "thread_last_uses_transform_grammar_and_consumer_slots",
    "thread_last_declared_transform_compiles_in_package_and_eval",
    "array_reader_uses_selected_parameter_effects", "array_reader_preserves_unknown_and_destructive_calls",
    "array_reader_rechecks_transitive_imports", "constructor_fields_scope_temporary_collection_inputs",
    "constructor_fields_preserve_nested_borrow_boundaries",
    "mapcat_tracks_observed_inputs_across_helper_slots", "mapcat_observes_promoted_record_arguments",
    "mapcat_checks_promoted_constructor_arguments", "compile_parenthesizes_native_slice_literal_used_as_loop_collection",
    "protocol_item_borrows_follow_the_declared_receiver_and_siblings",
    "thread_last_mapcat_uses_into_transform", "thread_last_mapcat_preserves_ordinary_calls",
    "deferred_into_seed_protects_slots_and_text_separately", "borrowed_reduction_tracks_into_seed_elements",
    "mapcat_record_slots_only_copy_scalars_from_handles", "collection_aliases_clean_up_fresh_let_initializers",
    "block_arrays_lend_slices_to_readers",
    "let_initializers_isolate_sibling_scopes",
    "collection_enums_follow_native_specializations",
    "native_selection_packages_follow_indirect_helpers",
    "collection_aliases_preserve_independent_owners_across_packages",
    "collection_aliases_track_make_literals_and_borrowed_identity",
    "collection_aliases_preserve_slice_dependencies", "collection_aliases_stop_at_distinct_types",
    "mapcat_record_slots_require_independent_text", "mapcat_record_slots_reject_nested_owners",
    "mapcat_record_slots_keep_the_borrowed_input_live", "mapcat_record_slots_follow_the_selected_constructor",
    "mapcat_uses_the_emitted_callback_scope_for_cleanup",
    "mapcat_reducible_respects_scratch_lifetime", "mapcat_checks_inner_source_contract",
    "compile_take_scoped_to_each_mapcat_input", "compile_mapcat_releases_only_fresh_buffers",
    "exhaustive_case_never_proves_a_local_type_from_the_package",
    "local_slice_fields_follow_struct_copies_and_replacements",
    "compile_borrow_growth_warns_at_use", "compile_borrow_growth_preserves_current_views",
    "compile_borrow_growth_respects_declarations_and_escaping_views",
    "compile_borrow_growth_follows_unchanged_generic_arguments",
    "core_traversals_discovered_without_other_collection_calls",
    "into_destinations_distinguish_values_from_threaded_types",
    "core_traversals_leave_application_names_alone",
    "core_identity_is_one_ordinary_function", "core_identity_discovered_in_saved_steps_alone",
    "core_identity_is_weak_and_does_not_load_for_shadowed_values",
    "core_identity_eager_inference_also_works_for_user_functions",
    "unchanged_generic_result_preserves_native_array_owner",
    "call_inspection_identifies_exact_generic_returns",
    "named_result_arguments_are_scoped_to_the_selected_call",
    "named_result_cache_rechecks_body_changes_and_reordered_inputs",
    "named_call_reports_and_checks_the_same_owner_per_result",
    "named_result_paths_preserve_alternatives_and_shadowing",
    "named_result_reports_keep_cleanup_and_origin_separate",
    "named_result_mixed_ownership_never_guesses_a_destructor",
    "forwarded_result_origin_invalidates_an_unchanged_caller",
    "generic_slice_origins_survive_type_parameter_renaming",
    "constraint_selection_keeps_per_result_facts",
    "reassignment_retains_possible_sources_without_choosing_cleanup",
    "package_scalar_name_distinguishes_type_and_callable",
    "protocol_view_tracks_the_selected_receiver_through_a_wrapper",
    "map_projection_tracks_requested_keys_through_forwarding",
    "map_projection_rejects_borrowed_keys_values_and_unproven_writes",
    "data_integer_policy_is_local_to_each_reader",
    "data_integer_policy_requires_a_literal_pair",
    "tail_let_can_shadow_a_named_result",
    "slice_of_parameter_storage_needs_an_address",
    "expression_blocks_and_callbacks_cannot_return_local_views",
    "local_escape_diagnostic_survives_eval_and_package_edits",
    "borrowed_views_of_local_arrays_expire_without_a_destructor",
    "slice_literal_prefix_cannot_escape_its_storage", "compile_arr_package_scan_helpers_support_captured_callbacks",
    "local_borrow_audit_preserves_mixed_paths_and_inferred_owners",
    "local_storage_values_clones_and_caller_views_are_safe",
    "protocol_callback_accepts_generic_slice_elements_only_inside_slices",
    "fresh_native_fields_preserve_cleanup_and_invalidate_old_views",
    "unproven_native_replacement_keeps_the_consumed_field_diagnostic",
    "guarded_named_result_requires_the_same_owned_fields_on_every_exit",
    "zero_and_borrowed_struct_exits_need_no_native_cleanup",
    "guarded_result_cleanup_tracks_imported_producer_edits",
    "callbacks_capture_elements_of_imported_string_splits",
    "local_lifetimes_resolve_shadowed_writes_and_last_reads",
    "local_lifetimes_share_kvo005_origins_and_preserve_checks",
    "local_lifetimes_separate_scope_cleanup_delete_and_transfer",
    "local_lifetimes_retain_the_original_storage_across_replacement",
    "local_lifetimes_identify_pattern_siblings_and_owned_fields",
    "compile_foreign_as_a_kvist_identifier",
    "mixed_cleanup_uses_argument_slots_for_calls_and_lifetimes",
    "mixed_cleanup_still_rejects_use_after_consumption",
    "mixed_cleanup_rechecks_a_changed_imported_body",
    "package_context_tracks_unanchored_and_unsaved_files",
    "directory_context_validates_sibling_packages_without_changing_direct_selection",
    "replacement_moves_only_a_fresh_exclusive_buffer",
    "projected_native_buffers_cannot_be_consumed_through_aliases",
    "keep_transform_cleanup_follows_the_emitted_callback",
    "saved_keep_rechecks_private_allocation_after_import_edit",
    "visible_element_writes_override_cleanup_name_hints",
    "branches_follow_reexported_struct_aliases_without_erasing_distinct_types",
    "local_lifetimes_follow_guarded_cleanup_into_generated_odin",
    "local_lifetimes_keep_only_guards_shared_at_joins_and_loop_exits",
    "local_lifetimes_distinguish_conditional_borrows_from_joined_escapes",
    "record_producers_check_all_returns_and_pointer_effects",
    "record_producer_rechecks_private_pointer_helper_after_import_edit",
    "grouped_replacement_needs_a_complete_set_of_independent_writes",
    "temporary_split_projection_releases_only_the_descriptor_array",
    "temporary_split_projection_rejects_invalid_views",
    "map_intersection_takes_keys_from_the_iterated_table",
    "map_key_source_invalidates_unchanged_caller_after_import_edit",
    "map_key_mapping_is_shared_with_generated_calls_and_respects_shadowing",
    "returning_a_map_pipeline_cleans_the_owned_receiver_once",
    "local_string_sequences_copy_descriptors_without_consuming_their_owner",
    "package_let_masks_names_after_their_initializer",
    "packaged_reducer_capture_keeps_local_binding_names",
    "native_case_checks_arm_local_payloads_and_the_default",
    "returning_a_record_needs_a_path_to_the_input_storage",
    "conditional_string_in_a_local_wrapper_needs_an_owner",
    "package_thread_macro_preserves_nested_callback_type_arrows",
    "native_map_functions_need_an_explicit_import",
    "native_map_functions_keep_static_callbacks_and_local_shadowing",
    "fresh_plain_map_can_leave_a_deferred_source_scope",
    "compact_map_values_preserve_slice_and_array_types",
    "core_functions_compose_across_declarations", "core_function_signatures_reject_ambiguous_operands",
    "deferred_inputs_allow_enum_and_scalar_aliases", "deferred_aliases_do_not_hide_borrowed_storage",
    "native_tail_panic_terminates_without_a_return_value", "shadowed_tail_panic_still_returns_a_value",
    "plain_struct_aliases_keep_constructors_and_conversions", "reexported_struct_alias_uses_public_constructor",
    "compact_array_bounds_resolve_complete_source_names", "compact_array_bounds_use_the_owning_package",
    "returned_structs_keep_borrowed_views_and_owned_copies_separate",
    "caller_retains_cleanup_for_text_returned_in_a_tuple_field",
    "real_text_consumption_still_rejects_deferred_cleanup",
    "repeated_tuple_views_leave_one_cleanup_with_the_caller",
    "locally_owned_view_arguments_cannot_escape_through_returned_fields",
    "compile_flat_multi_return_binding", "runtime_def_slice_literals_keep_package_storage",
    "qualified_enum_aliases_follow_only_public_members",
    "runtime_def_alias_keeps_distinct_scalar_fields",
    "runtime_def_alias_reads_the_imported_binding", "runtime_data_alias_retains_the_original_value",
    "runtime_def_alias_stays_immutable", "runtime_def_alias_never_infers_a_second_native_owner",
    "imported_postfix_fields_preserve_the_selector", "nested_reduction_requires_a_direct_adapter_import",
    "nested_struct_keeps_its_own_protocol_registration",
    "conditional_tuple_binds_after_selected_call", "conditional_tuple_preserves_aliases_and_branch_cleanup",
    "conditional_tuple_reports_incompatible_branches", "conditional_sequence_and_data_still_destructure_one_value",
    "conditional_tuple_specializes_before_result_guard",
    "conditional_handles_preserve_aliases_and_scope",
    "conditional_handles_keep_try_status",
    "conditional_handles_reject_distinct_types",
    "conditional_handles_reject_unproven_storage",
    "conditional_handles_require_one_live_origin",
    "conditional_handles_try_runs_only_selected_branch",
    "conditional_handles_recheck_imported_helper",
    "overload_scalar_and_record_preserve_imported_collection_results",
    "overload_decisions_follow_imported_index_and_try",
    "overload_decisions_supply_one_ownership_contract",
    "overload_decisions_keep_uncertain_owners_unresolved",
    "overload_decisions_preserve_explicit_default_selection",
    "overload_decisions_separate_common_results_from_a_unique_member",
    "overload_decisions_apply_omitted_defaults_before_try",
    "map_key_insertion_and_duplicate_discharge_cleanup_per_branch",
    "external_owner_refresh_expires_aliases_but_preserves_retained_copies",
    "external_lifetime_preserves_keyword_result",
    "external_lifetime_signature_slots",
    "external_lifetime_rejects_bad_signatures",
    "external_lifetime_import_cache_tracks_contract",
    "try_overload_forwards_only_proven_unchanged_record_arguments",
    "conditional_views_track_each_possible_owner",
    "conditional_views_keep_named_destination_separate",
    "conditional_views_require_live_sources_on_every_path",
    "external_expiry_distinguishes_return_paths",
    "external_expiry_follows_named_calls_and_preserves_new_views",
    "external_expiry_keeps_branch_owners_and_shadowed_locals_separate",
    "external_expiry_rechecks_private_import_edits",
    "external_expiry_requires_agreement_for_definite_overload_effects",
    "external_expiry_requires_evidence_in_recursive_helpers",
    "external_expiry_distinguishes_loop_sources_from_inner_bindings",
    "external_expiry_respects_match_bindings",
    "external_inspection_preserves_calls_and_source_arguments",
    "external_inspection_keeps_ambiguous_calls_on_the_group",
    "external_inspection_ignores_shadowed_and_unrelated_calls",
    "external_inspection_follows_private_import_edits",
    "external_inspection_reports_each_possible_source",
    "external_methods_preserve_selected_view_lifetimes",
    "external_views_follow_the_selected_result_and_owner",
    "external_views_distinguish_lexical_owners_and_branch_paths",
    "external_views_require_overload_agreement",
    "try_unique_overload_checks_nested_record_text_on_all_exits",
    "try_unique_overload_rejects_nested_buffers_and_ambiguous_handles",
    "try_unique_overload_uses_selected_member_cleanup_and_borrow_checks",
    "try_unique_overload_rechecks_later_producers_after_lowering",
    "reduced_callbacks_use_the_lexical_result_signature",
    "reduced_callbacks_check_every_slot_before_discard",
    "reduced_callbacks_require_concrete_generic_storage",
    "direct_return_call_mapping_is_per_node_and_scope", "direct_return_call_preserves_source_location_across_consumers",
    "protocol_overload_ranks_each_receiver_independently",
    "deferred_record_per_field_sources", "deferred_record_keeps_uncertain_dependencies",
    "scalar_protocol_methods_as_static_callbacks", "scalar_protocol_callback_errors",
    "static_lookup_fallback_requires_plain_result", "optional_managed_and_owned_results",
    "callbacks_capture_destructured_overload_results",
    "keep_overloads_follow_the_pipeline_input", "keep_overloads_validate_the_selected_callback",
    "keep_overloads_track_private_package_members",
    "static_text_readers_follow_selected_body_and_fallback", "static_text_readers_protect_temporary_inputs",
    "static_text_readers_respect_shadowing_and_copies", "static_text_readers_reject_discarded_owners",
    "struct_key_selects_the_reader_but_does_not_own_the_text",
    "optional_text_follows_concrete_and_generic_wrappers",
    "optional_text_tracks_rebuilt_keys_aliases_and_fallbacks",
    "inline_text_input_rejects_ownerless_fresh_fields",
    "inline_text_read_preserves_caller_cleanup", "inline_text_read_does_not_borrow_a_consumed_sibling",
    "static_callback_supplies_zero_default_and_forwards_dependent_types",
    "optional_text_rejects_dropped_owners", "optional_text_keeps_input_and_fallback_live",
    "named_text_separates_static_projected_and_mixed_results", "scalar_protocol_accepts_borrowed_text_in_nested_rows",
    "optional_slice_tracks_both_return_paths", "optional_slice_requires_explicit_ownership",
    "optional_slice_allows_in_scope_views", "qualified_binding_fields_follow_package_exports_and_edits",
    "local_binding_fields_keep_their_package_prefix", "imported_record_fields_resolve_after_initializer_expansion",
    "generated_binding_fields_follow_nested_constructors_and_cache_edits",
    "reducible_callback_checks_applied_result_against_destination",
    "collection_into_rejects_reducible_source_for_data_target",
    "collection_into_preserves_data_array_and_user_generic_dispatch",
    "standard_collection_projections", "standard_collection_boundaries",
    "compile_source_package_rewrites_compact_types_and_keeps_enum_variants", "callable_repl_uses_the_same_reader",
    "callable_values_preserve_results_and_scope", "callable_checks_registration_and_arity",
    "callable_adapters_keep_dependencies_acyclic_and_invalidate_callers", "callable_registration_from_imported_macro",
    "callable_readers_bind_all_mapping_results", "imported_transform_errors_point_to_the_consumer",
    "callable_package_constants_as_unary_callbacks", "callable_callbacks_require_matching_input_and_result",
    "callable_callback_shadowing_respects_saved_rule", "callable_keep_preserves_reader_ownership",
    "saved_callable_keep_rechecks_reader_after_import_edit",
    "destructured_overloads_keep_concrete_reduction_sources", "destructured_overloads_leave_ambiguous_sources_unknown",
    "standard_protocols_admit_explicit_value_calls", "standard_protocols_reject_wider_contracts",
    "source_import_identity_uses_the_importer_even_without_a_directory",
    "source_import_identity_preserves_aliases_and_distinct_roots",
    "deferred_inputs_supply_lengths_to_fresh_allocations", "explicit_return_checks_deferred_inputs_by_slot",
    "deferred_measurements_do_not_hide_borrowed_storage",
    "deferred_native_pointee_cleanup_follows_the_selected_parameter",
    "deferred_pointer_observer_keeps_automatic_cleanup",
    "deferred_discard_uses_statement_lowering_at_scope_exit",
    "native_pointee_cleanup_invalidates_borrows_when_executed",
    "shadowed_delete_does_not_consume_native_pointee",
    "set_vector_uses_the_destination_array_type",
    "recur_rejects_invalid_targets_arguments_and_ownership", "recur_emits_a_native_loop_and_maps_updates_to_source",
    "direct_tail_calls_share_recur_lowering_and_keep_source_spans",
    "direct_tail_calls_select_only_the_returning_paths", "ordinary_calls_keep_their_frame_and_call_contract",
    "direct_tail_calls_respect_nested_targets_and_user_named_recur",
    "try_validates_status_and_payload_before_odin", "try_rejects_ambiguous_partial_ownership",
)
EXAMPLES = {
    "language/protocols": "23", "language/composition": "6 true 18",
    "language/hello": "hello from kvist",
    "language/try": "2 Invalid",
    "language/loop": "17\n21",
    "collections/package-tour": "18",
    "collections/frost-spells": ("First spell 2 days after reading 3 days\nFrost spells in days [1, 3]\n"
                                  "Frost spells in days [1]\nTotal frost days 7"),
    "collections/peak-readings": "Group 1 peaked at 20 in minute 2\nGroup 2 peaked at 19 in minute 4",
    "collections/running-balances": "Balance 50 Low 50\nBalance 35 Low 35\nBalance -5 Low -5\nBalance 7 Low -5\nClosing balance 7",
    "packages/soa": "1\n46",
    "collections/orders-report": "922\n922\n922\n922",
    "collections/reusable-transforms": "Revenue 195\nLatest payments [100, 45]",
    "interop/core/core-encoding-formats": "65 3 8080 2",
    "interop/core/core-text-encoding": "true 3 42 5 64",
}
EXPERIMENTAL_FLAGS = tuple(
    f"-define:KVIST_EXPERIMENTAL_{name}=true"
    for name in ("DERIVATION", "BUILD_CALL", "EXTENSIONS", "HYGIENE", "TYPED_MACROS", "EXTERNAL_OWNERS")
)
EXPERIMENTAL_SUITES = (
    "typed-macros/tests", "static-extensions/stdlib",
    "framed-stream/decoder-tests", "framed-stream/delivery-tests", "core-expansion/push",
    "core-foundations/composition", "core-foundations/ordering/tests",
    "core-foundations/printing/tests", "core-foundations/tests", "core-foundations/resolution",
    "core-foundations/membership", "core-foundations/reader-consumer", "core-foundations/lookup-output",
    "core-foundations/lookup-keys", "core-foundations/lookup-ownership", "core-foundations/requirements",
    "core-foundations/native-results", "core-foundations/callbacks", "core-foundations/combined",
    "core-foundations/results/tests", "native-keys", "core-foundations/manifest-tests",
    "core-foundations/identity", "core-foundations/local", "core-foundations/combinators",
    "core-foundations/runtime", "core-foundations/expansion", "core-foundations/inbox-tests",
    "library-transducers", "open-transforms", "owned-groups", "transform-bindings/push", "derivation/records/tests",
    "derivation/records/typed-tests", "buildtime/dependencies/tests", "buildtime/strings", "macro-hygiene",
    "macro-hygiene/derivation", "static-extensions/constraints",
)
# Check the output format, object type and CPU, even when the host can
# silently emit a usable object with the wrong target.
OBJECT_HEADERS = {
    # ELF class, little endian, ET_REL and e_machine
    "linux_i386": ((0, "7f454c460101"), (16, "01000300")),
    "linux_amd64": ((0, "7f454c460201"), (16, "01003e00")),
    "linux_arm64": ((0, "7f454c460201"), (16, "0100b700")),
    # Mach-O 64-bit, cputype and MH_OBJECT
    "darwin_amd64": ((0, "cffaedfe07000001"), (12, "01000000")),
    "darwin_arm64": ((0, "cffaedfe0c000001"), (12, "01000000")),
    # COFF IMAGE_FILE_MACHINE_I386 and IMAGE_FILE_MACHINE_AMD64
    "windows_i386": ((0, "4c01"),),
    "windows_amd64": ((0, "6486"),),
}
SUITES = (
    "core-collection", "arr-package", "ownership-transfer", "ownership-data-matrix",
    "ownership-data-api", "ownership-data-edge", "ownership-overload",
    "ownership-range", "transform-exit",
)


def environment(lane, compiler):
    env = dict(os.environ)
    for key in ("ODIN_ROOT", "KVIST_ROOT", "KVIST_NO_COMPILE_CACHE", "KVIST_LLVM_LIBRARY",
                "LLVM_CONFIG", "KVIST_TEST_REQUIRE_ODIN_LLVM"):
        env.pop(key, None)
    # LLVM discovery inspects every Odin on PATH, even entries after the selected one.
    search = [item for item in os.get_exec_path(env)
              if item and not (Path(item) / "odin").is_file()]
    wrapper = lane / "bin" / "odin"
    wrapper.parent.mkdir()
    wrapper.write_text(
        '#!/bin/sh\nprintf "%s\\n" "$*" >> "$ODIN_TRACE"\n'
        f'exec {shlex.quote(str(compiler))} "$@"\n'
    )
    wrapper.chmod(0o700)
    env.update(PATH=os.pathsep.join([str(wrapper.parent), str(compiler.parent), *search]),
               TMPDIR=str(lane) + "/", ODIN_TRACE=str(lane / "trace"),
               KVIST_CACHE_DIR=str(lane / "cache"), KVIST_PBT_CACHE_DIR=str(lane / "pbt"))
    return env


def check_cache(run, base):
    # The comparison keeps input, output and library paths stable even after
    # switching compilers. A cache miss at the boundary is fine.
    output = base / "generated"
    statuses = []
    previous = None
    for disabled in (False, False, True):
        output.mkdir()
        try:
            timing = base / "timing.json"
            run("./kvist", "compile", "experiments/static-extensions/stdlib/implicit/main.kvist",
                "--packages", "-o", output / "main.odin", "--map", output / "main.map",
                "--timings-json", timing, KVIST_CACHE_DIR=str(base / "cross-cache"),
                KVIST_NO_COMPILE_CACHE="1" if disabled else "")
            statuses.append(json.loads(timing.read_text()).get("cache_status"))
            if not (output / "main.odin").is_file() or not (output / "main.map").is_file():
                raise ValueError("compile did not produce both source and map")
            files = {p.relative_to(output): p.read_bytes() for p in output.rglob("*") if p.is_file()}
            if previous is not None and files != previous:
                raise ValueError("generated code or source maps changed with the cache disabled or warm")
            previous = files
        finally:
            shutil.rmtree(output)
    if statuses[0] not in ("hit", "miss") or statuses[1:] != ["hit", "disabled"]:
        raise ValueError(f"unexpected cache statuses {statuses}")
    print("  cache", *statuses, flush=True)


def check_test_context(run, lane, experimental):
    # A declaration enables debug capture in the entry package. A let
    # inside an assertion must not become visible at the next assertion.
    if experimental:
        source = "experiments/typed-macros/tests/main.kvist"
        request = '(json.defencoder write-user m.User)\n(write-user (m.User 7 "Ada"))'
        expected = '{:id 7 :name "Ada"}\n'
    else:
        source = lane / "test-context/main.kvist"
        source.parent.mkdir()
        source.write_text('''(package tests)
(import t "kvist:test")
(t.deftest nested
  (t.is (= 42 (let [inner 21] (+ inner inner))))
  (t.is true))
''')
        request = "(defn answer [] -> int 42)\n(answer)"
        expected = "42\n"
    data = json.dumps(dict(id="1", op="eval", source=request)) + "\n"
    response = run("./kvist", "repl", source, "--protocol", "jsonl", stdin=data)
    events = [json.loads(line) for line in response.splitlines()]
    if ([e.get("text") for e in events if e["kind"] == "output"] != [expected] or
            [e.get("success") for e in events if e["kind"] == "complete"] != [True]):
        raise ValueError(f"REPL definition in a test package failed\n{response[-3000:]}")
    print("  REPL definition in a test package", flush=True)


def check_borrow_diagnostic(run, lane, root):
    # Check editor-relative ranges and recovery without calling the invalid definition.
    source = lane / "borrow/main.kvist"
    source.parent.mkdir()
    source.write_text("(package main)\n")
    invalid = (root / "benchmarks/agent_changes/borrow/start.kvist").read_text()
    requests = [
        dict(op="eval", id="bad", source=invalid, source_path="editor.kvist", line=13, column=4),
        dict(op="eval", id="good", source="(+ 1 2)"),
    ]
    data = "".join(json.dumps(item) + "\n" for item in requests)
    response = run("./kvist", "repl", source, "--protocol", "jsonl", stdin=data)
    events = [json.loads(line) for line in response.splitlines()]
    diagnostics = [d for e in events if e["kind"] == "diagnostics" for d in e["diagnostics"]]
    ranges = [(d["severity"], d["source_path"], d["line"], d["column"]) for d in diagnostics]
    if (ranges != [("error", "editor.kvist", 16, 5), ("note", "editor.kvist", 14, 9)] or
            diagnostics[0].get("code") != "KVO005" or diagnostics[0].get("confidence") != "definite" or
            diagnostics[0].get("name") != "invalid-borrow-lifetime" or
            [e["success"] for e in events if e["kind"] == "complete"] != [False, True] or
            [e["text"] for e in events if e["kind"] == "output"] != ["3\n"]):
        raise ValueError(f"REPL local borrow diagnostic or recovery failed\n{response[-3000:]}")
    print("  REPL local view error, storage origin and recovery", flush=True)


def check_incremental_generations(run):
    # Exercise the actual worker with the ordinary CLI environment. Verify
    # the execution path so a successful native fallback cannot mask a miss.
    requests = []
    for factor in (2, 3):
        requests.extend([
            dict(op="eval", id=f"define-{factor}", no_print=True, defer_debug_values=True,
                 source=f"(defn scale [n: int] -> int (* n {factor}))"),
            dict(op="eval", id=f"call-{factor}", source="(scale 14)"),
        ])
    requests.append(dict(op="close", id="close"))
    response = run("./kvist", "repl", "examples/language/hello.kvist", "--protocol", "jsonl",
                   stdin="".join(json.dumps(r) + "\n" for r in requests))
    events = [json.loads(line) for line in response.splitlines()]
    definitions = [e.get("id") for e in events if e.get("kind") == "timings"
                   and e.get("execution_path") == "incremental-native"]
    values = [e.get("text") for e in events if e.get("kind") == "output"]
    if (definitions != ["define-2", "define-3"] or values != ["28\n", "42\n"]
            or any(e.get("success") is False for e in events)):
        raise ValueError(f"incremental REPL redefinition failed\n{response[-3000:]}")
    print("  two incremental REPL definitions and calls verified", flush=True)


def check_native_generations(run, lane):
    # More than eight generations expose accidental sharing of the Odin
    # thread-local cleaner table. A generic context also catches attempts
    # to register an unspecialized procedure as a native function pointer.
    requests = [{"op": "eval", "source": f"(if (same? {i} {i}) {i} -1)"} for i in range(12)]
    requests.append({"op": "close"})
    data = "".join(json.dumps(dict(r, id=str(i))) + "\n" for i, r in enumerate(requests))
    response = run("./kvist", "repl", "examples/language/polymorphism.kvist",
                   "--execution", "native", "--protocol", "jsonl", stdin=data)
    events = [json.loads(line) for line in response.splitlines()]
    values = [e.get("text") for e in events if e.get("kind") == "output"]
    if values != [f"{i}\n" for i in range(12)] or any(e.get("success") is False for e in events):
        raise ValueError(f"native REPL generation failed\n{response[-3000:]}")
    print("  12 native REPL generations with generic context", flush=True)

    # Build both sides of the reload boundary without starting a watch loop.
    root = lane / "reload-step"
    run("./kvist", "dev", "--reload", "examples/reload/reload_step_demo/main.kvist",
        "--generated-dir", root, "--rebuild")
    run("odin", "build", root / "host", "-out:" + str(root / "reload-host"))
    print("  reload module and host linked", flush=True)


def check_object(path, target):
    with path.open("rb") as obj:
        header = obj.read(20)
    if len(header) != 20 or any(not header.startswith(bytes.fromhex(signature), offset)
                                for offset, signature in OBJECT_HEADERS[target]):
        raise ValueError(f"{path} has the wrong object header for {target}: {header.hex()}")


def check_targets(run, lane, targets, flags, defines):
    programs = {"orders": "examples/collections/orders-report.kvist"}
    if defines:
        programs["typed"] = "experiments/typed-macros/app/main.kvist"
        programs["derived"] = "experiments/derivation/app/main.kvist"
        programs["integers"] = "experiments/buildtime/integers/main.kvist"
    for name, path in programs.items():
        # Keep each consumer's generated dependencies with its own root.
        (lane / name).mkdir()
        run("./kvist", "compile", path, "--packages", "-o", lane / name / "main.odin")
    for target in targets:
        print(f"  {target} CLI, compiler tests and generated packages", flush=True)
        target_flags = [f"-target:{target}", "-warnings-as-errors"]
        build = [*target_flags, "-build-mode:obj", "-use-single-module"]
        # A fresh output per invocation prevents a stale host object from passing.
        with tempfile.TemporaryDirectory(dir=lane) as directory:
            obj = Path(directory) / "cli.o"
            run("odin", "build", "src/cli/kvist", *build, *flags, f"-out:{obj}")
            check_object(obj, target)
            run("odin", "check", "tests", "-no-entry-point", *target_flags, *defines)
            for name in programs:
                obj = Path(directory) / f"{name}.o"
                run("odin", "build", lane / name / "main.odin", "-file", *build, f"-out:{obj}")
                check_object(obj, target)


def verify(source, lane, compiler, options):
    env = environment(lane, compiler)

    def run(*args, expected=None, stdin=None, **settings):
        result = subprocess.run(args, cwd=source, env=dict(env, **settings), input=stdin,
                                stdout=subprocess.PIPE, text=True, check=True)
        output = result.stdout.rstrip("\n")
        if expected is not None and output != expected:
            raise ValueError(f"{args} printed {output!r}, expected {expected!r}")
        return output

    odin_root = run("odin", "root")
    print(run("odin", "version"), odin_root, flush=True)
    report = run("odin", "report")
    if "Backend: LLVM" not in report:
        raise ValueError(f"Odin did not report an LLVM backend\n{report}")
    print("\n".join(line for line in report.splitlines() if line.lstrip().startswith(
        ("Odin:", "OS:", "CPU:", "Backend:"))), flush=True)
    defines = EXPERIMENTAL_FLAGS if options.experimental else ()
    flags = [*defines]
    if options.release:
        flags.append("-o:speed")
    run("odin", "build", "src/cli/kvist", *flags, "-warnings-as-errors", "-out:./kvist")
    if Path(run("./kvist", "root")).resolve() != source / "src/kvist":
        raise ValueError("CLI selected the wrong Kvist package root")

    if options.target:
        check_targets(run, lane, options.target, flags, defines)
    if options.cross_only:
        return

    if options.require_static_overloads:
        print("  generic static callbacks in an overload group", flush=True)
        run("./kvist", "run", "experiments/static-extensions/overloaded-callback/main.kvist",
            expected="5")

    if options.installed:
        print("  isolated standard installation", flush=True)
        print(run("./scripts/test_install.sh"), flush=True)

    trace = Path(env["ODIN_TRACE"])
    trace.write_text("")
    for name, expected in EXAMPLES.items():
        run("./kvist", "run", f"examples/{name}.kvist", expected=expected)
        if name == "language/hello" and not any(
                line.startswith("build ") and "generated.odin" in line
                for line in trace.read_text().splitlines()):
            raise ValueError("Kvist did not build hello through the selected Odin")
    if options.experimental:
        run("./kvist", "run", "experiments/core-foundations/manifest-app/main.kvist",
            expected="1.2.0\n1.3.0")
        run("./kvist", "run", "experiments/typed-macros/app/main.kvist",
            expected='åpen åpen åpen\n{:id 7 :name "Ada"}\nWrite')
        run("./kvist", "run", "experiments/derivation/app/main.kvist",
            expected='{:id 7 :name "Ada"}\nWrite')
        run("./kvist", "run", "experiments/buildtime/integers/main.kvist",
            expected="-32 4 7 10 49 133\n-32 4 7 10 49 133\n2 0 2 0")
    print("  example results and Odin subprocess verified", flush=True)
    requests = [
        {"op": "eval", "source": "(defn foo [x: int] -> int (+ x 1))"},
        {"op": "eval", "source": "(foo 10)"},
        {"op": "eval", "source": "(defn foo [x: int] -> int (+ x 100))"},
        {"op": "eval", "source": "(foo 10)"},
        {"op": "eval", "source": "(defn checked [p: bool] -> [n: int ok: bool] (return 3 p))"},
        {"op": "eval", "source": "(defn good [p: bool] -> bool (let [n (try (checked p))] (= n 3)))"},
        {"op": "eval", "source": "(good false)"},
        {"op": "eval", "source": "(good true)"},
        {"op": "eval", "source": "(loop [i 0 n 0] (if (= i 10) n (recur (+ i 1) (+ n i))))"},
        {"op": "eval", "source": "(defn gcd [a: int b: int] -> int (if (= b 0) a (recur b (% a b))))"},
        {"op": "eval", "source": "(gcd 1071 462)"},
        {"op": "eval", "source": "(defn down [n: int] -> int (if (= n 0) 42 (down (- n 1))))"},
        {"op": "eval", "source": "(down 1000000)"},
        {"op": "close"},
    ]
    data = "".join(json.dumps(dict(r, id=str(i))) + "\n" for i, r in enumerate(requests))
    response = run("./kvist", "repl", "examples/language/hello.kvist",
                   "--protocol", "jsonl", stdin=data)
    events = [json.loads(line) for line in response.splitlines()]
    outputs = [e.get("text") for e in events if e.get("kind") == "output"]
    if outputs != ["11\n", "110\n", "false\n", "true\n", "45\n", "21\n", "42\n"] or any(e.get("success") is False for e in events):
        raise ValueError(f"native REPL redefinition failed\n{response}")
    print("  REPL redefinition, try, loop, recur and direct tail calls verified", flush=True)
    check_native_generations(run, lane)
    check_test_context(run, lane, options.experimental)
    check_cache(run, source.parent)
    check_borrow_diagnostic(run, lane, source)
    tests = ["odin", "test", "tests", *defines, "-warnings-as-errors", "-define:ODIN_TEST_THREADS=1"]
    focused = list(FOCUSED)
    focused.append("requirements_use_the_supplied_buffer_even_when_empty")
    if options.experimental:
        focused.append("import_snapshot_keeps_typed_macro_inputs_and_invalidates_evaluated_helpers")
        focused.extend((
            "requirements_follow_associated_values_and_static_callbacks",
            "requirements_ignore_shadowed_calls_and_terminate_on_cycles",
            "keep_overloads_preserve_borrow_checks", "callable_keep_cannot_retain_scratch_storage",
            "collection_item_slots_protect_cursor_views",
            "mapcat_reducible_tracks_outer_borrow",
            "protocol_slice_alias_cleanup_follows_the_result_expression",
            "protocol_lookup_try_tracks_each_forwarded_receiver",
            "protocol_lookup_keys_report_the_bad_argument",
            "protocol_lookup_keys_select_the_operation_callback",
            "protocol_lookup_keys_preserve_callback_contracts",
            "protocol_lookup_methods_need_only_a_static_function_signature",
        ))
        focused.append("comptime_and_macro_calls_share_scalar_helpers")
        focused.append("import_snapshot_retains_unexpanded_calls_in_scalar_helpers")
        focused.append("typed_generators_accept_local_types_from_ordinary_expansion_in_either_order")
        focused.append("comptime_recognizes_resolved_core_operations_through_imports")
        focused.append("build_string_conversion_charges_utf8_size_across_nested_calls")
    if not options.full:
        tests.append("-define:ODIN_TEST_NAMES=" + ",".join("tests." + n for n in focused))
    print("  compiler tests", "full" if options.full else len(focused), flush=True)
    run(*tests)
    print("  CLI tests", flush=True)
    # Odin's default test binary for this package would overwrite ./kvist.
    run("odin", "test", "src/cli/kvist", *defines, "-warnings-as-errors", "-out:./cli-tests",
        "-define:ODIN_TEST_THREADS=1")
    for suite in SUITES:
        print(f"  tracked suite {suite}", flush=True)
        run("./kvist", "test", f"examples/coverage/packages/{suite}-tests.kvist",
            "--track-memory", "--ownership-audit")
    for suite in ("callable", "mapcat-reducible", "functional-vev/transactions",
                  "collection-contracts", "collection-contracts/access", "collection-contracts/selection",
                  "collection-contracts/effects", "collection-contracts/indexed",
                  "collection-contracts/projections",
                  "collection-contracts/construction", "collection-contracts/construction/checked",
                  "collection-contracts/construction/optional", "collection-contracts/construction/snapshots",
                  "collection-contracts/keyed", "collection-contracts/text-index", "collection-contracts/refresh",
                  "collection-contracts/pipeline", "collection-contracts/methods", "collection-contracts/text",
                  "collection-contracts/cursor", "collection-contracts/rows", "collection-contracts/batches",
                  "collection-contracts/runs", "collection-contracts/runs/cursor", "collection-contracts/counts",
                  "collection-contracts/extrema", "collection-contracts/extrema/compat", "collection-contracts/extrema/compat/coll",
                  "static-extensions/reduction-only", "core-foundations/lookup", "core-foundations/lookup/text", "core-foundations/lookup-methods",
                  "exhaustive-case", "native-match", "native-match/ownership", "try/imports", "try/cleanup", "try/ordering",
                  "framed-stream/sink-tests", "try/scopes", "try/retries", "try/files", "try/partials",
                  "recur/basics", "recur/ordering", "recur/ownership", "transform-bindings", "open-transforms/standard", "core-expansion",
                  "core-foundations/automatic-identity/tests", "core-foundations/native-maps", "data-integer-ranges",
                  "data-integer-ranges/generated/vev/reference-count"):
        print(f"  tracked suite {suite}", flush=True)
        run("./kvist", "test", f"experiments/{suite}/main.kvist",
            "--track-memory", "--ownership-audit")
    # Cloning only the values cannot make a borrowed key independent.
    invalid = lane / "borrowed-key" / "main.kvist"
    invalid.parent.mkdir()
    invalid.write_bytes((source / "experiments/collection-contracts/text-index/borrowed-key.kvist.in").read_bytes())
    rejected = subprocess.run(["./kvist", "check", invalid], cwd=source, env=env,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if not rejected.returncode or "type_is_integer" not in rejected.stdout or "K :: string" not in rejected.stdout:
        raise ValueError(f"expected text index key constraint, got {rejected.stdout}")
    # Exercise both explicit and automatic cleanup on both lookup exits.
    # The driver also checks the local report and compile-only controls.
    print(run(sys.executable, "-B", "experiments/returned-aliases/verify.py", "--compiler", "./kvist"), flush=True)
    if options.experimental:
        for suite in EXPERIMENTAL_SUITES:
            print(f"  tracked experiment {suite}", flush=True)
            run("./kvist", "test", f"experiments/{suite}/main.kvist",
                "--track-memory", "--ownership-audit")
    if options.nrepl:
        print("  nREPL adapter", flush=True)
        print(run(sys.executable, "scripts/test_nrepl.py"), flush=True)
    for codec in ("plan", "program"):
        print(f"  REPL {codec} tests", flush=True)
        run("odin", "test", f"src/odin/kvist_repl_{codec}", "-define:ODIN_TEST_THREADS=1",
            "-warnings-as-errors")
    repl = ["odin", "test", "src/odin/kvist_repl", "-define:ODIN_TEST_THREADS=1",
            "-warnings-as-errors"]
    print("  REPL tests", flush=True)
    run(*repl)
    print("  checking mandatory LLVM discovery", flush=True)
    required = {"KVIST_TEST_REQUIRE_ODIN_LLVM": "1"}
    libs = Path(odin_root) / "libs"
    if sys.platform == "darwin" and (libs / "libLLVM.dylib").is_file():
        # The standalone test binary hosts LLVM itself. Give it the same
        # zstd search path as the worker. /bin/sh strips DYLD_* on macOS.
        repl[0] = compiler
        required["DYLD_FALLBACK_LIBRARY_PATH"] = str(libs)
    run(*repl, **required)
    check_incremental_generations(run)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("odin", nargs="+", type=Path, help="explicit path to each trusted executable")
    parser.add_argument("--revision", default="HEAD", help="committed Kvist revision to archive")
    parser.add_argument("--installed", action="store_true",
                        help="also test the optimized standard installation outside the archive")
    parser.add_argument("--require-static-overloads", action="store_true",
                        help="require specialization of generic callbacks in overload groups")
    parser.add_argument("--full", action="store_true", help="run all compiler tests")
    parser.add_argument("--release", action="store_true", help="build the CLI with -o:speed")
    parser.add_argument("--nrepl", action="store_true", help="also exercise the nREPL adapter")
    parser.add_argument("--experimental", action="store_true",
                        help="enable derivation, build-call, extensions, hygiene and typed macros")
    parser.add_argument("--target", choices=OBJECT_HEADERS, action="append",
                        help="also check CLI and generated objects for this target (repeatable)")
    parser.add_argument("--cross-only", action="store_true",
                        help="build the host CLI and check targets, skipping native test suites")
    options = parser.parse_args()
    if options.installed and (options.cross_only or options.experimental):
        parser.error("--installed requires a native standard build")
    if options.cross_only and not options.target:
        parser.error("--cross-only requires at least one --target")
    if options.cross_only and (options.full or options.nrepl or options.require_static_overloads):
        parser.error("--cross-only cannot run --full, --nrepl or --require-static-overloads")
    if os.name != "posix":
        parser.error("this harness requires a POSIX shell")
    revision = subprocess.check_output(
        ["git", "rev-parse", "--verify", "--end-of-options", options.revision + "^{commit}"],
        cwd=ROOT, text=True).strip()
    print(revision, platform.platform(), flush=True)
    print("CLI", "release" if options.release else "debug",
          "experimental" if options.experimental else "default",
          "target checks only" if options.cross_only else "with native tests", flush=True)
    failures = []
    with tempfile.TemporaryDirectory(prefix="kvist-odin-") as tmp:
        base = Path(tmp).resolve()
        source = base / "source"
        archive = base / "source.tar"
        subprocess.run(["git", "archive", "-o", archive, revision], cwd=ROOT, check=True)
        for index, path in enumerate(options.odin, 1):
            compiler = path.absolute()
            print(f"[{index}] {compiler}", flush=True)
            lane = base / str(index)
            lane.mkdir()
            source.mkdir()
            try:
                subprocess.run(["tar", "-xf", archive], cwd=source, check=True)
                verify(source, lane, compiler, options)
                print(f"[{index}] passed", flush=True)
            except (OSError, ValueError, subprocess.CalledProcessError) as error:
                if isinstance(error, subprocess.CalledProcessError) and error.stdout:
                    print(error.stdout, file=sys.stderr)
                print(f"[{index}] failed {error}", file=sys.stderr, flush=True)
                failures.append(index)
            finally:
                shutil.rmtree(source)
    if failures:
        sys.exit(f"Failed configurations {failures}")


if __name__ == "__main__":
    main()
