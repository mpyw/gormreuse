//go:build leanmodel

package gormreuse_test

import (
	"cmp"
	"encoding/json"
	"fmt"
	"os"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"testing"

	"github.com/mpyw/gormreuse/internal/leanmodel"
	"github.com/mpyw/gormreuse/internal/typeutil"
)

type leanFixTextEdit struct {
	offset int
	end    int
	text   string
}

type leanFixAnalyzed struct {
	reports map[int]map[string]bool
	// roots are the lines of the roots that the reuse reports of a line name.
	roots map[int][]int
	edits []leanFixTextEdit
}

var leanFixRootAt = regexp.MustCompile(`root at [^,:)]*:(\d+)`)

func leanFixAnalyze(t *testing.T, gopath string) leanFixAnalyzed {
	t.Helper()
	res := leanRun(t, gopath)
	fset := res.Pass.Fset
	out := leanFixAnalyzed{reports: leanReports(res), roots: map[int][]int{}}
	for _, d := range res.Diagnostics {
		line := fset.Position(d.Pos).Line
		if m := leanFixRootAt.FindStringSubmatch(d.Message); m != nil {
			root, _ := strconv.Atoi(m[1])
			out.roots[line] = append(out.roots[line], root)
		}
		for _, f := range d.SuggestedFixes {
			for _, e := range f.TextEdits {
				out.edits = append(out.edits, leanFixTextEdit{
					offset: fset.PositionFor(e.Pos, false).Offset,
					end:    fset.PositionFor(e.End, false).Offset,
					text:   string(e.NewText),
				})
			}
		}
	}
	// Each diagnostic's fix is complete on its own, so two fixes may carry the
	// same edit. The driver applies it once.
	slices.SortStableFunc(out.edits, leanFixLatestFirst)
	out.edits = slices.Compact(out.edits)
	return out
}

type leanFixLineOf []int

func newLeanFixLineOf(source string) leanFixLineOf {
	starts := []int{0}
	for i, c := range []byte(source) {
		if c == '\n' {
			starts = append(starts, i+1)
		}
	}
	return starts
}

func (l leanFixLineOf) at(offset int) int {
	n, _ := slices.BinarySearch(l, offset+1)
	return n
}

func leanFixLatestFirst(a, b leanFixTextEdit) int {
	return cmp.Or(cmp.Compare(b.offset, a.offset), cmp.Compare(a.end, b.end), cmp.Compare(a.text, b.text))
}

func leanFixApplyEdits(source string, edits []leanFixTextEdit) string {
	fixed := []byte(source)
	sorted := slices.Clone(edits)
	slices.SortStableFunc(sorted, leanFixLatestFirst)
	for _, e := range sorted {
		fixed = slices.Replace(fixed, e.offset, e.end, []byte(e.text)...)
	}
	return string(fixed)
}

func leanFixLineShift(source string, edits []leanFixTextEdit) func(line int) int {
	lines := strings.Split(source, "\n")
	starts := newLeanFixLineOf(source)
	sorted := slices.Clone(edits)
	slices.SortFunc(sorted, func(a, b leanFixTextEdit) int { return cmp.Compare(a.offset, b.offset) })
	added := make([]int, len(sorted)+1)
	for i, e := range sorted {
		added[i+1] = added[i] + strings.Count(e.text, "\n")
	}
	return func(line int) int {
		statementStart := starts[line-1] + len(lines[line-1]) - len(strings.TrimLeft(lines[line-1], "\t "))
		editsBefore, _ := slices.BinarySearchFunc(sorted, statementStart+1, func(e leanFixTextEdit, off int) int {
			return cmp.Compare(e.offset, off)
		})
		return line + added[editsBefore]
	}
}

type leanFixEdit struct {
	Kind  string `json:"kind"`
	ID    int    `json:"id"`
	Param int    `json:"param"`
}

func (e leanFixEdit) String() string {
	if e.Kind == "sessionTop" {
		return fmt.Sprintf("%s(param %d)", e.Kind, e.Param)
	}
	return fmt.Sprintf("%s(id %d)", e.Kind, e.ID)
}

func leanFixGoEdits(t *testing.T, line func(offset int) int, edits []leanFixTextEdit, idAt map[int]int, params []string) []string {
	t.Helper()
	var out []string
	for _, e := range leanFixGoFixEdits(t, line, edits, idAt, params) {
		out = append(out, e.String())
	}
	slices.Sort(out)
	return out
}

func leanFixGoFixEdits(t *testing.T, line func(offset int) int, edits []leanFixTextEdit, idAt map[int]int, params []string) []leanFixEdit {
	t.Helper()
	var out []leanFixEdit
	for _, e := range edits {
		if e.end != e.offset {
			t.Fatalf("the fix replaces text, and the model only inserts: %q", e.text)
		}
		l := line(e.offset)
		switch {
		case e.text == ".Session(&gorm.Session{})":
			out = append(out, leanFixEdit{Kind: "sessionAfter", ID: idAt[l]})
		case strings.HasSuffix(e.text, " = ") && !strings.Contains(e.text, "Session"):
			out = append(out, leanFixEdit{Kind: "reassign", ID: idAt[l]})
		default:
			found := false
			for i, name := range params {
				if strings.HasPrefix(e.text, name+" = "+name+".Session(&gorm.Session{})") {
					out = append(out, leanFixEdit{Kind: "sessionTop", Param: i})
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

const leanFixSeed uint64 = 1

const leanFixCount = 1500

func TestLeanFix(t *testing.T) {
	t.Run("no merge", leanFixFlat)
	t.Run("merge after an if", leanFixMerge)
	t.Run("a merged root needs a second pass", leanFixSecondPass)
}

func leanFixFlat(t *testing.T) {
	seed, count := leanFixSeed, leanFixCount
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
	a := leanFixAnalyze(t, leanWritePackage(t, rendered.Source))
	fixed := leanFixApplyEdits(rendered.Source, a.edits)
	b := leanFixAnalyze(t, leanWritePackage(t, fixed))
	shift := leanFixLineShift(rendered.Source, a.edits)
	lines := newLeanFixLineOf(rendered.Source)
	source := strings.Split(rendered.Source, "\n")

	requests := make([]map[string]any, len(progs))
	for i, p := range progs {
		requests[i] = map[string]any{"fn": "fix", "prog": p.JSON()}
	}
	answers := leanmodel.Ask(t, requests)

	leanFixCheckFinishers(t)

	var mismatches []string
	seen := map[string]int{}
	for i, p := range progs {
		var fix struct {
			Family   bool          `json:"family"`
			Cover    bool          `json:"cover"`
			Paths    int           `json:"paths"`
			ReadOnce int           `json:"readOnce"`
			Touched  int           `json:"touched"`
			Edits    []leanFixEdit `json:"edits"`
			Verdict  []struct {
				Kind string `json:"kind"`
				ID   int    `json:"id"`
			} `json:"verdict"`
		}
		if err := json.Unmarshal(answers[i], &fix); err != nil {
			t.Fatal(err)
		}
		if !fix.Family {
			t.Fatalf("%s is not a program that the theorems about the fix are about:\n%s", p.Name, leanNumbered(source, p.First, p.Last))
		}
		if !fix.Cover {
			t.Fatalf("%s has a join that none of its edges reaches, and Run needs every join covered", p.Name)
		}
		var want []string
		for _, e := range fix.Edits {
			want = append(want, e.String())
		}
		slices.Sort(want)

		var mine []leanFixTextEdit
		for _, e := range a.edits {
			if l := lines.at(e.offset); l >= p.First && l <= p.Last {
				mine = append(mine, e)
			}
		}
		have := leanFixGoEdits(t, lines.at, mine, idAt, []string{"db", "db2"})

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

		leanFixCountShapes(seen, p, fix.Edits, before, after)
		leanFixCountPaths(seen, fix.Paths, fix.ReadOnce, fix.Touched)
		if !slices.Equal(want, have) || !leanSameSet(wantReports, haveReports) {
			mismatches = append(mismatches, fmt.Sprintf("%s\nmodel edits:    %v\nanalyzer edits: %v\nmodel reports after:    %v\nanalyzer reports after: %v\n%s",
				p.Name, want, have, leanKeys(wantReports), leanKeys(haveReports), leanNumbered(source, p.First, p.Last)))
		}
	}
	for _, k := range leanKeys(leanSetOf(seen)) {
		t.Logf("%-52s %d", k, seen[k])
	}
	if seed == leanFixSeed && count == leanFixCount {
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

func leanFixCheckFinishers(t *testing.T) {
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

func leanFixCountShapes(seen map[string]int, p *leanmodel.Prog, edits []leanFixEdit, before, after int) {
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

func leanFixCountPaths(seen map[string]int, paths, readOnce, touched int) {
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
