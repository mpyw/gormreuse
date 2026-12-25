//go:build leanmodel

//declscope:core // one unit with leanmodel.go, which says why

package leanmodel

import (
	"fmt"
	"math/rand/v2"
	"slices"
)

// The generator builds a Go function and, beside it, the control flow graph
// that go/ssa builds for it. go/ssa decides where a Phi goes and in what
// order its edges are only after it has simplified the graph
// (blockopt.go, optimizeBlocks), before lifting variables to registers
// (lift.go). The simplification takes a join away when nothing follows its
// `if` in the arm (jumpThreading), and the Phi of the join around it then has
// an edge for each way into the inner one. The generator makes the same
// graph, simplifies it the same way, and reads the Phis off it.

// options tune what the generator makes. A zero field is the default.
type options struct {
	// hands is the chance, in percent, that a statement is a hand-off.
	hands int
	// ifs is the chance, in percent, that a statement is an if.
	ifs int
	// fix makes programs of chain methods and finishers only, for the test of
	// the suggested fix.
	fix bool
}

// sval is the value of a variable: a number, or the Phi of a join that is
// known only once the graph is simplified.
type sval struct {
	val      int
	resolved bool
	ite      *sblock
	node     *If
	v        *varState
}

type varState struct {
	name  string
	cur   *sval
	reads int
	// merge says that the variable may be written in an arm, so that a Phi
	// merges its values. The programs of the suggested fix discard no chain
	// on such a variable, and never write it in an arm otherwise.
	merge bool
}

// sedge is a way into a block, and the arms that control takes to come in
// by it.
type sedge struct {
	from *sblock
	path []Step
}

// sblock is a basic block of the graph that go/ssa builds before it lifts.
type sblock struct {
	// instrs counts what the block holds besides its last instruction.
	instrs int
	// jump is that the last instruction is a jump, not an if or a return.
	jump  bool
	preds []*sedge
	succs []*sblock
	// env is the value of every variable in scope at the end of the block.
	env  map[*varState]*sval
	dead bool
}

type gen struct {
	r       *rand.Rand
	next    int
	id      int
	vars    int
	ncallee int
	opt     options

	blocks []*sblock
	cur    *sblock
	path   []Step
	scope  []*varState
	// force is the variable that the next call of a program of the suggested
	// fix writes (see forceMerge).
	force *varState
	// declareMerge makes the first call of a program of the suggested fix
	// declare a variable that may merge.
	declareMerge bool
	// preludeD is 1 when the next call of a program of the suggested fix
	// declares a variable that never merges, and 2 when the call after it
	// drops a chain on it.
	preludeD int
	dvar     *varState
	// written is the variables that the arms of the if being made wrote.
	written []*varState
	// readNext is a variable that an if wrote and merged, which the next call
	// reads, so that its Phi is not dead.
	readNext *varState
	// uses are the values that instructions read, resolved at the end.
	uses []usage
}

type usage struct {
	ref *sval
	set func(int)
}

// Generate makes n programs from seed.
func Generate(seed uint64, n int) []*Prog { return generate(seed, n, options{}) }

func generate(seed uint64, n int, opt options) []*Prog {
	if opt.hands == 0 {
		opt.hands = 14
	}
	if opt.hands < 0 {
		opt.hands = 0
	}
	if opt.ifs == 0 {
		opt.ifs = 22
	}
	g := &gen{r: rand.New(rand.NewPCG(seed, seed^0x9e3779b97f4a7c15)), opt: opt}
	progs := make([]*Prog, n)
	for i := range progs {
		progs[i] = g.prog(i)
	}
	return progs
}

func (g *gen) pick(n int) int { return g.r.IntN(n) }

func (g *gen) chance(percent int) bool { return g.r.IntN(100) < percent }

func (g *gen) fresh() int {
	g.next++
	return g.next - 1
}

func (g *gen) newID() int {
	g.id++
	return g.id
}

func (g *gen) newBlock() *sblock {
	b := &sblock{jump: true}
	g.blocks = append(g.blocks, b)
	return b
}

func (g *gen) addEdge(a, b *sblock) {
	a.succs = append(a.succs, b)
	b.preds = append(b.preds, &sedge{from: a, path: slices.Clone(g.path)})
}

func (g *gen) snapshot() map[*varState]*sval {
	env := make(map[*varState]*sval, len(g.scope))
	for _, v := range g.scope {
		env[v] = v.cur
	}
	return env
}

func (g *gen) prog(i int) *Prog {
	g.next = 2
	g.vars = 0
	g.blocks, g.path, g.uses = nil, nil, nil
	p := &Prog{Name: fmt.Sprintf("Prog%d", i)}
	db := &varState{name: "db", cur: &sval{val: 0, resolved: true}}
	db2 := &varState{name: "db2", cur: &sval{val: 1, resolved: true}}
	g.scope = []*varState{db, db2}
	g.force, g.readNext = nil, nil
	g.declareMerge = g.opt.fix && g.chance(60)
	g.preludeD, g.dvar = 0, nil
	if g.opt.fix && g.chance(40) {
		g.preludeD = 1
	}
	g.cur = g.newBlock()
	p.body = g.block(0, 2+g.pick(4))
	g.cur.instrs++ // the return
	g.cur.jump = false
	g.optimize()
	for _, u := range g.uses {
		u.set(g.resolve(u.ref))
	}
	return p
}

// block makes n statements, and a `_ = v` for each variable it declares that
// nothing reads, so that Go accepts it.
func (g *gen) block(depth, n int) []Node {
	mark := len(g.scope)
	var out []Node
	for range n {
		roll := g.pick(100)
		switch {
		case depth < 3 && roll < g.opt.ifs:
			out = append(out, Node{If: g.ifStmt(depth)})
		case g.opt.hands > 0 && roll < g.opt.ifs+g.opt.hands:
			out = append(out, Node{Hand: g.hand()})
			g.cur.instrs++
		default:
			out = append(out, Node{Call: g.call()})
			g.cur.instrs++
		}
	}
	for _, v := range g.scope[mark:] {
		if v.reads == 0 {
			out = append(out, Node{Blank: v.name})
			g.cur.instrs++
		}
	}
	g.scope = g.scope[:mark]
	return out
}

func (g *gen) ifStmt(depth int) *If {
	s := &If{ID: g.newID(), HasElse: g.chance(50)}
	g.cur.instrs++ // the load of the condition
	cond := g.cur
	cond.jump = false
	cond.env = g.snapshot()

	t := g.newBlock()
	d := g.newBlock()
	e := d
	if s.HasElse {
		e = g.newBlock()
	}
	g.path = append(g.path, Step{s.ID, true})
	g.addEdge(cond, t)
	g.path[len(g.path)-1].Taken = false
	g.addEdge(cond, e)

	pre := g.snapshot()
	vars := slices.Clone(g.scope)

	g.path[len(g.path)-1].Taken = true
	g.cur = t
	g.forceMerge()
	s.Then = g.block(depth+1, 1+g.pick(3))
	thenEnd := g.cur
	thenEnd.env = g.snapshot()
	g.addEdge(thenEnd, d)
	for _, v := range vars {
		v.cur = pre[v]
	}

	elseEnd := cond
	if s.HasElse {
		g.path[len(g.path)-1].Taken = false
		g.cur = e
		g.forceMerge()
		s.Else = g.block(depth+1, 1+g.pick(3))
		elseEnd = g.cur
		elseEnd.env = g.snapshot()
		g.addEdge(elseEnd, d)
		for _, v := range vars {
			v.cur = pre[v]
		}
	}
	g.path = g.path[:len(g.path)-1]

	for _, v := range vars {
		if thenEnd.env[v] != pre[v] || elseEnd.env[v] != pre[v] {
			v.cur = &sval{ite: d, node: s, v: v}
		}
	}
	if g.opt.fix && len(g.written) > 0 {
		g.readNext = g.written[g.pick(len(g.written))]
		g.written = g.written[:0]
	}
	g.cur = d
	return s
}

// optimize is optimizeBlocks of go/ssa: it threads a jump through a block
// that holds nothing else. A block that fuses with the next one would change
// what a block is, and the generator does not make one.
func (g *gen) optimize() {
	for changed := true; changed; {
		changed = false
		for _, b := range g.blocks {
			if b.dead {
				continue
			}
			if len(b.succs) == 1 && len(b.succs[0].preds) == 1 {
				panic("the generator made blocks that go/ssa fuses")
			}
			if g.thread(b) {
				changed = true
			}
		}
	}
}

// thread is jumpThreading: a->b->c becomes a->c if b is just a jump. The
// first way into b takes b's place among the ways into c, and the others
// come last.
func (g *gen) thread(b *sblock) bool {
	if b == g.blocks[0] || b.instrs != 0 || !b.jump {
		return false
	}
	c := b.succs[0]
	for j, e := range b.preds {
		a := e.from
		i := slices.Index(a.succs, b)
		a.succs[i] = c
		if len(a.succs) == 2 && a.succs[0] == c && a.succs[1] == c {
			panic("the generator made an if with one target")
		}
		moved := &sedge{from: a, path: e.path}
		if j == 0 {
			k := slices.IndexFunc(c.preds, func(p *sedge) bool { return p.from == b })
			c.preds[k] = moved
		} else {
			c.preds = append(c.preds, moved)
		}
	}
	b.dead = true
	return true
}

// resolve is the value that go/ssa's lifting gives sv: the value its edges
// agree on, or a Phi of them. A Phi that nothing reads is never made, which
// is what removeDeadPhis leaves.
func (g *gen) resolve(sv *sval) int {
	if sv.resolved {
		return sv.val
	}
	if sv.ite.dead {
		panic("a value of a join that go/ssa threads away is read")
	}
	var edges []Edge
	same := true
	for _, p := range sv.ite.preds {
		val := g.resolve(p.from.env[sv.v])
		edges = append(edges, Edge{Val: val, Path: p.path})
		if val != edges[0].Val {
			same = false
		}
	}
	sv.resolved = true
	if same {
		sv.val = edges[0].Val
		return sv.val
	}
	sv.val = g.fresh()
	sv.node.Phis = append(sv.node.Phis, Phi{Dst: sv.val, Edges: edges, Var: sv.v.name})
	return sv.val
}

func (g *gen) use(ref *sval, set func(int)) {
	g.uses = append(g.uses, usage{ref, set})
}

func (g *gen) newVar() *varState {
	g.vars++
	return &varState{name: fmt.Sprintf("v%d", g.vars)}
}

func (g *gen) methodTable() []method {
	switch roll := g.pick(100); {
	case roll < 58:
		return branchMethods
	case roll < 80:
		return immutableMethods
	case roll < 92:
		return selfMethods
	default:
		return stateMethods
	}
}

func (g *gen) call() *Call {
	if g.opt.fix {
		return g.fixCall()
	}
	table := g.methodTable()
	m := table[g.pick(len(table))]
	recv := g.scope[g.pick(len(g.scope))]
	recv.reads++
	c := &Call{ID: g.newID(), Name: m.name, RecvVar: recv.name}
	g.use(recv.cur, func(v int) { c.Recv = v })
	c.Lit = g.litOf(m)
	c.Dst = g.fresh()
	if !m.returnsDB {
		return c
	}
	dst := &sval{val: c.Dst, resolved: true}
	switch roll := g.pick(100); {
	case roll < 35:
	case roll < 70:
		v := g.newVar()
		v.cur = dst
		c.DstVar, c.Declare = v.name, true
		g.scope = append(g.scope, v)
	default:
		v := g.scope[g.pick(len(g.scope))]
		v.cur = dst
		c.DstVar = v.name
	}
	return c
}

func (g *gen) fld() string {
	switch roll := g.pick(100); {
	case roll < 60:
		return "f"
	case roll < 85:
		return "t"
	default:
		return "unk"
	}
}

// litOf returns what a call of m passes: a literal for most Sessions, and a
// nil context for some WithContext calls.
func (g *gen) litOf(m method) *Lit {
	switch {
	case m.name == "Session" && g.chance(75):
		return g.lit()
	case m.name == "WithContext" && g.chance(40):
		return &Lit{NewDB: "f", Initialized: "f", Context: "f", PrepareStmt: "f", SkipHooks: "f"}
	default:
		return nil
	}
}

func (g *gen) lit() *Lit {
	l := &Lit{NewDB: g.fld(), Initialized: g.fld(), PrepareStmt: g.fld(), SkipHooks: g.fld(), Context: "f"}
	if g.chance(25) {
		l.Context = "t"
	}
	return l
}

func (g *gen) hand() *Hand {
	src := g.scope[g.pick(len(g.scope))]
	src.reads++
	h := &Hand{ID: g.newID(), SrcVar: src.name}
	g.use(src.cur, func(v int) { h.Src = v })
	switch roll := g.pick(100); {
	case roll < 15:
		h.Callee = Callee{ID: g.newID(), Kind: "send"}
	case roll < 30:
		h.Callee = Callee{ID: g.newID(), Kind: "iface"}
	default:
		h.Callee = g.callee()
	}
	return h
}

// callee makes a function that gets the *gorm.DB. Its calls are on the
// parameter, or on what a call of it returns, so the function is the shape
// of Callee.prog in the Lean model.
func (g *gen) callee() Callee {
	g.ncallee++
	c := Callee{ID: g.newID(), Kind: "fn", Name: fmt.Sprintf("callee%d", g.ncallee)}
	switch roll := g.pick(100); {
	case roll < 30:
		c.Pure = true
	case roll < 65:
		c.ImmutableParam = true
	}
	type local struct {
		name string
		val  int
		used bool
	}
	vals := []*local{{name: "db", val: 0, used: true}}
	next := 1
	for range 1 + g.pick(3) {
		m := g.calleeMethod(c)
		recv := vals[g.pick(len(vals))]
		recv.used = true
		k := Call{ID: g.newID(), Recv: recv.val, Name: m.name, RecvVar: recv.name, Dst: next}
		next++
		k.Lit = g.litOf(m)
		if m.returnsDB && !m.finisher && (c.ImmutableParam || g.chance(75)) {
			v := &local{name: fmt.Sprintf("a%d", next), val: k.Dst}
			k.DstVar, k.Declare = v.name, true
			vals = append(vals, v)
		}
		c.Body = append(c.Body, k)
	}
	for _, v := range vals {
		if v.used {
			continue
		}
		c.Body = append(c.Body, Call{ID: g.newID(), Recv: v.val, Name: "Find", RecvVar: v.name, Dst: next})
		next++
	}
	return c
}

// calleeMethod picks a method for a function's body. A pure function gets
// one that branches less often, and the others a chain: the directive of an
// immutable-param function must matter for it to be needed.
func (g *gen) calleeMethod(c Callee) method {
	if c.Pure && g.chance(70) {
		table := append(append(append([]method(nil), immutableMethods...), selfMethods...), stateMethods...)
		return table[g.pick(len(table))]
	}
	if g.chance(80) {
		return branchMethods[g.pick(len(branchMethods))]
	}
	table := g.methodTable()
	return table[g.pick(len(table))]
}

// fixCall is a call of the programs of the suggested fix: a chain method,
// whose result is dropped, kept in a new variable, or written to a variable
// that is not a parameter, or a finisher, whose result nothing reads. A chain
// is dropped only at the top of the function, on a variable that is never
// written in an arm, so that the fix's reassignment makes no Phi and no Phi
// merges the value it reassigns. A variable is written in an arm only when it
// may merge (varState.merge).
func (g *gen) fixCall() *Call {
	var m method
	if g.chance(55) {
		m = fixChainMethods[g.pick(len(fixChainMethods))]
	} else {
		m = fixFinishers[g.pick(len(fixFinishers))]
	}
	roll := g.pick(100)
	forced := g.force
	g.force = nil
	if forced != nil {
		m, roll = fixChainMethods[g.pick(len(fixChainMethods))], 100
		g.written = append(g.written, forced)
	}
	declareMerge := g.declareMerge && forced == nil
	if declareMerge {
		g.declareMerge = false
		m, roll = fixChainMethods[g.pick(len(fixChainMethods))], 50
	}
	top := len(g.path) == 0
	var recv *varState
	declareD := false
	if g.preludeD > 0 && top && forced == nil && !declareMerge && g.readNext == nil {
		m = fixChainMethods[g.pick(len(fixChainMethods))]
		if g.preludeD == 1 {
			g.preludeD, declareD, roll = 2, true, 50
		} else {
			g.preludeD, recv, roll = 0, g.dvar, 0
		}
	}
	if g.readNext != nil {
		if slices.Contains(g.scope, g.readNext) {
			recv = g.readNext
			if roll < 38 {
				roll = 38
			}
		}
		g.readNext = nil
	}
	if recv == nil && !m.finisher && roll < 38 {
		if recv = g.fixDropRecv(top); recv == nil {
			roll = 50
		}
	}
	if recv == nil {
		recv = g.scope[g.pick(len(g.scope))]
	}
	recv.reads++
	c := &Call{ID: g.newID(), Name: m.name, RecvVar: recv.name}
	g.use(recv.cur, func(v int) { c.Recv = v })
	c.Dst = g.fresh()
	if m.finisher || roll < 38 {
		return c
	}
	dst := &sval{val: c.Dst, resolved: true}
	if forced != nil {
		forced.cur = dst
		c.DstVar = forced.name
		return c
	}
	g.fixAssign(c, dst, top, roll, declareMerge, declareD)
	return c
}

// fixDropRecv picks the receiver of a chain that nothing reads: a variable
// that is never written in an arm, a local one first, and only at the top of
// the function. It returns nil when the chain is to be kept instead.
func (g *gen) fixDropRecv(top bool) *varState {
	var plain []*varState
	for _, v := range g.scope {
		if !v.merge {
			plain = append(plain, v)
		}
	}
	var locals []*varState
	for _, v := range plain {
		if v.name != "db" && v.name != "db2" {
			locals = append(locals, v)
		}
	}
	switch {
	case top && len(locals) > 0 && g.chance(75):
		return locals[g.pick(len(locals))]
	case top && len(plain) > 0 && g.chance(45):
		return plain[g.pick(len(plain))]
	}
	return nil
}

// fixAssign writes the result of c, dst, to a new variable or to one in scope.
// In an arm, only a variable that may merge is written. declareMerge and
// declareD are fixCall's: the new variable may merge, or is the prelude's d.
func (g *gen) fixAssign(c *Call, dst *sval, top bool, roll int, declareMerge, declareD bool) {
	var targets []*varState
	for _, v := range g.scope {
		if v.name != "db" && v.name != "db2" && (top || v.merge) {
			targets = append(targets, v)
		}
	}
	declare := roll < 72
	if !top && len(targets) > 0 {
		declare = g.chance(55)
	}
	if declare || len(targets) == 0 {
		v := g.newVar()
		v.merge = declareMerge || (!declareD && g.chance(30))
		if declareD {
			g.dvar = v
		}
		v.cur = dst
		c.DstVar, c.Declare = v.name, true
		g.scope = append(g.scope, v)
		return
	}
	v := targets[g.pick(len(targets))]
	v.cur = dst
	c.DstVar = v.name
}

// forceMerge makes the first call of an arm of a program of the suggested fix
// write a variable that may merge, often enough that the programs have merges.
func (g *gen) forceMerge() {
	if !g.opt.fix || !g.chance(50) {
		return
	}
	var merges []*varState
	for _, v := range g.scope {
		if v.merge && v.name != "db" && v.name != "db2" {
			merges = append(merges, v)
		}
	}
	if len(merges) > 0 {
		g.force = merges[g.pick(len(merges))]
	}
}

// AllCalls lists every call of the program, in every arm.
func AllCalls(p *Prog) []*Call { return collectCalls(p.body) }
