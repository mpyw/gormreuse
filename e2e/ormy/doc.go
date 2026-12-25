// Package internal pins the ormy that the tests of e2e/internal run against.
// It holds no test of its own: scripts/e2e_ormy.sh overlays those tests on
// this directory, with their imports of gorm moved to ormy. The imports below
// are the ones that they need, so `go mod tidy` keeps them in go.mod.
package internal

import (
	_ "github.com/DATA-DOG/go-sqlmock"
	_ "github.com/ormy-go/mysql"
	_ "github.com/ormy-go/ormy"
	_ "pgregory.net/rapid"
)
