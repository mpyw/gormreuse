package gormreuse_test

import (
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"go/types"
	"maps"
	"math/rand/v2"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"testing"

	"golang.org/x/tools/go/analysis"
	"golang.org/x/tools/go/analysis/analysistest"
	"golang.org/x/tools/go/analysis/checker"
	"golang.org/x/tools/go/packages"

	"github.com/mpyw/gormreuse"
	"github.com/mpyw/gormreuse/internal/goldentest"
)

// fixPropertyNode is a statement of a generated function. Each line it writes
// ends in a comment that names the node, so that a report is known by its
// statement after a fix moved the lines.
type fixPropertyNode struct {
	// head is the line of a statement with no body, or the one that opens the
	// first body.
	head string
	// kind names the shape for the floors.
	kind string
	// def is the variable that the statement declares, and params are those of
	// its body.
	def, param string
	// uses are the variables that the statement reads, and sets the one that it
	// assigns.
	uses []string
	sets string
	// blocks are the bodies. mid opens the second one, and tail closes the last.
	blocks    [][]*fixPropertyNode
	mid, tail string
}

// fixPropertyHelpers are the functions that the generated ones call.
var fixPropertyHelpers = []string{
	`func hand(db *gorm.DB) {
	db.Where("helper_h").Find(nil)
}
`,
	`func build(db *gorm.DB) *gorm.DB {
	return db.Where("helper_b")
}
`,
	`//gormreuse:pure
func pure(db *gorm.DB) {
}
`,
}

// fixPropertyHeader starts the file of the generated functions.
var fixPropertyHeader = `package fixprop

import (
	"context"

	"gorm.io/gorm"
)

var _ = context.Background

` + strings.Join(fixPropertyHelpers, "\n")

type fixPropertyGen struct {
	r    *rand.Rand
	next int
}

// fixPropertyScope is what a statement can see.
type fixPropertyScope struct {
	dbs   []string
	funcs []string
	// loop is whether break and continue have a loop to leave in this function.
	loop bool
	// ret is the return statement of this function.
	ret string
}

func (g *fixPropertyGen) name(prefix string) string {
	g.next++
	return prefix + strconv.Itoa(g.next)
}

func (g *fixPropertyGen) pick(xs ...string) string { return xs[g.r.IntN(len(xs))] }

func (g *fixPropertyGen) chain(v string) string {
	out := v
	for range 1 + g.r.IntN(2) {
		out += g.pick(`.Where("a")`, `.Order("a")`, `.Joins("a")`, `.Limit(1)`)
	}
	return out
}

func (g *fixPropertyGen) finish(v string) string {
	return v + g.pick(`.Find(nil)`, `.Count(nil)`, `.First(nil)`, `.Where("f").Find(nil)`)
}

// block generates the statements of a body. It copies the scope, so that what
// the body declares ends with it.
func (g *fixPropertyGen) block(s fixPropertyScope, depth, n int) []*fixPropertyNode {
	s.dbs, s.funcs = slices.Clone(s.dbs), slices.Clone(s.funcs)
	var out []*fixPropertyNode
	for range n {
		out = append(out, g.stmt(&s, depth))
	}
	return out
}

func (g *fixPropertyGen) stmt(s *fixPropertyScope, depth int) *fixPropertyNode {
	v := s.dbs[g.r.IntN(len(s.dbs))]
	if g.r.IntN(2) == 0 {
		v = s.dbs[len(s.dbs)-1]
	}
	if depth > 0 && g.r.IntN(5) < 2 {
		return g.compound(s, v, depth)
	}
	switch g.r.IntN(17) {
	case 0, 1, 2:
		d := g.name("v")
		n := &fixPropertyNode{kind: "declare", def: d, uses: []string{v}, head: d + " := " + g.chain(v)}
		switch g.r.IntN(8) {
		case 0:
			n.kind, n.head = "alias", d+" := "+v
		case 1:
			n.kind, n.head = "session copy", d+" := "+v+g.pick(`.Session(&gorm.Session{})`, `.Debug()`, `.WithContext(nil)`)
		case 2:
			n.kind, n.head = "isolated copy", d+" := "+v+`.WithContext(context.Background())`
		case 3:
			n.kind, n.head = "builder", d+" := build("+v+")"
		}
		s.dbs = append(s.dbs, d)
		return n
	case 3, 4, 5:
		return &fixPropertyNode{kind: "reassign", head: v + " = " + g.chain(v), uses: []string{v}, sets: v}
	case 6:
		w := s.dbs[g.r.IntN(len(s.dbs))]
		return &fixPropertyNode{kind: "assign", head: v + " = " + g.chain(w), uses: []string{w}, sets: v}
	case 7:
		return &fixPropertyNode{kind: "assign builder", head: v + " = build(" + v + ")", uses: []string{v}, sets: v}
	case 8:
		return &fixPropertyNode{kind: "discard", head: g.chain(v), uses: []string{v}}
	case 9:
		return &fixPropertyNode{kind: "blank", head: "_ = " + g.chain(v), uses: []string{v}}
	case 10:
		return &fixPropertyNode{kind: "hand-off", head: g.pick("hand", "pure") + "(" + v + ")", uses: []string{v}}
	case 11:
		return &fixPropertyNode{kind: "defer or go", head: g.pick("defer ", "go ") + g.pick(g.finish(v), "hand("+v+")"), uses: []string{v}}
	case 12:
		if len(s.funcs) > 0 {
			f := s.funcs[g.r.IntN(len(s.funcs))]
			return &fixPropertyNode{kind: "call a closure", head: g.pick("", "", "defer ", "go ") + f + "()", uses: []string{f}}
		}
	case 13:
		if s.loop {
			return &fixPropertyNode{kind: "break or continue", head: "if c() {", tail: "}", blocks: [][]*fixPropertyNode{{{kind: "jump", head: g.pick("break", "continue")}}}}
		}
	case 14:
		return &fixPropertyNode{kind: "early return", head: "if c() {", tail: "}", blocks: [][]*fixPropertyNode{{{kind: "jump", head: s.ret}}}}
	}
	return &fixPropertyNode{kind: "finisher", head: g.finish(v), uses: []string{v}}
}

// compound generates a statement with a body.
func (g *fixPropertyGen) compound(s *fixPropertyScope, v string, depth int) *fixPropertyNode {
	body := func(s fixPropertyScope) []*fixPropertyNode { return g.block(s, depth-1, 1+g.r.IntN(3)) }
	inner := *s
	switch g.r.IntN(10) {
	case 0, 1:
		return &fixPropertyNode{kind: "if", head: "if c() {", tail: "}", blocks: [][]*fixPropertyNode{body(inner)}}
	case 2:
		return &fixPropertyNode{kind: "if else", head: "if c() {", mid: "} else {", tail: "}", blocks: [][]*fixPropertyNode{body(inner), body(inner)}}
	case 3, 4, 5:
		inner.loop = true
		return &fixPropertyNode{kind: "loop", head: g.pick("for range 3 {", "for c() {", "for i := 0; i < 3; i++ {"), tail: "}", blocks: [][]*fixPropertyNode{body(inner)}}
	}
	inner.loop, inner.ret = false, "return"
	switch g.r.IntN(5) {
	case 0, 1:
		f := g.name("f")
		n := &fixPropertyNode{kind: "stored closure", def: f, head: f + " := func() {", tail: "}", blocks: [][]*fixPropertyNode{body(inner)}}
		s.funcs = append(s.funcs, f)
		return n
	case 2:
		return &fixPropertyNode{kind: "closure called in place", head: g.pick("", "defer ", "go ") + "func() {", tail: "}()", blocks: [][]*fixPropertyNode{body(inner)}}
	case 3:
		p := g.name("p")
		inner.dbs = append(slices.Clone(inner.dbs), p)
		return &fixPropertyNode{kind: "closure with a parameter", param: p, uses: []string{v}, head: "func(" + p + " *gorm.DB) {", tail: "}(" + v + ")", blocks: [][]*fixPropertyNode{body(inner)}}
	default:
		p := g.name("tx")
		inner.dbs = append(slices.Clone(inner.dbs), p)
		inner.ret = "return nil"
		b := append(body(inner), &fixPropertyNode{kind: "jump", head: "return nil"})
		return &fixPropertyNode{kind: "transaction", param: p, uses: []string{v}, head: "_ = " + v + ".Transaction(func(" + p + " *gorm.DB) error {", tail: "})", blocks: [][]*fixPropertyNode{b}}
	}
}

// fixPropertyUnread adds a use after the last statement of the block that
// declares a variable that nothing reads, which Go refuses.
func fixPropertyUnread(block []*fixPropertyNode) []*fixPropertyNode {
	for _, n := range block {
		for i := range n.blocks {
			n.blocks[i] = fixPropertyUnread(n.blocks[i])
		}
	}
	for _, n := range block {
		if n.def == "" || fixPropertyReads(block, n.def) {
			continue
		}
		use := &fixPropertyNode{kind: "finisher", head: n.def + ".Find(nil)", uses: []string{n.def}}
		if n.kind == "stored closure" {
			use = &fixPropertyNode{kind: "call a closure", head: n.def + "()", uses: []string{n.def}}
		}
		// Not after a jump, which ends the block.
		at := len(block)
		if block[at-1].kind == "jump" {
			at--
		}
		block = slices.Insert(block, at, use)
	}
	return block
}

func fixPropertyReads(block []*fixPropertyNode, v string) bool {
	return slices.ContainsFunc(block, func(n *fixPropertyNode) bool {
		return slices.Contains(n.uses, v) || slices.ContainsFunc(n.blocks, func(b []*fixPropertyNode) bool { return fixPropertyReads(b, v) })
	})
}

// fixPropertyValid reports whether Go accepts the names of a block: each is
// declared before it is used, and read somewhere, and a break has a loop to
// leave.
func fixPropertyValid(block []*fixPropertyNode, known []string, loop bool) bool {
	known = slices.Clone(known)
	for _, n := range block {
		if (n.head == "break" || n.head == "continue") && !loop {
			return false
		}
		for _, v := range append(slices.Clone(n.uses), n.sets) {
			if v != "" && !slices.Contains(known, v) {
				return false
			}
		}
		inner := known
		if n.param != "" {
			inner = append(slices.Clone(known), n.param)
		}
		for _, b := range n.blocks {
			if !fixPropertyValid(b, inner, n.kind == "loop" || loop && !strings.Contains(n.head, "func(")) {
				return false
			}
		}
		if n.def != "" {
			if !fixPropertyReads(block, n.def) {
				return false
			}
			known = append(known, n.def)
		}
	}
	return true
}

// fixPropertyRender writes the functions as one file.
func fixPropertyRender(progs [][]*fixPropertyNode) string {
	var b strings.Builder
	b.WriteString(fixPropertyHeader)
	line := 0
	for i, p := range progs {
		fmt.Fprintf(&b, "\nfunc f%d(db, db2 *gorm.DB, c func() bool) {\n", i)
		fixPropertyWrite(&b, p, 1, &line)
		b.WriteString("}\n")
	}
	return b.String()
}

// fixPropertyWrite writes a body. line counts the statements of the file, and
// numbers their comments.
func fixPropertyWrite(b *strings.Builder, nodes []*fixPropertyNode, indent int, line *int) {
	write := func(s string) {
		fmt.Fprintf(b, "%s%s // s%d\n", strings.Repeat("\t", indent), s, *line)
		*line++
	}
	for _, n := range nodes {
		write(n.head)
		for i, inner := range n.blocks {
			if i > 0 {
				write(n.mid)
			}
			fixPropertyWrite(b, inner, indent+1, line)
		}
		if n.tail != "" {
			write(n.tail)
		}
	}
}

var (
	fixPropertyMark = regexp.MustCompile(`// s(\d+)$`)
	fixPropertyFunc = regexp.MustCompile(`(?m)^func f(\d+)\(`)
)

// fixPropertyPass is one run of the analyzer over the functions.
type fixPropertyPass struct {
	source string
	fixed  string
	// reports are the reports of each function: the statement and the kind of
	// message.
	reports []map[string]bool
	// bodies and fixedBodies are the source of each function before and after
	// its fixes.
	bodies, fixedBodies []string
	errs                []string
}

// fixPropertyReuse is how the report of a reuse starts, up to its details.
const fixPropertyReuse = "*gorm.DB reused"

var fixPropertyDetail = regexp.MustCompile(`[:;(].*`)

// fixPropertyLoader type-checks generated packages in this process. The gorm
// stub and what it imports are loaded once, so that a run costs no `go list`.
type fixPropertyLoader struct {
	fset *token.FileSet
	deps map[string]*packages.Package
	path string
}

func newFixPropertyLoader(t *testing.T) *fixPropertyLoader {
	t.Helper()
	l := &fixPropertyLoader{fset: token.NewFileSet(), deps: map[string]*packages.Package{}, path: filepath.Join(t.TempDir(), "p.go")}
	pkgs, err := packages.Load(&packages.Config{
		Mode: packages.LoadAllSyntax,
		Fset: l.fset,
		Env:  append(os.Environ(), "GOPATH="+analysistest.TestData(), "GO111MODULE=off", "GOPROXY=off"),
	}, "context", "gorm.io/gorm")
	if err != nil {
		t.Fatal(err)
	}
	if packages.PrintErrors(pkgs) > 0 {
		t.Fatal("the gorm stub does not load")
	}
	for _, p := range pkgs {
		l.deps[p.PkgPath] = p
	}
	return l
}

// Import implements types.Importer.
func (l *fixPropertyLoader) Import(path string) (*types.Package, error) {
	if p := l.deps[path]; p != nil {
		return p.Types, nil
	}
	return nil, fmt.Errorf("the generated package imports %s", path)
}

// load type-checks files, by path, as the package pkgPath. It returns what the
// type checker refuses.
func (l *fixPropertyLoader) load(t *testing.T, pkgPath string, files map[string]string) (*packages.Package, []string) {
	t.Helper()
	var errs []string
	pkg := &packages.Package{
		ID: pkgPath, Name: pkgPath, PkgPath: pkgPath, Fset: l.fset, TypesSizes: types.SizesFor("gc", runtime.GOARCH), Imports: l.deps,
		TypesInfo: &types.Info{
			Types: map[ast.Expr]types.TypeAndValue{}, Defs: map[*ast.Ident]types.Object{}, Uses: map[*ast.Ident]types.Object{},
			Implicits: map[ast.Node]types.Object{}, Instances: map[*ast.Ident]types.Instance{}, Scopes: map[ast.Node]*types.Scope{},
			Selections: map[*ast.SelectorExpr]*types.Selection{}, FileVersions: map[*ast.File]string{},
		},
	}
	for _, path := range slices.Sorted(maps.Keys(files)) {
		if err := os.WriteFile(path, []byte(files[path]), 0o644); err != nil {
			t.Fatal(err)
		}
		file, err := parser.ParseFile(l.fset, path, files[path], parser.ParseComments|parser.SkipObjectResolution)
		if err != nil {
			return nil, []string{err.Error()}
		}
		pkg.GoFiles, pkg.CompiledGoFiles = append(pkg.GoFiles, path), append(pkg.CompiledGoFiles, path)
		pkg.Syntax = append(pkg.Syntax, file)
	}
	conf := types.Config{Importer: l, Sizes: pkg.TypesSizes, Error: func(err error) { errs = append(errs, err.Error()) }}
	pkg.Types, _ = conf.Check(pkgPath, l.fset, pkg.Syntax, pkg.TypesInfo)
	return pkg, errs
}

func (l *fixPropertyLoader) analyze(t *testing.T, source string, n int) fixPropertyPass {
	t.Helper()
	out := fixPropertyPass{source: source, reports: make([]map[string]bool, n), bodies: fixPropertyBodies(source, n)}
	for i := range out.reports {
		out.reports[i] = map[string]bool{}
	}
	var pkg *packages.Package
	if pkg, out.errs = l.load(t, "fixprop", map[string]string{l.path: source}); len(out.errs) > 0 {
		return out
	}
	graph, err := checker.Analyze([]*analysis.Analyzer{gormreuse.Analyzer}, []*packages.Package{pkg}, nil)
	if err != nil {
		t.Fatal(err)
	}
	act := graph.Roots[0]
	if act.Err != nil {
		t.Fatal(act.Err)
	}
	fixed := goldentest.ApplyEdits(l.fset, l.path, []byte(source), act.Diagnostics)
	out.fixed = string(fixed)
	out.fixedBodies = fixPropertyBodies(out.fixed, n)
	lines := strings.Split(source, "\n")
	owner := make([]int, len(lines)+1)
	at := -1
	for i, l := range lines {
		if m := fixPropertyFunc.FindStringSubmatch(l); m != nil {
			at, _ = strconv.Atoi(m[1])
		}
		owner[i+1] = at
	}
	for _, d := range act.Diagnostics {
		line := l.fset.Position(d.Pos).Line
		where := "added line"
		if m := fixPropertyMark.FindStringSubmatch(lines[line-1]); m != nil {
			where = "s" + m[1]
		}
		if f := owner[line]; f >= 0 {
			out.reports[f][where+": "+strings.TrimSpace(fixPropertyDetail.ReplaceAllString(d.Message, ""))] = true
		}
	}
	return out
}

// fixPropertyBodies splits a file into its functions. What comes before a
// function's func line, such as a directive, goes with it.
func fixPropertyBodies(source string, n int) []string {
	out := make([]string, n)
	parts := strings.Split(source[strings.Index(source, "func pure("):], "\n}\n")
	parts[0] = parts[0][strings.Index(parts[0], "\n")+1:]
	for _, p := range parts {
		if m := fixPropertyFunc.FindStringSubmatch(p); m != nil {
			i, _ := strconv.Atoi(m[1])
			out[i] = strings.TrimSpace(p) + "\n}"
		}
	}
	return out
}

// fixPropertyRuns is how many times -fix runs. The last run must change
// nothing.
const fixPropertyRuns = 4

// fixPropertyWrong is what is wrong with a function.
type fixPropertyWrong struct {
	why string
	// known is set for what #454 explains: a reuse of a merged value that only
	// shows up once the value's first root is fixed. The next run reports it,
	// or a third run fixes it.
	known bool
}

// check runs -fix over the functions fixPropertyRuns times, and returns what
// is wrong with each function, by its index.
func (l *fixPropertyLoader) check(t *testing.T, progs [][]*fixPropertyNode, counts map[string]int) map[int]fixPropertyWrong {
	t.Helper()
	source := fixPropertyRender(progs)
	wrong := map[int]fixPropertyWrong{}
	first := make([]int, len(progs)) // How many reports each function starts with
	var before fixPropertyPass
	for run := 1; run <= fixPropertyRuns; run++ {
		now := l.analyze(t, source, len(progs))
		if len(now.errs) > 0 {
			t.Fatalf("the source does not compile after %d runs:\n%s", run-1, strings.Join(now.errs[:min(5, len(now.errs))], "\n"))
		}
		for i := range progs {
			changed := now.fixedBodies[i] != now.bodies[i]
			if changed {
				counts[fmt.Sprintf("changed by run %d", run)]++
			}
			switch {
			case run == 1:
				first[i] = len(now.reports[i])
				if first[i] > 0 {
					counts["with a report"]++
				}
			case run == fixPropertyRuns && first[i] > 0 && len(now.reports[i]) == 0:
				counts["with every report removed"]++
			}
			if run > 1 {
				for _, report := range slices.Sorted(maps.Keys(now.reports[i])) {
					if known := strings.HasSuffix(report, fixPropertyReuse); !before.reports[i][report] && (wrong[i].why == "" || !known) {
						wrong[i] = fixPropertyWrong{fmt.Sprintf("run %d of -fix adds the report %q:\n%s", run-1, report, now.bodies[i]), known}
					}
				}
			}
			switch {
			case changed && run == fixPropertyRuns:
				wrong[i] = fixPropertyWrong{fmt.Sprintf("run %d of -fix still changes it:\n%s", run, now.fixedBodies[i]), false}
			case changed && run > 2 && wrong[i].why == "":
				wrong[i] = fixPropertyWrong{fmt.Sprintf("run %d of -fix still changes it:\n%s", run, now.fixedBodies[i]), true}
			}
		}
		before, source = now, now.fixed
	}
	return wrong
}

// fixPropertyShrink takes statements out of the functions for as long as check
// says that something is wrong with them. It tries the candidates of all the
// functions in one package, and returns what is wrong with each.
func fixPropertyShrink(progs [][]*fixPropertyNode, check func([][]*fixPropertyNode) map[int]string) (small [][]*fixPropertyNode, why []string) {
	small, why = slices.Clone(progs), make([]string, len(progs))
	for {
		var all [][]*fixPropertyNode
		var owner []int
		for i, p := range small {
			for _, c := range append(fixPropertyWithout(p, p), append(fixPropertySmaller(p), p)...) {
				if len(c) > 0 && fixPropertyValid(c, []string{"db", "db2"}, false) {
					all, owner = append(all, c), append(owner, i)
				}
			}
		}
		wrong := check(all)
		found, last := false, -1
		for k, i := range owner {
			if wrong[k] == "" || i == last {
				continue
			}
			last = i
			why[i] = wrong[k]
			if k+1 < len(owner) && owner[k+1] == i {
				small[i], found = all[k], true
			}
		}
		if !found {
			return small, why
		}
	}
}

// fixPropertyWithout lists the function with one declared variable gone, and
// all that reads it.
func fixPropertyWithout(root, block []*fixPropertyNode) [][]*fixPropertyNode {
	var out [][]*fixPropertyNode
	for _, n := range block {
		if n.def != "" {
			out = append(out, fixPropertyDrop(root, n.def))
		}
		for _, b := range n.blocks {
			out = append(out, fixPropertyWithout(root, b)...)
		}
	}
	return out
}

func fixPropertyDrop(block []*fixPropertyNode, v string) []*fixPropertyNode {
	var out []*fixPropertyNode
	for _, n := range block {
		if n.def == v || n.sets == v || slices.Contains(n.uses, v) {
			if n.def != "" && n.def != v {
				return fixPropertyDrop(fixPropertyDrop(block, n.def), v)
			}
			continue
		}
		c := *n
		c.blocks = nil
		for _, b := range n.blocks {
			c.blocks = append(c.blocks, fixPropertyDrop(b, v))
		}
		out = append(out, &c)
	}
	return out
}

// fixPropertySmaller lists the block with one statement taken out, or replaced
// by its body.
func fixPropertySmaller(block []*fixPropertyNode) [][]*fixPropertyNode {
	var out [][]*fixPropertyNode
	for i, n := range block {
		if n.head == "return nil" && i == len(block)-1 {
			continue // the end of a Transaction callback
		}
		out = append(out, slices.Delete(slices.Clone(block), i, i+1))
	}
	for i, n := range block {
		for j, b := range n.blocks {
			if n.param == "" && (n.kind == "if" || n.kind == "if else" || n.kind == "loop") {
				out = append(out, slices.Replace(slices.Clone(block), i, i+1, b...))
			}
			for _, s := range fixPropertySmaller(b) {
				c := *n
				c.blocks = slices.Clone(n.blocks)
				c.blocks[j] = s
				out = append(out, slices.Replace(slices.Clone(block), i, i+1, &c))
			}
		}
	}
	return out
}

// fixPropertyCountKinds counts the statements of each kind.
func fixPropertyCountKinds(counts map[string]int, block []*fixPropertyNode) {
	for _, n := range block {
		counts[n.kind]++
		for _, b := range n.blocks {
			fixPropertyCountKinds(counts, b)
		}
	}
}

// fixPropertySeed and fixPropertyCount are the programs of a plain run, which
// fixPropertyFloors and fixPropertyKnown are for.
const (
	fixPropertySeed  = 1
	fixPropertyCount = 2000
)

// fixPropertyRunSeed returns the seed of a run. plain is false when
// FIX_PROPERTY_SEED asks for other functions than those that the floors and the
// caps are for.
func fixPropertyRunSeed(t *testing.T) (seed uint64, plain bool) {
	t.Helper()
	seed = fixPropertySeed
	if v := os.Getenv("FIX_PROPERTY_SEED"); v != "" {
		var err error
		if seed, err = strconv.ParseUint(v, 10, 64); err != nil {
			t.Fatal(err)
		}
	}
	return seed, seed == fixPropertySeed
}

// fixPropertyPrograms generates the functions of a run, and counts their
// statements. plain is that of fixPropertyRunSeed.
func fixPropertyPrograms(t *testing.T, n int, counts map[string]int) (progs [][]*fixPropertyNode, plain bool) {
	t.Helper()
	seed, plain := fixPropertyRunSeed(t)
	progs = make([][]*fixPropertyNode, n)
	for i := range progs {
		g := &fixPropertyGen{r: rand.New(rand.NewPCG(seed, uint64(i)))}
		progs[i] = fixPropertyUnread(g.block(fixPropertyScope{dbs: []string{"db", "db2", "db"}, ret: "return"}, 3, 2+g.r.IntN(5)))
		fixPropertyCountKinds(counts, progs[i])
	}
	return progs, plain
}

// TestPropertyFixSettles runs -fix again and again over generated functions
// with loops, closures, hand-offs, defer and go, and holds it to what no
// single fixture shows (#428):
//
//   - the fixed code compiles
//   - no run adds a report
//   - the second run is the last that changes anything
//
// The Lean model has none of these shapes. The functions of #454 break the
// last two in a known way, and fixPropertyKnown caps how many do. No function
// may need a run after the third.
//
// FIX_PROPERTY_SEED runs it on other functions, without the floors and the cap.
func TestPropertyFixSettles(t *testing.T) {
	t.Parallel()
	counts := map[string]int{}
	progs, plain := fixPropertyPrograms(t, fixPropertyCount, counts)
	l := newFixPropertyLoader(t)
	wrong := l.check(t, progs, counts)

	var bad, known [][]*fixPropertyNode
	for _, i := range slices.Sorted(maps.Keys(wrong)) {
		if wrong[i].known {
			known = append(known, progs[i])
		} else {
			bad = append(bad, progs[i])
		}
	}
	counts["wrong as #454 explains"] = len(known)
	for _, k := range slices.Sorted(maps.Keys(counts)) {
		t.Logf("%-28s %d", k, counts[k])
	}
	if plain {
		for kind, floor := range fixPropertyFloors {
			if counts[kind] < floor {
				t.Errorf("only %d of %q, and the floor is %d: the generator no longer makes that shape", counts[kind], kind, floor)
			}
		}
		if len(known) > fixPropertyKnown {
			t.Errorf("%d functions are wrong in the way that #454 explains, and there were %d", len(known), fixPropertyKnown)
			l.show(t, known, true)
		}
	}
	if len(bad) > 0 {
		t.Errorf("-fix goes wrong on %d of %d functions", len(bad), len(progs))
		l.show(t, bad, false)
	}
}

// show reports the first few of progs, as small as they get.
func (l *fixPropertyLoader) show(t *testing.T, progs [][]*fixPropertyNode, known bool) {
	t.Helper()
	small, why := fixPropertyShrink(progs[:min(len(progs), 5)], func(all [][]*fixPropertyNode) map[int]string {
		out := map[int]string{}
		for i, w := range l.check(t, all, map[string]int{}) {
			if w.known == known {
				out[i] = w.why
			}
		}
		return out
	})
	bodies := fixPropertyBodies(fixPropertyRender(small), len(small))
	for i := range small {
		t.Errorf("%s\n\nbefore any fix:\n%s", why[i], bodies[i])
	}
}

// fixPropertyKnown is how many functions of a plain run #454 explains.
const fixPropertyKnown = 5

// fixPropertyFloors are the least counts of a plain run: of each kind of
// statement, and of the functions that the fixes change and clear.
var fixPropertyFloors = map[string]int{}
