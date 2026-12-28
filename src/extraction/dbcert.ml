(************************************************************************************)
(**                                                                                 *)
(**                             The DBCert Library                                  *)
(**                                                                                 *)
(**            LRI, CNRS & Université Paris-Sud, Université Paris-Saclay            *)
(**                                                                                 *)
(**                        Copyright 2016-2019 : FormalData                         *)
(**                                                                                 *)
(************************************************************************************)

(** The dbcert command line interface.

    All of the compiling happens in {!Dbcert_lib}.  What is left here is
    argument parsing, reading the input file and writing the output
    files. *)

let dash72 = "------------------------------------------------------------------------\n"

let output = ref None
let input_files = ref []
let link = ref false
let esm = ref false
let verbose = ref false
let optim = ref false
let check = ref None
let check_input = ref false
let join_order = ref false
let table_sizes = ref None
let explain_check = ref false

(* Whether -optim-strict refused a query. *)
let refused = ref false

let usage =
  "DBCert - SQL to JavaScript compiler\n"^
  "Usage: "^Sys.argv.(0)^" [-output <file>] query"

let args_list =
  Arg.align
    [ ("-output", Arg.String (fun s -> output := Some s),
       "<file> Generated JavaScript File");
      ("-link", Arg.Unit (fun () -> link := true),
       "Link the JavaScript runtime");
      ("-esm", Arg.Unit (fun () -> esm := true; link := true),
       "Link the JavaScript runtime and write an ES module (.mjs)");
      ("-optim", Arg.Unit (fun () -> optim := true),
       "With optimizations");
      ("-optim-checked", Arg.Unit (fun () -> check := Some Dbcert_lib.Fallback),
       " With optimizations if the verified type check accepts the query, \
        without otherwise (overrides -optim)");
      ("-optim-strict", Arg.Unit (fun () -> check := Some Dbcert_lib.Strict),
       " As -optim-checked, but a query that the type check refuses is an error");
      ("-join-order", Arg.Unit (fun () -> join_order := true),
       " With -optim, -optim-checked or -optim-strict: order the tables of a \
        FROM list by the equalities and the filters of the WHERE clause, and \
        put the conditions of the clause in a fixed order");
      ("-table-sizes", Arg.String (fun s -> table_sizes := Some s),
       "<file> With -join-order: order the tables and the conditions with a \
        cost model, from the statistics of <file> (a line \"table rows\" for \
        the number of rows of a table, a line \"table.column values\" for the \
        number of distinct values of a column) and the keys declared in \
        CREATE TABLE");
      ("-check-input", Arg.Unit (fun () -> check_input := true),
       " With -optim-checked or -optim-strict: print the plan checked and the \
        types of its tables");
      ("-explain-check", Arg.Unit (fun () -> explain_check := true),
       " With -optim-checked or -optim-strict: say on stderr why a query is \
        refused");
      ("-verbose", Arg.Unit (fun () -> verbose := true),
       "Verbose output");
    ]

let anon_args input_files f = input_files := f :: !input_files

let read_file file =
  let chan = open_in_bin file in
  let len = in_channel_length chan in
  let content = really_input_string chan len in
  close_in chan;
  content

(* Where the JavaScript for query number [index] of [fileSQL] goes. *)
let output_file fileSQL index =
  let base =
    begin match !output with
    | None -> Filename.remove_extension fileSQL
    | Some file -> Filename.remove_extension file
    end
  in
  let postfix = if index > 0 then "_" ^ (string_of_int index) else "" in
  base ^ postfix ^ (if !esm then ".mjs" else ".js")

(* On stderr, so that stdout is the same as without the option. *)
let report_check fileSQL index (c : Dbcert_lib.type_check) =
  let decision =
    if c.Dbcert_lib.accepted then "accepted, optimized"
    else if !check = Some Dbcert_lib.Strict then begin
      refused := true;
      "refused, not compiled"
    end
    else "refused, compiled without optimization"
  in
  Printf.eprintf "%s, query %d: type check: %s\n%!" fileSQL (index + 1) decision;
  Option.iter (Printf.eprintf "  %s\n%!") c.Dbcert_lib.explanation

let emit fileSQL index (q : Dbcert_lib.query_result) =
  Option.iter (report_check fileSQL index) q.Dbcert_lib.type_check;
  Printf.printf "%s" dash72;
  Printf.printf "SQLCoq query: %s\n\n" q.Dbcert_lib.sqlcoq;
  begin match q.Dbcert_lib.debug with
  | Some d ->
      Printf.printf "Compilation to SQLAlg succeeded: %s\n\n" d.Dbcert_lib.sqlalg;
      Printf.printf "Compilation to NRAe succeeded: %s\n\n" d.Dbcert_lib.nraenv;
      Printf.printf "The optimized NRAe query is: %s\n\n"
        d.Dbcert_lib.nraenv_optimized
  | None -> if !verbose then Printf.printf "Compilation to NRAe failed\n"
  end;
  begin match q.Dbcert_lib.type_check with
  | Some c when !check_input ->
      Printf.printf "The plan checked is: %s\n\n" c.Dbcert_lib.plan;
      List.iter
        (fun (r, t) -> Printf.printf "The type of table %s is: %s\n" r t)
        c.Dbcert_lib.constant_types;
      Printf.printf "\n"
  | _ -> ()
  end;
  begin match q.Dbcert_lib.javascript with
  | Ok js ->
      let runtime = if !link then Dbcert_lib.runtime else "" in
      let exports =
        if !esm then Dbcert_lib.esm_exports else Dbcert_lib.module_exports in
      let content = runtime ^ js ^ exports in
      if !verbose then Printf.printf "Corresponding JS query: %s\n" content;
      let file = output_file fileSQL index in
      Printf.printf "Corresponding JS query generated in: %s\n" file;
      Util.make_file file content
  | Error e ->
      Printf.printf "%s\n" (Dbcert_lib.string_of_error e);
      (* The message names the construct at fault; the refused query in
         SQL algebra, which the message used to be, is for -verbose. *)
      begin match e with
      | Dbcert_lib.Not_translatable_sqlalg { sqlalg; _ }
      | Dbcert_lib.Not_well_formed_sqlalg { sqlalg; _ }
      | Dbcert_lib.Not_more_well_formed_sqlalg { sqlalg; _ } when !verbose ->
          Printf.printf "The SQLAlg query refused:\n\t%s\n" sqlalg
      | _ -> ()
      end
  end;
  flush stdout

(* The sizes of the tables: one line "table rows" per table; empty lines and
   lines that start with # are skipped. *)
let read_table_sizes file =
  let line l =
    let l = String.trim l in
    if l = "" || l.[0] = '#' then None
    else
      match List.filter (fun w -> w <> "") (String.split_on_char ' ' l) with
      | [table; rows] ->
          (match int_of_string_opt rows with
           | Some n when n >= 0 -> Some (String.lowercase_ascii table, n)
           | _ ->
               Printf.eprintf "%s: not a number: %s\n" file rows;
               exit 2)
      | _ ->
          Printf.eprintf
            "%s: expected \"table rows\" or \"table.column values\": %s\n"
            file l;
          exit 2
  in
  List.filter_map line (String.split_on_char '\n' (read_file file))

let _ =
  Arg.parse args_list (anon_args input_files) usage;
  if !table_sizes <> None && not !join_order then begin
    Printf.eprintf "%s: -table-sizes needs -join-order\n" Sys.argv.(0);
    exit 2
  end;
  if !join_order && not !optim && !check = None then begin
    Printf.eprintf
      "%s: -join-order needs -optim, -optim-checked or -optim-strict\n"
      Sys.argv.(0);
    exit 2
  end;
  if (List.length !input_files <> 1) then
    Printf.printf "Argument required: file with create and select queries\n"
  else
    let fileSQL = List.nth !input_files 0 in
    let table_sizes = Option.map read_table_sizes !table_sizes in
    match Dbcert_lib.compile_all ~optim:!optim ?check:!check
            ~join_order:!join_order ?table_sizes ~explain:!explain_check
            ~debug:!verbose (read_file fileSQL) with
    | Ok queries ->
        List.iteri (emit fileSQL) queries;
        Printf.printf "Compilation to JavaScript finished\n";
        if !refused then exit 2
    | Error e ->
        (* The whole file is refused: say why on stderr and exit non-zero,
           as the uncaught exception this replaces did, minus its
           "Fatal error: exception Failure(...)" wrapping. *)
        Printf.eprintf "%s: %s\n" fileSQL (Dbcert_lib.string_of_error e);
        exit 2
