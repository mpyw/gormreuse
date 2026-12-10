import GormReuse.Gorm.Runtime

/-!
# What every call keeps

A Statement only gains clauses, a `*gorm.DB` keeps its Statement and its
`clone`, and every body that `Body.Supported` names keeps both. `Reuse/Trace.lean`
runs a program on these, and `Reuse/Sound.lean` uses them.
-/

namespace GormReuse.Gorm

/-! ### What every run keeps -/

/-- Statements only gain clauses. -/
def Heap.Grows (h h' : Heap) : Prop :=
  h.ns ≤ h'.ns ∧ ∀ x, x < h.ns → (h.stmts x).clauses <+: (h'.stmts x).clauses

/-- A `*gorm.DB` keeps its Statement and its `clone`. Its `Error` may change. -/
def Heap.Stable (h h' : Heap) : Prop :=
  h.nd ≤ h'.nd ∧ ∀ x, x < h.nd →
    (h'.dbs x).stmt = (h.dbs x).stmt ∧ (h'.dbs x).clone = (h.dbs x).clone

theorem Heap.Grows.refl (h : Heap) : h.Grows h := ⟨Nat.le_refl _, fun _ _ => List.prefix_refl _⟩

theorem Heap.Grows.trans {a b c : Heap} (h₁ : a.Grows b) (h₂ : b.Grows c) : a.Grows c :=
  ⟨Nat.le_trans h₁.1 h₂.1, fun x hx => (h₁.2 x hx).trans (h₂.2 x (Nat.lt_of_lt_of_le hx h₁.1))⟩

theorem Heap.Stable.refl (h : Heap) : h.Stable h := ⟨Nat.le_refl _, fun _ _ => ⟨rfl, rfl⟩⟩

theorem Heap.Stable.trans {a b c : Heap} (h₁ : a.Stable b) (h₂ : b.Stable c) : a.Stable c :=
  ⟨Nat.le_trans h₁.1 h₂.1, fun x hx => by
    obtain ⟨s₁, c₁⟩ := h₁.2 x hx
    obtain ⟨s₂, c₂⟩ := h₂.2 x (Nat.lt_of_lt_of_le hx h₁.1)
    exact ⟨s₂.trans s₁, c₂.trans c₁⟩⟩

theorem Heap.StmtsKept.grows {h h' : Heap} (k : h.StmtsKept h') : h.Grows h' :=
  ⟨k.1, fun x hx => by rw [k.2 x hx]; exact List.prefix_refl _⟩

theorem Heap.DBsKept.stable {h h' : Heap} (k : h.DBsKept h') : h.Stable h' :=
  ⟨k.1, fun x hx => by rw [k.2 x hx]; exact ⟨rfl, rfl⟩⟩

theorem Heap.addClause_grows (h : Heap) (s : Nat) (c : Clause) : h.Grows (h.addClause s c) := by
  refine ⟨Nat.le_refl _, fun x hx => ?_⟩
  by_cases hxs : x = s
  · subst hxs
    simp [Heap.addClause, Heap.modifyStmt, upd]
  · simp [Heap.addClause, Heap.modifyStmt, upd, hxs]

theorem Heap.addClause_stable (h : Heap) (s : Nat) (c : Clause) : h.Stable (h.addClause s c) :=
  ⟨Nat.le_refl _, fun _ _ => ⟨rfl, rfl⟩⟩

theorem addError_stable (h : Heap) (a : Nat) (e : Bool) : h.Stable (addError h a e) := by
  refine ⟨Nat.le_refl _, fun x hx => ?_⟩
  by_cases hxa : x = a
  · subst hxa
    simp [addError, Heap.modifyDB, upd]
  · simp [addError, Heap.modifyDB, upd, hxa]

/-- The bodies that the model follows to the end. `Transaction`, `ToSQL` and
`Open` take or give a callback or a pool, and an escape hands the receiver to
code the model does not see: a run that meets one is not about them. -/
def Body.Supported : Body → Bool
  | .chainCall .. => true
  | .writeInPlace _ => true
  | .sessionCall _ => true
  | .debugCall => true
  | .beginCall _ => true
  | .addErrorCall _ => true
  | .stateRead => true
  | .endTxCall _ => true
  | _ => false

/-- The calls that give the receiver back: a chain method on a `clone == 0`
value, and `Commit` and `Rollback`. -/
def Body.returnsSelf : Body → Bool
  | .chainCall _ true => true
  | .endTxCall _ => true
  | _ => false

theorem Body.run_grows {h : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd) (b : Body)
    (hb : b.Supported = true) : h.Grows (b.run h a).heap ∧ h.Stable (b.run h a).heap := by
  have hctx : (h.stmts (h.dbs a).stmt).ctx = true := hw.1 _ (hw.2 a ha)
  cases b with
  | chainCall c ret =>
    cases hc : (h.dbs a).clone
    · have e := chain_zero h a c hc
      simp only [Body.run, e]
      exact ⟨Heap.addClause_grows _ _ _, Heap.addClause_stable _ _ _⟩
    · obtain ⟨k, d⟩ := chain_cloned_kept h a c (by simp [hc])
      exact ⟨k.grows, d.stable⟩
    · obtain ⟨k, d⟩ := chain_cloned_kept h a c (by simp [hc])
      exact ⟨k.grows, d.stable⟩
  | writeInPlace c => exact ⟨Heap.addClause_grows _ _ _, Heap.addClause_stable _ _ _⟩
  | escapes _ => simp [Body.Supported] at hb
  | sessionCall cfg =>
    obtain ⟨k, d⟩ := session_kept h a cfg
    exact ⟨k.grows, d.stable⟩
  | debugCall =>
    obtain ⟨k, d⟩ := debug_kept h a
    exact ⟨k.grows, d.stable⟩
  | openCall => simp [Body.Supported] at hb
  | beginCall ok =>
    obtain ⟨k, d⟩ := begin_kept hctx ok
    exact ⟨k.grows, d.stable⟩
  | transactionCall _ _ => simp [Body.Supported] at hb
  | toSQLCall => simp [Body.Supported] at hb
  | addErrorCall e => exact ⟨⟨Nat.le_refl _, fun _ _ => List.prefix_refl _⟩, addError_stable h a e⟩
  | stateRead => exact ⟨.refl h, .refl h⟩
  | endTxCall ok => exact ⟨⟨Nat.le_refl _, fun _ _ => List.prefix_refl _⟩, addError_stable h a _⟩

end GormReuse.Gorm
