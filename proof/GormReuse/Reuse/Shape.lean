import GormReuse.Reuse.Trace
import GormReuse.Reuse.Verdict

/-!
# The shape that the theorems assume of a program

A `Prog` is what the model reads, and it need not be what go/ssa builds.
`WellFormed` is the part of the shape that go/ssa guarantees and the model
needs, as a condition that a computer checks: the instructions are in source
order, every value is written once, every value is written before it is
read, under the arms that the read is under, an instruction in a block is in
the arms of the block, and the calls that the analyzer takes for `Commit` and
`Rollback` run those bodies. `grmodel` answers it,
and `lean_reuse_test.go` asks it of every generated program.

`PhiCovers` is the one condition about every path: control reaches a join by
one of its edges. The test checks it over every path of each generated
program.
-/

namespace GormReuse.Reuse
open GormReuse.Gorm

/-- The values that an instruction reads, with the arms that must have run
for it to read them: for a call or a hand-off, the arms of the instruction
itself; for a `Phi`, the arms of each edge. -/
def Entry.reads : Entry → List Edge
  | ⟨.call c, _, _, path⟩ => [(c.recv, path)]
  | ⟨.hand _ s _, _, _, path⟩ => [(s, path)]
  | ⟨.phi _ _ edges, _, _, _⟩ => edges

theorem Entry.reads_call {e : Entry} {c : Call} (h : e.op = .call c) :
    e.reads = [(c.recv, e.path)] := by
  obtain ⟨op, b, p, pa⟩ := e
  simp only at h; subst h; rfl

theorem Entry.reads_phi {e : Entry} {d id : Nat} {edges : List Edge} (h : e.op = .phi d id edges) :
    e.reads = edges := by
  obtain ⟨op, b, p, pa⟩ := e
  simp only at h; subst h; rfl

/-- The `*gorm.DB` that a use is of, and the id of the statement in a
report. -/
def Entry.operand : Entry → Option Val
  | ⟨.call c, _, _, _⟩ => some c.recv
  | ⟨.hand _ s _, _, _, _⟩ => some s
  | _ => none

def Entry.uid : Entry → Option Nat
  | ⟨.call c, _, _, _⟩ => some c.id
  | ⟨.hand id _ _, _, _, _⟩ => some id
  | _ => none

def _root_.GormReuse.Gorm.Body.isChain : Body → Bool
  | .chainCall _ true => true
  | _ => false

def _root_.GormReuse.Gorm.Body.isEndTx : Body → Bool
  | .endTxCall _ => true
  | _ => false

/-- A call that the analyzer takes for `Commit` or `Rollback` runs that. -/
def Entry.bodyOk : Entry → Bool
  | ⟨.call c, _, _, _⟩ => c.cls != .stateOnlySelf || c.body.isEndTx
  | _ => true

/-- The path of an instruction takes each `if` one way. -/
def Entry.coherent (e : Entry) : Bool := !exclusive e.path e.path

def Prog.wf (p : Prog) : Bool :=
  decide (p.entries.Pairwise (fun a b => a.pos < b.pos))
  && p.entries.all (fun a => p.entries.all fun b =>
      a.op.dst == none || a.op.dst != b.op.dst || a == b)
  && p.entries.all (fun e => match e.op.dst with
      | some d => !p.params.contains d
      | none => true)
  && p.entries.all (fun e => e.reads.all fun x =>
      p.params.contains x.1 || p.entries.any fun d =>
        d.op.dst == some x.1 && decide (d.pos < e.pos) && decide (d.path <+: x.2))
  && p.entries.all Entry.coherent
  && p.entries.all (fun a => p.entries.all fun b => a.blk != b.blk || a.path == b.path)
  && p.entries.all Entry.bodyOk

def Prog.WellFormed (p : Prog) : Prop :=
  p.entries.Pairwise (fun a b => a.pos < b.pos)
  ∧ (∀ a ∈ p.entries, ∀ b ∈ p.entries, a.op.dst ≠ none → a.op.dst = b.op.dst → a = b)
  ∧ (∀ e ∈ p.entries, ∀ d, e.op.dst = some d → d ∉ p.params)
  ∧ (∀ e ∈ p.entries, ∀ x ∈ e.reads, x.1 ∈ p.params
      ∨ ∃ d ∈ p.entries, d.op.dst = some x.1 ∧ d.pos < e.pos ∧ d.path <+: x.2)
  ∧ (∀ e ∈ p.entries, ¬ exclusive e.path e.path = true)
  ∧ (∀ a ∈ p.entries, ∀ b ∈ p.entries, a.blk = b.blk → a.path = b.path)
  ∧ (∀ e ∈ p.entries, e.bodyOk = true)

/-- What `grmodel` computes is what the theorems assume. -/
theorem Prog.wf_sound {p : Prog} (h : p.wf = true) : p.WellFormed := by
  simp only [Prog.wf, Bool.and_eq_true, decide_eq_true_eq, List.all_eq_true, Entry.coherent,
    Bool.not_eq_true'] at h
  obtain ⟨⟨⟨⟨⟨⟨h1, h2⟩, h3⟩, h4⟩, h5⟩, h6⟩, h7⟩ := h
  refine ⟨h1, ?_, ?_, ?_, ?_, ?_, h7⟩
  · intro a ha b hb hn heq
    have := h2 a ha b hb
    simp only [Bool.or_eq_true, beq_iff_eq, bne_iff_ne, ne_eq] at this
    rcases this with (h | h) | h
    · exact absurd h hn
    · exact absurd heq h
    · exact h
  · intro e he d hd
    have := h3 e he
    simp only [hd, Bool.not_eq_true'] at this
    simpa using this
  · intro e he x hx
    have := h4 e he x hx
    simp only [Bool.or_eq_true, List.contains_iff_mem, List.any_eq_true, Bool.and_eq_true,
      beq_iff_eq, decide_eq_true_eq] at this
    rcases this with h | ⟨d, hd, ⟨h1, h2⟩, h3⟩
    · exact Or.inl h
    · exact Or.inr ⟨d, hd, h1, h2, h3⟩
  · intro e he
    simpa using h5 e he
  · intro a ha b hb hab
    have := h6 a ha b hb
    simp only [Bool.or_eq_true, bne_iff_ne, ne_eq, beq_iff_eq] at this
    rcases this with h | h
    · exact absurd hab h
    · exact h

/-- Control reaches a join by one of its edges, on every path that reaches the
join. -/
def Prog.PhiCovers (p : Prog) : Prop :=
  ∀ e ∈ p.entries, ∀ d id edges, e.op = .phi d id edges →
    ∀ σ : Nat → Bool, Consistent σ e.path = true → ∃ x ∈ edges, Consistent σ x.2 = true

/-! ### Checking `PhiCovers` -/

/-- Every way to take the `if`s with these ids. -/
def assignments : List Nat → List (Nat → Bool)
  | [] => [fun _ => false]
  | i :: is => (assignments is).flatMap fun σ =>
      [fun j => if j = i then true else σ j, fun j => if j = i then false else σ j]

/-- The ids of the `if`s that any path of the program takes. -/
def Prog.iteIds (p : Prog) : List Nat :=
  dedup (p.entries.flatMap fun e => e.path.map (·.1) ++ e.reads.flatMap fun x => x.2.map (·.1))

theorem mem_dedup {xs : List Nat} {a : Nat} : a ∈ dedup xs ↔ a ∈ xs := by
  have : ∀ (l acc : List Nat), a ∈ l.foldl
      (fun acc x => if acc.contains x then acc else acc ++ [x]) acc ↔ a ∈ acc ∨ a ∈ l := by
    intro l
    induction l with
    | nil => intro acc; simp
    | cons x l ih =>
      intro acc
      simp only [List.foldl_cons]
      rw [ih]
      split
      · rename_i hc
        simp only [List.contains_iff_mem] at hc
        constructor
        · rintro (h | h)
          · exact Or.inl h
          · exact Or.inr (List.mem_cons_of_mem _ h)
        · rintro (h | h)
          · exact Or.inl h
          · rcases List.mem_cons.1 h with rfl | h
            · exact Or.inl hc
            · exact Or.inr h
      · simp only [List.mem_append, List.mem_cons, List.not_mem_nil, or_false, or_assoc]
  unfold dedup
  rw [this]
  simp

/-- `PhiCovers`, checked over `assignments`. -/
def Prog.coverB (p : Prog) : Bool :=
  p.entries.all fun e =>
    match e.op with
    | .phi _ _ edges =>
      (assignments p.iteIds).all fun σ =>
        !Consistent σ e.path || edges.any fun x => Consistent σ x.2
    | _ => true

theorem assignments_complete (σ : Nat → Bool) :
    ∀ ids : List Nat, ∃ σ' ∈ assignments ids, ∀ i ∈ ids, σ i = σ' i := by
  intro ids
  induction ids with
  | nil => exact ⟨fun _ => false, by simp [assignments], by simp⟩
  | cons i is ih =>
    obtain ⟨σ', hmem, hagree⟩ := ih
    refine ⟨fun j => if j = i then σ i else σ' j, ?_, ?_⟩
    · simp only [assignments, List.mem_flatMap, List.mem_cons, List.not_mem_nil, or_false]
      refine ⟨σ', hmem, ?_⟩
      cases hσ : σ i
      · right; funext j; simp
      · left; funext j; simp
    · intro j hj
      by_cases hji : j = i
      · subst hji; simp
      · have := List.mem_cons.1 hj
        rcases this with rfl | hj'
        · exact absurd rfl hji
        · simp [hji, hagree j hj']

theorem consistent_congr {σ σ' : Nat → Bool} {path : List (Nat × Bool)}
    (h : ∀ a ∈ path, σ a.1 = σ' a.1) : Consistent σ path = true ↔ Consistent σ' path = true := by
  simp only [Consistent, List.all_eq_true, beq_iff_eq]
  constructor
  · intro hh a ha; rw [← h a ha]; exact hh a ha
  · intro hh a ha; rw [h a ha]; exact hh a ha

theorem Prog.coverB_sound {p : Prog} (h : p.coverB = true) : p.PhiCovers := by
  intro e he d id edges hop σ hσ
  have hc := (List.all_eq_true.1 h) e he
  simp only [hop] at hc
  obtain ⟨σ', hmem, hagree⟩ := assignments_complete σ p.iteIds
  have hids : ∀ x ∈ e.path, x.1 ∈ p.iteIds := by
    intro x hx
    simp only [Prog.iteIds, mem_dedup, List.mem_flatMap, List.mem_append, List.mem_map]
    exact ⟨e, he, Or.inl ⟨x, hx, rfl⟩⟩
  have hc' := (List.all_eq_true.1 hc) σ' hmem
  have h1 : Consistent σ' e.path = true := by
    exact (consistent_congr (fun a ha => hagree a.1 (hids a ha))).1 hσ
  simp only [Bool.or_eq_true, Bool.not_eq_true', List.any_eq_true] at hc'
  rcases hc' with h0 | ⟨x, hx, hxc⟩
  · rw [h1] at h0; exact absurd h0 (by simp)
  · refine ⟨x, hx, ?_⟩
    have hids' : ∀ a ∈ x.2, a.1 ∈ p.iteIds := by
      intro a ha
      simp only [Prog.iteIds, mem_dedup, List.mem_flatMap, List.mem_append, List.mem_map]
      refine ⟨e, he, Or.inr ⟨x, ?_, ⟨a, ha, rfl⟩⟩⟩
      rw [Entry.reads_phi hop]; exact hx
    exact (consistent_congr (fun a ha => hagree a.1 (hids' a ha))).2 hxc

end GormReuse.Reuse
