package directive

import (
	"go/ast"
	"go/parser"
	"go/token"
	"testing"
)

func TestExprToString(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name     string
		src      string
		expected string
	}{
		{
			name:     "simple ident",
			src:      `package test; func (r Foo) m() {}`,
			expected: "Foo",
		},
		{
			name:     "pointer receiver",
			src:      `package test; func (r *Foo) m() {}`,
			expected: "*Foo",
		},
		{
			name:     "selector",
			src:      `package test; func (r pkg.Foo) m() {}`,
			expected: "pkg.Foo",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()

			fset := token.NewFileSet()
			file, err := parser.ParseFile(fset, "test.go", tt.src, 0)
			if err != nil {
				t.Fatalf("Failed to parse: %v", err)
			}

			for _, decl := range file.Decls {
				if fn, ok := decl.(*ast.FuncDecl); ok {
					if fn.Recv != nil && len(fn.Recv.List) > 0 {
						got := exprToTypeString(fn.Recv.List[0].Type)
						if got != tt.expected {
							t.Errorf("exprToTypeString() = %q, want %q", got, tt.expected)
						}
					}
				}
			}
		})
	}
}

func TestExprToStringUnknown(t *testing.T) {
	t.Parallel()

	// Test with an expression type that returns empty string
	// ArrayType is not handled by exprToTypeString
	src := `package test; func (r [2]int) m() {}`
	fset := token.NewFileSet()
	file, err := parser.ParseFile(fset, "test.go", src, 0)
	if err != nil {
		t.Fatalf("Failed to parse: %v", err)
	}

	for _, decl := range file.Decls {
		if fn, ok := decl.(*ast.FuncDecl); ok {
			if fn.Recv != nil && len(fn.Recv.List) > 0 {
				got := exprToTypeString(fn.Recv.List[0].Type)
				if got != "" {
					t.Errorf("exprToTypeString(ArrayType) = %q, want empty string", got)
				}
			}
		}
	}
}

func TestExprToStringGeneric(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name     string
		src      string
		expected string
	}{
		{
			name:     "single type parameter",
			src:      `package test; func (r Generic[T]) m() {}`,
			expected: "Generic",
		},
		{
			name:     "single type parameter pointer",
			src:      `package test; func (r *Generic[T]) m() {}`,
			expected: "*Generic",
		},
		{
			name:     "multiple type parameters",
			src:      `package test; func (r Generic[T, U]) m() {}`,
			expected: "Generic",
		},
		{
			name:     "multiple type parameters pointer",
			src:      `package test; func (r *Generic[T, U]) m() {}`,
			expected: "*Generic",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()

			fset := token.NewFileSet()
			file, err := parser.ParseFile(fset, "test.go", tt.src, 0)
			if err != nil {
				t.Fatalf("Failed to parse: %v", err)
			}

			for _, decl := range file.Decls {
				if fn, ok := decl.(*ast.FuncDecl); ok {
					if fn.Recv != nil && len(fn.Recv.List) > 0 {
						got := exprToTypeString(fn.Recv.List[0].Type)
						if got != tt.expected {
							t.Errorf("exprToTypeString() = %q, want %q", got, tt.expected)
						}
					}
				}
			}
		})
	}
}
