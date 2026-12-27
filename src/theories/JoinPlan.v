(** A join order from the sizes and the keys of the tables.

    [join_plan] proposes an order for the tables of a FROM list, for the
    parameter [plan] of JoinOrder.v.  Nothing is proved in this file and
    nothing has to be: the pass uses a proposal only when it is a permutation
    of the positions, and every permutation is sound.  This file decides speed
    only.

    The model is the textbook one (Selinger et al., Access path selection in a
    relational database management system, SIGMOD 1979), for the plans that the
    compiler generates: the tables of a FROM list are joined from left to
    right, each new table is read through a lookup on one equality with the
    tables before it or with the enclosing query, and scanned when there is no
    such equality.

    - The cost of an order is the number of rows read: for each table, one
      lookup for each row of the join of the tables before it, plus the rows
      that the lookup returns, plus the rows of the table itself, once, for
      the index that the lookup needs.  The index is not counted in a FROM
      list that uses a column of an enclosing query: such a list is evaluated
      once for each row of that query, and the index is built once.
    - The size of a join is the product of the sizes of its tables and of the
      selectivities of the conditions that only use these tables.
    - Selectivities: [a = b] is [1 / max (V a) (V b)], where [V a] is the number
      of distinct values of the column [a], known when a key says it (a primary
      key has as many values as its table has rows, a foreign key at most as
      many as the table that it refers to has rows); [a = constant] is
      [1 / V a]; 1/10
      when [V] is not known; 1/3 for another comparison; 1/2 for a condition
      with a subquery; [and] multiplies, [or] is [x + y - x y], [not] is
      [1 - x].
    - A table of unknown size has 1000 rows.
    - The cheapest order is searched among all orders, by dynamic programming
      on the sets of tables, up to [exhaustive_limit] tables, and one table
      after the other above.  Between two orders of the same cost, the choice
      does not depend on the order in which the FROM list was written.

    The constants are those of the paper: none was fitted on a benchmark. *)

Set Implicit Arguments.
From Stdlib Require Import Bool List Arith ZArith.
Require Import Qcert.Utils.FloatAdd.

From SQLFS Require Import BasicTacs BasicFacts ListFacts ListPermut ListSort
     OrderedSet FiniteSet FiniteBag FiniteCollection Join FlatData Tree Term
     Bool3 Formula Partition Sql SqlAlgebra.

From DBCert Require Import theories.JoinOrder.

Section Sec.

Hypothesis T : Tuple.Rcd.

Hypothesis relname : Type.
Hypothesis ORN : Oset.Rcd relname.

Import Tuple.

Notation attribute := (attribute T).
Arguments funterm {T}.
Arguments aggterm {T}.
Arguments Select_As {T}.
Arguments _Select_List {T}.
Arguments F_Dot {T}.
Arguments F_Constant {T}.
Arguments A_Expr {T}.
Arguments Sql_True {T}.
Arguments Sql_Pred {T}.
Arguments Sql_Quant {T}.
Arguments Sql_In {T}.
Arguments Sql_Exists {T}.

Notation query := (SqlAlgebra.query T relname).
Notation sql_formula := (Formula.sql_formula T query).
Notation setA := (Fset.set (A T)).

Variable basesort : relname -> Fset.set (Tuple.A T).

(** The predicates that are an equality. *)
Variable is_link : Tuple.predicate T -> bool.

(** What is known of the data.  [rows r] is the number of rows of the table
    [r].  [key r a] is a table that has one row for each value that the column
    [a] of the table [r] can take: [r] itself when [a] is its primary key, the
    table that [a] refers to when [a] is a foreign key. *)
Variable rows : relname -> option Z.
Variable key : relname -> attribute -> option relname.

Notation sort := (SqlAlgebra.sort basesort).

(** * Numbers *)

Local Notation "a *. b" := (float_mult a b) (at level 40, left associativity).
Local Notation "a /. b" := (float_div a b) (at level 40, left associativity).
Local Notation "a +. b" := (float_add a b) (at level 50, left associativity).
Local Notation "a -. b" := (float_sub a b) (at level 50, left associativity).

Definition fl (z : Z) : float := float_of_int z.
Definition fmin (a b : float) : float := if float_lt a b then a else b.
Definition fmax (a b : float) : float := if float_lt a b then b else a.

Definition tenth : float := float_one /. fl 10.
Definition third : float := float_one /. fl 3.
Definition half : float := float_one /. fl 2.
Definition default_rows : float := fl 1000.
Definition default_distinct : float := fl 10.

Definition table_rows (r : relname) : float :=
  match rows r with
  | Some n => fmax (fl n) float_one
  | None => default_rows
  end.

(** * The columns of a table of a FROM list *)

(** The table that an item of a FROM list reads and, for each of its
    attributes, the column that it renames. *)
Definition base_of (q : query) : option (relname * list (attribute * attribute)) :=
  match q with
  | Q_Table _ r => Some (r, nil)
  | Q_Pi (_Select_List sl) (Q_Table _ r) =>
    Some (r,
          flat_map
            (fun s =>
               match s with
               | Select_As (A_Expr (F_Dot a)) b => (b, a) :: nil
               | _ => nil
               end)
            sl)
  | _ => None
  end.

(** The number of distinct values of the attribute [a] of the item [q]. *)
Definition distinct_item (q : query) (a : attribute) : option float :=
  match base_of q with
  | Some (r, renaming) =>
    let column :=
        match find (fun p => Oset.eq_bool (OAtt T) (fst p) a) renaming with
        | Some p => snd p
        | None => a
        end in
    match key r column with
    | Some r' => Some (fmin (table_rows r) (table_rows r'))
    | None => None
    end
  | None => None
  end.

Definition distinct_in (l : list query) (a : attribute) : option float :=
  match find (fun q => a inS? sort q) l with
  | Some q => distinct_item q a
  | None => None
  end.

(** * Selectivities *)

Definition equality_selectivity (x y : option float) : float :=
  match x, y with
  | Some u, Some v => float_one /. fmax u v
  | Some u, None => float_one /. u
  | None, Some v => float_one /. v
  | None, None => tenth
  end.

Fixpoint selectivity (l : list query) (f : sql_formula) : float :=
  match f with
  | Sql_Conj And_F a b => selectivity l a *. selectivity l b
  | Sql_Conj Or_F a b =>
    let x := selectivity l a in
    let y := selectivity l b in
    x +. y -. x *. y
  | Sql_Not a => float_one -. selectivity l a
  | Sql_True _ => float_one
  | Sql_Pred _ p (A_Expr (F_Dot a) :: A_Expr (F_Dot b) :: nil) =>
    if is_link p then equality_selectivity (distinct_in l a) (distinct_in l b)
    else third
  | Sql_Pred _ p (A_Expr (F_Dot a) :: A_Expr (F_Constant _) :: nil) =>
    if is_link p then equality_selectivity (distinct_in l a) None else third
  | Sql_Pred _ p (A_Expr (F_Constant _) :: A_Expr (F_Dot a) :: nil) =>
    if is_link p then equality_selectivity (distinct_in l a) None else third
  | Sql_Pred _ p _ => if is_link p then tenth else third
  | Sql_Quant _ _ _ _ _ => half
  | Sql_In _ _ _ => half
  | Sql_Exists _ _ => half
  end.

(** * The size of an item of a FROM list *)

(** The tables under a selection. *)
Definition from_items (q : query) : list query :=
  match q with
  | Q_Sigma _ q' => join_spine q'
  | _ => join_spine q
  end.

(** The number of groups of a grouping on columns: the product of their
    numbers of distinct values, when they are known. *)
Fixpoint groups (l : list query) (g : list aggterm) : option float :=
  match g with
  | nil => Some float_one
  | A_Expr (F_Dot a) :: g' =>
    match distinct_in l a, groups l g' with
    | Some v, Some w => Some (v *. w)
    | _, _ => None
    end
  | _ => None
  end.

Fixpoint estimated_rows (q : query) : float :=
  match q with
  | Q_Empty_Tuple _ _ => float_one
  | Q_Table _ r => table_rows r
  | Q_Set op a b =>
    match op with
    | Union | UnionMax => estimated_rows a +. estimated_rows b
    | _ => estimated_rows a
    end
  | Q_NaturalJoin a b => estimated_rows a *. estimated_rows b
  | Q_Pi _ q' => estimated_rows q'
  | Q_Sigma f q' => estimated_rows q' *. selectivity (join_spine q') f
  | Q_Gamma _ g _ q' =>
    let n := estimated_rows q' in
    match g with
    | nil => float_one
    | _ :: _ =>
      match groups (from_items q') g with
      | Some v => fmin n v
      | None => n
      end
    end
  end.

(** * The conditions of a WHERE clause, seen from its FROM list *)

Record condition : Type :=
  mk_condition
    { c_tables : list nat;      (* the positions of the tables that it uses *)
      c_selectivity : float;
      c_equality : option (attribute * attribute) (* [a = b] on two columns *) }.

Fixpoint positions (p : query -> bool) (i : nat) (l : list query) : list nat :=
  match l with
  | nil => nil
  | q :: l' => if p q then i :: positions p (S i) l' else positions p (S i) l'
  end.

Definition condition_of (l : list query) (c : sql_formula) : condition :=
  let s := attributes_sql_f (free_variables_q basesort) c in
  mk_condition
    (positions (fun q => negb (Fset.is_empty _ (s interS sort q))) 0 l)
    (selectivity l c)
    (match c with
     | Sql_Pred _ p (A_Expr (F_Dot a) :: A_Expr (F_Dot b) :: nil) =>
       if is_link p then Some (a, b) else None
     | _ => None
     end).

(** The condition [c] uses a column that no table of [l] has: a column of an
    enclosing query. *)
Definition uses_enclosing (l : list query) (c : sql_formula) : bool :=
  existsb
    (fun a => negb (existsb (fun q => a inS? sort q) l))
    (Fset.elements _ (attributes_sql_f (free_variables_q basesort) c)).

(** The column of the item [q] that the equality [c] compares with a column
    of another table or of the enclosing query: a lookup key for [q]. *)
Definition key_of (q : query) (c : condition) : option attribute :=
  match c_equality c with
  | Some (a, b) =>
    let ia := a inS? sort q in
    let ib := b inS? sort q in
    if ia && negb ib then Some a
    else if ib && negb ia then Some b
    else None
  | None => None
  end.

(** * The cost of an order *)

(** The tables joined so far, the estimated number of rows of their join, the
    estimated number of rows read to compute it, and their order, last table
    first. *)
Record state : Type :=
  mk_state { s_set : list bool; s_rows : float; s_cost : float; s_order : list nat }.

Definition member (i : nat) (s : list bool) : bool := nth i s false.

Fixpoint add_member (t : nat) (s : list bool) : list bool :=
  match s, t with
  | nil, _ => nil
  | _ :: s', O => true :: s'
  | b :: s', S t' => b :: add_member t' s'
  end.

(** The number of rows that one lookup in the table [t] returns, when the
    tables of [set] come before it: the smallest of the lookups that the
    equalities allow, [None] when there is none and the table is scanned. *)
Definition lookup_rows (q : query) (n : float) (t : nat) (set : list bool)
           (cs : list condition) : option float :=
  fold_left
    (fun acc c =>
       if existsb (Nat.eqb t) (c_tables c)
          && forallb (fun i => Nat.eqb i t || member i set) (c_tables c)
       then
         match key_of q c with
         | Some a =>
           let b := n /. match distinct_item q a with
                         | Some v => v
                         | None => default_distinct
                         end in
           match acc with
           | Some b' => Some (fmin b b')
           | None => Some b
           end
         | None => acc
         end
       else acc)
    cs None.

(** [repeated]: the FROM list is evaluated once for each row of an enclosing
    query. *)
Definition extend (repeated : bool) (tables : list (query * float))
           (cs : list condition) (s : state) (t : nat) : state :=
  match nth_error tables t with
  | None => s
  | Some (q, n) =>
    let set := add_member t (s_set s) in
    let sel :=
        fold_left
          (fun acc c =>
             if existsb (Nat.eqb t) (c_tables c)
                && forallb (fun i => member i set) (c_tables c)
             then acc *. c_selectivity c
             else acc)
          cs float_one in
    let step :=
        match lookup_rows q n t (s_set s) cs with
        | Some b =>
          s_rows s *. (float_one +. b) +. (if repeated then float_zero else n)
        | None => s_rows s *. (float_one +. n)
        end in
    mk_state set (s_rows s *. n *. sel) (s_cost s +. step) (t :: s_order s)
  end.

(** [a] is cheaper than [b], by more than a rounding error. *)
Definition cheaper (a b : state) : bool :=
  float_lt (s_cost a) (s_cost b *. (float_one -. float_one /. fl 1000000000)).

(** * An order of the tables that does not depend on how the list is written *)

Definition first_attribute_lt (a b : query) : bool :=
  match Fset.elements _ (sort a), Fset.elements _ (sort b) with
  | x :: _, y :: _ =>
    match Oset.compare (OAtt T) x y with
    | Lt => true
    | _ => false
    end
  | nil, _ :: _ => true
  | _, _ => false
  end.

Definition item_lt (a b : query) : bool :=
  match base_of a, base_of b with
  | Some (r, _), Some (r', _) =>
    match Oset.compare ORN r r' with
    | Lt => true
    | Gt => false
    | Eq => first_attribute_lt a b
    end
  | Some _, None => true
  | None, Some _ => false
  | None, None => first_attribute_lt a b
  end.

Fixpoint insert_item (x : nat * query) (l : list (nat * query)) : list (nat * query) :=
  match l with
  | nil => x :: nil
  | y :: l' => if item_lt (snd x) (snd y) then x :: l else y :: insert_item x l'
  end.

Fixpoint number (i : nat) (l : list query) : list (nat * query) :=
  match l with
  | nil => nil
  | q :: l' => (i, q) :: number (S i) l'
  end.

Definition canonical (l : list query) : list nat :=
  map fst (fold_left (fun acc x => insert_item x acc) (number 0 l) nil).

(** * The search *)

Fixpoint same_set (a b : list bool) : bool :=
  match a, b with
  | nil, nil => true
  | x :: a', y :: b' => Bool.eqb x y && same_set a' b'
  | _, _ => false
  end.

(** One state for each set of tables: the cheapest. *)
Fixpoint keep (s : state) (level : list state) : list state :=
  match level with
  | nil => s :: nil
  | s' :: r =>
    if same_set (s_set s) (s_set s')
    then (if cheaper s s' then s :: r else s' :: r)
    else s' :: keep s r
  end.

Definition next_level (repeated : bool) (tables : list (query * float))
           (cs : list condition) (order : list nat) (level : list state)
  : list state :=
  fold_left
    (fun acc s =>
       fold_left
         (fun acc t =>
            if member t (s_set s) then acc
            else keep (extend repeated tables cs s t) acc)
         order acc)
    level nil.

Fixpoint search (repeated : bool) (tables : list (query * float))
         (cs : list condition) (order : list nat) (k : nat) (level : list state)
  : list state :=
  match k with
  | O => level
  | S k' =>
    search repeated tables cs order k' (next_level repeated tables cs order level)
  end.

(** Above [exhaustive_limit] tables: the table that costs least, at each
    step. *)
Fixpoint greedy (repeated : bool) (tables : list (query * float))
         (cs : list condition) (order : list nat) (k : nat) (s : state) : state :=
  match k with
  | O => s
  | S k' =>
    match filter (fun t => negb (member t (s_set s))) order with
    | nil => s
    | t0 :: r =>
      greedy repeated tables cs order k'
             (fold_left
                (fun best t =>
                   let e := extend repeated tables cs s t in
                   if cheaper e best then e else best)
                r (extend repeated tables cs s t0))
    end
  end.

Definition exhaustive_limit : nat := 10.

Definition join_plan (f : sql_formula) (l : list query) : option (list nat) :=
  match l with
  | nil => None
  | _ :: nil => None
  | _ :: _ :: _ =>
    let n := length l in
    let tables := map (fun q => (q, estimated_rows q)) l in
    let cs := map (condition_of l) (conjuncts f) in
    let repeated := existsb (uses_enclosing l) (conjuncts f) in
    let order := canonical l in
    let start := mk_state (repeat false n) float_one float_zero nil in
    if Nat.leb n exhaustive_limit
    then
      match search repeated tables cs order n (start :: nil) with
      | s :: nil => Some (rev (s_order s))
      | _ => None
      end
    else Some (rev (s_order (greedy repeated tables cs order n start)))
  end.

End Sec.
