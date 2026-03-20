open Nclq_lib

(* ── Helpers ─────────────────────────────────────────── *)

let canonicalize path =
  if Filename.is_relative path then
    Filename.concat (Sys.getcwd ()) path
  else
    path

let is_valid_binding_name s =
  String.length s > 0 &&
  (match s.[0] with 'a'..'z' | 'A'..'Z' -> true | _ -> false) &&
  String.to_seq s |> Seq.for_all (fun c ->
    match c with 'a'..'z' | 'A'..'Z' | '0'..'9' | '_' -> true | _ -> false)

let discover_fields path =
  let program = Codegen.field_discovery_expr path in
  match Runner.run ~format:Types.Nickel program with
  | Error e ->
    Printf.eprintf "nclq: error discovering fields: %s\n" e;
    exit 1
  | Ok output ->
    let s = String.trim output in
    let s = if String.length s >= 2 then String.sub s 1 (String.length s - 2) else s in
    String.split_on_char ',' s
    |> List.map String.trim
    |> List.filter (fun s -> String.length s > 0)
    |> List.map (fun s ->
      let len = String.length s in
      if len >= 2 && s.[0] = '"' && s.[len-1] = '"' then
        String.sub s 1 (len - 2)
      else s)

let read_stdin_to_tmpfile () =
  let tmpfile = Filename.temp_file "nclq_stdin_" ".ncl" in
  let oc = open_out tmpfile in
  (try while true do
     let c = input_char stdin in
     output_char oc c
   done with End_of_file -> ());
  close_out oc;
  tmpfile

let parse_binding s =
  match String.index_opt s '=' with
  | None -> Error (Printf.sprintf "invalid binding (expected NAME=PATH): %s" s)
  | Some i ->
    let name = String.sub s 0 i in
    let path = String.sub s (i + 1) (String.length s - i - 1) in
    if not (is_valid_binding_name name) then
      Error (Printf.sprintf "invalid binding name '%s': must be alphanumeric + underscores, starting with a letter" name)
    else if not (Sys.file_exists path) then
      Error (Printf.sprintf "file not found: %s" path)
    else
      Ok (name, canonicalize path)

let looks_like_ncl_file s =
  Filename.check_suffix s ".ncl" || Sys.file_exists s

let parse_where_clause s =
  let operators = [
    (">=", Types.Gte); ("<=", Types.Lte); ("!=", Types.Neq);
    ("=", Types.Eq); (">", Types.Gt); ("<", Types.Lt); ("~", Types.Contains);
  ] in
  let find_op () =
    List.find_map (fun (op_str, op_val) ->
      let op_len = String.length op_str in
      let rec search i =
        if i > String.length s - op_len then None
        else if i > 0 && String.sub s i op_len = op_str then
          Some (i, op_len, op_val)
        else search (i + 1)
      in
      search 1
    ) operators
  in
  match find_op () with
  | None -> Error (Printf.sprintf "invalid --where clause (no operator found): %s" s)
  | Some (pos, op_len, op) ->
    let field = String.trim (String.sub s 0 pos) in
    let value = String.trim (String.sub s (pos + op_len) (String.length s - pos - op_len)) in
    if field = "" then Error (Printf.sprintf "invalid --where clause (empty field): %s" s)
    else if value = "" then Error (Printf.sprintf "invalid --where clause (empty value): %s" s)
    else Ok { Types.w_field = field; w_op = op; w_value = value }

let discover_field_types base_program =
  let program = Codegen.type_discovery_expr base_program in
  match Runner.run ~format:Types.Nickel program with
  | Error _ -> []
  | Ok output ->
    let s = String.trim output in
    let s = if String.length s >= 2 then String.sub s 1 (String.length s - 2) else s in
    String.split_on_char ',' s
    |> List.filter_map (fun entry ->
      let entry = String.trim entry in
      if entry = "" then None
      else
        match String.index_opt entry '=' with
        | None -> None
        | Some i ->
          let key = String.trim (String.sub entry 0 i) in
          let value = String.trim (String.sub entry (i + 1) (String.length entry - i - 1)) in
          let value =
            let len = String.length value in
            if len >= 2 && value.[0] = '"' && value.[len-1] = '"' then
              String.sub value 1 (len - 2)
            else value
          in
          Some (key, Types.field_type_of_string value))

(* ── Main logic ──────────────────────────────────────── *)

let run_nclq config =
  let config, tmpfile = match config.Types.input with
    | Types.Stdin ->
      let tmpfile = read_stdin_to_tmpfile () in
      ({ config with input = Types.Single_file tmpfile }, Some tmpfile)
    | _ -> (config, None)
  in
  let field_names = match config.input with
    | Types.Single_file path -> Some (discover_fields path)
    | _ -> None
  in
  let needs_types = config.where_clauses <> [] || config.sort_by <> None in
  let field_types =
    if needs_types then
      let base_program = Codegen.generate ~field_names ~field_types:None
        { config with where_clauses = []; sort_by = None; unique = None;
          count = false; list_fields = false; fields = []; limit = None } in
      Some (discover_field_types base_program)
    else
      None
  in
  let program = Codegen.generate ~field_names ~field_types config in
  let result = Runner.run ~format:config.format program in
  Option.iter (fun f -> try Sys.remove f with _ -> ()) tmpfile;
  match result with
  | Error e ->
    Printf.eprintf "%s" e;
    exit 1
  | Ok output ->
    let processed = Postprocess.apply
      ~raw:config.raw ~compact:config.compact output in
    let processed = String.trim processed in
    if String.length processed > 0 then
      print_endline processed

(* ── Cmdliner ────────────────────────────────────────── *)

open Cmdliner

let expr_arg =
  let doc = "Nickel expression to evaluate." in
  Arg.(required & pos 0 (some string) None & info [] ~docv:"EXPR" ~doc)

let file_arg =
  let doc = "Input .ncl file." in
  Arg.(value & pos 1 (some string) None & info [] ~docv:"FILE" ~doc)

let format_arg =
  let formats = ["nickel"; "json"; "yaml"; "toml"] in
  let doc = Printf.sprintf "Output format. One of: %s." (String.concat ", " formats) in
  Arg.(value & opt string "nickel" & info ["format"] ~docv:"FORMAT" ~doc)

let fields_arg =
  let doc = "Project only named fields from record results (comma-separated)." in
  Arg.(value & opt string "" & info ["fields"] ~docv:"FIELDS" ~doc)

let limit_arg =
  let doc = "Truncate arrays to first N elements." in
  Arg.(value & opt (some int) None & info ["limit"] ~docv:"N" ~doc)

let raw_arg =
  let doc = "Strip quotes from string output." in
  Arg.(value & flag & info ["raw"] ~doc)

let compact_arg =
  let doc = "Single-line output (no pretty-printing)." in
  Arg.(value & flag & info ["compact"] ~doc)

let file_bindings_arg =
  let doc = "Bind a file to a name (NAME=PATH). Can be repeated." in
  Arg.(value & opt_all string [] & info ["f"] ~docv:"NAME=FILE" ~doc)

let where_arg =
  let doc = "Filter rows by condition. Operators: = != > < >= <= ~(contains). Repeatable, ANDed." in
  Arg.(value & opt_all string [] & info ["where"] ~docv:"CONDITION" ~doc)

let sort_by_arg =
  let doc = "Sort results by field (type auto-detected)." in
  Arg.(value & opt (some string) None & info ["sort-by"] ~docv:"FIELD" ~doc)

let desc_arg =
  let doc = "Sort in descending order (use with --sort-by)." in
  Arg.(value & flag & info ["desc"] ~doc)

let unique_arg =
  let doc = "Extract unique values of a field." in
  Arg.(value & opt (some string) None & info ["unique"] ~docv:"FIELD" ~doc)

let count_arg =
  let doc = "Return count instead of results." in
  Arg.(value & flag & info ["count"] ~doc)

let list_fields_arg =
  let doc = "List field names of the result." in
  Arg.(value & flag & info ["list-fields"] ~doc)

let depth_arg =
  let doc = "Depth for --list-fields (default: 1)." in
  Arg.(value & opt int 1 & info ["depth"] ~docv:"N" ~doc)

let main_cmd expr file format_str fields_str limit raw compact bindings
    where_strs sort_by_str desc unique_field do_count list_fields depth =
  (match Runner.find_nickel () with
   | Error _ ->
     Printf.eprintf "nclq: error: 'nickel' not found on $PATH\n";
     exit 127
   | Ok _ -> ());
  (* If expr looks like an .ncl file and no file was given, treat expr as
     the file and default the expression to _file. *)
  let expr, file = match file with
    | None when looks_like_ncl_file expr -> ("_file", Some expr)
    | _ -> (expr, file)
  in
  let format = match Types.format_of_string format_str with
    | Ok f -> f
    | Error e -> Printf.eprintf "nclq: %s\n" e; exit 2
  in
  let fields = match fields_str with
    | "" -> []
    | s -> String.split_on_char ',' s |> List.map String.trim
  in
  let where_clauses = List.map (fun s ->
    match parse_where_clause s with
    | Ok clause -> clause
    | Error e -> Printf.eprintf "nclq: %s\n" e; exit 2
  ) where_strs in
  let sort_by = match sort_by_str with
    | None -> None
    | Some field ->
      let order = if desc then Types.Desc else Types.Asc in
      Some (field, order)
  in
  (* Stdin mode: only when no file, no bindings, and stdin is not a tty.
     When file or bindings are given, stdin is ignored — same as jq behavior.
     We can't reliably detect piped stdin in non-tty contexts (dune exec, scripts). *)
  let is_stdin = not (Unix.isatty Unix.stdin) && file = None && bindings = [] in
  let input = match bindings, file, is_stdin with
    | [], None, true -> Types.Stdin
    | [], Some f, _ ->
      if not (Sys.file_exists f) then begin
        Printf.eprintf "nclq: error: file not found: %s\n" f;
        exit 2
      end;
      Types.Single_file (canonicalize f)
    | [], None, false ->
      Printf.eprintf "nclq: error: no input file specified\n";
      exit 2
    | bs, None, _ ->
      let parsed = List.map (fun b ->
        match parse_binding b with
        | Ok pair -> pair
        | Error e -> Printf.eprintf "nclq: %s\n" e; exit 2
      ) bs in
      Types.Multi_file parsed
    | _, Some _, _ ->
      Printf.eprintf "nclq: error: cannot combine positional file with -f bindings\n";
      exit 2
  in
  let config = {
    Types.expr; input; format; fields; limit; raw; compact;
    where_clauses; sort_by; unique = unique_field;
    count = do_count; list_fields; list_fields_depth = depth;
  } in
  run_nclq config

let cmd =
  let doc = "Query nickel files with nickel expressions." in
  let info = Cmd.info "nclq" ~version:"0.2.0" ~doc in
  let term = Term.(const main_cmd $ expr_arg $ file_arg $ format_arg
    $ fields_arg $ limit_arg $ raw_arg $ compact_arg $ file_bindings_arg
    $ where_arg $ sort_by_arg $ desc_arg $ unique_arg $ count_arg
    $ list_fields_arg $ depth_arg) in
  Cmd.v info term

let () = exit (Cmd.eval cmd)
