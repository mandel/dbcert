(************************************************************************************)
(**                                                                                 *)
(**                             The DBCert Library                                  *)
(**                                                                                 *)
(**            LRI, CNRS & Université Paris-Sud, Université Paris-Saclay            *)
(**                                                                                 *)
(**                        Copyright 2016-2019 : FormalData                         *)
(**                                                                                 *)
(************************************************************************************)

(** Explaining why dbcert refused a piece of SQL.

    The lexer, the parser, the typing pass [ToCoq] and the four checks of
    the verified compiler ([sql_query_to_imp] in [theories/ToEJson.v])
    each refuse some queries, and say so in their own terms: a byte
    offset, an OCaml exception ([Not_found], [Invalid_argument]), or the
    refused query printed in the SQL algebra.  This module turns those
    refusals into messages that name the construct at fault in the query
    as it was written, and say what to write instead when there is a
    known way.

    Everything here runs after the refusal, on a query that is not going
    to compile anyway: nothing in this module decides whether a query
    compiles.  When it cannot find the cause it says so, and the message
    names the check that refused the query. *)

open Basics
open Sql_ast

(** {1 Positions} *)

(* The line and column of a byte offset, both from 1.  The column counts
   characters, not bytes: the text is UTF-8, and a continuation byte
   (10xxxxxx) does not start one. *)
let line_column text offset =
  let offset = max 0 (min offset (String.length text)) in
  let line = ref 1 and column = ref 1 in
  for i = 0 to offset - 1 do
    if text.[i] = '\n' then begin incr line; column := 1 end
    else if Char.code text.[i] land 0xC0 <> 0x80 then incr column
  done;
  (!line, !column)

(* The offset of the first token at or after [pos]: blanks, newlines and
   [--] comments skipped, as the lexer skips them. *)
let rec skip_blanks text pos =
  let n = String.length text in
  if pos >= n then n
  else
    match text.[pos] with
    | ' ' | '\t' | '\n' | '\r' -> skip_blanks text (pos + 1)
    | '-' when pos + 1 < n && text.[pos + 1] = '-' ->
        (match String.index_from_opt text pos '\n' with
         | Some i -> skip_blanks text (i + 1)
         | None -> n)
    | _ -> pos

let at text offset =
  let (l, c) = line_column text offset in
  Printf.sprintf "line %d, column %d" l c

(** {1 Lexing and syntax errors} *)

(* The keywords of [sql_lexer.mll], which only knows them in lower case,
   and the first words of its two-word keywords. *)
let keywords =
  [ "all"; "and"; "any"; "as"; "asc"; "avg"; "count"; "create"; "desc";
    "distinct"; "exists"; "from"; "group"; "having"; "in"; "like"; "max";
    "min"; "not"; "or"; "order"; "select"; "sum"; "table"; "true"; "false";
    "where"; "union"; "intersect"; "except"; "null"; "insert"; "into";
    "values"; "update"; "set"; "delete"; "integer"; "int"; "text"; "varchar";
    "boolean"; "bool"; "primary"; "foreign"; "key"; "references"; "by" ]

(* Words of SQL that dbcert's grammar does not have, read as column names
   by the lexer and so first noticed as a syntax error. *)
let unsupported_words =
  [ "limit", "LIMIT"; "offset", "OFFSET"; "fetch", "FETCH"; "top", "TOP";
    "join", "JOIN: list the tables in FROM and write the join condition \
             in WHERE";
    "inner", "INNER JOIN: list the tables in FROM and write the join \
              condition in WHERE";
    "left", "outer joins"; "right", "outer joins"; "full", "outer joins";
    "outer", "outer joins"; "cross", "CROSS JOIN: list the tables in FROM";
    "natural", "NATURAL JOIN"; "using", "JOIN ... USING";
    "on", "JOIN ... ON: list the tables in FROM and write the join \
           condition in WHERE";
    "case", "CASE"; "is", "IS NULL and IS NOT NULL";
    "between", "BETWEEN: write a >= x and a <= y";
    "with", "WITH"; "cast", "CAST"; "coalesce", "COALESCE";
    "order by", "ORDER BY: the rows of a result come in no particular order" ]

let is_digit c = c >= '0' && c <= '9'

let syntax_hint text start token =
  let lower = String.lowercase_ascii token in
  let n = String.length text in
  if lower <> token && List.mem lower keywords then
    Some (Printf.sprintf
            "Keywords are lower case in dbcert: write %s%s." lower
            (if lower = "group" || lower = "order" then " by" else ""))
  else if lower = "group" || lower = "order" then
    Some (Printf.sprintf
            "Write %s by with a single space between the two words." lower)
  else if List.mem_assoc lower unsupported_words then
    Some ("dbcert does not support " ^ List.assoc lower unsupported_words ^ ".")
  else if String.length token > 0 && token.[0] = '\'' && start > 0
          && text.[start - 1] = '\'' then
    Some "Write a quote inside a string as \\', not as two quotes."
  else if token = "." && start > 0 && is_digit text.[start - 1]
          && start + 1 < n && is_digit text.[start + 1] then
    Some "dbcert has no decimal numbers: its numbers are integers."
  else if String.length token > 1 && token.[0] = '-' && is_digit token.[1] then
    Some (Printf.sprintf
            "The lexer reads %s as a negative number: write - %s, with a \
             space, to subtract." token (String.sub token 1 (String.length token - 1)))
  else None

let token_text text start stop =
  if start >= String.length text then ""
  else String.sub text start (max 0 (min stop (String.length text) - start))

(* [start, stop) is the token the parser refused, [previous] the one
   before it: a word dbcert's grammar lacks is often read as a name, and
   then the token after it is the one refused ([limit] is taken for an
   alias of the table in [from t limit 1]). *)
let has_word text start stop word =
  let words =
    String.split_on_char ' '
      (String.map (function '\n' | '\t' | '\r' | '(' | ')' | ',' | ';' -> ' ' | c -> c)
         (token_text text start stop))
  in
  List.mem word words

let syntax_error text ~statement ~previous start stop =
  let token = token_text text start stop in
  let where =
    if token = "" then "at the end of the text"
    else Printf.sprintf "at %s, at \"%s\"" (at text start)
           (if String.length token > 40 then String.sub token 0 40 ^ "..." else token)
  in
  let hint =
    match syntax_hint text start token with
    | Some h -> Some h
    | None when token = ";" && has_word text statement start "select"
                && not (has_word text statement start "from") ->
        Some "A SELECT needs a FROM clause."
    | None when (match previous with
                 | Some (pstart, pstop) -> token_text text pstart pstop = "delete"
                 | None -> false) ->
        Some "DELETE is followed by FROM and a table: delete from t where ...;"
    | None when has_word text statement start "insert" && has_word text statement start "values"
                && not (List.mem token [ ","; "("; ")"; ";" ]) ->
        Some "A value of INSERT ... VALUES is a literal or a ?; to compute values, \
              use INSERT ... SELECT."
    | None ->
        (match previous with
         | Some (pstart, pstop) ->
             syntax_hint text pstart (token_text text pstart pstop)
         | None -> None)
  in
  "Syntax error " ^ where ^ "."
  ^ (match hint with Some h -> " " ^ h | None -> "")

(* [start] is where the token the lexer failed on starts. *)
let lexing_error text ~start msg =
  match msg with
  | "String non terminated" ->
      Printf.sprintf
        "Lexing error at %s: the string that starts there is not closed \
         before the end of the line. A string cannot span lines: write \\n \
         for a newline in it." (at text start)
  | "lexing: empty token" ->
      Printf.sprintf "Lexing error at %s: unexpected character %C." (at text start)
        (if start < String.length text then text.[start] else ' ')
  | "int_of_string" ->
      let stop = ref start in
      while !stop < String.length text
            && (is_digit text.[!stop] || (!stop = start && text.[!stop] = '-'))
      do incr stop done;
      Printf.sprintf "Lexing error at %s: the integer %s is too large."
        (at text start) (String.sub text start (!stop - start))
  | msg -> Printf.sprintf "Lexing error at %s: %s" (at text start) msg

let incomplete_statement text start =
  Printf.sprintf
    "The text ends inside the statement that starts at %s: a statement \
     ends with ;." (at text start)

(** {1 Queries} *)

exception Found of string

let found fmt = Printf.ksprintf (fun s -> raise (Found s)) fmt

(* Terms, printed back as SQL. *)
let rec sql_of_term = function
  | A_Fun (F_Constant v) -> string_of_value v
  | A_Fun (F_Dot an) -> string_of_attribute_name "." an
  | A_Exp (s, [ t ]) -> s ^ " " ^ sql_of_operand t
  | A_Exp (s, [ t1; t2 ]) -> sql_of_operand t1 ^ " " ^ s ^ " " ^ sql_of_operand t2
  | A_Exp (s, l) -> s ^ "(" ^ String.concat ", " (List.map sql_of_term l) ^ ")"
  | A_Agg (f, Some t) -> f ^ "(" ^ sql_of_term t ^ ")"
  | A_Agg (f, None) -> f ^ "(*)"

and sql_of_operand = function
  | A_Exp (_, ([ _ ] | [ _; _ ])) as t -> "(" ^ sql_of_term t ^ ")"
  | t -> sql_of_term t

type tables = string -> (string * coltype) list option

(* A column of an item of FROM.  [Renamed a] is a column of a subquery
   that the subquery's select list does not name with AS: the typing pass
   gives it a name of its own ([_c0.a]), so [a] does not refer to it. *)
type column = Named of string | Renamed of string

let column_name = function Named c | Renamed c -> c

(* An item of FROM, as the query refers to it. *)
type source =
  { name : string          (* the alias, or the table's name *)
  ; alias : bool           (* whether [name] is an alias *)
  ; base : string option   (* the table, for a table *)
  ; columns : column list
  }

let names l = String.concat ", " l

let plural n word = Printf.sprintf "%d %s%s" n word (if n = 1 then "" else "s")

(* The queries explained here have their parameters bound
   ([Sql_prepare.bind]): [Sql_table_param] and [Basic_param] do not occur
   in them, and are only matched to keep the functions total. *)
let rec output_columns (tables : tables) = function
  | Sql_table r ->
      (match tables r with
       | Some cs -> List.map (fun (c, _) -> Named c) cs
       | None -> [])
  | Sql_table_param _ -> []
  | Sql_set (_, q1, _) -> output_columns tables q1
  | Sql_select (_, Select_list l, _, _, _) ->
      List.map
        (function
          | (_, Some a) -> Named a
          | (A_Fun (F_Dot (_, a)), None) -> Renamed a
          | (t, None) -> Renamed (sql_of_term t))
        l
  | Sql_select (_, Select_star, from, _, _) ->
      List.concat_map
        (fun atom ->
          match source_of tables atom with Some s -> s.columns | None -> [])
        from

and source_of tables = function
  | Basic (v, ren) ->
      let declared =
        match tables v with
        | Some cs -> List.map (fun (c, _) -> Named c) cs
        | None -> []
      in
      (match ren with
       | None -> Some { name = v; alias = false; base = Some v; columns = declared }
       | Some (x, []) -> Some { name = x; alias = true; base = Some v; columns = declared }
       | Some (x, l) ->
           Some { name = x; alias = true; base = Some v
                ; columns = List.map (fun c -> Named c) l })
  | Subquery _ | Basic_param _ -> None
  | Renquery (q, x, []) ->
      Some { name = x; alias = true; base = None; columns = output_columns tables q }
  | Renquery (_, x, l) ->
      Some { name = x; alias = true; base = None; columns = List.map (fun c -> Named c) l }

(* Which refusal is being explained.  The checks of the verified compiler,
   in the order [sql_query_to_imp] runs them. *)
type check =
  | Weak_well_formed      (* weak_well_formed_q, on the SQLCoq query *)
  | Translatable          (* is_translatable_q, on the SQL algebra query *)
  | Well_formed           (* well_formed_q *)
  | More_well_formed      (* more_well_formed_q *)

type stage = Front_end | Verified of check

(* [written] is the reference as the query writes it. *)
let renamed_column written s a =
  found
    "%s: the subquery %s does not name its column %s with AS, so dbcert's \
     front end gives that column a name of its own, and %s does not refer to \
     it. Write %s as %s in the subquery, or name its columns after it: \
     (select ...) as %s(%s)."
    written s.name a written a a s.name (names (List.map column_name s.columns))

let all_sources chain = List.concat chain

let unknown_qualifier (tables : tables) chain r a =
  match List.find_opt (fun s -> s.alias && s.base = Some r) (all_sources chain) with
  | Some s ->
      if List.mem (Named a) s.columns then
        found "%s.%s: table %s is named %s in the FROM clause, so write %s.%s."
          r a r s.name s.name a
      else
        found "%s.%s: table %s is named %s in the FROM clause, which names its \
               columns %s."
          r a r s.name (names (List.map column_name s.columns))
  | None ->
      if tables r <> None then
        found "%s.%s: table %s is not in the FROM clause%s." r a r
          (if List.length chain > 1 then " of this query or of an enclosing one" else "")
      else found "%s.%s: there is no table or alias %s in the FROM clause." r a r

let unknown_column (tables : tables) all_tables chain a =
  let renaming =
    List.find_opt
      (fun s ->
        match s.base with
        | Some b ->
            (match tables b with
             | Some cs -> List.mem_assoc a cs && not (List.mem (Named a) s.columns)
             | None -> false)
        | None -> false)
      (all_sources chain)
  in
  match renaming with
  | Some s ->
      found "Unknown column %s: table %s has one, but %s(%s) renames its columns."
        a (Option.get s.base) s.name (names (List.map column_name s.columns))
  | None ->
      let in_from = List.filter_map (fun s -> s.base) (all_sources chain) in
      (match
         List.find_opt
           (fun t ->
             (not (List.mem t in_from))
             && (match tables t with Some cs -> List.mem_assoc a cs | None -> false))
           all_tables
       with
       | Some t ->
           found "Unknown column %s: no item of the FROM clause has it (table %s \
                  does, but it is not in the FROM clause)." a t
       | None -> found "Unknown column %s: no item of the FROM clause has it." a)

(* Where a column reference points: the depth of the FROM clause it
   resolves in (0 for the innermost) and the item.  [aliases] are the
   select list's AS names, which GROUP BY and HAVING may use. *)
let resolve tables all_tables chain ?(aliases = []) (r, a) =
  match r with
  | Some r ->
      let rec find d = function
        | [] -> unknown_qualifier tables chain r a
        | scope :: rest ->
            (match List.find_opt (fun s -> s.name = r) scope with
             | Some s -> (d, s)
             | None -> find (d + 1) rest)
      in
      let (d, s) = find 0 chain in
      if List.mem (Named a) s.columns then Some (d, s)
      else if List.mem (Renamed a) s.columns then renamed_column (r ^ "." ^ a) s a
      else
        found "%s.%s: %s has no column %s; its columns are %s." r a r a
          (names (List.map column_name s.columns))
  | None ->
      if List.mem_assoc a aliases then None
      else
        (* A column that a subquery does not name hides those of the
           enclosing queries. *)
        let rec find d = function
          | [] -> unknown_column tables all_tables chain a
          | scope :: rest ->
              (* In an item, a name refers to its first column of that name. *)
              let having c =
                List.find_opt
                  (fun s -> List.find_opt (fun c' -> column_name c' = a) s.columns = Some c)
                  scope
              in
              (match having (Renamed a), having (Named a) with
               | Some s, _ -> renamed_column a s a
               | None, Some s -> Some (d, s)
               | None, None -> find (d + 1) rest)
        in
        find 0 chain

(* The columns a term uses, outside of aggregates when [outside]. *)
let rec columns_of ~outside = function
  | A_Fun (F_Dot an) -> [ an ]
  | A_Fun (F_Constant _) -> []
  | A_Exp (_, l) -> List.concat_map (columns_of ~outside) l
  | A_Agg (_, Some t) -> if outside then [] else columns_of ~outside t
  | A_Agg (_, None) -> []

let rec has_aggregate = function
  | A_Fun _ -> false
  | A_Exp (_, l) -> List.exists has_aggregate l
  | A_Agg _ -> true

(* The terms of a formula, outside of its subqueries, and its subqueries. *)
let rec formula_parts = function
  | Sql_Conj (_, f1, f2) ->
      let (t1, q1) = formula_parts f1 and (t2, q2) = formula_parts f2 in
      (t1 @ t2, q1 @ q2)
  | Sql_Not f -> formula_parts f
  | Sql_True -> ([], [])
  | Sql_Pred (_, t1, t2) -> ([ t1; t2 ], [])
  | Sql_PredQ (_, t, q) -> ([ t ], [ q ])
  | Sql_Quant (_, _, l, q) -> (l, [ q ])
  | Sql_In (Select_list l, q) -> (List.map fst l, [ q ])
  | Sql_In (Select_star, q) -> ([], [ q ])
  | Sql_Nonempty q -> ([], [ q ])

let set_op_name = function
  | Union -> "UNION" | Intersect -> "INTERSECT" | Except -> "EXCEPT"

let rec check_query stage tables all_tables chain q =
  match q with
  | Sql_table r ->
      if tables r = None then
        found "Unknown table %s: no CREATE TABLE declares it." r
  | Sql_table_param _ -> ()
  | Sql_set (op, q1, q2) ->
      check_query stage tables all_tables chain q1;
      check_query stage tables all_tables chain q2;
      let n1 = List.length (output_columns tables q1)
      and n2 = List.length (output_columns tables q2) in
      if n1 <> n2 then
        found "The two sides of %s have different numbers of columns: %d and %d."
          (set_op_name op) n1 n2
  | Sql_select (_, sel, from, where, gb) ->
      List.iter (check_from_item stage tables all_tables chain) from;
      let sources = List.filter_map (source_of tables) from in
      let rec duplicates = function
        | [] -> ()
        | s :: rest ->
            if List.exists (fun s' -> s'.name = s.name) rest && s.alias then
              found "The FROM clause has two items named %s: give each its own alias."
                s.name;
            duplicates rest
      in
      duplicates sources;
      let chain = sources :: chain in
      (* A column of this FROM hides the alias of the same name. *)
      let is_column a =
        List.exists (fun s -> List.exists (fun c -> column_name c = a) s.columns) sources
      in
      let aliases =
        match sel with
        | Select_list l ->
            List.filter (fun (a, _) -> not (is_column a))
              (List.filter_map (fun (t, a) -> Option.map (fun a -> (a, t)) a) l)
        | Select_star -> []
      in
      let resolve ?aliases an = resolve tables all_tables chain ?aliases an in
      let terms = match sel with Select_list l -> List.map fst l | Select_star -> [] in
      let check_terms ?aliases ts =
        List.iter
          (fun t ->
            List.iter (fun an -> ignore (resolve ?aliases an)) (columns_of ~outside:false t))
          ts
      in
      let check_formula ?aliases f =
        let (ts, qs) = formula_parts f in
        check_terms ?aliases ts;
        List.iter (check_query stage tables all_tables chain) qs
      in
      check_terms terms;
      Option.iter check_formula where;
      (match gb with
       | Some (g, having, _) ->
           check_terms ~aliases g;
           Option.iter (check_formula ~aliases) having
       | None -> ());
      (match stage with
       | Front_end -> ()
       | Verified _ ->
           check_shadowing chain sources;
           check_grouping (fun an -> resolve an) sel aliases gb;
           check_duplicate_names (fun an -> resolve an) sel)

and check_from_item stage tables all_tables chain = function
  | Basic (v, ren) ->
      (match tables v with
       | None -> found "Unknown table %s: no CREATE TABLE declares it." v
       | Some cs ->
           (match ren with
            | Some (x, (_ :: _ as l)) when List.length l <> List.length cs ->
                found "%s(%s) names %s, but table %s has %d: %s."
                  x (names l) (plural (List.length l) "column") v (List.length cs)
                  (names (List.map fst cs))
            | _ -> ()))
  | Basic_param _ -> ()
  | Subquery _ ->
      found "A subquery in FROM needs a name: (select ...) as x, or (select ...) \
             as x(a, b) to name its columns too."
  | Renquery (q, x, l) ->
      check_query stage tables all_tables chain q;
      let n = List.length (output_columns tables q) in
      if l <> [] && List.length l <> n then
        found "%s(%s) names %s, but the subquery has %d."
          x (names l) (plural (List.length l) "column") n

(* An alias the query gives an item of FROM, which an enclosing query also
   gives to an item with a column of the same name.  SQL lets the inner
   one hide the outer one; the verified compiler wants the names of the
   columns of a subquery to be fresh ([fresh_att_in_env] in
   SqlAlgebra.v). *)
and check_shadowing chain sources =
  match chain with
  | [] -> ()
  | _ :: outer ->
      List.iter
        (fun s ->
          if s.alias then
            match
              List.find_opt
                (fun o ->
                  o.alias && o.name = s.name
                  && List.exists (fun c -> List.mem c o.columns) s.columns)
                (all_sources outer)
            with
            | Some _ ->
                found
                  "The alias %s is given to an item of FROM in a subquery and to \
                   one in an enclosing query; dbcert needs the two to differ: \
                   rename one."
                  s.name
            | None -> ())
        sources

and check_grouping resolve sel aliases gb =
  let terms = match sel with Select_list l -> List.map fst l | Select_star -> [] in
  let grouped = gb <> None || List.exists has_aggregate terms in
  if grouped then begin
    let g = match gb with Some (g, _, _) -> g | None -> [] in
    let group_columns =
      List.map
        (fun t ->
          let (t', via) =
            match t with
            | A_Fun (F_Dot (None, n)) when List.mem_assoc n aliases ->
                (List.assoc n aliases, Some n)
            | _ -> (t, None)
          in
          match t' with
          | A_Fun (F_Dot an) -> (resolve an, snd an)
          | e ->
              found
                "Unsupported: GROUP BY on an expression, %s%s. dbcert groups by \
                 columns only: compute the expression in a subquery and group by \
                 its column, as in select x, count(*) from (select %s as x from \
                 ...) as s(x) group by x."
                (sql_of_term e)
                (match via with Some n -> " (named " ^ n ^ " in the select list)" | None -> "")
                (sql_of_term e))
        g
    in
    let is_grouped an =
      match resolve an with
      | Some (0, s) ->
          List.exists
            (fun (r, a) ->
              a = snd an && (match r with Some (0, s') -> s'.name = s.name | _ -> false))
            group_columns
      | _ -> true   (* a column of an enclosing query: constant in a group *)
    in
    let by = match g with [] -> "" | _ -> " (GROUP BY " ^ names (List.map sql_of_term g) ^ ")" in
    (match sel with
     | Select_star ->
         ()
     | Select_list l ->
         List.iter
           (fun (t, _) ->
             List.iter
               (fun an ->
                 if not (is_grouped an) then
                   let c = string_of_attribute_name "." an in
                   if g = [] then
                     found
                       "Column %s is selected next to an aggregate without GROUP BY: \
                        group by %s, or use it inside an aggregate, as in max(%s)."
                       c c c
                   else
                     found
                       "Column %s is selected, but it is neither grouped%s nor \
                        inside an aggregate, as in max(%s)."
                       c by c)
               (columns_of ~outside:true t))
           l);
    (match gb with
     | Some (_, Some having, _) ->
         let (ts, _) = formula_parts having in
         List.iter
           (fun t ->
             List.iter
               (fun an ->
                 if not (List.mem_assoc (snd an) aliases && fst an = None)
                    && not (is_grouped an) then
                   let c = string_of_attribute_name "." an in
                   found
                     "HAVING uses column %s, which is neither grouped%s nor inside \
                      an aggregate, as in max(%s)."
                     c by c)
               (columns_of ~outside:true t))
           ts
     | _ -> ());
    match sel with
    | Select_star ->
        found "SELECT * with GROUP BY or an aggregate: list the grouped columns \
               and the aggregates instead of *."
    | Select_list _ -> ()
  end

and check_duplicate_names resolve sel =
  match sel with
  | Select_star -> ()
  | Select_list l ->
      let key = function
        | (_, Some a) -> Some (`Alias a)
        | (A_Fun (F_Dot an), None) ->
            (match resolve an with
             | Some (d, s) -> Some (`Column (d, s.name, snd an))
             | None -> None)
        | _ -> None
      in
      let rec go = function
        | [] -> ()
        | item :: rest ->
            (match key item with
             | Some k when List.exists (fun i -> key i = Some k) rest ->
                 let n = match item with (_, Some a) -> a | (t, None) -> sql_of_term t in
                 found "The result has two columns named %s: rename one with AS." n
             | _ -> ());
            go rest
      in
      go l

(* The messages of [ToCoq] that are already said in terms of the query. *)
let is_own_words msg =
  String.starts_with ~prefix:"Unsupported: the alias " msg
  || String.starts_with ~prefix:"Unsupported: the subquery " msg

(* The messages of [ToCoq], said in terms of the query. *)
let front_end_message msg =
  let prefix = "This query is not supported for the following reason: " in
  let msg =
    let n = String.length prefix in
    if String.length msg >= n && String.sub msg 0 n = prefix
    then String.sub msg n (String.length msg - n) else msg
  in
  match msg with
  | "SQLCoq does not handle DISTINCT" ->
      "Unsupported: SELECT DISTINCT. dbcert's queries keep duplicate rows."
  | "SQLCoq does not handle ORDER BY" ->
      "Unsupported: ORDER BY. dbcert returns rows in no particular order."
  | "SQLCoq does not handle predicates applied to queries" ->
      "Unsupported: comparing with a subquery, as in a = (select ...). Write \
       a = any (select ...), or all, instead."
  | "Nested queries in FROM must be named" ->
      "A subquery in FROM needs a name: (select ...) as x, or (select ...) as \
       x(a, b) to name its columns too."
  | "Aggregates cannot be nested" ->
      "Unsupported: an aggregate inside another, as in sum(max(a))."
  | "IN cannot be preceded by *" ->
      "* cannot stand before IN: list the columns, as in (a, b) in (select ...)."
  | msg when is_own_words msg -> msg ^ "."
  | msg ->
      let after prefix =
        let n = String.length prefix in
        if String.length msg > n && String.sub msg 0 n = prefix
        then Some (String.sub msg n (String.length msg - n)) else None
      in
      match after "Unknown return type of aggregate symbol ",
            after "Unknown return type of symbol ",
            after "Type of attribute " with
      | Some agg, _, _ ->
          "Unsupported: the aggregate " ^ agg ^ ". dbcert has count, sum, avg \
           and max."
      | None, Some op, _ ->
          "Unsupported: the operator " ^ op ^ ". dbcert's arithmetic has +, - \
           and * only."
      | None, None, Some rest ->
          (match String.index_opt rest ' ' with
           | Some i -> "Unknown column " ^ String.sub rest 0 i ^ "."
           | None -> msg)
      | None, None, None -> "dbcert's front end cannot type this query: " ^ msg ^ "."

(* The explanation is best effort: should the walk itself fail, the caller
   falls back to a message that names the check. *)
let query stage tables all_tables q =
  match check_query stage tables all_tables [] q with
  | () -> None
  | exception Found msg -> Some msg
  | exception (Not_found | Invalid_argument _ | Failure _) -> None

(** Why the front end refused [q]; [msg] is its [Failure] message, or
    [None] for an exception that has none. *)
let front_end tables all_tables q msg =
  (* The walk below does not see these refusals: keep the front end's own
     words for them. *)
  let own_words =
    match msg with
    | Some msg ->
        let m = front_end_message msg in
        if is_own_words m then Some m else None
    | None -> None
  in
  match (if own_words <> None then own_words
         else query Front_end tables all_tables q) with
  | Some m -> m
  | None ->
      (match msg with
       | Some msg -> front_end_message msg
       | None -> "dbcert's front end could not type this query, and dbcert cannot \
                  tell which part of it is at fault.")

let check_name = function
  | Weak_well_formed -> "weak_well_formed_q"
  | Translatable -> "is_translatable_q"
  | Well_formed -> "well_formed_q"
  | More_well_formed -> "more_well_formed_q"

(** Why the verified compiler's check [c] refused [q]; [sqlcoq] is [q] as
    the front end typed it. *)
let verified tables all_tables q c ~sqlcoq =
  match query (Verified c) tables all_tables q with
  | Some m -> m
  | None ->
      Printf.sprintf
        "dbcert cannot compile this query: the verified compiler's check %s \
         refused it, and dbcert cannot tell which part of the query is at \
         fault. The query, as dbcert's front end typed it: %s"
        (check_name c) sqlcoq
