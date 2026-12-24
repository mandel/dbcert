(** * Compilation through Q*cert's optimizer, behind a type check

TEMPORARY SCAFFOLD. Three results of Q*cert that this file needs are not merged
yet. They are hypotheses of the section below, about abstract functions where
the function does not exist yet either: the theorem is an implication, and
nothing is assumed outside the section. Once Q*cert has them, the variables and
hypotheses become its definitions and lemmas, and the section goes away.

[sql_query_to_imp_checked] optimizes a plan only when a checker accepts, with
the types that the caller proposes, the plan normalized by rewrites that are
proved without types. Otherwise it gives the output of
[sql_query_to_imp false]. *)

Require Import List String Bool Permutation.

Require Import Qcert.Utils.Utils.
Require Import Qcert.Data.DataSystem.
Require Import Qcert.NRAEnv.NRAEnvRuntime.
Require Import Qcert.NRAEnv.Typing.TNRAEnv.
Require Import Qcert.Imp.ImpRuntime.
Require Import Qcert.Driver.CompLang.
Require Import Qcert.Driver.CompDriver.
Require Import Qcert.Driver.CompCorrectness.
Require Import Qcert.Compiler.Enhanced.EnhancedModel.
Require Import Qcert.Compiler.Enhanced.EnhancedCompiler.

From SQLFS Require Import OrderedSet FiniteSet FiniteBag FiniteCollection.
From SQLFS Require Import FlatData SqlAlgebra.
From SQLFS Require Import TuplesImpl GenericInstance SqlSyntax.

From SQLToNRACert Require Import TupleToData TnullTD InstanceToNRAEnv TnullIN.
From SQLToNRACert Require Import FormulaToNRAEnv QueryToNRAEnv.
From SQLToNRACert Require Import Plugins TnullQN.
Import QueryToNRAEnv.

From DBCert Require Import theories.ToEJson theories.InstanceTyping.

(** The optimizing path always ends in ImpEJson. *)
Lemma nraenv2imp_opt_yields_result q :
  exists q', nraenv2imp_opt (Q_nraenv q) = Q_imp_ejson q'.
Proof.
  unfold nraenv2imp_opt.
  eexists; reflexivity.
Qed.

(** The well-formedness proof inside a type does not matter. *)
Lemma nraenv_type_fequal (τc:tbindings) (e:nraenv) (τenv τenv' τin τin' τout:rtype) :
  proj1_sig τenv = proj1_sig τenv' ->
  proj1_sig τin = proj1_sig τin' ->
  nraenv_type (m:=enhanced_basic_model) τc e τenv τin τout ->
  nraenv_type (m:=enhanced_basic_model) τc e τenv' τin' τout.
Proof.
  intros Henv Hin H.
  apply rtype_fequal in Henv; apply rtype_fequal in Hin; subst; exact H.
Qed.

Lemma result_transfer (l:list data) (o o':option data) :
  o = o' ->
  match o with Some (dcoll dq) => Permutation l dq | _ => False end ->
  match o' with Some (dcoll dq) => Permutation l dq | _ => False end.
Proof.
  intros H; subst; trivial.
Qed.

Section ToEJsonChecked.

  Variable basesort : relname -> Fset.set FAN.

  (** ** What Q*cert will provide *)

  (** (N) The phase of the NRAEnv optimizer that is proved without types,
  [nraenv_untyped_optim_top] at dbcert's configuration. *)
  Variable untyped_optim : nraenv -> nraenv.
  Hypothesis untyped_optim_correct :
    forall p : nraenv, nraenv_eq p (untyped_optim p).

  (** (C) The checker of type annotations, [nraenv_check_top_raw] of
  [TNRAEnvCheck], with its soundness as it is stated there. *)
  Variable tann : Set.
  Variable check :
    list (string*rtype₀) -> tann -> nraenv -> rtype₀ -> rtype₀ -> rtype₀ -> bool.
  Hypothesis check_sound :
    forall (τc₀:list (string*rtype₀)) (a:tann) (e:nraenv) (τenv τin τout:rtype₀),
      check τc₀ a e τenv τin τout = true ->
      exists τc : tbindings,
        map (fun p => (fst p, proj1_sig (snd p))) τc = τc₀ /\
        exists (pfenv:wf_rtype₀ τenv = true)
               (pfin:wf_rtype₀ τin = true)
               (pfout:wf_rtype₀ τout = true),
          nraenv_type (m:=enhanced_basic_model) τc e
                      (exist _ τenv pfenv) (exist _ τin pfin) (exist _ τout pfout).

  (** (T) The optimizing path preserves the result of a typed plan. The
  configuration is dbcert's; the brand hierarchy is the one of the model. *)
  Hypothesis optim_path_correct :
    forall (q:nraenv) (q':imp_ejson) (τc:tbindings) (τout:rtype),
      nraenv_type (m:=enhanced_basic_model) τc q
                  (Rec Closed nil eq_refl) Unit τout ->
      nraenv2imp_opt (Q_nraenv q) = Q_imp_ejson q' ->
      forall c : bindings,
        bindings_type (rec_sort c) τc ->
        nraenv_eval_top brand_relation_brands q c
        = imp_ejson_eval_top brand_relation_brands c q'.

  (** ** The compile function *)

  Local Notation tnull_AN := (@tnull_AN FAAC).
  Local Notation tnull_ATN := (@tnull_ATN FAAC).
  Local Notation tnull_FN := (@tnull_FN FAAC).

  Notation sql_query_to_alg := (SqlAlgebra.sql_query_to_alg (T:=TNull) basesort).
  Notation query_to_nraenv_top := (@query_to_nraenv_top _ _ tnull_frt tnull_TD tnull_SN tnull_EN tnull_AN tnull_FTN tnull_ATN (tnull_IN basesort) _ tnull_PN (tnull_FN basesort)).

  Notation weak_well_formed_q := (weak_well_formed_q (T:=TNull) basesort).
  Notation is_translatable_q := (@is_translatable_q _ ORN tnull_frt tnull_TD _ tnull_AN (tnull_IN basesort)).
  Notation well_formed_q := (well_formed_q (T:=TNull) basesort nil).
  Notation more_well_formed_q := (@more_well_formed_q _ ORN tnull_frt tnull_TD (tnull_IN basesort) nil).

  (** The annotation holds the types inside the plan and the type of its
  result. The types of the constants are not part of it: they come from the
  schema and the relations of the query. *)
  Definition annotation : Set := (tann * rtype₀)%type.

  Definition checked_plan (ann:annotation) (rels:list relname) (qnorm:nraenv) : bool :=
    check (schema_types₀ basesort rels) (fst ann) qnorm (Rec₀ Closed nil) Unit₀ (snd ann).

  Definition sql_query_to_imp_checked (ann:annotation) qsql :=
    if weak_well_formed_q qsql then
      let qalg := query_optim (sql_query_to_alg qsql) in
      if is_translatable_q qalg then
        if well_formed_q qalg then
          if more_well_formed_q qalg then
            let qnra := query_to_nraenv_top qalg in
            let qnorm := untyped_optim qnra in
            let qimp :=
                if checked_plan ann (query_relations qalg) qnorm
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

  Notation eval_sql_query_top i :=
    (eval_sql_query (T:=TNull) basesort
       (fun r => match Oset.find ORN r i with
                 | Some b => b
                 | None => emptysetBE
                 end) Bool3.unknown3 contains_nulls nil).

  Notation well_sorted_instance := (InstanceToNRAEnv.well_sorted_instance (IN:=tnull_IN basesort)).
  Notation well_typed_instance := (InstanceToNRAEnv.well_typed_instance (TD:=tnull_TD)).
  Notation is_complete_instance_q := (@is_complete_instance_q _ ORN _ tnull_TD).
  Notation instance_to_bindings := (InstanceToNRAEnv.instance_to_bindings (IN:=tnull_IN basesort)).

  (** ** An accepted plan is compiled correctly

  The instance may hold relations that the query does not read. *)
  Lemma checked_plan_correct ann (q:SqlAlgebra.query TNull relname) (qnra:nraenv) (qimp:imp_ejson) :
    checked_plan ann (query_relations q) (untyped_optim qnra) = true ->
    nraenv2imp_opt (Q_nraenv (untyped_optim qnra)) = Q_imp_ejson qimp ->
    forall i,
      well_sorted_instance i = true ->
      well_typed_instance i = true ->
      is_complete_instance_q i q = true ->
      nraenv_eval_top brand_relation_brands qnra (instance_to_bindings i)
      = imp_ejson_eval_top brand_relation_brands (instance_to_bindings i) qimp.
  Proof.
    intros Hcheck Hopt i Hs Ht Hc.
    destruct (check_sound _ _ _ _ _ _ Hcheck)
      as [τc [Hτc [pfenv [pfin [pfout Htyp]]]]].
    apply schema_types_unique in Hτc; subst τc.
    apply (nraenv_type_schema_weaken basesort _ (map fst i)) in Htyp;
      [ | apply is_complete_instance_q_relations; exact Hc].
    apply (nraenv_type_fequal _ _ _ (Rec Closed nil eq_refl) _ Unit) in Htyp;
      [ | reflexivity | reflexivity].
    refine (eq_trans _ (optim_path_correct _ _ _ _ Htyp Hopt _
                          (instance_to_bindings_typed basesort i Hs Ht))).
    unfold nraenv_eval_top.
    apply untyped_optim_correct.
    - apply instance_to_bindings_normalized; assumption.
    - repeat constructor.
    - constructor.
  Qed.

  (** ** The theorem: the conclusion of [sql_query_to_imp_no_opt_is_sound] *)
  Theorem sql_query_to_imp_checked_is_sound ann qsql :
    match sql_query_to_imp_checked ann qsql with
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
    unfold sql_query_to_imp_checked, sql_query_to_imp.
    destruct (weak_well_formed_q qsql); [ | trivial].
    cbv zeta.
    set (qalg := query_optim (sql_query_to_alg qsql)).
    destruct (is_translatable_q qalg); [ | trivial].
    destruct (well_formed_q qalg); [ | trivial].
    destruct (more_well_formed_q qalg); [ | trivial].
    set (qnra := query_to_nraenv_top qalg).
    destruct (checked_plan ann (query_relations qalg) (untyped_optim qnra)) eqn:Hcheck;
      [ | trivial].
    destruct (nraenv2imp_opt_yields_result (untyped_optim qnra)) as [qimp Hopt].
    rewrite Hopt.
    destruct (nraenv2imp_no_opt (Q_nraenv qnra)) eqn:Hno; try contradiction.
    intros Hbase inst Hs Ht Hc.
    specialize (Hbase inst Hs Ht Hc).
    pose proof (checked_plan_correct _ _ _ _ Hcheck Hopt inst Hs Ht Hc) as Hchecked.
    pose proof (nraenv_to_imp_ejson_correct config qnra _ Hno (instance_to_bindings inst))
      as Hunopt.
    exact (result_transfer _ _ _ (eq_trans (eq_sym Hunopt) Hchecked) Hbase).
  Qed.

End ToEJsonChecked.
