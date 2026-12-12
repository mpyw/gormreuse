import GormReuse.Reuse.FixRemoves

/-!
# The fix of a merged root needs a second pass

`Prog.fix_removes` says what the fix leaves in a program with a merge after an
`if`: a report on a value that a `Phi` merges. The function below is one where
that is not vacuous. The analyzer reports once, the fix removes that report (a
`Session` where `internal/fix` puts it, found by running it), and the analyzer
reports the same line again with another root. A second pass of the fix
removes it (#435). `lean_fix_merge_test.go` holds the three programs to the
analyzer.
-/

namespace GormReuse.Reuse
open GormReuse.Gorm

private def chn (id dst recv : Nat) (name : String) : Call :=
  ⟨id, dst, recv, name, .chainCall id true, none⟩

private def ses (id dst recv : Nat) : Call :=
  ⟨id, dst, recv, "Session", .sessionCall {}, some {}⟩

/-- ```go
func F(db, db2 *gorm.DB, c bool) {
	v1 := db.Group("a")
	if c {
		v2 := v1.Joins("a")
		if c {
			v1 = v2.Group("a")
		} else {
			_ = v2.Joins("a")
		}
	} else {
		_ = db2.Where("a")
	}
	v1.Take(nil)
	_ = v1.Joins("a")
}
``` -/
def mergeProg : Prog :=
  { params := [0, 1],
    body := [.call (chn 1 2 0 "Group"),
             .ite 10
               [.call (chn 2 3 2 "Joins"),
                .ite 11 [.call (chn 3 4 3 "Group")] true [.call (chn 4 5 3 "Joins")] []]
               true [.call (chn 5 6 1 "Where")]
               [(7, [(4, [(10, true), (11, true)]), (2, [(10, true), (11, false)]),
                     (2, [(10, false)])])],
             .call (chn 6 8 7 "Take"), .call (chn 7 9 7 "Joins")] }

/-- The same, after one pass of the fix: `v1 = v2.Group("a").Session(...)`. -/
def mergeProgFixed : Prog :=
  { params := [0, 1],
    body := [.call (chn 1 2 0 "Group"),
             .ite 10
               [.call (chn 2 3 2 "Joins"),
                .ite 11 [.call (chn 3 4 3 "Group"), .call (ses 8 10 4)] true
                  [.call (chn 4 5 3 "Joins")] []]
               true [.call (chn 5 6 1 "Where")]
               [(7, [(10, [(10, true), (11, true)]), (2, [(10, true), (11, false)]),
                     (2, [(10, false)])])],
             .call (chn 6 8 7 "Take"), .call (chn 7 9 7 "Joins")] }

/-- The same, after a second pass: `v1 := db.Group("a").Session(...)` too. -/
def mergeProgFixed2 : Prog :=
  { params := [0, 1],
    body := [.call (chn 1 2 0 "Group"), .call (ses 9 11 2),
             .ite 10
               [.call (chn 2 3 11 "Joins"),
                .ite 11 [.call (chn 3 4 3 "Group"), .call (ses 8 10 4)] true
                  [.call (chn 4 5 3 "Joins")] []]
               true [.call (chn 5 6 1 "Where")]
               [(7, [(10, [(10, true), (11, true)]), (11, [(10, true), (11, false)]),
                     (11, [(10, false)])])],
             .call (chn 6 8 7 "Take"), .call (chn 7 9 7 "Joins")] }

/-- One pass of the fix is not enough for a root that a `Phi` merges. The
tracer takes the root of the merged `v1` from its first edge, `v2.Group("a")`,
so the original has one report, and `db.Group("a")`, the value of the other
edges, has one use that the analyzer counts (`v2 := v1.Joins("a")`). The fix
of the first root is a `Session` after it. Then the first edge is a copy that
has no root, `v1` has the root of the next edge, and `db.Group("a")` has the
second use. The report is at the same line with another root, and it is real:
on the path `c`, `!c`, `db.Group("a")` is read by `v1.Joins("a")` and then by
`v1.Take(nil)`.

The root is a value that a `Phi` merges, which `Prog.fix_removes` allows. Only
a second pass removes the report. The fix has the merge rules for such a root
(merge.go, `mergedEdges`), and they do not follow the edge of the `Phi` that
the first fix made a root. -/
theorem merge_fix_needs_second_pass :
    mergeProg.family = true
    ∧ mergeProg.verdict = [⟨.reuse, 7, some 4, some 6⟩]
    ∧ mergeProgFixed.verdict = [⟨.reuse, 7, some 2, some 6⟩]
    ∧ 2 ∈ mergeProg.phiEdgeVals
    ∧ mergeProgFixed2.verdict = [] := by
  decide +kernel

end GormReuse.Reuse
