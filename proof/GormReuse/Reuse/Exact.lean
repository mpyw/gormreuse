import GormReuse.Reuse.Sound

/-!
# `reuse_real` needs an exact tracer

A program where the analyzer reports and no run shares the Statement. It is why
`reuse_real` asks the tracer to be exact (`Ctx.exact`).
-/

namespace GormReuse.Reuse
open GormReuse.Gorm

private def wh (id dst recv : Nat) : Node :=
  .call ⟨id, dst, recv, "Where", .chainCall id true, none⟩

private def fnd (id dst recv : Nat) : Node :=
  .call ⟨id, dst, recv, "Find", .chainCall id true, none⟩

/-- Two `*gorm.DB` parameters: registers 0 and 1 hold different `clone == 0`
handles, with the clauses `1000` and `2000`. (Register 5 is still the handle that
`Open` returned.) -/
def world2 : State := run .start [⟨0, 5, .chainCall 1000 true⟩, ⟨1, 5, .chainCall 2000 true⟩]

/-- The clauses that register `r` reaches after the first `n` instructions of
the run on the path where every `if` goes the way `b` says. -/
def clausesAfter (p : Prog) (s : State) (b : Bool) (n : Nat) (r : Nat) : List Clause :=
  let t := exec (fun _ => b) s ((p.trace fun _ => b).take n)
  t.heap.clausesOf (t.env r)

private def reports (p : Prog) : List (Kind × Nat) :=
  p.verdict.map fun r => (r.kind, r.id)

/-- `x, y := a, b; if c { x, y = b, a }; x.Where(..); y.Find()`. The tracer takes
the root of a merge from its first edge and keeps the others as possible
roots, whatever path leads to them. -/
def conflictProg : Prog :=
  { params := [0, 1],
    body := [.ite 7 [] false []
               [(2, [(0, [(7, false)]), (1, [(7, true)])]),
                (3, [(1, [(7, false)]), (0, [(7, true)])])],
             wh 4 5 2, fnd 5 6 3] }

/-- The analyzer reports `y.Find()` as a second branch from `a`. On both ways
through the `if`, `x` and `y` are different handles, and the Statement that
`y` reads is not the one that `x.Where` writes. The report is a
false positive, and `Ctx.exact` is what `reuse_real` assumes to keep out of
it. -/
theorem merge_report_can_be_false :
    reports conflictProg = [(.reuse, 5)]
      ∧ ∀ b : Bool, 4 ∉ clausesAfter conflictProg world2 b 3 3 := by
  refine ⟨by decide +kernel, fun b => ?_⟩
  cases b <;> decide +kernel

end GormReuse.Reuse
