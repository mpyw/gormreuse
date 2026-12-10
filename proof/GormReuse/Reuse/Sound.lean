import GormReuse.Reuse.Origin
import GormReuse.Reuse.Run

/-!
# A report is two uses of one Statement, one of which changed it

`Verdict.lean` says what the analyzer reports. `Origin.lean` says what a
`reuse` report is about: two statements of the program, the second after the
first and reachable from it, whose operands the analyzer traces to the same
root. This file runs those two statements on the model of gorm that #429
ports, with the run of `Trace.lean`, and shows that the Statement that the
second one reads holds the clause that the first one wrote.

* **Per use.** `chain_use_zero`: a chain method on a `clone == 0` value puts
  its clause in the Statement of the value and gives the value back.
  `clause_persists`: nothing a run does takes the clause out, or moves the
  value to another Statement.
* **A chain of uses.** `uses_share`, and `reuse_real` for a report of the
  analyzer. The hypotheses are `Run` (the shape of the program, and the state
  it starts in), that the tracer is exact for the two operands (`Ctx.exact`),
  and that the first statement is a chain method.
-/

namespace GormReuse.Reuse
open GormReuse.Gorm

/-! ### Per use -/

/-- `dst := src.Where(c)` on a `clone == 0` value. The call writes its clause
into the Statement that `src` holds, returns `src` itself, and leaves it
`clone == 0`. -/
theorem chain_use_zero {s : State} (st : Step) (c : Clause) (ret : Bool)
    (hb : st.body = .chainCall c ret) (hz : (s.heap.dbs (s.env st.src)).clone = .zero) :
    c ∈ (Step.exec s st).heap.clausesOf (s.env st.src)
      ∧ ((Step.exec s st).heap.dbs (s.env st.src)).clone = .zero
      ∧ (ret = true → (Step.exec s st).env st.dst = s.env st.src) := by
  have e := chain_zero s.heap (s.env st.src) c hz
  have hh : (Step.exec s st).heap = s.heap.addClause (s.heap.dbs (s.env st.src)).stmt c := by
    rw [Step.exec_heap, hb]
    simp only [Body.run, e]
  refine ⟨?_, ?_, fun hr => ?_⟩
  · rw [hh]
    simp [Heap.clausesOf, Heap.addClause, Heap.modifyStmt, upd]
  · rw [hh]
    simpa [Heap.addClause, Heap.modifyStmt] using hz
  · subst hr
    unfold Step.exec
    simp only [hb, Body.run, e]
    simp [upd]

/-- A clause that a `*gorm.DB` holds stays in the Statement that it holds,
over any step that only adds clauses and keeps Statements. -/
theorem clause_persists {h h' : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd) {c : Clause}
    (g : h.Grows h') (t : h.Stable h') (hc : c ∈ h.clausesOf a) : c ∈ h'.clausesOf a := by
  have hs := hw.2 a ha
  obtain ⟨hst, _⟩ := t.2 a ha
  simp only [Heap.clausesOf] at hc ⊢
  rw [hst]
  exact (g.2 _ hs).subset hc

/-! ### The tracer's value is the runtime's -/

variable {p : Prog} {init : State}

theorem Entry.dst_eq (e : Entry) : e.dst = e.op.dst := by
  obtain ⟨op, b, p, pa⟩ := e
  cases op <;> rfl

theorem Ctx.defOf_spec {x : Ctx} {v : Val} {e : Entry} (h : x.defOf v = some e) :
    e ∈ x.entries ∧ e.op.dst = some v := by
  unfold Ctx.defOf at h
  have h1 := List.mem_of_find?_eq_some h
  have h2 := List.find?_some h
  simp only [beq_iff_eq] at h2
  exact ⟨h1, by rw [← Entry.dst_eq]; exact h2⟩

theorem Entry.bodyOk_call {e : Entry} {c : Call} (h : e.op = .call c) (hb : e.bodyOk = true) :
    c.cls = .stateOnlySelf → c.body.isEndTx = true := by
  obtain ⟨op, b, p, pa⟩ := e
  simp only at h; subst h
  simp only [Entry.bodyOk, Bool.or_eq_true, bne_iff_ne, ne_eq] at hb
  intro hc
  rcases hb with h | h
  · exact absurd hc h
  · exact h

/-- A value that an instruction of the run reads was written before it, by an
instruction that runs. -/
theorem read_avail (R : Run p init) {σ : Nat → Bool} {e : Entry} (he : e ∈ p.trace σ)
    {x : Edge} (hx : x ∈ e.reads) (hc : Consistent σ x.2 = true) :
    x.1 ∈ p.params ∨ ∃ d ∈ p.trace σ, d.op.dst = some x.1 ∧ d.pos < e.pos := by
  rcases R.wf.2.2.2.1 e (mem_trace.1 he).1 x hx with h | ⟨d, hd, hdd, hlt, hpre⟩
  · exact Or.inl h
  · exact Or.inr ⟨d, mem_trace.2 ⟨hd, consistent_prefix hpre hc⟩, hdd, hlt⟩

theorem entries_of_avail {σ : Nat → Bool} {P : Nat} {w : Val}
    (h : w ∈ p.params ∨ ∃ d ∈ p.trace σ, d.op.dst = some w ∧ d.pos < P) :
    w ∈ p.params ∨ ∃ d ∈ p.entries, d.op.dst = some w ∧ d.pos < P := by
  rcases h with h | ⟨d, hd, h1, h2⟩
  · exact Or.inl h
  · exact Or.inr ⟨d, (mem_trace.1 hd).1, h1, h2⟩

theorem endTx_env (s : State) (dst src : Nat) (ok : Bool) :
    (Step.exec s ⟨dst, src, .endTxCall ok⟩).env dst = s.env src := by
  simp [Step.exec, Body.run, endTx, upd]

/-- The tracer finds one root `r` for a value, and the value is `r` at run
time: the same `*gorm.DB`, which is `clone == 0` at the end of the run, and
written before `P`. A `Phi` is the one place where a run chooses, and
`PhiCovers` says it chooses an edge. -/
theorem exact_env (R : Run p init) (g : Guards) {σ : Nat → Bool} :
    ∀ n v r P, (p.ctx g).exact n v r = true →
      (v ∈ p.params ∨ ∃ d ∈ p.trace σ, d.op.dst = some v ∧ d.pos < P) →
      (Run.fin p init σ).env v = (Run.fin p init σ).env r
        ∧ ((Run.fin p init σ).heap.dbs ((Run.fin p init σ).env r)).clone = .zero
        ∧ (r ∈ p.params ∨ ∃ d ∈ p.trace σ, d.op.dst = some r ∧ d.pos < P) := by
  intro n
  induction n with
  | zero => intro v r P h; simp [Ctx.exact] at h
  | succ n ih =>
    intro v r P h hav
    unfold Ctx.exact at h
    by_cases hp : (p.ctx g).params.contains v = true
    · simp only [hp, ite_true, Bool.and_eq_true, beq_iff_eq] at h
      obtain ⟨_, rfl⟩ := h
      have hpm : v ∈ p.params := by simpa [Prog.ctx] using hp
      exact ⟨rfl, param_zero R σ hpm, Or.inl hpm⟩
    · have hp' : (p.ctx g).params.contains v = false := by simpa using hp
      simp only [hp', Bool.false_eq_true, ite_false] at h
      have hvn : v ∉ p.params := by simpa [Prog.ctx] using hp
      obtain ⟨d, hdt, hdd, hdp⟩ : ∃ d ∈ p.trace σ, d.op.dst = some v ∧ d.pos < P := by
        rcases hav with h | h
        · exact absurd h hvn
        · exact h
      cases hdef : (p.ctx g).defOf v with
      | none => simp [hdef] at h
      | some e =>
        simp only [hdef] at h
        obtain ⟨hein, hedst⟩ := Ctx.defOf_spec hdef
        have hein' : e ∈ p.entries := hein
        have hde : d = e := R.wf.2.1 d (mem_trace.1 hdt).1 e hein' (by simp [hdd]) (by rw [hdd, hedst])
        subst hde
        have het : d ∈ p.trace σ := hdt
        obtain ⟨A, B, hsplit⟩ := List.append_of_mem het
        have hbody := R.wf.2.2.2.2.2.2 d hein'
        cases hop : d.op with
        | hand id src c => simp [hop] at h
        | call c =>
          have hcdst : c.dst = v := by simpa [hop, Op.dst] using hedst
          have hok := Entry.bodyOk_call hop hbody
          cases hc : c.cls
          case stateOnlySelf =>
            simp only [hop, hc] at h
            have hrecv := read_avail R het (x := (c.recv, d.path)) (by simp [Entry.reads_call hop])
              (mem_trace.1 het).2
            obtain ⟨hF, hZ, hRdy⟩ := ih c.recv r d.pos h hrecv
            refine ⟨?_, hZ, ?_⟩
            · rw [← hcdst, env_after R hsplit (d := c.dst) (by simp [hop, Op.dst])]
              obtain ⟨ok, hok'⟩ : ∃ ok, c.body = .endTxCall ok := by
                have := hok hc
                cases hcb : c.body <;> simp [Body.isEndTx, hcb] at this
                exact ⟨_, rfl⟩
              have hex : d.op.exec σ (exec σ init A) = Step.exec (exec σ init A) ⟨c.dst, c.recv, c.body⟩ := by
                simp [hop, Op.exec]
              rw [hex, hok', endTx_env]
              rw [env_before R hsplit (entries_of_avail hrecv), hF]
            · rcases hRdy with h | ⟨d', hd', h1, h2⟩
              · exact Or.inl h
              · exact Or.inr ⟨d', hd', h1, Nat.lt_trans h2 hdp⟩
          case branch =>
            simp only [hop, hc, Bool.and_eq_true, beq_iff_eq] at h
            obtain ⟨h, hchain⟩ := h
            subst h
            refine ⟨by rw [hcdst], ?_, Or.inr ⟨d, het, by rw [hcdst]; exact hdd, hdp⟩⟩
            exact call_result_zero R het hop hchain
          all_goals simp [hop, hc] at h
        | phi dd id edges =>
          simp only [hop, Bool.and_eq_true, Bool.not_eq_true', List.all_eq_true] at h
          obtain ⟨hne, hall⟩ := h
          have hmem : d ∈ p.entries := hein'
          have hcov := R.cover d hmem dd id edges hop σ (mem_trace.1 het).2
          obtain ⟨x₀, hx₀⟩ : ∃ x₀, edges.find? (fun x => Consistent σ x.2) = some x₀ := by
            obtain ⟨y, hy, hyc⟩ := hcov
            have := (List.find?_isSome (xs := edges) (p := fun x : Edge => Consistent σ x.2)).2 ⟨y, hy, hyc⟩
            exact Option.isSome_iff_exists.1 this
          have hx₀mem : x₀ ∈ edges := List.mem_of_find?_eq_some hx₀
          have hx₀c : Consistent σ x₀.2 = true := by simpa using List.find?_some hx₀
          have hpick : pick σ edges = x₀.1 := by simp [pick, hx₀]
          have hav0 := read_avail R het (x := x₀) (by simp [Entry.reads_phi hop, hx₀mem]) hx₀c
          have hex : (p.ctx g).exact n x₀.1 r = true :=
            hall x₀.1 (List.mem_map.2 ⟨x₀, hx₀mem, rfl⟩)
          obtain ⟨hF, hZ, hRdy⟩ := ih x₀.1 r d.pos hex hav0
          have hddv : dd = v := by simpa [hop, Op.dst] using hedst
          refine ⟨?_, hZ, ?_⟩
          · rw [← hddv, env_after R hsplit (d := dd) (by simp [hop, Op.dst])]
            have hex2 : (d.op.exec σ (exec σ init A)).env dd
                = (exec σ init A).env (pick σ edges) := by
              simp [hop, Op.exec, upd]
            rw [hex2]
            rw [hpick, env_before R hsplit (entries_of_avail hav0), hF]
          · rcases hRdy with h | ⟨d', hd', h1, h2⟩
            · exact Or.inl h
            · exact Or.inr ⟨d', hd', h1, Nat.lt_trans h2 hdp⟩

theorem Entry.operand_reads {e : Entry} {v : Val} (h : e.operand = some v) :
    (v, e.path) ∈ e.reads := by
  obtain ⟨op, b, p, pa⟩ := e
  cases op <;> simp_all [Entry.operand, Entry.reads]

theorem exists_sigma {a b : List (Nat × Bool)} (ha : ¬ exclusive a a = true)
    (hb : ¬ exclusive b b = true) (hab : ¬ exclusive a b = true) :
    ∃ σ : Nat → Bool, Consistent σ a = true ∧ Consistent σ b = true := by
  simp only [exclusive, List.any_eq_true, Bool.and_eq_true, beq_iff_eq, bne_iff_ne, ne_eq,
    not_exists, not_and, Decidable.not_not] at ha hb hab
  refine ⟨fun i => ((a ++ b).find? fun x => x.1 == i).elim false (·.2), ?_, ?_⟩
  · simp only [Consistent, List.all_eq_true, beq_iff_eq]
    intro x hx
    have : ((a ++ b).find? fun y => y.1 == x.1).isSome := by
      rw [List.find?_isSome]; exact ⟨x, List.mem_append_left _ hx, by simp⟩
    obtain ⟨y, hy⟩ := Option.isSome_iff_exists.1 this
    have hy1 := List.find?_some hy
    have hymem := List.mem_of_find?_eq_some hy
    simp only [beq_iff_eq] at hy1
    simp only [hy, Option.elim]
    rcases List.mem_append.1 hymem with h | h
    · exact ha y h x hx hy1
    · exact (hab x hx y h hy1.symm).symm
  · simp only [Consistent, List.all_eq_true, beq_iff_eq]
    intro x hx
    have : ((a ++ b).find? fun y => y.1 == x.1).isSome := by
      rw [List.find?_isSome]; exact ⟨x, List.mem_append_right _ hx, by simp⟩
    obtain ⟨y, hy⟩ := Option.isSome_iff_exists.1 this
    have hy1 := List.find?_some hy
    have hymem := List.mem_of_find?_eq_some hy
    simp only [beq_iff_eq] at hy1
    simp only [hy, Option.elim]
    rcases List.mem_append.1 hymem with h | h
    · exact hab y h x hx hy1
    · exact hb y h x hx hy1

/-! ### Two uses of one root -/

/-- Two statements of one run, the first a chain method and the second any
use, on values that the tracer finds one root for. Then, when the second runs,
the Statement that its operand holds has the clause that the first wrote. -/
theorem uses_share (R : Run p init) (g : Guards) {σ : Nat → Bool} {es et : Entry} {cs : Call}
    {k : Clause} {ret : Bool} {vt r : Val}
    (hes : es.op = .call cs) (hk : cs.body = .chainCall k ret)
    (hs : es ∈ p.trace σ) (ht : et ∈ p.trace σ) (hlt : es.pos < et.pos)
    (hexs : (p.ctx g).exact (p.ctx g).fuel cs.recv r = true)
    (hvt : et.operand = some vt) (hext : (p.ctx g).exact (p.ctx g).fuel vt r = true) :
    ∀ A B, p.trace σ = A ++ et :: B →
      k ∈ (exec σ init A).heap.clausesOf ((exec σ init A).env vt) := by
  intro A B hsplit
  have hesA : es ∈ A := by
    have : es ∈ A ++ et :: B := hsplit ▸ hs
    rcases List.mem_append.1 this with h | h
    · exact h
    · rcases List.mem_cons.1 h with rfl | h
      · exact absurd hlt (Nat.lt_irrefl _)
      · exact absurd (pos_after R.wf hsplit es h) (Nat.not_lt.2 (Nat.le_of_lt hlt))
  obtain ⟨A₁, M, hA⟩ := List.append_of_mem hesA
  subst hA
  have hsplit_s : p.trace σ = A₁ ++ es :: (M ++ et :: B) := by rw [hsplit]; simp
  -- the operands of the two statements
  have hav_s := read_avail R hs (x := (cs.recv, es.path)) (by simp [Entry.reads_call hes])
    (mem_trace.1 hs).2
  have hav_t := read_avail R ht (x := (vt, et.path)) (Entry.operand_reads hvt)
    (mem_trace.1 ht).2
  obtain ⟨hFs, hZ, _⟩ := exact_env R g _ _ _ es.pos hexs hav_s
  obtain ⟨hFt, _, _⟩ := exact_env R g _ _ _ et.pos hext hav_t
  -- the state before the first statement
  have hP := prefix_props R (σ := σ) (A := A₁) (B := es :: (M ++ et :: B)) hsplit_s
  have hS : (exec σ init A₁).env cs.recv = (Run.fin p init σ).env cs.recv :=
    env_before R hsplit_s (entries_of_avail hav_s)
  have hzero : ((exec σ init A₁).heap.dbs ((exec σ init A₁).env cs.recv)).clone = .zero := by
    have := clone_stable R (σ := σ) (A := A₁) (B := es :: (M ++ et :: B)) hsplit_s
      (x := (exec σ init A₁).env cs.recv) (hP.1.2 _)
    rw [← this, hS, hFs]; exact hZ
  -- the first statement writes the clause
  have hex : es.op.exec σ (exec σ init A₁) = Step.exec (exec σ init A₁) ⟨cs.dst, cs.recv, cs.body⟩ := by
    simp [hes, Op.exec]
  obtain ⟨hmem, _, _⟩ := chain_use_zero (s := exec σ init A₁) ⟨cs.dst, cs.recv, cs.body⟩ k ret hk hzero
  have hv1 := Step.exec_valid hP.1 ⟨cs.dst, cs.recv, cs.body⟩
  have hg1 := (Step.exec_props hP.1 ⟨cs.dst, cs.recv, cs.body⟩ (by
    simp [hk, Body.Supported]))
  -- and nothing after it takes the clause out
  have hA : exec σ init (A₁ ++ es :: M) = exec σ (es.op.exec σ (exec σ init A₁)) M := by
    rw [exec_append, exec_cons]
  have hM := exec_props (σ := σ) (s := es.op.exec σ (exec σ init A₁)) (by rw [hex]; exact hv1) M
    (supported_sub R fun e he => by
      rw [hsplit]; simp [he])
  rw [hex] at hM
  have hpers := clause_persists hv1.1 (a := (exec σ init A₁).env cs.recv)
    (Nat.lt_of_lt_of_le (hP.1.2 _) hg1.2.2.1) hM.2.1 hM.2.2 hmem
  have hvt' : (exec σ init (A₁ ++ es :: M)).env vt = (exec σ init A₁).env cs.recv := by
    rw [env_before R hsplit (entries_of_avail hav_t), hFt, ← hFs, hS]
  rw [hvt', hA, hex]
  exact hpers

/-- A `reuse` report is real: it names two statements of the program, on one
path, and a run that takes both leaves the second reading a Statement that
holds the clause the first wrote. The first statement is a chain method on a
`clone == 0` value, and the model of #429 is what runs, not the analyzer's
tables.

The hypotheses are the whole claim.

* `hwf` and `Run` (in `uses_share`) say the program is built as go/ssa builds
  it, its parameters are `clone == 0`, and every call is one the model follows.
  `Prog.wf_sound` and `Prog.coverB_sound` turn the checks that the test makes
  of each generated program into `hwf`.
* `hexact` says the tracer finds one root for each operand of both statements
  (`Ctx.exact`). The merge rule can report two statements that no one path
  takes, so without it the report can be a false positive
  (`merge_report_can_be_false`).
* `writer` says the statement named as the first is a chain method.

Nothing here says the analyzer misses nothing. The other direction, that a
program it accepts never reuses a mutable root, is not proved. It needs the
loops, closures and callbacks that the model leaves out, and #430:
`WithContext(nil)` shares the Statement though the analyzer reads it as a
fresh root, so that direction has no theorem until #430 is fixed or excluded.
`withContext_nil_effect_unsound` is that program. This theorem does not use
the effect of any call, so it holds whatever `WithContext` does. -/
theorem reuse_real (g : Guards) (needs : Callee → Bool) {rep : Report} {r sid : Nat}
    (hrep : rep ∈ p.analyze g needs) (hk : rep.kind = Kind.reuse)
    (hr : rep.root = some r) (hs : rep.src = some sid)
    (hexact : ∀ e ∈ p.entries, (e.uid = some rep.id ∨ e.uid = some sid) →
      ∀ v, e.operand = some v → ∀ r' ∈ (p.ctx g).mutableRoots v,
        (p.ctx g).exact (p.ctx g).fuel v r' = true)
    (writer : ∀ e ∈ p.entries, e.uid = some sid → ∃ c k ret, e.op = .call c ∧ c.body = .chainCall k ret)
    (hwf : p.WellFormed) :
    ∃ es ∈ p.entries, ∃ et ∈ p.entries, ∃ c k ret vt, es.uid = some sid ∧ et.uid = some rep.id
      ∧ es.op = .call c ∧ c.body = .chainCall k ret ∧ et.operand = some vt
      ∧ ∃ σ : Nat → Bool, Consistent σ es.path = true ∧ Consistent σ et.path = true
        ∧ ∀ init, Run p init → ∀ A B, p.trace σ = A ++ et :: B →
          k ∈ (exec σ init A).heap.clausesOf ((exec σ init A).env vt) := by
  rcases Prog.reuse_origin p g needs hrep hk with hf | ⟨es, hes, et, het, vs, vt, r', sid', a1, a2, a3, a4, a5, a6, a7, a8, a9, a10⟩
  · exfalso
    obtain ⟨e, he, v, r', hv, huid, hroot, hdrop⟩ := hf
    cases hm : (p.ctx g).mutableRoots v with
    | nil => simp [hm] at hdrop
    | cons r0 rest =>
      have h0 := hexact e he (Or.inl huid) v hv r0 (by simp [hm])
      have := Ctx.exact_mutableRoots h0
      rw [hm] at this
      simp only [List.cons.injEq, true_and] at this
      subst this
      simp [hm] at hdrop
  · have hsid : sid' = sid := by rw [hs] at a6; exact (Option.some.inj a6).symm
    have hrr : r' = r := by rw [hr] at a5; exact (Option.some.inj a5).symm
    subst hsid; subst hrr
    obtain ⟨c, k, ret, hop, hbody⟩ := writer es hes a3
    have hvs : vs = c.recv := by
      have := Entry.operand_call hop; rw [a1] at this; exact Option.some.inj this
    subst hvs
    have hexs := hexact es hes (Or.inr a3) _ a1 r' a7
    have hext := hexact et het (Or.inl a4) vt a2 r' a8
    have hex_s := Ctx.exact_mutableRoots hexs
    have hcoh := hwf.2.2.2.2.1
    have hσ : ∃ σ : Nat → Bool, Consistent σ es.path = true ∧ Consistent σ et.path = true := by
      simp only [reach, Entry.asUse, Bool.or_eq_true, beq_iff_eq, Bool.and_eq_true,
        Bool.not_eq_true'] at a10
      rcases a10 with h | ⟨_, h⟩
      · have hp := hwf.2.2.2.2.2.1 es hes et het h
        refine exists_sigma (hcoh es hes) (hcoh et het) ?_
        rw [hp]; exact hcoh et het
      · exact exists_sigma (hcoh es hes) (hcoh et het) (by simp [h])
    obtain ⟨σ, hcs, hct⟩ := hσ
    refine ⟨es, hes, et, het, c, k, ret, vt, a3, a4, hop, hbody, a2, σ, hcs, hct, ?_⟩
    intro init R A B hsplit
    exact uses_share R g hop hbody (mem_trace.2 ⟨hes, hcs⟩) (mem_trace.2 ⟨het, hct⟩) a9
      hexs a2 hext A B hsplit

/-! ### The hypotheses, as a check -/

/-- The two hypotheses of `reuse_real` that are about the program: the tracer
is exact for the operands of the two statements, and the first is a chain
method. `grmodel` answers it, and `lean_reuse_test.go` counts the generated
reports that it holds for. -/
def Prog.certifies (p : Prog) (g : Guards) (rep : Report) : Bool :=
  match rep.src with
  | none => false
  | some sid =>
    let x := p.ctx g
    p.entries.all (fun e => !(e.uid == some rep.id || e.uid == some sid) ||
        match e.operand with
        | none => true
        | some v => (x.mutableRoots v).all fun r' => x.exact x.fuel v r')
      && p.entries.all (fun e => e.uid != some sid ||
        match e.op with
        | .call c => match c.body with
          | .chainCall _ _ => true
          | _ => false
        | _ => false)

theorem Prog.certifies_sound {g : Guards} {rep : Report} {sid : Nat} (h : p.certifies g rep = true)
    (hs : rep.src = some sid) :
    (∀ e ∈ p.entries, (e.uid = some rep.id ∨ e.uid = some sid) →
      ∀ v, e.operand = some v → ∀ r' ∈ (p.ctx g).mutableRoots v,
        (p.ctx g).exact (p.ctx g).fuel v r' = true)
    ∧ (∀ e ∈ p.entries, e.uid = some sid →
      ∃ c k ret, e.op = .call c ∧ c.body = .chainCall k ret) := by
  simp only [Prog.certifies, hs, Bool.and_eq_true, List.all_eq_true] at h
  obtain ⟨h1, h2⟩ := h
  refine ⟨fun e he hu v hv r' hr => ?_, fun e he hu => ?_⟩
  · have := h1 e he
    simp only [Bool.or_eq_true, Bool.not_eq_true', hv, List.all_eq_true] at this
    rcases this with h | h
    · exact absurd hu (by simpa [not_or] using h)
    · exact h r' hr
  · have := h2 e he
    simp only [Bool.or_eq_true, bne_iff_ne, ne_eq, hu, not_true_eq_false, false_or] at this
    cases hop : e.op with
    | call c =>
      rw [hop] at this
      cases hb : c.body <;> simp [hb] at this
      exact ⟨c, _, _, rfl, hb⟩
    | hand i s c => rw [hop] at this; simp at this
    | phi d i es => rw [hop] at this; simp at this

/-- `reuse_real`, with the program's hypotheses as the checks that `grmodel`
answers: `wf` for `WellFormed`, `certifies` for exactness and the chain
method. A run is still `Run`: the control flow reaches each join
(`PhiCovers`), and the program starts on a state of the model. -/
theorem reuse_real_checked (g : Guards) (needs : Callee → Bool) {rep : Report} {r sid : Nat}
    (hrep : rep ∈ p.analyze g needs) (hk : rep.kind = Kind.reuse)
    (hr : rep.root = some r) (hs : rep.src = some sid)
    (hwf : p.wf = true) (hcert : p.certifies g rep = true) :
    ∃ es ∈ p.entries, ∃ et ∈ p.entries, ∃ c k ret vt, es.uid = some sid ∧ et.uid = some rep.id
      ∧ es.op = .call c ∧ c.body = .chainCall k ret ∧ et.operand = some vt
      ∧ ∃ σ : Nat → Bool, Consistent σ es.path = true ∧ Consistent σ et.path = true
        ∧ ∀ init, Run p init → ∀ A B, p.trace σ = A ++ et :: B →
          k ∈ (exec σ init A).heap.clausesOf ((exec σ init A).env vt) := by
  obtain ⟨hx, hw⟩ := Prog.certifies_sound hcert hs
  exact reuse_real g needs hrep hk hr hs hx hw (Prog.wf_sound hwf)

end GormReuse.Reuse
