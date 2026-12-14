package gormreuse_test

import (
	"go/ast"
	"go/token"
)

// enclosingFuncName returns the name of the function declaration in files that
// contains pos, or "" if none does.
//
//declscope:shared // analyzer and golden tests find a diagnostic's function
func enclosingFuncName(files []*ast.File, pos token.Pos) string {
	for _, f := range files {
		for _, decl := range f.Decls {
			if fd, ok := decl.(*ast.FuncDecl); ok && fd.Pos() <= pos && pos < fd.End() {
				return fd.Name.Name
			}
		}
	}
	return ""
}
