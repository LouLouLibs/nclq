(** Check if nickel is available on $PATH.
    Returns the full path to the nickel binary, or an error message. *)
val find_nickel : unit -> (string, string) result

(** Run a nickel program string through nickel eval or nickel export.
    [run ~format program] pipes [program] to nickel's stdin.
    Returns Ok stdout_content or Error stderr_content.
    Uses [nickel eval] for Nickel format, [nickel export --format X]
    for Json/Yaml/Toml. *)
val run : format:Types.output_format -> string -> (string, string) result
