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

let format_of_string = function
  | "nickel" -> Ok Nickel
  | "json" -> Ok Json
  | "yaml" -> Ok Yaml
  | "toml" -> Ok Toml
  | s -> Error (Printf.sprintf "unknown format: %s" s)

let string_of_format = function
  | Nickel -> "nickel"
  | Json -> "json"
  | Yaml -> "yaml"
  | Toml -> "toml"
