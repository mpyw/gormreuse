//go:build leanmodel

package gormreuse_test

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"testing"

	"golang.org/x/tools/go/analysis/analysistest"

	"github.com/mpyw/gormreuse"
	"github.com/mpyw/gormreuse/internal/leanmodel"
)

// recorder collects what analysistest would have failed the test with.
type recorder struct{ messages []string }

func (r *recorder) Errorf(format string, args ...any) {
	r.messages = append(r.messages, fmt.Sprintf(format, args...))
}
func (r *recorder) Error(args ...any)         { r.messages = append(r.messages, fmt.Sprint(args...)) }
func (r *recorder) Fatal(args ...any)         { r.messages = append(r.messages, fmt.Sprint(args...)) }
func (r *recorder) Fatalf(f string, a ...any) { r.messages = append(r.messages, fmt.Sprintf(f, a...)) }
func (r *recorder) Helper()                   {}
func (r *recorder) Log(...any)                {}
func (r *recorder) Logf(string, ...any)       {}

// kindOf says which kind of report of the Lean model a diagnostic is.
func kindOf(msg string) string {
	switch {
	case strings.Contains(msg, "second branch"):
		return "reuse"
	case strings.Contains(msg, "Session/Debug copy shares"):
		return "alias"
	case strings.Contains(msg, "gormreuse:immutable-param directive") && strings.HasPrefix(msg, "mutable *gorm.DB passed"):
		return "contract"
	case strings.Contains(msg, "pure function pollutes"):
		return "pure"
	case strings.HasPrefix(msg, "redundant gormreuse:immutable-param"):
		return "redundant"
	}
	return "other: " + msg
}

func copyTree(t *testing.T, from, to string) {
	t.Helper()
	err := filepath.WalkDir(from, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, _ := filepath.Rel(from, path)
		dst := filepath.Join(to, rel)
		if d.IsDir() {
			return os.MkdirAll(dst, 0o755)
		}
		in, err := os.Open(path)
		if err != nil {
			return err
		}
		defer in.Close()
		out, err := os.Create(dst)
		if err != nil {
			return err
		}
		defer out.Close()
		_, err = io.Copy(out, in)
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
}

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
	progs := leanmodel.Generate(seed, count, leanmodel.Options{})
	rendered := leanmodel.Render(progs)

	gopath := t.TempDir()
	copyTree(t, filepath.Join(analysistest.TestData(), "src", "gorm.io"), filepath.Join(gopath, "src", "gorm.io"))
	pkgDir := filepath.Join(gopath, "src", "lean")
	if err := os.MkdirAll(pkgDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(pkgDir, "p.go"), []byte(rendered.Source), 0o644); err != nil {
		t.Fatal(err)
	}
	if dir := os.Getenv("LEAN_REUSE_DUMP"); dir != "" {
		_ = os.WriteFile(filepath.Join(dir, "p.go"), []byte(rendered.Source), 0o644)
	}

	rec := &recorder{}
	results := analysistest.Run(rec, gopath, gormreuse.Analyzer, "lean")
	if len(results) != 1 || results[0].Err != nil {
		t.Fatalf("the analyzer did not run: %v %v", results, rec.messages)
	}
	for _, m := range rec.messages {
		if !strings.Contains(m, "unexpected diagnostic") && !strings.Contains(m, "unexpected fact") {
			t.Fatalf("the generated package does not load: %s", m)
		}
	}
	fset := results[0].Pass.Fset
	got := map[int]map[string]bool{}
	for _, d := range results[0].Diagnostics {
		line := fset.Position(d.Pos).Line
		if got[line] == nil {
			got[line] = map[string]bool{}
		}
		got[line][kindOf(d.Message)] = true
	}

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
		if !sameSet(want, have) {
			lines := strings.Split(rendered.Source, "\n")
			mismatches = append(mismatches, fmt.Sprintf("%s\nmodel:    %v\nanalyzer: %v\n%s",
				p.Name, keys(want), keys(have), numbered(lines, p.First, p.Last)))
		}
	}
	for _, k := range keys(setOf(seen)) {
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

func sameSet(a, b map[string]bool) bool {
	if len(a) != len(b) {
		return false
	}
	for k := range a {
		if !b[k] {
			return false
		}
	}
	return true
}

func keys(m map[string]bool) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}

func numbered(lines []string, first, last int) string {
	var b strings.Builder
	for i := first; i <= last; i++ {
		fmt.Fprintf(&b, "%4d  %s\n", i, lines[i-1])
	}
	return b.String()
}

func setOf(m map[string]int) map[string]bool {
	out := make(map[string]bool, len(m))
	for k := range m {
		out[k] = true
	}
	return out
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
