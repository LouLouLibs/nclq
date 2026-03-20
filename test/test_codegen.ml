open Nclq_lib

let tests_passed = ref 0
let tests_failed = ref 0

let assert_equal ~msg expected actual =
  if expected <> actual then begin
    Printf.eprintf "FAIL: %s\n  expected: %s\n  actual:   %s\n" msg expected actual;
    incr tests_failed
  end else
    incr tests_passed

let assert_contains ~msg ~needle haystack =
  let needle_len = String.length needle in
  let hay_len = String.length haystack in
  let found =
    if needle_len > hay_len then false
    else
      let rec check i =
        if i > hay_len - needle_len then false
        else if String.sub haystack i needle_len = needle then true
        else check (i + 1)
      in check 0
  in
  if not found then begin
    Printf.eprintf "FAIL: %s\n  expected to contain: %s\n  actual: %s\n" msg needle haystack;
    incr tests_failed
  end else
    incr tests_passed

let run_test name f =
  Printf.printf "  %s ... " name;
  (try
     f ();
     Printf.printf "ok\n"
   with e ->
     Printf.eprintf "EXCEPTION: %s\n" (Printexc.to_string e);
     incr tests_failed)

(* ── field_discovery_expr tests ──────────────────────── *)

let test_field_discovery_expr () =
  let result = Codegen.field_discovery_expr "/tmp/test.ncl" in
  assert_contains ~msg:"contains import"
    ~needle:{|import "/tmp/test.ncl"|} result;
  assert_contains ~msg:"contains std.record.fields"
    ~needle:"std.record.fields" result

(* ── single_file_program tests ───────────────────────── *)

let test_single_file_program_binds_fields () =
  let result = Codegen.single_file_program
    ~fields:["rows"; "metadata"]
    ~expr:"rows |> std.array.length"
    "/tmp/test.ncl" in
  assert_contains ~msg:"imports file"
    ~needle:{|import "/tmp/test.ncl"|} result;
  assert_contains ~msg:"binds rows"
    ~needle:"let rows = _file.rows in" result;
  assert_contains ~msg:"binds metadata"
    ~needle:"let metadata = _file.metadata in" result;
  assert_contains ~msg:"contains user expr"
    ~needle:"rows |> std.array.length" result

let test_single_file_program_no_fields () =
  let result = Codegen.single_file_program
    ~fields:[]
    ~expr:"_file"
    "/tmp/test.ncl" in
  assert_contains ~msg:"imports file"
    ~needle:{|import "/tmp/test.ncl"|} result;
  assert_contains ~msg:"contains user expr"
    ~needle:"_file" result

(* ── multi_file_program tests ────────────────────────── *)

let test_multi_file_program () =
  let result = Codegen.multi_file_program
    ~expr:"data.codes |> std.array.length"
    [("data", "/tmp/data.ncl"); ("config", "/tmp/config.ncl")] in
  assert_contains ~msg:"imports data"
    ~needle:{|let data = import "/tmp/data.ncl" in|} result;
  assert_contains ~msg:"imports config"
    ~needle:{|let config = import "/tmp/config.ncl" in|} result;
  assert_contains ~msg:"contains user expr"
    ~needle:"data.codes |> std.array.length" result

(* ── wrap_fields tests ───────────────────────────────── *)

let test_wrap_fields () =
  let result = Codegen.wrap_fields ["name"; "value"] "some_expr" in
  assert_contains ~msg:"contains inner expr"
    ~needle:"some_expr" result;
  assert_contains ~msg:"has array branch"
    ~needle:"std.is_array" result;
  assert_contains ~msg:"has record branch"
    ~needle:"std.is_record" result;
  assert_contains ~msg:"projects name in array"
    ~needle:"name = r.name" result;
  assert_contains ~msg:"projects value in array"
    ~needle:"value = r.value" result

(* ── wrap_limit tests ────────────────────────────────── *)

let test_wrap_limit () =
  let result = Codegen.wrap_limit 10 "some_expr" in
  assert_contains ~msg:"contains inner expr"
    ~needle:"some_expr" result;
  assert_contains ~msg:"has array check"
    ~needle:"std.is_array" result;
  assert_contains ~msg:"has slice"
    ~needle:"std.array.slice 0 10" result

(* ── generate tests ──────────────────────────────────── *)

let test_generate_single_file () =
  let config = {
    Types.expr = "rows |> std.array.length";
    input = Types.Single_file "/tmp/test.ncl";
    format = Types.Json;
    fields = [];
    limit = None;
    raw = false;
    compact = false;
    where_clauses = [];
    sort_by = None;
    unique = None;
    count = false;
    list_fields = false;
    list_fields_depth = 1;
  } in
  let result = Codegen.generate ~field_names:(Some ["rows"; "metadata"]) ~field_types:None config in
  assert_contains ~msg:"imports file"
    ~needle:{|import "/tmp/test.ncl"|} result;
  assert_contains ~msg:"binds rows"
    ~needle:"let rows = _file.rows in" result;
  assert_contains ~msg:"contains expr"
    ~needle:"rows |> std.array.length" result

let test_generate_with_fields_and_limit () =
  let config = {
    Types.expr = "_file";
    input = Types.Single_file "/tmp/test.ncl";
    format = Types.Json;
    fields = ["name"];
    limit = Some 5;
    raw = false;
    compact = false;
    where_clauses = [];
    sort_by = None;
    unique = None;
    count = false;
    list_fields = false;
    list_fields_depth = 1;
  } in
  let result = Codegen.generate ~field_names:(Some ["name"; "value"]) ~field_types:None config in
  assert_contains ~msg:"has fields wrapping"
    ~needle:"std.is_array" result;
  assert_contains ~msg:"has limit wrapping"
    ~needle:"std.array.slice 0 5" result

let test_generate_multi_file () =
  let config = {
    Types.expr = "data.codes";
    input = Types.Multi_file [("data", "/tmp/data.ncl")];
    format = Types.Json;
    fields = [];
    limit = None;
    raw = false;
    compact = false;
    where_clauses = [];
    sort_by = None;
    unique = None;
    count = false;
    list_fields = false;
    list_fields_depth = 1;
  } in
  let result = Codegen.generate ~field_names:None ~field_types:None config in
  assert_contains ~msg:"imports data"
    ~needle:{|let data = import "/tmp/data.ncl" in|} result;
  assert_contains ~msg:"contains expr"
    ~needle:"data.codes" result

(* ── Integration: run generated nickel through nickel eval ── *)

let run_nickel program =
  let (stdout_ic, stdin_oc, stderr_ic) =
    Unix.open_process_full "nickel eval" (Unix.environment ())
  in
  output_string stdin_oc program;
  close_out stdin_oc;
  let buf = Buffer.create 256 in
  (try while true do Buffer.add_char buf (input_char stdout_ic) done
   with End_of_file -> ());
  let err_buf = Buffer.create 256 in
  (try while true do Buffer.add_char err_buf (input_char stderr_ic) done
   with End_of_file -> ());
  let status = Unix.close_process_full (stdout_ic, stdin_oc, stderr_ic) in
  match status with
  | Unix.WEXITED 0 -> String.trim (Buffer.contents buf)
  | _ -> failwith (Printf.sprintf "nickel eval failed: %s" (Buffer.contents err_buf))

let fixture_path name =
  (* dune copies source tree to _build; find fixtures relative to the test binary *)
  let candidates = [
    Filename.concat (Sys.getcwd ()) ("test/fixtures/" ^ name);
    Filename.concat (Sys.getcwd ()) ("fixtures/" ^ name);
    (* When running from project root *)
    "test/fixtures/" ^ name;
  ] in
  match List.find_opt Sys.file_exists candidates with
  | Some p ->
    (* Must be absolute for nickel import *)
    if Filename.is_relative p then Filename.concat (Sys.getcwd ()) p else p
  | None ->
    (* Last resort: construct from project root heuristic *)
    let cwd = Sys.getcwd () in
    let project_root =
      if Filename.basename cwd = "test" then Filename.dirname cwd
      else if String.length cwd > 22 && String.sub cwd (String.length cwd - 22) 22 = "_build/default/test" then
        String.sub cwd 0 (String.length cwd - 20)
      else cwd
    in
    Filename.concat project_root ("test/fixtures/" ^ name)

let test_integration_field_discovery () =
  let path = fixture_path "simple.ncl" in
  let program = Codegen.field_discovery_expr path in
  let result = run_nickel program in
  assert_contains ~msg:"has name field" ~needle:{|"name"|} result;
  assert_contains ~msg:"has value field" ~needle:{|"value"|} result;
  assert_contains ~msg:"has active field" ~needle:{|"active"|} result

let test_integration_single_file_count () =
  let path = fixture_path "with_rows.ncl" in
  let program = Codegen.single_file_program
    ~fields:["rows"; "metadata"]
    ~expr:"rows |> std.array.length"
    path in
  let result = run_nickel program in
  assert_equal ~msg:"row count is 5" "5" result

let test_integration_single_file_filter () =
  let path = fixture_path "with_rows.ncl" in
  let program = Codegen.single_file_program
    ~fields:["rows"; "metadata"]
    ~expr:{|rows |> std.array.filter (fun r => r.score > 10) |> std.array.length|}
    path in
  let result = run_nickel program in
  assert_equal ~msg:"filtered count is 3 (score > 10: beta=20, gamma=30, epsilon=15)" "3" result

let test_integration_multi_file () =
  let path = fixture_path "multi.ncl" in
  let program = Codegen.multi_file_program
    ~expr:"data.codes |> std.array.length"
    [("data", path)] in
  let result = run_nickel program in
  assert_equal ~msg:"multi.ncl codes count is 4" "4" result

let test_integration_wrap_fields () =
  let path = fixture_path "simple.ncl" in
  let inner = Codegen.single_file_program
    ~fields:["name"; "value"; "active"]
    ~expr:"_file"
    path in
  let program = Codegen.wrap_fields ["name"; "value"] inner in
  let result = run_nickel program in
  assert_contains ~msg:"result has name" ~needle:"name" result;
  assert_contains ~msg:"result has value" ~needle:"value" result

let test_integration_wrap_limit () =
  let path = fixture_path "with_rows.ncl" in
  let inner = Codegen.single_file_program
    ~fields:["rows"]
    ~expr:"rows"
    path in
  let program = Codegen.wrap_limit 2 inner in
  let result = run_nickel program in
  (* The result should be an array of 2 elements *)
  assert_contains ~msg:"has alpha" ~needle:"alpha" result;
  assert_contains ~msg:"has beta" ~needle:"beta" result

(* ── Runner ──────────────────────────────────────────── *)

let () =
  Printf.printf "Codegen tests:\n";
  (* Unit tests *)
  run_test "field_discovery_expr generates correct expression"
    test_field_discovery_expr;
  run_test "single_file_program binds fields"
    test_single_file_program_binds_fields;
  run_test "single_file_program with no fields"
    test_single_file_program_no_fields;
  run_test "multi_file_program generates imports"
    test_multi_file_program;
  run_test "wrap_fields generates projection"
    test_wrap_fields;
  run_test "wrap_limit generates slice"
    test_wrap_limit;
  run_test "generate single file"
    test_generate_single_file;
  run_test "generate with fields and limit"
    test_generate_with_fields_and_limit;
  run_test "generate multi file"
    test_generate_multi_file;
  (* Integration tests *)
  run_test "integration: field discovery on simple.ncl"
    test_integration_field_discovery;
  run_test "integration: single file count rows"
    test_integration_single_file_count;
  run_test "integration: single file filter"
    test_integration_single_file_filter;
  run_test "integration: multi file count"
    test_integration_multi_file;
  run_test "integration: wrap_fields projection"
    test_integration_wrap_fields;
  run_test "integration: wrap_limit slicing"
    test_integration_wrap_limit;
  Printf.printf "\nResults: %d passed, %d failed\n" !tests_passed !tests_failed;
  if !tests_failed > 0 then exit 1
