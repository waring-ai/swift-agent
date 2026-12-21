(* A headless OCaml toplevel for the Code Mode runner. It defines four functions on the global object:

   ocamlProtocol         the protocol version the runner expects
   ocamlInit(prelude)    evaluates the generated tool modules silently
   ocamlCheck(source)    type-checks a whole script without running it
   ocamlExec(source, answerBytes, stdoutBytes)
                         runs it, collecting the toplevel's answers (val bindings, exceptions) and stdout apart

   Each returns a JSON string. *)
open Js_of_ocaml
module W = Js_of_ocaml_toplevel.Wrapped

type capped = { buffer : Buffer.t; mutable limit : int; mutable truncated : bool }

let capped () = { buffer = Buffer.create 4096; limit = 65536; truncated = false }

let add sink text =
  let room = sink.limit - Buffer.length sink.buffer in
  if String.length text <= room then Buffer.add_string sink.buffer text
  else begin
    if room > 0 then Buffer.add_string sink.buffer (String.sub text 0 room);
    sink.truncated <- true
  end

let reset sink limit =
  Buffer.clear sink.buffer;
  sink.limit <- max 0 limit;
  sink.truncated <- false

let answers = capped ()
let output = capped ()
let answer_formatter = Format.make_formatter (fun text start length -> add answers (String.sub text start length)) ignore
let silent = Format.make_formatter (fun _ _ _ -> ()) ignore

let () =
  Sys_js.set_channel_flusher stdout (add output);
  Sys_js.set_channel_flusher stderr (add output)

let json fields = Js.string (Yojson.Safe.to_string (`Assoc fields))

let init prelude =
  let prelude = Js.to_string prelude in
  match W.use () ~ppf_answer:silent "#install_printer Portal.pp;;" with
  | W.Error (e, _) -> json [ ("status", `String "error"); ("detail", `String e.msg) ]
  | W.Success _ -> (
      match W.use () ~ppf_answer:silent prelude with
      | W.Success (true, _) -> json [ ("status", `String "ok") ]
      | W.Success (false, _) -> json [ ("status", `String "error"); ("detail", `String "The tool prelude raised an exception.") ]
      | W.Error (e, _) -> json [ ("status", `String "error"); ("detail", `String e.msg) ])

(* Checks the whole script first, so a type error anywhere means no tool has been called. *)
let check source =
  match W.check () (Js.to_string source) with
  | W.Success ((), _) -> json [ ("status", `String "ok") ]
  | W.Error (e, _) -> json [ ("status", `String "type_error"); ("detail", `String e.msg) ]

let exec source answer_bytes stdout_bytes =
  reset answers answer_bytes;
  reset output stdout_bytes;
  let status, detail =
    match W.use () ~print_outcome:true ~ppf_answer:answer_formatter (Js.to_string source) with
    | W.Success (true, _) -> ("ok", "")
    | W.Success (false, _) -> ("exception", "")
    | W.Error (e, _) -> ("error", e.msg)
  in
  Format.pp_print_flush answer_formatter ();
  flush_all ();
  json
    [ ("status", `String status);
      ("detail", `String detail);
      ("answers", `String (Buffer.contents answers.buffer));
      ("stdout", `String (Buffer.contents output.buffer));
      ("answersTruncated", `Bool answers.truncated);
      ("stdoutTruncated", `Bool output.truncated) ]

let () =
  Js_of_ocaml_toplevel.initialize ();
  let global = Js.Unsafe.global in
  Js.Unsafe.set global (Js.string "ocamlProtocol") (Js.number_of_float 1.);
  Js.Unsafe.set global (Js.string "ocamlInit") (Js.wrap_callback init);
  Js.Unsafe.set global (Js.string "ocamlCheck") (Js.wrap_callback check);
  Js.Unsafe.set global (Js.string "ocamlExec")
    (Js.wrap_callback (fun source answer_bytes stdout_bytes ->
         exec source (int_of_float (Js.float_of_number answer_bytes)) (int_of_float (Js.float_of_number stdout_bytes))))
