open Nclq_lib

let tests_passed = ref 0
let tests_failed = ref 0

let assert_equal ~msg expected actual =
  if expected <> actual then begin
    Printf.eprintf "FAIL: %s\n  expected: %s\n  actual:   %s\n" msg expected actual;
    incr tests_failed
  end else
    incr tests_passed

let assert_ok ~msg = function
  | Ok _ -> incr tests_passed
  | Error e ->
    Printf.eprintf "FAIL: %s\n  expected Ok, got Error: %s\n" msg e;
    incr tests_failed

let assert_error ~msg = function
  | Error _ -> incr tests_passed
  | Ok v ->
    Printf.eprintf "FAIL: %s\n  expected Error, got Ok: %s\n" msg v;
    incr tests_failed

let run_test name f =
  Printf.printf "  %s ... " name;
  (try
     f ();
     Printf.printf "ok\n"
   with e ->
     Printf.eprintf "EXCEPTION: %s\n" (Printexc.to_string e);
     incr tests_failed)

let test_find_nickel () =
  assert_ok ~msg:"nickel should be on PATH" (Runner.find_nickel ())

let test_run_simple_eval () =
  match Runner.run ~format:Types.Nickel "1 + 2" with
  | Ok result -> assert_equal ~msg:"1+2=3" "3" (String.trim result)
  | Error e -> Printf.eprintf "FAIL: eval error: %s\n" e; incr tests_failed

let test_run_json_export () =
  match Runner.run ~format:Types.Json {|{ x = 1, y = 2 }|} with
  | Ok result ->
    let trimmed = String.trim result in
    let has_x =
      let needle = {|"x"|} in
      let needle_len = String.length needle in
      let hay_len = String.length trimmed in
      if needle_len > hay_len then false
      else
        let rec check i =
          if i > hay_len - needle_len then false
          else if String.sub trimmed i needle_len = needle then true
          else check (i + 1)
        in check 0
    in
    if has_x then incr tests_passed
    else begin
      Printf.eprintf "FAIL: JSON should contain \"x\", got: %s\n" trimmed;
      incr tests_failed
    end
  | Error e -> Printf.eprintf "FAIL: export error: %s\n" e; incr tests_failed

let test_run_invalid_nickel () =
  assert_error ~msg:"invalid nickel should error"
    (Runner.run ~format:Types.Nickel "this is not valid +++")

let () =
  Printf.printf "Runner tests:\n";
  run_test "find_nickel on PATH" test_find_nickel;
  run_test "run simple eval" test_run_simple_eval;
  run_test "run JSON export" test_run_json_export;
  run_test "run invalid nickel returns error" test_run_invalid_nickel;
  Printf.printf "\nResults: %d passed, %d failed\n" !tests_passed !tests_failed;
  if !tests_failed > 0 then exit 1
