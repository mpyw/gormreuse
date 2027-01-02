import GormReuse.Gorm.Methods

/-!
# The program the analyzer sees

A Go function over `*gorm.DB` values, after go/ssa has built it, as far as
the analyzer's verdict depends on it. An SSA value is a number. The control
flow is `if` and `if/else` with no loop and no closure, so a program is a tree
and every path through it is a list of arms.

The shape of the SSA is a hypothesis of every theorem about it, as the
roadmap (#428) says: go/ssa builds the blocks of `if` in the order `layout`
gives, with the `Phi` of a variable at the join, and an `if` without an `else`
has the value from before it as the first edge. `lean_reuse_test.go`
renders generated programs as Go, and holds the analyzer to the verdict that
`Verdict.lean` computes from this shape.
-/

namespace GormReuse.Reuse
open GormReuse.Gorm

/-- An SSA value. -/
abbrev Val := Nat

/-- What the analyzer reads of a field of a `&gorm.Session{...}` literal
(`callsite.sessionFieldState`): a constant false, or an omitted field; a
constant true; or any other value. -/
inductive Fld where
  | f
  | t
  | unk
  deriving DecidableEq, Repr, Inhabited

/-- A `&gorm.Session{...}` literal that the analyzer can read
(`callsite.readSessionLiteral`). -/
structure Lit where
  newDB : Fld := .f
  initialized : Fld := .f
  context : Fld := .f
  prepareStmt : Fld := .f
  skipHooks : Fld := .f
  deriving DecidableEq, Repr

/-- `dst := recv.name(...)`, a call of a method of `*gorm.DB` with no
`*gorm.DB` argument. `body` is what gorm does for it (`Methods.lean`). `id`
names the statement in a report. `lit` is the config of a `Session` call, when
the analyzer can read it. -/
structure Call where
  id : Nat
  dst : Val
  recv : Val
  name : String
  body : Body
  lit : Option Lit := none
  deriving DecidableEq

/-- How a `*gorm.DB` is handed to code that the analyzer cannot see into: a
call of a function, a channel send, a call of an interface method. -/
inductive HandKind where
  | fn
  | send
  | iface
  deriving DecidableEq, Repr

/-- The code that gets the `*gorm.DB`. `body` is what it does to it, in
order. For a function (`kind = .fn`) it is the body, which the analyzer sees
and analyzes as a function of its own, with the parameter at `0` and each
call on it. `pure` and `immutableParam` are its directives. -/
structure Callee where
  id : Nat := 0
  kind : HandKind
  pure : Bool := false
  immutableParam : Bool := false
  body : List Call := []
  deriving DecidableEq

/-- An edge of a `Phi`: the value that comes in, and the arms that control
takes to come in that way, outermost first. The edges are in the order of the
predecessors of the block that holds the `Phi`, which go/ssa fixes. -/
abbrev Edge := Val × List (Nat × Bool)

/-- A statement. An `ite` has the `Phi`s of the join after it, as `(dst,
edges)`. The join is the block that follows the `if`. go/ssa takes the block
away when nothing follows the `if` in its arm (`jumpThreading`), and the join
of the `if` around it is then the join of both. Such an `if` has no `Phi` of
its own, and the `Phi`s of the outer one have an edge for each way in. -/
inductive Node where
  | call (c : Call)
  | hand (id : Nat) (src : Val) (callee : Callee)
  | ite (id : Nat) (thenB : List Node) (hasElse : Bool) (elseB : List Node)
      (phis : List (Val × List Edge))

/-- A function: the `*gorm.DB` parameters, and the body. Its parameters are
mutable roots unless `immutableParam` (`isMutableParam`). `discards` are the
calls that are an expression statement (`ast.ExprStmt`): their result is
assigned to no variable. SSA does not show that, and only the suggested fix
reads it (`Fix.lean`). -/
structure Prog where
  params : List Val
  body : List Node
  immutableParam : Bool := false
  discards : List Nat := []

/-- What an entry of the flat program does. -/
inductive Op where
  | call (c : Call)
  | hand (id : Nat) (src : Val) (callee : Callee)
  /-- The `Phi` that `ite` leaves: `dst` is the value of the edge that
  control comes in by. -/
  | phi (dst : Val) (ite : Nat) (edges : List Edge)
  deriving DecidableEq

/-- An instruction, with where go/ssa puts it: its block (`Block.Index`), its
position in the source (`Pos`), and the arms that it is in. -/
structure Entry where
  op : Op
  blk : Nat
  pos : Nat
  path : List (Nat × Bool)
  deriving DecidableEq

/-- The `*gorm.DB` that a use is of, and the id of the statement in a
report. -/
def Entry.operand : Entry → Option Val
  | ⟨.call c, _, _, _⟩ => some c.recv
  | ⟨.hand _ s _, _, _, _⟩ => some s
  | _ => none

def Entry.uid : Entry → Option Nat
  | ⟨.call c, _, _, _⟩ => some c.id
  | ⟨.hand id _ _, _, _, _⟩ => some id
  | _ => none

/-- The state of the layout: the next block, the next position, and the
entries so far, last first. -/
structure Lay where
  nblk : Nat
  pos : Nat
  acc : List Entry

def Lay.push (l : Lay) (op : Op) (blk : Nat) (path : List (Nat × Bool)) : Lay :=
  { l with pos := l.pos + 1, acc := ⟨op, blk, l.pos, path⟩ :: l.acc }

/-- The `Phi`s that an `ite` leaves, in block `d`. -/
def layPhis (d : Nat) (path : List (Nat × Bool)) (id : Nat) :
    List (Val × List Edge) → Lay → Lay
  | [], l => l
  | p :: ps, l => layPhis d path id ps (l.push (.phi p.1 id p.2) d path)

mutual
/-- One statement, in block `cur`, in the arms `path`. Returns the block that
the code after it is in. go/ssa (`builder.ifStmt`) makes `if.then`, then
`if.done`, then `if.else`, so the blocks of the arms and of what follows are
numbered in that order, and the code after the `if` is in `if.done`. -/
def layNode (cur : Nat) (path : List (Nat × Bool)) : Node → Lay → Nat × Lay
  | .call c, l => (cur, l.push (.call c) cur path)
  | .hand id s c, l => (cur, l.push (.hand id s c) cur path)
  | .ite id th hasElse el phis, l =>
    let t := l.nblk
    let d := l.nblk + 1
    let l1 : Lay := { l with nblk := l.nblk + (if hasElse then 3 else 2) }
    let r1 := layList t (path ++ [(id, true)]) th l1
    let r2 := if hasElse then layList (t + 2) (path ++ [(id, false)]) el r1.2 else r1
    (d, layPhis d path id phis r2.2)

def layList (cur : Nat) (path : List (Nat × Bool)) : List Node → Lay → Nat × Lay
  | [], l => (cur, l)
  | n :: ns, l =>
    let r := layNode cur path n l
    layList r.1 path ns r.2
end

/-- The instructions of the program, in source order. -/
def Prog.entries (p : Prog) : List Entry :=
  ((layList 0 [] p.body ⟨1, 0, []⟩).2.acc).reverse

end GormReuse.Reuse
