type output_format =
  | Nickel
  | Json
  | Yaml
  | Toml

type input_mode =
  | Single_file of string                   (* absolute path *)
  | Multi_file of (string * string) list    (* (name, absolute path) list *)
  | Stdin

type where_op = Eq | Neq | Gt | Lt | Gte | Lte | Contains

type where_clause = {
  w_field : string;
  w_op : where_op;
  w_value : string;
}

type sort_order = Asc | Desc

type field_type = Number | String | Bool | Enum | Other

type config = {
  expr : string;
  input : input_mode;
  format : output_format;
  fields : string list;
  limit : int option;
  raw : bool;
  compact : bool;
  where_clauses : where_clause list;
  sort_by : (string * sort_order) option;
  unique : string option;
  count : bool;
  list_fields : bool;
  list_fields_depth : int;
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

let field_type_of_string = function
  | "number" -> Number
  | "string" -> String
  | "bool" -> Bool
  | "enum" -> Enum
  | _ -> Other
