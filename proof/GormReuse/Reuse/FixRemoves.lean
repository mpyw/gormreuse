import GormReuse.Reuse.FixShape

/-!
# The fix removes the report

For a program of `Prog.Family`, every `reuse` report that the analyzer gives the
fixed program is on a root that a `Phi` merges, or on a root that the fix did
not touch because it refuses to (`Prog.withheld`) and that the original reuses
(`Prog.reuses`). So a root that the fix is offered for, and that no `Phi`
merges, has no report after it.
-/

namespace GormReuse.Reuse
open GormReuse.Gorm

variable {p : Prog}

theorem Prog.segOf_spec (hwf : p.WellFormed) (u : Val) (P : Nat) :
    (p.segOf u P = u ∧ ∀ y ∈ p.reassigned u, ¬ y.1.pos < P) ∨
    (∃ y ∈ p.reassigned u, p.segOf u P = y.2.dst ∧ y.1.pos < P
      ∧ ∀ x ∈ p.reassigned u, x.1.pos < P → x.1.pos ≤ y.1.pos) := by
  have hord := Prog.reassigned_pairwise hwf u
  unfold Prog.segOf
  generalize hL : (p.reassigned u).filter (fun x => decide (x.1.pos < P)) = L
  have hmem : ∀ y, y ∈ L ↔ y ∈ p.reassigned u ∧ y.1.pos < P := by
    intro y; rw [← hL]; simp
  have hLord : L.Pairwise (fun a b => a.1.pos < b.1.pos) := hL ▸ hord.filter _
  cases hl : L.getLast? with
  | none =>
    left
    refine ⟨rfl, fun y hy hlt => ?_⟩
    have h1 : y ∈ L := (hmem y).2 ⟨hy, hlt⟩
    have h2 : L = [] := List.getLast?_eq_none_iff.1 hl
    simp [h2] at h1
  | some y =>
    right
    obtain ⟨ys, hys⟩ := List.getLast?_eq_some_iff.1 hl
    have hy : y ∈ L := List.mem_of_getLast? hl
    refine ⟨y, ((hmem y).1 hy).1, rfl, ((hmem y).1 hy).2, fun x hx hxP => ?_⟩
    have hxL : x ∈ L := (hmem x).2 ⟨hx, hxP⟩
    rw [hys] at hxL hLord
    rcases List.mem_append.1 hxL with h | h
    · exact Nat.le_of_lt ((List.pairwise_append.1 hLord).2.2 x h y (by simp))
    · simp only [List.mem_singleton] at h
      subst h
      exact Nat.le_refl _

theorem Prog.mem_keys_segOf (hwf : p.WellFormed) (u : Val) (P : Nat) : p.segOf u P ∈ p.keys u := by
  unfold Prog.keys
  rcases Prog.segOf_spec hwf u P with ⟨h, _⟩ | ⟨y, hy, h, _⟩
  · rw [h]; simp
  · rw [h]; exact List.mem_cons_of_mem _ (List.mem_map.2 ⟨y, hy, rfl⟩)

theorem Prog.reassigned_discard {u : Val} {y : Entry × Call} (h : y ∈ p.reassigned u) :
    p.reassignable y.2 = true :=
  ((Prog.mem_reassigned (p := p) (e := y.1) (c := y.2)).1 h).2.2.2

/-- Nothing reads what a reassigned statement makes. -/
theorem Prog.unread (hf : p.Family) {u : Val} {y : Entry × Call} (hy : y ∈ p.reassigned u)
    {o : Entry} {c : Call} (hc : (o, c) ∈ p.calls) : c.recv ≠ y.2.dst := by
  have hy' := (Prog.mem_reassigned (p := p) (e := y.1) (c := y.2)).1 hy
  have hc' := Prog.mem_calls.1 hc
  exact hf.discard_unread y.1 hy'.1 y.2 hy'.2.1 (Prog.reassigned_discard hy) o hc'.1 c hc'.2

theorem Prog.mem_roots_of_fixed {r : Val} (h : p.fixedRoot r = true) : r ∈ p.roots := by
  unfold Prog.fixedRoot at h
  simp only [Bool.and_eq_true] at h
  exact List.contains_iff_mem.1 h.1.1.1

theorem Prog.mem_sessionVals {k : Val} (h : p.sessionVals.contains k = true) :
    ∃ u, u ∈ p.roots ∧ p.fixedRoot u = true ∧ k ∈ p.keys u ∧ p.conflict u k = true := by
  unfold Prog.sessionVals at h
  obtain ⟨u, hu, hk⟩ := List.mem_flatMap.1 (List.contains_iff_mem.1 h)
  unfold Prog.sessionKeys at hk
  split at hk
  · rename_i hfx
    obtain ⟨hk1, hk2⟩ := List.mem_filter.1 hk
    exact ⟨u, hu, hfx, hk1, hk2⟩
  · simp at hk

theorem Prog.sessionVals_of {u k : Val} (hu : u ∈ p.roots) (hfx : p.fixedRoot u = true)
    (hk : k ∈ p.keys u) (hc : p.conflict u k = true) : p.sessionVals.contains k = true := by
  apply List.contains_iff_mem.2
  unfold Prog.sessionVals
  refine List.mem_flatMap.2 ⟨u, hu, ?_⟩
  unfold Prog.sessionKeys
  simp only [hfx, ↓reduceIte]
  exact List.mem_filter.2 ⟨hk, hc⟩

/-- A call of the original reads a Session copy, or a value that gets no
Session. -/
theorem Prog.rename_lt (hf : p.Family) {o : Entry} {c : Call} (hc : (o, c) ∈ p.calls)
    (h : p.rename (o, c) < p.bound) : p.sessionVals.contains (p.rename (o, c)) = false := by
  unfold Prog.rename at h ⊢
  simp only at h ⊢
  by_cases hfx : p.fixedRoot c.recv = true
  · simp only [hfx, ↓reduceIte] at h ⊢
    by_cases hs : p.sessionVals.contains (p.segOf c.recv o.pos) = true
    · simp only [hs, ↓reduceIte] at h
      exact absurd h (Nat.not_lt.2 (Nat.le_add_left _ _))
    · simp only [hs, Bool.false_eq_true, ↓reduceIte]
  · simp only [hfx, Bool.false_eq_true, ↓reduceIte] at h ⊢
    cases hs' : p.sessionVals.contains c.recv
    · rfl
    · obtain ⟨w, hw, hfw, hkw, _⟩ := Prog.mem_sessionVals hs'
      unfold Prog.keys at hkw
      rcases List.mem_cons.1 hkw with e | hm
      · exact absurd (e ▸ hfw) hfx
      · obtain ⟨y, hy, hyd⟩ := List.mem_map.1 hm
        exact absurd hyd.symm (Prog.unread hf hy hc)

theorem Prog.rename_cases (hf : p.Family) {o : Entry} {c : Call} (hc : (o, c) ∈ p.calls) {r : Val}
    (hr : p.rename (o, c) = r) (hlt : r < p.bound) :
    (p.fixedRoot c.recv = false ∧ c.recv = r) ∨
    (p.fixedRoot c.recv = true ∧ p.segOf c.recv o.pos = r ∧ p.sessionVals.contains r = false) := by
  have h0 := Prog.rename_lt hf hc (hr ▸ hlt)
  rw [hr] at h0
  unfold Prog.rename at hr
  simp only at hr
  by_cases hfx : p.fixedRoot c.recv = true
  · simp only [hfx, ↓reduceIte] at hr
    right
    by_cases hs : p.sessionVals.contains (p.segOf c.recv o.pos) = true
    · simp only [hs, ↓reduceIte] at hr
      exact absurd hlt (Nat.not_lt.2 (hr ▸ Nat.le_add_left _ _))
    · simp only [hs, Bool.false_eq_true, ↓reduceIte] at hr
      exact ⟨hfx, hr, h0⟩
  · simp only [hfx, Bool.false_eq_true, ↓reduceIte] at hr
    left
    exact ⟨by simpa using hfx, hr⟩

/-- A use that reads `r` in the fixed program is of `r`, or of the root that a
reassignment of the use's value made `r`. -/
theorem Prog.own (hf : p.Family) {o : Entry} {c : Call} (hc : (o, c) ∈ p.calls) {r : Val}
    (hr : p.rename (o, c) = r) (hlt : r < p.bound) :
    c.recv = r ∨ (p.fixedRoot c.recv = true ∧ ∃ y ∈ p.reassigned c.recv, y.2.dst = r) := by
  rcases Prog.rename_cases hf hc hr hlt with ⟨_, h⟩ | ⟨hfx, hseg, _⟩
  · exact Or.inl h
  · rcases Prog.segOf_spec hf.wf c.recv o.pos with ⟨h, _⟩ | ⟨y, hy, h, _⟩
    · exact Or.inl (h.symm.trans hseg)
    · exact Or.inr ⟨hfx, y, hy, h.symm.trans hseg⟩

theorem Prog.reassigned_mem_calls {u : Val} {y : Entry × Call} (h : y ∈ p.reassigned u) :
    y ∈ p.calls := by
  obtain ⟨ye, yc⟩ := y
  have := (Prog.mem_reassigned (p := p)).1 h
  exact Prog.mem_calls.2 ⟨this.1, this.2.1⟩

theorem Prog.own_eq (hf : p.Family) {o₁ o₂ : Entry} {c₁ c₂ : Call}
    (h₁ : (o₁, c₁) ∈ p.calls) (h₂ : (o₂, c₂) ∈ p.calls) {r : Val}
    (e₁ : p.rename (o₁, c₁) = r) (e₂ : p.rename (o₂, c₂) = r) (hr : r < p.bound) :
    c₁.recv = c₂.recv := by
  rcases Prog.own hf h₁ e₁ hr with a | ⟨_, y, hy, hyd⟩ <;>
    rcases Prog.own hf h₂ e₂ hr with b | ⟨_, y', hy', hyd'⟩
  · exact a.trans b.symm
  · exact absurd (a.trans hyd'.symm) (Prog.unread hf hy' h₁)
  · exact absurd (b.trans hyd.symm) (Prog.unread hf hy h₂)
  · obtain ⟨ye, yc⟩ := y
    obtain ⟨ye', yc'⟩ := y'
    have m := (Prog.mem_reassigned (p := p)).1 hy
    have m' := (Prog.mem_reassigned (p := p)).1 hy'
    have hee := Prog.dst_unique hf.wf (Prog.reassigned_mem_calls hy) (Prog.reassigned_mem_calls hy')
      (hyd.trans hyd'.symm)
    subst hee
    have hcc : yc = yc' := by
      have := m.2.1.symm.trans m'.2.1
      exact Op.call.inj this
    subst hcc
    exact m.2.2.1.symm.trans m'.2.2.1

theorem Prog.mem_segUses {u k : Val} {o : Entry} {c : Call} :
    (o, c) ∈ p.segUses u k ↔ (o, c) ∈ p.usesOf u ∧ p.segOf u o.pos = k := by
  unfold Prog.segUses
  simp [List.mem_filter]

/-- The two statements that a report pairs read one value of the original. The
original reuses it, and the fix is withheld for it, or a `Phi` merges it. -/
theorem Prog.two_reads (hf : p.Family) {o₁ o₂ : Entry} {c₁ c₂ : Call}
    (h₁ : (o₁, c₁) ∈ p.calls) (h₂ : (o₂, c₂) ∈ p.calls) {r : Val}
    (e₁ : p.rename (o₁, c₁) = r) (e₂ : p.rename (o₂, c₂) = r) (hr : r < p.bound)
    (hro : r ∈ p.roots)
    (hlt : o₁.pos < o₂.pos) (hreach : reach o₁.asUse o₂.asUse = true) :
    p.reuses r = true ∧ (p.withheld r = true ∨ r ∈ p.phiEdgeVals) := by
  have hu : c₁.recv = c₂.recv := Prog.own_eq hf h₁ h₂ e₁ e₂ hr
  have m₁ := Prog.mem_calls.1 h₁
  have m₂ := Prog.mem_calls.1 h₂
  rcases Prog.rename_cases hf h₁ e₁ hr with ⟨hf1, hr1⟩ | ⟨hf1, hs1, hn1⟩
  · rcases Prog.rename_cases hf h₂ e₂ hr with ⟨hf2, hr2⟩ | ⟨hf2, _, _⟩
    · have hreu : p.reuses r = true := by
        unfold Prog.reuses
        simp only [List.any_eq_true, Bool.and_eq_true, decide_eq_true_eq]
        exact ⟨(o₁, c₁), Prog.mem_usesOf.2 ⟨m₁.1, m₁.2, hr1⟩, (o₂, c₂),
          Prog.mem_usesOf.2 ⟨m₂.1, m₂.2, hr2⟩, hlt, hreach⟩
      refine ⟨hreu, ?_⟩
      have hnf : p.fixedRoot r = false := hr1 ▸ hf1
      by_cases hw : p.withheld r = true
      · exact Or.inl hw
      · refine Or.inr ?_
        by_cases hm : r ∈ p.phiEdgeVals
        · exact hm
        · exfalso
          have hw' : p.withheld r = false := by simpa using hw
          have : p.fixedRoot r = true := by
            simp [Prog.fixedRoot, List.contains_iff_mem, hro, hreu, hw', hm]
          rw [hnf] at this
          cases this
    · exact absurd (hu ▸ hf1) (by simp [hf2])
  · rcases Prog.rename_cases hf h₂ e₂ hr with ⟨hf2, _⟩ | ⟨hf2, hs2, _⟩
    · exact absurd (hu ▸ hf1) (by simp [hf2])
    · exfalso
      rw [← hu] at hs2
      have hcf : p.conflict c₁.recv r = false := by
        cases hc : p.conflict c₁.recv r
        · rfl
        · have := Prog.sessionVals_of (Prog.mem_roots_of_fixed hf1) hf1 (hs1 ▸ Prog.mem_keys_segOf hf.wf _ _) hc
          rw [hn1] at this
          exact absurd this (by simp)
      have s₁ : (o₁, c₁) ∈ p.segUses c₁.recv r :=
        Prog.mem_segUses.2 ⟨Prog.mem_usesOf.2 ⟨m₁.1, m₁.2, rfl⟩, hs1⟩
      have s₂ : (o₂, c₂) ∈ p.segUses c₁.recv r :=
        Prog.mem_segUses.2 ⟨Prog.mem_usesOf.2 ⟨m₂.1, m₂.2, hu.symm⟩, hs2⟩
      by_cases hre : p.reassignable c₁ = true
      · have hy : (o₁, c₁) ∈ p.reassigned c₁.recv :=
          Prog.mem_reassigned.2 ⟨m₁.1, m₁.2, rfl, hre⟩
        have hs2' : p.segOf c₁.recv o₂.pos = r := hs2
        rcases Prog.segOf_spec hf.wf c₁.recv o₂.pos with ⟨_, hnone⟩ | ⟨y, hy2, hseg, _, hmax⟩
        · exact hnone _ hy hlt
        · have hyd : y.2.dst = r := hseg.symm.trans hs2'
          have hle := hmax _ hy hlt
          rcases Prog.segOf_spec hf.wf c₁.recv o₁.pos with ⟨hn, _⟩ | ⟨y', hy', hseg', hyP', _⟩
          · have hdr : y.2.dst = c₁.recv := hyd.trans (hs1.symm.trans hn)
            have := Prog.recv_ne_dst hf (Prog.reassigned_mem_calls hy2)
            have hrecv := ((Prog.mem_reassigned (p := p) (e := y.1) (c := y.2)).1 hy2).2.2.1
            exact this (hrecv.trans hdr.symm)
          · have hee := Prog.dst_unique hf.wf (Prog.reassigned_mem_calls hy2)
              (Prog.reassigned_mem_calls hy') (hyd.trans (hs1.symm.trans hseg'))
            rw [hee] at hle
            exact absurd hyP' (Nat.not_lt.2 hle)
      · have : p.conflict c₁.recv r = true := by
          unfold Prog.conflict
          simp only [List.any_eq_true, Bool.and_eq_true, Bool.not_eq_true', decide_eq_true_eq]
          exact ⟨(o₁, c₁), s₁, by simpa using hre, (o₂, c₂), s₂, hlt, hreach⟩
        rw [hcf] at this
        exact absurd this (by simp)

theorem Prog.reader (hf : p.Family) {e : Entry} {v : Val} (he : e ∈ p.fixedEntries)
    (hv : e.operand = some v) :
    (∃ o c, (o, c) ∈ p.calls ∧ e = p.fixCall o c ∧ p.rename (o, c) = v)
    ∨ (∃ o c, (o, c) ∈ p.calls ∧ e = p.fixAfter o c ∧ c.dst = v ∧ p.sessionVals.contains v = true)
    ∨ (∃ w i, (w, i) ∈ p.params.zipIdx ∧ e = p.fixTop w i ∧ w = v
        ∧ p.sessionVals.contains v = true) := by
  rcases (Prog.mem_fixedEntries hf).1 he with
    ⟨o, c, ho, rfl⟩ | ⟨o, c, ho, hs, rfl⟩ | ⟨w, i, hw, hs, rfl⟩ | ⟨_, d, i, es, hop⟩
  · refine Or.inl ⟨o, c, ho, rfl, ?_⟩
    simpa [Prog.fixCall, Entry.operand] using hv
  · have : c.dst = v := by simpa [Prog.fixAfter, Prog.sessionCall, Entry.operand] using hv
    exact Or.inr (Or.inl ⟨o, c, ho, rfl, this, this ▸ hs⟩)
  · have : w = v := by simpa [Prog.fixTop, Prog.sessionCall, Entry.operand] using hv
    exact Or.inr (Or.inr ⟨w, i, hw, rfl, this, this ▸ hs⟩)
  · have : e.operand = none := by
      obtain ⟨op, b, ps, pa⟩ := e
      simp only at hop
      subst hop
      rfl
    rw [this] at hv
    cases hv

theorem zipIdx_inj {l : List Nat} (hn : l.Nodup) {v i i' : Nat} (h : (v, i) ∈ l.zipIdx)
    (h' : (v, i') ∈ l.zipIdx) : i = i' := by
  obtain ⟨_, hi, hv⟩ := List.mem_zipIdx h
  obtain ⟨_, hi', hv'⟩ := List.mem_zipIdx h'
  have e1 := List.Nodup.idxOf_getElem hn (i - 0) (by simpa using hi)
  have e2 := List.Nodup.idxOf_getElem hn (i' - 0) (by simpa using hi')
  rw [← hv] at e1
  rw [← hv'] at e2
  omega

theorem mem_of_mem_zipIdx {l : List Nat} {v i : Nat} (h : (v, i) ∈ l.zipIdx) : v ∈ l := by
  obtain ⟨_, hi, hv⟩ := List.mem_zipIdx h
  rw [hv]; exact List.getElem_mem _

theorem reach_fixCall (p : Prog) (o o' : Entry) (c c' : Call) :
    reach (p.fixCall o c).asUse (p.fixCall o' c').asUse = reach o.asUse o'.asUse := by
  simp only [reach, Entry.asUse, Prog.fixCall, Prog.slot]
  by_cases h : o.pos < o'.pos
  · have h' : p.params.length + 2 * o.pos < p.params.length + 2 * o'.pos := by omega
    simp [h, h']
  · have h' : ¬ p.params.length + 2 * o.pos < p.params.length + 2 * o'.pos := by omega
    simp [h, h']

theorem Prog.call_not_session (hf : p.Family) {o : Entry} {c : Call} (h : (o, c) ∈ p.calls)
    {r : Val} (e : p.rename (o, c) = r) (hr : r < p.bound) : p.sessionVals.contains r = false := by
  have := Prog.rename_lt hf h (e ▸ hr)
  rwa [e] at this

/-- Every `reuse` report that the analyzer gives the fixed program is on a root
that a `Phi` merges, or on a root that the original reuses and the fix is
withheld for. The fix of `internal/fix` is made for a merged root too
(merge.go), and the port is not (`Prog.fixedRoot`): what the port says is that
the report of a root that is not merged is gone, and `merge_fix_needs_second_pass`
is a merged root whose report the fix leaves. A program with no such root has no
report after the fix. -/
theorem Prog.fix_removes (hf : p.Family) (g : Guards) {rep : Report}
    (hrep : rep ∈ p.fixedVerdict g) (hk : rep.kind = Kind.reuse) :
    ∃ r, rep.root = some r ∧ ((p.reuses r = true ∧ p.withheld r = true) ∨ r ∈ p.phiEdgeVals) := by
  rcases Ctx.reuse_origin (p.fixedCtx g) (fun _ => false) hrep hk with
    ⟨e, he, v, r, hv, _, hroot, hdrop⟩ | ⟨es, hes, et, het, vs, vt, r, sid, hvs, hvt, _, _, hroot,
      _, hrs, hrt, hpos, hreach⟩
  · refine ⟨r, hroot, Or.inr ?_⟩
    by_cases hv' : p.IsOrig v
    · rw [Prog.mutableRoots_orig g hf hv'] at hdrop; simp at hdrop
    · exact Prog.mutableRoots_nonorig g hf hv' (List.mem_of_mem_drop hdrop)
  · refine ⟨r, hroot, ?_⟩
    refine (Classical.em (p.IsOrig vs)).elim (fun hos => ?_)
      (fun hos => Or.inr (Prog.mutableRoots_nonorig g hf hos hrs))
    refine (Classical.em (p.IsOrig vt)).elim (fun hot => ?_)
      (fun hot => Or.inr (Prog.mutableRoots_nonorig g hf hot hrt))
    have hvsr : vs = r := by
      rw [Prog.mutableRoots_orig g hf hos] at hrs
      exact (List.mem_singleton.1 hrs).symm
    have hvtr : vt = r := by
      rw [Prog.mutableRoots_orig g hf hot] at hrt
      exact (List.mem_singleton.1 hrt).symm
    have hvs' : es.operand = some r := hvsr ▸ hvs
    have hvt' : et.operand = some r := hvtr ▸ hvt
    have hlt : r < p.bound := by
      rcases hos with h | ⟨o, c, ho, hd⟩
      · exact hvsr ▸ Prog.lt_bound_param h
      · exact hvsr ▸ hd ▸ Prog.lt_bound_dst ho
    have hro : r ∈ p.roots := by
      unfold Prog.roots
      rcases hos with h | ⟨o, c, ho, hd⟩
      · exact List.mem_append_left _ (hvsr ▸ h)
      · exact List.mem_append_right _ (List.mem_map.2 ⟨(o, c), ho, hvsr ▸ hd⟩)
    have hes' : es ∈ p.fixedEntries := hes
    have het' : et ∈ p.fixedEntries := het
    rcases Prog.reader hf hes' hvs' with
      ⟨o₁, c₁, h₁, rfl, e₁⟩ | ⟨o₁, c₁, h₁, rfl, d₁, s₁⟩ | ⟨w₁, i₁, hw₁, rfl, d₁, s₁⟩ <;>
    rcases Prog.reader hf het' hvt' with
      ⟨o₂, c₂, h₂, rfl, e₂⟩ | ⟨o₂, c₂, h₂, rfl, d₂, s₂⟩ | ⟨w₂, i₂, hw₂, rfl, d₂, s₂⟩
    · simp only [Prog.fixCall, Prog.slot] at hpos
      rw [reach_fixCall] at hreach
      obtain ⟨hre, hw⟩ := Prog.two_reads hf h₁ h₂ e₁ e₂ hlt hro (by omega) hreach
      exact hw.elim (fun hw => Or.inl ⟨hre, hw⟩) Or.inr
    · exact absurd s₂ (by rw [Prog.call_not_session hf h₁ e₁ hlt]; simp)
    · exact absurd s₂ (by rw [Prog.call_not_session hf h₁ e₁ hlt]; simp)
    · exact absurd s₁ (by rw [Prog.call_not_session hf h₂ e₂ hlt]; simp)
    · have := Prog.dst_unique hf.wf h₁ h₂ (d₁.trans d₂.symm)
      subst this
      simp only [Prog.fixAfter, Prog.slot] at hpos
      exact absurd hpos (Nat.lt_irrefl _)
    · have e : c₁.dst = w₂ := d₁.trans d₂.symm
      exact absurd (by rw [e]; exact mem_of_mem_zipIdx hw₂) (Prog.dst_not_param hf h₁)
    · exact absurd s₁ (by rw [Prog.call_not_session hf h₂ e₂ hlt]; simp)
    · have e : c₂.dst = w₁ := d₂.trans d₁.symm
      exact absurd (by rw [e]; exact mem_of_mem_zipIdx hw₁) (Prog.dst_not_param hf h₂)
    · have := zipIdx_inj hf.params_nodup hw₁ (d₁.trans d₂.symm ▸ hw₂)
      subst this
      simp only [Prog.fixTop] at hpos
      exact absurd hpos (Nat.lt_irrefl _)

/-- The fix is offered for every root that the original reuses. A `reuse`
report that remains is on a root that a `Phi` merges. -/
theorem Prog.fix_removes_offered_merged (hf : p.Family) (g : Guards)
    (hoffer : ∀ r, p.reuses r = true → p.withheld r = false) {rep : Report}
    (hrep : rep ∈ p.fixedVerdict g) (hk : rep.kind = Kind.reuse) :
    ∃ r, rep.root = some r ∧ r ∈ p.phiEdgeVals := by
  obtain ⟨r, hr, h⟩ := Prog.fix_removes hf g hrep hk
  refine ⟨r, hr, ?_⟩
  rcases h with ⟨hre, hw⟩ | h
  · rw [hoffer r hre] at hw
    exact absurd hw (by simp)
  · exact h

/-- The fix is offered for every root that the original reuses, and no `Phi`
merges a value: the fixed program has no `reuse` report. -/
theorem Prog.fix_removes_offered (hf : p.Family) (g : Guards)
    (hoffer : ∀ r, p.reuses r = true → p.withheld r = false) (hflat : p.phiEdgeVals = [])
    {rep : Report} (hrep : rep ∈ p.fixedVerdict g) : rep.kind ≠ Kind.reuse := by
  intro hk
  obtain ⟨r, _, hm⟩ := Prog.fix_removes_offered_merged hf g hoffer hrep hk
  rw [hflat] at hm
  exact absurd hm (by simp)

end GormReuse.Reuse
