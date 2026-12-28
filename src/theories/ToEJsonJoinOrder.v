(** * Compilation with the joins of the FROM lists in a better order

[query_join_order] (JoinOrder.v) reorders the chain of natural joins under a
[Q_Sigma] so that the tables that an equality of the WHERE clause links are
joined first.  The translation to NRAEnv checks the query that it is given, so
the reordered query is used only when it passes those checks.

This file adds, beside the functions of ToEJson.v and ToEJsonChecked.v, their
counterparts that translate the reordered query.  Those of ToEJson.v and
ToEJsonChecked.v are unchanged. *)

Require Import List String Bool Permutation Arith Lia.

Require Import Qcert.Utils.Utils.
Require Import Qcert.Data.DataSystem.
Require Import Qcert.NRAEnv.NRAEnvRuntime.
Require Import Qcert.NRAEnv.Typing.TNRAEnv.
Require Import Qcert.NRAEnv.Typing.TNRAEnvCheck.
Require Import Qcert.NRAEnv.Optim.NRAEnvUntypedOptimizer.
Require Import Qcert.Imp.ImpRuntime.
Require Import Qcert.Driver.CompLang.
Require Import Qcert.Driver.CompDriver.
Require Import Qcert.Driver.CompCorrectness.
Require Import Qcert.Driver.CompTypedCorrectness.
Require Import Qcert.Compiler.Enhanced.EnhancedRuntime.
Require Import Qcert.Compiler.Enhanced.EnhancedModel.
Require Import Qcert.Compiler.Enhanced.EnhancedCompiler.

From SQLFS Require Import OrderedSet FiniteSet FiniteBag FiniteCollection.
From SQLFS Require Import FlatData Tree Formula SqlAlgebra.
From SQLFS Require Import Values TuplesImpl GenericInstance SqlSyntax.

From SQLToNRACert Require Import TupleToData TnullTD InstanceToNRAEnv TnullIN.
From SQLToNRACert Require Import FormulaToNRAEnv QueryToNRAEnv.
From SQLToNRACert Require Import Plugins TnullQN.
Import QueryToNRAEnv.

From DBCert Require Import theories.ToEJson theories.InstanceTyping
     theories.ToEJsonChecked theories.JoinOrder.

(** The predicates that count as a link between two tables: the equality. *)
Definition is_eq_predicate (p : Tuple.predicate TNull) : bool :=
  match p with
  | SQLFS.data.proof_of_concept.Values.Predicate s => String.eqb s "="
  end.

Section ToEJsonJoinOrder.

  Variable basesort : relname -> Fset.set FAN.

  Local Notation tnull_AN := (@tnull_AN FAAC).
  Local Notation tnull_ATN := (@tnull_ATN FAAC).
  Local Notation tnull_FN := (@tnull_FN FAAC).

  Notation query_sqlalg := (SqlAlgebra.query TNull relname).
  Notation sql_query_to_alg := (SqlAlgebra.sql_query_to_alg (T:=TNull) basesort).
  Notation query_to_nraenv_top := (@query_to_nraenv_top _ _ tnull_frt tnull_TD tnull_SN tnull_EN tnull_AN tnull_FTN tnull_ATN (tnull_IN basesort) _ tnull_PN (tnull_FN basesort)).

  Notation weak_well_formed_q := (weak_well_formed_q (T:=TNull) basesort).
  Notation is_translatable_q := (@is_translatable_q _ ORN tnull_frt tnull_TD _ tnull_AN (tnull_IN basesort)).
  Notation well_formed_q := (well_formed_q (T:=TNull) basesort nil).
  Notation more_well_formed_q := (@more_well_formed_q _ ORN tnull_frt tnull_TD (tnull_IN basesort) nil).
  Notation is_complete_instance_q := (@is_complete_instance_q _ ORN _ tnull_TD).
  Notation is_complete_instance_f := (@FormulaToNRAEnv.is_complete_instance_f relname _ tnull_TD).

  (** An order proposed from outside for each FROM list (JoinOrder.v): the
  theorems of this file hold for any [plan]. *)
  Variable plan :
    sql_formula TNull (SqlAlgebra.query TNull relname) ->
    list (SqlAlgebra.query TNull relname) -> option (list nat).

  (** An order proposed from outside for the conditions of each WHERE clause,
  with the same guarantee. *)
  Variable conditions :
    sql_formula TNull (SqlAlgebra.query TNull relname) ->
    list (SqlAlgebra.query TNull relname) -> option (list nat).

  Notation query_join_order :=
    (@JoinOrder.query_join_order TNull relname basesort is_eq_predicate plan conditions).

  (** ** The reordered query reads the same relations *)

  Section Complete.

    Variable i : list (relname * Febag.bag (Fecol.CBag (CTuple TNull))).

    Notation complete := (is_complete_instance_q i).

    Lemma is_complete_join_chain (l:list query_sqlalg) :
      complete (join_chain l) = forallb (fun q => complete q) l.
    Proof.
      induction l as [ | q l IHl]; [reflexivity | ].
      destruct l as [ | q' l].
      - cbn [join_chain forallb]. symmetry. apply andb_true_r.
      - change (complete q && complete (join_chain (q' :: l))
                = complete q && forallb (fun q => complete q) (q' :: l)).
        rewrite IHl; reflexivity.
    Qed.

    Lemma forallb_permutation {A} (p : A -> bool) l l' :
      Permutation l l' -> forallb p l = forallb p l'.
    Proof.
      induction 1 as [ | x l l' H IH | x y l | l l' l'' H IH H' IH']; cbn [forallb].
      - reflexivity.
      - now rewrite IH.
      - now rewrite !andb_assoc, (andb_comm (p y)).
      - now rewrite IH.
    Qed.

    Lemma is_complete_reorder_sigma f (q:query_sqlalg) :
      complete (@reorder_sigma TNull relname basesort is_eq_predicate plan f q) = complete q.
    Proof.
      unfold reorder_sigma.
      rewrite is_complete_join_chain.
      rewrite <- (forallb_permutation _ _ _ (reorder_is_permutation _ _ _ _ _)).
      rewrite <- is_complete_join_chain.
      now rewrite join_chain_spine.
    Qed.

    (** The completeness of a formula is a test on each of its conjuncts, so
    it does not depend on their order. *)
    Notation complete_f :=
      (is_complete_instance_f (fun i q => is_complete_instance_q i q) i).

    Lemma is_complete_conjuncts f :
      complete_f f = forallb (fun c => complete_f c) (conjuncts f).
    Proof.
      induction f as [ [ | ] f1 IH1 f2 IH2 | f IH | | p l | qu p l q | s q | q ];
        try (cbn [conjuncts forallb]; symmetry; apply andb_true_r).
      cbn [conjuncts FormulaToNRAEnv.is_complete_instance_f].
      now rewrite forallb_app, IH1, IH2.
    Qed.

    Lemma is_complete_pair_up l :
      forallb (fun c => complete_f c) (pair_up l) = forallb (fun c => complete_f c) l.
    Proof.
      assert (H : forall (n : nat) l, (length l <= n)%nat ->
                forallb (fun c => complete_f c) (pair_up l)
                = forallb (fun c => complete_f c) l).
      { induction n as [ | n IHn]; intros [ | a [ | b r]] Hl; try reflexivity.
        - simpl in Hl. lia.
        - cbn [pair_up forallb FormulaToNRAEnv.is_complete_instance_f].
          rewrite IHn by (apply Nat.lt_le_incl, le_S_n; exact Hl).
          now rewrite andb_assoc. }
      now apply (H (length l)).
    Qed.

    Lemma is_complete_pair_rounds fuel l :
      forallb (fun c => complete_f c) (pair_rounds fuel l)
      = forallb (fun c => complete_f c) l.
    Proof.
      revert l. induction fuel as [ | n IHn]; intro l; [reflexivity | ].
      destruct l as [ | a [ | b r]]; try reflexivity.
      cbn [pair_rounds]. rewrite IHn. apply is_complete_pair_up.
    Qed.

    Lemma is_complete_conjunction l :
      complete_f (conjunction l) = forallb (fun c => complete_f c) l.
    Proof.
      unfold conjunction.
      rewrite <- (is_complete_pair_rounds (length l) l).
      destruct (pair_rounds (length l) l) as [ | c r]; [reflexivity | ].
      revert c.
      induction r as [ | d r IHr]; intros c.
      - cbn [fold_left forallb]. symmetry. apply andb_true_r.
      - cbn [fold_left]. rewrite IHr.
        cbn [forallb FormulaToNRAEnv.is_complete_instance_f].
        now rewrite andb_assoc.
    Qed.

    Lemma is_complete_reorder_conditions f (l:list query_sqlalg) :
      complete_f (@reorder_conditions TNull relname conditions f l) = complete_f f.
    Proof.
      unfold reorder_conditions.
      destruct (conditions f l) as [o| ]; [ | reflexivity].
      destruct (positions_ok (length (conjuncts f)) o) eqn:E; [ | reflexivity].
      rewrite is_complete_conjunction, (is_complete_conjuncts f).
      apply forallb_permutation, Permutation_sym.
      now apply positions_ok_permutation.
    Qed.

    (** The size of a part of a query is below the fuel. *)
    Local Ltac part_of :=
      first
        [ apply Nat.le_refl
        | apply Nat.le_add_r
        | match goal with
          | |- (_ <= S _)%nat => apply le_S; part_of
          | |- (_ <= _ + _)%nat =>
            eapply Nat.le_trans; [ | apply Nat.le_add_l]; part_of
          | |- (_ <= _ + _)%nat =>
            eapply Nat.le_trans; [ | apply Nat.le_add_r]; part_of
          end ].

    Local Ltac fuel Hn :=
      simpl in Hn; try apply le_S_n in Hn;
      eapply Nat.le_trans; [ | exact Hn]; part_of.

    Lemma is_complete_join_order_etc :
      forall n:nat,
        (forall q:query_sqlalg,
            (tree_size (tree_of_query q) <= n)%nat ->
            complete (query_join_order q) = complete q) /\
        (forall f,
            (tree_size (tree_of_sql_formula (@tree_of_query TNull relname) f) <= n)%nat ->
            is_complete_instance_f (fun i q => is_complete_instance_q i q) i
              (@sql_formula_join_order TNull relname basesort is_eq_predicate plan conditions f)
            = is_complete_instance_f (fun i q => is_complete_instance_q i q) i f).
    Proof.
      induction n as [ | n IHn]; split.
      - intros q Hn; destruct q; inversion Hn.
      - intros f Hn; destruct f; inversion Hn.
      - intros q Hn.
        destruct q as [ | r | op q1 q2 | q1 q2 | s q | f q | s g f q];
          rewrite query_join_order_unfold.
        + reflexivity.
        + reflexivity.
        + cbn [QueryToNRAEnv.is_complete_instance_q].
          f_equal; apply (proj1 IHn); fuel Hn.
        + cbn [QueryToNRAEnv.is_complete_instance_q].
          f_equal; apply (proj1 IHn); fuel Hn.
        + destruct s as [s].
          cbn [QueryToNRAEnv.is_complete_instance_q].
          apply (proj1 IHn); fuel Hn.
        + cbn [QueryToNRAEnv.is_complete_instance_q].
          rewrite is_complete_reorder_sigma, is_complete_reorder_conditions.
          f_equal; [apply (proj1 IHn) | apply (proj2 IHn)]; fuel Hn.
        + destruct s as [s].
          cbn [QueryToNRAEnv.is_complete_instance_q].
          f_equal; [apply (proj1 IHn) | apply (proj2 IHn)]; fuel Hn.
      - intros [ao f1 f2 | f | | p l | qu p l q | s q | q] Hn;
          cbn [sql_formula_join_order FormulaToNRAEnv.is_complete_instance_f].
        + f_equal; apply (proj2 IHn); fuel Hn.
        + apply (proj2 IHn); fuel Hn.
        + reflexivity.
        + reflexivity.
        + apply (proj1 IHn); fuel Hn.
        + apply (proj1 IHn); fuel Hn.
        + apply (proj1 IHn); fuel Hn.
    Qed.

    Lemma is_complete_query_join_order (q:query_sqlalg) :
      complete (query_join_order q) = complete q.
    Proof.
      apply (proj1 (is_complete_join_order_etc (tree_size (tree_of_query q)))).
      apply le_n.
    Qed.

  End Complete.

  (** ** The validated order *)

  (** The reordered query, when it passes the checks that the translation to
  NRAEnv needs; the query itself otherwise. *)
  Definition ordered_alg (qalg : query_sqlalg) : query_sqlalg :=
    let qord := query_join_order qalg in
    if is_translatable_q qord && well_formed_q qord && more_well_formed_q qord
    then qord else qalg.

  Lemma is_complete_ordered_alg i qalg :
    is_complete_instance_q i (ordered_alg qalg) = is_complete_instance_q i qalg.
  Proof.
    unfold ordered_alg; cbv zeta.
    destruct (_ && _); [apply is_complete_query_join_order | reflexivity].
  Qed.

  Lemma ordered_alg_checks qalg :
    is_translatable_q qalg = true ->
    well_formed_q qalg = true ->
    more_well_formed_q qalg = true ->
    is_translatable_q (ordered_alg qalg) = true /\
    well_formed_q (ordered_alg qalg) = true /\
    more_well_formed_q (ordered_alg qalg) = true.
  Proof.
    intros Ht Hw Hm. unfold ordered_alg; cbv zeta.
    destruct (is_translatable_q (query_join_order qalg) &&
              well_formed_q (query_join_order qalg) &&
              more_well_formed_q (query_join_order qalg)) eqn:H.
    - rewrite !andb_true_iff in H. tauto.
    - auto.
  Qed.

  (** ** The compile function without type check, as [sql_query_to_imp true] *)

  Definition sql_query_to_imp_ordered qsql :=
    if weak_well_formed_q qsql then
      let qalg := query_optim (sql_query_to_alg qsql) in
      if is_translatable_q qalg then
        if well_formed_q qalg then
          if more_well_formed_q qalg then
            let qnra := query_to_nraenv_top (ordered_alg qalg) in
            SuccessUpToImp (nraenv2imp_opt (Q_nraenv qnra))
          else
            Not_more_well_formed_sqlalg qalg
        else
          Not_well_formed_sqlalg qalg
      else
        Not_translatable_sqlalg qalg
    else
      Not_weak_well_formed_sqlcoq
  .

  Definition sql_query_to_js_ordered qsql :=
    match sql_query_to_imp_ordered qsql with
    | SuccessUpToImp q =>
      match imp2JS q with
      | Q_javascript s => Success s
      | _ => Compilation_nra_js_failed
      end
    | error => error
    end.

  (** ** The compile function behind the type check *)

  Definition sql_query_to_imp_checked_ordered (ann:annotation) qsql :=
    if weak_well_formed_q qsql then
      let qalg := query_optim (sql_query_to_alg qsql) in
      if is_translatable_q qalg then
        if well_formed_q qalg then
          if more_well_formed_q qalg then
            (* compiled when the check refuses: the output of
               [sql_query_to_imp false] *)
            let qnra := query_to_nraenv_top qalg in
            let qord := ordered_alg qalg in
            let qnorm := untyped_optim (query_to_nraenv_top qord) in
            let qimp :=
                if checked_plan basesort ann (query_relations qord) qnorm
                then nraenv2imp_opt (Q_nraenv qnorm)
                else nraenv2imp_no_opt (Q_nraenv qnra)
            in SuccessUpToImp qimp
          else
            Not_more_well_formed_sqlalg qalg
        else
          Not_well_formed_sqlalg qalg
      else
        Not_translatable_sqlalg qalg
    else
      Not_weak_well_formed_sqlcoq
  .

  Definition sql_query_to_js_checked_ordered (ann:annotation) qsql :=
    match sql_query_to_imp_checked_ordered ann qsql with
    | SuccessUpToImp q =>
      match imp2JS q with
      | Q_javascript s => Success s
      | _ => Compilation_nra_js_failed
      end
    | error => error
    end.

  (** The plan that is checked and the types of its constants. *)
  Definition sql_query_to_check_input_ordered qsql
    : option (nraenv * list (string*rtype₀)) :=
    if weak_well_formed_q qsql then
      let qalg := query_optim (sql_query_to_alg qsql) in
      if is_translatable_q qalg && well_formed_q qalg && more_well_formed_q qalg
      then
        let qord := ordered_alg qalg in
        Some (untyped_optim (query_to_nraenv_top qord),
              schema_types₀ basesort (query_relations qord))
      else None
    else None.

  (** Whether [sql_query_to_imp_checked_ordered] optimizes the query. *)
  Definition sql_query_accepted_ordered (ann:annotation) qsql : bool :=
    match sql_query_to_check_input_ordered qsql with
    | Some (qnorm, τc₀) =>
      nraenv_check_top_raw (m:=enhanced_basic_model) τc₀ (fst ann) qnorm
                           (Rec₀ Closed nil) Unit₀ (snd ann)
    | None => false
    end.

  Lemma sql_query_to_imp_checked_ordered_accepted ann qsql :
    sql_query_accepted_ordered ann qsql = true ->
    exists qnorm τc₀,
      sql_query_to_check_input_ordered qsql = Some (qnorm, τc₀) /\
      sql_query_to_imp_checked_ordered ann qsql
      = SuccessUpToImp (nraenv2imp_opt (Q_nraenv qnorm)).
  Proof.
    unfold sql_query_accepted_ordered, sql_query_to_check_input_ordered,
      sql_query_to_imp_checked_ordered, checked_plan.
    cbv zeta.
    destruct (weak_well_formed_q qsql); [ | discriminate].
    set (qalg := query_optim (sql_query_to_alg qsql)).
    destruct (is_translatable_q qalg); [ | discriminate].
    destruct (well_formed_q qalg); [ | discriminate].
    destruct (more_well_formed_q qalg); [ | discriminate].
    cbn [andb].
    intros H; rewrite H.
    eexists; eexists; split; reflexivity.
  Qed.

  Lemma sql_query_to_imp_checked_ordered_refused ann qsql :
    sql_query_accepted_ordered ann qsql = false ->
    sql_query_to_imp_checked_ordered ann qsql
    = sql_query_to_imp basesort false qsql.
  Proof.
    unfold sql_query_accepted_ordered, sql_query_to_check_input_ordered,
      sql_query_to_imp_checked_ordered, sql_query_to_imp, checked_plan.
    cbv zeta.
    destruct (weak_well_formed_q qsql); [ | reflexivity].
    set (qalg := query_optim (sql_query_to_alg qsql)).
    destruct (is_translatable_q qalg); [ | reflexivity].
    destruct (well_formed_q qalg); [ | reflexivity].
    destruct (more_well_formed_q qalg); [ | reflexivity].
    cbn [andb].
    intros H; rewrite H; reflexivity.
  Qed.

  Corollary sql_query_to_js_checked_ordered_refused ann qsql :
    sql_query_accepted_ordered ann qsql = false ->
    sql_query_to_js_checked_ordered ann qsql
    = sql_query_to_js basesort false qsql.
  Proof.
    intros H; unfold sql_query_to_js_checked_ordered, sql_query_to_js.
    rewrite (sql_query_to_imp_checked_ordered_refused _ _ H); reflexivity.
  Qed.

  (** ** The theorem *)

  Notation eval_sql_query_top i :=
    (eval_sql_query (T:=TNull) basesort
       (fun r => match Oset.find ORN r i with
                 | Some b => b
                 | None => emptysetBE
                 end) Bool3.unknown3 contains_nulls nil).

  Notation well_sorted_instance := (InstanceToNRAEnv.well_sorted_instance (IN:=tnull_IN basesort)).
  Notation well_typed_instance := (InstanceToNRAEnv.well_typed_instance (TD:=tnull_TD)).
  Notation instance_to_bindings := (InstanceToNRAEnv.instance_to_bindings (IN:=tnull_IN basesort)).

  (** The translation of the validated order computes the rows of the SQL
  query. *)
  Lemma ordered_alg_translation_is_sound qsql :
    weak_well_formed_q qsql = true ->
    let qalg := query_optim (sql_query_to_alg qsql) in
    is_translatable_q qalg = true ->
    well_formed_q qalg = true ->
    more_well_formed_q qalg = true ->
    forall i,
      well_sorted_instance i = true ->
      well_typed_instance i = true ->
      is_complete_instance_q i qalg = true ->
      match nraenv_eval_top brand_relation_brands
              (query_to_nraenv_top (ordered_alg qalg)) (instance_to_bindings i) with
      | Some (dcoll dq) =>
        Permutation (bagT_to_listD (eval_sql_query_top i qsql)) dq
      | _ => False
      end.
  Proof.
    intros HwfSQL qalg Htrans HwfAlg HmwfAlg i Hi Ti Tc.
    destruct (ordered_alg_checks qalg Htrans HwfAlg HmwfAlg) as [Htrans' [HwfAlg' HmwfAlg']].
    rewrite <- is_complete_ordered_alg in Tc.
    generalize (@query_to_nraenv_top_is_sound _ _ tnull_frt tnull_TD tnull_SN tnull_EN tnull_AN tnull_FTN tnull_ATN (tnull_IN basesort) _ tnull_PN (tnull_FN basesort) brand_relation_brands i Hi Ti (ordered_alg qalg) Tc Htrans' HwfAlg' HmwfAlg').
    case_eq (@nraenv_eval_top enhanced_foreign_runtime
            (@brand_relation_brands (@brand_model_relation enhanced_foreign_type bm))
            (query_to_nraenv_top (ordered_alg qalg))
            (@InstanceToNRAEnv.instance_to_bindings relname ORN enhanced_foreign_runtime tnull_TD
                                                    (tnull_IN basesort) i)).
    intros [ | | | | |dq| | | | | ]; auto.
    intros _. apply Permutation_trans, permutation_bagT_eq, Febag.equal_sym.
    assert (Hord : forall env,
               Febag.equal (Fecol.CBag (CTuple TNull))
                 (SqlAlgebra.eval_query (T:=TNull) basesort
                    (fun r => match Oset.find ORN r i with
                              | Some b => b
                              | None => emptysetBE
                              end) Bool3.unknown3 contains_nulls env (ordered_alg qalg))
                 (SqlAlgebra.eval_query (T:=TNull) basesort
                    (fun r => match Oset.find ORN r i with
                              | Some b => b
                              | None => emptysetBE
                              end) Bool3.unknown3 contains_nulls env qalg) = true).
    {
      intros env. unfold ordered_alg; cbv zeta.
      destruct (_ && _).
      - apply query_join_order_is_sound; exact contains_nulls_eq.
      - apply Febag.equal_refl.
    }
    erewrite Febag.equal_eq_1; [ | apply Hord].
    unfold qalg.
    erewrite Febag.equal_eq_1; [ |apply query_optim_is_sound; exact contains_nulls_eq].
    apply sql_query_to_alg_is_sound; auto.
    - exact contains_nulls_eq.
    - now apply well_sorted_instance_well_sorted_sql_table.
    - intros; contradiction.
  Qed.

  (** The statement of [sql_query_to_imp_checked_is_sound], for
  [sql_query_to_imp_checked_ordered]. *)
  Theorem sql_query_to_imp_checked_ordered_is_sound ann qsql :
    match sql_query_to_imp_checked_ordered ann qsql with
    | SuccessUpToImp (Q_imp_ejson qimp) =>
      let qalg := query_optim (sql_query_to_alg qsql) in
      forall i,
        well_sorted_instance i = true ->
        well_typed_instance i = true ->
        is_complete_instance_q i qalg = true ->
        match imp_ejson_eval_top brand_relation_brands (instance_to_bindings i) qimp with
        | Some (dcoll dq) => Permutation (bagT_to_listD (eval_sql_query_top i qsql)) dq
        | _ => False
        end
    | SuccessUpToImp _ => False
    | Not_weak_well_formed_sqlcoq => weak_well_formed_q qsql = false
    | Not_translatable_sqlalg _ => is_translatable_q (query_optim (sql_query_to_alg qsql)) = false
    | Not_well_formed_sqlalg _ => well_formed_q (query_optim (sql_query_to_alg qsql)) = false
    | Not_more_well_formed_sqlalg _ => more_well_formed_q (query_optim (sql_query_to_alg qsql)) = false
    | Compilation_nra_js_failed => False
    | Success _ => False
    end.
  Proof.
    generalize (sql_query_to_imp_no_opt_is_sound basesort qsql).
    unfold sql_query_to_imp_checked_ordered, sql_query_to_imp.
    case_eq (weak_well_formed_q qsql); intros HwfSQL; [ | trivial].
    cbv zeta.
    set (qalg := query_optim (sql_query_to_alg qsql)).
    case_eq (is_translatable_q qalg); intros Htrans; [ | trivial].
    case_eq (well_formed_q qalg); intros HwfAlg; [ | trivial].
    case_eq (more_well_formed_q qalg); intros HmwfAlg; [ | trivial].
    set (qnra := query_to_nraenv_top qalg).
    set (qord := ordered_alg qalg).
    set (qnra_ord := query_to_nraenv_top qord).
    destruct (checked_plan basesort ann (query_relations qord) (untyped_optim qnra_ord))
      eqn:Hcheck; [ | trivial].
    intros _.
    destruct (nraenv2imp_opt_yields_result (untyped_optim qnra_ord)) as [qimp Hopt].
    rewrite Hopt.
    intros i Hs Ht Hc.
    assert (Hc' : is_complete_instance_q i qord = true)
      by (unfold qord; now rewrite is_complete_ordered_alg).
    pose proof (checked_plan_correct basesort _ _ _ _ Hcheck Hopt i Hs Ht Hc') as Hchecked.
    pose proof (ordered_alg_translation_is_sound qsql HwfSQL Htrans HwfAlg HmwfAlg i Hs Ht Hc)
      as Hord.
    exact (result_transfer _ _ _ Hchecked Hord).
  Qed.

End ToEJsonJoinOrder.
