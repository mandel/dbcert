(************************************************************************************)
(**                                                                                 *)
(**                             The DBCert Library                                  *)
(**                                                                                 *)
(**            LRI, CNRS & Université Paris-Sud, Université Paris-Saclay            *)
(**                                                                                 *)
(**                        Copyright 2016-2019 : FormalData                         *)
(**                                                                                 *)
(************************************************************************************)

(** The compiler as a JavaScript module, built with js_of_ocaml.

    Loading [dbcert.js] defines:

    - [compileSQL(sql)], which compiles SQL text holding exactly one query,
      with the CREATE TABLE statements it is typed against, and returns
      [{ ok: <JavaScript source> }] or [{ error: <message> }];
    - [compile(sql)], the same, which returns
      [{ ok: { code, columns, tables } }] or [{ error: <message> }]:
      [columns] are the result's columns, in order, as
      [{ name, key, type }], where [key] is the property holding the
      column in the rows the compiled code returns and [type] is ["int"],
      ["text"] or ["bool"]; [tables] maps each table of the schema to its
      columns, [[{ name, type }]], in declaration order;
    - [declare(sql)], which parses SQL text without compiling it and
      returns [{ ok: { tables, queries } }] or [{ error: <message> }]: the
      tables its CREATE TABLE statements declare, as for [compile], and
      the number of queries;
    - [parse(sql)] and [prepare(sql, i, schema, params)], what the
      [DBCert] library runs on (src/lib/index.mts): [parse] describes the
      statements of SQL text and its [?] placeholders, and [prepare]
      compiles, or plans, its [i]-th statement against a schema, with
      values for the placeholders.  They accept INSERT, UPDATE and
      DELETE, which the other functions refuse (DECISIONS D47);
    - [runtime], the Q*cert JavaScript runtime the compiled code calls into.

    Under Node.js, or any CommonJS loader, they are properties of
    [module.exports].  Loaded with a plain script tag, they are properties
    of a single global object, [dbcert]: [dbcert.compileSQL].
    ([Js.export] alone would make each of them a global of its own there,
    [runtime] included.)

    This is unverified glue over {!Dbcert_lib.compile_sql}: it converts
    strings between JavaScript and OCaml and turns the result into an
    object.  [compileSQL] never throws: an OCaml exception escaping the
    compiler, including [Stack_overflow], becomes an [error]. *)

open Js_of_ocaml

(* Strings, between JavaScript (UTF-16) and OCaml (UTF-8).  These use
   the JavaScript engine's own UTF-8 codec.  Before 6.1.0, js_of_ocaml's
   conversions were each off by one at the edge of the surrogates: going
   in, U+10FC00 to U+10FFFF became two U+FFFD each; coming out, U+D7FF
   became U+FFFD (DECISIONS D49, D58).  A string with a lone surrogate is
   not Unicode text, and has no UTF-8 form: [to_utf8] gives [None] for
   it, and dbcert reports an error, where js_of_ocaml puts U+FFFD. *)
let encode : Js.js_string Js.t -> Js.js_string Js.t Js.opt =
  Js.Unsafe.js_expr
    "(function (s) { try { return unescape(encodeURIComponent(s)); } catch (e) { return null; } })"

let decode : Js.js_string Js.t -> Js.js_string Js.t Js.opt =
  Js.Unsafe.js_expr
    "(function (b) { try { return decodeURIComponent(escape(b)); } catch (e) { return null; } })"

let to_utf8 (s : Js.js_string Js.t) : string option =
  Option.map Js.to_bytestring (Js.Opt.to_option (encode s))

(* An OCaml string as JavaScript.  The strings dbcert makes are UTF-8;
   should one not be, js_of_ocaml's conversion replaces what is not. *)
let of_utf8 (s : string) : Js.js_string Js.t =
  Js.Opt.get (decode (Js.bytestring s)) (fun () -> Js.string s)

let not_unicode what = what ^ " is not well-formed Unicode: it has a lone surrogate"

let ok s = Js.Unsafe.obj [| ("ok", Js.Unsafe.inject (of_utf8 s)) |]
let error s = Js.Unsafe.obj [| ("error", Js.Unsafe.inject (of_utf8 s)) |]

let compile_sql (sql : Js.Unsafe.any) =
  if Js.typeof sql <> Js.string "string" then
    error "compileSQL: the argument must be a string"
  else
    match to_utf8 (Js.Unsafe.coerce sql) with
    | None -> error (not_unicode "compileSQL: the SQL")
    | Some sql ->
    match Dbcert_lib.compile_sql sql with
    | Ok js -> ok js
    | Error e -> error (Dbcert_lib.string_of_error e)
    | exception Stack_overflow ->
        error "compileSQL: the query is too deeply nested (stack overflow)"
    | exception e -> error ("compileSQL: " ^ Printexc.to_string e)

let js_string s = Js.Unsafe.inject (of_utf8 s)

let string_of_column_type = function
  | Dbcert_lib.Int -> "int"
  | Dbcert_lib.Text -> "text"
  | Dbcert_lib.Bool -> "bool"
  | Dbcert_lib.Float -> "float"

let js_column (c : Dbcert_lib.column) =
  Js.Unsafe.obj
    [| ("name", js_string c.name)
     ; ("key", js_string c.key)
     ; ("type", js_string (string_of_column_type c.column_type)) |]

let js_array l = Js.Unsafe.inject (Js.array (Array.of_list l))

let js_tables (tables : Dbcert_lib.table list) =
  Js.Unsafe.inject
    (Js.Unsafe.obj
       (Array.of_list
          (List.map
             (fun (t : Dbcert_lib.table) ->
               ( t.table_name
               , js_array
                   (List.map
                      (fun (n, ty) ->
                        Js.Unsafe.obj
                          [| ("name", js_string n)
                           ; ("type", js_string (string_of_column_type ty)) |])
                      t.table_columns) ))
             tables)))

let js_compiled (c : Dbcert_lib.compiled) =
  Js.Unsafe.obj
    [| ("code", js_string c.code)
     ; ("columns", js_array (List.map js_column c.result_columns))
     ; ("tables", js_tables c.tables) |]

let declare (sql : Js.Unsafe.any) =
  if Js.typeof sql <> Js.string "string" then
    error "declare: the argument must be a string"
  else
    match to_utf8 (Js.Unsafe.coerce sql) with
    | None -> error (not_unicode "declare: the SQL")
    | Some sql ->
    match Dbcert_lib.declarations sql with
    | Ok (tables, queries) ->
        Js.Unsafe.obj
          [| ("ok", Js.Unsafe.inject
                      (Js.Unsafe.obj
                         [| ("tables", js_tables tables)
                          ; ("queries", Js.Unsafe.inject queries) |])) |]
    | Error e -> error (Dbcert_lib.string_of_error e)
    | exception e -> error ("declare: " ^ Printexc.to_string e)

let compile (sql : Js.Unsafe.any) =
  if Js.typeof sql <> Js.string "string" then
    error "compile: the argument must be a string"
  else
    match to_utf8 (Js.Unsafe.coerce sql) with
    | None -> error (not_unicode "compile: the SQL")
    | Some sql ->
    match Dbcert_lib.compile sql with
    | Ok c -> Js.Unsafe.obj [| ("ok", Js.Unsafe.inject (js_compiled c)) |]
    | Error e -> error (Dbcert_lib.string_of_error e)
    | exception Stack_overflow ->
        error "compile: the query is too deeply nested (stack overflow)"
    | exception e -> error ("compile: " ^ Printexc.to_string e)

(* Values, between OCaml and JavaScript.  An integer comes from
   JavaScript as [{ int: "<decimal>" }], so that a bigint can be passed
   too, and goes back as a number: an OCaml integer has 32 bits in
   dbcert.js. *)
let js_value = function
  | Basics.VNull -> Js.Unsafe.inject Js.null
  | Basics.VInt i -> Js.Unsafe.inject (Js.number_of_float (float_of_int i))
  | Basics.VString s -> js_string s
  | Basics.VBool b -> Js.Unsafe.inject (Js.bool b)
  | Basics.VFloat f -> Js.Unsafe.inject (Js.number_of_float f)
  | Basics.VParam _ -> failwith "dbcertJS.js_value: unbound parameter"

exception Bad_argument of string

let bad fmt = Printf.ksprintf (fun s -> raise (Bad_argument s)) fmt

let get (o : Js.Unsafe.any) k : Js.Unsafe.any = Js.Unsafe.get o (Js.string k)
let is_undefined (v : Js.Unsafe.any) = Js.typeof v = Js.string "undefined"
let is_null (v : Js.Unsafe.any) =
  Js.to_bool (Js.Unsafe.fun_call (Js.Unsafe.js_expr "(function (v) { return v === null; })") [| v |])
let to_string what (v : Js.Unsafe.any) =
  if Js.typeof v <> Js.string "string" then bad "%s must be a string" what;
  match to_utf8 (Js.Unsafe.coerce v) with
  | Some s -> s
  | None -> raise (Bad_argument (not_unicode what))
let to_list what (v : Js.Unsafe.any) : Js.Unsafe.any list =
  if not (Js.to_bool (Js.Unsafe.fun_call (Js.Unsafe.js_expr "Array.isArray") [| v |])) then
    bad "%s must be an array" what;
  Array.to_list (Js.to_array (Js.Unsafe.coerce v))

let column_type_of_string what = function
  | "int" -> Dbcert_lib.Int
  | "text" -> Dbcert_lib.Text
  | "bool" -> Dbcert_lib.Bool
  | s -> bad "%s: unknown type %s" what s

let js_columns what v =
  List.map
    (fun c ->
      let name = to_string (what ^ ": a column's name") (get c "name") in
      (name, column_type_of_string what (to_string (what ^ ": a column's type") (get c "type"))))
    (to_list what v)

let js_schema (v : Js.Unsafe.any) : Dbcert_lib.table list =
  if Js.typeof v <> Js.string "object" || is_null v then bad "the schema must be an object";
  let keys = Js.to_array (Js.object_keys (Js.Unsafe.coerce v)) in
  Array.to_list
    (Array.map
       (fun k ->
         let t = to_string "a table's name" (Js.Unsafe.inject k) in
         { Dbcert_lib.table_name = t; table_columns = js_columns ("table " ^ t) (get v t) })
       keys)

let js_parameter i (v : Js.Unsafe.any) : Dbcert_lib.parameter =
  let what = "parameter " ^ string_of_int (i + 1) in
  if is_null v then Dbcert_lib.Value Basics.VNull
  else if Js.typeof v <> Js.string "object" then
    bad "%s must be null, or an object with int, text, bool or table" what
  else if not (is_undefined (get v "int")) then
    (match int_of_string_opt (to_string what (get v "int")) with
     | Some n -> Dbcert_lib.Value (Basics.VInt n)
     | None -> bad "%s is beyond the integers of dbcert.js, %d to %d" what min_int max_int)
  else if not (is_undefined (get v "text")) then
    Dbcert_lib.Value (Basics.VString (to_string what (get v "text")))
  else if not (is_undefined (get v "bool")) then
    Dbcert_lib.Value (Basics.VBool (Js.to_bool (Js.Unsafe.coerce (get v "bool"))))
  else if not (is_undefined (get v "table")) then
    Dbcert_lib.Table (js_columns what (get v "table"))
  else bad "%s must be null, or an object with int, text, bool or table" what

let js_statement = function
  | Dbcert_lib.Create t ->
      Js.Unsafe.obj [| ("kind", js_string "create"); ("table", js_string t.table_name)
                     ; ("columns", Js.Unsafe.get (js_tables [ t ]) (Js.string t.table_name)) |]
  | Dbcert_lib.Query -> Js.Unsafe.obj [| ("kind", js_string "query") |]
  | Dbcert_lib.Insert t -> Js.Unsafe.obj [| ("kind", js_string "insert"); ("table", js_string t) |]
  | Dbcert_lib.Update t -> Js.Unsafe.obj [| ("kind", js_string "update"); ("table", js_string t) |]
  | Dbcert_lib.Delete t -> Js.Unsafe.obj [| ("kind", js_string "delete"); ("table", js_string t) |]

let js_placeholder (p : Dbcert_lib.placeholder) =
  Js.Unsafe.obj [| ("table", Js.Unsafe.inject (Js.bool p.table_param))
                 ; ("line", Js.Unsafe.inject p.line); ("column", Js.Unsafe.inject p.column) |]

let parse (sql : Js.Unsafe.any) =
  match Dbcert_lib.parse (to_string "parse: the SQL" sql) with
  | Ok (statements, placeholders) ->
      Js.Unsafe.obj
        [| ("ok", Js.Unsafe.inject
                    (Js.Unsafe.obj
                       [| ("statements", js_array (List.map js_statement statements))
                        ; ("params", js_array (List.map js_placeholder placeholders)) |])) |]
  | Error e -> error (Dbcert_lib.string_of_error e)
  | exception Bad_argument s -> error ("parse: " ^ s)
  | exception Stack_overflow -> error "parse: the text is too deeply nested (stack overflow)"
  | exception e -> error ("parse: " ^ Printexc.to_string e)

let pairs l = js_array (List.map (fun (a, b) -> js_array [ js_string a; b ]) l)

let js_prepared ((p : Dbcert_lib.prepared), param_tables) =
  let fields =
    match p with
    | Dbcert_lib.Run_query c -> [ ("kind", js_string "query"); ("query", Js.Unsafe.inject (js_compiled c)) ]
    | Dbcert_lib.Insert_rows (t, rows) ->
        [ ("kind", js_string "rows"); ("table", js_string t)
        ; ("rows", js_array (List.map (fun r -> js_array (List.map js_value r)) rows)) ]
    | Dbcert_lib.Insert_query (t, targets, c) ->
        [ ("kind", js_string "insert"); ("table", js_string t)
        ; ("targets", js_array (List.map js_string targets))
        ; ("query", Js.Unsafe.inject (js_compiled c)) ]
    | Dbcert_lib.Change ch ->
        [ ("kind", js_string (if ch.delete then "delete" else "update")); ("table", js_string ch.table)
        ; ("place", js_string ch.place)
        ; ("fixed", pairs (List.map (fun (c, v) -> (c, js_value v)) ch.fixed))
        ; ("computed", pairs (List.map (fun (c, k) -> (c, js_string k)) ch.computed))
        ; ("query", match ch.query with
                    | Some c -> Js.Unsafe.inject (js_compiled c)
                    | None -> Js.Unsafe.inject Js.null) ]
  in
  let params =
    Js.Unsafe.obj
      (Array.of_list (List.map (fun (i, n) -> (string_of_int i, js_string n)) param_tables))
  in
  Js.Unsafe.obj (Array.of_list (fields @ [ ("paramTables", Js.Unsafe.inject params) ]))

let prepare (sql : Js.Unsafe.any) (index : Js.Unsafe.any) (schema : Js.Unsafe.any)
    (params : Js.Unsafe.any) =
  match
    let sql = to_string "prepare: the SQL" sql in
    if Js.typeof index <> Js.string "number" then bad "the statement must be a number";
    let index = int_of_float (Js.float_of_number (Js.Unsafe.coerce index)) in
    let schema = js_schema schema in
    let params = Array.of_list (List.mapi js_parameter (to_list "the parameters" params)) in
    Dbcert_lib.prepare sql index schema params
  with
  | Ok r -> Js.Unsafe.obj [| ("ok", Js.Unsafe.inject (js_prepared r)) |]
  | Error e -> error (Dbcert_lib.string_of_error e)
  | exception Bad_argument s -> error ("prepare: " ^ s)
  | exception Stack_overflow -> error "prepare: the query is too deeply nested (stack overflow)"
  | exception e -> error ("prepare: " ^ Printexc.to_string e)

let commonjs : bool =
  Js.to_bool
    (Js.Unsafe.js_expr
       "typeof module === 'object' && module !== null \
        && typeof module.exports === 'object'")

(* js_of_ocaml's runtime, when it starts, sets two globals of its own:
   [jsoo_create_file], an API for creating pseudo-files, and the list of
   files to create at start-up, [caml_fs_tmp] (js_of_ocaml 5) or
   [jsoo_fs_tmp] (js_of_ocaml 6).  Its file-system initialisation reads
   them once and nothing reads them afterwards; the compiler does no I/O.
   They are removed, so that loading dbcert.js leaves only [dbcert] in a
   browser, and nothing under CommonJS (DECISIONS D43, D53). *)
let () =
  List.iter
    (fun g -> Js.Unsafe.delete Js.Unsafe.global (Js.string g))
    [ "jsoo_create_file"; "caml_fs_tmp"; "jsoo_fs_tmp" ]

let () =
  let compile_sql = Js.Unsafe.inject (Js.wrap_callback compile_sql) in
  let compile = Js.Unsafe.inject (Js.wrap_callback compile) in
  let declare = Js.Unsafe.inject (Js.wrap_callback declare) in
  let parse = Js.Unsafe.inject (Js.wrap_callback parse) in
  let prepare = Js.Unsafe.inject (Js.wrap_callback prepare) in
  let runtime = Js.Unsafe.inject (Js.string Dbcert_lib.runtime) in
  (* setOptim(true) makes every later compilation run Q*cert's optimisers
     (Dbcert_lib.default_optim), outside the soundness theorem: for the
     tests and benchmarks that measure them, not for users. *)
  let set_optim =
    Js.Unsafe.inject (Js.wrap_callback (fun (b : bool Js.t) ->
        Dbcert_lib.default_optim := Js.to_bool b)) in
  if commonjs then begin
    Js.export "setOptim" set_optim;
    Js.export "compileSQL" compile_sql;
    Js.export "compile" compile;
    Js.export "declare" declare;
    Js.export "parse" parse;
    Js.export "prepare" prepare;
    Js.export "runtime" runtime
  end else
    Js.Unsafe.set Js.Unsafe.global "dbcert"
      (Js.Unsafe.obj
         [| ("compileSQL", compile_sql); ("compile", compile); ("declare", declare)
          ; ("parse", parse); ("prepare", prepare); ("runtime", runtime)
          ; ("setOptim", set_optim) |])
