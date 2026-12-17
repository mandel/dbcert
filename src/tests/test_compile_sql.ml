(************************************************************************************)
(**                                                                                 *)
(**                             The DBCert Library                                  *)
(**                                                                                 *)
(**            LRI, CNRS & Université Paris-Sud, Université Paris-Saclay            *)
(**                                                                                 *)
(**                        Copyright 2016-2019 : FormalData                         *)
(**                                                                                 *)
(************************************************************************************)

(** Unit tests for {!Dbcert_lib}.

    Every query of the test corpus is compiled through [compile_all] and
    the generated JavaScript is compared with the golden file the command
    line interface produced for it, so that the library and the command
    line interface are held to the same output.

    Run from the src/ directory:  ./test_compile_sql  *)

let read_file file =
  let chan = open_in_bin file in
  let len = in_channel_length chan in
  let content = really_input_string chan len in
  close_in chan;
  content

(* The command line interface names the file of query [index] after the
   input, with the index appended from the second query on. *)
let golden_name case index =
  let postfix = if index > 0 then "_" ^ (string_of_int index) else "" in
  "tests/golden/" ^ case ^ postfix ^ ".js"

let failures = ref 0
let checks = ref 0

let fail fmt = Printf.ksprintf (fun s -> incr failures; print_string ("FAIL " ^ s ^ "\n")) fmt
let ok fmt = Printf.ksprintf (fun s -> incr checks; print_string ("ok   " ^ s ^ "\n")) fmt

(* A query that is expected not to compile, and the error expected for it.
   The last four are the ones tests/unit.sql documents as unsupported.
   The first four compiled until Sql_check, and returned no row whatever
   the data: the front end names the columns of TABLE t and SELECT * on
   the two sides of IN and of a set operation differently (DECISIONS
   D41). *)
let expected_errors =
  [ "unit", 44, "unsupported construct" (* (a,b,c) IN (TABLE t) *)
  ; "unit", 45, "unsupported construct" (* SELECT * ... UNION TABLE t *)
  ; "unit", 46, "unsupported construct" (* SELECT * ... INTERSECT TABLE t *)
  ; "unit", 47, "unsupported construct" (* SELECT * ... EXCEPT TABLE t *)
  ; "unit", 51, "not translatable"   (* GROUP BY on an expression *)
  ; "unit", 52, "not translatable"   (* GROUP BY on an expression *)
  ; "unit", 53, "not translatable"   (* GROUP BY on an expression *)
  ; "unit", 55, "ill formed (case 1)" (* IN with the same alias on both sides *)
  ]

let describe_error = function
  | Dbcert_lib.Not_translatable_sqlalg _ -> "not translatable"
  | Dbcert_lib.Not_well_formed_sqlalg _ -> "ill formed (case 1)"
  | Dbcert_lib.Not_more_well_formed_sqlalg _ -> "ill formed (case 2)"
  | Dbcert_lib.Not_weak_well_formed_sqlcoq _ -> "weak ill formed"
  | Dbcert_lib.Unsupported_construct _ -> "unsupported construct"
  | e -> Dbcert_lib.string_of_error e

let check_case (case, sql_file) =
  let sql = read_file sql_file in
  match Dbcert_lib.compile_all sql with
  | Error e ->
      fail "%s: %s" case (Dbcert_lib.string_of_error e)
  | Ok queries ->
      List.iteri
        (fun index q ->
          match q.Dbcert_lib.javascript with
          | Ok js ->
              let file = golden_name case index in
              let expected = read_file file in
              let actual = js ^ Dbcert_lib.module_exports in
              if actual = expected then ok "%s query %d" case index
              else
                fail "%s query %d: %d bytes, golden %s has %d"
                  case index (String.length actual) file
                  (String.length expected)
          | Error e ->
              let got = describe_error e in
              let expected =
                try
                  let (_, _, msg) =
                    List.find (fun (c, i, _) -> c = case && i = index)
                      expected_errors
                  in Some msg
                with Not_found -> None
              in
              begin match expected with
              | Some msg when msg = got -> ok "%s query %d rejected (%s)" case index got
              | Some msg ->
                  fail "%s query %d: expected %s, got %s" case index msg got
              | None -> fail "%s query %d unexpectedly rejected: %s" case index got
              end)
        queries

(* compile_sql accepts exactly one query, with its CREATE TABLEs. *)
let check_compile_sql () =
  let one = "create table employees (name text, age int);\n\
             select name from employees;" in
  begin match Dbcert_lib.compile_sql one with
  | Ok js ->
      let expected = read_file (golden_name "simple_org1" 0) in
      if js ^ Dbcert_lib.module_exports = expected
      then ok "compile_sql on a single query"
      else fail "compile_sql output differs from simple_org1"
  | Error e -> fail "compile_sql: %s" (Dbcert_lib.string_of_error e)
  end;
  begin match Dbcert_lib.compile_sql "create table t (a int);" with
  | Error Dbcert_lib.No_query -> ok "compile_sql rejects text with no query"
  | Ok _ -> fail "compile_sql accepted text with no query"
  | Error e -> fail "compile_sql: expected No_query, got %s"
                 (Dbcert_lib.string_of_error e)
  end;
  let two = "create table t (a int);\nselect a from t;\nselect a from t;" in
  begin match Dbcert_lib.compile_sql two with
  | Error (Dbcert_lib.Multiple_queries 2) -> ok "compile_sql rejects two queries"
  | Ok _ -> fail "compile_sql accepted two queries"
  | Error e -> fail "compile_sql: expected Multiple_queries, got %s"
                 (Dbcert_lib.string_of_error e)
  end;
  begin match Dbcert_lib.compile_sql "select from where" with
  | Error (Dbcert_lib.Syntax_error _) -> ok "compile_sql reports a syntax error"
  | Ok _ -> fail "compile_sql accepted malformed SQL"
  | Error e -> fail "compile_sql: expected Syntax_error, got %s"
                 (Dbcert_lib.string_of_error e)
  end

(* Compiling twice in a row must give the same answer: the schema the
   front end keeps in a global table has to be reset between calls. *)
let check_repeatable () =
  let a = "create table t (a int, b int);\nselect a from t;" in
  let b = "create table t (a int);\nselect a from t;" in
  match Dbcert_lib.compile_sql a, Dbcert_lib.compile_sql b,
        Dbcert_lib.compile_sql a with
  | Ok x, Ok _, Ok y when x = y -> ok "compile_sql is repeatable"
  | Ok _, Ok _, Ok _ -> fail "compile_sql depends on previous calls"
  | _ -> fail "compile_sql failed while checking repeatability"

(* [nat] and [Z] extract to OCaml's native [int] (see DECISIONS.md D2),
   and the lexer turns an integer literal into one with [int_of_string].
   The range therefore follows the host: 2^62-1 natively, 2^30-1 under
   js_of_ocaml, so Phase 2 has to run this check again on that build.
   What must hold on every build is that a literal too large to
   represent is refused rather than silently wrapped. *)
let check_integer_literals () =
  let query literal =
    Dbcert_lib.compile_sql
      ("create table t (a int);\nselect a from t where a = " ^ literal ^ ";")
  in
  begin match query (string_of_int max_int) with
  | Ok _ -> ok "an integer literal at max_int compiles"
  | Error e -> fail "max_int literal: %s" (Dbcert_lib.string_of_error e)
  end;
  (* One decimal digit more than max_int overflows on any host. *)
  begin match query (string_of_int max_int ^ "0") with
  | Error _ -> ok "an integer literal beyond max_int is refused"
  | Ok _ -> fail "an integer literal beyond max_int was silently accepted"
  end

(* Sql_explain runs only on a query that was refused, and must then name
   a cause that is really there.  It must find nothing to blame, at any
   stage, in a query that compiles. *)
let check_explain_quiet_sql ?(must_compile = false) case sql =
  let tables = Hashtbl.create 8 and names = ref [] in
  let buf = Lexing.from_string (sql ^ "\n") in
  let rec parse acc =
    match Sql_parser.line Sql_lexer.token buf with
    | Sql_ast.SQL_Create (t, (cols, _)) ->
        Hashtbl.replace tables t cols; names := !names @ [ t ]; parse acc
    | Sql_ast.SQL_Query q -> parse (q :: acc)
    | Sql_ast.SQL_Insert _ | Sql_ast.SQL_Update _ | Sql_ast.SQL_Delete _ -> parse acc
    | exception Sql_lexer.Eof -> List.rev acc
  in
  let queries = parse [] in
  match Dbcert_lib.compile_all sql with
  | Error _ -> ()
  | Ok results ->
      List.iteri
        (fun index (q, r) ->
          match r.Dbcert_lib.javascript with
          | Error e ->
              if must_compile then
                fail "%s query %d does not compile: %s" case index
                  (Dbcert_lib.string_of_error e)
          | Ok _ ->
              let blamed =
                List.find_map
                  (fun stage ->
                    Sql_explain.query stage (Hashtbl.find_opt tables) !names q)
                  Sql_explain.[ Front_end; Verified Weak_well_formed;
                                Verified Translatable; Verified Well_formed;
                                Verified More_well_formed ]
              in
              match blamed with
              | None -> ok "%s query %d compiles, and nothing in it is blamed" case index
              | Some m -> fail "%s query %d compiles, but Sql_explain blames: %s" case index m)
        (List.combine queries results)

let check_explain_quiet (case, sql_file) =
  check_explain_quiet_sql case (read_file sql_file)

(* Queries close to the ones Sql_explain explains, that compile. *)
let check_explain_quiet_shapes () =
  check_explain_quiet_sql ~must_compile:true "shapes"
    "create table t (a int, b text, c int);\n\
     create table u (a int, d int);\n\
     select a from (select a as a from t) x;\n\
     select x.a from (select * from t) x;\n\
     select y from (select a from t) as x(y);\n\
     select s.a from t s;\n\
     select t1.a from t t1, t t2;\n\
     select t.a from t, u;\n\
     select a + 1 as x from t group by a;\n\
     select a + c as x from t group by a, c;\n\
     select a as x, count(*) as n from t group by x;\n\
     select a, count(*) as n from t group by a having count(*) > 1;\n\
     select a from t group by a, b having sum(c) > 0;\n\
     select sum(a) + 1 as x from t;\n\
     select a from t where a in (select a from u where u.d = t.c);\n\
     select a from t where exists (select * from t s where s.a = t.a);\n\
     select a from t where exists (select a from t where a = 1);\n\
     select x, count(*) as n from (select a + 1 as x from t) s group by x;\n\
     select a as x, b as y from t;\n"

(* Statements one at a time, as the JavaScript library runs them: [parse]
   numbers the placeholders across the text, and [prepare] binds them and
   plans INSERT, UPDATE and DELETE (DECISIONS D47). *)
let check_prepare () =
  let open Dbcert_lib in
  let schema = [ { table_name = "t"; table_columns = [ ("a", Int); ("s", Text) ] } ] in
  let sql =
    "create table u (b int);\n\
     select a from t where a > ? and s = ?;\n\
     insert into t (s) values (?), ('x');\n\
     update t set a = a + 1, s = null where a in (select b from ?);\n\
     delete from t;\n"
  in
  let params =
    [| Value (Basics.VInt 1); Value (Basics.VString "it's"); Value (Basics.VString "p")
     ; Table [ ("b", Int) ] |]
  in
  (match parse sql with
   | Ok ([ Create _; Query; Insert "t"; Update "t"; Delete "t" ], ps)
     when List.map (fun p -> (p.table_param, p.line, p.column)) ps
          = [ (false, 2, 27); (false, 2, 37); (false, 3, 27); (true, 4, 60) ] ->
       ok "parse describes the statements and numbers the placeholders"
   | Ok (_, ps) ->
       fail "parse: unexpected description, placeholders %s"
         (String.concat " " (List.map (fun p -> Printf.sprintf "(%b,%d,%d)" p.table_param p.line p.column) ps))
   | Error e -> fail "parse: %s" (string_of_error e));
  let prepared i =
    match prepare sql i schema params with
    | Ok (p, _) -> Some p
    | Error e -> fail "prepare %d: %s" i (string_of_error e); None
  in
  (match prepared 1 with
   | Some (Run_query c) when c.result_columns <> [] -> ok "prepare binds the values of a query"
   | _ -> fail "prepare 1");
  (match prepared 2 with
   | Some (Insert_rows ("t", [ [ Basics.VNull; Basics.VString "p" ]; [ Basics.VNull; Basics.VString "x" ] ])) ->
       ok "prepare gives INSERT ... VALUES as whole rows, NULL where not named"
   | _ -> fail "prepare 2");
  (match prepare sql 3 schema params with
   | Ok (Change { delete = false; fixed = [ ("s", Basics.VNull) ]; computed = [ ("a", "dbcert_set_1") ]
                ; query = Some c; place = "dbcert_row"; _ }, [ (3, "dbcert_param_4") ])
     when List.map (fun col -> col.name) c.result_columns = [ "dbcert_row"; "dbcert_set_1" ] ->
       ok "prepare plans UPDATE as a compiled query, with a table parameter"
   | Ok _ -> fail "prepare 3: unexpected plan"
   | Error e -> fail "prepare 3: %s" (string_of_error e));
  (match prepare "select b from ? where b > ?;" 0 schema [| Table [ ("b", Int) ]; Value (Basics.VInt 1) |] with
   | Ok (Run_query c, [ (0, "dbcert_param_1") ])
     when List.exists (fun (t : table) -> t.table_name = "dbcert_param_1") c.tables ->
       ok "prepare declares a table parameter under a name of its own"
   | Ok _ -> fail "prepare: unexpected table parameter"
   | Error e -> fail "prepare, table parameter: %s" (string_of_error e));
  (match prepare "select b from ?;" 0 schema [| Table [ ("my col", Int) ] |] with
   | Error e when string_of_error e = "Parameter 1 has a column \"my col\", which SQL cannot name." ->
       ok "prepare refuses a column SQL cannot name"
   | _ -> fail "prepare and a column SQL cannot name");
  (match prepared 4 with
   | Some (Change { delete = true; query = None; _ }) -> ok "prepare: DELETE without WHERE compiles nothing"
   | _ -> fail "prepare 4");
  let refused what sql expected =
    match prepare sql 0 schema [||] with
    | Error e when string_of_error e = expected -> ok "prepare refuses %s" what
    | Error e -> fail "prepare, %s: %s" what (string_of_error e)
    | Ok _ -> fail "prepare accepts %s" what
  in
  refused "a value of the wrong type" "insert into t values (1, 2);"
    "INSERT INTO t: column s is text, not 2.";
  refused "a computed value of the wrong type" "update t set a = s;"
    "UPDATE t: SET a = s gives text, but column a is int.";
  refused "an unknown column" "update t set z = 1;" "UPDATE t: table t has no column z.";
  refused "an unknown table" "delete from v;" "Unknown table v: no CREATE TABLE declares it.";
  (match compile_sql "create table t (a int);\nselect a from t where a = ?;" with
   | Error e when string_of_error e
                  = "Unsupported: the parameter ? at line 2, column 27. dbcert compiles \
                     queries without parameters; the JavaScript library binds them." ->
       ok "compile_sql refuses a query with a parameter"
   | _ -> fail "compile_sql and a parameter");
  match compile_all "create table t (a int);\nupdate t set a = 1;" with
  | Error e when string_of_error e
                 = "Unsupported: UPDATE. dbcert compiles CREATE TABLE statements and queries only." ->
      ok "compile_all refuses UPDATE"
  | _ -> fail "compile_all and UPDATE"

let cases =
  [ "simple_org1", "tests/simple/org1.sql"
  ; "simple_org2", "tests/simple/org2.sql"
  ; "simple_org3", "tests/simple/org3.sql"
  ; "simple_org4", "tests/simple/org4.sql"
  ; "simple_org5", "tests/simple/org5.sql"
  ; "null_queries_null", "tests/null/queries_null.sql"
  ; "nested_queries_nested", "tests/nested/queries_nested.sql"
  ; "unit", "tests/unit.sql"
  ]

let () =
  List.iter check_case cases;
  List.iter check_explain_quiet cases;
  check_explain_quiet_shapes ();
  check_compile_sql ();
  check_repeatable ();
  check_integer_literals ();
  check_prepare ();
  Printf.printf "\n%d checks, %d failures\n" !checks !failures;
  exit (if !failures = 0 then 0 else 1)
