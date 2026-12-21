open Js_of_ocaml

exception Tool_error of string

(* The runner defines portalCall and portalCallAll on the global object; nothing else is reachable. *)
let host name args =
  let f = Js.Unsafe.get Js.Unsafe.global (Js.string name) in
  Js.to_string (Js.Unsafe.fun_call f (Array.map (fun s -> Js.Unsafe.inject (Js.string s)) args))

(* The host answers {"ok":true,"text":...} or {"ok":false,"error":...}. *)
let decode = function
  | `Assoc fields -> (
      match List.assoc_opt "ok" fields, List.assoc_opt "text" fields with
      | Some (`Bool true), Some (`String text) -> (
          try Ok (Yojson.Safe.from_string text) with Yojson.Json_error _ -> Ok (`String text))
      | _ -> (
          match List.assoc_opt "error" fields with
          | Some (`String message) -> Error message
          | _ -> Error "The tool failed."))
  | _ -> Error "Agent Portal sent an unexpected reply."

let unwrap = function Ok value -> value | Error message -> raise (Tool_error message)

let try_call name args =
  match Yojson.Safe.from_string (host "portalCall" [| name; Yojson.Safe.to_string args |]) with
  | reply -> decode reply
  | exception Yojson.Json_error _ -> Error "Agent Portal sent an unexpected reply."

let call name args = unwrap (try_call name args)

let all_results calls =
  let request = `List (List.map (fun (name, args) -> `Assoc [ ("name", `String name); ("args", args) ]) calls) in
  match Yojson.Safe.from_string (host "portalCallAll" [| Yojson.Safe.to_string request |]) with
  | `List replies when List.length replies = List.length calls -> List.map decode replies
  | _ | (exception Yojson.Json_error _) -> List.map (fun _ -> Error "Agent Portal sent an unexpected batch reply.") calls

let all calls = List.map unwrap (all_results calls)

let max_printed = 2048

let pp formatter json =
  let text = Yojson.Safe.to_string json in
  if String.length text <= max_printed then Format.pp_print_string formatter text
  else Format.fprintf formatter "%s... (%d bytes)" (String.sub text 0 max_printed) (String.length text)

module Args = struct
  type field = (string * Yojson.Safe.t) option

  let str key value = Some (key, `String value)
  let int key value = Some (key, `Int value)
  let float key value = Some (key, `Float value)
  let bool key value = Some (key, `Bool value)
  let strs key values = Some (key, `List (List.map (fun v -> `String v) values))
  let ints key values = Some (key, `List (List.map (fun v -> `Int v) values))
  let json key value = Some (key, value)
  let opt make key = function None -> None | Some value -> make key value
  let obj fields = `Assoc (List.filter_map Fun.id fields)
end
