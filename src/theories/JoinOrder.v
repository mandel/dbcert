(** Join order on the SQL algebra of SQLFormalSemantics.

    [query_optim] leaves a FROM list as a right-nested chain of natural joins in
    the order in which the tables are written.  Under a [Q_Sigma], this pass
    reorders the chain so that each table is, when possible, linked by an
    equality of the WHERE clause to one of the tables before it.  The chain
    starts with the first table as written, or with the first table that has a
    filter when the first one has none and no filter is on its side
    ([first_table]).  A natural join is commutative and associative on bags, so
    any order is sound: the choice of the order (and of the predicates
    [is_link] that count as a link) only matters for speed.

    For the same reason the order can come from outside the pass: [plan]
    proposes, for a WHERE clause and the tables of its FROM list, the positions
    of the tables in the order wanted (JoinPlan.v computes one from the sizes
    and the keys of the tables).  The proposal is used when it is a permutation
    of the positions ([positions_ok]), and the rules above apply otherwise, so
    that nothing has to be proved about how it is computed.

    The conditions of the WHERE clause can be reordered in the same way: the
    AND of SQL is commutative and associative in three-valued logic, so any
    order of the conjuncts has the same truth value.  [conditions] proposes the
    positions of the conjuncts in the order wanted, and the clause is kept as
    written when the proposal is not a permutation of the positions. *)

Set Implicit Arguments.
From Stdlib Require Import Bool List Arith NArith Psatz Permutation.

From SQLFS Require Import BasicTacs BasicFacts ListFacts ListPermut ListSort
     OrderedSet FiniteSet FiniteBag FiniteCollection Join FlatData Tree Term
     Bool3 Formula Partition Sql SqlAlgebra.

Section Sec.

Hypothesis T : Tuple.Rcd.

Hypothesis relname : Type.
Hypothesis ORN : Oset.Rcd relname.


Import Tuple.

Notation attribute := (attribute T).
Notation tuple := (tuple T).
Arguments funterm {T}.
Arguments aggterm {T}.
Arguments Select_Star {T}.
Arguments Select_As {T}.
Arguments Select_List {T}.
Arguments _Select_List {T}.
Arguments Group_Fine {T}.
Arguments Group_By {T}.
Arguments F_Dot {T}.
Arguments A_Expr {T}.
Arguments Sql_True {T}.
Arguments Sql_Pred {T}.
Arguments Sql_Quant {T}.
Arguments Sql_In {T}.
Arguments Sql_Exists {T}.

Notation query := (SqlAlgebra.query T relname).
Notation sql_formula := (Formula.sql_formula T query).

Notation setA := (Fset.set (A T)).
Notation BTupleT := (Fecol.CBag (CTuple T)).
Notation bagT := (Febag.bag BTupleT).

Hypothesis basesort : relname -> Fset.set (Tuple.A T).
Hypothesis instance : relname -> bagT.
Hypothesis unknown : Bool.b (B T).
Hypothesis contains_nulls : tuple -> bool.
Hypothesis contains_nulls_eq : forall t1 t2, t1 =t= t2 -> contains_nulls t1 = contains_nulls t2.

(** Which predicates count as a link between two tables.  Soundness does not
    depend on it. *)
Variable is_link : Tuple.predicate T -> bool.

(** An order proposed from outside: for a WHERE clause and the tables of its
    FROM list, the positions of the tables in the order wanted, or [None] to
    leave the choice to the rules of this file.  Soundness does not depend on
    it either. *)
Variable plan : sql_formula -> list query -> option (list nat).

(** An order proposed from outside for the conditions: for a WHERE clause and
    the tables of its FROM list in their final order, the positions of the
    conjuncts of the clause (positions in [conjuncts]) in the order wanted, or
    [None] to keep the clause as it is.  Soundness does not depend on it
    either. *)
Variable conditions : sql_formula -> list query -> option (list nat).

Notation sort := (SqlAlgebra.sort basesort).
Notation eval_query := (SqlAlgebra.eval_query basesort instance unknown contains_nulls).
Notation eval_sql_formula := (Formula.eval_sql_formula unknown contains_nulls).
Notation natural_join_bag b1 b2 :=
  (Febag.mk_bag
     (Fecol.CBag (CTuple T))
     (natural_join_list T
        (Febag.elements (Fecol.CBag (CTuple T)) b1) (Febag.elements (Fecol.CBag (CTuple T)) b2))).

(** * The spine of a chain of joins *)

Fixpoint join_spine (q : query) : list query :=
  match q with
  | Q_NaturalJoin a b => a :: join_spine b
  | _ => q :: nil
  end.

Fixpoint join_chain (l : list query) : query :=
  match l with
  | nil => Q_Empty_Tuple _ _
  | q :: l' =>
    match l' with
    | nil => q
    | _ :: _ => Q_NaturalJoin q (join_chain l')
    end
  end.

Lemma join_spine_not_nil : forall q, join_spine q <> nil.
Proof. intro q; destruct q; discriminate. Qed.

Lemma join_chain_spine : forall q, join_chain (join_spine q) = q.
Proof.
  induction q as [ |r|op q1 IH1 q2 IH2|q1 IH1 q2 IH2|s q IH|f q IH|s aggs f q IH];
    try reflexivity.
  simpl. destruct (join_spine q2) eqn:E.
  - now destruct (join_spine_not_nil q2).
  - now rewrite IH2.
Qed.

(** * The equalities between attributes of a WHERE clause *)

Fixpoint formula_links (f : sql_formula) : list (attribute * attribute) :=
  match f with
  | Sql_Conj And_F f1 f2 => formula_links f1 ++ formula_links f2
  | Sql_Pred _ p (A_Expr (F_Dot a) :: A_Expr (F_Dot b) :: nil) =>
    if is_link p then (a, b) :: nil else nil
  | _ => nil
  end.

(** * The order *)

(** [q] is linked to a table whose sort is included in [s]. *)
Definition linked (links : list (attribute * attribute)) (s : setA) (q : query) : bool :=
  existsb
    (fun ab =>
       (fst ab inS? sort q) && (snd ab inS? s)
       || (snd ab inS? sort q) && (fst ab inS? s))
    links.

(** The first element of [l] that satisfies [p], and the other elements. *)
Fixpoint pick (p : query -> bool) (l : list query) : option (query * list query) :=
  match l with
  | nil => None
  | q :: l' =>
    if p q then Some (q, l')
    else match pick p l' with
         | Some (x, r) => Some (x, q :: r)
         | None => None
         end
  end.

Fixpoint order_rest (links : list (attribute * attribute)) (fuel : nat)
         (s : setA) (l : list query) : list query :=
  match fuel with
  | O => l
  | S n =>
    match l with
    | nil => nil
    | q0 :: l0 =>
      let next :=
          match pick (linked links s) l with
          | Some x => x
          | None => (q0, l0)
          end in
      fst next :: order_rest links n (s unionS sort (fst next)) (snd next)
    end
  end.

Definition order_joins (links : list (attribute * attribute)) (l : list query) : list query :=
  match l with
  | nil => nil
  | q :: r => q :: order_rest links (length r) (sort q) r
  end.

Lemma pick_permutation :
  forall p l x r, pick p l = Some (x, r) -> Permutation l (x :: r).
Proof.
  intros p l; induction l as [ |q l IHl]; intros x r H; simpl in H; [discriminate| ].
  destruct (p q).
  - injection H as <- <-. apply Permutation_refl.
  - destruct (pick p l) as [[y r']| ]; [ |discriminate].
    injection H as <- <-.
    apply Permutation_trans with (q :: y :: r').
    + apply perm_skip, IHl; reflexivity.
    + apply perm_swap.
Qed.

Lemma order_rest_permutation :
  forall links fuel s l, Permutation l (order_rest links fuel s l).
Proof.
  intros links fuel; induction fuel as [ |n IHn]; intros s l; simpl.
  - apply Permutation_refl.
  - destruct l as [ |q0 l0]; [apply Permutation_refl| ].
    set (next := match pick (linked links s) (q0 :: l0) with
                 | Some x => x
                 | None => (q0, l0)
                 end).
    assert (H : Permutation (q0 :: l0) (fst next :: snd next)).
    {
      unfold next.
      destruct (pick (linked links s) (q0 :: l0)) as [[x r]| ] eqn:E.
      - now apply pick_permutation in E.
      - apply Permutation_refl.
    }
    apply (Permutation_trans H), perm_skip, IHn.
Qed.

Lemma order_joins_permutation :
  forall links l, Permutation l (order_joins links l).
Proof.
  intros links [ |q r]; simpl.
  - apply Permutation_refl.
  - apply perm_skip, order_rest_permutation.
Qed.

(** * The first table *)

(** [order_joins] keeps the first table of the list, and the generated code
    scans it.  When that table has no filter of its own, [first_table] puts in
    front the first table that has one, if no filter is reachable from the
    first table without going through it: the filter then runs before the
    joins instead of after them.  Like the order of the others, this choice
    only matters for speed. *)

(** The conjuncts of a WHERE clause. *)
Fixpoint conjuncts (f : sql_formula) : list sql_formula :=
  match f with
  | Sql_Conj And_F f1 f2 => conjuncts f1 ++ conjuncts f2
  | _ => f :: nil
  end.

(** A conjunct that is a link between two tables of [l] joins them; every other
    conjunct is a filter. *)
Definition joins (l : list query) (f : sql_formula) : bool :=
  match f with
  | Sql_Pred _ p (A_Expr (F_Dot a) :: A_Expr (F_Dot b) :: nil) =>
    is_link p
    && existsb (fun q => a inS? sort q) l
    && existsb (fun q => b inS? sort q) l
    && negb (existsb (fun q => (a inS? sort q) && (b inS? sort q)) l)
  | _ => false
  end.

(** The attributes of each filter, with those that its subqueries take from
    the outside. *)
Definition filter_attributes (l : list query) (f : sql_formula) : list setA :=
  map (attributes_sql_f (free_variables_q basesort))
      (filter (fun c => negb (joins l c)) (conjuncts f)).

(** A filter mentions an attribute of [q]. *)
Definition filtered (fa : list setA) (q : query) : bool :=
  existsb (fun s => negb (Fset.is_empty _ (s interS sort q))) fa.

(** The tables of [l] that are linked to [s], directly or through one another. *)
Fixpoint reach (links : list (attribute * attribute)) (fuel : nat)
         (s : setA) (l : list query) : list query :=
  match fuel with
  | O => nil
  | S n =>
    match pick (linked links s) l with
    | Some (q, r) => q :: reach links n (s unionS sort q) r
    | None => nil
    end
  end.

Definition first_table (f : sql_formula) (l : list query) : list query :=
  match l with
  | nil => nil
  | a :: r =>
    let links := formula_links f in
    let fa := filter_attributes l f in
    if filtered fa a then l
    else
      match pick (filtered fa) (order_rest links (length r) (sort a) r) with
      | None => l
      | Some (b, r') =>
        if existsb (filtered fa) (reach links (length r') (sort a) r') then l
        else b :: a :: r'
      end
  end.

Lemma first_table_permutation :
  forall f l, Permutation l (first_table f l).
Proof.
  intros f [ |a r]; unfold first_table; [apply Permutation_refl| ].
  cbv zeta.
  destruct (filtered (filter_attributes (a :: r) f) a); [apply Permutation_refl| ].
  destruct (pick (filtered (filter_attributes (a :: r) f))
                 (order_rest (formula_links f) (length r) (sort a) r))
    as [[b r']| ] eqn:E; [ |apply Permutation_refl].
  destruct (existsb (filtered (filter_attributes (a :: r) f))
                    (reach (formula_links f) (length r') (sort a) r'));
    [apply Permutation_refl| ].
  apply pick_permutation in E.
  apply Permutation_trans with (a :: b :: r'); [ |apply perm_swap].
  apply perm_skip.
  exact (Permutation_trans (order_rest_permutation _ _ _ _) E).
Qed.

Lemma reorder_permutation :
  forall f l, Permutation l (order_joins (formula_links f) (first_table f l)).
Proof.
  intros f l.
  exact (Permutation_trans (first_table_permutation f l) (order_joins_permutation _ _)).
Qed.

(** * An order proposed from outside *)

Fixpoint nodupb (o : list nat) : bool :=
  match o with
  | nil => true
  | i :: r => negb (existsb (Nat.eqb i) r) && nodupb r
  end.

(** [o] lists each of the positions [0] to [n - 1] once. *)
Definition positions_ok (n : nat) (o : list nat) : bool :=
  Nat.eqb (length o) n && forallb (fun i => Nat.ltb i n) o && nodupb o.

Definition by_positions (l : list query) (o : list nat) : list query :=
  map (fun i => nth i l (Q_Empty_Tuple _ _)) o.

(** The order of the tables of a FROM list: the one that [plan] proposes when
    it is a permutation of the positions, the one of the rules otherwise. *)
Definition reorder (f : sql_formula) (l : list query) : list query :=
  match plan f l with
  | Some o =>
    if positions_ok (length l) o then by_positions l o
    else order_joins (formula_links f) (first_table f l)
  | None => order_joins (formula_links f) (first_table f l)
  end.

Lemma nodupb_NoDup : forall o, nodupb o = true -> NoDup o.
Proof.
  induction o as [ |i r IH]; simpl; intro H; [constructor| ].
  apply andb_true_iff in H. destruct H as [H1 H2].
  constructor; [ |now apply IH].
  intro Hin. apply negb_true_iff in H1.
  assert (existsb (Nat.eqb i) r = true) as K.
  { apply existsb_exists. exists i. split; [exact Hin|apply Nat.eqb_refl]. }
  congruence.
Qed.

Lemma map_nth_positions_from :
  forall (A : Type) (d : A) (l s : list A),
    map (fun i => nth i (s ++ l) d) (seq (length s) (length l)) = l.
Proof.
  intros A d l. induction l as [ |a l IH]; intro s; [reflexivity| ].
  simpl. rewrite app_nth2 by apply Nat.le_refl. rewrite Nat.sub_diag. simpl. f_equal.
  specialize (IH (s ++ a :: nil)). rewrite <- app_assoc, length_app in IH. simpl in IH.
  rewrite Nat.add_1_r in IH. exact IH.
Qed.

Lemma map_nth_positions :
  forall (A : Type) (d : A) (l : list A),
    map (fun i => nth i l d) (seq 0 (length l)) = l.
Proof. intros A d l. exact (map_nth_positions_from d l nil). Qed.

Lemma positions_ok_permutation :
  forall (A : Type) (d : A) (l : list A) o,
    positions_ok (length l) o = true ->
    Permutation l (map (fun i => nth i l d) o).
Proof.
  intros A d l o H. unfold positions_ok in H.
  rewrite !andb_true_iff in H. destruct H as [[H1 H2] H3].
  apply Nat.eqb_eq in H1. rewrite forallb_forall in H2.
  assert (Permutation o (seq 0 (length l))) as P.
  { apply NoDup_Permutation_bis.
    - now apply nodupb_NoDup.
    - rewrite length_seq, H1. apply Nat.le_refl.
    - intros i Hi. apply in_seq. split; [apply Nat.le_0_l| ].
      simpl. apply Nat.ltb_lt. now apply H2. }
  apply Permutation_trans with (map (fun i => nth i l d) (seq 0 (length l))).
  - rewrite map_nth_positions. apply Permutation_refl.
  - apply Permutation_map, Permutation_sym. exact P.
Qed.

Lemma by_positions_permutation :
  forall l o, positions_ok (length l) o = true -> Permutation l (by_positions l o).
Proof. intros l o H. now apply positions_ok_permutation. Qed.

Lemma reorder_is_permutation :
  forall f l, Permutation l (reorder f l).
Proof.
  intros f l. unfold reorder.
  destruct (plan f l) as [o| ]; [ |apply reorder_permutation].
  destruct (positions_ok (length l) o) eqn:E; [ |apply reorder_permutation].
  now apply by_positions_permutation.
Qed.

Definition reorder_sigma (f : sql_formula) (q : query) : query :=
  join_chain (reorder f (join_spine q)).

(** * The order of the conditions *)

(** One round of pairing: the formulas of [l] two by two, in the same order. *)
Fixpoint pair_up (l : list sql_formula) : list sql_formula :=
  match l with
  | a :: b :: r => Sql_Conj And_F a b :: pair_up r
  | _ => l
  end.

(** At most [fuel] rounds of pairing, until one formula is left. *)
Fixpoint pair_rounds (fuel : nat) (l : list sql_formula) : list sql_formula :=
  match fuel with
  | O => l
  | S n =>
    match l with
    | _ :: _ :: _ => pair_rounds n (pair_up l)
    | _ => l
    end
  end.

(** The formula whose conjuncts are those of [l], in the same order, as a
    balanced tree.  The front end nests a conjunction to the left, and the
    translation to NRAEnv copies each operand of an AND three or four times:
    in a chain of n conditions the first one is copied 3^(n-1) times, in a
    balanced tree no condition is copied more than 4^d times, where d is the
    depth of the tree: at most 4 n^2 times.  The optimizer shares the copies
    again, but it has to walk them first. *)
Definition conjunction (l : list sql_formula) : sql_formula :=
  match pair_rounds (length l) l with
  | nil => Sql_True _
  | c :: r => fold_left (Sql_Conj And_F) r c
  end.

(** The WHERE clause [f] over the tables [l], with its conjuncts in the order
    that [conditions] proposes when it is a permutation of the positions, and
    [f] itself otherwise. *)
Definition reorder_conditions (f : sql_formula) (l : list query) : sql_formula :=
  match conditions f l with
  | Some o =>
    if positions_ok (length (conjuncts f)) o
    then conjunction (map (fun i => nth i (conjuncts f) (Sql_True _)) o)
    else f
  | None => f
  end.

(** * The pass *)

Fixpoint query_join_order (q : query) : query :=
  match q with
  | Q_Set op q1 q2 => Q_Set op (query_join_order q1) (query_join_order q2)
  | Q_NaturalJoin q1 q2 => Q_NaturalJoin (query_join_order q1) (query_join_order q2)
  | Q_Pi s q => Q_Pi s (query_join_order q)
  | Q_Sigma f q =>
    let sql_formula_join_order :=
        (fix sql_formula_join_order (f : sql_formula) : sql_formula :=
           match f with
           | Sql_Conj a f1 f2 =>
             Sql_Conj a (sql_formula_join_order f1) (sql_formula_join_order f2)
           | Sql_Not f => Sql_Not (sql_formula_join_order f)
           | Sql_True _ => Sql_True _
           | Sql_Pred _ p l => Sql_Pred _ p l
           | Sql_Quant _ qtf p l sq => Sql_Quant _ qtf p l (query_join_order sq)
           | Sql_In _ s sq => Sql_In _ s (query_join_order sq)
           | Sql_Exists _ sq => Sql_Exists _ (query_join_order sq)
           end) in
    let f' := sql_formula_join_order f in
    let l := reorder f' (join_spine (query_join_order q)) in
    Q_Sigma (reorder_conditions f' l) (join_chain l)
  | Q_Gamma s aggs f q =>
    let sql_formula_join_order :=
        (fix sql_formula_join_order (f : sql_formula) : sql_formula :=
           match f with
           | Sql_Conj a f1 f2 =>
             Sql_Conj a (sql_formula_join_order f1) (sql_formula_join_order f2)
           | Sql_Not f => Sql_Not (sql_formula_join_order f)
           | Sql_True _ => Sql_True _
           | Sql_Pred _ p l => Sql_Pred _ p l
           | Sql_Quant _ qtf p l sq => Sql_Quant _ qtf p l (query_join_order sq)
           | Sql_In _ s sq => Sql_In _ s (query_join_order sq)
           | Sql_Exists _ sq => Sql_Exists _ (query_join_order sq)
           end) in
    Q_Gamma s aggs (sql_formula_join_order f) (query_join_order q)
  | _ => q
  end.

Fixpoint sql_formula_join_order (f : sql_formula) : sql_formula :=
  match f with
  | Sql_Conj a f1 f2 => Sql_Conj a (sql_formula_join_order f1) (sql_formula_join_order f2)
  | Sql_Not f => Sql_Not (sql_formula_join_order f)
  | Sql_True _ => Sql_True _
  | Sql_Pred _ p l => Sql_Pred _ p l
  | Sql_Quant _ qtf p l sq => Sql_Quant _ qtf p l (query_join_order sq)
  | Sql_In _ s sq => Sql_In _ s (query_join_order sq)
  | Sql_Exists _ sq => Sql_Exists _ (query_join_order sq)
  end.

Lemma query_join_order_unfold (q : query) :
  query_join_order q =
  match q with
  | Q_Set op q1 q2 => Q_Set op (query_join_order q1) (query_join_order q2)
  | Q_NaturalJoin q1 q2 => Q_NaturalJoin (query_join_order q1) (query_join_order q2)
  | Q_Pi s q => Q_Pi s (query_join_order q)
  | Q_Sigma f q =>
    Q_Sigma (reorder_conditions
               (sql_formula_join_order f)
               (reorder (sql_formula_join_order f)
                        (join_spine (query_join_order q))))
            (reorder_sigma (sql_formula_join_order f) (query_join_order q))
  | Q_Gamma s aggs f q =>
    Q_Gamma s aggs (sql_formula_join_order f) (query_join_order q)
  | _ => q
  end.
Proof. case q; reflexivity. Qed.

(** * Joins of bags *)

Lemma join_compatible_tuple_sym :
  forall t1 t2 : tuple, join_compatible_tuple T t1 t2 = join_compatible_tuple T t2 t1.
Proof.
  intros t1 t2. rewrite eq_bool_iff, !join_compatible_tuple_alt.
  split; intros H a H1 H2; symmetry; now apply H.
Qed.

Lemma mem_labels_join_tuple :
  forall (t1 t2 : tuple) a,
    a inS? labels T (join_tuple T t1 t2) =
    (a inS? labels T t1) || (a inS? labels T t2).
Proof.
  intros t1 t2 a. unfold join_tuple.
  now rewrite (Fset.mem_eq_2 _ _ _ (labels_mk_tuple _ _ _)), Fset.mem_union.
Qed.

Lemma natural_join_bag_comm :
  forall b1 b2 : bagT, natural_join_bag b1 b2 =BE= natural_join_bag b2 b1.
Proof.
  intros b1 b2. rewrite Febag.nb_occ_equal; intro t.
  rewrite !Febag.nb_occ_mk_bag.
  apply Oeset.permut_nb_occ. unfold natural_join_list.
  apply theta_join_list_comm.
  - apply join_compatible_tuple_sym.
  - intros x1 x2 H. now apply join_tuple_comm.
Qed.

Lemma natural_join_list_assoc :
  forall (l1 l2 l3 : list tuple) t,
    Oeset.nb_occ (OTuple T) t (natural_join_list T (natural_join_list T l1 l2) l3) =
    Oeset.nb_occ (OTuple T) t (natural_join_list T l1 (natural_join_list T l2 l3)).
Proof.
  intros l1 l2 l3 t. apply Oeset.permut_nb_occ. unfold natural_join_list.
  apply theta_join_list_assoc.
  - intros x1 x2 x3 H12 H23.
    rewrite join_compatible_tuple_alt in H12, H23.
    rewrite eq_bool_iff, !join_compatible_tuple_alt; split; intros H a Ha Hb.
    + rewrite mem_labels_join_tuple in Hb.
      case_eq (a inS? labels T x2); intro Ha2.
      * rewrite dot_join_tuple_1 by assumption. now apply H12.
      * rewrite Ha2, orb_false_l in Hb.
        rewrite dot_join_tuple_2 by assumption.
        rewrite <- (dot_join_tuple_1 T x1 x2) by assumption.
        apply H; [ |assumption]. now rewrite mem_labels_join_tuple, Ha.
    + rewrite mem_labels_join_tuple in Ha.
      case_eq (a inS? labels T x1); intro Ha1.
      * rewrite dot_join_tuple_1 by assumption.
        case_eq (a inS? labels T x2); intro Ha2.
        -- rewrite (H12 a Ha1 Ha2). now apply H23.
        -- rewrite (H a Ha1).
           ++ now apply dot_join_tuple_2.
           ++ now rewrite mem_labels_join_tuple, Hb, orb_true_r.
      * rewrite Ha1, orb_false_l in Ha.
        rewrite dot_join_tuple_2 by assumption. now apply H23.
  - intros x1 x2 x3 H12 H23.
    rewrite join_compatible_tuple_alt in H12.
    apply not_true_is_false; intro H.
    rewrite <- not_true_iff_false in H23; apply H23.
    rewrite join_compatible_tuple_alt in H |- *.
    intros a Ha Hb.
    rewrite <- (H a); [ |now rewrite mem_labels_join_tuple, Ha, orb_true_r|assumption].
    symmetry. case_eq (a inS? labels T x1); intro Ha1.
    + rewrite dot_join_tuple_1 by assumption. now apply H12.
    + now apply dot_join_tuple_2.
  - intros x1 x2 x3 H12.
    apply not_true_is_false; intro H.
    rewrite <- not_true_iff_false in H12; apply H12.
    rewrite join_compatible_tuple_alt in H |- *.
    intros a Ha Hb.
    rewrite (H a); [ |assumption|now rewrite mem_labels_join_tuple, Hb].
    now apply dot_join_tuple_1.
  - intros x1 x2 x3. apply Oeset.compare_eq_sym, join_tuple_assoc.
Qed.

Lemma natural_join_bag_eq :
  forall b1 b2 b1' b2' : bagT,
    b1 =BE= b1' -> b2 =BE= b2' -> natural_join_bag b1 b2 =BE= natural_join_bag b1' b2'.
Proof.
  intros b1 b2 b1' b2' H1 H2. rewrite Febag.nb_occ_equal in H1, H2 |- *; intro t.
  rewrite !Febag.nb_occ_mk_bag.
  apply natural_join_list_eq; intro u; now rewrite <- !Febag.nb_occ_elements.
Qed.

Lemma natural_join_bag_assoc :
  forall b1 b2 b3 : bagT,
    natural_join_bag (natural_join_bag b1 b2) b3 =BE=
    natural_join_bag b1 (natural_join_bag b2 b3).
Proof.
  intros b1 b2 b3. rewrite Febag.nb_occ_equal; intro t.
  rewrite !Febag.nb_occ_mk_bag.
  set (e1 := Febag.elements BTupleT b1).
  set (e2 := Febag.elements BTupleT b2).
  set (e3 := Febag.elements BTupleT b3).
  transitivity (Oeset.nb_occ (OTuple T) t
                  (natural_join_list T (natural_join_list T e1 e2) e3)).
  - apply natural_join_list_eq; intro u; [ |reflexivity].
    now rewrite <- Febag.nb_occ_elements, Febag.nb_occ_mk_bag.
  - rewrite natural_join_list_assoc.
    apply natural_join_list_eq; intro u; [reflexivity| ].
    now rewrite <- Febag.nb_occ_elements, Febag.nb_occ_mk_bag.
Qed.

Lemma natural_join_bag_swap :
  forall b1 b2 b3 : bagT,
    natural_join_bag b1 (natural_join_bag b2 b3) =BE=
    natural_join_bag b2 (natural_join_bag b1 b3).
Proof.
  intros b1 b2 b3.
  eapply Febag.equal_trans.
  { apply Febag.equal_sym, natural_join_bag_assoc. }
  eapply Febag.equal_trans.
  { apply natural_join_bag_eq; [apply natural_join_bag_comm|apply Febag.equal_refl]. }
  apply natural_join_bag_assoc.
Qed.

Lemma natural_join_bag_empty_tuple :
  forall b : bagT, natural_join_bag b (Febag.singleton BTupleT (empty_tuple T)) =BE= b.
Proof.
  intro b. rewrite Febag.nb_occ_equal; intro t.
  rewrite Febag.nb_occ_mk_bag.
  destruct (Febag.elements_singleton BTupleT (empty_tuple T)) as [t0 [H1 H2]].
  rewrite H2.
  assert (H3:forall l, Oeset.compare (mk_oelists (OTuple T)) (natural_join_list T l (t0 :: nil)) l = Eq).
  {
    induction l as [ |t1 l IHl]; auto.
    simpl. unfold d_join_list. simpl.
    replace (join_compatible_tuple T t1 t0) with true.
    - simpl. change (comparelA (Oeset.compare (OTuple T)) (natural_join_list T l (t0 :: nil)) l = Eq) in IHl.
      rewrite IHl.
      replace (Oeset.compare (OTuple T) (join_tuple T t1 t0) t1) with Eq; auto.
      symmetry.
      rewrite (Oeset.compare_eq_1 _ _ (join_tuple T t1 (empty_tuple _))).
      + apply join_tuple_empty_2.
      + now apply join_tuple_eq_2, Oeset.compare_eq_sym.
    - symmetry. unfold join_compatible_tuple.
      rewrite Fset.for_all_spec_alt. intros e He.
      rewrite (Fset.mem_eq_2 _ _ (emptysetS)) in He.
      + rewrite Fset.empty_spec in He. discriminate.
      + rewrite (Fset.equal_eq_1 _ _ _ (labels T t1 interS (emptysetS))).
        * rewrite Fset.equal_spec; intro a.
          now rewrite Fset.mem_inter, Fset.empty_spec, Bool.andb_false_r.
        * apply Fset.inter_eq_2. rewrite (Fset.equal_eq_1 _ _ _ (labels T (empty_tuple T))).
          -- apply labels_empty_tuple.
          -- now apply tuple_eq_labels, Oeset.compare_eq_sym.
  }
  rewrite (Oeset.nb_occ_eq_2 _ _ _ (Febag.elements BTupleT b)).
  - now rewrite <- Febag.nb_occ_elements.
  - apply H3.
Qed.

(** * Chains of joins in any order *)

Lemma eval_join_chain_cons :
  forall env q l,
    eval_query env (join_chain (q :: l)) =BE=
    natural_join_bag (eval_query env q) (eval_query env (join_chain l)).
Proof.
  intros env q [ |q' l].
  - apply Febag.equal_sym, natural_join_bag_empty_tuple.
  - apply Febag.equal_refl.
Qed.

Lemma eval_join_chain_permutation :
  forall env l l',
    Permutation l l' ->
    eval_query env (join_chain l') =BE= eval_query env (join_chain l).
Proof.
  intros env l l' H.
  induction H as [ |x l l' H IH|x y l|l l' l'' H IH H' IH'].
  - apply Febag.equal_refl.
  - eapply Febag.equal_trans; [apply eval_join_chain_cons| ].
    eapply Febag.equal_trans; [ |apply Febag.equal_sym, eval_join_chain_cons].
    apply natural_join_bag_eq; [apply Febag.equal_refl|exact IH].
  - assert (K : forall a b,
               eval_query env (join_chain (a :: b :: l)) =BE=
               natural_join_bag (eval_query env a)
                                (natural_join_bag (eval_query env b)
                                                  (eval_query env (join_chain l)))).
    {
      intros a b. eapply Febag.equal_trans; [apply eval_join_chain_cons| ].
      apply natural_join_bag_eq; [apply Febag.equal_refl|apply eval_join_chain_cons].
    }
    eapply Febag.equal_trans; [apply K| ].
    eapply Febag.equal_trans; [ |apply Febag.equal_sym, K].
    apply natural_join_bag_swap.
  - eapply Febag.equal_trans; [exact IH'|exact IH].
Qed.

Lemma sort_join_chain_cons :
  forall q l, sort (join_chain (q :: l)) =S= (sort q unionS sort (join_chain l)).
Proof.
  intros q [ |q' l].
  - simpl. rewrite Fset.equal_spec; intro a.
    now rewrite Fset.mem_union, Fset.empty_spec, orb_false_r.
  - apply Fset.equal_refl.
Qed.

Lemma mem_sort_join_chain_cons :
  forall a q l,
    a inS? sort (join_chain (q :: l)) =
    (a inS? sort q) || (a inS? sort (join_chain l)).
Proof.
  intros a q l.
  now rewrite (Fset.mem_eq_2 _ _ _ (sort_join_chain_cons q l)), Fset.mem_union.
Qed.

Lemma sort_join_chain_permutation :
  forall l l',
    Permutation l l' -> sort (join_chain l') =S= sort (join_chain l).
Proof.
  intros l l' H. rewrite Fset.equal_spec; intro a.
  induction H as [ |x l l' H IH|x y l|l l' l'' H IH H' IH'].
  - reflexivity.
  - now rewrite !mem_sort_join_chain_cons, IH.
  - rewrite !mem_sort_join_chain_cons, !orb_assoc.
    f_equal. apply orb_comm.
  - now rewrite IH', IH.
Qed.

Lemma reorder_sigma_is_sound :
  forall env f q, eval_query env (reorder_sigma f q) =BE= eval_query env q.
Proof.
  intros env f q. unfold reorder_sigma.
  eapply Febag.equal_trans;
    [apply eval_join_chain_permutation, reorder_is_permutation| ].
  rewrite join_chain_spine. apply Febag.equal_refl.
Qed.

Lemma sort_reorder_sigma :
  forall f q, sort (reorder_sigma f q) =S= sort q.
Proof.
  intros f q. unfold reorder_sigma.
  rewrite (Fset.equal_eq_1 _ _ _ _
             (sort_join_chain_permutation (reorder_is_permutation _ _))).
  rewrite join_chain_spine. apply Fset.equal_refl.
Qed.

(** * Conjunctions in any order *)

(** The AND of a list of truth values. *)
Definition all_true (l : list (Bool.b (B T))) : Bool.b (B T) :=
  fold_right (Bool.andb (B T)) (Bool.true (B T)) l.

Lemma all_true_app :
  forall l1 l2,
    all_true (l1 ++ l2) = Bool.andb (B T) (all_true l1) (all_true l2).
Proof.
  induction l1 as [ |b l1 IH]; intro l2; simpl.
  - now rewrite Bool.andb_true_l.
  - now rewrite IH, Bool.andb_assoc.
Qed.

Lemma all_true_permutation :
  forall l l', Permutation l l' -> all_true l = all_true l'.
Proof.
  intros l l' H.
  induction H as [ |x l l' H IH|x y l|l l' l'' H IH H' IH']; simpl.
  - reflexivity.
  - now rewrite IH.
  - now rewrite !Bool.andb_assoc, (Bool.andb_comm _ y).
  - now rewrite IH.
Qed.

Lemma eval_conjuncts :
  forall env f,
    eval_sql_formula eval_query env f =
    all_true (map (eval_sql_formula eval_query env) (conjuncts f)).
Proof.
  intros env f.
  assert (one : forall b : Bool.b (B T), b = all_true (b :: nil)).
  { intro b. simpl. now rewrite Bool.andb_comm, Bool.andb_true_l. }
  induction f as [ [ | ] f1 IH1 f2 IH2|f IH| |p l|qu p l q|s q|q];
    try apply one.
  cbn [conjuncts]. rewrite map_app, all_true_app, <- IH1, <- IH2. reflexivity.
Qed.

Lemma all_true_pair_up :
  forall env l,
    all_true (map (eval_sql_formula eval_query env) (pair_up l)) =
    all_true (map (eval_sql_formula eval_query env) l).
Proof.
  intro env.
  assert (H : forall n l, length l <= n ->
            all_true (map (eval_sql_formula eval_query env) (pair_up l)) =
            all_true (map (eval_sql_formula eval_query env) l)).
  { induction n as [ |n IH]; intros [ |a [ |b r]] Hl; try reflexivity.
    - simpl in Hl. lia.
    - cbn [pair_up map all_true fold_right].
      rewrite IH by (simpl in Hl; lia).
      change (eval_sql_formula eval_query env (Sql_Conj And_F a b))
        with (Bool.andb (B T) (eval_sql_formula eval_query env a)
                        (eval_sql_formula eval_query env b)).
      cbn [all_true fold_right]. now rewrite Bool.andb_assoc. }
  intro l. now apply (H (length l)).
Qed.

Lemma all_true_pair_rounds :
  forall env fuel l,
    all_true (map (eval_sql_formula eval_query env) (pair_rounds fuel l)) =
    all_true (map (eval_sql_formula eval_query env) l).
Proof.
  intros env fuel.
  induction fuel as [ |n IH]; intro l; [reflexivity| ].
  destruct l as [ |a [ |b r]]; try reflexivity.
  cbn [pair_rounds]. rewrite IH. apply all_true_pair_up.
Qed.

Lemma eval_conjunction :
  forall env l,
    eval_sql_formula eval_query env (conjunction l) =
    all_true (map (eval_sql_formula eval_query env) l).
Proof.
  intros env l. unfold conjunction.
  rewrite <- (all_true_pair_rounds env (length l) l).
  destruct (pair_rounds (length l) l) as [ |c r]; [reflexivity| ].
  revert c.
  induction r as [ |d r IH]; intro c.
  - simpl. now rewrite Bool.andb_comm, Bool.andb_true_l.
  - cbn [fold_left]. rewrite IH. cbn [map all_true fold_right].
    change (eval_sql_formula eval_query env (Sql_Conj And_F c d))
      with (Bool.andb (B T) (eval_sql_formula eval_query env c)
                      (eval_sql_formula eval_query env d)).
    now rewrite Bool.andb_assoc.
Qed.

Lemma reorder_conditions_is_sound :
  forall env f l,
    eval_sql_formula eval_query env (reorder_conditions f l) =
    eval_sql_formula eval_query env f.
Proof.
  intros env f l. unfold reorder_conditions.
  destruct (conditions f l) as [o| ]; [ |reflexivity].
  destruct (positions_ok (length (conjuncts f)) o) eqn:E; [ |reflexivity].
  rewrite eval_conjunction, (eval_conjuncts env f).
  apply all_true_permutation, Permutation_map, Permutation_sym.
  now apply positions_ok_permutation.
Qed.

(** * Soundness of the pass *)

Lemma sort_query_join_order :
  forall q, sort (query_join_order q) =S= sort q.
Proof.
  induction q as [ |r|op q1 IH1 q2 IH2|q1 IH1 q2 IH2|s q IH|f q IH|s aggs f q IH];
    rewrite query_join_order_unfold.
  - apply Fset.equal_refl.
  - apply Fset.equal_refl.
  - exact IH1.
  - rewrite Fset.equal_spec in IH1, IH2 |- *; intro a.
    simpl. now rewrite !Fset.mem_union, IH1, IH2.
  - apply Fset.equal_refl.
  - simpl SqlAlgebra.sort.
    rewrite (Fset.equal_eq_1 _ _ _ _ (sort_reorder_sigma _ _)).
    exact IH.
  - apply Fset.equal_refl.
Qed.

Lemma query_join_order_is_sound_etc :
  forall n,
    (forall env q,
        tree_size (tree_of_query q) <= n ->
        eval_query env (query_join_order q) =BE=
        eval_query env q) /\
    (forall env f,
    tree_size (tree_of_sql_formula (@tree_of_query T relname) f) <= n ->
    eval_sql_formula eval_query env (sql_formula_join_order f) =
    eval_sql_formula eval_query env f).
Proof.
  induction n as [ |n IHn]; split.
  - intros env q Hn; destruct q; inversion Hn.
  - intros env f Hn; destruct f; inversion Hn.
  - intros env q Hn.
    destruct q as [ |r|op q1 q2|q1 q2|s q|f q|s aggs f q].
    + (* Q_Empty_Tuple *)
      apply Febag.equal_refl.
    + (* Q_Table *)
      apply Febag.equal_refl.
    + (* Q_Set *)
      assert (IH1: eval_query env (query_join_order q1) =BE= eval_query env q1).
      { apply (proj1 IHn). simpl in Hn. lia. }
      assert (IH2: eval_query env (query_join_order q2) =BE= eval_query env q2).
      { apply (proj1 IHn). simpl in Hn. lia. }
      rewrite Febag.nb_occ_equal in IH1, IH2.
      rewrite Febag.nb_occ_equal; intro t.
      simpl.
      rewrite (Fset.equal_eq_1 _ _ _ _ (sort_query_join_order _)),
      (Fset.equal_eq_2 _ _ _ _ (sort_query_join_order _)).
      case (sort q1 =S?= sort q2); [ |reflexivity].
      destruct op; simpl.
      * rewrite 2 Febag.nb_occ_union, <- IH1, <- IH2; apply refl_equal.
      * rewrite 2 Febag.nb_occ_union_max, <- IH1, <- IH2; apply refl_equal.
      * rewrite 2 Febag.nb_occ_inter, <- IH1, <- IH2; apply refl_equal.
      * rewrite 2 Febag.nb_occ_diff, <- IH1, <- IH2; apply refl_equal.
    + (* Q_NaturalJoin *)
      rewrite query_join_order_unfold.
      apply natural_join_bag_eq; apply (proj1 IHn); simpl in Hn; lia.
    + (* Q_Pi *)
      simpl. rewrite !Febag.nb_occ_equal. intro t.
      unfold Febag.map. rewrite !Febag.nb_occ_mk_bag.
      apply (Oeset.nb_occ_map_eq_3 (OTuple _)).
      * intros x1 x2 H1 H2 H12. apply mk_tuple_eq_2. intros a Ha.
        case_eq (Oset.find (OAtt T) a s); try reflexivity.
        intros agg Hagg. now apply interp_aggterm_eq, env_t_eq_2.
      * intro x. rewrite <- !Febag.nb_occ_elements.
        revert x. apply Febag.nb_occ_eq_2.
        apply IHn. simpl in Hn. lia.
    + (* Q_Sigma *)
      rewrite query_join_order_unfold.
      simpl SqlAlgebra.eval_query. apply Febag.filter_eq.
      * eapply Febag.equal_trans; [apply reorder_sigma_is_sound| ].
        apply IHn. simpl in Hn. lia.
      * intros x1 x2 H1 H2. destruct IHn as [IHn1 IHn2].
        rewrite reorder_conditions_is_sound, IHn2.
        -- erewrite eval_f_eq; eauto.
        -- simpl in Hn. clear -Hn.
           assert (H:forall (x y:nat), S (x + y) <= S n -> x <= n) by (intros; lia).
           eauto.
    + (* Q_Gamma *)
      rewrite query_join_order_unfold, eval_query_unfold.
      change (eval_query env (Q_Gamma s aggs f q)) with
          (Febag.mk_bag BTupleT
        (map
           (fun l : list tuple =>
            projection T (env_g T env (Group_By aggs) l) (Select_List s))
           (filter
              (fun l : list tuple =>
               Bool.is_true (B T)
                 (eval_sql_formula eval_query (env_g T env (Group_By aggs) l) f))
              (@FlatData.make_groups T env
                 (Febag.elements BTupleT (eval_query env q)) (Group_By aggs))))).
      rewrite Febag.nb_occ_equal. intro t.
      rewrite !Febag.nb_occ_mk_bag.
      apply (Oeset.nb_occ_map_eq_2_3 (OLTuple T)).
      * intros l1 l2 H. apply projection_eq. apply env_g_eq_2.
        change (compare_OLA (OTuple T) l1 l2 = Eq) in H.
        now rewrite <- compare_list_t in H.
      * intro l. apply Oeset.nb_occ_filter_eq.
        -- intro l1. apply make_groups_eq_bag.
           ++ apply equiv_env_refl.
           ++ apply IHn. simpl in Hn. lia.
        -- intros l1 l2 _ H.
           transitivity (Bool.is_true (B T)
    (eval_sql_formula eval_query (env_g T env (Group_By aggs) l1)
       f)).
           ++ destruct IHn as [_ IH]. rewrite IH; auto.
              simpl in Hn. clear -Hn.
              assert (H:forall x y, (S (x + y) <= S n) -> (x <= n)) by (intros; lia).
              eauto.
           ++ erewrite eval_formula_eq; eauto.
              apply env_g_eq_2.
              change (compare_OLA (OTuple T) l1 l2 = Eq) in H.
              now rewrite <- compare_list_t in H.
  - intros env [ao f1 f2|f| |p aggs|qu p aggs q|s q|q] Hn.
    + (* Sql_Conj *)
      destruct IHn as [_ IH].
      simpl.
      case ao; simpl;
        rewrite !IH; try reflexivity; simpl in Hn; lia.
    + (* Sql_Not *)
      destruct IHn as [_ IH].
      simpl. rewrite IH; try reflexivity; simpl in Hn; lia.
    + (* Sql_True *)
      trivial.
    + (* Sql_Pred *)
      trivial.
    + (* Sql_Quant *)
      simpl. apply (interp_quant_eq _ (OTuple T)).
      * apply Oeset.nb_occ_permut. intro t. rewrite <- !Febag.nb_occ_elements.
        revert t. apply Febag.nb_occ_eq_2. apply IHn. simpl in Hn. clear -Hn.
        assert (H:forall x y, (S (S (S (x + y + 0))) <= S n) -> x <= n)
          by (intros; lia).
        eauto.
      * intros t1 t2 _ H.
        rewrite <- (Fset.elements_spec1 _ (labels T t1) (labels T t2));
          [ |now apply tuple_eq_labels].
        replace (map (dot T t2) ({{{labels T t1}}}))
          with (map (dot T t1) ({{{labels T t1}}})); auto.
        apply map_ext_in. intros a H1. apply Fset.in_elements_mem in H1.
        now apply tuple_eq_dot_alt.
    + (* Sql_In *)
      change (sql_formula_join_order (Sql_In query s q))
        with (Sql_In query s (query_join_order q)).
      rewrite !eval_sql_formula_unfold.
      apply (interp_quant_eq _ (OTuple T)).
      * apply Oeset.nb_occ_permut. intro t. rewrite <- !Febag.nb_occ_elements.
        revert t. apply Febag.nb_occ_eq_2. apply IHn. simpl in Hn. clear -Hn.
        assert (H:forall x y, S (S (S (y + (x + 0) + 0))) <= S n -> x <= n)
          by (intros; lia).
        eauto.
      * intros t1 t2 _ H.
        rewrite <- (Oeset.compare_eq_2 _ _ _ _ H).
        case (Oeset.compare (OTuple T) (projection T env (Select_List (_Select_List s))) t1); auto; now rewrite (contains_nulls_eq _ _ H).
    + (* Sql_Exists *)
      simpl. rewrite (Febag.is_empty_eq _ _ (eval_query env q)); auto.
      apply IHn. simpl in Hn. clear -Hn.
      assert (H:forall x, S (S (x + 0 + 0)) <= S n -> x <= n)
        by (intros; lia).
      eauto.
Qed.

Lemma query_join_order_is_sound :
  forall env q,
     eval_query env (query_join_order q) =BE=
     eval_query env q.
Proof.
  intros env q.
  destruct (query_join_order_is_sound_etc (tree_size (tree_of_query q))) as [H1 _].
  now apply H1.
Qed.

End Sec.
