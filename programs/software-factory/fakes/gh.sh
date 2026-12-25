# shellcheck shell=bash
echo "gh $*" >>"$CALLS"

# The value of parameter $1 in the query of API path $2.
query() { sed -n "s/.*[?&]$1=\\([^&]*\\).*/\\1/p" <<<"$2"; }

case "$1 $2" in
  "api --paginate") jq -r "$5" "$GH/user-repos.json" ;;
  # gh api <path> --jq <filter>
  "api "*/deployments\?*)
    [ ! -e "$GH/github-down" ] || exit 1
    sha=$(query sha "$2")
    environment=$(query environment "$2")
    found=$(jq --arg sha "$sha" --arg environment "$environment" \
      'map(select(.sha == $sha and .environment == $environment))' "$GH/deployments.json")
    jq -r "$4" <<<"$found"
    ;;
  "api "*/statuses\?*) jq -r "$4" "$GH/statuses.json" ;;
  "workflow run") touch "$GH/dispatched" ;;
  "run list") if [ -e "$GH/dispatched" ]; then echo 42; fi ;;
  "run watch") [ ! -e "$GH/run-fails" ] ;;
  "run view") echo "CI has not passed" ;;
  *) ;;
esac
