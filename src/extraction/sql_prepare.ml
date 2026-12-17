(************************************************************************************)
(**                                                                                 *)
(**                             The DBCert Library                                  *)
(**                                                                                 *)
(**            LRI, CNRS & Université Paris-Sud, Université Paris-Saclay            *)
(**                                                                                 *)
(**                        Copyright 2016-2019 : FormalData                         *)
(**                                                                                 *)
(************************************************************************************)

(** Parameters.  Unverified glue (DECISIONS D47).

    The SQL front end parses a [?] into a placeholder: [VParam] for a
    value, [Basic_param] for a table in FROM and [Sql_table_param] for
    [TABLE ?], each with the offset of the [?] in the text.  {!bind}
    replaces them before the query goes any further, so the typing pass,
    {!Sql_check}, {!Sql_explain} and the verified compiler only ever see
    queries without parameters. *)

open Basics
open Sql_ast

(** {1 Placeholders} *)

(* What to put in place of a placeholder, given the offset of its [?]. *)
type mapper = { value : int -> value; table : int -> relname }

let map_value m = function VParam o -> m.value o | v -> v

let rec map_term m = function
  | A_Fun (F_Constant v) -> A_Fun (F_Constant (map_value m v))
  | A_Fun (F_Dot _) as t -> t
  | A_Exp (s, l) -> A_Exp (s, List.map (map_term m) l)
  | A_Agg (a, t) -> A_Agg (a, Option.map (map_term m) t)

let rec map_query m = function
  | Sql_select (st, sel, from, where, gb) ->
      Sql_select (st, map_select_item m sel, List.map (map_from_atom m) from,
                  Option.map (map_formula m) where, Option.map (map_group_by m) gb)
  | Sql_table _ as q -> q
  | Sql_table_param o -> Sql_table (m.table o)
  | Sql_set (op, q1, q2) -> Sql_set (op, map_query m q1, map_query m q2)

and map_select_item m = function
  | Select_star -> Select_star
  | Select_list l -> Select_list (List.map (fun (t, a) -> (map_term m t, a)) l)

and map_from_atom m = function
  | Basic _ as b -> b
  | Basic_param (o, ren) -> Basic (m.table o, ren)
  | Subquery q -> Subquery (map_query m q)
  | Renquery (q, x, l) -> Renquery (map_query m q, x, l)

and map_formula m = function
  | Sql_Conj (o, f1, f2) -> Sql_Conj (o, map_formula m f1, map_formula m f2)
  | Sql_Not f -> Sql_Not (map_formula m f)
  | Sql_True -> Sql_True
  | Sql_Pred (p, t1, t2) -> Sql_Pred (p, map_term m t1, map_term m t2)
  | Sql_PredQ (p, t, q) -> Sql_PredQ (p, map_term m t, map_query m q)
  | Sql_Quant (q, p, l, qu) -> Sql_Quant (q, p, List.map (map_term m) l, map_query m qu)
  | Sql_In (s, q) -> Sql_In (map_select_item m s, map_query m q)
  | Sql_Nonempty q -> Sql_Nonempty (map_query m q)

and map_group_by m (l, having, order) =
  (List.map (map_term m) l, Option.map (map_formula m) having, order)

let map_line m = function
  | SQL_Query q -> SQL_Query (map_query m q)
  | SQL_Create _ as c -> c
  | SQL_Insert (t, cols, Insert_values rows) ->
      SQL_Insert (t, cols, Insert_values (List.map (List.map (map_value m)) rows))
  | SQL_Insert (t, cols, Insert_query q) -> SQL_Insert (t, cols, Insert_query (map_query m q))
  | SQL_Update (t, set, where) ->
      SQL_Update (t, List.map (fun (c, e) -> (c, map_term m e)) set,
                  Option.map (map_formula m) where)
  | SQL_Delete (t, where) -> SQL_Delete (t, Option.map (map_formula m) where)

(** A placeholder: the offset of its [?] in the text, and whether it stands
    for a table. *)
type placeholder = { offset : int; table : bool }

(** The placeholders of a statement, in the order of the text. *)
let placeholders line =
  let found = ref [] in
  let note table o = found := { offset = o; table } :: !found in
  ignore (map_line { value = (fun o -> note false o; VParam o)
                   ; table = (fun o -> note true o; "?") } line);
  List.sort (fun p q -> compare p.offset q.offset) !found

(** What a placeholder is bound to: a value, or the name under which the
    rows given for a table are declared. *)
type parameter = Value of value | Table of relname

(** [bind lookup line]: [line] with each placeholder replaced by
    [lookup offset].  The caller makes the kinds match: a value for a
    value, a table for a table. *)
let mapper lookup =
  { value = (fun o -> match lookup o with
                      | Value v -> v
                      | Table _ -> failwith "Sql_prepare.bind: a table for a value")
  ; table = (fun o -> match lookup o with
                      | Table t -> t
                      | Value _ -> failwith "Sql_prepare.bind: a value for a table") }

let bind lookup line = map_line (mapper lookup) line
