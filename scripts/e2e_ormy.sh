#!/bin/bash
# Runs the tests of e2e/internal against ormy, a fork of gorm, in place of
# gorm. They check the SQL that the fixes emit, the gorm stub and the table of
# method classes, so they show whether the analyzer may read ormy as gorm.
#
# The files are rewritten as ormy's README says to, in a temporary copy that
# takes its go.mod from e2e/ormy, which pins ormy. Nothing is written to the
# checkout. Arguments go to `go test`.
set -euo pipefail

cd "$(dirname "$0")/.."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# The tests read the stub and the analyzer's source by relative path.
mkdir -p "$work/e2e/ormy"
ln -s "$PWD/testdata" "$PWD/internal" "$work/"
cp e2e/ormy/go.mod e2e/ormy/go.sum "$work/e2e/ormy/"

while IFS= read -r file; do
    to="$work/e2e/ormy/${file#e2e/internal/}"
    mkdir -p "$(dirname "$to")"
    sed -E \
        -e 's#^([[:space:]]*(import )?)"gorm\.io/gorm"#\1gorm "github.com/ormy-go/ormy"#' \
        -e 's#"gorm\.io/gorm(["/])#"github.com/ormy-go/ormy\1#' \
        -e 's#"gorm\.io/driver/#"github.com/ormy-go/#' \
        -e 's#"github\.com/mpyw/gormreuse/e2e/internal/#"github.com/mpyw/gormreuse/e2e/ormy/#' \
        "$file" > "$to"
done < <(find e2e/internal -name '*.go')

if grep -rnE '"gorm\.io/[a-z]+(/[a-z]+)*"' "$work/e2e"; then
    echo "ERROR: $0 does not move these imports to ormy" >&2
    exit 1
fi

cd "$work/e2e/ormy"
go test "$@" ./...
