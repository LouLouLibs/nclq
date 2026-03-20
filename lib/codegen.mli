(** Generate the nickel expression to discover top-level field names.
    Takes an absolute file path. Returns a nickel expression string
    that evaluates to a list of field name strings. *)
val field_discovery_expr : string -> string

(** Generate a nickel expression to discover field types.
    Takes a base program string (e.g. from single_file_program).
    Returns a nickel expression that evaluates to a record mapping
    field names to type strings ("number", "string", "bool", "enum", "other"). *)
val type_discovery_expr : string -> string

(** Generate a full nickel program for single-file mode.
    [single_file_program ~fields ~expr path] generates nickel that
    imports [path], binds each field name in [fields] into scope,
    and evaluates [expr]. *)
val single_file_program : fields:string list -> expr:string -> string -> string

(** Generate a full nickel program for multi-file mode.
    [multi_file_program ~expr bindings] generates nickel that imports
    each file in [bindings] (a list of (name, path) pairs) and
    evaluates [expr]. *)
val multi_file_program : expr:string -> (string * string) list -> string

(** Escape a string for use inside nickel double-quoted strings. *)
val escape_nickel_string : string -> string

(** Format a where clause value for comparison in nickel, using
    field type information to determine proper value formatting. *)
val format_where_value : (string * Types.field_type) list -> Types.where_clause -> string

(** Wrap an expression with --where filtering.
    [wrap_where ~field_types clauses inner_expr] generates nickel that
    filters an array result by the given where clauses. Non-array results
    pass through. *)
val wrap_where : field_types:(string * Types.field_type) list -> Types.where_clause list -> string -> string

(** Wrap an expression with --sort-by ordering.
    [wrap_sort_by ~field_types field order inner_expr] generates nickel that
    sorts an array result by the given field in the given order.
    Uses string comparison for string fields, numeric comparison otherwise.
    Non-array results pass through. *)
val wrap_sort_by : field_types:(string * Types.field_type) list -> string -> Types.sort_order -> string -> string

(** Wrap an expression with --unique deduplication.
    [wrap_unique field inner_expr] generates nickel that extracts distinct
    values of the given field from an array result. Non-array results
    pass through. *)
val wrap_unique : string -> string -> string

(** Wrap an expression with --count aggregation.
    [wrap_count inner_expr] generates nickel that counts elements:
    array length for arrays, field count for records, 1 otherwise. *)
val wrap_count : string -> string

(** Wrap an expression with --list-fields introspection.
    [wrap_list_fields depth inner_expr] generates nickel that lists
    field names. For depth <= 1, lists top-level fields. For deeper
    depths, recursively discovers nested field paths. *)
val wrap_list_fields : int -> string -> string

(** Wrap an expression with --fields projection.
    [wrap_fields field_names inner_expr] generates nickel that projects
    only the named fields from the result, handling both arrays and
    single records. Non-array/non-record results pass through. *)
val wrap_fields : string list -> string -> string

(** Wrap an expression with --limit truncation.
    [wrap_limit n inner_expr] generates nickel that slices the result
    array to the first [n] elements. Non-array results pass through. *)
val wrap_limit : int -> string -> string

(** Build the complete generated program from a config.
    This is the main entry point: it calls the appropriate program
    generator and applies the full pipeline of transformations
    (where, sort-by, unique, fields, limit, count, list-fields).
    For single-file mode, [field_names] must be provided (from a
    prior field discovery step). [field_types] is used for proper
    value formatting in where clauses and sort comparison selection. *)
val generate : field_names:string list option -> field_types:(string * Types.field_type) list option -> Types.config -> string
