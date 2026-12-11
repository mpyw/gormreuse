//go:build leanmodel

package leanmodel

// Generated programs for the differential test of the suggested fix
// (lean_fix_test.go). They are the programs that proof/GormReuse/Reuse/Fix.lean
// is about: a Go function over *gorm.DB values whose calls are chain methods
// and finishers, with `if`s, and no merge of a variable after an `if`.
//
// The discarded statements, such as `q.Where("a")`, are the ones the fix
// reassigns, and every one of them is at the top of the function. In an `if`
// a chain method's result goes to a variable of that arm, and a finisher's
// result is dropped. So no `if` changes a variable that is used after it, and
// go/ssa builds no Phi. A fix that writes `q = q.Where("a")` for a discarded
// statement then makes no Phi either: the value moves, and no edge does.

import (
	"fmt"
	"math/rand/v2"
)

var (
	// fixChainMethods are the methods of gorm that return a chain, and that
	// the analyzer does not take for a query.
	fixChainMethods = []method{
		{"Where", `Where("a")`, true, false},
		{"Order", `Order("a")`, true, false},
		{"Limit", `Limit(1)`, true, false},
		{"Select", `Select("a")`, true, false},
		{"Joins", `Joins("a")`, true, false},
		{"Group", `Group("a")`, true, false},
		{"Unscoped", `Unscoped()`, true, false},
	}
	// fixFinishers run a query. Each returns a *gorm.DB, which the programs
	// drop.
	fixFinishers = []method{
		{"Find", `Find(nil)`, true, true},
		{"First", `First(nil)`, true, true},
		{"Count", `Count(nil)`, true, true},
		{"Create", `Create(nil)`, true, true},
		{"Delete", `Delete(nil)`, true, true},
		{"Take", `Take(nil)`, true, true},
		{"Scan", `Scan(nil)`, true, true},
		{"Update", `Update("a", 1)`, true, true},
	}
)

type fixVar struct {
	name string
	cur  int
	// top is that the variable is declared at the top of the function, where a
	// reassignment makes no Phi. The parameters are not reassigned: the fix
	// withholds a reassignment of one.
	top   bool
	param bool
	reads int
}

type fixGen struct {
	r     *rand.Rand
	next  int
	id    int
	vars  int
	scope []*fixVar
}

// GenerateFix makes n programs from seed.
func GenerateFix(seed uint64, n int) []*Prog {
	g := &fixGen{r: rand.New(rand.NewPCG(seed, seed^0x51ed270b0ceb9d5f))}
	progs := make([]*Prog, n)
	for i := range progs {
		progs[i] = g.prog(i)
	}
	return progs
}

func (g *fixGen) pick(n int) int { return g.r.IntN(n) }

func (g *fixGen) newID() int {
	g.id++
	return g.id
}

func (g *fixGen) prog(i int) *Prog {
	g.next = 2
	g.vars = 0
	g.scope = []*fixVar{
		{name: "db", cur: 0, top: true, param: true},
		{name: "db2", cur: 1, top: true, param: true},
	}
	p := &Prog{Name: fmt.Sprintf("Prog%d", i)}
	// Most functions start with a query that they build on, as in
	// `q := db.Where("a")`, so that the roots that the fix reassigns exist.
	var prelude []Node
	if g.pick(100) < 65 {
		for range 1 + g.pick(2) {
			m := fixChainMethods[g.pick(len(fixChainMethods))]
			recv := g.scope[g.pick(2)]
			recv.reads++
			c := &Call{ID: g.newID(), Name: m.name, RecvVar: recv.name, Recv: recv.cur, Dst: g.next}
			g.next++
			g.declare(c, 0)
			prelude = append(prelude, Node{Call: c})
		}
	}
	preludeVars := g.scope[2:]
	p.Body = append(prelude, g.block(0, 2+g.pick(6))...)
	for _, v := range preludeVars {
		if v.reads == 0 {
			p.Body = append(p.Body, Node{Blank: v.name})
		}
	}
	return p
}

// block makes n statements, and a `_ = v` for each variable it declares that
// nothing reads, so that Go accepts it.
func (g *fixGen) block(depth, n int) []Node {
	mark := len(g.scope)
	var out []Node
	for range n {
		if depth < 2 && g.pick(100) < 22 {
			out = append(out, Node{If: g.ifStmt(depth)})
			continue
		}
		out = append(out, Node{Call: g.call(depth)})
	}
	for _, v := range g.scope[mark:] {
		if v.reads == 0 {
			out = append(out, Node{Blank: v.name})
		}
	}
	g.scope = g.scope[:mark]
	return out
}

func (g *fixGen) ifStmt(depth int) *If {
	s := &If{ID: g.newID(), HasElse: g.pick(100) < 50}
	// A value that an arm gives a variable of the arm is not seen after it.
	s.Then = g.block(depth+1, 1+g.pick(3))
	if s.HasElse {
		s.Else = g.block(depth+1, 1+g.pick(3))
	}
	return s
}

func (g *fixGen) recv() *fixVar {
	var locals []*fixVar
	for _, v := range g.scope {
		if !v.param {
			locals = append(locals, v)
		}
	}
	if len(locals) > 0 && g.pick(100) < 62 {
		return locals[g.pick(len(locals))]
	}
	return g.scope[g.pick(2)]
}

func (g *fixGen) call(depth int) *Call {
	var m method
	if g.pick(100) < 55 {
		m = fixChainMethods[g.pick(len(fixChainMethods))]
	} else {
		m = fixFinishers[g.pick(len(fixFinishers))]
	}
	recv := g.recv()
	recv.reads++
	c := &Call{ID: g.newID(), Name: m.name, RecvVar: recv.name, Recv: recv.cur, Dst: g.next}
	g.next++
	if m.finisher {
		return c
	}
	if depth > 0 {
		g.declare(c, depth)
		return c
	}
	switch roll := g.pick(100); {
	case roll < 38:
		// A discarded statement, which the fix reassigns.
	case roll < 72:
		g.declare(c, depth)
	default:
		var tops []*fixVar
		for _, v := range g.scope {
			if v.top && !v.param {
				tops = append(tops, v)
			}
		}
		if len(tops) == 0 {
			g.declare(c, depth)
			break
		}
		v := tops[g.pick(len(tops))]
		v.cur = c.Dst
		c.DstVar = v.name
	}
	return c
}

func (g *fixGen) declare(c *Call, depth int) {
	g.vars++
	v := &fixVar{name: fmt.Sprintf("v%d", g.vars), cur: c.Dst, top: depth == 0}
	c.DstVar, c.Declare = v.name, true
	g.scope = append(g.scope, v)
}

// DiscardedIDs are the ids of the calls of p whose result no variable keeps.
func DiscardedIDs(p *Prog) map[int]bool {
	out := map[int]bool{}
	var walk func(ns []Node)
	walk = func(ns []Node) {
		for _, n := range ns {
			switch {
			case n.Call != nil && n.Call.DstVar == "":
				out[n.Call.ID] = true
			case n.If != nil:
				walk(n.If.Then)
				walk(n.If.Else)
			}
		}
	}
	walk(p.Body)
	return out
}
