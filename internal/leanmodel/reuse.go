//go:build leanmodel

//declscope:core // one unit with leanmodel.go, which says why

package leanmodel

// Generated programs for the differential test of the analyzer's verdict
// (internal/lean_reuse_test.go). A program is a Go function over *gorm.DB
// values: calls of gorm methods, hand-offs to code the analyzer cannot see
// into, and if/else. The generator keeps the program in the shape the Lean
// model reads (proof/GormReuse/Reuse/Prog.lean): each Go variable is
// followed through the SSA values it holds, and the merge after an if is a
// Phi, as go/ssa builds it. The same value renders as Go source and as the
// JSON that grmodel reads.

import (
	"fmt"
	"strings"
)

// Lit is the Session literal of a call: what internal/ssa/callsite reads of
// each field of &gorm.Session{...}. "f" is false or omitted, "t" is true,
// "unk" is a value that is not a constant. A WithContext call has one when its
// context is nil, with "f" in Context: it is Session(&gorm.Session{}).
type Lit struct {
	NewDB, Initialized, Context, PrepareStmt, SkipHooks string
}

// Call is `dst := recv.Name(...)`, or the statement `recv.Name(...)` when the
// result is dropped.
type Call struct {
	ID, Dst, Recv int
	Name          string
	Lit           *Lit
	RecvVar       string
	// DstVar is the variable that gets the result. It is empty when the
	// result is dropped, and Declare says that the statement declares it.
	DstVar  string
	Declare bool
	// Line is where the statement is in the rendered file.
	Line int
}

// Callee is the code that gets a *gorm.DB: a function the analyzer can see
// into, a channel, or an interface method.
type Callee struct {
	ID             int
	Kind           string // "fn", "send" or "iface"
	Pure           bool
	ImmutableParam bool
	// Body is the function's calls, on its parameter, which is value 0.
	Body []Call
	Name string
	// Line is the line of the func keyword.
	Line int
}

// Hand gives SrcVar's *gorm.DB to a callee.
type Hand struct {
	ID, Src int
	SrcVar  string
	Callee  Callee
	Line    int
}

// Step is an arm that control takes: the if, and whether it is the then arm.
type Step struct {
	ITE   int
	Taken bool
}

// Edge is a value that comes in to a Phi, and the arms that control takes to
// come in that way.
type Edge struct {
	Val  int
	Path []Step
}

// Phi merges the values of a variable at the join of an if. Its edges are in
// the order of the predecessors of the block, as go/ssa leaves them.
type Phi struct {
	Dst   int
	Edges []Edge
	Var   string
}

// If is `if c { Then } else { Else }`.
type If struct {
	ID      int
	Then    []Node
	Else    []Node
	HasElse bool
	Phis    []Phi
}

// Node is one statement: exactly one of its fields is set.
type Node struct {
	Call  *Call
	Hand  *Hand
	If    *If
	Blank string // `_ = Blank`, so that a variable is used
}

// Prog is a function that gets two *gorm.DB parameters, values 0 and 1.
type Prog struct {
	Name string
	body []Node
	// First and Last are the lines the rendered function, with its callees,
	// takes up.
	First, Last int
}

type method struct {
	name, text string
	returnsDB  bool
	// finisher is a method that a body can end a chain with.
	finisher bool
}

var (
	branchMethods = []method{
		{"Where", `Where("a")`, true, false},
		{"Order", `Order("a")`, true, false},
		{"Limit", `Limit(1)`, true, false},
		{"Select", `Select("a")`, true, false},
		{"Joins", `Joins("a")`, true, false},
		{"Group", `Group("a")`, true, false},
		{"Unscoped", `Unscoped()`, true, false},
		{"Find", `Find(nil)`, true, true},
		{"First", `First(nil)`, true, true},
		{"Count", `Count(nil)`, true, true},
		{"Create", `Create(nil)`, true, true},
		{"Delete", `Delete(nil)`, true, true},
		{"Take", `Take(nil)`, true, true},
		{"Scan", `Scan(nil)`, true, true},
		{"Update", `Update("a", 1)`, true, true},
		{"Row", `Row()`, false, true},
		{"Rows", `Rows()`, false, true},
	}
	immutableMethods = []method{
		{"Debug", `Debug()`, true, false},
		{"WithContext", `WithContext(gCtx)`, true, false},
		{"Begin", `Begin()`, true, false},
		{"Session", ``, true, false},
	}
	selfMethods = []method{
		{"Commit", `Commit()`, true, false},
		{"Rollback", `Rollback()`, true, false},
	}
	stateMethods = []method{
		{"AddError", `AddError(nil)`, false, true},
		{"Get", `Get("k")`, false, true},
	}
)

// JSON is the program as grmodel reads it.
func (p *Prog) JSON() map[string]any {
	return map[string]any{"params": []int{0, 1}, "body": nodesJSON(p.body)}
}

func nodesJSON(ns []Node) []any {
	out := []any{}
	for _, n := range ns {
		switch {
		case n.Call != nil:
			out = append(out, n.Call.json())
		case n.Hand != nil:
			out = append(out, map[string]any{
				"t": "hand", "id": n.Hand.ID, "src": n.Hand.Src, "callee": n.Hand.Callee.json(),
			})
		case n.If != nil:
			phis := []any{}
			for _, ph := range n.If.Phis {
				edges := []any{}
				for _, e := range ph.Edges {
					path := []any{}
					for _, st := range e.Path {
						path = append(path, []any{st.ITE, st.Taken})
					}
					edges = append(edges, []any{e.Val, path})
				}
				phis = append(phis, []any{ph.Dst, edges})
			}
			j := map[string]any{"t": "ite", "id": n.If.ID, "then": nodesJSON(n.If.Then), "phis": phis}
			if n.If.HasElse {
				j["else"] = nodesJSON(n.If.Else)
			}
			out = append(out, j)
		}
	}
	return out
}

func (c *Call) json() map[string]any {
	j := map[string]any{"t": "call", "id": c.ID, "dst": c.Dst, "recv": c.Recv, "name": c.Name}
	if c.DstVar == "" {
		j["discard"] = true
	}
	if c.Lit != nil {
		j["lit"] = map[string]any{
			"newDB": c.Lit.NewDB, "initialized": c.Lit.Initialized, "context": c.Lit.Context,
			"prepareStmt": c.Lit.PrepareStmt, "skipHooks": c.Lit.SkipHooks,
		}
	}
	return j
}

func (c Callee) json() map[string]any {
	body := []any{}
	for i := range c.Body {
		body = append(body, c.Body[i].json())
	}
	return map[string]any{
		"id": c.ID, "kind": c.Kind, "pure": c.Pure, "immutableParam": c.ImmutableParam, "body": body,
	}
}

// Rendered is the Go source of programs, and where each statement went.
type Rendered struct {
	Source string
	// Line maps the id of a statement, a hand-off, or a function to its line.
	Line map[int]int
}

// Render writes the programs as the functions of one package.
func Render(progs []*Prog) Rendered {
	var b strings.Builder
	r := Rendered{Line: map[int]int{}}
	line := 1
	emit := func(s string) {
		b.WriteString(s)
		b.WriteByte('\n')
		line++
	}
	emit("package lean")
	emit("")
	emit("import (")
	emit("\t\"context\"")
	emit("")
	emit("\t\"gorm.io/gorm\"")
	emit(")")
	emit("")
	emit("type holder interface{ Hold(db *gorm.DB) }")
	emit("")
	emit("var (")
	emit("\tgU   bool")
	emit("\tgCtx context.Context")
	emit("\tgCfg *gorm.Session")
	emit(")")
	for _, p := range progs {
		emit("")
		p.First = line
		var callees []*Callee
		var collect func([]Node)
		collect = func(ns []Node) {
			for _, n := range ns {
				switch {
				case n.Hand != nil && n.Hand.Callee.Kind == "fn":
					callees = append(callees, &n.Hand.Callee)
				case n.If != nil:
					collect(n.If.Then)
					collect(n.If.Else)
				}
			}
		}
		collect(p.body)
		for _, c := range callees {
			if c.Pure {
				emit("//gormreuse:pure")
			}
			if c.ImmutableParam {
				emit("//gormreuse:immutable-param")
			}
			c.Line = line
			r.Line[c.ID] = line
			emit(fmt.Sprintf("func %s_%s(db *gorm.DB) {", p.Name, c.Name))
			for i := range c.Body {
				k := &c.Body[i]
				k.Line = line
				r.Line[k.ID] = line
				emit("\t" + k.text())
			}
			emit("}")
			emit("")
		}
		emit(fmt.Sprintf("func %s(db, db2 *gorm.DB, c bool, ch chan *gorm.DB, s holder) {", p.Name))
		var render func(ns []Node, indent string)
		render = func(ns []Node, indent string) {
			for _, n := range ns {
				switch {
				case n.Call != nil:
					n.Call.Line = line
					r.Line[n.Call.ID] = line
					emit(indent + n.Call.text())
				case n.Hand != nil:
					n.Hand.Line = line
					r.Line[n.Hand.ID] = line
					emit(indent + n.Hand.text(p.Name))
				case n.Blank != "":
					emit(indent + "_ = " + n.Blank)
				case n.If != nil:
					emit(indent + "if c {")
					render(n.If.Then, indent+"\t")
					if n.If.HasElse {
						emit(indent + "} else {")
						render(n.If.Else, indent+"\t")
					}
					emit(indent + "}")
				}
			}
		}
		render(p.body, "\t")
		emit("}")
		p.Last = line - 1
	}
	r.Source = b.String()
	return r
}

func (c *Call) text() string {
	call := c.callText()
	switch {
	case c.DstVar == "":
		return c.RecvVar + "." + call
	case c.Declare:
		return c.DstVar + " := " + c.RecvVar + "." + call
	default:
		return c.DstVar + " = " + c.RecvVar + "." + call
	}
}

func (c *Call) callText() string {
	if c.Name == "WithContext" && c.Lit != nil {
		return "WithContext(nil)"
	}
	if c.Name == "Session" {
		if c.Lit == nil {
			return "Session(gCfg)"
		}
		var fields []string
		add := func(name, state string) {
			switch state {
			case "t":
				if name == "Context" {
					fields = append(fields, "Context: gCtx")
				} else {
					fields = append(fields, name+": true")
				}
			case "unk":
				fields = append(fields, name+": gU")
			case "f":
				if c.ID%2 == 0 {
					if name == "Context" {
						fields = append(fields, "Context: nil")
					} else {
						fields = append(fields, name+": false")
					}
				}
			}
		}
		add("NewDB", c.Lit.NewDB)
		add("Initialized", c.Lit.Initialized)
		add("Context", c.Lit.Context)
		add("PrepareStmt", c.Lit.PrepareStmt)
		add("SkipHooks", c.Lit.SkipHooks)
		return "Session(&gorm.Session{" + strings.Join(fields, ", ") + "})"
	}
	for _, table := range [][]method{branchMethods, immutableMethods, selfMethods, stateMethods} {
		for _, m := range table {
			if m.name == c.Name {
				return m.text
			}
		}
	}
	panic("no method " + c.Name)
}

func (h *Hand) text(prog string) string {
	switch h.Callee.Kind {
	case "send":
		return "ch <- " + h.SrcVar
	case "iface":
		return "s.Hold(" + h.SrcVar + ")"
	}
	return fmt.Sprintf("%s_%s(%s)", prog, h.Callee.Name, h.SrcVar)
}

// Features names the shapes a program has, for the floors of the test that
// uses it: a shape that no program has is a shape that nothing was held to.
func Features(p *Prog) []string {
	set := map[string]bool{}
	var walk func(ns []Node, depth int)
	walk = func(ns []Node, depth int) {
		for _, n := range ns {
			switch {
			case n.Call != nil:
				callFeatures(set, n.Call)
			case n.Hand != nil:
				h := n.Hand
				set["hand "+h.Callee.Kind] = true
				if h.Callee.Kind == "fn" {
					switch {
					case h.Callee.Pure:
						set["callee pure"] = true
					case h.Callee.ImmutableParam:
						set["callee immutable-param"] = true
					default:
						set["callee plain"] = true
					}
					for i := range h.Callee.Body {
						callFeatures(set, &h.Callee.Body[i])
					}
				}
			case n.If != nil:
				set["if"] = true
				if n.If.HasElse {
					set["if else"] = true
				} else {
					set["if without else"] = true
				}
				if depth >= 1 {
					set["nested if"] = true
				}
				if depth >= 2 {
					set["if nested twice"] = true
				}
				if len(n.If.Phis) > 0 {
					set["join with phi"] = true
				}
				for _, ph := range n.If.Phis {
					if len(ph.Edges) >= 3 {
						set["join of a threaded if"] = true
					}
					for _, c := range collectCalls(n.If.Then, n.If.Else) {
						if c.DstVar == ph.Var && !c.Declare {
							set["reassigned in an arm, merged"] = true
						}
					}
				}
				walk(n.If.Then, depth+1)
				walk(n.If.Else, depth+1)
			}
		}
	}
	walk(p.body, 0)
	out := make([]string, 0, len(set))
	for k := range set {
		out = append(out, k)
	}
	return out
}

func collectCalls(lists ...[]Node) []*Call {
	var out []*Call
	var walk func(ns []Node)
	walk = func(ns []Node) {
		for _, n := range ns {
			switch {
			case n.Call != nil:
				out = append(out, n.Call)
			case n.If != nil:
				walk(n.If.Then)
				walk(n.If.Else)
			}
		}
	}
	for _, l := range lists {
		walk(l)
	}
	return out
}

func callFeatures(set map[string]bool, c *Call) {
	set["call "+c.Name] = true
	if c.Name == "WithContext" && c.Lit != nil {
		set["nil context"] = true
	}
	if c.Name != "Session" {
		return
	}
	if c.Lit == nil {
		set["session of an unread config"] = true
		return
	}
	l := c.Lit
	isolated := l.NewDB == "t" || l.PrepareStmt == "t" || l.SkipHooks == "t" || l.Context == "t"
	switch {
	case l.Initialized == "t":
		set["session initialized"] = true
	case isolated:
		set["session isolated"] = true
	case l.Initialized == "unk":
		set["session maybe initialized"] = true
	default:
		set["session sharing"] = true
	}
}
