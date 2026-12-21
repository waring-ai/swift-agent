(** Tools hosted by Agent Portal, called from Code Mode scripts.

    Every tool returns its result as JSON; a result that is not JSON arrives as [`String]. The generated modules
    (one per tool source, such as [Github]) wrap [call] with typed, labelled arguments. *)

exception Tool_error of string
(** A tool failed, was unavailable, or the run's call budget was spent. *)

val call : string -> Yojson.Safe.t -> Yojson.Safe.t
(** [call name args] calls a tool by its qualified name, such as ["github__search_issues"]. Raises [Tool_error]. *)

val try_call : string -> Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** Like [call], returning the failure instead of raising. *)

val all : (string * Yojson.Safe.t) list -> Yojson.Safe.t list
(** Calls the tools concurrently and returns their results in order. Raises [Tool_error] if any failed. *)

val all_results : (string * Yojson.Safe.t) list -> (Yojson.Safe.t, string) result list
(** Like [all], keeping each call's result or failure. *)

val pp : Format.formatter -> Yojson.Safe.t -> unit
(** Compact JSON, cut at 2 KB; installed as the toplevel printer for [Yojson.Safe.t]. *)

(** Builds tool arguments; used by the generated modules. [None] fields are left out. *)
module Args : sig
  type field = (string * Yojson.Safe.t) option
  val str : string -> string -> field
  val int : string -> int -> field
  val float : string -> float -> field
  val bool : string -> bool -> field
  val strs : string -> string list -> field
  val ints : string -> int list -> field
  val json : string -> Yojson.Safe.t -> field
  val opt : (string -> 'a -> field) -> string -> 'a option -> field
  val obj : field list -> Yojson.Safe.t
end
