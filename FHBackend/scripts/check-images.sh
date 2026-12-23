#!/bin/sh
set -eu
umask 077
if [ "$#" -ne 2 ]; then
    echo "Usage: $0 <builder-tag> <runtime-tag>" >&2
    exit 2
fi
scanner=${TRIVY:-trivy}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' INT TERM HUP
export TRIVY_DISABLE_TELEMETRY=true TRIVY_SKIP_VERSION_CHECK=true

"$scanner" image --download-db-only --no-progress --scanners vuln --timeout 5m
metadata=$("$scanner" version --format json)
printf '%s\n' "$metadata" | jq -er '
    if .VulnerabilityDB.UpdatedAt then "Trivy \(.Version) · DB updated: \(.VulnerabilityDB.UpdatedAt)"
    else error("Missing Trivy database timestamp") end'

scan_local_image() {
    stage=$1
    image_id=$(docker image inspect --format '{{.Id}}' "$2")
    platform=$(docker image inspect --format '{{.Os}}/{{.Architecture}}' "$image_id")
    printf '\n%s · %s · %s · %s\n' "$stage" "$2" "$platform" "$image_id"
    "$scanner" image --image-src docker --offline-scan --skip-db-update --skip-java-db-update \
        --no-progress --scanners vuln --ignorefile /dev/null --timeout 10m \
        --format json --output "$work/$stage.json" "$image_id"
    jq -er '
        if (.Results | length) == 0 then error("No package inventories in image") else . end
        | [.Results[].Vulnerabilities[]?] | unique_by(.VulnerabilityID) | group_by(.Severity)
        | if length == 0 then "No vulnerabilities found."
          else .[] | "\(.[0].Severity): \(length) distinct advisories" end
    ' "$work/$stage.json"
    jq -r '
        [.Results[].Vulnerabilities[]?]
        | unique_by(.VulnerabilityID, .PkgName, .InstalledVersion)[]
        | [.VulnerabilityID, .Severity, .PkgName, .InstalledVersion, (.FixedVersion // "no fix listed")] | @tsv
    ' "$work/$stage.json"
}

scan_local_image builder "$1"
scan_local_image runtime "$2"
jq -e '
    if any(.Results[].Vulnerabilities[]?; .Severity == "CRITICAL") then error("Critical builder advisories")
    else true end
' "$work/builder.json" >/dev/null
jq -e '
    [.Results[] | select(.Type == "gobinary") | .Target | split("/") | last] as $binaries
    | (["admin","api","migrate","outbox","probe","scheduler","worker"] - $binaries) as $missing
    | if ($missing | length) > 0 then error("Unscanned Go binaries: \($missing)")
      elif any(.Results[].Vulnerabilities[]?; .Severity == "CRITICAL") then error("Critical runtime advisories")
      else true end
' "$work/runtime.json" >/dev/null
