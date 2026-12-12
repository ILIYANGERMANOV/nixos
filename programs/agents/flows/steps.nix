# The step table of #351's flows (#360 "Step table schema"): plain data, one
# row per step of the kernel's `State.Category.Step`. A step's types and
# outcomes are the kernel's alone: a row holds only what the kernel lacks.
# The runner is a sum, checked by flows/default.nix:
#   { runner = "inline"; task; }        the lead runs the step itself
#   { runner = "<role>"; lead; task; }  a subagent of that role runs it
# `task` is what the runner executes: `state next` prints it, after `lead`,
# the lead's part, for a subagent's step; `state brief` prints it alone, as a
# worker's start context holds it.
#
# The profile (#351 section 8) every role's record is derived from
# (lib/derive.nix): `tools` the step uses, as role capabilities (`delegate`
# comes from a `spawn:` op); `skills` its runner preloads; `prose` the
# instruction fragments it reads, by name (programs/agents/default.nix);
# `ops` what it may call: `ask`, `await`, `notify`, `spawn:<role>`. `flows`
# names the flows the step is in, `engineer`, `10x`, `architect` or `review`. A role leads
# the flow named after it, the review-lead the `review` flow (the kernel's `State.Role`, and
# flows/default.nix's `leads`), so the `engineer` flow's inline rows are the engineer role's.
# `offFlow` is a `role`'s work outside the flows: the
# kernel never sees it, and only the derivation reads it.
let
  # The engineering instructions, the Fuel rules, the run rules the lead
  # reads at every step it decides to run or skip, and the lead's run-log rules.
  leadProse = engProse ++ [
    "topics/fuel-lead.md"
    "topics/state-lead.md"
  ];

  # The engineering instructions, the Fuel rules without the run rules and the
  # glossary: a role that varies by Fuel but runs no flow.
  engProse = [
    "topics/engineering.md"
    "topics/fuel.md"
    "topics/glossary.md"
  ];

  # A role that reads and reports, changing nothing: the large-fixes
  # re-review's `reviewer`, a review-lead's lanes and requirement groups, the
  # skill dry run, the QA evidence check and the 10x audit.
  inspect = {
    role = "reviewer";
    tools = [
      "read"
      "shell"
    ];
    skills = [ ];
    prose = engProse;
    ops = [ ];
  };

  # The roles a review-lead's reviewers run as, `<lane>-reviewer` for a
  # locked lane and `requirement-reviewer` for a requirement group (`roleOf`
  # in State/Run/Work/Reviewer.hs). The review-lead spawns the one each SPAWN
  # line names. Read from the `roles/*-reviewer` folders, so each is named
  # once.
  reviewerRoles = builtins.filter (name: builtins.match ".+-reviewer" name != null) (
    builtins.attrNames (builtins.readDir ../roles)
  );

  # A review role's prose: the bar every review role judges at, the shared
  # review texts it reads, and the engineering instructions.
  reviewProse = texts: [ "shared/bar.md" ] ++ texts ++ engProse;

  # A reviewer's shared text is the one its lane holds with the review-lead
  # or a requirement group.
  reviewerProse =
    role:
    reviewProse (
      {
        blockers-reviewer = [ "shared/blockers.md" ];
        data-model-reviewer = [ "shared/data-model.md" ];
        regressions-reviewer = [ "shared/regressions.md" ];
        requirement-reviewer = [ "shared/regressions.md" ];
      }
      .${role} or [ ]
    );

  # The review-lead's own sweeps and judging read Blockers and Data model.
  reviewLeadProse = reviewProse [
    "shared/blockers.md"
    "shared/data-model.md"
  ];

  # A research role's prose: researching.md, the rules every role that finds
  # facts follows, on top of the engineering instructions.
  researchProse = [ "shared/researching.md" ] ++ engProse;

  # What a research step's prompt holds, `notes` the earlier notes it names.
  researchPrompt =
    notes:
    "Your prompt holds `Fuel: <level>`; the topic; `notes`, a unique directory under `/tmp`; `roots`, absolute worktree or clone paths and URLs, code as `<path> at origin/main <sha>` with the area's rule files; `questions`, each with the decision it feeds; and `known`, the facts already settled and ${notes}.";

  # A research loop's interview, gather's or derisk's: `what` opens it, and
  # `loop` and `step` name its events, as `State.Flow.Block.researchLoop` makes them.
  researchInterview =
    {
      loop,
      step,
      what,
    }:
    "${what} as the `grilling` skill says - read its SKILL.md first; one question at a time, each through `state ask`; once this round's are answered, `state record ${step}.asked` takes you back to the ${loop}. There `state record ${loop}.research` spawns a researcher for any fact an answer opens, and `state record ${loop}.enough`, when nothing is open, waits for every researcher a hook recorded: pipe the hand-back of one you recorded by hand into `state handback researcher` first. At either Fuel budget's end, asked whether to go on: yes is `state record extend <why>`, no is `state record ${loop}.enough`.";

  # The kernel picks the spawn mode per interface (`Advice.inBackground`): a
  # subagent's run spawns in the foreground. A lead's text defers to it.
  spawnMode = "in the background or not as its SPAWN line says";

  # A code-writing role's prose: building.md points at the engineering
  # instructions, so the two travel together, and the glossary of its brief.
  buildingProse = [
    "shared/building.md"
    "topics/engineering.md"
    "topics/glossary.md"
  ];

  # What every refine pass holds to, and where it writes its findings: the
  # pass name gives the file, so the lead finds each pass's table.
  refineRules =
    pass:
    "You report findings and never edit the plan: the lead decides each row. Keep the plan's goals and intent: a change still meets every goal and every decision the user made, and the settled Decisions of a design issue or a parent's brief stand as written. Write the table to `<notes>/refine-${pass}.md`, `<notes>` the directory your prompt names.";

  # The findings every refine pass hands back, one table the lead applies to
  # the plan. GFM splits a row on a bare pipe, hence the escape.
  findingFormat = "Hand back one table, `| Concern | Finding | Change | Source | Confidence |`: Source a `path:line`, or a standard's id, section and URL; Confidence high when read in the source, medium from a partial or secondary source, low when inferred. Escape a pipe inside a cell as `\\|`. No row: say \"nothing to change, because ...\".";

  # The 10x's steps around its engineers' fan-out.
  fanSteps = {
    breakdown = {
      runner = "inline";
      task = "Break the confirmed plan into tasks: add each with `state task add`.";
      tools = [
        "read"
        "edit"
        "shell"
      ];
      skills = [ "10x-engineer" ];
      prose = leadProse;
      ops = [ ];
      flows = [ "10x" ];
    };
    merge = {
      runner = "inline";
      task = "Merge: the review queue, the merge loop and the final audit, or a next round, as the 10x skill's Merge says. An epic child merges once reviewed and green, with no approval wait; a PR to main waits for the user's approval.";
      tools = [ "shell" ];
      skills = [ "10x-engineer" ];
      prose = [ ];
      ops = [
        "await"
        "notify"
      ];
      flows = [ "10x" ];
    };
  };

  # The architect's talk actions, each back to its discussion's pick: run by
  # the lead, but for the review-lead it spawns. The skill holds the prose.
  architectSteps =
    let
      architectStep =
        step:
        {
          runner = "inline";
          skills = [ "architect" ];
          prose = leadProse;
          ops = [ ];
          flows = [ "architect" ];
        }
        // step;
    in
    {
      discuss = architectStep {
        task = "Discuss: this round's design questions one at a time, each through `state ask` and answered before the next, never two at once. First send the Explain message: the context, and pseudo-code or a diagram; then the question as text, your recommendation first, in the same turn, for each question. Once the round's last question is answered, run `state record discuss.asked`, back to the discussion's pick. There `research` spawns a researcher for any fact an answer opens, and `enough`, when nothing is open, waits for every researcher a hook recorded: pipe the hand-back of one you recorded by hand into `state handback researcher` first. At any Fuel budget's end, asked whether to go on: yes is `extend <why>`, no is `enough`.";
        tools = [
          "read"
          "web"
        ];
        ops = [ "ask" ];
      };
      explain = architectStep {
        task = "Explain: answer at the level the question needs, as the skill says, and note each finding with `state note --topic <topic> --label <level> --tier core|useful|archive '<finding>'`. Then run `state record explain.done`.";
        tools = [
          "read"
          "shell"
          "web"
        ];
      };
      ticket = architectStep {
        task = "Issue: write the design so far into the issue the request named, or a new one, as the skill says. Then run `state record ticket.written <url>`.";
        tools = [ "shell" ];
      };
      doc = architectStep {
        task = "Doc: write or edit a markdown file where the user asks, in the repo or the notes directory, as the skill says. Commit only when the user asks. Then run `state record doc.written <path>`.";
        tools = [
          "read"
          "edit"
          "shell"
        ];
      };
      brief = architectStep {
        task = "Brief: write the prompt for an engineer or a 10x to `<notes>/prompt-<topic>.md`, `<topic>` a short name for what it builds, as the skill's Prompt says. Then run its `written` option with the file's path: the prompt is printed for the user, or handed to the child engineer spawned on it.";
        tools = [
          "read"
          "edit"
        ];
      };
      review_code = {
        runner = "review-lead";
        lead = "Review: spawn a review-lead on the code the talk names, ${spawnMode}; the hooks record its spawn and hand-back. Relay its findings into the talk as it hands back. Its task:";
        task = "Review the code, branch or PR your prompt names without a run, as your role's Steps say, and hand back the report your role's Output names.";
        tools = [
          "read"
          "shell"
        ];
        skills = [ ];
        prose = reviewLeadProse;
        ops = [ "spawn:reviewer" ];
        flows = [ "architect" ];
      };
    };

  # The review flow's steps, each run by the review-lead that leads it, with
  # the prose of its steps in the engineer's flow: a split role's prose is
  # the same on every step.
  reviewSteps =
    let
      reviewStep =
        step:
        {
          runner = "inline";
          tools = [
            "read"
            "shell"
          ];
          skills = [ ];
          prose = reviewLeadProse;
          ops = [ ];
          flows = [ "review" ];
        }
        // step;
    in
    {
      # Taken by `state next` itself, which logs every source the shell reads.
      gather = reviewStep {
        task = "Review: `state next` reads the PR, the diff and the repo's rules, logs each as a source and records `gather.done` itself. Once it has passed gather, before the first researcher, write the diff, the intent and the mutation data as your role's gather says.";
      };
      review_plan = reviewStep {
        task = "Review: plan the review as your role's review_plan says. Add each requirement with `state requirement add --source <plan|pr_body|linked_issue> \"<text>\"`, by where it comes from, `plan` for one in your prompt (under `--parent`, none: the parent's are the run's). Then run `state requirements > <requirements>`: the requirement reviewers read that file. For a large diff, split it into shards by context with `state shard add`, as `state next` shows it (`state shard drop <id>` to redo one): every file in some shard, every assigned path covering a file (Partition), at most your Files per shard each, and two or more shards hold shard `seams`. Name with `--port` each path whose code a shard moves or rewrites. Leave out files no reviewer needs with `state shard defer <path> --why \"<why>\"`: they still count as unread. Bug lanes review each shard but a `--tests` one, house-rules and tests two adjacent ones, requirement groups `seams` alone, within your Reviewers per plan cap. Run `state record review_plan.done <docs-only|code|sensitive> <R<number>,...>` with the facts that hold (`--changes-model`, `--changes-tests`, `--sweep-hit`, `--trivial`), one `R<number>,...` argument per group and none for no group. The kernel seeds the locked reviewers from the tier and facts, house-rules always: never drop one.";
      };
      # Forked: each reviewer runs it while the run awaits the group of reviewers.
      review_group = reviewStep {
        runner = "reviewer";
        prose = reviewerProse "reviewer";
        lead = "Review: spawn the role each SPAWN line names, as its line says, all in one message, its prompt as your role's review_group says. The await moves on by itself once each handed back. Each reviewer's task:";
        task = "Review the diff for the lane or requirement group your prompt names, as your role and prompt say, and hand back as the bar's Return says: `READY`, then the Coverage, Findings and Requirements block.";
      };
      triage = reviewStep {
        task = "Review: triage the reviewers' findings and settle each requirement as your role's triage says. Then run `state record triage.done` with: one `--decide` for each finding the run logged, by the id `state next` lists, a reviewer's or an earlier review's on the PR; and one `--verdict` for each live requirement. The kept findings are the rows. A decision is `kept:<severity>:<category>` or `dropped:<reason>`: a wrong one is refused with every form. A dispute's why goes in `dropped:disputed:<why>`; `--note <finding-id>=<why>` adds an optional note to any discard. Only an earlier round's finding is dropped as fixed or refuted. Settle each reviewer's concern `state next` lists first: `state concern raise` its findings, or drop it with `--decide <concern-id>=dropped:<reason>`. A refusal names each logged finding and concern still undecided.";
      };
      handback = reviewStep {
        task = "Review: run `state record handback.done --assessment \"<text>\"` with the one line your role's handback says: the kernel renders the report and derives the verdict from your triage. Then run `state next` once more and hand back as it says, naming your run under `--parent`.";
      };
    };
in
{
  steps = {
    research = {
      runner = "researcher";
      lead = "Gather: spawn a researcher per open fact group, ${spawnMode}, merging groups to fit your Researchers Fuel row and spawning none when no decision depends on the answer; the hooks record each spawn and hand-back. Each researcher's task:";
      task = "Research the open fact group your prompt names, as your role says. ${researchPrompt "earlier notes paths"}";
      tools = [
        "read"
        "shell"
        "web"
      ];
      skills = [ ];
      prose = researchProse;
      ops = [ ];
      flows = [
        "engineer"
        "10x"
        "architect"
        "review"
      ];
    };
    interview = {
      runner = "inline";
      task = researchInterview {
        loop = "gather";
        step = "interview";
        what = "Gather: interview";
      };
      # The task reads grilling's SKILL.md (agent.md says where skills live),
      # so grilling must stay installed in every profile the engineer runs in.
      tools = [ "read" ];
      skills = [ "engineer" ];
      prose = leadProse;
      ops = [ "ask" ];
      flows = [
        "engineer"
        "10x"
      ];
    };
    derisk_research = {
      runner = "researcher";
      lead = "Derisk: spawn one skeptic first, ${spawnMode}, naming the notes so far; then a researcher per fact group it opens, merging groups to fit your Derisk researchers Fuel row and spawning none when no decision depends on the answer; the hooks record each spawn and hand-back. Each one's task:";
      task = "Derisk the work before it is decided, as your role says: a skeptic runs a pre-mortem on the notes, a researcher answers the fact group your prompt names. ${researchPrompt "the notes paths so far"}";
      tools = [
        "read"
        "shell"
        "web"
      ];
      skills = [ ];
      prose = researchProse;
      ops = [ ];
      flows = [
        "engineer"
        "10x"
        "architect"
        "review"
      ];
    };
    derisk_interview = {
      runner = "inline";
      task = researchInterview {
        loop = "derisk";
        step = "derisk_interview";
        what = "Derisk: ask the user what earlier questions skipped - the product, the approach, missing information - and turn each unknown that costs a lot to find out into a question; note each fact no one can settle now as a known unknown for the plan. Interview";
      };
      tools = [ "read" ];
      skills = [ "engineer" ];
      prose = leadProse;
      ops = [ "ask" ];
      flows = [
        "engineer"
        "10x"
        "architect"
      ];
    };
    notes = {
      runner = "inline";
      task = "Notes: merge every researcher's hand-back into your notes, each fact once, then run its `done` option.";
      tools = [ "read" ];
      skills = [ ];
      prose = leadProse;
      ops = [ ];
      # The review flow runs this step too, but leaves it out here: the kernel
      # finds a row by step name alone, and `flows` only feeds lib/derive.nix.
      # Listed, its leadProse would differ from the review rows' prose, and
      # derive refuses a split role whose steps' prose differs. The
      # review-lead already holds the `read` this row needs.
      flows = [
        "engineer"
        "10x"
        "architect"
      ];
    };
    plan = {
      runner = "inline";
      task = "Propose: write the plan in the notes directory, as the skill's Propose block says.";
      tools = [
        "read"
        "edit"
      ];
      skills = [ "engineer" ];
      prose = leadProse;
      ops = [ ];
      flows = [
        "engineer"
        "10x"
        "architect"
      ];
    };
    simplify_plan = {
      runner = "simplify-plan";
      lead = "Propose: one agent as the SPAWN line says, naming the plan, the research notes paths and the notes directory. An adjust that changed the approach reruns every refine pass; any other adjust reruns none: record each pass's `.done` on the earlier findings.";
      task = "Review the plan your prompt names for where it could be simpler, as your role says. ${refineRules "simplify"} ${findingFormat}";
      tools = [
        "read"
        "shell"
        "web"
      ];
      skills = [ ];
      prose = researchProse;
      ops = [ ];
      flows = [
        "engineer"
        "10x"
        "architect"
      ];
    };
    generalize_plan = {
      runner = "generalizer";
      lead = "Propose: one agent as the SPAWN line says, naming the plan, the research notes paths and the notes directory.";
      task = "Review the plan your prompt names for special cases one clean concept could cover, as your role says. ${refineRules "generalize"} ${findingFormat}";
      tools = [
        "read"
        "shell"
        "web"
      ];
      skills = [ ];
      prose = researchProse;
      ops = [ ];
      flows = [
        "engineer"
        "10x"
        "architect"
      ];
    };
    standards_plan = {
      runner = "standards-plan";
      lead = "Propose: one agent as the SPAWN line says, naming the plan, the research notes paths and the notes directory.";
      task = "Review the plan your prompt names against the standards that apply to it, as your role says. ${refineRules "standards"} ${findingFormat}";
      tools = [
        "read"
        "shell"
        "web"
      ];
      skills = [ ];
      prose = researchProse;
      ops = [ ];
      flows = [
        "engineer"
        "10x"
        "architect"
      ];
    };
    align_plan = {
      runner = "align-plan";
      lead = "Propose: one agent as the SPAWN line says, naming the plan and the notes directory.";
      task = "Check the plan your prompt names against the engineering instructions in your context, as your role says. ${refineRules "align"} ${findingFormat}";
      tools = [
        "read"
        "shell"
      ];
      skills = [ ];
      prose = engProse;
      ops = [ ];
      flows = [
        "engineer"
        "10x"
        "architect"
      ];
    };
    present = {
      runner = "inline";
      task = "Propose: compose the full plan message as `engineer/references/present.md` says, in `<notes>/present.md`. Back from the user's questions at `confirm`, write `<notes>/answers.md` instead: each question answered in a line or two, then only the plan lines that changed, or \"no change\". Never re-send the whole plan. Ask nothing: `confirm` asks.";
      tools = [ "read" ];
      skills = [ "engineer" ];
      prose = leadProse;
      ops = [ ];
      flows = [
        "engineer"
        "10x"
        "architect"
      ];
    };
    confirm = {
      runner = "inline";
      task = "Propose: one message, `<notes>/present.md` (back from questions: `<notes>/answers.md`), then one Confirm question as its final text with exactly three options: \"Yes, build it (Recommended)\" (10x: \"Yes, start (Recommended)\"; architect: \"Yes, adopt it (Recommended)\"), \"No, adjust\", \"Ask questions first\". Record the answer: yes `state record confirm.confirmed`; adjust `state record confirm.adjusted`; questions `state record confirm.questions`, with the user's questions kept for `present`; if they did not say, ask them first. At the Questions cap, \"Ask questions first\" is the user's yes to go on: run `state record extend <why>` first, then `state record confirm.questions`. Confirm already answered (after extend): record its answer, ask nothing.";
      tools = [ ];
      skills = [ "engineer" ];
      prose = leadProse;
      ops = [ "ask" ];
      flows = [
        "engineer"
        "10x"
        "architect"
      ];
    };
    adjust = {
      runner = "inline";
      task = "Propose: record what the user wants changed, in their words. The quoted heredoc keeps the shell from expanding them:\n```\nstate record adjust.done \"$(cat <<'EOF'\n<the user's correction, in one line>\nEOF\n)\"\n```\nIf they did not say, ask them first. The next research round and plan are for that correction only.";
      tools = [ ];
      skills = [ "engineer" ];
      prose = leadProse;
      ops = [ "ask" ];
      flows = [
        "engineer"
        "10x"
        "architect"
      ];
    };
    adopt = {
      runner = "inline";
      task = "Finalize: the design is confirmed and becomes the talk's design. Run its `done` option; `deliver` comes next, as the skill's Finalize says.";
      tools = [ ];
      skills = [ ];
      prose = leadProse;
      ops = [ ];
      flows = [ "architect" ];
    };
    draft = {
      runner = "inline";
      task = "Build: branch from origin/<base>, or keep the worktree's task branch; an empty commit `Draft: <task> (plan only)`, push, and the draft PR against <base> (`gh pr create --draft --base <base>`) with the plan as its body.";
      tools = [ "shell" ];
      skills = [ "engineer" ];
      prose = leadProse;
      ops = [ ];
      flows = [ "engineer" ];
    };
    slice = {
      runner = "inline";
      task = "Build: add the plan's `## Slices` as they stand, one `state slice add <id> [--after <id>,..] \"<brief>\"` each.";
      tools = [ "shell" ];
      skills = [ "engineer" ];
      prose = leadProse;
      ops = [ ];
      flows = [ "engineer" ];
    };
    # Forked: each slice's implementer runs it while the run awaits the group of implementers.
    implement_slice = {
      runner = "implementer";
      lead = "Build: one implementer per ready slice, each on its own branch and worktree off the PR branch. Record each worktree's absolute path before its spawn: `state slice worktree <id> <path>`. Its prompt names the slice on a `Slice: <id>` line, runs `state brief implementer --slice <id>` and pastes its output, which then holds its `Worktree:` line. Merge each done slice into the PR branch and push it, then `state slice merged <id> <sha>`. Each implementer's task:";
      task = "Build the slice your prompt names, as the plan says.";
      tools = [
        "read"
        "edit"
        "shell"
      ];
      skills = [ ];
      prose = buildingProse;
      ops = [ ];
      flows = [ "engineer" ];
    };
    # A pure join: the run passes it at once, once every live slice is settled.
    implement = {
      runner = "inline";
      task = "Build: the slices' diffs are merged into the PR branch; nothing to record.";
      tools = [ ];
      skills = [ "engineer" ];
      prose = leadProse;
      ops = [ ];
      flows = [ "engineer" ];
    };
    refactor = {
      runner = "refactorer";
      lead = "Build: one refactorer.";
      task = "Refactor the branch's diff; hand back each bigger proposal as a Scope question.";
      tools = [
        "read"
        "edit"
        "shell"
      ];
      skills = [ ];
      prose = buildingProse ++ [ "topics/fuel.md" ];
      ops = [ ];
      flows = [ "engineer" ];
    };
    judged = {
      runner = "inline";
      task = "Review: the child review run's findings are joined; nothing to record.";
      tools = [ ];
      skills = [ "engineer" ];
      prose = leadProse;
      ops = [ ];
      flows = [ "engineer" ];
    };
    pick = {
      runner = "inline";
      task = "Review: `final` goes on to describe, where the pr-describer gets the picked rows; `loop` sends them to fixers, then a re-review, and spends one Re-review. Before `loop`, add its fix slices as `references/review.md`'s Fix slices says, `state slice add <id> [--row <label>]... [--unmet R<number>]... \"<brief>\"`, one flag per problem, such as `--row 1.tests.1 --row 1.tests.2 --unmet R4`: each picked finding and Not met requirement in exactly one, and one slice for 2 or fewer. Its brief holds each finding's `path:line`, problem and fix, and each Not met requirement's text. Right after the child review, record either with no `--row` or `--verdict`, or a `--row` subset: the pick is the child's judgement, its rows and verdicts, and a clean one, no rows and no Not met (or no Re-review left), is `final`. After a re-review, pick the rows to fix and judge each requirement, as `references/review.md` says. An Unverified requirement is a verdict (`--verdict R<number>=unverified`), never a row: with no surviving Blocker or Major and no Not met, `final` with no `--row`.";
      tools = [ "read" ];
      skills = [ "engineer" ];
      prose = leadProse;
      ops = [ "ask" ];
      flows = [ "engineer" ];
    };
    # Forked: each fix slice's fixer runs it while the run awaits the group of fixers.
    fix_slice = {
      runner = "fixer";
      lead = "Review: one fixer per ready fix slice, each on its own branch and worktree off the PR branch. Record each worktree's absolute path before its spawn: `state slice worktree <id> <path>`. Its prompt names the slice on a `Slice: <id>` line, runs `state brief fixer --slice <id>` and pastes its output, never an id line alone. Merge each done slice into the PR branch and push it, then `state slice merged <id> <sha>`, the PR branch head's full sha after the merge. Each fixer's task:";
      task = "Fix the picked rows your prompt names.";
      tools = [
        "read"
        "edit"
        "shell"
      ];
      skills = [ ];
      prose = buildingProse;
      ops = [ ];
      flows = [ "engineer" ];
    };
    fix = {
      runner = "inline";
      task = "Review: every fix slice is merged into the PR branch and pushed; record its head, the full sha, with `state record fix.done <sha>`.";
      tools = [ "shell" ];
      skills = [ "engineer" ];
      prose = leadProse;
      ops = [ ];
      flows = [ "engineer" ];
    };
    re_review = {
      runner = "review-lead";
      lead = "Review: one review-lead for the fix.";
      task = "Re-review with `--fixes <sha>`, the last review's head, on the fix against the requirements file.";
      # Its Low sweep reads the trivial rule in `topics/fuel.md`; it spawns the `reviewer`s.
      tools = [
        "read"
        "shell"
      ];
      skills = [ ];
      prose = reviewLeadProse;
      ops = [ "spawn:reviewer" ];
      flows = [ "engineer" ];
    };
    describe = {
      runner = "pr-describer";
      lead = "Describe: one pr-describer for R0 and the final round's picked rows.";
      task = "Write row R0 and fix the picked rows your prompt names.";
      tools = [
        "read"
        "edit"
        "shell"
      ];
      skills = [ "pr-description" ];
      prose = buildingProse;
      ops = [ ];
      flows = [ "engineer" ];
    };
    visual = {
      runner = "pr-visualizer";
      lead = "Describe: one pr-visualizer on row V0.";
      task = "Add row V0's visuals to the PR your prompt names.";
      tools = [
        "read"
        "edit"
        "shell"
      ];
      skills = [ "pr-description" ];
      prose = buildingProse;
      ops = [ ];
      flows = [ "engineer" ];
    };
    simplify_pr = {
      runner = "pr-simplifier";
      lead = "Describe: one pr-simplifier on row S0.";
      # The trailer's shape, which pr-simplifier's role.md points at; the kernel's
      # refusal of a hand-back without it shows the same shape (State.Cli.Shell),
      # and a kernel test fails when the two differ.
      task = "Simplify the body of the PR your prompt names, row S0. Hand back `READY` on line 1, then a blank line, then `Simplified: <head sha>` as the last line.";
      tools = [
        "read"
        "edit"
        "shell"
      ];
      skills = [ "pr-description" ];
      prose = buildingProse;
      ops = [ ];
      flows = [ "engineer" ];
    };
    await_ci = {
      runner = "inline";
      task = "Ship: CI on the PR. `green` when every check passes; `red` names the failing checks.";
      tools = [ "shell" ];
      skills = [ "engineer" ];
      prose = leadProse;
      ops = [ "await" ];
      flows = [ "engineer" ];
    };
    fix_pr = {
      runner = "ci-fixer";
      lead = "Ship: one ci-fixer on the failing checks, as `references/review.md`'s CI fix says.";
      task = "Fix the failing checks your prompt names.";
      tools = [
        "read"
        "edit"
        "shell"
      ];
      skills = [ ];
      prose = buildingProse;
      ops = [ ];
      flows = [ "engineer" ];
    };
    ready = {
      runner = "inline";
      task = "Ship: the skill's gates, then mark the PR ready.";
      tools = [ "shell" ];
      skills = [ "engineer" ];
      prose = leadProse;
      ops = [
        "notify"
        "spawn:checker"
      ];
      flows = [ "engineer" ];
    };
    # The run's last step: every gap logged, each naming who owns its fix.
    # A 10x lead runs it after its last round, so it covers every child.
    gaps = {
      runner = "inline";
      task = "Gaps: read this run's gaps, its child runs' included: `state report gaps --run <run>`. Log each gap the run hit but never logged: `state record gap --source <harness|code|setup> ...`. Fix each wrong source, the old default `harness` included: `state gap source <run:seq> <harness|code|setup>`. A 10x lead also logs a gap only its children together show, such as one friction three children hit. Never fix, close, wont-fix or merge a gap: `close-gaps` does that. Then run its `done` option.";
      tools = [ "shell" ];
      skills = [ ];
      prose = leadProse;
      ops = [ ];
      flows = [
        "engineer"
        "10x"
      ];
    };
    # Every role's root: Fuel is an input, recorded as given. The lead runs it.
    fuel = {
      runner = "inline";
      tools = [ "shell" ];
      skills = [ ];
      prose = leadProse;
      ops = [ ];
      flows = [
        "engineer"
        "10x"
        "architect"
      ];
      task = "Fuel: record the Fuel given: your brief's, parent's or request's `Fuel:` line, or the level the request asks for.";
    };
  }
  // fanSteps
  // architectSteps
  // reviewSteps;

  # Role work outside the flows: only lib/derive.nix reads it. Each role here
  # reads and reports as `inspect` does: a review-lead's reviewers, and the
  # skill dry run, the 10x audit and the QA evidence check, each its own
  # family so the hooks leave its spawn and hand-back alone.
  offFlow =
    let
      # An `inspect` row run by `role`, reading `prose`.
      inspectBy = prose: role: {
        name = role;
        value = inspect // {
          inherit role prose;
        };
      };
    in
    builtins.listToAttrs (
      map (role: inspectBy (reviewerProse role) role) reviewerRoles
      ++ map (inspectBy engProse) [
        "skill-dry-run"
        "tenx-audit"
        "qa-evidence"
      ]
    )
    // {
      # The full check, inside `ready` and wherever lead.md's Checks send it.
      full_check = {
        role = "checker";
        tools = [
          "read"
          "shell"
        ];
        skills = [ ];
        prose = [ ];
        ops = [ ];
      };
      inherit inspect;
      # The /qa skill's executor.
      qa_run = {
        role = "qa-runner";
        tools = [
          "read"
          "edit"
          "shell"
          "web"
        ];
        skills = [ ];
        prose = [ "topics/engineering.md" ];
        ops = [ ];
      };
      # The /qa skill's planner.
      qa_plan = {
        role = "qa-planner";
        tools = [
          "read"
          "shell"
          "web"
        ];
        skills = [ ];
        prose = researchProse;
        ops = [ ];
      };
      # Derisk's pre-mortem, which `derisk_research`'s lead text spawns: in
      # the researcher family, so the hooks track it as that step's researcher.
      skeptic = {
        role = "skeptic";
        tools = [
          "read"
          "shell"
          "web"
        ];
        skills = [ ];
        prose = researchProse;
        ops = [ ];
      };
      # The 10x skill's spike: one technical question, settled in a throwaway
      # clone or worktree.
      spike = {
        role = "spike";
        tools = [
          "read"
          "edit"
          "shell"
          "web"
        ];
        skills = [ ];
        prose = researchProse;
        ops = [ ];
      };
    };
}
