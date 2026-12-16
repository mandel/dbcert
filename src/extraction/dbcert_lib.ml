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
  | Syntax_error of int
  | Unsupported_statement of string
  | Unsupported_query of string
  | Unsupported_construct of string
  | No_query
  | Multiple_queries of int
  | Not_weak_well_formed_sqlcoq
  | Not_translatable_sqlalg of string
  | Not_well_formed_sqlalg of string
  | Not_more_well_formed_sqlalg of string
  | Compilation_imp_js_failed
  | Compilation_nra_js_failed

(* The wording is the one dbcert has always printed, so that switching the
   command line interface over to this module leaves its output
   unchanged. *)
let string_of_error = function
  | Lexing_error msg -> "Lexing error: " ^ msg
  | Syntax_error off ->
      "At offset " ^ (string_of_int off) ^ ": syntax error."
  | Unsupported_statement s -> s
  | Unsupported_query msg -> msg
  | Unsupported_construct msg -> msg
  | No_query -> "No query to compile"
  | Multiple_queries n ->
      "Expected a single query, found " ^ (string_of_int n)
  | Not_weak_well_formed_sqlcoq ->
      "Compilation failed: SQLCoq query is weak ill formed"
  | Not_translatable_sqlalg q ->
      "Compilation failed: SQLAlg query is not translatable:\n\t" ^ q
  | Not_well_formed_sqlalg q ->
      "Compilation failed: SQLAlg query is ill formed (case 1):\n\t" ^ q
  | Not_more_well_formed_sqlalg q ->
      "Compilation failed: SQLAlg query is ill formed (case 2):\n\t" ^ q
  | Compilation_imp_js_failed -> "Compilation from Imp to JS failed"
  | Compilation_nra_js_failed ->
      "Compilation failed: NRA to JS did not output JS"

type debug =
  { sqlalg : string
  ; nraenv : string
  ; nraenv_optimized : string
  }

type column_type = Int | Text | Bool | Float

type column = { key : string; name : string; column_type : column_type }

type query_result =
  { sqlcoq : string
  ; debug : debug option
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
  | Sql_ast.Sql_table _ -> None
  | Sql_ast.Sql_set (_, q1, _) -> written_names q1

let compile_query ~optim ~debug qselect =
  let ctxt = ToCoq.init_context () in
  let (schema, _, _) = ctxt in
  let qSQLCoq = ToCoq.select ctxt qselect in
  let sqlcoq = ToCoq.string_of_sql_query schema qSQLCoq in
  let columns =
    let columns = List.map column_of_sort (ToCoq.sql_sort schema qSQLCoq) in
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
  let javascript =
    match Sql_check.check schema qSQLCoq with
    | Error msg -> Error (Unsupported_construct msg)
    | Ok () ->
    match Sql_query_to_js.sql_query_to_js schemaJS optim qSQLCoqJS with
    | Sql_query_to_js.Success q -> Ok q
    | Sql_query_to_js.SuccessUpToImp _ -> Error Compilation_imp_js_failed
    | Sql_query_to_js.Not_weak_well_formed_sqlcoq ->
        Error Not_weak_well_formed_sqlcoq
    | Sql_query_to_js.Not_translatable_sqlalg qalg ->
        Error (Not_translatable_sqlalg (string_of_query qalg))
    | Sql_query_to_js.Not_well_formed_sqlalg qalg ->
        Error (Not_well_formed_sqlalg (string_of_query qalg))
    | Sql_query_to_js.Not_more_well_formed_sqlalg qalg ->
        Error (Not_more_well_formed_sqlalg (string_of_query qalg))
    | Sql_query_to_js.Compilation_nra_js_failed ->
        Error Compilation_nra_js_failed
  in
  { sqlcoq; debug; columns; javascript }

(* Raised for a statement the compiler has no path for, such as INSERT. *)
exception Unsupported

(* The tables declared by the last call to [compile_all], in order. *)
let declared : table list ref = ref []

let compile_all ?(optim = false) ?(debug = false) sql =
  reset_schema ();
  declared := [];
  let buf = Lexing.from_string sql in
  let acc = ref [] in
  let rec loop () =
    let line = Sql_parser.line Sql_lexer.token buf in
    begin match line with
    | Sql_ast.SQL_Create (t, (cols, _)) ->
        Hashtbl.add ToCoq.tables t cols;
        declared :=
          { table_name = t
          ; table_columns = List.map (fun (c, ty) -> (c, column_type_of_coltype ty)) cols }
          :: !declared
    | Sql_ast.SQL_Query qselect ->
        acc := (compile_query ~optim ~debug qselect) :: !acc
    | Sql_ast.SQL_Insert _ -> raise Unsupported
    end;
    loop ()
  in
  try loop () with
  | Sql_lexer.Eof -> Ok (List.rev !acc)
  | Unsupported -> Error (Unsupported_statement "Expecting CREATE or SELECT query")
  | Sql_lexer.Error msg -> Error (Lexing_error msg)
  | Sql_parser.Error -> Error (Syntax_error (Lexing.lexeme_start buf))
  | Failure msg -> Error (Unsupported_query msg)

exception Declared_twice of string

let declarations sql =
  let buf = Lexing.from_string sql in
  let tables = ref [] and queries = ref 0 in
  let rec loop () =
    begin match Sql_parser.line Sql_lexer.token buf with
    | Sql_ast.SQL_Create (t, _) when List.exists (fun d -> d.table_name = t) !tables ->
        raise (Declared_twice t)
    | Sql_ast.SQL_Create (t, (cols, _)) ->
        tables :=
          { table_name = t
          ; table_columns = List.map (fun (c, ty) -> (c, column_type_of_coltype ty)) cols }
          :: !tables
    | Sql_ast.SQL_Query _ -> incr queries
    | Sql_ast.SQL_Insert _ -> raise Unsupported
    end;
    loop ()
  in
  try loop () with
  | Sql_lexer.Eof -> Ok (List.rev !tables, !queries)
  | Declared_twice t -> Error (Unsupported_statement ("Table " ^ t ^ " is declared twice"))
  | Unsupported -> Error (Unsupported_statement "Expecting CREATE or SELECT query")
  | Sql_lexer.Error msg -> Error (Lexing_error msg)
  | Sql_parser.Error -> Error (Syntax_error (Lexing.lexeme_start buf))
  | Failure msg -> Error (Unsupported_query msg)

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
