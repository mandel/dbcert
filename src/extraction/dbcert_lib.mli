(************************************************************************************)
(**                                                                                 *)
(**                             The DBCert Library                                  *)
(**                                                                                 *)
(**            LRI, CNRS & Université Paris-Sud, Université Paris-Saclay            *)
(**                                                                                 *)
(**                        Copyright 2016-2019 : FormalData                         *)
(**                                                                                 *)
(************************************************************************************)

(** DBCert as a library: SQL text in, JavaScript source out.

    The functions in this module perform no I/O.  They do not open files,
    do not call [Unix], do not spawn processes and do not write to stdout,
    so they can be linked into a [js_of_ocaml] build.  The command line
    interface in [dbcert.ml] is a thin wrapper over them.

    The verified part of the pipeline is
    [Sql_query_to_js.sql_query_to_js], extracted from
    [theories/ToEJson.v].  Everything this module adds around it — the
    parser, the typing pass [ToCoq], the check in [sql_check.ml] that
    rejects what the verified semantics leaves undefined, the explanations
    of [sql_explain.ml], the marshalling
    in [sql_compiler.ml] and the error reporting below — is unverified
    glue. *)

(** {1 Errors} *)

(** Why a piece of SQL did not compile.  Every message names the construct
    at fault in the SQL as written, and the position for an error of the
    lexer or the parser; {!Sql_explain} writes them.  The last six
    constructors mirror the [result] type of [ToEJson.v] one for one. *)
type error =
  | Lexing_error of string
      (** the lexer rejected the input; the message gives the position *)
  | Syntax_error of { offset : int; message : string }
      (** the parser rejected the token at this byte offset *)
  | Incomplete_statement of string
      (** the text ends inside a statement: its [;] is missing *)
  | Unsupported_statement of string
      (** a statement that is neither CREATE TABLE nor a query, or a table
          {!declarations} finds declared twice *)
  | Unsupported_query of string
      (** the typing pass rejected the query: an unknown table or column,
          or a construct it does not handle *)
  | Unsupported_construct of string
      (** the query uses an operator on argument types the verified
          translation leaves undefined (it would be UNKNOWN or NULL), and
          {!Sql_check} rejected it, with an explanation naming it *)
  | No_query
      (** {!compile_sql} was given SQL text containing no query *)
  | Multiple_queries of int
      (** {!compile_sql} was given SQL text containing several queries *)
  | Not_weak_well_formed_sqlcoq of string
  | Not_translatable_sqlalg of { explanation : string; sqlalg : string }
  | Not_well_formed_sqlalg of { explanation : string; sqlalg : string }
  | Not_more_well_formed_sqlalg of { explanation : string; sqlalg : string }
      (** one of the checks of the verified compiler refused the query:
          [explanation] says why in terms of the query, and [sqlalg] is
          the refused query in the SQL algebra *)
  | Compilation_imp_js_failed
  | Compilation_nra_js_failed

(** The message for an error, in one paragraph. *)
val string_of_error : error -> string

(** {1 Compiling} *)

(** The intermediate forms a query goes through, kept only when
    [compile_all] is called with [~debug:true]. *)
type debug =
  { sqlalg : string            (** the SQLAlg query *)
  ; nraenv : string            (** its translation to NRAe *)
  ; nraenv_optimized : string  (** the optimised NRAe query *)
  }

(** The type of a column. *)
type column_type =
  | Int     (** [int], [integer] *)
  | Text    (** [text], [varchar(n)] *)
  | Bool    (** [bool], [boolean] *)
  | Float   (** never produced: the SQL front end has no float type *)

(** A column of a query's result. *)
type column =
  { key : string
      (** the property holding it in the rows the compiled code returns:
          [a], or [t.a] for a column qualified by a table or by an alias
          the front end invents ([_c0.a] for [SELECT *]) *)
  ; name : string
      (** its name as the query gives it: the [AS] name; else the column's
          own name, [a] for [t.a]; else the expression's SQL text,
          [a + b] or [count( * )] *)
  ; column_type : column_type
  }

(** What compiling one query produced. *)
type query_result =
  { sqlcoq : string                        (** the SQLCoq query *)
  ; debug : debug option
  ; columns : column list
      (** the result's columns, in order, as the typing pass computes
          them ([ToCoq.sql_sort]) *)
  ; javascript : (string, error) result    (** the generated JavaScript *)
  }

(** A table, as a CREATE TABLE statement declares it. *)
type table = { table_name : string; table_columns : (string * column_type) list }

(** [compile_all sql] compiles every query in [sql].  CREATE TABLE
    statements declare the schema the queries that follow are typed
    against, exactly as in a file passed to the command line interface.

    The outer result is an error when the input could not be read at all
    (a lexing or syntax error, or text that ends inside a statement), for
    an INSERT, and when the typing pass cannot type a query.  A query that
    the typing pass types but that does not compile appears in the list
    with its own error.

    [optim] runs Q*cert's optimisers between NRAe and Imp.  It defaults to
    [false], which is the setting the soundness theorem of [ToEJson.v]
    covers. *)
val compile_all :
  ?optim:bool -> ?debug:bool -> string -> (query_result list, error) result

(** A query compiled with everything a caller needs to run it. *)
type compiled =
  { code : string                 (** the generated JavaScript *)
  ; result_columns : column list  (** its result's columns *)
  ; tables : table list           (** the schema, in declaration order *)
  }

(** [compile sql] is {!compile_sql}, also returning the result's columns
    and the schema the query was typed against. *)
val compile : ?optim:bool -> string -> (compiled, error) result

(** [declarations sql] parses [sql] without compiling it, and returns the
    tables its CREATE TABLE statements declare, in order, and how many
    queries it holds.  Errors are those of {!compile_all} for text that
    cannot be read, and {!Unsupported_statement} for an INSERT or for a
    table declared twice. *)
val declarations : string -> (table list * int, error) result

(** [compile_sql sql] is [compile_all] for SQL text holding exactly one
    query, returning the JavaScript for it.  Preceding CREATE TABLE
    statements are allowed and expected: they carry the schema.  Text with
    no query gives {!No_query}, text with several gives
    {!Multiple_queries}. *)
val compile_sql : ?optim:bool -> string -> (string, error) result

(** {1 Assembling a runnable module} *)

(** The Q*cert JavaScript runtime, which the generated code calls into.
    This is the string the [-link] option of the command line interface
    prepends. *)
val runtime : string

(** The line that turns a compiled query into a CommonJS module, as
    [src/dbcertRun.js] expects it. *)
val module_exports : string

(** The line that turns a compiled query, preceded by {!runtime}, into an ES
    module instead: [export { query };].  This is the precompiled form, for
    pages whose Content-Security-Policy forbids evaluating code at run
    time, which [runtime/loader.mjs] needs. *)
val esm_exports : string
