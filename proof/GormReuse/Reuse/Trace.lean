import GormReuse.Reuse.Grows
import GormReuse.Reuse.Prog

/-!
# A program, run

A run of a loop-free program is fixed by which way each `if` goes. `σ i` is
that of the `if` with id `i`. The instructions that run are those whose arms
`σ` takes. They run in source order, each on the state that #429 defines:
a heap of Statements and `*gorm.DB`s, and the `*gorm.DB` that each SSA value
holds. A call is a step of `Runtime.lean`. A `Phi` copies the value of the
edge that control comes in by. A hand-off to a function the analyzer sees runs
that function's calls on the value. A hand-off to code the analyzer does not
see (`send`, `iface`) is `Body.escapes`: the model sees no change.

This file proves what every run keeps, from what every call keeps
(`Reuse/Grows.lean`): a Statement only gains clauses, a `*gorm.DB` keeps its
Statement and its `clone`, and a value is written once. `Reuse/Sound.lean`
uses them.
-/

namespace GormReuse.Reuse
open GormReuse.Gorm

/-- Control takes the arms of `path` when `σ` goes that way at each `if`. -/
def Consistent (σ : Nat → Bool) (path : List (Nat × Bool)) : Bool :=
  path.all fun a => σ a.1 == a.2

/-- The instructions that run, in order. -/
def Prog.trace (σ : Nat → Bool) (p : Prog) : List Entry :=
  p.entries.filter fun e => Consistent σ e.path

/-- The value of the edge that control comes in by. -/
def pick (σ : Nat → Bool) (edges : List Edge) : Val :=
  ((edges.find? fun e => Consistent σ e.2).map (·.1)).getD 0

/-- The calls of a function body, as the steps they run. -/
def Callee.steps (c : Callee) : List Step :=
  c.body.map fun k => ⟨k.dst, k.recv, k.body⟩

/-- A hand-off to a function the analyzer sees runs its calls on the value,
in registers of their own. Code it does not see changes nothing the model
sees (`Body.escapes`). -/
def Callee.exec (c : Callee) (s : State) (src : Val) : State :=
  match c.kind with
  | .fn => { s with heap := (run ⟨s.heap, fun _ => s.env src⟩ c.steps).heap }
  | _ => s

def Op.exec (σ : Nat → Bool) (s : State) : Op → State
  | .call c => Step.exec s ⟨c.dst, c.recv, c.body⟩
  | .hand _ src c => c.exec s src
  | .phi d _ edges => { s with env := upd s.env d (s.env (pick σ edges)) }

/-- The value that an instruction writes. -/
def Op.dst : Op → Option Val
  | .call c => some c.dst
  | .phi d _ _ => some d
  | .hand .. => none

def exec (σ : Nat → Bool) (s : State) (es : List Entry) : State :=
  es.foldl (fun s e => e.op.exec σ s) s

theorem exec_append (σ : Nat → Bool) (s : State) (l₁ l₂ : List Entry) :
    exec σ s (l₁ ++ l₂) = exec σ (exec σ s l₁) l₂ := by
  simp [exec, List.foldl_append]

theorem exec_cons (σ : Nat → Bool) (s : State) (e : Entry) (l : List Entry) :
    exec σ s (e :: l) = exec σ (e.op.exec σ s) l := rfl

/-! ### A step, a function, an instruction -/

theorem Step.exec_heap (s : State) (st : Step) :
    (Step.exec s st).heap = (st.body.run s.heap (s.env st.src)).heap := by
  unfold Step.exec
  dsimp only
  split <;> rfl

theorem Step.exec_env (s : State) (st : Step) (v : Nat) (hv : v ≠ st.dst) :
    (Step.exec s st).env v = s.env v := by
  unfold Step.exec
  dsimp only
  split
  · simp [upd, hv]
  · rfl

/-- A step on a state of the model, with a body the model follows, only adds
clauses and keeps the Statement and `clone` of every `*gorm.DB`. -/
theorem Step.exec_props {s : State} (hv : s.Valid) (st : Step) (hb : st.body.Supported = true) :
    (Step.exec s st).Valid ∧ s.heap.Grows (Step.exec s st).heap
      ∧ s.heap.Stable (Step.exec s st).heap := by
  refine ⟨Step.exec_valid hv st, ?_⟩
  rw [Step.exec_heap]
  exact Body.run_grows hv.1 (hv.2 _) st.body hb

theorem run_props {s : State} (hv : s.Valid) (p : List Step)
    (hb : ∀ st ∈ p, st.body.Supported = true) :
    (run s p).Valid ∧ s.heap.Grows (run s p).heap ∧ s.heap.Stable (run s p).heap := by
  induction p generalizing s with
  | nil => exact ⟨hv, .refl _, .refl _⟩
  | cons st p ih =>
    obtain ⟨v₁, g₁, t₁⟩ := Step.exec_props hv st (hb st (by simp))
    obtain ⟨v₂, g₂, t₂⟩ := ih v₁ (fun x hx => hb x (by simp [hx]))
    exact ⟨v₂, g₁.trans g₂, t₁.trans t₂⟩

def Callee.Supported (c : Callee) : Bool := c.body.all fun k => k.body.Supported

def Op.Supported : Op → Bool
  | .call c => c.body.Supported
  | .hand _ _ c => c.Supported
  | .phi .. => true

theorem Callee.exec_props {c : Callee} (hc : c.Supported = true) {s : State} (hv : s.Valid)
    (src : Val) :
    (c.exec s src).Valid ∧ s.heap.Grows (c.exec s src).heap ∧ s.heap.Stable (c.exec s src).heap := by
  unfold Callee.exec
  cases hk : c.kind
  · dsimp only
    have hv0 : (State.mk s.heap fun _ => s.env src).Valid := ⟨hv.1, fun _ => hv.2 src⟩
    obtain ⟨v₁, g, t⟩ := run_props hv0 c.steps (by
      intro st hst
      simp only [Callee.steps, List.mem_map] at hst
      obtain ⟨k, hk', rfl⟩ := hst
      have := hc
      simp only [Callee.Supported, List.all_eq_true] at this
      exact this k hk')
    exact ⟨⟨v₁.1, fun r => Nat.lt_of_lt_of_le (hv.2 r) t.1⟩, g, t⟩
  all_goals exact ⟨hv, .refl _, .refl _⟩

theorem Op.exec_props {σ : Nat → Bool} {s : State} (hv : s.Valid) {op : Op}
    (hs : op.Supported = true) :
    (op.exec σ s).Valid ∧ s.heap.Grows (op.exec σ s).heap ∧ s.heap.Stable (op.exec σ s).heap := by
  cases op with
  | call c => exact Step.exec_props hv ⟨c.dst, c.recv, c.body⟩ hs
  | hand id src c => exact Callee.exec_props hs hv src
  | phi d id edges =>
    refine ⟨⟨hv.1, fun r => ?_⟩, .refl _, .refl _⟩
    show upd s.env d (s.env (pick σ edges)) r < s.heap.nd
    by_cases hr : r = d
    · subst hr; simp [upd, hv.2]
    · simp [upd, hr, hv.2]

theorem Op.exec_env {σ : Nat → Bool} (s : State) (op : Op) (v : Val) (hv : op.dst ≠ some v) :
    (op.exec σ s).env v = s.env v := by
  cases op with
  | call c =>
    exact Step.exec_env s ⟨c.dst, c.recv, c.body⟩ v (fun h => hv (by simp [Op.dst, h]))
  | hand id src c =>
    show (c.exec s src).env v = s.env v
    unfold Callee.exec
    cases c.kind <;> rfl
  | phi d id edges =>
    have : v ≠ d := fun h => hv (by simp [Op.dst, h])
    simp [Op.exec, upd, this]

theorem exec_props {σ : Nat → Bool} {s : State} (hv : s.Valid) (es : List Entry)
    (hs : ∀ e ∈ es, e.op.Supported = true) :
    (exec σ s es).Valid ∧ s.heap.Grows (exec σ s es).heap ∧ s.heap.Stable (exec σ s es).heap := by
  induction es generalizing s with
  | nil => exact ⟨hv, .refl _, .refl _⟩
  | cons e es ih =>
    obtain ⟨v₁, g₁, t₁⟩ := Op.exec_props (σ := σ) hv (hs e (by simp))
    obtain ⟨v₂, g₂, t₂⟩ := ih v₁ (fun x hx => hs x (by simp [hx]))
    exact ⟨v₂, g₁.trans g₂, t₁.trans t₂⟩

/-- A value that no instruction of `es` writes is the same after them. -/
theorem exec_env_of_not_dst (σ : Nat → Bool) (s : State) (es : List Entry) (v : Val)
    (h : ∀ e ∈ es, e.op.dst ≠ some v) : (exec σ s es).env v = s.env v := by
  induction es generalizing s with
  | nil => rfl
  | cons e es ih =>
    rw [exec_cons, ih _ (fun x hx => h x (by simp [hx]))]
    exact Op.exec_env s e.op v (h e (by simp))

end GormReuse.Reuse
