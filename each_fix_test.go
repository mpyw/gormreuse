package gormreuse_test

import (
	"cmp"
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"go/types"
	"os"
	"runtime"
	"slices"
	"sync"
	"testing"

	"golang.org/x/tools/go/analysis"
	"golang.org/x/tools/go/analysis/analysistest"

	"github.com/mpyw/gormreuse"
	"github.com/mpyw/gormreuse/internal/goldentest"
)

// TestEachFixCompiles applies the suggested fix of each diagnostic in the
// goldenPackages and in converge on its own, and type-checks the package. An
// editor applies one quick fix at a time, so a fix must not rely on an edit,
// such as the gorm import, that only another diagnostic's fix carries (#200).
// TestGoldenFilesCompile checks all fixes applied together. Each variant of a
// package with test files is checked with its own files.
func TestEachFixCompiles(t *testing.T) {
	t.Parallel()
	checked := 0
	for _, pkg := range append(goldenPackages(t), "converge") {
		results := analysistest.Run(goldentest.NoopT{}, analysistest.TestData(), gormreuse.Analyzer, pkg)
		if len(results) == 0 {
			t.Fatalf("%s: analysis loaded no package", pkg)
		}
		for _, result := range results {
			if result.Err != nil {
				t.Fatalf("%s: analysis failed: %v", pkg, result.Err)
			}
			checked += eachFixCheck(t, result.Pass, result.Diagnostics)
		}
	}
	if checked == 0 {
		t.Fatal("no diagnostic in the fixtures has a fix")
	}
}

// eachFixCheck type-checks pass's package once for each of diags that has a
// fix, with only that fix applied, and returns how many it checked.
func eachFixCheck(t *testing.T, pass *analysis.Pass, diags []analysis.Diagnostic) int {
	t.Helper()
	// A fix may add the gorm import to a package that reaches gorm only through
	// another package (noimport), so the imports are searched transitively.
	importable := map[string]*types.Package{}
	var add func(pkgs []*types.Package)
	add = func(pkgs []*types.Package) {
		for _, pkg := range pkgs {
			if importable[pkg.Path()] == nil {
				importable[pkg.Path()] = pkg
				add(pkg.Imports())
			}
		}
	}
	add(pass.Pkg.Imports())
	importer := eachFixImporter(func(path string) (*types.Package, error) {
		if pkg := importable[path]; pkg != nil {
			return pkg, nil
		}
		return nil, fmt.Errorf("%s is not imported by the fixtures", path)
	})

	// The unchanged files are parsed once and shared by every check. go/types
	// does not modify the syntax it checks, so the checks run in parallel.
	fset := token.NewFileSet()
	var unchanged []*ast.File
	for _, f := range pass.Files {
		parsed, err := parser.ParseFile(fset, pass.Fset.File(f.Pos()).Name(), nil, 0)
		if err != nil {
			t.Fatal(err)
		}
		unchanged = append(unchanged, parsed)
	}

	var wg sync.WaitGroup
	sem := make(chan struct{}, runtime.GOMAXPROCS(0))
	checked := 0
	for _, diag := range diags {
		if len(diag.SuggestedFixes) == 0 {
			continue
		}
		checked++
		wg.Go(func() {
			sem <- struct{}{}
			defer func() { <-sem }()
			at := pass.Fset.Position(diag.Pos)
			files, err := eachFixApply(fset, pass.Fset, unchanged, diag.SuggestedFixes[0].TextEdits)
			if err != nil {
				t.Errorf("%s: the fix does not parse: %v", at, err)
				return
			}
			conf := types.Config{Importer: importer, FakeImportC: true}
			if _, err := conf.Check(pass.Pkg.Path(), fset, files, nil); err != nil {
				t.Errorf("%s: this diagnostic's fix alone does not compile: %v", at, err)
			}
		})
	}
	wg.Wait()
	return checked
}

// eachFixApply returns the files of unchanged, parsed into fset, with edits
// applied. editFset holds the edits' positions. A fix may edit a file other
// than the diagnostic's, so each edit is applied to the file it targets.
func eachFixApply(fset, editFset *token.FileSet, unchanged []*ast.File, edits []analysis.TextEdit) ([]*ast.File, error) {
	edits = slices.Clone(edits)
	slices.SortFunc(edits, func(a, b analysis.TextEdit) int { return cmp.Compare(b.Pos, a.Pos) })
	fixedFiles := map[string][]byte{}
	for _, e := range edits {
		name := editFset.File(e.Pos).Name()
		fixed, ok := fixedFiles[name]
		if !ok {
			var err error
			if fixed, err = os.ReadFile(name); err != nil {
				return nil, err
			}
		}
		start, end := editFset.Position(e.Pos).Offset, editFset.Position(e.End).Offset
		fixedFiles[name] = slices.Concat(fixed[:start], e.NewText, fixed[end:])
	}

	files := slices.Clone(unchanged)
	for i, f := range files {
		fixed, ok := fixedFiles[fset.File(f.Pos()).Name()]
		if !ok {
			continue
		}
		parsed, err := parser.ParseFile(fset, fset.File(f.Pos()).Name(), fixed, 0)
		if err != nil {
			return nil, err
		}
		files[i] = parsed
	}
	return files, nil
}

// eachFixImporter imports a package by calling the function.
type eachFixImporter func(path string) (*types.Package, error)

func (f eachFixImporter) Import(path string) (*types.Package, error) { return f(path) }
