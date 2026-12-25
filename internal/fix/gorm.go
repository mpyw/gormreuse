package fix

import (
	"go/ast"
	"go/token"
	"go/types"
	"path"
	"strconv"

	"golang.org/x/tools/go/analysis"
	"golang.org/x/tools/go/ssa"

	"github.com/mpyw/gormreuse/internal/typeutil"
)

// gormNameAt returns the selector prefix that refers to gormPath, the import
// path of gorm or of a fork (see typeutil.GormPackagePath), at every one of
// positions in file: "gorm." for a plain import, "<alias>." for an
// aliased one, or "" for a dot import. Each name is resolved in the scope at
// the position, so a parameter or local variable named gorm that shadows the
// import there is seen (#200).
//
// When no import of the file can be used there, importName is the name of an
// import to add: "gorm", or "gormio", "gormio2" and so on when gorm is taken,
// such as by another package imported as gorm. For ormy the names are "ormy",
// "ormyio" and so on, so the fixes of a gorm value and of an ormy value in one
// file never add two imports under one name. A blank import has no usable
// name. The name must be free in the whole file, not only at positions: each
// diagnostic's fix asks for its own positions, and the driver applies them
// together, so a name that depended on them added the same import twice under
// two names (#378).
//
// In package gorm itself, Session needs no qualifier and no import, which
// would be an import cycle (#378).
//
//declscope:shared // session.go's sessionEdits qualifies each Session with it
func (g *Generator) gormNameAt(file *ast.File, gormPath string, positions []token.Pos) (qualifier, importName string) {
	if g.pass.Pkg.Path() == gormPath {
		return "", ""
	}
	resolvesAt := func(name string, want func(types.Object) bool) bool {
		for _, pos := range positions {
			_, obj := g.pass.Pkg.Scope().Innermost(pos).LookupParent(name, pos)
			if !want(obj) {
				return false
			}
		}
		return true
	}
	isGorm := func(pkg *types.Package) bool { return pkg != nil && pkg.Path() == gormPath }
	for _, imp := range file.Imports {
		pkgName := g.pass.TypesInfo.PkgNameOf(imp)
		if pkgName == nil || !isGorm(pkgName.Imported()) {
			continue
		}
		switch pkgName.Name() {
		case "_":
		case ".":
			if resolvesAt("Session", func(obj types.Object) bool { return obj != nil && isGorm(obj.Pkg()) }) {
				return "", ""
			}
		default:
			if resolvesAt(pkgName.Name(), func(obj types.Object) bool { return obj == pkgName }) {
				return pkgName.Name() + ".", ""
			}
		}
	}
	base := path.Base(gormPath)
	name := base
	for i := 1; !g.gormImportNameFree(file, name); i++ {
		name = base + "io"
		if i > 1 {
			name += strconv.Itoa(i)
		}
	}
	return name + ".", name
}

// gormImportNameFree reports whether name can be the name of an import added
// to file: no identifier in file is spelled name, and neither the package nor
// the file declares it.
func (g *Generator) gormImportNameFree(file *ast.File, name string) bool {
	if g.pass.Pkg.Scope().Lookup(name) != nil {
		return false
	}
	if scope := g.pass.TypesInfo.Scopes[file]; scope != nil && scope.Lookup(name) != nil {
		return false
	}
	free := true
	ast.Inspect(file, func(n ast.Node) bool {
		if id, ok := n.(*ast.Ident); ok && id.Name == name {
			free = false
		}
		return free
	})
	return free
}

// gormImportEdit adds an import of gormPath named name to file. A name other
// than the package's own, which is the last element of gormPath, is written
// as an alias.
//
//declscope:shared // session.go's sessionEdits adds the import with it
func gormImportEdit(file *ast.File, gormPath, name string) analysis.TextEdit {
	spec := strconv.Quote(gormPath)
	if name != path.Base(gormPath) {
		spec = name + " " + spec
	}

	// Find existing import declaration
	for _, decl := range file.Decls {
		genDecl, ok := decl.(*ast.GenDecl)
		if !ok || genDecl.Tok != token.IMPORT || len(genDecl.Specs) == 0 {
			continue
		}

		// Check if it's a grouped import: import ( ... )
		if genDecl.Lparen.IsValid() {
			// Grouped import - append after last spec
			lastSpec := genDecl.Specs[len(genDecl.Specs)-1]
			return analysis.TextEdit{
				Pos:     lastSpec.End(),
				End:     lastSpec.End(),
				NewText: []byte("\n\t" + spec),
			}
		}

		// Single import - add new import line after this declaration
		return analysis.TextEdit{
			Pos:     genDecl.End(),
			End:     genDecl.End(),
			NewText: []byte("\nimport " + spec),
		}
	}

	// No import declaration found - insert after package clause
	return analysis.TextEdit{
		Pos:     file.Name.End(),
		End:     file.Name.End(),
		NewText: []byte("\n\nimport " + spec),
	}
}

// isGormStateField reports whether fa takes the Error, RowsAffected or
// Statement field of a *gorm.DB.
//
//declscope:shared // change.go's changedElsewhere finds the reads of the root's state with it
func isGormStateField(fa *ssa.FieldAddr) bool {
	name := gormFieldName(fa)
	return name == "Error" || name == "RowsAffected" || name == "Statement"
}

// gormFieldName returns the name of the *gorm.DB field that fa takes, or ""
// when fa takes a field of another type.
//
//declscope:shared // change.go's finisherErrorChanges finds the reads of a query's Error with it
func gormFieldName(fa *ssa.FieldAddr) string {
	if !typeutil.IsGormDB(fa.X.Type()) {
		return ""
	}
	return fa.X.Type().Underlying().(*types.Pointer).Elem().Underlying().(*types.Struct).Field(fa.Field).Name()
}
