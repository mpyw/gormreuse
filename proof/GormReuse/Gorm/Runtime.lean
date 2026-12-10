import GormReuse.Gorm.Facts

/-!
# A sequence of calls on roots

A program is a list of steps. A step runs one call on the `*gorm.DB` that a
register holds, and puts what the call returns (or, for `Transaction` and
`ToSQL`, the `*gorm.DB` that it hands to its callback) in a register. The
registers are Go variables: two registers can hold one `*gorm.DB`, which is
what `q := db.Where(...)` followed by `q.Where(...)` does.

The witnesses below are the programs of `design/implementation.md`
("Overview"), run on the port. `chain_twice_zero` and `chain_twice_cloned` in
`Facts.lean` say the same for every heap.
-/

namespace GormReuse.Gorm

/-- `dst := src.<body>` -/
structure Step where
  dst : Nat
  src : Nat
  body : Body

/-- The heap, and the address of the `*gorm.DB` that each register holds. -/
structure State where
  heap : Heap
  env : Nat → Nat

/-- A call, and the register that gets its result. A call that returns no
`*gorm.DB` and gives none to a callback leaves the register as it was. -/
def Step.exec (s : State) (st : Step) : State :=
  let o := st.body.run s.heap (s.env st.src)
  match o.result.orElse fun _ => o.seen with
  | some r => { heap := o.heap, env := upd s.env st.dst r }
  | none => { s with heap := o.heap }

/-- Runs a program from a state. -/
def run (s : State) (p : List Step) : State :=
  p.foldl Step.exec s

/-- `db, _ := gorm.Open(...)`: register 0 holds the new `*gorm.DB`. -/
def State.start : State :=
  { heap := (openDB Heap.empty).1, env := fun _ => 0 }

/-- The clauses of the Statement that register `r` reaches. -/
def State.clauses (s : State) (r : Nat) : List Clause :=
  s.heap.clausesOf (s.env r)

/-- Every register holds a `*gorm.DB` that exists. -/
def State.Valid (s : State) : Prop :=
  s.heap.Wf ∧ ∀ r, s.env r < s.heap.nd

theorem State.start_valid : State.start.Valid := by
  have := openDB_sound Heap.empty_wf
  refine ⟨this.1, fun r => ?_⟩
  simp [State.start, openDB, Heap.addStmt, Heap.addDB, Heap.empty]

theorem Step.exec_valid {s : State} (hv : s.Valid) (st : Step) : (Step.exec s st).Valid := by
  obtain ⟨hw, hr⟩ := hv
  obtain ⟨w, hn, hres, hseen⟩ := Body.run_sound hw (hr st.src) st.body
  unfold Step.exec
  dsimp only
  split
  · rename_i r hmatch
    refine ⟨w, fun x => ?_⟩
    by_cases hx : x = st.dst
    · subst hx
      simp only [upd, ite_true]
      cases hres' : (st.body.run s.heap (s.env st.src)).result with
      | some r' =>
        simp [hres'] at hmatch; subst hmatch; exact hres _ hres'
      | none =>
        simp [hres'] at hmatch; exact hseen _ hmatch
    · simp only [upd, hx, ite_false]
      exact Nat.lt_of_lt_of_le (hr x) hn
  · exact ⟨w, fun x => Nat.lt_of_lt_of_le (hr x) hn⟩

/-- A program never leaves the model's invariant: the heap stays well formed
and every register holds a `*gorm.DB` that exists. -/
theorem run_valid {s : State} (hv : s.Valid) (p : List Step) : (run s p).Valid := by
  induction p generalizing s with
  | nil => exact hv
  | cons st p ih => exact ih (Step.exec_valid hv st)

end GormReuse.Gorm
