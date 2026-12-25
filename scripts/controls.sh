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

# GRM_CONTROLS_FILTER, a bash regex, runs only the controls whose name, file,
# bug or command it matches, such as gorm\.go|Wire\.lean.
filter=${GRM_CONTROLS_FILTER:-}
# GRM_CONTROLS_JOBS is how many controls on Go files run at once. The default
# is the number of CPUs.
jobs_max=${GRM_CONTROLS_JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}
if ! [[ $jobs_max =~ ^[1-9][0-9]*$ ]]; then
    echo "GRM_CONTROLS_JOBS is $jobs_max, not a positive number" >&2
    exit 2
fi

# Colors on a terminal and in GitHub Actions, unless NO_COLOR is set.
c_green= c_red= c_yellow= c_dim= c_off=
if [ -z "${NO_COLOR:-}" ] && { [ -t 1 ] || [ "${GITHUB_ACTIONS:-}" = true ]; }; then
    c_green=$'\033[32m' c_red=$'\033[1;31m' c_yellow=$'\033[33m' c_dim=$'\033[2m' c_off=$'\033[0m'
fi

# Each control writes its outcome to $work/<place>, then the seconds it took to
# $work/<place>.secs. A line is printed as each finishes, and the outcomes in
# the order of this file once all have.
work=$(mktemp -d)
place=0 ran=0 counting=false finished=0 start=$SECONDS
running=()

# control [--lean] <name> <file> <perl substitution> <command that must fail>
#
# A bug in a Go file is never written to the checkout. The edited copy reaches
# the go command through -overlay, set in GOFLAGS so that the go commands the
# tests start build it too. So controls on Go files run in parallel. The
# checks they run write only to t.TempDir(), and read grmodel, which only the
# controls on Lean files rebuild.
#
# A bug in any other file is written in place, so it runs alone: the running
# controls finish first, and later ones wait for it.
#
# With --lean, the bug is in the Lean model. grmodel is built with it, and
# the bug must still build, so that the command catches it, not lake build.
# Then grmodel is built again from the restored file, so that later controls
# run the real model.
control() {
    place=$((place + 1))
    if [ -n "$filter" ] && ! [[ "$*" =~ $filter ]]; then
        return
    fi
    ran=$((ran + 1))
    if $counting; then
        return
    fi
    local lean=false
    if [ "$1" = --lean ]; then
        lean=true
        shift
    fi
    if ! $lean && [[ $2 == *.go ]]; then
        while [ "$(jobs -rp | wc -l)" -ge "$jobs_max" ]; do
            print_finished
            sleep 0.2
        done
        timed overlay_control "$@" &
        running+=("$place")
    else
        if [ ${#running[@]} -gt 0 ]; then
            progress "${c_dim}$(printf "%-12s" waiting)${c_off}" "for $(jobs -rp | wc -l | tr -d " ") running controls, to run $1 alone"
            while [ ${#running[@]} -gt 0 ]; do
                print_finished
                sleep 0.2
            done
        fi
        wait
        running+=("$place")
        timed in_place_control "$lean" "$@"
        print_finished
    fi
}

# timed <function> <args> runs a control, writing its outcome and the seconds
# it took.
timed() {
    local t0=$SECONDS
    "$@" >"$work/$place" 2>&1
    echo $((SECONDS - t0)) >"$work/$place.secs"
}

# print_finished prints a line for each running control that has finished.
print_finished() {
    local p line still=()
    for p in ${running[@]+"${running[@]}"}; do
        if [ ! -f "$work/$p.secs" ]; then
            still+=("$p")
            continue
        fi
        finished=$((finished + 1))
        if [ ! -s "$work/$p" ]; then
            echo "BROKEN control $p: it wrote no outcome" >"$work/$p"
        fi
        while IFS= read -r line; do
            progress "$(colored "${line%% *}")" "${line#* }  ${c_dim}$(cat "$work/$p.secs")s${c_off}"
        done <"$work/$p"
    done
    running=(${still[@]+"${still[@]}"})
}

# progress <kind> <text> prints a line with the count of finished controls and
# the time since the start.
progress() {
    local secs=$((SECONDS - start))
    printf '%s%*d/%d  %d:%02d%s  %-12s  %s\n' "$c_dim" "${#total}" "$finished" "$total" \
        $((secs / 60)) $((secs % 60)) "$c_off" "$1" "$2"
}

colored() {
    case $1 in
    caught) printf '%s%-12s%s' "$c_green" "$1" "$c_off" ;;
    MISSED) printf '%s%-12s%s' "$c_red" "$1" "$c_off" ;;
    *) printf '%s%-12s%s' "$c_yellow" "$1" "$c_off" ;;
    esac
}

# seed <name> <file> <perl substitution> <copy> writes the file with the bug to
# copy. It prints why the control proves nothing when the bug does not apply.
seed() {
    local name="$1" file="$2" subst="$3" copy="$4"
    if [ ! -f "$file" ]; then
        echo "BROKEN $name: no file $file"
        return 1
    fi
    cp "$file" "$copy"
    perl -0pi -e "$subst" "$copy"
    if cmp -s "$file" "$copy"; then
        echo "INCONCLUSIVE $name: the bug no longer applies to $file"
        return 1
    fi
}

# check <name> <log> <command> runs the command that must fail. A test that
# times out also fails, but proves nothing about the bug.
check() {
    local name="$1" log="$2"
    shift 2
    if "$@" >"$log" 2>&1; then
        echo "MISSED $name: the check passed with the bug seeded"
    elif grep -q 'test timed out after' "$log"; then
        echo "INCONCLUSIVE $name: the check timed out, so it proves nothing"
    else
        echo "caught $name"
    fi
}

overlay_control() {
    local name="$1" file="$2" subst="$3"
    shift 3
    local dir copy
    dir=$(mktemp -d "$work/overlay.XXXXXX")
    copy="$dir/$(basename "$file")"
    seed "$name" "$file" "$subst" "$copy" || return
    printf '{"Replace":{"%s":"%s"}}\n' "$PWD/$file" "$copy" >"$dir/overlay.json"
    export GOFLAGS="${GOFLAGS:+$GOFLAGS }-overlay=$dir/overlay.json"
    check "$name" "$dir/log" "$@"
}

in_place_control() {
    local lean="$1" name="$2" file="$3" subst="$4"
    shift 4
    local seeded
    seeded=$(mktemp "$work/seeded.XXXXXX")
    seed "$name" "$file" "$subst" "$seeded" || return
    pending_file=$file pending_backup=$(mktemp "$work/backup.XXXXXX")
    cp "$file" "$pending_backup"
    cp "$seeded" "$file"
    if $lean && ! rebuild_lean; then
        echo "BROKEN $name: the Lean model doesn't build with the bug, so lake build catches it, not the check"
    else
        check "$name" "$seeded.log" "$@"
    fi
    restore_pending
    if $lean && ! rebuild_lean; then
        echo "BROKEN $name: the Lean model doesn't build once $file is restored"
    fi
}

rebuild_lean() { (cd proof && lake build grmodel >/dev/null 2>&1); }

# restore_pending puts back the file a control edits in place. The trap runs it
# when the script stops, so an interrupted run leaves no bug seeded.
pending_file='' pending_backup=''
restore_pending() {
    if [ -n "$pending_file" ]; then
        cp "$pending_backup" "$pending_file"
        pending_file='' pending_backup=''
    fi
}
cleanup() {
    restore_pending
    if [ -n "$work" ] && [ -d "$work" ]; then
        rm -r -- "$work"
    fi
}
trap cleanup EXIT
trap 'kill $(jobs -p) 2>/dev/null; wait; cleanup; exit 130' INT TERM

method_classes="go test -tags leanmodel -count=1 -run TestGormLeanMethodClasses ./internal/typeutil"

controls() {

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

# The Lean side: a bug in a method's body, or in a citation, that no proof
# reads.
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

# The port of gorm against gorm, run on generated calls. Each bug leaves every
# class and every proof as it is, so only the run finds it.
gorm_runtime="go -C e2e/internal test -tags leanmodel -count=1 -run TestRuntimeAgreesWithLean ."

control --lean "WithContext(nil) has a Statement of its own in the Lean model" proof/GormReuse/Gorm/Methods.lean \
    's/\.sessionCall \{ ctx := false \}/.sessionCall { ctx := true }/' \
    $gorm_runtime
control --lean "Debug is a plain Session in the Lean model" proof/GormReuse/Gorm/Methods.lean \
    's/\[\.debugCall\]/[.sessionCall {}]/' \
    $gorm_runtime
control --lean "Rollback always succeeds in the Lean model" proof/GormReuse/Gorm/Methods.lean \
    's/(⟨"Rollback", [^\n]*)\.endTxCall false\]/$1.endTxCall true]/' \
    $gorm_runtime
control "the runtime test reads no Statement" e2e/internal/runtime_lean_test.go \
    's/return o\.Statement == st \}/return o == db }/' \
    $gorm_runtime

# The reuse verdict. The Go test sends generated programs, as Go source, to the
# analyzer and, as JSON, to the Lean model, and holds the two to the same
# reports. Each bug is in one side, and the other side catches it.
reuse_verdict="go test -tags leanmodel -count=1 -run TestLeanReuseVerdict ."

control "WithContext(nil) is taken for a copy with its own Statement" internal/ssa/callsite/session.go \
    's/SharesStatement: len\(s\.Args\) > 0 && sessionStoredState\(s\.Args\[0\]\) == sessionFieldFalse/SharesStatement: false/' \
    $reuse_verdict
control "a Session of an unknown Initialized is taken for immutable" internal/ssa/callsite/session.go \
    's/ReturnsMutable:  initialized != sessionFieldFalse,/ReturnsMutable:  initialized == sessionFieldTrue,/' \
    $reuse_verdict
control "a merge is no reassignment" internal/ssa/handler/call.go \
    's/(case \*ssa\.Phi:\n[^\n]*\n\s+next, merge = u, )u/$1nil/' \
    $reuse_verdict
control "the validator flags a call that touches no clause" internal/ssa/purity/validator.go \
    's/ && !typeutil\.IsStateOnlyMethod\(site\.Method\(\)\) \{/ {/' \
    $reuse_verdict
control "the contract holds an argument that is not a mutable root" internal/ssa/handler/call.go \
    's/return ok && rt\.FindMutableRoot\(arg, loopInfo\) != nil/return ok/' \
    $reuse_verdict
control "a directive that the function needs is redundant" internal/immutable.go \
    's/ \|\| needsImmutableParam\[fn\] \{/ {/' \
    $reuse_verdict
control "a source reaches a target on another arm" internal/ssa/pollution/tracker.go \
    's/if t\.reaches\(root, src, target\) \{\n(\s+t\.addViolationWithContext)/if true {\n$1/' \
    $reuse_verdict

# The rules that look like details, each taken out.
control "a pure function is trusted unread" internal/ssa/tracer/pure.go \
    's/if t\.pure\.HasFailed\(fn\) \{/if t.pure.HasFailed(fn) \&\& false {/' \
    $reuse_verdict
control "a hand-off is no branch" internal/ssa/handler/call.go \
    's/u\.branch\(roots, [^\n]*Direct: u\.direct\(gormArg, roots\)\}, assigns\)/_ = assigns/' \
    $reuse_verdict
control "the caller of an immutable-param function is not held to it" internal/ssa/handler/call.go \
    's/if checksImmutableParamArg\(site, i, ctx\) \{/if checksImmutableParamArg(site, i, ctx) \&\& false {/' \
    $reuse_verdict
control "a Session or Debug copy is no read of its root" internal/ssa/handler/call.go \
    's/(ctx\.RootTracer\.FindAliasedRoots\(v, ctx\.LoopInfo\)) \{/$1\[:0] {/' \
    $reuse_verdict

# The Lean side. Verdict.lean is pinned by the proofs of Origin.lean, so a bug that still builds is one in a rule
# that no proof reads, and the differential test is what finds it.
control --lean "the Lean model takes NewDB for sharing" proof/GormReuse/Reuse/Verdict.lean \
    's/\n\s+\|\| l\.newDB == \.t//' \
    $reuse_verdict
control --lean "the Lean validator does not follow Commit" proof/GormReuse/Reuse/Verdict.lean \
    's/\(k\.cls == \.branch \|\| k\.cls == \.stateOnlySelf\)/(k.cls == .branch)/' \
    $reuse_verdict

# What grmodel answers of the shape that the theorems assume: "check" is what the
# test asks of every generated program. A check that always says yes, or that
# counts no report that the hypotheses of reuse_real hold for, must trip it.
control --lean "grmodel misnames a kind" proof/GormReuse/Reuse/Wire.lean \
    's/\| \.contract => "contract"/| .contract => "reuse"/' \
    $reuse_verdict
control --lean "grmodel says no program is well formed" proof/GormReuse/Reuse/Wire.lean \
    's/Json\.bool \(progs\.all \(·\.1\.wf\)\)/Json.bool false/' \
    $reuse_verdict
control --lean "grmodel counts no certified report" proof/GormReuse/Reuse/Wire.lean \
    's/\("certified", \(reuse\.filter id\)\.length\)/("certified", 0)/' \
    $reuse_verdict

fix_test="go test -tags leanmodel -count=1 -run TestLeanFix$ ."

control "two uses of a root are a conflict" internal/fix/session.go \
    's/needs = usesConflict\(g\.cfg, uses, reassigned\)/needs = len(uses) >= 2/' \
    $fix_test
control "uses on exclusive arms conflict" internal/fix/use.go \
    's/if a\.CanReach\(first\.Block, later\.Block\) \{/if a.CanReach(first.Block, later.Block) || true {/' \
    $fix_test
control "a finisher is reassigned" internal/fix/reassign.go \
    's/use\.Method == "" \|\| typeutil\.IsFinisher\(use\.Method\) \|\|/use.Method == "" ||/' \
    $fix_test
control "a parameter is reassigned" internal/fix/param.go \
    's/return !typeutil\.HasGormDBResult\(p\.Parent\(\)\.Signature\.Results\(\)\) \|\| !g\.everyCallUsesResult\(origin\.Declared\(p\.Parent\(\)\)\)/return false/' \
    $fix_test

control --lean "the Lean fix reassigns a finisher" proof/GormReuse/Reuse/Fix.lean \
    's/ && !isFinisher c\.name//' \
    $fix_test
control --lean "the Lean fix withholds a local variable" proof/GormReuse/Reuse/Fix.lean \
    's/p\.isParam r && !\(p\.reassigned r\)\.isEmpty/!(p.reassigned r).isEmpty/' \
    $fix_test
control --lean "the Lean fix puts a Session after a parameter" proof/GormReuse/Reuse/Fix.lean \
    's/if p\.isParam k then Edit\.sessionTop k else Edit\.sessionAfter \(p\.defId k\)/Edit.sessionAfter (p.defId k)/' \
    $fix_test
control --lean "the Lean model lacks Update among the finishers" proof/GormReuse/Reuse/Fix.lean \
    's/"Create", "Save", "Update",/"Create", "Save",/' \
    $fix_test
control --lean "grmodel reads no discarded statement" proof/GormReuse/Reuse/Wire.lean \
    's/\| \.ok id, some \(\.bool true\) => \[id\]/| .ok id, some (.bool true) => []/' \
    $fix_test
control --lean "grmodel says no program is of the family" proof/GormReuse/Reuse/Wire.lean \
    's/\("family", p\.family\)/("family", false)/' \
    $fix_test

# The fix of a program that merges a variable after an if. The model makes
# the fix for a root that no Phi merges, and the test holds the analyzer's fix
# for a merged one to what the model says of the rest.
control "a merged root is not followed" internal/fix/merge.go \
    's/if phis := mergingPhis\(root\); len\(phis\) > 0 \{/if phis := mergingPhis(root); len(phis) > 1<<30 {/' \
    $fix_test
control "an edge whose chain ends in _ gets no Session" internal/fix/merge.go \
    's/return g\.mergeAssignsUnread\(v\)/return false/' \
    go test -count=1 -run TestFixesConverge .
control "an edge with a discarded chain is followed" internal/fix/merge.go \
    's/return g\.mergeAssignsUnread\(v\)/return true/' \
    go test -count=1 -run TestGoldenFiles .
control "a closure is not searched for a reuse of its function's parameter" internal/immutable.go \
    's/\|\| slices\.ContainsFunc\(body\.AnonFuncs/|| false \&\& slices.ContainsFunc(body.AnonFuncs/' \
    go test -count=1 -run TestPropertyFixSettles .
control "a store is read past the store that replaces it" internal/fix/merge.go \
    's/if end, stored := first\[b\]; stored \{/if end, stored := first[b]; stored \&\& end < 0 {/' \
    go test -count=1 -run TestPropertyFixSettles .
control "a closure reads no store" internal/fix/merge.go \
    's/return r\.called\[i\]/return false/' \
    go test -count=1 -run TestPropertyFixSettles .
control "two uses of a Phi on exclusive branches conflict" internal/fix/merge.go \
    's/return g\.mergeUsesConflict\(phi, refs\)/return true/' \
    go test -count=1 -run TestPropertyFixSettles .
control "a query before a merge does not conflict with it" internal/fix/merge.go \
    's/return ok \&\& a\.in == a\.out/return false \&\& ok \&\& a.in == a.out/' \
    $fix_test
control "a declared function gets a second directive" internal/fix/merge.go \
    's/g\.tracer\.DeclaresImmutableParam\(p\.Parent\(\)\) \|\| //' \
    go test -count=1 -run TestGoldenFiles .
control --lean "grmodel takes no root for a merged one" proof/GormReuse/Reuse/Wire.lean \
    's/\("merged", p\.phiEdgeVals\.contains v\)/("merged", false)/' \
    $fix_test
control --lean "grmodel names no merged call" proof/GormReuse/Reuse/Wire.lean \
    's/p\.calls\.filter \(p\.phiEdgeVals\.contains ·\.2\.dst\)/p.calls.filter (fun _ => false)/' \
    $fix_test

# The paths of the theorem about the SQL of the fixed program
# (`Prog.fix_same_sql`), through the joins.
control --lean "grmodel says a join is not covered" proof/GormReuse/Reuse/Wire.lean \
    's/\("cover", p\.coverB\)/("cover", false)/' \
    $fix_test
control --lean "grmodel finds every path reads each value once" proof/GormReuse/Reuse/Wire.lean \
    's/paths\.filter p\.readsOnceB/paths.filter fun _ => true/' \
    $fix_test
control --lean "grmodel sees no call read what a Phi makes" proof/GormReuse/Reuse/FixMergeSame.lean \
    's/\| \.phi d _ _ => d == c\.recv/| .phi d _ _ => false/' \
    $fix_test
}

# Count the controls this run takes, so that each line can say how far it is.
counting=true
controls
total=$ran
if [ "$total" -eq 0 ]; then
    echo "no control matches GRM_CONTROLS_FILTER=$filter" >&2
    exit 2
fi
place=0 ran=0 counting=false
controls
while [ ${#running[@]} -gt 0 ]; do
    print_finished
    sleep 0.2
done
wait

echo
echo "== $total controls, in file order"
missed=0
for ((p = 1; p <= place; p++)); do
    [ -f "$work/$p" ] || continue
    while IFS= read -r line; do
        printf '%s  %s\n' "$(colored "${line%% *}")" "${line#* }"
    done <"$work/$p"
    if grep -qv '^caught ' "$work/$p"; then
        missed=$((missed + 1))
    fi
done
if [ "$missed" -ne 0 ]; then
    echo "$missed of $total controls not caught"
    exit 1
fi
echo "all $total controls caught"
