import Lean.Data.Json
import GormReuse

/-!
The model as a program, for the differential tests in
`internal/typeutil/gorm_lean_test.go` and `lean_reuse_test.go`. Each line on stdin is a JSON object naming a
function and its arguments. Each line on stdout is that function's result, as
JSON.

* `{"fn":"names"}` answers every method name the port has.
* `{"fn":"verdict","prog":P}` answers what the analyzer reports for the program
  P (`GormReuse/Reuse/Wire.lean` has the shape of one): a list of
  `{"kind":K,"id":N}`.
* `{"fn":"check","prog":P}` answers what the theorems of
  `GormReuse/Reuse/Sound.lean` need of P: `{"wf":B,"cover":B,"reuse":N,"certified":N}`
  (`Prog.check` in `GormReuse/Reuse/Wire.lean`).
* `{"fn":"fix","prog":P}` answers the suggested fix of P: its edits, the reports
  of the analyzer on the fixed program, and the counts that the test holds
  (`Prog.fix` in `GormReuse/Reuse/Wire.lean`).
* `{"fn":"method","name":N}` answers what the port knows of the method N: its
  `file` and `line` in gorm, its class, and whether it returns a `*gorm.DB`.
  A name the port lacks is `{"found":false}`.
* `{"fn":"run","registers":N,"steps":[{"dst":D,"src":S,"name":M,"body":B,"id":I},...]}`
  runs the steps on the port (`GormReuse/Gorm/Runtime.lean`), from N registers
  that hold what `gorm.Open` returned. B is the index of the body of the method
  M, and I the clause it writes. It answers the registers after each step:
  `{"db":R,"stmt":R,"clauses":[I,...],"err":B,"tx":B}`, where `db` and `stmt` are
  the first register that holds the same `*gorm.DB`, and that reaches the same
  Statement. `e2e/internal/runtime_lean_test.go` holds it to gorm.
-/

open Lean (Json)
open GormReuse.Gorm
open GormReuse.Reuse

def className : Class → String
  | .immutableReturning => "immutableReturning"
  | .read => "read"
  | .stateOnly => "stateOnly"
  | .stateOnlySelf => "stateOnlySelf"
  | .branch => "branch"

def describe (m : Method) : Json :=
  Json.mkObj [
    ("found", true),
    ("name", m.name),
    ("file", m.file),
    ("line", m.line),
    ("class", className (classify m.bodies)),
    ("returnsInstance", returnsInstance m.bodies)]

def Step.ofJson (j : Json) : Except String Step := do
  let name ← j.getObjValAs? String "name"
  let some m := Method.find? name | throw s!"unknown method {name}"
  let some b := m.bodies[← j.getObjValAs? Nat "body"]? | throw s!"{name} has no such body"
  let id ← j.getObjValAs? Nat "id"
  let body := match b with
    | .chainCall _ ret => .chainCall id ret
    | .writeInPlace _ => .writeInPlace id
    | b => b
  return { dst := ← j.getObjValAs? Nat "dst", src := ← j.getObjValAs? Nat "src", body }

def registers (n : Nat) (s : State) : Json :=
  let first (key : Nat → Nat) (r : Nat) := ((List.range n).find? (key · == key r)).getD r
  let stmt (r : Nat) := (s.heap.dbs (s.env r)).stmt
  Json.arr ((List.range n).map fun r =>
    Json.mkObj [("db", first s.env r), ("stmt", first stmt r),
      ("clauses", Json.arr ((s.clauses r).map fun (c : Nat) => Json.num c).toArray),
      ("err", (s.heap.dbs (s.env r)).err),
      ("tx", Json.bool ((s.heap.stmts (stmt r)).conn == .tx))]).toArray

def call (j : Json) : Except String Json := do
  match (← j.getObjValAs? String "fn") with
  | "names" => return Json.arr (methods.map fun m => Json.str m.name).toArray
  | "finisher" => return Json.bool (isFinisher (← j.getObjValAs? String "name"))
  | "fix" =>
    let p ← Prog.ofJson (← j.getObjVal? "prog")
    return p.fix
  | "method" =>
    match Method.find? (← j.getObjValAs? String "name") with
    | some m => return describe m
    | none => return Json.mkObj [("found", false)]
  | "verdict" =>
    let p ← Prog.ofJson (← j.getObjVal? "prog")
    return Json.arr (p.verdict.map Report.toJson).toArray
  | "run" =>
    let n ← j.getObjValAs? Nat "registers"
    let steps ← (← (← j.getObjVal? "steps").getArr?).toList.mapM Step.ofJson
    let (_, out) := steps.foldl (fun (s, out) st =>
      let s := Step.exec s st
      (s, out.push (registers n s))) (State.start, #[])
    return Json.arr out
  | "check" =>
    let p ← Prog.ofJson (← j.getObjVal? "prog")
    return p.check
  | other => throw s!"unknown fn {other}"

partial def loop (stdin : IO.FS.Stream) (stdout : IO.FS.Stream) : IO Unit := do
  let line ← stdin.getLine
  if line.isEmpty then return
  let out := match Json.parse line >>= call with
    | .ok v => v.compress
    | .error e => (Json.mkObj [("error", e)]).compress
  stdout.putStrLn out
  stdout.flush
  loop stdin stdout

def main : IO Unit := do
  loop (← IO.getStdin) (← IO.getStdout)
