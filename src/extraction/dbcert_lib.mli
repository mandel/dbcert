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
      (** a statement that is neither CREATE TABLE nor a query, a query
          with a parameter, or a table declared twice; INSERT, UPDATE
          and DELETE are only for {!prepare} *)
  | Unsupported_query of string
      (** the typing pass rejected the query: an unknown table or column,
          or a construct it does not handle *)
  | Unsupported_construct of string
      (** the query uses an operator on argument types the verified
          translation leaves undefined (it would be UNKNOWN or NULL), and
          {!Sql_check} rejected it, with an explanation naming it *)
  | Invalid_statement of string
      (** {!prepare}: an INSERT, UPDATE or DELETE that does not fit its
          table (an unknown column, a value of the wrong type, ...), or a
          table parameter with a column SQL cannot name *)
  | No_query
      (** {!compile_sql} was given SQL text containing no query *)
  | Multiple_queries of int
      (** {!compile_sql} was given SQL text containing several queries *)
  | Type_check_refused
      (** the type check refused the optimization, in {!Strict} mode *)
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

(** What to do with a query whose optimization the type check refuses:
    compile it without optimization, or give {!Type_check_refused}. *)
type check_mode = Fallback | Strict

(** The type check of a query's plan. *)
type type_check =
  { accepted : bool  (** whether the query is optimized *)
  ; plan : string    (** the plan checked, in NRAe *)
  ; constant_types : (string * string) list
      (** the type of each table of the query *)
  ; explanation : string option
      (** for a refused query, with [~explain:true]: the operator at fault and
          its types, on several lines ([Annot.explain]) *)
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
  ; type_check : type_check option
      (** [None] without [check], and for a query refused before the type
          check *)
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
    covers.

    [check] runs the optimisers too, but only on a plan that a verified type
    checker accepts: [sql_query_to_imp_checked_is_sound], in
    [ToEJsonChecked.v], covers it.  [optim] is then ignored.  [explain] says
    why the checker refuses a query; it changes nothing else.

    [join_order], which needs [optim] or [check] and is ignored without
    them, translates the query with the joins of its FROM lists reordered
    ([ToEJsonJoinOrder.v]); with [check],
    [sql_query_to_imp_checked_ordered_is_sound] covers it.

    [table_sizes], used with [join_order] only, gives statistics: an entry
    ["table"] is the number of rows of a table, an entry ["table.column"] the
    number of distinct values of a column.  The order of the joins, and the
    order of the conditions of a WHERE clause, are then the ones that a cost
    model proposes ([JoinPlan.v]) from these statistics and from the PRIMARY
    KEY and FOREIGN KEY declarations of the CREATE TABLE statements, instead
    of the order of the rules of [JoinOrder.v] and the conditions as written.
    The same theorem covers it: it holds for every order. *)
val compile_all :
  ?optim:bool -> ?check:check_mode -> ?join_order:bool ->
  ?table_sizes:(string * int) list -> ?explain:bool ->
  ?debug:bool -> string ->
  (query_result list, error) result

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

(** {1 Statements, one at a time}

    What the JavaScript library runs: SQL text is parsed once, with its
    [?] placeholders, and then each of its statements is prepared in turn,
    against the schema as it is by then and with the values of the
    placeholders.  INSERT, UPDATE and DELETE are accepted here, and only
    here (DECISIONS D47). *)

(** A statement of the text, as {!parse} describes it. *)
type statement =
  | Create of table
  | Query
  | Insert of string  (** the table *)
  | Update of string
  | Delete of string

(** A [?] placeholder, where it is, and whether it stands for a table
    ([from ?], [table ?]) rather than a value. *)
type placeholder = { table_param : bool; line : int; column : int }

(** [parse sql] reads [sql] without compiling it: its statements, in
    order, and its placeholders, in the order of the text, numbered from
    0 across all its statements.  Errors are those of {!compile_all} for
    text that cannot be read, and a table declared twice. *)
val parse : string -> (statement list * placeholder list, error) result

(** What a placeholder is bound to: a value ([VNull], [VInt], [VString]
    or [VBool]), or, for a table placeholder, the columns of the rows
    given for it. *)
type parameter = Value of Basics.value | Table of (string * column_type) list

(** What an UPDATE or a DELETE does. *)
type change =
  { table : string
  ; place : string
      (** a column added to [table] for [query], holding each row's
          place in the table, from 0 *)
  ; delete : bool
  ; fixed : (string * Basics.value) list
      (** UPDATE: the columns set to a literal or a parameter *)
  ; computed : (string * string) list
      (** UPDATE: the columns set to anything else, each with the result
          column of [query] that holds its new value *)
  ; query : compiled option
      (** the query, compiled by the verified compiler, whose rows are the
          rows to change: [place], then the computed values.  [None] when
          every row changes and nothing is computed *)
  }

(** A statement, ready to run. *)
type prepared =
  | Run_query of compiled
  | Insert_rows of string * Basics.value list list
      (** INSERT ... VALUES: whole rows for the table, in the order of its
          columns, NULL for those the statement does not name *)
  | Insert_query of string * string list * compiled
      (** INSERT ... SELECT: the i-th result column of the query goes to
          the i-th of these columns of the table, the others are NULL *)
  | Change of change

(** [prepare sql i schema params] prepares the [i]-th statement of [sql]
    (from 0, not a CREATE TABLE), typed against [schema], with [params.(n)]
    for the [n]-th placeholder of the text.  The kinds of [params] must
    match those of the placeholders.  A table parameter is declared for
    the statement under a name of its own, [dbcert_param_<n+1>]; the
    second component maps each such [n] to its name, and the compiled
    query's [tables] include it.  INSERT, UPDATE and DELETE are
    unverified (DECISIONS D46): their queries are compiled by the verified
    compiler, but applying their result is the caller's. *)
val prepare :
  string -> int -> table list -> parameter array ->
  (prepared * (int * string) list, error) result
