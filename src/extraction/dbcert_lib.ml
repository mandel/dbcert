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
  | No_query
  | Multiple_queries of int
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
  | No_query -> "No query to compile: the text holds none."
  | Multiple_queries n ->
      "Expected a single query, found " ^ (string_of_int n)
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

(* The tables declared so far, for the explanations of [Sql_explain]. *)
let schema_tables t = Hashtbl.find_opt ToCoq.tables t

(* The tables declared by the last call to [compile_all], in order. *)
let declared : table list ref = ref []

let declared_names () = List.rev_map (fun d -> d.table_name) !declared

let compile_query_unguarded ~optim ~debug qselect =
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
  let explain check =
    Sql_explain.verified schema_tables (declared_names ()) qselect check ~sqlcoq
  in
  let javascript =
    match Sql_check.check schema qSQLCoq with
    | Error msg -> Error (Unsupported_construct msg)
    | Ok () ->
    match Sql_query_to_js.sql_query_to_js schemaJS optim qSQLCoqJS with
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
  Ok { sqlcoq; debug; columns; javascript }

(* The typing pass reports some queries it cannot type with [Failure],
   and others with whatever [List.assoc] or [List.map2] raised; the
   marshalling's [failwith]s guard invariants the parser ensures. *)
let compile_query ~optim ~debug qselect =
  let explain msg =
    Error (Unsupported_query
             (Sql_explain.front_end schema_tables (declared_names ()) qselect msg))
  in
  try compile_query_unguarded ~optim ~debug qselect with
  | Failure msg -> explain (Some msg)
  | Not_found | Invalid_argument _ -> explain None

let insert_error =
  Unsupported_statement
    "Unsupported: INSERT. dbcert compiles CREATE TABLE statements and \
     queries only."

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

let compile_all ?(optim = false) ?(debug = false) sql =
  reset_schema ();
  declared := [];
  let acc = ref [] in
  let statement = function
    | Sql_ast.SQL_Create (t, (cols, _)) ->
        Hashtbl.add ToCoq.tables t cols;
        declared :=
          { table_name = t
          ; table_columns = List.map (fun (c, ty) -> (c, column_type_of_coltype ty)) cols }
          :: !declared;
        Ok ()
    | Sql_ast.SQL_Query qselect ->
        (match compile_query ~optim ~debug qselect with
         | Ok q -> acc := q :: !acc; Ok ()
         | Error e -> Error e)
    | Sql_ast.SQL_Insert _ -> Error insert_error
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
    | Sql_ast.SQL_Insert _ -> Error insert_error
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
