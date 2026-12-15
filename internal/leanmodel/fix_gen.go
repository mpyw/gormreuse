//go:build leanmodel

//declscope:core // one unit with leanmodel.go, which says why

package leanmodel

import (
	"fmt"
	"math/rand/v2"
)

var (
	fixChainMethods = []method{
		{"Where", `Where("a")`, true, false},
		{"Order", `Order("a")`, true, false},
		{"Limit", `Limit(1)`, true, false},
		{"Select", `Select("a")`, true, false},
		{"Joins", `Joins("a")`, true, false},
		{"Group", `Group("a")`, true, false},
		{"Unscoped", `Unscoped()`, true, false},
	}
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
	name  string
	cur   int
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
	p.body = append(prelude, g.block(0, 2+g.pick(6))...)
	for _, v := range preludeVars {
		if v.reads == 0 {
			p.body = append(p.body, Node{Blank: v.name})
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
	switch {
	case m.finisher:
	case depth > 0:
		g.declare(c, depth)
	default:
		g.topLevel(c)
	}
	return c
}

const (
	discardPercent = 38
	declarePercent = 72
)

func (g *fixGen) topLevel(c *Call) {
	roll := g.pick(100)
	if roll < discardPercent {
		return
	}
	if roll < declarePercent {
		g.declare(c, 0)
		return
	}
	var tops []*fixVar
	for _, v := range g.scope {
		if v.top && !v.param {
			tops = append(tops, v)
		}
	}
	if len(tops) == 0 {
		g.declare(c, 0)
		return
	}
	v := tops[g.pick(len(tops))]
	v.cur = c.Dst
	c.DstVar = v.name
}

func (g *fixGen) declare(c *Call, depth int) {
	g.vars++
	v := &fixVar{name: fmt.Sprintf("v%d", g.vars), cur: c.Dst, top: depth == 0}
	c.DstVar, c.Declare = v.name, true
	g.scope = append(g.scope, v)
}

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
	walk(p.body)
	return out
}

// GenerateFixMerge makes programs of the suggested fix that merge a variable
// after an if. The fix is made for each (see generator.fixCall for the rules
// that keep a chain that it reassigns off a merge).
func GenerateFixMerge(seed uint64, n int) []*Prog {
	return generate(seed, n, options{fix: true, hands: -1})
}

func edge(val int, arms ...Step) Edge { return Edge{Val: val, Path: arms} }

// MergePasses is the three programs of merge_fix_needs_second_pass
// (proof/GormReuse/Reuse/FixMerge.lean): the function whose first pass of the
// fix leaves a report, as the fix leaves it after the first pass, and after the
// second. Each is written as the generator writes a program, so a statement is
// a call or an if, and a Session is a call of its own.
func MergePasses() [3]*Prog {
	phi := func(first, second int) []Phi {
		return []Phi{{Dst: 7, Var: "v1", Edges: []Edge{
			edge(first, Step{10, true}, Step{11, true}),
			edge(second, Step{10, true}, Step{11, false}),
			edge(second, Step{10, false}),
		}}}
	}
	session := &Lit{NewDB: "f", Initialized: "f", Context: "f", PrepareStmt: "f", SkipHooks: "f"}
	group := func(id, dst, recv int, recvVar, dstVar string, declare bool) Node {
		return Node{Call: &Call{ID: id, Dst: dst, Recv: recv, Name: "Group", RecvVar: recvVar, DstVar: dstVar, Declare: declare}}
	}
	call := func(id, dst, recv int, name, recvVar, dstVar string) Node {
		return Node{Call: &Call{ID: id, Dst: dst, Recv: recv, Name: name, RecvVar: recvVar, DstVar: dstVar, Declare: dstVar != ""}}
	}
	tail := []Node{
		call(6, 8, 7, "Take", "v1", ""),
		call(7, 9, 7, "Joins", "v1", "v5"), {Blank: "v5"},
	}
	build := func(name string, head []Node, innerThen []Node, joinsRecv int, edges []Phi) *Prog {
		inner := &If{ID: 11, HasElse: true, Then: innerThen,
			Else: []Node{call(4, 5, 3, "Joins", "v2", "v3"), {Blank: "v3"}}}
		outer := &If{ID: 10, HasElse: true,
			Then: []Node{call(2, 3, joinsRecv, "Joins", "v1", "v2"), {If: inner}},
			Else: []Node{call(5, 6, 1, "Where", "db2", "v4"), {Blank: "v4"}},
			Phis: edges}
		body := append(append(append([]Node{}, head...), Node{If: outer}), tail...)
		return &Prog{Name: name, body: body}
	}
	first := build("MergePass0",
		[]Node{group(1, 2, 0, "db", "v1", true)},
		[]Node{group(3, 4, 3, "v2", "v1", false)}, 2, phi(4, 2))
	second := build("MergePass1",
		[]Node{group(1, 2, 0, "db", "v1", true)},
		[]Node{group(3, 4, 3, "v2", "v6", true),
			{Call: &Call{ID: 8, Dst: 10, Recv: 4, Name: "Session", Lit: session, RecvVar: "v6", DstVar: "v1"}}},
		2, phi(10, 2))
	third := build("MergePass2",
		[]Node{group(1, 2, 0, "db", "v0", true),
			{Call: &Call{ID: 9, Dst: 11, Recv: 2, Name: "Session", Lit: session, RecvVar: "v0", DstVar: "v1", Declare: true}}},
		[]Node{group(3, 4, 3, "v2", "v6", true),
			{Call: &Call{ID: 8, Dst: 10, Recv: 4, Name: "Session", Lit: session, RecvVar: "v6", DstVar: "v1"}}},
		11, phi(10, 11))
	return [3]*Prog{first, second, third}
}
