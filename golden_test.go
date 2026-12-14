package gormreuse_test

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"golang.org/x/tools/go/analysis/analysistest"
	"golang.org/x/tools/go/packages"

	"github.com/mpyw/gormreuse"
	"github.com/mpyw/gormreuse/internal/goldentest"
)

// goldenSkipped are the package directories of testdata/src that
// goldenPackages leaves out, with the reason.
var goldenSkipped = map[string]string{
	"gorm.io":    "the gorm stub",
	"github.com": "stubs of other modules",
	"converge":   "TestFixesConverge applies its fixes, type-checks the result and lints it again",
}

// goldenPackages returns the fixture packages of testdata/src whose
// suggested fixes TestGoldenFiles and TestGoldenFilesCompile check, sorted:
// every package directory but those in goldenSkipped. A new fixture package
// is checked without a change here. cgofile is left out when cgo is not
// available (see cgoUnavailable).
//
//declscope:shared // each_fix_test.go checks the fixes of the same packages
func goldenPackages(t *testing.T) []string {
	t.Helper()
	entries, err := os.ReadDir(filepath.Join(analysistest.TestData(), "src"))
	if err != nil {
		t.Fatal(err)
	}
	var pkgs []string
	for _, e := range entries {
		if !e.IsDir() || goldenSkipped[e.Name()] != "" {
			continue
		}
		if e.Name() == "cgofile" {
			if reason := cgoUnavailable(); reason != "" {
				t.Logf("leaving out cgofile: %s", reason)
				continue
			}
		}
		pkgs = append(pkgs, e.Name())
	}
	if !slices.Contains(pkgs, "gormreuse") {
		t.Fatalf("goldenPackages = %v, want gormreuse among them", pkgs)
	}
	return pkgs
}

// goldenFixtures returns the base names of the files of pkg in srcDir that
// have .golden and .diff files. In gormreuse every fixture has them, so a
// .diff also records that a fixture has no fix. In any other package only the
// files that a fix of run edits have them, test files included.
func goldenFixtures(t *testing.T, pkg, srcDir string, run *goldentest.Analysis) []string {
	t.Helper()
	if pkg != "gormreuse" {
		return run.FixedFiles(srcDir)
	}
	fixtures, err := goldentest.Fixtures(srcDir)
	if err != nil {
		t.Fatalf("Failed to list fixtures: %v", err)
	}
	if len(fixtures) == 0 {
		t.Fatalf("No fixtures found in %s", srcDir)
	}
	return fixtures
}

// TestGoldenFiles checks every committed .golden and .diff fixture of the
// goldenPackages against what the analyzer's suggested fixes produce now. A
// plain run never writes. Set GORMREUSE_UPDATE_GOLDEN=1 to regenerate the
// fixtures and delete orphaned ones, then review and commit the result
// (#203). Each package is analyzed once: a run per fixture repeated the
// analysis of the package and of all its dependencies (#195).
func TestGoldenFiles(t *testing.T) {
	testdata := analysistest.TestData()
	update := goldentest.Updating()
	for _, pkg := range goldenPackages(t) {
		t.Run(pkg, func(t *testing.T) {
			t.Parallel()
			srcDir := filepath.Join(testdata, "src", pkg)
			run, err := goldentest.Analyze(testdata, pkg, gormreuse.Analyzer)
			if err != nil {
				t.Fatalf("Failed to analyze the fixtures: %v", err)
			}
			fixtures := goldenFixtures(t, pkg, srcDir, run)

			orphans, err := goldentest.SyncOrphans(srcDir, fixtures, update)
			if err != nil {
				t.Fatalf("Failed to check orphaned fixtures: %v", err)
			}
			for _, path := range orphans {
				t.Errorf("%s has no source fixture, or its fixture has no fix.\nRun: %s\nThen review and commit the changes.", path, goldentest.UpdateCommand)
			}

			for _, filename := range fixtures {
				t.Run(filename, func(t *testing.T) {
					t.Parallel()
					srcPath := filepath.Join(srcDir, filename)
					stale, err := run.SyncFixture(srcPath, update)
					if err != nil {
						t.Fatalf("Failed to check fixtures for %s: %v", srcPath, err)
					}
					for _, path := range stale {
						t.Errorf("%s is missing or out of date.\nRun: %s\nThen review and commit the changes.", filepath.Base(path), goldentest.UpdateCommand)
					}
				})
			}
		})
	}
}

// TestGoldenFilesCompile type-checks the goldenPackages with every fixture
// replaced by its .golden, test files included, so a suggested fix that
// rewrites the wrong variable into a type error (`t = q.Where(...)` inside
// t.Run, issue #198) fails here. TestGoldenFiles and RunWithSuggestedFixes
// only compare text.
func TestGoldenFilesCompile(t *testing.T) {
	t.Parallel()
	testdata := analysistest.TestData()
	pkgs := goldenPackages(t)

	gopath := t.TempDir()
	if err := os.CopyFS(filepath.Join(gopath, "src"), os.DirFS(filepath.Join(testdata, "src"))); err != nil {
		t.Fatalf("copy testdata: %v", err)
	}
	swapped := 0
	for _, pkg := range pkgs {
		goldens, err := filepath.Glob(filepath.Join(testdata, "src", pkg, "*.go.golden"))
		if err != nil {
			t.Fatalf("list goldens: %v", err)
		}
		for _, path := range goldens {
			golden, err := os.ReadFile(path)
			if err != nil {
				t.Fatalf("read golden: %v", err)
			}
			name := strings.TrimSuffix(filepath.Base(path), ".golden")
			if err := os.WriteFile(filepath.Join(gopath, "src", pkg, name), golden, 0o644); err != nil {
				t.Fatalf("write golden: %v", err)
			}
			swapped++
		}
	}
	if swapped == 0 {
		t.Fatal("no .golden files in the golden packages")
	}

	loaded, err := packages.Load(&packages.Config{
		Mode:  packages.NeedName | packages.NeedTypes | packages.NeedSyntax | packages.NeedTypesInfo,
		Dir:   filepath.Join(gopath, "src"),
		Env:   append(os.Environ(), "GOPATH="+gopath, "GO111MODULE=off", "GOPROXY=off", "GOFLAGS="),
		Tests: true,
	}, pkgs...)
	if err != nil {
		t.Fatalf("load: %v", err)
	}
	packages.Visit(loaded, nil, func(p *packages.Package) {
		for _, e := range p.Errors {
			t.Errorf("golden output does not compile: %v", e)
		}
	})
}

// TestGoldenFilesE2E applies the suggested fixes to the E2E fixture package
// e2e/internal/fixsql/before and checks that each of its files other than
// doc.go has a counterpart in e2e/internal/fixsql/after (see e2eGoldenFileName)
// holding the result. The E2E tests run both packages against real GORM and
// compare the SQL they emit, so they check the fixes gormreuse suggests now
// (#199). A topic's cases go in a file of their own, so fixtures added together
// do not conflict. Its name matches goldentest.UpdateCommand, which rewrites
// the files like the other fixtures, and deletes a generated file whose source
// is gone.
func TestGoldenFilesE2E(t *testing.T) {
	t.Parallel()
	beforeDir := filepath.Join("e2e", "internal", "fixsql", "before")
	afterDir := filepath.Join("e2e", "internal", "fixsql", "after")
	names, err := e2eGoldenFiles(beforeDir)
	if err != nil {
		t.Fatalf("list fixtures: %v", err)
	}

	// The fixtures import gorm.io/gorm, which the analysis loads from the stub
	// in testdata. The package is analyzed once, with every file.
	gopath := t.TempDir()
	if err := os.CopyFS(filepath.Join(gopath, "src", "gorm.io", "gorm"),
		os.DirFS(filepath.Join(analysistest.TestData(), "src", "gorm.io", "gorm"))); err != nil {
		t.Fatalf("copy gorm stub: %v", err)
	}
	pkgDir := filepath.Join(gopath, "src", "before")
	if err := os.MkdirAll(pkgDir, 0o755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	for _, name := range names {
		src, err := os.ReadFile(filepath.Join(beforeDir, name))
		if err != nil {
			t.Fatalf("read fixture: %v", err)
		}
		if err := os.WriteFile(filepath.Join(pkgDir, name), src, 0o644); err != nil {
			t.Fatalf("write fixture: %v", err)
		}
	}
	run, err := goldentest.Analyze(gopath, "before", gormreuse.Analyzer)
	if err != nil {
		t.Fatalf("analyze: %v", err)
	}

	for _, name := range names {
		src, fixed, err := run.ApplyFixes(filepath.Join(pkgDir, name))
		if err != nil {
			t.Fatalf("apply fixes to %s: %v", name, err)
		}
		if bytes.Equal(src, fixed) {
			t.Errorf("the suggested fixes did not change %s", name)
		}
		header := "// Code generated from ../before/" + name + " by TestGoldenFilesE2E in the main module. DO NOT EDIT.\n\n"
		want := append([]byte(header), bytes.Replace(fixed, []byte("package before"), []byte("package after"), 1)...)
		afterPath := filepath.Join(afterDir, e2eGoldenFileName(name))
		if goldentest.Updating() {
			if err := os.WriteFile(afterPath, want, 0o644); err != nil {
				t.Fatalf("write %s: %v", afterPath, err)
			}
			continue
		}
		got, err := os.ReadFile(afterPath)
		if err != nil || !bytes.Equal(got, want) {
			t.Errorf("%s is missing or out of date.\nRun: %s\nThen review and commit the changes.", afterPath, goldentest.UpdateCommand)
		}
	}

	generated, err := e2eGoldenFiles(afterDir)
	if err != nil {
		t.Fatalf("list generated files: %v", err)
	}
	for _, name := range generated {
		if slices.ContainsFunc(names, func(src string) bool { return e2eGoldenFileName(src) == name }) {
			continue
		}
		afterPath := filepath.Join(afterDir, name)
		if !goldentest.Updating() {
			t.Errorf("%s has no source in %s.\nRun: %s\nThen review and commit the changes.", afterPath, beforeDir, goldentest.UpdateCommand)
			continue
		}
		if err := os.Remove(afterPath); err != nil {
			t.Fatalf("remove %s: %v", afterPath, err)
		}
	}
}

// e2eGoldenFileName is the name in fixsql/after of the file generated from
// the file name of fixsql/before: after.go for before.go, the same name for
// any other.
func e2eGoldenFileName(name string) string {
	if name == "before.go" {
		return "after.go"
	}
	return name
}

// e2eGoldenFiles returns the base names of the .go files in dir other than
// doc.go, which holds only the package comment.
func e2eGoldenFiles(dir string) ([]string, error) {
	matches, err := filepath.Glob(filepath.Join(dir, "*.go"))
	if err != nil {
		return nil, err
	}
	var names []string
	for _, m := range matches {
		if name := filepath.Base(m); name != "doc.go" && !strings.HasSuffix(name, "_test.go") {
			names = append(names, name)
		}
	}
	return names, nil
}

// TestEveryDiagnosticCarriesFix requires every diagnostic in
// fix_every_diagnostic.go to carry the fix of its root, the same fix on each.
// An editor offers a quick fix only on the diagnostic that carries it (#246).
// A root with an ignored diagnostic gets no fix (#312).
func TestEveryDiagnosticCarriesFix(t *testing.T) {
	t.Parallel()
	results := analysistest.Run(goldentest.NoopT{}, analysistest.TestData(), gormreuse.Analyzer, "gormreuse")
	if len(results) != 1 || results[0].Err != nil {
		t.Fatalf("analysis failed: %v", results)
	}
	fset := results[0].Pass.Fset
	fixes := map[string][]string{} // function name -> rendered fix of each diagnostic
	for _, diag := range results[0].Diagnostics {
		at := fset.Position(diag.Pos)
		if filepath.Base(at.Filename) != "fix_every_diagnostic.go" {
			continue
		}
		if len(diag.SuggestedFixes) == 0 {
			t.Errorf("%s: the diagnostic has no fix", at)
			continue
		}
		var b strings.Builder
		for _, e := range diag.SuggestedFixes[0].TextEdits {
			fmt.Fprintf(&b, "%d-%d %q;", e.Pos, e.End, e.NewText)
		}
		fn := enclosingFuncName(results[0].Pass.Files, diag.Pos)
		fixes[fn] = append(fixes[fn], b.String())
	}
	want := map[string]int{"fixEveryReuse": 2}
	for fn, n := range want {
		got := fixes[fn]
		if len(got) != n {
			t.Errorf("%s: %d diagnostics with a fix, want %d", fn, len(got), n)
			continue
		}
		for _, f := range got[1:] {
			if f != got[0] {
				t.Errorf("%s: the diagnostics carry different fixes:\n%s\n%s", fn, got[0], f)
			}
		}
	}
}
