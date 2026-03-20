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
  let program = Codegen.generate ~field_names config in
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

let main_cmd expr file format_str fields_str limit raw compact bindings =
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
  let config = { Types.expr; input; format; fields; limit; raw; compact } in
  run_nclq config

let cmd =
  let doc = "Query nickel files with nickel expressions." in
  let info = Cmd.info "nclq" ~version:"0.1.0" ~doc in
  let term = Term.(const main_cmd $ expr_arg $ file_arg $ format_arg
    $ fields_arg $ limit_arg $ raw_arg $ compact_arg $ file_bindings_arg) in
  Cmd.v info term

let () = exit (Cmd.eval cmd)
