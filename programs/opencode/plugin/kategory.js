// opencode-kategory's plugin: plain JavaScript importing only Node builtins,
// which Bun resolves with nothing installed, so OpenCode loads it from the
// read-only config dir. OpenCode takes every export for a plugin function.
//
// The one plugin the harness ships. It does four things.
//
// shell.env: the wrapper (launch.sh) moved XDG_CONFIG_HOME, XDG_DATA_HOME and
// XDG_CACHE_HOME away from the user's for OpenCode itself, and saved the
// user's own as one JSON object in the variable below. Every shell OpenCode
// runs gets them back, so gh and git read the user's config. XDG_STATE_HOME
// stays moved: `state` keeps OpenCode's own run store. STATE_SESSION names
// the session as the hooks do, by its root: so `state` stamps what an agent
// records with it. STATE_SPAWNER names the spawner tool below, so the
// lead's `state init` records that this harness has one.
//
// The lead's instructions: a root session's system prompt gets them, a
// subagent's never. opencode.json's instructions would reach every session.
//
// The profile's hooks: each OpenCode hook below runs agent-hook-opencode
// (hooks/opencode_adapter.py) with one envelope on stdin, and does what it
// answers: a deny fails the tool call with its reason, a rewrite sets the
// call's args, context reaches the model in the tool's output or, for the
// session's events, in the next request's system prompt. The adapter owns
// every mapping to the neutral contract. This file keeps only what an
// envelope needs from earlier calls: each session's parent and agent, whether
// it was created and has had a message, its bash commands, its model calls'
// tokens and newest model, each agent's configured model, the background
// children running, and the context waiting for its place.
//
// The spawner tool: in a run whose spawns the spawner starts, it starts what
// the kernel's ready list (`state next --json`) holds, all at once, and asks
// again as each child ends. Each child's start and hand-back go through the
// adapter as the task tool's envelopes would, marked as the spawner's, so the
// kernel records them as it records a task's.
//
// The adapter runs with the user's XDG dirs as a shell gets them and
// XDG_STATE_HOME moved, so the hooks' `state` shares the shells' run store.
// One that fails lets the call go on, with a note saying so. It runs as its
// own process, awaited, so hooks of concurrent sessions do not queue behind
// each other; the event hook alone runs it synchronously, as OpenCode does not
// await that hook.
//
// Known gaps, as docs/KATEGORY.md says:
// - No agent can stop another: OpenCode has no such tool.
// - A child starts at its first chat.message and stops when its task result
//   reaches its parent: close to Claude Code's SubagentStart and Stop, not
//   the same.
// - The context guard acts only once message.updated has told a model call's
//   tokens; until then it lets the call go.
// - A tool that fails skips tool.execute.after: its after-hooks never run.
// - `opencode debug agent --tool` runs the tool directly: no tool hook runs.
// - A child session created by an earlier OpenCode process, resumed with
//   task_id, is taken for a lead: its parent is known only from
//   session.created. It gets the lead's instructions too.
// - No agentError and no sessionEnded: no hook runs when a request fails
//   for good or a session ends.
// - No retry waits: an agentStop's waits is always empty.
// - No response_model: a message's modelID is the model OpenCode asked for,
//   set before the request, never the one the provider says answered.
// - The lead keeps the agent its first message ran as: a TUI switch to
//   another agent later is not seen.
import { spawn, spawnSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { join } from "node:path";

// Parsed once, at load: the wrapper always sets it, so a missing or broken
// value is a bug and fails the load.
const userXdg = JSON.parse(process.env["@userXdgVar@"]);

// Read once, at load, from the config dir the wrapper always names.
const leadProse = readFileSync(
  join(process.env.OPENCODE_CONFIG_DIR, "@leadFile@"),
  "utf8",
);

const adapter = "@hookAdapter@";
const adapterArgs = ["@hookTools@", "@hookManifest@"];

// The kernel's CLI, from PATH as a shell finds it.
const stateCommand = "state";

// The spawner tool's name, from codegen/tools.nix.
const spawner = "@spawner@";

// The task tool's id, from codegen/tools.nix: the spawner's children's
// envelopes name it, as the task tool's own would.
const taskTool = "@taskTool@";

// The tool ids whose `command` is a shell command, from codegen/tools.nix.
const shellTools = new Set("@shellTools@".split(" "));

// The bash commands an envelope carries: enough for the wait guard, which
// looks back at the last few.
const historyLength = 50;

// The model calls whose tokens an envelope carries for the context. The newest
// may still be streaming, with none counted yet: the adapter needs the two
// before it.
const callsKept = 3;

// session.abort cancels only a prompt already running: one sent before the
// child's prompt began is lost, so a stopped child is aborted again this
// often until its prompt ends.
const abortRepeatMs = 1000;

export const Kategory = async ({ directory, client }) => {
  // id -> {parentID, agent, created, started}: created once session.created
  // was seen, started once its first chat.message was.
  const sessions = new Map();
  // id -> its bash commands, oldest first.
  const commands = new Map();
  // id -> Map(message -> tokens): each of its model calls' newest tokens,
  // oldest call first. OpenCode updates a call's message as it streams.
  const calls = new Map();
  // id -> {providerID, modelID} of its newest model call.
  const models = new Map();
  // agent name -> its configured `provider/model`, from the config hook.
  let agentModels = {};
  // The background children started and not yet idle.
  const running = new Set();
  // callID -> a before-hook's context, for the call's output.
  const held = new Map();
  // id -> context for the session's next system prompt.
  const queued = new Map();

  const envelope = (sessionID, hook, fields) => ({
    hook,
    sessionID,
    rootID: rootOf(sessions, sessionID),
    agent: sessions.get(sessionID)?.agent ?? null,
    directory,
    ...fields,
  });
  const ask = (sessionID, hook, fields) =>
    answer(envelope(sessionID, hook, fields));
  const askNow = (sessionID, hook, fields) =>
    answerNow(envelope(sessionID, hook, fields));
  const runningUnder = (sessionID) => {
    const root = rootOf(sessions, sessionID);
    return [...running].filter((child) => rootOf(sessions, child) === root);
  };
  // {child: tokens}: what each child of the session spent on its own model
  // calls, its own children's aside.
  const spentUnder = (sessionID) =>
    Object.fromEntries(
      [...sessions]
        .filter(
          ([id, session]) => session.parentID === sessionID && calls.has(id),
        )
        .map(([id]) => [id, summed([...calls.get(id).values()])]),
    );
  const tokensOf = (sessionID) =>
    [...(calls.get(sessionID)?.values() ?? [])].slice(-callsKept);
  const queue = (sessionID, context) => {
    if (context !== undefined) {
      queued.set(sessionID, [...(queued.get(sessionID) ?? []), context]);
    }
  };

  // The ready list for the lead's run, as `state next --json` prints it.
  const readyList = async (lead) => {
    const ran = await run(stateCommand, ["next", "--json"], {
      cwd: directory,
      env: {
        ...process.env,
        ...userXdg,
        STATE_SESSION: rootOf(sessions, lead),
        STATE_SPAWNER: spawner,
      },
    });
    if (ran.status !== 0) {
      throw new Error(
        `state next --json failed: ${ran.why.trim() || ran.stdout.trim()}`,
      );
    }
    return readyOf(JSON.parse(ran.stdout));
  };

  // The spawner: asks what may start, starts all of it, and asks again as
  // each child ends, until nothing more may start and no child runs. A lead
  // whose call is aborted gets every child stopped and awaited first.
  const spawnAll = async (wanted, signal, lead) => {
    const children = new Map();
    // Assignments never offered again in this call: the kernel refused them,
    // or their start broke the spawner, which the kernel may not have heard.
    const refused = new Set();
    const stops = new Set();
    const stopAll = () => stops.forEach((stop) => stop());
    const ended = [];
    let left = wanted;
    let failure;
    signal.addEventListener("abort", stopAll, { once: true });
    try {
      while (!signal.aborted) {
        const ready = await readyList(lead);
        if (ready.spawning === "lead") {
          throw new Error(
            "state next --json says this run's lead spawns its own agents: use the task tool",
          );
        }
        const now = startsOf(
          ready.spawns,
          left,
          new Set([...children.keys(), ...refused]),
        );
        left = now.left;
        for (const start of now.starts) {
          const end = (outcome) => {
            children.delete(start.key);
            switch (outcome.kind) {
              case "denied":
              case "broken":
                refused.add(start.key);
                break;
              case "ended":
                break;
            }
            ended.push([start, outcome]);
          };
          children.set(
            start.key,
            runChild(lead, start, ready.deadline, signal, stops).then(
              end,
              (error) => end({ kind: "broken", why: error.message }),
            ),
          );
        }
        if (children.size === 0) {
          break;
        }
        await Promise.race(children.values());
      }
    } catch (error) {
      failure = error.message;
      stopAll();
    } finally {
      await Promise.all(children.values());
      signal.removeEventListener("abort", stopAll);
    }
    if (failure !== undefined) {
      // The children that ended, then the failure: the lead's agents left
      // were never asked about, so no line says the ready list refused them.
      const report = ended.length > 0 ? [reportOf(ended, [])] : [];
      throw new Error([...report, failure].join("\n\n"));
    }
    return reportOf(ended, left);
  };

  // One child: created, its start told the hooks (and dropped if denied),
  // prompted, and its end told them whatever came of it. Its envelopes carry
  // its own session id as their call: one per attempt, so a respawn is a new
  // span. A child whose session was never created still has its start and
  // its failed end told, under an id of its own: the kernel counts it a
  // failed attempt, so its ready list bounds the retries.
  const runChild = async (lead, start, deadline, signal, stops) => {
    const created = await client.session
      .create({
        body: {
          parentID: lead,
          agent: start.role,
          title: `${start.description} (@${start.role} subagent)`,
        },
      })
      .catch((error) => ({ error: error.message }));
    const child = created.data?.id ?? `unstarted_${randomUUID()}`;
    if (created.data !== undefined) {
      sessions.set(child, {
        ...sessions.get(child),
        parentID: lead,
        agent: start.role,
        created: true,
      });
    }
    const args = {
      subagent_type: start.role,
      prompt: start.brief,
      description: start.description,
    };
    const before = await ask(lead, "before", {
      tool: taskTool,
      args,
      callID: child,
      history: [],
      model: models.get(lead) ?? null,
      agentModels,
      origin: "spawner",
    });
    if (before.deny !== undefined) {
      return { kind: "denied", child, why: before.deny };
    }
    const sent = before.args ?? args;
    let result = {
      state: "error",
      text: "the spawner failed before the child ended",
    };
    let after = {};
    try {
      result =
        created.data === undefined
          ? {
              state: "error",
              text: `session.create failed: ${JSON.stringify(created.error)}`,
            }
          : await prompted(lead, child, sent, deadline, signal, stops);
    } finally {
      after = await ask(lead, "after", {
        tool: taskTool,
        args: sent,
        callID: child,
        output: {
          title: start.description,
          output: taskOutput(child, result),
          metadata: { sessionId: child },
        },
        tokens: tokensOf(lead),
        running: runningUnder(lead),
        spent: spentUnder(lead),
        origin: "spawner",
      });
    }
    return {
      kind: "ended",
      child,
      result,
      notes: [before.context, after.context],
    };
  };

  // The child's prompt to its end, stopped at the deadline or when stopAll
  // runs: a stopped prompt ends with an abort error.
  const prompted = async (lead, child, args, deadline, signal, stops) => {
    let repeat;
    const abort = () => {
      void client.session.abort({ path: { id: child } });
      repeat = setTimeout(abort, abortRepeatMs);
    };
    const stop = () => {
      if (repeat === undefined) {
        abort();
      }
    };
    const timer =
      deadline === null
        ? undefined
        : setTimeout(stop, Math.max(0, deadline - Date.now()));
    stops.add(stop);
    if (signal.aborted) {
      stop();
    }
    try {
      // As the task tool does: the role's own model, else its spawner's.
      const model =
        agentModels[args.subagent_type] === undefined && models.has(lead)
          ? { model: models.get(lead) }
          : {};
      return outcomeOf(
        await client.session.prompt({
          path: { id: child },
          body: {
            agent: args.subagent_type,
            ...model,
            parts: [{ type: "text", text: args.prompt }],
          },
        }),
      );
    } catch (error) {
      return { state: "error", text: error.message };
    } finally {
      stops.delete(stop);
      clearTimeout(timer);
      clearTimeout(repeat);
    }
  };

  return {
    // The config as loaded, the agents' markdown files and
    // OPENCODE_CONFIG_CONTENT merged in.
    config: async (config) => {
      agentModels = Object.fromEntries(
        Object.entries(config.agent ?? {})
          .filter(([, agent]) => agent?.model !== undefined)
          .map(([name, agent]) => [name, agent.model]),
      );
    },

    tool: {
      [spawner]: {
        description: [
          "Starts every agent `state next` lists with SPAWN ... by this tool, all at once,",
          "and returns once each has ended, with each one's hand-back. Each gets the kernel's brief.",
          "At review, pass no agents: a reviewer's brief is wholly the kernel's.",
          "At a research step, list each agent you want, with its role and its topic:",
          "it gets the step's brief and your topic, as many as the step allows.",
        ].join(" "),
        args: {
          agents: {
            type: "array",
            description:
              "The agents a research step starts, each with its role and topic; none at review.",
            items: {
              type: "object",
              properties: {
                role: { type: "string" },
                prompt: { type: "string" },
              },
              required: ["role", "prompt"],
            },
          },
        },
        execute: async (args, ctx) =>
          spawnAll(wantedOf(args), ctx.abort, ctx.sessionID),
      },
    },

    "shell.env": async ({ sessionID }, output) => {
      Object.assign(output.env, userXdg);
      output.env.STATE_SPAWNER = spawner;
      if (sessionID !== undefined) {
        output.env.STATE_SESSION = rootOf(sessions, sessionID);
      }
    },

    "tool.execute.before": async ({ tool, sessionID, callID }, output) => {
      const said = await ask(sessionID, "before", {
        tool,
        args: output.args,
        callID,
        history: commands.get(sessionID) ?? [],
        model: models.get(sessionID) ?? null,
        agentModels,
      });
      if (shellTools.has(tool)) {
        commands.set(
          sessionID,
          [...(commands.get(sessionID) ?? []), output.args.command].slice(
            -historyLength,
          ),
        );
      }
      if (said.deny !== undefined) {
        throw new Error(said.deny);
      }
      if (said.args !== undefined) {
        replaceKeys(output.args, said.args);
      }
      if (said.context !== undefined) {
        held.set(callID, said.context);
      }
    },

    "tool.execute.after": async ({ tool, sessionID, callID, args }, output) => {
      // Only the task tool runs a child in the background.
      if (output.metadata?.background === true) {
        running.add(output.metadata.sessionId);
      }
      const said = await ask(sessionID, "after", {
        tool,
        args,
        callID,
        output,
        tokens: tokensOf(sessionID),
        running: runningUnder(sessionID),
        spent: spentUnder(sessionID),
      });
      const notes = [held.get(callID), said.context].filter(
        (note) => note !== undefined,
      );
      held.delete(callID);
      if (notes.length > 0) {
        output.output = [output.output, ...notes].join("\n\n");
      }
    },

    "chat.message": async ({ sessionID }, output) => {
      const known = sessions.get(sessionID) ?? { created: false };
      sessions.set(sessionID, {
        ...known,
        // A child's agent comes from session.created; the root has none
        // there, so its first message's resolved agent names it: `run
        // --agent`'s, else the default one.
        agent: known.agent ?? output.message.agent ?? null,
        started: true,
      });
      const said = await ask(sessionID, "message", {
        first: !known.started,
        created: known.created,
        parts: output.parts,
        // The resolved model: chat.message's own input.model is unset unless
        // the prompt named one, as `opencode run` without --model does not.
        model: output.message.model ?? null,
        agents: agentsOf(sessions),
        running: runningUnder(sessionID),
        spent: spentUnder(sessionID),
      });
      queue(sessionID, said.context);
    },

    "command.execute.before": async ({ command, sessionID }) => {
      queue(sessionID, (await ask(sessionID, "command", { command })).context);
    },

    // Agent generation runs it too, with no session: no lead's there.
    "experimental.chat.system.transform": async ({ sessionID }, output) => {
      if (
        sessionID !== undefined &&
        rootOf(sessions, sessionID) === sessionID
      ) {
        output.system.push(leadProse);
      }
      output.system.push(...(queued.get(sessionID) ?? []));
      queued.delete(sessionID);
    },

    // OpenCode calls this synchronously as it publishes, and does not await
    // it: the maps are current before the next hook runs, and the idle
    // envelope is answered before `run` can exit on the lead's idle.
    event: async ({ event }) => {
      switch (event.type) {
        case "session.created": {
          const { info } = event.properties;
          sessions.set(info.id, {
            ...sessions.get(info.id),
            parentID: info.parentID,
            agent: info.agent ?? null,
            created: true,
          });
          break;
        }
        case "message.updated": {
          // Only a model call's message has tokens, a user's none.
          const { info } = event.properties;
          if (info.tokens !== undefined) {
            calls.set(
              info.sessionID,
              (calls.get(info.sessionID) ?? new Map()).set(
                info.id,
                info.tokens,
              ),
            );
            models.set(info.sessionID, {
              providerID: info.providerID,
              modelID: info.modelID,
            });
          }
          break;
        }
        case "session.idle": {
          const { sessionID } = event.properties;
          running.delete(sessionID);
          queue(
            sessionID,
            askNow(sessionID, "idle", { running: runningUnder(sessionID) })
              .context,
          );
          break;
        }
      }
    },
  };
};

// The adapter's answer to one envelope, or a note that it failed.
async function answer(envelope) {
  return said(
    await run(adapter, adapterArgs, {
      env: { ...process.env, ...userXdg },
      input: JSON.stringify(envelope),
    }),
  );
}

// The same, while the whole process waits.
function answerNow(envelope) {
  const ran = spawnSync(adapter, adapterArgs, {
    input: JSON.stringify(envelope),
    encoding: "utf8",
    env: { ...process.env, ...userXdg },
  });
  return said({
    status: ran.status,
    stdout: ran.stdout,
    why: ran.error?.message ?? ran.stderr,
  });
}

function said({ status, stdout, why }) {
  return status === 0
    ? JSON.parse(stdout)
    : { context: `agent-hook-opencode failed, so no hook judged this: ${why}` };
}

// A command run to its end with `input` on its stdin: its exit status (null
// when it could not start), its stdout, and its stderr or why it did not
// start.
function run(command, args, { input = "", ...options }) {
  return new Promise((resolve) => {
    const child = spawn(command, args, options);
    let stdout = "";
    let stderr = "";
    child.stdout.setEncoding("utf8").on("data", (chunk) => {
      stdout += chunk;
    });
    child.stderr.setEncoding("utf8").on("data", (chunk) => {
      stderr += chunk;
    });
    // A command that exits before reading its input breaks the pipe: its
    // status says what happened, not the write.
    child.stdin.on("error", () => undefined);
    child.on("error", (error) =>
      resolve({ status: null, stdout, why: error.message }),
    );
    child.on("close", (status) => resolve({ status, stdout, why: stderr }));
    child.stdin.end(input);
  });
}

// The agents the lead asked for, parsed once: each keeps its place in the
// call, which names it.
function wantedOf(args) {
  // None given is none wanted, as at review.
  const agents = args.agents ?? [];
  if (!Array.isArray(agents)) {
    throw new Error("agents must be a list");
  }
  return agents.map((agent, index) => {
    if (typeof agent?.role !== "string" || typeof agent?.prompt !== "string") {
      throw new Error(`agents[${index}] needs a role and a prompt`);
    }
    return {
      key: `agent ${index + 1}`,
      role: agent.role,
      prompt: agent.prompt,
    };
  });
}

// The ready list (the kernel's State.Protocol.Ready, version 1), parsed once:
// anything else fails the call.
function readyOf(json) {
  if (json.version !== 1) {
    throw new Error(`state next --json printed version ${json.version}, not 1`);
  }
  if (json.spawning !== "lead" && json.spawning !== "spawner") {
    throw new Error(`state next --json named no spawning: ${json.spawning}`);
  }
  return {
    spawning: json.spawning,
    deadline: json.deadline === null ? null : Date.parse(json.deadline),
    spawns: json.spawns.map(({ role, assignment, allowed, brief }) =>
      assignment === null
        ? // The step's own spawn: null allows one per group, which the
          // kernel does not count.
          { kind: "step", role, allowed: allowed ?? Infinity, brief }
        : {
            kind: "assigned",
            key: `${role} ${assignment.kind} ${assignment.id}`,
            role,
            brief,
            description: `${role} ${assignment.id}`,
          },
    ),
  };
}

// What starts now: each assignment listed that is neither running nor
// refused, and for a step's spawn the lead's agents of its role, as many as
// it allows, its brief then the agent's topic. Also the lead's agents left.
function startsOf(spawns, wanted, busy) {
  let left = wanted;
  const starts = [];
  for (const spawn of spawns) {
    switch (spawn.kind) {
      case "assigned":
        if (!busy.has(spawn.key)) {
          starts.push(spawn);
        }
        break;
      case "step": {
        const taken = left
          .filter((agent) => agent.role === spawn.role)
          .slice(0, spawn.allowed);
        left = left.filter((agent) => !taken.includes(agent));
        starts.push(
          ...taken.map((agent) => ({
            key: agent.key,
            role: agent.role,
            brief: `${spawn.brief}\n\n${agent.prompt}`,
            description: `${agent.role}, ${agent.key}`,
          })),
        );
        break;
      }
    }
  }
  return { starts, left };
}

// The prompt's reply as the task tool reads it (OpenCode tool/task.ts): an
// error on the message or on any tool call fails the child, else its last
// text is its hand-back.
function outcomeOf(reply) {
  if (reply.data === undefined) {
    return { state: "error", text: JSON.stringify(reply.error) };
  }
  const { info, parts } = reply.data;
  if (info.error !== undefined) {
    return {
      state: "error",
      text: info.error.data?.message ?? info.error.name,
    };
  }
  const failed = parts.findLast(
    (part) => part.type === "tool" && part.state.status === "error",
  );
  if (failed !== undefined) {
    return { state: "error", text: failed.state.error };
  }
  return {
    state: "completed",
    text: parts.findLast((part) => part.type === "text")?.text ?? "",
  };
}

// The child's end as the task tool's output (OpenCode tool/task.ts
// renderOutput), which the adapter reads.
function taskOutput(child, { state, text }) {
  const tag = state === "error" ? "task_error" : "task_result";
  return [
    `<task id="${child}" state="${state}">`,
    `<${tag}>`,
    text,
    `</${tag}>`,
    "</task>",
  ].join("\n");
}

// The tool's result: each child's end as a task's, then what never started,
// then the hooks' notes once each, an adapter's failure among them.
function reportOf(ended, left) {
  const lines = ended.map(([start, outcome]) => {
    switch (outcome.kind) {
      case "ended":
        return taskOutput(outcome.child, outcome.result);
      case "denied":
        return `Denied: ${start.description}: ${outcome.why}`;
      case "broken":
        return `The spawner failed on ${start.description}: ${outcome.why}`;
    }
  });
  const unasked = left.map(
    (agent) =>
      `Not started: ${agent.role}, ${agent.key}: the ready list allowed no more of it`,
  );
  const notes = new Set(
    ended.flatMap(([, outcome]) =>
      (outcome.notes ?? []).filter((note) => note !== undefined),
    ),
  );
  const report = [...lines, ...unasked, ...notes];
  return report.length > 0
    ? report.join("\n\n")
    : "Nothing started: the ready list held no spawn for this tool.";
}

// A session's root, the lead's: found through each parent.
function rootOf(sessions, id) {
  const parent = sessions.get(id)?.parentID;
  return parent === undefined ? id : rootOf(sessions, parent);
}

function agentsOf(sessions) {
  return Object.fromEntries(
    [...sessions]
      .filter(([, session]) => session.agent !== null)
      .map(([id, session]) => [id, session.agent]),
  );
}

// OpenCode runs the call with this same args object: only its keys can change.
function replaceKeys(target, source) {
  for (const key of Object.keys(target)) {
    if (!(key in source)) {
      delete target[key];
    }
  }
  Object.assign(target, source);
}

// Model calls' tokens, summed count by count, in OpenCode's own shape.
function summed(tokens) {
  return tokens.reduce(
    (sum, call) => ({
      input: sum.input + call.input,
      output: sum.output + call.output,
      reasoning: sum.reasoning + call.reasoning,
      cache: {
        read: sum.cache.read + call.cache.read,
        write: sum.cache.write + call.cache.write,
      },
    }),
    { input: 0, output: 0, reasoning: 0, cache: { read: 0, write: 0 } },
  );
}
