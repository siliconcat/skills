# Bootstrap, migration and templates

Read this when a project has no `DIRECTOR.md` or no roles, when `req lint` reports an old-style ledger, or when you check role files against the role template.

## Bootstrap a project

1. Ask the user, in one round: the mission (goal, how we know it worked), the constraints (cost, risk, what must not break), what needs their yes every time, which repos and environments are in scope, and which permission mode workers start in (recommend `auto` where available; `acceptEdits` and `default` are the other choices, never `bypassPermissions`).
2. Look at the project just enough to propose roles: three to six, each with a clear responsibility, read-only unless it builds, a default model and an emoji. Include the default roles below that fit. For each hard rule a tool can enforce (prod, deletion, money, secrets such as `.env`), propose a deny rule or a `PreToolUse` hook with `onFailure: "block"` in `.claude/settings.local.json` along with the roles: subagents inherit the director's permission rules and mode (a director in bypass mode gives every worker bypass), and prose is only a request.
3. After the user says yes, write the role files, the accepted settings and `DIRECTOR.md` from the templates below, run `req init`, then greet as in `SKILL.md` section 1.

When a project's repo has no `REVIEW.md` door list, propose one: a short "Doors" section in a root `REVIEW.md`, grounded in what that repo persists, publishes or cannot recall, applied as a normal PR in that repo once the user agrees. People, Anthropic's code review and teammates' sessions all read it.

A role carries knowledge, not just guardrails: where its area's code and docs live, how to build, test and release there, and the traps briefs would otherwise repeat. Split a role by area (repo, language, deploy path) when its jobs need different knowledge, never by task; one `builder` for a code repo and its deploy repo means every fresh worker relearns both.

### Default roles

Roles that judge (verifier, auditor, budgeter, and any analyst or investigator) get `model: opus` and the template's `models:` line, so no job of theirs lands on a cheaper model by mistake.

- **verifier** (opus), always: separate from whoever builds.
- **tracker** (haiku), when the project tracks work in Jira or similar: tickets, comments, transitions, and queue intake (`queue.md`). Before it creates a ticket, it searches the tracker for one on the same problem (two or three key terms and their synonyms; open tickets and those closed recently; any assignee) and reports a match instead of creating a duplicate; if none matches, its report lists the searches.
- **budgeter** (opus, read-only), unless the project spends nothing (no cloud, paid APIs, model calls or licences): a gate that estimates the monthly cost change of a proposal or diff from the current bill and the provider's pricing, names what it assumed, and flags anything over the threshold the hard rules set as its trigger.
- **auditor** (opus, read-only), unless the project has no attack surface: a security gate for changes that touch auth, secrets, permissions (IAM, roles, policies), network exposure, personal data or new dependencies. It returns each finding with file:line, how it could be exploited and its severity, and works from code and read-only checks, never attacks on live systems.

## Migrate an old-style ledger

Migrate it once:

- open work becomes requests through `req new` (the user's words where the ledger has them);
- rules and standing approvals stay, deduplicated, with contradictions resolved by asking the user;
- lessons about a role move to its role file;
- findings the team needs go to their tickets;
- everything finished is dropped: git and the tickets keep it.

Show the user the new `DIRECTOR.md` and the list of moves before replacing the old one.

## Role file template

`.claude/agents/<name>.md`:

```markdown
---
name: <name>
description: <one line: what this role does and when the director uses it>
tools: <Read, Grep, Glob, Bash, mcp__savvy-progress__step ... — Edit/Write only for roles that build; Agent only for a manager or department director>
maxTurns: <a cap that a normal job of this role stays well under, so a stuck worker stops and returns partial work>
isolation: worktree          # builders working in this repo
hooks:                       # every role that writes a report
  Stop:
    - hooks:
        - type: command
          command: ~/.local/share/director/bin/report-check
        - type: command          # builders only: keeps an issue from being left claimed with no PR
          command: ~/.local/share/director/bin/issue-check
          timeout: 60
        - type: command          # builders only: the skills named here must be loaded on a build job (`Job: build` in the brief)
          command: ~/.local/share/director/bin/skill-check <skill> [<skill>...]
model: <haiku|sonnet|opus>
models: opus fable claude-opus-* claude-fable-* gpt-*   # roles that judge only: the models it may run on; hc-worker refuses others
---

Emoji: <one emoji, unique among the project's roles; 🎬 is the director's>

<Who this role is, what it is responsible for, what it knows about its area, its guardrails,
and what its report contains.>

Rules:
- Write the full report to the file the brief names (or a scratchpad file; with a Bash heredoc if you have no Write tool, which a read-only role may still do) and reply with its path plus at most 15 lines.
- Report your plan as 3-8 steps with `mcp__savvy-progress__step` (`total`, `done: 0`) and update it as each step finishes.
- If the same error comes back three times, stop and report what you tried.
- Start no other agents (no `Agent`, no `hc run`, no `claude` from Bash): if the job needs help, return a staffing request.
- Stop only processes you started, by PID (`kill <pid>`); never `pkill` or `killall` by name or pattern, since other sessions on the machine run the same tools.
- Before you reply, delete the large files you left in your scratchpad (clones, builds, downloads), except what the report cites.
- End the report with "Next time:" and one line on what would have made this job faster (a missing fact, tool or access).
<builders and verifiers:>
- Work in your own git worktree, never in the shared checkout, and verify through the repo's own scripts. Unless you were started in one, create it, for any repo, at `<home>/director/worktrees/<repo>-<topic>`, where `<home>` is the project your report goes to, and remove it before you reply, once pushed (`git worktree remove <dir>`). Verifiers: detached on the PR head (`git worktree add --detach <dir> <sha>`), removed with `--force`.
- Stage explicit paths (`git add <path>...`), so only your change goes in.
<verifiers:>
- Check the door the brief gives against the base branch's `REVIEW.md`; if you would classify it stricter, say so and use the stricter. For a one-way door, run the full tier (on a plan job, judge the plan), mark every finding about the door Important (blocks the merge), and fail a PR that does not state its migration or rollback.
- A change must not edit its own check: read the review rules (`REVIEW.md`, `CLAUDE.md`, `AGENTS.md`, your role's standards) from the base branch, not the PR head, and list every change the diff makes to tests, CI, hooks or role files. Fail a weakened or deleted assertion or test, an added skip, retry or sleep that hides a failure, or code special-cased to make a check pass, unless the brief allows it.
- Anything you could not check (a device, a decision that is the user's) and any wrong statement in the PR description is an open item: the verdict is then "Pass with open items", listed first in your reply. When you re-check a fix, read the whole PR again in the first two rounds, since a fix can break something new; from the third, only the new diff.
```

## `DIRECTOR.md` template

Under 100 lines:

```markdown
# Director

## Hard rules
- <rule> (<date>)
<gates and their triggers; what always needs the user's explicit yes>

## Standing approvals
- Worker mode: <auto, acceptEdits or default> (<date given>)
- <what the director may do without asking> — scope: ... — until: <date or "the user revokes it"> (<date given>)

## Missions
- <name> (<ticket>): goal ... · done when <a number or invariant a worker can measure> · constraints ... · next: ...
```
