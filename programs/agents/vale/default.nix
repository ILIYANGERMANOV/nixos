# `vale-house`: vale with this folder's house style for agent prose (House and
# the vendored Prompts rules), on PATH beside `ctx`. Only `bin/vale-house` is
# written: plain `vale` stays off PATH, so a repo's own .vale.ini is never
# overridden. `--no-global` keeps ~/.local/share/vale/styles out.
#
# vale exits 1 on an error-level alert and 0 on warnings alone. Trap: a path
# that does not exist is linted as literal text and passes.
#
# `passthru.check` is the style's spec: samples/clean.md fires nothing, each
# styles/<Style>/<Rule>.yml fires <Style>.<Rule> on samples/bad-<Rule>.md (a
# rule without a sample fails), and a file with no extension is linted too.
{ pkgs }:
let
  style = ./.;
  package =
    pkgs.runCommand "vale-house"
      {
        nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
        passthru = { inherit check; };
      }
      ''
        makeBinaryWrapper ${pkgs.vale}/bin/vale "$out/bin/vale-house" \
          --add-flags "--no-global --config ${style}/.vale.ini"
      '';
  check =
    pkgs.runCommand "vale-house-check"
      {
        nativeBuildInputs = [
          package
          pkgs.jq
        ];
      }
      ''
        alerts=$(vale-house --output=JSON ${style}/samples/clean.md | jq '[.[][]] | length')
        [[ $alerts == 0 ]] || { echo "clean.md: $alerts alerts, want 0" >&2; exit 1; }
        for rule in ${style}/styles/*/*.yml; do
          name=$(basename "$rule" .yml)
          check=$(basename "$(dirname "$rule")").$name
          sample=${style}/samples/bad-$name.md
          [[ -f $sample ]] || { echo "$check: no sample $sample" >&2; exit 1; }
          vale-house --no-exit --output=JSON "$sample" \
            | jq -e --arg c "$check" '[.[][] | .Check] | index($c) != null' >/dev/null \
            || { echo "$check does not fire on $sample" >&2; exit 1; }
        done
        # `[*]`, not `[*.md]`: a PR body file may have no extension.
        cp ${style}/samples/bad-EmDash.md body
        status=0
        vale-house body >/dev/null || status=$?
        [[ $status == 1 ]] || { echo "an extensionless file exits $status, want 1" >&2; exit 1; }
        touch "$out"
      '';
in
package
