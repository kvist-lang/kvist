package kvist

Source_Kind :: enum {
    File,
    Eval,
}

Span :: struct {
    start:  int,
    end:    int,
    source: Source_Kind,
}

Token_Kind :: enum {
    EOF,
    L_Paren,
    R_Paren,
    L_Bracket,
    R_Bracket,
    L_Brace,
    L_Set_Brace,
    R_Brace,
    Discard,
    Quote,
    Quasiquote,
    Unquote,
    Splice,
    Line_Comment,
    String,
    Regex,
    Number,
    Bool,
    Nil,
    Symbol,
    Keyword,
}

Token :: struct {
    kind: Token_Kind,
    text: string,
    span: Span,
}

CST_Form_Kind :: enum u8 {
    List,
    Vector,
    Brace,
    Set,
    String,
    Regex,
    Number,
    Bool,
    Nil,
    Symbol,
    Keyword,
}

CST_Form :: struct {
    kind:        CST_Form_Kind,
    using flags: bit_field u8 {
        local_rule: bool | 1, // Function initializer generated for a lexical binding.
        local_call: bool | 1, // A callback shadows a core macro or referred name.
        tail_self: bool | 1, // Resolved direct tail call after macro expansion.
        recur_slice: bool | 1, // A fresh, default-allocator slice carried by recur.
        recur_loop: bool | 1, // Native infinite loop with a checked tail.
        resolved_transform_head: bool | 1, // A macro selected the step itself, independent of the caller's names.
        bound_transform: bool | 1, // Resolved at the transform binding, before use-site shadowing.
        try_operand: bool | 1, // Lowered call or its failure return, after macro expansion.
    },
    using expansion_flags: bit_field u8 {
        pending_template_member: bool | 1, // A splice can turn package access into a field.
        runtime_capture: bool | 1, // Snapshot target or non-escaping fn using the snapshot.
        captured_constant: bool | 1, // Local rule lowered to a typed callback at its use.
        fixed_record: bool | 1, // A checked try result or its unmodified use as a record argument.
        bound_static_callback: bool | 1, // Saved step requires the original static parameter.
    },
    // Only inspected syntax can identify an offending member. Byte offsets
    // alone can collide across files. The one-based declaration index is
    // scoped to a typed macro expansion and occupies existing padding.
    member_origin: enum u8 { None, Field, Variant },
    typed_declaration: u32,
    text:        string,
    source_text: string,
    items:       [dynamic]CST_Form,
    span:        Span,
}

CST_Top_Form :: struct {
    build_needs_wide_int: bool,
    deferred_generator: bool,
    form:        CST_Form,
    doc_lines:   [dynamic]string,
    source:      string,
    source_path: string,
    source_file: string,
}

Ownership_Mode :: enum {
    Default,
    Borrowed,
    Owned,
}

Param :: struct {
    name:          string,
    ty:            string,
    ownership:     Ownership_Mode,
    owner_flag:    string,
    caller_backed_data: bool,
    map_borrows: [Map_Part]Expiring_Text, // Independent of ownership of the buckets.
    text_borrow: Expiring_Text,
    static_callback: bool,
    runtime_capture: bool, // Only on lexical locals during emission.
    value_parameter: bool, // Lexical binding only. Inline array fields have no address.
    mutable:       bool,
    debug_unavailable: bool,
    has_default:   bool,
    default_value: CST_Form,
}

Struct_Field :: struct {
    name:               string,
    source_name:        string,
    ty:                 string,
    is_using:           bool,
    owns_string:        bool,
    owns_dynamic_array: bool,
    has_default:        bool,
    default_value:      CST_Form,
}

Union_Variant :: struct {
    name: string,
    ty:   string,
}

Named_Return :: struct {
    name:      string,
    ty:        string,
    ownership: Ownership_Mode,
}

Return_Kind :: enum {
    None,
    Single,
    Named,
}

Return_Spec :: struct {
    kind:             Return_Kind,
    single_ty:        string,
    associated:       ^Associated_Result,
    single_ownership: Ownership_Mode,
    named:            [dynamic]Named_Return,
}

Import_Decl :: struct {
    alias:      string,
    path:       string,
    has_alias:  bool,
    has_refer:  bool,
    refer_names: [dynamic]string,
}

Struct_Decl :: struct {
    invoke: string, // Resolved implementation of the installed Callable protocol.
    name:   string,
    fields: [dynamic]Struct_Field,
}

Const_Init_Kind :: enum {
    Auto,
    Static,
    Runtime,
}

Const_Decl :: struct {
    callable_protocol: bool,
    callable_wrapper: string,
    name:          string,
    has_ty:        bool,
    ty:            string,
    value:         CST_Form,
    init_kind:     Const_Init_Kind,
    is_type_alias: bool,
    type_alias:    string,
    is_overload:   bool,
    overload_members: [dynamic]string,
    extension_members: [dynamic]string,
    protocol_receivers: [dynamic]string,
    operation: ^Operation_Contract,
    derived_overload: ^Derived_Overload,
}

Var_Decl :: struct {
    name:      string,
    has_ty:    bool,
    ty:        string,
    has_value: bool,
    value:     CST_Form,
}

Enum_Variant :: struct {
    name:      string,
    source_name: string,
    has_value: bool,
    value:     CST_Form,
}

Enum_Decl :: struct {
    name:     string,
    variants: [dynamic]Enum_Variant,
}

Union_Decl :: struct {
    name:     string,
    variants: [dynamic]Union_Variant,
}

// Slots are one-based. No source means no contract, no result ends the source.
External_Lifetime :: struct {
    source, result: int,
}

Proc_Decl :: struct {
    name:              string,
    name_span:         Span,
    extension_requirements: [dynamic]Extension_Requirement,
    mapping_requirements: [dynamic]Mapping_Requirement,
    operation_member: bool,
    operation_slice: Result_Lifecycle_Kind, // Proven on the linked IR implementation.
    operation_slice_inputs: u64, // Formal parameters backing the slice.
    build_needs_wide_int: bool,
    protocol_items: []Protocol_Item,
    calling_convention: string,
    params:            [dynamic]Param,
    returns:           Return_Spec,
    external_lifetime: External_Lifetime,
    owns_result:       bool,
    borrows_result:    bool,
    owned_result_uncertain: bool,
    owned_result_fields: [dynamic]int,
    // Precise native leaf paths; a partially owned child does not own siblings.
    owned_result_leaf_fields: [dynamic]Struct_Field,
    owned_result_fields_uncertain: bool,
    prefix_directives: [dynamic]string,
    suffix_directives: [dynamic]string,
    where_constraints: [dynamic]CST_Form,
    body:              [dynamic]CST_Form,
}

Transform_Decl :: struct {
    name: string,
    spec: CST_Form,
}

Source_Decl :: struct {
    name:        string,
    params:      [dynamic]Param,
    state_ty:    string,
    item_ty:     string,
    body:        [dynamic]CST_Form,
    next_name:   string,
    dispose_name: string,
    has_dispose: bool,
    protocol_operation: string,
}

AST_Decl_Kind :: enum {
    Ignored,
    Package,
    Import,
    Const,
    Var,
    Struct,
    Enum,
    Union,
    Proc,
    Transform,
    Source,
    Raw,
}

AST_Decl :: struct {
    kind:         AST_Decl_Kind,
    span:         Span,
    doc_lines:    [dynamic]string,
    package_name: string,
    import_decl:  Import_Decl,
    const_decl:   Const_Decl,
    var_decl:     Var_Decl,
    struct_decl:  Struct_Decl,
    enum_decl:    Enum_Decl,
    union_decl:   Union_Decl,
    proc_decl:      Proc_Decl,
    transform_decl: Transform_Decl,
    source_decl:    Source_Decl,
    raw_text:       string,
    source_path:    string,
    source_file:    string,
}

IR_Decl :: AST_Decl

AST_Program :: struct {
    decls: [dynamic]AST_Decl,
}

IR_Program :: struct {
    direct_returns: Direct_Return_Calls,
    decls: [dynamic]IR_Decl,
}

Source_Map_Entry :: struct {
    generated_start_line:   int,
    generated_end_line:     int,
    generated_start_column: int,
    generated_end_column:   int,
    source_span:            Span,
    source_path:            string,
}

Emit_Result :: struct {
    output:                   string,
    source_map:               [dynamic]Source_Map_Entry,
    warnings:                 [dynamic]Compile_Warning,
    ownership_plan_adoptions: int,
}

Generated_Package_Artifact :: struct {
    id:          string,
    source_root: string,
    output:      string,
    source_map:  [dynamic]Source_Map_Entry,
    warnings:    [dynamic]Compile_Warning,
    dependencies: [dynamic]string,
}

Package_Emit_Result :: struct {
    root:             Emit_Result,
    artifacts:        [dynamic]Generated_Package_Artifact,
    packages_reused:  int,
    packages_emitted: int,
}

Compile_Profile :: struct {
    imports_reused:            bool,
    import_publish_ns:         i64,
    package_validation_ns:     i64,
    package_load_ns:           i64,
    package_publish_ns:        i64,
    package_link_ns:           i64,
    load_and_resolve_ns:       i64,
    macro_expansion_ns:        i64,
    post_expand_resolution_ns: i64,
    ast_parse_ns:              i64,
    lowering_ns:               i64,
    analysis_ns:               i64,
    emission_ns:               i64,
    source_map_ns:             i64,
    analysis_and_emission_ns:  i64, // Legacy eval emitter bucket.
}

// A secondary source location. Retain just the line observed by the
// compiler so a subsequent edit cannot change the diagnostic.
Compile_Note :: struct {
    message:     string,
    source_path: string,
    source_line: string,
    span:        Span,
    line, column, end_line, end_column: int,
}

Compile_Error :: struct {
    // Ownership codes remain stable when a proof changes severity.
    code:        Compile_Warning_Code,
    note:        ^Compile_Note,
    message:     string,
    span:        Span,
    source_path: string,
    source_file: string,
}

Compile_Warning_Code :: enum {
    General,
    Ownership_Discarded_Result,
    Ownership_Unreleased_Local,
    Ownership_Use_After_Transfer,
    Ownership_Overwrite,
    Ownership_Borrowed_Escape,
    Ownership_Delete_Borrowed,
    Ownership_Defer_In_Loop,
    Ownership_Automatic_Cleanup_Skipped,
    Repl_Unretained_Lifecycle,
}

Compile_Warning_Confidence :: enum {
    Definite,
    Conservative,
}

Compile_Warning :: struct {
    note:        Compile_Note, // Empty message when there is no secondary location.
    message:     string,
    span:        Span,
    source_path: string,
    line:        int,
    column:      int,
    code:        Compile_Warning_Code,
    confidence:  Compile_Warning_Confidence,
}

Builtin_Macro_Kind :: enum {
    None,
    With_Allocator,
    With_Temp_Allocator,
}
