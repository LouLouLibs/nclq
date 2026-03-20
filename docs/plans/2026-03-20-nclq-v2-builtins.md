# nclq v2 Built-in Flags Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add built-in convenience flags (`--where`, `--sort-by`, `--unique`, `--count`, `--list-fields`) that compose with expression results, using nickel's own type system for value inference.

**Architecture:** New flags generate nickel code via wrap_* functions in codegen.ml (same pattern as existing --fields/--limit). Type discovery uses a preliminary nickel eval (like field discovery) to determine field types for --where and --sort-by. Fixed pipeline order: where → sort-by → unique → fields → limit → count.

**Tech Stack:** OCaml, dune, cmdliner, nickel 1.16

**Spec:** `docs/specs/2026-03-20-nclq-v2-builtins-design.md`

---

### Task 1: Extend Types with New Config Fields

**Files:**
- Modify: `lib/types.ml`
- Modify: `lib/types.mli`

- [ ] **Step 1: Add new types and config fields to types.ml**

Add after the `Stdin` line (after line 10) and before `type config`:

```ocaml
type where_op = Eq | Neq | Gt | Lt | Gte | Lte | Contains

type where_clause = {
  w_field : string;
  w_op : where_op;
  w_value : string;
}

type sort_order = Asc | Desc

type field_type = Number | String | Bool | Enum | Other
```

Update the `config` record to add 6 new fields after `compact`:

```ocaml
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
```

Add helper function after `string_of_format`:

```ocaml
let field_type_of_string = function
  | "number" -> Number
  | "string" -> String
  | "bool" -> Bool
  | "enum" -> Enum
  | _ -> Other
```

- [ ] **Step 2: Update types.mli to match**

Mirror all new type definitions and add:

```ocaml
val field_type_of_string : string -> field_type
```

- [ ] **Step 3: Verify build compiles (expect errors in codegen.ml and main.ml)**

Run: `dune build 2>&1 | head -5`
Expected: errors about missing record fields in codegen.ml and main.ml (this is expected — we fix them in the next tasks)

- [ ] **Step 4: Commit**

```bash
git add lib/types.ml lib/types.mli
git commit -m "feat: add v2 types (where_clause, sort_order, field_type, extended config)"
```

---

### Task 2: Add New Codegen Wrapper Functions

**Files:**
- Modify: `lib/codegen.ml`
- Modify: `lib/codegen.mli`

- [ ] **Step 1: Add type_discovery_expr to codegen.ml**

Add after `field_discovery_expr` (after line 2):

```ocaml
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
```

- [ ] **Step 2: Add escape_nickel_string helper**

Add before `wrap_fields`:

```ocaml
let escape_nickel_string s =
  let buf = Buffer.create (String.length s) in
  String.iter (fun c -> match c with
    | '"' -> Buffer.add_string buf {|\"|}
    | '\\' -> Buffer.add_string buf {|\\|}
    | c -> Buffer.add_char buf c
  ) s;
  Buffer.contents buf
```

- [ ] **Step 3: Add wrap_where**

Add after `escape_nickel_string`:

```ocaml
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
        (* Fallback: try parsing as number *)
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
```

- [ ] **Step 4: Add wrap_sort_by**

```ocaml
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
```

- [ ] **Step 5: Add wrap_unique**

```ocaml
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
```

- [ ] **Step 6: Add wrap_count**

```ocaml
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
```

- [ ] **Step 7: Add wrap_list_fields**

```ocaml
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
```

- [ ] **Step 8: Update generate function**

Replace the existing `generate` function (lines 45-64) with:

```ocaml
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
  (* Special mode: --list-fields *)
  if config.list_fields then
    let with_where = wrap_where ~field_types:ft config.where_clauses base_expr in
    wrap_list_fields config.list_fields_depth with_where
  else
    (* Fixed pipeline: where → sort-by → unique → fields → limit → count *)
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
```

- [ ] **Step 9: Update codegen.mli**

Add after existing signatures, before `generate`:

```ocaml
(** Generate nickel to discover field types from the first record element.
    Takes a base program string. Returns nickel that evaluates to a record
    mapping field names to type strings ("number", "string", "bool", "enum", "other"). *)
val type_discovery_expr : string -> string

(** Wrap with --where filtering. [field_types] maps field names to types
    for correct value formatting. Multiple clauses are ANDed. *)
val wrap_where : field_types:(string * Types.field_type) list -> Types.where_clause list -> string -> string

(** Wrap with --sort-by. Uses field_types to choose number vs string comparator. *)
val wrap_sort_by : field_types:(string * Types.field_type) list -> string -> Types.sort_order -> string -> string

(** Wrap with --unique. Extracts field values and deduplicates. *)
val wrap_unique : string -> string -> string

(** Wrap with --count. Returns array length, record field count, or 1. *)
val wrap_count : string -> string

(** Wrap with --list-fields. For depth>1, generates recursive traversal. *)
val wrap_list_fields : int -> string -> string
```

Update the `generate` signature:

```ocaml
val generate : field_names:string list option -> field_types:(string * Types.field_type) list option -> Types.config -> string
```

- [ ] **Step 10: Verify build compiles (expect errors only in main.ml and tests)**

Run: `dune build 2>&1 | head -10`
Expected: errors in bin/main.ml (missing config fields, wrong generate signature) and test files. codegen.ml and types.ml should be clean.

- [ ] **Step 11: Commit**

```bash
git add lib/codegen.ml lib/codegen.mli
git commit -m "feat: codegen wrappers for where, sort-by, unique, count, list-fields"
```

---

### Task 3: Update CLI with New Arguments and Type Discovery

**Files:**
- Modify: `bin/main.ml`

- [ ] **Step 1: Add where-clause parser**

Add after `looks_like_ncl_file` (after line 123):

```ocaml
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
```

- [ ] **Step 2: Add type discovery helper**

Add after `parse_where_clause`:

```ocaml
let discover_field_types base_program =
  let program = Codegen.type_discovery_expr base_program in
  match Runner.run ~format:Types.Nickel program with
  | Error _ -> []  (* fall back to no type info *)
  | Ok output ->
    let s = String.trim output in
    (* Parse output like: { active = "bool", name = "string", score = "number", } *)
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
          (* Strip quotes from value *)
          let value =
            let len = String.length value in
            if len >= 2 && value.[0] = '"' && value.[len-1] = '"' then
              String.sub value 1 (len - 2)
            else value
          in
          Some (key, Types.field_type_of_string value))
```

- [ ] **Step 3: Add new cmdliner argument definitions**

Add after `file_bindings_arg` (after line 107):

```ocaml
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
```

- [ ] **Step 4: Update main_cmd signature and body**

Replace the `main_cmd` function (line 125 to line 172) with:

```ocaml
let main_cmd expr file format_str fields_str limit raw compact bindings
    where_strs sort_by_str desc unique_field do_count list_fields depth =
  (match Runner.find_nickel () with
   | Error _ ->
     Printf.eprintf "nclq: error: 'nickel' not found on $PATH\n";
     exit 127
   | Ok _ -> ());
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
```

- [ ] **Step 5: Update run_nclq to include type discovery**

Replace `run_nclq` (lines 47-70) with:

```ocaml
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
  (* Type discovery: only when --where or --sort-by need it *)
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
```

- [ ] **Step 6: Update the cmd term combinator**

Replace lines 174-179 with:

```ocaml
let cmd =
  let doc = "Query nickel files with nickel expressions." in
  let info = Cmd.info "nclq" ~version:"0.2.0" ~doc in
  let term = Term.(const main_cmd $ expr_arg $ file_arg $ format_arg
    $ fields_arg $ limit_arg $ raw_arg $ compact_arg $ file_bindings_arg
    $ where_arg $ sort_by_arg $ desc_arg $ unique_arg $ count_arg
    $ list_fields_arg $ depth_arg) in
  Cmd.v info term
```

- [ ] **Step 7: Build and smoke test**

```bash
dune build
# Test --count
dune exec bin/main.exe -- 'rows' test/fixtures/with_rows.ncl --count
# Expected: 5

# Test --where
dune exec bin/main.exe -- 'rows' test/fixtures/with_rows.ncl --where 'score>10' --count
# Expected: 3

# Test --sort-by
dune exec bin/main.exe -- 'rows' test/fixtures/with_rows.ncl --sort-by score --limit 2 --fields id,score --compact
# Expected: 2 records, lowest scores first (delta=5, alpha=10)

# Test --unique
dune exec bin/main.exe -- 'codes' test/fixtures/multi.ncl --unique category
# Expected: ["A", "B", "C"]

# Test --list-fields
dune exec bin/main.exe -- 'std.array.first rows' test/fixtures/with_rows.ncl --list-fields
# Expected: ["id", "label", "score"]

# Test --where with string (auto-detected)
dune exec bin/main.exe -- 'rows' test/fixtures/with_rows.ncl --where label=alpha --fields id,label --compact
# Expected: single record with id=1, label="alpha"
```

Fix any issues that come up.

- [ ] **Step 8: Commit**

```bash
git add bin/main.ml
git commit -m "feat: CLI with --where, --sort-by, --unique, --count, --list-fields and type discovery"
```

---

### Task 4: Update Tests

**Files:**
- Modify: `test/test_codegen.ml`
- Create: `test/fixtures/nested.ncl`

- [ ] **Step 1: Create nested.ncl fixture**

```nickel
{
  users = [
    { name = "Alice", address = { city = "NYC", zip = "10001" }, score = 85 },
    { name = "Bob", address = { city = "LA", zip = "90001" }, score = 72 },
    { name = "Charlie", address = { city = "NYC", zip = "10002" }, score = 91 },
  ],
}
```

- [ ] **Step 2: Update existing generate tests for new config fields**

In all three `test_generate_*` tests and other tests that construct a `Types.config`, add the new fields with default values:

```ocaml
    where_clauses = [];
    sort_by = None;
    unique = None;
    count = false;
    list_fields = false;
    list_fields_depth = 1;
```

Also update `Codegen.generate` calls to add `~field_types:None`.

- [ ] **Step 3: Add unit tests for new wrappers**

Add before the integration section:

```ocaml
(* ── wrap_where tests ───────────────────────────────── *)

let test_wrap_where_empty () =
  let result = Codegen.wrap_where ~field_types:[] [] "some_expr" in
  assert_equal ~msg:"empty clauses returns input" "some_expr" result

let test_wrap_where_single () =
  let clause = { Types.w_field = "score"; w_op = Types.Gt; w_value = "10" } in
  let result = Codegen.wrap_where ~field_types:[("score", Types.Number)] [clause] "some_expr" in
  assert_contains ~msg:"has filter" ~needle:"std.array.filter" result;
  assert_contains ~msg:"has score > 10" ~needle:"r.score > 10" result

let test_wrap_where_string_value () =
  let clause = { Types.w_field = "name"; w_op = Types.Eq; w_value = "Alice" } in
  let result = Codegen.wrap_where ~field_types:[("name", Types.String)] [clause] "some_expr" in
  assert_contains ~msg:"has quoted value" ~needle:{|r.name == "Alice"|} result

let test_wrap_where_contains () =
  let clause = { Types.w_field = "desc"; w_op = Types.Contains; w_value = "test" } in
  let result = Codegen.wrap_where ~field_types:[] [clause] "some_expr" in
  assert_contains ~msg:"has string.contains" ~needle:{|std.string.contains "test" r.desc|} result

(* ── wrap_sort_by tests ─────────────────────────────── *)

let test_wrap_sort_by_numeric () =
  let result = Codegen.wrap_sort_by ~field_types:[("score", Types.Number)] "score" Types.Asc "some_expr" in
  assert_contains ~msg:"has sort" ~needle:"std.array.sort" result;
  assert_contains ~msg:"has number compare" ~needle:"std.number.compare" result

let test_wrap_sort_by_string () =
  let result = Codegen.wrap_sort_by ~field_types:[("name", Types.String)] "name" Types.Asc "some_expr" in
  assert_contains ~msg:"has string compare" ~needle:"std.string.compare" result

let test_wrap_sort_by_desc () =
  let result = Codegen.wrap_sort_by ~field_types:[] "score" Types.Desc "some_expr" in
  assert_contains ~msg:"has sort" ~needle:"std.array.sort" result;
  (* In desc mode, b comes before a in the comparator *)
  assert_contains ~msg:"b before a" ~needle:"b.score a.score" result

(* ── wrap_unique tests ──────────────────────────────── *)

let test_wrap_unique () =
  let result = Codegen.wrap_unique "category" "some_expr" in
  assert_contains ~msg:"has map" ~needle:"std.array.map" result;
  assert_contains ~msg:"has fold" ~needle:"std.array.fold_right" result;
  assert_contains ~msg:"has field" ~needle:"r.category" result

(* ── wrap_count tests ───────────────────────────────── *)

let test_wrap_count () =
  let result = Codegen.wrap_count "some_expr" in
  assert_contains ~msg:"has length" ~needle:"std.array.length" result;
  assert_contains ~msg:"handles records" ~needle:"std.is_record" result

(* ── wrap_list_fields tests ─────────────────────────── *)

let test_wrap_list_fields_shallow () =
  let result = Codegen.wrap_list_fields 1 "some_expr" in
  assert_contains ~msg:"has record.fields" ~needle:"std.record.fields" result

let test_wrap_list_fields_deep () =
  let result = Codegen.wrap_list_fields 3 "some_expr" in
  assert_contains ~msg:"has deep_fields" ~needle:"deep_fields" result;
  assert_contains ~msg:"has record.to_array" ~needle:"std.record.to_array" result
```

- [ ] **Step 4: Add integration tests for new wrappers**

```ocaml
(* ── Integration: new wrappers ──────────────────────── *)

let test_integration_where_numeric () =
  let path = fixture_path "with_rows.ncl" in
  let inner = Codegen.single_file_program ~fields:["rows"] ~expr:"rows" path in
  let clause = { Types.w_field = "score"; w_op = Types.Gt; w_value = "10" } in
  let program = Codegen.wrap_where ~field_types:[("score", Types.Number)] [clause] inner in
  let count_program = Codegen.wrap_count program in
  let result = run_nickel count_program in
  assert_equal ~msg:"where score>10 gives 3" "3" result

let test_integration_where_string () =
  let path = fixture_path "with_rows.ncl" in
  let inner = Codegen.single_file_program ~fields:["rows"] ~expr:"rows" path in
  let clause = { Types.w_field = "label"; w_op = Types.Eq; w_value = "alpha" } in
  let program = Codegen.wrap_where ~field_types:[("label", Types.String)] [clause] inner in
  let count_program = Codegen.wrap_count program in
  let result = run_nickel count_program in
  assert_equal ~msg:"where label=alpha gives 1" "1" result

let test_integration_where_contains () =
  let path = fixture_path "with_rows.ncl" in
  let inner = Codegen.single_file_program ~fields:["rows"] ~expr:"rows" path in
  let clause = { Types.w_field = "label"; w_op = Types.Contains; w_value = "a" } in
  let program = Codegen.wrap_where ~field_types:[] [clause] inner in
  let count_program = Codegen.wrap_count program in
  let result = run_nickel count_program in
  (* alpha, beta, gamma, delta all contain "a" *)
  assert_equal ~msg:"where label~a gives 4" "4" result

let test_integration_sort_by () =
  let path = fixture_path "with_rows.ncl" in
  let inner = Codegen.single_file_program ~fields:["rows"] ~expr:"rows" path in
  let program = Codegen.wrap_sort_by ~field_types:[("score", Types.Number)] "score" Types.Asc inner in
  let limited = Codegen.wrap_limit 1 program in
  let fields_prog = Codegen.wrap_fields ["id"; "score"] limited in
  let result = run_nickel fields_prog in
  (* lowest score is 5 (delta, id=4) *)
  assert_contains ~msg:"lowest score first" ~needle:"5" result;
  assert_contains ~msg:"delta is id 4" ~needle:"4" result

let test_integration_unique () =
  let path = fixture_path "multi.ncl" in
  let inner = Codegen.single_file_program ~fields:["codes"] ~expr:"codes" path in
  let program = Codegen.wrap_unique "category" inner in
  let result = run_nickel program in
  assert_contains ~msg:"has A" ~needle:{|"A"|} result;
  assert_contains ~msg:"has B" ~needle:{|"B"|} result;
  assert_contains ~msg:"has C" ~needle:{|"C"|} result

let test_integration_count_array () =
  let path = fixture_path "with_rows.ncl" in
  let inner = Codegen.single_file_program ~fields:["rows"] ~expr:"rows" path in
  let program = Codegen.wrap_count inner in
  let result = run_nickel program in
  assert_equal ~msg:"count is 5" "5" result

let test_integration_count_record () =
  let path = fixture_path "simple.ncl" in
  let inner = Codegen.single_file_program ~fields:["name"; "value"; "active"] ~expr:"_file" path in
  let program = Codegen.wrap_count inner in
  let result = run_nickel program in
  assert_equal ~msg:"record field count is 3" "3" result

let test_integration_list_fields_shallow () =
  let path = fixture_path "simple.ncl" in
  let inner = Codegen.single_file_program ~fields:["name"; "value"; "active"] ~expr:"_file" path in
  let program = Codegen.wrap_list_fields 1 inner in
  let result = run_nickel program in
  assert_contains ~msg:"has name" ~needle:{|"name"|} result;
  assert_contains ~msg:"has value" ~needle:{|"value"|} result;
  assert_contains ~msg:"has active" ~needle:{|"active"|} result

let test_integration_list_fields_deep () =
  let path = fixture_path "nested.ncl" in
  let inner = Codegen.single_file_program ~fields:["users"] ~expr:"users" path in
  let program = Codegen.wrap_list_fields 2 inner in
  let result = run_nickel program in
  assert_contains ~msg:"has name" ~needle:{|"name"|} result;
  assert_contains ~msg:"has address" ~needle:{|"address"|} result;
  assert_contains ~msg:"has address.city" ~needle:{|"address.city"|} result;
  assert_contains ~msg:"has score" ~needle:{|"score"|} result

let test_integration_type_discovery () =
  let path = fixture_path "with_rows.ncl" in
  let base = Codegen.single_file_program ~fields:["rows"] ~expr:"rows" path in
  let program = Codegen.type_discovery_expr base in
  let result = run_nickel program in
  assert_contains ~msg:"id is number" ~needle:{|id = "number"|} result;
  assert_contains ~msg:"label is string" ~needle:{|label = "string"|} result;
  assert_contains ~msg:"score is number" ~needle:{|score = "number"|} result
```

- [ ] **Step 5: Add all new tests to the runner section**

Register all new tests in the `let () =` block.

- [ ] **Step 6: Run tests**

```bash
dune runtest
# Expected: all tests pass (old and new)
```

Fix any failures.

- [ ] **Step 7: Commit**

```bash
git add test/test_codegen.ml test/fixtures/nested.ncl
git commit -m "test: unit and integration tests for v2 built-in flags"
```

---

### Task 5: Update Skill and Real-World Verification

**Files:**
- Modify: `skill/SKILL.md`

- [ ] **Step 1: Update SKILL.md**

Add new flags to the Flags table and add examples to Quick Reference.

New flags for table:
```
| `--where <CONDITION>`       | Filter: field=val, field>val, field~substr (repeatable, ANDed) |
| `--sort-by <FIELD>`         | Sort by field (type auto-detected from data)                  |
| `--desc`                    | Descending sort (use with --sort-by)                          |
| `--unique <FIELD>`          | Extract unique values of a field                              |
| `--count`                   | Return count instead of data                                  |
| `--list-fields`             | List field names of the result                                |
| `--depth <N>`               | Depth for --list-fields (default: 1)                          |
```

New examples for Quick Reference:
```bash
# Filter rows
nclq 'rows' data.ncl --where 'score>10'

# Multiple filters (ANDed)
nclq 'rows' data.ncl --where agg_level=1 --where 'description~Revenue'

# Sort by field
nclq 'rows' data.ncl --sort-by score --desc --limit 3

# Unique values
nclq 'rows' data.ncl --unique category

# Count results
nclq 'rows' data.ncl --where 'score>10' --count

# Inspect structure
nclq data.ncl --list-fields
nclq data.ncl --list-fields --depth 3
```

- [ ] **Step 2: Install and test on real data**

```bash
scripts/install.sh

# Real-world tests on cog_tabulation.ncl
nclq 'rows' ~/Dropbox/munis_home/import_CoG/input/hand/cog_tabulation.ncl --where agg_level=1 --count

nclq 'rows' ~/Dropbox/munis_home/import_CoG/input/hand/cog_tabulation.ncl --where 'description~Education' --fields cogcs,description

nclq 'rows' ~/Dropbox/munis_home/import_CoG/input/hand/cog_tabulation.ncl --unique agg_level

nclq 'rows' ~/Dropbox/munis_home/import_CoG/input/hand/cog_tabulation.ncl --sort-by cogcs --limit 5 --fields cogcs,description

nclq ~/Dropbox/munis_home/rules_user.ncl --list-fields --depth 2
```

- [ ] **Step 3: Commit**

```bash
git add skill/SKILL.md
git commit -m "docs: update skill with v2 built-in flags"
```
