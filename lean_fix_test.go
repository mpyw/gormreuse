//go:build leanmodel

package gormreuse_test

import (
	"cmp"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"testing"

	"golang.org/x/tools/go/analysis/analysistest"

	"github.com/mpyw/gormreuse"
	"github.com/mpyw/gormreuse/internal/leanmodel"
	"github.com/mpyw/gormreuse/internal/typeutil"
)

type textEdit struct {
	offset int
	end    int
	text   string
}

type analyzed struct {
	reports map[int]map[string]bool
	// roots are the lines of the roots that the reuse reports of a line name.
	roots map[int][]int
	edits []textEdit
}

var rootAt = regexp.MustCompile(`root at [^,:)]*:(\d+)`)

func writePackage(t *testing.T, source string) string {
	t.Helper()
	gopath := t.TempDir()
	copyTree(t, filepath.Join(analysistest.TestData(), "src", "gorm.io"), filepath.Join(gopath, "src", "gorm.io"))
	pkgDir := filepath.Join(gopath, "src", "lean")
	if err := os.MkdirAll(pkgDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(pkgDir, "p.go"), []byte(source), 0o644); err != nil {
		t.Fatal(err)
	}
	return gopath
}

func analyze(t *testing.T, gopath string) analyzed {
	t.Helper()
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
	out := analyzed{reports: map[int]map[string]bool{}, roots: map[int][]int{}}
	for _, d := range results[0].Diagnostics {
		line := fset.Position(d.Pos).Line
		if out.reports[line] == nil {
			out.reports[line] = map[string]bool{}
		}
		out.reports[line][kindOf(d.Message)] = true
		if m := rootAt.FindStringSubmatch(d.Message); m != nil {
			root, _ := strconv.Atoi(m[1])
			out.roots[line] = append(out.roots[line], root)
		}
		for _, f := range d.SuggestedFixes {
			for _, e := range f.TextEdits {
				out.edits = append(out.edits, textEdit{
					offset: fset.PositionFor(e.Pos, false).Offset,
					end:    fset.PositionFor(e.End, false).Offset,
					text:   string(e.NewText),
				})
			}
		}
	}
	// Each diagnostic's fix is complete on its own, so two fixes may carry the
	// same edit. The driver applies it once.
	slices.SortStableFunc(out.edits, latestFirst)
	out.edits = slices.Compact(out.edits)
	return out
}

type lineOf []int

func newLineOf(source string) lineOf {
	starts := []int{0}
	for i, c := range []byte(source) {
		if c == '\n' {
			starts = append(starts, i+1)
		}
	}
	return starts
}

func (l lineOf) at(offset int) int {
	n, _ := slices.BinarySearch(l, offset+1)
	return n
}

func latestFirst(a, b textEdit) int {
	return cmp.Or(cmp.Compare(b.offset, a.offset), cmp.Compare(a.end, b.end), cmp.Compare(a.text, b.text))
}

func applyEdits(source string, edits []textEdit) string {
	fixed := []byte(source)
	sorted := slices.Clone(edits)
	slices.SortStableFunc(sorted, latestFirst)
	for _, e := range sorted {
		fixed = slices.Replace(fixed, e.offset, e.end, []byte(e.text)...)
	}
	return string(fixed)
}

func lineShift(source string, edits []textEdit) func(line int) int {
	lines := strings.Split(source, "\n")
	starts := newLineOf(source)
	sorted := slices.Clone(edits)
	slices.SortFunc(sorted, func(a, b textEdit) int { return cmp.Compare(a.offset, b.offset) })
	added := make([]int, len(sorted)+1)
	for i, e := range sorted {
		added[i+1] = added[i] + strings.Count(e.text, "\n")
	}
	return func(line int) int {
		statementStart := starts[line-1] + len(lines[line-1]) - len(strings.TrimLeft(lines[line-1], "\t "))
		editsBefore, _ := slices.BinarySearchFunc(sorted, statementStart+1, func(e textEdit, off int) int {
			return cmp.Compare(e.offset, off)
		})
		return line + added[editsBefore]
	}
}

type fixEdit struct {
	Kind  string `json:"kind"`
	ID    int    `json:"id"`
	Param int    `json:"param"`
}

func (e fixEdit) String() string {
	if e.Kind == "sessionTop" {
		return fmt.Sprintf("%s(param %d)", e.Kind, e.Param)
	}
	return fmt.Sprintf("%s(id %d)", e.Kind, e.ID)
}

func goEdits(t *testing.T, line func(offset int) int, edits []textEdit, idAt map[int]int, params []string) []string {
	t.Helper()
	var out []string
	for _, e := range goFixEdits(t, line, edits, idAt, params) {
		out = append(out, e.String())
	}
	slices.Sort(out)
	return out
}

func goFixEdits(t *testing.T, line func(offset int) int, edits []textEdit, idAt map[int]int, params []string) []fixEdit {
	t.Helper()
	var out []fixEdit
	for _, e := range edits {
		if e.end != e.offset {
			t.Fatalf("the fix replaces text, and the model only inserts: %q", e.text)
		}
		l := line(e.offset)
		switch {
		case e.text == ".Session(&gorm.Session{})":
			out = append(out, fixEdit{Kind: "sessionAfter", ID: idAt[l]})
		case strings.HasSuffix(e.text, " = ") && !strings.Contains(e.text, "Session"):
			out = append(out, fixEdit{Kind: "reassign", ID: idAt[l]})
		default:
			found := false
			for i, name := range params {
				if strings.HasPrefix(e.text, name+" = "+name+".Session(&gorm.Session{})") {
					out = append(out, fixEdit{Kind: "sessionTop", Param: i})
					found = true
				}
			}
			if !found {
				t.Fatalf("an edit that the model does not have: %q at line %d", e.text, l)
			}
		}
	}
	return out
}

const defaultFixSeed uint64 = 1

const defaultFixCount = 1500

func TestLeanFix(t *testing.T) {
	t.Run("no merge", leanFixFlat)
	t.Run("merge after an if", leanFixMerge)
	t.Run("a merged root needs a second pass", leanFixSecondPass)
}

func leanFixFlat(t *testing.T) {
	seed, count := defaultFixSeed, defaultFixCount
	if v := os.Getenv("LEAN_REUSE_SEED"); v != "" {
		seed, _ = strconv.ParseUint(v, 10, 64)
		count, _ = strconv.Atoi(os.Getenv("LEAN_REUSE_COUNT"))
	}
	progs := leanmodel.GenerateFix(seed, count)
	rendered := leanmodel.Render(progs)

	idAt := map[int]int{}
	for id, line := range rendered.Line {
		if other, dup := idAt[line]; dup {
			t.Fatalf("statements %d and %d are on line %d, and the test finds a statement by its line", other, id, line)
		}
		idAt[line] = id
	}
	a := analyze(t, writePackage(t, rendered.Source))
	fixed := applyEdits(rendered.Source, a.edits)
	b := analyze(t, writePackage(t, fixed))
	shift := lineShift(rendered.Source, a.edits)
	lines := newLineOf(rendered.Source)
	source := strings.Split(rendered.Source, "\n")

	requests := make([]map[string]any, len(progs))
	for i, p := range progs {
		requests[i] = map[string]any{"fn": "fix", "prog": p.JSON()}
	}
	answers := leanmodel.Ask(t, requests)

	checkFinishers(t)

	var mismatches []string
	seen := map[string]int{}
	for i, p := range progs {
		var fix struct {
			Family   bool      `json:"family"`
			Cover    bool      `json:"cover"`
			Paths    int       `json:"paths"`
			ReadOnce int       `json:"readOnce"`
			Touched  int       `json:"touched"`
			Edits    []fixEdit `json:"edits"`
			Verdict  []struct {
				Kind string `json:"kind"`
				ID   int    `json:"id"`
			} `json:"verdict"`
		}
		if err := json.Unmarshal(answers[i], &fix); err != nil {
			t.Fatal(err)
		}
		if !fix.Family {
			t.Fatalf("%s is not a program that the theorems about the fix are about:\n%s", p.Name, numbered(source, p.First, p.Last))
		}
		if !fix.Cover {
			t.Fatalf("%s has a join that none of its edges reaches, and Run needs every join covered", p.Name)
		}
		var want []string
		for _, e := range fix.Edits {
			want = append(want, e.String())
		}
		slices.Sort(want)

		var mine []textEdit
		for _, e := range a.edits {
			if l := lines.at(e.offset); l >= p.First && l <= p.Last {
				mine = append(mine, e)
			}
		}
		have := goEdits(t, lines.at, mine, idAt, []string{"db", "db2"})

		wantReports, haveReports := map[string]bool{}, map[string]bool{}
		for _, r := range fix.Verdict {
			line, ok := rendered.Line[r.ID]
			if !ok {
				t.Fatalf("the model reported id %d of %s after the fix, which the program does not have", r.ID, p.Name)
			}
			wantReports[fmt.Sprintf("%s@%d", r.Kind, shift(line))] = true
		}
		before, after := 0, 0
		for line := p.First; line <= p.Last; line++ {
			if a.reports[line]["reuse"] {
				before++
			}
		}
		for line := shift(p.First); line <= shift(p.Last); line++ {
			for kind := range b.reports[line] {
				haveReports[fmt.Sprintf("%s@%d", kind, line)] = true
				if kind == "reuse" {
					after++
				}
			}
		}

		countFixShapes(seen, p, fix.Edits, before, after)
		countPaths(seen, fix.Paths, fix.ReadOnce, fix.Touched)
		if !slices.Equal(want, have) || !sameSet(wantReports, haveReports) {
			mismatches = append(mismatches, fmt.Sprintf("%s\nmodel edits:    %v\nanalyzer edits: %v\nmodel reports after:    %v\nanalyzer reports after: %v\n%s",
				p.Name, want, have, keys(wantReports), keys(haveReports), numbered(source, p.First, p.Last)))
		}
	}
	for _, k := range keys(setOf(seen)) {
		t.Logf("%-52s %d", k, seen[k])
	}
	if seed == defaultFixSeed && count == defaultFixCount {
		for name, floor := range leanFixFloors {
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

func checkFinishers(t *testing.T) {
	t.Helper()
	var methods []string
	if err := json.Unmarshal(leanmodel.Ask(t, []map[string]any{{"fn": "names"}})[0], &methods); err != nil {
		t.Fatal(err)
	}
	asks := make([]map[string]any, len(methods))
	for i, name := range methods {
		asks[i] = map[string]any{"fn": "finisher", "name": name}
	}
	for i, raw := range leanmodel.Ask(t, asks) {
		var finisher bool
		if err := json.Unmarshal(raw, &finisher); err != nil {
			t.Fatal(err)
		}
		if want := typeutil.IsFinisher(methods[i]); finisher != want {
			t.Errorf("%s: the Lean model says finisher = %v, and the analyzer says %v", methods[i], finisher, want)
		}
	}
}

func countFixShapes(seen map[string]int, p *leanmodel.Prog, edits []fixEdit, before, after int) {
	discarded := leanmodel.DiscardedIDs(p)
	kinds := map[string]bool{}
	for _, e := range edits {
		kinds[e.Kind] = true
		if e.Kind == "sessionAfter" && discarded[e.ID] {
			kinds["sessionAfterReassigned"] = true
		}
	}
	for _, k := range []string{"reassign", "sessionAfter", "sessionAfterReassigned", "sessionTop"} {
		if kinds[k] {
			seen["program with edit "+k]++
		}
	}
	switch {
	case before == 0:
		seen["program with no report"]++
	case after == 0:
		seen["program with every report removed"]++
	case after < before:
		seen["program with some reports removed"]++
	default:
		seen["program with no report removed"]++
	}
	if after > 0 {
		seen["program with a report left"]++
	}
	if kinds["reassign"] && kinds["sessionTop"] {
		seen["program with a reassignment and a parameter Session"]++
	}
	for _, f := range leanmodel.Features(p) {
		if strings.HasPrefix(f, "call ") || f == "if" || f == "if else" || f == "if without else" || f == "nested if" {
			seen[f]++
		}
	}
}

func countPaths(seen map[string]int, paths, readOnce, touched int) {
	if readOnce > 0 {
		seen["program with a path that reads each value once"]++
	}
	if readOnce < paths {
		seen["program with a path that reuses"]++
	}
	if readOnce == paths {
		seen["program with no path that reuses"]++
	}
	if touched > 0 {
		seen["program with such a path that the fix changes"]++
	}
}

var leanFixFloors = map[string]int{
	"program with edit reassign":                          120,
	"program with edit sessionAfter":                      300,
	"program with edit sessionAfterReassigned":            40,
	"program with edit sessionTop":                        350,
	"program with a reassignment and a parameter Session": 90,
	"program with a path that reads each value once":      55,
	"program with a path that reuses":                     470,
	"program with no path that reuses":                    25,
	"program with such a path that the fix changes":       25,
	"program with no report":                              25,
	"program with every report removed":                   350,
	"program with some reports removed":                   90,
	"program with no report removed":                      30,
	"program with a report left":                          120,
	"if":                                                  300,
	"if else":                                             220,
	"if without else":                                     230,
	"nested if":                                           180,
	"call Count":                                          160,
	"call Create":                                         160,
	"call Delete":                                         160,
	"call Find":                                           160,
	"call First":                                          160,
	"call Group":                                          250,
	"call Joins":                                          240,
	"call Limit":                                          250,
	"call Order":                                          260,
	"call Scan":                                           160,
	"call Select":                                         250,
	"call Take":                                           170,
	"call Unscoped":                                       260,
	"call Update":                                         170,
	"call Where":                                          260,
}
