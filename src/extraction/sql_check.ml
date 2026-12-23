(************************************************************************************)
(**                                                                                 *)
(**                             The DBCert Library                                  *)
(**                                                                                 *)
(**            LRI, CNRS & Université Paris-Sud, Université Paris-Saclay            *)
(**                                                                                 *)
(**                        Copyright 2016-2019 : FormalData                         *)
(**                                                                                 *)
(************************************************************************************)

(** Rejecting the queries whose meaning the verified translation leaves
    undefined.

    SQLToNRACert's translation gives a meaning to every SQLCoq query, but
    for some operators and argument types that meaning is a placeholder:
    a predicate it has no definition for is UNKNOWN (the [_ => NRAEnvConst
    (dright dunit)] cases of [predicate_to_nraenv_bin] in
    [jsql/formula/TnullFN.v]), and so is [=] between booleans or between
    values of different types; integer arithmetic applied to anything else
    is NULL ([jsql/term/TnullFTN.v]).  Such a query compiles, runs, and
    silently returns no row or NULLs where SQL would compare strings,
    match a pattern or report a type error.  DATA-MODEL.md §4 lists them.

    [check] runs on the SQLCoq query, where every column has its type,
    before the verified compiler sees it.  It can only reject: an accepted
    query reaches [Sql_query_to_js.sql_query_to_js] unchanged, so, for
    the operators and types, the check adds nothing to what has to be
    trusted for the results of the queries dbcert does run.  The check of
    column names below is different: dbcert relies on it for results.

    What it accepts, in terms of the types of the arguments, with [NULL]
    standing for the literal, which fits any type:
    - [+], [-] (binary and unary), [*]: integers;
    - [sum], [avg], [max]: integers; [count]: anything;
    - [<], [<=], [>], [>=], also under [all] and [any]: integers;
    - [=], [<>], also under [all] and [any]: two integers or two strings;
    - [IN]: each column has the type of the matching column of the
      subquery (booleans included: [IN] compares values directly);
    - the two sides of [union], [intersect], [except] have the same
      column types.
    Comparing with a [NULL] literal is allowed: it is UNKNOWN in SQL too.

    It also rejects a column name used with two types by two columns of a
    table, or among the columns of the FROM items and of the result of one
    SELECT.  The verified compiler tells such columns apart, but
    SQLJSExtraction.v drops the type from the names of the fields of a
    record, so in the code dbcert runs one would overwrite the other.
    Names need to be unique per record only, and the records are the rows
    of a table, the product of the FROM items of a SELECT (and the
    environment slice made from it) and the result of a select list.  Two
    queries never share a record, even nested ones: the environment nests
    their slices (jsql/env/EnvToNRAEnv.v). *)

open Basics
open Coq_sql_algebra

exception Rejected of string

let reject fmt = Printf.ksprintf (fun s -> raise (Rejected s)) fmt

(* The type of a term, [None] for the NULL literal. *)
type ty = coltype option

let string_of_ty = function
  | Some TInt -> "integer"
  | Some TString -> "text"
  | Some TBool -> "boolean"
  | Some TDouble -> "float"
  | None -> "NULL"

(* Terms, printed back in SQL for the error messages.  Columns are printed
   without their table, since the front end may have replaced it with an
   alias of its own. *)
let rec sql_of_funterm = function
  | F_Constant v -> string_of_value v
  | F_Dot ((_, a), _) -> a
  | F_Expr (s, [ f ]) -> s ^ " " ^ sql_of_funterm_par f
  | F_Expr (s, [ f1; f2 ]) ->
      sql_of_funterm_par f1 ^ " " ^ s ^ " " ^ sql_of_funterm_par f2
  | F_Expr (s, l) -> s ^ "(" ^ String.concat ", " (List.map sql_of_funterm l) ^ ")"

and sql_of_funterm_par = function
  | F_Expr _ as f -> "(" ^ sql_of_funterm f ^ ")"
  | f -> sql_of_funterm f

let rec sql_of_aggterm = function
  | A_Expr f -> sql_of_funterm f
  | A_agg (a, f) -> a ^ "(" ^ sql_of_funterm f ^ ")"
  | A_fun (s, [ a ]) -> s ^ " " ^ sql_of_aggterm_par a
  | A_fun (s, [ a1; a2 ]) ->
      sql_of_aggterm_par a1 ^ " " ^ s ^ " " ^ sql_of_aggterm_par a2
  | A_fun (s, l) -> s ^ "(" ^ String.concat ", " (List.map sql_of_aggterm l) ^ ")"

and sql_of_aggterm_par = function
  | A_fun _ as a -> "(" ^ sql_of_aggterm a ^ ")"
  | a -> sql_of_aggterm a

let is_int (t : ty) = t = None || t = Some TInt

(* Arithmetic: [args] are the operands' types, [sql] the whole term. *)
let check_symbol s (args : ty list) sql : ty =
  match s with
  | "+" | "-" | "*" ->
      List.iter
        (fun t ->
          if not (is_int t) then
            reject "Unsupported: %s on %s, in %s. dbcert's arithmetic is on integers only."
              s (string_of_ty t) sql)
        args;
      Some TInt
  | _ -> reject "Unsupported: the operator %s, in %s. dbcert supports +, - and *." s sql

let rec type_of_funterm = function
  | F_Constant VNull -> None
  | F_Constant (VInt _) -> Some TInt
  | F_Constant (VString _) -> Some TString
  | F_Constant (VBool _) -> Some TBool
  | F_Constant (VFloat _) -> Some TDouble
  | F_Constant (VParam _) -> failwith "Sql_check: unbound parameter"
  | F_Dot (_, t) -> Some t
  | F_Expr (s, l) as f ->
      check_symbol s (List.map type_of_funterm l) (sql_of_funterm f)

let rec type_of_aggterm = function
  | A_Expr f -> type_of_funterm f
  | A_agg ("count", f) -> ignore (type_of_funterm f); Some TInt
  | A_agg ((("sum" | "avg" | "max") as a), f) as t ->
      let tf = type_of_funterm f in
      if tf <> Some TInt then
        reject "Unsupported: %s of %s, in %s. dbcert's %s is on integers only."
          a (string_of_ty tf) (sql_of_aggterm t) a;
      Some TInt
  | A_agg (a, _) as t ->
      reject "Unsupported: the aggregate %s, in %s. dbcert supports count, sum, avg and max."
        a (sql_of_aggterm t)
  | A_fun (s, l) as a ->
      check_symbol s (List.map type_of_aggterm l) (sql_of_aggterm a)

(* A comparison [t1 p t2], or [t1 p all/any (q)] with [t2] the type of
   [q]'s column. *)
let check_predicate p (t1 : ty) (t2 : ty) sql =
  match p with
  | "<" | "<=" | ">" | ">=" ->
      if not (is_int t1 && is_int t2) then
        reject "Unsupported: %s between %s and %s, in %s. dbcert orders integers only; \
                the verified semantics makes this comparison UNKNOWN, so no row would pass."
          p (string_of_ty t1) (string_of_ty t2) sql
  | "=" | "<>" ->
      (match t1, t2 with
       | None, _ | _, None -> ()
       | Some TInt, Some TInt | Some TString, Some TString -> ()
       | Some TBool, Some TBool ->
           reject "Unsupported: %s between booleans, in %s. The verified semantics makes it \
                   UNKNOWN, so no row would pass."
             p sql
       | _ ->
           reject "Unsupported: %s between %s and %s, in %s. dbcert compares values of the same type only."
             p (string_of_ty t1) (string_of_ty t2) sql)
  | "like" ->
      reject "Unsupported: LIKE, in %s. The verified semantics does not define it: it is \
              always UNKNOWN, so no row would pass."
        sql
  | _ -> reject "Unsupported: the predicate %s, in %s." p sql

(* The name a column reaches the verified compiler with, as
   [Sql_compiler.typed_attribute_name_to_extracted] builds it. *)
let extracted_name ((r, a), _) = match r with Some r -> r ^ "." ^ a | None -> a

let column_types ctxt q : ty list =
  List.map (fun (_, t) -> Some t) (ToCoq.sql_sort ctxt q)

(* [name] without the alias the front end may have made up, "_c0." *)
let written_name name =
  match String.index_opt name '.' with
  | Some i when name.[0] = '_' -> String.sub name (i + 1) (String.length name - i - 1)
  | _ -> name

(* Rejects a name with two types among [columns].  A name with the same
   type twice is one column, which is for the verified compiler's own
   checks. *)
let check_names columns =
  ignore
    (List.fold_left
       (fun seen ((_, t) as c) ->
         let name = extracted_name c in
         match List.assoc_opt name seen with
         | Some t' when t' <> t ->
             reject "Unsupported: the column name %s is used with two types, %s and %s. dbcert's \
                     compiled code names the fields of a row without their types, so one column \
                     would overwrite the other; give them different names."
               (written_name name) (string_of_ty (Some t')) (string_of_ty (Some t))
         | _ -> (name, t) :: seen)
       [] columns)

let rec check_query ctxt = function
  | ToCoq.Sql_Table _ -> ()
  | ToCoq.Sql_Set (op, q1, q2) ->
      check_query ctxt q1;
      check_query ctxt q2;
      (* [ToCoq] wraps the right-hand side in a projection that renames
         its columns after the left-hand side's, declaring the left-hand
         side's types: the declared types always agree, so compare the
         types of the projected terms instead. *)
      let t1 = column_types ctxt q1 in
      let t2 =
        match q2 with
        | ToCoq.Sql_Select (Select_List l, [ _ ], Sql_True, ToCoq.Group_Fine, Sql_True) ->
            List.map (function Select_As (a, _) -> type_of_aggterm a) l
        | _ -> column_types ctxt q2
      in
      if List.length t1 <> List.length t2 then
        reject "Unsupported: %s between queries with %d and %d columns."
          (string_of_set_op op) (List.length t1) (List.length t2);
      List.iteri
        (fun i (a, b) ->
          if a <> None && b <> None && a <> b then
            reject "Unsupported: %s between a query whose column %d is %s and one where it is %s."
              (string_of_set_op op) (i + 1) (string_of_ty a) (string_of_ty b))
        (List.combine t1 t2);
      (* The names the two sides' columns reach the verified compiler
         with, as [Sql_compiler.typed_attribute_name_to_extracted] builds
         them.  [ToCoq] names the right-hand side's columns with
         [ToCoq.string_of_attribute_name], which joins a table and a
         column with '_', while the left-hand side's qualified columns are
         joined with '.': [TABLE t] and [SELECT *] on the left give
         columns [t.a] against [t_a], and every row is then different from
         every other, so [union] returns no row at all (and [intersect]
         and [except] are wrong too) instead of an error. *)
      let n1 = List.map extracted_name (ToCoq.sql_sort ctxt q1) in
      let n2 = List.map extracted_name (ToCoq.sql_sort ctxt q2) in
      if n1 <> n2 then
        reject "Unsupported: %s of queries whose columns are qualified by a table, as with \
                TABLE t or SELECT *: the front end names the two sides' columns differently \
                (%s against %s), and the result would be wrong. List the columns instead: \
                select a, b from t %s select a, b from u."
          (string_of_set_op op) (String.concat ", " n1) (String.concat ", " n2)
          (String.lowercase_ascii (string_of_set_op op))
  | ToCoq.Sql_Select (select, from, where, group_by, having) as q ->
      List.iter (function ToCoq.From_Item (q, _) -> check_query ctxt q) from;
      (* The columns a row of the FROM items has, and those of the result. *)
      check_names
        (List.concat_map (ToCoq.from_item_sort ctxt) from @ ToCoq.sql_sort ctxt q);
      (match select with
       | Select_Star -> ()
       | Select_List l -> List.iter (function Select_As (a, _) -> ignore (type_of_aggterm a)) l);
      check_formula ctxt where;
      (match group_by with
       | ToCoq.Group_By l -> List.iter (fun f -> ignore (type_of_funterm f)) l
       | ToCoq.Group_Fine -> ());
      check_formula ctxt having

and check_formula ctxt = function
  | Sql_Conj (_, f1, f2) -> check_formula ctxt f1; check_formula ctxt f2
  | Sql_Not f -> check_formula ctxt f
  | Sql_True -> ()
  | Sql_Pred (p, [ a1; a2 ]) ->
      check_predicate p (type_of_aggterm a1) (type_of_aggterm a2)
        (sql_of_aggterm a1 ^ " " ^ p ^ " " ^ sql_of_aggterm a2)
  | Sql_Pred (p, l) ->
      reject "Unsupported: the predicate %s applied to %d arguments." p (List.length l)
  | Sql_Quant (quant, p, [ a ], q) ->
      check_query ctxt q;
      let sql = sql_of_aggterm a ^ " " ^ p ^ " " ^ string_of_quantifier quant ^ " (...)" in
      (match column_types ctxt q with
       | [ t ] -> check_predicate p (type_of_aggterm a) t sql
       | l -> reject "Unsupported: %s, whose subquery has %d columns instead of 1." sql (List.length l))
  | Sql_Quant (_, p, l, _) ->
      reject "Unsupported: the predicate %s applied to %d arguments." p (List.length l)
  | Sql_In (s, q) ->
      check_query ctxt q;
      let l = match s with Select_List l -> l | Select_Star -> [] in
      let ts = List.map (function Select_As (a, _) -> type_of_aggterm a) l in
      let tq = column_types ctxt q in
      let sql =
        "(" ^ String.concat ", " (List.map (function Select_As (a, _) -> sql_of_aggterm a) l)
        ^ ") IN (...)" in
      if List.length ts <> List.length tq then
        reject "Unsupported: %s, with %d values against a subquery of %d columns."
          sql (List.length ts) (List.length tq);
      List.iter2
        (fun t u ->
          match t with
          | None -> ()
          | Some _ when t = u -> ()
          | _ ->
              reject "Unsupported: %s, comparing %s with %s. dbcert compares values of the same type only."
                sql (string_of_ty t) (string_of_ty u))
        ts tq;
      (* [ToCoq] names the values on the left after the subquery's
         columns, with [ToCoq.string_of_attribute_name], which joins a
         table and a column with '_'; the subquery's own qualified columns
         are joined with '.'.  For [IN (TABLE t)] or [IN (SELECT * ...)]
         the names differ, no row ever matches, and the IN is false for
         every row instead of an error: the same mismatch as in set
         operations. *)
      let nl = List.map (function Select_As (_, (n, _)) -> n) l in
      let nq = List.map extracted_name (ToCoq.sql_sort ctxt q) in
      if nl <> nq then
        reject "Unsupported: %s against a subquery whose columns are qualified by a table, as \
                with TABLE t or SELECT *: the front end names the columns differently (%s \
                against %s), and no row would match. List the subquery's columns instead: \
                (a, b) in (select a, b from u)."
          sql (String.concat ", " nl) (String.concat ", " nq)
  | Sql_Exists q -> check_query ctxt q

let check_table (table, columns) =
  check_names (List.map (fun (c, t) -> ((Some table, c), t)) columns)

(** [check tables q] is [Ok ()] when [q] only uses operators on argument
    types the verified translation defines, and no column name with two
    types where it matters, and otherwise an explanation naming the
    construct.  [tables] is the schema, as in the context
    [ToCoq.select] typed [q] against. *)
let check (tables : Sqlcontext.context_tables) (q : ToCoq.sql_query) : (unit, string) result =
  match List.iter check_table tables; check_query tables q with
  | () -> Ok ()
  | exception Rejected msg -> Error msg
  (* [ToCoq.sql_sort] looks tables up in [tables]; [ToCoq.select] has
     already resolved every name, so this is not expected, but a query
     the check cannot type is refused rather than let through. *)
  | exception Not_found ->
      Error "Unsupported: dbcert could not type this query to check it (Sql_check)."
