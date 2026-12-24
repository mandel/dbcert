(** * Compilation through Q*cert's optimizer, behind a type check

[sql_query_to_imp_checked] optimizes a plan only when a checker accepts, with
the types that the caller proposes, the plan normalized by rewrites that are
proved without types. Otherwise it gives the output of
[sql_query_to_imp false].

It rests on three results of Q*cert: [nraenv_untyped_optim_top_default], a phase
of the NRAEnv optimizer proved without types; [nraenv_check_top_raw], a checker
of type annotations; and [compile_nraenv_to_imp_ejson_optim_typed_correct], by
which the optimizing path preserves the result of a typed plan. *)

Require Import List String Bool Permutation.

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

(** ** The three results of Q*cert, at dbcert's configuration *)

(** The logger is the one that the enhanced compiler gives to the typed
optimizer of NRAEnv. *)
Definition untyped_optim : nraenv -> nraenv :=
  @nraenv_untyped_optim_top_default enhanced_foreign_runtime foreign_nraenv_optimizer_logger.

Lemma untyped_optim_correct (p:nraenv) : nraenv_eq p (untyped_optim p).
Proof.
  apply nraenv_untyped_optim_top_default_correctness.
Qed.

Lemma optim_path_correct (q:nraenv) (q':imp_ejson) (τc:tbindings) (τout:rtype) :
  nraenv_type (m:=enhanced_basic_model) τc q (Rec Closed nil eq_refl) Unit τout ->
  nraenv2imp_opt (Q_nraenv q) = Q_imp_ejson q' ->
  forall c : bindings,
    bindings_type (rec_sort c) τc ->
    nraenv_eval_top brand_relation_brands q c
    = imp_ejson_eval_top brand_relation_brands c q'.
Proof.
  intros Ht Hq.
  exact (compile_nraenv_to_imp_ejson_optim_typed_correct config q q' τc τout Ht Hq).
Qed.

(** The annotation holds the types inside the plan and the type of its
result. The types of the constants are not part of it: they come from the
schema and the relations of the query. *)
Definition annotation : Set := (@tann enhanced_foreign_type * rtype₀)%type.

Section ToEJsonChecked.

  Variable basesort : relname -> Fset.set FAN.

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

  Definition checked_plan (ann:annotation) (rels:list relname) (qnorm:nraenv) : bool :=
    nraenv_check_top_raw (m:=enhanced_basic_model) (schema_types₀ basesort rels) (fst ann) qnorm
                         (Rec₀ Closed nil) Unit₀ (snd ann).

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

  Definition sql_query_to_js_checked (ann:annotation) qsql :=
    match sql_query_to_imp_checked ann qsql with
    | SuccessUpToImp q =>
      match imp2JS q with
      | Q_javascript s => Success s
      | _ => Compilation_nra_js_failed
      end
    | error => error
    end.

  (** ** The input of the type check, and its decision *)

  (** The plan that is checked and the types of its constants: what a producer
  of annotations needs. [None] when the query is refused before the check. *)
  Definition sql_query_to_check_input qsql : option (nraenv * list (string*rtype₀)) :=
    if weak_well_formed_q qsql then
      let qalg := query_optim (sql_query_to_alg qsql) in
      if is_translatable_q qalg && well_formed_q qalg && more_well_formed_q qalg
      then Some (untyped_optim (query_to_nraenv_top qalg),
                 schema_types₀ basesort (query_relations qalg))
      else None
    else None.

  (** Whether [sql_query_to_imp_checked] optimizes the query. *)
  Definition sql_query_accepted (ann:annotation) qsql : bool :=
    match sql_query_to_check_input qsql with
    | Some (qnorm, τc₀) =>
      nraenv_check_top_raw (m:=enhanced_basic_model) τc₀ (fst ann) qnorm
                           (Rec₀ Closed nil) Unit₀ (snd ann)
    | None => false
    end.

  (** The decision says which of the two outputs is given. *)
  Lemma sql_query_to_imp_checked_accepted ann qsql :
    sql_query_accepted ann qsql = true ->
    exists qnorm τc₀,
      sql_query_to_check_input qsql = Some (qnorm, τc₀) /\
      sql_query_to_imp_checked ann qsql
      = SuccessUpToImp (nraenv2imp_opt (Q_nraenv qnorm)).
  Proof.
    unfold sql_query_accepted, sql_query_to_check_input, sql_query_to_imp_checked, checked_plan.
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

  Lemma sql_query_to_imp_checked_refused ann qsql :
    sql_query_accepted ann qsql = false ->
    sql_query_to_imp_checked ann qsql = sql_query_to_imp basesort false qsql.
  Proof.
    unfold sql_query_accepted, sql_query_to_check_input, sql_query_to_imp_checked,
      sql_query_to_imp, checked_plan.
    cbv zeta.
    destruct (weak_well_formed_q qsql); [ | reflexivity].
    set (qalg := query_optim (sql_query_to_alg qsql)).
    destruct (is_translatable_q qalg); [ | reflexivity].
    destruct (well_formed_q qalg); [ | reflexivity].
    destruct (more_well_formed_q qalg); [ | reflexivity].
    cbn [andb].
    intros H; rewrite H; reflexivity.
  Qed.

  Corollary sql_query_to_js_checked_refused ann qsql :
    sql_query_accepted ann qsql = false ->
    sql_query_to_js_checked ann qsql = sql_query_to_js basesort false qsql.
  Proof.
    intros H; unfold sql_query_to_js_checked, sql_query_to_js.
    rewrite (sql_query_to_imp_checked_refused _ _ H); reflexivity.
  Qed.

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
    destruct (nraenv_check_top_raw_sound _ _ _ _ _ _ Hcheck)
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
