// Package ormy is a small stub of ormy, a fork of gorm. Its package name is
// not gorm, as in the real one. It has only what
// the ormyfork fixtures use. scripts/e2e_ormy.sh checks the gorm stub, which
// covers the whole API, against the real ormy.
package ormy

import "github.com/ormy-go/ormy/clause"

type DB struct {
	Error     error
	Statement *Statement
}

type Statement struct {
	Distinct bool
}

type Session struct {
	NewDB bool
}

// Open starts a new handle. Its body returns a mutable value, so only its name
// tells the analyzer that the result is immutable.
func Open(dialector interface{}, opts ...interface{}) (*DB, error) {
	return new(DB).Where(dialector), nil
}

func Expr(expr string, args ...interface{}) clause.Expr {
	return clause.Expr{SQL: expr, Vars: args}
}

func (db *DB) Session(config *Session) *DB                      { return db }
func (db *DB) Where(query interface{}, args ...interface{}) *DB { return db }
func (db *DB) Find(dest interface{}, conds ...interface{}) *DB  { return db }
func (db *DB) Count(count *int64) *DB                           { return db }
