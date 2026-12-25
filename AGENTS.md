# Repository instructions

gormreuse is a Go SSA analyzer for unsafe reuse of mutable `*gorm.DB` chains. The analysis model, limitations, rejected approaches, and test strategy are in [implementation notes](design/implementation.md). Read the relevant section before changing detection or fixes.

Preserve conservative reporting under uncertain control flow. Run `go test ./...` for Go changes and `./test_all.sh` (it runs every CI check and needs the tools from `mise install`) before claiming the full repository gate passes. Keep user-facing behavior in the README aligned with the analyzer. The analyzer reads ormy, a fork of gorm, as gorm: `./scripts/e2e_ormy.sh` runs the tests of `e2e/internal` against it.

The Lean proofs of gorm's model and of the reuse verdict are in [proof/](proof/). Read [the lean-proofs skill](.agents/skills/lean-proofs/SKILL.md) before changing them. `./proof/verify.sh` builds them and checks their axioms. With `GRM_LEAN_MODEL` set to `proof/.lake/build/bin/grmodel`, `go test -tags leanmodel ./internal/typeutil .` compares the analyzer's method classes, and the reports it makes for generated programs (`lean_reuse_test.go`), and the edits of its suggested fix (`lean_fix_test.go`, `lean_fix_merge_test.go`), with the Lean model.

[`mutants/`](mutants/) holds a bug for each comparison to catch, one patch each. `mutpatch` (from `mise install`) seeds each one in its own copy of the checkout, and requires its `Check` to fail. A check that needs the Lean model builds `grmodel` with the bug first, so run `lake build` in `proof/` before it. `mutpatch --run REGEXP` runs a subset. [.mutpatch.yaml](.mutpatch.yaml) says what each check reads: add a file there when a check starts to read a new one. Run it in the sandbox: the checks load gorm's source.
