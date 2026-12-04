# What every setup gets. agent.md reaches every agent, subagent roles included;
# lead.md is the lead's own role, and the lead also gets the engineering and
# Fuel topics.
{
  mkFragment,
  mkInstructions,
  topics,
  qa,
  ctx,
  state,
}:
{
  # Every flavor gets these. An optional skill (grilling, domain-modeling,
  # ui-coding, category-theory-doc) is out of the listing and stays installed
  # here because the prose every flavor loads names its path.
  skills = [
    "address-pr-feedback"
    "architect"
    "category-theory-doc"
    "chief"
    "engineer"
    "domain-modeling"
    "grilling"
    "pr-description"
    "pragmatic-review"
    "qa"
    "refactor"
    "researcher"
    "ui-coding"
  ];
  instructions = mkInstructions {
    forAll = [
      (mkFragment {
        layer = "agent";
        file = ../../instructions/agent.md;
      })
    ];
    forLead = [
      (mkFragment {
        layer = "role";
        file = ../../instructions/lead.md;
      })
      topics.engineering
      topics.fuel
      topics.fuelLead
    ];
  };
  # On PATH in every session, whatever the project: /qa's `qa-node` (Playwright,
  # Chromium, viem and the qa-wallet helper) and `qa-mp4` (ffmpeg), `ctx`, the
  # review diff in a cached folder, and `state`, the engineer flow's event log.
  runtime = [
    qa
    ctx
    state
  ];
  # /qa's wallet key, handed out as the decrypted file's PATH for qa-wallet to
  # read, never as a value. A host without the secret gets no variable.
  secretFiles.QA_EVM_KEY_FILE = "qa-sepolia-key";
  # The state hooks (the kernel's hooks.nix, as `state.hooks`) keep the
  # engineer flow's record as the agents work; a worktree with no `state` run,
  # or whose run is over, hears nothing from them. The guards stop large
  # reads, foreground waits, secret reads and a context past its budget.
  hooks = [
    state.hooks
    ../../hooks/guards/hooks.nix
  ];
}
