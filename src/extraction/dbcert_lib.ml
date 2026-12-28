(************************************************************************************)
(**                                                                                 *)
(**                             The DBCert Library                                  *)
(**                                                                                 *)
(**            LRI, CNRS & Université Paris-Sud, Université Paris-Saclay            *)
(**                                                                                 *)
(**                        Copyright 2016-2019 : FormalData                         *)
(**                                                                                 *)
(************************************************************************************)

(** DBCert as a library.  See dbcert_lib.mli. *)

open Sql_compiler

type error =
  | Lexing_error of string
  | Syntax_error of { offset : int; message : string }
  | Incomplete_statement of string
  | Unsupported_statement of string
  | Unsupported_query of string
  | Unsupported_construct of string
  | Invalid_statement of string
  | No_query
  | Multiple_queries of int
  | Type_check_refused
  | Not_weak_well_formed_sqlcoq of string
  | Not_translatable_sqlalg of { explanation : string; sqlalg : string }
  | Not_well_formed_sqlalg of { explanation : string; sqlalg : string }
  | Not_more_well_formed_sqlalg of { explanation : string; sqlalg : string }
  | Compilation_imp_js_failed
  | Compilation_nra_js_failed

(* The messages name the construct at fault in the query as written
   ([Sql_explain]); the refused SQL algebra query stays in the error, for
   who wants it, but out of the message. *)
let string_of_error = function
  | Lexing_error msg -> msg
  | Syntax_error { message; _ } -> message
  | Incomplete_statement msg -> msg
  | Unsupported_statement s -> s
  | Unsupported_query msg -> msg
  | Unsupported_construct msg -> msg
  | Invalid_statement msg -> msg
  | No_query -> "No query to compile: the text holds none."
  | Multiple_queries n ->
      "Expected a single query, found " ^ (string_of_int n)
  | Type_check_refused ->
      "The type check refused the optimization of this query, which was not \
       compiled."
  | Not_weak_well_formed_sqlcoq explanation
  | Not_translatable_sqlalg { explanation; _ }
  | Not_well_formed_sqlalg { explanation; _ }
  | Not_more_well_formed_sqlalg { explanation; _ } -> explanation
  | Compilation_imp_js_failed ->
      "Internal error: the compilation from Imp to JavaScript failed."
  | Compilation_nra_js_failed ->
      "Internal error: the compilation from NRAe to JavaScript produced no \
       JavaScript."

type debug =
  { sqlalg : string
  ; nraenv : string
  ; nraenv_optimized : string
  }

type check_mode = Fallback | Strict

type type_check =
  { accepted : bool
  ; plan : string
  ; constant_types : (string * string) list
  ; explanation : string option
  }

type column_type = Int | Text | Bool | Float

type column = { key : string; name : string; column_type : column_type }

type query_result =
  { sqlcoq : string
  ; debug : debug option
  ; type_check : type_check option
  ; columns : column list
  ; javascript : (string, error) result
  }

type table = { table_name : string; table_columns : (string * column_type) list }

type compiled =
  { code : string
  ; result_columns : column list
  ; tables : table list
  }

let column_type_of_coltype = function
  | Basics.TInt -> Int
  | Basics.TString -> Text
  | Basics.TBool -> Bool
  | Basics.TDouble -> Float

(* A result column, from the query's sort.  The key is the attribute name
   the verified compiler is given for it, as
   [Sql_compiler.typed_attribute_name_to_extracted] builds it; the
   compiled code uses it, unchanged, as the property name in the rows it
   returns. *)
let column_of_sort ((r, a), t) =
  { key = (match r with Some r -> r ^ "." ^ a | None -> a)
  ; name = a
  ; column_type = column_type_of_coltype t }

let runtime = Js_runtime.runtime
let module_exports = "module.exports = { query };\n"
let esm_exports = "export { query };\n"

(* [ToCoq.tables] and [ToCoq.indices] are global to the front end, so a
   compilation has to start from a clean schema to be repeatable.  This is
   what makes [compile_all] a function of its argument alone. *)
let reset_schema () =
  Hashtbl.reset ToCoq.tables;
  Hashtbl.reset ToCoq.indices

(* The names the user gave the result's columns, where the select list
   says: the AS name, the column's own name for a column, and the SQL text
   of an expression without AS ([a + b], [count( * )]).  The typing pass
   renames them all ([_c0_a], [_c1]), which is what the rows the compiled
   code returns carry, so the result's names come from the query as
   written.  [None] where the sort's own name is the right one ([TABLE t],
   [SELECT *]). *)
let rec written_names : Sql_ast.sql_query -> string option list option = function
  | Sql_ast.Sql_select (_, Sql_ast.Select_list l, _, _, _) ->
      Some
        (List.map
           (function
             | (_, Some alias) -> Some alias
             | (Sql_ast.A_Fun (Sql_ast.F_Dot (_, a)), None) -> Some a
             | (t, None) -> Some (Sql_ast.string_of_aggregate_term t))
           l)
  | Sql_ast.Sql_select (_, Sql_ast.Select_star, _, _, _) -> None
  | Sql_ast.Sql_table _ | Sql_ast.Sql_table_param _ -> None
  | Sql_ast.Sql_set (_, q1, _) -> written_names q1

(* The tables declared so far, for the explanations of [Sql_explain]. *)
let schema_tables t = Hashtbl.find_opt ToCoq.tables t

(* The tables declared by the last call to [compile_all], in order. *)
let declared : table list ref = ref []

let declared_names () = List.rev_map (fun d -> d.table_name) !declared

(* The keys declared by the last call to [compile_all]: for each table, the
   columns of its primary key, and for each foreign key the table referred
   to and the columns that refer to it. *)
let declared_keys : (string * (string list * (string * string list) list)) list ref =
  ref []

(* The orders that [JoinPlan.v] proposes for the tables of a FROM list and
   for the conditions of its WHERE clause, from the sizes given and the keys
   declared.  They are untrusted: the extracted pass uses an order only when
   it lists each position once. *)
let planner sizes schemaJS =
  let rows r = List.assoc_opt (string_of_coq_string r) sizes in
  let key r a =
    let r = string_of_coq_string r in
    let name =
      match (Obj.magic a : Sql_query_to_js.attribute0) with
      | Sql_query_to_js.Attr_string s | Sql_query_to_js.Attr_Z s
      | Sql_query_to_js.Attr_bool s | Sql_query_to_js.Attr_float s ->
          string_of_coq_string s
    in
    let prefix = r ^ "." in
    let n = String.length prefix in
    if String.length name <= n || String.sub name 0 n <> prefix then None
    else
      let column = String.sub name n (String.length name - n) in
      match List.assoc_opt r !declared_keys with
      | None -> None
      | Some (primary, foreign) ->
          if primary = [column] then Some (coq_string_of_string r)
          else
            List.find_map
              (fun (r', k) ->
                 if k = [column] then Some (coq_string_of_string r') else None)
              foreign
  in
  (* An entry "table.column" of the sizes is the number of distinct values
     of that column. *)
  let distinct _ a =
    let name =
      match (Obj.magic a : Sql_query_to_js.attribute0) with
      | Sql_query_to_js.Attr_string s | Sql_query_to_js.Attr_Z s
      | Sql_query_to_js.Attr_bool s | Sql_query_to_js.Attr_float s ->
          string_of_coq_string s
    in
    List.assoc_opt name sizes
  in
  ( Sql_query_to_js.join_plan Sql_query_to_js.tNull Sql_query_to_js.oRN
      (Obj.magic schemaJS) Sql_query_to_js.is_eq_predicate rows key distinct
  , Sql_query_to_js.condition_plan Sql_query_to_js.tNull
      (Obj.magic schemaJS) Sql_query_to_js.is_eq_predicate rows key distinct )

let compile_query_unguarded ~optim ~check ~join_order ~table_sizes ~explain:why
    ~debug qselect =
  let ctxt = ToCoq.init_context () in
  let (schema, _, _) = ctxt in
  let qSQLCoq = ToCoq.select ctxt qselect in
  let sqlcoq = ToCoq.string_of_sql_query schema qSQLCoq in
  let columns = List.map column_of_sort (ToCoq.sql_sort schema qSQLCoq) in
  let columns =
    match written_names qselect with
    | Some names when List.length names = List.length columns ->
        List.map2
          (fun c n -> match n with Some name -> { c with name } | None -> c)
          columns names
    | _ -> columns
  in
  let qSQLCoqJS = sql_query_to_extracted qSQLCoq in
  let schemaJS = schema_to_extracted schema in
  let debug =
    if not debug then None
    else
      match Sql_query_to_js.sql_query_to_nra schemaJS qSQLCoqJS with
      | Some ((qalg, qNRA), qNRAopt) ->
          Some { sqlalg = string_of_query qalg
               ; nraenv = string_of_nra qNRA
               ; nraenv_optimized = string_of_nra qNRAopt }
      | None -> None
  in
  (* With [join_order], the functions of [ToEJsonJoinOrder.v], which
     translate the query with its joins reordered. *)
  (* Without sizes, no order of the tables is proposed: they are ordered by
     the rules of [JoinOrder.v].  The conditions of a WHERE clause are put in
     the order of [JoinPlan.condition_plan] in both cases (without sizes, with
     its default estimates), so that the order in which they were written
     does not change the program. *)
  let plan, conditions =
    match table_sizes with
    | Some sizes -> planner sizes schemaJS
    | None -> ((fun _ _ -> None), snd (planner [] schemaJS))
  in
  let check_input, accepts, to_js_checked =
    if join_order then
      Sql_query_to_js.(
        (fun s -> sql_query_to_check_input_ordered s plan conditions),
        (fun s -> sql_query_accepted_ordered s plan conditions),
        (fun s -> sql_query_to_js_checked_ordered s plan conditions))
    else
      Sql_query_to_js.(sql_query_to_check_input,
                       sql_query_accepted,
                       sql_query_to_js_checked)
  in
  (* The annotation is untrusted: the extracted functions check it. *)
  let checked =
    match check with
    | None -> None
    | Some mode ->
        match check_input schemaJS qSQLCoqJS with
        | None -> None
        | Some (plan, types) ->
            (* A producer that fails only costs the optimization. *)
            let annotation =
              match Annot.produce plan types with
              | Some a -> a
              | None | exception _ -> Annot.none
            in
            let accepted = accepts schemaJS annotation qSQLCoqJS in
            Some (mode, annotation,
                  { accepted
                  ; plan = string_of_nra plan
                  ; constant_types =
                      List.map (fun (r, t) -> (r, string_of_rtype t)) types
                  ; explanation =
                      if accepted || not why then None
                      else Annot.explain plan types })
  in
  let result () =
    match checked with
    | None ->
        (* With [check], the query is refused before the type check, by a
           test that does not depend on [optim]. *)
        if join_order && optim && check = None then
          Sql_query_to_js.sql_query_to_js_ordered schemaJS plan conditions
            qSQLCoqJS
        else
          Sql_query_to_js.sql_query_to_js schemaJS (optim && check = None) qSQLCoqJS
    | Some (_, annotation, _) -> to_js_checked schemaJS annotation qSQLCoqJS
  in
  let explain check =
    Sql_explain.verified schema_tables (declared_names ()) qselect check ~sqlcoq
  in
  let javascript =
    match Sql_check.check schema qSQLCoq with
    | Error msg -> Error (Unsupported_construct msg)
    | Ok () ->
    match checked with
    | Some (Strict, _, { accepted = false; _ }) -> Error Type_check_refused
    | _ ->
    match result () with
    | Sql_query_to_js.Success q -> Ok q
    | Sql_query_to_js.SuccessUpToImp _ -> Error Compilation_imp_js_failed
    | Sql_query_to_js.Not_weak_well_formed_sqlcoq ->
        Error (Not_weak_well_formed_sqlcoq (explain Sql_explain.Weak_well_formed))
    | Sql_query_to_js.Not_translatable_sqlalg qalg ->
        Error (Not_translatable_sqlalg
                 { explanation = explain Sql_explain.Translatable
                 ; sqlalg = string_of_query qalg })
    | Sql_query_to_js.Not_well_formed_sqlalg qalg ->
        Error (Not_well_formed_sqlalg
                 { explanation = explain Sql_explain.Well_formed
                 ; sqlalg = string_of_query qalg })
    | Sql_query_to_js.Not_more_well_formed_sqlalg qalg ->
        Error (Not_more_well_formed_sqlalg
                 { explanation = explain Sql_explain.More_well_formed
                 ; sqlalg = string_of_query qalg })
    | Sql_query_to_js.Compilation_nra_js_failed ->
        Error Compilation_nra_js_failed
  in
  let type_check = Option.map (fun (_, _, c) -> c) checked in
  Ok { sqlcoq; debug; type_check; columns; javascript }

(* The typing pass reports some queries it cannot type with [Failure],
   and others with whatever [List.assoc] or [List.map2] raised; the
   marshalling's [failwith]s guard invariants the parser ensures. *)
let compile_query ~optim ~check ~join_order ~table_sizes ~explain:why ~debug
    qselect =
  let unsupported msg =
    Error (Unsupported_query
             (Sql_explain.front_end schema_tables (declared_names ()) qselect msg))
  in
  try
    compile_query_unguarded ~optim ~check ~join_order ~table_sizes ~explain:why
      ~debug qselect
  with
  | Failure msg -> unsupported (Some msg)
  | Not_found | Invalid_argument _ -> unsupported None

(* INSERT, UPDATE and DELETE are run by the JavaScript library
   ([prepare]); the command line and [compile_all] compile queries. *)
let dml_error line =
  let verb = match line with
    | Sql_ast.SQL_Insert _ -> "INSERT"
    | Sql_ast.SQL_Update _ -> "UPDATE"
    | _ -> "DELETE"
  in
  Unsupported_statement
    ("Unsupported: " ^ verb ^ ". dbcert compiles CREATE TABLE statements \
      and queries only.")

(* Raised by [statements] around an exception of its callback, so that
   the callback's exceptions are not taken for the lexer's. *)
exception In_statement of exn

(* [statements text f] parses [text] and calls [f] on each statement in
   turn, stopping at the first error, its own or [f]'s.  It keeps track
   of where each token starts, for the positions of lexing and syntax
   errors, and of whether the text ends inside a statement: the parser
   reads a statement only once it has seen its [;], and the lexer's end of
   file in the middle of one would otherwise end the text without a word.

   The lexer is given [text] with a newline after it, the end of a [--]
   comment and of a string: without it, a comment on the last line, or a
   string left open on it, makes ocamllex fail with "empty token". *)
let statements text (f : Sql_ast.sql_line -> (unit, error) result) =
  let text' = text ^ "\n" in
  let buf = Lexing.from_string text' in
  (* where the last two tokens start and end *)
  let previous = ref None and last_start = ref 0 and last_end = ref 0 in
  let tokens = ref 0 and statement_start = ref 0 in
  let lexer b =
    let t = Sql_lexer.token b in
    let start = Sql_explain.skip_blanks text' !last_end in
    if !tokens = 0 then statement_start := start;
    incr tokens;
    if !last_end > 0 then previous := Some (!last_start, !last_end);
    last_start := start;
    last_end := b.Lexing.lex_curr_pos;
    t
  in
  (* The token the lexer failed on starts after the last one, blanks and
     comments skipped: for an unexpected character, that is where it is. *)
  let lexing_error msg =
    Error (Lexing_error
             (Sql_explain.lexing_error text
                ~start:(Sql_explain.skip_blanks text' !last_end) msg))
  in
  let rec loop () =
    tokens := 0;
    let line = Sql_parser.line lexer buf in
    match f line with
    | Ok () -> loop ()
    | Error e -> Error e
    | exception e -> raise (In_statement e)
  in
  match loop () with
  | r -> r
  | exception Sql_lexer.Eof ->
      if !tokens = 0 then Ok ()
      else Error (Incomplete_statement
                    (Sql_explain.incomplete_statement text !statement_start))
  | exception Sql_lexer.Error msg -> lexing_error msg
  | exception Failure msg ->
      (* [f]'s exceptions come wrapped: this is the lexer's, which ocamllex
         raises with "lexing: empty token" and [int_of_string] with
         "int_of_string". *)
      lexing_error msg
  | exception Sql_parser.Error ->
      let previous = if !tokens > 1 then !previous else None in
      Error (Syntax_error
               { offset = !last_start
               ; message =
                   Sql_explain.syntax_error text ~statement:!statement_start
                     ~previous !last_start !last_end })
  | exception In_statement e -> raise e

let unbound_parameter text (p : Sql_prepare.placeholder) =
  Unsupported_statement
    (Printf.sprintf
       "Unsupported: the parameter ? at %s. dbcert compiles queries without \
        parameters; the JavaScript library binds them."
       (Sql_explain.at text p.offset))

let compile_all ?(optim = false) ?check ?(join_order = false) ?table_sizes
    ?(explain = false) ?(debug = false) sql =
  reset_schema ();
  declared := [];
  declared_keys := [];
  let acc = ref [] in
  let statement = function
    | Sql_ast.SQL_Create (t, (cols, (primary, foreign))) ->
        Hashtbl.add ToCoq.tables t cols;
        declared_keys :=
          (t, (primary, List.map (fun (r, (k, _)) -> (r, k)) foreign))
          :: !declared_keys;
        declared :=
          { table_name = t
          ; table_columns = List.map (fun (c, ty) -> (c, column_type_of_coltype ty)) cols }
          :: !declared;
        Ok ()
    | Sql_ast.SQL_Query qselect as line ->
        (match Sql_prepare.placeholders line with
         | p :: _ -> Error (unbound_parameter sql p)
         | [] ->
             match
               compile_query ~optim ~check ~join_order ~table_sizes ~explain
                 ~debug qselect
             with
             | Ok q -> acc := q :: !acc; Ok ()
             | Error e -> Error e)
    | (Sql_ast.SQL_Insert _ | Sql_ast.SQL_Update _ | Sql_ast.SQL_Delete _) as line ->
        Error (dml_error line)
  in
  match statements sql statement with
  | Ok () -> Ok (List.rev !acc)
  | Error e -> Error e

let declarations sql =
  let tables = ref [] and queries = ref 0 in
  let statement = function
    | Sql_ast.SQL_Create (t, _) when List.exists (fun d -> d.table_name = t) !tables ->
        Error (Unsupported_statement ("Table " ^ t ^ " is declared twice."))
    | Sql_ast.SQL_Create (t, (cols, _)) ->
        tables :=
          { table_name = t
          ; table_columns = List.map (fun (c, ty) -> (c, column_type_of_coltype ty)) cols }
          :: !tables;
        Ok ()
    | Sql_ast.SQL_Query _ -> incr queries; Ok ()
    | (Sql_ast.SQL_Insert _ | Sql_ast.SQL_Update _ | Sql_ast.SQL_Delete _) as line ->
        Error (dml_error line)
  in
  match statements sql statement with
  | Ok () -> Ok (List.rev !tables, !queries)
  | Error e -> Error e

let compile ?(optim = false) sql =
  match compile_all ~optim sql with
  | Error e -> Error e
  | Ok [] -> Error No_query
  | Ok [ q ] ->
      (match q.javascript with
       | Error e -> Error e
       | Ok code ->
           Ok { code; result_columns = q.columns; tables = List.rev !declared })
  | Ok l -> Error (Multiple_queries (List.length l))

let compile_sql ?(optim = false) sql =
  match compile ~optim sql with
  | Error e -> Error e
  | Ok c -> Ok c.code

(* The library: parse once, then prepare each statement in turn. *)

type statement =
  | Create of table
  | Query
  | Insert of string
  | Update of string
  | Delete of string

type placeholder = { table_param : bool; line : int; column : int }

(* The statements of a text, each with its placeholders.  [prepare] is
   called once per statement of the same text, so the last text read is
   kept. *)
let last_parsed : (string * (Sql_ast.sql_line * Sql_prepare.placeholder list) list) option ref =
  ref None

let parse_lines sql =
  match !last_parsed with
  | Some (s, lines) when s = sql -> Ok lines
  | _ ->
      let acc = ref [] and created = ref [] in
      let statement line =
        match line with
        | Sql_ast.SQL_Create (t, _) when List.mem t !created ->
            Error (Unsupported_statement ("Table " ^ t ^ " is declared twice."))
        | _ ->
            (match line with Sql_ast.SQL_Create (t, _) -> created := t :: !created | _ -> ());
            acc := (line, Sql_prepare.placeholders line) :: !acc;
            Ok ()
      in
      match statements sql statement with
      | Error e -> Error e
      | Ok () ->
          let lines = List.rev !acc in
          last_parsed := Some (sql, lines);
          Ok lines

let parse sql =
  match parse_lines sql with
  | Error e -> Error e
  | Ok lines ->
      let statement (line, _) =
        match line with
        | Sql_ast.SQL_Create (t, (cols, _)) ->
            Create { table_name = t
                   ; table_columns =
                       List.map (fun (c, ty) -> (c, column_type_of_coltype ty)) cols }
        | Sql_ast.SQL_Query _ -> Query
        | Sql_ast.SQL_Insert (t, _, _) -> Insert t
        | Sql_ast.SQL_Update (t, _, _) -> Update t
        | Sql_ast.SQL_Delete (t, _) -> Delete t
      in
      let placeholder (p : Sql_prepare.placeholder) =
        let (line, column) = Sql_explain.line_column sql p.offset in
        { table_param = p.table; line; column }
      in
      Ok (List.map statement lines,
          List.concat_map (fun (_, ps) -> List.map placeholder ps) lines)

type parameter = Value of Basics.value | Table of (string * column_type) list

type change =
  { table : string
  ; place : string
  ; delete : bool
  ; fixed : (string * Basics.value) list
  ; computed : (string * string) list
  ; query : compiled option
  }

type prepared =
  | Run_query of compiled
  | Insert_rows of string * Basics.value list list
  | Insert_query of string * string list * compiled
  | Change of change

let coltype_of_column_type = function
  | Int -> Basics.TInt
  | Text -> Basics.TString
  | Bool -> Basics.TBool
  | Float -> Basics.TDouble

(* Whether the lexer reads [s] as one identifier, so that SQL can name a
   column called [s]. *)
let is_name s =
  let buf = Lexing.from_string (s ^ "\n") in
  match Sql_lexer.token buf with
  | Sql_parser.VAR v when v = s ->
      (match Sql_lexer.token buf with _ -> false | exception Sql_lexer.Eof -> true)
  | _ -> false
  | exception _ -> false

exception Invalid of error

let prepare_unguarded sql index (schema : table list) (params : parameter array) =
  let lines = match parse_lines sql with Ok l -> l | Error e -> raise (Invalid e) in
  let (line, _) =
    match List.nth_opt lines index with
    | Some l -> l
    | None -> invalid_arg "Dbcert_lib.prepare: no such statement"
  in
  (* Every placeholder of the text, numbered in order from 0. *)
  let numbers = Hashtbl.create 8 in
  List.iteri (fun i (p : Sql_prepare.placeholder) -> Hashtbl.replace numbers p.offset i)
    (List.concat_map snd lines);
  let number o = Hashtbl.find numbers o in
  reset_schema ();
  let tables = ref (List.rev schema) in
  let declare (t : table) =
    Hashtbl.replace ToCoq.tables t.table_name
      (List.map (fun (c, ty) -> (c, coltype_of_column_type ty)) t.table_columns);
    tables := t :: List.filter (fun (d : table) -> d.table_name <> t.table_name) !tables
  in
  List.iter declare schema;
  (* A table given as a parameter is declared under a name of its own. *)
  let param_tables = Hashtbl.create 4 in
  let lookup o =
    let i = number o in
    if i >= Array.length params then invalid_arg "Dbcert_lib.prepare: too few parameters";
    match params.(i) with
    | Value v -> Sql_prepare.Value v
    | Table cols ->
        (match Hashtbl.find_opt param_tables i with
         | Some name -> Sql_prepare.Table name
         | None ->
             List.iter
               (fun (c, _) ->
                 if not (is_name c) then
                   raise (Invalid (Invalid_statement
                     (Printf.sprintf "Parameter %d has a column %S, which SQL cannot name."
                        (i + 1) c))))
               cols;
             let rec fresh n =
               if Hashtbl.mem ToCoq.tables n then fresh (n ^ "_") else n in
             let name = fresh ("dbcert_param_" ^ string_of_int (i + 1)) in
             declare { table_name = name; table_columns = cols };
             Hashtbl.replace param_tables i name;
             Sql_prepare.Table name)
  in
  let describe o = "parameter " ^ string_of_int (number o + 1) in
  let compile_bound q =
    declared := !tables;
    match compile_query ~optim:false ~check:None ~join_order:false
            ~table_sizes:None
            ~explain:false ~debug:false q with
    | Error e -> raise (Invalid e)
    | Ok r ->
        (match r.javascript with
         | Error e -> raise (Invalid e)
         | Ok code -> { code; result_columns = r.columns; tables = List.rev !tables })
  in
  let types (c : compiled) = List.map (fun col -> coltype_of_column_type col.column_type) c.result_columns in
  let prepared =
    match line with
    | Sql_ast.SQL_Create _ -> invalid_arg "Dbcert_lib.prepare: CREATE TABLE"
    | Sql_ast.SQL_Query q ->
        Run_query (compile_bound (Sql_prepare.map_query (Sql_prepare.mapper lookup) q))
    | Sql_ast.SQL_Insert _ | Sql_ast.SQL_Update _ | Sql_ast.SQL_Delete _ ->
        (match Sql_prepare.plan ~tables:schema_tables ~lookup ~describe line with
         | Sql_prepare.Rows (t, rows) -> Insert_rows (t, rows)
         | Sql_prepare.Insert_query (t, targets, q) ->
             let c = compile_bound q in
             Sql_prepare.check_insert_columns t targets
               (List.map2 (fun col ty -> (col.name, ty)) c.result_columns (types c));
             Insert_query (t, List.map fst targets, c)
         | Sql_prepare.Change ch ->
             let query =
               Option.map
                 (fun q ->
                   (match Hashtbl.find_opt ToCoq.tables ch.table with
                    | Some cols ->
                        declare
                          { table_name = ch.table
                          ; table_columns =
                              List.map (fun (c, ty) -> (c, column_type_of_coltype ty))
                                (cols @ [ (ch.place, Basics.TInt) ]) }
                    | None -> ());
                   let c = compile_bound q in
                   (match types c with
                    | _ :: computed -> Sql_prepare.check_set_types ch computed
                    | [] -> ());
                   c)
                 ch.query
             in
             Change
               { table = ch.table; place = ch.place; delete = ch.delete
               ; fixed = ch.fixed
               ; computed = List.mapi (fun i (c, _) -> (c, Sql_prepare.set_column i)) ch.computed
               ; query })
  in
  let param_tables = Hashtbl.fold (fun i n acc -> (i, n) :: acc) param_tables [] in
  (prepared, List.sort compare param_tables)

let prepare sql index schema params =
  match prepare_unguarded sql index schema params with
  | r -> Ok r
  | exception Invalid e -> Error e
  | exception Sql_prepare.Error msg -> Error (Invalid_statement msg)
