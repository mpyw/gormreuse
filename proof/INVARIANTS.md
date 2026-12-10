# Invariants

This file lists what the Lean proofs state about gorm and the analyzer, and how each claim is checked.
It covers roadmap steps 1 and 2 of #428: the model of gorm's instances and the classes of "Detection model" in `design/implementation.md`. Reuse soundness over programs is not here yet.

## Status key

| Status | Meaning |
| --- | --- |
| Lean | A theorem in `proof/GormReuse/Gorm` states it, over a port of gorm's source. The port is tied to gorm by reading only |
| Lean + diff | A theorem states it, and `TestGormLeanMethodClasses` (build tag `leanmodel`) compares the Lean model with the analyzer and with go/types on gorm |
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
| A program that the analyzer accepts never reuses a mutable root | Open | | Roadmap step 3 of #428 |
