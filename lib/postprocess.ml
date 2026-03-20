let strip_quotes s =
  let len = String.length s in
  if len >= 2 && s.[0] = '"' && s.[len - 1] = '"' then
    String.sub s 1 (len - 2)
  else
    s

let compact s =
  let buf = Buffer.create (String.length s) in
  let in_space = ref false in
  String.iter (fun c ->
    match c with
    | ' ' | '\n' | '\r' | '\t' ->
      if not !in_space then begin
        Buffer.add_char buf ' ';
        in_space := true
      end
    | c ->
      Buffer.add_char buf c;
      in_space := false
  ) s;
  String.trim (Buffer.contents buf)

let apply ~raw ~compact:do_compact s =
  let s = if raw then strip_quotes (String.trim s) else s in
  if do_compact then compact s else s
