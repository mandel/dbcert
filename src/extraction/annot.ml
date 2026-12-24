(************************************************************************************)
(**                                                                                 *)
(**                             The DBCert Library                                  *)
(**                                                                                 *)
(**            LRI, CNRS & Université Paris-Sud, Université Paris-Saclay            *)
(**                                                                                 *)
(**                        Copyright 2016-2019 : FormalData                         *)
(**                                                                                 *)
(************************************************************************************)

(** The producer of type annotations, for the checked optimization.

    NOT VERIFIED, and it does not need to be: the verified compiler does not
    trust an annotation.  [Sql_query_to_js.sql_query_to_js_checked] gives it
    to a checker proved sound in Rocq, and optimizes the plan only if the
    checker accepts it.  Its theorem, [sql_query_to_imp_checked_is_sound] in
    [theories/ToEJsonChecked.v], holds for every annotation.  A wrong one, or
    none, costs the optimization and never the correctness of the result.

    The types are inferred in one pass over the plan, from the context down:
    the input and environment types of an operator are known before it is
    visited.  A type variable stands for what the context does not say (the
    other side of a [left] or a [right], the elements of an empty collection),
    and unification solves it wherever the checker asks for equal types. *)

module Q = Sql_query_to_js

(** The normalized NRAe plan that the checker reads. *)
type plan = Q.nraenv

(** The type of each relation of the query, sorted by name.  A column of type
    [t] has type [Either t t]: NULL is on the right, over a default value. *)
type constant_types = (string * Q.rtype_UU2080_) list

(** The types inside the plan, one node per operator, as
    [compiler/core/NRAEnv/Typing/TNRAEnvCheck.v] of Q*cert describes them, and
    the type of its result.  The plan is checked with input type [Unit] and
    environment type [Rec Closed []]. *)
type annotation = Q.tann * Q.rtype_UU2080_

(** {1 Types under inference} *)

(* A compound type is shared, never copied: [converted] keeps its translation
   to a Q*cert type, so that a type shared here is translated once and stays
   shared there.  [ground] says that it holds no variable. *)
type ty =
  | Unit
  | Nat
  | Float
  | Bool
  | String
  | Bottom
  | Top
  | Compound of compound
  | Var of var

and compound =
  { shape : shape
  ; ground : bool
  ; mutable mark : int                      (* for the occurs check *)
  ; mutable converted : Q.rtype_UU2080_ option
  }

and shape =
  | Coll of ty
  | Rec of Q.record_kind * (string * ty) list   (* sorted by field name *)
  | Either of ty * ty

and var = { id : int; mutable value : ty option }

let rec repr t =
  match t with
  | Var ({ value = Some u; _ } as v) ->
      let r = repr u in
      if r != u then v.value <- Some r;
      r
  | _ -> t

let is_ground = function
  | Var _ -> false
  | Compound c -> c.ground
  | _ -> true

let compound shape =
  let ground =
    match shape with
    | Coll t -> is_ground t
    | Rec (_, l) -> List.for_all (fun (_, t) -> is_ground t) l
    | Either (a, b) -> is_ground a && is_ground b
  in
  Compound { shape; ground; mark = 0; converted = None }

let coll t = compound (Coll t)
let either a b = compound (Either (a, b))
(* [fields] must be sorted by name, without duplicates. *)
let record fields = compound (Rec (Q.Closed, fields))

(* As Q*cert's [rec_sort]: sorted by name, and of two fields with the same
   name the last one stays. *)
let sort_fields fields =
  let rec last = function
    | (a, _) :: (((b, _) :: _) as rest) when a = b -> last rest
    | f :: rest -> f :: last rest
    | [] -> []
  in
  last (List.stable_sort (fun (a, _) (b, _) -> String.compare a b) fields)

(* [sort_fields (l1 @ l2)] for two sorted lists. *)
let rec concat_fields l1 l2 =
  match l1, l2 with
  | [], l | l, [] -> l
  | ((a, _) as f) :: r1, ((b, _) as g) :: r2 ->
      let c = String.compare a b in
      if c < 0 then f :: concat_fields r1 l2
      else if c > 0 then g :: concat_fields l1 r2
      else g :: concat_fields r1 r2

(** {1 Unification} *)

exception Clash of ty * ty

(* Why there is no annotation: the operator, and what went wrong there. *)
exception Failed of plan * string

type state =
  { mutable vars : int
  ; mutable stamp : int
  (* The operators whose input is still a variable: what they wait for, and
     what to do once it is known. *)
  ; mutable waiting : (ty * plan * (Q.record_kind -> (string * ty) list -> unit)) list
  (* For the diagnostics: go past a failure, to find the others, and keep
     them here, the last one first.  The types are then of no use. *)
  ; recover : bool
  ; mutable failures : (plan * string) list
  }

let new_state ~recover =
  { vars = 0; stamp = 0; waiting = []; recover; failures = [] }

let fresh st =
  st.vars <- st.vars + 1;
  Var { id = st.vars; value = None }

let occurs st v t =
  st.stamp <- st.stamp + 1;
  let rec go t =
    match repr t with
    | Var w -> w == v
    | Compound c when (not c.ground) && c.mark <> st.stamp ->
        c.mark <- st.stamp;
        begin match c.shape with
        | Coll t -> go t
        | Rec (_, l) -> List.exists (fun (_, t) -> go t) l
        | Either (a, b) -> go a || go b
        end
    | _ -> false
  in
  go t

let rec unify st a b =
  let a = repr a and b = repr b in
  if a != b then
    match a, b with
    | Var v, t | t, Var v ->
        if occurs st v t then raise (Clash (a, b));
        v.value <- Some t
    | Compound x, Compound y ->
        begin match x.shape, y.shape with
        | Coll s, Coll t -> unify st s t
        | Either (s1, s2), Either (t1, t2) -> unify st s1 t1; unify st s2 t2
        | Rec (k, l), Rec (k', l')
          when k = k' && List.length l = List.length l'
               && List.for_all2 (fun (n, _) (n', _) -> n = n') l l' ->
            List.iter2 (fun (_, s) (_, t) -> unify st s t) l l'
        | _ -> raise (Clash (a, b))
        end
    | _ -> raise (Clash (a, b))

(** {1 Printing, for the diagnostics} *)

let shorten limit s =
  if String.length s <= limit then s else String.sub s 0 limit ^ "..."

let show_ty t =
  let limit = 400 in
  let b = Buffer.create 256 in
  let add s = if Buffer.length b <= limit then Buffer.add_string b s in
  let rec go t =
    if Buffer.length b <= limit then
      match repr t with
      | Unit -> add "Unit"
      | Nat -> add "Nat"
      | Float -> add "Float"
      | Bool -> add "Bool"
      | String -> add "String"
      | Bottom -> add "Bottom"
      | Top -> add "Top"
      | Var v -> add ("?" ^ string_of_int v.id)
      | Compound { shape = Coll t; _ } -> add "(Coll "; go t; add ")"
      | Compound { shape = Either (s, t); _ } ->
          add "(Either "; go s; add " "; go t; add ")"
      | Compound { shape = Rec (k, l); _ } ->
          add (if k = Q.Closed then "{" else "{open ");
          List.iteri
            (fun i (n, t) ->
              if i > 0 then add "; ";
              add n; add ": "; go t)
            l;
          add "}"
  in
  go t;
  shorten limit (Buffer.contents b)

let operator_name : plan -> string = function
  | Q.NRAEnvGetConstant _ -> "GetConstant"
  | Q.NRAEnvID -> "ID"
  | Q.NRAEnvConst _ -> "Const"
  | Q.NRAEnvBinop _ -> "Binop"
  | Q.NRAEnvUnop _ -> "Unop"
  | Q.NRAEnvMap _ -> "Map"
  | Q.NRAEnvMapProduct _ -> "MapProduct"
  | Q.NRAEnvProduct _ -> "Product"
  | Q.NRAEnvSelect _ -> "Select"
  | Q.NRAEnvDefault _ -> "Default"
  | Q.NRAEnvEither _ -> "Either"
  | Q.NRAEnvEitherConcat _ -> "EitherConcat"
  | Q.NRAEnvApp _ -> "App"
  | Q.NRAEnvEnv -> "Env"
  | Q.NRAEnvAppEnv _ -> "AppEnv"
  | Q.NRAEnvMapEnv _ -> "MapEnv"
  | Q.NRAEnvFlatMap _ -> "FlatMap"
  | Q.NRAEnvJoin _ -> "Join"
  | Q.NRAEnvNaturalJoin _ -> "NaturalJoin"
  | Q.NRAEnvProject _ -> "Project"
  | Q.NRAEnvGroupBy _ -> "GroupBy"
  | Q.NRAEnvUnnest _ -> "Unnest"

(* The operator, with the name of its unary or binary operation. *)
let describe (p : plan) =
  let first_word s =
    match String.split_on_char ' ' s with
    | w :: _ ->
        String.concat "" (String.split_on_char '(' (String.concat "" (String.split_on_char ')' w)))
    | [] -> s
  in
  let after_head s =
    (* "(Unop (Dot a) ID)" gives "Dot" *)
    match String.index_opt s ' ' with
    | Some i -> first_word (String.sub s (i + 1) (String.length s - i - 1))
    | None -> ""
  in
  match p with
  | Q.NRAEnvUnop (u, _) ->
      "Unop " ^ after_head (Sql_compiler.string_of_nra (Q.NRAEnvUnop (u, Q.NRAEnvID)))
  | Q.NRAEnvBinop (o, _, _) ->
      "Binop "
      ^ after_head (Sql_compiler.string_of_nra (Q.NRAEnvBinop (o, Q.NRAEnvID, Q.NRAEnvID)))
  | _ -> operator_name p

(* The plan down to a depth: printing a whole one, once per failure, would take
   time quadratic in its size. *)
let rec prune depth (p : plan) : plan =
  if depth = 0 then
    match p with
    | Q.NRAEnvID | Q.NRAEnvEnv -> p
    | _ -> Q.NRAEnvGetConstant "..."
  else
    let go = prune (depth - 1) in
    match p with
    | Q.NRAEnvUnop (u, a) -> Q.NRAEnvUnop (u, go a)
    | Q.NRAEnvBinop (o, a, b) -> Q.NRAEnvBinop (o, go a, go b)
    | Q.NRAEnvMap (a, b) -> Q.NRAEnvMap (go a, go b)
    | Q.NRAEnvProduct (a, b) -> Q.NRAEnvProduct (go a, go b)
    | Q.NRAEnvSelect (a, b) -> Q.NRAEnvSelect (go a, go b)
    | Q.NRAEnvEither (a, b) -> Q.NRAEnvEither (go a, go b)
    | Q.NRAEnvApp (a, b) -> Q.NRAEnvApp (go a, go b)
    | Q.NRAEnvAppEnv (a, b) -> Q.NRAEnvAppEnv (go a, go b)
    | Q.NRAEnvGroupBy (g, l, a) -> Q.NRAEnvGroupBy (g, l, go a)
    | _ -> p

let fragment p = shorten 300 (Sql_compiler.string_of_nra (prune 6 p))

(** {1 Inference} *)

(* The plan with the types of each of its operators. *)
type node =
  { plan : plan
  ; env : ty
  ; input : ty
  ; output : ty
  ; types : ty list          (* the types of the annotation *)
  ; children : node list     (* in the order of the operator's arguments *)
  }

let rec type_of_rtype (t : Q.rtype_UU2080_) =
  match t with
  | Q.Unit_UU2080_ -> Unit
  | Q.Nat_UU2080_ -> Nat
  | Q.Float_UU2080_ -> Float
  | Q.Bool_UU2080_ -> Bool
  | Q.String_UU2080_ -> String
  | Q.Bottom_UU2080_ -> Bottom
  | Q.Top_UU2080_ -> Top
  | Q.Coll_UU2080_ t -> coll (type_of_rtype t)
  | Q.Either_UU2080_ (a, b) -> either (type_of_rtype a) (type_of_rtype b)
  | Q.Rec_UU2080_ (k, l) ->
      compound (Rec (k, List.map (fun (n, t) -> (n, type_of_rtype t)) l))
  | Q.Arrow_UU2080_ _ | Q.Brand_UU2080_ _ | Q.Foreign_UU2080_ _ ->
      failwith "a table has an arrow, brand or foreign type"

let rec type_of_data st p (d : Q.data) =
  match d with
  | Q.Dunit -> Unit
  | Q.Dnat _ -> Nat
  | Q.Dfloat _ -> Float
  | Q.Dbool _ -> Bool
  | Q.Dstring _ -> String
  | Q.Dcoll l ->
      let element = fresh st in
      List.iter (fun d -> unify st element (type_of_data st p d)) l;
      coll element
  | Q.Drec l ->
      record (sort_fields (List.map (fun (n, d) -> (n, type_of_data st p d)) l))
  | Q.Dleft d -> either (type_of_data st p d) (fresh st)
  | Q.Dright d -> either (fresh st) (type_of_data st p d)
  | Q.Dbrand _ | Q.Dforeign _ -> raise (Failed (p, "a branded or foreign constant"))

(* The element type of a collection type. *)
let element st t =
  match repr t with
  | Compound { shape = Coll e; _ } -> e
  | _ ->
      let e = fresh st in
      unify st t (coll e);
      e

(* [f ()], which types the operator [p]; a clash of types is a failure there.
   When recovering, [otherwise ()] replaces what [f] would have given. *)
let attempt st p ~otherwise f =
  let failed message =
    if not st.recover then raise (Failed (p, message));
    st.failures <- (p, message) :: st.failures;
    otherwise ()
  in
  try f () with
  | Clash (a, b) ->
      failed (Printf.sprintf "%s and %s differ" (show_ty a) (show_ty b))
  | Failed (_, message) -> failed message

(* [result kind fields] once [t] is known to be a record type; a variable
   meanwhile if it is not yet. *)
let with_record st p t result =
  match repr t with
  | Compound { shape = Rec (k, l); _ } -> result k l
  | Var _ ->
      let output = fresh st in
      st.waiting <- (t, p, fun k l -> unify st output (result k l)) :: st.waiting;
      output
  | t -> raise (Failed (p, "a record is expected, not " ^ show_ty t))

let field p l name =
  match List.assoc_opt name l with
  | Some t -> t
  | None ->
      raise (Failed (p, Printf.sprintf "no field %S in %s" name
                          (show_ty (record l))))

let rec subsequence l1 l2 =
  match l1, l2 with
  | [], _ -> true
  | _, [] -> false
  | a :: r1, b :: r2 -> if a = b then subsequence r1 r2 else subsequence l1 r2

let project l names = List.filter (fun (n, _) -> List.mem n names) l

let unary st p (u : Q.unary_op) t =
  let expect s result = unify st t s; result in
  match u with
  | Q.OpIdentity -> t
  | Q.OpNeg -> expect Bool Bool
  | Q.OpRec s -> record [ (s, t) ]
  | Q.OpDot s -> with_record st p t (fun _ l -> field p l s)
  | Q.OpRecRemove s ->
      with_record st p t (fun k l ->
          compound (Rec (k, List.filter (fun (n, _) -> n <> s) l)))
  | Q.OpRecProject names ->
      with_record st p t (fun _ l ->
          if not (subsequence names (List.map fst l)) then
            raise (Failed (p, "the fields projected are not a sorted part of "
                              ^ show_ty (record l)));
          record (project l names))
  | Q.OpBag -> coll t
  | Q.OpSingleton -> either (element st t) Unit
  | Q.OpFlatten ->
      let inner = element st t in
      ignore (element st inner);
      inner
  | Q.OpDistinct | Q.OpOrderBy _ -> ignore (element st t); t
  | Q.OpCount -> ignore (element st t); Nat
  | Q.OpToString | Q.OpToText -> String
  | Q.OpLength -> expect String Nat
  | Q.OpSubstring _ -> expect String String
  | Q.OpLike _ -> expect String Bool
  | Q.OpLeft -> either t (fresh st)
  | Q.OpRight -> either (fresh st) t
  | Q.OpNatUnary _ -> expect Nat Nat
  | Q.OpNatSum | Q.OpNatMin | Q.OpNatMax | Q.OpNatMean -> expect (coll Nat) Nat
  | Q.OpFloatOfNat -> expect Nat Float
  | Q.OpFloatUnary _ -> expect Float Float
  | Q.OpFloatTruncate -> expect Float Nat
  | Q.OpFloatSum | Q.OpFloatMean | Q.OpFloatBagMin | Q.OpFloatBagMax ->
      expect (coll Float) Float
  | Q.OpBrand _ | Q.OpUnbrand | Q.OpCast _ | Q.OpForeignUnary _ ->
      raise (Failed (p, "the producer does not type brands and foreign operators"))

let binary st p (b : Q.binary_op) t1 t2 =
  let both s result = unify st t1 s; unify st t2 s; result in
  match b with
  | Q.OpEqual -> unify st t1 t2; Bool
  | Q.OpRecConcat ->
      with_record st p t1 (fun k1 l1 ->
          with_record st p t2 (fun k2 l2 ->
              if k1 <> Q.Closed || k2 <> Q.Closed then
                raise (Failed (p, "an open record"));
              record (concat_fields l1 l2)))
  | Q.OpRecMerge ->
      with_record st p t1 (fun k1 l1 ->
          with_record st p t2 (fun k2 l2 ->
              if k1 <> k2 then raise (Failed (p, "an open and a closed record"));
              List.iter
                (fun (n, s) ->
                  match List.assoc_opt n l2 with
                  | Some s' -> unify st s s'
                  | None -> ())
                l1;
              coll (compound (Rec (k1, concat_fields l1 l2)))))
  | Q.OpAnd | Q.OpOr -> both Bool Bool
  | Q.OpLt | Q.OpLe -> both Nat Bool
  | Q.OpBagUnion | Q.OpBagDiff | Q.OpBagMin | Q.OpBagMax ->
      ignore (element st t1); unify st t1 t2; t1
  | Q.OpBagNth ->
      let e = element st t1 in
      unify st t2 Nat;
      either e Unit
  | Q.OpContains -> unify st t2 (coll t1); Bool
  | Q.OpStringConcat -> both String String
  | Q.OpStringJoin -> unify st t1 String; unify st t2 (coll String); String
  | Q.OpNatBinary _ -> both Nat Nat
  | Q.OpFloatBinary _ -> both Float Float
  | Q.OpFloatCompare _ -> both Float Bool
  | Q.OpForeignBinary _ ->
      raise (Failed (p, "the producer does not type foreign operators"))

let subplans : plan -> plan list = function
  | Q.NRAEnvGetConstant _ | Q.NRAEnvID | Q.NRAEnvEnv | Q.NRAEnvConst _ -> []
  | Q.NRAEnvUnop (_, a) | Q.NRAEnvMapEnv a | Q.NRAEnvProject (_, a)
  | Q.NRAEnvGroupBy (_, _, a) | Q.NRAEnvUnnest (_, _, a) -> [ a ]
  | Q.NRAEnvBinop (_, a, b) | Q.NRAEnvMap (a, b) | Q.NRAEnvMapProduct (a, b)
  | Q.NRAEnvProduct (a, b) | Q.NRAEnvSelect (a, b) | Q.NRAEnvDefault (a, b)
  | Q.NRAEnvEither (a, b) | Q.NRAEnvEitherConcat (a, b) | Q.NRAEnvApp (a, b)
  | Q.NRAEnvAppEnv (a, b) | Q.NRAEnvFlatMap (a, b)
  | Q.NRAEnvNaturalJoin (a, b) -> [ a; b ]
  | Q.NRAEnvJoin (a, b, c) -> [ a; b; c ]

let rec infer st constants env input (p : plan) =
  let go = infer st constants in
  let typed f = attempt st p ~otherwise:(fun () -> fresh st) f in
  let require f = attempt st p ~otherwise:ignore f in
  let element_of t =
    attempt st p ~otherwise:(fun () -> fresh st) (fun () -> element st t)
  in
  let node ?(types = []) ?(children = []) output =
    { plan = p; env; input; output; types; children }
  in
  match p with
  | Q.NRAEnvGetConstant s ->
      begin match List.assoc_opt s constants with
      | Some t -> node t
      | None -> node (typed (fun () -> raise (Failed (p, "unknown constant " ^ s))))
      end
  | Q.NRAEnvID -> node input
  | Q.NRAEnvEnv -> node env
  | Q.NRAEnvConst d -> node (typed (fun () -> type_of_data st p d))
  | Q.NRAEnvUnop (u, e1) ->
      let n1 = go env input e1 in
      let output = typed (fun () -> unary st p u n1.output) in
      node ~types:[ n1.output ] ~children:[ n1 ] output
  | Q.NRAEnvBinop (b, e1, e2) ->
      let n1 = go env input e1 in
      let n2 = go env input e2 in
      let output = typed (fun () -> binary st p b n1.output n2.output) in
      node ~types:[ n1.output; n2.output ] ~children:[ n1; n2 ] output
  | Q.NRAEnvApp (e1, e2) ->
      let n2 = go env input e2 in
      let n1 = go env n2.output e1 in
      node ~types:[ n2.output ] ~children:[ n1; n2 ] n1.output
  | Q.NRAEnvAppEnv (e1, e2) ->
      let n2 = go env input e2 in
      let n1 = go n2.output input e1 in
      node ~types:[ n2.output ] ~children:[ n1; n2 ] n1.output
  | Q.NRAEnvMap (e1, e2) ->
      let n2 = go env input e2 in
      let e = element_of n2.output in
      let n1 = go env e e1 in
      node ~types:[ e ] ~children:[ n1; n2 ] (coll n1.output)
  | Q.NRAEnvSelect (e1, e2) ->
      let n2 = go env input e2 in
      let e = element_of n2.output in
      let n1 = go env e e1 in
      require (fun () -> unify st n1.output Bool);
      node ~children:[ n1; n2 ] n2.output
  | Q.NRAEnvEither (e1, e2) ->
      let left, right =
        match repr input with
        | Compound { shape = Either (l, r); _ } -> l, r
        | _ ->
            let l = fresh st and r = fresh st in
            require (fun () -> unify st input (either l r));
            l, r
      in
      let n1 = go env left e1 in
      let n2 = go env right e2 in
      require (fun () -> unify st n1.output n2.output);
      node ~children:[ n1; n2 ] n1.output
  | Q.NRAEnvProduct (e1, e2) ->
      let n1 = go env input e1 in
      let n2 = go env input e2 in
      let output =
        typed (fun () ->
            let r1 = element st n1.output and r2 = element st n2.output in
            with_record st p r1 (fun k1 l1 ->
                with_record st p r2 (fun k2 l2 ->
                    if k1 <> Q.Closed || k2 <> Q.Closed then
                      raise (Failed (p, "an open record"));
                    coll (record (concat_fields l1 l2)))))
      in
      node ~types:[ n1.output; n2.output ] ~children:[ n1; n2 ] output
  | Q.NRAEnvGroupBy (group, keys, e1) ->
      let n1 = go env input e1 in
      let output =
        typed (fun () ->
            let row = element st n1.output in
            with_record st p row (fun _ l ->
                if not (subsequence keys (List.map fst l)) then
                  raise (Failed (p, Printf.sprintf
                                   "the keys [%s] are not a sorted part of the fields of %s"
                                   (String.concat "; " keys) (show_ty (record l))));
                coll (record (concat_fields (project l keys)
                                [ (group, coll row) ]))))
      in
      node ~types:[ n1.output ] ~children:[ n1 ] output
  | Q.NRAEnvMapProduct _ | Q.NRAEnvDefault _ | Q.NRAEnvEitherConcat _
  | Q.NRAEnvMapEnv _ | Q.NRAEnvFlatMap _ | Q.NRAEnvJoin _
  | Q.NRAEnvNaturalJoin _ | Q.NRAEnvProject _ | Q.NRAEnvUnnest _ ->
      let children = List.map (go env input) (subplans p) in
      node ~children
        (typed (fun () ->
             raise (Failed (p, "the checker refuses every " ^ operator_name p))))

(* Run the operators that waited for a record type. *)
let rec solve_waiting st =
  match st.waiting with
  | [] -> ()
  | waiting ->
      st.waiting <- [];
      let progress = ref false in
      List.iter
        (fun ((t, p, k) as w) ->
          match repr t with
          | Var _ -> st.waiting <- w :: st.waiting
          | t ->
              progress := true;
              attempt st p ~otherwise:ignore (fun () ->
                  match t with
                  | Compound { shape = Rec (kind, l); _ } -> k kind l
                  | t ->
                      raise (Failed (p, "a record is expected, not " ^ show_ty t))))
        waiting;
      if !progress then solve_waiting st
      else
        match st.waiting with
        | (_, p, _) :: _ ->
            attempt st p ~otherwise:ignore (fun () ->
                raise (Failed (p, "the fields of a record are never known")))
        | [] -> ()

let infer_plan st plan (constants : constant_types) =
  let constants = List.map (fun (n, t) -> (n, type_of_rtype t)) constants in
  let root = infer st constants (record []) Unit plan in
  solve_waiting st;
  root

(** {1 The annotation} *)

(* A variable that nothing constrains may be any type. *)
let rec convert t : Q.rtype_UU2080_ =
  match repr t with
  | Unit -> Q.Unit_UU2080_
  | Nat -> Q.Nat_UU2080_
  | Float -> Q.Float_UU2080_
  | Bool -> Q.Bool_UU2080_
  | String -> Q.String_UU2080_
  | Bottom -> Q.Bottom_UU2080_
  | Top -> Q.Top_UU2080_
  | Var _ -> Q.Unit_UU2080_
  | Compound c ->
      match c.converted with
      | Some r -> r
      | None ->
          let r =
            match c.shape with
            | Coll t -> Q.Coll_UU2080_ (convert t)
            | Either (a, b) -> Q.Either_UU2080_ (convert a, convert b)
            | Rec (k, l) ->
                Q.Rec_UU2080_ (k, List.map (fun (n, t) -> (n, convert t)) l)
          in
          c.converted <- Some r;
          r

let rec tann n : Q.tann =
  let types = List.map convert n.types in
  match n.children with
  | [] -> Q.TAnn0
  | [ a ] -> Q.TAnn1 (types, tann a)
  | [ a; b ] -> Q.TAnn2 (types, tann a, tann b)
  | _ -> assert false

(** [None]: no annotation was found. *)
let produce (plan : plan) (constants : constant_types) : annotation option =
  try
    let root = infer_plan (new_state ~recover:false) plan constants in
    Some (tann root, convert root.output)
  with _ -> None

(** What to give the checker when there is no annotation: no plan has a
    result of type bottom, so it is refused. *)
let none : annotation = (Q.TAnn0, Q.Bottom_UU2080_)

(** {1 Why a plan is refused} *)

(* The operators of the plan that the checker refuses whatever their types,
   with how many times each occurs. *)
let unsupported plan =
  let found = Hashtbl.create 8 in
  let rec go p =
    begin match p with
    | Q.NRAEnvMapProduct _ | Q.NRAEnvDefault _ | Q.NRAEnvEitherConcat _
    | Q.NRAEnvMapEnv _ | Q.NRAEnvFlatMap _ | Q.NRAEnvJoin _
    | Q.NRAEnvNaturalJoin _ | Q.NRAEnvProject _ | Q.NRAEnvUnnest _ ->
        let name = operator_name p in
        let n = Option.value ~default:0 (Hashtbl.find_opt found name) in
        Hashtbl.replace found name (n + 1)
    | _ -> ()
    end;
    List.iter go (subplans p)
  in
  go plan;
  List.sort compare (Hashtbl.fold (fun k n l -> (k, n) :: l) found [])

(* The extracted checker, on one operator with its types. *)
let accepts constants (n : node) =
  Q.nraenv_check (Q.enhanced_basic_model Q.bm) constants (tann n) n.plan
    (convert n.env) (convert n.input) (convert n.output)

(* A refused operator whose arguments are all accepted, under [n], which is
   refused. *)
let rec smallest_refused constants n =
  match List.find_opt (fun c -> not (accepts constants c)) n.children with
  | Some c -> smallest_refused constants c
  | None -> n

(* The failures of a plan, grouped: by operator, and for an [Either] by its two
   branches, which say what the translation from SQL was doing. *)
let summary failures =
  let groups = Hashtbl.create 8 in
  List.iter
    (fun (p, _) ->
      let key =
        match p with
        | Q.NRAEnvEither _ -> shorten 80 (Sql_compiler.string_of_nra (prune 3 p))
        | _ -> describe p
      in
      let n = Option.value ~default:0 (Hashtbl.find_opt groups key) in
      Hashtbl.replace groups key (n + 1))
    failures;
  Hashtbl.fold (fun k n l -> (k, n) :: l) groups []
  |> List.sort compare
  |> List.map (fun (k, n) -> Printf.sprintf "\n    %d at %s" n k)
  |> String.concat ""

(** Why [produce] gives no annotation for the plan, or one that the checker
    refuses; [None] if the checker accepts it.  Several lines: the first one
    names the operator at fault.  A plan without a type lists all the operators
    where the inference fails, grouped; a failure after the first one may be a
    consequence of an earlier one. *)
let explain (plan : plan) (constants : constant_types) : string option =
  let others =
    match unsupported plan with
    | [] -> ""
    | l ->
        "\n  operators of the plan that the checker does not support: "
        ^ String.concat ", " (List.map (fun (k, n) -> Printf.sprintf "%s (%d)" k n) l)
  in
  try
    let st = new_state ~recover:true in
    let root = infer_plan st plan constants in
    match List.rev st.failures with
    | (p, message) :: _ ->
        Some
          (Printf.sprintf
             "type inference fails at %s: %s\n  plan: %s\n  all the failures:%s%s"
             (describe p) message (fragment p) (summary st.failures) others)
    | [] ->
        let annotation, output = tann root, convert root.output in
        if Q.nraenv_check_top_raw (Q.enhanced_basic_model Q.bm) constants annotation
             plan (Q.Rec_UU2080_ (Q.Closed, [])) Q.Unit_UU2080_ output
        then None
        else
          let n = smallest_refused constants root in
          Some
            (Printf.sprintf
               "the checker refuses %s\n  environment: %s\n  input: %s\n  \
                arguments: %s\n  result: %s\n  plan: %s%s"
               (describe n.plan) (show_ty n.env) (show_ty n.input)
               (String.concat ", " (List.map (fun c -> show_ty c.output) n.children))
               (show_ty n.output) (fragment n.plan) others)
  with e -> Some ("the diagnostics failed: " ^ Printexc.to_string e ^ others)
