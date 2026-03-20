(** Strip surrounding double quotes from a string result.
    If the string doesn't start and end with quotes, return unchanged. *)
val strip_quotes : string -> string

(** Collapse whitespace: replace runs of spaces/newlines with single spaces,
    trim leading/trailing whitespace. *)
val compact : string -> string

(** Apply post-processing based on config flags.
    Applies --raw (strip_quotes) and --compact as needed. *)
val apply : raw:bool -> compact:bool -> string -> string
