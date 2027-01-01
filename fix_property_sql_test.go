//declscope:namespace fixProperty // one unit with fix_property_test.go, whose generator it uses

package gormreuse_test

import (
	"encoding/json"
	"fmt"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"
)

const (
	// fixPropertySQLCount is how many functions a run has. They are the first
	// ones of TestPropertyFixSettles.
	fixPropertySQLCount = 1000
	// fixPropertySQLKnown is how many functions of a plain run lose a condition
	// that code outside a closure adds, as #463 explains.
	fixPropertySQLKnown = 18
)

// TestPropertyFixPreservesQueries runs the generated functions of
// TestPropertyFixSettles on real gorm, before and after one run of -fix, and
// compares the SQL of each query (#428). TestFixPropertyQueries in e2e/internal
// does the runs and says what must be the same. It is run with an overlay that
// holds the generated functions, so nothing is written to the checkout.
//
// FIX_PROPERTY_SEED runs it on other functions, without the floors and the cap.
func TestPropertyFixPreservesQueries(t *testing.T) {
	t.Parallel()
	counts := map[string]int{}
	progs, plain := fixPropertyPrograms(t, fixPropertySQLCount, map[string]int{})
	l := newFixPropertyLoader(t)
	wrong := l.checkSQL(t, progs, counts)
	for _, k := range slices.Sorted(maps.Keys(counts)) {
		t.Logf("%-40s %d", k, counts[k])
	}
	if plain {
		for what, floor := range fixPropertySQLFloors {
			if counts[what] < floor {
				t.Errorf("only %d of %q, and the floor is %d", counts[what], what, floor)
			}
		}
	}
	if len(wrong) == 0 || plain && len(wrong) <= fixPropertySQLKnown {
		return
	}
	var bad [][]*fixPropertyNode
	for _, i := range slices.Sorted(maps.Keys(wrong)) {
		bad = append(bad, progs[i])
	}
	t.Errorf("-fix changes the SQL of %d of %d functions, and a plain run has at most %d", len(bad), len(progs), fixPropertySQLKnown)
	small, why := fixPropertyShrink(bad[:min(len(bad), 5)], func(all [][]*fixPropertyNode) map[int]string {
		return l.checkSQL(t, all, map[string]int{})
	})
	bodies := fixPropertyBodies(fixPropertyRender(small), len(small))
	for i := range small {
		t.Errorf("%s\n\nbefore the fix:\n%s", why[i], bodies[i])
	}
}

// fixPropertySQLFloors are the least counts of a plain run.
var fixPropertySQLFloors = map[string]int{
	"functions that the fix changes": 250,
	"queries":                        50000,
	"runs that the fix changes":      1500,
	"runs where nothing leaks":       6000,
}

// fixPropertySQLResult is what TestFixPropertyQueries writes.
type fixPropertySQLResult struct {
	Counts map[string]int
	// Wrong says what is wrong with a function, by its index.
	Wrong map[int]string
}

// checkSQL runs -fix over the functions once, runs them on gorm, and returns
// what is wrong with each function, by its index.
func (l *fixPropertyLoader) checkSQL(t *testing.T, progs [][]*fixPropertyNode, counts map[string]int) map[int]string {
	t.Helper()
	source := fixPropertyRender(progs)
	pass := l.analyze(t, source, len(progs))
	if len(pass.errs) > 0 {
		t.Fatalf("the generated source does not compile:\n%s", strings.Join(pass.errs, "\n"))
	}

	e2e, err := filepath.Abs(filepath.Join("e2e", "internal"))
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	overlay := map[string]string{}
	add := func(at, name, content string) {
		file := filepath.Join(dir, name)
		if err := os.WriteFile(file, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
		overlay[filepath.Join(e2e, at)] = file
	}
	var table strings.Builder
	table.WriteString("\nvar Funcs = []func(db, db2 *gorm.DB, c func() bool){")
	for i := range progs {
		fmt.Fprintf(&table, "f%d, ", i)
	}
	table.WriteString("}\n")
	for name, src := range map[string]string{
		"before":    fixPropertySQLRunnable(source),
		"reference": fixPropertySQLReference(fixPropertySQLRunnable(source)),
		"after":     fixPropertySQLRunnable(pass.fixed),
	} {
		add(filepath.Join("fixprop", name, "p.go"), name+".go", src+table.String())
	}
	add("fix_property_generated_test.go", "generated_test.go", `package internal

import (
	after "github.com/mpyw/gormreuse/e2e/internal/fixprop/after"
	before "github.com/mpyw/gormreuse/e2e/internal/fixprop/before"
	reference "github.com/mpyw/gormreuse/e2e/internal/fixprop/reference"
)

func init() {
	fixPropertyBefore, fixPropertyReference, fixPropertyAfter = before.Funcs, reference.Funcs, after.Funcs
}
`)
	overlayJSON, err := json.Marshal(map[string]any{"Replace": overlay})
	if err != nil {
		t.Fatal(err)
	}
	overlayFile, resultFile := filepath.Join(dir, "overlay.json"), filepath.Join(dir, "result.json")
	if err := os.WriteFile(overlayFile, overlayJSON, 0o644); err != nil {
		t.Fatal(err)
	}

	// vet reads the directories of the packages, which the overlay cannot give it.
	cmd := exec.Command("go", "test", "-count=1", "-vet=off", "-overlay="+overlayFile, "-run=^TestFixPropertyQueries$", ".")
	cmd.Dir = e2e
	cmd.Env = append(os.Environ(), "FIX_PROPERTY_RESULT="+resultFile)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("the generated functions do not run: %v\n%s", err, out[:min(len(out), 4000)])
	}
	resultJSON, err := os.ReadFile(resultFile)
	if err != nil {
		t.Fatal(err)
	}
	var result fixPropertySQLResult
	if err := json.Unmarshal(resultJSON, &result); err != nil {
		t.Fatal(err)
	}
	maps.Copy(counts, result.Counts)
	for i, w := range result.Wrong {
		result.Wrong[i] = w + "\n\nafter the fix:\n" + pass.fixedBodies[i]
	}
	return result.Wrong
}

var (
	// fixPropertySQLDest gives each finisher a destination, and each chain a
	// condition that the SQL shows.
	fixPropertySQLDest = strings.NewReplacer(
		".Find(nil)", ".Find(&[]Model{})", ".First(nil)", ".First(&Model{})", ".Count(nil)", ".Count(new(int64))",
		`.Joins("a")`, `.Joins("JOIN a")`,
		// A Limit has no name, and a later one replaces it, so a Where stands for it.
		`.Limit(1)`, `.Where("a")`)
	fixPropertySQLGo      = regexp.MustCompile(`(?m)^(\t*)go `)
	fixPropertySQLLine    = regexp.MustCompile(`(?m)^.*// (s\d+)$`)
	fixPropertySQLName    = regexp.MustCompile(`("|JOIN )[af]"`)
	fixPropertySQLDiscard = regexp.MustCompile(`(?m)^(\t*)(\w+)((?:\.(?:Where|Order|Joins)\([^()]*\))+ // s\d+)$`)
	fixPropertySQLRead    = regexp.MustCompile(`\b(db2?|(?:v|p|tx)\d+)\.`)
)

// fixPropertySQLRunnable makes generated code run on gorm. Each condition gets
// a name of its own, so that the SQL says which statement it comes from. A
// goroutine runs at once to its end, which is one of the orders that Go allows,
// so that two runs build the same SQL.
func fixPropertySQLRunnable(source string) string {
	source = fixPropertySQLDest.Replace(source)
	source = fixPropertySQLGo.ReplaceAllString(source, "$1")
	source = fixPropertySQLLine.ReplaceAllStringFunc(source, func(line string) string {
		mark, n := fixPropertySQLLine.FindStringSubmatch(line)[1], 0
		return fixPropertySQLName.ReplaceAllStringFunc(line, func(name string) string {
			n++
			return fmt.Sprintf(`%s%s_%d"`, name[:len(name)-2], mark, n)
		})
	})
	return source + "\ntype Model struct{ ID uint }\n"
}

// fixPropertySQLReference makes runnable code share no Statement: each use of a
// value works on a copy. A discarded chain is assigned to its variable, for its
// condition is meant for the later queries of the variable.
func fixPropertySQLReference(source string) string {
	source = fixPropertySQLDiscard.ReplaceAllString(source, "$1$2 = $2$3")
	source = fixPropertySQLRead.ReplaceAllString(source, "fork($1).")
	return source + "\nfunc fork(v *gorm.DB) *gorm.DB { return v.Session(&gorm.Session{}) }\n"
}
