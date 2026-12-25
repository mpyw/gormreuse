//go:build leanmodel

package internal

import (
	"bufio"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"maps"
	"os"
	"os/exec"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"testing"

	"gorm.io/driver/mysql"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"
	"gorm.io/gorm/logger"
	"pgregory.net/rapid"
)

// runtimeRegisters is how many variables a generated program has. Each starts as the *gorm.DB that
// gorm.Open returned.
const runtimeRegisters = 5

// runtimeLeftOut are the methods that the model lists and the test does not run, with the reason.
var runtimeLeftOut = map[string]string{
	"SavePoint":     "the model says only that the dialector gets the receiver",
	"RollbackTo":    "the model says only that the dialector gets the receiver",
	"Migrator":      "the model says only that the dialector gets the receiver",
	"AutoMigrate":   "the model says only that the dialector gets the receiver",
	"Use":           "the model says only that the plugin gets the receiver",
	"ScanRows":      "it needs the rows of a real query, which DryRun has not",
	"FindInBatches": "its callback and its loop need the rows of a real query",
}

// runtimeStep is one call: registers[Dst] = registers[Src].Name(...). Body is which of the model's
// bodies of the method the arguments chose, and ID names what the call writes.
type runtimeStep struct {
	Dst  int    `json:"dst"`
	Src  int    `json:"src"`
	Name string `json:"name"`
	Body int    `json:"body"`
	ID   int    `json:"id"`
}

// runtimeRegister is what one register holds after a step. DB and Stmt say which registers hold
// the same *gorm.DB and reach the same Statement: each is the first register that does.
type runtimeRegister struct {
	DB      int   `json:"db"`
	Stmt    int   `json:"stmt"`
	Clauses []int `json:"clauses"`
	Err     bool  `json:"err"`
	Tx      bool  `json:"tx"`
}

// runtimePool is a connection that runs nothing. It begins a transaction unless fail is set.
type runtimePool struct{ fail bool }

var errRuntimeDriver = errors.New("runtime driver error")

func (*runtimePool) PrepareContext(context.Context, string) (*sql.Stmt, error) {
	return nil, errRuntimeDriver
}

func (*runtimePool) ExecContext(context.Context, string, ...any) (sql.Result, error) {
	return nil, errRuntimeDriver
}

func (*runtimePool) QueryContext(context.Context, string, ...any) (*sql.Rows, error) {
	return nil, errRuntimeDriver
}

func (*runtimePool) QueryRowContext(context.Context, string, ...any) *sql.Row { return nil }

func (p *runtimePool) BeginTx(context.Context, *sql.TxOptions) (gorm.ConnPool, error) {
	if p.fail {
		return nil, errRuntimeDriver
	}
	return &runtimeTx{runtimePool: p}, nil
}

// runtimeTx is a transaction of a runtimePool.
type runtimeTx struct{ *runtimePool }

func (t *runtimeTx) end() error {
	if t.fail {
		return errRuntimeDriver
	}
	return nil
}

func (t *runtimeTx) Commit() error                                        { return t.end() }
func (t *runtimeTx) Rollback() error                                      { return t.end() }
func (t *runtimeTx) StmtContext(_ context.Context, s *sql.Stmt) *sql.Stmt { return s }

// BeginTx hides the one of the pool: a transaction begins none.
func (t *runtimeTx) BeginTx() {}

// runtimeCall is how the test runs a method of one body. It gets the receiver, and the text that
// marks what the call writes. It returns the *gorm.DB that the call returns or hands to its
// callback, or nil.
type runtimeCall func(db *gorm.DB, mark string) *gorm.DB

// runtimeMarks are the calls that add their mark to the Statement and keep the marks before it. The
// test compares these marks with the clauses of the model.
var runtimeMarks = map[string]runtimeCall{
	"Where":      func(db *gorm.DB, m string) *gorm.DB { return db.Where(m + " = 1") },
	"Not":        func(db *gorm.DB, m string) *gorm.DB { return db.Not(m + " = 1") },
	"Or":         func(db *gorm.DB, m string) *gorm.DB { return db.Or(m + " = 1") },
	"Joins":      func(db *gorm.DB, m string) *gorm.DB { return db.Joins("JOIN " + m) },
	"InnerJoins": func(db *gorm.DB, m string) *gorm.DB { return db.InnerJoins("JOIN " + m) },
	"Group":      func(db *gorm.DB, m string) *gorm.DB { return db.Group(m) },
	"Having":     func(db *gorm.DB, m string) *gorm.DB { return db.Having(m + " = 1") },
	"Order":      func(db *gorm.DB, m string) *gorm.DB { return db.Order(m) },
	"Preload":    func(db *gorm.DB, m string) *gorm.DB { return db.Preload(m) },
	"Set":        func(db *gorm.DB, m string) *gorm.DB { return db.Set(m, 1) },
}

// runtimeOthers are the calls whose write the test does not look for, since it replaces an earlier
// one, or adds no text of the caller's. What they return, and what they share, is compared.
var runtimeOthers = map[string]runtimeCall{
	"Model":           func(db *gorm.DB, _ string) *gorm.DB { return db.Model(&User{}) },
	"Clauses":         func(db *gorm.DB, _ string) *gorm.DB { return db.Clauses(clause.Locking{Strength: "UPDATE"}) },
	"Table":           func(db *gorm.DB, _ string) *gorm.DB { return db.Table("users") },
	"Distinct":        func(db *gorm.DB, _ string) *gorm.DB { return db.Distinct("name") },
	"Select":          func(db *gorm.DB, _ string) *gorm.DB { return db.Select("name") },
	"Omit":            func(db *gorm.DB, _ string) *gorm.DB { return db.Omit("age") },
	"MapColumns":      func(db *gorm.DB, _ string) *gorm.DB { return db.MapColumns(map[string]string{"a": "b"}) },
	"Limit":           func(db *gorm.DB, _ string) *gorm.DB { return db.Limit(1) },
	"Offset":          func(db *gorm.DB, _ string) *gorm.DB { return db.Offset(1) },
	"Scopes":          func(db *gorm.DB, _ string) *gorm.DB { return db.Scopes(func(d *gorm.DB) *gorm.DB { return d }) },
	"Attrs":           func(db *gorm.DB, _ string) *gorm.DB { return db.Attrs(User{Name: "a"}) },
	"Assign":          func(db *gorm.DB, _ string) *gorm.DB { return db.Assign(User{Name: "a"}) },
	"Unscoped":        func(db *gorm.DB, _ string) *gorm.DB { return db.Unscoped() },
	"Raw":             func(db *gorm.DB, _ string) *gorm.DB { return db.Raw("SELECT 1") },
	"InstanceSet":     func(db *gorm.DB, _ string) *gorm.DB { return db.InstanceSet("k", 1) },
	"Create":          func(db *gorm.DB, _ string) *gorm.DB { return db.Create(&User{}) },
	"CreateInBatches": func(db *gorm.DB, _ string) *gorm.DB { return db.CreateInBatches(&[]User{{}, {}}, 1) },
	"Save":            func(db *gorm.DB, _ string) *gorm.DB { return db.Save(&User{}) },
	"First":           func(db *gorm.DB, _ string) *gorm.DB { return db.First(&User{}) },
	"Take":            func(db *gorm.DB, _ string) *gorm.DB { return db.Take(&User{}) },
	"Last":            func(db *gorm.DB, _ string) *gorm.DB { return db.Last(&User{}) },
	"Find":            func(db *gorm.DB, _ string) *gorm.DB { return db.Find(&[]User{}) },
	"FirstOrInit":     func(db *gorm.DB, _ string) *gorm.DB { return db.FirstOrInit(&User{}) },
	"FirstOrCreate":   func(db *gorm.DB, _ string) *gorm.DB { return db.FirstOrCreate(&User{}) },
	"Update":          func(db *gorm.DB, _ string) *gorm.DB { return db.Update("name", "a") },
	"Updates":         func(db *gorm.DB, _ string) *gorm.DB { return db.Updates(User{Name: "a"}) },
	"UpdateColumn":    func(db *gorm.DB, _ string) *gorm.DB { return db.UpdateColumn("name", "a") },
	"UpdateColumns":   func(db *gorm.DB, _ string) *gorm.DB { return db.UpdateColumns(User{Name: "a"}) },
	"Delete":          func(db *gorm.DB, _ string) *gorm.DB { return db.Delete(&User{}) },
	"Count":           func(db *gorm.DB, _ string) *gorm.DB { return db.Count(new(int64)) },
	"Scan":            func(db *gorm.DB, _ string) *gorm.DB { return db.Scan(&[]User{}) },
	"Pluck":           func(db *gorm.DB, _ string) *gorm.DB { return db.Pluck("name", &[]string{}) },
	"Exec":            func(db *gorm.DB, _ string) *gorm.DB { return db.Exec("SELECT 1") },
	"Row":             func(db *gorm.DB, _ string) *gorm.DB { db.Row(); return nil },
	"Rows":            func(db *gorm.DB, _ string) *gorm.DB { _, _ = db.Rows(); return nil }, //nolint:rowserrcheck,sqlclosecheck // DryRun gives no rows
	"Connection": func(db *gorm.DB, _ string) *gorm.DB {
		_ = db.Connection(func(*gorm.DB) error { return nil })
		return nil
	},
	"SetupJoinTable": func(db *gorm.DB, _ string) *gorm.DB { _ = db.SetupJoinTable(&User{}, "None", &User{}); return nil },
	"Association":    func(db *gorm.DB, _ string) *gorm.DB { db.Association("None"); return nil },
	"Debug":          func(db *gorm.DB, _ string) *gorm.DB { return db.Debug() },
	"Open":           func(*gorm.DB, string) *gorm.DB { return runtimeOpen() },
	"ToSQL": func(db *gorm.DB, _ string) (seen *gorm.DB) {
		db.ToSQL(func(tx *gorm.DB) *gorm.DB { seen = tx; return tx })
		return seen
	},
	"Transaction": func(db *gorm.DB, _ string) (seen *gorm.DB) {
		_ = db.Transaction(func(tx *gorm.DB) error { seen = tx; return nil })
		return seen
	},
	"DB":          func(db *gorm.DB, _ string) *gorm.DB { _, _ = db.DB(); return nil },
	"Get":         func(db *gorm.DB, _ string) *gorm.DB { db.Get("k"); return nil },
	"InstanceGet": func(db *gorm.DB, _ string) *gorm.DB { db.InstanceGet("k"); return nil },
	"Callback":    func(db *gorm.DB, _ string) *gorm.DB { db.Callback(); return nil },
}

// runtimeChoices are the methods whose arguments, or driver, choose between bodies: how many there
// are, and the call of each, in the order of the model (Gorm/Methods.lean).
var runtimeChoices = map[string]struct {
	bodies int
	run    func(db *gorm.DB, body int) *gorm.DB
}{
	"Session": {32, func(db *gorm.DB, body int) *gorm.DB {
		s := &gorm.Session{NewDB: body&16 != 0, Initialized: body&8 != 0, PrepareStmt: body&2 != 0, SkipHooks: body&1 != 0}
		if body&4 != 0 {
			s.Context = context.Background()
		}
		return db.Session(s)
	}},
	"WithContext": {2, func(db *gorm.DB, body int) *gorm.DB {
		if body == 1 {
			return db.WithContext(nil) //nolint:staticcheck // a nil context shares the Statement (#430)
		}
		return db.WithContext(context.Background())
	}},
	"Begin":    {2, func(db *gorm.DB, _ int) *gorm.DB { return db.Begin() }},
	"Commit":   {2, func(db *gorm.DB, _ int) *gorm.DB { return db.Commit() }},
	"Rollback": {2, func(db *gorm.DB, _ int) *gorm.DB { return db.Rollback() }},
	"AddError": {2, func(db *gorm.DB, body int) *gorm.DB {
		if body == 1 {
			_ = db.AddError(nil)
		} else {
			_ = db.AddError(errRuntimeDriver)
		}
		return nil
	}},
}

// runtimePoolOf is the connection under every handle that runtimeOpen returns.
var runtimePoolOf = &runtimePool{}

func runtimeOpen() *gorm.DB {
	db, err := gorm.Open(mysql.New(mysql.Config{Conn: runtimePoolOf, SkipInitializeWithVersion: true}), &gorm.Config{
		DryRun:                 true,
		SkipDefaultTransaction: true,
		Logger:                 logger.New(log.New(io.Discard, "", 0), logger.Config{}),
	})
	if err != nil {
		panic(err)
	}
	return db
}

var runtimeMark = regexp.MustCompile(`mark(\d+)x`)

// runtimeRead reads the registers off gorm.
func runtimeRead(regs []*gorm.DB) []runtimeRegister {
	out := make([]runtimeRegister, len(regs))
	for i, db := range regs {
		st := db.Statement
		var text strings.Builder
		for _, name := range []string{"WHERE", "GROUP BY", "ORDER BY"} {
			fmt.Fprintf(&text, "%+v ", st.Clauses[name].Expression)
		}
		for _, j := range st.Joins {
			text.WriteString(j.Name + " ")
		}
		for name := range st.Preloads {
			text.WriteString(name + " ")
		}
		st.Settings.Range(func(k, _ any) bool {
			fmt.Fprint(&text, k, " ")
			return true
		})
		marks := []int{}
		for _, m := range runtimeMark.FindAllStringSubmatch(text.String(), -1) {
			id, _ := strconv.Atoi(m[1])
			marks = append(marks, id)
		}
		slices.Sort(marks)
		_, tx := st.ConnPool.(gorm.TxCommitter)
		out[i] = runtimeRegister{
			DB:      slices.Index(regs, db),
			Stmt:    slices.IndexFunc(regs, func(o *gorm.DB) bool { return o.Statement == st }),
			Clauses: slices.Compact(marks),
			// gorm adds errors of its own when a query has no model or no condition, which the model
			// leaves out. It keeps those of the driver, of AddError and of a missing transaction.
			Err: db.Error != nil && (strings.Contains(db.Error.Error(), errRuntimeDriver.Error()) ||
				strings.Contains(db.Error.Error(), gorm.ErrInvalidTransaction.Error())),
			Tx: tx,
		}
	}
	return out
}

// runtimeRun runs one step on gorm. It reports false in ran when a Transaction did not call its
// callback, since the model starts where the callback does, and in ok when gorm panicked, as
// FirstOrInit does on a Statement whose model it could not parse.
func runtimeRun(regs []*gorm.DB, s *runtimeStep) (ran, ok bool) {
	defer func() {
		if recover() != nil {
			ran, ok = false, false
		}
	}()
	src := regs[s.Src]
	mark := fmt.Sprintf("mark%dx", s.ID)
	var got *gorm.DB
	if c, ok := runtimeChoices[s.Name]; ok {
		if src.Statement.ConnPool == nil && s.Name == "Begin" {
			// A Begin that failed left no connection, so no driver answers this one.
			s.Body = 1
		}
		runtimePoolOf.fail = s.Body == 1 && (s.Name == "Begin" || s.Name == "Commit" || s.Name == "Rollback")
		got = c.run(src, s.Body)
		runtimePoolOf.fail = false
	} else if run, ok := runtimeMarks[s.Name]; ok {
		got = run(src, mark)
	} else {
		got = runtimeOthers[s.Name](src, mark)
		if s.Name == "Transaction" && got == nil {
			return false, true
		}
	}
	if got != nil {
		regs[s.Dst] = got
	}
	return true, true
}

// runtimeModel is a running grmodel.
type runtimeModel struct {
	in  io.Writer
	out *bufio.Reader
}

func newRuntimeModel(t *testing.T) *runtimeModel {
	t.Helper()
	bin := os.Getenv("GRM_LEAN_MODEL")
	if bin == "" {
		t.Fatal("GRM_LEAN_MODEL is not set: build it with `lake build` in proof/ and set it to proof/.lake/build/bin/grmodel")
	}
	cmd := exec.Command(bin)
	cmd.Stderr = os.Stderr
	in, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_ = in.Close()
		if err := cmd.Wait(); err != nil {
			t.Errorf("the Lean model failed: %v", err)
		}
	})
	return &runtimeModel{in: in, out: bufio.NewReader(out)}
}

// ask sends one request and decodes the answer into v.
func (m *runtimeModel) ask(request map[string]any, v any) error {
	line, err := json.Marshal(request)
	if err != nil {
		return err
	}
	if _, err := m.in.Write(append(line, '\n')); err != nil {
		return err
	}
	answer, err := m.out.ReadBytes('\n')
	if err != nil {
		return err
	}
	if err := json.Unmarshal(answer, v); err != nil {
		return fmt.Errorf("the Lean model answered %s: %w", answer, err)
	}
	return nil
}

// runtimeNames are the methods that the test runs.
func runtimeNames() []string {
	return slices.Sorted(func(yield func(string) bool) {
		for _, seq := range []func(func(string) bool){maps.Keys(runtimeMarks), maps.Keys(runtimeOthers), maps.Keys(runtimeChoices)} {
			for name := range seq {
				if !yield(name) {
					return
				}
			}
		}
	})
}

// runtimeProgram generates a program and runs it on gorm. It returns the steps, and what the
// registers hold after each, and whether gorm panicked, which ends the program. The marks, Session and the calls that begin a transaction are drawn
// more often, since what they share is what later calls depend on.
func runtimeProgram(t *rapid.T) (steps []runtimeStep, reads [][]runtimeRegister, panicked bool) {
	regs := slices.Repeat([]*gorm.DB{runtimeOpen()}, runtimeRegisters)
	marks := slices.Sorted(maps.Keys(runtimeMarks))
	choices := slices.Sorted(maps.Keys(runtimeChoices))
	n := rapid.IntRange(1, 24).Draw(t, "steps")
	for id := 1; id <= n; id++ {
		names := runtimeNames()
		switch rapid.IntRange(0, 3).Draw(t, "kind") {
		case 0:
			names = marks
		case 1:
			names = choices
		}
		s := runtimeStep{
			Name: rapid.SampledFrom(names).Draw(t, "name"),
			Src:  rapid.IntRange(0, runtimeRegisters-1).Draw(t, "src"),
			Dst:  rapid.IntRange(0, runtimeRegisters-1).Draw(t, "dst"),
			ID:   id,
		}
		if c, ok := runtimeChoices[s.Name]; ok {
			s.Body = rapid.IntRange(0, c.bodies-1).Draw(t, "body")
		}
		ran, ok := runtimeRun(regs, &s)
		if !ok {
			return steps, reads, true
		}
		if ran {
			steps = append(steps, s)
			reads = append(reads, runtimeRead(regs))
		}
	}
	return steps, reads, false
}

// TestRuntimeAgreesWithLean holds the Lean port of gorm's instances (proof/GormReuse/Gorm) to gorm.
// It generates sequences of calls over the methods that the port lists, runs each on gorm with
// DryRun, and runs it on the port. After every call, the two must agree on every register: which
// registers hold one *gorm.DB, which reach one Statement, the marks that the Statement holds,
// whether it has an error, and whether its connection is a transaction.
func TestRuntimeAgreesWithLean(t *testing.T) {
	model := newRuntimeModel(t)
	var names []string
	if err := model.ask(map[string]any{"fn": "names"}, &names); err != nil {
		t.Fatal(err)
	}
	slices.Sort(names)
	if want := slices.Sorted(maps.Keys(runtimeLeftOut)); !slices.Equal(names, slices.Sorted(slices.Values(append(runtimeNames(), want...)))) {
		t.Fatalf("the test runs %v and leaves out %v, and the model has %v", runtimeNames(), want, names)
	}

	if f := flag.Lookup("rapid.checks"); f.Value.String() == f.DefValue {
		if err := f.Value.Set("10000"); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = f.Value.Set(f.DefValue) })
	}
	programs, panics, total := 0, 0, 0
	counts := make(map[string]int)
	rapid.Check(t, func(t *rapid.T) {
		steps, reads, panicked := runtimeProgram(t)
		programs++
		if panicked {
			panics++
		}
		var answer [][]runtimeRegister
		if err := model.ask(map[string]any{"fn": "run", "registers": runtimeRegisters, "steps": steps}, &answer); err != nil {
			t.Fatal(err)
		}
		if len(answer) != len(steps) {
			t.Fatalf("the model answered %d of %d steps", len(answer), len(steps))
		}
		marked := make(map[int]bool)
		for i, s := range steps {
			_, marked[s.ID] = runtimeMarks[s.Name]
			total++
			counts[s.Name]++
			for r, want := range reads[i] {
				got := answer[i][r]
				got.Clauses = slices.DeleteFunc(got.Clauses, func(id int) bool { return !marked[id] })
				slices.Sort(got.Clauses)
				if got.DB != want.DB || got.Stmt != want.Stmt || got.Err != want.Err || got.Tx != want.Tx || !slices.Equal(got.Clauses, want.Clauses) {
					t.Fatalf("after step %d of %+v, register %d is %+v on the model and %+v on gorm", i+1, steps[:i+1], r, got, want)
				}
				if want.Stmt != r && want.DB == r {
					counts["a Statement that two *gorm.DB reach"]++
				}
				if want.DB != r && len(want.Clauses) > 1 {
					counts["a *gorm.DB with two marks that two registers hold"]++
				}
				if want.Tx {
					counts["a transaction"]++
				}
				if want.Err {
					counts["an error"]++
				}
			}
		}
	})

	t.Logf("gorm panicked in %d of %d programs", panics, programs)
	if panics > programs/100 {
		t.Errorf("gorm panicked in %d of %d programs, want at most %d", panics, programs, programs/100)
	}

	// A method that the generator stops drawing fails the test, instead of passing it untried.
	floor := total / (10 * len(runtimeNames()))
	for _, name := range runtimeNames() {
		if counts[name] < max(1, floor) {
			t.Errorf("%s ran %d times in %d steps, want at least %d", name, counts[name], total, max(1, floor))
		}
		delete(counts, name)
	}
	for _, shape := range []string{
		"a Statement that two *gorm.DB reach",
		"a *gorm.DB with two marks that two registers hold",
		"a transaction",
		"an error",
	} {
		t.Logf("%s: %d in %d steps", shape, counts[shape], total)
		if counts[shape] < total/10 {
			t.Errorf("%s: %d in %d steps, want at least %d", shape, counts[shape], total, total/10)
		}
	}
}
