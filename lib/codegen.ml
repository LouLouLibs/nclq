let field_discovery_expr path =
  Printf.sprintf {|(import "%s") |> std.record.fields|} path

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

let generate ~field_names config =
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
  let with_fields = match config.fields with
    | [] -> base_expr
    | fs -> wrap_fields fs base_expr
  in
  match config.limit with
  | None -> with_fields
  | Some n -> wrap_limit n with_fields
