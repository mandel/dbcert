(** * Q*cert types for the SQL instances that dbcert gives to a compiled query

Q*cert proves its optimizers for plans that have a type, evaluated on
constants that have the matching types. For dbcert, the constants are the
relations of the instance, [instance_to_bindings i]. This file gives

- [schema_types₀] and [schema_types]: the types of a list of relations. They
  are computed from the schema alone ([basesort]), without an instance;
- [instance_to_bindings_typed]: a well formed instance has the types of the
  relations it holds;
- [instance_to_bindings_typed_iff]: it has the types of a list [rels] of
  relations exactly when it holds the relations of [rels] and no other;
- [nraenv_type_schema_weaken]: a plan that is typed with the relations of a
  query is typed with those of any instance that holds them. The instance may
  then hold other relations, about which the compiler knows nothing.

Encoding of a value ([TnullTD.value_to_data]), with its type:

<<
  SQL type      a value v         NULL                       type
  type_string   left (dstring v)  right (dstring "")         Either String String
  type_Z        left (dnat v)     right (dnat 0)             Either Nat Nat
  type_bool     left (dbool v)    right (dbool true)         Either Bool Bool
  type_float    left (dfloat v)   right (dfloat float_zero)  Either Float Float
>>

NULL is not [dright dunit], so a column does not have the type [Option τ],
which is [Either τ Unit]. *)

Require Import List String Bool Permutation.

Require Import Qcert.Utils.Utils.
Require Import Qcert.Data.DataSystem.
Require Import Qcert.cNRAEnv.cNRAEnvSystem.
Require Import Qcert.NRAEnv.NRAEnvRuntime.
Require Import Qcert.NRAEnv.Typing.TNRAEnv.
Require Import Qcert.Compiler.Enhanced.EnhancedModel.

From SQLFS Require Import OrderedSet FiniteSet FiniteBag FiniteCollection.
From SQLFS Require Import FlatData Formula SqlAlgebra.
From SQLFS Require Import Values TuplesImpl GenericInstance SqlSyntax.

From SQLToNRACert Require Import TupleToData TnullTD InstanceToNRAEnv TnullIN.
From SQLToNRACert Require Import FormulaToNRAEnv QueryToNRAEnv.

Import ListNotations.
Local Open Scope list_scope.

(** ** Types of the columns *)

Section ColumnTypes.
  Context {bm:brand_model}.

  Definition sql_type_to_rtype₀ (t:Values.type) : rtype₀ :=
    match t with
    | type_string => String₀
    | type_Z => Nat₀
    | type_bool => Bool₀
    | type_float => Float₀
    end.

  Definition sql_type_to_rtype (t:Values.type) : rtype :=
    match t with
    | type_string => RType.String
    | type_Z => Nat
    | type_bool => Bool
    | type_float => Float
    end.

  (** The type of a column: values on the left, NULL on the right. *)
  Definition column_type₀ (t:Values.type) : rtype₀ :=
    Either₀ (sql_type_to_rtype₀ t) (sql_type_to_rtype₀ t).

  Definition column_type (t:Values.type) : rtype :=
    Either (sql_type_to_rtype t) (sql_type_to_rtype t).

  Lemma column_type_proj t : proj1_sig (column_type t) = column_type₀ t.
  Proof. destruct t; reflexivity. Qed.

  Lemma value_to_data_typed (v:NullValues.value) :
    data_type (value_to_data v) (column_type (NullValues.type_of_value v)).
  Proof.
    destruct v as [[s | ]|[z | ]|[b | ]|[f | ]]; simpl;
      solve [apply dtleft; constructor | apply dtright; constructor].
  Qed.

  (** The type [Option τ] = [Either τ Unit] would be wrong for a column. *)
  Lemma null_not_option :
    ~ data_type (value_to_data (NullValues.Value_Z None)) (Option Nat).
  Proof.
    intros H; simpl in H; inversion H.
    match goal with
    | [ Hd : data_type (dnat _) ?τ, Hr : proj1_sig ?τ = Unit₀ |- _ ] =>
      assert (Hu : τ = Unit) by (apply rtype_fequal; exact Hr);
        rewrite Hu in Hd; inversion Hd
    end.
  Qed.

  (** ** Types of the relations *)

  Definition relation_columns {A} (f:Values.type -> A) (s:Fset.set FAN)
    : list (string*A) :=
    map (fun a => (TnullTD.attribute_to_string a, f (GenericInstance.type_of_attribute a)))
        (Fset.elements FAN s).

  Lemma domain_relation_columns {A} (f:Values.type -> A) s :
    domain (relation_columns f s)
    = map TnullTD.attribute_to_string (Fset.elements FAN s).
  Proof.
    unfold domain, relation_columns; rewrite map_map; reflexivity.
  Qed.

  Lemma relation_columns_sorted {A} (f:Values.type -> A) s :
    is_list_sorted ODT_lt_dec (domain (relation_columns f s)) = true.
  Proof.
    rewrite domain_relation_columns.
    apply is_list_sorted_Sorted_iff.
    apply (proj1 (TupleToData.Sorted_map_attribute_to_string_iff (TD:=tnull_TD) _)).
    apply (Fset.elements_spec3 _ s).
  Qed.

  (** [rec_sort] does nothing here ([relation_columns_sorted]), but it matters
  in the extracted code, where [attribute_to_string] is realized without the
  prefix that stands for the type of the attribute: the columns are then in
  the order of their types first, and a record type must be sorted by name. *)
  Definition relation_type₀ (s:Fset.set FAN) : rtype₀ :=
    Coll₀ (Rec₀ Closed (rec_sort (relation_columns column_type₀ s))).

  Definition relation_type (s:Fset.set FAN) : rtype :=
    Coll (Rec Closed (relation_columns column_type s)
              (relation_columns_sorted column_type s)).

  Lemma relation_type_proj s : proj1_sig (relation_type s) = relation_type₀ s.
  Proof.
    unfold relation_type, relation_type₀.
    rewrite (rec_sorted_id _ (relation_columns_sorted column_type₀ s)); simpl.
    do 2 f_equal.
    unfold relation_columns; rewrite map_map; simpl.
    apply map_ext; intros a; f_equal; apply column_type_proj.
  Qed.

  Lemma columns_typed (t:Tuple.tuple TNull) (l:list GenericInstance.attribute) :
    (forall a, In a l ->
               TupleToData.well_typed_attribute (TD:=tnull_TD) a t = true) ->
    Forall2 (fun d r => fst d = fst r /\ data_type (snd d) (snd r))
            (map (fun a => (TnullTD.attribute_to_string a,
                            value_to_data (Tuple.dot TNull t a))) l)
            (map (fun a => (TnullTD.attribute_to_string a,
                            column_type (GenericInstance.type_of_attribute a))) l).
  Proof.
    induction l as [ | a l IHl]; intros Ht; cbn [map]; constructor.
    - split; [reflexivity | ].
      specialize (Ht a (or_introl eq_refl)).
      apply (proj1 (TupleToData.well_typed_attribute_spec (TD:=tnull_TD) t a)) in Ht.
      change (NullValues.type_of_value (Tuple.dot TNull t a)
              = GenericInstance.type_of_attribute a) in Ht.
      cbn [snd]; rewrite <- Ht.
      apply value_to_data_typed.
    - apply IHl; intros x Hx; apply Ht; right; exact Hx.
  Qed.

  (** A well typed tuple is a record of the type of its relation. *)
  Lemma tuple_typed (s:Fset.set FAN) (t:Tuple.tuple TNull) :
    Fset.equal _ (Tuple.labels TNull t) s = true ->
    forallb (fun a => TupleToData.well_typed_attribute (TD:=tnull_TD) a t)
            (Fset.elements _ (Tuple.labels TNull t)) = true ->
    data_type (drec (TupleToData.tuple_as_dpairs (TD:=tnull_TD) t))
              (Rec Closed (relation_columns column_type s)
                   (relation_columns_sorted column_type s)).
  Proof.
    intros Hs Ht.
    apply dtrec_full.
    assert (Hel : Fset.elements FAN s = Fset.elements _ (Tuple.labels TNull t))
      by (symmetry; exact (Fset.elements_spec1 _ _ _ Hs)).
    unfold TupleToData.tuple_as_dpairs, Tuple.tuple_as_pairs, relation_columns.
    rewrite map_map, Hel.
    rewrite forallb_forall in Ht.
    exact (columns_typed t _ Ht).
  Qed.

End ColumnTypes.

(** ** Types of a schema *)

Section SchemaTypes.
  Context {bm:brand_model}.

  Variable basesort : relname -> Fset.set FAN.

  Notation well_sorted_instance :=
    (InstanceToNRAEnv.well_sorted_instance (IN:=tnull_IN basesort)).
  Notation well_typed_instance :=
    (InstanceToNRAEnv.well_typed_instance (TD:=tnull_TD)).
  Notation instance_to_bindings :=
    (InstanceToNRAEnv.instance_to_bindings (IN:=tnull_IN basesort)).
  Notation rname := TnullIN.relname_to_string.

  (** The types of the relations [rels], in the order in which Q*cert reads
  the constants. A relation may occur several times in [rels]. *)
  Definition schema_types₀ (rels:list relname) : list (string*rtype₀) :=
    rec_sort (map (fun r => (rname r, relation_type₀ (basesort r))) rels).

  Definition schema_types (rels:list relname) : tbindings :=
    rec_sort (map (fun r => (rname r, relation_type (basesort r))) rels).

  Lemma schema_types_proj rels :
    map (fun p => (fst p, proj1_sig (snd p))) (schema_types rels)
    = schema_types₀ rels.
  Proof.
    unfold schema_types, schema_types₀.
    rewrite map_rec_sort by (simpl; intros; reflexivity).
    rewrite map_map; cbn [fst snd].
    f_equal; apply map_ext; intros r; rewrite relation_type_proj; reflexivity.
  Qed.

  (** The raw types determine the types: this is what turns the [τc] that the
  soundness of a checker on raw types gives into [schema_types]. *)
  Lemma tbindings_proj_inj (l1 l2:tbindings) :
    map (fun p => (fst p, proj1_sig (snd p))) l1
    = map (fun p => (fst p, proj1_sig (snd p))) l2 ->
    l1 = l2.
  Proof.
    revert l2; induction l1 as [ | [s1 τ1] l1 IH]; intros [ | [s2 τ2] l2]; simpl;
      intros H; try discriminate; [reflexivity | ].
    injection H as Hs Hτ Hl.
    rewrite Hs, (rtype_fequal Hτ), (IH l2 Hl); reflexivity.
  Qed.

  Lemma schema_types_unique (τc:tbindings) rels :
    map (fun p => (fst p, proj1_sig (snd p))) τc = schema_types₀ rels ->
    τc = schema_types rels.
  Proof.
    intros H; apply tbindings_proj_inj; rewrite schema_types_proj; exact H.
  Qed.

  (** *** The instance has the types of its relations *)

  Theorem instance_to_bindings_typed i :
    well_sorted_instance i = true ->
    well_typed_instance i = true ->
    bindings_type (rec_sort (instance_to_bindings i)) (schema_types (map fst i)).
  Proof.
    unfold InstanceToNRAEnv.well_sorted_instance, InstanceToNRAEnv.well_typed_instance.
    rewrite andb_true_iff; intros [_ Hs] Ht.
    apply bindings_type_sort.
    unfold InstanceToNRAEnv.instance_to_bindings.
    rewrite map_map.
    rewrite forallb_forall in Hs, Ht.
    unfold bindings_type.
    induction i as [ | [r b] i IHi]; simpl; constructor.
    - split; [reflexivity | ]; simpl.
      apply dtcoll.
      unfold TupleToData.bagT_to_listD, TupleToData.listT_to_listD.
      specialize (Hs _ (or_introl eq_refl)); simpl in Hs.
      specialize (Ht _ (or_introl eq_refl)); simpl in Ht.
      unfold TupleToData.well_typed_list_tuple in Ht.
      rewrite forallb_forall in Hs, Ht.
      rewrite Forall_forall; intros d Hd.
      apply in_map_iff in Hd; destruct Hd as [t [Hd Hin]]; subst d.
      apply tuple_typed; [apply (Hs t Hin)|apply (Ht t Hin)].
    - apply IHi.
      + intros x Hx; apply Hs; right; exact Hx.
      + intros x Hx; apply Ht; right; exact Hx.
  Qed.

  (** *** Which lists of relations type the instance *)

  Lemma domain_schema_types rels :
    domain (schema_types rels) = insertion_sort ODT_lt_dec (map rname rels).
  Proof.
    unfold schema_types; rewrite domain_rec_sort; f_equal.
    unfold domain; rewrite map_map; reflexivity.
  Qed.

  Lemma in_domain_schema_types r rels :
    In (rname r) (domain (schema_types rels)) <-> In r rels.
  Proof.
    unfold schema_types; rewrite (drec_sort_equiv_domain _ (rname r)).
    unfold domain; rewrite map_map; simpl.
    rewrite in_map_iff; split.
    - intros [r' [Hr Hin]].
      apply TnullIN.relname_to_string_inj in Hr; subst; exact Hin.
    - intros Hin; exists r; auto.
  Qed.

  Lemma schema_types_lookup rels s :
    tdot (schema_types rels) s
    = if in_dec string_dec s (map rname rels)
      then Some (relation_type (basesort (Rel s)))
      else None.
  Proof.
    unfold tdot, edot, schema_types.
    rewrite assoc_lookupr_drec_sort.
    destruct (in_dec string_dec s (map rname rels)) as [Hin|Hin].
    - destruct (assoc_lookupr ODT_eqdec
                  (map (fun r => (rname r, relation_type (basesort r))) rels) s)
        as [τ | ] eqn:Hl.
      + apply assoc_lookupr_in in Hl.
        apply in_map_iff in Hl; destruct Hl as [[s'] [Hr _]].
        simpl in Hr; injection Hr as Hs Hτ; subst; reflexivity.
      + apply assoc_lookupr_none_nin in Hl.
        elim Hl; unfold domain; rewrite map_map; exact Hin.
    - apply assoc_lookupr_nin_none.
      unfold domain; rewrite map_map; exact Hin.
  Qed.

  (** [schema_types] only depends on the set of the relations. *)
  Lemma schema_types_ext rels1 rels2 :
    (forall r, In r rels1 <-> In r rels2) ->
    schema_types rels1 = schema_types rels2.
  Proof.
    intros H.
    assert (Hmap : forall rels,
               schema_types rels
               = map (fun s => (s, relation_type (basesort (Rel s))))
                     (insertion_sort ODT_lt_dec (map rname rels))).
    { intros rels; rewrite <- domain_schema_types.
      unfold domain; rewrite map_map.
      rewrite <- (map_id (schema_types rels)) at 1.
      apply map_ext_in; intros [s τ] Hin; simpl; f_equal.
      apply in_insertion_sort in Hin.
      apply in_map_iff in Hin; destruct Hin as [[s'] [Hr _]].
      simpl in Hr; injection Hr as Hs Hτ; subst; reflexivity. }
    rewrite !Hmap; f_equal.
    apply insertion_sort_equivlist; [apply ODT_lt_contr | ].
    intros s; rewrite !in_map_iff.
    split; intros [r [Hr Hin]]; exists r; split; auto; apply H; exact Hin.
  Qed.

  (** The instance has the types of [rels] exactly when its relations are those
  of [rels]: no weaker hypothesis allows one to use a fixed list of
  constants. *)
  Theorem instance_to_bindings_typed_iff i rels :
    well_sorted_instance i = true ->
    well_typed_instance i = true ->
    (bindings_type (rec_sort (instance_to_bindings i)) (schema_types rels)
     <-> (forall r, In r (map fst i) <-> In r rels)).
  Proof.
    intros Hs Ht.
    pose proof (instance_to_bindings_typed i Hs Ht) as Hi.
    split.
    - intros Hrels r.
      apply sorted_forall_same_domain in Hi.
      apply sorted_forall_same_domain in Hrels.
      rewrite <- (in_domain_schema_types r (map fst i)), <- (in_domain_schema_types r rels).
      rewrite <- Hi, <- Hrels; reflexivity.
    - intros Hrels; rewrite <- (schema_types_ext _ _ Hrels); exact Hi.
  Qed.

  Corollary instance_to_bindings_typed_perm i rels :
    well_sorted_instance i = true ->
    well_typed_instance i = true ->
    Permutation (map fst i) rels ->
    bindings_type (rec_sort (instance_to_bindings i)) (schema_types rels).
  Proof.
    intros Hs Ht Hp; apply instance_to_bindings_typed_iff; auto.
    intros r; split; apply Permutation_in; [ | symmetry]; exact Hp.
  Qed.

  (** The constants that the evaluation of a plan reads are normalized. *)
  Corollary instance_to_bindings_normalized i :
    well_sorted_instance i = true ->
    well_typed_instance i = true ->
    Forall (fun d => data_normalized brand_relation_brands (snd d))
           (rec_sort (instance_to_bindings i)).
  Proof.
    intros Hs Ht; eapply bindings_type_Forall_normalized.
    apply instance_to_bindings_typed; assumption.
  Qed.

  (** *** An instance may hold more relations than the query reads *)

  (** A plan reads the types of the constants by name only, so its type
  survives the addition of constants. *)
  Lemma nraenv_core_type_weaken (τc τc':tbindings) (q:nraenv_core) τenv τin τout :
    (forall s τ, tdot τc s = Some τ -> tdot τc' s = Some τ) ->
    nraenv_core_type (m:=enhanced_basic_model) τc q τenv τin τout ->
    nraenv_core_type (m:=enhanced_basic_model) τc' q τenv τin τout.
  Proof.
    intros H Hq; induction Hq; try solve [econstructor; eauto].
  Qed.

  Lemma nraenv_type_schema_weaken rels rels' (q:nraenv) τenv τin τout :
    incl rels rels' ->
    nraenv_type (m:=enhanced_basic_model) (schema_types rels) q τenv τin τout ->
    nraenv_type (m:=enhanced_basic_model) (schema_types rels') q τenv τin τout.
  Proof.
    intros Hincl; apply nraenv_core_type_weaken.
    intros s τ; rewrite !schema_types_lookup.
    destruct (in_dec string_dec s (map rname rels)) as [Hin | ]; [ | discriminate].
    destruct (in_dec string_dec s (map rname rels')) as [ | Hn]; [auto | ].
    elim Hn; apply (incl_map rname Hincl); exact Hin.
  Qed.

End SchemaTypes.

(** ** The relations of a query *)

Section QueryRelations.

  Notation query_sqlalg := (SqlAlgebra.query TNull relname).
  Notation is_complete_instance_q :=
    (@QueryToNRAEnv.is_complete_instance_q _ ORN _ tnull_TD).

  Section Formula.
    Variable query_relations : query_sqlalg -> list relname.

    Fixpoint formula_relations (f:sql_formula TNull query_sqlalg) : list relname :=
      match f with
      | @Sql_Conj _ _ _ f1 f2 => formula_relations f1 ++ formula_relations f2
      | @Sql_Not _ _ f1 => formula_relations f1
      | @Sql_True _ _ => nil
      | @Sql_Pred _ _ _ _ => nil
      | @Sql_Quant _ _ _ _ _ q => query_relations q
      | @Sql_In _ _ _ q => query_relations q
      | @Sql_Exists _ _ q => query_relations q
      end.
  End Formula.

  (** The relations of a query, those of its subqueries included, with
  repetitions. *)
  Fixpoint query_relations (q:query_sqlalg) : list relname :=
    match q with
    | @Q_Empty_Tuple _ _ => nil
    | @Q_Table _ _ r => [r]
    | @Q_Set _ _ _ q1 q2 => query_relations q1 ++ query_relations q2
    | @Q_NaturalJoin _ _ q1 q2 => query_relations q1 ++ query_relations q2
    | @Q_Pi _ _ _ q1 => query_relations q1
    | @Q_Sigma _ _ f q1 => query_relations q1 ++ formula_relations query_relations f
    | @Q_Gamma _ _ _ _ f q1 => query_relations q1 ++ formula_relations query_relations f
    end.

  (** An instance is complete for a query when it holds its relations. *)
  Lemma is_complete_instance_q_relations i :
    forall q, is_complete_instance_q i q = true ->
              incl (query_relations q) (map fst i).
  Proof.
    fix IHq 1.
    intros q.
    destruct q as [ | r|o q1 q2|q1 q2|[s] q1|f q1|[s] g f q1]; simpl; intros H.
    - intros r [].
    - intros r' [Hr|[]]; subst.
      apply Oset.mem_bool_true_iff in H; exact H.
    - apply andb_true_iff in H; destruct H; apply incl_app; apply IHq; assumption.
    - apply andb_true_iff in H; destruct H; apply incl_app; apply IHq; assumption.
    - apply IHq; assumption.
    - apply andb_true_iff in H; destruct H as [H1 H2]; apply incl_app;
        [apply IHq; assumption | ].
      clear H1; induction f; simpl in H2 |- *; try (intros ? []; fail).
      + apply andb_true_iff in H2; destruct H2; apply incl_app; auto.
      + auto.
      + apply IHq; assumption.
      + apply IHq; assumption.
      + apply IHq; assumption.
    - apply andb_true_iff in H; destruct H as [H1 H2]; apply incl_app;
        [apply IHq; assumption | ].
      clear H1; induction f; simpl in H2 |- *; try (intros ? []; fail).
      + apply andb_true_iff in H2; destruct H2; apply incl_app; auto.
      + auto.
      + apply IHq; assumption.
      + apply IHq; assumption.
      + apply IHq; assumption.
  Qed.

End QueryRelations.
