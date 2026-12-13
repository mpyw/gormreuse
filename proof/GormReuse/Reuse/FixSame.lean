import GormReuse.Reuse.FixRemoves

/-!
# The fixed program builds the same SQL

`Prog.fix_same_sql` says that on a path that reads each value at most once, the
fixed program builds the same queries as the original, in the same order. A
path that reads a value twice reuses it, and the fix is made to change what
that path builds.
-/

namespace GormReuse.Reuse
open GormReuse.Gorm

theorem Step.exec_chainCall (s : State) (y x k : Nat) :
    Step.exec s ⟨y, x, .chainCall k true⟩
      = ⟨(chain s.heap (s.env x) k).1, upd s.env y (chain s.heap (s.env x) k).2⟩ := by
  simp [Step.exec, Body.run]

theorem Step.exec_sessionCall (s : State) (y x : Nat) :
    Step.exec s ⟨y, x, .sessionCall {}⟩
      = ⟨(session s.heap (s.env x) {}).1, upd s.env y (session s.heap (s.env x) {}).2⟩ := by
  simp [Step.exec, Body.run]

/-- A chain method on a receiver that is not `clone == 1` returns a `clone == 0`
result with the receiver's clauses and the new one. It is the receiver
itself, which the call wrote (`clone == 0`), or a new instance with a
Statement of its own (`clone == 2`). Every other handle keeps its clauses
unless it shares the Statement that was written. -/
theorem chain_frame {h : Heap} (hw : h.Wf) {a : Nat} (k : Clause) (hc : (h.dbs a).clone ≠ .one) :
    ((chain h a k).1.dbs (chain h a k).2).clone = .zero
    ∧ (chain h a k).1.clausesOf (chain h a k).2 = h.clausesOf a ++ [k]
    ∧ (∀ b, b < h.nd → (chain h a k).1.dbs b = h.dbs b)
    ∧ (∀ b, b < h.nd → ((h.dbs b).stmt ≠ (h.dbs a).stmt ∨ (h.dbs a).clone ≠ .zero) →
        (chain h a k).1.clausesOf b = h.clausesOf b)
    ∧ (((h.dbs a).clone = .zero ∧ (chain h a k).2 = a
          ∧ ((chain h a k).1.dbs a).stmt = (h.dbs a).stmt)
      ∨ ((h.dbs a).clone ≠ .zero ∧ (chain h a k).2 = h.nd
          ∧ ((chain h a k).1.dbs h.nd).stmt = h.ns)) := by
  by_cases hz : (h.dbs a).clone = .zero
  · have e := chain_zero h a k hz
    refine ⟨?_, chain_zero_clauses h a k hz, ?_, ?_, Or.inl ⟨hz, by rw [e], ?_⟩⟩
    · rw [e]; simpa [Heap.addClause, Heap.modifyStmt_dbs] using hz
    · intro b _; rw [e]; rfl
    · intro b hb hne
      rcases hne with hne | hne
      · rw [e]
        simp [Heap.clausesOf, Heap.addClause, Heap.modifyStmt, upd, hne]
      · exact absurd hz hne
    · rw [e]; rfl
  · have hc2 : (h.dbs a).clone = .two := by
      cases hcl : (h.dbs a).clone
      · exact absurd hcl hz
      · exact absurd hcl hc
      · rfl
    obtain ⟨hres, hcl, hcls⟩ := chain_cloned_clauses h a k hz
    obtain ⟨hs, hd⟩ := chain_cloned_kept h a k hz
    obtain ⟨_, _, _, hnew⟩ := getInstance_cloned h a hz
    refine ⟨hcl, ?_, fun b hb => hd.2 b hb, fun b hb _ => ?_, Or.inr ⟨hz, hres, ?_⟩⟩
    · rw [hcls]; simp [hc2]
    · have h1 : (chain h a k).1.dbs b = h.dbs b := hd.2 b hb
      have h2 := hs.2 (h.dbs b).stmt (hw.2 b hb)
      simp only [Heap.clausesOf, h1, h2]
    · have : (chain h a k).1.dbs h.nd = (getInstance h a).1.dbs h.nd := by
        simp [chain, Heap.addClause, Heap.modifyStmt_dbs, getInstance_cloned h a hz |>.1]
      rw [this, hnew]

theorem session_frame {h : Heap} (hw : h.Wf) (a : Nat) :
    (session h a {}).2 = h.nd
    ∧ ((session h a {}).1.dbs h.nd).clone = .two
    ∧ ((session h a {}).1.dbs h.nd).stmt = (h.dbs a).stmt
    ∧ (session h a {}).1.clausesOf h.nd = h.clausesOf a
    ∧ (∀ b, b < h.nd → (session h a {}).1.dbs b = h.dbs b)
    ∧ (∀ b, b < h.nd → (session h a {}).1.clausesOf b = h.clausesOf b) := by
  have hi : ({} : Session).initialized = false := rfl
  have hf : ({} : Session).forks = false := rfl
  obtain ⟨hres, hcl⟩ := session_clone h a {} hi
  obtain ⟨hs, hd⟩ := session_kept h a {}
  refine ⟨hres, by simpa using hcl, session_shares h a {} hi hf, session_clauses h a {} hi,
    fun b hb => hd.2 b hb, fun b hb => ?_⟩
  have h1 := hd.2 b hb
  have h2 := hs.2 (h.dbs b).stmt (hw.2 b hb)
  simp only [Heap.clausesOf, h1, h2]

/-- The original run is in `s`, and the fixed run in `s'`. `F` is the values
that a later instruction reads and that are made already. `m x` is the value
that holds in the fixed run what `x` holds in the original, and `cl x` is its
`clone`. In the original a value is `clone == 0`. In the fixed run it is
`clone == 0`, or `clone == 2` when it is a `Session` copy. In both the
clauses are the same, and no two values are at one Statement, so a call on one
writes no other. -/
structure Sim (b : Nat) (m : Val → Val) (cl : Val → Clone) (F : Val → Prop) (s s' : State) :
    Prop where
  valid : s.Valid
  valid' : s'.Valid
  lt : ∀ x, F x → x < b
  name : ∀ x, F x → m x = x ∨ m x = x + b
  zero : ∀ x, F x → (s.heap.dbs (s.env x)).clone = .zero
  clone' : ∀ x, F x → (s'.heap.dbs (s'.env (m x))).clone = cl x
  clauses : ∀ x, F x → s'.heap.clausesOf (s'.env (m x)) = s.heap.clausesOf (s.env x)
  apart : ∀ x y, F x → F y → x ≠ y →
    (s.heap.dbs (s.env x)).stmt ≠ (s.heap.dbs (s.env y)).stmt
  apart' : ∀ x y, F x → F y → x ≠ y →
    (s'.heap.dbs (s'.env (m x))).stmt ≠ (s'.heap.dbs (s'.env (m y))).stmt

theorem Sim.congr {b : Nat} {m cl : _} {F s s'} (S : Sim b m cl F s s') {m2 cl2 : _} {G : Val → Prop}
    (hG : ∀ z, G z → F z) (hm : ∀ z, G z → m2 z = m z) (hc : ∀ z, G z → cl2 z = cl z) :
    Sim b m2 cl2 G s s' where
  valid := S.valid
  valid' := S.valid'
  lt := fun x hx => S.lt x (hG x hx)
  name := fun x hx => by rw [hm x hx]; exact S.name x (hG x hx)
  zero := fun x hx => S.zero x (hG x hx)
  clone' := fun x hx => by rw [hm x hx, hc x hx]; exact S.clone' x (hG x hx)
  clauses := fun x hx => by rw [hm x hx]; exact S.clauses x (hG x hx)
  apart := fun x y hx hy => S.apart x y (hG x hx) (hG y hy)
  apart' := fun x y hx hy => by
    rw [hm x hx, hm y hy]; exact S.apart' x y (hG x hx) (hG y hy)

/-- A call `y := x.k` on both sides. The fixed side reads `m x`, which is `x`
or its `Session` copy. -/
theorem Sim.call {b : Nat} {m cl : _} {F s s'} (S : Sim b m cl F s s') {x y : Val} (k : Clause)
    (hx : F x) (hy : ¬ F y) (hyb : y < b) (hcl : cl x ≠ .one) :
    Sim b (upd m y y) (upd cl y .zero) (fun z => z = y ∨ (F z ∧ z ≠ x))
      (Step.exec s ⟨y, x, .chainCall k true⟩) (Step.exec s' ⟨y, m x, .chainCall k true⟩)
    ∧ (chain s.heap (s.env x) k).1.clausesOf (chain s.heap (s.env x) k).2
      = (chain s'.heap (s'.env (m x)) k).1.clausesOf (chain s'.heap (s'.env (m x)) k).2 := by
  have hv := S.valid
  have hv' := S.valid'
  obtain ⟨hw, hr⟩ := hv
  obtain ⟨hw', hr'⟩ := hv'
  have hc1 : (s.heap.dbs (s.env x)).clone ≠ .one := by rw [S.zero x hx]; decide
  have hc1' : (s'.heap.dbs (s'.env (m x))).clone ≠ .one := by rw [S.clone' x hx]; exact hcl
  obtain ⟨z1, c1, d1, o1, r1⟩ := chain_frame hw k hc1
  obtain ⟨z2, c2, d2, o2, r2⟩ := chain_frame hw' k hc1'
  have hne : ∀ z, F z → z ≠ y := fun z hz h => hy (h ▸ hz)
  have hmy : ∀ z, F z → m z ≠ y := by
    intro z hz h
    rcases S.name z hz with e | e
    · exact hne z hz (e ▸ h)
    · have h2 : y = z + b := h.symm.trans e
      exact absurd hyb (Nat.not_lt.2 (by rw [h2]; exact Nat.le_add_left b z))
  have hcx := S.clauses x hx
  have hcx0 := S.zero x hx
  have E1 : (Step.exec s ⟨y, x, .chainCall k true⟩).heap = (chain s.heap (s.env x) k).1 := by
    rw [Step.exec_chainCall]
  have E1y : (Step.exec s ⟨y, x, .chainCall k true⟩).env y = (chain s.heap (s.env x) k).2 := by
    rw [Step.exec_chainCall]; simp [upd]
  have E1z : ∀ z, z ≠ y → (Step.exec s ⟨y, x, .chainCall k true⟩).env z = s.env z := by
    intro z hz; rw [Step.exec_chainCall]; simp [upd, hz]
  have E2 : (Step.exec s' ⟨y, m x, .chainCall k true⟩).heap
      = (chain s'.heap (s'.env (m x)) k).1 := by
    rw [Step.exec_chainCall]
  have E2y : (Step.exec s' ⟨y, m x, .chainCall k true⟩).env y
      = (chain s'.heap (s'.env (m x)) k).2 := by
    rw [Step.exec_chainCall]; simp [upd]
  have E2z : ∀ z, z ≠ y → (Step.exec s' ⟨y, m x, .chainCall k true⟩).env z = s'.env z := by
    intro z hz; rw [Step.exec_chainCall]; simp [upd, hz]
  have Y1 : ∀ z, F z → z ≠ x →
      ((chain s.heap (s.env x) k).1.dbs (chain s.heap (s.env x) k).2).stmt
        ≠ ((chain s.heap (s.env x) k).1.dbs (s.env z)).stmt := by
    intro z hz hzx
    rw [d1 _ (hr z)]
    rcases r1 with ⟨_, e, st⟩ | ⟨h0, _⟩
    · rw [e, st]; exact S.apart x z hx hz (Ne.symm hzx)
    · exact absurd hcx0 h0
  have Y2 : ∀ z, F z → z ≠ x →
      ((chain s'.heap (s'.env (m x)) k).1.dbs (chain s'.heap (s'.env (m x)) k).2).stmt
        ≠ ((chain s'.heap (s'.env (m x)) k).1.dbs (s'.env (m z))).stmt := by
    intro z hz hzx
    rw [d2 _ (hr' _)]
    rcases r2 with ⟨_, e, st⟩ | ⟨_, e, st⟩
    · rw [e, st]; exact S.apart' x z hx hz (Ne.symm hzx)
    · rw [e, st]
      exact Nat.ne_of_gt (hw'.2 _ (hr' _))
  refine ⟨⟨Step.exec_valid S.valid _, Step.exec_valid S.valid' _, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩, ?_⟩
  · rintro z (rfl | ⟨hz, _⟩)
    · exact hyb
    · exact S.lt z hz
  · rintro z (rfl | ⟨hz, _⟩)
    · left; simp [upd]
    · have := hne z hz
      simp only [upd, this, ↓reduceIte]
      exact S.name z hz
  · rintro z (rfl | ⟨hz, _⟩)
    · rw [E1, E1y]; exact z1
    · rw [E1, E1z z (hne z hz), d1 _ (hr z)]; exact S.zero z hz
  · rintro z (rfl | ⟨hz, _⟩)
    · simp only [upd, ↓reduceIte]
      rw [E2, E2y]; exact z2
    · have := hne z hz
      simp only [upd, this, ↓reduceIte]
      rw [E2, E2z _ (hmy z hz), d2 _ (hr' _)]
      exact S.clone' z hz
  · rintro z (rfl | ⟨hz, hzx⟩)
    · simp only [upd, ↓reduceIte]
      rw [E1, E2, E1y, E2y, c1, c2, hcx]
    · have := hne z hz
      simp only [upd, this, ↓reduceIte]
      rw [E1, E2, E1z z this, E2z _ (hmy z hz),
        o1 _ (hr z) (Or.inl (S.apart z x hz hx hzx)),
        o2 _ (hr' _) (Or.inl (S.apart' z x hz hx hzx))]
      exact S.clauses z hz
  · rintro u v (rfl | ⟨hu, hux⟩) (rfl | ⟨hv, hvx⟩) huv
    · exact absurd rfl huv
    · rw [E1, E1y, E1z v (hne v hv)]; exact Y1 v hv hvx
    · rw [E1, E1y, E1z u (hne u hu)]; exact (Y1 u hu hux).symm
    · rw [E1, E1z u (hne u hu), E1z v (hne v hv), d1 _ (hr u), d1 _ (hr v)]
      exact S.apart u v hu hv huv
  · have ey : upd m y y y = y := by simp [upd]
    have ev : ∀ v, F v → upd m y y v = m v := fun v hv => by simp [upd, hne v hv]
    rintro u v (rfl | ⟨hu, hux⟩) (rfl | ⟨hv, hvx⟩) huv
    · exact absurd rfl huv
    · rw [E2, ey, ev v hv, E2y, E2z _ (hmy v hv)]; exact Y2 v hv hvx
    · rw [E2, ey, ev u hu, E2y, E2z _ (hmy u hu)]; exact (Y2 u hu hux).symm
    · rw [E2, ev u hu, ev v hv, E2z _ (hmy u hu), E2z _ (hmy v hv), d2 _ (hr' _), d2 _ (hr' _)]
      exact S.apart' u v hu hv huv
  · rw [c1, c2, hcx]

/-- The `Session` that the fix puts after the call that makes `y`, or at the
top of the body for a parameter. It is a copy that points at the Statement of
`y`.
A value that no later instruction reads is not in `F`, and gets a copy too. -/
theorem Sim.copy {b : Nat} {m cl : _} {F s s'} (S : Sim b m cl F s s') {y : Val}
    (hm : F y → m y = y) :
    Sim b (upd m y (y + b)) (upd cl y .two) F s (Step.exec s' ⟨y + b, y, .sessionCall {}⟩) := by
  obtain ⟨hw', hr'⟩ := S.valid'
  obtain ⟨res, cl2, st, cls, d, cc⟩ := session_frame hw' (s'.env y)
  have hmz : ∀ z, F z → z ≠ y → m z ≠ y + b := by
    intro z hz hne h
    rcases S.name z hz with e | e
    · have h2 : z = y + b := e.symm.trans h
      exact absurd (S.lt z hz) (Nat.not_lt.2 (by rw [h2]; exact Nat.le_add_left b y))
    · exact hne (Nat.add_right_cancel (e.symm.trans h))
  have E : (Step.exec s' ⟨y + b, y, .sessionCall {}⟩).heap = (session s'.heap (s'.env y) {}).1 := by
    rw [Step.exec_sessionCall]
  have Ey : (Step.exec s' ⟨y + b, y, .sessionCall {}⟩).env (y + b) = (session s'.heap (s'.env y) {}).2 := by
    rw [Step.exec_sessionCall]; simp [upd]
  have Ez : ∀ r, r ≠ y + b → (Step.exec s' ⟨y + b, y, .sessionCall {}⟩).env r = s'.env r := by
    intro r hr; rw [Step.exec_sessionCall]; simp [upd, hr]
  have ey : upd m y (y + b) y = y + b := by simp [upd]
  have ev : ∀ v, v ≠ y → upd m y (y + b) v = m v := fun v hv => by simp [upd, hv]
  refine ⟨S.valid, Step.exec_valid S.valid' _, S.lt, ?_, S.zero, ?_, ?_, S.apart, ?_⟩
  · intro z hz
    by_cases hzy : z = y
    · subst hzy; exact Or.inr ey
    · rw [ev z hzy]; exact S.name z hz
  · intro z hz
    by_cases hzy : z = y
    · subst hzy
      rw [ey, E, Ey, res]
      simpa [upd] using cl2
    · rw [ev z hzy, E, Ez _ (hmz z hz hzy), d _ (hr' _)]
      simpa [upd, hzy] using S.clone' z hz
  · intro z hz
    by_cases hzy : z = y
    · subst hzy
      rw [ey, E, Ey, res, cls]
      have := S.clauses z hz
      rwa [hm hz] at this
    · rw [ev z hzy, E, Ez _ (hmz z hz hzy), cc _ (hr' _)]
      exact S.clauses z hz
  · intro u v hu hv huv
    have hs : ∀ w, F w → w ≠ y → ((session s'.heap (s'.env y) {}).1.dbs (s'.env (m w))).stmt
        = (s'.heap.dbs (s'.env (m w))).stmt := fun w hw hwy => by rw [d _ (hr' _)]
    by_cases huy : u = y
    · subst huy
      have hvy : v ≠ u := fun h => huv h.symm
      rw [ey, ev v hvy, E, Ey, Ez _ (hmz v hv hvy), res, st, hs v hv hvy]
      have := S.apart' u v hu hv huv
      rwa [hm hu] at this
    · by_cases hvy : v = y
      · subst hvy
        rw [ey, ev u huy, E, Ey, Ez _ (hmz u hu huy), res, st, hs u hu huy]
        have := S.apart' u v hu hv huv
        rw [hm hv] at this
        exact this
      · rw [ev u huy, ev v hvy, E, Ez _ (hmz u hu huy), Ez _ (hmz v hv hvy), d _ (hr' _),
          d _ (hr' _)]
        exact S.apart' u v hu hv huv

def Op.sql (s : State) : Op → List (List Clause)
  | .call c =>
    match c.body with
    | .chainCall k _ =>
      [(chain s.heap (s.env c.recv) k).1.clausesOf (chain s.heap (s.env c.recv) k).2]
    | _ => []
  | _ => []

def sqls (σ : Nat → Bool) : State → List Entry → List (List Clause)
  | _, [] => []
  | s, e :: es => e.op.sql s ++ sqls σ (e.op.exec σ s) es

theorem sqls_append (σ : Nat → Bool) (s : State) (l₁ l₂ : List Entry) :
    sqls σ s (l₁ ++ l₂) = sqls σ s l₁ ++ sqls σ (exec σ s l₁) l₂ := by
  induction l₁ generalizing s with
  | nil => rfl
  | cons e l ih => simp [sqls, ih, exec_cons, List.append_assoc]

theorem sqls_nil (σ : Nat → Bool) (l : List Entry) (h : ∀ e ∈ l, ∀ s, e.op.sql s = [])
    (s : State) : sqls σ s l = [] := by
  induction l generalizing s with
  | nil => rfl
  | cons e l ih => simp [sqls, h e (by simp), ih (fun x hx => h x (by simp [hx]))]

def frontier (B : List Entry) (z : Val) : Prop :=
  z ∈ B.filterMap Entry.operand ∧ z ∉ B.filterMap (fun e => e.op.dst)

theorem nodup_filterMap_inj {α β : Type} (f : α → Option β) (l : List α)
    (hn : (l.filterMap f).Nodup) {a b : α} (ha : a ∈ l) (hb : b ∈ l) {v : β}
    (hfa : f a = some v) (hfb : f b = some v) : a = b := by
  induction l with
  | nil => simp at ha
  | cons x l ih =>
    simp only [List.mem_cons] at ha hb
    cases hx : f x with
    | none =>
      have hn' : (l.filterMap f).Nodup := by simpa [List.filterMap_cons, hx] using hn
      rcases ha with rfl | ha <;> rcases hb with rfl | hb
      · simp [hx] at hfa
      · simp [hx] at hfa
      · simp [hx] at hfb
      · exact ih hn' ha hb
    | some w =>
      have hn2 : (w :: l.filterMap f).Nodup := by simpa [List.filterMap_cons, hx] using hn
      have hw : w ∉ l.filterMap f := (List.nodup_cons.1 hn2).1
      have hn' : (l.filterMap f).Nodup := (List.nodup_cons.1 hn2).2
      have mem : ∀ c ∈ l, f c = some v → v ∈ l.filterMap f :=
        fun c hc h => List.mem_filterMap.2 ⟨c, hc, h⟩
      rcases ha with rfl | ha <;> rcases hb with rfl | hb
      · rfl
      · have : w = v := Option.some.inj (hx.symm.trans hfa)
        exact absurd (this ▸ mem b hb hfb) hw
      · have : w = v := Option.some.inj (hx.symm.trans hfb)
        exact absurd (this ▸ mem a ha hfa) hw
      · exact ih hn' ha hb

variable {p : Prog}

def Prog.readAs (p : Prog) (x : Val) : Val :=
  if p.sessionVals.contains x then x + p.bound else x

def Prog.cloneOf (p : Prog) (x : Val) : Clone :=
  if p.sessionVals.contains x then .two else .zero

def Prog.ReadsOnce (p : Prog) (σ : Nat → Bool) : Prop :=
  ((p.trace σ).filterMap Entry.operand).Nodup

def Prog.readsOnceB (p : Prog) (σ : Nat → Bool) : Bool :=
  decide ((p.trace σ).filterMap Entry.operand).Nodup

theorem Prog.readsOnceB_sound {σ : Nat → Bool} (h : p.readsOnceB σ = true) : p.ReadsOnce σ :=
  (of_decide_eq_true h : ((p.trace σ).filterMap Entry.operand).Nodup)

def Prog.touched (p : Prog) (σ : Nat → Bool) : Bool :=
  (p.trace σ).any fun e =>
    match e.op with
    | .call c => p.sessionVals.contains c.dst || p.sessionVals.contains c.recv
    | _ => false

theorem Prog.not_session_recv (hf : p.Family) {o : Entry} {c : Call} (hc : (o, c) ∈ p.calls)
    (hfx : p.fixedRoot c.recv = false) : p.sessionVals.contains c.recv = false := by
  cases hs' : p.sessionVals.contains c.recv
  · rfl
  · obtain ⟨w, hw, hfw, hkw, _⟩ := Prog.mem_sessionVals hs'
    unfold Prog.keys at hkw
    rcases List.mem_cons.1 hkw with e | hm
    · have h1 : p.fixedRoot c.recv = true := e ▸ hfw
      rw [hfx] at h1
      exact absurd h1 (by decide)
    · obtain ⟨y, hy, hyd⟩ := List.mem_map.1 hm
      exact absurd hyd.symm (Prog.unread hf hy hc)

/-- On a path that reads each value once, a call of the original reads in the
fixed program the value that `nm` says. No reassignment of its value came
before it on the path, since that is a read of the value too. -/
theorem Prog.rename_eq (hf : p.Family) {σ : Nat → Bool} (hro : p.ReadsOnce σ) {e : Entry}
    {c : Call} (hc : (e, c) ∈ p.calls) (he : e ∈ p.trace σ) :
    p.rename (e, c) = p.readAs c.recv := by
  unfold Prog.rename Prog.readAs
  simp only
  by_cases hfx : p.fixedRoot c.recv = true
  · simp only [hfx, ↓reduceIte]
    have hseg : p.segOf c.recv e.pos = c.recv := by
      rcases Prog.segOf_spec hf.wf c.recv e.pos with ⟨h, _⟩ | ⟨y, hy, _, hlt, _⟩
      · exact h
      · exfalso
        obtain ⟨ye, yc⟩ := y
        obtain ⟨hye, hyop, hyr, hyre⟩ := (Prog.mem_reassigned (p := p)).1 hy
        have hpath := hf.discard_top ye hye yc hyop hyre
        have hyt : ye ∈ p.trace σ := mem_trace.2 ⟨hye, by simp [hpath, Consistent]⟩
        have h1 : ye = e := nodup_filterMap_inj Entry.operand _ hro hyt he
          (by rw [Entry.operand_call hyop, hyr]) (Entry.operand_call (Prog.mem_calls.1 hc).2)
        subst h1
        exact Nat.lt_irrefl _ hlt
    rw [hseg]
  · have hfx' : p.fixedRoot c.recv = false := by simpa using hfx
    simp only [hfx', Bool.false_eq_true, ↓reduceIte]
    rw [Prog.not_session_recv hf hc hfx']
    simp

/-- A program with no merge: every statement is a call. The theorem about the
SQL of the fixed program is for these. -/
def Prog.Flat (p : Prog) : Prop := ∀ e ∈ p.entries, ∃ c, e.op = .call c

def Prog.flatB (p : Prog) : Bool :=
  p.entries.all fun e => match e.op with
    | .call _ => true
    | _ => false

theorem Prog.flatB_sound (h : p.flatB = true) : p.Flat := by
  intro e he
  have := List.all_eq_true.1 h e he
  cases hop : e.op with
  | call c => exact ⟨c, rfl⟩
  | hand _ _ _ => simp [hop] at this
  | phi _ _ _ => simp [hop] at this

/-- What a path reads that it does not make is a parameter. -/
theorem Prog.frontier_param (hf : p.Family) (hflat : p.Flat) {σ : Nat → Bool} {z : Val}
    (hz : frontier (p.trace σ) z) : z ∈ p.params := by
  obtain ⟨hop, hnd⟩ := hz
  obtain ⟨e, he, hez⟩ := List.mem_filterMap.1 hop
  have hem := mem_trace.1 he
  obtain ⟨c, hc⟩ := hflat e hem.1
  have hrecv : c.recv = z := by
    rw [Entry.operand_call hc] at hez
    exact Option.some.inj hez
  rcases hf.wf.2.2.2.1 e hem.1 (c.recv, e.path) (by simp [Entry.reads_call hc]) with
    hp | ⟨d, hd, hdd, _, hpre⟩
  · exact hrecv ▸ hp
  · exfalso
    have hdt : d ∈ p.trace σ := mem_trace.2 ⟨hd, consistent_prefix hpre hem.2⟩
    exact hnd (List.mem_filterMap.2 ⟨d, hdt, by rw [hdd, hrecv]⟩)

theorem map_fst_zipIdx' : ∀ (l : List Nat) (n : Nat), (l.zipIdx n).map Prod.fst = l
  | [], _ => rfl
  | a :: l, n => by simp [List.zipIdx_cons, map_fst_zipIdx' l (n + 1)]

theorem Prog.sim_tops (p : Prog) (σ : Nat → Bool) {m cl : _} {F s s'}
    (S : Sim p.bound m cl F s s') :
    ∀ (l : List (Val × Nat)), (l.map Prod.fst).Nodup → (∀ v ∈ l.map Prod.fst, F v → m v = v) →
    ∃ m' cl', Sim p.bound m' cl' F s (exec σ s' (l.filterMap fun (v, i) =>
        if p.sessionVals.contains v then some (p.fixTop v i) else none))
      ∧ ∀ z, F z →
        m' z = (if z ∈ l.map Prod.fst ∧ p.sessionVals.contains z = true
          then z + p.bound else m z)
        ∧ cl' z = (if z ∈ l.map Prod.fst ∧ p.sessionVals.contains z = true then .two else cl z) := by
  intro l
  induction l generalizing m cl s' with
  | nil =>
    intro _ _
    exact ⟨m, cl, by simpa [exec] using S, fun z _ => by simp⟩
  | cons a l ih =>
    intro hnd hm
    obtain ⟨v, i⟩ := a
    simp only [List.map_cons, List.nodup_cons] at hnd hm
    by_cases hs : p.sessionVals.contains v = true
    · have e : exec σ s' (List.filterMap (fun (v, i) =>
          if p.sessionVals.contains v then some (p.fixTop v i) else none) ((v, i) :: l))
          = exec σ (Step.exec s' ⟨v + p.bound, v, .sessionCall {}⟩) (List.filterMap (fun (v, i) =>
          if p.sessionVals.contains v then some (p.fixTop v i) else none) l) := by
        simp only [List.filterMap_cons, hs, ↓reduceIte, exec_cons]
        rfl
      rw [e]
      have S2 := Sim.copy S (y := v) (fun hv => hm v (List.mem_cons_self ..) hv)
      obtain ⟨m', cl', S', spec⟩ := ih S2 hnd.2 (fun w hw hF => by
        have hwv : w ≠ v := fun h => hnd.1 (h ▸ hw)
        simp only [upd, hwv, ↓reduceIte]
        exact hm w (List.mem_cons_of_mem _ hw) hF)
      refine ⟨m', cl', S', fun z hz => ?_⟩
      obtain ⟨h1, h2⟩ := spec z hz
      by_cases hzv : z = v
      · subst hzv
        have hz : z ∉ l.map Prod.fst := hnd.1
        have c1 : ¬(z ∈ l.map Prod.fst ∧ p.sessionVals.contains z = true) := fun h => hz h.1
        have c2 : z ∈ ((z, i) :: l).map Prod.fst ∧ p.sessionVals.contains z = true :=
          ⟨by simp, hs⟩
        simp only [c1, ↓reduceIte] at h1 h2
        simp only [c2]
        exact ⟨by simpa [upd] using h1, by simpa [upd] using h2⟩
      · simp only [upd, hzv, ↓reduceIte] at h1 h2
        simp only [List.map_cons, List.mem_cons, hzv, false_or]
        exact ⟨h1, h2⟩
    · have hs' : p.sessionVals.contains v = false := by simpa using hs
      have e : exec σ s' (List.filterMap (fun (v, i) =>
          if p.sessionVals.contains v then some (p.fixTop v i) else none) ((v, i) :: l))
          = exec σ s' (List.filterMap (fun (v, i) =>
          if p.sessionVals.contains v then some (p.fixTop v i) else none) l) := by
        simp only [List.filterMap_cons, hs', Bool.false_eq_true, ↓reduceIte]
      rw [e]
      obtain ⟨m', cl', S', spec⟩ := ih S hnd.2 (fun w hw hF => hm w (List.mem_cons_of_mem _ hw) hF)
      refine ⟨m', cl', S', fun z hz => ?_⟩
      obtain ⟨h1, h2⟩ := spec z hz
      by_cases hzv : z = v
      · subst hzv
        have c1 : ¬(z ∈ l.map Prod.fst ∧ p.sessionVals.contains z = true) := fun h => hs h.2
        have c2 : ¬(z ∈ ((z, i) :: l).map Prod.fst ∧ p.sessionVals.contains z = true) :=
          fun h => hs h.2
        simp only [c1, ↓reduceIte] at h1 h2
        simp only [c2, ↓reduceIte]
        exact ⟨h1, h2⟩
      · simp only [List.map_cons, List.mem_cons, hzv, false_or]
        exact ⟨h1, h2⟩

theorem Prog.fixEntry_call {e : Entry} {c : Call} (h : e.op = .call c) :
    p.fixEntry e = p.fixCall e c :: (if p.sessionVals.contains c.dst then [p.fixAfter e c] else []) := by
  simp [Prog.fixEntry, h]

/-- The original and the fixed run, side by side over a path that reads each
value once. At each call they hold the same clauses, and the call builds the
same query. -/
theorem Prog.same_sql_aux (hf : p.Family) (hflat : p.Flat) {σ : Nat → Bool} (hro : p.ReadsOnce σ) (init : State) :
    ∀ (B A : List Entry), p.trace σ = A ++ B →
      Sim p.bound p.readAs p.cloneOf (frontier B) (exec σ init A)
        (exec σ init (p.topSessions ++ A.flatMap p.fixEntry)) →
      sqls σ (exec σ init A) B
        = sqls σ (exec σ init (p.topSessions ++ A.flatMap p.fixEntry)) (B.flatMap p.fixEntry) := by
  intro B
  induction B with
  | nil => intro A _ _; rfl
  | cons e B ih =>
    intro A hsplit S
    have het : e ∈ p.trace σ := by rw [hsplit]; simp
    have hem := mem_trace.1 het
    obtain ⟨c, hop⟩ := hflat e hem.1
    have hcm : (e, c) ∈ p.calls := Prog.mem_calls.2 ⟨hem.1, hop⟩
    obtain ⟨k, hk⟩ : ∃ k, c.body = .chainCall k true := by
      have hb := (hf.chain e hem.1 c hop).2
      cases hcb : c.body <;> simp [Body.isChain, hcb] at hb
      rename_i k ret
      cases ret <;> simp at hb
      exact ⟨k, rfl⟩
    have hdst : e.op.dst = some c.dst := by simp [hop, Op.dst]
    have hopd : e.operand = some c.recv := Entry.operand_call hop
    have hxF : frontier (e :: B) c.recv := by
      refine ⟨by rw [List.filterMap_cons_some hopd]; exact List.mem_cons_self .., fun hmem => ?_⟩
      obtain ⟨d, hd, hdd⟩ := List.mem_filterMap.1 hmem
      exact no_redef hf.wf hsplit (Prog.recv_avail hf hcm) d hd hdd
    have hyF : ¬ frontier (e :: B) c.dst := fun h =>
      h.2 (List.mem_filterMap.2 ⟨e, List.mem_cons_self .., hdst⟩)
    have hnd : (c.recv :: B.filterMap Entry.operand).Nodup := by
      have h1 : (p.trace σ).filterMap Entry.operand
          = A.filterMap Entry.operand ++ c.recv :: B.filterMap Entry.operand := by
        rw [hsplit, List.filterMap_append, List.filterMap_cons_some hopd]
      have := hro
      unfold Prog.ReadsOnce at this
      rw [h1] at this
      exact (List.nodup_append.1 this).2.1
    have hcl : p.cloneOf c.recv ≠ .one := by
      unfold Prog.cloneOf; split <;> decide
    obtain ⟨S1, hsql⟩ := Sim.call S k hxF hyF (Prog.lt_bound_dst hcm) hcl
    have hren : p.rename (e, c) = p.readAs c.recv := Prog.rename_eq hf hro hcm het
    have hE : e.op.exec σ (exec σ init A) = Step.exec (exec σ init A) ⟨c.dst, c.recv, .chainCall k true⟩ := by
      rw [hop]; simp [Op.exec, hk]
    have hE' : (p.fixCall e c).op.exec σ (exec σ init (p.topSessions ++ A.flatMap p.fixEntry))
        = Step.exec (exec σ init (p.topSessions ++ A.flatMap p.fixEntry))
            ⟨c.dst, p.readAs c.recv, .chainCall k true⟩ := by
      simp [Prog.fixCall, Op.exec, hren, hk]
    have horig : exec σ init (A ++ [e]) = Step.exec (exec σ init A) ⟨c.dst, c.recv, .chainCall k true⟩ := by
      rw [exec_append]; simp only [exec, List.foldl_cons, List.foldl_nil]; exact hE
    have hfixed : exec σ init (p.topSessions ++ (A ++ [e]).flatMap p.fixEntry)
        = exec σ (exec σ init (p.topSessions ++ A.flatMap p.fixEntry)) (p.fixEntry e) := by
      rw [List.flatMap_append, ← List.append_assoc, exec_append]
      simp
    generalize exec σ init A = s at *
    generalize hS' : exec σ init (p.topSessions ++ A.flatMap p.fixEntry) = s' at *
    have hG : ∀ z, frontier B z → z = c.dst ∨ (frontier (e :: B) z ∧ z ≠ c.recv) := by
      intro z ⟨hz1, hz2⟩
      by_cases hzy : z = c.dst
      · exact Or.inl hzy
      · refine Or.inr ⟨⟨?_, ?_⟩, ?_⟩
        · rw [List.filterMap_cons_some hopd]; exact List.mem_cons_of_mem _ hz1
        · rw [List.filterMap_cons_some (f := fun e : Entry => e.op.dst) (a := e) hdst]
          simp only [List.mem_cons, not_or]
          exact ⟨hzy, hz2⟩
        · intro hzx
          exact (List.nodup_cons.1 hnd).1 (hzx ▸ hz1)
    have tail : ∃ s2, exec σ (Step.exec s' ⟨c.dst, p.readAs c.recv, .chainCall k true⟩)
          (if p.sessionVals.contains c.dst then [p.fixAfter e c] else []) = s2
        ∧ Sim p.bound p.readAs p.cloneOf (frontier B)
          (Step.exec s ⟨c.dst, c.recv, .chainCall k true⟩) s2 := by
      refine ⟨_, rfl, ?_⟩
      by_cases hsess : p.sessionVals.contains c.dst = true
      · simp only [hsess, ↓reduceIte]
        have S2 := Sim.copy S1 (y := c.dst) (fun _ => by simp [upd])
        refine Sim.congr S2 hG (fun z hz => ?_) (fun z hz => ?_)
        · by_cases hzy : z = c.dst
          · subst hzy; simp only [Prog.readAs, hsess, upd, ↓reduceIte]
          · simp only [upd, hzy, ↓reduceIte]
        · by_cases hzy : z = c.dst
          · subst hzy; simp only [Prog.cloneOf, hsess, upd, ↓reduceIte]
          · simp only [upd, hzy, ↓reduceIte]
      · have hsess' : p.sessionVals.contains c.dst = false := by simpa using hsess
        simp only [hsess', Bool.false_eq_true, ↓reduceIte]
        refine Sim.congr S1 hG (fun z hz => ?_) (fun z hz => ?_)
        · by_cases hzy : z = c.dst
          · subst hzy; simp only [Prog.readAs, hsess', upd, ↓reduceIte, Bool.false_eq_true]
          · simp only [upd, hzy, ↓reduceIte]
        · by_cases hzy : z = c.dst
          · subst hzy; simp only [Prog.cloneOf, hsess', upd, ↓reduceIte, Bool.false_eq_true]
          · simp only [upd, hzy, ↓reduceIte]
    obtain ⟨s2, hs2, S2⟩ := tail
    have hfin : exec σ init (p.topSessions ++ (A ++ [e]).flatMap p.fixEntry) = s2 := by
      rw [hfixed, Prog.fixEntry_call hop, exec_cons, hE', hs2]
    have IH := ih (A ++ [e]) (by rw [hsplit]; simp) (by rw [horig, hfin]; exact S2)
    rw [horig, hfin] at IH
    have hsqlL : e.op.sql s
        = [(chain s.heap (s.env c.recv) k).1.clausesOf (chain s.heap (s.env c.recv) k).2] := by
      simp [Op.sql, hop, hk]
    have hsqlR : (p.fixCall e c).op.sql s'
        = [(chain s'.heap (s'.env (p.readAs c.recv)) k).1.clausesOf
            (chain s'.heap (s'.env (p.readAs c.recv)) k).2] := by
      simp [Prog.fixCall, Op.sql, hren, hk]
    have htail : sqls σ (Step.exec s' ⟨c.dst, p.readAs c.recv, .chainCall k true⟩)
        (if p.sessionVals.contains c.dst then [p.fixAfter e c] else []) = [] := by
      apply sqls_nil
      intro e' he' t
      split at he'
      · simp only [List.mem_singleton] at he'
        subst he'
        simp [Prog.fixAfter, Op.sql, Prog.sessionCall]
      · simp at he'
    rw [List.flatMap_cons, Prog.fixEntry_call hop, List.cons_append]
    simp only [sqls]
    rw [hE, hE', hsqlL, hsqlR, sqls_append, htail, hs2, hsql]
    simp only [List.nil_append, List.cons_append]
    rw [IH]

theorem Prog.fixEntry_path {e e' : Entry} (h : e' ∈ p.fixEntry e) : e'.path = e.path := by
  unfold Prog.fixEntry at h
  split at h
  · simp only [List.mem_cons] at h
    rcases h with rfl | h
    · rfl
    · split at h
      · simp only [List.mem_singleton] at h
        subst h; rfl
      · simp at h
  · simp only [List.mem_singleton] at h
    subst h; rfl

theorem Prog.filter_flatMap_fixEntry (σ : Nat → Bool) :
    ∀ es : List Entry, (es.flatMap p.fixEntry).filter (fun e => Consistent σ e.path)
      = (es.filter fun e => Consistent σ e.path).flatMap p.fixEntry := by
  intro es
  induction es with
  | nil => rfl
  | cons e es ih =>
    rw [List.flatMap_cons, List.filter_append, ih]
    by_cases hc : Consistent σ e.path = true
    · rw [List.filter_cons_of_pos (by simpa using hc), List.flatMap_cons]
      congr 1
      exact List.filter_eq_self.2 fun e' he' => by simpa [Prog.fixEntry_path he'] using hc
    · rw [List.filter_cons_of_neg (by simpa using hc)]
      have : (p.fixEntry e).filter (fun e => Consistent σ e.path) = [] :=
        List.filter_eq_nil_iff.2 fun e' he' => by simpa [Prog.fixEntry_path he'] using hc
      rw [this, List.nil_append]

theorem Prog.fixedTrace (σ : Nat → Bool) :
    p.fixedEntries.filter (fun e => Consistent σ e.path)
      = p.topSessions ++ (p.trace σ).flatMap p.fixEntry := by
  unfold Prog.fixedEntries
  rw [List.filter_append, Prog.filter_flatMap_fixEntry]
  congr 1
  · refine List.filter_eq_self.2 fun e he => ?_
    simp only [Prog.topSessions, List.mem_filterMap] at he
    obtain ⟨⟨v, i⟩, _, h⟩ := he
    split at h
    · injection h with h
      subst h
      simp [Prog.fixTop, Consistent]
    · cases h

theorem Prog.topSessions_sql : ∀ e ∈ p.topSessions, ∀ s, e.op.sql s = [] := by
  intro e he s
  simp only [Prog.topSessions, List.mem_filterMap] at he
  obtain ⟨⟨v, i⟩, _, h⟩ := he
  split at h
  · injection h with h
    subst h
    simp [Prog.fixTop, Op.sql, Prog.sessionCall]
  · cases h

/-- **The fixed program builds the same SQL as the original on a path that
does not reuse.** The path reads each value at most once. The original and the
fixed program run from one state, whose parameters are `clone == 0` and have a
Statement each. The call of the fixed program that stands for a call of the
original builds the same query, in the same order. The `Session`s that the fix
adds build none. -/
theorem Prog.fix_same_sql {init : State} (hf : p.Family) (hflat : p.Flat) (R : Run p init)
    (hpar : ∀ x ∈ p.params, ∀ y ∈ p.params, x ≠ y →
      (init.heap.dbs (init.env x)).stmt ≠ (init.heap.dbs (init.env y)).stmt)
    {σ : Nat → Bool} (hro : p.ReadsOnce σ) :
    sqls σ init (p.fixedEntries.filter fun e => Consistent σ e.path) = sqls σ init (p.trace σ) := by
  rw [Prog.fixedTrace, sqls_append, sqls_nil σ p.topSessions Prog.topSessions_sql init,
    List.nil_append]
  have S0 : Sim p.bound (fun x => x) (fun _ => Clone.zero) (frontier (p.trace σ)) init init :=
    { valid := R.valid
      valid' := R.valid
      lt := fun x hx => Prog.lt_bound_param (Prog.frontier_param hf hflat hx)
      name := fun x _ => Or.inl rfl
      zero := fun x hx => R.zero x (Prog.frontier_param hf hflat hx)
      clone' := fun x hx => R.zero x (Prog.frontier_param hf hflat hx)
      clauses := fun _ _ => rfl
      apart := fun x y hx hy hxy =>
        hpar x (Prog.frontier_param hf hflat hx) y (Prog.frontier_param hf hflat hy) hxy
      apart' := fun x y hx hy hxy =>
        hpar x (Prog.frontier_param hf hflat hx) y (Prog.frontier_param hf hflat hy) hxy }
  have hnd : (p.params.zipIdx.map Prod.fst).Nodup := by
    rw [map_fst_zipIdx']; exact hf.params_nodup
  obtain ⟨m', cl', S1, spec⟩ := Prog.sim_tops p σ S0 p.params.zipIdx hnd (fun _ _ _ => rfl)
  have S2 : Sim p.bound p.readAs p.cloneOf (frontier (p.trace σ)) init (exec σ init p.topSessions) := by
    refine Sim.congr S1 (fun _ hz => hz) (fun z hz => ?_) (fun z hz => ?_)
    · obtain ⟨h1, _⟩ := spec z hz
      have hp : z ∈ p.params.zipIdx.map Prod.fst := by
        rw [map_fst_zipIdx']; exact Prog.frontier_param hf hflat hz
      by_cases hs : p.sessionVals.contains z = true
      · rw [h1]
        simp only [hp, hs, and_self, ↓reduceIte, Prog.readAs]
      · rw [h1]
        have hs' : p.sessionVals.contains z = false := by simpa using hs
        simp only [Prog.readAs, hs', Bool.false_eq_true, ↓reduceIte, and_false]
    · obtain ⟨_, h2⟩ := spec z hz
      have hp : z ∈ p.params.zipIdx.map Prod.fst := by
        rw [map_fst_zipIdx']; exact Prog.frontier_param hf hflat hz
      by_cases hs : p.sessionVals.contains z = true
      · rw [h2]
        simp only [hp, hs, and_self, ↓reduceIte, Prog.cloneOf]
      · rw [h2]
        have hs' : p.sessionVals.contains z = false := by simpa using hs
        simp only [Prog.cloneOf, hs', Bool.false_eq_true, ↓reduceIte, and_false]
  have h0 : exec σ init [] = init := rfl
  have := Prog.same_sql_aux hf hflat hro init (p.trace σ) [] (by simp) (by rw [h0]; simpa using S2)
  rw [h0] at this
  simpa using this.symm

end GormReuse.Reuse
