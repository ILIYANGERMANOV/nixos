# shellcheck shell=bash
# relocate <tree> <out> <dir> <pattern>: copies <tree> to <out> with every
# link resolved, and points the ~/.claude paths its text names at ~/<dir>.
# <pattern>, a grep -E pattern, finds any ~/.claude path left
# (programs/agents' homePathPattern).
#
# The rendered skills, roles and instructions name ~/.claude by hand, but
# claude-kategory runs Claude Code in ~/<dir>. The sources stay as they are;
# only this copy says where its files really are. A form of the path the
# rewrite does not know fails the build, so no file can send an agent to the
# user's own ~/.claude.
set -euo pipefail
tree=$1 out=$2 dir=$3 pattern=$4

cp -rL "$tree" "$out"
chmod -R u+w "$out"

# GNU sed leaves a file without a match byte for byte, binary or not.
find "$out" -type f -exec sed -i \
  -e "s|~/\.claude/|~/$dir/|g" \
  -e "s|\\\$HOME/\.claude/|\$HOME/$dir/|g" \
  -e "s|Path\.home() / \"\.claude\"|Path.home() / \"$dir\"|g" \
  {} +

# grep exits 1 on no match and 2 on an error, which must not pass as "no
# leftover".
status=0
grep -rnIE "$pattern" "$out" >&2 || status=$?
case $status in
  1) ;;
  0)
    echo "relocate: the paths above still name ~/.claude" >&2
    exit 1
    ;;
  *)
    echo "relocate: could not search $out" >&2
    exit "$status"
    ;;
esac
