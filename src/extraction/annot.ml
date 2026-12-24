(************************************************************************************)
(**                                                                                 *)
(**                             The DBCert Library                                  *)
(**                                                                                 *)
(**            LRI, CNRS & Université Paris-Sud, Université Paris-Saclay            *)
(**                                                                                 *)
(**                        Copyright 2016-2019 : FormalData                         *)
(**                                                                                 *)
(************************************************************************************)

(** The producer of type annotations, for the checked optimization.

    NOT VERIFIED, and it does not need to be: the verified compiler does not
    trust an annotation.  [Sql_query_to_js.sql_query_to_js_checked] gives it
    to a checker proved sound in Rocq, and optimizes the plan only if the
    checker accepts it.  Its theorem, [sql_query_to_imp_checked_is_sound] in
    [theories/ToEJsonChecked.v], holds for every annotation.  A wrong one, or
    none, costs the optimization and never the correctness of the result.

    PLACEHOLDER: [produce] always gives [None], so every plan is refused. *)

(** The normalized NRAe plan that the checker reads. *)
type plan = Sql_query_to_js.nraenv

(** The type of each relation of the query, sorted by name.  A column of type
    [t] has type [Either t t]: NULL is on the right, over a default value. *)
type constant_types = (string * Sql_query_to_js.rtype_UU2080_) list

(** The types inside the plan, one node per operator, as
    [compiler/core/NRAEnv/Typing/TNRAEnvCheck.v] of Q*cert describes them, and
    the type of its result.  The plan is checked with input type [Unit] and
    environment type [Rec Closed []]. *)
type annotation = Sql_query_to_js.tann * Sql_query_to_js.rtype_UU2080_

(** [None]: no annotation was found. *)
let produce (_ : plan) (_ : constant_types) : annotation option = None

(** What to give the checker when there is no annotation: no plan has a
    result of type bottom, so it is refused. *)
let none : annotation =
  (Sql_query_to_js.TAnn0, Sql_query_to_js.Bottom_UU2080_)
