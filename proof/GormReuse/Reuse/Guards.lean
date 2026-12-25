import GormReuse.Reuse.Sound

/-!
# Each guard keeps the analyzer from a wrong answer

The analyzer has rules that look like details: it reads a `//gormreuse:pure`
function's body before it trusts it, it takes a `*gorm.DB` handed to a
function as a possible change, it holds the caller of an `immutable-param`
function to the contract, and it reads a `Session` or `Debug` copy as a read of
its root. For each, the program below is one where the analyzer with the rule
reports, the analyzer without it (`Guards.purity := false`, and so on) stays
silent, and a run of the model shows the sharing that the report is about. So
the rule is what stands between the analyzer and a missed bug, and
`Verdict.lean` is what `lean_reuse_test.go` holds to the real analyzer.

The two false positives at the end are the other way: the programs where the
analyzer reports and the runtime never shares, which is why `reuse_real`
asks the tracer to be exact (`Ctx.exact`).
-/

namespace GormReuse.Reuse
open GormReuse.Gorm

private def wh (id dst recv : Nat) : Node :=
  .call ⟨id, dst, recv, "Where", .chainCall id true, none⟩

private def fnd (id dst recv : Nat) : Node :=
  .call ⟨id, dst, recv, "Find", .chainCall id true, none⟩

/-- The model after `db := gorm.Open(...)` and `q := db.Where(...)`: register 1
holds a `clone == 0` handle whose Statement has the clause `1000`. It is the
parameter of every program below. -/
def world : State := run .start [⟨1, 0, .chainCall 1000 true⟩]

/-- Two `*gorm.DB` parameters: registers 0 and 1 hold different `clone == 0`
handles, with the clauses `1000` and `2000`. (Register 5 is still the handle that
`Open` returned.) -/
def world2 : State := run .start [⟨0, 5, .chainCall 1000 true⟩, ⟨1, 5, .chainCall 2000 true⟩]

/-- The clauses that register `r` reaches after the first `n` instructions of
the run on the path where every `if` goes the way `b` says. -/
def clausesAfter (p : Prog) (s : State) (b : Bool) (n : Nat) (r : Nat) : List Clause :=
  let t := exec (fun _ => b) s ((p.trace fun _ => b).take n)
  t.heap.clausesOf (t.env r)

private def reports (g : Guards) (p : Prog) : List (Kind × Nat) :=
  (p.verdictWith g).map fun r => (r.kind, r.id)

/-! ### Purity -/

private def writer (pure : Bool) : Callee :=
  { id := 10, kind := .fn, pure := pure, body := [⟨11, 0, 0, "Where", .chainCall 11 true, none⟩] }

/-- `f(q); q.Find()`, where `f` is annotated `//gormreuse:pure` and chains its
parameter. -/
def purityProg : Prog := { params := [1], body := [.hand 2 1 (writer true), fnd 3 4 1] }

/-- The validator reads `f`, finds the chain, and does not trust the
annotation, so `f(q)` is a change of `q` and `q.Find()` reuses it
(`design/implementation.md`, "Purity"). Taking the validator away, the
annotation is believed and nothing is reported, while `f` has written the
Statement that `Find` then reads. -/
theorem purity_guard_needed :
    reports Guards.all purityProg = [(.reuse, 3), (.pure, 11)]
      ∧ reports { purity := false } purityProg = [(.pure, 11)]
      ∧ clausesAfter purityProg world true 1 1 = [1000, 11] := by
  decide +kernel

/-! ### Pollution sources -/

/-- `f(q); q.Find()`, with `f` unannotated. -/
def pollutionProg : Prog := { params := [1], body := [.hand 2 1 (writer false), fnd 3 4 1] }

/-- A `*gorm.DB` handed to a function that the analyzer does not trust is a
change of its root. Without that, the same program is accepted, and `f` has
written the Statement that `Find` reads. -/
theorem pollution_guard_needed :
    reports Guards.all pollutionProg = [(.reuse, 3)]
      ∧ reports { pollution := false } pollutionProg = []
      ∧ clausesAfter pollutionProg world true 1 1 = [1000, 11] := by
  decide +kernel

/-! ### The immutable-param contract -/

private def twoBranches : Callee :=
  { id := 20, kind := .fn, immutableParam := true,
    body := [⟨21, 1, 0, "Where", .chainCall 21 true, none⟩,
             ⟨22, 2, 0, "Where", .chainCall 22 true, none⟩] }

/-- `g(q)`, where `g` is `//gormreuse:immutable-param` and branches its
parameter twice. -/
def contractProg : Prog := { params := [1], body := [.hand 2 1 twoBranches] }

/-- The directive makes `g` trust its parameter, so `g` is not analyzed with a
mutable one. The caller is then held to it: `q` is a mutable root, and
`g(q)` is reported. Without the rule nothing is, and the two branches in `g`
share the Statement of `q`: the second sees the first's clause. -/
theorem contract_guard_needed :
    reports Guards.all contractProg = [(.contract, 2)]
      ∧ reports { contract := false } contractProg = []
      ∧ clausesAfter contractProg world true 1 1 = [1000, 21, 22] := by
  decide +kernel

/-! ### Session and Debug copies -/

/-- `c := q.Debug(); q.Where(..); c.Find()`. -/
def aliasProg : Prog :=
  { params := [1], body := [.call ⟨1, 2, 1, "Debug", .debugCall, none⟩, wh 2 3 1, fnd 3 4 2] }

/-- A `Debug` copy shares the Statement of `q`, so a change of `q` after the
copy is read by `c.Find()`. The copy is not a mutable root, so only the alias
rule sees it. -/
theorem alias_guard_needed :
    reports Guards.all aliasProg = [(.alias, 3)]
      ∧ reports { alias := false } aliasProg = []
      ∧ clausesAfter aliasProg world true 2 2 = [1000, 2] := by
  decide +kernel

/-! ### Where the analyzer is wrong the other way -/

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
    reports Guards.all conflictProg = [(.reuse, 5)]
      ∧ ∀ b : Bool, 4 ∉ clausesAfter conflictProg world2 b 3 3 := by
  refine ⟨by decide +kernel, fun b => ?_⟩
  cases b <;> decide +kernel

/-! ### `WithContext(nil)` -/

/-- What the analyzer says of `WithContext`: the result shares the receiver's
Statement exactly when the context is the nil constant (#430). -/
theorem withContext_effect (c : Call) (h : c.name = "WithContext") :
    c.effect.shares = c.lit.any (·.context == .f) := by
  simp [Call.effect, h]

/-- That reading is gorm's, on every heap and every receiver (gorm.go:291-294):
the copy shares the Statement exactly when there is no context. -/
theorem withContext_effect_sound {h : Heap} (hw : h.Wf) {a : Nat} (ha : a < h.nd) (ctx : Bool) :
    ((withContext h a ctx).1.dbs (withContext h a ctx).2).stmt = (h.dbs a).stmt ↔ ctx = false := by
  have := hw.2 a ha
  rw [(withContext_clone h a ctx).1]
  cases ctx
  · simp [withContext_nil_shares h a]
  · rw [withContext_forks h a]
    simp
    omega

end GormReuse.Reuse
