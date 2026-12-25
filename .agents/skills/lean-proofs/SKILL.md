---
name: lean-proofs
description: "Write or change the Lean proofs in gormreuse's proof/ directory, or port a piece of gorm or of the analyzer to Lean. Read before adding a theorem, changing a definition that Main.lean exposes, reviewing a PR that changes proof/, or answering whether the proofs are enough."
---

# Proofs that carry weight

`proof/verify.sh` checks the mechanics: every file is imported and built, no escape hatch such as `sorry`, `axiom`, `native_decide` or `implemented_by` is used, and every theorem rests on the standard axioms only. This skill covers what no script can judge, which is whether a theorem says anything.

Run every command that builds or runs code in the sandbox, as the repository's other tests: `sandbox-exec -f ~/.claude/hooks/nonet.sb ./proof/verify.sh`. Lean needs no network once the toolchain is installed.

## Where things are

| Path | What it holds |
| --- | --- |
| `proof/GormReuse/Gorm/Heap.lean` | The state: a store of `*gorm.DB`s and a store of Statements, so two instances can alias one Statement. The invariant `Heap.Wf` |
| `proof/GormReuse/Gorm/Instance.lean` | The port of gorm: `getInstance`, `Session`, `Debug`, `Open`, `Begin`, `Transaction`, `ToSQL`, and the chain write. Each has the `file:line` of gorm v1.31.2 |
| `proof/GormReuse/Gorm/Live.lean` | Every body keeps `Heap.Wf` |
| `proof/GormReuse/Gorm/Facts.lean` | The facts of "Detection model" in `design/implementation.md`, for every heap |
| `proof/GormReuse/Gorm/Runtime.lean` | A program as a list of calls on registers. `e2e/internal/runtime_lean_test.go` runs it against gorm |
| `proof/GormReuse/Gorm/Methods.lean` | Every exported method of `*gorm.DB`, with its declaration in gorm and its bodies. `classify` reads the class off the runtime |
| `proof/GormReuse/Reuse/Prog.lean`, `Verdict.lean` | The program the analyzer sees (roots, `if`s, merges, hand-offs to functions) and the port of its verdict: `tracer`, `handler`, `pollution`, `purity` |
| `proof/GormReuse/Reuse/Grows.lean`, `Trace.lean`, `Run.lean` | A program run on the model of #429: what every call keeps (clauses only grow, a `*gorm.DB` keeps its Statement), the run on one path, and what every run keeps (a value is written once) |
| `proof/GormReuse/Reuse/Shape.lean`, `Origin.lean` | What a program must look like for the theorems (`WellFormed`, `PhiCovers`, as checks `grmodel` answers), and what a `reuse` report is about |
| `proof/GormReuse/Reuse/Sound.lean` | The reuse theorems: per use (`chain_use_zero`, `clause_persists`), then two uses of one root (`uses_share`, `reuse_real`) |
| `proof/GormReuse/Reuse/Exact.lean` | The program that shows why `reuse_real` needs an exact tracer: a report that no run backs |
| `proof/GormReuse/Reuse/Fix.lean`, `FixShape.lean`, `FixRemoves.lean`, `FixSame.lean`, `FixMergeSame.lean` | The suggested fix (`internal/fix`) for programs with no hand-off (`Prog.Family`): its edits, the fixed program, the theorem that every report left on the fixed program is on a root that a `Phi` merges or that the fix withholds, and the theorem that the fixed program builds the same queries on a path that reads each value once, through the joins (`Prog.fix_same_sql`: `FixSame.lean` has the simulation, `FixMergeSame.lean` the `Phi`s) |
| `proof/GormReuse/Reuse/Wire.lean`, `proof/Main.lean` | The model as a program, for `internal/typeutil/gorm_lean_test.go`, `lean_reuse_test.go`, `lean_fix_test.go` and `lean_fix_merge_test.go` |

## Do not hide the risk in a hypothesis

A theorem is only as good as its hypotheses. `begin_kept` needs the receiver's Statement to hold a `Context`, because `Begin` then calls `Session{Context: ...}`, which clones the Statement only when it is set (gorm.go:291). The hypothesis is real: `begin_needs_context` is a heap where `Begin` writes the receiver's Statement. What discharges it is `Heap.Wf`, which `Body.run_sound` proves every call keeps, from `Open` on. When a hypothesis states something about the Go code or the framework, prove it in a theorem of its own, or name the test that covers it in the doc comment.

## Port the framework apart from the analyzer

A theorem compares two definitions: what the analyzer says, and what gorm does. Port the second from gorm's source, with its `file:line` in each doc comment, and never from `typeutil.receiverUses` or any other table of the analyzer. `classify` takes bodies, not names, and derives the class by running them. A runtime built from the analyzer's table agrees with the analyzer by construction, so the comparison proves nothing.

## Model what gorm does in order

A call is a change to a heap, and the next call sees it. That is what makes `chain_twice_zero` a statement about the bug: the second chain from a `clone == 0` receiver sees the clause of the first. Do not model a call as a function of its arguments alone.

## Keep Lean for claims over every input

A theorem here is about every heap, every program of a family, or every path. One program with known values is a Go test: an e2e test on real gorm, a golden fixture, or a control in `scripts/controls.sh` that takes a rule of the analyzer out. `decide` on a list of names or on one short program is a sign that it belongs there. The exception is an example that shows a kept theorem needs its hypothesis, such as `begin_needs_context` and `merge_report_can_be_false`.

## Pair a guard with its counterexample

When the analyzer treats a call as safe, also cover the call that looks the same and is not. `chain_twice_cloned` and `chain_twice_zero` are the same two chains on a receiver that isolates and on one that does not. `session_has_a_body_that_does_not_isolate` is the `Session` that gives a `clone == 0` handle. `withContext_nil_shares` is the `WithContext` that does not clone, because gorm tests `Context != nil`. Without the counterexample, a reader can't tell whether the guard matters.

## When the plain statement is false, find out why

`Session` is in the immutable-returning class, and `Body.isolates` is false for it when `Initialized` is set. So `immutable_bodies_isolate` excludes `Session`, and `session_has_a_body_that_does_not_isolate` says why. Prove the strongest true statement, and record the counterexample in the doc comment. A counterexample that is a real fact about the Go code is a finding: describe it, and fix it in its own change.

## Scope each hypothesis to what the call reads

`classify` runs bodies on six probe heaps. A class that rests on six heaps says nothing about the others, so `nonBranch_keeps_every_heap` takes it to every well-formed heap and every receiver. A generated or probed input that a theorem assumes must be checked: `probe_wf` proves each probe is well formed.

## Make the model's cases match its words

Each doc comment uses the model's own cases. `Class.read` is a call that reads the receiver and returns no `*gorm.DB`, so every method listed under it must return none. The differential test checks `returnsInstance` against the real signature.

## Test both sides of every theorem

A theorem about the analyzer rests on two ports.

| Port | Compared with | Test |
| --- | --- | --- |
| The analyzer's model | The Go analyzer | `TestGormLeanMethodClasses` in `internal/typeutil`, and `TestLeanReuseVerdict` and `TestLeanFix` in the root package (build tag `leanmodel`), through `proof/Main.lean` |
| The framework's model | gorm, run on the same inputs | `TestRuntimeAgreesWithLean` in `e2e/internal` (build tag `leanmodel`): generated calls, compared after every step. It connects to nothing. Run it in the sandbox, since it runs gorm's code |

Expose the model in `Main.lean`. Seed a bug in `scripts/controls.sh` that each test must catch, one in the Go code and one in the Lean model that still builds. Don't change a ported definition to make a proof easier. Prove a lemma about it instead.

`TestLeanReuseVerdict` sends the same generated programs to the analyzer, as Go, and to the Lean model, as JSON, and also asks `grmodel` whether each is `WellFormed` and `PhiCovers` and how many of its `reuse` reports the hypotheses of `reuse_real` hold for. A hypothesis of a theorem about programs is a check that the generated programs pass, and a floor on how many reports it holds for, not a sentence in a comment.

`TestLeanFix` applies the analyzer's fixes to generated programs, as `-fix` does, and holds the edits, and the reports on the fixed source, to the model of `Fix.lean`. The fix is a rewrite of the source, so the test compares what it writes: the statement each edit is at, found by its line, since each statement of a generated program has a line of its own. The model says for each program whether the theorems about the fix are about it (`Prog.family`). A program that merges a variable after an `if` has a second population (`GenerateFixMerge`): the port does not make the fix for a merged root, so the test holds only the edits and reports that the port speaks of, and a second pass for the rest.

A generator must vary every input the code branches on. The Go test takes every method that go/types finds on `*gorm.DB`, and has a floor for each class, so a class that no method reaches fails the test. Without the floor, a branch no input reaches passes every run.

## What Lean can't reach

Lean proves facts about the model. Whether the model matches gorm's source is settled by reading it, with the `file:line` in each doc comment, and by the declaration lines that the Go test compares with go/types. Whether it matches gorm's behavior is tested, not proved: `TestRuntimeAgreesWithLean` runs both on generated calls, and `runtimeLeftOut` names the methods it does not run. When someone asks whether the proofs are enough, answer for each link, and say which one covers each claim.
