# Invariants

This file lists what the Lean proofs state about gorm and the analyzer, and how each claim is checked.
It covers roadmap steps 1 and 2 of #428, the model of gorm's instances and the classes of "Detection model" in `design/implementation.md`, and the loop-free part of steps 3 and 5: what a `reuse` report means for a program of `if`s, merges and hand-offs, and a counterexample for each guard. Step 4, the suggested fix, is here for programs with no merge of a variable after an `if` and no hand-off. Loops, closures, callbacks, `defer` and `go` are not here yet.

## Status key

| Status | Meaning |
| --- | --- |
| Lean | A theorem in `proof/GormReuse/Gorm` states it, over a port of gorm's source. The port is tied to gorm by reading only |
| Lean + diff | A theorem states it, and `TestGormLeanMethodClasses` (build tag `leanmodel`) compares the Lean model with the analyzer and with go/types on gorm |
| Diff | A test compares the Lean model with the analyzer on generated programs. No theorem states it |
| Open | Nothing checks it. The row says what would |

## Claims

| Claim | Status | Theorems | Checked against |
| --- | --- | --- | --- |
| A chain method on a `clone == 0` receiver writes the receiver's own Statement and returns the receiver | Lean | `chain_zero`, `chain_writes_receiver_iff` | gorm.go:448-475, chainable_api.go |
| A second chain from a `clone == 0` receiver sees the clause of the first: the reuse bug | Lean | `chain_twice_zero`, `reuse_leaks` | The e2e tests of the reuse bug (oracle: Open) |
| On a `clone > 0` receiver a chain writes no Statement that exists, so a second chain does not see the first | Lean | `chain_cloned_kept`, `chain_twice_cloned`, `session_fixes_reuse` | gorm.go:448-475 |
| A call of `Session`, `WithContext`, `Debug`, `Open`, `Begin`, or the handle `Transaction` gives its callback, yields an instance whose chain changes no Statement that existed | Lean | `Body.run_chain_kept`, `session_chain_kept`, `debug_chain_kept`, `openDB_chain_kept`, `begin_chain_kept`, `transaction_chain_kept` | gorm.go:261-374, finisher_api.go:637-713 |
| `Begin` needs a Statement with a `Context`, and every Statement the model makes has one | Lean | `begin_needs_context`, `Body.run_sound` | gorm.go:230-235, 291 |
| `ToSQL` changes nothing that exists, and its callback chains on a copy that holds the receiver's clauses | Lean | `toSQL_kept`, `toSQL_arg`, `toSQL_chain_kept` | gorm.go:554-560 |
| `AddError`, `DB`, `Get`, `InstanceGet`, `Callback`, `Commit`, `Rollback` touch no clause. `Commit` and `Rollback` return the receiver | Lean | `addError_stmts`, `endTx_stmts`, `Body.run_kept` | gorm.go:383-431, finisher_api.go:716-735 |
| `AddError` is inherited by every later chain | Lean | `addError_inherited` | gorm.go:405, 450 |
| Session and Debug copies: a copy of a `clone == 0` receiver sees its later changes, and a chain from it does not change the receiver | Lean | `copy_sees_later_change`, `debug_sees_later_change`, `session_copy_chain` | gorm.go:261-300 |
| `WithContext` clones the Statement at the call, except `WithContext(nil)` | Lean | `withContext_does_not_see_later_change`, `withContext_nil_shares` | gorm.go:291, 363 |
| `Session{NewDB: true}` starts an empty Statement. `Session{Initialized: true}` is a new mutable root | Lean | `newDB_chain_is_empty`, `initialized_is_a_new_mutable_root`, `session_has_a_body_that_does_not_isolate` | gorm.go:335-357 |
| The classes of the "Detection model" table follow from gorm's bodies | Lean | `detection_immutable_returning`, `detection_other_reads`, `detection_state_only`, `detection_state_only_self`, `detection_branch` | gorm's source |
| A class derived on six probes holds on every well-formed heap | Lean | `nonBranch_keeps_every_heap`, `probe_wf` | |
| The Lean method list is every exported method of `*gorm.DB`, plus `Open`, at the lines gorm declares them | Lean + diff | `methods_names_nodup` | `TestGormLeanMethodClasses`: go/types on gorm v1.31.2 |
| `receiverUses`, `IsImmutableReturningBuiltin`, `IsStateOnlyMethod` and `ReturnsReceiver` agree with the Lean class of each method | Lean + diff | `classify` | `TestGormLeanMethodClasses`, with a floor for each class |
| Every method of gorm that returns a `*gorm.DB` is returned as one by the Lean model | Lean + diff | `returnsInstance` | `TestGormLeanMethodClasses`: `HasGormDBResult` on each signature |
| The behavior of the ported functions equals the behavior of gorm, run | Open | | An oracle that runs gorm on generated call sequences |
| The Lean port of the verdict (`tracer`, `handler`, `pollution`, `purity`) reports what the analyzer reports, for programs of calls, `if`s, merges, hand-offs to functions and `Session` copies | Diff | | `TestLeanReuseVerdict`: 1500 generated programs rendered as Go and run through the analyzer, with a floor for each shape, and `scripts/controls.sh` for each side |
| A `reuse` report is about two statements of the program, the second after the first and reachable from it, whose operands the analyzer traces to one root | Lean | `Prog.reuse_origin`, `Trk.record_inv`, `Trk.reuse_origin` | `TestLeanReuseVerdict` holds the port the theorems are about to the analyzer |
| A chain method on a `clone == 0` value puts its clause in the Statement of the value, and nothing a run does takes the clause out or moves the value to another Statement | Lean | `chain_use_zero`, `clause_persists`, `exec_props`, `Body.run_grows` | gorm.go:448-475, chainable_api.go |
| A `reuse` report is real: when the tracer is exact for both operands and the first statement is a chain method, then on a path that takes both statements, the Statement that the second reads holds the clause the first wrote | Lean + diff | `reuse_real`, `reuse_real_checked`, `uses_share`, `exact_env` | `TestLeanReuseVerdict`: every generated program is `WellFormed` and has its joins covered (`grmodel check`), and the hypotheses hold for a floor of its `reuse` reports. Hypotheses: `Run` (the shape, `PhiCovers`, parameters `clone == 0`, calls the model follows), `Ctx.exact`, the first statement a chain method. `Session` roots and `immutable-param` bodies are outside it. Reports from a `Session` with `Initialized` and from a merge of two roots are not covered |
| The tracer's choice of root for a merge can make a report that no path makes real (a false positive), so exactness is needed | Lean | `merge_report_can_be_false` | |
| Each guard keeps the analyzer from a missed bug: the purity validator, the pollution source (a `*gorm.DB` handed to code that may change it), the `immutable-param` contract at the caller, and the alias use of a `Session` or `Debug` copy | Lean | `purity_guard_needed`, `pollution_guard_needed`, `contract_guard_needed`, `alias_guard_needed` | A run of the model for each program |
| The analyzer's reading of `WithContext(ctx)` as isolated holds when `ctx` is not nil, on every heap. `WithContext(nil)` shares the Statement, so the analyzer's silence on it is wrong (#430) | Lean | `withContext_effect_isolated`, `withContext_effect_sound`, `withContext_nil_effect_unsound` | gorm.go:291, 363 |
| The suggested fix (`internal/fix`) of a program with no merge of a variable after an `if` and no hand-off makes the edits that `Fix.lean` ports, and the analyzer reports on the fixed source what the model reports for the fixed program | Diff | | `TestLeanFix`: 1500 generated programs, the analyzer's fixes applied to the source as `-fix` does, with a floor for each shape, and `scripts/controls.sh` for each side |
| Every `reuse` report on the fixed program is on a root that the original reuses and that the fix withholds (a parameter that has a discarded chain, generator.go:263). So a root that the fix is offered for has no report after it | Lean + diff | `Prog.fix_removes`, `Prog.fix_removes_offered`, `Prog.family_sound` | `TestLeanFix`: `grmodel` says each generated program is of `Prog.Family`, the hypotheses of the theorems. The discarded chains are at the top of the function and nothing reads their result. Merges after an `if`, hand-offs, loops and closures are outside it |
| On a path that reads each value at most once, the fixed program builds the same queries as the original, in the same order. A query is the list of clauses of the Statement that a call writes. The `Session`s that the fix adds build none. Each parameter has a Statement of its own | Lean + diff | `Prog.fix_same_sql`, with `Sim.call`, `Sim.copy`, `Prog.same_sql_aux` | `TestLeanFix` says each generated program is of `Prog.Family`, and counts the programs that have such a path and the ones on which the fix changes a call of it. Merges after an `if`, hand-offs, loops and closures are outside it. A model of gorm's source is the oracle, not gorm run |
| A program that the analyzer accepts never reuses a mutable root | Open | | The rest of roadmap step 3 of #428: this direction needs loops, closures, callbacks and #430, and its merge rule is not exact, so it would need the statement for every path |
