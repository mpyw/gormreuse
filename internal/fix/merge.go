package fix

import (
	"cmp"
	"go/ast"
	"go/token"
	"slices"

	"golang.org/x/tools/go/analysis"
	"golang.org/x/tools/go/ssa"

	"github.com/mpyw/gormreuse/internal/effort"
	"github.com/mpyw/gormreuse/internal/ssa/callsite"
	"github.com/mpyw/gormreuse/internal/ssa/cfg"
	"github.com/mpyw/gormreuse/internal/ssa/pollution"
	"github.com/mpyw/gormreuse/internal/typeutil"
)

// mergedEdges returns the other values that the uses of root may read
// instead of it, when they are read twice:
//   - the values that merge with root through Phis (see phiMergedEdges);
//   - for a variable that a closure captures, which SSA keeps in memory with
//     no Phi, the other values stored to it that two of uses may read (see
//     mergedStoreReadTwice). The tracer resolves a read of the variable to
//     the first store that reaches it, or that reaches the calls of the
//     closure that reads it, and a read in a closure that may run anywhere to
//     the first store (#251).
//
// So in `if c { q = db.Where("a") } else { q = db.Where("b") }` with q read
// twice in a goroutine, both stores get a Session, not only the root's (#247).
//
//declscope:shared // session.go gives each one a Session
func (g *Generator) mergedEdges(root ssa.Value, uses []pollution.UsageInfo) []ssa.Value {
	// A parameter merges like a local root, as in `if c { db = db.Where("a") }`
	// with db read twice after the if (#311).
	if phis := mergingPhis(root); len(phis) > 0 {
		return g.phiMergedEdges(root, phis)
	}

	fn := root.Parent()
	if fn == nil {
		return nil
	}
	alloc := mergeVarOf(fn, root)
	if alloc == nil {
		return nil
	}
	v := g.mergeVarPointsOf(alloc)
	var edges []ssa.Value
	for _, store := range v.stores {
		if val := store.block.Instrs[store.index].(*ssa.Store).Val; val != root && g.mergedStoreReadTwice(v, store, uses) {
			edges = append(edges, val)
		}
	}
	return edges
}

// mergedParamFixes returns the fixes of the parameters among the values merged
// with root (see mergedEdges) whose function a fix may rewrite (see
// canFixParam). A parameter has no call to append a Session to. In `if a !=
// "" { db = db.Where("a") }; for ... { db = db.Where(x) }; if b != "" { db =
// db.Where("b") }` the diagnostic's root is the last Where, and the parameter
// needs its own fix in the same pass (#343). Each gets the fix it gets as a
// root: the directive edits, or the site of its body Session. A diagnostic of
// its own in the same pass then agrees with it. One in a function that is
// declared //gormreuse:immutable-param already needs none: a second directive
// would come with every pass.
//
//declscope:shared // generator.go's Generate adds them to the root's fix
func (g *Generator) mergedParamFixes(root ssa.Value, uses []pollution.UsageInfo) (edits []analysis.TextEdit, sites []sessionSite) {
	for _, edge := range g.mergedEdges(root, uses) {
		p, ok := edge.(*ssa.Parameter)
		switch {
		case !ok || p == root || g.tracer.DeclaresImmutableParam(p.Parent()) || !g.canFixParam(p):
		case g.paramCallersIsolate(p):
			edits = append(edits, g.generateImmutableParamFix(p)[0].TextEdits...)
		default:
			sites = append(sites, g.paramSessionSite(p))
		}
	}
	return edits, sites
}

// mergedDropsState reports whether a Session on a value merged with root (see
// mergedEdges) may drop the Attrs, Assign or InstanceSet state of its
// Statement (see RootTracer.SessionDropsState). The walk back through a Phi
// chain reaches values whose chains the root's own check does not see (#343,
// #344).
//
//declscope:shared // generator.go's Generate withholds the Sessions with it
func (g *Generator) mergedDropsState(root ssa.Value, uses []pollution.UsageInfo) bool {
	return slices.ContainsFunc(g.mergedEdges(root, uses), g.tracer.SessionDropsState)
}

// mergedDiscardedChains returns the calls that start a discarded chain
// statement, such as q.Where("b"), on root, on a Phi that takes it (see
// mergingPhis) or on a value merged with it (see mergedEdges). The tracker
// files a use of a Phi under one of its edges, so the uses of another edge
// do not list it. In
//
//	for range items {
//		if c { q = q.Where("a") } else { q.Find(&us) }
//		q.Where("b")
//	}
//
// q.Where("b") is filed under the value before the loop. The fix of the
// Where("a") gives it a Session, so unless the statement is reassigned too,
// it changes a copy and "b" is lost (#373).
//
//declscope:shared // generator.go's Generate reassigns them with the root's own statements
func (g *Generator) mergedDiscardedChains(root ssa.Value, uses []pollution.UsageInfo) []*ssa.Call {
	fn := root.Parent()
	if fn == nil {
		return nil
	}
	// The edges of the Phis are followed too: a reassignment such as
	// `q = q.Where("b")` in a loop flows back into the Phi that takes root.
	values := map[ssa.Value]bool{root: true}
	for _, phi := range mergingPhis(root) {
		values[phi] = true
		for _, edge := range phi.Edges {
			values[edge] = true
		}
	}
	for _, edge := range g.mergedEdges(root, uses) {
		values[edge] = true
	}
	var calls []*ssa.Call
	for _, block := range fn.Blocks {
		for _, instr := range block.Instrs {
			call, ok := instr.(*ssa.Call)
			if !ok {
				continue
			}
			if site := g.tracer.Site(call); site.IsGormMethod() && values[site.Recv] && g.mergeDiscardsChain(call) {
				calls = append(calls, call)
			}
		}
	}
	return calls
}

// mergedReassignmentsNeedingSession returns roots, the roots that get a
// Session (see findRootsNeedingSession), with each reassignment of
// virtualUses that may reach a Phi that takes root and is used twice (see
// mergeUsedTwice). The reassigned value takes root's place on that edge, and
// the uses of the Phi, which the tracker files under another of its edges,
// read it twice. In `if c { q.Where("a") } else { q.Find(&us) }; for … { q =
// q.Where("b") }; for … { q.Find(&us) }`, q = q.Where("a") is read by
// each Find of the last loop (#373).
//
//declscope:shared // generator.go's Generate adds them to the roots that get a Session
func (g *Generator) mergedReassignmentsNeedingSession(root ssa.Value, virtualUses map[virtualRootKey][]pollution.UsageInfo, roots []virtualRootKey) []virtualRootKey {
	var added []virtualRootKey
	for vr := range virtualUses {
		if !slices.Contains(roots, vr) && g.mergeReassignmentReachesTwice(root, vr) {
			added = append(added, vr)
		}
	}
	if len(added) == 0 {
		return roots
	}
	roots = append(roots, added...)
	slices.SortFunc(roots, func(a, b virtualRootKey) int { return cmp.Compare(a.pos, b.pos) })
	return roots
}

// mergeReassignedReceiver returns the receiver of the call at pos in block,
// the first one of the chain that a reassignment rewrites, or nil.
//
//declscope:shared // reassign.go asks what a discarded chain may run on
func (g *Generator) mergeReassignedReceiver(block *ssa.BasicBlock, pos token.Pos) ssa.Value {
	for _, instr := range block.Instrs {
		if call, ok := instr.(*ssa.Call); ok && call.Pos() == pos {
			return g.tracer.Site(call).Recv
		}
	}
	return nil
}

// mergeReassignmentReachesTwice reports whether vr, a reassignment of the
// fix, may reach a Phi that takes root and is used twice (see
// mergeUsedTwice). The Phi that the reassignment reads is not one its value
// flows into: the uses of that Phi after it read the reassignment once.
//
//declscope:shared // generator.go's rootSessionSites isolates the Phi's other edges with it
func (g *Generator) mergeReassignmentReachesTwice(root ssa.Value, vr virtualRootKey) bool {
	if vr.isOriginal || vr.block == nil {
		return false
	}
	recv := g.mergeReassignedReceiver(vr.block, vr.pos)
	return slices.ContainsFunc(mergingPhis(root), func(phi *ssa.Phi) bool {
		return ssa.Value(phi) != recv && phi.Parent() == vr.block.Parent() && g.cfg.CanReach(vr.block, phi.Block()) && g.mergeUsedTwice(phi)
	})
}

// mergingPhis returns root when it is a Phi, and the Phis that take root,
// directly or through another of them. Each conditional filter of
// `db := DB.Model(&User{}); if a != "" { db = db.Where("a") }; if b != "" {
// db = db.Where("b") }` adds one: the second Phi takes the first (#343).
func mergingPhis(root ssa.Value) []*ssa.Phi {
	var phis []*ssa.Phi
	seen := make(map[*ssa.Phi]bool)
	add := func(v ssa.Value) {
		if phi, ok := v.(*ssa.Phi); ok && !seen[phi] {
			seen[phi] = true
			phis = append(phis, phi)
		}
	}
	add(root)
	if refs := root.Referrers(); refs != nil {
		for _, ref := range *refs {
			if v, ok := ref.(ssa.Value); ok {
				add(v)
			}
		}
	}
	for i := 0; i < len(phis); i++ {
		for _, ref := range *phis[i].Referrers() {
			if v, ok := ref.(ssa.Value); ok {
				add(v)
			}
		}
	}
	return phis
}

// phiMergedEdges returns the values that flow into a Phi of phis, those that
// take root (see mergingPhis), whose result is used twice: its edges, and the
// edges of a Phi among them, down to values that are not Phis. Each such value
// is read twice on a path where the Phi takes it, so each needs a Session.
//
// Following only the first Phi, as before #343, made one -fix pass per
// conditional filter. A Session on the first filter's Where made the next
// filter's Where, whose receiver is now immutable, a new mutable root that
// the next Phi merges, and Count's Select leaked into Find until the last
// pass. Following the chain fixes every filter at once. Isolating the last
// Phi instead, with `db = db.Session(&gorm.Session{})` before its first use,
// would need a statement that every use after the merge comes after, which
// SSA's blocks do not give back in source order, and it would add a line
// where the rest of the fix appends to calls.
//
// The checks of the fix (see changedElsewhere and findReassignedChains) see
// the uses of root and of phis, not those of another edge or of a Phi that
// only flows into one of phis, as the loop-header Phi of `for ... { db =
// db.Where(x) }` does when a later filter's Where is the root. Such a value
// is followed only when it is merged or chained on and nothing else (see
// mergeOnly): a Session on what flows into it would make a helper that takes
// it, or a discarded Where on it, change a copy (#243).
func (g *Generator) phiMergedEdges(root ssa.Value, phis []*ssa.Phi) []ssa.Value {
	var edges []ssa.Value
	seen := make(map[ssa.Value]bool)
	forward := make(map[*ssa.Phi]bool, len(phis))
	for _, phi := range phis {
		forward[phi] = true
	}
	var walk func(phi *ssa.Phi)
	walk = func(phi *ssa.Phi) {
		for _, edge := range phi.Edges {
			if seen[edge] {
				continue
			}
			seen[edge] = true
			inner, isPhi := edge.(*ssa.Phi)
			if edge != root && !forward[inner] && !g.mergeOnly(edge) {
				continue
			}
			if isPhi {
				walk(inner)
				continue
			}
			edges = append(edges, edge)
		}
	}
	for _, phi := range phis {
		if !seen[phi] && g.mergeUsedTwice(phi) {
			seen[phi] = true
			walk(phi)
		}
	}
	return edges
}

// mergeOnly reports whether v is only merged or chained on: each of its
// referrers is a Phi, or a *gorm.DB method with v as its receiver that runs a
// query, returns a copy, or returns a value that is itself only merged or
// chained on. `db = db.Where("a")` in an if is; `applyTenant(db)` and a
// discarded `db.Where("a")` are not. `_ = db.Where("a")` is: the source drops
// the result on purpose, so the condition is not meant for db (#435).
func (g *Generator) mergeOnly(v ssa.Value) bool {
	refs := v.Referrers()
	if refs == nil {
		return false
	}
	if len(*refs) == 0 {
		return g.mergeAssignsUnread(v)
	}
	for _, ref := range *refs {
		switch ref := ref.(type) {
		case *ssa.Phi:
		case *ssa.Call:
			site := g.tracer.Site(ref)
			if !site.IsGormMethod() || site.Recv != v || slices.Contains(site.Args, v) {
				return false
			}
			if !typeutil.IsFinisher(site.Method()) && !typeutil.IsImmutableReturningBuiltin(site.Method()) && !g.mergeOnly(ref) {
				return false
			}
		default:
			return false
		}
	}
	return true
}

// mergeAssignsUnread reports whether v, a value that nothing reads, is a call
// whose result the source assigns, as `_ = db.Where("a")` does, and does not
// drop as a statement of its own.
func (g *Generator) mergeAssignsUnread(v ssa.Value) bool {
	if call, ok := v.(*ssa.Call); ok {
		if file := g.findFileContaining(call.Pos()); file != nil {
			_, assigned := g.findStmtAtPos(file, call.Pos()).(*ast.AssignStmt)
			return assigned
		}
	}
	return false
}

// mergeDiscardsChain reports whether call, a *gorm.DB method, starts a
// chain of methods that runs no query and whose result nothing reads, as
// q.Where("a").Limit(1) does as a statement. A chain that starts with a
// Session-family call never changes its receiver.
func (g *Generator) mergeDiscardsChain(call *ssa.Call) bool {
	if method := g.tracer.Site(call).Method(); typeutil.IsFinisher(method) || typeutil.IsImmutableReturningBuiltin(method) || !typeutil.IsGormDB(call.Type()) {
		return false
	}
	for {
		var next *ssa.Call
		for _, ref := range *call.Referrers() {
			if _, ok := ref.(*ssa.DebugRef); ok {
				continue
			}
			c, ok := ref.(*ssa.Call)
			if !ok || next != nil {
				return false
			}
			next = c
		}
		if next == nil {
			return true
		}
		site := g.tracer.Site(next)
		if !site.IsGormMethod() || site.Recv != ssa.Value(call) || typeutil.IsFinisher(site.Method()) || !typeutil.IsGormDB(next.Type()) {
			return false
		}
		call = next
	}
}

// mergeUsedTwice reports whether the result of phi may be used more than once:
// by two instructions on one path, not by two branches of an if (see
// mergeUsesConflict), or by one that may run again for one value of phi,
// as a query in a later loop does. In `for … { q = q.Where("b") }; for i :=
// range 2 { q.Where("i = ?", i).Find(&us) }` the Phi of the first loop has
// one use, and each iteration of the second loop reads it (#373).
func (g *Generator) mergeUsedTwice(phi *ssa.Phi) bool {
	refs := *phi.Referrers()
	if len(refs) > 1 {
		return g.mergeUsesConflict(phi, refs)
	}
	if len(refs) == 0 {
		return false
	}
	if _, ok := refs[0].(*ssa.Phi); ok {
		return false
	}
	return refs[0].Block() != nil && useRepeatsAfter(g.cfg, refs[0].Block(), phi.Block())
}

// mergeUsesConflict reports whether one value of phi may be used twice by refs,
// two or more instructions that use it, and the first of the two uses may
// change it (see mergeUseReads). Every pass through phi's block makes a new
// value.
func (g *Generator) mergeUsesConflict(phi *ssa.Phi, refs []ssa.Instruction) bool {
	def := phi.Block()
	// A path comes to a use in one block and goes on from another when the use
	// is a Phi: it uses the value on the edge between the two.
	type place struct {
		ref      ssa.Instruction
		in, out  *ssa.BasicBlock
		reads    bool
		deferred bool // It runs when the function returns, after any read
	}
	var places []place
	for _, ref := range refs {
		if merge, ok := ref.(*ssa.Phi); ok {
			for i, edge := range merge.Edges {
				if edge == ssa.Value(phi) {
					places = append(places, place{ref: ref, in: merge.Block().Preds[i], out: merge.Block()})
				}
			}
			continue
		}
		reads := g.mergeUseReads(phi, ref)
		if !reads && useRepeatsAfter(g.cfg, ref.Block(), def) {
			return true
		}
		_, deferred := ref.(*ssa.Defer)
		places = append(places, place{ref, ref.Block(), ref.Block(), reads, deferred})
	}
	then := func(a, b place) bool {
		// The edge back to phi's block ends the value.
		if a.reads || a.deferred && b.reads || a.in != a.out && a.out == def {
			return false
		}
		if g.cfg.CanReachAvoiding(a.out, b.in, def) {
			return true
		}
		// The checker takes the uses of the merged value for uses of phi's, also
		// on a path that merges another value: in `if c { q.Find(&us); q =
		// other }; q.Count(&n)` it reports the Count. A use whose result is
		// merged there too, as in q = q.Where("a"), is an assignment to it.
		merge, ok := b.ref.(*ssa.Phi)
		return ok && a.in == a.out && b.out != def && !g.mergeTakes(merge, a.ref) && g.cfg.CanReachAvoiding(a.out, b.out, def)
	}
	for i, a := range places {
		if slices.ContainsFunc(places[i+1:], func(b place) bool { return then(a, b) || then(b, a) }) {
			return true
		}
	}
	return false
}

// mergeTakes reports whether merge takes the result of ref, a call, or of a
// chain of *gorm.DB methods on it, directly or through other Phis.
func (g *Generator) mergeTakes(merge *ssa.Phi, ref ssa.Instruction) bool {
	call, ok := ref.(*ssa.Call)
	if !ok {
		return false
	}
	seen := map[ssa.Value]bool{call: true}
	work := []ssa.Value{call}
	for len(work) > 0 {
		v := work[len(work)-1]
		work = work[:len(work)-1]
		for _, user := range *v.Referrers() {
			effort.Step()
			var next ssa.Value
			switch user := user.(type) {
			case *ssa.Phi:
				if user == merge {
					return true
				}
				next = user
			case *ssa.Extract:
				next = user
			case *ssa.Call:
				if site := g.tracer.Site(user); site.IsGormMethod() && site.Recv == v {
					next = user
				}
			}
			if next != nil && !seen[next] {
				seen[next] = true
				work = append(work, next)
			}
		}
	}
	return false
}

// mergeUseReads reports whether ref, an instruction that uses v, is a call that
// leaves v as it is, so that a later use of v is no reuse: a method that
// returns a copy, such as Session or Transaction, or a function trusted to be
// pure that returns no *gorm.DB.
func (g *Generator) mergeUseReads(v ssa.Value, ref ssa.Instruction) bool {
	call, ok := ref.(*ssa.Call)
	if !ok {
		return false
	}
	site := g.tracer.Site(call)
	if site.IsGormMethod() {
		return site.Recv == v && !slices.Contains(site.Args, v) && typeutil.IsImmutableReturningBuiltin(site.Method())
	}
	return g.tracer.IsPureFunction(site.Declared) && !g.tracer.PureChangesReceiver(site.Declared) &&
		!typeutil.HasGormDBResult(site.Declared.Signature.Results())
}

// mergeVarOf returns the variable of fn that v is stored to, or nil.
func mergeVarOf(fn *ssa.Function, v ssa.Value) *ssa.Alloc {
	for _, block := range fn.Blocks {
		for _, instr := range block.Instrs {
			if store, ok := instr.(*ssa.Store); ok && store.Val == v {
				alloc, _ := store.Addr.(*ssa.Alloc)
				return alloc
			}
		}
	}
	return nil
}

// mergeMemo keeps, for each function, where its variables are stored to and
// captured, and how far the value of each store reaches (see mergedEdges).
//
//declscope:shared // generator.go's Generator holds it
type mergeMemo struct {
	//declscope:private // only mergeVarPointsOf reads it
	vars map[*ssa.Function]map[ssa.Value]*mergeVarPoints
	//declscope:private // only mergedStoreReadTwice reads it
	reaches map[virtualPoint]mergedStoreReach
}

// mergeVarPoints is where the function that declares a variable stores to it
// and creates the closures that capture it, in block order.
type mergeVarPoints struct {
	//declscope:shared // reassign.go reads what each store puts in the variable
	stores   []virtualPoint
	closures []mergeClosure
}

// mergeClosure is a closure that captures a variable, where it is created,
// and its calls when they are all the places it runs.
type mergeClosure struct {
	fn    *ssa.Function
	made  virtualPoint
	calls []virtualPoint
}

// mergeVarPointsOf finds the points of every variable of alloc's function in
// one pass and keeps them, so that n variables or roots do not each walk it.
//
//declscope:shared // reassign.go reads the stores of a captured variable
func (g *Generator) mergeVarPointsOf(alloc *ssa.Alloc) *mergeVarPoints {
	fn := alloc.Parent()
	vars, ok := g.merges.vars[fn]
	if !ok {
		vars = make(map[ssa.Value]*mergeVarPoints)
		at := func(v ssa.Value) *mergeVarPoints {
			if vars[v] == nil {
				vars[v] = &mergeVarPoints{}
			}
			return vars[v]
		}
		for _, block := range fn.Blocks {
			for i, instr := range block.Instrs {
				effort.Step()
				switch instr := instr.(type) {
				case *ssa.Store:
					v := at(instr.Addr)
					v.stores = append(v.stores, virtualPoint{block, i})
				case *ssa.MakeClosure:
					mc := mergeClosure{fn: instr.Fn.(*ssa.Function), made: virtualPoint{block, i}}
					for _, call := range callsite.ClosureCalls(instr) {
						mc.calls = append(mc.calls, virtualPoint{call.Block(), slices.Index(call.Block().Instrs, ssa.Instruction(call))})
					}
					for _, captured := range instr.Bindings {
						v := at(captured)
						v.closures = append(v.closures, mc)
					}
				}
			}
		}
		if g.merges.vars == nil {
			g.merges.vars = make(map[*ssa.Function]map[ssa.Value]*mergeVarPoints)
		}
		g.merges.vars[fn] = vars
	}
	return vars[alloc]
}

// mergedStoreReadTwice reports whether two of uses may read the value that
// store puts in the variable of v: a path leads from store to the use with no
// other store on it. In `db = db.Where("a"); func() { db.First(&u) }();
// db.Count(&n)` nothing after the Where reads the parameter, so the parameter
// needs no fix, and //gormreuse:immutable-param would be redundant.
//
// A closure whose only uses are calls reads the variable at them. Any other,
// or one nested in a closure, may run at any time once it is created. So it
// may read the store when the store reaches its creation, or runs after that.
// The tracer reads a captured variable by the same rule.
func (g *Generator) mergedStoreReadTwice(v *mergeVarPoints, store virtualPoint, uses []pollution.UsageInfo) bool {
	after := 0
	for _, use := range uses {
		if !g.mergedStoreRead(v, store, use) {
			continue
		}
		if after++; after == 2 {
			return true
		}
	}
	return false
}

// mergedStoreRead reports whether use may read the value that store puts in
// the variable of v (see mergedStoreReadTwice).
//
//declscope:shared // reassign.go finds the values that a discarded chain may change with it
func (g *Generator) mergedStoreRead(v *mergeVarPoints, store virtualPoint, use pollution.UsageInfo) bool {
	reach, ok := g.merges.reaches[store]
	if !ok {
		reach = mergedStoreReachOf(g.cfg, v, store)
		if g.merges.reaches == nil {
			g.merges.reaches = make(map[virtualPoint]mergedStoreReach)
		}
		g.merges.reaches[store] = reach
	}
	if use.Block.Parent() == store.block.Parent() {
		return reach.reads(virtualPoint{use.Block, useRunIndex(use.Block, use.Pos)})
	}
	return reach.closureReads(v, store.block.Parent(), use.Block.Parent())
}

// mergedStoreReach is where a store's value may be read.
type mergedStoreReach struct {
	store virtualPoint
	// next is the index in store's block that its value reaches: that of the
	// next store there, or the end of the block.
	next int
	// ends holds, for each block that the value enters, by its index, how far
	// it reaches there: up to the block's first store. It is 0 for the others.
	ends []int
	// called and any are whether each closure of the variable may read it: at
	// one of its calls, and at any time after its creation.
	called, any []bool
}

// mergedStoreReachOf follows the paths from store, one of v's, up to v's other
// stores. It walks each block once.
func mergedStoreReachOf(a *cfg.Analyzer, v *mergeVarPoints, store virtualPoint) mergedStoreReach {
	r := mergedStoreReach{store: store, next: len(store.block.Instrs), ends: make([]int, len(store.block.Parent().Blocks))}
	first := make(map[*ssa.BasicBlock]int)
	for _, s := range slices.Backward(v.stores) {
		first[s.block] = s.index
		if s.block == store.block && s.index > store.index {
			r.next = s.index
		}
	}
	var work []*ssa.BasicBlock
	if r.next == len(store.block.Instrs) {
		work = append(work, store.block.Succs...)
	}
	for len(work) > 0 {
		effort.Step()
		b := work[len(work)-1]
		work = work[:len(work)-1]
		if r.ends[b.Index] > 0 {
			continue
		}
		if end, stored := first[b]; stored {
			r.ends[b.Index] = end
			continue
		}
		r.ends[b.Index] = len(b.Instrs)
		work = append(work, b.Succs...)
	}
	r.called, r.any = make([]bool, len(v.closures)), make([]bool, len(v.closures))
	for i, mc := range v.closures {
		after := mc.made.block == store.block && mc.made.index < store.index ||
			mc.made.block != store.block && a.CanReach(mc.made.block, store.block)
		r.any[i] = after || r.reads(mc.made)
		r.called[i] = r.any[i]
		if len(mc.calls) > 0 {
			r.called[i] = slices.ContainsFunc(mc.calls, r.reads)
		}
	}
	return r
}

// closureReads reports whether a use in closure, which declaring creates or
// which is nested in one that it creates, may read the store.
func (r mergedStoreReach) closureReads(v *mergeVarPoints, declaring, closure *ssa.Function) bool {
	outer := closure
	for outer.Parent() != nil && outer.Parent() != declaring {
		outer = outer.Parent()
	}
	i := slices.IndexFunc(v.closures, func(mc mergeClosure) bool { return mc.fn == outer })
	switch {
	case i < 0:
		return true
	case outer == closure:
		return r.called[i]
	}
	return r.any[i]
}

// reads reports whether a path leads from the store to p with no other store
// on it.
func (r mergedStoreReach) reads(p virtualPoint) bool {
	return p.block == r.store.block && p.index > r.store.index && p.index < r.next || p.index < r.ends[p.block.Index]
}
