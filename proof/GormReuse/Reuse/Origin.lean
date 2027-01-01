import GormReuse.Reuse.Shape

/-!
# Where a report comes from

`Verdict.lean` ports the analyzer as a fold: each statement is recorded, then
`DetectViolations` pairs the records. This file proves, of that port, what a
`reuse` report is about: two statements of the program, the second after the
first and reachable from it, whose operands the analyzer traces to the same
root. It says nothing about gorm. `Sound.lean` runs the two statements.

`Ctx.exact` is the one definition that is not a port. It says that the tracer
finds a single root `r` for a value, with the same recursion and the same fuel
as `rootOf` and `allRoots`, and that the root is a parameter or the result of
a branch call. Where it holds the tracer cannot be wrong about the value, and
where it fails the analyzer's merge rule (the first edge of a `Phi` decides)
can report a pair that never shares.
-/

namespace GormReuse.Reuse
open GormReuse.Gorm

def Ctx.exact (x : Ctx) : Nat → Val → Val → Bool
  | 0, _, _ => false
  | n + 1, v, r =>
    if x.params.contains v then x.mutableParams && v == r
    else match x.defOf v with
      | none => false
      | some e =>
        match e.op with
        | .call c =>
          match c.cls with
          | .stateOnlySelf => x.exact n c.recv r
          | .branch => c.dst == r && c.body.isChain
          | _ => false
        | .phi .. => !e.op.edges.isEmpty && e.op.edges.all fun u => x.exact n u r
        | .hand .. => false

theorem dedup_replicate (r : Val) (k : Nat) : dedup (List.replicate (k + 1) r) = [r] := by
  have h : ∀ m, List.foldl (fun acc x => if acc.contains x then acc else acc ++ [x]) [r]
      (List.replicate m r) = [r] := by
    intro m
    induction m with
    | zero => rfl
    | succ m ih => simpa [List.replicate_succ] using ih
  simp only [dedup, List.replicate_succ, List.foldl_cons]
  simpa using h k

theorem dedup_flatMap_singleton (f : Val → List Val) (r : Val) :
    ∀ l : List Val, l ≠ [] → (∀ u ∈ l, f u = [r]) → dedup (l.flatMap f) = [r] := by
  intro l hne h
  have : l.flatMap f = List.replicate l.length r := by
    induction l with
    | nil => rfl
    | cons a l ih =>
      simp only [List.flatMap_cons, List.length_cons, List.replicate_succ, h a (by simp)]
      by_cases hl : l = []
      · subst hl; rfl
      · rw [ih hl (fun u hu => h u (by simp [hu]))]; rfl
  rw [this]
  obtain ⟨a, l', rfl⟩ := List.exists_cons_of_ne_nil hne
  simpa using dedup_replicate r l'.length

theorem Ctx.exact_roots {x : Ctx} : ∀ n v r, x.exact n v r = true →
    x.rootOf n v = some r ∧ x.allRoots n v = [r] := by
  intro n
  induction n with
  | zero => intro v r h; simp [Ctx.exact] at h
  | succ n ih =>
    intro v r h
    unfold Ctx.exact at h
    by_cases hp : x.params.contains v = true
    · simp only [hp, ite_true, Bool.and_eq_true, beq_iff_eq] at h
      obtain ⟨hm, rfl⟩ := h
      have hpm : v ∈ x.params := by simpa using hp
      simp [Ctx.rootOf, Ctx.allRoots, hpm, hm]
    · simp only [hp, Bool.false_eq_true, ite_false] at h
      cases hd : x.defOf v with
      | none => simp [hd] at h
      | some e =>
        simp only [hd] at h
        cases hop : e.op with
        | hand => simp [hop] at h
        | call c =>
          simp only [hop] at h
          have hpm : v ∉ x.params := by simpa using hp
          cases hc : c.cls
          case stateOnlySelf =>
            simp only [hc] at h
            have := ih _ _ h
            simp [Ctx.rootOf, Ctx.allRoots, hpm, hd, hop, hc, this]
          case branch =>
            simp only [hc, Bool.and_eq_true, beq_iff_eq] at h
            obtain ⟨h, _⟩ := h
            subst h
            simp [Ctx.rootOf, Ctx.allRoots, hpm, hd, hop, hc]
          all_goals simp [hc] at h
        | phi d id edges =>
          simp only [hop, Bool.and_eq_true, Bool.not_eq_true', List.all_eq_true] at h
          obtain ⟨hne, hall⟩ := h
          have hne' : (Op.phi d id edges).edges ≠ [] := by
            intro h0; simp [h0] at hne
          refine ⟨?_, ?_⟩
          · obtain ⟨a, l', hl⟩ := List.exists_cons_of_ne_nil hne'
            have := (ih a r (hall a (by simp [hl]))).1
            have hpm : v ∉ x.params := by simpa using hp
            simp [Ctx.rootOf, hpm, hd, hop, hl, this]
          · have hpm : v ∉ x.params := by simpa using hp
            have hp' : x.params.contains v = false := by simpa using hp
            simp only [Ctx.allRoots, hp', hd, hop, Bool.false_eq_true, ite_false]
            exact dedup_flatMap_singleton _ r _ hne' fun u hu => (ih u r (hall u hu)).2

theorem Ctx.exact_mutableRoots {x : Ctx} {v r : Val} (h : x.exact x.fuel v r = true) :
    x.mutableRoots v = [r] := by
  obtain ⟨h1, h2⟩ := Ctx.exact_roots _ _ _ h
  simp [Ctx.mutableRoots, h1, h2]

/-! ### The records, and what each is of -/

theorem Entry.uid_call {e : Entry} {c : Call} (h : e.op = .call c) : e.uid = some c.id := by
  obtain ⟨op, b, p, pa⟩ := e
  simp only at h; subst h; rfl

theorem Entry.operand_call {e : Entry} {c : Call} (h : e.op = .call c) : e.operand = some c.recv := by
  obtain ⟨op, b, p, pa⟩ := e
  simp only at h; subst h; rfl

theorem Entry.uid_hand {e : Entry} {id s : Nat} {c : Callee} (h : e.op = .hand id s c) :
    e.uid = some id := by
  obtain ⟨op, b, p, pa⟩ := e
  simp only at h; subst h; rfl

theorem Entry.operand_hand {e : Entry} {id s : Nat} {c : Callee} (h : e.op = .hand id s c) :
    e.operand = some s := by
  obtain ⟨op, b, p, pa⟩ := e
  simp only at h; subst h; rfl

/-- A record `(r, u)` is of an instruction of the program, whose operand has
`r` among its roots. -/
def Ctx.Origin (x : Ctx) (ru : Val × Use) : Prop :=
  ∃ e ∈ x.entries, ∃ v, e.operand = some v ∧ e.uid.isSome = true ∧ e.asUse = ru.2
    ∧ ru.1 ∈ x.mutableRoots v

/-- A report found while recording is of an instruction whose operand has the
root after its first. -/
def Ctx.FoundOrigin (x : Ctx) (rep : Report) : Prop :=
  ∃ e ∈ x.entries, ∃ v r, e.operand = some v ∧ e.uid = some rep.id ∧ rep.root = some r
    ∧ r ∈ (x.mutableRoots v).drop 1

structure Trk.Inv (x : Ctx) (t : Trk) : Prop where
  pol : ∀ ru ∈ t.polluting, x.Origin ru
  rd : ∀ ru ∈ t.reads, x.Origin ru
  asg : ∀ ru ∈ t.assigned, x.Origin ru
  may : ∀ ru ∈ t.may, x.Origin ru
  found : ∀ rep ∈ t.found, rep.kind = Kind.reuse → x.FoundOrigin rep

theorem Trk.Inv.empty (x : Ctx) : Trk.Inv x {} :=
  ⟨by simp, by simp, by simp, by simp, by simp⟩

/-- The instruction that is being recorded, and its operand. -/
structure At (x : Ctx) (e : Entry) (v : Val) : Prop where
  mem : e ∈ x.entries
  operand : e.operand = some v
  uid : e.uid.isSome = true

theorem Trk.checkRoots_inv {x : Ctx} {e : Entry} {v : Val} (a : At x e v) {t : Trk}
    (ht : t.Inv x) (rest : List Val) (hrest : rest ⊆ (x.mutableRoots v).drop 1) :
    (t.checkRoots rest e.asUse).Inv x := by
  unfold Trk.checkRoots
  induction rest generalizing t with
  | nil => exact ht
  | cons r rest ih =>
    simp only [List.foldl_cons]
    apply ih
    · have hr : r ∈ (x.mutableRoots v).drop 1 := hrest (by simp)
      cases hpa : t.pollutedAt r e.asUse with
      | none => exact ht
      | some s =>
        simp only
        refine ⟨ht.pol, ht.rd, ht.asg, ht.may, fun rep hrep hk => ?_⟩
        simp only [List.mem_append, List.mem_singleton] at hrep
        rcases hrep with h | rfl
        · exact ht.found rep h hk
        · obtain ⟨u, hu⟩ := Option.isSome_iff_exists.1 a.uid
          refine ⟨e, a.mem, v, r, a.operand, ?_, rfl, hr⟩
          simp [Entry.asUse, hu]
    · exact fun y hy => hrest (List.mem_cons_of_mem _ hy)

theorem Trk.readUse_inv {x : Ctx} {e : Entry} {v : Val} (a : At x e v) {t : Trk}
    (ht : t.Inv x) : (x.readUse v e.asUse t).Inv x := by
  unfold Ctx.readUse
  cases hr : x.mutableRoots v with
  | nil => exact ht
  | cons r rest =>
    simp only
    have h1 := Trk.checkRoots_inv a ht rest (by simp [hr])
    refine ⟨h1.pol, fun ru hru => ?_, h1.asg, h1.may, h1.found⟩
    simp only [List.mem_append, List.mem_singleton] at hru
    rcases hru with h | rfl
    · exact h1.rd ru h
    · exact ⟨e, a.mem, v, a.operand, a.uid, rfl, by simp [hr]⟩

theorem Trk.branchUse_inv {x : Ctx} {e : Entry} {v : Val} (a : At x e v) {t : Trk}
    (ht : t.Inv x) (assigns : Val → Bool) :
    (branchUse (x.mutableRoots v) e.asUse assigns t).Inv x := by
  unfold branchUse
  cases hr : x.mutableRoots v with
  | nil => exact ht
  | cons r0 rest =>
    simp only
    have h1 := Trk.checkRoots_inv a ht rest (by simp [hr])
    have h2 : ∀ t' : Trk, t'.Inv x → (if assigns r0 then
        { t' with assigned := t'.assigned ++ [(r0, e.asUse)] }
        else { t' with polluting := t'.polluting ++ [(r0, e.asUse)] }).Inv x := by
      intro t' ht'
      split
      · refine ⟨ht'.pol, ht'.rd, fun ru hru => ?_, ht'.may, ht'.found⟩
        simp only [List.mem_append, List.mem_singleton] at hru
        rcases hru with h | rfl
        · exact ht'.asg ru h
        · exact ⟨e, a.mem, v, a.operand, a.uid, rfl, by simp [hr]⟩
      · refine ⟨fun ru hru => ?_, ht'.rd, ht'.asg, ht'.may, ht'.found⟩
        simp only [List.mem_append, List.mem_singleton] at hru
        rcases hru with h | rfl
        · exact ht'.pol ru h
        · exact ⟨e, a.mem, v, a.operand, a.uid, rfl, by simp [hr]⟩
    have h3 := h2 _ h1
    have h4 : ∀ (l : List Val) (t' : Trk), t'.Inv x → (∀ r ∈ l, r ∈ x.mutableRoots v) →
        (l.foldl (fun t r => if assigns r then t
          else { t with may := t.may ++ [(r, e.asUse)] }) t').Inv x := by
      intro l
      induction l with
      | nil => intro t' ht' _; exact ht'
      | cons r l ih =>
        intro t' ht' hl
        simp only [List.foldl_cons]
        apply ih
        · split
          · exact ht'
          · refine ⟨ht'.pol, ht'.rd, ht'.asg, fun ru hru => ?_, ht'.found⟩
            simp only [List.mem_append, List.mem_singleton] at hru
            rcases hru with h | rfl
            · exact ht'.may ru h
            · exact ⟨e, a.mem, v, a.operand, a.uid, rfl, hl _ (by simp)⟩
        · exact fun y hy => hl y (List.mem_cons_of_mem _ hy)
    exact h4 rest _ h3 (fun y hy => by simp [hr, hy])

theorem Trk.recordAlias_inv {x : Ctx} {t : Trk} (ht : t.Inv x) (v : Val) (u : Use) :
    (x.recordAlias v u t).Inv x := by
  exact ⟨ht.pol, ht.rd, ht.asg, ht.may, ht.found⟩

theorem Trk.handleCall_inv {x : Ctx} {e : Entry} {c : Call} (he : e ∈ x.entries)
    (hop : e.op = .call c) {t : Trk} (ht : t.Inv x) : (x.handleCall c e t).Inv x := by
  have hu : e.asUse = ⟨e.blk, e.pos, c.id, e.path⟩ := by simp [Entry.asUse, Entry.uid_call hop]
  have a : At x e c.recv := ⟨he, Entry.operand_call hop, by simp [Entry.uid_call hop]⟩
  unfold Ctx.handleCall
  rw [← hu]
  cases c.cls
  · exact Trk.readUse_inv a (Trk.recordAlias_inv ht _ _)
  · exact Trk.readUse_inv a (Trk.recordAlias_inv ht _ _)
  · exact ht
  · exact ht
  · exact Trk.branchUse_inv a (Trk.recordAlias_inv ht _ _) _

theorem Trk.handleHandRest_inv {x : Ctx} {e : Entry} {src : Val} (a : At x e src) (id : Nat)
    (c : Callee) (needs : Bool) {t : Trk} (ht : t.Inv x) :
    (x.handleHandRest id src c needs e.asUse t).Inv x := by
  unfold Ctx.handleHandRest
  split
  · exact ht
  · cases hr : x.mutableRoots src with
    | nil => exact ht
    | cons r rest =>
      simp only
      have h3 : ∀ t' : Trk, t'.Inv x → (if needs && (x.rootOf x.fuel src).isSome then
          { t' with found := t'.found ++ [⟨Kind.contract, id, none, none⟩] } else t').Inv x := by
        intro t' ht'
        split
        · refine ⟨ht'.pol, ht'.rd, ht'.asg, ht'.may, fun rep hrep hk => ?_⟩
          simp only [List.mem_append, List.mem_singleton] at hrep
          rcases hrep with h | rfl
          · exact ht'.found rep h hk
          · simp at hk
        · exact ht'
      have h4 := h3 _ ht
      rw [← hr]
      exact Trk.branchUse_inv a h4 _

theorem Trk.handleHand_inv {x : Ctx} {e : Entry} {id src : Nat} {c : Callee} {needs : Bool}
    (he : e ∈ x.entries) (hop : e.op = .hand id src c) {t : Trk} (ht : t.Inv x) :
    (x.handleHand id src c needs e t).Inv x := by
  have hu : e.asUse = ⟨e.blk, e.pos, id, e.path⟩ := by simp [Entry.asUse, Entry.uid_hand hop]
  have a : At x e src := ⟨he, Entry.operand_hand hop, by simp [Entry.uid_hand hop]⟩
  unfold Ctx.handleHand
  rw [← hu]
  apply Trk.handleHandRest_inv a
  split
  · exact ht
  · exact Trk.recordAlias_inv ht _ _

theorem mem_insertEntry {a b : Entry} {l : List Entry} (h : b ∈ insertEntry a l) : b = a ∨ b ∈ l := by
  induction l with
  | nil => simpa [insertEntry] using h
  | cons c l ih =>
    simp only [insertEntry] at h
    split at h
    · simp only [List.mem_cons] at h ⊢
      rcases h with h | h | h
      · exact Or.inl h
      · exact Or.inr (Or.inl h)
      · exact Or.inr (Or.inr h)
    · simp only [List.mem_cons] at h ⊢
      rcases h with h | h
      · exact Or.inr (Or.inl h)
      · rcases ih h with h | h
        · exact Or.inl h
        · exact Or.inr (Or.inr h)

theorem mem_sortEntries {es : List Entry} {e : Entry} (h : e ∈ sortEntries es) : e ∈ es := by
  induction es with
  | nil => simp [sortEntries] at h
  | cons a l ih =>
    simp only [sortEntries, List.foldr_cons] at h
    rcases mem_insertEntry h with h | h
    · simp [h]
    · exact List.mem_cons_of_mem _ (ih h)

theorem Trk.record_inv (x : Ctx) (needs : Callee → Bool) : (x.record needs).Inv x := by
  unfold Ctx.record
  have : ∀ (l : List Entry) (t : Trk), t.Inv x → (∀ e ∈ l, e ∈ x.entries) →
      (l.foldl (fun t e =>
        match e.op with
        | .call c => x.handleCall c e t
        | .hand id src c => x.handleHand id src c (needs c) e t
        | .phi .. => t) t).Inv x := by
    intro l
    induction l with
    | nil => intro t ht _; exact ht
    | cons e l ih =>
      intro t ht hl
      simp only [List.foldl_cons]
      apply ih
      · have he := hl e (by simp)
        cases hop : e.op with
        | call c => simpa [hop] using Trk.handleCall_inv he hop ht
        | hand id src c => simpa [hop] using Trk.handleHand_inv he hop ht
        | phi d id edges => simp only; exact ht
      · exact fun y hy => hl y (List.mem_cons_of_mem _ hy)
  exact this _ _ (Trk.Inv.empty x) fun e he => mem_sortEntries he

/-! ### What `DetectViolations` pairs -/

/-- A `reuse` report pairs two instructions of the program: the second after
the first, and reachable from it, with the same root among the roots of both
operands. -/
def Ctx.ReuseOrigin (x : Ctx) (rep : Report) : Prop :=
  ∃ es ∈ x.entries, ∃ et ∈ x.entries, ∃ vs vt r sid,
    es.operand = some vs ∧ et.operand = some vt ∧ es.uid = some sid ∧ et.uid = some rep.id
      ∧ rep.root = some r ∧ rep.src = some sid ∧ r ∈ x.mutableRoots vs ∧ r ∈ x.mutableRoots vt
      ∧ es.pos < et.pos ∧ reach es.asUse et.asUse = true

theorem mem_checkBetween {targets sources : List Use} {root : Val} {rep : Report}
    (h : rep ∈ checkBetween targets sources root) :
    ∃ t ∈ targets, ∃ s ∈ sources, rep = ⟨Kind.reuse, t.id, some root, some s.id⟩
      ∧ s.pos < t.pos ∧ reach s t = true := by
  unfold checkBetween at h
  obtain ⟨t, ht, hf⟩ := List.mem_filterMap.1 h
  cases hs : sources.find? fun s => !(s.pos == t.pos && s.blk == t.blk) && s.pos < t.pos
      && reach s t with
  | none => simp only [hs, Option.map_none] at hf; cases hf
  | some s =>
    simp only [hs, Option.map_some, Option.some.injEq] at hf
    have h1 := List.mem_of_find?_eq_some hs
    have h2 := List.find?_some hs
    simp only [Bool.and_eq_true, decide_eq_true_eq, Bool.not_eq_true'] at h2
    exact ⟨t, ht, s, h1, hf.symm, h2.1.2, h2.2⟩

theorem mem_usesOf {t : Trk} {l : Trk → List (Val × Use)} {r : Val} {u : Use}
    (h : u ∈ t.usesOf l r) : (r, u) ∈ l t := by
  unfold Trk.usesOf at h
  obtain ⟨ru, hru, rfl⟩ := List.mem_map.1 h
  obtain ⟨hm, hr⟩ := List.mem_filter.1 hru
  simp only [beq_iff_eq] at hr
  obtain ⟨a, b⟩ := ru
  simp only at hr; subst hr; exact hm

theorem Ctx.origin_pair {x : Ctx} {r : Val} {s t : Use}
    (hs : x.Origin (r, s)) (ht : x.Origin (r, t)) (hlt : s.pos < t.pos)
    (hr : reach s t = true) :
    ∃ es ∈ x.entries, ∃ et ∈ x.entries, ∃ vs vt, es.operand = some vs ∧ et.operand = some vt
      ∧ es.uid = some s.id ∧ et.uid = some t.id ∧ r ∈ x.mutableRoots vs ∧ r ∈ x.mutableRoots vt
      ∧ es.pos < et.pos ∧ reach es.asUse et.asUse = true := by
  obtain ⟨es, hes, vs, hvs, hus, hsu, hrs⟩ := hs
  obtain ⟨et, het, vt, hvt, hut, htu, hrt⟩ := ht
  simp only at hsu htu hrs hrt
  obtain ⟨a, ha⟩ := Option.isSome_iff_exists.1 hus
  obtain ⟨b, hb⟩ := Option.isSome_iff_exists.1 hut
  have hid_s : s.id = a := by rw [← hsu]; simp [Entry.asUse, ha]
  have hid_t : t.id = b := by rw [← htu]; simp [Entry.asUse, hb]
  refine ⟨es, hes, et, het, vs, vt, hvs, hvt, by rw [hid_s, ha], by rw [hid_t, hb], hrs, hrt, ?_, ?_⟩
  · rw [← hsu, ← htu] at hlt; simpa [Entry.asUse] using hlt
  · rw [hsu, htu]; exact hr

theorem Trk.reuse_origin {x : Ctx} {t : Trk} (hinv : t.Inv x) {rep : Report}
    (hall : rep ∈ t.found ++ t.detect) (hk : rep.kind = Kind.reuse) :
    x.FoundOrigin rep ∨ x.ReuseOrigin rep := by
  rcases List.mem_append.1 hall with hf | hd
  · exact Or.inl (hinv.found rep hf hk)
  · right
    unfold Trk.detect at hd
    obtain ⟨r, _, hr⟩ := List.mem_flatMap.1 hd
    simp only [List.mem_append] at hr
    have key : ∀ {tg sr : List Use} (_ : ∀ u ∈ tg, x.Origin (r, u)) (_ : ∀ u ∈ sr, x.Origin (r, u)),
        rep ∈ checkBetween tg sr r → x.ReuseOrigin rep := by
      intro tg sr htg hsr hb
      obtain ⟨tu, htu, su, hsu, rfl, hlt, hreach⟩ := mem_checkBetween hb
      obtain ⟨es, hes, et, het, vs, vt, a1, a2, a3, a4, a5, a6, a7, a8⟩ :=
        Ctx.origin_pair (hsr su hsu) (htg tu htu) hlt hreach
      exact ⟨es, hes, et, het, vs, vt, r, su.id, a1, a2, a3, a4, rfl, rfl, a5, a6, a7, a8⟩
    have hpol : ∀ u ∈ t.usesOf (·.polluting) r, x.Origin (r, u) := fun u hu =>
      hinv.pol _ (mem_usesOf hu)
    have hrd : ∀ u ∈ t.usesOf (·.reads) r, x.Origin (r, u) := fun u hu => hinv.rd _ (mem_usesOf hu)
    have hasg : ∀ u ∈ t.usesOf (·.assigned) r, x.Origin (r, u) := fun u hu =>
      hinv.asg _ (mem_usesOf hu)
    have hmay : ∀ u ∈ t.usesOf (·.may) r, x.Origin (r, u) := fun u hu => hinv.may _ (mem_usesOf hu)
    have hall3 : ∀ u ∈ t.usesOf (·.reads) r ++ t.usesOf (·.polluting) r ++ t.usesOf (·.assigned) r,
        x.Origin (r, u) := by
      intro u hu
      simp only [List.mem_append] at hu
      rcases hu with (h | h) | h
      · exact hrd u h
      · exact hpol u h
      · exact hasg u h
    rcases hr with ((((h1 | h2) | h3) | h4) | h5) | h6
    · exact key hpol hpol h1
    · exact key hrd hpol h2
    · exact key hasg hpol h3
    · exact key hall3 hmay h4
    · exact key hmay hpol h5
    · obtain ⟨⟨r', copyPos, u⟩, _, hrep⟩ := List.mem_filterMap.1 h6
      simp only [Option.map_eq_some_iff] at hrep
      obtain ⟨s, _, rfl⟩ := hrep
      simp at hk

theorem Ctx.mem_aliasedRootsOf {x : Ctx} {v r : Val} (h : r ∈ x.aliasedRootsOf v) :
    r ∈ x.mutableRoots v := by
  unfold Ctx.aliasedRootsOf at h
  cases hm : x.mutableRoots v with
  | nil => simp [hm] at h
  | cons a l =>
    simp only [hm, List.mem_cons] at h ⊢
    rcases h with h | h
    · exact Or.inl h
    · exact Or.inr (List.mem_filter.1 h).1

theorem Ctx.mem_valueRoots {x : Ctx} {e : Entry} {r : Val} {b : Bool} (h : (r, b) ∈ x.valueRoots e) :
    ∃ v i, e.operand = some v ∧ e.uid = some i ∧ r ∈ x.mutableRoots v := by
  unfold Ctx.valueRoots at h
  cases hop : e.op with
  | call c =>
    refine ⟨c.recv, c.id, Entry.operand_call hop, Entry.uid_call hop, ?_⟩
    simp only [hop] at h
    cases hc : c.cls <;> simp only [hc] at h
    case branch | immutableReturning | read =>
      obtain ⟨r', hr', heq⟩ := List.mem_map.1 h
      cases heq
      exact Ctx.mem_aliasedRootsOf hr'
    all_goals simp at h
  | hand id src c =>
    refine ⟨src, id, Entry.operand_hand hop, Entry.uid_hand hop, ?_⟩
    simp only [hop] at h
    split at h
    · simp at h
    · obtain ⟨r', hr', heq⟩ := List.mem_map.1 h
      cases heq
      exact Ctx.mem_aliasedRootsOf hr'
  | phi d id es => simp [hop] at h

/-- A report of `detectCarried` is about two instructions, as those of
`DetectViolations` are. -/
theorem Ctx.carried_origin {x : Ctx} {rep : Report} (h : rep ∈ x.carried) : x.ReuseOrigin rep := by
  unfold Ctx.carried at h
  obtain ⟨r, _, hr⟩ := List.mem_flatMap.1 h
  unfold Ctx.checkCarried at hr
  obtain ⟨t, ht, hf⟩ := List.mem_filterMap.1 hr
  split at hf
  case isFalse => cases hf
  case isTrue hroot =>
    obtain ⟨s, hs, rfl⟩ := Option.map_eq_some_iff.1 hf
    have hmem := List.mem_of_find?_eq_some hs
    have hcond := List.find?_some hs
    simp only [Bool.and_eq_true, decide_eq_true_eq] at hcond
    obtain ⟨⟨⟨hb, hlt⟩, hreach⟩, _⟩ := hcond
    obtain ⟨es, hes, rfl⟩ := List.mem_map.1 hmem
    obtain ⟨et, het, rfl⟩ := List.mem_map.1 ht
    obtain ⟨⟨r', b⟩, hrt, hreq⟩ := List.any_eq_true.1 hroot
    simp only [beq_iff_eq] at hreq
    subst hreq
    obtain ⟨vs, i, hvs, hi, hrs⟩ := Ctx.mem_valueRoots (List.contains_iff_mem.1 hb)
    obtain ⟨vt, j, hvt, hj, hrt'⟩ := Ctx.mem_valueRoots hrt
    exact ⟨es, mem_sortEntries hes, et, mem_sortEntries het, vs, vt, r', i, hvs, hvt, hi,
      by simp [hj], rfl, hi, hrs, hrt', hlt, hreach⟩

/-- A report of `analyze` is one of the records, so it is of the instructions
of the program. -/
theorem Ctx.reuse_origin (x : Ctx) (needs : Callee → Bool) {rep : Report}
    (h : rep ∈ x.analyze needs) (hk : rep.kind = Kind.reuse) :
    x.FoundOrigin rep ∨ x.ReuseOrigin rep := by
  have hinv := Trk.record_inv x needs
  have hall : rep ∈ ((x.record needs).found ++ (x.record needs).detect ++ x.carried) := by
    unfold Ctx.analyze at h
    simp only at h
    have : ∀ (l acc : List Report), rep ∈ l.foldl (fun acc r =>
        if acc.any (fun r' => r'.kind == r.kind && r'.id == r.id) then acc else acc ++ [r]) acc →
        rep ∈ acc ∨ rep ∈ l := by
      intro l
      induction l with
      | nil => intro acc h; exact Or.inl h
      | cons a l ih =>
        intro acc h
        simp only [List.foldl_cons] at h
        rcases ih _ h with h' | h'
        · split at h'
          · exact Or.inl h'
          · simp only [List.mem_append, List.mem_singleton] at h'
            rcases h' with h' | rfl
            · exact Or.inl h'
            · exact Or.inr (by simp)
        · exact Or.inr (List.mem_cons_of_mem _ h')
    rcases this _ _ h with h' | h'
    · simp at h'
    · exact h'
  rcases List.mem_append.1 hall with h | h
  · exact Trk.reuse_origin hinv h hk
  · exact Or.inr (Ctx.carried_origin h)

theorem Prog.reuse_origin (p : Prog) (needs : Callee → Bool) {rep : Report}
    (h : rep ∈ p.analyze needs) (hk : rep.kind = Kind.reuse) :
    p.ctx.FoundOrigin rep ∨ p.ctx.ReuseOrigin rep :=
  Ctx.reuse_origin p.ctx needs h hk

end GormReuse.Reuse
