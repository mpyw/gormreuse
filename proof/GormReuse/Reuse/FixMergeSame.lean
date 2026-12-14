import GormReuse.Reuse.FixSame

/-!
# What a value is on a path, through the `Phi`s

A `Phi` copies the value of the edge that control comes in by, so a call that
reads the `Phi` reads what the edge holds. `resv σ A` is the value that each
name stands for once the instructions `A` have run on the path `σ`: a name
that a `Phi` of `A` makes stands for what its edge stands for, and every other
name stands for itself. `readsRes σ ρ B` lists what the calls of `B` read,
each through `ρ` and the `Phi`s that precede it. A path reads each value at
most once when this list has no repeat (`Prog.ReadsOnce`).

`Prog.fix_same_sql` says that on such a path the fixed program builds the same
queries as the original, in the same order. Its proof runs the two side by
side over the instructions of the path. A `Phi` changes the register of its
own name and nothing else, so the relation between the two runs (`Sim`) is
kept over the values that a later call reads through it (`resv`). The facts
that it needs are that `resv` stays in the names that exist
(`Prog.res_closed`), that a register holds what the value it stands for holds
(`Al`), and that a name that the fix gives a `Session` is never a name that a
`Phi` makes or merges (`Prog.sessionVals_not_phi`). The last is why the
theorem is about the port's fix, which leaves a merged value as it is, and
not about the `Session`s that merge.go puts after one.
-/

namespace GormReuse.Reuse
open GormReuse.Gorm

variable {p : Prog}

/-- Induction on a list from its end. -/
theorem snoc_ind {α : Type} {motive : List α → Prop} (nil : motive [])
    (snoc : ∀ A e, motive A → motive (A ++ [e])) (A : List α) : motive A := by
  have : ∀ R : List α, motive R.reverse := by
    intro R
    induction R with
    | nil => exact nil
    | cons a R ih => simpa using snoc _ a ih
  simpa using this A.reverse

/-- One instruction, for the value that each name stands for. -/
def phiStep (σ : Nat → Bool) (ρ : Val → Val) (e : Entry) : Val → Val :=
  match e.op with
  | .phi d _ es => upd ρ d (ρ (pick σ es))
  | _ => ρ

theorem phiStep_call {σ : Nat → Bool} {ρ : Val → Val} {e : Entry} {c : Call}
    (h : e.op = .call c) : phiStep σ ρ e = ρ := by
  simp [phiStep, h]

theorem phiStep_phi {σ : Nat → Bool} {ρ : Val → Val} {e : Entry} {d i : Nat} {es : List Edge}
    (h : e.op = .phi d i es) : phiStep σ ρ e = upd ρ d (ρ (pick σ es)) := by
  simp [phiStep, h]

def resFrom (σ : Nat → Bool) (ρ : Val → Val) (A : List Entry) : Val → Val :=
  A.foldl (phiStep σ) ρ

/-- What each name stands for after the instructions `A`. -/
def resv (σ : Nat → Bool) (A : List Entry) : Val → Val := resFrom σ id A

theorem resFrom_cons (σ : Nat → Bool) (ρ : Val → Val) (e : Entry) (A : List Entry) :
    resFrom σ ρ (e :: A) = resFrom σ (phiStep σ ρ e) A := rfl

theorem resFrom_append (σ : Nat → Bool) (ρ : Val → Val) (A B : List Entry) :
    resFrom σ ρ (A ++ B) = resFrom σ (resFrom σ ρ A) B := by
  simp [resFrom, List.foldl_append]

theorem resv_snoc (σ : Nat → Bool) (A : List Entry) (e : Entry) :
    resv σ (A ++ [e]) = phiStep σ (resv σ A) e := by
  simp [resv, resFrom]

/-- The values that the calls of a list read, in order, each through the
`Phi`s before it. -/
def readsRes (σ : Nat → Bool) : (Val → Val) → List Entry → List Val
  | _, [] => []
  | ρ, e :: es =>
    match e.op with
    | .call c => ρ c.recv :: readsRes σ ρ es
    | .hand _ s _ => ρ s :: readsRes σ ρ es
    | .phi .. => readsRes σ (phiStep σ ρ e) es

theorem readsRes_call {σ : Nat → Bool} {ρ : Val → Val} {e : Entry} {c : Call} (es : List Entry)
    (h : e.op = .call c) : readsRes σ ρ (e :: es) = ρ c.recv :: readsRes σ ρ es := by
  simp [readsRes, h]

theorem readsRes_phi {σ : Nat → Bool} {ρ : Val → Val} {e : Entry} {d i : Nat} {x : List Edge}
    (es : List Entry) (h : e.op = .phi d i x) :
    readsRes σ ρ (e :: es) = readsRes σ (phiStep σ ρ e) es := by
  simp [readsRes, h]

theorem readsRes_append (σ : Nat → Bool) (A B : List Entry) :
    ∀ ρ : Val → Val, readsRes σ ρ (A ++ B) = readsRes σ ρ A ++ readsRes σ (resFrom σ ρ A) B := by
  induction A with
  | nil => intro ρ; rfl
  | cons e A ih =>
    intro ρ
    cases hop : e.op with
    | call c =>
      rw [List.cons_append, readsRes_call _ hop, readsRes_call _ hop, ih,
        resFrom_cons, phiStep_call hop]
      rfl
    | hand id s c =>
      simp only [List.cons_append, readsRes, hop, ih, resFrom_cons, phiStep, List.cons_append]
    | phi d i es =>
      rw [List.cons_append, readsRes_phi _ hop, readsRes_phi _ hop, ih, resFrom_cons]

/-- Every path reads each value at most once. -/
def Prog.ReadsOnce (p : Prog) (σ : Nat → Bool) : Prop := (readsRes σ id (p.trace σ)).Nodup

/-- The path runs a call that reads a name that a `Phi` of the path makes. -/
def Prog.readsPhi (p : Prog) (σ : Nat → Bool) : Bool :=
  (p.trace σ).any fun e =>
    match e.op with
    | .call c => (p.trace σ).any fun e' =>
        match e'.op with
        | .phi d _ _ => d == c.recv
        | _ => false
    | _ => false

def Prog.readsOnceB (p : Prog) (σ : Nat → Bool) : Bool := decide ((readsRes σ id (p.trace σ)).Nodup)

theorem Prog.readsOnceB_sound {σ : Nat → Bool} (h : p.readsOnceB σ = true) : p.ReadsOnce σ :=
  (of_decide_eq_true h : (readsRes σ id (p.trace σ)).Nodup)

/-! ### The names that exist after a prefix of the path -/

/-- `x` is a parameter, or an instruction of `A` makes it. -/
def Prog.Dn (p : Prog) (A : List Entry) (x : Val) : Prop :=
  x ∈ p.params ∨ ∃ e ∈ A, e.op.dst = some x

/-- A `Phi` of `A` makes `x`. -/
def PD (A : List Entry) (x : Val) : Prop := ∃ e ∈ A, ∃ i es, e.op = .phi x i es

theorem resFrom_of_not_pd (σ : Nat → Bool) (A : List Entry) :
    ∀ (ρ : Val → Val) (x : Val), ¬ PD A x → resFrom σ ρ A x = ρ x := by
  induction A with
  | nil => intro ρ x _; rfl
  | cons e A ih =>
    intro ρ x hx
    rw [resFrom_cons, ih _ x (fun h => hx (by
      obtain ⟨e', he', r⟩ := h
      exact ⟨e', List.mem_cons_of_mem _ he', r⟩))]
    cases hop : e.op with
    | call c => rw [phiStep_call hop]
    | hand id s c => simp [phiStep, hop]
    | phi d i es =>
      rw [phiStep_phi hop]
      have : x ≠ d := fun h => hx ⟨e, List.mem_cons_self .., i, es, h ▸ hop⟩
      simp [upd, this]

theorem Prog.dn_mono {A : List Entry} {e : Entry} {x : Val} (h : p.Dn A x) : p.Dn (A ++ [e]) x := by
  rcases h with h | ⟨e', he', hd⟩
  · exact Or.inl h
  · exact Or.inr ⟨e', List.mem_append_left _ he', hd⟩

theorem Prog.dn_snoc {A : List Entry} {e : Entry} {x : Val} (h : p.Dn (A ++ [e]) x) :
    p.Dn A x ∨ e.op.dst = some x := by
  rcases h with h | ⟨e', he', hd⟩
  · exact Or.inl (Or.inl h)
  · rcases List.mem_append.1 he' with h | h
    · exact Or.inl (Or.inr ⟨e', h, hd⟩)
    · rw [List.mem_singleton] at h
      subst h
      exact Or.inr hd

theorem pd_snoc {A : List Entry} {e : Entry} {x : Val} :
    PD (A ++ [e]) x ↔ PD A x ∨ ∃ i es, e.op = .phi x i es := by
  constructor
  · rintro ⟨e', he', r⟩
    rcases List.mem_append.1 he' with h | h
    · exact Or.inl ⟨e', h, r⟩
    · rw [List.mem_singleton] at h
      subst h
      exact Or.inr r
  · rintro (⟨e', he', r⟩ | ⟨i, es, r⟩)
    · exact ⟨e', List.mem_append_left _ he', r⟩
    · exact ⟨e, List.mem_append_right _ (List.mem_singleton_self _), i, es, r⟩

/-- What the name an instruction makes was not before the instruction. -/
theorem Prog.fresh_dst {σ : Nat → Bool} (hwf : p.WellFormed) {A B : List Entry} {e : Entry}
    (hsplit : p.trace σ = A ++ e :: B) {d : Val} (hd : e.op.dst = some d) : ¬ p.Dn A d := by
  have hein : e ∈ p.entries := (mem_trace.1 (by rw [hsplit]; simp)).1
  rintro (hp | ⟨y, hy, hyd⟩)
  · exact hwf.2.2.1 e hein d hd hp
  · have hyin : y ∈ p.entries := (mem_trace.1 (by rw [hsplit]; exact List.mem_append_left _ hy)).1
    have := hwf.2.1 y hyin e hein (by simp [hyd]) (by rw [hyd, hd])
    subst this
    exact absurd (pos_before hwf hsplit y hy) (Nat.lt_irrefl _)

/-- A name that an instruction reads, on a path that takes the arms of the
read, is a name that exists before it. -/
theorem Prog.avail_split {σ : Nat → Bool} (hwf : p.WellFormed) {A B : List Entry} {e : Entry}
    (hsplit : p.trace σ = A ++ e :: B) {x : Edge} (hx : x ∈ e.reads)
    (hc : Consistent σ x.2 = true) : p.Dn A x.1 := by
  have hein : e ∈ p.entries := (mem_trace.1 (by rw [hsplit]; simp)).1
  rcases hwf.2.2.2.1 e hein x hx with hp | ⟨d, hd, hdd, hlt, hpre⟩
  · exact Or.inl hp
  · refine Or.inr ⟨d, ?_, hdd⟩
    have hdt : d ∈ p.trace σ := mem_trace.2 ⟨hd, consistent_prefix hpre hc⟩
    rw [hsplit] at hdt
    rcases List.mem_append.1 hdt with h | h
    · exact h
    · rcases List.mem_cons.1 h with rfl | h
      · exact absurd hlt (Nat.lt_irrefl _)
      · exact absurd (pos_after hwf hsplit d h) (Nat.not_lt.2 (Nat.le_of_lt hlt))

/-- A `Phi` that control reaches takes the value of one of its edges, and that
value exists before the `Phi`. -/
theorem Prog.pick_avail {σ : Nat → Bool} (hwf : p.WellFormed) (hcov : p.PhiCovers)
    {A B : List Entry} {e : Entry} (hsplit : p.trace σ = A ++ e :: B) {d i : Nat}
    {es : List Edge} (hop : e.op = .phi d i es) :
    p.Dn A (pick σ es) ∧ pick σ es ∈ es.map (·.1) := by
  have hem := mem_trace.1 (show e ∈ p.trace σ by rw [hsplit]; simp)
  obtain ⟨x, hx, hxc⟩ := hcov e hem.1 d i es hop σ hem.2
  have hsome : (es.find? fun y => Consistent σ y.2).isSome = true :=
    List.find?_isSome.2 ⟨x, hx, hxc⟩
  obtain ⟨y, hy⟩ := Option.isSome_iff_exists.1 hsome
  have hpick : pick σ es = y.1 := by simp [pick, hy]
  have hyc := List.find?_some hy
  have hymem := List.mem_of_find?_eq_some hy
  refine ⟨?_, hpick ▸ List.mem_map.2 ⟨y, hymem, rfl⟩⟩
  rw [hpick]
  exact Prog.avail_split hwf hsplit (by rw [Entry.reads_phi hop]; exact hymem) hyc

theorem Prog.lt_bound_phi_dst {e : Entry} (he : e ∈ p.entries) {d i : Nat} {es : List Edge}
    (hop : e.op = .phi d i es) : d < p.bound := by
  have := le_sum_of_mem'
    (p.params ++ p.calls.flatMap (fun u => [u.2.dst, u.2.recv]) ++ p.phiVals) d
    (List.mem_append_right _ (by
      unfold Prog.phiVals
      exact List.mem_flatMap.2 ⟨e, he, by simp [hop]⟩))
  exact Nat.lt_succ_of_le this

/-- Every name that exists after a prefix of the path is a name of the
program. -/
theorem Prog.dn_lt (hf : p.Family) {σ : Nat → Bool} {A B : List Entry}
    (hsplit : p.trace σ = A ++ B) {x : Val} (h : p.Dn A x) : x < p.bound := by
  rcases h with h | ⟨e, he, hd⟩
  · exact Prog.lt_bound_param h
  · have hein : e ∈ p.entries :=
      (mem_trace.1 (by rw [hsplit]; exact List.mem_append_left _ he)).1
    rcases hf.shape e hein with ⟨c, hc⟩ | ⟨d, i, es, hp⟩
    · have : c.dst = x := by simpa [hc, Op.dst] using hd
      exact this ▸ Prog.lt_bound_dst (Prog.mem_calls.2 ⟨hein, hc⟩)
    · have : d = x := by simpa [hp, Op.dst] using hd
      exact this ▸ Prog.lt_bound_phi_dst hein hp

/-- A value that a `Phi` merges stays in the names that exist, is not made by
a `Phi`, and what a `Phi` makes stands for a value that a `Phi` merges. -/
theorem Prog.res_closed (hf : p.Family) (hcov : p.PhiCovers) {σ : Nat → Bool} :
    ∀ (A B : List Entry), p.trace σ = A ++ B → ∀ x, p.Dn A x →
      p.Dn A (resv σ A x) ∧ ¬ PD A (resv σ A x)
      ∧ (PD A x → resv σ A x ∈ p.phiEdgeVals) := by
  intro A
  induction A using snoc_ind with
  | nil =>
    intro B _ x hx
    refine ⟨hx, fun ⟨e, he, _⟩ => by simp at he, fun ⟨e, he, _⟩ => by simp at he⟩
  | snoc A e ih =>
    intro B hsplit x hx
    have hsplit' : p.trace σ = A ++ e :: B := by rw [hsplit]; simp
    have hein : e ∈ p.entries := (mem_trace.1 (by rw [hsplit']; simp)).1
    rw [resv_snoc]
    rcases hf.shape e hein with ⟨c, hc⟩ | ⟨d, i, es, hp⟩
    · rw [phiStep_call hc]
      have hfresh := Prog.fresh_dst hf.wf hsplit' (d := c.dst) (by simp [hc, Op.dst])
      have hnpd : ¬ PD (A ++ [e]) c.dst := by
        rw [pd_snoc]
        rintro (h | ⟨i, es, h⟩)
        · obtain ⟨e', he', i', es', r⟩ := h
          exact hfresh (Or.inr ⟨e', he', by simp [r, Op.dst]⟩)
        · rw [hc] at h; cases h
      rcases Prog.dn_snoc hx with hx0 | hx0
      · obtain ⟨h1, h2, h3⟩ := ih (e :: B) hsplit' x hx0
        refine ⟨Prog.dn_mono h1, fun h => ?_, fun h => ?_⟩
        · rcases pd_snoc.1 h with h | ⟨i, es, h⟩
          · exact h2 h
          · rw [hc] at h; cases h
        · rcases pd_snoc.1 h with h | ⟨i, es, h⟩
          · exact h3 h
          · rw [hc] at h; cases h
      · have hxd : c.dst = x := by simpa [hc, Op.dst] using hx0
        subst hxd
        have hnpd' : ¬ PD A c.dst := fun h => hnpd (pd_snoc.2 (Or.inl h))
        have hres : resv σ A c.dst = c.dst := resFrom_of_not_pd σ A id c.dst hnpd'
        rw [hres]
        exact ⟨Or.inr ⟨e, List.mem_append_right _ (List.mem_singleton_self _), by simp [hc, Op.dst]⟩,
          hnpd, fun h => absurd h hnpd⟩
    · rw [phiStep_phi hp]
      have hfresh := Prog.fresh_dst hf.wf hsplit' (d := d) (by simp [hp, Op.dst])
      obtain ⟨hpk, hpkm⟩ := Prog.pick_avail hf.wf hcov hsplit' hp
      obtain ⟨k1, k2, k3⟩ := ih (e :: B) hsplit' _ hpk
      have hne : resv σ A (pick σ es) ≠ d := fun h => hfresh (h ▸ k1)
      have hpkEdge : pick σ es ∈ p.phiEdgeVals := Prog.mem_phiEdgeVals hein hp hpkm
      have hpd_pk : ¬ PD (A ++ [e]) (resv σ A (pick σ es)) := by
        rw [pd_snoc]
        rintro (h | ⟨i', es', h⟩)
        · exact k2 h
        · rw [hp] at h; injection h with h; exact hne h.symm
      by_cases hxd : x = d
      · subst hxd
        refine ⟨?_, ?_, fun _ => ?_⟩ <;> simp only [upd, ↓reduceIte]
        · exact Prog.dn_mono k1
        · exact hpd_pk
        · by_cases hpp : PD A (pick σ es)
          · exact k3 hpp
          · have : resv σ A (pick σ es) = pick σ es := by
              simpa [resv, resFrom] using resFrom_of_not_pd σ A id _ hpp
            rw [this]; exact hpkEdge
      · have hx0 : p.Dn A x := by
          rcases Prog.dn_snoc hx with h | h
          · exact h
          · exact absurd (show d = x by simpa [hp, Op.dst] using h) (Ne.symm hxd)
        obtain ⟨h1, h2, h3⟩ := ih (e :: B) hsplit' x hx0
        have h1d : resv σ A x ≠ d := fun h => hfresh (h ▸ h1)
        simp only [upd, hxd, ↓reduceIte]
        refine ⟨Prog.dn_mono h1, fun h => ?_, fun h => ?_⟩
        · rcases pd_snoc.1 h with h | ⟨i', es', h⟩
          · exact h2 h
          · rw [hp] at h; injection h with h; exact h1d h.symm
        · rcases pd_snoc.1 h with h | ⟨i', es', h⟩
          · exact h3 h
          · rw [hp] at h; injection h with h; exact absurd h.symm hxd


/-! ### What the fix gives a `Session` -/

theorem Prog.readAs_of_not_session {v : Val} (h : p.sessionVals.contains v = false) :
    p.readAs v = v := by
  unfold Prog.readAs
  rw [h]
  rfl

/-- A name that gets a `Session` is not a name that a `Phi` merges, and not
one that a `Phi` makes. -/
theorem Prog.sessionVals_not_phi (hf : p.Family) {v : Val} (h : p.sessionVals.contains v = true) :
    v ∉ p.phiEdgeVals ∧ ¬ ∃ e ∈ p.entries, ∃ i es, e.op = .phi v i es := by
  obtain ⟨u, _, hfu, hk, _⟩ := Prog.mem_sessionVals h
  have hroot_or : (v = u) ∨ ∃ y ∈ p.reassigned u, y.2.dst = v := by
    unfold Prog.keys at hk
    rcases List.mem_cons.1 hk with h | h
    · exact Or.inl h
    · obtain ⟨y, hy, hyd⟩ := List.mem_map.1 h
      exact Or.inr ⟨y, hy, hyd⟩
  have hcall : v ∈ p.params ∨ ∃ o c, (o, c) ∈ p.calls ∧ c.dst = v := by
    rcases hroot_or with rfl | ⟨y, hy, hyd⟩
    · have := Prog.mem_roots_of_fixed hfu
      unfold Prog.roots at this
      rcases List.mem_append.1 this with h | h
      · exact Or.inl h
      · obtain ⟨⟨o, c⟩, ho, hc⟩ := List.mem_map.1 h
        exact Or.inr ⟨o, c, ho, hc⟩
    · exact Or.inr ⟨y.1, y.2, Prog.reassigned_mem_calls hy, hyd⟩
  constructor
  · rcases hroot_or with rfl | ⟨y, hy, hyd⟩
    · intro hm
      unfold Prog.fixedRoot at hfu
      simp only [Bool.and_eq_true, Bool.not_eq_true'] at hfu
      have := hfu.2
      rw [List.contains_iff_mem.2 hm] at this
      cases this
    · have hy' := (Prog.mem_reassigned (p := p) (e := y.1) (c := y.2)).1 hy
      have := hf.discard_merge y.1 hy'.1 y.2 hy'.2.1 (Prog.reassigned_discard hy)
      rw [hyd] at this
      exact this
  · rintro ⟨e, he, i, es, hop⟩
    rcases hcall with hp | ⟨o, c, ho, hc⟩
    · exact hf.wf.2.2.1 e he v (by simp [Op.dst, hop]) hp
    · have hm := Prog.mem_calls.1 ho
      have := hf.wf.2.1 e he o hm.1 (by simp [Op.dst, hop]) (by simp [Op.dst, hop, hm.2, hc])
      subst this
      rw [hop] at hm
      cases hm.2

/-- The name a call reads in the fixed program stands for what the name it reads
in the original stands for, whether or not a `Phi` made it. -/
theorem Prog.readAs_res (hf : p.Family) (hcov : p.PhiCovers) {σ : Nat → Bool} {A B : List Entry}
    (hsplit : p.trace σ = A ++ B) {x : Val} (hx : p.Dn A x) :
    p.readAs x = p.readAs (resv σ A x)
    ∨ (p.readAs x = x ∧ p.readAs (resv σ A x) = resv σ A x) := by
  by_cases hpd : PD A x
  · right
    obtain ⟨_, _, h3⟩ := Prog.res_closed hf hcov A B hsplit x hx
    obtain ⟨e, he, i, es, hop⟩ := hpd
    have hein : e ∈ p.entries := (mem_trace.1 (by rw [hsplit]; exact List.mem_append_left _ he)).1
    constructor
    · apply Prog.readAs_of_not_session
      cases hs : p.sessionVals.contains x
      · rfl
      · exact absurd ⟨e, hein, i, es, hop⟩ (Prog.sessionVals_not_phi hf hs).2
    · apply Prog.readAs_of_not_session
      cases hs : p.sessionVals.contains (resv σ A x)
      · rfl
      · exact absurd (h3 ⟨e, he, i, es, hop⟩) (Prog.sessionVals_not_phi hf hs).1
  · left
    rw [show resv σ A x = x from resFrom_of_not_pd σ A id x hpd]

theorem Step.exec_src (s : State) (y a b : Nat) (body : Body) (h : s.env a = s.env b) :
    Step.exec s ⟨y, a, body⟩ = Step.exec s ⟨y, b, body⟩ := by
  simp only [Step.exec, h]

/-! ### A `Phi` in the simulation -/

/-- A `Phi` writes a register that no value of the frontier is held in, on
either side. -/
theorem Sim.phi {b : Nat} {m cl : _} {F s s'} (S : Sim b m cl F s s') (d a a' : Nat)
    (hF : ∀ x, F x → x ≠ d) (hm : ∀ x, F x → m x ≠ d) :
    Sim b m cl F { s with env := upd s.env d (s.env a) } { s' with env := upd s'.env d (s'.env a') } where
  valid := ⟨S.valid.1, fun r => by
    by_cases h : r = d <;> simp [upd, h, S.valid.2]⟩
  valid' := ⟨S.valid'.1, fun r => by
    by_cases h : r = d <;> simp [upd, h, S.valid'.2]⟩
  lt := S.lt
  name := S.name
  zero := fun x hx => by simpa [upd, hF x hx] using S.zero x hx
  clone' := fun x hx => by simpa [upd, hm x hx] using S.clone' x hx
  clauses := fun x hx => by
    have := S.clauses x hx
    simpa [Heap.clausesOf, upd, hF x hx, hm x hx] using this
  apart := fun x y hx hy hxy => by
    simpa [upd, hF x hx, hF y hy] using S.apart x y hx hy hxy
  apart' := fun x y hx hy hxy => by
    simpa [upd, hm x hx, hm y hy] using S.apart' x y hx hy hxy


/-! ### A path that reads each value once, through the `Phi`s -/

/-- No `Phi` makes a parameter, or what a call makes. -/
theorem Prog.not_pd_of_def (hwf : p.WellFormed) {L : List Entry} (hL : ∀ e ∈ L, e ∈ p.entries)
    {r : Val} (h : r ∈ p.params ∨ ∃ o c, (o, c) ∈ p.calls ∧ c.dst = r) : ¬ PD L r := by
  rintro ⟨e, he, i, es, hop⟩
  rcases h with hp | ⟨o, c, ho, hc⟩
  · exact hwf.2.2.1 e (hL e he) r (by simp [Op.dst, hop]) hp
  · have hm := Prog.mem_calls.1 ho
    have := hwf.2.1 e (hL e he) o hm.1 (by simp [Op.dst, hop]) (by simp [Op.dst, hop, hm.2, hc])
    subst this
    rw [hop] at hm
    cases hm.2

theorem Prog.fixedRoot_def {r : Val} (h : p.fixedRoot r = true) :
    r ∈ p.params ∨ ∃ o c, (o, c) ∈ p.calls ∧ c.dst = r := by
  have := Prog.mem_roots_of_fixed h
  unfold Prog.roots at this
  rcases List.mem_append.1 this with h | h
  · exact Or.inl h
  · obtain ⟨⟨o, c⟩, ho, hc⟩ := List.mem_map.1 h
    exact Or.inr ⟨o, c, ho, hc⟩

/-- Two calls on one value that no `Phi` makes read it twice. -/
theorem readsRes_dup {σ : Nat → Bool} {A M B : List Entry} {ea eb : Entry} {ca cb : Call}
    (hea : ea.op = .call ca) (heb : eb.op = .call cb) {r : Val}
    (hca : ca.recv = r) (hcb : cb.recv = r) (hA : ¬ PD A r) (hM : ¬ PD M r) :
    ¬ (readsRes σ id (A ++ ea :: (M ++ eb :: B))).Nodup := by
  intro hnd
  rw [readsRes_append] at hnd
  have h2 := (List.nodup_append.1 hnd).2.1
  have hA' : resFrom σ id A r = r := resFrom_of_not_pd σ A id r hA
  rw [readsRes_call _ hea, readsRes_append, readsRes_call _ heb] at h2
  have hM' : resFrom σ (resFrom σ id A) M r = resFrom σ id A r := resFrom_of_not_pd σ M _ r hM
  apply (List.nodup_cons.1 h2).1
  refine List.mem_append_right _ (List.mem_cons.2 (Or.inl ?_))
  rw [hca, hcb, hM']

theorem Prog.reads_once_root (hf : p.Family) {σ : Nat → Bool} (hro : p.ReadsOnce σ)
    {e1 e2 : Entry} {c1 c2 : Call} (h1 : e1 ∈ p.trace σ) (h2 : e2 ∈ p.trace σ)
    (o1 : e1.op = .call c1) (o2 : e2.op = .call c2) (hr : c1.recv = c2.recv)
    (hroot : c1.recv ∈ p.params ∨ ∃ o c, (o, c) ∈ p.calls ∧ c.dst = c1.recv) : e1 = e2 := by
  refine Classical.byContradiction fun hne => ?_
  have hent : ∀ L : List Entry, (∀ e ∈ L, e ∈ p.trace σ) → ¬ PD L c1.recv := fun L hL =>
    Prog.not_pd_of_def hf.wf (fun e he => (mem_trace.1 (hL e he)).1) hroot
  unfold Prog.ReadsOnce at hro
  obtain ⟨s, t, hT⟩ := List.append_of_mem h1
  rcases List.mem_append.1 (hT ▸ h2 : e2 ∈ s ++ e1 :: t) with hs | ht
  · obtain ⟨s1, M, hs'⟩ := List.append_of_mem hs
    have hT' : p.trace σ = s1 ++ e2 :: (M ++ e1 :: t) := by rw [hT, hs']; simp
    rw [hT'] at hro
    exact readsRes_dup o2 o1 hr.symm rfl
      (hent s1 fun e he => by rw [hT']; exact List.mem_append_left _ he)
      (hent M fun e he => by
        rw [hT']; exact List.mem_append_right _ (List.mem_cons_of_mem _ (List.mem_append_left _ he)))
      hro
  · rcases List.mem_cons.1 ht with h | ht2
    · exact hne h.symm
    · obtain ⟨M, B, ht'⟩ := List.append_of_mem ht2
      have hT' : p.trace σ = s ++ e1 :: (M ++ e2 :: B) := by rw [hT, ht']
      rw [hT'] at hro
      exact readsRes_dup o1 o2 rfl hr.symm
        (hent s fun e he => by rw [hT']; exact List.mem_append_left _ he)
        (hent M fun e he => by
          rw [hT']; exact List.mem_append_right _ (List.mem_cons_of_mem _ (List.mem_append_left _ he)))
        hro

/-- On a path that reads each value once, a call of the original reads in the
fixed program the value that `readAs` says. No reassignment of its value came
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
        have h1 : ye = e := Prog.reads_once_root hf hro hyt he hyop (Prog.mem_calls.1 hc).2
          (by rw [hyr]) (by rw [hyr]; exact Prog.fixedRoot_def hfx)
        subst h1
        exact Nat.lt_irrefl _ hlt
    rw [hseg]
  · have hfx' : p.fixedRoot c.recv = false := by simpa using hfx
    simp only [hfx', Bool.false_eq_true, ↓reduceIte]
    rw [Prog.not_session_recv hf hc hfx']
    simp

/-! ### What a register holds, through the `Phi`s -/

/-- After the instructions `A`, a name that exists holds what the value that it
stands for holds. -/
def Al (p : Prog) (σ : Nat → Bool) (A : List Entry) (s : State) : Prop :=
  ∀ x, p.Dn A x → s.env x = s.env (resv σ A x)

theorem Al.nil (σ : Nat → Bool) (s : State) : Al p σ [] s := fun _ _ => rfl

/-- A call writes the register of its own name. -/
theorem Al.call (hf : p.Family) (hcov : p.PhiCovers) {σ : Nat → Bool} {A B : List Entry} {e : Entry}
    (hsplit : p.trace σ = A ++ e :: B) {c : Call} (hop : e.op = .call c) {s s2 : State}
    (h : Al p σ A s) (h2 : ∀ z, z < p.bound → z ≠ c.dst → s2.env z = s.env z) :
    Al p σ (A ++ [e]) s2 := by
  have hdst : e.op.dst = some c.dst := by simp [hop, Op.dst]
  have hfresh := Prog.fresh_dst hf.wf hsplit hdst
  have hein : e ∈ p.entries := (mem_trace.1 (by rw [hsplit]; simp)).1
  have hnpd : ¬ PD A c.dst :=
    Prog.not_pd_of_def hf.wf (fun e' he' => (mem_trace.1 (by rw [hsplit]; exact List.mem_append_left _ he')).1)
      (Or.inr ⟨e, c, Prog.mem_calls.2 ⟨hein, hop⟩, rfl⟩)
  intro x hx
  rw [resv_snoc, phiStep_call hop]
  rcases Prog.dn_snoc hx with hx0 | hx0
  · obtain ⟨k1, _, _⟩ := Prog.res_closed hf hcov A (e :: B) hsplit x hx0
    have hxd : x ≠ c.dst := fun h => hfresh (h ▸ hx0)
    have hrd : resv σ A x ≠ c.dst := fun h => hfresh (h ▸ k1)
    rw [h2 x (Prog.dn_lt hf hsplit hx0) hxd, h2 _ (Prog.dn_lt hf hsplit k1) hrd]
    exact h x hx0
  · have hxd : c.dst = x := by simpa [hdst] using hx0
    subst hxd
    have : resv σ A c.dst = c.dst := resFrom_of_not_pd σ A id c.dst hnpd
    rw [this]

/-- A `Phi` writes the register of its own name, and what it takes is made
before it. -/
theorem Al.phi (hf : p.Family) (hcov : p.PhiCovers) {σ : Nat → Bool} {A B : List Entry} {e : Entry}
    (hsplit : p.trace σ = A ++ e :: B) {d i : Nat} {es : List Edge} (hop : e.op = .phi d i es)
    {s : State} (h : Al p σ A s) :
    Al p σ (A ++ [e]) { s with env := upd s.env d (s.env (pick σ es)) } := by
  have hdst : e.op.dst = some d := by simp [hop, Op.dst]
  have hfresh := Prog.fresh_dst hf.wf hsplit hdst
  obtain ⟨hpk, _⟩ := Prog.pick_avail hf.wf hcov hsplit hop
  obtain ⟨k1, _, _⟩ := Prog.res_closed hf hcov A (e :: B) hsplit _ hpk
  have hrd : resv σ A (pick σ es) ≠ d := fun h => hfresh (h ▸ k1)
  intro x hx
  rw [resv_snoc, phiStep_phi hop]
  rcases Prog.dn_snoc hx with hx0 | hx0
  · have hxd : x ≠ d := fun h => hfresh (h ▸ hx0)
    obtain ⟨k1', _, _⟩ := Prog.res_closed hf hcov A (e :: B) hsplit x hx0
    have hrd' : resv σ A x ≠ d := fun h => hfresh (h ▸ k1')
    simp only [upd, hxd, hrd', ↓reduceIte]
    exact h x hx0
  · have hxd : d = x := by simpa [hdst] using hx0
    subst hxd
    simp only [upd, ↓reduceIte, hrd]
    exact h _ hpk


theorem Prog.fixEntry_phi {e : Entry} {d i : Nat} {es : List Edge} (h : e.op = .phi d i es) :
    p.fixEntry e = [e] := by
  simp [Prog.fixEntry, h]

theorem Prog.al_orig (hf : p.Family) (hcov : p.PhiCovers) {σ : Nat → Bool} (init : State) :
    ∀ (A B : List Entry), p.trace σ = A ++ B → Al p σ A (exec σ init A) := by
  intro A
  induction A using snoc_ind with
  | nil => intro B _; exact Al.nil σ _
  | snoc A e ih =>
    intro B hsplit
    have hsplit' : p.trace σ = A ++ e :: B := by rw [hsplit]; simp
    have IH := ih (e :: B) hsplit'
    have hein : e ∈ p.entries := (mem_trace.1 (by rw [hsplit']; simp)).1
    rw [exec_append]
    rcases hf.shape e hein with ⟨c, hc⟩ | ⟨d, i, es, hp⟩
    · refine Al.call hf hcov hsplit' hc IH (fun z _ hz => ?_)
      refine exec_env_of_not_dst σ _ [e] z (fun e' he' h => ?_)
      rw [List.mem_singleton] at he'
      subst he'
      simp [hc, Op.dst] at h
      exact hz h.symm
    · have : exec σ (exec σ init A) [e]
          = { exec σ init A with
              env := upd (exec σ init A).env d ((exec σ init A).env (pick σ es)) } := by
        simp [exec, hp, Op.exec]
      rw [this]
      exact Al.phi hf hcov hsplit' hp IH

theorem Prog.al_fixed (hf : p.Family) (hcov : p.PhiCovers) {σ : Nat → Bool} (init : State) :
    ∀ (A B : List Entry), p.trace σ = A ++ B →
      Al p σ A (exec σ init (p.topSessions ++ A.flatMap p.fixEntry)) := by
  intro A
  induction A using snoc_ind with
  | nil => intro B _; exact Al.nil σ _
  | snoc A e ih =>
    intro B hsplit
    have hsplit' : p.trace σ = A ++ e :: B := by rw [hsplit]; simp
    have IH := ih (e :: B) hsplit'
    have hein : e ∈ p.entries := (mem_trace.1 (by rw [hsplit']; simp)).1
    have hfixed : exec σ init (p.topSessions ++ (A ++ [e]).flatMap p.fixEntry)
        = exec σ (exec σ init (p.topSessions ++ A.flatMap p.fixEntry)) (p.fixEntry e) := by
      rw [List.flatMap_append, ← List.append_assoc, exec_append]
      simp
    rw [hfixed]
    rcases hf.shape e hein with ⟨c, hc⟩ | ⟨d, i, es, hp⟩
    · refine Al.call hf hcov hsplit' hc IH (fun z hzb hz => ?_)
      refine exec_env_of_not_dst σ _ _ z (fun e' he' h => ?_)
      rw [Prog.fixEntry_call hc] at he'
      rcases List.mem_cons.1 he' with rfl | he'
      · simp [Prog.fixCall, Op.dst] at h
        exact hz h.symm
      · split at he'
        · rw [List.mem_singleton] at he'
          subst he'
          simp [Prog.fixAfter, Prog.sessionCall, Op.dst] at h
          exact absurd hzb (Nat.not_lt.2 (h ▸ Nat.le_add_left _ _))
        · simp at he'
    · rw [Prog.fixEntry_phi hp]
      have : exec σ (exec σ init (p.topSessions ++ A.flatMap p.fixEntry)) [e]
          = { exec σ init (p.topSessions ++ A.flatMap p.fixEntry) with
              env := upd (exec σ init (p.topSessions ++ A.flatMap p.fixEntry)).env d
                ((exec σ init (p.topSessions ++ A.flatMap p.fixEntry)).env (pick σ es)) } := by
        simp [exec, hp, Op.exec]
      rw [this]
      exact Al.phi hf hcov hsplit' hp IH


/-- The values that a path still reads, as the values they stand for, and that
are made already: the values that the simulation has to hold. -/
def PFr (p : Prog) (σ : Nat → Bool) (A B : List Entry) (z : Val) : Prop :=
  p.Dn A z ∧ ¬ PD A z ∧ z ∈ readsRes σ (resv σ A) B

/-- The original and the fixed run, side by side over a path that reads each
value once, through the `Phi`s. At each call they hold the same clauses, and
the call builds the same query. A `Phi` is the same instruction in both. -/
theorem Prog.same_sql_aux (hf : p.Family) (hcov : p.PhiCovers) {σ : Nat → Bool}
    (hro : p.ReadsOnce σ) (init : State) :
    ∀ (B A : List Entry), p.trace σ = A ++ B →
      Sim p.bound p.readAs p.cloneOf (PFr p σ A B) (exec σ init A)
        (exec σ init (p.topSessions ++ A.flatMap p.fixEntry)) →
      sqls σ (exec σ init A) B
        = sqls σ (exec σ init (p.topSessions ++ A.flatMap p.fixEntry)) (B.flatMap p.fixEntry) := by
  intro B
  induction B with
  | nil => intro A _ _; rfl
  | cons e B ih =>
    intro A hsplit S
    have hsplit' : p.trace σ = A ++ e :: B := hsplit
    have het : e ∈ p.trace σ := by rw [hsplit]; simp
    have hem := mem_trace.1 het
    have hAlo := Prog.al_orig hf hcov init A (e :: B) hsplit
    have hAlf := Prog.al_fixed hf hcov init A (e :: B) hsplit
    have hfresh : ∀ d, e.op.dst = some d → ¬ p.Dn A d :=
      fun d hd => Prog.fresh_dst hf.wf hsplit hd
    have hfixed : exec σ init (p.topSessions ++ (A ++ [e]).flatMap p.fixEntry)
        = exec σ (exec σ init (p.topSessions ++ A.flatMap p.fixEntry)) (p.fixEntry e) := by
      rw [List.flatMap_append, ← List.append_assoc, exec_append]
      simp
    have horig0 : exec σ init (A ++ [e]) = e.op.exec σ (exec σ init A) := by
      rw [exec_append]; rfl
    rcases hf.shape e hem.1 with ⟨c, hop⟩ | ⟨d, i, es, hop⟩
    · have hcm : (e, c) ∈ p.calls := Prog.mem_calls.2 ⟨hem.1, hop⟩
      obtain ⟨k, hk⟩ : ∃ k, c.body = .chainCall k true := by
        have hb := (hf.chain e hem.1 c hop).2
        cases hcb : c.body <;> simp [Body.isChain, hcb] at hb
        rename_i k ret
        cases ret <;> simp at hb
        exact ⟨k, rfl⟩
      have hdst : e.op.dst = some c.dst := by simp [hop, Op.dst]
      have hrd : p.Dn A c.recv :=
        Prog.avail_split hf.wf hsplit (x := (c.recv, e.path)) (by simp [Entry.reads_call hop]) hem.2
      obtain ⟨hx1, hx2, _⟩ := Prog.res_closed hf hcov A (e :: B) hsplit c.recv hrd
      have hres : resv σ (A ++ [e]) = resv σ A := by rw [resv_snoc, phiStep_call hop]
      have hxF : PFr p σ A (e :: B) (resv σ A c.recv) :=
        ⟨hx1, hx2, by rw [readsRes_call _ hop]; exact List.mem_cons_self ..⟩
      have hyF : ¬ PFr p σ A (e :: B) c.dst := fun h => hfresh _ hdst h.1
      have hnd : (resv σ A c.recv :: readsRes σ (resv σ A) B).Nodup := by
        have h0 := hro
        unfold Prog.ReadsOnce at h0
        rw [hsplit, readsRes_append] at h0
        have h2 := (List.nodup_append.1 h0).2.1
        rw [readsRes_call _ hop] at h2
        exact h2
      have hcl : p.cloneOf (resv σ A c.recv) ≠ .one := by
        unfold Prog.cloneOf; split <;> decide
      obtain ⟨S1, hsql⟩ := Sim.call S k hxF hyF (Prog.lt_bound_dst hcm) hcl
      have hren : p.rename (e, c) = p.readAs c.recv := Prog.rename_eq hf hro hcm het
      have hEo : (exec σ init A).env c.recv = (exec σ init A).env (resv σ A c.recv) :=
        hAlo c.recv hrd
      have hEf : (exec σ init (p.topSessions ++ A.flatMap p.fixEntry)).env (p.readAs c.recv)
          = (exec σ init (p.topSessions ++ A.flatMap p.fixEntry)).env
              (p.readAs (resv σ A c.recv)) := by
        rcases Prog.readAs_res hf hcov hsplit hrd with h | ⟨h1, h2⟩
        · rw [h]
        · rw [h1, h2]; exact hAlf c.recv hrd
      have hE : e.op.exec σ (exec σ init A)
          = Step.exec (exec σ init A) ⟨c.dst, resv σ A c.recv, .chainCall k true⟩ := by
        rw [hop]; simp only [Op.exec]; rw [hk]
        exact Step.exec_src _ _ _ _ _ hEo
      have hE' : (p.fixCall e c).op.exec σ (exec σ init (p.topSessions ++ A.flatMap p.fixEntry))
          = Step.exec (exec σ init (p.topSessions ++ A.flatMap p.fixEntry))
              ⟨c.dst, p.readAs (resv σ A c.recv), .chainCall k true⟩ := by
        simp only [Prog.fixCall, Op.exec, hren, hk]
        exact Step.exec_src _ _ _ _ _ hEf
      have horig : exec σ init (A ++ [e])
          = Step.exec (exec σ init A) ⟨c.dst, resv σ A c.recv, .chainCall k true⟩ := by
        rw [horig0, hE]
      have hsqlL : e.op.sql (exec σ init A)
          = [(chain (exec σ init A).heap ((exec σ init A).env (resv σ A c.recv)) k).1.clausesOf
              (chain (exec σ init A).heap ((exec σ init A).env (resv σ A c.recv)) k).2] := by
        simp [Op.sql, hop, hk, hEo]
      have hsqlR : (p.fixCall e c).op.sql (exec σ init (p.topSessions ++ A.flatMap p.fixEntry))
          = [(chain (exec σ init (p.topSessions ++ A.flatMap p.fixEntry)).heap
                ((exec σ init (p.topSessions ++ A.flatMap p.fixEntry)).env
                  (p.readAs (resv σ A c.recv))) k).1.clausesOf
              (chain (exec σ init (p.topSessions ++ A.flatMap p.fixEntry)).heap
                ((exec σ init (p.topSessions ++ A.flatMap p.fixEntry)).env
                  (p.readAs (resv σ A c.recv))) k).2] := by
        simp [Prog.fixCall, Op.sql, hren, hk, hEf]
      generalize exec σ init A = s at *
      generalize hS' : exec σ init (p.topSessions ++ A.flatMap p.fixEntry) = s' at *
      have hG : ∀ z, PFr p σ (A ++ [e]) B z →
          z = c.dst ∨ (PFr p σ A (e :: B) z ∧ z ≠ resv σ A c.recv) := by
        intro z ⟨hz1, hz2, hz3⟩
        rw [hres] at hz3
        by_cases hzy : z = c.dst
        · exact Or.inl hzy
        · refine Or.inr ⟨⟨?_, fun h => hz2 (pd_snoc.2 (Or.inl h)), ?_⟩, ?_⟩
          · rcases Prog.dn_snoc hz1 with h | h
            · exact h
            · exact absurd (show c.dst = z by simpa [hdst] using h).symm hzy
          · rw [readsRes_call _ hop]; exact List.mem_cons_of_mem _ hz3
          · intro hzx
            exact (List.nodup_cons.1 hnd).1 (hzx ▸ hz3)
      have tail : ∃ s2, exec σ (Step.exec s' ⟨c.dst, p.readAs (resv σ A c.recv), .chainCall k true⟩)
            (if p.sessionVals.contains c.dst then [p.fixAfter e c] else []) = s2
          ∧ Sim p.bound p.readAs p.cloneOf (PFr p σ (A ++ [e]) B)
            (Step.exec s ⟨c.dst, resv σ A c.recv, .chainCall k true⟩) s2 := by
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
      have htail : sqls σ (Step.exec s' ⟨c.dst, p.readAs (resv σ A c.recv), .chainCall k true⟩)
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
    · have hdst : e.op.dst = some d := by simp [hop, Op.dst]
      obtain ⟨hpk, _⟩ := Prog.pick_avail hf.wf hcov hsplit hop
      have hfe : p.fixEntry e = [e] := Prog.fixEntry_phi hop
      have hfrontier : ∀ z, PFr p σ (A ++ [e]) B z → PFr p σ A (e :: B) z := by
        intro z ⟨hz1, hz2, hz3⟩
        have hzd : z ≠ d := fun h => hz2 (pd_snoc.2 (Or.inr ⟨i, es, by subst h; exact hop⟩))
        refine ⟨?_, fun h => hz2 (pd_snoc.2 (Or.inl h)), ?_⟩
        · rcases Prog.dn_snoc hz1 with h | h
          · exact h
          · exact absurd (by simpa [hdst] using h : d = z).symm hzd
        · rw [readsRes_phi _ hop]; rw [resv_snoc] at hz3; exact hz3
      have hF : ∀ x, PFr p σ A (e :: B) x → x ≠ d := fun x hx h => hfresh d hdst (h ▸ hx.1)
      have hm : ∀ x, PFr p σ A (e :: B) x → p.readAs x ≠ d := by
        intro x hx h
        have hxd := hF x hx
        have hdb := Prog.lt_bound_phi_dst hem.1 hop
        unfold Prog.readAs at h
        split at h
        · exact absurd hdb (Nat.not_lt.2 (h ▸ Nat.le_add_left _ _))
        · exact hxd h
      have S1 := Sim.phi S d (pick σ es) (pick σ es) hF hm
      have S2 := Sim.congr S1 hfrontier (fun _ _ => rfl) (fun _ _ => rfl)
      have horig : exec σ init (A ++ [e]) = { exec σ init A with
          env := upd (exec σ init A).env d ((exec σ init A).env (pick σ es)) } := by
        rw [horig0, hop]; rfl
      have hfin : exec σ init (p.topSessions ++ (A ++ [e]).flatMap p.fixEntry)
          = { exec σ init (p.topSessions ++ A.flatMap p.fixEntry) with
              env := upd (exec σ init (p.topSessions ++ A.flatMap p.fixEntry)).env d
                ((exec σ init (p.topSessions ++ A.flatMap p.fixEntry)).env (pick σ es)) } := by
        rw [hfixed, hfe]; simp [exec, hop, Op.exec]
      have IH := ih (A ++ [e]) (by rw [hsplit]; simp) (by rw [horig, hfin]; exact S2)
      rw [horig, hfin] at IH
      rw [List.flatMap_cons, hfe, List.singleton_append]
      simp only [sqls, hop, Op.exec]
      exact IH

/-- **The fixed program builds the same SQL as the original on a path that
does not reuse, with a merge.** The path reads each value at most once, where
a `Phi` makes its name stand for the value that control comes in with. The
original and the fixed program run from one state, whose parameters are
`clone == 0` and have a Statement each. The call of the fixed program that
stands for a call of the original builds the same query, in the same order.
The `Session`s that the fix adds build none. -/
theorem Prog.fix_same_sql {init : State} (hf : p.Family) (R : Run p init)
    (hpar : ∀ x ∈ p.params, ∀ y ∈ p.params, x ≠ y →
      (init.heap.dbs (init.env x)).stmt ≠ (init.heap.dbs (init.env y)).stmt)
    {σ : Nat → Bool} (hro : p.ReadsOnce σ) :
    sqls σ init (p.fixedEntries.filter fun e => Consistent σ e.path) = sqls σ init (p.trace σ) := by
  rw [Prog.fixedTrace, sqls_append, sqls_nil σ p.topSessions Prog.topSessions_sql init,
    List.nil_append]
  have hpf : ∀ z, PFr p σ [] (p.trace σ) z → z ∈ p.params := fun z hz => by
    rcases hz.1 with h | ⟨e, he, _⟩
    · exact h
    · simp at he
  have S0 : Sim p.bound (fun x => x) (fun _ => Clone.zero) (PFr p σ [] (p.trace σ)) init init :=
    { valid := R.valid
      valid' := R.valid
      lt := fun x hx => Prog.lt_bound_param (hpf x hx)
      name := fun x _ => Or.inl rfl
      zero := fun x hx => R.zero x (hpf x hx)
      clone' := fun x hx => R.zero x (hpf x hx)
      clauses := fun _ _ => rfl
      apart := fun x y hx hy hxy => hpar x (hpf x hx) y (hpf y hy) hxy
      apart' := fun x y hx hy hxy => hpar x (hpf x hx) y (hpf y hy) hxy }
  have hnd : (p.params.zipIdx.map Prod.fst).Nodup := by
    rw [map_fst_zipIdx']; exact hf.params_nodup
  obtain ⟨m', cl', S1, spec⟩ := Prog.sim_tops p σ S0 p.params.zipIdx hnd (fun _ _ _ => rfl)
  have S2 : Sim p.bound p.readAs p.cloneOf (PFr p σ [] (p.trace σ)) init
      (exec σ init p.topSessions) := by
    refine Sim.congr S1 (fun _ hz => hz) (fun z hz => ?_) (fun z hz => ?_)
    · obtain ⟨h1, _⟩ := spec z hz
      have hp : z ∈ p.params.zipIdx.map Prod.fst := by
        rw [map_fst_zipIdx']; exact hpf z hz
      by_cases hs : p.sessionVals.contains z = true
      · rw [h1]
        simp only [hp, hs, and_self, ↓reduceIte, Prog.readAs]
      · rw [h1]
        have hs' : p.sessionVals.contains z = false := by simpa using hs
        simp only [Prog.readAs, hs', Bool.false_eq_true, ↓reduceIte, and_false]
    · obtain ⟨_, h2⟩ := spec z hz
      have hp : z ∈ p.params.zipIdx.map Prod.fst := by
        rw [map_fst_zipIdx']; exact hpf z hz
      by_cases hs : p.sessionVals.contains z = true
      · rw [h2]
        simp only [hp, hs, and_self, ↓reduceIte, Prog.cloneOf]
      · rw [h2]
        have hs' : p.sessionVals.contains z = false := by simpa using hs
        simp only [Prog.cloneOf, hs', Bool.false_eq_true, ↓reduceIte, and_false]
  have h0 : exec σ init [] = init := rfl
  have := Prog.same_sql_aux hf R.cover hro init (p.trace σ) [] (by simp)
    (by rw [h0]; simpa using S2)
  rw [h0] at this
  simpa using this.symm

end GormReuse.Reuse
