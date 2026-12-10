import GormReuse.Gorm.Witness

/-!
# The methods of `*gorm.DB`, and the class that the port gives each

`methods` lists every exported method of `*gorm.DB`, and `gorm.Open`, with the
`file:line` of its declaration in gorm v1.31.2 and the body, or the bodies,
that gorm's source gives it (`Body` in `Instance.lean`). The classes of
`typeutil.receiverUses` are not an input: `classify` runs the bodies on probe
receivers and reads the class off what they did.

`internal/typeutil/lean_test.go` checks that this list is complete: its names
are exactly the exported methods that go/types finds on `*gorm.DB`, plus
`Open`, and each `file:line` is the line of the declaration in the gorm that
`e2e/internal` pins. It also compares each class with the analyzer's.

Methods that `*gorm.DB` gets from its embedded `*gorm.Config`
(`Apply`, `AfterInitialize`, and the dialector's `Name`, `Initialize`,
`DataTypeOf`, `DefaultValueOf`, `BindVarTo`, `QuoteTo`, `Explain`) are calls on
the `Config` in SSA, not uses of the `*gorm.DB`, and are left out.
-/

namespace GormReuse.Gorm

/-- A method of `*gorm.DB`: where gorm declares it, and the bodies that its
arguments choose between. -/
structure Method where
  name : String
  file : String
  line : Nat
  bodies : List Body

/-- The configs of `Session` that the Statement depends on. -/
def sessionConfigs : List Session :=
  [false, true].flatMap fun newDB =>
  [false, true].flatMap fun initialized =>
  [false, true].flatMap fun ctx =>
  [false, true].flatMap fun prepareStmt =>
  [false, true].map fun skipHooks => { newDB, initialized, ctx, prepareStmt, skipHooks }

/-- `tx = db.getInstance()`, a write to `tx.Statement`, and `return tx`: chainable_api.go, and the finishers that run a query on `tx` (finisher_api.go) or on a chain method's result. `First`, `Take`, `Last`, `FirstOrInit` and `FindInBatches` start with `db.Limit(1)` or `db.Order(...)`, and `Joins` with `joins(db, ...)`, which start with `db.getInstance()` too. `Set` and `InstanceSet` write `Statement.Settings` (gorm.go:376-381, 388-393). -/
def chainReturning : List Method := [
  ⟨"Model", "chainable_api.go", 18, [.chainCall 1 true]⟩,
  ⟨"Clauses", "chainable_api.go", 38, [.chainCall 1 true]⟩,
  ⟨"Table", "chainable_api.go", 64, [.chainCall 1 true]⟩,
  ⟨"Distinct", "chainable_api.go", 94, [.chainCall 1 true]⟩,
  ⟨"Select", "chainable_api.go", 112, [.chainCall 1 true]⟩,
  ⟨"Omit", "chainable_api.go", 177, [.chainCall 1 true]⟩,
  ⟨"MapColumns", "chainable_api.go", 189, [.chainCall 1 true]⟩,
  ⟨"Where", "chainable_api.go", 207, [.chainCall 1 true]⟩,
  ⟨"Not", "chainable_api.go", 221, [.chainCall 1 true]⟩,
  ⟨"Or", "chainable_api.go", 235, [.chainCall 1 true]⟩,
  ⟨"Joins", "chainable_api.go", 248, [.chainCall 1 true]⟩,
  ⟨"InnerJoins", "chainable_api.go", 254, [.chainCall 1 true]⟩,
  ⟨"Group", "chainable_api.go", 283, [.chainCall 1 true]⟩,
  ⟨"Having", "chainable_api.go", 297, [.chainCall 1 true]⟩,
  ⟨"Order", "chainable_api.go", 313, [.chainCall 1 true]⟩,
  ⟨"Limit", "chainable_api.go", 343, [.chainCall 1 true]⟩,
  ⟨"Offset", "chainable_api.go", 357, [.chainCall 1 true]⟩,
  ⟨"Scopes", "chainable_api.go", 376, [.chainCall 1 true]⟩,
  ⟨"Preload", "chainable_api.go", 395, [.chainCall 1 true]⟩,
  ⟨"Attrs", "chainable_api.go", 418, [.chainCall 1 true]⟩,
  ⟨"Assign", "chainable_api.go", 439, [.chainCall 1 true]⟩,
  ⟨"Unscoped", "chainable_api.go", 455, [.chainCall 1 true]⟩,
  ⟨"Raw", "chainable_api.go", 461, [.chainCall 1 true]⟩,
  ⟨"Set", "gorm.go", 376, [.chainCall 1 true]⟩,
  ⟨"InstanceSet", "gorm.go", 388, [.chainCall 1 true]⟩,
  ⟨"Create", "finisher_api.go", 19, [.chainCall 1 true]⟩,
  ⟨"CreateInBatches", "finisher_api.go", 30, [.chainCall 1 true]⟩,
  ⟨"Save", "finisher_api.go", 85, [.chainCall 1 true]⟩,
  ⟨"First", "finisher_api.go", 130, [.chainCall 1 true]⟩,
  ⟨"Take", "finisher_api.go", 145, [.chainCall 1 true]⟩,
  ⟨"Last", "finisher_api.go", 158, [.chainCall 1 true]⟩,
  ⟨"Find", "finisher_api.go", 174, [.chainCall 1 true]⟩,
  ⟨"FindInBatches", "finisher_api.go", 186, [.chainCall 1 true]⟩,
  ⟨"FirstOrInit", "finisher_api.go", 319, [.chainCall 1 true]⟩,
  ⟨"FirstOrCreate", "finisher_api.go", 358, [.chainCall 1 true]⟩,
  ⟨"Update", "finisher_api.go", 413, [.chainCall 1 true]⟩,
  ⟨"Updates", "finisher_api.go", 420, [.chainCall 1 true]⟩,
  ⟨"UpdateColumn", "finisher_api.go", 426, [.chainCall 1 true]⟩,
  ⟨"UpdateColumns", "finisher_api.go", 433, [.chainCall 1 true]⟩,
  ⟨"Delete", "finisher_api.go", 443, [.chainCall 1 true]⟩,
  ⟨"Count", "finisher_api.go", 454, [.chainCall 1 true]⟩,
  ⟨"Scan", "finisher_api.go", 537, [.chainCall 1 true]⟩,
  ⟨"Pluck", "finisher_api.go", 571, [.chainCall 1 true]⟩,
  ⟨"Exec", "finisher_api.go", 784, [.chainCall 1 true]⟩
]

/-- The same, for the methods that return no `*gorm.DB` (`Row`, `Rows`, `ScanRows`, `Connection`, `SetupJoinTable`). `Connection` returns `db.Error` before `getInstance` when it is set (finisher_api.go:614-616), and writes `ConnPool` after (finisher_api.go:630). -/
def chainNoResult : List Method := [
  ⟨"Row", "finisher_api.go", 516, [.chainCall 1 false]⟩,
  ⟨"Rows", "finisher_api.go", 526, [.chainCall 1 false]⟩,
  ⟨"ScanRows", "finisher_api.go", 592, [.chainCall 1 false]⟩,
  ⟨"Connection", "finisher_api.go", 613, [.chainCall 1 false]⟩,
  ⟨"SetupJoinTable", "gorm.go", 483, [.chainCall 1 false]⟩
]

/-- `Association` parses the model into `db.Statement` with no `getInstance` first (association.go:21-41). It writes `db.Statement.Table` and `ReflectValue` in place. -/
def inPlace : List Method := [
  ⟨"Association", "association.go", 21, [.writeInPlace 1]⟩
]

/-- `SavePoint` and `RollbackTo` hand `db` to the dialector (`savePointer.SavePoint(db, name)`, finisher_api.go:749, 772) and return it. The dialector runs `tx.Exec("SAVEPOINT ...")` on it. -/
def handsOverReceiver : List Method := [
  ⟨"SavePoint", "finisher_api.go", 737, [.escapes true]⟩,
  ⟨"RollbackTo", "finisher_api.go", 760, [.escapes true]⟩
]

/-- `Migrator` runs the receiver's pending scopes in place, and hands the dialector a `Session` copy of it (migrator.go:11-21). `AutoMigrate` calls `Migrator` (migrator.go:23). `Use` hands `db` to `plugin.Initialize` (gorm.go:539). -/
def handsOverNoResult : List Method := [
  ⟨"Migrator", "migrator.go", 11, [.escapes false]⟩,
  ⟨"AutoMigrate", "migrator.go", 23, [.escapes false]⟩,
  ⟨"Use", "gorm.go", 534, [.escapes false]⟩
]

/-- `Session` takes any config (gorm.go:261). -/
def sessionMethod : Method := ⟨"Session", "gorm.go", 261, sessionConfigs.map .sessionCall⟩

/-- The rest of gorm.go, and `Begin`, `Transaction`, `Commit` and `Rollback`.
Each has the bodies that the answers of the driver, and the arguments, choose
between. `WithContext(ctx)` is `Session{Context: ctx}`, with or without a
`ctx` (gorm.go:363). -/
def others : List Method := [
  sessionMethod,
  ⟨"WithContext", "gorm.go", 363, [.sessionCall { ctx := true }, .sessionCall { ctx := false }]⟩,
  ⟨"Debug", "gorm.go", 368, [.debugCall]⟩,
  ⟨"Open", "gorm.go", 138, [.openCall]⟩,
  ⟨"Begin", "finisher_api.go", 680, [.beginCall true, .beginCall false]⟩,
  ⟨"Transaction", "finisher_api.go", 637,
    [.transactionCall true true, .transactionCall true false,
     .transactionCall false true, .transactionCall false false]⟩,
  ⟨"ToSQL", "gorm.go", 554, [.toSQLCall]⟩,
  ⟨"AddError", "gorm.go", 405, [.addErrorCall true, .addErrorCall false]⟩,
  ⟨"DB", "gorm.go", 426, [.stateRead]⟩,
  ⟨"Get", "gorm.go", 383, [.stateRead]⟩,
  ⟨"InstanceGet", "gorm.go", 395, [.stateRead]⟩,
  ⟨"Callback", "gorm.go", 400, [.stateRead]⟩,
  ⟨"Commit", "finisher_api.go", 716, [.endTxCall true, .endTxCall false]⟩,
  ⟨"Rollback", "finisher_api.go", 726, [.endTxCall true, .endTxCall false]⟩
]

/-- Every method that the port knows. -/
def methods : List Method :=
  chainReturning ++ chainNoResult ++ inPlace ++ handsOverReceiver ++ handsOverNoResult ++ others

/-- The method of that name, if the port has it. -/
def Method.find? (name : String) : Option Method :=
  methods.find? (·.name == name)

/-! ### Classes, from the runtime -/

/-- The probe receivers: a root `db` with the one clause `0`, which is
`clone` 0, 1 or 2, over the pool or a transaction. Every one is well formed
(`probe_wf`). -/
def probeHeap (clone : Clone) (conn : Conn) : Heap :=
  (Heap.empty.addStmt ⟨[0], [], conn, true⟩).addDB ⟨0, clone, false⟩

/-- The six probes. The receiver is at address 0. -/
def probes : List Heap :=
  [Clone.zero, .one, .two].flatMap fun clone => [Conn.pool, .tx].map (probeHeap clone)

theorem probe_wf (clone : Clone) (conn : Conn) : (probeHeap clone conn).Wf :=
  Heap.addDB_wf (Heap.addStmt_wf Heap.empty_wf rfl) (by simp [Heap.addStmt, Heap.empty])

/-- What one body did to one probe. -/
structure Obs where
  /-- A Statement that the probe had is not as it was. -/
  wrote : Bool
  /-- The receiver went to code that the model does not see. -/
  unseen : Bool
  /-- The call returned the receiver itself. -/
  returnsSelf : Bool
  /-- The call returned some other `*gorm.DB`. -/
  returnsNew : Bool
  /-- The call gave a `*gorm.DB` to a callback. -/
  hands : Bool

/-- Runs a body on a probe, and reads what it did. -/
def observe (h : Heap) (b : Body) : Obs :=
  let o := b.run h 0
  { wrote := (List.range h.ns).any fun s => o.heap.stmts s != h.stmts s
    unseen := o.unseen
    returnsSelf := o.result == some 0
    returnsNew := o.result.any (· != 0)
    hands := o.seen.isSome }

/-- How a call uses its receiver, and what it returns. They are the classes
of "Detection model" in `design/implementation.md`, plus the one that
`Commit` and `Rollback` make, which returns its receiver. -/
inductive Class where
  /-- A read of the receiver that returns a new instance (`Session`,
  `WithContext`, `Debug`, `Open`, `Begin`). -/
  | immutableReturning
  /-- A read that returns no instance (`Transaction`, `ToSQL`). -/
  | read
  /-- Touches no clause (`AddError`, `DB`, `Get`, `InstanceGet`,
  `Callback`). -/
  | stateOnly
  /-- Touches no clause, and returns the receiver itself (`Commit`,
  `Rollback`). -/
  | stateOnlySelf
  /-- A call that may write the receiver's Statement, or hands the receiver to
  code that may. -/
  | branch
  deriving DecidableEq, Repr

/-- The class of a method, from what its bodies do on every probe. A body that
writes a Statement the probe has, or hands the receiver to unseen code, makes
the method a branch. Otherwise the method returns the receiver itself on every
run, or some other instance on one, or hands an instance to a callback, or
none of those. -/
def classify (bodies : List Body) : Class :=
  let obs := bodies.flatMap fun b => probes.map fun h => observe h b
  if obs.any (fun o => o.wrote || o.unseen) then .branch
  else if !obs.isEmpty && obs.all (·.returnsSelf) then .stateOnlySelf
  else if obs.any (·.returnsNew) then .immutableReturning
  else if obs.any (·.hands) then .read
  else .stateOnly

/-- Whether a call returns a `*gorm.DB`: some body does, on the probe a chain
method would write. gorm's signatures say the same, and the Go test compares
the two. -/
def returnsInstance (bodies : List Body) : Bool :=
  bodies.any fun b => (b.run (probeHeap .zero .pool) 0).result.isSome

/-- The class of the method of that name. -/
def classOfName (name : String) : Option Class :=
  (Method.find? name).map (classify ·.bodies)

/-! ### What the classes say, for every heap -/

theorem methods_names_nodup : (methods.map (·.name)).Nodup := by
  decide +kernel

/-- "Detection model", the first row: `Session`, `WithContext`, `Debug`, `Open`
and `Begin` are read-only uses of the receiver that return a new instance. -/
theorem detection_immutable_returning :
    ["Session", "WithContext", "Debug", "Open", "Begin"].map classOfName
      = List.replicate 5 (some .immutableReturning) := by
  decide +kernel

/-- The second row: `Transaction` and `ToSQL` read the receiver and return no
instance. -/
theorem detection_other_reads :
    ["Transaction", "ToSQL"].map classOfName = List.replicate 2 (some .read) := by
  decide +kernel

/-- The third row: `AddError`, `DB`, `Get`, `InstanceGet` and `Callback` touch
no clause. -/
theorem detection_state_only :
    ["AddError", "DB", "Get", "InstanceGet", "Callback"].map classOfName
      = List.replicate 5 (some .stateOnly) := by
  decide +kernel

/-- `Commit` and `Rollback` touch no clause either, and return the receiver
(#375). -/
theorem detection_state_only_self :
    ["Commit", "Rollback"].map classOfName = List.replicate 2 (some .stateOnlySelf) := by
  decide +kernel

/-- The last row: a chain method, a finisher, and the methods that hand the
receiver on, are branches. -/
theorem detection_branch :
    ["Where", "Order", "Limit", "Find", "Count", "Create", "First", "Model", "Migrator",
      "AutoMigrate", "Association", "Connection", "Rows", "SavePoint", "RollbackTo", "Use",
      "SetupJoinTable", "ScanRows"].map classOfName
      = List.replicate 18 (some .branch) := by
  decide +kernel

/-! ### From the probes to every heap -/

/-- A method that the probes do not class as a branch has no body that can
write a Statement. -/
theorem nonBranch_bodies_keep :
    ∀ m ∈ methods, classify m.bodies ≠ .branch → ∀ b ∈ m.bodies, b.keepsStmts = true := by
  decide +kernel

/-- So the class, which the runtime derives on six probes, holds on every
well-formed heap and every receiver: a call of a method that is not a branch
changes no Statement that exists. -/
theorem nonBranch_keeps_every_heap :
    ∀ m ∈ methods, classify m.bodies ≠ .branch → ∀ b ∈ m.bodies,
      ∀ (h : Heap), h.Wf → ∀ a, a < h.nd → h.StmtsKept (b.run h a).heap :=
  fun m hm hc b hb _ hw _ ha => Body.run_kept hw ha b (nonBranch_bodies_keep m hm hc b hb)

/-- Every method of the immutable-returning class but `Session` has only
bodies that isolate. -/
theorem immutable_bodies_isolate :
    ∀ m ∈ methods, classify m.bodies = .immutableReturning → m.name ≠ "Session" →
      ∀ b ∈ m.bodies, b.isolates = true := by
  decide +kernel

/-- `Session` is the exception: `Initialized: true` gives a `clone == 0`
handle (`initialized_is_a_new_mutable_root`). -/
theorem session_has_a_body_that_does_not_isolate :
    ∃ b ∈ sessionMethod.bodies, b.isolates = false := by
  decide +kernel

/-- `Transaction` and `ToSQL`, the class that reads and returns none, change
no Statement either. -/
theorem read_methods_keep_every_heap :
    ∀ m ∈ methods, classify m.bodies = .read →
      ∀ b ∈ m.bodies, ∀ (h : Heap), h.Wf → ∀ a, a < h.nd → h.StmtsKept (b.run h a).heap :=
  fun m hm hc => nonBranch_keeps_every_heap m hm (by rw [hc]; decide)

end GormReuse.Gorm
