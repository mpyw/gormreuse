//go:build leanmodel

package gormreuse_test

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"github.com/mpyw/gormreuse/internal/leanmodel"
)

// TestLeanReuseVerdict holds the analyzer's verdict to the Lean model's
// (proof/GormReuse/Reuse/Verdict.lean) on generated programs: the same
// programs, as Go source, run through the analyzer, and as JSON, run through
// grmodel. The two must report the same kinds of diagnostic on the same
// lines.
//
// It holds the programs to what the theorems of proof/GormReuse/Reuse/Sound.lean
// assume of them as well: each must be well formed and have every join covered
// (grmodel's "check"), and the reports of kind reuse for which the hypotheses of
// reuse_real hold are counted, with a floor, so that the theorem is known to be
// about reports that the analyzer makes.
func TestLeanReuseVerdict(t *testing.T) {
	seed, count := uint64(1), 1500
	if v := os.Getenv("LEAN_REUSE_SEED"); v != "" {
		// A longer run for a person to make with another seed. The floors
		// are for the default one.
		seed, _ = strconv.ParseUint(v, 10, 64)
		count, _ = strconv.Atoi(os.Getenv("LEAN_REUSE_COUNT"))
	}
	progs := leanmodel.Generate(seed, count)
	rendered := leanmodel.Render(progs)

	gopath := leanWritePackage(t, rendered.Source)
	if dir := os.Getenv("LEAN_REUSE_DUMP"); dir != "" {
		_ = os.WriteFile(filepath.Join(dir, "p.go"), []byte(rendered.Source), 0o644)
	}
	got := leanReports(leanRun(t, gopath))

	requests := make([]map[string]any, len(progs))
	for i, p := range progs {
		requests[i] = map[string]any{"fn": "verdict", "prog": p.JSON()}
	}
	answers := leanmodel.Ask(t, requests)

	var mismatches []string
	seen := map[string]int{}
	checkRequests := make([]map[string]any, len(progs))
	for i, p := range progs {
		checkRequests[i] = map[string]any{"fn": "check", "prog": p.JSON()}
	}
	for i, raw := range leanmodel.Ask(t, checkRequests) {
		var c struct {
			WF        bool `json:"wf"`
			Cover     bool `json:"cover"`
			Reuse     int  `json:"reuse"`
			Certified int  `json:"certified"`
		}
		if err := json.Unmarshal(raw, &c); err != nil {
			t.Fatal(err)
		}
		if !c.WF || !c.Cover {
			t.Errorf("%s does not have the shape that the theorems of Sound.lean assume (wf %v, every join covered %v)",
				progs[i].Name, c.WF, c.Cover)
		}
		seen["reuse reports"] += c.Reuse
		seen["reuse reports with the hypotheses of reuse_real"] += c.Certified
		if c.Certified > 0 {
			seen["program with such a report"]++
		}
	}
	for i, p := range progs {
		var reports []struct {
			Kind string `json:"kind"`
			ID   int    `json:"id"`
		}
		if err := json.Unmarshal(answers[i], &reports); err != nil {
			t.Fatal(err)
		}
		want := map[string]bool{}
		for _, f := range leanmodel.Features(p) {
			seen[f]++
		}
		if len(reports) == 0 {
			seen["clean"]++
		}
		kinds := map[string]bool{}
		for _, r := range reports {
			kinds[r.Kind] = true
			line, ok := rendered.Line[r.ID]
			if !ok {
				t.Fatalf("the model reported id %d of %s, which the program does not have", r.ID, p.Name)
			}
			want[fmt.Sprintf("%s@%d", r.Kind, line)] = true
		}
		for k := range kinds {
			seen["reports "+k]++
		}
		have := map[string]bool{}
		for line := p.First; line <= p.Last; line++ {
			for kind := range got[line] {
				have[fmt.Sprintf("%s@%d", kind, line)] = true
			}
		}
		if !leanSameSet(want, have) {
			lines := strings.Split(rendered.Source, "\n")
			mismatches = append(mismatches, fmt.Sprintf("%s\nmodel:    %v\nanalyzer: %v\n%s",
				p.Name, leanKeys(want), leanKeys(have), leanNumbered(lines, p.First, p.Last)))
		}
	}
	for _, k := range leanKeys(leanSetOf(seen)) {
		t.Logf("%-28s %d", k, seen[k])
	}
	for name, floor := range leanReuseFloors {
		if count != 1500 {
			break
		}
		if seen[name] < floor {
			t.Errorf("only %d of the %d programs have %q, and the floor is %d: the generator no longer makes that shape", seen[name], len(progs), name, floor)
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

// leanReuseFloors is the fewest programs, of the 1500 that the test makes,
// that must have each shape, and the fewest reports for the two entries that
// count reports ("reuse reports", and the ones the hypotheses of reuse_real
// hold for). Each is about a third of what the generator makes. A shape that
// falls under its floor is one the test no longer holds the analyzer to.
var leanReuseFloors = map[string]int{
	"if":                           300,
	"if else":                      200,
	"if without else":              200,
	"nested if":                    150,
	"if nested twice":              100,
	"join with phi":                150,
	"join of a threaded if":        60,
	"reassigned in an arm, merged": 150,
	"hand fn":                      300,
	"hand send":                    100,
	"hand iface":                   80,
	"callee pure":                  120,
	"callee immutable-param":       120,
	"callee plain":                 120,
	"session initialized":          30,
	"session isolated":             70,
	"nil context":                  40,
	"session sharing":              25,
	"session maybe initialized":    8,
	"session of an unread config":  40,
	"reports reuse":                400,
	"reports alias":                20,
	"reports contract":             70,
	"reports pure":                 70,
	"reports redundant":            70,
	"clean":                        120,
	"reuse reports":                1400,
	"reuse reports with the hypotheses of reuse_real": 800,
	"program with such a report":                      300,
	"call AddError":                                   100,
	"call Begin":                                      100,
	"call Commit":                                     100,
	"call Count":                                      100,
	"call Create":                                     100,
	"call Debug":                                      100,
	"call Delete":                                     100,
	"call Find":                                       200,
	"call First":                                      100,
	"call Get":                                        100,
	"call Group":                                      100,
	"call Joins":                                      100,
	"call Limit":                                      100,
	"call Order":                                      100,
	"call Rollback":                                   100,
	"call Row":                                        100,
	"call Rows":                                       100,
	"call Scan":                                       100,
	"call Select":                                     100,
	"call Session":                                    100,
	"call Take":                                       100,
	"call Unscoped":                                   100,
	"call Update":                                     100,
	"call Where":                                      100,
	"call WithContext":                                100,
}
