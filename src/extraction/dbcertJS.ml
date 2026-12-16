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

let ok s = Js.Unsafe.obj [| ("ok", Js.Unsafe.inject (Js.string s)) |]
let error s = Js.Unsafe.obj [| ("error", Js.Unsafe.inject (Js.string s)) |]

let compile_sql (sql : Js.Unsafe.any) =
  if Js.typeof sql <> Js.string "string" then
    error "compileSQL: the argument must be a string"
  else
    match Dbcert_lib.compile_sql (Js.to_string (Js.Unsafe.coerce sql)) with
    | Ok js -> ok js
    | Error e -> error (Dbcert_lib.string_of_error e)
    | exception Stack_overflow ->
        error "compileSQL: the query is too deeply nested (stack overflow)"
    | exception e -> error ("compileSQL: " ^ Printexc.to_string e)

let js_string s = Js.Unsafe.inject (Js.string s)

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
    match Dbcert_lib.declarations (Js.to_string (Js.Unsafe.coerce sql)) with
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
    match Dbcert_lib.compile (Js.to_string (Js.Unsafe.coerce sql)) with
    | Ok c -> Js.Unsafe.obj [| ("ok", Js.Unsafe.inject (js_compiled c)) |]
    | Error e -> error (Dbcert_lib.string_of_error e)
    | exception Stack_overflow ->
        error "compile: the query is too deeply nested (stack overflow)"
    | exception e -> error ("compile: " ^ Printexc.to_string e)

let commonjs : bool =
  Js.to_bool
    (Js.Unsafe.js_expr
       "typeof module === 'object' && module !== null \
        && typeof module.exports === 'object'")

(* js_of_ocaml's runtime, when it starts, sets two globals of its own:
   [jsoo_create_file], an API for creating pseudo-files, and
   [caml_fs_tmp], the list of files to create at start-up.  Its
   file-system initialisation reads them once and nothing reads them
   afterwards; the compiler does no I/O.  They are removed, so that
   loading dbcert.js leaves only [dbcert] in a browser, and nothing under
   CommonJS (DECISIONS D43). *)
let () =
  Js.Unsafe.delete Js.Unsafe.global (Js.string "jsoo_create_file");
  Js.Unsafe.delete Js.Unsafe.global (Js.string "caml_fs_tmp")

let () =
  let compile_sql = Js.Unsafe.inject (Js.wrap_callback compile_sql) in
  let compile = Js.Unsafe.inject (Js.wrap_callback compile) in
  let declare = Js.Unsafe.inject (Js.wrap_callback declare) in
  let runtime = Js.Unsafe.inject (Js.string Dbcert_lib.runtime) in
  if commonjs then begin
    Js.export "compileSQL" compile_sql;
    Js.export "compile" compile;
    Js.export "declare" declare;
    Js.export "runtime" runtime
  end else
    Js.Unsafe.set Js.Unsafe.global "dbcert"
      (Js.Unsafe.obj
         [| ("compileSQL", compile_sql); ("compile", compile); ("declare", declare)
          ; ("runtime", runtime) |])
