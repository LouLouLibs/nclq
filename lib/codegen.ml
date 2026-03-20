let field_discovery_expr path =
  Printf.sprintf {|(import "%s") |> std.record.fields|} path

let type_discovery_expr base_program =
  Printf.sprintf
    {|let _td_result = %s in
let _td_target =
  if std.is_array _td_result then
    if std.array.length _td_result > 0 then std.array.first _td_result
    else {}
  else if std.is_record _td_result then _td_result
  else {}
in
_td_target |> std.record.map (fun _name value =>
  if std.is_number value then "number"
  else if std.is_string value then "string"
  else if std.is_bool value then "bool"
  else if std.is_enum value then "enum"
  else "other")|}
    base_program

let single_file_program ~fields ~expr path =
  let import_line = Printf.sprintf {|let _file = import "%s" in|} path in
  let field_bindings = List.map (fun f ->
    Printf.sprintf "let %s = _file.%s in" f f
  ) fields in
  String.concat "\n" (import_line :: field_bindings @ [expr])

let multi_file_program ~expr bindings =
  let import_lines = List.map (fun (name, path) ->
    Printf.sprintf {|let %s = import "%s" in|} name path
  ) bindings in
  String.concat "\n" (import_lines @ [expr])

let escape_nickel_string s =
  let buf = Buffer.create (String.length s) in
  String.iter (fun c -> match c with
    | '"' -> Buffer.add_string buf {|\"|}
    | '\\' -> Buffer.add_string buf {|\\|}
    | c -> Buffer.add_char buf c
  ) s;
  Buffer.contents buf

let format_where_value field_types clause =
  let { Types.w_field; w_op; w_value } = clause in
  if w_op = Types.Contains then
    Printf.sprintf {|std.string.contains "%s" r.%s|} (escape_nickel_string w_value) w_field
  else
    let op_str = match w_op with
      | Types.Eq -> "==" | Types.Neq -> "!="
      | Types.Gt -> ">" | Types.Lt -> "<"
      | Types.Gte -> ">=" | Types.Lte -> "<="
      | Types.Contains -> assert false
    in
    let field_type =
      match List.assoc_opt w_field field_types with
      | Some t -> t
      | None ->
        match float_of_string_opt w_value with
        | Some _ -> Types.Number
        | None -> Types.String
    in
    let formatted_value = match field_type with
      | Types.Number -> w_value
      | Types.Bool -> w_value
      | Types.Enum -> Printf.sprintf "'%s" w_value
      | Types.String | Types.Other ->
        Printf.sprintf {|"%s"|} (escape_nickel_string w_value)
    in
    Printf.sprintf "r.%s %s %s" w_field op_str formatted_value

let wrap_where ~field_types clauses inner_expr =
  match clauses with
  | [] -> inner_expr
  | _ ->
    let filters = List.map (fun clause ->
      Printf.sprintf {||> std.array.filter (fun r => %s)|}
        (format_where_value field_types clause)
    ) clauses in
    Printf.sprintf
      {|let _r = %s in
if std.is_array _r then
  _r %s
else
  _r|}
      inner_expr (String.concat "\n     " filters)

let wrap_sort_by ~field_types field order inner_expr =
  let compare_fn =
    match List.assoc_opt field field_types with
    | Some Types.String -> "std.string.compare"
    | _ -> "std.number.compare"
  in
  let comparator = match order with
    | Types.Asc ->
      Printf.sprintf {|(fun a b => %s a.%s b.%s)|} compare_fn field field
    | Types.Desc ->
      Printf.sprintf {|(fun a b => %s b.%s a.%s)|} compare_fn field field
  in
  Printf.sprintf
    {|let _r = %s in
if std.is_array _r then
  _r |> std.array.sort %s
else
  _r|}
    inner_expr comparator

let wrap_unique field inner_expr =
  Printf.sprintf
    {|let _r = %s in
if std.is_array _r then
  _r
  |> std.array.map (fun r => r.%s)
  |> std.array.fold_right (fun x acc => if std.array.elem x acc then acc else [x] @ acc) []
else
  _r|}
    inner_expr field

let wrap_count inner_expr =
  Printf.sprintf
    {|let _r = %s in
if std.is_array _r then
  _r |> std.array.length
else if std.is_record _r then
  std.record.fields _r |> std.array.length
else
  1|}
    inner_expr

let wrap_list_fields depth inner_expr =
  if depth <= 1 then
    Printf.sprintf
      {|let _r = %s in
if std.is_array _r then
  if std.array.length _r > 0 then
    std.record.fields (std.array.first _r)
  else
    []
else if std.is_record _r then
  std.record.fields _r
else
  []|}
      inner_expr
  else
    Printf.sprintf
      {|let _r = %s in
let rec deep_fields = fun depth prefix r =>
  if depth == 0 then []
  else
    std.record.to_array r
    |> std.array.flat_map (fun { field, value } =>
      let path = if prefix == "" then field else "%%{prefix}.%%{field}" in
      if std.is_record value then
        [path] @ deep_fields (depth - 1) path value
      else
        [path])
in
let target = if std.is_array _r then
  if std.array.length _r > 0 then std.array.first _r else {}
else if std.is_record _r then _r
else {}
in
deep_fields %d "" target|}
      inner_expr depth

let wrap_fields field_names inner_expr =
  let field_projections = List.map (fun f ->
    Printf.sprintf "%s = r.%s" f f
  ) field_names in
  let record_body = String.concat ", " field_projections in
  let single_projections = List.map (fun f ->
    Printf.sprintf "%s = _r.%s" f f
  ) field_names in
  let single_body = String.concat ", " single_projections in
  Printf.sprintf
    {|let _r = %s in
if std.is_array _r then
  _r |> std.array.map (fun r => { %s })
else if std.is_record _r then
  { %s }
else
  _r|}
    inner_expr record_body single_body

let wrap_limit n inner_expr =
  Printf.sprintf
    {|let _r = %s in
if std.is_array _r then
  _r |> std.array.slice 0 %d
else
  _r|}
    inner_expr n

let generate ~field_names ~field_types config =
  let base_expr = match config.Types.input with
    | Types.Single_file path ->
      let fields = match field_names with
        | Some fs -> fs
        | None -> failwith "field_names required for single-file mode"
      in
      single_file_program ~fields ~expr:config.expr path
    | Types.Multi_file bindings ->
      multi_file_program ~expr:config.expr bindings
    | Types.Stdin ->
      failwith "stdin should be converted to Single_file before calling generate"
  in
  let ft = match field_types with Some ft -> ft | None -> [] in
  if config.list_fields then
    let with_where = wrap_where ~field_types:ft config.where_clauses base_expr in
    wrap_list_fields config.list_fields_depth with_where
  else
    let with_where = wrap_where ~field_types:ft config.where_clauses base_expr in
    let with_sort = match config.sort_by with
      | None -> with_where
      | Some (field, order) -> wrap_sort_by ~field_types:ft field order with_where
    in
    let with_unique = match config.unique with
      | None -> with_sort
      | Some field -> wrap_unique field with_sort
    in
    let with_fields = match config.unique, config.fields with
      | Some _, _ -> with_unique
      | None, [] -> with_unique
      | None, fs -> wrap_fields fs with_unique
    in
    let with_limit = match config.limit with
      | None -> with_fields
      | Some n -> wrap_limit n with_fields
    in
    if config.count then wrap_count with_limit
    else with_limit
