type output_format =
  | Nickel
  | Json
  | Yaml
  | Toml

type input_mode =
  | Single_file of string                   (* absolute path *)
  | Multi_file of (string * string) list    (* (name, absolute path) list *)
  | Stdin

type config = {
  expr : string;
  input : input_mode;
  format : output_format;
  fields : string list;
  limit : int option;
  raw : bool;
  compact : bool;
}

val format_of_string : string -> (output_format, string) result
val string_of_format : output_format -> string
