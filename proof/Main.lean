import Lean.Data.Json
import GormReuse

/-!
The model as a program, for the differential test in
`internal/typeutil/lean_test.go`. Each line on stdin is a JSON object naming a
function and its arguments. Each line on stdout is that function's result, as
JSON.

* `{"fn":"names"}` answers every method name the port has.
* `{"fn":"method","name":N}` answers what the port knows of the method N: its
  `file` and `line` in gorm, its class, and whether it returns a `*gorm.DB`.
  A name the port lacks is `{"found":false}`.
-/

open Lean (Json)
open GormReuse.Gorm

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
  | "method" =>
    match Method.find? (← j.getObjValAs? String "name") with
    | some m => return describe m
    | none => return Json.mkObj [("found", false)]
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
