package pollution

import (
	"go/token"
	"slices"

	"golang.org/x/tools/go/ssa"

	"github.com/mpyw/gormreuse/internal/effort"
	"github.com/mpyw/gormreuse/internal/ssa/callsite"
)

// ValueUse is one use of a *gorm.DB value, with every root the value may hold.
// The other records of a Tracker are per root. This one is per value, and
// tells when two uses read one value (#454).
type ValueUse struct {
	// Value is what Instr reads: the *gorm.DB, an interface that boxes it, or
	// the address of a variable that holds it.
	Value ssa.Value
	Instr ssa.Instruction
	Pos   token.Pos
	Mode  callsite.SiteMode

	// Branched are the roots that the use branches, and Others those that it
	// only reads or reassigns. First is the one that the tracer resolves Value
	// to, which the per-root records have the use under.
	Branched, Others []ssa.Value
	First            ssa.Value
}

// RecordValueUse records a use for detectCarried.
func (t *Tracker) RecordValueUse(use ValueUse) {
	t.valueUses = append(t.valueUses, use)
}

// detectCarried reports the reuses of a value that may hold one of several
// roots, for the roots that the other checks leave out (#454). When a use
// branches a value and another use reads the same value after it, the value
// holds one root both times, so each root that the first may branch is reused.
// Two values that are exclusive, as the variables of a swap are, are never the
// same value. So this pairs two uses through a merge, which the checks by root
// must not do.
//
// A use that is reported already is left alone. The fix of the root it is
// reported for decides which roots merged with it get a Session too, and
// withholds one where it would change a query. A fix of each root by itself
// would not know that.
//
//declscope:shared // tracker.go's DetectViolations runs it after the checks by root
func (t *Tracker) detectCarried() {
	// The roots that some use has besides its first. No other root is found.
	merged := make(map[ssa.Value]bool)
	for _, u := range t.valueUses {
		for _, r := range slices.Concat(u.Branched, u.Others) {
			if r != u.First {
				merged[r] = true
			}
		}
	}
	if len(merged) == 0 {
		return
	}
	reported := make(map[token.Pos]bool)
	for _, v := range t.violations {
		if v.Root != nil {
			reported[v.Pos] = true
		}
	}
	// The roots that each use is not reported for yet.
	left := make([][]ssa.Value, len(t.valueUses))
	reads := make(map[carryRead][]int)
	for i, u := range t.valueUses {
		if !reported[u.Pos] {
			left[i] = slices.DeleteFunc(slices.Concat(u.Branched, u.Others), func(r ssa.Value) bool { return !merged[r] })
		}
		key := carryRead{u.Instr, u.Value}
		reads[key] = append(reads[key], i)
	}
	// The last uses come first: what a use reads is mostly branched by the use
	// right before it, and a use with no root left costs nothing.
	found := make(map[ssa.Value][]token.Pos)
	instrs := carryIndex{at: make(map[ssa.Instruction]int), vars: make(map[ssa.Value]map[*ssa.BasicBlock][]ssa.Instruction)}
	for i, src := range slices.Backward(t.valueUses) {
		branched := make(map[ssa.Value]bool, len(src.Branched))
		for _, r := range src.Branched {
			if merged[r] {
				branched[r] = true
			}
		}
		if len(branched) == 0 && (src.Mode != callsite.SiteDefer || len(left[i]) == 0) {
			continue
		}
		for _, read := range t.followCarried(carryRead{src.Instr, src.Value}, instrs) {
			for _, j := range reads[read] {
				at := carriedReport(src, t.valueUses[j], i, j)
				if at < 0 || len(left[at]) == 0 {
					continue
				}
				dst := t.valueUses[j]
				left[at] = slices.DeleteFunc(left[at], func(r ssa.Value) bool {
					effort.Step()
					reused := branched[r]
					if at == i {
						reused = slices.Contains(dst.Branched, r)
					}
					if !reused || r == src.First && r == dst.First {
						return false
					}
					found[r] = append(found[r], t.valueUses[at].Pos)
					return true
				})
			}
		}
	}
	for _, root := range sortedRoots(t, found) {
		v := Violation{Message: t.reuseMessage(root), Root: root}
		slices.Sort(found[root])
		for _, v.Pos = range slices.Compact(found[root]) {
			t.violations = append(t.violations, v)
		}
	}
}

// carriedReport returns which of two uses, src at index i and dst at index j,
// is reported when dst reads the value that src read, or -1 for neither. Two
// plain calls are reported at the later position, as in
// checkViolationsBetween, also when the value goes around a loop to the
// earlier one. Then both must branch it. A go statement is reported after any
// branch, and a deferred call, which runs last, for any branch before or after
// it.
func carriedReport(src, dst ValueUse, i, j int) int {
	switch {
	case i == j:
		return -1 // The use runs again: cfg.Repeats decides
	case dst.Mode == callsite.SiteDefer:
		return j
	case src.Mode == callsite.SiteDefer:
		return i
	case dst.Mode == callsite.SiteGo:
		return j
	case src.Mode == callsite.SiteGo:
		return -1
	case src.Pos < dst.Pos:
		return j
	case src.Pos > dst.Pos && len(dst.Branched) > 0:
		return i
	}
	return -1
}

// carryRead is an instruction that reads a value.
type carryRead struct {
	instr ssa.Instruction
	value ssa.Value
}

// carryPoint is a place in a block, before the instruction at index, where
// holder holds the value.
type carryPoint struct {
	block  *ssa.BasicBlock
	index  int
	holder ssa.Value
}

// carryWalk follows one value from the use that reads it.
type carryWalk struct {
	tracker *Tracker
	instrs  carryIndex
	// seen holds the points that the walk has gone on from.
	seen  map[carryPoint]bool
	work  []carryPoint
	found map[carryRead]bool
	reads []carryRead
}

// followCarried returns the reads that may see the value that src reads, on
// some path from src. The value goes from one holder to the next: into a Phi
// by the edge that control takes, into a local variable and out of it, into an
// interface, and into a closure with one known call and back (see
// RecordInvocation). A holder ends where it gets another value: where its
// definition runs again, or at a store to the variable. So a value of an
// earlier loop iteration is not taken for that of a later one. A store that
// any other closure makes is not seen, as in the tracer's reads of a variable.
func (t *Tracker) followCarried(src carryRead, instrs carryIndex) []carryRead {
	w := &carryWalk{tracker: t, instrs: instrs, seen: make(map[carryPoint]bool), found: make(map[carryRead]bool)}
	for _, holder := range w.sources(src) {
		w.after(src.instr, holder)
	}
	for len(w.work) > 0 {
		p := w.work[len(w.work)-1]
		w.work = w.work[:len(w.work)-1]
		if carryVariable(p.holder) {
			w.followVariable(p)
		} else {
			w.followValue(p)
		}
	}
	return w.reads
}

// sources returns what holds the value that src reads, after src: its operand,
// and what that was read from in the same block, a variable with no store
// since or the value that an interface boxes.
func (w *carryWalk) sources(src carryRead) []ssa.Value {
	holders := []ssa.Value{src.value}
	def, ok := src.value.(ssa.Instruction)
	if !ok || def.Block() != src.instr.Block() {
		return holders
	}
	switch def := def.(type) {
	case *ssa.MakeInterface:
		holders = append(holders, w.sources(carryRead{def, def.X})...)
	case *ssa.UnOp:
		if carryVariable(def.X) && !slices.ContainsFunc(*def.X.Referrers(), func(ref ssa.Instruction) bool {
			store, ok := ref.(*ssa.Store)
			return ok && store.Addr == def.X && store.Block() == def.Block() && w.instrs.of(def) < w.instrs.of(store) && w.instrs.of(store) < w.instrs.of(src.instr)
		}) {
			holders = append(holders, def.X)
		}
	}
	return holders
}

// carryVariable reports whether v is the address of a local variable: its
// function's own, or one that a closure captures, which is always by address.
func carryVariable(v ssa.Value) bool {
	switch v.(type) {
	case *ssa.Alloc, *ssa.FreeVar:
		return true
	}
	return false
}

// push goes on from a point, once.
func (w *carryWalk) push(block *ssa.BasicBlock, index int, holder ssa.Value) {
	p := carryPoint{block, index, holder}
	if !w.seen[p] {
		w.seen[p] = true
		w.work = append(w.work, p)
	}
}

// after goes on right after instr.
func (w *carryWalk) after(instr ssa.Instruction, holder ssa.Value) {
	w.push(instr.Block(), w.instrs.of(instr)+1, holder)
}

// read records instr as a read of holder.
func (w *carryWalk) read(instr ssa.Instruction, holder ssa.Value) {
	r := carryRead{instr, holder}
	if !w.found[r] {
		w.found[r] = true
		w.reads = append(w.reads, r)
	}
}

// followValue goes on from p with what refers to p.holder, a register, which
// holds the value until its definition runs again.
func (w *carryWalk) followValue(p carryPoint) {
	for _, ref := range *p.holder.Referrers() {
		effort.Step()
		if phi, ok := ref.(*ssa.Phi); ok {
			for i, edge := range phi.Edges {
				if edge == p.holder && w.reachesEnd(p, phi.Block().Preds[i]) {
					w.push(phi.Block(), 0, phi)
				}
			}
			continue
		}
		if !w.reaches(p, ref) {
			continue
		}
		switch ref := ref.(type) {
		case *ssa.Store:
			if carryVariable(ref.Addr) {
				w.after(ref, ref.Addr)
			}
		case *ssa.MakeInterface:
			w.after(ref, ref)
		}
		w.read(ref, p.holder)
	}
}

// reaches reports whether p.holder, a register, still holds the value when ref
// reads it, on some path from p.
func (w *carryWalk) reaches(p carryPoint, ref ssa.Instruction) bool {
	block := ref.Block()
	if block != p.block {
		return w.reachesStart(p.block, block, p.holder)
	}
	// An earlier instruction of the block runs after p around a loop.
	return w.instrs.of(ref) >= p.index || slices.ContainsFunc(block.Succs, func(succ *ssa.BasicBlock) bool {
		return succ != carryDefinedIn(p.holder) && w.reachesStart(succ, block, p.holder)
	})
}

// reachesEnd is reaches for the end of block, where the Phis of the next block
// read their edges.
func (w *carryWalk) reachesEnd(p carryPoint, block *ssa.BasicBlock) bool {
	return block == p.block || w.reachesStart(p.block, block, p.holder)
}

// reachesStart reports whether control may go from block to another one, to,
// without running the definition of holder.
func (w *carryWalk) reachesStart(block, to *ssa.BasicBlock, holder ssa.Value) bool {
	def := carryDefinedIn(holder)
	return to != def && w.tracker.cfgAnalyzer.CanReachAvoiding(block, to, def)
}

// carryDefinedIn returns the block that defines a register, or nil for a
// parameter or a captured value.
func carryDefinedIn(v ssa.Value) *ssa.BasicBlock {
	if def, ok := v.(ssa.Instruction); ok {
		return def.Block()
	}
	return nil
}

// followVariable goes on from p through its block, and to the blocks after it
// when p.holder, a variable, keeps the value.
func (w *carryWalk) followVariable(p carryPoint) {
	effort.Step()
	if !w.passVariable(w.instrs.variable(w.tracker, p.holder)[p.block], p) {
		return
	}
	if _, ok := p.block.Instrs[len(p.block.Instrs)-1].(*ssa.Return); ok {
		w.leave(p.holder)
	}
	for _, succ := range p.block.Succs {
		w.push(succ, 0, p.holder)
	}
}

// passVariable follows the variable through the rest of its block, of which
// refs are the instructions that use it. It reports whether the variable still
// has the value at the end.
func (w *carryWalk) passVariable(refs []ssa.Instruction, p carryPoint) bool {
	for _, ref := range refs {
		if w.instrs.of(ref) < p.index {
			continue
		}
		effort.Step()
		switch ref := ref.(type) {
		case *ssa.Store:
			if ref.Addr == p.holder {
				return false
			}
		case *ssa.UnOp:
			w.after(ref, ref)
		case *ssa.Call:
			w.read(ref, p.holder)
			entered := false
			for _, mc := range w.tracker.invoked[ref] {
				if slices.Contains(mc.Bindings, p.holder) {
					w.enter(mc, p.holder)
					entered = true
				}
			}
			if entered {
				return false // The closure may store to it, and hands it back
			}
		default:
			w.read(ref, p.holder)
		}
	}
	return true
}

// enter goes on in the closure that mc makes, which captures holder, when its
// one known call runs.
func (w *carryWalk) enter(mc *ssa.MakeClosure, holder ssa.Value) {
	fn := mc.Fn.(*ssa.Function)
	w.push(fn.Blocks[0], 0, fn.FreeVars[slices.Index(mc.Bindings, holder)])
}

// leave goes on after the one known call of a closure that captures holder.
func (w *carryWalk) leave(holder ssa.Value) {
	fv, ok := holder.(*ssa.FreeVar)
	if !ok {
		return
	}
	if run := w.tracker.invocations[fv.Parent()]; run.call != nil {
		w.after(run.call, run.closure.Bindings[slices.Index(fv.Parent().FreeVars, fv)])
	}
}

// carryIndex keeps what the walks of one tracker look up: the index of each
// instruction in its block, and the instructions that use a variable.
type carryIndex struct {
	at   map[ssa.Instruction]int
	vars map[ssa.Value]map[*ssa.BasicBlock][]ssa.Instruction
}

// of returns the index of instr in its block.
func (x carryIndex) of(instr ssa.Instruction) int {
	i, ok := x.at[instr]
	if !ok {
		for i, other := range instr.Block().Instrs {
			x.at[other] = i
		}
		i = x.at[instr]
	}
	return i
}

// variable returns the instructions that use the variable v, by block and in
// order: what refers to it, and the one known call of each closure that
// captures it.
func (x carryIndex) variable(t *Tracker, v ssa.Value) map[*ssa.BasicBlock][]ssa.Instruction {
	refs, ok := x.vars[v]
	if !ok {
		refs = make(map[*ssa.BasicBlock][]ssa.Instruction)
		for _, ref := range *v.Referrers() {
			if mc, ok := ref.(*ssa.MakeClosure); ok {
				call := t.invocations[mc.Fn.(*ssa.Function)].call
				if call == nil {
					continue
				}
				ref = call
			}
			refs[ref.Block()] = append(refs[ref.Block()], ref)
		}
		for _, in := range refs {
			slices.SortFunc(in, func(a, b ssa.Instruction) int { return x.of(a) - x.of(b) })
		}
		x.vars[v] = refs
	}
	return refs
}
