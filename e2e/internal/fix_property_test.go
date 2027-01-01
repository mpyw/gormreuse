package internal

import (
	"context"
	"database/sql"
	"database/sql/driver"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/rand/v2"
	"os"
	"regexp"
	"slices"
	"strings"
	"testing"

	"gorm.io/driver/mysql"
	"gorm.io/gorm"
	"gorm.io/gorm/logger"
)

// fixPropertyFunc is a generated function. c decides its branches.
type fixPropertyFunc = func(db, db2 *gorm.DB, c func() bool)

// The generated functions, which the overlay of TestPropertyFixPreservesQueries
// sets: as generated, with no Statement shared, and with the fixes applied.
var fixPropertyBefore, fixPropertyReference, fixPropertyAfter []fixPropertyFunc

// fixPropertyPaths is how many ways through a function each run takes. The
// first answers no to every c(), and the last yes.
const fixPropertyPaths = 6

// fixPropertyAnswers is how many times c() may say yes, so that `for c()` ends.
const fixPropertyAnswers = 12

// TestFixPropertyQueries runs generated functions on gorm, and compares the SQL
// before and after the fix. TestPropertyFixPreservesQueries of the root package
// generates them and runs this test.
//
// The buggy code has every condition that a query may have: its own, and those
// that leak from a shared Statement. The reference has only its own. So each
// query of the fixed code must lie between the two:
//
//   - It has no condition that the query of the buggy code lacks.
//   - It has every condition that both the buggy code and the reference have.
//   - A condition that a query has twice counts twice in both rules.
//   - Where the buggy code builds the SQL of the reference, nothing leaked, and
//     the fixed code must build that very SQL. Prog.fix_same_sql in proof/
//     states this for a path that reads each value at most once.
//
// The first two rules of TestFixPreservesQueries do not hold here. A generated
// function may leak a condition into its first query, and the fix may take out
// one that only leaked, such as that of `_ = q.Where("a")`.
func TestFixPropertyQueries(t *testing.T) {
	if fixPropertyBefore == nil {
		t.Skip("TestPropertyFixPreservesQueries of the root package runs this test")
	}
	r := newFixPropertyRunner(t)
	counts, wrong := map[string]int{}, map[int]string{}
	for i := range fixPropertyBefore {
		changed := false
		for path := range fixPropertyPaths {
			for _, mutable := range []bool{true, false} {
				before := r.queries(fixPropertyBefore[i], path, mutable)
				reference := r.queries(fixPropertyReference[i], path, mutable)
				after := r.queries(fixPropertyAfter[i], path, mutable)
				counts["runs"]++
				counts["queries"] += len(before)
				if slices.Equal(before, reference) {
					counts["runs where nothing leaks"]++
				}
				if !slices.Equal(before, after) {
					counts["runs that the fix changes"]++
					changed = true
				}
				if why := fixPropertyCompare(before, reference, after); why != "" && wrong[i] == "" {
					wrong[i] = fmt.Sprintf("%s\n(path %d, mutable arguments: %t)\n\nbuggy:\n%s\n\nreference:\n%s\n\nfixed:\n%s",
						why, path, mutable, strings.Join(before, "\n"), strings.Join(reference, "\n"), strings.Join(after, "\n"))
				}
			}
		}
		if changed {
			counts["functions that the fix changes"]++
		}
	}
	result, err := json.Marshal(map[string]any{"Counts": counts, "Wrong": wrong})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(os.Getenv("FIX_PROPERTY_RESULT"), result, 0o644); err != nil {
		t.Fatal(err)
	}
}

// fixPropertyCondition matches what a statement of a generated function, its
// arguments or its helpers add to a query. First adds the last one.
var fixPropertyCondition = regexp.MustCompile("\\bs\\d+_\\d+\\b|\\bbase\\d\\b|\\bhelper_\\w\\b|\\bLIMIT \\d+|ORDER BY.*`id`")

// fixPropertyConditions counts each condition of a query.
func fixPropertyConditions(query string) map[string]int {
	out := map[string]int{}
	for _, c := range fixPropertyCondition.FindAllString(query, -1) {
		if order, ok := strings.CutPrefix(c, "ORDER BY "); ok {
			for _, column := range strings.Split(order, ",") {
				out[column]++
			}
			continue
		}
		out[c]++
	}
	return out
}

// fixPropertyCompare says what is wrong with the queries of the fixed code. See
// TestFixPropertyQueries.
func fixPropertyCompare(before, reference, after []string) string {
	if len(before) != len(after) || len(before) != len(reference) {
		return fmt.Sprintf("the buggy code ran %d queries, the reference %d and the fixed code %d", len(before), len(reference), len(after))
	}
	if slices.Equal(before, reference) && !slices.Equal(before, after) {
		return "nothing leaks in the buggy code, and the fixed code builds other SQL"
	}
	for i := range before {
		b, a := fixPropertyConditions(before[i]), fixPropertyConditions(after[i])
		for c, n := range fixPropertyConditions(reference[i]) {
			if want := min(n, b[c]); a[c] < want {
				return fmt.Sprintf("fixed query %d has %q %d times, and must have it %d times", i, c, a[c], want)
			}
		}
		for c, n := range a {
			if n > b[c] {
				return fmt.Sprintf("fixed query %d has %q %d times, and the buggy one %d times", i, c, n, b[c])
			}
		}
	}
	return ""
}

// fixPropertyRunner runs functions on one *gorm.DB, and keeps the SQL.
type fixPropertyRunner struct {
	db   *gorm.DB
	sqls []string
}

// newFixPropertyRunner opens gorm on a database that answers any number of
// queries, in and out of transactions. sqlmock, which setupDB uses, needs to
// be told of each of them first.
func newFixPropertyRunner(t *testing.T) *fixPropertyRunner {
	t.Helper()
	db, err := gorm.Open(mysql.New(mysql.Config{
		Conn:                      fixPropertyPool{sql.OpenDB(fixPropertyConn{})},
		SkipInitializeWithVersion: true,
	}), &gorm.Config{SkipDefaultTransaction: true, Logger: logger.Discard})
	if err != nil {
		t.Fatal(err)
	}
	r := &fixPropertyRunner{db: db}
	if err := db.Callback().Query().After("gorm:query").Register("fixproperty", func(tx *gorm.DB) {
		// gorm builds no SQL on a *gorm.DB with an error.
		if tx.Error != nil {
			t.Errorf("a generated query fails: %v", tx.Error)
		}
		r.sqls = append(r.sqls, tx.Explain(tx.Statement.SQL.String(), tx.Statement.Vars...))
	}); err != nil {
		t.Fatal(err)
	}
	return r
}

// fixPropertyModel is the model of the arguments.
type fixPropertyModel struct{ ID uint }

// TableName implements schema.Tabler.
func (fixPropertyModel) TableName() string { return "models" }

// queries runs f and returns the SQL of its queries. The arguments are
// mutable, or Sessions of mutable values. A caller may pass either, and one that
// obeys immutable-param passes the latter.
func (r *fixPropertyRunner) queries(f fixPropertyFunc, path int, mutable bool) []string {
	r.sqls = nil
	random, yes := rand.New(rand.NewPCG(fixPropertyPaths, uint64(path))), 0
	c := func() bool {
		if yes == fixPropertyAnswers || random.IntN(fixPropertyPaths-1) >= path {
			return false
		}
		yes++
		return true
	}
	arg := func(condition string) *gorm.DB {
		db := r.db.Model(&fixPropertyModel{}).Where(condition)
		if mutable {
			return db
		}
		return db.Session(&gorm.Session{})
	}
	f(arg("base1"), arg("base2"), c)
	return r.sqls
}

// fixPropertyPool gives out transactions that stay open after their end. A
// generated callback may keep its tx for later.
type fixPropertyPool struct{ *sql.DB }

// BeginTx implements gorm.ConnPoolBeginner.
func (p fixPropertyPool) BeginTx(context.Context, *sql.TxOptions) (gorm.ConnPool, error) {
	return &fixPropertyTx{p.DB}, nil
}

type fixPropertyTx struct{ *sql.DB }

// Commit and Rollback implement gorm.TxCommitter.
func (*fixPropertyTx) Commit() error   { return nil }
func (*fixPropertyTx) Rollback() error { return nil }

// fixPropertyConn is a database whose queries all return one row with the
// number 1, which Count, First and Find can read.
type fixPropertyConn struct{}

var errFixPropertyUnused = errors.New("gorm does not call this")

func (c fixPropertyConn) Connect(context.Context) (driver.Conn, error) { return c, nil }
func (fixPropertyConn) Driver() driver.Driver                          { return nil }
func (fixPropertyConn) Prepare(string) (driver.Stmt, error)            { return nil, errFixPropertyUnused }
func (fixPropertyConn) Begin() (driver.Tx, error)                      { return nil, errFixPropertyUnused }
func (fixPropertyConn) Close() error                                   { return nil }

// ExecContext runs the SAVEPOINT of a nested transaction.
func (fixPropertyConn) ExecContext(context.Context, string, []driver.NamedValue) (driver.Result, error) {
	return driver.RowsAffected(0), nil
}

func (fixPropertyConn) QueryContext(context.Context, string, []driver.NamedValue) (driver.Rows, error) {
	return new(fixPropertyRow), nil
}

type fixPropertyRow struct{ read bool }

func (*fixPropertyRow) Columns() []string { return []string{"id"} }
func (*fixPropertyRow) Close() error      { return nil }
func (r *fixPropertyRow) Next(dest []driver.Value) error {
	if r.read {
		return io.EOF
	}
	r.read, dest[0] = true, int64(1)
	return nil
}
