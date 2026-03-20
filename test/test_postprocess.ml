open Nclq_lib

let tests_passed = ref 0
let tests_failed = ref 0

let assert_equal ~msg expected actual =
  if expected <> actual then begin
    Printf.eprintf "FAIL: %s\n  expected: %s\n  actual:   %s\n" msg expected actual;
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

let test_strip_quotes_basic () =
  assert_equal ~msg:"strips quotes" "hello" (Postprocess.strip_quotes {|"hello"|});
  assert_equal ~msg:"no quotes unchanged" "hello" (Postprocess.strip_quotes "hello");
  assert_equal ~msg:"empty quotes" "" (Postprocess.strip_quotes {|""|});
  assert_equal ~msg:"single quote unchanged" {|"hello|} (Postprocess.strip_quotes {|"hello|})

let test_compact_basic () =
  assert_equal ~msg:"collapses newlines" "{ x = 1, y = 2 }"
    (Postprocess.compact "{\n  x = 1,\n  y = 2\n}");
  assert_equal ~msg:"trims" "hello" (Postprocess.compact "  hello  ")

let test_apply_both () =
  let result = Postprocess.apply ~raw:true ~compact:true {|"hello world"|} in
  assert_equal ~msg:"raw+compact" "hello world" result

let test_apply_neither () =
  let input = "  hello  " in
  let result = Postprocess.apply ~raw:false ~compact:false input in
  assert_equal ~msg:"no processing" input result

let () =
  Printf.printf "Postprocess tests:\n";
  run_test "strip_quotes" test_strip_quotes_basic;
  run_test "compact" test_compact_basic;
  run_test "apply both" test_apply_both;
  run_test "apply neither" test_apply_neither;
  Printf.printf "\nResults: %d passed, %d failed\n" !tests_passed !tests_failed;
  if !tests_failed > 0 then exit 1
