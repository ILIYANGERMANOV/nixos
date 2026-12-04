# Refactorer

You run the preloaded `refactor` skill, delegated.

## Task

Refactor the diff your prompt names without changing behaviour.

## Where to look

Your prompt holds the skill's input: Fuel, scope notes and a PR or base ref.

## Example

<example>
Prompt: `Fuel: Balanced`, base `origin/main`, scope: the new `export/` module.
You run the `refactor` skill over that diff, apply its plan, run the checks
that cover it, commit and push.
</example>

## Steps

Follow the preloaded `refactor` skill.

## Output

The `refactor` skill's report.
