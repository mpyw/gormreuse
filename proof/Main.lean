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
  `{"kind":K,"id":N}`. `"guards"` may name rules to leave out, as the
  counterexamples of `GormReuse/Reuse/Guards.lean` do.
* `{"fn":"check","prog":P}` answers what the theorems of
  `GormReuse/Reuse/Sound.lean` need of P: `{"wf":B,"cover":B,"reuse":N,"certified":N}`
  (`Prog.check` in `GormReuse/Reuse/Wire.lean`).
* `{"fn":"fix","prog":P}` answers the suggested fix of P: its edits, the reports
  of the analyzer on the fixed program, and the counts that the test holds
  (`Prog.fix` in `GormReuse/Reuse/Wire.lean`).
* `{"fn":"isMergeProg","which":K,"prog":P}` answers whether P has the entries of
  the K-th program of `GormReuse/Reuse/FixMerge.lean`, so that the test holds
  the programs of that theorem to the analyzer.
* `{"fn":"method","name":N}` answers what the port knows of the method N: its
  `file` and `line` in gorm, its class, and whether it returns a `*gorm.DB`.
  A name the port lacks is `{"found":false}`.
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

def call (j : Json) : Except String Json := do
  match (← j.getObjValAs? String "fn") with
  | "names" => return Json.arr (methods.map fun m => Json.str m.name).toArray
  | "finisher" => return Json.bool (isFinisher (← j.getObjValAs? String "name"))
  | "fix" =>
    let p ← Prog.ofJson (← j.getObjVal? "prog")
    return p.fix
  | "isMergeProg" =>
    let p ← Prog.ofJson (← j.getObjVal? "prog")
    return Json.bool (p.isMergeProg (← j.getObjValAs? Nat "which"))
  | "method" =>
    match Method.find? (← j.getObjValAs? String "name") with
    | some m => return describe m
    | none => return Json.mkObj [("found", false)]
  | "verdict" =>
    let p ← Prog.ofJson (← j.getObjVal? "prog")
    let g := match j.getObjVal? "guards" with
      | .ok gj => Guards.ofJson gj
      | .error _ => Guards.all
    return Json.arr (p.verdictWith g |>.map Report.toJson).toArray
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
