import GormReuse.Reuse.Sound

/-!
# The suggested fix

A port of `internal/fix` (`Generator.Generate`, generator.go:162, and what it
calls) for the programs of `Prog.Family`. Such a program calls chain methods
and finishers on `*gorm.DB` values, in sequence and in `if`s, with no hand-off.
A variable that an arm writes is merged after the `if` by a `Phi`. A root is
the result of a call or a parameter, and a root that a `Phi` merges is a
*merged root* (`Prog.phiEdgeVals`).

The fix has two phases (the package comment of `internal/fix`,
generator.go:1-35).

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
(generator.go:263, `paramReassignmentsDropChanges`, param.go:125). The
reassignment reaches the caller only through a result, and the functions of the
family return no `*gorm.DB`.

The port has no rule for a merged root. `Generate` gives the other edges of a
`Phi` a Session too (`mergedEdges`, merge.go:30, `phiMergedEdges`, merge.go:244,
`mergingPhis`, merge.go:195), and the port does not, so `fixedRoot` leaves a
merged root alone and `fix_removes` says what such a root may keep. One pass is
not always enough for it, because the tracer takes the root of a `Phi` from its
first edge: `merge_fix_needs_second_pass` (FixMerge.lean, #435).

Every guard of `Generate` that the family cannot reach is not here. These are
`changedElsewhere` (a hand-off, `go`, `defer`, a struct that holds the root),
`finisherErrorChanges` (the program reads no `Error`), `SessionDropsState` (no
`Attrs`, `Assign`, `InstanceSet`), `mergedDropsState` (merge.go:87),
`mergedDiscardedChains` (merge.go:107; the family discards a chain only on a
variable that no `Phi` merges, `discard_merge`), `mergedParamFixes`
(merge.go:66), and the loops (`usedAgainInLoop`, use.go:111). A program of the
model has no variables, so it cannot write the variable of a parameter
(`paramOfVar`, param.go:137: #373), which the fix withholds for a root that is
a call result. The generator of `lean_fix_test.go` writes no such variable.
`lean_fix_test.go` and `lean_fix_merge_test.go` hold the fix to this port on
generated programs.

The fixed program (`fixedEntries`) is the `Session`s of the parameters, then each
instruction of the original with the operand it reads, and the `Session` of the
value it makes right after it, if that value gets one. Each position `pos`
becomes `slot pos`, and the `Session` after it is at the odd position that
follows, so the order of the original is the order of the fixed program.
-/

namespace GormReuse.Reuse
open GormReuse.Gorm

/-- `typeutil.finishers` (internal/typeutil/gorm.go:264-292) are the methods
that run a query or end a transaction. A discarded call of one is not a chain
that changes its receiver, so the fix does not reassign it. -/
def finisherNames : List String :=
  ["Find", "First", "Last", "Take", "Count", "Pluck", "Scan", "Row", "Rows", "ScanRows",
   "Create", "Save", "Update", "Updates", "Delete", "Exec", "Transaction", "FirstOrCreate",
   "FirstOrInit", "CreateInBatches", "FindInBatches", "UpdateColumn", "UpdateColumns",
   "Commit", "Rollback", "SavePoint", "RollbackTo"]

def isFinisher (name : String) : Bool := finisherNames.contains name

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

def Prog.calls (p : Prog) : List (Entry × Call) :=
  p.entries.filterMap fun e =>
    match e.op with
    | .call c => some (e, c)
    | _ => none

def Prog.usesOf (p : Prog) (r : Val) : List (Entry × Call) :=
  p.calls.filter (·.2.recv == r)

/-- `r` is used twice on one path. The second use is after the first and
reachable from it. For a program of the family, that is a `reuse` report on `r`
(`DetectViolations`), because every use is a change of the root. -/
def Prog.reuses (p : Prog) (r : Val) : Bool :=
  let us := p.usesOf r
  us.any fun a => us.any fun b => a.1.pos < b.1.pos && reach a.1.asUse b.1.asUse

def Prog.isParam (p : Prog) (r : Val) : Bool := p.params.contains r

/-- The statement is a discarded chain method (`discardedChainToReassign`,
reassign.go:216-254). -/
def Prog.reassignable (p : Prog) (c : Call) : Bool :=
  p.discards.contains c.id && !isFinisher c.name && c.cls == .branch

/-- The uses of `r` that the fix reassigns (`findReassignedChains`). -/
def Prog.reassigned (p : Prog) (r : Val) : List (Entry × Call) :=
  (p.usesOf r).filter fun u => p.reassignable u.2

/-- The root that a use of `r` at `pos` reads once the fix has reassigned. It is
the result of the last reassignment before it, or `r`. `simulateVirtualRoots`
gives each use the latest reassignment that dominates it, and a reassignment at
the top of the function dominates every later use. -/
def Prog.segOf (p : Prog) (r : Val) (pos : Nat) : Val :=
  match ((p.reassigned r).filter fun u => u.1.pos < pos).getLast? with
  | some u => u.2.dst
  | none => r

def Prog.keys (p : Prog) (r : Val) : List Val :=
  r :: (p.reassigned r).map (·.2.dst)

def Prog.segUses (p : Prog) (r k : Val) : List (Entry × Call) :=
  (p.usesOf r).filter fun u => p.segOf r u.1.pos == k

/-- A use that is not a reassignment reaches a later use of the same root
(`usesConflict`, use.go:89-101). -/
def Prog.conflict (p : Prog) (r k : Val) : Bool :=
  let us := p.segUses r k
  us.any fun a => !p.reassignable a.2 &&
    us.any fun b => a.1.pos < b.1.pos && reach a.1.asUse b.1.asUse

/-- The fix is withheld for a parameter with a discarded chain (generator.go:263,
`paramReassignmentsDropChanges`, param.go:125). -/
def Prog.withheld (p : Prog) (r : Val) : Bool :=
  p.isParam r && !(p.reassigned r).isEmpty

def Prog.roots (p : Prog) : List Val :=
  p.params ++ p.calls.map (·.2.dst)

/-- The values that a `Phi` merges, which are its edges. The merge rules of
`internal/fix` (merge.go) are for a root that a `Phi` takes. The port has none
of them, so it leaves such a value as it is (`Prog.fixedRoot`). -/
def Prog.phiEdgeVals (p : Prog) : List Val :=
  p.entries.flatMap fun e => e.op.edges

/-- The values that a `Phi` makes or merges. -/
def Prog.phiVals (p : Prog) : List Val :=
  p.entries.flatMap fun e =>
    match e.op with
    | .phi d _ es => d :: es.map (·.1)
    | _ => []

/-- A root that the fix is offered for: a parameter or the result of a call
that the original reuses, which is not withheld, and no `Phi` merges. -/
def Prog.fixedRoot (p : Prog) (r : Val) : Bool :=
  p.roots.contains r && p.reuses r && !p.withheld r && !p.phiEdgeVals.contains r

/-- The roots of `r` that get a Session (`findRootsNeedingSession`, session.go:96). -/
def Prog.sessionKeys (p : Prog) (r : Val) : List Val :=
  if p.fixedRoot r then (p.keys r).filter (p.conflict r) else []

def Prog.sessionVals (p : Prog) : List Val :=
  p.roots.flatMap p.sessionKeys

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

def Prog.fixEdits (p : Prog) : List Edit :=
  p.roots.flatMap p.rootEdits

def Prog.bound (p : Prog) : Nat :=
  (p.params ++ p.calls.flatMap (fun u => [u.2.dst, u.2.recv]) ++ p.phiVals).sum + 1

def Prog.idBound (p : Prog) : Nat :=
  (p.calls.map (·.2.id)).sum + 1

def Prog.rename (p : Prog) (u : Entry × Call) : Val :=
  let r := u.2.recv
  if p.fixedRoot r then
    let k := p.segOf r u.1.pos
    if p.sessionVals.contains k then k + p.bound else k
  else r

def Prog.sessionCall (p : Prog) (id v : Nat) : Call :=
  { id, dst := v + p.bound, recv := v, name := "Session", body := .sessionCall {},
    lit := some {} }

def Prog.slot (p : Prog) (pos : Nat) : Nat :=
  p.params.length + 2 * pos

def Prog.fixCall (p : Prog) (o : Entry) (c : Call) : Entry :=
  ⟨.call { c with recv := p.rename (o, c) }, o.blk, p.slot o.pos, o.path⟩

def Prog.fixAfter (p : Prog) (o : Entry) (c : Call) : Entry :=
  ⟨.call (p.sessionCall (c.id + p.idBound) c.dst), o.blk, p.slot o.pos + 1, o.path⟩

def Prog.fixTop (p : Prog) (v i : Nat) : Entry :=
  ⟨.call (p.sessionCall (2 * p.idBound + v) v), 0, i, []⟩

def Prog.fixEntry (p : Prog) (e : Entry) : List Entry :=
  match e.op with
  | .call c => p.fixCall e c :: (if p.sessionVals.contains c.dst then [p.fixAfter e c] else [])
  | _ => [e]

def Prog.topSessions (p : Prog) : List Entry :=
  p.params.zipIdx.filterMap fun (v, i) =>
    if p.sessionVals.contains v then some (p.fixTop v i) else none

def Prog.fixedEntries (p : Prog) : List Entry :=
  p.topSessions ++ p.entries.flatMap p.fixEntry

def Prog.fixedCtx (p : Prog) (g : Guards := Guards.all) : Ctx :=
  ⟨p.fixedEntries, p.params, !p.immutableParam, g⟩

def Prog.fixedVerdict (p : Prog) (g : Guards := Guards.all) : List Report :=
  (p.fixedCtx g).analyze (fun _ => false)

end GormReuse.Reuse
