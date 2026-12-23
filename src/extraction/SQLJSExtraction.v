(************************************************************************************)
(**                                                                                 *)
(**                             The DBCert Library                                  *)
(**                                                                                 *)
(**            LRI, CNRS & Université Paris-Sud, Université Paris-Saclay            *)
(**                                                                                 *)
(**                        Copyright 2016-2019 : FormalData                         *)
(**                                                                                 *)
(**         Authors: Véronique Benzaken                                             *)
(**                  Évelyne Contejean                                              *)
(**                  Mohammed Hachmaoui                                             *)
(**                  Chantal Keller                                                 *)
(**                                                                                 *)
(************************************************************************************)


(*** Extraction (inspired by Q*Cert QcertExtraction module) ***)

Require Extraction.
Extraction Language OCaml.

(* Q*cert extracts Coq strings as native OCaml strings since it moved to
   ExtrOcamlNativeString, and its realizers (float printing, JavaScript
   output) assume it.  Extract the same way so the two agree. *)
Require Import ExtrOcamlBasic ExtrOcamlNativeString ExtrOcamlNatInt ExtrOcamlZInt.
From Qcert Require Import FloatAdd ExtrOcamlFloatNatIntZInt.
Extraction Blacklist String List.

Require Import Qcert.Utils.Digits.
From Qcert Require Import TechRule DesignerRule.

Extract Inlined Constant PrimFloat.neg_infinity => "Float.neg_infinity".

(* Rocq 9: Corelib's Z.frexp reaches the extracted code, and through it
   the primitive PrimFloat.frshiftexp and the primitive 63-bit integers of
   Uint63.to_Z.  Without a realizer, extraction emits top-level "failwith"
   stubs that raise as soon as the module is loaded.

   Realize Z.frexp itself, so that no primitive integer is extracted.  The
   alternative, ExtrOCamlInt63, maps them onto the Rocq kernel's Uint63,
   whose representation is chosen for the word size of the machine Rocq
   was built on: under js_of_ocaml, where OCaml ints have 32 bits, its
   63-bit constants are truncated, and the kernel also needs OCaml threads.

   Z.frexp f is (m, to_Z se - 2101) where (m, se) = frshiftexp f, and
   frshiftexp returns (f, 0) on zeros, infinities and NaN, and otherwise
   OCaml's frexp with the exponent shifted by 2101 (FloatOps.shift). *)
Extract Constant FloatOps.Z.frexp =>
  "(fun f -> match Stdlib.classify_float f with
             | Stdlib.FP_zero | Stdlib.FP_infinite | Stdlib.FP_nan -> (f, -2101)
             | Stdlib.FP_normal | Stdlib.FP_subnormal -> Stdlib.frexp f)".

Extract Constant Digits.nat_to_string10 => "(fun x -> string_of_int x)".
(* Q*cert master prints integer constants as JavaScript BigInt literals
   through Z_to_string10, whose Coq definition goes through nat_to_digits
   and Nat.divmod, both linear in the value: a literal near max_int never
   finishes printing.  Z_to_string10 gives "0", the decimal digits, or "-"
   and the digits, exactly as string_of_int does on the native int that Z
   is extracted to. *)
Extract Constant Digits.Z_to_string10 => "(fun x -> string_of_int x)".

Extract Constant TechRule.tech_rule => "camp_rule".
Extract Constant DesignerRule.designer_rule => "camp_rule".
Extract Constant TechRule.tech_rule_to_camp_rule => "(fun fruntime x -> x)".
Extract Constant DesignerRule.designer_rule_to_camp_rule => "(fun fruntime x -> x)".

(* Our modules *)

From SQLFS Require Values.
Require ToEJson.

(* Q*cert's WebAssembly back end.  Q*cert realizes these with hand-written
   code in Qcert_lib that works on Qcert_lib's own extracted types, which are
   not the types of this extraction.  dbcert compiles to JavaScript and never
   takes the WebAssembly branch of the driver, so if it ever did, fail
   loudly rather than bridge the types unsafely. *)
Extract Constant Qcert.Translation.Lang.ImpEJsontoWasmAst.imp_ejson_to_wasm_ast =>
  "(fun _ -> failwith ""dbcert: the WebAssembly back end is not supported"")".

(* To bypass a bug in the extraction *)
Extract Constant Values.NullValues.FVal => "(Fset.build coq_OVal : value Fset.coq_Rcd)".

(* To remove typing information in attribute names.

   This replaces a function by one that is not it: [TnullTD.attribute_to_string]
   prefixes a digit for the type and is injective, which the proofs use, and
   this one gives the same field name to two attributes with the same name and
   different types.  It is harmless only if no two such attributes are fields
   of one record: a table row, the product of the FROM items of a SELECT (and
   the environment slice made from it) or the result of a select list.  Nested
   queries share no record, since the environment nests their slices
   (jsql/env/EnvToNRAEnv.v).  sql_check.ml, which every compilation goes
   through before the verified compiler, rejects the other queries.  Nothing
   proves that its check suffices. *)
Extract Constant TnullTD.attribute_to_string => "
fun a ->
  match Obj.magic a with
  | Attr_string s -> s
  | Attr_Z s -> s
  | Attr_bool s -> s
  | Attr_float s -> s
".

(* Flocq floats are exported as OCaml floats *)
Extract Constant OrderedSet.float_compare => "fun f1 f2 -> let c = Float.compare f1 f2 in if c = 0 then Eq else if c < 0 then Lt else Gt".

Extraction "extraction/sql_query_to_js.ml" ToEJson.sql_query_to_js ToEJson.sql_query_to_nra.
