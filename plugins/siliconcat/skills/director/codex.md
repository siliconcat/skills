# Running the director in Codex

Read this first when you run in Codex. `SKILL.md` is written in Claude Code's terms; this file maps them and says what Codex lacks. Where the two disagree, this file wins.

## Roles

A role is a custom agent: one TOML file per role in the project's `.codex/agents/` (a role file in Claude Code is `.claude/agents/<name>.md`). Write roles from the template in `bootstrap.md`, translated:

```toml
name = "verifier"
description = "<one line: what this role does and when the director uses it>"
model_reasoning_effort = "medium"   # low | medium | high, the default for this role
# model = "<a model id>"            # only to pin one; otherwise the session's default
developer_instructions = """
Emoji: ✅
<the role's body and the template's Rules, as in bootstrap.md>
"""
```

What a Codex role cannot carry, and what stands in for it:

- **No `tools:` list.** Every subagent inherits the session's sandbox and approvals. A read-only role says so in its instructions ("read-only: no edits, no writes to any system"), and the verifier checks it was respected.
- **No `maxTurns`.** The three-identical-failures rule in the template is the only stop; watch long runs in your status lines.
- **No `isolation: worktree`.** Every role that touches git makes its own worktree in `director/worktrees/`, as the template's builder and verifier rules say.
- **No `models:` check.** Only `hc-worker` enforces that line, and it starts Claude Code workers from `.claude/agents/`; this skill has no launcher for Codex workers. In Codex, pin `model` in the TOML of the roles that judge and never spawn them on a cheaper one. A project's own launcher that starts Codex workers from `.claude/agents/` role files must check the line itself (`gpt-*` in it is for those).
- **No `/code-review` or `/security-review`.** For the fresh review, run `codex exec review --base <base branch>` from a detached worktree on the PR head. Codex does not read `REVIEW.md` by itself: when the repo has one, give a prompt instead of `--base` that names the base branch and includes the base branch's `REVIEW.md`. The security review is a job for the auditor role. A Claude Code director may run the review with Codex too, which gives it a second model.
- **No per-role hooks.** The report check goes in the project's `.codex/hooks.json` (below).

## Workers

- Spawn a worker by asking for a subagent of the role's agent type, with your brief as its task. Name it in `req` as `SKILL.md` section 3 says (`builder-nat-keepalive`); Codex's own thread name doesn't matter.
- Subagents run in parallel up to `agents.max_concurrent_threads_per_session`; keep to the cap of four anyway.
- The **same thread** reuse in `SKILL.md` applies only while the worker is still running: steer it with the next step. Once a Codex subagent has finished, the next job goes to a fresh worker, briefed with pointers to the finished one's report.
- Retiring is closing its thread, then `req worker R-NNNN --retire <name>`.
- Model and effort per job: section 4's table, read as the cheapest model for the first row, the default for the second and the strongest for the rest. Effort maps to `model_reasoning_effort`.

## The report check

Codex's `SubagentStop` hook passes the same fields as Claude Code's (`last_assistant_message`, `stop_hook_active`, `cwd`), so `report-check` works unchanged; `issue-check` and `skill-check` read the transcript path the same way and can be listed for builder roles in the same way. When you write the roles, add to the project's `.codex/hooks.json`, listing the roles that write a report:

```json
{
  "hooks": {
    "SubagentStop": [
      {
        "matcher": "^(builder|verifier)$",
        "hooks": [{ "type": "command", "command": "~/.local/share/director/bin/report-check" }]
      }
    ]
  }
}
```

Project hooks run only once the user trusts the project's `.codex/` layer: say so when you propose it.

## What Codex has no equivalent for

- **The band.** When `req asks` lists anything, start each status message with it ("Waiting on you: R-0005 · approve merging web-app#96"), so the user always sees what you need from them.
- **Agent teams** and `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS`: ignore those lines.
- **savvy-progress:** workers skip the progress-steps rule.
- **`director-audit` and `director-retro`** read Claude Code transcripts: skip `SKILL.md` section 1 step 5, and the session digest of `retro.md`; a Codex retro works from `req stats`, the requests and the reports' `Next time:` lines.
- **Request owners** come from `CLAUDE_CODE_SESSION_ID`, which Codex doesn't set: requests it makes have no owner, and `req open` marks Claude Code's requests `other`. Skip the owner rules of `SKILL.md` section 1.
- **`req lint`'s role checks** look at `.claude/agents/`: in Codex, check role files against the template yourself. `req prune` works as in Claude Code.
