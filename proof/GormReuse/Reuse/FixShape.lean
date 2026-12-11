import GormReuse.Reuse.Sound
import GormReuse.Reuse.Fix

/-!
# The programs the fix is proved for, and the fixed program

`Prog.Family` is the shape of the programs of `Fix.lean`. This file proves what
the fixed program is made of (`mem_fixedEntries`), and what the analyzer traces
each of its operands to: a parameter or a call of the original is its own root
(`mutableRoots_orig`), and a Session copy has none (`mutableRoots_session`).
`FixRemoves.lean` and `FixSame.lean` use them.
-/

namespace GormReuse.Reuse
open GormReuse.Gorm

/-- A program with no merge of a variable after an `if`, and no hand-off: calls
of chain methods and finishers on `*gorm.DB` values, in sequence and in `if`s,
built as go/ssa builds them (`WellFormed`). A discarded chain statement, which
the fix reassigns, is at the top of the function, and nothing reads what it
returns. -/
structure Prog.Family (p : Prog) : Prop where
  wf : p.WellFormed
  params_nodup : p.params.Nodup
  calls : ∀ e ∈ p.entries, ∃ c, e.op = .call c
  chain : ∀ e ∈ p.entries, ∀ c, e.op = .call c → c.cls = .branch ∧ c.body.isChain = true
  mutable : p.immutableParam = false
  discard_top : ∀ e ∈ p.entries, ∀ c, e.op = .call c → p.reassignable c = true → e.path = []
  discard_unread : ∀ e ∈ p.entries, ∀ c, e.op = .call c → p.reassignable c = true →
    ∀ e' ∈ p.entries, ∀ c', e'.op = .call c' → c'.recv ≠ c.dst

variable {p : Prog}

/-- The checks that `grmodel` makes of each generated program, so that the
theorems about the fix are held to programs that satisfy their hypotheses
(`Prog.family_sound`). -/
def Prog.family (p : Prog) : Bool :=
  p.wf && decide p.params.Nodup && !p.immutableParam
  && p.entries.all (fun e => match e.op with
      | .call c => c.cls == .branch && c.body.isChain
      | _ => false)
  && p.entries.all (fun e => match e.op with
      | .call c => !p.reassignable c || e.path == []
      | _ => true)
  && p.entries.all (fun e => match e.op with
      | .call c => !p.reassignable c || p.entries.all fun e' => match e'.op with
        | .call c' => c'.recv != c.dst
        | _ => true
      | _ => true)

theorem Prog.family_sound (h : p.family = true) : p.Family := by
  simp only [Prog.family, Bool.and_eq_true, decide_eq_true_eq, Bool.not_eq_true', List.all_eq_true]
    at h
  obtain ⟨⟨⟨⟨⟨hwf, hnd⟩, himm⟩, hch⟩, htop⟩, hunr⟩ := h
  have hcall : ∀ e ∈ p.entries, ∀ c, e.op = .call c → c.cls = .branch ∧ c.body.isChain = true := by
    intro e he c hop
    have := hch e he
    simpa [hop] using this
  refine ⟨Prog.wf_sound hwf, hnd, ?_, hcall, himm, ?_, ?_⟩
  · intro e he
    have := hch e he
    cases hop : e.op with
    | call c => exact ⟨c, rfl⟩
    | hand _ _ _ => simp [hop] at this
    | phi _ _ _ => simp [hop] at this
  · intro e he c hop hid
    have := htop e he
    simpa [hop, hid] using this
  · intro e he c hop hid e' he' c' hop'
    have := hunr e he
    simp only [hop, hid, Bool.not_true, Bool.false_or] at this
    have := List.all_eq_true.1 this e' he'
    simpa [hop'] using this

/-! ### The calls of the program -/

theorem Prog.mem_calls {e : Entry} {c : Call} : (e, c) ∈ p.calls ↔ e ∈ p.entries ∧ e.op = .call c := by
  unfold Prog.calls
  simp only [List.mem_filterMap]
  constructor
  · rintro ⟨e', he', h⟩
    cases hop : e'.op with
    | call c' =>
      simp only [hop, Option.some.injEq, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl⟩ := h
      exact ⟨he', hop⟩
    | hand => simp [hop] at h
    | phi => simp [hop] at h
  · rintro ⟨he, hop⟩
    exact ⟨e, he, by simp [hop]⟩

theorem Prog.mem_usesOf {r : Val} {e : Entry} {c : Call} :
    (e, c) ∈ p.usesOf r ↔ e ∈ p.entries ∧ e.op = .call c ∧ c.recv = r := by
  unfold Prog.usesOf
  simp only [List.mem_filter, Prog.mem_calls, beq_iff_eq, and_assoc]

theorem Prog.mem_reassigned {r : Val} {e : Entry} {c : Call} :
    (e, c) ∈ p.reassigned r ↔
      e ∈ p.entries ∧ e.op = .call c ∧ c.recv = r ∧ p.reassignable c = true := by
  unfold Prog.reassigned
  simp only [List.mem_filter, Prog.mem_usesOf, and_assoc]

theorem Prog.calls_pairwise (h : p.WellFormed) :
    p.calls.Pairwise (fun a b => a.1.pos < b.1.pos) := by
  unfold Prog.calls
  refine List.Pairwise.filterMap _ ?_ h.1
  intro a a' hlt b hb b' hb'
  cases hopa : a.op with
  | call c =>
    cases hopa' : a'.op with
    | call c' =>
      simp only [hopa, hopa', Option.some.injEq] at hb hb'
      subst hb hb'
      exact hlt
    | hand _ _ _ => simp [hopa'] at hb'
    | phi _ _ _ => simp [hopa'] at hb'
  | hand _ _ _ => simp [hopa] at hb
  | phi _ _ _ => simp [hopa] at hb

theorem Prog.usesOf_pairwise (h : p.WellFormed) (r : Val) :
    (p.usesOf r).Pairwise (fun a b => a.1.pos < b.1.pos) :=
  (Prog.calls_pairwise h).filter _

theorem Prog.reassigned_pairwise (h : p.WellFormed) (r : Val) :
    (p.reassigned r).Pairwise (fun a b => a.1.pos < b.1.pos) :=
  (Prog.usesOf_pairwise h r).filter _

/-- The calls make distinct values. -/
theorem Prog.dst_unique (h : p.WellFormed) {e e' : Entry} {c c' : Call}
    (he : (e, c) ∈ p.calls) (he' : (e', c') ∈ p.calls) (hd : c.dst = c'.dst) : e = e' := by
  rw [Prog.mem_calls] at he he'
  exact h.2.1 e he.1 e' he'.1 (by simp [Op.dst, he.2]) (by simp [Op.dst, he.2, he'.2, hd])

/-- A value that a call reads is a parameter, or made by a call before it. -/
theorem Prog.recv_avail (hf : p.Family) {e : Entry} {c : Call} (he : (e, c) ∈ p.calls) :
    c.recv ∈ p.params ∨ ∃ d ∈ p.calls, d.2.dst = c.recv ∧ d.1.pos < e.pos := by
  rw [Prog.mem_calls] at he
  rcases hf.wf.2.2.2.1 e he.1 (c.recv, e.path) (by simp [Entry.reads_call he.2]) with
    hp | ⟨d, hd, hdd, hlt, _⟩
  · exact Or.inl hp
  · obtain ⟨c', hdop⟩ := hf.calls d hd
    refine Or.inr ⟨(d, c'), Prog.mem_calls.2 ⟨hd, hdop⟩, ?_, hlt⟩
    simpa [Op.dst, hdop] using hdd

/-- A call does not read what it makes. -/
theorem Prog.recv_ne_dst (hf : p.Family) {e : Entry} {c : Call} (he : (e, c) ∈ p.calls) :
    c.recv ≠ c.dst := by
  intro heq
  rcases Prog.recv_avail hf he with hp | ⟨d, hd, hdd, hlt⟩
  · have := (Prog.mem_calls.1 he).1
    exact hf.wf.2.2.1 e this c.dst (by simp [Op.dst, (Prog.mem_calls.1 he).2]) (heq ▸ hp)
  · have := Prog.dst_unique hf.wf hd he (by rw [hdd, heq])
    subst this
    exact absurd hlt (Nat.lt_irrefl _)

/-- A call makes a value that is not a parameter. -/
theorem Prog.dst_not_param (hf : p.Family) {e : Entry} {c : Call} (he : (e, c) ∈ p.calls) :
    c.dst ∉ p.params := by
  have := Prog.mem_calls.1 he
  exact hf.wf.2.2.1 e this.1 c.dst (by simp [Op.dst, this.2])


/-! ### What the fixed program is made of -/

theorem le_sum_of_mem' : ∀ (l : List Nat) (v : Nat), v ∈ l → v ≤ l.sum := by
  intro l
  induction l with
  | nil => intro v hv; simp at hv
  | cons a l ih =>
    intro v hv
    simp only [List.mem_cons] at hv
    simp only [List.sum_cons]
    rcases hv with rfl | h
    · omega
    · have := ih v h; omega

theorem Prog.lt_bound_param {v : Val} (h : v ∈ p.params) : v < p.bound := by
  have := le_sum_of_mem' (p.params ++ p.calls.flatMap fun u => [u.2.dst, u.2.recv]) v
    (List.mem_append_left _ h)
  exact Nat.lt_succ_of_le this

theorem Prog.lt_bound_dst {o : Entry} {c : Call} (h : (o, c) ∈ p.calls) : c.dst < p.bound := by
  have := le_sum_of_mem' (p.params ++ p.calls.flatMap fun u => [u.2.dst, u.2.recv]) c.dst
    (List.mem_append_right _ (List.mem_flatMap.2 ⟨(o, c), h, by simp⟩))
  exact Nat.lt_succ_of_le this

theorem Prog.lt_bound_recv {o : Entry} {c : Call} (h : (o, c) ∈ p.calls) : c.recv < p.bound := by
  have := le_sum_of_mem' (p.params ++ p.calls.flatMap fun u => [u.2.dst, u.2.recv]) c.recv
    (List.mem_append_right _ (List.mem_flatMap.2 ⟨(o, c), h, by simp⟩))
  exact Nat.lt_succ_of_le this

theorem Prog.mem_fixedEntries (hf : p.Family) {e : Entry} :
    e ∈ p.fixedEntries ↔
      (∃ o c, (o, c) ∈ p.calls ∧ e = p.fixCall o c)
      ∨ (∃ o c, (o, c) ∈ p.calls ∧ p.sessionVals.contains c.dst = true ∧ e = p.fixAfter o c)
      ∨ (∃ v i, (v, i) ∈ p.params.zipIdx ∧ p.sessionVals.contains v = true ∧ e = p.fixTop v i) := by
  unfold Prog.fixedEntries
  simp only [List.mem_append, List.mem_flatMap, Prog.topSessions, List.mem_filterMap]
  constructor
  · rintro (⟨⟨v, i⟩, hvi, h⟩ | ⟨o, ho, h⟩)
    · split at h
      · rename_i hs
        injection h with h
        exact Or.inr (Or.inr ⟨v, i, hvi, hs, h.symm⟩)
      · cases h
    · obtain ⟨c, hop⟩ := hf.calls o ho
      simp only [Prog.fixEntry, hop, List.mem_cons] at h
      rcases h with rfl | h
      · exact Or.inl ⟨o, c, Prog.mem_calls.2 ⟨ho, hop⟩, rfl⟩
      · split at h
        · rename_i hs
          simp only [List.mem_singleton] at h
          exact Or.inr (Or.inl ⟨o, c, Prog.mem_calls.2 ⟨ho, hop⟩, hs, h⟩)
        · simp at h
  · rintro (⟨o, c, ho, rfl⟩ | ⟨o, c, ho, hs, rfl⟩ | ⟨v, i, hvi, hs, rfl⟩)
    · refine Or.inr ⟨o, (Prog.mem_calls.1 ho).1, ?_⟩
      simp only [Prog.fixEntry, (Prog.mem_calls.1 ho).2, List.mem_cons, true_or]
    · refine Or.inr ⟨o, (Prog.mem_calls.1 ho).1, ?_⟩
      simp only [Prog.fixEntry, (Prog.mem_calls.1 ho).2, hs, ite_true, List.mem_cons,
        true_or, or_true]
    · refine Or.inl ⟨(v, i), hvi, ?_⟩
      simp only [hs, ite_true]

theorem Prog.sessionCall_cls (id v : Nat) : (p.sessionCall id v).cls = .immutableReturning := by
  simp [Call.cls, Prog.sessionCall]
  decide

theorem Prog.sessionCall_mutable (id v : Nat) : (p.sessionCall id v).effect.returnsMutable = false := by
  simp [Call.effect, Prog.sessionCall]


/-! ### What the analyzer traces each operand of the fixed program to -/

/-- A value of the original program: a parameter, or what a call makes. -/
def Prog.IsOrig (p : Prog) (v : Val) : Prop :=
  v ∈ p.params ∨ ∃ o c, (o, c) ∈ p.calls ∧ c.dst = v

theorem Prog.fixedCtx_entries (g : Guards) : (p.fixedCtx g).entries = p.fixedEntries := rfl
theorem Prog.fixedCtx_params (g : Guards) : (p.fixedCtx g).params = p.params := rfl
theorem Prog.fixedCtx_mutable (g : Guards) (hf : p.Family) : (p.fixedCtx g).mutableParams = true := by
  simp [Prog.fixedCtx, hf.mutable]

/-- A call of the fixed program that makes a value of the original is a call of
the original. -/
theorem Prog.fixed_dst_orig (hf : p.Family) {e : Entry} (he : e ∈ p.fixedEntries) {v : Val}
    (hd : e.op.dst = some v) (hv : v < p.bound) :
    ∃ o c, (o, c) ∈ p.calls ∧ c.dst = v ∧ e = p.fixCall o c := by
  rcases (Prog.mem_fixedEntries hf).1 he with ⟨o, c, ho, rfl⟩ | ⟨o, c, ho, hs, rfl⟩ | ⟨w, i, hw, hs, rfl⟩
  · exact ⟨o, c, ho, by simpa [Prog.fixCall, Op.dst] using hd, rfl⟩
  · simp only [Prog.fixAfter, Prog.sessionCall, Op.dst, Option.some.injEq] at hd
    exact absurd hv (Nat.not_lt.2 (hd ▸ Nat.le_add_left p.bound _))
  · simp only [Prog.fixTop, Prog.sessionCall, Op.dst, Option.some.injEq] at hd
    exact absurd hv (Nat.not_lt.2 (hd ▸ Nat.le_add_left p.bound _))

theorem Prog.exact_orig (g : Guards) (hf : p.Family) {v : Val} (hv : p.IsOrig v) (n : Nat) :
    (p.fixedCtx g).exact (n + 1) v v = true := by
  unfold Ctx.exact
  by_cases hp : (p.fixedCtx g).params.contains v = true
  · simp only [hp, ↓reduceIte]
    simp [Prog.fixedCtx_mutable g hf]
  · simp only [hp, Bool.false_eq_true, ↓reduceIte]
    obtain ⟨o, c, ho, hc⟩ : ∃ o c, (o, c) ∈ p.calls ∧ c.dst = v := by
      rcases hv with h | h
      · exact absurd (by simpa [Prog.fixedCtx_params] using h) hp
      · exact h
    have hex : ∃ x ∈ (p.fixedCtx g).entries, (x.dst == some v) = true := by
      refine ⟨p.fixCall o c, ?_, ?_⟩
      · exact (Prog.mem_fixedEntries hf).2 (Or.inl ⟨o, c, ho, rfl⟩)
      · simp [Entry.dst, Prog.fixCall, hc]
    obtain ⟨e, hde⟩ := Option.isSome_iff_exists.1 (List.find?_isSome.2 hex)
    have hdef : (p.fixedCtx g).defOf v = some e := hde
    obtain ⟨hmem, hdst⟩ := Ctx.defOf_spec hdef
    obtain ⟨o', c', ho', hc', rfl⟩ := Prog.fixed_dst_orig hf hmem hdst (hc ▸ Prog.lt_bound_dst ho)
    obtain ⟨hcls, hbody⟩ := hf.chain o' (Prog.mem_calls.1 ho').1 c' (Prog.mem_calls.1 ho').2
    have hcls' : ({ c' with recv := p.rename (o', c') } : Call).cls = .branch := hcls
    simp only [hdef, Prog.fixCall, hcls']
    simp [hc', hbody]

theorem Prog.mutableRoots_orig (g : Guards) (hf : p.Family) {v : Val} (hv : p.IsOrig v) :
    (p.fixedCtx g).mutableRoots v = [v] :=
  Ctx.exact_mutableRoots (Prog.exact_orig g hf hv _)

theorem Prog.rootOf_other (g : Guards) (hf : p.Family) {v : Val} (hv : ¬ p.IsOrig v) (n : Nat) :
    (p.fixedCtx g).rootOf n v = none := by
  cases n with
  | zero => rfl
  | succ n =>
    have hp : (p.fixedCtx g).params.contains v = false := by
      cases h : (p.fixedCtx g).params.contains v
      · rfl
      · exact absurd (Or.inl (by simpa [Prog.fixedCtx_params] using h)) hv
    unfold Ctx.rootOf
    simp only [hp, Bool.false_eq_true, ↓reduceIte]
    cases hd : (p.fixedCtx g).defOf v with
    | none => rfl
    | some e =>
      obtain ⟨hmem, hdst⟩ := Ctx.defOf_spec hd
      rcases (Prog.mem_fixedEntries hf).1 hmem with
        ⟨o, c, ho, rfl⟩ | ⟨o, c, ho, hs, rfl⟩ | ⟨w, i, hw, hs, rfl⟩
      · exact absurd (Or.inr ⟨o, c, ho, by simpa [Prog.fixCall, Op.dst] using hdst⟩) hv
      · simp only [Prog.fixAfter, Prog.sessionCall_cls, Prog.sessionCall_mutable]
        simp
      · simp only [Prog.fixTop, Prog.sessionCall_cls, Prog.sessionCall_mutable]
        simp

theorem Prog.mutableRoots_other (g : Guards) (hf : p.Family) {v : Val} (hv : ¬ p.IsOrig v) :
    (p.fixedCtx g).mutableRoots v = [] := by
  unfold Ctx.mutableRoots
  rw [Prog.rootOf_other g hf hv]

end GormReuse.Reuse
