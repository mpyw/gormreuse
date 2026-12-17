package internal

import (
	"go/ast"
	"go/parser"
	"go/token"
	"io/fs"
	"path/filepath"
	"strings"
	"testing"
)

// TestNoSiteWithoutFuncVarsByAccident keeps every call-site read resolving
// calls through package-level function variables (#183, #293). It fails on a
// call to SiteOf or EachSite with a zero FuncVars literal in non-test code
// under internal/. A read that cannot reach the FuncVars says so by calling
// callsite.SiteOfWithoutFuncVars, which is the only function allowed below.
func TestNoSiteWithoutFuncVarsByAccident(t *testing.T) {
	t.Parallel()
	allowed := map[string]bool{
		"ssa/callsite/site.go:SiteOfWithoutFuncVars": true,
	}
	fset := token.NewFileSet()
	err := filepath.WalkDir(".", func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || !strings.HasSuffix(path, ".go") || strings.HasSuffix(path, "_test.go") {
			return err
		}
		file, err := parser.ParseFile(fset, path, nil, 0)
		if err != nil {
			return err
		}
		for _, decl := range file.Decls {
			fd, ok := decl.(*ast.FuncDecl)
			if !ok || allowed[filepath.ToSlash(path)+":"+fd.Name.Name] {
				continue
			}
			ast.Inspect(fd, func(n ast.Node) bool {
				call, ok := n.(*ast.CallExpr)
				if !ok || len(call.Args) < 2 {
					return true
				}
				var name string
				switch fun := call.Fun.(type) {
				case *ast.Ident:
					name = fun.Name
				case *ast.SelectorExpr:
					name = fun.Sel.Name
				}
				if !funcVarsGuardIsZero(call.Args[1]) || name != "SiteOf" && name != "EachSite" {
					return true
				}
				t.Errorf("%s: %s in %s gets the zero FuncVars; pass the package's FuncVars or call SiteOfWithoutFuncVars",
					fset.PositionFor(call.Pos(), false), name, fd.Name.Name)
				return true
			})
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
}

// funcVarsGuardIsZero reports whether arg spells the zero FuncVars:
// FuncVars{}, callsite.FuncVars{}, or {} with the type left out (Go 1.28,
// #446). arg is the FuncVars parameter, so a literal without a type has that
// type.
func funcVarsGuardIsZero(arg ast.Expr) bool {
	lit, ok := arg.(*ast.CompositeLit)
	if !ok || len(lit.Elts) > 0 {
		return false
	}
	switch typ := lit.Type.(type) {
	case nil:
		return true
	case *ast.Ident:
		return typ.Name == "FuncVars"
	case *ast.SelectorExpr:
		return typ.Sel.Name == "FuncVars"
	}
	return false
}

func TestFuncVarsGuardIsZero(t *testing.T) {
	t.Parallel()
	for src, want := range map[string]bool{
		"FuncVars{}":          true,
		"callsite.FuncVars{}": true,
		"FuncVars{table: t}":  false,
		"Other{}":             false,
		"vars":                false,
	} {
		arg, err := parser.ParseExpr(src)
		if err != nil {
			t.Fatal(err)
		}
		if got := funcVarsGuardIsZero(arg); got != want {
			t.Errorf("funcVarsGuardIsZero(%s) = %v, want %v", src, got, want)
		}
	}
	// SiteOf(instr, {}) from Go 1.28 on. The parser of an older Go cannot
	// read it, so the literal is built by hand.
	if !funcVarsGuardIsZero(&ast.CompositeLit{}) {
		t.Error("funcVarsGuardIsZero({}) = false, want true")
	}
}
