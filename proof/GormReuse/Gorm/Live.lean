import GormReuse.Gorm.Instance

/-!
# The invariant holds after every call

`Heap.Wf` says that every Statement has a `Context` and every `*gorm.DB`
points at a Statement. `Begin` reads the first (finisher_api.go:683), and
`Facts.lean` needs the second to say that a Statement is allocated. Here is
the proof that every call of the port keeps both, and that a `*gorm.DB`
that exists keeps existing, so a program never runs a call on a heap that
breaks them.
-/

namespace GormReuse.Gorm

/-- What every call proves: the heap stays well formed, it only grows, and
the `*gorm.DB` that the call returns exists. -/
def Heap.Sound (h h' : Heap) (r : Nat) : Prop :=
  h'.Wf ∧ h.nd ≤ h'.nd ∧ r < h'.nd

/-- Well formed, with `n` `*gorm.DB`s. -/
def Heap.Ok (n : Nat) (h : Heap) : Prop := h.Wf ∧ h.nd = n

theorem Heap.cloneStmt_ok {n : Nat} {h : Heap} (ho : h.Ok n) {tx : Nat} (htx : tx < n) :
    (h.cloneStmt tx).Ok n := by
  have hst := ho.1.2 tx (ho.2 ▸ htx)
  have w1 := Heap.addStmt_wf ho.1 (s := h.stmts (h.dbs tx).stmt) (ho.1.1 _ hst)
  exact ⟨Heap.modifyDB_wf w1 tx _ (fun d => Or.inl (by simp [Heap.addStmt])), ho.2⟩

theorem Heap.setCtx_ok {n : Nat} {h : Heap} (ho : h.Ok n) (tx : Nat) : (h.setCtx tx).Ok n :=
  ⟨Heap.modifyStmt_wf ho.1 _ _ (fun _ _ => rfl), ho.2⟩

theorem Heap.setCloneTwo_ok {n : Nat} {h : Heap} (ho : h.Ok n) (tx : Nat) :
    (h.setCloneTwo tx).Ok n :=
  ⟨Heap.modifyDB_wf ho.1 tx _ (fun _ => Or.inr rfl), ho.2⟩

theorem getInstance_sound {h : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd) :
    h.Sound (getInstance h a).1 (getInstance h a).2 := by
  have hst : (h.dbs a).stmt < h.ns := hw.2 a ha
  have hctx := hw.1 _ hst
  cases hcl : (h.dbs a).clone
  · simp [getInstance, hcl, Heap.Sound, hw, ha]
  · have w1 := Heap.addStmt_wf hw
      (s := { h.stmts (h.dbs a).stmt with clauses := [], settings := [] }) hctx
    have w2 := Heap.addDB_wf w1 (d := ⟨h.ns, .zero, (h.dbs a).err⟩) (by simp [Heap.addStmt])
    simp only [getInstance, hcl, Heap.Sound]
    exact ⟨w2, by simp [Heap.addStmt, Heap.addDB], by simp [Heap.addStmt, Heap.addDB]⟩
  · have w1 := Heap.addStmt_wf hw (s := h.stmts (h.dbs a).stmt) hctx
    have w2 := Heap.addDB_wf w1 (d := ⟨h.ns, .zero, (h.dbs a).err⟩) (by simp [Heap.addStmt])
    simp only [getInstance, hcl, Heap.Sound]
    exact ⟨w2, by simp [Heap.addStmt, Heap.addDB], by simp [Heap.addStmt, Heap.addDB]⟩

theorem chain_sound {h : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd) (c : Clause) :
    h.Sound (chain h a c).1 (chain h a c).2 := by
  obtain ⟨hw1, hn, hr⟩ := getInstance_sound hw ha
  refine ⟨?_, hn, hr⟩
  exact Heap.modifyStmt_wf hw1 _ _ (fun t ht => by simpa using ht)

theorem sessionBase_ok {h : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd) (cfg : Session) :
    (sessionBase h a cfg).Ok (h.nd + 1) := by
  have w1 : (h.addDB ⟨(h.dbs a).stmt, .one, (h.dbs a).err⟩).Ok (h.nd + 1) :=
    ⟨Heap.addDB_wf hw (hw.2 a ha), rfl⟩
  have htx : h.nd < h.nd + 1 := Nat.lt_succ_self _
  unfold sessionBase
  dsimp only
  split <;> split <;> split <;>
    repeat' first
      | assumption
      | apply Heap.cloneStmt_ok
      | apply Heap.setCtx_ok
      | apply Heap.setCloneTwo_ok

theorem Heap.Sound.then {h h' h'' : Heap} {r r' : Nat} (a : h.Sound h' r) (b : h'.Sound h'' r') :
    h.Sound h'' r' :=
  ⟨b.1, Nat.le_trans a.2.1 b.2.1, b.2.2⟩

theorem session_sound {h : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd) (cfg : Session) :
    h.Sound (session h a cfg).1 (session h a cfg).2 := by
  obtain ⟨hw', hn⟩ := sessionBase_ok hw ha cfg
  by_cases hi : cfg.initialized = true
  · have := getInstance_sound hw' (a := h.nd) (by omega)
    simp only [session, hi, ite_true]
    exact ⟨this.1, by have := this.2.1; omega, this.2.2⟩
  · have hf : cfg.initialized = false := by simpa using hi
    simp [session, hf]
    exact ⟨hw', by omega, by omega⟩

theorem debug_sound {h : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd) :
    h.Sound (debug h a).1 (debug h a).2 := by
  obtain ⟨hw1, hn, hr⟩ := getInstance_sound hw ha
  have := session_sound hw1 hr ({} : Session)
  exact (show h.Sound (getInstance h a).1 (getInstance h a).2 from ⟨hw1, hn, hr⟩).then this

theorem withContext_sound {h : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd) (ctx : Bool) :
    h.Sound (withContext h a ctx).1 (withContext h a ctx).2 :=
  session_sound hw ha _

theorem openDB_sound {h : Heap} (hw : h.Wf) : h.Sound (openDB h).1 (openDB h).2 := by
  have w1 := Heap.addStmt_wf hw (s := ⟨[], [], .pool, true⟩) rfl
  have w2 := Heap.addDB_wf w1 (d := ⟨h.ns, .one, false⟩) (by simp [Heap.addStmt])
  exact ⟨w2, by simp [openDB, Heap.addStmt, Heap.addDB], by simp [openDB, Heap.addStmt, Heap.addDB]⟩

theorem addError_ok {n : Nat} {h : Heap} (ho : h.Ok n) (a : Nat) (e : Bool) :
    (addError h a e).Ok n :=
  ⟨Heap.modifyDB_wf ho.1 a _ (fun _ => Or.inr rfl), ho.2⟩

theorem begin_sound {h : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd) (ok : Bool) :
    h.Sound (begin h a ok).1 (begin h a ok).2 := by
  obtain ⟨hw1, hn1, hr1⟩ := getInstance_sound hw ha
  obtain ⟨hw2, hn2, hr2⟩ := session_sound hw1 hr1 (beginCfg h a)
  have hn : h.nd ≤ _ := Nat.le_trans hn1 hn2
  unfold begin
  dsimp only
  split
  · split
    · exact ⟨Heap.modifyStmt_wf hw2 _ _ (fun _ ht => ht), hn, hr2⟩
    · exact ⟨(addError_ok ⟨hw2, rfl⟩ _ _).1, hn, hr2⟩
  · exact ⟨(addError_ok ⟨hw2, rfl⟩ _ _).1, hn, hr2⟩

theorem transaction_sound {h : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd) (nested ok : Bool) :
    h.Sound (transaction h a nested ok).1 (transaction h a nested ok).2 := by
  unfold transaction
  dsimp only
  split
  · split
    · have w1 : (addError h a (!ok)).Wf := (addError_ok ⟨hw, rfl⟩ a _).1
      have hn : (addError h a (!ok)).nd = h.nd := rfl
      have := session_sound w1 (a := a) (by omega)
        ({ newDB := decide ((h.dbs a).clone = .one) } : Session)
      exact ⟨this.1, by have := this.2.1; omega, this.2.2⟩
    · exact session_sound hw ha _
  · exact begin_sound hw ha ok

theorem toSQL_sound {h : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd) :
    h.Sound (toSQL h a).1 (toSQL h a).2 := by
  have hs := session_sound hw ha ({} : Session)
  exact hs.then (getInstance_sound hs.1 hs.2.2)

theorem endTx_sound {h : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd) (ok : Bool) :
    h.Sound (endTx h a ok).1 (endTx h a ok).2 :=
  ⟨(addError_ok ⟨hw, rfl⟩ a _).1, Nat.le_refl _, ha⟩

/-- Every body keeps the heap well formed, and the `*gorm.DB` that it
returns, or hands to a callback, exists. -/
theorem Body.run_sound {h : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd) (b : Body) :
    (b.run h a).heap.Wf ∧ h.nd ≤ (b.run h a).heap.nd
      ∧ (∀ r, (b.run h a).result = some r → r < (b.run h a).heap.nd)
      ∧ (∀ r, (b.run h a).seen = some r → r < (b.run h a).heap.nd) := by
  cases b with
  | chainCall c ret =>
    have := chain_sound hw ha c
    refine ⟨this.1, this.2.1, fun r hr => ?_, fun r hr => by simp [Body.run] at hr⟩
    cases ret <;> simp [Body.run] at hr ⊢
    subst hr; exact this.2.2
  | writeInPlace c =>
    exact ⟨Heap.modifyStmt_wf hw _ _ (fun _ ht => by simpa using ht), Nat.le_refl _,
      fun r hr => by simp [Body.run] at hr, fun r hr => by simp [Body.run] at hr⟩
  | escapes ret =>
    refine ⟨hw, Nat.le_refl _, fun r hr => ?_, fun r hr => by simp [Body.run] at hr⟩
    cases ret <;> simp [Body.run] at hr ⊢
    subst hr; exact ha
  | sessionCall cfg =>
    have := session_sound hw ha cfg
    refine ⟨this.1, this.2.1, fun r hr => ?_, fun r hr => by simp [Body.run] at hr⟩
    simp [Body.run] at hr ⊢; subst hr; exact this.2.2
  | debugCall =>
    have := debug_sound hw ha
    refine ⟨this.1, this.2.1, fun r hr => ?_, fun r hr => by simp [Body.run] at hr⟩
    simp [Body.run] at hr ⊢; subst hr; exact this.2.2
  | openCall =>
    have := openDB_sound hw
    refine ⟨this.1, this.2.1, fun r hr => ?_, fun r hr => by simp [Body.run] at hr⟩
    simp [Body.run] at hr ⊢; subst hr; exact this.2.2
  | beginCall ok =>
    have := begin_sound hw ha ok
    refine ⟨this.1, this.2.1, fun r hr => ?_, fun r hr => by simp [Body.run] at hr⟩
    simp [Body.run] at hr ⊢; subst hr; exact this.2.2
  | transactionCall nested ok =>
    have := transaction_sound hw ha nested ok
    refine ⟨this.1, this.2.1, fun r hr => by simp [Body.run] at hr, fun r hr => ?_⟩
    simp [Body.run] at hr ⊢; subst hr; exact this.2.2
  | toSQLCall =>
    have := toSQL_sound hw ha
    refine ⟨this.1, this.2.1, fun r hr => by simp [Body.run] at hr, fun r hr => ?_⟩
    simp [Body.run] at hr ⊢; subst hr; exact this.2.2
  | addErrorCall e =>
    exact ⟨(addError_ok ⟨hw, rfl⟩ a e).1, Nat.le_refl _, fun r hr => by simp [Body.run] at hr,
      fun r hr => by simp [Body.run] at hr⟩
  | stateRead =>
    exact ⟨hw, Nat.le_refl _, fun r hr => by simp [Body.run] at hr,
      fun r hr => by simp [Body.run] at hr⟩
  | endTxCall ok =>
    have := endTx_sound hw ha ok
    refine ⟨this.1, this.2.1, fun r hr => ?_, fun r hr => by simp [Body.run] at hr⟩
    simp [Body.run] at hr ⊢; subst hr; exact this.2.2

end GormReuse.Gorm
