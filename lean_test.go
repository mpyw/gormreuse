//go:build leanmodel

// The helpers here serve every test that holds the analyzer to the Lean model
// in proof/: lean_reuse_test.go for the verdict, and lean_fix_test.go and
// lean_fix_merge_test.go for the suggested fix.
//
//declscope:shared // the verdict and the fix tests both run the analyzer through these

package gormreuse_test

import (
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"

	"golang.org/x/tools/go/analysis/analysistest"

	"github.com/mpyw/gormreuse"
)

// leanRecorder collects what analysistest would have failed the test with.
//
//declscope:private // only leanRun reads it
type leanRecorder struct{ messages []string }

func (r *leanRecorder) Errorf(format string, args ...any) {
	r.messages = append(r.messages, fmt.Sprintf(format, args...))
}
func (r *leanRecorder) Error(args ...any) { r.messages = append(r.messages, fmt.Sprint(args...)) }
func (r *leanRecorder) Fatal(args ...any) { r.messages = append(r.messages, fmt.Sprint(args...)) }
func (r *leanRecorder) Fatalf(f string, a ...any) {
	r.messages = append(r.messages, fmt.Sprintf(f, a...))
}
func (r *leanRecorder) Helper()             {}
func (r *leanRecorder) Log(...any)          {}
func (r *leanRecorder) Logf(string, ...any) {}

// leanKindOf says which kind of report of the Lean model a diagnostic is.
//
//declscope:private // only leanReports reads it
func leanKindOf(msg string) string {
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

// leanWritePackage writes source as package lean of a new GOPATH, beside the
// gorm stub of testdata, and returns the GOPATH.
func leanWritePackage(t *testing.T, source string) string {
	t.Helper()
	gopath := t.TempDir()
	gorm := filepath.Join(analysistest.TestData(), "src", "gorm.io")
	if err := os.CopyFS(filepath.Join(gopath, "src", "gorm.io"), os.DirFS(gorm)); err != nil {
		t.Fatal(err)
	}
	pkgDir := filepath.Join(gopath, "src", "lean")
	if err := os.MkdirAll(pkgDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(pkgDir, "p.go"), []byte(source), 0o644); err != nil {
		t.Fatal(err)
	}
	return gopath
}

// leanRun runs the analyzer on package lean of gopath. The generated package
// has no want comments, so analysistest's complaints about unexpected
// diagnostics are dropped, and any other complaint fails the test.
func leanRun(t *testing.T, gopath string) *analysistest.Result {
	t.Helper()
	rec := &leanRecorder{}
	results := analysistest.Run(rec, gopath, gormreuse.Analyzer, "lean")
	if len(results) != 1 || results[0].Err != nil {
		t.Fatalf("the analyzer did not run: %v %v", results, rec.messages)
	}
	for _, m := range rec.messages {
		if !strings.Contains(m, "unexpected diagnostic") && !strings.Contains(m, "unexpected fact") {
			t.Fatalf("the generated package does not load: %s", m)
		}
	}
	return results[0]
}

// leanReports is the kinds of the analyzer's reports, by line.
func leanReports(res *analysistest.Result) map[int]map[string]bool {
	out := map[int]map[string]bool{}
	for _, d := range res.Diagnostics {
		line := res.Pass.Fset.Position(d.Pos).Line
		if out[line] == nil {
			out[line] = map[string]bool{}
		}
		out[line][leanKindOf(d.Message)] = true
	}
	return out
}

func leanSameSet(a, b map[string]bool) bool {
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

func leanKeys(m map[string]bool) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}

func leanNumbered(lines []string, first, last int) string {
	var b strings.Builder
	for i := first; i <= last; i++ {
		fmt.Fprintf(&b, "%4d  %s\n", i, lines[i-1])
	}
	return b.String()
}

func leanSetOf(m map[string]int) map[string]bool {
	out := make(map[string]bool, len(m))
	for k := range m {
		out[k] = true
	}
	return out
}
