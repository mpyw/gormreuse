/-!
# What gorm keeps in memory

A `*gorm.DB` and a `*gorm.Statement` are pointers, and a reuse report is about
pointers: two chains from one `*gorm.DB` write to one Statement. So the model
keeps two stores, one of `*gorm.DB` and one of `*gorm.Statement`, and an
address is an index into one of them.

The model keeps what the method classes in `design/implementation.md`
("Detection model") are about, and nothing else:

* `DB.clone`, `DB.Error` and `DB.Statement` of a `*gorm.DB` (gorm.go:107-114).
* Of a Statement (statement.go:22-51), what a chain method writes and what
  `Statement.clone` copies, as one list, `clauses`. The real Statement spreads
  that over `Clauses`, `Model`, `Table`, `Selects`, `Joins`, `Preloads` and
  more. A chain method writes one entry and `clone` copies them all, so one
  list keeps the property that reuse depends on, and loses nothing else.
  `settings` is `Statement.Settings`, `conn` is `ConnPool`, and `ctx` is
  `Context != nil`.
* Not kept: `Config` (each `*gorm.DB` has its own copy of it, gorm.go:262),
  and the buffers that every call resets (`Statement.SQL`, `Vars`).
-/

namespace GormReuse.Gorm

/-- `DB.clone` (gorm.go:113). With 0 a chain method writes through the
handle. With 1 each use starts a new empty Statement. With 2 each use clones
the Statement. gorm.go:449-469 reads it. -/
inductive Clone where
  | zero
  | one
  | two
  deriving DecidableEq, Repr

/-- The identity of one write that a chain method makes to a Statement. Two
chain calls write two different clauses. -/
abbrev Clause := Nat

/-- What `Statement.ConnPool` holds, as far as gorm's source branches on it:
a `TxCommitter` (a transaction) or not (the pool). finisher_api.go:638,
699-706, 716-719. -/
inductive Conn where
  | pool
  | tx
  deriving DecidableEq, Repr

/-- A `*gorm.Statement` (statement.go:22-51). -/
structure Stmt where
  clauses : List Clause
  settings : List Nat
  conn : Conn
  ctx : Bool
  deriving DecidableEq, Repr

instance : Inhabited Stmt := ⟨⟨[], [], .pool, true⟩⟩

/-- A `*gorm.DB` (gorm.go:107-114): `stmt` is the address of `DB.Statement`,
`err` is `DB.Error != nil`. -/
structure DB where
  stmt : Nat
  clone : Clone
  err : Bool
  deriving DecidableEq, Repr

instance : Inhabited DB := ⟨⟨0, .zero, false⟩⟩

/-- Both stores, with the number of addresses handed out in each. An address
below the count is allocated. Nothing is ever freed. -/
structure Heap where
  stmts : Nat → Stmt
  dbs : Nat → DB
  ns : Nat
  nd : Nat

/-- A store with one entry changed. -/
def upd {α : Type} (f : Nat → α) (k : Nat) (v : α) : Nat → α :=
  fun i => if i = k then v else f i

/-- No allocation yet. -/
def Heap.empty : Heap := ⟨fun _ => default, fun _ => default, 0, 0⟩

/-- `&Statement{...}`: a new Statement, at address `h.ns`. -/
def Heap.addStmt (h : Heap) (s : Stmt) : Heap :=
  { h with stmts := upd h.stmts h.ns s, ns := h.ns + 1 }

/-- `&DB{...}`: a new `*gorm.DB`, at address `h.nd`. -/
def Heap.addDB (h : Heap) (d : DB) : Heap :=
  { h with dbs := upd h.dbs h.nd d, nd := h.nd + 1 }

/-- A write to the Statement at `s`. -/
def Heap.modifyStmt (h : Heap) (s : Nat) (f : Stmt → Stmt) : Heap :=
  { h with stmts := upd h.stmts s (f (h.stmts s)) }

/-- A write to the `*gorm.DB` at `a`. -/
def Heap.modifyDB (h : Heap) (a : Nat) (f : DB → DB) : Heap :=
  { h with dbs := upd h.dbs a (f (h.dbs a)) }

/-- The clauses of the Statement that the `*gorm.DB` at `a` points at. -/
def Heap.clausesOf (h : Heap) (a : Nat) : List Clause :=
  (h.stmts (h.dbs a).stmt).clauses

/-- No Statement that `h` has is changed in `h'`. -/
def Heap.StmtsKept (h h' : Heap) : Prop :=
  h.ns ≤ h'.ns ∧ ∀ s, s < h.ns → h'.stmts s = h.stmts s

/-- No `*gorm.DB` that `h` has is changed in `h'`. -/
def Heap.DBsKept (h h' : Heap) : Prop :=
  h.nd ≤ h'.nd ∧ ∀ a, a < h.nd → h'.dbs a = h.dbs a

theorem Heap.StmtsKept.refl (h : Heap) : h.StmtsKept h :=
  ⟨Nat.le_refl _, fun _ _ => rfl⟩

theorem Heap.StmtsKept.trans {h₁ h₂ h₃ : Heap}
    (a : h₁.StmtsKept h₂) (b : h₂.StmtsKept h₃) : h₁.StmtsKept h₃ :=
  ⟨Nat.le_trans a.1 b.1, fun s hs => by rw [b.2 s (Nat.lt_of_lt_of_le hs a.1), a.2 s hs]⟩

theorem Heap.DBsKept.refl (h : Heap) : h.DBsKept h :=
  ⟨Nat.le_refl _, fun _ _ => rfl⟩

theorem Heap.DBsKept.trans {h₁ h₂ h₃ : Heap}
    (a : h₁.DBsKept h₂) (b : h₂.DBsKept h₃) : h₁.DBsKept h₃ :=
  ⟨Nat.le_trans a.1 b.1, fun s hs => by rw [b.2 s (Nat.lt_of_lt_of_le hs a.1), a.2 s hs]⟩

theorem Heap.addStmt_kept (h : Heap) (s : Stmt) : h.StmtsKept (h.addStmt s) :=
  ⟨Nat.le_succ _, fun t ht => by
    have hne : t ≠ h.ns := Nat.ne_of_lt ht
    simp [Heap.addStmt, upd, hne]⟩

theorem Heap.addDB_stmts_kept (h : Heap) (d : DB) : h.StmtsKept (h.addDB d) :=
  ⟨Nat.le_refl _, fun _ _ => rfl⟩

theorem Heap.addDB_kept (h : Heap) (d : DB) : h.DBsKept (h.addDB d) :=
  ⟨Nat.le_succ _, fun t ht => by
    have hne : t ≠ h.nd := Nat.ne_of_lt ht
    simp [Heap.addDB, upd, hne]⟩

theorem Heap.addStmt_dbs_kept (h : Heap) (s : Stmt) : h.DBsKept (h.addStmt s) :=
  ⟨Nat.le_refl _, fun _ _ => rfl⟩

theorem Heap.addStmt_stmts_new (h : Heap) (s : Stmt) : (h.addStmt s).stmts h.ns = s := by
  simp [Heap.addStmt, upd]

theorem Heap.addDB_dbs_new (h : Heap) (d : DB) : (h.addDB d).dbs h.nd = d := by
  simp [Heap.addDB, upd]

/-- A write to a Statement changes no other Statement. -/
theorem Heap.modifyStmt_stmts_other (h : Heap) {s t : Nat} (f : Stmt → Stmt) (hne : t ≠ s) :
    (h.modifyStmt s f).stmts t = h.stmts t := by
  simp [Heap.modifyStmt, upd, hne]

theorem Heap.modifyStmt_stmts_self (h : Heap) (s : Nat) (f : Stmt → Stmt) :
    (h.modifyStmt s f).stmts s = f (h.stmts s) := by
  simp [Heap.modifyStmt, upd]

theorem Heap.modifyDB_dbs_other (h : Heap) {a b : Nat} (f : DB → DB) (hne : b ≠ a) :
    (h.modifyDB a f).dbs b = h.dbs b := by
  simp [Heap.modifyDB, upd, hne]

theorem Heap.modifyDB_dbs_self (h : Heap) (a : Nat) (f : DB → DB) :
    (h.modifyDB a f).dbs a = f (h.dbs a) := by
  simp [Heap.modifyDB, upd]

/-- A write to a `*gorm.DB` leaves every Statement alone. -/
theorem Heap.modifyDB_stmts (h : Heap) (a : Nat) (f : DB → DB) :
    (h.modifyDB a f).stmts = h.stmts := rfl

/-- A write to a Statement leaves every `*gorm.DB` alone. -/
theorem Heap.modifyStmt_dbs (h : Heap) (s : Nat) (f : Stmt → Stmt) :
    (h.modifyStmt s f).dbs = h.dbs := rfl

theorem Heap.modifyStmt_kept (h : Heap) {s : Nat} (f : Stmt → Stmt) :
    (∀ t, t < h.ns → t ≠ s) → h.StmtsKept (h.modifyStmt s f) := by
  intro hs
  refine ⟨Nat.le_refl _, fun t ht => ?_⟩
  exact h.modifyStmt_stmts_other f (hs t ht)

theorem Heap.modifyStmt_dbs_kept (h : Heap) (s : Nat) (f : Stmt → Stmt) :
    h.DBsKept (h.modifyStmt s f) :=
  ⟨Nat.le_refl _, fun _ _ => rfl⟩

theorem Heap.modifyDB_stmts_kept (h : Heap) (a : Nat) (f : DB → DB) :
    h.StmtsKept (h.modifyDB a f) :=
  ⟨Nat.le_refl _, fun _ _ => rfl⟩

theorem Heap.StmtsKept.addStmt {h h' : Heap} (hk : h.StmtsKept h') (s : Stmt) :
    h.StmtsKept (h'.addStmt s) :=
  hk.trans (Heap.addStmt_kept h' s)

theorem Heap.StmtsKept.addDB {h h' : Heap} (hk : h.StmtsKept h') (d : DB) :
    h.StmtsKept (h'.addDB d) :=
  hk

theorem Heap.StmtsKept.modifyDB {h h' : Heap} (hk : h.StmtsKept h') (a : Nat) (f : DB → DB) :
    h.StmtsKept (h'.modifyDB a f) :=
  hk

/-- A write to a Statement that `h` does not have leaves the Statements of `h`
alone. -/
theorem Heap.StmtsKept.modifyStmt {h h' : Heap} (hk : h.StmtsKept h') {s : Nat}
    (hs : h.ns ≤ s) (f : Stmt → Stmt) : h.StmtsKept (h'.modifyStmt s f) :=
  ⟨hk.1, fun t ht => by
    rw [Heap.modifyStmt_stmts_other h' f (Nat.ne_of_lt (Nat.lt_of_lt_of_le ht hs))]
    exact hk.2 t ht⟩

theorem Heap.DBsKept.addStmt {h h' : Heap} (hk : h.DBsKept h') (s : Stmt) :
    h.DBsKept (h'.addStmt s) :=
  hk

theorem Heap.DBsKept.addDB {h h' : Heap} (hk : h.DBsKept h') (d : DB) :
    h.DBsKept (h'.addDB d) :=
  hk.trans (Heap.addDB_kept h' d)

theorem Heap.DBsKept.modifyStmt {h h' : Heap} (hk : h.DBsKept h') (s : Nat) (f : Stmt → Stmt) :
    h.DBsKept (h'.modifyStmt s f) :=
  hk

/-- A write to a `*gorm.DB` that `h` does not have leaves the `*gorm.DB`s of
`h` alone. -/
theorem Heap.DBsKept.modifyDB {h h' : Heap} (hk : h.DBsKept h') {a : Nat}
    (ha : h.nd ≤ a) (f : DB → DB) : h.DBsKept (h'.modifyDB a f) :=
  ⟨hk.1, fun t ht => by
    rw [Heap.modifyDB_dbs_other h' f (Nat.ne_of_lt (Nat.lt_of_lt_of_le ht ha))]
    exact hk.2 t ht⟩

/-- A heap in which what gorm's source relies on holds: every Statement has
a `Context` (`Open` sets it, gorm.go:231, and `getInstance`, `Statement.clone`
and `Session` only copy it or set it, gorm.go:457, 467, 297, statement.go:545),
and every `*gorm.DB` points at a Statement that exists. `Begin` reads the
first (finisher_api.go:683). -/
def Heap.Wf (h : Heap) : Prop :=
  (∀ s, s < h.ns → (h.stmts s).ctx = true) ∧ (∀ a, a < h.nd → (h.dbs a).stmt < h.ns)

theorem Heap.empty_wf : Heap.empty.Wf :=
  ⟨fun _ hs => absurd hs (Nat.not_lt_zero _), fun _ ha => absurd ha (Nat.not_lt_zero _)⟩

theorem Heap.addStmt_wf {h : Heap} (hw : h.Wf) {s : Stmt} (hs : s.ctx = true) :
    (h.addStmt s).Wf := by
  refine ⟨fun t ht => ?_, fun a ha => ?_⟩
  · by_cases e : t = h.ns
    · subst e; simpa [Heap.addStmt, upd] using hs
    · have : t < h.ns := by simp [Heap.addStmt] at ht; omega
      simp [Heap.addStmt, upd, e]; exact hw.1 t this
  · have := hw.2 a ha
    simp [Heap.addStmt]; omega

theorem Heap.addDB_wf {h : Heap} (hw : h.Wf) {d : DB} (hd : d.stmt < h.ns) :
    (h.addDB d).Wf := by
  refine ⟨fun t ht => hw.1 t ht, fun a ha => ?_⟩
  by_cases e : a = h.nd
  · subst e; simpa [Heap.addDB, upd] using hd
  · have : a < h.nd := by simp [Heap.addDB] at ha; omega
    simp [Heap.addDB, upd, e]; exact hw.2 a this

theorem Heap.modifyStmt_wf {h : Heap} (hw : h.Wf) (s : Nat) (f : Stmt → Stmt)
    (hf : ∀ t, t.ctx = true → (f t).ctx = true) : (h.modifyStmt s f).Wf := by
  refine ⟨fun t ht => ?_, fun a ha => hw.2 a ha⟩
  by_cases e : t = s
  · subst e; simpa [Heap.modifyStmt, upd] using hf _ (hw.1 t ht)
  · simp [Heap.modifyStmt, upd, e]; exact hw.1 t ht

theorem Heap.modifyDB_wf {h : Heap} (hw : h.Wf) (a : Nat) (f : DB → DB)
    (hf : ∀ d, (f d).stmt < h.ns ∨ (f d).stmt = d.stmt) : (h.modifyDB a f).Wf := by
  refine ⟨fun t ht => hw.1 t ht, fun b hb => ?_⟩
  by_cases e : b = a
  · subst e
    simp only [Heap.modifyDB, upd, ite_true]
    rcases hf (h.dbs b) with h1 | h1
    · exact h1
    · rw [h1]; exact hw.2 b hb
  · simp [Heap.modifyDB, upd, e]; exact hw.2 b hb

end GormReuse.Gorm
