import GormReuse.Gorm.Live

/-!
# What each method class does to the receiver's Statement

The claims of "Detection model" in `design/implementation.md`, for each class
of method, as theorems about the port in `Instance.lean`:

| Class | Claim | Theorems |
| --- | --- | --- |
| Chain | On a `clone == 0` receiver, a chain method writes the receiver's own Statement and returns the receiver. On a `clone > 0` receiver it writes a Statement of its own and no other | `chain_zero`, `chain_cloned_kept`, `chain_writes_receiver_iff` |
| Immutable-returning | `Session`, `WithContext`, `Debug` and `Begin` write no Statement that exists, and return a `clone > 0` instance, so a later chain from it writes none either, which is `session_chain_kept` | `session_kept`, `session_clone`, `debug_kept`, `begin_kept` |
| Exceptions | `Session` and `Debug` copies point at the receiver's Statement; `Initialized` gives a `clone == 0` instance; `NewDB` starts empty | `session_shares`, `debug_shares`, `session_forks`, `session_initialized`, `session_newDB_chain` |
| Other reads | `Transaction` and `ToSQL` write no Statement that exists, and give their callback a `clone > 0` instance, or a copy | `transaction_kept`, `toSQL_kept` |
| State only | `AddError`, `Commit` and `Rollback` write no Statement | `addError_stmts`, `endTx_stmts` |

`Runtime.lean` runs sequences of these calls, and has the witnesses.
-/

namespace GormReuse.Gorm

/-! ### `getInstance` and the chain methods -/

theorem getInstance_zero (h : Heap) (a : Nat) (hc : (h.dbs a).clone = .zero) :
    getInstance h a = (h, a) := by
  simp [getInstance, hc]

/-- A `clone > 0` receiver gets a new instance with a new Statement, and
nothing that existed changes. -/
theorem getInstance_cloned (h : Heap) (a : Nat) (hc : (h.dbs a).clone ≠ .zero) :
    (getInstance h a).2 = h.nd ∧ h.StmtsKept (getInstance h a).1
      ∧ h.DBsKept (getInstance h a).1
      ∧ (getInstance h a).1.dbs h.nd = ⟨h.ns, .zero, (h.dbs a).err⟩ := by
  cases hcl : (h.dbs a).clone
  · exact absurd hcl hc
  · refine ⟨by simp [getInstance, hcl], ?_, ?_, ?_⟩
    · simp only [getInstance, hcl]
      exact (Heap.addStmt_kept _ _).trans (Heap.addDB_stmts_kept _ _)
    · simp only [getInstance, hcl]
      exact (Heap.addStmt_dbs_kept _ _).trans (Heap.addDB_kept _ _)
    · simp [getInstance, hcl, Heap.addStmt, Heap.addDB, upd]
  · refine ⟨by simp [getInstance, hcl], ?_, ?_, ?_⟩
    · simp only [getInstance, hcl]
      exact (Heap.addStmt_kept _ _).trans (Heap.addDB_stmts_kept _ _)
    · simp only [getInstance, hcl]
      exact (Heap.addStmt_dbs_kept _ _).trans (Heap.addDB_kept _ _)
    · simp [getInstance, hcl, Heap.addStmt, Heap.addDB, upd]

/-- `clone == 1` starts an empty Statement (gorm.go:454-461). -/
theorem getInstance_one_stmt (h : Heap) (a : Nat) (hc : (h.dbs a).clone = .one) :
    (getInstance h a).1.stmts h.ns =
      { h.stmts (h.dbs a).stmt with clauses := [], settings := [] } := by
  simp [getInstance, hc, Heap.addStmt, Heap.addDB, upd]

/-- `clone == 2` copies the Statement (gorm.go:467). -/
theorem getInstance_two_stmt (h : Heap) (a : Nat) (hc : (h.dbs a).clone = .two) :
    (getInstance h a).1.stmts h.ns = h.stmts (h.dbs a).stmt := by
  simp [getInstance, hc, Heap.addStmt, Heap.addDB, upd]

/-- On a `clone == 0` receiver, a chain method writes the receiver's own
Statement, and returns the receiver itself. This is the sharing that a reuse
report is about. -/
theorem chain_zero (h : Heap) (a c : Nat) (hc : (h.dbs a).clone = .zero) :
    chain h a c = (h.addClause (h.dbs a).stmt c, a) := by
  simp [chain, getInstance_zero h a hc]

/-- The write is the clause that the call adds, and it comes last. -/
theorem chain_zero_clauses (h : Heap) (a c : Nat) (hc : (h.dbs a).clone = .zero) :
    (chain h a c).1.clausesOf (chain h a c).2 = h.clausesOf a ++ [c] := by
  simp [chain_zero h a c hc, Heap.clausesOf, Heap.addClause, Heap.modifyStmt, upd]

/-- On a `clone > 0` receiver, a chain method writes no Statement that
existed, and no `*gorm.DB` that existed. -/
theorem chain_cloned_kept (h : Heap) (a c : Nat) (hc : (h.dbs a).clone ≠ .zero) :
    h.StmtsKept (chain h a c).1 ∧ h.DBsKept (chain h a c).1 := by
  obtain ⟨hr, hk, hd, hdb⟩ := getInstance_cloned h a hc
  constructor
  · refine ⟨?_, fun s hs => ?_⟩
    · have := hk.1
      simpa [chain, Heap.addClause, Heap.modifyStmt] using this
    · have e := hk.2 s hs
      have hdbs : ((getInstance h a).1.dbs (getInstance h a).2).stmt = h.ns := by
        rw [hr, hdb]
      have hne : s ≠ h.ns := Nat.ne_of_lt hs
      simp only [chain, Heap.addClause, Heap.modifyStmt, upd, hdbs]
      simp [hne]
      exact e
  · exact hd

/-- On a `clone > 0` receiver, the result is a new instance, with `clone == 0`,
whose Statement holds the receiver's clauses (`clone == 2`) or none
(`clone == 1`), and the new one. -/
theorem chain_cloned_clauses (h : Heap) (a c : Nat) (hc : (h.dbs a).clone ≠ .zero) :
    (chain h a c).2 = h.nd
      ∧ ((chain h a c).1.dbs (chain h a c).2).clone = .zero
      ∧ (chain h a c).1.clausesOf (chain h a c).2
        = (if (h.dbs a).clone = .two then h.clausesOf a else []) ++ [c] := by
  obtain ⟨hr, hk, hd, hdb⟩ := getInstance_cloned h a hc
  have hdbs : ((getInstance h a).1.dbs (getInstance h a).2).stmt = h.ns := by rw [hr, hdb]
  have hcl : ((getInstance h a).1.dbs (getInstance h a).2).clone = .zero := by rw [hr, hdb]
  refine ⟨hr, ?_, ?_⟩
  · simpa [chain, Heap.addClause, Heap.modifyStmt] using hcl
  · cases hcl2 : (h.dbs a).clone
    · exact absurd hcl2 hc
    · have := getInstance_one_stmt h a hcl2
      simp [chain, Heap.clausesOf, Heap.addClause, Heap.modifyStmt, upd, hr, hdb, this]
    · have := getInstance_two_stmt h a hcl2
      simp [chain, Heap.clausesOf, Heap.addClause, Heap.modifyStmt, upd, hr, hdb, this]

/-- A chain method writes the receiver's Statement exactly when the receiver
is `clone == 0`. -/
theorem chain_writes_receiver_iff {h : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd) (c : Clause) :
    (chain h a c).1.stmts (h.dbs a).stmt ≠ h.stmts (h.dbs a).stmt ↔ (h.dbs a).clone = .zero := by
  constructor
  · intro hne
    refine Decidable.byContradiction fun hc => ?_
    exact hne ((chain_cloned_kept h a c hc).1.2 _ (hw.2 a ha))
  · intro hc heq
    rw [chain_zero h a c hc] at heq
    have := congrArg (fun t => t.clauses.length) heq
    simp [Heap.addClause, Heap.modifyStmt, upd] at this

/-! ### `Session`, `WithContext` and `Debug` -/

/-- Brute force over the fields of a `Session` that the Statement depends on. -/
local macro "cases_cfg" cfg:term : tactic =>
  `(tactic| (rcases $cfg:term with ⟨n, i, c, p, k⟩; cases n <;> cases c <;> cases p <;> cases k))

theorem sessionBase_dbs_new (h : Heap) (a : Nat) (cfg : Session) :
    (sessionBase h a cfg).dbs h.nd =
      ⟨if cfg.forks then h.ns else (h.dbs a).stmt,
        if cfg.newDB then .one else .two, (h.dbs a).err⟩ := by
  cases_cfg cfg <;>
    simp [sessionBase, Session.forks, Heap.cloneStmt, Heap.setCtx, Heap.setCloneTwo,
      Heap.addDB, Heap.addStmt, Heap.modifyDB, Heap.modifyStmt, upd]

theorem sessionBase_nd (h : Heap) (a : Nat) (cfg : Session) :
    (sessionBase h a cfg).nd = h.nd + 1 := by
  cases_cfg cfg <;>
    simp [sessionBase, Session.forks, Heap.cloneStmt, Heap.setCtx, Heap.setCloneTwo,
      Heap.addDB, Heap.addStmt, Heap.modifyDB, Heap.modifyStmt]

theorem sessionBase_ns (h : Heap) (a : Nat) (cfg : Session) :
    (sessionBase h a cfg).ns = if cfg.forks then h.ns + 1 else h.ns := by
  cases_cfg cfg <;>
    simp [sessionBase, Session.forks, Heap.cloneStmt, Heap.setCtx, Heap.setCloneTwo,
      Heap.addDB, Heap.addStmt, Heap.modifyDB, Heap.modifyStmt]

/-- `Session` changes no Statement and no `*gorm.DB` that exists: it makes a
new `*gorm.DB`, and when `Context`, `PrepareStmt` or `SkipHooks` is set, a
new Statement (gorm.go:291-294). -/
theorem sessionBase_kept (h : Heap) (a : Nat) (cfg : Session) :
    h.StmtsKept (sessionBase h a cfg) ∧ h.DBsKept (sessionBase h a cfg) := by
  cases_cfg cfg <;>
    refine ⟨⟨?_, fun s hs => ?_⟩, ⟨?_, fun s hs => ?_⟩⟩ <;>
    simp [sessionBase, Session.forks, Heap.cloneStmt, Heap.setCtx, Heap.setCloneTwo,
      Heap.addDB, Heap.addStmt, Heap.modifyDB, Heap.modifyStmt, upd] <;>
    first | omega | (have := Nat.ne_of_lt hs; simp [this]) | skip

/-- What the copy's Statement holds: the receiver's clauses, at the call. -/
theorem sessionBase_clauses (h : Heap) (a : Nat) (cfg : Session) :
    ((sessionBase h a cfg).stmts ((sessionBase h a cfg).dbs h.nd).stmt).clauses
      = (h.stmts (h.dbs a).stmt).clauses := by
  cases_cfg cfg <;>
    simp [sessionBase, Session.forks, Heap.cloneStmt, Heap.setCtx, Heap.setCloneTwo,
      Heap.addDB, Heap.addStmt, Heap.modifyDB, Heap.modifyStmt, upd]

/-- A Statement that `Context` wrote has a `Context`. -/
theorem sessionBase_ctx (h : Heap) (a : Nat) (cfg : Session) (hc : cfg.ctx = true) :
    ((sessionBase h a cfg).stmts ((sessionBase h a cfg).dbs h.nd).stmt).ctx = true := by
  cases_cfg cfg <;> simp at hc <;>
    simp [sessionBase, Session.forks, Heap.cloneStmt, Heap.setCtx, Heap.setCloneTwo,
      Heap.addDB, Heap.addStmt, Heap.modifyDB, Heap.modifyStmt, upd]

/-- `Session` changes no Statement and no `*gorm.DB` that exists, whatever the
config, `Initialized` included. -/
theorem session_kept (h : Heap) (a : Nat) (cfg : Session) :
    h.StmtsKept (session h a cfg).1 ∧ h.DBsKept (session h a cfg).1 := by
  obtain ⟨hs, hd⟩ := sessionBase_kept h a cfg
  by_cases hi : cfg.initialized = true
  · have hc : ((sessionBase h a cfg).dbs h.nd).clone ≠ .zero := by
      rw [sessionBase_dbs_new]; cases cfg.newDB <;> simp
    obtain ⟨_, hk, hdk, _⟩ := getInstance_cloned (sessionBase h a cfg) h.nd hc
    simp only [session, hi, ite_true]
    exact ⟨hs.trans hk, hd.trans hdk⟩
  · have hf : cfg.initialized = false := by simpa using hi
    simp [session, hf]
    exact ⟨hs, hd⟩

/-- Without `Initialized`, the copy is a new instance, and `clone` is 1 with
`NewDB` and 2 without (gorm.go:335-337). So it is `clone > 0`. -/
theorem session_clone (h : Heap) (a : Nat) (cfg : Session) (hi : cfg.initialized = false) :
    (session h a cfg).2 = h.nd
      ∧ ((session h a cfg).1.dbs h.nd).clone = if cfg.newDB then .one else .two := by
  simp [session, hi, sessionBase_dbs_new]

/-- With `Initialized`, `Session` ends in `tx.getInstance()` (gorm.go:355-357):
the result is a `clone == 0` handle with a Statement of its own (not one that
existed), that holds the receiver's clauses, or none with `NewDB`. It is a new
mutable root. -/
theorem session_initialized (h : Heap) (a : Nat) (cfg : Session) (hi : cfg.initialized = true) :
    ((session h a cfg).1.dbs (session h a cfg).2).clone = .zero
      ∧ h.ns ≤ ((session h a cfg).1.dbs (session h a cfg).2).stmt
      ∧ (session h a cfg).1.clausesOf (session h a cfg).2
        = if cfg.newDB then [] else h.clausesOf a := by
  have hc : ((sessionBase h a cfg).dbs h.nd).clone ≠ .zero := by
    rw [sessionBase_dbs_new]; cases cfg.newDB <;> simp
  obtain ⟨hr, _, _, hdb⟩ := getInstance_cloned (sessionBase h a cfg) h.nd hc
  have hns := sessionBase_ns h a cfg
  have hcl := sessionBase_clauses h a cfg
  have hd := sessionBase_dbs_new h a cfg
  simp only [session, hi, ite_true]
  refine ⟨by rw [hr, hdb], ?_, ?_⟩
  · rw [hr, hdb]; simp only [hns]; split <;> omega
  · rw [Heap.clausesOf, hr, hdb]
    cases hn : cfg.newDB
    · have h2 : ((sessionBase h a cfg).dbs h.nd).clone = .two := by rw [hd]; simp [hn]
      rw [getInstance_two_stmt _ _ h2]
      simpa [hn, Heap.clausesOf] using hcl
    · have h1 : ((sessionBase h a cfg).dbs h.nd).clone = .one := by rw [hd]; simp [hn]
      rw [getInstance_one_stmt _ _ h1]
      simp

/-- A `clone > 0` instance, in a heap that keeps what an earlier heap had,
writes nothing of that earlier heap when it is chained. This is why an
immutable-returning call is safe to reuse: every call below ends in it. -/
theorem chain_kept_of_cloned {h h' : Heap} (hk : h.StmtsKept h') (r c : Nat)
    (hc : (h'.dbs r).clone ≠ .zero) : h.StmtsKept (chain h' r c).1 :=
  hk.trans (chain_cloned_kept h' r c hc).1

/-- With the receiver's `Statement` shared, a copy made by `Session` holds
the receiver's clauses, at the call (gorm.go:262-269, 292). -/
theorem session_clauses (h : Heap) (a : Nat) (cfg : Session) (hi : cfg.initialized = false) :
    (session h a cfg).1.clausesOf h.nd = h.clausesOf a := by
  have := sessionBase_clauses h a cfg
  simpa [session, hi, Heap.clausesOf] using this

/-- `Session` and `WithContext` return a `clone > 0` instance, and a later
chain from it writes no Statement that existed before the call, the
receiver's included. -/
theorem session_chain_kept (h : Heap) (a : Nat) (cfg : Session) (hi : cfg.initialized = false)
    (c : Clause) :
    h.StmtsKept (chain (session h a cfg).1 (session h a cfg).2 c).1 := by
  obtain ⟨hr, hcl⟩ := session_clone h a cfg hi
  refine chain_kept_of_cloned (session_kept h a cfg).1 _ c ?_
  rw [hr, hcl]; split <;> simp

/-- Without `Context`, `PrepareStmt` and `SkipHooks`, the copy points at the
receiver's own Statement (gorm.go:268, no clone at 291-294). Later changes of
the receiver are in it. -/
theorem session_shares (h : Heap) (a : Nat) (cfg : Session) (hi : cfg.initialized = false)
    (hf : cfg.forks = false) :
    ((session h a cfg).1.dbs h.nd).stmt = (h.dbs a).stmt := by
  simp [session, hi, sessionBase_dbs_new, hf]

/-- With one of them, the copy has a Statement of its own (gorm.go:292), a
copy of the receiver's as it is at the call. Later changes of the receiver are
not in it. -/
theorem session_forks (h : Heap) (a : Nat) (cfg : Session) (hi : cfg.initialized = false)
    (hf : cfg.forks = true) :
    ((session h a cfg).1.dbs h.nd).stmt = h.ns := by
  simp [session, hi, sessionBase_dbs_new, hf]

/-- `NewDB`: a chain from the copy starts an empty Statement, and the
receiver's clauses are not in it (gorm.go:454-461). -/
theorem session_newDB_chain (h : Heap) (a : Nat) (cfg : Session) (hi : cfg.initialized = false)
    (hn : cfg.newDB = true) (c : Clause) :
    (chain (session h a cfg).1 (session h a cfg).2 c).1.clausesOf
      (chain (session h a cfg).1 (session h a cfg).2 c).2 = [c] := by
  obtain ⟨hr, hcl⟩ := session_clone h a cfg hi
  have hc : ((session h a cfg).1.dbs (session h a cfg).2).clone ≠ .zero := by
    rw [hr, hcl]; simp [hn]
  have := (chain_cloned_clauses (session h a cfg).1 (session h a cfg).2 c hc).2.2
  rw [this, hr, hcl]
  simp [hn]

/-- Without `NewDB`, a chain from the copy starts from a copy of the
Statement it points at, which holds the receiver's clauses as they are when
the chain runs (gorm.go:467). -/
theorem session_copy_chain (h : Heap) (a : Nat) (cfg : Session) (hi : cfg.initialized = false)
    (hn : cfg.newDB = false) (c : Clause) :
    (chain (session h a cfg).1 (session h a cfg).2 c).1.clausesOf
      (chain (session h a cfg).1 (session h a cfg).2 c).2
      = (session h a cfg).1.clausesOf (session h a cfg).2 ++ [c] := by
  obtain ⟨hr, hcl⟩ := session_clone h a cfg hi
  have hc : ((session h a cfg).1.dbs (session h a cfg).2).clone ≠ .zero := by
    rw [hr, hcl]; simp [hn]
  have := (chain_cloned_clauses (session h a cfg).1 (session h a cfg).2 c hc).2.2
  rw [this, hr, hcl]
  simp [hn]

/-- `WithContext` changes no Statement that exists. -/
theorem withContext_kept (h : Heap) (a : Nat) (ctx : Bool) :
    h.StmtsKept (withContext h a ctx).1 ∧ h.DBsKept (withContext h a ctx).1 :=
  session_kept h a _

/-- `WithContext(ctx)` clones the Statement at the call (gorm.go:291-294), so
the result points at one of its own. -/
theorem withContext_forks (h : Heap) (a : Nat) :
    ((withContext h a true).1.dbs h.nd).stmt = h.ns :=
  session_forks h a { ctx := true } rfl rfl

/-- The one gap in that: `WithContext(nil)`. With no `Context`, nothing is
cloned, and the copy shares the receiver's Statement as `Session(&Session{})`
does. The analyzer trusts `WithContext(ctx)`, see `design/implementation.md`
("Session and Debug copies"). -/
theorem withContext_nil_shares (h : Heap) (a : Nat) :
    ((withContext h a false).1.dbs h.nd).stmt = (h.dbs a).stmt :=
  session_shares h a { ctx := false } rfl rfl

theorem withContext_clone (h : Heap) (a : Nat) (ctx : Bool) :
    (withContext h a ctx).2 = h.nd
      ∧ ((withContext h a ctx).1.dbs h.nd).clone = .two :=
  session_clone h a { ctx } rfl

theorem withContext_chain_kept (h : Heap) (a : Nat) (ctx : Bool) (c : Clause) :
    h.StmtsKept (chain (withContext h a ctx).1 (withContext h a ctx).2 c).1 :=
  session_chain_kept h a { ctx } rfl c

/-- `Debug` changes no Statement that exists, on any receiver
(gorm.go:368-374). -/
theorem debug_kept (h : Heap) (a : Nat) :
    h.StmtsKept (debug h a).1 ∧ h.DBsKept (debug h a).1 := by
  cases hc : (h.dbs a).clone
  · simp only [debug, getInstance_zero h a hc]
    exact session_kept h a {}
  · have hc' : (h.dbs a).clone ≠ .zero := by simp [hc]
    obtain ⟨_, hk, hd, _⟩ := getInstance_cloned h a hc'
    have := session_kept (getInstance h a).1 (getInstance h a).2 {}
    exact ⟨hk.trans this.1, hd.trans this.2⟩
  · have hc' : (h.dbs a).clone ≠ .zero := by simp [hc]
    obtain ⟨_, hk, hd, _⟩ := getInstance_cloned h a hc'
    have := session_kept (getInstance h a).1 (getInstance h a).2 {}
    exact ⟨hk.trans this.1, hd.trans this.2⟩

/-- `Debug` returns a `clone == 2` instance, and a later chain from it writes
no Statement that existed before the call. -/
theorem debug_clone (h : Heap) (a : Nat) :
    ((debug h a).1.dbs (debug h a).2).clone = .two := by
  cases hc : (h.dbs a).clone
  · have := session_clone h a {} rfl
    simp only [debug, getInstance_zero h a hc]
    rw [this.1]; simpa using this.2
  all_goals
    have hc' : (h.dbs a).clone ≠ .zero := by simp [hc]
    obtain ⟨hr, _, _, _⟩ := getInstance_cloned h a hc'
    have := session_clone (getInstance h a).1 (getInstance h a).2 {} rfl
    simp only [debug]
    rw [this.1]; simpa using this.2

theorem debug_chain_kept (h : Heap) (a : Nat) (c : Clause) :
    h.StmtsKept (chain (debug h a).1 (debug h a).2 c).1 := by
  refine chain_kept_of_cloned (debug_kept h a).1 _ c ?_
  rw [debug_clone]; simp

/-- On a `clone == 0` receiver, `Debug` returns a copy that points at the
receiver's Statement. Later changes of the receiver are in it. -/
theorem debug_shares (h : Heap) (a : Nat) (hc : (h.dbs a).clone = .zero) :
    ((debug h a).1.dbs (debug h a).2).stmt = (h.dbs a).stmt := by
  simp only [debug, getInstance_zero h a hc]
  have := session_shares h a {} rfl rfl
  rw [(session_clone h a {} rfl).1]
  exact this

/-! ### `Open`, `Begin`, `Transaction` and `ToSQL` -/

/-- `Open` returns a `clone == 1` instance with its own, empty Statement
(gorm.go:202, 230-235). Chains from it each start empty, so it can be
reused. -/
theorem openDB_result (h : Heap) :
    (openDB h).2 = h.nd
      ∧ (openDB h).1.dbs h.nd = ⟨h.ns, .one, false⟩
      ∧ (openDB h).1.stmts h.ns = ⟨[], [], .pool, true⟩
      ∧ h.StmtsKept (openDB h).1 ∧ h.DBsKept (openDB h).1 := by
  refine ⟨rfl, ?_, ?_, ?_, ?_⟩
  · simp [openDB, Heap.addStmt, Heap.addDB, upd]
  · simp [openDB, Heap.addStmt, Heap.addDB, upd]
  · exact (Heap.addStmt_kept _ _).trans (Heap.addDB_stmts_kept _ _)
  · exact (Heap.addStmt_dbs_kept _ _).trans (Heap.addDB_kept _ _)

theorem openDB_chain_kept (h : Heap) (c : Clause) :
    h.StmtsKept (chain (openDB h).1 (openDB h).2 c).1 :=
  chain_kept_of_cloned (openDB_result h).2.2.2.1 _ c (by
    rw [(openDB_result h).1, (openDB_result h).2.1]; simp)

/-- A chain from a fresh `Open` gives the same clauses however many chains
came before it. -/
theorem openDB_chain_clauses (h : Heap) (c : Clause) :
    (chain (openDB h).1 (openDB h).2 c).1.clausesOf (chain (openDB h).1 (openDB h).2 c).2 = [c] := by
  have hc : ((openDB h).1.dbs (openDB h).2).clone ≠ .zero := by
    rw [(openDB_result h).1, (openDB_result h).2.1]; simp
  have := (chain_cloned_clauses (openDB h).1 (openDB h).2 c hc).2.2
  rw [this, (openDB_result h).1, (openDB_result h).2.1]
  simp

theorem getInstance_kept (h : Heap) (a : Nat) :
    h.StmtsKept (getInstance h a).1 ∧ h.DBsKept (getInstance h a).1 := by
  cases hc : (h.dbs a).clone
  · rw [getInstance_zero h a hc]; exact ⟨.refl h, .refl h⟩
  · obtain ⟨_, hk, hd, _⟩ := getInstance_cloned h a (by simp [hc]); exact ⟨hk, hd⟩
  · obtain ⟨_, hk, hd, _⟩ := getInstance_cloned h a (by simp [hc]); exact ⟨hk, hd⟩

/-- `Begin` changes no Statement that exists, even though it writes
`ConnPool` (finisher_api.go:699-703): the Statement it writes is the one that
its `Session` clones, because the receiver's Statement has a `Context`
(finisher_api.go:683). `begin_needs_context` shows that this is what makes it
so. -/
theorem begin_kept {h : Heap} {a : Nat} (hctx : (h.stmts (h.dbs a).stmt).ctx = true) (ok : Bool) :
    h.StmtsKept (begin h a ok).1 ∧ h.DBsKept (begin h a ok).1 := by
  obtain ⟨gs, gd⟩ := getInstance_kept h a
  have hi : (beginCfg h a).initialized = false := rfl
  have hf : (beginCfg h a).forks = true := by simp [Session.forks, beginCfg, hctx]
  obtain ⟨ss, sd⟩ := session_kept (getInstance h a).1 (getInstance h a).2 (beginCfg h a)
  obtain ⟨hr, _⟩ := session_clone (getInstance h a).1 (getInstance h a).2 (beginCfg h a) hi
  have hts : ((session (getInstance h a).1 (getInstance h a).2 (beginCfg h a)).1.dbs
      (session (getInstance h a).1 (getInstance h a).2 (beginCfg h a)).2).stmt
        = (getInstance h a).1.ns := by
    rw [hr]; exact session_forks _ _ _ hi hf
  have hfresh : h.ns ≤ ((session (getInstance h a).1 (getInstance h a).2 (beginCfg h a)).1.dbs
      (session (getInstance h a).1 (getInstance h a).2 (beginCfg h a)).2).stmt := by
    rw [hts]; exact gs.1
  have hnew : h.nd ≤ (session (getInstance h a).1 (getInstance h a).2 (beginCfg h a)).2 := by
    rw [hr]; exact gd.1
  have s1 := gs.trans ss
  have s2 := gd.trans sd
  unfold begin
  dsimp only
  split
  · split
    · exact ⟨s1.modifyStmt hfresh _, s2.modifyStmt _ _⟩
    · exact ⟨s1.modifyDB _ _, s2.modifyDB hnew _⟩
  · exact ⟨s1.modifyDB _ _, s2.modifyDB hnew _⟩

theorem addError_dbs_clone (h : Heap) (a b : Nat) (e : Bool) :
    ((addError h a e).dbs b).clone = (h.dbs b).clone := by
  by_cases hb : b = a <;> simp [addError, Heap.modifyDB, upd, hb]

/-- A transaction is begun on a Statement of its own, and its `*gorm.DB` is
`clone == 1` over a receiver that is, and `clone == 2` over any other
(finisher_api.go:683). So it is `clone > 0`. -/
theorem begin_clone (h : Heap) (a : Nat) (ok : Bool) :
    ((begin h a ok).1.dbs (begin h a ok).2).clone
      = if (h.dbs a).clone = .one then .one else .two := by
  obtain ⟨hr, hcl⟩ := session_clone (getInstance h a).1 (getInstance h a).2 (beginCfg h a) rfl
  unfold begin
  dsimp only
  split
  · split
    · simp only [Heap.modifyStmt]
      rw [hr, hcl]; simp [beginCfg]
    · rw [addError_dbs_clone, hr, hcl]; simp [beginCfg]
  · rw [addError_dbs_clone, hr, hcl]; simp [beginCfg]

theorem begin_chain_kept {h : Heap} {a : Nat} (hctx : (h.stmts (h.dbs a).stmt).ctx = true)
    (ok : Bool) (c : Clause) : h.StmtsKept (chain (begin h a ok).1 (begin h a ok).2 c).1 := by
  refine chain_kept_of_cloned (begin_kept hctx ok).1 _ c ?_
  rw [begin_clone]; split <;> simp

/-- A heap in which the receiver's Statement has no `Context`. `Open`
and everything after it never makes one (`Heap.Wf`). -/
def noContext : Heap :=
  { stmts := fun _ => ⟨[], [], .pool, false⟩, dbs := fun _ => ⟨0, .zero, false⟩, ns := 1, nd := 1 }

/-- Without the `Context`, `Begin` writes the receiver's Statement: its
`Session` clones nothing (gorm.go:291), and `ConnPool` is written to the
receiver's own. `begin_kept` needs the hypothesis. `Heap.Wf` is what
discharges it for every heap a program reaches (`Body.run_sound`). -/
theorem begin_needs_context :
    (noContext.stmts (noContext.dbs 0).stmt).ctx = false
      ∧ (begin noContext 0 true).1.stmts (noContext.dbs 0).stmt
        ≠ noContext.stmts (noContext.dbs 0).stmt := by
  decide

/-- `Transaction` changes no Statement that exists (finisher_api.go:637-678). -/
theorem transaction_kept {h : Heap} {a : Nat} (hctx : (h.stmts (h.dbs a).stmt).ctx = true)
    (nested ok : Bool) : h.StmtsKept (transaction h a nested ok).1 := by
  unfold transaction
  dsimp only
  split
  · split
    · have h1 : h.StmtsKept (addError h a (!ok)) := ⟨Nat.le_refl _, fun _ _ => rfl⟩
      exact h1.trans (session_kept _ _ _).1
    · exact (session_kept _ _ _).1
  · exact (begin_kept hctx ok).1

/-- The `*gorm.DB` that `Transaction` gives its callback is `clone > 0`. So
whatever the callback chains from it writes no Statement that existed before
the call, the receiver's included. -/
theorem transaction_arg_cloned {h : Heap} (a : Nat) (nested ok : Bool) :
    ((transaction h a nested ok).1.dbs (transaction h a nested ok).2).clone ≠ .zero := by
  unfold transaction
  dsimp only
  split
  · split
    · have := session_clone (addError h a (!ok)) a { newDB := decide ((h.dbs a).clone = .one) } rfl
      rw [this.1, this.2]; simp; split <;> simp
    · have := session_clone h a { newDB := decide ((h.dbs a).clone = .one) } rfl
      rw [this.1, this.2]; simp; split <;> simp
  · rw [begin_clone]; split <;> simp

theorem transaction_chain_kept {h : Heap} {a : Nat} (hctx : (h.stmts (h.dbs a).stmt).ctx = true)
    (nested ok : Bool) (c : Clause) :
    h.StmtsKept (chain (transaction h a nested ok).1 (transaction h a nested ok).2 c).1 :=
  chain_kept_of_cloned (transaction_kept hctx nested ok) _ c (transaction_arg_cloned a nested ok)

/-- `ToSQL` changes no Statement and no `*gorm.DB` that exists
(gorm.go:554-560). -/
theorem toSQL_kept (h : Heap) (a : Nat) :
    h.StmtsKept (toSQL h a).1 ∧ h.DBsKept (toSQL h a).1 := by
  obtain ⟨gs, gd⟩ := getInstance_kept (session h a {}).1 (session h a {}).2
  have := session_kept h a {}
  exact ⟨this.1.trans gs, this.2.trans gd⟩

/-- What `ToSQL` gives `queryFn`: a `clone == 0` handle, on a Statement that
is a copy of the receiver's, so the SQL it builds holds the receiver's
clauses, and what `queryFn` writes stays in the copy. -/
theorem toSQL_arg (h : Heap) (a : Nat) :
    ((toSQL h a).1.dbs (toSQL h a).2).clone = .zero
      ∧ h.ns ≤ ((toSQL h a).1.dbs (toSQL h a).2).stmt
      ∧ (toSQL h a).1.clausesOf (toSQL h a).2 = h.clausesOf a := by
  have hs : (session h a {}).1 = sessionBase h a {} := rfl
  obtain ⟨hr, hcl⟩ := session_clone h a {} rfl
  have hc : ((session h a {}).1.dbs (session h a {}).2).clone ≠ .zero := by
    rw [hr, hcl]; simp
  obtain ⟨hr2, _, _, hdb⟩ := getInstance_cloned (session h a {}).1 (session h a {}).2 hc
  have hns : (session h a {}).1.ns = h.ns := by
    rw [hs, sessionBase_ns]; rfl
  have h2 : ((session h a {}).1.dbs (session h a {}).2).clone = .two := by rw [hr, hcl]; rfl
  have hst := getInstance_two_stmt (session h a {}).1 (session h a {}).2 h2
  have hcl3 := session_clauses h a {} rfl
  unfold toSQL
  dsimp only
  refine ⟨by rw [hr2, hdb], ?_, ?_⟩
  · rw [hr2, hdb]; simp [hns]
  · have e : (getInstance (session h a {}).1 (session h a {}).2).1.clausesOf
        (getInstance (session h a {}).1 (session h a {}).2).2
        = ((session h a {}).1.stmts ((session h a {}).1.dbs (session h a {}).2).stmt).clauses := by
      simp only [Heap.clausesOf, hr2, hdb]
      rw [hst]
    rw [e]
    rw [hr] at *
    simpa [Heap.clausesOf] using hcl3

/-- `AddError` writes no Statement. It sets `db.Error` on the `*gorm.DB`
(gorm.go:405-424). -/
theorem addError_stmts (h : Heap) (a : Nat) (e : Bool) :
    (addError h a e).stmts = h.stmts ∧ (addError h a e).ns = h.ns :=
  ⟨rfl, rfl⟩

/-- A chain returns an instance that has the error of its receiver:
`getInstance` gives the same `*gorm.DB` for `clone == 0`, and copies `Error`
for the others (gorm.go:450). -/
theorem chain_err (h : Heap) (a c : Nat) (he : (h.dbs a).err = true) :
    ((chain h a c).1.dbs (chain h a c).2).err = true := by
  cases hc : (h.dbs a).clone
  · rw [chain_zero h a c hc]; simpa [Heap.addClause, Heap.modifyStmt] using he
  all_goals
    obtain ⟨hr, _, _, hdb⟩ := getInstance_cloned h a (by simp [hc])
    simp only [chain, Heap.addClause, Heap.modifyStmt, hr]
    simp [hdb, he]

/-- So `q.AddError(err); q.Where(...)` carries the error on, whatever `q`
is (`design/implementation.md`, "Methods that do not branch"). -/
theorem addError_inherited (h : Heap) (a c : Nat) :
    ((chain (addError h a true) a c).1.dbs (chain (addError h a true) a c).2).err = true :=
  chain_err _ a c (by simp [addError, Heap.modifyDB, upd])

/-- `Commit` and `Rollback` write no Statement, and return the receiver
itself (finisher_api.go:716-735). -/
theorem endTx_stmts (h : Heap) (a : Nat) (ok : Bool) :
    (endTx h a ok).1.stmts = h.stmts ∧ (endTx h a ok).2 = a :=
  ⟨rfl, rfl⟩

/-! ### Bodies -/

/-- The bodies that can write a Statement that exists: a chain method, a write
with no `getInstance`, and a call that hands the receiver to unseen code. -/
def Body.keepsStmts : Body → Bool
  | .chainCall _ _ => false
  | .writeInPlace _ => false
  | .escapes _ => false
  | _ => true

/-- Every other body changes no Statement that exists, on any heap that is
well formed. The conclusion is about every receiver and every heap, not the
probes that `Methods.lean` classifies with. -/
theorem Body.run_kept {h : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd) (b : Body)
    (hb : b.keepsStmts = true) : h.StmtsKept (b.run h a).heap := by
  have hctx : (h.stmts (h.dbs a).stmt).ctx = true := hw.1 _ (hw.2 a ha)
  cases b with
  | chainCall c ret => simp [Body.keepsStmts] at hb
  | writeInPlace c => simp [Body.keepsStmts] at hb
  | escapes ret => simp [Body.keepsStmts] at hb
  | sessionCall cfg => exact (session_kept h a cfg).1
  | debugCall => exact (debug_kept h a).1
  | openCall => exact (openDB_result h).2.2.2.1
  | beginCall ok => exact (begin_kept hctx ok).1
  | transactionCall nested ok => exact transaction_kept hctx nested ok
  | toSQLCall => exact (toSQL_kept h a).1
  | addErrorCall e => exact ⟨Nat.le_refl _, fun _ _ => rfl⟩
  | stateRead => exact .refl h
  | endTxCall ok => exact ⟨Nat.le_refl _, fun _ _ => rfl⟩

/-- A chain method on a `clone == 0` receiver writes its Statement, and no
other body that keeps the Statements does (the converse of `Body.run_kept`,
for the chain). -/
theorem chainCall_writes {h : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd)
    (hc : (h.dbs a).clone = .zero) (c : Clause) (ret : Bool) :
    ¬ h.StmtsKept (Body.run (.chainCall c ret) h a).heap := by
  intro hk
  have := (chain_writes_receiver_iff hw ha c).2 hc
  exact this (hk.2 _ (hw.2 a ha))

/-! ### Two chains from one receiver -/

/-- The reuse bug, for every heap: on a `clone == 0` receiver, the second chain
sees the clause that the first one wrote. Both return the receiver itself, and
the clauses of the receiver's Statement are the old ones, then the first's,
then the second's. -/
theorem chain_twice_zero (h : Heap) (a c₁ c₂ : Clause) (hc : (h.dbs a).clone = .zero) :
    (chain h a c₁).2 = a ∧ (chain (chain h a c₁).1 a c₂).2 = a
      ∧ (chain (chain h a c₁).1 a c₂).1.clausesOf a = h.clausesOf a ++ [c₁, c₂] := by
  have e1 := chain_zero h a c₁ hc
  have hc1 : ((chain h a c₁).1.dbs a).clone = .zero := by
    rw [e1]; simpa [Heap.addClause, Heap.modifyStmt] using hc
  have e2 := chain_zero (chain h a c₁).1 a c₂ hc1
  refine ⟨by rw [e1], by rw [e2], ?_⟩
  rw [e2]
  have hs : ((chain h a c₁).1.dbs a).stmt = (h.dbs a).stmt := by
    rw [e1]; simp [Heap.addClause, Heap.modifyStmt]
  simp [e1, Heap.clausesOf, Heap.addClause, Heap.modifyStmt, upd]

/-- The fix, for every heap: on a `clone > 0` receiver, the second chain does
not see the first one's clause. It starts from the receiver's clauses (or none,
with `clone == 1`), however the first chain went. -/
theorem chain_twice_cloned {h : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd)
    (hc : (h.dbs a).clone ≠ .zero) (c₁ c₂ : Clause) :
    (chain (chain h a c₁).1 a c₂).1.clausesOf (chain (chain h a c₁).1 a c₂).2
      = (if (h.dbs a).clone = .two then h.clausesOf a else []) ++ [c₂] := by
  obtain ⟨hk, hd⟩ := chain_cloned_kept h a c₁ hc
  have hda : ((chain h a c₁).1.dbs a) = h.dbs a := hd.2 a ha
  have hc' : ((chain h a c₁).1.dbs a).clone ≠ .zero := by rw [hda]; exact hc
  have := (chain_cloned_clauses (chain h a c₁).1 a c₂ hc').2.2
  rw [this, hda]
  have hs : (chain h a c₁).1.clausesOf a = h.clausesOf a := by
    simp only [Heap.clausesOf, hda]
    rw [hk.2 _ (hw.2 a ha)]
  rw [hs]

/-! ### The immutable-returning class, for every heap -/

/-- The bodies whose result is a `*gorm.DB` with a Statement of its own, or a
copy of the receiver's that a chain forks: `Session` without `Initialized`,
`Debug`, `Open` and `Begin`, and the handle that `Transaction` gives its
callback. -/
def Body.isolates : Body → Bool
  | .sessionCall cfg => !cfg.initialized
  | .debugCall => true
  | .openCall => true
  | .beginCall _ => true
  | .transactionCall _ _ => true
  | _ => false

/-- "Detection model", for every heap and every body of the class: a chain
from what the call gives back changes no Statement that existed before the
call, the receiver's among them. This is the fact that `Session`, `WithContext`,
`Debug`, `Open`, `Begin` and the `Transaction` callback's argument are safe to
chain from. -/
theorem Body.run_chain_kept {h : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd) (b : Body)
    (hb : b.isolates = true) (r : Nat)
    (hr : (b.run h a).result = some r ∨ (b.run h a).seen = some r) (c : Clause) :
    h.StmtsKept (chain (b.run h a).heap r c).1 := by
  have hctx : (h.stmts (h.dbs a).stmt).ctx = true := hw.1 _ (hw.2 a ha)
  cases b with
  | chainCall _ _ => simp [Body.isolates] at hb
  | writeInPlace _ => simp [Body.isolates] at hb
  | escapes _ => simp [Body.isolates] at hb
  | sessionCall cfg =>
    simp only [Body.isolates, Bool.not_eq_true'] at hb
    simp only [Body.run, Option.some.injEq, reduceCtorEq, or_false] at hr
    subst hr
    exact session_chain_kept h a cfg hb c
  | debugCall =>
    simp only [Body.run, Option.some.injEq, reduceCtorEq, or_false] at hr
    subst hr
    exact debug_chain_kept h a c
  | openCall =>
    simp only [Body.run, Option.some.injEq, reduceCtorEq, or_false] at hr
    subst hr
    exact openDB_chain_kept h c
  | beginCall ok =>
    simp only [Body.run, Option.some.injEq, reduceCtorEq, or_false] at hr
    subst hr
    exact begin_chain_kept hctx ok c
  | transactionCall nested ok =>
    simp only [Body.run, Option.some.injEq, reduceCtorEq, false_or] at hr
    subst hr
    exact transaction_chain_kept hctx nested ok c
  | toSQLCall => simp [Body.isolates] at hb
  | addErrorCall _ => simp [Body.isolates] at hb
  | stateRead => simp [Body.isolates] at hb
  | endTxCall _ => simp [Body.isolates] at hb

/-- `ToSQL`'s callback chains on a copy too: the handle is `clone == 0`, so
its chains write, but they write the copy's Statement, which is not one that
existed. Nothing that existed changes. -/
theorem toSQL_chain_kept (h : Heap) (a : Nat) (c : Clause) :
    h.StmtsKept (chain (toSQL h a).1 (toSQL h a).2 c).1 := by
  obtain ⟨hk, _⟩ := toSQL_kept h a
  obtain ⟨hz, hs, _⟩ := toSQL_arg h a
  have hc := chain_zero (toSQL h a).1 (toSQL h a).2 c hz
  rw [hc]
  exact (hk.modifyStmt hs _)

end GormReuse.Gorm
