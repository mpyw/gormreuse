//go:build leanmodel

//declscope:namespace gorm
package typeutil

import (
	"encoding/json"
	"go/types"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"golang.org/x/tools/go/packages"

	"github.com/mpyw/gormreuse/internal/leanmodel"
)

// gormMethod is a method that gorm declares on *gorm.DB, or the function
// gorm.Open, as go/types reads it from the gorm that e2e/internal pins.
type gormMethod struct {
	name string
	file string
	line int
	// returnsDB is whether the signature has a *gorm.DB result.
	returnsDB bool
}

// gormLeanAnswer is the Lean model's answer to {"fn":"method"}.
type gormLeanAnswer struct {
	Found           bool   `json:"found"`
	File            string `json:"file"`
	Line            int    `json:"line"`
	Class           string `json:"class"`
	ReturnsInstance bool   `json:"returnsInstance"`
}

// gormLoad type-checks gorm from source, and returns the exported methods
// that it declares on *gorm.DB, and gorm.Open, in a stable order. promoted
// are the exported methods that *gorm.DB only gets from its embedded
// *gorm.Config: they are calls on the Config, not uses of the *gorm.DB.
func gormLoad(t *testing.T) (methods []gormMethod, promoted []string) {
	t.Helper()
	pkgs, err := packages.Load(&packages.Config{
		Mode: packages.NeedName | packages.NeedFiles | packages.NeedCompiledGoFiles |
			packages.NeedImports | packages.NeedDeps | packages.NeedTypes | packages.NeedSyntax |
			packages.NeedTypesInfo,
		Dir: filepath.Join("..", "..", "e2e", "internal"),
	}, "gorm.io/gorm")
	if err != nil {
		t.Fatal(err)
	}
	if len(pkgs) != 1 || len(pkgs[0].Errors) > 0 {
		t.Fatalf("gorm did not load: %v", pkgs)
	}
	pkg := pkgs[0]
	position := func(fn *types.Func) (string, int) {
		pos := pkg.Fset.Position(fn.Pos())
		return filepath.Base(pos.Filename), pos.Line
	}
	method := func(fn *types.Func) gormMethod {
		file, line := position(fn)
		return gormMethod{
			name:      fn.Name(),
			file:      file,
			line:      line,
			returnsDB: HasGormDBResult(fn.Signature().Results()),
		}
	}

	db, ok := pkg.Types.Scope().Lookup("DB").Type().(*types.Named)
	if !ok {
		t.Fatal("gorm.DB is not a named type")
	}
	set := types.NewMethodSet(types.NewPointer(db))
	for sel := range set.Methods() {
		fn, ok := sel.Obj().(*types.Func)
		if !ok || !fn.Exported() {
			continue
		}
		if len(sel.Index()) > 1 {
			promoted = append(promoted, fn.Name())
			continue
		}
		methods = append(methods, method(fn))
	}
	open, ok := pkg.Types.Scope().Lookup("Open").(*types.Func)
	if !ok {
		t.Fatal("gorm.Open is not a function")
	}
	methods = append(methods, method(open))
	slices.SortFunc(methods, func(a, b gormMethod) int { return strings.Compare(a.name, b.name) })
	slices.Sort(promoted)

	return methods, promoted
}

// gormLeanRequests is one {"fn":"method"} request per name.
func gormLeanRequests(names []string) []map[string]any {
	requests := make([]map[string]any, 0, len(names)+1)
	requests = append(requests, map[string]any{"fn": "names"})
	for _, name := range names {
		requests = append(requests, map[string]any{"fn": "method", "name": name})
	}

	return requests
}

// TestGormLeanMethodClasses holds the method classes of this package to the
// classes that proof/GormReuse/Gorm/Methods.lean derives from its port of
// gorm's runtime, for every method that go/types finds on *gorm.DB in the
// gorm that e2e/internal pins, and gorm.Open.
//
// The Lean side gets only names. It must know each one, say where gorm
// declares it, say whether it returns a *gorm.DB, and class it. The Go side
// reads its own answers from receiverUses through the exported predicates.
func TestGormLeanMethodClasses(t *testing.T) {
	methods, promoted := gormLoad(t)

	names := make([]string, 0, len(methods)+len(promoted))
	for _, m := range methods {
		names = append(names, m.name)
	}
	// What the Lean model does not know it must say so: a method that
	// *gorm.DB only gets from *gorm.Config is not one of its.
	names = append(names, promoted...)
	answers := leanmodel.Ask(t, gormLeanRequests(names))

	var leanNames []string
	if err := json.Unmarshal(answers[0], &leanNames); err != nil {
		t.Fatal(err)
	}
	gormNames := names[:len(methods)]
	slices.Sort(leanNames)
	if !slices.Equal(leanNames, gormNames) {
		t.Errorf("the Lean model's methods differ from gorm's:\n  lean only: %v\n  gorm only: %v",
			gormNamesOnly(leanNames, gormNames), gormNamesOnly(gormNames, leanNames))
	}

	counts := map[string]int{}
	for i, m := range methods {
		var got gormLeanAnswer
		if err := json.Unmarshal(answers[i+1], &got); err != nil {
			t.Fatal(err)
		}
		counts[got.Class]++
		gormCheckLean(t, m, got)
	}
	for i, name := range promoted {
		var got gormLeanAnswer
		if err := json.Unmarshal(answers[1+len(methods)+i], &got); err != nil {
			t.Fatal(err)
		}
		if got.Found {
			t.Errorf("%s is promoted from *gorm.Config, but the Lean model has it", name)
		}
	}
	for name := range receiverUses {
		if !slices.Contains(gormNames, name) {
			t.Errorf("receiverUses lists %s, which gorm declares on no *gorm.DB method and is not Open", name)
		}
	}

	t.Logf("%d methods of gorm, %d promoted from *gorm.Config (%v); classes: %v",
		len(methods), len(promoted), promoted, counts)

	// Each class must have been generated, or the test says nothing of it.
	floors := map[string]int{
		"immutableReturning": 5,
		"read":               2,
		"stateOnly":          5,
		"stateOnlySelf":      2,
		"branch":             40,
	}
	for class, floor := range floors {
		if counts[class] < floor {
			t.Errorf("the class %s was generated %d times, want at least %d", class, counts[class], floor)
		}
	}
	if len(methods) < 60 {
		t.Errorf("only %d methods of gorm were found, want at least 60", len(methods))
	}
	if len(promoted) < 1 {
		t.Error("no method promoted from *gorm.Config was found, so the filter that skips them was not exercised")
	}
}

// gormNamesOnly lists the names of a that b lacks.
func gormNamesOnly(a, b []string) []string {
	var only []string
	for _, name := range a {
		if !slices.Contains(b, name) {
			only = append(only, name)
		}
	}

	return only
}

// gormCheckLean compares one method with the Lean model's answer.
func gormCheckLean(t *testing.T, m gormMethod, got gormLeanAnswer) {
	t.Helper()
	if !got.Found {
		t.Errorf("%s: the Lean model does not have it", m.name)

		return
	}
	if got.File != m.file || got.Line != m.line {
		t.Errorf("%s: the Lean model says gorm declares it at %s:%d, go/types says %s:%d",
			m.name, got.File, got.Line, m.file, m.line)
	}
	if got.ReturnsInstance != m.returnsDB {
		t.Errorf("%s: the Lean model says it returns a *gorm.DB: %v, its signature says %v",
			m.name, got.ReturnsInstance, m.returnsDB)
	}

	// What each class means for the three predicates. Commit and Rollback
	// return the receiver, which is why IsImmutableReturningBuiltin leaves
	// them out.
	type predicates struct{ immutable, stateOnly, self bool }
	want, ok := map[string]predicates{
		"immutableReturning": {immutable: true},
		"read":               {immutable: true},
		"stateOnly":          {immutable: true, stateOnly: true},
		"stateOnlySelf":      {stateOnly: true, self: true},
		"branch":             {},
	}[got.Class]
	if !ok {
		t.Errorf("%s: the Lean model gave the unknown class %q", m.name, got.Class)

		return
	}
	have := predicates{IsImmutableReturningBuiltin(m.name), IsStateOnlyMethod(m.name), ReturnsReceiver(m.name)}
	if have != want {
		t.Errorf("%s: the Lean model says %s, so (immutable, stateOnly, self) = %+v; this package says %+v",
			m.name, got.Class, want, have)
	}
	// immutableReturning and read are one entry of receiverUses. What tells
	// them apart is the result: a read that returns no *gorm.DB.
	if (got.Class == "immutableReturning") != (m.returnsDB && have.immutable && !have.stateOnly) {
		t.Errorf("%s: the Lean model says %s, but its signature returns a *gorm.DB: %v", m.name, got.Class, m.returnsDB)
	}
}
