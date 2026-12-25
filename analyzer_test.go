package gormreuse_test

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"golang.org/x/tools/go/analysis/analysistest"

	"github.com/mpyw/gormreuse"
	"github.com/mpyw/gormreuse/internal/goldentest"
)

// analyzerSkipped are the package directories of testdata/src whose `// want`
// comments TestAnalyzer does not check, with the reason.
var analyzerSkipped = map[string]string{
	"gorm.io":          "the gorm stub",
	"github.com":       "stubs of other modules",
	"fakegorm":         "a dependency of the gormreuse fixtures, with no diagnostics of its own",
	"linedirectivedep": "a dependency of the linedirective fixtures, with no diagnostics of its own",
	"ormydep":          "a dependency of the ormyfork fixtures, with no diagnostics of its own",
	"panicguard":       "TestPanicInjection checks the diagnostics of each injected panic",
	"ignoretests":      "a want comment cannot say which variant reports; TestIgnoreFixWithTestFiles checks each variant",
	"paramvariants":    "a want comment cannot say which variant reports; TestInferredParamVariants checks each variant",
}

// TestAnalyzer checks the `// want` comments of every package directory of
// testdata/src but those in analyzerSkipped, so a new fixture package is
// checked without a change here (#351). The tests of a package's other
// behaviour, such as its suggested fixes, run it again. cgofile is skipped when
// cgo is not available (see cgoUnavailable).
func TestAnalyzer(t *testing.T) {
	t.Parallel()
	testdata := analysistest.TestData()
	entries, err := os.ReadDir(filepath.Join(testdata, "src"))
	if err != nil {
		t.Fatal(err)
	}
	var pkgs []string
	for _, e := range entries {
		if e.IsDir() && analyzerSkipped[e.Name()] == "" {
			pkgs = append(pkgs, e.Name())
		}
	}
	if !slices.Contains(pkgs, "gormreuse") {
		t.Fatalf("packages = %v, want gormreuse among them", pkgs)
	}
	for _, pkg := range pkgs {
		t.Run(pkg, func(t *testing.T) {
			t.Parallel()
			if pkg == "cgofile" {
				if reason := cgoUnavailable(); reason != "" {
					t.Skip(reason)
				}
			}
			analysistest.Run(t, testdata, gormreuse.Analyzer, pkg)
		})
	}
}

// TestCgoFileHasNoFixes checks that the diagnostics in a cgo package carry no
// suggested fix (#346). The fix's offsets are offsets in cmd/cgo's output,
// while -json names the user's file, so a consumer that applied them would
// corrupt it.
func TestCgoFileHasNoFixes(t *testing.T) {
	t.Parallel()
	if reason := cgoUnavailable(); reason != "" {
		t.Skip(reason)
	}
	results := analysistest.Run(goldentest.NoopT{}, analysistest.TestData(), gormreuse.Analyzer, "cgofile")
	reports := 0
	for _, result := range results {
		if result.Err != nil {
			t.Fatalf("analyze: %v", result.Err)
		}
		for _, diag := range result.Diagnostics {
			reports++
			if len(diag.SuggestedFixes) > 0 {
				t.Errorf("%s: %s has a suggested fix", result.Pass.Fset.Position(diag.Pos), diag.Message)
			}
		}
	}
	if reports == 0 {
		t.Error("no diagnostics in cgofile")
	}
}

// TestIgnoreFixWithTestFiles checks that an unused ignore in a non-test file
// of a package with test files is reported only by the test variant, without a
// fix, while one in a test file gets the fix (#248). The variant without the
// test files leaves it to the test variant, so the ignore in needed.go, which
// only the test variant needs, is reported by neither, and both variants run
// clean once the unused ignores are gone (#348). A want comment cannot say
// which variant reports, so the test runs without them.
func TestIgnoreFixWithTestFiles(t *testing.T) {
	t.Parallel()
	results := analysistest.Run(goldentest.NoopT{}, analysistest.TestData(), gormreuse.Analyzer, "ignoretests")
	got := map[string][]string{} // By variant: "test" or "base"
	for _, result := range results {
		if result.Err != nil {
			t.Fatalf("analyze: %v", result.Err)
		}
		variant := "base"
		for _, f := range result.Pass.Files {
			if strings.HasSuffix(result.Pass.Fset.Position(f.Pos()).Filename, "_test.go") {
				variant = "test"
			}
		}
		for _, diag := range result.Diagnostics {
			at := result.Pass.Fset.Position(diag.Pos)
			got[variant] = append(got[variant], fmt.Sprintf("%s:%d: %s (fix: %v)", filepath.Base(at.Filename), at.Line, diag.Message, len(diag.SuggestedFixes) > 0))
		}
	}
	want := map[string][]string{
		"test": {
			"code.go:11: unused gormreuse:ignore directive (fix: false)",
			"code_test.go:9: unused gormreuse:ignore directive (fix: true)",
		},
	}
	for _, variant := range []string{"base", "test"} {
		if !slices.Equal(got[variant], want[variant]) {
			t.Errorf("%s variant: diagnostics = %q, want %q", variant, got[variant], want[variant])
		}
	}
}

// TestInferredParamVariants checks that a helper whose only mid-chain caller
// is in a test file is inferred immutable-param by the variant without the
// test file, and reported by the test variant, which sees that caller
// (#349). A want comment cannot say which variant reports, so the test runs
// without them.
func TestInferredParamVariants(t *testing.T) {
	t.Parallel()
	results := analysistest.Run(goldentest.NoopT{}, analysistest.TestData(), gormreuse.Analyzer, "paramvariants")
	got := map[string][]string{} // By variant: "test" or "base"
	for _, result := range results {
		if result.Err != nil {
			t.Fatalf("analyze: %v", result.Err)
		}
		variant := "base"
		for _, f := range result.Pass.Files {
			if strings.HasSuffix(result.Pass.Fset.Position(f.Pos()).Filename, "_test.go") {
				variant = "test"
			}
		}
		for _, diag := range result.Diagnostics {
			at := result.Pass.Fset.Position(diag.Pos)
			got[variant] = append(got[variant], fmt.Sprintf("%s:%d", filepath.Base(at.Filename), at.Line))
		}
	}
	want := map[string][]string{"test": {"code.go:13"}}
	for _, variant := range []string{"base", "test"} {
		if !slices.Equal(got[variant], want[variant]) {
			t.Errorf("%s variant: diagnostics = %q, want %q", variant, got[variant], want[variant])
		}
	}
}

// TestParamFixWithTestFiles checks that a parameter root declared outside the
// test files of a package with test files gets the body Session in both
// variants of the package, so their fixes agree, while one declared in a test
// file may be inferred immutable-param, and is then not reported (#245,
// #349). A discarded statement on a parameter
// whose function returns a *gorm.DB gets no fix outside the test files: the
// variant without them cannot see whether every caller reads the result
// (#312).
func TestParamFixWithTestFiles(t *testing.T) {
	t.Parallel()
	results := analysistest.Run(t, analysistest.TestData(), gormreuse.Analyzer, "paramtests")
	seen := map[string]int{}
	for _, result := range results {
		for _, diag := range result.Diagnostics {
			name := filepath.Base(result.Pass.Fset.Position(diag.Pos).Filename)
			seen[name]++
			var text strings.Builder
			for _, fix := range diag.SuggestedFixes {
				for _, edit := range fix.TextEdits {
					text.Write(edit.NewText)
				}
			}
			got, want := text.String(), "tx = tx.Session(&gorm.Session{})"
			switch {
			case enclosingFuncName(result.Pass.Files, diag.Pos) == "paramTestsTenant":
				if got != "" {
					t.Errorf("%s: %s: fix inserts %q, want no fix", name, diag.Message, got)
				}
				continue
			}
			if !strings.Contains(got, want) {
				t.Errorf("%s: %s: fix inserts %q, want %q", name, diag.Message, got, want)
			}
		}
	}
	// The variant without the test files and the test variant both report
	// code.go. The helper in code_test.go is inferred immutable-param.
	if seen["code.go"] != 4 || seen["code_test.go"] != 0 {
		t.Errorf("diagnostics by file = %v, want 4 in code.go and none in code_test.go", seen)
	}
}

// TestLineDirective verifies that //line directives do not move ignore and
// pure directives, the generated-file skip, or the line keys of ignores
// (issues #151, #152, #153).
func TestLineDirective(t *testing.T) {
	t.Parallel()
	testdata := analysistest.TestData()
	analysistest.RunWithSuggestedFixes(t, testdata, gormreuse.Analyzer, "linedirective")
}

func TestSuggestedFixes(t *testing.T) {
	t.Parallel()
	testdata := analysistest.TestData()
	analysistest.RunWithSuggestedFixes(t, testdata, gormreuse.Analyzer, "gormreuse")
}

func TestSuggestedFixesWithImport(t *testing.T) {
	t.Parallel()
	testdata := analysistest.TestData()
	analysistest.RunWithSuggestedFixes(t, testdata, gormreuse.Analyzer, "noimport")
}

// TestSuggestedFixesWithAlias verifies the Session fix uses the file's local
// name for gorm (g.Session) under an aliased import, so the output compiles
// (issue #71, defect 3).
func TestSuggestedFixesWithAlias(t *testing.T) {
	t.Parallel()
	testdata := analysistest.TestData()
	analysistest.RunWithSuggestedFixes(t, testdata, gormreuse.Analyzer, "aliasimport")
}
