//declscope:namespace fixProperty // one unit with fix_property_test.go, whose generator it uses

package gormreuse_test

import (
	"fmt"
	"maps"
	"math/rand/v2"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"testing"

	"golang.org/x/tools/go/analysis"
	"golang.org/x/tools/go/analysis/checker"
	"golang.org/x/tools/go/packages"

	"github.com/mpyw/gormreuse"
	"github.com/mpyw/gormreuse/internal/goldentest"
)

const (
	// fixPropertyOrderGroups is how many groups of packages a run generates. A
	// package calls the packages before it in its group.
	fixPropertyOrderGroups = 10
	// fixPropertyOrderPackages is how many packages a group has.
	fixPropertyOrderPackages = 3
	// fixPropertyOrderFuncs is how many generated functions a package has. They
	// call each other, in cycles too.
	fixPropertyOrderFuncs = 12
	// fixPropertyOrderRelays is how many chains of fixPropertyOrderRelay a
	// package has.
	fixPropertyOrderRelays = 8
	// fixPropertyOrders is how many orders are compared with the first.
	fixPropertyOrders = 3
)

// fixPropertyOrderPackage is a generated package: the source of each of its
// functions, with its directives, and the packages it imports.
type fixPropertyOrderPackage struct {
	name    string
	funcs   []string
	imports []string
}

// fixPropertyOrderDecl is a generated function that others call. builder is set
// when it returns a *gorm.DB.
type fixPropertyOrderDecl struct {
	name    string
	builder bool
}

// TestPropertyOrder analyzes generated packages in several orders of their
// functions, files and packages, and wants the same reports and the same fixed
// functions from each (#428). The functions call each other, and some have
// directives. What the analyzer infers of one function depends on what it
// infers of others, so it must find the same for each of them wherever it
// starts.
//
// FIX_PROPERTY_SEED runs it on other functions, without the floors.
func TestPropertyOrder(t *testing.T) {
	t.Parallel()
	seed, plain := fixPropertyRunSeed(t)
	counts := map[string]int{}
	var pkgs []fixPropertyOrderPackage
	for i := range fixPropertyOrderGroups {
		pkgs = append(pkgs, fixPropertyOrderGroup(rand.New(rand.NewPCG(seed, uint64(i))), i, counts)...)
	}
	l := newFixPropertyLoader(t)
	want := l.analyzeInOrder(t, pkgs, nil)
	for _, result := range want {
		for line := range strings.Lines(result) {
			for _, kind := range fixPropertyOrderKinds {
				if strings.HasPrefix(line, fixPropertyOrderReport) && strings.Contains(line, kind) {
					counts["report: "+kind]++
				}
			}
		}
	}
	for _, k := range slices.Sorted(maps.Keys(counts)) {
		t.Logf("%-60s %d", k, counts[k])
	}
	if plain {
		for what, floor := range fixPropertyOrderFloors {
			if counts[what] < floor {
				t.Errorf("only %d of %q, and the floor is %d", counts[what], what, floor)
			}
		}
	}
	for order := range fixPropertyOrders {
		got := l.analyzeInOrder(t, pkgs, rand.New(rand.NewPCG(seed, uint64(order))))
		if len(got) != len(want) {
			t.Fatalf("order %d has %d functions, and the first %d", order, len(got), len(want))
		}
		var differ []string
		for _, name := range slices.Sorted(maps.Keys(want)) {
			if got[name] != want[name] {
				differ = append(differ, name)
			}
		}
		for _, name := range differ[:min(len(differ), 3)] {
			t.Errorf("order %d changes what is reported or fixed in %s\n\nfirst order:\n%s\n\norder %d:\n%s", order, name, want[name], order, got[name])
		}
		if len(differ) > 3 {
			t.Errorf("and in %d more functions", len(differ)-3)
		}
	}
}

// fixPropertyOrderReport starts the line of each report in a result.
const fixPropertyOrderReport = "reported at "

// fixPropertyOrderKinds are parts of the messages of each kind of report that
// depends on other functions.
var fixPropertyOrderKinds = []string{
	"second branch", "pure function", "redundant gormreuse:immutable-param", "gormreuse:immutable-return", "mutable *gorm.DB passed",
}

// fixPropertyOrderFloors are the least counts of a plain run.
var fixPropertyOrderFloors = map[string]int{
	"calls in a package":                          250,
	"calls of another package":                    90,
	"directive immutable-param":                   40,
	"directive immutable-return":                  12,
	"directive pure":                              40,
	"relays of immutable-input":                   40,
	"relays of immutable-param":                   40,
	"relays of immutable-return":                  40,
	"relays of pure":                              40,
	"report: mutable *gorm.DB passed":             20,
	"report: pure function":                       300,
	"report: redundant gormreuse:immutable-param": 10,
	"report: second branch":                       600,
}

var fixPropertyOrderCall = regexp.MustCompile(`\b(hand|build)\((\w+)\)`)

// fixPropertyOrderGroup generates the packages of group i. Most calls of the
// helpers hand and build go to generated functions instead.
func fixPropertyOrderGroup(r *rand.Rand, i int, counts map[string]int) []fixPropertyOrderPackage {
	pkgs := make([]fixPropertyOrderPackage, fixPropertyOrderPackages)
	decls := make([][]fixPropertyOrderDecl, len(pkgs))
	for p := range pkgs {
		pkgs[p].name = fmt.Sprintf("pkg%d", i*len(pkgs)+p)
		for f := range fixPropertyOrderFuncs {
			d := fixPropertyOrderDecl{name: fmt.Sprintf("g%d", f), builder: r.IntN(2) == 0}
			if r.IntN(3) == 0 {
				d.name = strings.ToUpper(d.name)
			}
			decls[p] = append(decls[p], d)
		}
	}
	line := 0
	for p := range pkgs {
		pkg := &pkgs[p]
		retarget := func(call string) string {
			m := fixPropertyOrderCall.FindStringSubmatch(call)
			var callees []string
			for q := range p + 1 {
				for _, d := range decls[q] {
					switch {
					case d.builder != (m[1] == "build"):
					case q == p:
						callees = append(callees, d.name)
					case d.name[0] == 'G':
						callees = append(callees, pkgs[q].name+"."+d.name)
					}
				}
			}
			if len(callees) == 0 || r.IntN(4) == 0 {
				return call
			}
			callee := callees[r.IntN(len(callees))]
			if from, _, ok := strings.Cut(callee, "."); ok {
				counts["calls of another package"]++
				if !slices.Contains(pkg.imports, from) {
					pkg.imports = append(pkg.imports, from)
				}
			} else {
				counts["calls in a package"]++
			}
			return callee + "(" + m[2] + ", db2, c)"
		}
		var walk func(block []*fixPropertyNode)
		walk = func(block []*fixPropertyNode) {
			for _, n := range block {
				// More calls than the generator makes for the other tests.
				if r.IntN(3) == 0 {
					switch n.kind {
					case "finisher":
						n.head = "hand(" + n.uses[0] + ")"
					case "declare":
						n.head = n.def + " := build(" + n.uses[0] + ")"
					case "reassign":
						n.head = n.sets + " = build(" + n.uses[0] + ")"
					}
				}
				n.head = fixPropertyOrderCall.ReplaceAllStringFunc(n.head, retarget)
				for _, b := range n.blocks {
					walk(b)
				}
			}
		}
		for _, d := range decls[p] {
			pkg.funcs = append(pkg.funcs, fixPropertyOrderFunc(r, d, walk, counts, &line))
		}
		for k := range fixPropertyOrderRelays {
			pkg.funcs = append(pkg.funcs, fixPropertyOrderRelay(r, fmt.Sprintf("r%d_", k), counts, &line)...)
		}
		pkg.funcs = append(pkg.funcs, fixPropertyHelpers...)
	}
	return pkgs
}

// fixPropertyOrderFunc generates the function d, with directives at random.
// edit changes its statements before they are written.
func fixPropertyOrderFunc(r *rand.Rand, d fixPropertyOrderDecl, edit func([]*fixPropertyNode), counts map[string]int, line *int) string {
	g := &fixPropertyGen{r: r}
	scope := fixPropertyScope{dbs: []string{"db", "db2", "db"}, ret: "return"}
	result, directives := "", []string{"pure", "immutable-param"}
	if d.builder {
		scope.ret, result, directives = "return "+g.pick("db", "db2"), " *gorm.DB", append(directives, "immutable-return")
	}
	block := g.block(scope, 2, 1+r.IntN(4))
	if d.builder {
		block = append(block, &fixPropertyNode{kind: "jump", head: scope.ret})
	}
	block = fixPropertyUnread(block)
	edit(block)
	var b strings.Builder
	for _, directive := range directives {
		if r.IntN(6) == 0 {
			counts["directive "+directive]++
			fmt.Fprintf(&b, "//gormreuse:%s\n", directive)
		}
	}
	fmt.Fprintf(&b, "func %s(db, db2 *gorm.DB, c func() bool)%s {\n", d.name, result)
	fixPropertyWrite(&b, block, 1, line)
	b.WriteString("}\n")
	return b.String()
}

// fixPropertyOrderRelay generates a chain of functions that only hand their
// parameter to the next one, or return what the next one returns. What is reported at one end depends on the code at
// the other, so the analyzer must carry a fact through each function between
// them. The functions of fixPropertyGen do so much that their own code decides
// almost everything.
func fixPropertyOrderRelay(r *rand.Rand, prefix string, counts map[string]int, line *int) []string {
	const isolated = "db.Session(&gorm.Session{})"
	either := func(a, b string) string {
		if r.IntN(3) == 0 {
			return b
		}
		return a
	}
	kind := []string{"pure", "immutable-param", "immutable-input", "immutable-return"}[r.IntN(4)]
	var directive, param, arg, first, result, ret string
	var last []string
	switch kind {
	case "pure":
		// Each of them breaks its contract when the last one does.
		directive, first = "//gormreuse:pure\n", "db"
		last = []string{either(`_ = db.Where("a")`, isolated+".Find(nil)")}
	case "immutable-param":
		// The last one reuses its parameter, unless the first call isolates it.
		first = either(isolated, `db.Where("a")`)
		last = []string{"db.Find(nil)", "db.Count(nil)"}
	case "immutable-input":
		// The first one's callback reuses its parameter, unless the last one
		// isolates it.
		param, arg, first = ", fn func(*gorm.DB)", ", fn", "db, func(tx *gorm.DB) { tx.Find(nil); tx.Count(nil) }"
		last = []string{"fn(" + either(isolated, `db.Where("a")`) + ")"}
	case "immutable-return":
		// The first one reuses the result, unless the last one isolates it.
		first, result, ret = "db", " *gorm.DB", "return "
		last = []string{"return " + either(isolated, `db.Where("a")`)}
	}
	counts["relays of "+kind]++
	n := 3 + r.IntN(3)
	var funcs []string
	for i := range n {
		params, results, body := param, result, []string{fmt.Sprintf("%s%s%d(db%s)", ret, prefix, i+1, arg)}
		switch i {
		case 0:
			params, results, body = "", "", []string{fmt.Sprintf("%s1(%s)", prefix, first)}
			if ret != "" {
				body = []string{"q := " + body[0], "q.Find(nil)", "q.Count(nil)"}
			}
		case n - 1:
			body = last
		}
		var nodes []*fixPropertyNode
		for _, head := range body {
			nodes = append(nodes, &fixPropertyNode{head: head})
		}
		var b strings.Builder
		fmt.Fprintf(&b, "%sfunc %s%d(db *gorm.DB%s)%s {\n", directive, prefix, i, params, results)
		fixPropertyWrite(&b, nodes, 1, line)
		b.WriteString("}\n")
		funcs = append(funcs, b.String())
	}
	return funcs
}

// analyzeInOrder analyzes the packages with their functions in the order of r,
// in two files, and with the packages in the order of r, or as they are when r
// is nil. It returns the reports of each function and its source after the
// fixes, by package and name.
func (l *fixPropertyLoader) analyzeInOrder(t *testing.T, pkgs []fixPropertyOrderPackage, r *rand.Rand) map[string]string {
	t.Helper()
	at := &fixPropertyLoader{fset: l.fset, deps: maps.Clone(l.deps), path: l.path}
	dir := t.TempDir()
	var loaded []*packages.Package
	sources := map[string]string{}
	for _, pkg := range pkgs {
		funcs, cut := slices.Clone(pkg.funcs), len(pkg.funcs)
		if r != nil {
			r.Shuffle(len(funcs), func(i, j int) { funcs[i], funcs[j] = funcs[j], funcs[i] })
			cut = 1 + r.IntN(len(funcs)-1)
		}
		files := map[string]string{}
		for i, part := range [][]string{funcs[:cut], funcs[cut:]} {
			files[filepath.Join(dir, fmt.Sprintf("%s_%d.go", pkg.name, i))] = fixPropertyOrderFile(pkg, strings.Join(part, "\n"))
		}
		maps.Copy(sources, files)
		p, errs := at.load(t, pkg.name, files)
		if len(errs) > 0 {
			t.Fatalf("the generated package %s does not compile:\n%s", pkg.name, strings.Join(errs, "\n"))
		}
		p.Imports = maps.Clone(l.deps)
		for _, from := range pkg.imports {
			p.Imports[from] = at.deps[from]
		}
		at.deps[pkg.name] = p
		loaded = append(loaded, p)
	}
	if r != nil {
		r.Shuffle(len(loaded), func(i, j int) { loaded[i], loaded[j] = loaded[j], loaded[i] })
	}
	graph, err := checker.Analyze([]*analysis.Analyzer{gormreuse.Analyzer}, loaded, nil)
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]string{}
	for _, act := range graph.Roots {
		if act.Err != nil {
			t.Fatal(act.Err)
		}
		reports := map[string][]string{}
		for _, d := range act.Diagnostics {
			pos := l.fset.Position(d.Pos)
			fn, where := fixPropertyOrderPlace(sources[pos.Filename], pos.Line)
			reports[fn] = append(reports[fn], fixPropertyOrderReport+where+": "+fixPropertyOrderLine.ReplaceAllStringFunc(d.Message, func(at string) string {
				m := fixPropertyOrderLine.FindStringSubmatch(at)
				line, _ := strconv.Atoi(m[2])
				_, where := fixPropertyOrderPlace(sources[filepath.Join(dir, m[1])], line)
				return where
			}))
		}
		for _, file := range act.Package.GoFiles {
			fixed := string(goldentest.ApplyEdits(l.fset, file, []byte(sources[file]), act.Diagnostics))
			for _, decl := range fixPropertyOrderDecls(fixed) {
				if m := fixPropertyOrderName.FindStringSubmatch(decl); m != nil {
					slices.Sort(reports[m[1]])
					out[act.Package.PkgPath+"."+m[1]] = strings.Join(append(reports[m[1]], strings.TrimSpace(decl)), "\n")
				}
			}
		}
	}
	return out
}

var (
	fixPropertyOrderName = regexp.MustCompile(`(?m)^func (\w+)\(`)
	fixPropertyOrderLine = regexp.MustCompile(`\b(pkg\d+_\d\.go):(\d+)`)
)

// fixPropertyOrderEnd ends what comes before the functions of a file.
const fixPropertyOrderEnd = "var _ *gorm.DB\n"

// fixPropertyOrderFile writes a file with funcs, and the imports it needs.
func fixPropertyOrderFile(pkg fixPropertyOrderPackage, funcs string) string {
	var b strings.Builder
	fmt.Fprintf(&b, "package %s\n\nimport (\n\t\"context\"\n\n\t\"gorm.io/gorm\"\n", pkg.name)
	for _, from := range pkg.imports {
		if strings.Contains(funcs, from+".") {
			fmt.Fprintf(&b, "\t%q\n", from)
		}
	}
	fmt.Fprintf(&b, ")\n\nvar _ context.Context\n%s\n%s", fixPropertyOrderEnd, funcs)
	return b.String()
}

// fixPropertyOrderDecls splits a file into its functions, each with its
// directives.
func fixPropertyOrderDecls(source string) []string {
	_, source, _ = strings.Cut(source, fixPropertyOrderEnd)
	return strings.SplitAfter(source, "\n}\n")
}

// fixPropertyOrderPlace returns the function that holds a line of source, and
// the statement on the line, or the function when it is above the first one.
func fixPropertyOrderPlace(source string, line int) (fn, where string) {
	lines := strings.Split(source, "\n")
	end := line - 1
	for end < len(lines) && lines[end] != "}" {
		end++
	}
	start := min(end, len(lines)-1)
	for start >= 0 && !strings.HasPrefix(lines[start], "func ") {
		start--
	}
	if start < 0 {
		return "", "no function"
	}
	fn = fixPropertyOrderName.FindStringSubmatch(lines[start])[1]
	if m := fixPropertyMark.FindStringSubmatch(lines[line-1]); m != nil {
		return fn, "s" + m[1]
	}
	return fn, fn + ": " + strings.TrimSpace(lines[line-1])
}
