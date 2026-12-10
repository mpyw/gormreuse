import GormReuse.Gorm.Runtime

/-!
# The programs of "Detection model", run

Each theorem runs a short program on the port, from `db, _ := gorm.Open(...)`,
and says what the Statements hold afterwards. A clause is the number of the
chain call that wrote it, so `[1, 2, 3]` is `Where(1)`, then `Where(2)`, then
`Where(3)`, all in one Statement.

Registers: 0 is `db`. A step `⟨d, s, b⟩` is `d := s.b`.
-/

namespace GormReuse.Gorm

/-- `d := s.Where(c)`, or any chain method. -/
def Step.chain (d s c : Nat) : Step := ⟨d, s, .chainCall c true⟩

/-- `d := s.Session(&gorm.Session{...})` -/
def Step.session (d s : Nat) (cfg : Session) : Step := ⟨d, s, .sessionCall cfg⟩

/-- The reuse bug: `q := db.Where(1); a := q.Where(2); b := q.Where(3)`.
`a` and `b` are one `*gorm.DB`, and `b` holds the clause of `a`. -/
def reuse : List Step := [.chain 1 0 1, .chain 2 1 2, .chain 3 1 3]

theorem reuse_leaks :
    (run .start reuse).clauses 3 = [1, 2, 3]
      ∧ (run .start reuse).clauses 2 = [1, 2, 3]
      ∧ (run .start reuse).env 2 = (run .start reuse).env 3 := by
  decide

/-- Without `a`, `b` holds `[1, 3]`. So the clause `2` in `reuse_leaks` is the
effect of the first chain on the second. -/
theorem reuse_needs_the_first_chain :
    (run .start [.chain 1 0 1, .chain 3 1 3]).clauses 3 = [1, 3] := by
  decide

/-- The fix: `q := db.Where(1).Session(&gorm.Session{})`. `a` and `b` are two
`*gorm.DB`s with a Statement each. -/
def fixed : List Step :=
  [.chain 1 0 1, .session 1 1 {}, .chain 2 1 2, .chain 3 1 3]

theorem session_fixes_reuse :
    (run .start fixed).clauses 2 = [1, 2]
      ∧ (run .start fixed).clauses 3 = [1, 3]
      ∧ (run .start fixed).env 2 ≠ (run .start fixed).env 3 := by
  decide

/-- A root from `Open` is `clone == 1`: each chain starts an empty Statement,
so `db` can be reused. -/
theorem open_root_is_reusable :
    (run .start [.chain 1 0 1, .chain 2 0 2]).clauses 1 = [1]
      ∧ (run .start [.chain 1 0 1, .chain 2 0 2]).clauses 2 = [2] := by
  decide

/-! ### "Session and Debug copies" -/

/-- `s := q.Session(&gorm.Session{})` points at `q`'s Statement. A change to
`q` after the call is in `s`, and a chain from `s` forks and leaves `q`
alone. -/
def copyOfMidChain : List Step :=
  [.chain 1 0 1, .session 2 1 {}, .chain 1 1 2, .chain 3 2 3]

theorem copy_sees_later_change :
    (run .start copyOfMidChain).clauses 3 = [1, 2, 3]
      ∧ (run .start copyOfMidChain).clauses 1 = [1, 2] := by
  decide

/-- `Debug` is `getInstance()` and then `Session` with only a `Logger`: the
same copy. -/
def debugCopy : List Step :=
  [.chain 1 0 1, ⟨2, 1, .debugCall⟩, .chain 1 1 2, .chain 3 2 3]

theorem debug_sees_later_change :
    (run .start debugCopy).clauses 3 = [1, 2, 3]
      ∧ (run .start debugCopy).clauses 1 = [1, 2] := by
  decide

/-- `WithContext` clones the Statement at the call: a change to `q` after it
is not in the copy. -/
def contextCopy : List Step :=
  [.chain 1 0 1, ⟨2, 1, .sessionCall { ctx := true }⟩, .chain 1 1 2, .chain 3 2 3]

theorem withContext_does_not_see_later_change :
    (run .start contextCopy).clauses 3 = [1, 3]
      ∧ (run .start contextCopy).clauses 1 = [1, 2] := by
  decide

/-- `Session{NewDB: true}`: a chain from the copy starts an empty Statement. -/
theorem newDB_chain_is_empty :
    (run .start [.chain 1 0 1, .session 2 1 { newDB := true }, .chain 3 2 2]).clauses 3 = [2]
      ∧ (run .start [.chain 1 0 1, .session 2 1 { newDB := true }, .chain 3 2 2]).clauses 1 = [1] := by
  decide

/-- `Session{Initialized: true}` returns a `clone == 0` handle with a copy of
the Statement: a new mutable root. Two chains from it are a reuse, and `q` is
not touched. -/
def initializedCopy : List Step :=
  [.chain 1 0 1, .session 2 1 { initialized := true }, .chain 3 2 2, .chain 4 2 3]

theorem initialized_is_a_new_mutable_root :
    (run .start initializedCopy).clauses 4 = [1, 2, 3]
      ∧ (run .start initializedCopy).clauses 1 = [1]
      ∧ (run .start initializedCopy).env 2 ≠ (run .start initializedCopy).env 1 := by
  decide

/-! ### The other classes -/

/-- `tx := q.Begin()`: a root with a Statement of its own, so `tx` is
reusable, and `q` is not touched. -/
def beginTx : List Step :=
  [.chain 1 0 1, ⟨2, 1, .beginCall true⟩, .chain 3 2 2, .chain 4 2 3]

theorem begin_result_is_reusable :
    (run .start beginTx).clauses 3 = [1, 2]
      ∧ (run .start beginTx).clauses 4 = [1, 3]
      ∧ (run .start beginTx).clauses 1 = [1] := by
  decide

/-- The `tx` that `Transaction` hands to its callback: the same. -/
def inTransaction : List Step :=
  [.chain 1 0 1, ⟨2, 1, .transactionCall true true⟩, .chain 3 2 2, .chain 4 2 3]

theorem transaction_callback_is_reusable :
    (run .start inTransaction).clauses 3 = [1, 2]
      ∧ (run .start inTransaction).clauses 4 = [1, 3]
      ∧ (run .start inTransaction).clauses 1 = [1] := by
  decide

/-- `ToSQL`'s callback gets a `clone == 0` handle on a copy: it holds `q`'s
clauses, and what the callback chains stays in the copy. -/
def inToSQL : List Step :=
  [.chain 1 0 1, ⟨2, 1, .toSQLCall⟩, .chain 3 2 2]

theorem toSQL_callback_holds_the_clauses :
    (run .start inToSQL).clauses 3 = [1, 2]
      ∧ (run .start inToSQL).clauses 1 = [1]
      ∧ (run .start inToSQL).clauses 2 = [1, 2] := by
  decide

/-- `q.AddError(err)` touches no clause, and later chains from `q` carry the
error (`TestStateMethods_AddErrorIsInherited`). -/
def addedError : List Step := [.chain 1 0 1, ⟨1, 1, .addErrorCall true⟩, .chain 2 1 2]

theorem addError_touches_no_clause :
    (run .start addedError).clauses 2 = [1, 2]
      ∧ ((run .start addedError).heap.dbs ((run .start addedError).env 2)).err = true := by
  decide

/-- `Commit` returns its receiver, so a chain on its result is a chain on the
receiver (`stateMethodsChainAfterCommit`). -/
def chainAfterCommit : List Step := [.chain 1 0 1, ⟨2, 1, .endTxCall true⟩, .chain 3 2 2]

theorem commit_returns_the_receiver :
    (run .start chainAfterCommit).env 2 = (run .start chainAfterCommit).env 1
      ∧ (run .start chainAfterCommit).clauses 1 = [1, 2] := by
  decide

end GormReuse.Gorm
