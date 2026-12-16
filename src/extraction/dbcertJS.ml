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

let commonjs : bool =
  Js.to_bool
    (Js.Unsafe.js_expr
       "typeof module === 'object' && module !== null \
        && typeof module.exports === 'object'")

let () =
  let compile = Js.Unsafe.inject (Js.wrap_callback compile_sql) in
  let runtime = Js.Unsafe.inject (Js.string Dbcert_lib.runtime) in
  if commonjs then begin
    Js.export "compileSQL" compile;
    Js.export "runtime" runtime
  end else
    Js.Unsafe.set Js.Unsafe.global "dbcert"
      (Js.Unsafe.obj [| ("compileSQL", compile); ("runtime", runtime) |])
