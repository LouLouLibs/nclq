let find_nickel () =
  let ic = Unix.open_process_in "which nickel 2>/dev/null" in
  let result = try Some (input_line ic) with End_of_file -> None in
  let status = Unix.close_process_in ic in
  match status, result with
  | Unix.WEXITED 0, Some path -> Ok (String.trim path)
  | _ -> Error "nickel not found on $PATH"

let run ~format program =
  let cmd = match format with
    | Types.Nickel -> "nickel eval"
    | Types.Json -> "nickel export --format json"
    | Types.Yaml -> "nickel export --format yaml"
    | Types.Toml -> "nickel export --format toml"
  in
  let (stdout_ic, stdin_oc, stderr_ic) =
    Unix.open_process_full cmd (Unix.environment ())
  in
  output_string stdin_oc program;
  close_out stdin_oc;
  let stdout_buf = Buffer.create 4096 in
  let stderr_buf = Buffer.create 256 in
  (try while true do Buffer.add_char stdout_buf (input_char stdout_ic) done
   with End_of_file -> ());
  (try while true do Buffer.add_char stderr_buf (input_char stderr_ic) done
   with End_of_file -> ());
  let status = Unix.close_process_full (stdout_ic, stdin_oc, stderr_ic) in
  match status with
  | Unix.WEXITED 0 -> Ok (Buffer.contents stdout_buf)
  | _ -> Error (Buffer.contents stderr_buf)
