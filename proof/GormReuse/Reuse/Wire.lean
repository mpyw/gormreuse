import Lean.Data.Json
import GormReuse.Reuse.FixSame

/-!
# The programs and verdicts as JSON

What `Main.lean` reads and writes, and what `lean_reuse_test.go`
sends. The shape of a program:

```
{"params":[0],"immutableParam":false,"body":[NODE,...]}
NODE = {"t":"call","id":1,"dst":2,"recv":0,"name":"Where","lit":LIT?,"discard":false?}
     | {"t":"hand","id":2,"src":2,"callee":CALLEE}
     | {"t":"ite","id":3,"then":[NODE,...],"else":[NODE,...]?,"phis":[[dst,EDGES],...]}
EDGES = [[value,[[ite,taken],...]],...]   in the order of the predecessors
LIT = {"newDB":F?,"initialized":F?,"context":F?,"prepareStmt":F?,"skipHooks":F?}   F = "f" | "t" | "unk"
CALLEE = {"id":4,"kind":"fn"|"send"|"iface","pure":false,"immutableParam":false,"body":[CALL,...]}
```

A verdict is a list of `{"kind":K,"id":N}`, `K` one of `reuse`, `alias`,
`contract`, `pure`, `redundant`.
-/

namespace GormReuse.Reuse
open Lean (Json)
open GormReuse.Gorm

private def field (j : Json) (k : String) : Except String Json := j.getObjVal? k

private def optField (j : Json) (k : String) : Option Json :=
  match j.getObjVal? k with
  | .ok v => some v
  | .error _ => none

def Fld.ofString : String → Except String Fld
  | "f" => pure .f
  | "t" => pure .t
  | "unk" => pure .unk
  | s => throw s!"bad field state {s}"

private def fld (j : Json) (k : String) : Except String Fld :=
  match optField j k with
  | none => pure .f
  | some v => do Fld.ofString (← v.getStr?)

def Lit.ofJson (j : Json) : Except String Lit := do
  return { newDB := ← fld j "newDB", initialized := ← fld j "initialized",
           context := ← fld j "context", prepareStmt := ← fld j "prepareStmt",
           skipHooks := ← fld j "skipHooks" }

/-- The body that gorm runs for the method `name`, with the one clause it
writes named `id`. The first body of the method: the verdict reads the class of
the name, not the body. -/
def bodyFor (name : String) (id : Nat) : Body :=
  match (Method.find? name).bind (·.bodies.head?) with
  | some (.chainCall _ ret) => .chainCall id ret
  | some (.writeInPlace _) => .writeInPlace id
  | some b => b
  | none => .stateRead

def Call.ofJson (j : Json) : Except String Call := do
  let id ← j.getObjValAs? Nat "id"
  let name ← j.getObjValAs? String "name"
  let lit ← match optField j "lit" with
    | none => pure none
    | some l => do pure (some (← Lit.ofJson l))
  return { id, dst := ← j.getObjValAs? Nat "dst", recv := ← j.getObjValAs? Nat "recv",
           name, body := bodyFor name id, lit }

def HandKind.ofString : String → Except String HandKind
  | "fn" => pure .fn
  | "send" => pure .send
  | "iface" => pure .iface
  | s => throw s!"bad hand kind {s}"

private def optBool (j : Json) (k : String) : Bool :=
  match optField j k with
  | some (.bool b) => b
  | _ => false

def Callee.ofJson (j : Json) : Except String Callee := do
  let body ← match optField j "body" with
    | none => Pure.pure []
    | some b => do (← b.getArr?).toList.mapM Call.ofJson
  return { id := (← j.getObjValAs? Nat "id"), kind := ← HandKind.ofString (← j.getObjValAs? String "kind"),
           pure := optBool j "pure", immutableParam := optBool j "immutableParam", body }

private def step (j : Json) : Except String (Nat × Bool) := do
  match (← j.getArr?).toList with
  | [a, b] => return (← a.getNat?, ← b.getBool?)
  | _ => throw "an arm is [ite, taken]"

private def edge (j : Json) : Except String Edge := do
  match (← j.getArr?).toList with
  | [v, p] => return (← v.getNat?, ← (← p.getArr?).toList.mapM step)
  | _ => throw "an edge is [value, arms]"

private def phi (j : Json) : Except String (Val × List Edge) := do
  match (← j.getArr?).toList with
  | [d, es] => return (← d.getNat?, ← (← es.getArr?).toList.mapM edge)
  | _ => throw "a phi is [dst, edges]"

partial def Node.ofJson (j : Json) : Except String Node := do
  match (← j.getObjValAs? String "t") with
  | "call" => return .call (← Call.ofJson j)
  | "hand" =>
    return .hand (← j.getObjValAs? Nat "id") (← j.getObjValAs? Nat "src")
      (← Callee.ofJson (← field j "callee"))
  | "ite" =>
    let th ← (← (← field j "then").getArr?).toList.mapM Node.ofJson
    let (hasElse, el) ← match optField j "else" with
      | none => pure (false, [])
      | some e => do pure (true, ← (← e.getArr?).toList.mapM Node.ofJson)
    let phis ← (← (← field j "phis").getArr?).toList.mapM phi
    return .ite (← j.getObjValAs? Nat "id") th hasElse el phis
  | other => throw s!"unknown node {other}"

/-- The ids of the calls that are an expression statement (`"discard":true`),
in the nodes of a body, and the arms of its `if`s. -/
partial def discardIds (nodes : Array Json) : List Nat :=
  nodes.toList.flatMap fun n =>
    match n.getObjVal? "t" with
    | .ok (.str "call") =>
      match n.getObjValAs? Nat "id", optField n "discard" with
      | .ok id, some (.bool true) => [id]
      | _, _ => []
    | .ok (.str "ite") =>
      let arm (k : String) := match optField n k with
        | some a => (match a.getArr? with | .ok xs => discardIds xs | .error _ => [])
        | none => []
      arm "then" ++ arm "else"
    | _ => []

def Prog.ofJson (j : Json) : Except String Prog := do
  let body ← (← field j "body").getArr?
  return { params := ← (← (← field j "params").getArr?).toList.mapM Json.getNat?,
           body := ← body.toList.mapM Node.ofJson,
           immutableParam := optBool j "immutableParam",
           discards := discardIds body }

def Kind.name : Kind → String
  | .reuse => "reuse"
  | .alias => "alias"
  | .contract => "contract"
  | .pure => "pure"
  | .redundant => "redundant"

def Report.toJson (r : Report) : Json :=
  Json.mkObj [("kind", r.kind.name), ("id", r.id)]

def Guards.ofJson (j : Json) : Guards :=
  { purity := !(optField j "noPurity").isSome, pollution := !(optField j "noPollution").isSome,
    contract := !(optField j "noContract").isSome, alias := !(optField j "noAlias").isSome }

/-- What the theorems need of a program, as the test checks it: the shape
(`wf`, `WellFormed`), that every join is reached by one of its edges (`cover`,
`PhiCovers`), and for the reports of `reuse` kind, how many of them the
hypotheses of `reuse_real_checked` hold for (`certified`). The function and
each function it calls are checked. -/
def Prog.check (p : Prog) : Json :=
  let progs : List (Prog × (Callee → Bool)) :=
    (p, Callee.needs Guards.all) :: p.callees.map fun c => (c.prog, fun _ => false)
  let reuse := progs.flatMap fun (q, needs) =>
    ((q.analyze Guards.all needs).filter fun r => r.kind == Kind.reuse).map
      fun r => q.certifies Guards.all r
  Json.mkObj [("wf", Json.bool (progs.all (·.1.wf))), ("cover", Json.bool (progs.all (·.1.coverB))),
    ("reuse", reuse.length), ("certified", (reuse.filter id).length)]

def Edit.toJson : Edit → Json
  | .reassign id => Json.mkObj [("kind", "reassign"), ("id", id)]
  | .sessionAfter id => Json.mkObj [("kind", "sessionAfter"), ("id", id)]
  | .sessionTop v => Json.mkObj [("kind", "sessionTop"), ("param", v)]

/-- The fix of a program: its edits, and what the analyzer reports for the
program once they are made. `family` is whether the theorems about the fix are
about the program (`Prog.family_sound`). `paths` is how many paths the program
has, `readOnce` how many read each value once (`Prog.fix_same_sql` is about
them), and `touched` how many of those run a call that the fix gave a
`Session`, or reads one. -/
def Prog.fix (p : Prog) : Json :=
  let paths := assignments p.iteIds
  let once := paths.filter p.readsOnceB
  Json.mkObj [("family", p.family), ("edits", Json.arr (p.fixEdits.map Edit.toJson).toArray),
    ("verdict", Json.arr (p.fixedVerdict.map Report.toJson).toArray),
    ("paths", paths.length), ("readOnce", once.length),
    ("touched", (once.filter p.touched).length)]

end GormReuse.Reuse
