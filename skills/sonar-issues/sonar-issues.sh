#!/usr/bin/env bash
# Read-only access to SonarQube Web API (issues, rules, hotspots, quality gate).
# Config precedence: $SONAR_ISSUES_CONF > ./.env next to this script (gitignored) > ~/.config/sonar-issues/env
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
if [[ -n "${SONAR_ISSUES_CONF:-}" ]]; then CONF="$SONAR_ISSUES_CONF"
elif [[ -f "$SCRIPT_DIR/.env" ]]; then CONF="$SCRIPT_DIR/.env"
else CONF="$HOME/.config/sonar-issues/env"; fi
[[ -f "$CONF" ]] && source "$CONF"

usage() {
  cat <<'EOF'
Usage:
  sonar-issues.sh projects [filter]                      # list projects (key + name)
  sonar-issues.sh branches [--project KEY]               # branches of a project
  sonar-issues.sh summary  [scope options]               # counts by severity/type/rule/file
  sonar-issues.sh issues   [scope options] [filters]     # open issues, grouped by file
  sonar-issues.sh issues   '<sonar UI url>'              # reuse project/branch/PR/filters of a UI link
  sonar-issues.sh issue    <issue-key>                   # one issue + flows + rule explanation
  sonar-issues.sh rule     <rule-key>                    # rule description (how to fix)
  sonar-issues.sh hotspots [scope options]               # security hotspots to review
  sonar-issues.sh gate     [scope options]               # quality gate status + failing conditions
  sonar-issues.sh version                                # server version (also checks auth)

Scope options:
  --project KEY     default: $SONAR_PROJECT, else current git repo name
  --branch NAME     branch analysis (Developer edition+)
  --pr N            pull request analysis
Filters (issues/summary):
  --severity BLOCKER,CRITICAL,MAJOR,MINOR,INFO
  --impact HIGH,MEDIUM,LOW            (SonarQube 10.2+ impact severities)
  --type BUG,VULNERABILITY,CODE_SMELL
  --rule php:S1192[,..]
  --file PATH                         file path relative to project root (repeatable)
  --new                               only issues in new code period
  --all                               include resolved issues
  --limit N                           (default 100, max 10000)
  --json                              raw issue JSON lines
EOF
  exit 1
}

[[ $# -lt 1 ]] && usage
CMD="$1"; shift

BASE="${SONAR_URL:-}"
[[ -z "$BASE" ]] && { echo "Missing SONAR_URL in $CONF" >&2; exit 2; }
BASE="${BASE%/}"
[[ -z "${SONAR_TOKEN:-}" ]] && { echo "Missing SONAR_TOKEN in $CONF" >&2; exit 2; }

# GET only: this script never changes anything on the server.
api() { # api <path> [curl --data-urlencode args...]
  local path="$1"; shift
  curl -sS -m 60 --fail-with-body -G -u "$SONAR_TOKEN:" "$BASE/api/$path" "$@"
}

REPO=$(basename "$(git rev-parse --show-toplevel 2>/dev/null)" 2>/dev/null || true)
PROJECT="${SONAR_PROJECT:-$REPO}"
BRANCH="" PR="" SEVERITY="" IMPACT="" TYPE="" RULE="" NEW=0 ALL=0 LIMIT=100 RAW=0
FILES=()

parse_url() { # pull filters out of a SonarQube UI link
  local q="${1#*\?}" kv k v
  IFS='&' read -ra kvs <<<"$q"
  for kv in "${kvs[@]}"; do
    k="${kv%%=*}"; v="$(printf '%b' "${kv#*=}" | sed 's/+/ /g;s/%2C/,/gi;s/%3A/:/gi;s/%2F/\//gi')"
    case "$k" in
      id|project) PROJECT="$v" ;;
      branch) BRANCH="$v" ;;
      pullRequest) PR="$v" ;;
      severities) SEVERITY="$v" ;;
      impactSeverities) IMPACT="$v" ;;
      types) TYPE="$v" ;;
      rules) RULE="$v" ;;
      inNewCodePeriod|sinceLeakPeriod) [[ "$v" == true ]] && NEW=1 ;;
      resolved) [[ "$v" == true || "$v" == "" ]] || true ;;
      open) ISSUE_KEY="$v" ;;
    esac
  done
}

parse_opts() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      http*://*) parse_url "$1"; shift ;;
      --project) PROJECT="$2"; shift 2 ;;
      --branch) BRANCH="$2"; shift 2 ;;
      --pr) PR="$2"; shift 2 ;;
      --severity) SEVERITY="$2"; shift 2 ;;
      --impact) IMPACT="$2"; shift 2 ;;
      --type) TYPE="$2"; shift 2 ;;
      --rule) RULE="$2"; shift 2 ;;
      --file) FILES+=("$2"); shift 2 ;;
      --new) NEW=1; shift ;;
      --all) ALL=1; shift ;;
      --limit) LIMIT="$2"; shift 2 ;;
      --json) RAW=1; shift ;;
      *) echo "Unknown option $1" >&2; usage ;;
    esac
  done
  (( LIMIT > 10000 )) && LIMIT=10000 || true
  if [[ -z "$PROJECT" ]]; then echo "No project: pass --project KEY (see: projects)" >&2; exit 2; fi
}

ARGS=()
add() { ARGS+=(--data-urlencode "$1"); }
scope_args() { # branch/PR args shared by most endpoints
  [[ -n "$BRANCH" ]] && add "branch=$BRANCH"
  [[ -n "$PR" ]] && add "pullRequest=$PR"
  true
}

issue_args() {
  local comps="$PROJECT" f
  if [[ -n "${FILES[*]:-}" ]]; then
    comps=""; for f in "${FILES[@]}"; do comps+="${comps:+,}$PROJECT:${f#./}"; done
  fi
  add "components=$comps"   # SonarQube 10.2+ (older servers: componentKeys)
  (( ALL )) || add "resolved=false"
  [[ -n "$SEVERITY" ]] && add "severities=$SEVERITY"
  [[ -n "$IMPACT" ]] && add "impactSeverities=$IMPACT"
  [[ -n "$TYPE" ]] && add "types=$TYPE"
  [[ -n "$RULE" ]] && add "rules=$RULE"
  (( NEW )) && add "inNewCodePeriod=true"
  scope_args
}

strip_html() { sed -e 's/<br[^>]*>/\n/g;s/<\/p>/\n/g;s/<li>/  - /g;s/<[^>]*>//g' \
  -e 's/&lt;/</g;s/&gt;/>/g;s/&quot;/"/g;s/&#39;/'"'"'/g;s/&amp;/\&/g' | cat -s; }

case "$CMD" in
  version)
    echo "server $(api server/version)"
    api authentication/validate | jq -r '"auth valid=\(.valid)"' ;;

  projects)
    api components/search --data-urlencode qualifiers=TRK --data-urlencode ps=500 \
      ${1:+--data-urlencode "q=$1"} | jq -r '.components[] | "\(.key)\t\(.name)"' ;;

  branches)
    parse_opts "$@"
    api project_branches/list --data-urlencode "project=$PROJECT" \
      | jq -r '.branches[] | "\(.name)\t\(if .isMain then "main" else .type end)\tgate=\(.status.qualityGateStatus // "-")\t\(.analysisDate // "")"' ;;

  summary)
    parse_opts "$@"
    issue_args
    api issues/search "${ARGS[@]}" --data-urlencode ps=1 \
      --data-urlencode "facets=severities,types,rules,files" \
      | jq -r '"# project=\("'"$PROJECT"'") total=\(.total // .paging.total)",
          (.facets[] | "\n## \(.property)", (.values[:20][] | select(.count>0) | "\(.count)\t\(.val)"))' ;;

  issues)
    parse_opts "$@"
    issue_args
    ALLJSON="[]"; P=1; PS=$(( LIMIT < 500 ? LIMIT : 500 )); TOTAL=0
    while :; do
      RES=$(api issues/search "${ARGS[@]}" --data-urlencode "ps=$PS" --data-urlencode "p=$P" \
        --data-urlencode "s=FILE_LINE" --data-urlencode "additionalFields=rules")
      TOTAL=$(jq '.total // .paging.total' <<<"$RES")
      ALLJSON=$(jq -c --argjson a "$ALLJSON" '$a + .issues' <<<"$RES")
      N=$(jq length <<<"$ALLJSON")
      (( N >= LIMIT || N >= TOTAL || P * PS >= 10000 )) && break
      P=$((P+1))
    done
    ALLJSON=$(jq -c --argjson n "$LIMIT" '.[:$n]' <<<"$ALLJSON")
    echo "# project=$PROJECT${BRANCH:+ branch=$BRANCH}${PR:+ pr=$PR} total=$TOTAL shown=$(jq length <<<"$ALLJSON")" >&2
    if (( RAW )); then jq -c '.[]' <<<"$ALLJSON"; exit 0; fi
    jq -r '
      group_by(.component)[] |
      "\n== \(.[0].component | sub("^[^:]+:"; ""))",
      (.[] | "  L\(.line // "-")\t\(.severity // "-")/\(.type // "-")\t\(.rule)\t\(.message)  [\(.key)]")
    ' <<<"$ALLJSON" ;;

  issue)
    [[ $# -lt 1 ]] && usage
    KEY="$1"; [[ "$KEY" == http* ]] && { ISSUE_KEY=""; parse_url "$KEY"; KEY="${ISSUE_KEY:-}"; }
    [[ -z "$KEY" ]] && { echo "No issue key (link needs &open=<key>)" >&2; exit 2; }
    RES=$(api issues/search --data-urlencode "issues=$KEY" --data-urlencode "additionalFields=_all")
    jq -r '.issues[0] // error("issue not found") |
      "key:      \(.key)\nfile:     \(.component | sub("^[^:]+:"; "")):\(.line // "-")\nrule:     \(.rule)\nseverity: \(.severity // "-") type=\(.type // "-") impacts=\([.impacts[]? | "\(.softwareQuality):\(.severity)"] | join(","))\nstatus:   \(.issueStatus // .status) effort=\(.effort // "-") created=\(.creationDate)\nmessage:  \(.message)",
      (if (.flows|length)>0 then "flows:", (.flows[] | .locations[] | "  \(.component | sub("^[^:]+:"; "")):\(.textRange.startLine // "-")  \(.msg // "")") else empty end)
    ' <<<"$RES"
    RULE_KEY=$(jq -r '.issues[0].rule' <<<"$RES")
    echo; echo "---- rule $RULE_KEY ----"
    "$0" rule "$RULE_KEY" ;;

  rule)
    [[ $# -lt 1 ]] && usage
    api rules/show --data-urlencode "key=$1" | jq -r '.rule |
      "\(.name)\n",
      ({introduction:0, root_cause:1, assess_the_problem:2, how_to_fix:3, resources:4} as $ord
        | (.descriptionSections // [] | sort_by($ord[.key] // 9)
        | map("### \(.key)\(if .context then " (\(.context.displayName))" else "" end)\n\(.content)")
        | join("\n\n")) as $d
        | if $d != "" then $d else (.htmlDesc // .mdDesc // "") end)' | strip_html ;;

  hotspots)
    parse_opts "$@"
    scope_args
    api hotspots/search --data-urlencode "projectKey=$PROJECT" --data-urlencode "ps=$(( LIMIT < 500 ? LIMIT : 500 ))" \
      --data-urlencode status=TO_REVIEW ${ARGS[@]+"${ARGS[@]}"} \
      | jq -r '"# total=\(.paging.total)",
        (.hotspots[] | "\(.component | sub("^[^:]+:"; "")):\(.line // "-")\t\(.vulnerabilityProbability)\t\(.securityCategory)\t\(.message)  [\(.key)]")' ;;

  gate)
    parse_opts "$@"
    scope_args
    api qualitygates/project_status --data-urlencode "projectKey=$PROJECT" ${ARGS[@]+"${ARGS[@]}"} \
      | jq -r '.projectStatus | "gate: \(.status)",
        (.conditions[]? | "  \(.status)\t\(.metricKey) \(.comparator) \(.errorThreshold) (actual \(.actualValue // "-"))")' ;;

  *) usage ;;
esac
