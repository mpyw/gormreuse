import GormReuse.Reuse.Prog

/-!
# The analyzer's verdict

A port of `internal/ssa/tracer` (which `*gorm.DB` value a use belongs to),
`internal/ssa/handler/call.go` (what each call records), and
`internal/ssa/pollution` (which records make a report), for the programs of
`Prog.lean`. Each definition names the Go function it ports.

The analyzer's table of methods is not read here. The class of a call comes
from `classOfName`, which `Methods.lean` derives from gorm's bodies, and
`TestGormLeanMethodClasses` holds the analyzer's table to it for every method.

What the port leaves out is what `Prog.lean` leaves out: loops, closures,
`go` and `defer`, and every value that is not a `*gorm.DB` held in a register.
-/

namespace GormReuse.Reuse
open GormReuse.Gorm

/-- What a report says. -/
inductive Kind where
  /-- "second branch from mutable root" (`Tracker.reuseMessage`). -/
  | reuse
  /-- "Session/Debug copy shares the Statement of a mutable root"
  (`Tracker.aliasMessage`). -/
  | alias
  /-- "mutable *gorm.DB passed to ..., which has a gormreuse:immutable-param
  directive" (`immutableParamContractMessage`). -/
  | contract
  /-- "pure function pollutes *gorm.DB argument" (`Validator.checkCallPollution`). -/
  | pure
  /-- "redundant gormreuse:immutable-param directive"
  (`reportRedundantImmutableParam`). -/
  | redundant
  deriving DecidableEq, Repr

/-- A report: its kind, the statement it is at, and for a reuse the root and
the earlier use that the analyzer found. The analyzer's own `Violation` has no
earlier use, since `checkViolationsBetween` only needs to find one. -/
structure Report where
  kind : Kind
  id : Nat
  root : Option Val := none
  src : Option Nat := none
  deriving DecidableEq, Repr

/-- The arms that two entries are in cannot both be taken. -/
def exclusive (p q : List (Nat × Bool)) : Bool :=
  p.any fun a => q.any fun b => a.1 == b.1 && a.2 != b.2

/-- A use of a root (`pollution.UsageInfo`): its block, its position, the
statement that it is at, and the arms around it. -/
structure Use where
  blk : Nat
  pos : Nat
  id : Nat
  path : List (Nat × Bool)

/-- `cfg.Analyzer.CanReach` between the blocks of two uses (`Tracker.reaches`
and `Tracker.isReachable`, for a program with no loop). A block reaches
itself. Another block is reached when it comes later and no `if` sends the two
down different arms. -/
def reach (a b : Use) : Bool :=
  a.blk == b.blk || (a.pos < b.pos && !exclusive a.path b.path)

/-- A list with each element once, in order of first appearance. -/
def dedup (xs : List Val) : List Val :=
  xs.foldl (fun acc x => if acc.contains x then acc else acc ++ [x]) []

def Call.cls (c : Call) : Class := (classOfName c.name).getD .branch

/-- `callsite.Site.SessionEffect`: whether the result shares the receiver's
Statement, and whether it is a `clone == 0` handle. -/
structure Effect where
  shares : Bool
  returnsMutable : Bool

def Call.effect (c : Call) : Effect :=
  match c.name with
  | "Debug" => ⟨true, false⟩
  | "WithContext" => ⟨c.lit.any (·.context == .f), false⟩
  | "Session" =>
    match c.lit with
    | none => ⟨true, true⟩
    | some l =>
      let isolated := l.context == .t || l.prepareStmt == .t || l.skipHooks == .t
        || l.newDB == .t
      ⟨!isolated && l.initialized != .t, l.initialized != .f⟩
  | _ => ⟨false, false⟩

/-- `RootTracer.isImmutableSource` for a gorm call, and `IsImmutableCall`: the
result of a `Session`, `WithContext`, `Debug`, `Begin` or `Open` that is not
`clone == 0`. -/
def Call.immutable (c : Call) : Bool :=
  c.cls == .immutableReturning && !c.effect.returnsMutable

/-- What the tracer needs of a function. -/
structure Ctx where
  entries : List Entry
  params : List Val
  /-- `isMutableParam` -/
  mutableParams : Bool

def Prog.ctx (p : Prog) : Ctx :=
  ⟨p.entries, p.params, !p.immutableParam⟩

def Entry.dst : Entry → Option Val
  | ⟨.call c, _, _, _⟩ => some c.dst
  | ⟨.phi d _ _, _, _, _⟩ => some d
  | _ => none

/-- The values of the edges of a `Phi`, in the order of the predecessors of
its block. -/
def Op.edges : Op → List Val
  | .phi _ _ es => es.map (·.1)
  | _ => []

def Ctx.defOf (x : Ctx) (v : Val) : Option Entry :=
  x.entries.find? fun e => e.dst == some v

/-- `RootTracer.FindMutableRoot` (`trace`, `traceCall`, `tracePhi`): a
parameter is its own root, a gorm call is its own root unless it returns an
immutable value, `Commit` and `Rollback` have their receiver's root, and a
`Phi` has the root of its first edge that has one. -/
def Ctx.rootOf (x : Ctx) : Nat → Val → Option Val
  | 0, _ => none
  | n + 1, v =>
    if x.params.contains v then (if x.mutableParams then some v else none)
    else match x.defOf v with
      | none => none
      | some e =>
        match e.op with
        | .call c =>
          match c.cls with
          | .stateOnlySelf => x.rootOf n c.recv
          | .immutableReturning => if c.effect.returnsMutable then some c.dst else none
          | .branch => some c.dst
          | _ => none
        | .phi .. => e.op.edges.findSome? (x.rootOf n)
        | .hand .. => none

/-- `RootTracer.FindAllMutableRoots` (`traceAll`): the same, but a `Phi` has the
roots of every edge, and a gorm call is a root even when it returns an
immutable value. -/
def Ctx.allRoots (x : Ctx) : Nat → Val → List Val
  | 0, _ => []
  | n + 1, v =>
    if x.params.contains v then (if x.mutableParams then [v] else [])
    else match x.defOf v with
      | none => []
      | some e =>
        match e.op with
        | .call c =>
          match c.cls with
          | .stateOnlySelf => x.allRoots n c.recv
          | _ => [c.dst]
        | .phi .. => dedup (e.op.edges.flatMap (x.allRoots n))
        | .hand .. => []

def Ctx.fuel (x : Ctx) : Nat := x.entries.length + 1

/-- `RootTracer.MutableRoots`: the root `FindMutableRoot` finds, then the
others of `FindAllMutableRoots`. -/
def Ctx.mutableRoots (x : Ctx) (v : Val) : List Val :=
  match x.rootOf x.fuel v with
  | none => []
  | some r => r :: (x.allRoots x.fuel v).filter (· != r)

/-- `RootTracer.aliasedRootsOf`. -/
def Ctx.aliasedRootsOf (x : Ctx) (v : Val) : List Val :=
  match x.mutableRoots v with
  | [] => []
  | r :: rs => r :: rs.filter fun r' =>
    match x.defOf r' with
    | some ⟨.call c, _, _, _⟩ => !c.immutable
    | _ => true

/-- The gorm call that defines `v`, and where. -/
def Ctx.callOf (x : Ctx) (v : Val) : Option (Call × Entry) :=
  match x.defOf v with
  | some e => match e.op with
    | .call c => some (c, e)
    | _ => none
  | none => none

/-- `RootTracer.collectAliasedRoots`: the roots whose Statement a value reads
through a `Session` or `Debug` copy that shares it, with the position of that
copy. `seen` is the copies the search has been through. -/
def Ctx.collectAlias (x : Ctx) : Nat → Val → Bool → List (Val × Nat) × List (Nat × Bool) →
    List (Val × Nat) × List (Nat × Bool)
  | 0, _, _, st => st
  | n + 1, v, copies, st =>
    (x.allRoots x.fuel v).foldl (fun st cand =>
      match x.callOf cand with
      | none => st
      | some (c, e) =>
        if st.2.contains (c.id, copies) then st
        else
          let st := (st.1, (c.id, copies) :: st.2)
          let isCopy := copies && c.cls == .immutableReturning && c.effect.shares
          let st := if isCopy then
              ((st.1 ++ (x.aliasedRootsOf c.recv).map fun r => (r, e.pos)), st.2)
            else st
          x.collectAlias n c.recv isCopy st) st

/-- `RootTracer.FindAliasedRoots`. -/
def Ctx.aliasedRoots (x : Ctx) (v : Val) : List (Val × Nat) :=
  (x.collectAlias x.fuel v true ([], [])).1

/-- The entries that use `v`: a chain call on it, and a `Phi` that merges
it. -/
def Ctx.users (x : Ctx) (v : Val) : List Entry :=
  x.entries.filter fun e =>
    match e.op with
    | .call c => c.recv == v
    | .phi .. => e.op.edges.contains v
    | .hand .. => false

/-- `handler.isAssignment`: the result of the call, followed through chained
gorm calls and `Phi`s, reaches a merge that can hold `root`. The Go code walks
with a visited set, which only prunes: this is whether such a merge is reached
at all. -/
def Ctx.assigns (x : Ctx) (root : Val) : Nat → Val → Bool
  | 0, _ => false
  | n + 1, v => (x.users v).any fun e =>
    match e.op with
    | .phi d .. => (x.allRoots x.fuel d).contains root || x.assigns root n d
    | .call c => x.assigns root n c.dst
    | .hand .. => false

def Ctx.isAssignment (x : Ctx) (c : Call) (root : Val) : Bool :=
  x.assigns root x.fuel c.dst

/-! ### The records of `pollution.Tracker`, and the reports -/

/-- What `Tracker` has recorded so far, in the order it recorded it, and the
violations found while recording. -/
structure Trk where
  /-- `pollutingUses` -/
  polluting : List (Val × Use) := []
  /-- `pureUses` -/
  reads : List (Val × Use) := []
  /-- `assignmentUses` -/
  assigned : List (Val × Use) := []
  /-- `mayUses` -/
  may : List (Val × Use) := []
  /-- `aliasUses`: the root, the position of the copy, the use. -/
  alias : List (Val × Nat × Use) := []
  /-- `violations`, as found by the handlers. -/
  found : List Report := []

def Trk.usesOf (t : Trk) (l : Trk → List (Val × Use)) (r : Val) : List Use :=
  ((l t).filter (·.1 == r)).map (·.2)

/-- `Tracker.IsPollutedAt`: a polluting use of `r` that reaches `u`. -/
def Trk.pollutedAt (t : Trk) (r : Val) (u : Use) : Option Use :=
  (t.usesOf (·.polluting) r).find? (reach · u)

/-- `siteUse.checkRoots`, for a plain call: the roots after the first, each
reported if an earlier use already changed it. -/
def Trk.checkRoots (t : Trk) (rest : List Val) (u : Use) : Trk :=
  rest.foldl (fun t r =>
    match t.pollutedAt r u with
    | some s => { t with found := t.found ++ [⟨.reuse, u.id, some r, some s.id⟩] }
    | none => t) t

/-- `siteUse.read`: a read of what `v` holds. A use of the first root, without
a change. -/
def Ctx.readUse (x : Ctx) (v : Val) (u : Use) (t : Trk) : Trk :=
  match x.mutableRoots v with
  | [] => t
  | r :: rest =>
    let t := t.checkRoots rest u
    { t with reads := t.reads ++ [(r, u)] }

/-- `siteUse.branch`: the first root gets the use, as an assignment when the
call's result reassigns the variable and as a change otherwise. The others get
a may branch (`definedBefore` holds with no loop), or nothing when the result
reassigns them. -/
def branchUse (roots : List Val) (u : Use) (assigns : Val → Bool)
    (t : Trk) : Trk :=
  match roots with
  | [] => t
  | r0 :: rest =>
    let t := t.checkRoots rest u
    let t := if assigns r0 then { t with assigned := t.assigned ++ [(r0, u)] }
      else { t with polluting := t.polluting ++ [(r0, u)] }
    rest.foldl (fun t r => if assigns r then t else { t with may := t.may ++ [(r, u)] }) t

/-- `recordCallAliasUses`. -/
def Ctx.recordAlias (x : Ctx) (v : Val) (u : Use) (t : Trk) : Trk :=
  { t with alias := t.alias ++ (x.aliasedRoots v).map fun (r, copyPos) => (r, copyPos, u) }

/-- `handleReceiver`, for a call of a method of `*gorm.DB`. -/
def Ctx.handleCall (x : Ctx) (c : Call) (e : Entry) (t : Trk) : Trk :=
  let u : Use := ⟨e.blk, e.pos, c.id, e.path⟩
  match c.cls with
  | .stateOnly | .stateOnlySelf => t
  | .immutableReturning | .read => x.readUse c.recv u (x.recordAlias c.recv u t)
  | .branch =>
    branchUse (x.mutableRoots c.recv) u (fun r => x.isAssignment c r)
      (x.recordAlias c.recv u t)

/-- The calls of a function body, as a `Prog` of its own: the parameter is
value `0`, and every call is on it or on what it returns. -/
def Callee.prog (c : Callee) : Prog :=
  { params := [0], body := c.body.map .call, immutableParam := c.immutableParam }

/-- The values of a function body that hold the parameter
(`Validator.trackDerivation`, `callResultDerived`): the parameter, and what a
call on one of them returns, unless it is a `Session`-like call that returns a
new handle. -/
def Callee.derived (c : Callee) : List Val :=
  c.body.foldl (fun d k =>
    if d.contains k.recv && (k.cls == .branch || k.cls == .stateOnlySelf) then k.dst :: d else d)
    [0]

/-- The calls that make a function impure (`Validator.checkCallPollution`): a
method that branches, on a value that holds the parameter. -/
def Callee.pollutions (c : Callee) : List Call :=
  let d := c.derived
  c.body.filter fun k => d.contains k.recv && k.cls == .branch

/-- A `//gormreuse:pure` function whose body does not pollute its parameter. -/
def Callee.valid (c : Callee) : Bool := c.pollutions.isEmpty

/-- `IsPureFunction`: a pure function is trusted when the validator did not
fail it. -/
def Callee.trusted (c : Callee) : Bool := c.pure && c.valid

/-- What `handleArgs` records after the alias use: for a function that is not
trusted, the `immutable-param` contract, and a polluting use. -/
def Ctx.handleHandRest (x : Ctx) (id : Nat) (src : Val) (c : Callee) (needs : Bool) (u : Use)
    (t : Trk) : Trk :=
  if c.trusted then t
  else match x.mutableRoots src with
    | [] => t
    | roots =>
      let t := if needs && (x.rootOf x.fuel src).isSome
        then { t with found := t.found ++ [⟨.contract, id, none, none⟩] } else t
      branchUse roots u (fun _ => false) t

/-- `handleArgs`, for the `*gorm.DB` argument of a call of a function that is
not a gorm method. `needs` is whether the function `needsImmutableParam`. A
channel send is not a call: it records no alias use. -/
def Ctx.handleHand (x : Ctx) (id : Nat) (src : Val) (c : Callee) (needs : Bool)
    (e : Entry) (t : Trk) : Trk :=
  let u : Use := ⟨e.blk, e.pos, id, e.path⟩
  x.handleHandRest id src c needs u (if c.kind == .send then t else x.recordAlias src u t)

/-- Whether `a` is handled no later than `b`: by block, then by position. -/
def Entry.before (a b : Entry) : Bool := a.blk < b.blk || (a.blk == b.blk && a.pos ≤ b.pos)

def insertEntry (a : Entry) : List Entry → List Entry
  | [] => [a]
  | b :: bs => if a.before b then a :: b :: bs else b :: insertEntry a bs

/-- The entries in the order the analyzer handles them: by block, then by
position (`processFunction` walks `fn.Blocks`, then each block's instructions).
An insertion sort, so that the kernel can run it. -/
def sortEntries (es : List Entry) : List Entry := es.foldr insertEntry []

/-- `DetectViolations`' `checkViolationsBetween`: each target that a source
before it reaches. -/
def checkBetween (targets sources : List Use) (root : Val) : List Report :=
  targets.filterMap fun t =>
    (sources.find? fun s => !(s.pos == t.pos && s.blk == t.blk) && s.pos < t.pos
      && reach s t).map fun s => ⟨.reuse, t.id, some root, some s.id⟩

def Trk.roots (t : Trk) : List Val :=
  dedup (t.polluting.map (·.1) ++ t.reads.map (·.1) ++ t.assigned.map (·.1)
    ++ t.may.map (·.1) ++ t.alias.map (·.1))

/-- `Tracker.DetectViolations`. -/
def Trk.detect (t : Trk) : List Report :=
  t.roots.flatMap fun r =>
    let pol := t.usesOf (·.polluting) r
    let reads := t.usesOf (·.reads) r
    let asg := t.usesOf (·.assigned) r
    let may := t.usesOf (·.may) r
    let changes := pol ++ asg
    checkBetween pol pol r ++ checkBetween reads pol r ++ checkBetween asg pol r
      ++ checkBetween (reads ++ pol ++ asg) may r ++ checkBetween may pol r
      ++ ((t.alias.filter (·.1 == r)).filterMap fun (_, copyPos, u) =>
        (changes.find? fun s => s.pos < u.pos && copyPos < s.pos && reach s u).map
          fun s => ⟨.alias, u.id, none, some s.id⟩)

/-- The use that an instruction makes of its operand (`handleCall`,
`handleHand`). -/
def Entry.asUse (e : Entry) : Use := ⟨e.blk, e.pos, e.uid.getD 0, e.path⟩

/-- The roots that a use of a value has (`siteUse.recordValue`), each with
whether the use branches it. A call that reassigns the variable, and a read, do
not. -/
def Ctx.valueRoots (x : Ctx) (e : Entry) : List (Val × Bool) :=
  match e.op with
  | .call c =>
    match c.cls with
    | .stateOnly | .stateOnlySelf => []
    | .immutableReturning | .read => (x.aliasedRootsOf c.recv).map (·, false)
    | .branch => (x.aliasedRootsOf c.recv).map fun r => (r, !x.isAssignment c r)
  | .hand _ src c => if c.trusted then [] else (x.aliasedRootsOf src).map (·, true)
  | .phi .. => []

/-- `Tracker.followCarried`, for a program with no loop, variable or closure:
whether `t` reads the value that `v` has at position `pos` in the arms `path`.
The value goes into a `Phi` by an edge whose arms control can still take. -/
def Ctx.carries (x : Ctx) (t : Entry) : Nat → Nat → List (Nat × Bool) → Val → Bool
  | 0, _, _, _ => false
  | n + 1, pos, path, v =>
    (t.operand == some v && pos < t.pos && !exclusive path t.path)
      || x.entries.any fun e =>
        match e.op with
        | .phi d _ es => pos < e.pos && es.any (fun u => u.1 == v && !exclusive path u.2)
            && x.carries t n e.pos e.path d
        | _ => false

/-- The uses that read a value which an earlier use branched, for a root that
both have (`Tracker.detectCarried`). -/
def Ctx.checkCarried (x : Ctx) (us : List (Entry × List (Val × Bool))) (r : Val) : List Report :=
  us.filterMap fun t =>
    if t.2.any (·.1 == r) then
      (us.find? fun s => s.2.contains (r, true) && s.1.pos < t.1.pos && reach s.1.asUse t.1.asUse
        && s.1.operand.any (x.carries t.1 x.fuel s.1.pos s.1.path)).map
          fun s => ⟨.reuse, t.1.uid.getD 0, some r, s.1.uid⟩
    else none

/-- `Tracker.detectCarried`. -/
def Ctx.carried (x : Ctx) : List Report :=
  let us := (sortEntries x.entries).map fun e => (e, x.valueRoots e)
  (dedup (us.flatMap fun u => (u.2.filter (·.2)).map (·.1))).flatMap (x.checkCarried us)

/-- Handles every entry of a function, in order. -/
def Ctx.record (x : Ctx) (needs : Callee → Bool) : Trk :=
  (sortEntries x.entries).foldl (fun t e =>
    match e.op with
    | .call c => x.handleCall c e t
    | .hand id src c => x.handleHand id src c (needs c) e t
    | .phi .. => t) {}

/-- `Analyzer.Analyze` for one function: the violations the handlers found,
then those that `DetectViolations` finds, last those of `detectCarried`. Two of a kind at one statement are
one report (`reportKey`). -/
def Ctx.analyze (x : Ctx) (needs : Callee → Bool) : List Report :=
  let t := x.record needs
  let all := t.found ++ t.detect ++ x.carried
  all.foldl (fun acc r =>
    if acc.any (fun r' => r'.kind == r.kind && r'.id == r.id) then acc else acc ++ [r]) []

def Prog.analyze (p : Prog) (needs : Callee → Bool) : List Report :=
  p.ctx.analyze needs

/-- `computeNeedsImmutableParam`: an `immutable-param` function that, with its
parameter taken as mutable, reuses it. A trusted pure function is excluded. -/
def Callee.needs (c : Callee) : Bool :=
  c.immutableParam && !c.trusted &&
    ({ c.prog with immutableParam := false }.analyze (fun _ => false)).any fun r =>
      r.kind == Kind.reuse && r.root == some 0

/-- `reportRedundantImmutableParam`: the directive suppresses nothing. -/
def Callee.redundant (c : Callee) : Bool :=
  c.immutableParam && !c.pure && !c.needs

/-- What the analyzer says of a function that is not a gorm method, besides
its body: it is impure (`Validator.checkCallPollution`), or its directive is
redundant. -/
def Callee.reports (c : Callee) : List Report :=
  (if c.pure then c.pollutions.map fun k => ⟨.pure, k.id, none, none⟩ else [])
    ++ (if c.redundant then [⟨.redundant, c.id, none, none⟩] else [])

/-- The functions that the body calls and the analyzer sees into. -/
def Prog.callees (p : Prog) : List Callee :=
  p.entries.filterMap fun e =>
    match e.op with
    | .hand _ _ c => if c.kind == .fn then some c else none
    | _ => none

/-- Everything the analyzer reports for a program: the function, and each
function it calls. -/
def Prog.verdict (p : Prog) : List Report :=
  p.analyze (Callee.needs) ++
    p.callees.flatMap fun c => c.prog.analyze (fun _ => false) ++ c.reports

end GormReuse.Reuse
