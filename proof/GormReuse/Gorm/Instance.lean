import GormReuse.Gorm.Heap

/-!
# gorm's instance model

Each definition below is a port of one function of gorm v1.31.2 (the version
`e2e/internal/go.mod` pins), with the `file:line` of its source in the doc
comment. The lines are checked: `internal/typeutil/lean_test.go` compares the
line that `Methods.lean` gives for each method with the line of the
declaration in the gorm that the Go tests load, so a gorm upgrade that moves
or changes a method fails that test until the port is read again.

The port is made from gorm's source, never from the analyzer's tables
(`typeutil.receiverUses`). A theorem that compares the two is worth something
only because of that.

What the port leaves out is named in `Heap.lean`. What a call hands to code
that the model cannot see is the free part of each definition: the answer of
the driver (`ok`), and the user callback (`Transaction`, `ToSQL`), which the
definition stops short of.
-/

namespace GormReuse.Gorm

/-- A `gorm.Session` (gorm.go:117-133), with the fields that the Statement
depends on: `newDB`, `initialized`, `ctx` (`Context != nil`), `prepareStmt`
and `skipHooks`. The other fields (`DryRun`, `Logger`, `NowFunc`,
`CreateBatchSize`, ...) set a field of the `Config` that `Session` copies for
itself (gorm.go:262-263, 271-289, 331-353), which no Statement shares. -/
structure Session where
  newDB : Bool := false
  initialized : Bool := false
  ctx : Bool := false
  prepareStmt : Bool := false
  skipHooks : Bool := false
  deriving DecidableEq, Repr

/-- `config.Context != nil || config.PrepareStmt || config.SkipHooks`
(gorm.go:291): `Session` gives the copy a Statement of its own. -/
def Session.forks (c : Session) : Bool :=
  c.ctx || c.prepareStmt || c.skipHooks

/-- `(*DB).getInstance` (gorm.go:448-475). A `clone == 0` handle is its own
instance: the very same `*DB`, and the same Statement (gorm.go:474). Else the
result is a new `*DB` with `clone == 0`, and a new Statement: empty for
`clone == 1` (gorm.go:454-461, which keeps `ConnPool` and `Context`), and a
copy for `clone == 2` (gorm.go:467, `Statement.clone` at statement.go:529,
which copies everything the model keeps). Returns the heap and the address of
the instance. -/
def getInstance (h : Heap) (a : Nat) : Heap × Nat :=
  match (h.dbs a).clone with
  | .zero => (h, a)
  | .one =>
    ((h.addStmt { h.stmts (h.dbs a).stmt with clauses := [], settings := [] }).addDB
      ⟨h.ns, .zero, (h.dbs a).err⟩, h.nd)
  | .two =>
    ((h.addStmt (h.stmts (h.dbs a).stmt)).addDB ⟨h.ns, .zero, (h.dbs a).err⟩, h.nd)

/-- `tx.Statement.AddClause(...)` (statement.go:272-282): one more write to
the Statement at `s`. -/
def Heap.addClause (h : Heap) (s : Nat) (c : Clause) : Heap :=
  h.modifyStmt s fun t => { t with clauses := t.clauses ++ [c] }

/-- A chain method: `tx = db.getInstance(); tx.Statement.AddClause(c);
return tx`. `Where` is chainable_api.go:207-213, `Limit` is 343-348, and the
rest of that file has the same shape. On a `clone == 0` receiver the write
reaches the receiver's own Statement. -/
def chain (h : Heap) (a : Nat) (c : Clause) : Heap × Nat :=
  let r := getInstance h a
  (r.1.addClause (r.1.dbs r.2).stmt c, r.2)

/-- `tx.Statement = tx.Statement.clone()` (gorm.go:292): the `*DB` at `tx`
gets a Statement of its own, a copy of the one it pointed at
(`Statement.clone`, statement.go:529, copies everything the model keeps). -/
def Heap.cloneStmt (h : Heap) (tx : Nat) : Heap :=
  (h.addStmt (h.stmts (h.dbs tx).stmt)).modifyDB tx fun t => { t with stmt := h.ns }

/-- `tx.Statement.Context = config.Context` (gorm.go:297), a write to the
Statement that `tx` points at. -/
def Heap.setCtx (h : Heap) (tx : Nat) : Heap :=
  h.modifyStmt (h.dbs tx).stmt fun t => { t with ctx := true }

/-- `tx.clone = 2` (gorm.go:336). -/
def Heap.setCloneTwo (h : Heap) (tx : Nat) : Heap :=
  h.modifyDB tx fun t => { t with clone := .two }

/-- `(*DB).Session` up to the `Initialized` case (gorm.go:261-353). The copy
is a new `*DB` with `clone == 1` that points at the receiver's Statement
(gorm.go:262-269). It gets a Statement of its own when `Context`,
`PrepareStmt` or `SkipHooks` is set (gorm.go:291-294), and `Context` is
written to that Statement (gorm.go:296-298). `PrepareStmt` and `SkipHooks`
write fields that the model does not keep, to that same Statement
(gorm.go:300-329). `clone` becomes 2 unless `NewDB` is set (gorm.go:335-337).
The new `*DB` is at address `h.nd`. -/
def sessionBase (h : Heap) (a : Nat) (cfg : Session) : Heap :=
  let d := h.dbs a
  let h1 := h.addDB ⟨d.stmt, .one, d.err⟩
  let h2 := if cfg.forks then h1.cloneStmt h.nd else h1
  let h3 := if cfg.ctx then h2.setCtx h.nd else h2
  if cfg.newDB then h3 else h3.setCloneTwo h.nd

/-- `(*DB).Session` (gorm.go:261-361). `Initialized` ends in
`tx.getInstance()` (gorm.go:355-357), which turns the copy into a `clone == 0`
handle with a Statement of its own. -/
def session (h : Heap) (a : Nat) (cfg : Session) : Heap × Nat :=
  let h' := sessionBase h a cfg
  if cfg.initialized then getInstance h' h.nd else (h', h.nd)

/-- `(*DB).WithContext` (gorm.go:363-365): `Session(&Session{Context: ctx})`.
`ctx` is `ctx != nil`. -/
def withContext (h : Heap) (a : Nat) (ctx : Bool) : Heap × Nat :=
  session h a { ctx }

/-- `(*DB).Debug` (gorm.go:368-374): `tx = db.getInstance()`, then `Session`
with only a `Logger`, a field of the `Config` copy. -/
def debug (h : Heap) (a : Nat) : Heap × Nat :=
  let r := getInstance h a
  session r.1 r.2 {}

/-- `gorm.Open` (gorm.go:138-247): the new `*DB` has `clone: 1` (gorm.go:202)
and a Statement with `Context: context.Background()` and an empty `Clauses`
(gorm.go:230-235). The connection is the pool, and `Open` sets no `Error` on
it (gorm.go:202, 234). -/
def openDB (h : Heap) : Heap × Nat :=
  ((h.addStmt ⟨[], [], .pool, true⟩).addDB ⟨h.ns, .one, false⟩, h.nd)

/-- `(*DB).AddError` (gorm.go:405-424): sets `db.Error` in place. It also
sets `Statement.Result.Error`, a field that no query is built from, which the
model leaves out. `e` is that `err != nil`. -/
def addError (h : Heap) (a : Nat) (e : Bool) : Heap :=
  h.modifyDB a fun d => { d with err := d.err || e }

/-- The config that `Begin` gives `Session`: `Context: db.Statement.Context,
NewDB: db.clone == 1` (finisher_api.go:683). `ctx` is `Context != nil`. -/
def beginCfg (h : Heap) (a : Nat) : Session :=
  { ctx := (h.stmts (h.dbs a).stmt).ctx, newDB := decide ((h.dbs a).clone = .one) }

/-- `(*DB).Begin` (finisher_api.go:680-713). The receiver goes through
`getInstance().Session(&Session{Context: db.Statement.Context, NewDB: db.clone == 1})`
(finisher_api.go:683), and `Context` of an opened Statement is set (see
`Heap.Wf`), so the result has a Statement of its own. That is the Statement
that `tx.Statement.ConnPool, err = beginner.BeginTx(ctx, opt)` writes
(finisher_api.go:699-703). A pool begins a transaction when the driver
answers (`ok`). A connection that already is a transaction answers
`ErrInvalidTransaction` (finisher_api.go:704-705). Either way the error goes
to `tx.AddError` (finisher_api.go:708-710). -/
def begin (h : Heap) (a : Nat) (ok : Bool) : Heap × Nat :=
  let r := getInstance h a
  let s := session r.1 r.2 (beginCfg h a)
  let ts := (s.1.dbs s.2).stmt
  match (s.1.stmts ts).conn with
  | .pool =>
    if ok then (s.1.modifyStmt ts fun t => { t with conn := .tx }, s.2)
    else (addError s.1 s.2 true, s.2)
  | .tx => (addError s.1 s.2 true, s.2)

/-- `(*DB).Transaction` (finisher_api.go:637-678), up to the call of `fc`: the
heap that `fc` starts in, and the `*DB` it receives. Over a transaction, the
nested case calls `SavePoint` on the receiver (finisher_api.go:642-648) when
`nested` (`!db.DisableNestedTransaction`), which can set its `Error`. The
savepoint's SQL and its `ConnPool` swap leave the Statement as it was (the SQL
buffer is reset after each run, callbacks.go). Then `fc` gets
`db.Session(&Session{NewDB: db.clone == 1})` (finisher_api.go:655). Over a
pool, `fc` gets `db.Begin(...)` (finisher_api.go:657). The free part is `fc`,
and what runs after it: `Commit` or `Rollback` on `tx` (finisher_api.go:663-669),
and `RollbackTo` on the receiver (finisher_api.go:647). -/
def transaction (h : Heap) (a : Nat) (nested ok : Bool) : Heap × Nat :=
  let d := h.dbs a
  match (h.stmts d.stmt).conn with
  | .tx =>
    let h1 := if nested then addError h a !ok else h
    session h1 a { newDB := decide (d.clone = .one) }
  | .pool => begin h a ok

/-- `(*DB).ToSQL` (gorm.go:554-560), up to the call of `queryFn`: the heap
`queryFn` starts in, and the `*DB` it receives, which is
`db.Session(&Session{DryRun: true, SkipDefaultTransaction: true}).getInstance()`
(gorm.go:555). Both fields are in the `Config` copy. The free part is
`queryFn`, and the SQL that `Explain` builds from its result. -/
def toSQL (h : Heap) (a : Nat) : Heap × Nat :=
  let r := session h a {}
  getInstance r.1 r.2

/-- `(*DB).Commit` (finisher_api.go:716-724) and `(*DB).Rollback`
(finisher_api.go:726-735). Both give the driver's answer to `db.AddError`
(`ok` is that it succeeded), or `ErrInvalidTransaction` when the connection
is no transaction, and return `db` itself. -/
def endTx (h : Heap) (a : Nat) (ok : Bool) : Heap × Nat :=
  (addError h a (decide ((h.stmts (h.dbs a).stmt).conn ≠ .tx) || !ok), a)

/-- What a call did, as far as the model can see. -/
structure Outcome where
  /-- The heap after the call. -/
  heap : Heap
  /-- The `*DB` the call returns, if it returns one. -/
  result : Option Nat := none
  /-- The `*DB` the call hands to a callback that the caller gave it
  (`Transaction`, `ToSQL`), if it does. -/
  seen : Option Nat := none
  /-- The call gives the receiver to code that the model does not see. -/
  unseen : Bool := false

/-- What the body of a gorm method does with its receiver. `Methods.lean`
gives each method of `*gorm.DB` one body, or the family of bodies that its
arguments choose between. -/
inductive Body where
  /-- `tx = db.getInstance()`, then a write to `tx.Statement`: every chain
  method (chainable_api.go), every method that runs a query
  (finisher_api.go: they start with `getInstance`, or with a chain method),
  and the rest that write the Statement of `getInstance()`. `ret` is that the
  method returns `tx`. -/
  | chainCall (c : Clause) (ret : Bool)
  /-- A write to `db.Statement` with no `getInstance` before it
  (association.go:21-41). -/
  | writeInPlace (c : Clause)
  /-- `db` goes to code that the model does not see: a plugin
  (gorm.go:534-552), the dialector (finisher_api.go:737-782), the migrator
  (migrator.go:11-21). Any of it may chain on `db`. `ret` is that the method
  returns `db`. -/
  | escapes (ret : Bool)
  | sessionCall (cfg : Session)
  | debugCall
  | openCall
  | beginCall (ok : Bool)
  | transactionCall (nested ok : Bool)
  | toSQLCall
  | addErrorCall (e : Bool)
  /-- A method that only reads: `Get` and `InstanceGet` read
  `Statement.Settings` (gorm.go:383-397), `Callback` reads `Config`
  (gorm.go:400-402), `DB` reads the connection pool (gorm.go:426-446). -/
  | stateRead
  | endTxCall (ok : Bool)
  deriving DecidableEq

/-- Runs a body on the `*DB` at `a`. -/
def Body.run (b : Body) (h : Heap) (a : Nat) : Outcome :=
  match b with
  | .chainCall c ret =>
    let r := chain h a c
    { heap := r.1, result := if ret then some r.2 else none }
  | .writeInPlace c => { heap := h.addClause (h.dbs a).stmt c }
  | .escapes ret => { heap := h, result := if ret then some a else none, unseen := true }
  | .sessionCall cfg =>
    let r := session h a cfg
    { heap := r.1, result := some r.2 }
  | .debugCall =>
    let r := debug h a
    { heap := r.1, result := some r.2 }
  | .openCall =>
    let r := openDB h
    { heap := r.1, result := some r.2 }
  | .beginCall ok =>
    let r := begin h a ok
    { heap := r.1, result := some r.2 }
  | .transactionCall nested ok =>
    let r := transaction h a nested ok
    { heap := r.1, seen := some r.2 }
  | .toSQLCall =>
    let r := toSQL h a
    { heap := r.1, seen := some r.2 }
  | .addErrorCall e => { heap := addError h a e }
  | .stateRead => { heap := h }
  | .endTxCall ok =>
    let r := endTx h a ok
    { heap := r.1, result := some r.2 }

end GormReuse.Gorm
