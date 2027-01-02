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

// gormPackageMethods are methods of gorm.DB. Only package gorm, or a fork of it,
// can declare one.
const gormPackageMethods = `package gorm

func (db *DB) tenantFind() {
	db.Where("tenant")
	db.Find(nil)
}

func (db *DB) useTenantFind() {
	q := db.Model(nil)
	_ = q.Where("other")
	q.tenantFind()
}
`

// TestGormPackage analyzes package gorm with methods that change their receiver
// and read it. The receiver is not among the arguments of a call, and
// handoffsSeen must still find it: the query of tenantFind would lose its
// condition if q got a Session (#467).
func TestGormPackage(t *testing.T) {
	t.Parallel()
	gopath := t.TempDir()
	dir := filepath.Join(gopath, "src", "gorm.io", "gorm")
	if err := os.CopyFS(dir, os.DirFS(filepath.Join(analysistest.TestData(), "src", "gorm.io", "gorm"))); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "methods.go"), []byte(gormPackageMethods), 0o644); err != nil {
		t.Fatal(err)
	}
	// A want comment would be needed for each fact about gorm's own methods.
	results := analysistest.Run(goldentest.NoopT{}, gopath, gormreuse.Analyzer, "gorm.io/gorm")
	if len(results) != 1 || results[0].Err != nil {
		t.Fatalf("analysis failed: %v", results)
	}
	var got []string
	for _, d := range results[0].Diagnostics {
		at := results[0].Pass.Fset.Position(d.Pos)
		message, _, _ := strings.Cut(d.Message, " (")
		got = append(got, fmt.Sprintf("%s:%d: %s, %d fixes", filepath.Base(at.Filename), at.Line, message, len(d.SuggestedFixes)))
	}
	slices.Sort(got)
	want := []string{
		"methods.go:11: *gorm.DB reused: second branch from mutable root, 0 fixes",
		"methods.go:5: *gorm.DB reused: second branch from mutable root, 0 fixes",
	}
	if !slices.Equal(got, want) {
		t.Errorf("reports:\n%s\nwant:\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
}
