#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
scanner=${GOVULNCHECK:-govulncheck}
command -v "$scanner" >/dev/null || { echo 'Install govulncheck v1.11.0 first.' >&2; exit 1; }

expected=$(awk '$1 == "go" {print "go" $2}' go.mod)
actual=$(go env GOVERSION)
[ "$actual" = "$expected" ] || { echo "Expected $expected, found $actual" >&2; exit 1; }
failed=0
check_go_target() {
    printf '\n%s · %s · CGO_ENABLED=%s\n' "$GOOS/$GOARCH" "$1" "$CGO_ENABLED"
    if ! result=$("$scanner" -mode source -scan symbol -show version "$1"); then
        failed=1
    fi
    printf '%s\n' "$result"
    if ! printf '%s\n' "$result" | grep -Eq '^DB updated: [0-9]{4}-[0-9]{2}-[0-9]{2} '; then
        echo 'Missing Go vulnerability database timestamp.' >&2
        failed=1
    fi
}

GOOS=$(go env GOHOSTOS)
GOARCH=$(go env GOHOSTARCH)
CGO_ENABLED=$(go env CGO_ENABLED)
export GOOS GOARCH CGO_ENABLED
check_go_target ./...
GOOS=linux
CGO_ENABLED=0
for GOARCH in amd64 arm64; do
    check_go_target ./cmd/...
done
exit "$failed"
