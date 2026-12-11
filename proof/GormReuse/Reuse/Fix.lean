import GormReuse.Reuse.Sound

/-!
# The suggested fix

A port of `internal/fix` (`Generator.Generate`, generator.go:162, and what it
calls) for the programs of `Prog.Family`: calls of chain methods and finishers
on `*gorm.DB` values, in sequence and in `if`s, with no merge of a variable
after an `if` and no hand-off. For such a program go/ssa builds no `Phi`, so
every `*gorm.DB` value is a root of its own: a parameter, or the result of a
call.

The fix has two phases (the comment of `Generate`, generator.go:20-60).

1. **Reassignment.** A discarded chain statement on a root, such as
   `q.Where("a")`, is written `q = q.Where("a")` (`findReassignedChains`,
   reassign.go:140, `discardedChainToReassign`, reassign.go:216,
   `generateReassignmentEdit`, reassign.go:260). The uses of `q` after it
   read the result, a new root that the fix calls a virtual root
   (`simulateVirtualRoots`, virtual.go:39). `Prog.segOf` is the root that a
   use reads.
2. **Session.** A root that has a use that is not a reassignment and reaches a
   later use gets `.Session(&gorm.Session{})` where it is made, and every use
   of it reads the copy (`findRootsNeedingSession`, session.go:96, which asks
   `usesConflict`, use.go:89, and `rootSessionSites`, generator.go:336). The
   root is the original one, or a virtual one. A parameter has no call to
   append to, so the Session goes at the top of the body (`paramSessionSite`,
   param.go:177).

The fix is withheld for a parameter that has a discarded chain
(generator.go:263, `paramReassignmentsDropChanges`, param.go:125): the
reassignment reaches the caller only through a result, and the functions of the
family return no `*gorm.DB`.

What the port leaves out is what `Family` leaves out. Every guard of `Generate`
that the family cannot reach is not here: `changedElsewhere` (a hand-off, `go`,
`defer`, a struct that holds the root), `finisherErrorChanges` (the program
reads no `Error`), `SessionDropsState` (no `Attrs`, `Assign`, `InstanceSet`),
the merged roots (merge.go), and the loops (`usedAgainInLoop`, use.go:111).
`lean_fix_test.go` holds the fix to this port on generated programs.
-/

namespace GormReuse.Reuse
open GormReuse.Gorm

/-- `typeutil.finishers` (internal/typeutil/gorm.go:264-292): the methods that
run a query or end a transaction. A discarded call of one is not a chain that
changes its receiver, so the fix does not reassign it. -/
def finisherNames : List String :=
  ["Find", "First", "Last", "Take", "Count", "Pluck", "Scan", "Row", "Rows", "ScanRows",
   "Create", "Save", "Update", "Updates", "Delete", "Exec", "Transaction", "FirstOrCreate",
   "FirstOrInit", "CreateInBatches", "FindInBatches", "UpdateColumn", "UpdateColumns",
   "Commit", "Rollback", "SavePoint", "RollbackTo"]

def isFinisher (name : String) : Bool := finisherNames.contains name

/-- A text edit of the fix. -/
inductive Edit where
  /-- `q = ` before the statement of the call with this id (`generateReassignmentEdit`). -/
  | reassign (id : Nat)
  /-- `.Session(&gorm.Session{})` after the call with this id (`sessionEndAfterCall`,
  `sessionSite`). -/
  | sessionAfter (id : Nat)
  /-- `p = p.Session(&gorm.Session{})` before the first statement of the body, for
  the parameter `p` (`paramSessionSite`). -/
  | sessionTop (param : Val)
  deriving DecidableEq, Repr

/-- The calls of the function, with the instruction of each. -/
def Prog.calls (p : Prog) : List (Entry × Call) :=
  p.entries.filterMap fun e =>
    match e.op with
    | .call c => some (e, c)
    | _ => none

/-- The uses of a root, in source order. -/
def Prog.usesOf (p : Prog) (r : Val) : List (Entry × Call) :=
  p.calls.filter (·.2.recv == r)

/-- `r` is used twice on one path: the second use is after the first and
reachable from it. For a program of the family that is a `reuse` report on `r`
(`DetectViolations`: every use is a change of the root). -/
def Prog.reuses (p : Prog) (r : Val) : Bool :=
  let us := p.usesOf r
  us.any fun a => us.any fun b => a.1.pos < b.1.pos && reach a.1.asUse b.1.asUse

def Prog.isParam (p : Prog) (r : Val) : Bool := p.params.contains r

/-- `discardedChainToReassign` (reassign.go:216-254): the
statement is a discarded chain method. `discards` are the calls that are an
expression statement. -/
def Prog.reassignable (p : Prog) (c : Call) : Bool :=
  p.discards.contains c.id && !isFinisher c.name && c.cls == .branch

/-- The uses of `r` that the fix reassigns (`findReassignedChains`). -/
def Prog.reassigned (p : Prog) (r : Val) : List (Entry × Call) :=
  (p.usesOf r).filter fun u => p.reassignable u.2

/-- The root that a use of `r` at `pos` reads once the fix has reassigned: the
result of the last reassignment before it, or `r` (`simulateVirtualRoots`: each
use goes to the latest reassignment that dominates it, and a reassignment at the
top of the function dominates every later use). -/
def Prog.segOf (p : Prog) (r : Val) (pos : Nat) : Val :=
  match ((p.reassigned r).filter fun u => u.1.pos < pos).getLast? with
  | some u => u.2.dst
  | none => r

/-- The roots of the fix for `r`: `r`, and the result of each reassignment. -/
def Prog.keys (p : Prog) (r : Val) : List Val :=
  r :: (p.reassigned r).map (·.2.dst)

/-- The uses of the root `k` among the uses of `r`. -/
def Prog.segUses (p : Prog) (r k : Val) : List (Entry × Call) :=
  (p.usesOf r).filter fun u => p.segOf r u.1.pos == k

/-- `usesConflict` (use.go:89-101): a use that is not a reassignment reaches a
later use of the same root. -/
def Prog.conflict (p : Prog) (r k : Val) : Bool :=
  let us := p.segUses r k
  us.any fun a => !p.reassignable a.2 &&
    us.any fun b => a.1.pos < b.1.pos && reach a.1.asUse b.1.asUse

/-- The fix is withheld for a parameter with a discarded chain (generator.go:263,
`paramReassignmentsDropChanges`, param.go:125). -/
def Prog.withheld (p : Prog) (r : Val) : Bool :=
  p.isParam r && !(p.reassigned r).isEmpty

/-- `r` has a `reuse` report and the fix is offered for it. -/
def Prog.fixedRoot (p : Prog) (r : Val) : Bool :=
  p.reuses r && !p.withheld r

/-- The roots of `r` that get a Session (`findRootsNeedingSession`, session.go:96). -/
def Prog.sessionKeys (p : Prog) (r : Val) : List Val :=
  if p.fixedRoot r then (p.keys r).filter (p.conflict r) else []

/-- Every value of the program that can be a root: a parameter, and the result
of a call. -/
def Prog.roots (p : Prog) : List Val :=
  p.params ++ p.calls.map (·.2.dst)

/-- The values that get a Session. -/
def Prog.sessionVals (p : Prog) : List Val :=
  p.roots.flatMap p.sessionKeys

/-- The id of the call that makes `k`. -/
def Prog.defId (p : Prog) (k : Val) : Nat :=
  ((p.calls.find? fun u => u.2.dst == k).map (·.2.id)).getD 0

/-- The edits that the fix makes for the root `r` (`Generator.Generate`,
generator.go:162, `rootSessionSites`, generator.go:336, `sessionEndAfterCall`,
session.go:195). -/
def Prog.rootEdits (p : Prog) (r : Val) : List Edit :=
  if p.fixedRoot r then
    (p.reassigned r).map (fun u => Edit.reassign u.2.id)
      ++ (p.sessionKeys r).map fun k =>
        if p.isParam k then Edit.sessionTop k else Edit.sessionAfter (p.defId k)
  else []

/-- Every edit of the fix, as the driver applies them. -/
def Prog.fixEdits (p : Prog) : List Edit :=
  p.roots.flatMap p.rootEdits

/-! ### The fixed program -/

/-- A value that is above every value of the program. -/
def Prog.bound (p : Prog) : Nat :=
  (p.params ++ p.calls.flatMap fun u => [u.2.dst, u.2.recv]).sum + 1

/-- An id that is above every id of the program. -/
def Prog.idBound (p : Prog) : Nat :=
  (p.calls.map (·.2.id)).sum + 1

/-- The value that a use reads in the fixed program: the root that the fix gives
it (`segOf`), or its Session copy, which is made at `value + bound`. -/
def Prog.rename (p : Prog) (u : Entry × Call) : Val :=
  let r := u.2.recv
  if p.fixedRoot r then
    let k := p.segOf r u.1.pos
    if p.sessionVals.contains k then k + p.bound else k
  else r

/-- `v.Session(&gorm.Session{})`, in `v + bound`. -/
def Prog.sessionCall (p : Prog) (id v : Nat) : Call :=
  { id, dst := v + p.bound, recv := v, name := "Session", body := .sessionCall {},
    lit := some {} }

/-- The instruction of the original, with its operand renamed. A position `pos`
becomes `L + 2 * pos`, where `L` is the number of parameters, and the Session
that follows it `L + 2 * pos + 1`, so the order of the program is the order of
the fixed one, and the Sessions of the parameters (`fixTop`) come first. -/
def Prog.fixCall (p : Prog) (o : Entry) (c : Call) : Entry :=
  ⟨.call { c with recv := p.rename (o, c) }, o.blk, p.params.length + 2 * o.pos, o.path⟩

/-- The Session that follows the call that makes a value that needs one. -/
def Prog.fixAfter (p : Prog) (o : Entry) (c : Call) : Entry :=
  ⟨.call (p.sessionCall (c.id + p.idBound) c.dst), o.blk, p.params.length + 2 * o.pos + 1, o.path⟩

/-- The Session of a parameter, at the top of the body: the `i`th, in the entry
block. -/
def Prog.fixTop (p : Prog) (v i : Nat) : Entry :=
  ⟨.call (p.sessionCall (2 * p.idBound + v) v), 0, i, []⟩

def Prog.fixEntry (p : Prog) (e : Entry) : List Entry :=
  match e.op with
  | .call c => p.fixCall e c :: (if p.sessionVals.contains c.dst then [p.fixAfter e c] else [])
  | _ => [e]

/-- The Sessions at the top of the body, one for each parameter that needs one. -/
def Prog.topSessions (p : Prog) : List Entry :=
  p.params.zipIdx.filterMap fun (v, i) =>
    if p.sessionVals.contains v then some (p.fixTop v i) else none

/-- The instructions of the program with the fix applied. -/
def Prog.fixedEntries (p : Prog) : List Entry :=
  p.topSessions ++ p.entries.flatMap p.fixEntry

def Prog.fixedCtx (p : Prog) (g : Guards := Guards.all) : Ctx :=
  ⟨p.fixedEntries, p.params, !p.immutableParam, g⟩

/-- What the analyzer reports for the fixed program. -/
def Prog.fixedVerdict (p : Prog) (g : Guards := Guards.all) : List Report :=
  (p.fixedCtx g).analyze (fun _ => false)

end GormReuse.Reuse
