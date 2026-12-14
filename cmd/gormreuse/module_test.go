package main_test

import (
	"os"
	"path/filepath"
	"testing"
)

// writeModuleFile writes content to path in a temporary module, creating the
// directories it needs.
//
//declscope:shared // e2e_test.go writes its reproduction modules with it
func writeModuleFile(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

// writeModuleFiles writes each of files, keyed by its path under root.
//
//declscope:shared // inspector_e2e_test.go writes its module with it
func writeModuleFiles(t *testing.T, root string, files map[string]string) {
	t.Helper()
	for name, content := range files {
		writeModuleFile(t, filepath.Join(root, name), content)
	}
}
