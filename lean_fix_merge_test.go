//go:build leanmodel

package gormreuse_test

import (
	"encoding/json"
	"fmt"
	"os"
	"slices"
	"strconv"
	"strings"
	"testing"

	"github.com/mpyw/gormreuse/internal/leanmodel"
)

// The programs of the suggested fix that merge a variable after an if. The
// Lean port makes the fix for a root that no Phi merges, and `fix_removes`
// says what is left: a report on a root that a Phi merges, or on a parameter
// that the fix is withheld for. internal/fix makes the fix for a merged root
// too (merge.go), and the port does not, so the test holds the two to each
// other where the port speaks:
//
//   - every edit of the model is an edit of the analyzer, and every other edit
//     of the analyzer is a Session on a merged root;
//   - the reports on the fixed program, left out those on a merged root, are the
//     model's;
//   - when the model has no such report left, a second pass of the analyzer's
//     fix leaves no reuse report at all, whatever the root.

type fixAnswer struct {
	Family       bool      `json:"family"`
	Cover        bool      `json:"cover"`
	Paths        int       `json:"paths"`
	ReadOnce     int       `json:"readOnce"`
	Touched      int       `json:"touched"`
	PhiRead      int       `json:"phiRead"`
	PhiReadTouch int       `json:"phiReadTouched"`
	Edits        []fixEdit `json:"edits"`
	MergedIDs    []int     `json:"mergedIds"`
	MergedParams []int     `json:"mergedParams"`
	Verdict      []struct {
		Kind   string `json:"kind"`
		ID     int    `json:"id"`
		Root   *int   `json:"root"`
		Merged bool   `json:"merged"`
	} `json:"verdict"`
}

const (
	defaultMergeSeed  uint64 = 1
	defaultMergeCount        = 1500
)

func leanFixMerge(t *testing.T) {
	seed, count := defaultMergeSeed, defaultMergeCount
	if v := os.Getenv("LEAN_REUSE_SEED"); v != "" {
		seed, _ = strconv.ParseUint(v, 10, 64)
		count, _ = strconv.Atoi(os.Getenv("LEAN_REUSE_COUNT"))
	}
	progs := leanmodel.GenerateFixMerge(seed, count)
	rendered := leanmodel.Render(progs)

	idAt := map[int]int{}
	for id, line := range rendered.Line {
		if other, dup := idAt[line]; dup {
			t.Fatalf("statements %d and %d are on line %d, and the test finds a statement by its line", other, id, line)
		}
		idAt[line] = id
	}
	a := analyze(t, writePackage(t, rendered.Source))
	pass1 := applyEdits(rendered.Source, a.edits)
	b := analyze(t, writePackage(t, pass1))
	pass2 := applyEdits(pass1, b.edits)
	c := analyze(t, writePackage(t, pass2))
	shift := lineShift(rendered.Source, a.edits)
	lines := newLineOf(rendered.Source)
	source := strings.Split(rendered.Source, "\n")
	pass2Lines := strings.Split(pass2, "\n")

	requests := make([]map[string]any, len(progs))
	for i, p := range progs {
		requests[i] = map[string]any{"fn": "fix", "prog": p.JSON()}
	}
	answers := leanmodel.Ask(t, requests)

	var mismatches []string
	seen := map[string]int{}
	for i, p := range progs {
		var fix fixAnswer
		if err := json.Unmarshal(answers[i], &fix); err != nil {
			t.Fatal(err)
		}
		if !fix.Family {
			t.Fatalf("%s is not a program that the theorems about the fix are about:\n%s", p.Name, numbered(source, p.First, p.Last))
		}
		if !fix.Cover {
			t.Fatalf("%s has a join that none of its edges reaches, and Run needs every join covered:\n%s", p.Name, numbered(source, p.First, p.Last))
		}
		if len(fix.MergedParams) > 0 {
			t.Fatalf("%s merges a parameter, and the test finds the root of a report by its line", p.Name)
		}
		merged := map[int]bool{}
		for _, id := range fix.MergedIDs {
			merged[id] = true
		}

		var want []string
		wantSet := map[string]bool{}
		for _, e := range fix.Edits {
			want = append(want, e.String())
			wantSet[e.String()] = true
		}
		slices.Sort(want)
		var mine []textEdit
		for _, e := range a.edits {
			if l := lines.at(e.offset); l >= p.First && l <= p.Last {
				mine = append(mine, e)
			}
		}
		var have, unexplained, mergedEdits []string
		for _, e := range goFixEdits(t, lines.at, mine, idAt, []string{"db", "db2"}) {
			have = append(have, e.String())
			switch {
			case wantSet[e.String()]:
			case e.Kind == "sessionAfter" && merged[e.ID]:
				mergedEdits = append(mergedEdits, e.String())
			default:
				unexplained = append(unexplained, e.String())
			}
		}
		slices.Sort(have)
		missing := 0
		for _, w := range want {
			if !slices.Contains(have, w) {
				missing++
			}
		}

		inverse := map[int]int{}
		for l := p.First; l <= p.Last; l++ {
			inverse[shift(l)] = l
		}
		isMergedRoot := func(rootLine int) bool { return merged[idAt[inverse[rootLine]]] }

		wantReports, haveReports := map[string]bool{}, map[string]bool{}
		modelLeft := 0
		for _, r := range fix.Verdict {
			if r.Merged {
				continue
			}
			line, ok := rendered.Line[r.ID]
			if !ok {
				t.Fatalf("the model reported id %d of %s after the fix, which the program does not have", r.ID, p.Name)
			}
			wantReports[fmt.Sprintf("%s@%d", r.Kind, shift(line))] = true
			if r.Kind == "reuse" {
				modelLeft++
			}
		}
		before, after, mergedAfter := 0, 0, 0
		for line := p.First; line <= p.Last; line++ {
			if a.reports[line]["reuse"] {
				before++
			}
		}
		for line := shift(p.First); line <= shift(p.Last); line++ {
			for kind := range b.reports[line] {
				if kind == "reuse" && len(b.roots[line]) > 0 && slices.ContainsFunc(b.roots[line], isMergedRoot) {
					mergedAfter++
					continue
				}
				haveReports[fmt.Sprintf("%s@%d", kind, line)] = true
				if kind == "reuse" {
					after++
				}
			}
		}
		again := 0
		for l := range fixedRange(pass2Lines, p.Name) {
			if c.reports[l]["reuse"] {
				again++
			}
		}

		countMergeShapes(seen, p, fix, mergedEdits, before, after, mergedAfter, again)
		countPaths(seen, fix.Paths, fix.ReadOnce, fix.Touched)
		if fix.PhiRead > 0 {
			seen["program with a path that reads what a Phi makes, each value once"]++
		}
		if fix.PhiReadTouch > 0 {
			seen["program with such a path that reads what a Phi makes, and the fix changes"]++
		}
		if len(fix.MergedIDs) > 0 {
			if fix.ReadOnce > 0 {
				seen["program with a merged root and a path that reads each value once"]++
			}
			if fix.Touched > 0 {
				seen["program with a merged root and such a path that the fix changes"]++
			}
		}
		problem := ""
		switch {
		case missing > 0 || len(unexplained) > 0:
			problem = "the edits differ"
		case !sameSet(wantReports, haveReports):
			problem = "the reports on the fixed program differ"
		case modelLeft == 0 && again > 0:
			problem = "a second pass leaves a report, and the model has none that a merge does not explain"
		}
		if problem != "" {
			mismatches = append(mismatches, fmt.Sprintf("%s: %s\nmodel edits:    %v\nanalyzer edits: %v (merged: %v, unexplained: %v)\nmodel reports after:    %v\nanalyzer reports after: %v\nreuse reports after a second pass: %d\n%s",
				p.Name, problem, want, have, mergedEdits, unexplained, keys(wantReports), keys(haveReports), again,
				numbered(source, p.First, p.Last)))
		}
	}
	for _, k := range keys(setOf(seen)) {
		t.Logf("%-58s %d", k, seen[k])
	}
	if seed == defaultMergeSeed && count == defaultMergeCount {
		for name, floor := range leanFixMergeFloors {
			if seen[name] < floor {
				t.Errorf("only %d of the %d programs have %q, and the floor is %d: the generator no longer makes that shape", seen[name], len(progs), name, floor)
			}
		}
	}
	if len(mismatches) > 0 {
		shown := mismatches
		if len(shown) > 4 {
			shown = shown[:4]
		}
		t.Fatalf("%d of %d programs differ.\n\n%s", len(mismatches), len(progs), strings.Join(shown, "\n\n"))
	}
}

func countMergeShapes(seen map[string]int, p *leanmodel.Prog, fix fixAnswer, mergedEdits []string,
	before, after, mergedAfter, again int) {
	kinds := map[string]bool{}
	for _, e := range fix.Edits {
		kinds[e.Kind] = true
	}
	for _, k := range []string{"reassign", "sessionAfter", "sessionTop"} {
		if kinds[k] {
			seen["program with edit "+k]++
		}
	}
	if len(mergedEdits) > 0 {
		seen["program with a Session that only a merge needs"]++
	}
	if len(fix.MergedIDs) > 0 {
		seen["program with a merged root"]++
		if kinds["reassign"] {
			seen["program with a merged root and a reassignment"]++
		}
		if kinds["sessionTop"] {
			seen["program with a merged root and a parameter Session"]++
		}
		if kinds["sessionAfter"] {
			seen["program with a merged root and a Session of another root"]++
		}
	}
	switch {
	case before == 0:
		seen["program with no report"]++
	case after == 0 && mergedAfter == 0:
		seen["program with every report removed"]++
	}
	if after > 0 {
		seen["program with a report left on a root that no Phi merges"]++
	}
	if mergedAfter > 0 {
		seen["program with a report left on a merged root"]++
		if again == 0 {
			seen["program with a report on a merged root that a second pass removes"]++
		}
	}
	for _, f := range leanmodel.Features(p) {
		switch f {
		case "join with phi", "join of a threaded if", "reassigned in an arm, merged", "nested if",
			"if else", "if without else":
			seen[f]++
		}
	}
}

// fixedRange is the lines of the function name in the source.
func fixedRange(src []string, name string) map[int]bool {
	out := map[int]bool{}
	in := false
	for i, l := range src {
		if strings.HasPrefix(l, "func "+name+"(") {
			in = true
		} else if in && strings.HasPrefix(l, "func ") {
			break
		}
		if in {
			out[i+1] = true
		}
	}
	return out
}

// leanFixSecondPass holds merge_fix_needs_second_pass
// (proof/GormReuse/Reuse/FixMerge.lean) to the analyzer. The model's verdicts on
// the three programs of the theorem are the analyzer's on the function, on
// the function after one pass of its fix, and after two.
func leanFixSecondPass(t *testing.T) {
	passes := leanmodel.MergePasses()
	for k, p := range passes {
		var same bool
		raw := leanmodel.Ask(t, []map[string]any{{"fn": "isMergeProg", "which": k, "prog": p.JSON()}})[0]
		if err := json.Unmarshal(raw, &same); err != nil {
			t.Fatal(err)
		}
		if !same {
			t.Fatalf("%s is not program %d of FixMerge.lean", p.Name, k)
		}
	}

	var modelPairs [3][]string
	asks := make([]map[string]any, len(passes))
	for k, p := range passes {
		asks[k] = map[string]any{"fn": "verdict", "prog": p.JSON()}
	}
	for k, raw := range leanmodel.Ask(t, asks) {
		var reports []struct {
			Kind string `json:"kind"`
			ID   int    `json:"id"`
			Root *int   `json:"root"`
		}
		if err := json.Unmarshal(raw, &reports); err != nil {
			t.Fatal(err)
		}
		dstID := map[int]int{}
		for _, call := range leanmodel.AllCalls(passes[k]) {
			dstID[call.Dst] = call.ID
		}
		rendered := leanmodel.Render(passes[k : k+1])
		source := strings.Split(rendered.Source, "\n")
		for _, r := range reports {
			if r.Kind != "reuse" || r.Root == nil {
				t.Fatalf("pass %d: the model reports %+v, and the test reads reuse reports with a root", k, r)
			}
			modelPairs[k] = append(modelPairs[k], reportText(source, rendered.Line[r.ID], rendered.Line[dstID[*r.Root]]))
		}
	}

	first := leanmodel.Render(passes[:1])
	a := analyze(t, writePackage(t, first.Source))
	fixed1 := applyEdits(first.Source, a.edits)
	b := analyze(t, writePackage(t, fixed1))
	fixed2 := applyEdits(fixed1, b.edits)
	c := analyze(t, writePackage(t, fixed2))
	got := [3][]string{
		analyzerPairs(strings.Split(first.Source, "\n"), a),
		analyzerPairs(strings.Split(fixed1, "\n"), b),
		analyzerPairs(strings.Split(fixed2, "\n"), c),
	}
	for k := range got {
		if !slices.Equal(got[k], modelPairs[k]) {
			t.Errorf("pass %d: the model reports %q, and the analyzer %q", k, modelPairs[k], got[k])
		}
	}
	if len(modelPairs[0]) != 1 || len(modelPairs[1]) != 1 || len(modelPairs[2]) != 0 {
		t.Errorf("the model's reports are %q, and the theorem says one, one, none", modelPairs)
	}
	if modelPairs[0][0] == modelPairs[1][0] {
		t.Errorf("the root of the report is the same after the first pass: %q", modelPairs[1][0])
	}
}

// reportText names a report by the text of its line and of its root's.
func reportText(source []string, line, root int) string {
	return strings.TrimSpace(source[line-1]) + " <- " + strings.TrimSpace(source[root-1])
}

func analyzerPairs(source []string, a analyzed) []string {
	var out []string
	for line, kinds := range a.reports {
		if !kinds["reuse"] {
			continue
		}
		for _, root := range a.roots[line] {
			out = append(out, reportText(source, line, root))
		}
	}
	slices.Sort(out)
	return out
}

var leanFixMergeFloors = map[string]int{
	"program with a merged root":                                                100,
	"program with a merged root and a reassignment":                             8,
	"program with a merged root and a parameter Session":                        90,
	"program with a merged root and a Session of another root":                  20,
	"program with a merged root and a path that reads each value once":          60,
	"program with a merged root and such a path that the fix changes":           50,
	"program with a path that reads what a Phi makes, each value once":          40,
	"program with such a path that reads what a Phi makes, and the fix changes": 30,
	"program with a path that reads each value once":                            400,
	"program with a path that reuses":                                           1000,
	"program with no path that reuses":                                          150,
	"program with such a path that the fix changes":                             150,
	"program with a Session that only a merge needs":                            60,
	"program with edit reassign":                                                90,
	"program with edit sessionAfter":                                            100,
	"program with edit sessionTop":                                              400,
	"program with every report removed":                                         400,
	"program with no report":                                                    90,
	"program with a report left on a root that no Phi merges":                   50,
	"join with phi":                100,
	"join of a threaded if":        30,
	"reassigned in an arm, merged": 100,
	"if else":                      250,
	"if without else":              250,
	"nested if":                    200,
}
