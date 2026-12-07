# Levels

The ladder the architect explains and designs on, the moves between its
levels, and what an answer at each level shows. Examples come from this
repo's harness. A `State/...` path is under `programs/agents/kernel/src/`.

## The ladder

```text
Idea > Principles > Design > Architecture > Code
```

`>` means more abstract: fewer constraints, so a bigger search space. More
designs fit one set of principles than fit one design's equations.

| Level | Says | Question it answers | Label |
|---|---|---|---|
| Idea | what we imagine, in one sentence | what is it for? | `idea` |
| Principles | what we care about | what must stay true? | `principles` |
| Design | how information relates: objects, arrows, equations | what is it, exactly? | `design` |
| Architecture | how the design is organized and fitted to technology | what runs where? | `architecture` |
| Code | functions, types, config entries | how is it written? | `code` |

The label is what `state note|ask|artifact --label` takes for the level.

The order is partial inside a level: two designs can be incomparable. The
ladder orders kinds of description, not every pair of them.

## Moves

| Move | Mark | Asks | Does |
|---|---|---|---|
| lift | ↑ | why? | from a lower level, the tightest description above that still covers it |
| refine | ↓ | how? | from a higher level, one choice below that keeps every property above |
| sideways | ↔ | how else? | the same level, another choice: compare on the same axes |

A move is relative to the previous answer's level, or, on a first answer,
to the level the user asked from.

Any jump is allowed, such as Idea straight to Code. A jump takes ↓ or ↑ by
its direction and names both levels: `[Code] ↓ refine (Idea -> Code)`. It
still keeps the answer at one level per tag.

**Lift and refine are a Galois connection** (`lift ⊣ refine`), the standard
of abstract interpretation (Cousot and Cousot 1977):

```text
lift(c) ≤ a   ⇔   c ≤ refine(a)
```

In words: the code `c` fits the description `a` exactly when `a` covers the
best description of `c`.

- Lift drops exactly what the level above leaves free.
- Refine picks one member of what the level above allows. Refinement
  composes: steps chain.

**The drift check** is the round trip. After building down, lift what was
built and compare it with where you started. A mismatch is drift: the code
no longer says what the design says, or the design was wrong.

Keep two kinds of arrow apart. Refine and lift are vertical: between levels.
Wiring parts together (a data flow between layers) is horizontal: inside
one level.

## The olog

The ladder as an olog (Spivak and Kent, "Ologs"). A box is a type, read
"a/an ...". An arrow is a function: each source has exactly one target.

**The ladder: a whole has one part.** Each level has one part-object below
it, so each down arrow is a function. Each up arrow is the user's original
arrow read upward. Both directions are kept: down is refine, up is lift.

```text
an idea
  │ ↓ has as guides           ↑ guides
a set of principles
  │ ↓ justifies               ↑ follows from
a set of properties
  │ ↓ locks in                ↑ is a property of
a design
  │ ↓ is fitted into          ↑ implements
an architecture
  │ ↓ has, each one:          ↑ is part of
  ├─ a layering
  ├─ a data-flow graph
  ├─ a tech stack
  └─ a decision log
  │ ↓ is realized by          ↑ realizes
a code base
```

**The detail inside Architecture and Code: parts point to the whole.** Many
to many becomes a box per pair, with one arrow per role (a span).

```text
a code element ──lives in──► a file ──belongs to──► a layer

a reference (a, b): code element a refers to b
  ──a──► a code element
  ──b──► a code element
  ──induces──► a layer dependency (x, y): layer x uses layer y

a data flow (x, y): information moves from layer x to layer y
  ──x──► a layer      ──y──► a layer
```

**Facts**, paths declared equal:

- F1: a reference's `a`, its file, its layer = the layer dependency's `x`.
  The same for `b` and `y`.
- F2: a data flow's `x` layer and its `y` layer are part of the same
  architecture.
- F3: a property and the principle it follows from serve the same idea.

Example, this harness: the reference from `State/Cli/Shell.hs` to
`State/Protocol/Advice.hs`'s `advise` induces the layer dependency
(Cli, Protocol). F1 holds, as Cli sits above Protocol.

## Category theory

| Concept | In category theory | In this harness |
|---|---|---|
| The ladder's order | a poset: a thin category, one chain | Idea > ... > Code |
| Lift, refine | a Galois connection `lift ⊣ refine` | the drift check |
| Design | a category presented by objects, arrows and equations | the event log, flow terms, fuel levels |
| Data model | algebraic data types: sums and products | the `Flow s i e o` GADT, the event sum |
| Property | an equation of the design: `Design ⊨ eq`, as in an institution | `fold s (a ++ b) = fold (fold s a) b` |
| Principle | guides a design; a precise one is stated as a property | "a run is its log" |
| Architecture | a model of the design, its parts wired by horizontal arrows | the kernel's layers |
| Technology | a need fitted by a technology; a swap is a new fitting | durable log fitted by SQLite |
| Instance | a functor from the olog to sets: a table per type | the run store's tables |

**Design is the heavy lifting.** One design maps to many architectures and
many languages. Its equations become laws: each one property-tested, or
verified formally. A swap of technology or language is a new
architecture under the same design.

## Principles

One line each, in this shape:

```text
<headline law>: <explanation>, <example>. (<code link> | n/a today)
```

- Mark each *(law)*, when it becomes a design equation, or *(guide)*, when
  it steers choices only.
- Mark *(added by architect)* each one you add. Confirm it with the user
  through `discuss` before it drives a Design or enters Decisions.
- No ranking and no cap: list every important one. Missing one hides a
  core of the design: once, "hooks call our lawful code" was left out.
- The example takes the form that fits: a sentence, a command, a snippet.

Examples:

- **A run is its log** *(law)*: what a run knows is a pure fold over its
  events, so the same log gives the same state. Example: a fresh agent
  resumes a run from the store alone. (`State/Run/Fold.hs:619`)
- **Hooks make the agent deterministic** *(guide)*: the client fires a hook
  at a moment only it sees, a tool call, a spawn, a hand-back, and the hook
  calls `state`, so tested code runs whether or not the model remembers.
  Example: the `state-spawn` hook records a spawn. (`kernel/hooks.nix:17`)

Lift a principle to a law when you can:

| Principle | Equation |
|---|---|
| a run is its log | `fold s [] = s`, `fold s (a ++ b) = fold (fold s a) b` |
| every loop is bounded | `m ≤ m' ⇒ caps(m) ≤ caps(m')`, and a cap refuses past it |

## Design

Four parts, no code:

1. **Objects:** a table, one row per object: what it is, what holds it.
2. **Arrows:** how the objects relate, typed by what each takes and gives.
   A text diagram.
3. **Laws:** a table.

   | Law | Equation | Gives the principle |
   |---|---|---|
   | Replay | `fold s (a ++ b) = fold (fold s a) b` | a run is its log |
   | Composition | `Id :> f = f = f :> Id` | big flows from small flows |
   | Loop | `Loop n f = Catch (f :> Loop n f)` | every loop is bounded |

4. **Not claimed:** what the design does not promise. Example: closing a flow's
   open graph into its whole graph is not a functor
   (`docs/harness/CATEGORY-THEORY.md:18`).

The data model is Design: its sums and products, such as a run's events as
one sum type.

## Architecture

Five views. Each names the concern it answers (ISO/IEC/IEEE 42010: a view
answers its stakeholders' concerns).

| View | Concern it answers | Form |
|---|---|---|
| 1. Trace | which part implements which design concept? | table: concept, module |
| 2. Layers | what may depend on what? | text diagram, and the test that holds it |
| 3. Data flow | what happens on one command? | text diagram of one request |
| 4. Tech stack | which need does each technology fit? | table: need, fitted by, why |
| 5. Decisions | what was chosen over what, and why? | table, or ADRs |

Pick the views the question needs. A general question gets all five.

**Tech stack**, one row per need:

| Need | Fitted by | Why it fits |
|---|---|---|
| append-only, durable, local, no server | SQLite | one file, transactional |
| a wrong flow wiring must not compile | Haskell GADTs | the type checker holds the typing |

A technology swap is a new "fitted by" with the design unchanged.

**Decisions** follow the repo's ADR shape where `docs/adr/` exists: a title,
a context paragraph, then Decisions, Considered options, Consequences and
History (this repo's ADRs). Elsewhere use Nygard's: Title, Status, Context,
Decision, Consequences. In an answer, a table:

| Decision | Over | Because | ADR |
|---|---|---|---|
| a pure fold over an event log | a stored, mutable state | replay and resume | 0014 |

## Code

Snippets from the code, each with its `path:line`. Show the signature first,
then the body only where the question needs it:

```haskell
-- State/Run/Fold.hs:619
replay :: OpenGraph -> NonEmpty Envelope
       -> Either Refusal RunState
```

A real command and its output beats a description of it.

## Sideways

A comparison is a table on the same axes for every option. Give each option
its honest weaknesses, ours too, and end with what to borrow.

| | Prose-only harness | This harness |
|---|---|---|
| Where a rule lives | skills, instructions | the kernel and hooks |
| A broken rule | goes unnoticed | is refused, with a `fix:` line |
| Weakness | drifts as prose grows | a hook that does not fire records nothing |
