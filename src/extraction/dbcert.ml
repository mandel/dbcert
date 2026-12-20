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
let stats = ref None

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
      ("-verbose", Arg.Unit (fun () -> verbose := true),
       "Verbose output");
      ("-stats", Arg.String (fun s -> stats := Some s),
       "<file> Write, for each query, the size of each intermediate form (JSON, for benchmarks)");
      ("-log-optims", Arg.Unit (fun () ->
           (* "names" never calls the conversion to s-expressions *)
           let conv _ = failwith "dbcert: -log-optims prints names only" in
           Logger.nraenv_set_trace conv "names";
           Logger.nnrc_set_trace conv "names";
           Logger.nnrs_imp_all_set_trace conv conv conv "names"),
       "Print the name of each optimizer step that changes the query (with -optim)");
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

let emit fileSQL index (q : Dbcert_lib.query_result) =
  Printf.printf "%s" dash72;
  Printf.printf "SQLCoq query: %s\n\n" q.Dbcert_lib.sqlcoq;
  begin match q.Dbcert_lib.debug with
  | Some d when !verbose ->
      Printf.printf "Compilation to SQLAlg succeeded: %s\n\n" d.Dbcert_lib.sqlalg;
      Printf.printf "Compilation to NRAe succeeded: %s\n\n" d.Dbcert_lib.nraenv;
      Printf.printf "The optimized NRAe query is: %s\n\n"
        d.Dbcert_lib.nraenv_optimized
  | Some _ -> ()
  | None -> if !verbose then Printf.printf "Compilation to NRAe failed\n"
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

(* -stats: one JSON object per query, with the length of the SQLAlg and
   NRAe texts, the statistics Q*cert gives for each intermediate query
   (its size), and the size of the JavaScript. *)
let json_string s =
  let b = Buffer.create (String.length s + 2) in
  Buffer.add_char b '"';
  String.iter (fun c -> match c with
      | '"' -> Buffer.add_string b "\\\""
      | '\\' -> Buffer.add_string b "\\\\"
      | c when Char.code c < 0x20 -> Buffer.add_string b (Printf.sprintf "\\u%04x" (Char.code c))
      | c -> Buffer.add_char b c) s;
  Buffer.add_char b '"';
  Buffer.contents b

let write_stats file (queries : Dbcert_lib.query_result list) =
  let one (q : Dbcert_lib.query_result) =
    let stages = match q.Dbcert_lib.debug with
      | None -> "null"
      | Some d ->
          "[" ^ String.concat ", "
            (List.map (fun (l, s) ->
                 Printf.sprintf "{\"language\": %s, \"stats\": %s}" (json_string l) s)
                (Lazy.force d.Dbcert_lib.stages)) ^ "]"
    in
    let chars f = match q.Dbcert_lib.debug with
      | None -> "null" | Some d -> string_of_int (String.length (f d)) in
    let js = match q.Dbcert_lib.javascript with
      | Ok js -> string_of_int (String.length js) | Error _ -> "null" in
    Printf.sprintf
      "{\"optim\": %b, \"sqlalg_chars\": %s, \"nraenv_chars\": %s, \"nraenv_optimized_chars\": %s, \"js_bytes\": %s, \"stages\": %s}"
      !optim (chars (fun d -> d.Dbcert_lib.sqlalg)) (chars (fun d -> d.Dbcert_lib.nraenv))
      (chars (fun d -> d.Dbcert_lib.nraenv_optimized)) js stages
  in
  let oc = open_out file in
  output_string oc ("[" ^ String.concat ",\n " (List.map one queries) ^ "]\n");
  close_out oc

let _ =
  Arg.parse args_list (anon_args input_files) usage;
  if (List.length !input_files <> 1) then
    Printf.printf "Argument required: file with create and select queries\n"
  else
    let fileSQL = List.nth !input_files 0 in
    match Dbcert_lib.compile_all ~optim:!optim ~debug:(!verbose || !stats <> None)
            (read_file fileSQL) with
    | Ok queries ->
        List.iteri (emit fileSQL) queries;
        Option.iter (fun file -> write_stats file queries) !stats;
        Printf.printf "Compilation to JavaScript finished\n"
    | Error e ->
        (* The whole file is refused: say why on stderr and exit non-zero,
           as the uncaught exception this replaces did, minus its
           "Fatal error: exception Failure(...)" wrapping. *)
        Printf.eprintf "%s: %s\n" fileSQL (Dbcert_lib.string_of_error e);
        exit 2
