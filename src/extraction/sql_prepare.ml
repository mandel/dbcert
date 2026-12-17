(************************************************************************************)
(**                                                                                 *)
(**                             The DBCert Library                                  *)
(**                                                                                 *)
(**            LRI, CNRS & Université Paris-Sud, Université Paris-Saclay            *)
(**                                                                                 *)
(**                        Copyright 2016-2019 : FormalData                         *)
(**                                                                                 *)
(************************************************************************************)

(** Parameters, and the statements that change tables.  Unverified glue
    (DECISIONS D47).

    The SQL front end parses a [?] into a placeholder: [VParam] for a
    value, [Basic_param] for a table in FROM and [Sql_table_param] for
    [TABLE ?], each with the offset of the [?] in the text.  {!bind}
    replaces them before the query goes any further, so the typing pass,
    {!Sql_check}, {!Sql_explain} and the verified compiler only ever see
    queries without parameters.

    INSERT, UPDATE and DELETE are not queries, and the verified semantics
    says nothing about them.  {!plan} turns one into what the caller does
    to its tables: whole rows of values to add, or a query that the
    verified compiler compiles, whose rows say which rows to change and
    what to put in them.  So which rows a WHERE selects, and what a SET
    computes, is decided by the verified semantics; only applying the
    result is not. *)

open Basics
open Sql_ast

exception Error of string

let error fmt = Printf.ksprintf (fun s -> raise (Error s)) fmt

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

(** {1 INSERT, UPDATE and DELETE} *)

let type_name = function TInt -> "int" | TString -> "text" | TBool -> "bool" | TDouble -> "float"

(** The name of the column that numbers the rows of a table for UPDATE and
    DELETE: [dbcert_row], with [_] added while the table has such a
    column. *)
let place_column columns =
  let rec fresh p = if List.mem_assoc p columns then fresh (p ^ "_") else p in
  fresh "dbcert_row"

(** The name of the result column of the query of an UPDATE that holds the
    i-th computed value, from 0. *)
let set_column i = "dbcert_set_" ^ string_of_int (i + 1)

type change =
  { table : relname
  ; place : string                         (** see {!place_column} *)
  ; delete : bool
  ; fixed : (aname * value) list           (** SET c = a literal or a parameter *)
  ; computed : (aname * coltype) list
      (** SET c = anything else: the i-th is result column
          [set_column i] of [query], and must be of this type *)
  ; computed_terms : aggregate_term list    (** their expressions, for messages *)
  ; query : sql_query option
      (** [SELECT place, e1 AS dbcert_set_1, ... FROM table WHERE ...],
          over [table] with the column [place] added; [None] when every
          row changes and nothing is computed *)
  }

type plan =
  | Rows of relname * value list list
      (** INSERT ... VALUES: whole rows, in the order of the table's
          columns *)
  | Insert_query of relname * (aname * coltype) list * sql_query
      (** INSERT ... SELECT: the i-th column of the query goes to the
          i-th of these columns, the others are NULL *)
  | Change of change

let statement_name = function
  | SQL_Insert (t, _, _) -> "INSERT INTO " ^ t
  | SQL_Update (t, _, _) -> "UPDATE " ^ t
  | SQL_Delete (t, _) -> "DELETE FROM " ^ t
  | SQL_Query _ | SQL_Create _ -> invalid_arg "Sql_prepare.statement_name"

(** [plan ~tables ~lookup ~describe line] for an INSERT, UPDATE or
    DELETE.  [tables] gives the columns of each declared table,
    [lookup] binds the placeholders as for {!bind}, and [describe o] is
    how a message names the parameter at offset [o] ([parameter 2]).
    Raises {!Error} for a statement that does not fit the table. *)
let plan ~(tables : relname -> (aname * coltype) list option) ~lookup ~describe line =
  let what = statement_name line in
  let m = mapper lookup in
  let columns_of t =
    match tables t with
    | Some cs -> cs
    | None -> error "Unknown table %s: no CREATE TABLE declares it." t
  in
  let column t cs c =
    match List.assoc_opt c cs with
    | Some ty -> ty
    | None -> error "%s: table %s has no column %s." what t c
  in
  let distinct cs =
    ignore
      (List.fold_left
         (fun seen c ->
           if List.mem c seen then error "%s names column %s twice." what c;
           c :: seen)
         [] cs)
  in
  (* A literal or a parameter for column [c], checked against its type. *)
  let value c ty v =
    let bound = map_value m v in
    let fits =
      match bound, ty with
      | VNull, _ | VInt _, TInt | VString _, TString | VBool _, TBool -> true
      | _ -> false
    in
    if not fits then
      error "%s: column %s is %s, not %s." what c (type_name ty)
        (match v with
         | VParam o -> string_of_value bound ^ " (" ^ describe o ^ ")"
         | _ -> string_of_value bound);
    bound
  in
  match line with
  | SQL_Insert (t, cols, source) ->
      let all = columns_of t in
      let targets =
        match cols with
        | None -> all
        | Some cs -> distinct cs; List.map (fun c -> (c, column t all c)) cs
      in
      (match source with
       | Insert_values rows ->
           let n = List.length targets in
           Rows
             ( t
             , List.mapi
                 (fun i vs ->
                   let k = List.length vs in
                   if k <> n then
                     error "%s: row %d of VALUES has %d value%s, for %d column%s." what
                       (i + 1) k (if k = 1 then "" else "s") n (if n = 1 then "" else "s");
                   let given = List.map2 (fun (c, ty) v -> (c, value c ty v)) targets vs in
                   List.map
                     (fun (c, _) -> Option.value (List.assoc_opt c given) ~default:VNull)
                     all)
                 rows )
       | Insert_query q -> Insert_query (t, targets, map_query m q))
  | SQL_Update (t, _, where) | SQL_Delete (t, where) ->
      let cs = columns_of t in
      let set = match line with SQL_Update (_, set, _) -> set | _ -> [] in
      distinct (List.map fst set);
      let fixed, computed =
        List.partition_map
          (fun (c, e) ->
            let ty = column t cs c in
            match e with
            | A_Fun (F_Constant v) -> Left (c, value c ty v)
            | e -> Right ((c, ty), e))
          set
      in
      let place = place_column cs in
      let query =
        if where = None && computed = [] then None
        else
          Some
            (Sql_select
               ( All
               , Select_list
                   ((A_Fun (F_Dot (None, place)), None)
                    :: List.mapi (fun i (_, e) -> (map_term m e, Some (set_column i))) computed)
               , [ Basic (t, None) ]
               , Option.map (map_formula m) where
               , None ))
      in
      Change
        { table = t; place
        ; delete = (match line with SQL_Delete _ -> true | _ -> false)
        ; fixed
        ; computed = List.map fst computed
        ; computed_terms = List.map snd computed
        ; query }
  | SQL_Query _ | SQL_Create _ -> invalid_arg "Sql_prepare.plan"

(** The check of the columns a compiled query gives an INSERT ... SELECT
    or an UPDATE, once their types are known. *)
let check_insert_columns t targets (result : (string * coltype) list) =
  let what = "INSERT INTO " ^ t in
  let n = List.length result and k = List.length targets in
  if n <> k then
    error "%s: the query gives %d column%s, for %d." what n (if n = 1 then "" else "s") k;
  List.iter2
    (fun (name, ty) (c, ty') ->
      if ty <> ty' then
        error "%s: column %s of the query is %s, but column %s is %s." what name
          (type_name ty) c (type_name ty'))
    result targets

let check_set_types (c : change) (types : coltype list) =
  List.iter2
    (fun ((col, ty), e) ty' ->
      if ty <> ty' then
        error "UPDATE %s: SET %s = %s gives %s, but column %s is %s." c.table col
          (Sql_explain.sql_of_term e) (type_name ty') col (type_name ty))
    (List.combine c.computed c.computed_terms) types
