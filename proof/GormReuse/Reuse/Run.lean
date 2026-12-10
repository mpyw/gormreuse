import GormReuse.Reuse.Shape

/-!
# What a run of a well formed program keeps

`Trace.lean` runs a program on one path. This file proves what every such run
keeps, and what each value is at the end of it: a value is written once, so the
register holds at the end what the instruction that wrote it put there.
`Sound.lean` reads the clauses off it.

`Run p init` is what the theorems assume, besides the shape of `Shape.lean`:
the program starts on a state of the model whose parameters are `clone == 0`
(the analyzer's own assumption for a parameter: a caller's `*gorm.DB` that is
not `clone == 0` is `Session`d, and the analyzer says so), and every call is
one that the model follows (`Body.Supported`).
-/

namespace GormReuse.Reuse
open GormReuse.Gorm

structure Run (p : Prog) (init : State) : Prop where
  wf : p.WellFormed
  cover : p.PhiCovers
  valid : init.Valid
  zero : ∀ x ∈ p.params, (init.heap.dbs (init.env x)).clone = .zero
  supported : ∀ e ∈ p.entries, e.op.Supported = true

/-- The state at the end of the run on the path `σ`. -/
def Run.fin (p : Prog) (init : State) (σ : Nat → Bool) : State := exec σ init (p.trace σ)

theorem consistent_prefix {σ : Nat → Bool} {a b : List (Nat × Bool)} (h : a <+: b)
    (hb : Consistent σ b = true) : Consistent σ a = true := by
  obtain ⟨t, rfl⟩ := h
  simp only [Consistent, List.all_append, Bool.and_eq_true] at hb ⊢
  exact hb.1

theorem mem_trace {p : Prog} {σ : Nat → Bool} {e : Entry} :
    e ∈ p.trace σ ↔ e ∈ p.entries ∧ Consistent σ e.path = true := by
  simp [Prog.trace, List.mem_filter]

theorem trace_ordered {p : Prog} (hwf : p.WellFormed) (σ : Nat → Bool) :
    (p.trace σ).Pairwise (fun a b => a.pos < b.pos) :=
  hwf.1.sublist (List.filter_sublist)

theorem pos_after {p : Prog} {σ : Nat → Bool} (hwf : p.WellFormed) {A B : List Entry} {e : Entry}
    (hsplit : p.trace σ = A ++ e :: B) : ∀ y ∈ B, e.pos < y.pos := by
  have hord := trace_ordered hwf σ
  rw [hsplit] at hord
  have := (List.pairwise_append.1 hord).2.1
  exact fun y hy => List.rel_of_pairwise_cons this hy

theorem pos_before {p : Prog} {σ : Nat → Bool} (hwf : p.WellFormed) {A B : List Entry} {e : Entry}
    (hsplit : p.trace σ = A ++ e :: B) : ∀ y ∈ A, y.pos < e.pos := by
  have hord := trace_ordered hwf σ
  rw [hsplit] at hord
  have := (List.pairwise_append.1 hord).2.2
  exact fun y hy => this y hy e (by simp)

/-- No instruction after `e` writes what is a parameter, or was written before
`e`, and none after `e` writes what `e` writes. -/
theorem no_redef {p : Prog} {σ : Nat → Bool} (hwf : p.WellFormed) {A B : List Entry} {e : Entry}
    (hsplit : p.trace σ = A ++ e :: B) {v : Val}
    (hv : v ∈ p.params ∨ ∃ d ∈ p.entries, d.op.dst = some v ∧ d.pos < e.pos) :
    ∀ y ∈ e :: B, y.op.dst ≠ some v := by
  intro y hy hdst
  have hyin : y ∈ p.entries := by
    have : y ∈ p.trace σ := by rw [hsplit]; exact List.mem_append_right _ hy
    exact (mem_trace.1 this).1
  have hpos : e.pos ≤ y.pos := by
    rcases List.mem_cons.1 hy with rfl | hy
    · exact Nat.le_refl _
    · exact Nat.le_of_lt (pos_after hwf hsplit y hy)
  rcases hv with hpar | ⟨d, hd, hdd, hlt⟩
  · exact hwf.2.2.1 y hyin v hdst hpar
  · have := hwf.2.1 y hyin d hd (by simp [hdst]) (by rw [hdst, hdd])
    subst this
    exact absurd hpos (Nat.not_le.2 hlt)

theorem no_redef_own {p : Prog} {σ : Nat → Bool} (hwf : p.WellFormed) {A B : List Entry}
    {e : Entry} (hsplit : p.trace σ = A ++ e :: B) {d : Val} (hd : e.op.dst = some d) :
    ∀ y ∈ B, y.op.dst ≠ some d := by
  intro y hy hdst
  have hyin : y ∈ p.entries := by
    have : y ∈ p.trace σ := by rw [hsplit]; exact List.mem_append_right _ (List.mem_cons_of_mem _ hy)
    exact (mem_trace.1 this).1
  have ein : e ∈ p.entries := by
    have : e ∈ p.trace σ := by rw [hsplit]; simp
    exact (mem_trace.1 this).1
  have := hwf.2.1 y hyin e ein (by simp [hdst]) (by rw [hdst, hd])
  subst this
  exact absurd (pos_after hwf hsplit y hy) (Nat.lt_irrefl _)

/-! ### Registers at the end of a run -/

variable {p : Prog} {init : State}

theorem supported_sub (R : Run p init) {σ : Nat → Bool} {es : List Entry}
    (h : ∀ e ∈ es, e ∈ p.trace σ) : ∀ e ∈ es, e.op.Supported = true :=
  fun e he => R.supported e (mem_trace.1 (h e he)).1

/-- A prefix of a run is a state of the model, and only adds clauses. -/
theorem prefix_props (R : Run p init) {σ : Nat → Bool} {A B : List Entry}
    (hsplit : p.trace σ = A ++ B) :
    (exec σ init A).Valid ∧ init.heap.Grows (exec σ init A).heap
      ∧ init.heap.Stable (exec σ init A).heap :=
  exec_props R.valid A (supported_sub R fun e he => by rw [hsplit]; exact List.mem_append_left _ he)

/-- What a register holds before an instruction is what it holds at the end,
when the instruction does not write it and nothing after does. -/
theorem env_before (R : Run p init) {σ : Nat → Bool} {A B : List Entry} {e : Entry}
    (hsplit : p.trace σ = A ++ e :: B) {w : Val}
    (hw : w ∈ p.params ∨ ∃ d ∈ p.entries, d.op.dst = some w ∧ d.pos < e.pos) :
    (exec σ init A).env w = (Run.fin p init σ).env w := by
  have h : Run.fin p init σ = exec σ (exec σ init A) (e :: B) := by
    unfold Run.fin; rw [hsplit, exec_append]
  rw [h, exec_env_of_not_dst σ _ (e :: B) w (no_redef R.wf hsplit hw)]

/-- What `e` writes is what the register holds at the end. -/
theorem env_after (R : Run p init) {σ : Nat → Bool} {A B : List Entry} {e : Entry}
    (hsplit : p.trace σ = A ++ e :: B) {d : Val} (hd : e.op.dst = some d) :
    (Run.fin p init σ).env d = (e.op.exec σ (exec σ init A)).env d := by
  unfold Run.fin
  rw [hsplit, exec_append, exec_cons]
  exact exec_env_of_not_dst σ _ B d (no_redef_own R.wf hsplit hd)

/-- No instruction writes a parameter. -/
theorem env_param (R : Run p init) (σ : Nat → Bool) {x : Val} (hx : x ∈ p.params) :
    (Run.fin p init σ).env x = init.env x := by
  unfold Run.fin
  apply exec_env_of_not_dst
  intro e he hd
  exact R.wf.2.2.1 e (mem_trace.1 he).1 x hd hx

theorem fin_props (R : Run p init) (σ : Nat → Bool) :
    (Run.fin p init σ).Valid ∧ init.heap.Grows (Run.fin p init σ).heap
      ∧ init.heap.Stable (Run.fin p init σ).heap :=
  exec_props R.valid _ (supported_sub R fun _ he => he)

/-- A handle that exists keeps its `clone` over the rest of a run. -/
theorem clone_stable {σ : Nat → Bool} (R : Run p init) {A B : List Entry}
    (hsplit : p.trace σ = A ++ B) {x : Nat} (hx : x < (exec σ init A).heap.nd) :
    ((Run.fin p init σ).heap.dbs x).clone = ((exec σ init A).heap.dbs x).clone := by
  have hB : ∀ e ∈ B, e.op.Supported = true :=
    supported_sub R fun e he => by rw [hsplit]; exact List.mem_append_right _ he
  obtain ⟨_, _, st⟩ := exec_props (σ := σ) (prefix_props R hsplit).1 B hB
  have : Run.fin p init σ = exec σ (exec σ init A) B := by
    unfold Run.fin; rw [hsplit, exec_append]
  rw [this]
  exact (st.2 x hx).2

theorem param_zero (R : Run p init) (σ : Nat → Bool) {x : Val} (hx : x ∈ p.params) :
    ((Run.fin p init σ).heap.dbs ((Run.fin p init σ).env x)).clone = .zero := by
  rw [env_param R σ hx]
  have := clone_stable (σ := σ) (A := []) (B := p.trace σ) R (by simp) (x := init.env x)
    (R.valid.2 x)
  simpa [exec, R.zero x hx] using this

theorem chain_result_zero (h : Heap) (a c : Nat) :
    ((chain h a c).1.dbs (chain h a c).2).clone = .zero := by
  cases hc : (h.dbs a).clone
  · rw [chain_zero h a c hc]; simpa [Heap.addClause, Heap.modifyStmt] using hc
  all_goals exact (chain_cloned_clauses h a c (by simp [hc])).2.1

/-- The result of a chain method is a `clone == 0` handle at the end of the
run: it is one when the call returns it, and no later call changes it. -/
theorem call_result_zero (R : Run p init) {σ : Nat → Bool} {e : Entry} (he : e ∈ p.trace σ)
    {c : Call} (hop : e.op = .call c) (hb : c.body.isChain = true) :
    ((Run.fin p init σ).heap.dbs ((Run.fin p init σ).env c.dst)).clone = .zero := by
  obtain ⟨A, B, hsplit⟩ := List.append_of_mem he
  obtain ⟨k, hk⟩ : ∃ k, c.body = .chainCall k true := by
    cases hcb : c.body <;> simp [Body.isChain, hcb] at hb
    rename_i k ret
    cases ret <;> simp at hb
    exact ⟨k, rfl⟩
  have hd : e.op.dst = some c.dst := by simp [hop, Op.dst]
  rw [env_after R hsplit hd]
  have hA := prefix_props R hsplit
  obtain ⟨S, hS⟩ : ∃ S, exec σ init A = S := ⟨_, rfl⟩
  rw [hS] at hA ⊢
  have hex : e.op.exec σ S = Step.exec S ⟨c.dst, c.recv, c.body⟩ := by simp [hop, Op.exec]
  have hres : (e.op.exec σ S).env c.dst = (chain S.heap (S.env c.recv) k).2 := by
    rw [hex]; unfold Step.exec; simp [hk, Body.run, upd]
  have hheap : (e.op.exec σ S).heap = (chain S.heap (S.env c.recv) k).1 := by
    rw [hex, Step.exec_heap]; simp [hk, Body.run]
  have hv1 : (e.op.exec σ S).Valid := by
    rw [hex]; exact Step.exec_valid hA.1 _
  have hsplit2 : p.trace σ = (A ++ [e]) ++ B := by rw [hsplit]; simp
  have hS1 : exec σ init (A ++ [e]) = e.op.exec σ S := by
    rw [exec_append, hS]; rfl
  have hlt : (e.op.exec σ S).env c.dst < (exec σ init (A ++ [e])).heap.nd := by
    rw [hS1]; exact hv1.2 _
  have := clone_stable R hsplit2 hlt
  rw [hS1] at this
  rw [this, hres, hheap]
  exact chain_result_zero _ _ _

end GormReuse.Reuse
