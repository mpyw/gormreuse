package fix

import (
	"cmp"
	"go/ast"
	"go/parser"
	"go/token"
	"go/types"
	"strings"
	"testing"

	"golang.org/x/tools/go/analysis"
)

// TestGormNameAt covers the name the Session fix uses for gorm.io/gorm where
// it inserts a Session: an aliased or dot import (issue #71, defect 3), and a
// name that is blank, shadowed or taken by another package (#200), a name
// taken elsewhere in the file, and package gorm itself (#378). A fork gets a
// name of its own. Each
// source marks the insertion point with "HERE".
func TestGormNameAt(t *testing.T) {
	t.Parallel()
	const ormyPath = "github.com/ormy-go/ormy"
	tests := []struct {
		name          string
		src           string
		wantQualifier string
		wantImport    string
		gormPath      string // "" for gorm.io/gorm
	}{
		{"normal", `package p; import "gorm.io/gorm"; var _ = gorm.DB{}; func f() { _ = "HERE" }`, "gorm.", "", ""},
		{"aliased", `package p; import g "gorm.io/gorm"; var _ = g.DB{}; func f() { _ = "HERE" }`, "g.", "", ""},
		{"dot", `package p; import . "gorm.io/gorm"; var _ = DB{}; func f() { _ = "HERE" }`, "", "", ""},
		{"dot shadowed", `package p; import . "gorm.io/gorm"; var _ = DB{}; func f(Session int) { _ = "HERE" }`, "gorm.", "gorm", ""},
		{"blank", `package p; import _ "gorm.io/gorm"; func f() { _ = "HERE" }`, "gorm.", "gorm", ""},
		{"not imported", `package p; func f() { _ = "HERE" }`, "gorm.", "gorm", ""},
		{"shadowed", `package p; import "gorm.io/gorm"; var _ = gorm.DB{}; func f(gorm int) { _ = "HERE" }`, "gormio.", "gormio", ""},
		{"other package", `package p; import gorm "other"; var _ = gorm.X; func f() { _ = "HERE" }`, "gormio.", "gormio", ""},
		{"both names taken", `package p; import gorm "other"; var gormio int; func f() { _ = "HERE"; _ = gorm.X }`, "gormio2.", "gormio2", ""},
		{"declared later", `package p; import "gorm.io/gorm"; var _ = gorm.DB{}; func f() { _ = "HERE"; gorm := 1; _ = gorm }`, "gorm.", "", ""},
		{"not imported, shadowed elsewhere", `package p; func a(gorm int) {}; func f() { _ = "HERE" }`, "gormio.", "gormio", ""},
		{"not imported, declared later", `package p; func f() { _ = "HERE"; gorm := 1; _ = gorm }`, "gormio.", "gormio", ""},
		{"package gorm itself", `package gorm; type Session struct{}; func f() { _ = "HERE" }`, "", "", ""},
		{"ormy", `package p; import "github.com/ormy-go/ormy"; var _ = ormy.DB{}; func f() { _ = "HERE" }`, "ormy.", "", ormyPath},
		{"ormy as gorm", `package p; import gorm "github.com/ormy-go/ormy"; var _ = gorm.DB{}; func f() { _ = "HERE" }`, "gorm.", "", ormyPath},
		{"ormy not imported", `package p; func f() { _ = "HERE" }`, "ormy.", "ormy", ormyPath},
		{"ormy not imported, gorm imported", `package p; import "gorm.io/gorm"; var _ = gorm.DB{}; func f() { _ = "HERE" }`, "ormy.", "ormy", ormyPath},
		{"gorm not imported, ormy imported as gorm", `package p; import gorm "github.com/ormy-go/ormy"; var _ = gorm.DB{}; func f() { _ = "HERE" }`, "gormio.", "gormio", ""},
		{"ormy taken", `package p; var ormy int; func f() { _ = "HERE" }`, "ormyio.", "ormyio", ormyPath},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			g, file, pos := checkGormNameSource(t, tc.src)
			qualifier, importName := g.gormNameAt(file, cmp.Or(tc.gormPath, "gorm.io/gorm"), []token.Pos{pos})
			if qualifier != tc.wantQualifier || importName != tc.wantImport {
				t.Errorf("gormNameAt() = (%q, %q), want (%q, %q)", qualifier, importName, tc.wantQualifier, tc.wantImport)
			}
		})
	}
}

// checkGormNameSource type-checks src against stubs of gorm.io/gorm, of ormy and
// of a package "other", and returns a Generator for it, the file, and the position
// of "HERE". A source of package gorm is checked as gorm.io/gorm itself.
func checkGormNameSource(t *testing.T, src string) (*Generator, *ast.File, token.Pos) {
	t.Helper()
	fset := token.NewFileSet()
	stubs := map[string]string{
		"gorm.io/gorm":            `package gorm; type DB struct{}; type Session struct{}`,
		"github.com/ormy-go/ormy": `package ormy; type DB struct{}; type Session struct{}`,
		"other":                   `package other; var X int`,
	}
	imported := make(map[string]*types.Package)
	for path, stub := range stubs {
		f, err := parser.ParseFile(fset, path+".go", stub, 0)
		if err != nil {
			t.Fatalf("parse %s: %v", path, err)
		}
		pkg, err := new(types.Config).Check(path, fset, []*ast.File{f}, nil)
		if err != nil {
			t.Fatalf("check %s: %v", path, err)
		}
		imported[path] = pkg
	}
	file, err := parser.ParseFile(fset, "x.go", src, 0)
	if err != nil {
		t.Fatalf("parse: %v", err)
	}
	info := &types.Info{
		Defs:      make(map[*ast.Ident]types.Object),
		Uses:      make(map[*ast.Ident]types.Object),
		Implicits: make(map[ast.Node]types.Object),
		Scopes:    make(map[ast.Node]*types.Scope),
	}
	conf := types.Config{Importer: gormStubImporter(func(path string) (*types.Package, error) { return imported[path], nil })}
	path := "p"
	if file.Name.Name == "gorm" {
		path = "gorm.io/gorm"
	}
	pkg, err := conf.Check(path, fset, []*ast.File{file}, info)
	if err != nil {
		t.Fatalf("check: %v", err)
	}
	pos := file.FileStart + token.Pos(strings.Index(src, `"HERE"`))
	return &Generator{pass: &analysis.Pass{Pkg: pkg, TypesInfo: info}}, file, pos
}

type gormStubImporter func(path string) (*types.Package, error)

func (f gormStubImporter) Import(path string) (*types.Package, error) { return f(path) }
