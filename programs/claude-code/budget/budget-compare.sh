# shellcheck shell=bash
# The full table goes to stdout, each failure also to stderr: a failed build's
# log keeps only its tail, which the 30-row table could push the OVER rows out of.
sizes="$1" ceilings="$2" status=0

# About 4 bytes per token for English across modern tokenizers, rounded up:
# the kernel's bytesPerToken (programs/agents/kernel/src/State/Cli/Packet.hs).
tokens() {
  echo $((($1 + 3) / 4))
}

printf '%-20s %-16s %8s %8s\n' metric subject tokens ceiling
while read -r key subject bytes; do
  size=$(tokens "$bytes")
  ceiling=$(jq -r --arg key "$key" '.[$key] // "none"' "$ceilings")
  verdict=""
  if [ "$ceiling" = none ] || [ "$size" -gt "$ceiling" ]; then
    verdict=" OVER"
    status=1
    echo "OVER $key $subject $size > $ceiling" >&2
  fi
  printf '%-20s %-16s %8d %8s%s\n' "$key" "$subject" "$size" "$ceiling" "$verdict"
done <"$sizes"
for key in $(jq -r 'keys | .[]' "$ceilings"); do
  if ! grep -q "^$key " "$sizes"; then
    echo "$key: a ceiling nothing measures" >&2
    status=1
  fi
done
exit "$status"
