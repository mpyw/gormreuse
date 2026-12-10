#!/usr/bin/env bash
# Seeds known bugs one at a time and requires a check to catch each one.
# A check that still passes with its bug seeded proves nothing, so this
# fails when one does, or when a bug no longer applies to the code.
#
# It runs the repository's tests, which load gorm's source. Run it where that
# is allowed. It needs the Lean model built: cd proof && lake build.

set -uo pipefail
cd "$(dirname "$0")/.."

export GRM_LEAN_MODEL="$PWD/proof/.lake/build/bin/grmodel"
failed=0

# control [--lean] <name> <file> <perl substitution> <command that must fail>
#
# With --lean, the bug is in the Lean model. grmodel is built with it, and
# the bug must still build, so that the command catches it, not lake build.
# Then grmodel is built again from the restored file, so that later controls
# run the real model.
control() {
    local lean=false
    if [ "$1" = --lean ]; then
        lean=true
        shift
    fi
    local name="$1" file="$2" subst="$3"
    shift 3
    if [ ! -f "$file" ]; then
        echo "BROKEN $name: no file $file"
        failed=1
        return
    fi
    local backup
    backup=$(mktemp)
    cp "$file" "$backup"
    perl -0pi -e "$subst" "$file"
    if cmp -s "$file" "$backup"; then
        echo "INCONCLUSIVE $name: the bug no longer applies to $file"
        failed=1
    elif $lean && ! rebuild_lean; then
        echo "BROKEN $name: the Lean model doesn't build with the bug, so lake build catches it, not the check"
        failed=1
    elif "$@" >/dev/null 2>&1; then
        echo "MISSED $name: the check passed with the bug seeded"
        failed=1
    else
        echo "caught $name"
    fi
    cp "$backup" "$file"
    rm -f "$backup"
    if $lean && ! rebuild_lean; then
        echo "BROKEN $name: the Lean model doesn't build once $file is restored"
        failed=1
    fi
}

rebuild_lean() { (cd proof && lake build grmodel >/dev/null 2>&1); }

method_classes="go test -tags leanmodel -count=1 -run TestGormLeanMethodClasses ./internal/typeutil"

# The Go side: each edit makes internal/typeutil class a method of gorm
# differently from what gorm's runtime, ported in Lean, does with it.
control "Commit stops returning the receiver" internal/typeutil/gorm.go \
    's/("Commit":\s+)receiverStateOnlySelf/$1receiverStateOnly/' \
    $method_classes
control "Rollback becomes a read" internal/typeutil/gorm.go \
    's/("Rollback":\s+)receiverStateOnlySelf/$1receiverRead/' \
    $method_classes
control "Debug branches its receiver" internal/typeutil/gorm.go \
    's/\t"Debug":\s+receiverRead,\n//' \
    $method_classes
control "Transaction touches no clause" internal/typeutil/gorm.go \
    's/("Transaction":\s+)receiverRead/$1receiverStateOnly/' \
    $method_classes
control "a chain method does not branch" internal/typeutil/gorm.go \
    's/(\t"Debug":\s+receiverRead,\n)/$1\t"Where": receiverRead,\n/' \
    $method_classes
control "a method that gorm does not have" internal/typeutil/gorm.go \
    's/"Session":(\s+)receiverRead/"Sessions":$1receiverRead/' \
    $method_classes
control "AddError is a read" internal/typeutil/gorm.go \
    's/("AddError":\s+)receiverStateOnly/$1receiverRead/' \
    $method_classes

# The test's own enumeration: a filter that drops every method, and so every
# class, must trip the floors and the comparison of names.
control "every method is promoted" internal/typeutil/gorm_lean_test.go \
    's/len\(sel\.Index\(\)\) > 1/len(sel.Index()) > 0/' \
    $method_classes

# The Lean side. The proofs pin the classes of the methods of "Detection
# model", and gorm's own bodies, so a bug in the others, or in a citation, is
# the differential test's to find.
control --lean "the Lean model cites another line of gorm" proof/GormReuse/Gorm/Methods.lean \
    's/⟨"Where", "chainable_api\.go", 207,/⟨"Where", "chainable_api.go", 208,/' \
    $method_classes
control --lean "Distinct writes no Statement in the Lean model" proof/GormReuse/Gorm/Methods.lean \
    's/(⟨"Distinct", "chainable_api\.go", 94, )\[\.chainCall 1 true\]/$1\[.stateRead\]/' \
    $method_classes
control --lean "Row returns a *gorm.DB in the Lean model" proof/GormReuse/Gorm/Methods.lean \
    's/(⟨"Row", "finisher_api\.go", 516, )\[\.chainCall 1 false\]/$1\[.chainCall 1 true\]/' \
    $method_classes
control --lean "the Lean model lacks Pluck" proof/GormReuse/Gorm/Methods.lean \
    's/  ⟨"Pluck", "finisher_api\.go", 571, \[\.chainCall 1 true\]⟩,\n//' \
    $method_classes

if [ "$failed" -ne 0 ]; then
    exit 1
fi
