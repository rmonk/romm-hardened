#!/usr/bin/env bash
# Say why a build failed: writes GitHub error annotations (shown at the top of the run page)
# and a job summary. Run by build.yml when any earlier step failed.
#
# Reads reports/gate.json, reports/gate.log, reports/smoke.log and reports/prepare.log, and the
# step outcomes from PREPARE, BUILD, SCAN, GATE and SMOKE (success/failure/skipped).
set -euo pipefail

reports="${1:-reports}"
summary="${GITHUB_STEP_SUMMARY:-/dev/stdout}"

annotate() {  # annotate <title> <message>   (escaped as GitHub workflow commands require)
  local m="$2"
  m="${m//'%'/%25}"; m="${m//$'\r'/%0D}"; m="${m//$'\n'/%0A}"
  echo "::error title=$1::$m"
}
log_tail() {  # log_tail <file>: last lines as a code block in the summary
  [ -s "$1" ] || return 0
  { echo; echo '```'; tail -n 40 "$1" | cut -c1-500; echo '```'; } >> "$summary"
}
explain() {  # explain <title> <message> [log file]
  annotate "$1" "$2"
  { echo "## $1"; echo; echo "$2"; } >> "$summary"
  [ -z "${3:-}" ] || log_tail "$3"
}

if [ "${PREPARE:-}" = failure ]; then
  explain "Prepare failed" "$(tail -n 3 "$reports/prepare.log" 2>/dev/null || echo 'See the step log.')" "$reports/prepare.log"
elif [ "${BUILD:-}" = failure ]; then
  explain "Image build failed" "A command in overlay/Dockerfile failed (an upstream anchor check, a package upgrade, a compile step, ...). The build step's log and annotation name it."
elif [ "${SCAN:-}" = failure ]; then
  explain "Trivy scan failed" "The Trivy report step itself failed; this is not a vulnerability finding. See the step log."
elif [ "${GATE:-}" = failure ]; then
  # Every fixable CRITICAL/HIGH that the ignore file does not accept.
  findings="$(jq -c '[.Results[]? | .Target as $t | .Vulnerabilities[]?
      | {id: .VulnerabilityID, sev: .Severity, pkg: .PkgName, have: .InstalledVersion,
         fix: .FixedVersion, title: (.Title // "" | gsub("[\r\n|]"; " ")), url: (.PrimaryURL // "")}]
      | unique | sort_by(.sev, .id)' "$reports/gate.json" 2>/dev/null || echo '[]')"
  count="$(jq 'length' <<<"${findings:-[]}")"
  if [ "${count:-0}" -eq 0 ]; then
    explain "Trivy gate did not run properly" "Trivy failed without reporting a finding (vulnerability DB download, ignore file, ...)." "$reports/gate.log"
  else
    annotate "Trivy gate: $count fixable CRITICAL/HIGH" \
      "$(jq -r '.[:20][] | "\(.sev) \(.id): \(.pkg) \(.have), fixed in \(.fix). \(.title)"' <<<"$findings")"
    {
      echo "## Trivy gate: $count fixable CRITICAL/HIGH"
      echo
      echo "| Severity | CVE | Package | Installed | Fixed in | Title |"
      echo "|---|---|---|---|---|---|"
      jq -r '.[] | "| \(.sev) | [\(.id)](\(.url)) | \(.pkg) | \(.have) | \(.fix) | \(.title) |"' <<<"$findings"
      echo
      echo "Fix: raise the package in the overlay, or accept it in the Trivy ignore file with a reason."
    } >> "$summary"
  fi
elif [ "${SMOKE:-}" = failure ]; then
  why="$(grep -E '^smoke: FAIL' "$reports/smoke.log" 2>/dev/null | head -n 5 || true)"
  explain "Smoke test failed" "${why:-The smoke test stopped without a FAIL line.}" "$reports/smoke.log"
else
  explain "Build failed" "A step outside prepare/build/scan/gate/smoke failed (GHCR login, push, manifest check or ping). See the failed step's log."
fi
